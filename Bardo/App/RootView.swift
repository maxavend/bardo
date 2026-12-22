import Foundation
import SwiftUI

struct RootView: View {
    @ObserveInjection var redraw
    private let warmTranscriptionForRecording: @MainActor () -> Void
    private let setupBanner: AnyView?

    @StateObject private var library = LibraryViewModel()
    @StateObject private var microphone = MicrophoneRecordingController()
    @StateObject private var systemAudio = SystemAudioRecordingController()
    @StateObject private var audioDevices = AudioDeviceCatalog()
    /// The recorder alone in the window, with the sidebar and list hidden.
    @State private var isFocusMode = false
    @State private var isRecoveryPresented = false
    @State private var isRecordingSetupPresented = false
    #if DEBUG
    @State private var previewsRecordingBanner = false
    @State private var previewMeters: LiveAudioMeter.DesignPreview?
    @State private var previewsPausedRecorder = false
    @State private var previewsMutedRecorder = false
    @State private var previewNotes = RecordingNotes()
    #endif

    init(
        warmTranscriptionForRecording: @escaping @MainActor () -> Void = {},
        setupBanner: AnyView? = nil
    ) {
        self.warmTranscriptionForRecording = warmTranscriptionForRecording
        self.setupBanner = setupBanner
    }

    var body: some View {
        LibraryView(
            model: library,
            captureMenu: AnyView(captureMenuButton),
            activeCaptureBanner: activeCaptureBanner,
            liveRecorder: liveRecorder,
            isFocusMode: isFocusMode,
            onNewRecording: presentRecordingSetup
        )
            .task {
                let publish: (Recording) -> Void = { recording in
                    Task { await publishToLibrary(recording) }
                }
                microphone.onRecordingPublished = publish
                systemAudio.onRecordingPublished = publish
                microphone.refreshPermissionState()
                await microphone.refreshRecoveryIssues()
                await systemAudio.refreshRecoveryIssues()
            }
            .alert(
                microphoneAlertTitle,
                isPresented: Binding(
                    get: { microphone.errorMessage != nil },
                    set: { if !$0 { microphone.clearError() } }
                )
            ) {
                if microphone.permissionState == .denied {
                    Button(String(localized: "Open System Settings")) {
                        _ = microphone.openMicrophoneSystemSettings()
                    }
                }
                Button(String(localized: "OK"), role: .cancel) {
                    microphone.clearError()
                }
            } message: {
                Text(microphone.errorMessage ?? String(localized: "Microphone recording could not continue."))
            }
            .alert(
                String(localized: "System Audio Recording"),
                isPresented: Binding(
                    get: { systemAudio.errorMessage != nil },
                    set: { if !$0 { systemAudio.clearError() } }
                )
            ) {
                Button(String(localized: "OK"), role: .cancel) {
                    systemAudio.clearError()
                }
            } message: {
                Text(systemAudio.errorMessage ?? String(localized: "System audio recording could not continue."))
            }
            .sheet(isPresented: $isRecoveryPresented) {
                RecoveryReviewView(
                    microphoneIssues: microphone.recoveryIssues,
                    systemAudioIssues: systemAudio.recoveryIssues,
                    isRecovering: microphone.isRecovering || systemAudio.isRecovering,
                    canRecover: !microphone.isBusy && !systemAudio.isBusy,
                    openMicrophoneFolder: { microphone.openRecoveryFolder() },
                    openSystemAudioFolder: { systemAudio.openRecoveryFolder() },
                    recoverMicrophoneIssue: { issue in Task { await microphone.recoverRecoveryIssue(issue) } },
                    recoverSystemAudioIssue: { issue in Task { await systemAudio.recoverRecoveryIssue(issue) } },
                    recoverAllIssues: {
                        Task {
                            for issue in microphone.recoveryIssues where issue.recordingID != nil {
                                await microphone.recoverRecoveryIssue(issue)
                            }
                            for issue in systemAudio.recoveryIssues where issue.recordingID != nil {
                                await systemAudio.recoverRecoveryIssue(issue)
                            }
                        }
                    },
                    moveMicrophoneIssueToTrash: { issue in Task { await microphone.moveRecoveryIssueToTrash(issue) } },
                    moveSystemAudioIssueToTrash: { issue in Task { await systemAudio.moveRecoveryIssueToTrash(issue) } },
                    moveAllIssuesToTrash: {
                        Task {
                            await microphone.moveAllRecoveryIssuesToTrash()
                            await systemAudio.moveAllRecoveryIssuesToTrash()
                        }
                    }
                )
            }
            .sheet(isPresented: $isRecordingSetupPresented) {
                RecordingSetupSheet(microphone: microphone) { mode, title in
                    beginRecording(mode: mode, title: title)
                }
            }
            .focusedSceneValue(\.captureCommands, captureCommandState)
            .onChange(of: menuBarState, initial: true) { _, state in
                RecordingMenuBar.shared.update(state, position: menuBarPosition)
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.showRecording)) { _ in
                if isLiveRecording { library.selection = nil }
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.newRecording)) { _ in
                presentRecordingSetup()
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.pauseRecording)) { _ in
                if microphone.phase == .recording {
                    microphone.pause()
                } else {
                    systemAudio.pause()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.resumeRecording)) { _ in
                if microphone.phase == .paused {
                    microphone.resume()
                } else {
                    systemAudio.resume()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.toggleMicrophoneMute)) { _ in
                if microphone.canMute {
                    microphone.toggleMute()
                } else {
                    systemAudio.toggleMicrophoneMute()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.stopRecording)) { _ in
                Task {
                    if microphone.phase == .recording || microphone.phase == .paused {
                        await stopMicrophoneRecording()
                    } else if systemAudio.isRecording {
                        await stopSystemRecording()
                    }
                }
            }
            #if DEBUG
            .onDesignReviewCommand { step in
                if step.action == "recovery" { isRecoveryPresented = true }
                if step.action == "recordingBanner" { previewsRecordingBanner = true }
                if step.action == "liveRecorder" {
                    library.selection = nil
                    previewMeters = LiveAudioMeter.DesignPreview(mutedTail: step.value.contains("muted") ? 7 : 0)
                    if step.value.contains("notes") {
                        var notes = RecordingNotes()
                        notes.addSection(at: 3, title: "Planificación")
                        notes.addMoment(at: 6.5, title: "Fecha de lanzamiento", note: "Definir con Diego antes del jueves")
                        notes.addMoment(at: 11, title: "", note: nil)
                        previewNotes = notes
                    }
                    isFocusMode = step.value.contains("focus")
                    previewsPausedRecorder = step.value.contains("paused")
                    previewsMutedRecorder = step.value.contains("muted")
                }
                if step.action == "markMoment" { NotificationCenter.default.post(name: LiveRecorderCommand.newMoment, object: nil) }
                if step.action == "startSection" { NotificationCenter.default.post(name: LiveRecorderCommand.newSection, object: nil) }
                if step.action == "record" {
                    Task { await startSystemRecording(includeMicrophone: step.value == "conversation", title: "Prueba de audio") }
                }
                if step.action == "stopRecording" {
                    previewMeters = nil
                    Task { await stopSystemRecording() }
                }
            }
            #endif
            // A new recording opens in the detail column, as in Voice Memos.
            .onChange(of: isLiveRecording) { _, isRecording in
                if isRecording {
                    library.selection = nil
                    audioDevices.startObserving()
                } else {
                    audioDevices.stopObserving()
                    isFocusMode = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.markMoment)) { _ in
                // On screen, the recorder opens its note; elsewhere the moment is just marked.
                if library.selectedIDs.isEmpty {
                    NotificationCenter.default.post(name: LiveRecorderCommand.newMoment, object: nil)
                } else if microphone.isBusy {
                    microphone.addMoment(at: microphone.recordingPosition, title: "", note: nil)
                } else {
                    systemAudio.addMoment(at: systemAudio.recordingPosition, title: "", note: nil)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BardoCommandNotification.startSection)) { _ in
                if library.selectedIDs.isEmpty {
                    NotificationCenter.default.post(name: LiveRecorderCommand.newSection, object: nil)
                } else if microphone.isBusy {
                    microphone.addSection(at: microphone.recordingPosition, title: "")
                } else {
                    systemAudio.addSection(at: systemAudio.recordingPosition, title: "")
                }
            }
            .onDisappear {
                RecordingMenuBar.shared.update(nil, position: { 0 })
                Task {
                    if microphone.requiresTerminationFinalization {
                        await microphone.prepareForApplicationTermination()
                    }
                    if systemAudio.requiresTerminationFinalization {
                        await systemAudio.prepareForApplicationTermination()
                    }
                    await library.reload()
                }
            }
            .enableInjection()
    }

    private var captureCommandState: BardoCaptureCommandState {
        BardoCaptureCommandState(
            canStart: !microphone.isBusy && !systemAudio.isBusy,
            canPause: microphone.phase == .recording || systemAudio.canPause,
            canResume: microphone.phase == .paused || systemAudio.canResume,
            canStop: microphone.phase == .recording || microphone.phase == .paused || systemAudio.isRecording,
            canMute: microphone.canMute || systemAudio.canMuteMicrophone,
            isMuted: microphone.isMuted || systemAudio.isMicrophoneMuted,
            canMark: isLiveRecording
        )
    }

    /// What the menu bar item shows, `nil` while nothing records.
    private var menuBarState: RecordingMenuBarState? {
        #if DEBUG
        if previewMeters != nil {
            return RecordingMenuBarState(
                isPaused: previewsPausedRecorder,
                commands: BardoCaptureCommandState(
                    canStart: false,
                    canPause: !previewsPausedRecorder,
                    canResume: previewsPausedRecorder,
                    canStop: true,
                    canMute: true,
                    isMuted: previewsMutedRecorder,
                    canMark: true
                )
            )
        }
        #endif
        guard isLiveRecording else { return nil }
        return RecordingMenuBarState(
            isPaused: microphone.phase == .paused || systemAudio.isPaused,
            commands: captureCommandState
        )
    }

    /// Seconds of audio heard, as the recorder's own clock counts them.
    private var menuBarPosition: @MainActor () -> TimeInterval {
        let microphone = microphone
        let systemAudio = systemAudio
        #if DEBUG
        if let previewMeters {
            return { previewMeters.microphone.snapshot.duration }
        }
        #endif
        return {
            let meters = microphone.isBusy
                ? [microphone.meter]
                : [systemAudio.systemMeter, systemAudio.microphoneMeter]
            return meters.compactMap { $0?.snapshot.duration }.max() ?? 0
        }
    }

    private var isLiveRecording: Bool {
        microphone.phase == .recording || microphone.phase == .paused || systemAudio.isRecording
    }

    /// The recording in progress, with a live waveform for each source.
    private var liveRecorder: AnyView? {
        #if DEBUG
        if let previewMeters {
            return AnyView(LiveRecorderView(
                title: "Revisión semanal del equipo",
                subtitle: liveSubtitle(startedAt: .now, sources: [.microphone, .systemAudio]),
                tracks: [
                    .system(previewMeters.system),
                    .microphone(
                        previewMeters.microphone,
                        device: DesignReview.microphoneName,
                        choice: LiveMicrophoneChoice(devices: audioDevices.inputs, selectedUID: audioDevices.inputs.first?.uid) { _ in }
                    )
                ],
                isPaused: previewsPausedRecorder,
                pauseAction: {},
                resumeAction: {},
                isMicrophoneMuted: previewsMutedRecorder,
                muteAction: {},
                notes: previewNotes,
                actions: LiveRecorderActions(
                    position: { previewMeters.microphone.snapshot.duration },
                    addMoment: { time in previewNotes.addMoment(at: time, title: "", note: nil) },
                    editMoment: { id, title, note in previewNotes.editMoment(id, title: title, note: note) },
                    removeMoment: { previewNotes.removeMoment($0) },
                    addSection: { time in previewNotes.addSection(at: time, title: "") },
                    renameSection: { id, title in previewNotes.renameSection(id, to: title) },
                    removeSection: { previewNotes.removeSection($0) },
                    rename: { _ in },
                    discard: {},
                    isFocused: isFocusMode,
                    toggleFocus: { isFocusMode.toggle() }
                ),
                stopAction: {}
            ))
        }
        #endif
        if microphone.phase == .recording || microphone.phase == .paused, let meter = microphone.meter {
            return AnyView(LiveRecorderView(
                title: microphone.activeTitle ?? "Nueva grabación",
                subtitle: liveSubtitle(startedAt: microphone.startedAt, sources: [.microphone]),
                tracks: [.microphone(
                    meter,
                    device: microphone.inputDisplayName,
                    choice: LiveMicrophoneChoice(devices: audioDevices.inputs, selectedUID: microphone.inputDeviceUID) { device in
                        microphone.switchInput(to: device)
                    }
                )],
                isPaused: microphone.phase == .paused,
                pauseAction: { microphone.pause() },
                resumeAction: { microphone.resume() },
                isMicrophoneMuted: microphone.isMuted,
                muteAction: microphone.canMute ? { microphone.toggleMute() } : nil,
                notes: microphone.notes,
                actions: LiveRecorderActions(
                    position: { microphone.recordingPosition },
                    addMoment: { microphone.addMoment(at: $0, title: "", note: nil) },
                    editMoment: { microphone.editMoment($0, title: $1, note: $2) },
                    removeMoment: { microphone.removeMoment($0) },
                    addSection: { microphone.addSection(at: $0, title: "") },
                    renameSection: { microphone.renameSection($0, to: $1) },
                    removeSection: { microphone.removeSection($0) },
                    rename: { microphone.renameActiveRecording(to: $0) },
                    discard: { Task { await microphone.discard() } },
                    isFocused: isFocusMode,
                    toggleFocus: { isFocusMode.toggle() }
                ),
                stopAction: { Task { await stopMicrophoneRecording() } }
            ))
        }
        guard systemAudio.isRecording else { return nil }
        // The Mac's audio above the line, your microphone below it.
        var tracks: [LiveRecorderTrack] = []
        if let meter = systemAudio.systemMeter {
            tracks.append(.system(meter))
        }
        if let meter = systemAudio.microphoneMeter {
            tracks.append(.microphone(
                meter,
                device: systemAudio.microphoneName,
                choice: LiveMicrophoneChoice(devices: audioDevices.inputs, selectedUID: systemAudio.microphoneDeviceUID) { device in
                    systemAudio.switchMicrophone(to: device)
                }
            ))
        }
        guard !tracks.isEmpty else { return nil }
        return AnyView(LiveRecorderView(
            title: systemAudio.activeTitle ?? "Nueva grabación",
            subtitle: liveSubtitle(
                startedAt: systemAudio.startedAt,
                sources: systemAudio.includesMicrophone ? [.microphone, .systemAudio] : [.systemAudio]
            ),
            tracks: tracks,
            isPaused: systemAudio.isPaused,
            warning: systemAudio.captureWarning,
            pauseAction: systemAudio.canPause ? { systemAudio.pause() } : nil,
            resumeAction: systemAudio.canResume ? { systemAudio.resume() } : nil,
            isMicrophoneMuted: systemAudio.isMicrophoneMuted,
            muteAction: systemAudio.canMuteMicrophone ? { systemAudio.toggleMicrophoneMute() } : nil,
            notes: systemAudio.notes,
            actions: LiveRecorderActions(
                position: { systemAudio.recordingPosition },
                addMoment: { systemAudio.addMoment(at: $0, title: "", note: nil) },
                editMoment: { systemAudio.editMoment($0, title: $1, note: $2) },
                removeMoment: { systemAudio.removeMoment($0) },
                addSection: { systemAudio.addSection(at: $0, title: "") },
                renameSection: { systemAudio.renameSection($0, to: $1) },
                removeSection: { systemAudio.removeSection($0) },
                rename: { systemAudio.renameActiveRecording(to: $0) },
                discard: { Task { await systemAudio.discard() } },
                isFocused: isFocusMode,
                toggleFocus: { isFocusMode.toggle() }
            ),
            stopAction: { Task { await stopSystemRecording() } }
        ))
    }

    private func liveSubtitle(startedAt: Date?, sources: Set<AudioSource>) -> String {
        let start = (startedAt ?? .now).formatted(.dateTime.day().month(.wide).hour().minute())
        return "\(start) · \(LibraryFormatting.source(sources))"
    }

    private var activeCaptureBanner: AnyView? {
        #if DEBUG
        if previewsRecordingBanner {
            return AnyView(activeRecordingPill(
                title: "Grabando",
                detail: "Tu voz y el audio del Mac se están guardando por separado.",
                duration: 15,
                stopAction: {}
            ))
        }
        #endif
        if microphone.phase != .idle && microphone.phase != .failed {
            return AnyView(microphoneStatusBar)
        } else if systemAudio.phase != .idle && systemAudio.phase != .failed {
            return AnyView(systemAudioStatusBar)
        } else if !microphone.recoveryIssues.isEmpty || !systemAudio.recoveryIssues.isEmpty {
            return AnyView(recoveryBanner)
        } else {
            return setupBanner
        }
    }

    private var captureMenuButton: some View {
        Button(action: presentRecordingSetup) {
            Label("Nueva grabación", systemImage: "record.circle")
        }
        .help("Nueva grabación (⌘N)")
        .disabled(microphone.isBusy || systemAudio.isBusy)
    }

    @ViewBuilder
    private var microphoneStatusBar: some View {
        switch microphone.phase {
        case .requestingPermission:
            transitionPill(
                title: "Esperando permiso para usar el micrófono",
                detail: "Responde al aviso de macOS para continuar."
            )
        case .preparing:
            transitionPill(
                title: "Preparando la grabación",
                detail: "Comprobando el micrófono y dejando listo el audio."
            )
        case .recording:
            activeRecordingPill(
                title: "Grabando",
                detail: microphone.inputDisplayName ?? "Micrófono del sistema",
                duration: microphone.elapsedTime,
                inputLevel: microphone.inputLevel,
                pauseAction: { microphone.pause() },
                showAction: { library.selection = nil },
                stopAction: {
                    Task { await stopMicrophoneRecording() }
                }
            )
        case .paused:
            activeRecordingPill(
                title: "Grabación en pausa",
                detail: "Reanuda cuando quieras continuar.",
                duration: microphone.elapsedTime,
                inputLevel: 0,
                resumeAction: { microphone.resume() },
                showAction: { library.selection = nil },
                stopAction: {
                    Task { await stopMicrophoneRecording() }
                }
            )
        case .finalizing:
            transitionPill(
                title: "Guardando la grabación",
                detail: "Terminando de guardar el audio en tu biblioteca."
            )
        case .idle, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var systemAudioStatusBar: some View {
        switch systemAudio.phase {
        case .requestingMicrophonePermission:
            transitionPill(
                title: "Esperando permiso para usar el micrófono",
                detail: "Lo necesitamos para incluir tu voz junto al audio del Mac."
            )
        case .selectingContent:
            transitionPill(
                title: "Preparando la grabación",
                detail: "Conectando con el audio del Mac.",
                cancelAction: { systemAudio.cancelContentSelection() }
            )
        case .preparing:
            transitionPill(
                title: "Preparando la grabación",
                detail: systemAudio.includesMicrophone
                    ? "Dejando listas tu voz y el audio del Mac."
                    : "Dejando listo el audio del Mac."
            )
        case .recording:
            activeRecordingPill(
                title: systemAudio.isPaused ? "Grabación en pausa" : "Grabando",
                detail: systemAudio.captureWarning ?? (systemAudio.isPaused
                    ? "Reanuda cuando quieras continuar."
                    : systemAudio.includesMicrophone
                        ? "Tu voz y el audio del Mac se están guardando por separado."
                        : "Todo lo que suena en el Mac se está guardando."),
                duration: systemAudio.elapsedTime,
                isWarning: systemAudio.captureWarning != nil,
                pauseAction: systemAudio.canPause ? { systemAudio.pause() } : nil,
                resumeAction: systemAudio.canResume ? { systemAudio.resume() } : nil,
                showAction: { library.selection = nil },
                stopAction: {
                    Task { await stopSystemRecording() }
                }
            )
        case .changingSelection:
            activeRecordingPill(
                title: "Grabando · elige otra fuente",
                detail: "La grabación continúa mientras eliges otro contenido.",
                duration: systemAudio.elapsedTime,
                showAction: { library.selection = nil },
                stopAction: {
                    Task { await stopSystemRecording() }
                }
            )
        case .finalizing:
            transitionPill(
                title: "Guardando la grabación",
                detail: systemAudio.includesMicrophone
                    ? "Organizando las pistas y preparando el audio."
                    : "Terminando de guardar el audio en tu biblioteca."
            )
        case .idle, .failed:
            EmptyView()
        }
    }

    @ViewBuilder
    private var recoveryBanner: some View {
        let total = microphone.recoveryIssues.count + systemAudio.recoveryIssues.count

        if total > 0 {
            GroupBox {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(RecoveryCopy.reviewTitle(total))
                            .font(.callout.weight(.semibold))
                        Text(RecoveryCopy.countDescription(total))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 16)

                    Button(RecoveryCopy.reviewAction) {
                        isRecoveryPresented = true
                    }
                    .controlSize(.small)
                    .help(String(localized: "Review, open, or discard interrupted capture files"))
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(RecoveryCopy.reviewTitle(total)). \(RecoveryCopy.reviewDetail(total)). \(RecoveryCopy.reviewAction)")
        }
    }

    private func activeRecordingPill(
        title: String,
        detail: String,
        duration: TimeInterval,
        inputLevel: Double? = nil,
        isWarning: Bool = false,
        pauseAction: (() -> Void)? = nil,
        resumeAction: (() -> Void)? = nil,
        showAction: (() -> Void)? = nil,
        stopAction: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.callout.weight(.semibold))
                        Text(LibraryFormatting.duration(duration))
                            .font(.callout.monospacedDigit())

                        if let inputLevel {
                            BardoInputLevelView(level: inputLevel)
                        }
                    }

                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(isWarning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                        .help(detail)
                }

                Spacer(minLength: 16)

                if let showAction {
                    // An icon keeps room for the title and time beside a selected
                    // conversation; the label still names it for VoiceOver.
                    Button(action: showAction) {
                        Label("Ver grabación", systemImage: "waveform")
                    }
                    .labelStyle(.iconOnly)
                    .help("Ver la grabación en curso")
                }

                if let pauseAction {
                    Button(action: pauseAction) {
                        Label(String(localized: "Pause"), systemImage: "pause.fill")
                    }
                    .help(String(localized: "Pause recording"))
                }

                if let resumeAction {
                    Button(action: resumeAction) {
                        Label(String(localized: "Resume"), systemImage: "play.fill")
                    }
                    .help(String(localized: "Resume recording"))
                }

                // A deep red keeps the white label above 4.5:1; the system red does not.
                Button(action: stopAction) {
                    Label("Finalizar", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(BardoColor.stopRecording)
                .help(String(localized: "Stop recording (⌘.)"))
        }
        .buttonBorderShape(.capsule)
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .bardoGlassCapsule()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(LibraryFormatting.duration(duration)). \(detail)")
    }

    private func transitionPill(
        title: String,
        detail: String,
        cancelAction: (() -> Void)? = nil
    ) -> some View {
        GroupBox {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if let cancelAction {
                    Button(String(localized: "Cancel"), role: .cancel, action: cancelAction)
                        .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func presentRecordingSetup() {
        guard !microphone.isBusy, !systemAudio.isBusy else { return }
        isRecordingSetupPresented = true
    }

    private func beginRecording(mode: BardoRecordingMode, title: String?) {
        switch mode {
        case .microphone:
            Task { await startMicrophoneRecording(title: title) }
        case .conversation:
            Task { await startSystemRecording(includeMicrophone: true, title: title) }
        case .systemAudio:
            Task { await startSystemRecording(includeMicrophone: false, title: title) }
        }
    }

    @MainActor
    private func startMicrophoneRecording(title: String?) async {
        warmTranscriptionForRecording()
        library.stopPlayback()
        await microphone.start(title: title)
    }

    @MainActor
    private func startSystemRecording(includeMicrophone: Bool, title: String?) async {
        warmTranscriptionForRecording()
        library.stopPlayback()
        await systemAudio.start(includeMicrophone: includeMicrophone, title: title)
    }

    /// Recordings reach the Library through each controller's publication callback,
    /// which also covers interruptions that kept audio and recovered captures.
    @MainActor
    private func stopMicrophoneRecording() async {
        warmTranscriptionForRecording()
        _ = await microphone.stop()
    }

    @MainActor
    private func stopSystemRecording() async {
        warmTranscriptionForRecording()
        _ = await systemAudio.stop()
    }

    @MainActor
    private func publishToLibrary(_ recording: Recording) async {
        await library.reload()
        library.selection = recording.id
        await library.preparePlaybackForSelection()
    }

    private var microphoneAlertTitle: String {
        switch microphone.permissionState {
        case .denied:
            return "Parlans no tiene acceso al micrófono"
        case .restricted:
            return "El micrófono no está disponible"
        default:
            return "No pudimos iniciar la grabación"
        }
    }
}

private enum RecoveryCopy {
    static let title = String(localized: "Interrupted recordings")
    static let close = String(localized: "Close")
    static let reviewDescription = String(localized: "Parlans found recordings that were interrupted before they could be saved. Recover them to add the audio captured until the interruption to your library, or move the ones you do not need to the Trash.")
    static let openInFinder = String(localized: "Open in Finder")
    static let moveToTrash = String(localized: "Move to Trash…")
    static let moveToTrashTitle = String(localized: "Move capture to the Trash?")
    static let moveToTrashAction = String(localized: "Move to Trash")
    static let moveAllToTrash = String(localized: "Move all to the Trash…")
    static let moveAllToTrashAction = String(localized: "Move All to Trash")
    static let cancel = String(localized: "Cancel")
    static let allClearTitle = String(localized: "All clear")
    static let allClearDescription = String(localized: "There are no incomplete captures waiting for review.")
    static let reviewAction = String(localized: "Review recordings…")
    static let recover = String(localized: "Recover")
    static let recoverAll = String(localized: "Recover All")
    static let recovering = String(localized: "Recovering…")
    static let recoverHelp = String(localized: "Add the audio captured before the interruption to your library")

    static func reviewTitle(_ count: Int) -> String {
        String.localizedStringWithFormat(
            String(localized: count == 1
                ? "1 interrupted recording needs review"
                : "%lld interrupted recordings need review"),
            count
        )
    }

    static func reviewDetail(_ count: Int) -> String {
        String(localized: count == 1
            ? "Parlans recovered it and it’s safe."
            : "Parlans recovered them and they’re safe.")
    }

    static func moveAllToTrashTitle(_ count: Int) -> String {
        String.localizedStringWithFormat(
            String(localized: count == 1 ? "Move 1 capture to the Trash?" : "Move %lld captures to the Trash?"),
            count
        )
    }

    static func moveAllToTrashMessage(_ count: Int) -> String {
        String.localizedStringWithFormat(
            String(localized: count == 1
                ? "This capture will be moved to the macOS Trash. You can recover it later if needed."
                : "These %lld captures will be moved to the macOS Trash. You can recover them later if needed."),
            count
        )
    }

    static func countDescription(_ count: Int) -> String {
        if count == 1 {
            return String(localized: "1 interrupted capture is safe in Parlans")
        }
        return String.localizedStringWithFormat(
            String(localized: "%lld interrupted captures are safe in Parlans"),
            count
        )
    }

    static func sectionTitle(for source: RecoveryReviewView.Source) -> String {
        switch source {
        case .microphone:
            return String(localized: "Microphone capture")
        case .systemAudio:
            return String(localized: "System audio capture")
        }
    }

    static func technicalID(_ id: String) -> String {
        String.localizedStringWithFormat(String(localized: "Technical ID: %@"), id)
    }

    static func preservedMessage(for source: RecoveryReviewView.Source) -> String {
        switch source {
        case .microphone:
            return String(localized: "An incomplete microphone capture was preserved for recovery.")
        case .systemAudio:
            return String(localized: "An incomplete system-audio capture was preserved for recovery.")
        }
    }

    static func moveToTrashMessage(for source: RecoveryReviewView.Source) -> String {
        String.localizedStringWithFormat(
            String(localized: "%@ will be moved to the macOS Trash. You can recover it from there if needed."),
            sectionTitle(for: source)
        )
    }
}

private struct RecoveryReviewView: View {
    enum Source: Hashable {
        case microphone
        case systemAudio
    }

    private struct PendingDiscard: Identifiable {
        let issue: RecordingStoreIssue
        let source: Source

        var id: String { "\(source)-\(issue.id)" }
    }

    let microphoneIssues: [RecordingStoreIssue]
    let systemAudioIssues: [RecordingStoreIssue]
    let isRecovering: Bool
    let canRecover: Bool
    let openMicrophoneFolder: () -> Bool
    let openSystemAudioFolder: () -> Bool
    let recoverMicrophoneIssue: (RecordingStoreIssue) -> Void
    let recoverSystemAudioIssue: (RecordingStoreIssue) -> Void
    let recoverAllIssues: () -> Void
    let moveMicrophoneIssueToTrash: (RecordingStoreIssue) -> Void
    let moveSystemAudioIssueToTrash: (RecordingStoreIssue) -> Void
    let moveAllIssuesToTrash: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDiscard: PendingDiscard?
    @State private var isBulkDiscardConfirmationPresented = false

    #if DEBUG
    @ObserveInjection var forceRedraw
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(RecoveryCopy.title)
                .font(.title2.weight(.semibold))

            Text(RecoveryCopy.reviewDescription)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if microphoneIssues.isEmpty && systemAudioIssues.isEmpty {
                ContentUnavailableView {
                    Label(RecoveryCopy.allClearTitle, systemImage: "checkmark.circle")
                } description: {
                    Text(RecoveryCopy.allClearDescription)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        issueSection(
                            source: .microphone,
                            issues: microphoneIssues,
                            openFolder: openMicrophoneFolder
                        )
                        issueSection(
                            source: .systemAudio,
                            issues: systemAudioIssues,
                            openFolder: openSystemAudioFolder
                        )
                    }
                }
            }

            Divider()
            HStack(spacing: 12) {
                if actionableIssueCount > 0 {
                    Button(RecoveryCopy.moveAllToTrash) {
                        isBulkDiscardConfirmationPresented = true
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                    .disabled(isRecovering)
                }
                Spacer()
                if isRecovering {
                    ProgressView()
                        .controlSize(.small)
                    Text(RecoveryCopy.recovering)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if actionableIssueCount > 0 {
                    Button(RecoveryCopy.recoverAll, action: recoverAllIssues)
                        .bardoSecondaryAction()
                        .disabled(isRecovering || !canRecover)
                        .help(RecoveryCopy.recoverHelp)
                }
                Button(RecoveryCopy.close) { dismiss() }
                    .bardoPrimaryAction()
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(minWidth: 560, idealHeight: 360, maxHeight: 620)
        .alert(item: $pendingDiscard) { pending in
            Alert(
                title: Text(RecoveryCopy.moveToTrashTitle),
                message: Text(RecoveryCopy.moveToTrashMessage(for: pending.source)),
                primaryButton: .destructive(Text(RecoveryCopy.moveToTrashAction)) {
                    switch pending.source {
                    case .microphone:
                        moveMicrophoneIssueToTrash(pending.issue)
                    case .systemAudio:
                        moveSystemAudioIssueToTrash(pending.issue)
                    }
                },
                secondaryButton: .cancel(Text(RecoveryCopy.cancel))
            )
        }
        .confirmationDialog(
            RecoveryCopy.moveAllToTrashTitle(actionableIssueCount),
            isPresented: $isBulkDiscardConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button(RecoveryCopy.moveAllToTrashAction, role: .destructive) {
                moveAllIssuesToTrash()
            }
            Button(RecoveryCopy.cancel, role: .cancel) {}
        } message: {
            Text(RecoveryCopy.moveAllToTrashMessage(actionableIssueCount))
        }
        .enableInjection()
    }

    private var actionableIssueCount: Int {
        microphoneIssues.filter { $0.recordingID != nil }.count
            + systemAudioIssues.filter { $0.recordingID != nil }.count
    }

    @ViewBuilder
    private func issueSection(
        source: Source,
        issues: [RecordingStoreIssue],
        openFolder: @escaping () -> Bool
    ) -> some View {
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(RecoveryCopy.sectionTitle(for: source), systemImage: source == .microphone ? "mic" : "waveform")
                        .font(.headline)
                    Spacer()
                    Button(RecoveryCopy.openInFinder) { _ = openFolder() }
                        .bardoSecondaryAction()
                }
                VStack(spacing: 0) {
                    ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                        HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.entryName)
                                .font(.body.weight(.medium))
                            Text(RecoveryCopy.preservedMessage(for: source))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        if issue.recordingID != nil {
                            Button(RecoveryCopy.recover) {
                                switch source {
                                case .microphone:
                                    recoverMicrophoneIssue(issue)
                                case .systemAudio:
                                    recoverSystemAudioIssue(issue)
                                }
                            }
                            .bardoSecondaryAction()
                            .disabled(isRecovering || !canRecover)
                            .help(RecoveryCopy.recoverHelp)

                            Button(RecoveryCopy.moveToTrash) {
                                pendingDiscard = PendingDiscard(issue: issue, source: source)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .controlSize(.small)
                            .disabled(isRecovering)
                        }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)

                        if index < issues.count - 1 {
                            Divider()
                                .padding(.leading, 12)
                        }
                    }
                }

            }
        }
    }
}
