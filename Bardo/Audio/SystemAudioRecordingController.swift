import AppKit
import Combine
import Foundation
import OSLog

@MainActor
final class SystemAudioRecordingController: ObservableObject {
    enum Phase: String, Equatable, Sendable {
        case idle
        case requestingMicrophonePermission
        case selectingContent
        case preparing
        case recording
        case changingSelection
        case finalizing
        case failed
    }

    @Published private(set) var phase: Phase = .idle {
        didSet {
            if phase != .recording {
                isPaused = false
                isMicrophoneMuted = false
            }
            if phase == .idle || phase == .preparing { notes = RecordingNotes() }
        }
    }
    /// The microphone records silence while the Mac's audio keeps recording.
    @Published private(set) var isMicrophoneMuted = false
    /// A paused capture keeps its devices open but records nothing until it resumes.
    @Published private(set) var isPaused = false
    @Published private(set) var elapsedTime: TimeInterval = 0
    @Published private(set) var includesMicrophone = false
    @Published private(set) var errorMessage: String?
    /// A non-fatal problem during an active capture, such as one track stopping.
    @Published private(set) var captureWarning: String?
    @Published private(set) var recoveryIssues: [RecordingStoreIssue] = []
    @Published private(set) var isRecovering = false

    /// Called on the main actor for every recording this controller adds to the
    /// Library: normal stops, interruptions that kept audio, and recoveries.
    var onRecordingPublished: ((Recording) -> Void)?

    var isRecording: Bool { phase == .recording || phase == .changingSelection }

    var isBusy: Bool {
        switch phase {
        case .requestingMicrophonePermission, .selectingContent, .preparing, .recording, .changingSelection, .finalizing:
            return true
        case .idle, .failed:
            return false
        }
    }

    /// Live loudness of the Mac's audio and of the microphone, for the recorder.
    var systemMeter: LiveAudioMeter? { backend.systemMeter }
    var microphoneMeter: LiveAudioMeter? { includesMicrophone ? backend.microphoneMeter : nil }
    var microphoneName: String? { includesMicrophone ? backend.microphoneName : nil }
    var microphoneDeviceUID: String? { includesMicrophone ? backend.microphoneDeviceUID : nil }

    /// Records `device` from now on and remembers it for the next recordings.
    func switchMicrophone(to device: AudioDevice) {
        guard isRecording, includesMicrophone else { return }
        do {
            objectWillChange.send()
            try backend.switchMicrophone(toDeviceUID: device.uid)
            AudioDevicePreferences().setDevice(device, for: .input)
        } catch {
            captureWarning = error.localizedDescription
        }
    }
    /// The title chosen for the recording in progress, if any.
    var activeTitle: String? { session?.title ?? requestedTitle }
    var startedAt: Date? { session?.startedAt }

    var requiresTerminationFinalization: Bool {
        phase == .recording || phase == .changingSelection || phase == .finalizing
    }

    static var activeForApplicationTermination: SystemAudioRecordingController? {
        activeController
    }

    private struct Session {
        let prepared: SystemAudioCaptureStagingStore.PreparedCapture
        let startedAt: Date
        let includeMicrophone: Bool
        var title: String?
    }

    /// One source file to publish, with its first-sample time when it is known.
    private struct StagedTrack {
        let role: AudioAssetRole
        let assetID: UUID
        let url: URL
        let firstPresentationTime: TimeInterval?
    }

    private static weak var activeController: SystemAudioRecordingController?
    private static let logger = Logger(subsystem: "com.maxavend.bardo", category: "capture.recovery")

    private var store: RecordingStore?
    private var stagingStore: SystemAudioCaptureStagingStore?
    private let picker: any SystemContentSelecting
    private let backend: any SystemAudioCapturing
    private let microphonePermission: any MicrophonePermissionAuthorizing
    private let metadataReader: AudioMetadataReader
    private let mixer: any ConversationMixing
    private let transcoder: any AudioTranscoding
    /// The quality and format chosen in Settings, read when a recording is saved.
    private let encoding: @Sendable () -> AudioEncoding
    private let captureLeaseID = UUID()
    private var session: Session?
    private var progressTask: Task<Void, Never>?
    private var requestedModeIncludesMicrophone = false
    private var requestedTitle: String?
    private var backendInterruptionInProgress = false

    init(
        store: RecordingStore? = nil,
        stagingStore: SystemAudioCaptureStagingStore? = nil,
        picker: any SystemContentSelecting = WholeSystemAudioSelection(),
        backend: any SystemAudioCapturing = CoreAudioTapCaptureBackend(),
        microphonePermission: any MicrophonePermissionAuthorizing = SystemMicrophonePermissionAuthorizer(),
        metadataReader: AudioMetadataReader = AudioMetadataReader(),
        mixer: any ConversationMixing = AVFoundationConversationMixer(),
        transcoder: any AudioTranscoding = AudioFileTranscoder(),
        encoding: @escaping @Sendable () -> AudioEncoding = { AudioEncodingPreferences.current() }
    ) {
        self.store = store
        self.stagingStore = stagingStore
        self.picker = picker
        self.backend = backend
        self.microphonePermission = microphonePermission
        self.metadataReader = metadataReader
        self.mixer = mixer
        self.transcoder = transcoder
        self.encoding = encoding

        picker.eventHandler = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                await self.handlePickerEvent(event)
            }
        }
        backend.eventHandler = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                await self.handleBackendEvent(event)
            }
        }
    }

    func start(includeMicrophone: Bool, title: String? = nil) async {
        errorMessage = nil
        captureWarning = nil
        guard !isBusy, !isRecovering else {
            errorMessage = String(localized: "A system-audio recording is already active or changing state.")
            return
        }
        guard RecordingCaptureLease.acquire(ownerID: captureLeaseID) else {
            errorMessage = String(localized: "Another Parlans recording is already active.")
            return
        }

        Self.activeController = self
        requestedModeIncludesMicrophone = includeMicrophone
        requestedTitle = title
        includesMicrophone = includeMicrophone

        if includeMicrophone {
            let permission = microphonePermission.currentStatus()
            switch permission {
            case .authorized:
                break
            case .notDetermined:
                phase = .requestingMicrophonePermission
                let requested = await microphonePermission.requestAccess()
                guard requested == .authorized else {
                    finishWithoutCapture(message: microphonePermissionMessage(requested))
                    return
                }
            case .denied, .restricted, .error:
                finishWithoutCapture(message: microphonePermissionMessage(permission))
                return
            }
        }

        do {
            _ = try resolveStore()
            _ = try resolveStagingStore()
            phase = .selectingContent
            picker.present()
        } catch {
            finishWithoutCapture(message: error.localizedDescription)
        }
    }

    /// Abandons a capture whose content has not been chosen yet.
    func cancelContentSelection() {
        guard phase == .selectingContent else { return }
        finishWithoutCapture(message: nil)
    }

    func changeSelection() {
        guard phase == .recording else { return }
        phase = .changingSelection
        picker.present()
    }

    /// Moments and sections marked during the recording in progress.
    @Published private(set) var notes = RecordingNotes()

    /// Where the recording is on its own timeline, pauses left out: the time a moment
    /// or section marked now will have in the saved recording.
    var recordingPosition: TimeInterval { max(0, backend.currentTime) }

    @discardableResult
    func addMoment(at time: TimeInterval, title: String, note: String?) -> RecordingMoment? {
        guard isRecording else { return nil }
        let moment = notes.addMoment(at: time, title: title, note: note)
        saveCaptureDetails()
        return moment
    }

    @discardableResult
    func addSection(at time: TimeInterval, title: String) -> RecordingSection? {
        guard isRecording else { return nil }
        let section = notes.addSection(at: time, title: title)
        saveCaptureDetails()
        return section
    }

    func editMoment(_ id: RecordingMoment.ID, title: String, note: String?) {
        notes.editMoment(id, title: title, note: note)
        saveCaptureDetails()
    }

    func removeMoment(_ id: RecordingMoment.ID) {
        notes.removeMoment(id)
        saveCaptureDetails()
    }

    func renameSection(_ id: RecordingSection.ID, to title: String) {
        notes.renameSection(id, to: title)
        saveCaptureDetails()
    }

    func removeSection(_ id: RecordingSection.ID) {
        notes.removeSection(id)
        saveCaptureDetails()
    }

    /// Names the recording in progress; a blank title falls back to the default one.
    func renameActiveRecording(to title: String) {
        guard isRecording, session != nil else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        session?.title = trimmed.isEmpty ? nil : trimmed
        objectWillChange.send()
        saveCaptureDetails()
    }

    /// Stops without saving: the audio recorded so far goes to the Trash.
    func discard() async {
        guard isRecording, let session else { return }
        phase = .finalizing
        stopProgressUpdates()
        _ = await backend.stop()
        let stagingStore = try? resolveStagingStore()
        await stagingStore?.finishActiveCapture(recordingID: session.prepared.recordingID)
        do {
            try await stagingStore?.moveToTrash(recordingID: session.prepared.recordingID)
        } catch {
            errorMessage = error.localizedDescription
        }
        self.session = nil
        phase = .idle
        elapsedTime = 0
        includesMicrophone = false
        captureWarning = nil
        requestedTitle = nil
        picker.deactivate()
        releaseCaptureLease()
        await refreshRecoveryIssues()
    }

    private func saveCaptureDetails() {
        guard let session, let stagingStore = try? resolveStagingStore() else { return }
        let (id, title, notes) = (session.prepared.recordingID, session.title, notes)
        Task { await stagingStore.recordDetails(recordingID: id, title: title, notes: notes) }
    }

    var canPause: Bool { phase == .recording && !isPaused && backend.supportsPause }
    var canResume: Bool { phase == .recording && isPaused }

    func pause() {
        guard canPause else { return }
        backend.pause()
        refreshElapsedTime()
        isPaused = true
    }

    func resume() {
        guard canResume else { return }
        backend.resume()
        isPaused = false
    }

    var canMuteMicrophone: Bool { phase == .recording && includesMicrophone && backend.supportsMicrophoneMute }

    func toggleMicrophoneMute() {
        guard canMuteMicrophone else { return }
        isMicrophoneMuted.toggle()
        backend.setMicrophoneMuted(isMicrophoneMuted)
    }

    @discardableResult
    func stop() async -> Recording? {
        guard isRecording, session != nil else { return nil }
        phase = .finalizing
        stopProgressUpdates()
        let result = await backend.stop()
        return await publishCapture(result: result, interruptionMessage: nil)
    }

    func prepareForApplicationTermination() async {
        if phase == .recording || phase == .changingSelection {
            _ = await stop()
        }
        while phase == .finalizing {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func refreshElapsedTime() {
        guard isRecording else { return }
        elapsedTime = max(0, backend.currentTime)
    }

    func refreshRecoveryIssues() async {
        do {
            recoveryIssues = try await resolveStagingStore().recoveryIssues()
        } catch {
            recoveryIssues = []
        }
    }

    func discardRecoveryIssue(_ issue: RecordingStoreIssue) async {
        guard let recordingID = issue.recordingID else { return }
        do {
            try await resolveStagingStore().discardCapture(recordingID: recordingID)
            await refreshRecoveryIssues()
        } catch {
            errorMessage = String(localized: "Parlans could not discard \(issue.entryName): \(error.localizedDescription)")
        }
    }

    func moveRecoveryIssueToTrash(_ issue: RecordingStoreIssue) async {
        guard let recordingID = issue.recordingID else { return }
        do {
            try await resolveStagingStore().moveToTrash(recordingID: recordingID)
            await refreshRecoveryIssues()
        } catch {
            errorMessage = String(localized: "Parlans could not move \(issue.entryName) to the Trash: \(error.localizedDescription)")
        }
    }

    func moveAllRecoveryIssuesToTrash() async {
        let issuesToMove = recoveryIssues.compactMap { issue -> UUID? in
            issue.recordingID
        }
        guard !issuesToMove.isEmpty else { return }

        do {
            let store = try resolveStagingStore()
            for recordingID in issuesToMove {
                try await store.moveToTrash(recordingID: recordingID)
            }
            await refreshRecoveryIssues()
        } catch {
            errorMessage = String(localized: "Parlans could not move the recovery captures to the Trash: \(error.localizedDescription)")
        }
    }

    /// Publishes the readable audio of an interrupted capture into the Library.
    ///
    /// Nothing that was not published is deleted: readable audio left over (for example
    /// several files from a capture without bookkeeping) stays for another recovery, and
    /// unreadable leftovers go to the Trash. Sources are aligned with the offsets saved
    /// when the capture stopped, or at their start if it never stopped cleanly.
    @discardableResult
    func recoverRecoveryIssue(_ issue: RecordingStoreIssue) async -> Recording? {
        guard let stagingID = issue.recordingID, !isBusy, !isRecovering else { return nil }
        isRecovering = true
        CaptureRecoveryActivity.begin()
        defer {
            isRecovering = false
            CaptureRecoveryActivity.end()
        }

        do {
            let stagingStore = try resolveStagingStore()
            let store = try resolveStore()
            guard let staged = await stagingStore.contents(recordingID: stagingID) else {
                await refreshRecoveryIssues()
                return nil
            }
            // A save that stopped halfway left some sources in the Library folder.
            if try await store.reclaimIncompletePublication(recordingID: stagingID, into: staged.directoryURL) {
                Self.logger.info("Reclaimed an incomplete publication for recovery")
            }
            guard let contents = await stagingStore.contents(recordingID: stagingID) else {
                await refreshRecoveryIssues()
                return nil
            }

            let manifest = contents.manifest
            var tracks: [StagedTrack] = []
            for url in contents.readableAudioFiles(using: metadataReader) {
                let fileID = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
                if let manifest {
                    // Only original sources are recovered; the mix is derived again.
                    if let fileID, fileID == manifest.systemAssetID {
                        tracks.append(StagedTrack(role: .systemOriginal, assetID: fileID, url: url,
                                                  firstPresentationTime: manifest.systemTimelineOffset))
                    } else if let fileID, fileID == manifest.microphoneAssetID {
                        tracks.append(StagedTrack(role: .microphoneOriginal, assetID: fileID, url: url,
                                                  firstPresentationTime: manifest.microphoneTimelineOffset))
                    }
                } else if tracks.isEmpty {
                    // Without bookkeeping the source is unknown: recover one file at a time
                    // so every readable file becomes its own recording.
                    tracks.append(StagedTrack(role: .systemOriginal, assetID: UUID(), url: url, firstPresentationTime: nil))
                }
            }
            guard !tracks.isEmpty else { throw CapturePublicationError.noAudioCaptured }
            tracks.sort { $0.role == .systemOriginal && $1.role != .systemOriginal }
            if tracks.contains(where: { $0.firstPresentationTime == nil }) {
                tracks = tracks.map {
                    StagedTrack(role: $0.role, assetID: $0.assetID, url: $0.url, firstPresentationTime: nil)
                }
            }

            // The staging ID may already name a published recording (part of the capture
            // was saved before); never overwrite or discard it.
            let recordingID = await store.recordingDirectoryExists(recordingID: stagingID)
                ? UUID()
                : stagingID
            let mixAssetID = UUID()
            let (recording, _) = try await assembleAndPublish(
                recordingID: recordingID,
                tracks: tracks,
                mixAssetID: mixAssetID,
                mixURL: contents.directoryURL.appendingPathComponent("\(mixAssetID.uuidString)-recovered.m4a"),
                title: manifest?.title,
                startedAt: contents.startedAt,
                notes: manifest?.notes ?? RecordingNotes()
            )
            try? await stagingStore.finishRecovery(recordingID: stagingID, reader: metadataReader)
            await refreshRecoveryIssues()
            onRecordingPublished?(recording)
            return recording
        } catch {
            errorMessage = String(localized: "Parlans could not recover \(issue.entryName): \(error.localizedDescription)")
            await refreshRecoveryIssues()
            return nil
        }
    }

    @discardableResult
    func openRecoveryFolder() -> Bool {
        guard let root = try? SystemAudioCaptureStagingStore.liveRootURL() else { return false }
        return NSWorkspace.shared.open(root)
    }

    func clearError() {
        errorMessage = nil
        if phase == .failed {
            phase = .idle
            elapsedTime = 0
            includesMicrophone = false
        }
    }

    private func handlePickerEvent(_ event: SystemContentSelectionEvent) async {
        switch event {
        case .selected(let selection, let isUpdate):
            if phase == .changingSelection || (isUpdate && isRecording) {
                phase = .changingSelection
                do {
                    try await backend.update(selection: selection)
                    // Stop may have begun finalizing while the update was in flight.
                    if phase == .changingSelection { phase = .recording }
                } catch {
                    guard phase == .changingSelection else { return }
                    captureWarning = String(localized: "Parlans kept the current capture because the new selection could not be applied: \(error.localizedDescription)")
                    phase = .recording
                }
                return
            }

            guard phase == .selectingContent else { return }
            await beginCapture(selection: selection)

        case .cancelled(let isUpdate):
            if phase == .changingSelection {
                phase = .recording
                return
            }
            if isUpdate { return }
            guard phase == .selectingContent else { return }
            finishWithoutCapture(message: nil)

        case .failed(let message):
            if phase == .changingSelection {
                captureWarning = String(localized: "The system sharing picker could not update the selection: \(message)")
                phase = .recording
            } else if isRecording {
                captureWarning = String(localized: "The system sharing picker could not update the selection: \(message)")
            } else if phase == .selectingContent {
                finishWithoutCapture(message: String(localized: "The system sharing picker could not start: \(message)"))
            }
        }
    }

    private func beginCapture(selection: SystemContentSelection) async {
        phase = .preparing
        let recordingID = UUID()
        let systemAssetID = UUID()
        let microphoneAssetID = requestedModeIncludesMicrophone ? UUID() : nil
        let mixAssetID = requestedModeIncludesMicrophone ? UUID() : nil
        let startedAt = Date()

        do {
            let stagingStore = try resolveStagingStore()
            let prepared = try await stagingStore.prepareCapture(
                recordingID: recordingID,
                systemAssetID: systemAssetID,
                microphoneAssetID: microphoneAssetID,
                mixAssetID: mixAssetID,
                title: requestedTitle,
                startedAt: startedAt
            )

            do {
                try await backend.start(
                    selection: selection,
                    includeMicrophone: requestedModeIncludesMicrophone,
                    systemURL: prepared.systemURL,
                    microphoneURL: prepared.microphoneURL
                )
            } catch {
                try? await stagingStore.discardCapture(recordingID: recordingID)
                throw error
            }

            session = Session(
                prepared: prepared,
                startedAt: startedAt,
                includeMicrophone: requestedModeIncludesMicrophone,
                title: requestedTitle
            )
            elapsedTime = max(0, backend.currentTime)
            phase = .recording
            startProgressUpdates()
        } catch {
            session = nil
            phase = .failed
            errorMessage = error.localizedDescription
            picker.deactivate()
            releaseCaptureLease()
            await refreshRecoveryIssues()
        }
    }

    private func handleBackendEvent(_ event: SystemAudioCaptureBackendEvent) async {
        switch event {
        case .trackFailed(let detail):
            guard isRecording else { return }
            captureWarning = String(localized: "\(detail) The other source is still recording.")

        case .interrupted(let detail):
            guard isRecording, session != nil, !backendInterruptionInProgress else { return }
            backendInterruptionInProgress = true
            phase = .finalizing
            stopProgressUpdates()

            let result = await backend.stop()
            _ = await publishCapture(result: result, interruptionMessage: detail)
            backendInterruptionInProgress = false
        }
    }

    private func publishCapture(
        result: SystemAudioCaptureResult,
        interruptionMessage: String?
    ) async -> Recording? {
        guard let session else { return nil }
        let prepared = session.prepared
        let stagingStore = try? resolveStagingStore()
        await stagingStore?.finishActiveCapture(recordingID: prepared.recordingID)

        var warnings: [String] = []
        var tracks: [StagedTrack] = []

        if let timing = result.systemTrack {
            tracks.append(StagedTrack(
                role: .systemOriginal,
                assetID: prepared.systemAssetID,
                url: prepared.systemURL,
                firstPresentationTime: timing.firstPresentationTime
            ))
            if let warning = timing.warning { warnings.append(warning) }
        } else if let error = result.systemError {
            warnings.append(error)
        }

        if session.includeMicrophone, let microphoneURL = prepared.microphoneURL {
            if let timing = result.microphoneTrack {
                tracks.append(StagedTrack(
                    role: .microphoneOriginal,
                    assetID: prepared.microphoneAssetID ?? UUID(),
                    url: microphoneURL,
                    firstPresentationTime: timing.firstPresentationTime
                ))
                if let warning = timing.warning { warnings.append(warning) }
            } else if let error = result.microphoneError {
                warnings.append(error)
            }
        }

        // Save the alignment first: if publishing is interrupted, recovery keeps it.
        let firstSampleTimes = [result.systemTrack?.firstPresentationTime, result.microphoneTrack?.firstPresentationTime]
            .compactMap { $0 }
            .filter(\.isFinite)
        if let origin = firstSampleTimes.min() {
            await stagingStore?.recordTimeline(
                recordingID: prepared.recordingID,
                systemOffset: result.systemTrack.map { max(0, $0.firstPresentationTime - origin) },
                microphoneOffset: result.microphoneTrack.map { max(0, $0.firstPresentationTime - origin) }
            )
        }

        if let stopError = result.streamStopError {
            warnings.append(String(localized: "ScreenCaptureKit reported a stop error after capture: \(stopError)"))
        }
        if let interruptionMessage {
            warnings.append(String(localized: "Capture ended unexpectedly: \(interruptionMessage)"))
        }

        do {
            let (recording, assemblyWarnings) = try await assembleAndPublish(
                recordingID: prepared.recordingID,
                tracks: tracks,
                mixAssetID: prepared.mixAssetID,
                mixURL: prepared.mixURL,
                title: session.title,
                startedAt: session.startedAt,
                notes: notes
            )
            warnings.insert(contentsOf: assemblyWarnings, at: 0)

            let publishedRoles = Set(recording.audioAssets.map(\.role))
            let capturedEveryRequestedSource = publishedRoles.contains(.systemOriginal)
                && (!session.includeMicrophone || publishedRoles.contains(.microphoneOriginal))
            if capturedEveryRequestedSource {
                try? await stagingStore?.discardCapture(recordingID: prepared.recordingID)
            }

            self.session = nil
            // The outcome is published in one step: observers never see an idle capture
            // without the warnings that explain how it ended.
            errorMessage = warnings.isEmpty ? nil : warnings.joined(separator: "\n")
            phase = .idle
            elapsedTime = 0
            includesMicrophone = false
            captureWarning = nil
            picker.deactivate()
            releaseCaptureLease()
            await refreshRecoveryIssues()
            onRecordingPublished?(recording)
            return recording
        } catch {
            self.session = nil
            phase = .failed
            let context = warnings.isEmpty ? "" : "\n" + warnings.joined(separator: "\n")
            errorMessage = String(localized: "The capture ended, but Parlans could not safely publish it: \(error.localizedDescription) It was kept for recovery.\(context)")
            elapsedTime = max(elapsedTime, backend.currentTime)
            captureWarning = nil
            picker.deactivate()
            releaseCaptureLease()
            await refreshRecoveryIssues()
            return nil
        }
    }

    /// Validates staged sources, aligns them on one timeline, derives the conversation
    /// mix when both sources exist, and moves everything into the Library.
    private func assembleAndPublish(
        recordingID: UUID,
        tracks: [StagedTrack],
        mixAssetID: UUID?,
        mixURL: URL?,
        title: String?,
        startedAt: Date,
        notes: RecordingNotes
    ) async throws -> (Recording, [String]) {
        let store = try resolveStore()
        var warnings: [String] = []
        var validated: [(track: StagedTrack, metadata: AudioMetadata)] = []

        for track in tracks {
            do {
                validated.append((track, try metadataReader.read(from: track.url)))
            } catch {
                let source = track.role == .systemOriginal ? String(localized: "the system audio") : String(localized: "the microphone audio")
                warnings.append(String(localized: "Parlans could not validate \(source): \(error.localizedDescription)"))
            }
        }
        guard !validated.isEmpty else {
            throw SystemAudioCaptureError.noAudioSamples("system or microphone")
        }

        // WAV cannot be written in crash-safe fragments, so its tracks record as Apple
        // Lossless and become WAV now. If that fails, the lossless track is kept.
        let encoding = encoding()
        if encoding.format == .wav {
            for index in validated.indices where validated[index].track.url.pathExtension.lowercased() != "wav" {
                let track = validated[index].track
                let wavURL = track.url.deletingPathExtension().appendingPathExtension("wav")
                do {
                    try await transcoder.transcode(from: track.url, to: wavURL, encoding: encoding)
                    validated[index] = (
                        StagedTrack(role: track.role, assetID: track.assetID, url: wavURL, firstPresentationTime: track.firstPresentationTime),
                        try metadataReader.read(from: wavURL)
                    )
                } catch {
                    try? FileManager.default.removeItem(at: wavURL)
                }
            }
        }

        // Normalize first-sample PTS values onto a durable recording-relative timeline.
        // Absolute host-clock values never enter Domain or persistence.
        let origin = validated.compactMap(\.track.firstPresentationTime).filter(\.isFinite).min() ?? 0
        let sourceAssets = validated.map { item in
            AudioAsset(
                id: item.track.assetID,
                originalFileName: (item.track.role == .systemOriginal ? "System Audio." : "Microphone.") + item.track.url.pathExtension,
                fileExtension: item.track.url.pathExtension,
                metadata: item.metadata,
                role: item.track.role,
                timelineOffset: max(0, (item.track.firstPresentationTime ?? origin) - origin)
            )
        }

        var allAssets = sourceAssets
        var allFiles = Dictionary(uniqueKeysWithValues: zip(sourceAssets.map(\.id), validated.map(\.track.url)))
        let systemAsset = sourceAssets.first { $0.role == .systemOriginal }
        let microphoneAsset = sourceAssets.first { $0.role == .microphoneOriginal }

        if let systemAsset, let microphoneAsset,
           let systemURL = allFiles[systemAsset.id],
           let microphoneURL = allFiles[microphoneAsset.id],
           let mixURL, let mixAssetID {
            do {
                let mixMetadata = try await mixer.makeMix(
                    systemURL: systemURL,
                    microphoneURL: microphoneURL,
                    systemOffset: systemAsset.timelineOffset,
                    microphoneOffset: microphoneAsset.timelineOffset,
                    outputURL: mixURL
                )
                let mix = AudioAsset(
                    id: mixAssetID,
                    originalFileName: "Conversation Mix.m4a",
                    fileExtension: "m4a",
                    metadata: mixMetadata,
                    role: .conversationMix,
                    timelineOffset: 0,
                    derivedFromAssetIDs: [systemAsset.id, microphoneAsset.id]
                )
                allAssets.append(mix)
                allFiles[mix.id] = mixURL
            } catch {
                try? FileManager.default.removeItem(at: mixURL)
                warnings.append(String(localized: "The original sources were preserved, but the derived conversation mix could not be generated: \(error.localizedDescription)"))
            }
        }

        let sources = Set(sourceAssets.compactMap { asset -> AudioSource? in
            switch asset.role {
            case .systemOriginal: return .systemAudio
            case .microphoneOriginal: return .microphone
            default: return nil
            }
        })
        let duration = allAssets.map { $0.timelineOffset + $0.metadata.duration }.max()
        let defaultTitle = sources == [.systemAudio, .microphone]
            ? "System + Microphone Recording"
            : (sources == [.systemAudio] ? "System Audio Recording" : "Microphone Recording")
        let recording = Recording(
            id: recordingID,
            title: title ?? defaultTitle,
            createdAt: startedAt,
            duration: duration,
            sources: sources,
            processingState: .pending,
            audioAssets: allAssets,
            notes: notes
        )

        try await store.importRecording(recording, audioFiles: allFiles, transferringOwnership: true)
        return (recording, warnings)
    }

    private func resolveStore() throws -> RecordingStore {
        if let store { return store }
        let liveStore = try RecordingStore.live()
        store = liveStore
        return liveStore
    }

    private func resolveStagingStore() throws -> SystemAudioCaptureStagingStore {
        if let stagingStore { return stagingStore }
        let liveStore = try SystemAudioCaptureStagingStore.live()
        stagingStore = liveStore
        return liveStore
    }

    private func startProgressUpdates() {
        stopProgressUpdates()
        progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, self.isRecording else { return }
                self.refreshElapsedTime()
            }
        }
    }

    private func stopProgressUpdates() {
        progressTask?.cancel()
        progressTask = nil
    }

    private func finishWithoutCapture(message: String?) {
        session = nil
        phase = .idle
        elapsedTime = 0
        includesMicrophone = false
        captureWarning = nil
        errorMessage = message
        requestedTitle = nil
        picker.deactivate()
        releaseCaptureLease()
    }

    private func releaseCaptureLease() {
        RecordingCaptureLease.release(ownerID: captureLeaseID)
        if Self.activeController === self {
            Self.activeController = nil
        }
    }

    private func microphonePermissionMessage(_ state: MicrophonePermissionState) -> String {
        switch state {
        case .notDetermined:
            return String(localized: "Microphone permission is still awaiting a response.")
        case .authorized:
            return ""
        case .denied:
            return String(localized: "Microphone access is denied. Enable Parlans in System Settings → Privacy & Security → Microphone before recording both sources.")
        case .restricted:
            return String(localized: "Microphone access is restricted by macOS, so dual-source recording cannot start.")
        case .error(let message):
            return message
        }
    }
}
