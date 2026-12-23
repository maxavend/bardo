import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Bardo

final class TranscriptUXTests: XCTestCase {
    @MainActor
    func testClickingSecondWordMovesThePlayingAudioAndShowsHover() async throws {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: audio) }
        try AudioTestFixture.makeWAV(at: audio, sampleRate: 24_000, channelCount: 1, duration: 12)
        let playback = AudioPlaybackController()
        XCTAssertTrue(playback.load(url: audio))
        playback.setVolume(0)
        defer { playback.unload() }

        let segment = TranscriptSegment(startTime: 1, endTime: 7, text: "Primera segunda", words: [
            TranscriptWord(startTime: 1, endTime: 2, text: "Primera"),
            TranscriptWord(startTime: 6, endTime: 7, text: "segunda")
        ])
        let rendered = TranscriptPlaybackText.attributed(segments: [segment], position: nil, searchQuery: "", canSeek: true)
        let host = NSHostingView(rootView: SelectablePlaybackText(text: rendered, commands: []) { time in
            playback.play(from: time)
        }.frame(width: 340, height: 60, alignment: .topLeading))
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 340, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderFrontRegardless()
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        func findTextView(in view: NSView) -> SelectablePlaybackText.PlaybackTextView? {
            (view as? SelectablePlaybackText.PlaybackTextView) ?? view.subviews.lazy.compactMap(findTextView).first
        }
        let view = try XCTUnwrap(findTextView(in: host))
        let layout = try XCTUnwrap(view.layoutManager)
        let container = try XCTUnwrap(view.textContainer)
        let range = (rendered.string as NSString).range(of: "segunda")
        let glyphRange = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphRange, in: container)
        let location = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }

        view.mouseMoved(with: try event(.mouseMoved))
        XCTAssertEqual(layout.temporaryAttribute(.underlineStyle, atCharacterIndex: range.location, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertNil(layout.temporaryAttribute(.underlineStyle, atCharacterIndex: 0, effectiveRange: nil))

        XCTAssertTrue(playback.play())
        view.mouseDown(with: try event(.leftMouseDown))
        view.mouseUp(with: try event(.leftMouseUp))
        XCTAssertEqual(playback.position, 6, accuracy: 0.25)
        XCTAssertTrue(playback.isPlaying)
    }

    @MainActor
    func testTranscriptSearchAndEditedTextKeepPlaybackTargets() throws {
        let timed = TranscriptSegment(startTime: 2, endTime: 5, text: "Hola Figma.", words: [
            TranscriptWord(startTime: 2, endTime: 3, text: " Hola"),
            TranscriptWord(startTime: 4, endTime: 5, text: " figma.")
        ])
        let edited = TranscriptSegment(startTime: 8, endTime: 9, text: "Borrador", editedText: "Texto editado.")
        let untimed = TranscriptSegment(startTime: 12, endTime: 13, text: "Sin tiempos.")
        let text = TranscriptPlaybackText.attributed(
            segments: [timed, edited, untimed], position: nil, searchQuery: "figma", canSeek: true
        )
        XCTAssertEqual(text.string, "Hola Figma. Texto editado. Sin tiempos.")

        let coordinator = SelectablePlaybackText.Coordinator()
        var visited: [TimeInterval] = []
        coordinator.seek = { visited.append($0) }
        let view = NSTextView(usingTextLayoutManager: false)
        view.delegate = coordinator
        for word in ["Figma", "editado", "tiempos"] {
            let index = (text.string as NSString).range(of: word).location
            let link = try XCTUnwrap(text.attribute(.link, at: index, effectiveRange: nil))
            view.clicked(onLink: link, at: index)
        }
        XCTAssertEqual(visited, [4, 8, 12])
    }

    func testSetupCopyStaysSingleLineAndNonTechnical() {
        let forbiddenTerms = [
            "whisper", "speakerkit", "core ml", "model", "transcription",
            "diarization", "pyannote", "tokenizer"
        ]

        for copy in TranscriptionSetupCopy.allVisibleCopy {
            XCTAssertFalse(copy.contains("\n"), "Unexpected line break in: \(copy)")
            XCTAssertFalse(copy.contains("\r"), "Unexpected carriage return in: \(copy)")
            XCTAssertFalse(copy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            let normalized = copy.lowercased()
            for term in forbiddenTerms {
                XCTAssertFalse(normalized.contains(term), "Technical term '\(term)' in: \(copy)")
            }
        }
    }

    func testSetupCopyUsesPlainSpanishForTheFirstRun() {
        XCTAssertEqual(TranscriptionSetupCopy.title(for: .listening), "Preparando la transcripción")
        XCTAssertEqual(
            TranscriptionSetupCopy.detail(for: .listening),
            "Solo ocurre una vez. Después, Parlans transcribe sin conexión."
        )
        XCTAssertEqual(TranscriptionSetupCopy.cancelButton, "Pausar")
    }

    func testSetupKeepsOneHeadlineAndNamesEachStepUnderTheBar() {
        let activeStages: [TranscriptionSetupCopy.Stage] = [
            .checking, .listening, .settling, .meetingVoices, .welcomingVoices, .namingVoices
        ]
        XCTAssertEqual(Set(activeStages.map(TranscriptionSetupCopy.title(for:))).count, 1)
        XCTAssertEqual(TranscriptionSetupCopy.stageLabel(for: .listening), "Reconocimiento de voz")
        XCTAssertEqual(TranscriptionSetupCopy.stageLabel(for: .welcomingVoices), "Identificación de participantes")
    }

    func testSetupCopyNeverSpeaksAsWe() {
        for copy in TranscriptionSetupCopy.allVisibleCopy {
            let words = copy.lowercased().split { !$0.isLetter }
            for we in ["estamos", "pudimos", "nosotros", "volveremos", "aseguramos", "terminamos"] {
                XCTAssertFalse(words.contains(Substring(we)), "“\(copy)” speaks as “we”")
            }
        }
    }

    func testMergingGivesEverythingToOnePersonAndKeepsYouAsYou() {
        let you = Speaker(role: .localUser)
        let eloin = Speaker(name: "Eloín")
        let alsoEloin = Speaker()
        var said = [
            TranscriptSegment(startTime: 0, endTime: 1, text: "Hola"),
            TranscriptSegment(startTime: 1, endTime: 2, text: "Sí"),
            TranscriptSegment(startTime: 2, endTime: 3, text: "Yo")
        ]
        said[0].speakerID = eloin.id
        said[1].speakerID = alsoEloin.id
        said[2].speakerID = you.id
        let transcript = Transcript(
            recordingID: UUID(),
            speakers: [you, eloin, alsoEloin],
            segments: said,
            metadata: TranscriptMetadata(engine: "WhisperKit", engineVersion: "1", modelID: "test")
        )

        let merged = transcript.mergingSpeaker(eloin.id, into: alsoEloin.id)
        XCTAssertEqual(merged.speakers.map(\.id), [you.id, alsoEloin.id])
        XCTAssertEqual(merged.speakers[1].name, "Eloín", "The typed name is kept when the other has none")
        XCTAssertEqual(merged.segments.map(\.speakerID), [alsoEloin.id, alsoEloin.id, you.id])

        let intoOther = transcript.mergingSpeaker(you.id, into: eloin.id)
        XCTAssertEqual(intoOther.speakers.map(\.id), [you.id, alsoEloin.id], "You on the microphone always stay you")
        XCTAssertEqual(intoOther.segments[0].speakerID, you.id)
    }

    func testParticipantsGivenTheSameNameAreOfferedAsOne() {
        let first = Speaker(name: "Eloín")
        let second = Speaker()
        let third = Speaker(name: "Dani")
        let transcript = Transcript(
            recordingID: UUID(),
            speakers: [first, second, third],
            metadata: TranscriptMetadata(engine: "WhisperKit", engineVersion: "1", modelID: "test")
        )
        XCTAssertEqual(transcript.speakersSharingAName([second.id: " eloin "]), [[first.id, second.id]])
        XCTAssertEqual(transcript.speakersSharingAName([:]), [])
    }

    func testManualChangeFlagsDistinguishTextAndSpeakerNames() {
        let recordingID = UUID(uuidString: "00000000-0000-0000-0000-000000000700")!
        let speakerID = UUID(uuidString: "00000000-0000-0000-0000-000000000799")!
        let metadata = TranscriptMetadata(
            engine: "WhisperKit",
            engineVersion: "1.0.0",
            modelID: "test-model"
        )

        let untouched = Transcript(
            recordingID: recordingID,
            speakers: [Speaker(id: speakerID)],
            segments: [TranscriptSegment(startTime: 0, endTime: 1, text: "Original")],
            metadata: metadata
        )
        XCTAssertFalse(untouched.hasManualTextEdits)
        XCTAssertFalse(untouched.hasNamedSpeakers)
        XCTAssertFalse(untouched.hasManualChanges)

        let textEdited = Transcript(
            recordingID: recordingID,
            speakers: [Speaker(id: speakerID)],
            segments: [
                TranscriptSegment(
                    startTime: 0,
                    endTime: 1,
                    text: "Original",
                    editedText: "Corrected"
                )
            ],
            metadata: metadata
        )
        XCTAssertTrue(textEdited.hasManualTextEdits)
        XCTAssertFalse(textEdited.hasNamedSpeakers)
        XCTAssertTrue(textEdited.hasManualChanges)

        let named = Transcript(
            recordingID: recordingID,
            speakers: [Speaker(id: speakerID, name: "  Maxi  ")],
            segments: [TranscriptSegment(startTime: 0, endTime: 1, text: "Original")],
            metadata: metadata
        )
        XCTAssertFalse(named.hasManualTextEdits)
        XCTAssertTrue(named.hasNamedSpeakers)
        XCTAssertTrue(named.hasManualChanges)
    }

    func testTranscriptSegmentDecodesWithoutEditedTextAndUsesOriginalText() throws {
        let recordingID = UUID(uuidString: "00000000-0000-0000-0000-000000000701")!
        let segmentID = UUID(uuidString: "00000000-0000-0000-0000-000000000702")!
        let transcript = Transcript(
            recordingID: recordingID,
            languageCode: "en",
            segments: [
                TranscriptSegment(
                    id: segmentID,
                    startTime: 1,
                    endTime: 3,
                    text: "Original transcript"
                )
            ],
            metadata: TranscriptMetadata(
                engine: "WhisperKit",
                engineVersion: "1.0.0",
                modelID: "test-model",
                createdAt: Date(timeIntervalSince1970: 1_700_007_001)
            )
        )

        let encoder = JSONEncoder()
        let encoded = try encoder.encode(TranscriptDocumentV1(transcript: transcript))
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var transcriptJSON = try XCTUnwrap(document["transcript"] as? [String: Any])
        var segmentsJSON = try XCTUnwrap(transcriptJSON["segments"] as? [[String: Any]])
        segmentsJSON[0].removeValue(forKey: "editedText")
        transcriptJSON["segments"] = segmentsJSON
        document["transcript"] = transcriptJSON

        let legacyData = try JSONSerialization.data(withJSONObject: document)
        let decoded = try JSONDecoder().decode(TranscriptDocumentV1.self, from: legacyData).transcript

        XCTAssertEqual(decoded.segments.first?.text, "Original transcript")
        XCTAssertNil(decoded.segments.first?.editedText)
        XCTAssertEqual(decoded.segments.first?.displayText, "Original transcript")
        XCTAssertEqual(decoded.text, "Original transcript")
    }

    func testEditedTextRoundTripPreservesOriginalWordsAndTimingEvidence() async throws {
        let rootURL = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let recording = makeRecording(id: UUID(uuidString: "00000000-0000-0000-0000-000000000703")!)
        let recordingStore = RecordingStore(rootURL: rootURL)
        try await recordingStore.save(recording)

        let word = TranscriptWord(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000704")!,
            startTime: 4,
            endTime: 4.5,
            text: "teh",
            probability: 0.8
        )
        let originalSegment = TranscriptSegment(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000705")!,
            startTime: 4,
            endTime: 6,
            text: "teh original",
            words: [word],
            editedText: "the original"
        )
        let transcript = makeTranscript(recordingID: recording.id, segments: [originalSegment])

        let transcriptStore = TranscriptStore(rootURL: rootURL)
        try await transcriptStore.save(transcript)
        let reloadedValue = try await transcriptStore.read(recordingID: recording.id)
        let reloaded = try XCTUnwrap(reloadedValue)

        XCTAssertEqual(reloaded.segments[0].text, "teh original")
        XCTAssertEqual(reloaded.segments[0].editedText, "the original")
        XCTAssertEqual(reloaded.segments[0].displayText, "the original")
        XCTAssertEqual(reloaded.segments[0].words, [word])
        XCTAssertEqual(reloaded.segments[0].startTime, 4)
        XCTAssertEqual(reloaded.segments[0].endTime, 6)
        XCTAssertEqual(reloaded.text, "the original")
    }

    @MainActor
    func testSpeakerRenameAndSegmentEditPersistAcrossFreshViewModel() async throws {
        let rootURL = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let recordingID = UUID(uuidString: "00000000-0000-0000-0000-000000000706")!
        let speakerID = UUID(uuidString: "00000000-0000-0000-0000-000000000707")!
        let segmentID = UUID(uuidString: "00000000-0000-0000-0000-000000000708")!
        let recording = makeRecording(id: recordingID)
        let recordingStore = RecordingStore(rootURL: rootURL)
        try await recordingStore.save(recording)

        let transcript = Transcript(
            recordingID: recordingID,
            languageCode: "es",
            speakers: [Speaker(id: speakerID)],
            segments: [
                TranscriptSegment(
                    id: segmentID,
                    startTime: 10,
                    endTime: 14,
                    speakerID: speakerID,
                    text: "ola mundo",
                    words: [
                        TranscriptWord(startTime: 10, endTime: 10.4, text: "ola"),
                        TranscriptWord(startTime: 10.5, endTime: 11, text: "mundo")
                    ]
                )
            ],
            metadata: TranscriptMetadata(
                engine: "WhisperKit",
                engineVersion: "1.0.0",
                modelID: "test-model"
            ),
            diarizationMetadata: DiarizationMetadata(
                engine: "SpeakerKit",
                engineVersion: "1.0.0",
                modelID: "test-speakers"
            )
        )
        let transcriptStore = TranscriptStore(rootURL: rootURL)
        try await transcriptStore.save(transcript)

        let model = LibraryViewModel(
            store: RecordingStore(rootURL: rootURL),
            transcriptStore: TranscriptStore(rootURL: rootURL)
        )
        await model.reload()

        await model.renameSpeaker(speakerID, to: "  Maxi  ")
        await model.updateTranscriptSegment(segmentID, text: "  Hola mundo  ")

        XCTAssertEqual(model.transcript?.speakers.first?.name, "Maxi")
        XCTAssertEqual(model.transcript?.segments.first?.text, "ola mundo")
        XCTAssertEqual(model.transcript?.segments.first?.editedText, "Hola mundo")
        XCTAssertEqual(model.transcript?.segments.first?.words.count, 2)
        XCTAssertNil(model.transcriptEditErrorMessage)

        let restarted = LibraryViewModel(
            store: RecordingStore(rootURL: rootURL),
            transcriptStore: TranscriptStore(rootURL: rootURL)
        )
        await restarted.reload()

        XCTAssertEqual(restarted.transcript?.speakers.first?.name, "Maxi")
        XCTAssertEqual(restarted.transcript?.segments.first?.text, "ola mundo")
        XCTAssertEqual(restarted.transcript?.segments.first?.displayText, "Hola mundo")
        XCTAssertEqual(restarted.transcript?.segments.first?.words.count, 2)
    }

    @MainActor
    func testRestoringSegmentAndClearingSpeakerNameReturnsAutomaticState() async throws {
        let rootURL = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let recordingID = UUID(uuidString: "00000000-0000-0000-0000-000000000709")!
        let speakerID = UUID(uuidString: "00000000-0000-0000-0000-000000000710")!
        let segmentID = UUID(uuidString: "00000000-0000-0000-0000-000000000711")!
        let recording = makeRecording(id: recordingID)
        let recordingStore = RecordingStore(rootURL: rootURL)
        try await recordingStore.save(recording)

        let transcript = Transcript(
            recordingID: recordingID,
            speakers: [Speaker(id: speakerID, name: "Alice")],
            segments: [
                TranscriptSegment(
                    id: segmentID,
                    startTime: 0,
                    endTime: 2,
                    speakerID: speakerID,
                    text: "raw words",
                    editedText: "Correct words"
                )
            ],
            metadata: TranscriptMetadata(
                engine: "WhisperKit",
                engineVersion: "1.0.0",
                modelID: "test-model"
            )
        )
        let transcriptStore = TranscriptStore(rootURL: rootURL)
        try await transcriptStore.save(transcript)

        let model = LibraryViewModel(
            store: RecordingStore(rootURL: rootURL),
            transcriptStore: TranscriptStore(rootURL: rootURL)
        )
        await model.reload()
        await model.restoreOriginalTranscriptSegment(segmentID)
        await model.renameSpeaker(speakerID, to: "   ")

        let persistedStore = TranscriptStore(rootURL: rootURL)
        let persistedValue = try await persistedStore.read(recordingID: recordingID)
        let persisted = try XCTUnwrap(persistedValue)
        XCTAssertNil(persisted.segments.first?.editedText)
        XCTAssertEqual(persisted.segments.first?.displayText, "raw words")
        XCTAssertNil(persisted.speakers.first?.name)
    }

    @MainActor
    func testEmptySegmentEditIsRejectedWithoutChangingPersistedTranscript() async throws {
        let rootURL = makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: rootURL) }

        let recordingID = UUID(uuidString: "00000000-0000-0000-0000-000000000712")!
        let segmentID = UUID(uuidString: "00000000-0000-0000-0000-000000000713")!
        let recording = makeRecording(id: recordingID)
        let recordingStore = RecordingStore(rootURL: rootURL)
        try await recordingStore.save(recording)

        let transcript = makeTranscript(
            recordingID: recordingID,
            segments: [
                TranscriptSegment(
                    id: segmentID,
                    startTime: 0,
                    endTime: 1,
                    text: "Keep me"
                )
            ]
        )
        let transcriptStore = TranscriptStore(rootURL: rootURL)
        try await transcriptStore.save(transcript)

        let model = LibraryViewModel(
            store: RecordingStore(rootURL: rootURL),
            transcriptStore: TranscriptStore(rootURL: rootURL)
        )
        await model.reload()
        await model.updateTranscriptSegment(segmentID, text: "   \n  ")

        XCTAssertEqual(model.transcriptEditErrorMessage, "Transcript text cannot be empty.")
        XCTAssertEqual(model.transcript?.segments.first?.displayText, "Keep me")

        let persistedValue = try await transcriptStore.read(recordingID: recordingID)
        let persisted = try XCTUnwrap(persistedValue)
        XCTAssertNil(persisted.segments.first?.editedText)
        XCTAssertEqual(persisted.segments.first?.displayText, "Keep me")
    }

    private func makeRecording(id: Recording.ID) -> Recording {
        Recording(
            id: id,
            title: "Transcript UX fixture",
            createdAt: Date(timeIntervalSince1970: 1_700_007_000),
            duration: 30,
            sources: [.importedFile],
            processingState: .completed,
            audioAssets: []
        )
    }

    private func makeTranscript(
        recordingID: Recording.ID,
        segments: [TranscriptSegment]
    ) -> Transcript {
        Transcript(
            recordingID: recordingID,
            languageCode: "en",
            segments: segments,
            metadata: TranscriptMetadata(
                engine: "WhisperKit",
                engineVersion: "1.0.0",
                modelID: "test-model",
                createdAt: Date(timeIntervalSince1970: 1_700_007_002)
            )
        )
    }

    private func makeTemporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("BardoTranscriptUXTests-\(UUID().uuidString)", isDirectory: true)
    }
}

final class TranscriptParagraphingTests: XCTestCase {
    private func segment(_ text: String, at start: TimeInterval, length: TimeInterval = 2, speaker: Speaker.ID? = nil) -> TranscriptSegment {
        TranscriptSegment(startTime: start, endTime: start + length, speakerID: speaker, text: text)
    }

    func testShortBreathsDoNotLeaveLinesOfFiveWords() {
        // Five-word phrases with a three-second breath between each.
        let segments = (0..<8).map { segment("Una frase corta de cinco.", at: Double($0) * 5) }
        let paragraphs = TranscriptParagraphing.paragraphs(of: segments)
        XCTAssertLessThan(paragraphs.count, 4, "Breaths are joined until a paragraph has its minimum")
        XCTAssertTrue(paragraphs.dropLast().allSatisfy { group in
            group.reduce(0) { $0 + TranscriptParagraphing.wordCount($1.displayText) } >= TranscriptParagraphing.minimumWords
        })
    }

    func testAMonologueBecomesParagraphsAtSentenceEnds() {
        // Forty ten-word sentences with no pause at all.
        let segments = (0..<40).map { segment("Esta es una oración de diez palabras para leer bien.", at: Double($0) * 2) }
        let paragraphs = TranscriptParagraphing.paragraphs(of: segments)
        XCTAssertGreaterThan(paragraphs.count, 4, "No wall of text")
        for group in paragraphs {
            XCTAssertLessThanOrEqual(group.reduce(0) { $0 + TranscriptParagraphing.wordCount($1.displayText) }, TranscriptParagraphing.comfortableWords + 10)
        }
    }

    func testEveryTurnAndLongSilenceStartsAParagraph() {
        let you = UUID(), them = UUID()
        let segments = [
            segment("Hola.", at: 0, speaker: you),
            segment("Ya, ok.", at: 2.2, speaker: them),
            segment("Después de un rato.", at: 12, speaker: them)
        ]
        XCTAssertEqual(TranscriptParagraphing.paragraphs(of: segments).map(\.count), [1, 1, 1])
    }
}
