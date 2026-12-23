#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

actor RecordingStore {
    static let manifestFileName = "manifest.json"
    static let audioDirectoryName = "audio"

    private let rootURL: URL

    init(rootURL: URL) {
        self.rootURL = rootURL
    }

    static func live() throws -> RecordingStore {
        RecordingStore(rootURL: try defaultLibraryURL())
    }

    static func defaultLibraryURL() throws -> URL {
        let applicationSupport = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        return applicationSupport
            .appendingPathComponent("Bardo", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
    }

    func save(_ recording: Recording) throws {
        let data = try encode(recording)
        let directoryURL = recordingDirectoryURL(for: recording.id)
        try ensureDirectoryExists(directoryURL)
        try atomicallyWrite(data, to: manifestURL(for: recording.id), in: directoryURL)
    }

    func update(_ recording: Recording) throws {
        guard FileManager.default.fileExists(atPath: manifestURL(for: recording.id).path) else {
            throw RecordingStoreError.recordingNotFound(recording.id)
        }
        try save(recording)
    }

    func importRecording(
        _ recording: Recording,
        audioAsset: AudioAsset,
        from sourceURL: URL,
        transferringOwnership: Bool = false
    ) throws {
        try importRecording(
            recording,
            audioFiles: [audioAsset.id: sourceURL],
            transferringOwnership: transferringOwnership
        )
    }

    /// Publishes a recording with its managed audio.
    ///
    /// With `transferringOwnership`, source files are moved instead of copied. Bardo uses
    /// this for its own capture staging, which lives on the same volume: publication is
    /// then instant and needs no extra disk space. If publication fails, moved files are
    /// returned to their original locations before the partial recording is removed.
    func importRecording(
        _ recording: Recording,
        audioFiles: [AudioAsset.ID: URL],
        transferringOwnership: Bool = false
    ) throws {
        let expectedIDs = Set(recording.audioAssets.map(\.id))
        let suppliedIDs = Set(audioFiles.keys)
        guard !expectedIDs.isEmpty, expectedIDs == suppliedIDs else {
            throw RecordingStoreError.audioAssetFileSetMismatch(
                recordingID: recording.id,
                expected: expectedIDs.count,
                supplied: suppliedIDs.count
            )
        }

        let data = try encode(recording)
        try ensureDirectoryExists(rootURL)

        let recordingDirectory = recordingDirectoryURL(for: recording.id)
        guard !FileManager.default.fileExists(atPath: recordingDirectory.path) else {
            throw RecordingStoreError.recordingAlreadyExists(recording.id)
        }

        // Moved sources and where they currently are, so a failure can return them.
        var transferred: [(source: URL, current: URL)] = []

        do {
            try ensureDirectoryExists(recordingDirectory)
            let audioDirectory = audioDirectoryURL(for: recording.id)
            try ensureDirectoryExists(audioDirectory)

            for asset in recording.audioAssets {
                guard let sourceURL = audioFiles[asset.id] else {
                    throw RecordingStoreError.audioAssetNotFound(
                        recordingID: recording.id,
                        audioAssetID: asset.id
                    )
                }

                let temporaryAudioURL = audioDirectory
                    .appendingPathComponent(".audio-\(asset.id.uuidString).tmp")
                let destinationAudioURL = managedAudioURL(
                    recordingID: recording.id,
                    asset: asset
                )

                do {
                    if transferringOwnership {
                        try FileManager.default.moveItem(at: sourceURL, to: temporaryAudioURL)
                        transferred.append((sourceURL, temporaryAudioURL))
                    } else {
                        try FileManager.default.copyItem(at: sourceURL, to: temporaryAudioURL)
                    }
                } catch {
                    throw RecordingStoreError.fileSystem(
                        operation: transferringOwnership ? "move managed audio" : "copy managed audio",
                        entry: sourceURL.lastPathComponent,
                        description: error.localizedDescription
                    )
                }
                DurableFile.restrictToOwner(temporaryAudioURL)

                try atomicallyMove(
                    from: temporaryAudioURL,
                    to: destinationAudioURL,
                    operation: "finalize managed audio"
                )
                if transferringOwnership, let index = transferred.lastIndex(where: { $0.current == temporaryAudioURL }) {
                    transferred[index].current = destinationAudioURL
                }
            }

            // All managed audio files are final before the manifest becomes visible.
            try atomicallyWrite(
                data,
                to: manifestURL(for: recording.id),
                in: recordingDirectory
            )
        } catch {
            var everySourceReturned = true
            for file in transferred.reversed() {
                do {
                    try FileManager.default.moveItem(at: file.current, to: file.source)
                } catch {
                    everySourceReturned = false
                }
            }
            // This directory was created exclusively for this failed publication. Removing
            // it cannot affect an existing recording; transferred sources were returned
            // above. If any could not be returned, keep the directory so no audio is lost:
            // `reclaimIncompletePublication` hands it back to recovery later.
            if everySourceReturned {
                try? FileManager.default.removeItem(at: recordingDirectory)
            }
            throw error
        }
    }

    /// Swaps tracks of a saved recording for new encodings of the same audio, as when
    /// compressing it. Keep the original files available until the manifest is saved.
    func replaceAudio(
        of recordingID: Recording.ID,
        with replacements: [(asset: AudioAsset, sourceURL: URL)]
    ) throws -> Recording {
        var recording = try read(id: recordingID)
        let audioDirectory = audioDirectoryURL(for: recordingID)
        let staging = audioDirectory.appendingPathComponent(".replacement-\(UUID().uuidString)", isDirectory: true)
        let manager = FileManager.default
        try ensureDirectoryExists(staging)
        var preserveBackups = false
        defer { if !preserveBackups { try? manager.removeItem(at: staging) } }

        var staged: [(index: Int, asset: AudioAsset, url: URL)] = []
        do {
            for (asset, sourceURL) in replacements {
                guard let index = recording.audioAssets.firstIndex(where: { $0.id == asset.id }) else {
                    throw RecordingStoreError.audioAssetNotFound(recordingID: recordingID, audioAssetID: asset.id)
                }
                let temporaryURL = staging.appendingPathComponent(asset.id.uuidString)
                try manager.copyItem(at: sourceURL, to: temporaryURL)
                DurableFile.restrictToOwner(temporaryURL)
                staged.append((index, asset, temporaryURL))
            }
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "copy replacement audio",
                entry: recordingID.uuidString,
                description: error.localizedDescription
            )
        }

        var published: [(url: URL, backup: URL?)] = []
        var obsolete: [URL] = []
        do {
            for (index, asset, temporaryURL) in staged {
                let oldURL = managedAudioURL(recordingID: recordingID, asset: recording.audioAssets[index])
                let newURL = managedAudioURL(recordingID: recordingID, asset: asset)
                let backup: URL?
                if oldURL == newURL {
                    let path = staging.appendingPathComponent("\(asset.id.uuidString).backup")
                    do {
                        try manager.linkItem(at: oldURL, to: path)
                    } catch {
                        try manager.copyItem(at: oldURL, to: path)
                    }
                    backup = path
                } else {
                    backup = nil
                    obsolete.append(oldURL)
                }
                try atomicallyMove(from: temporaryURL, to: newURL, operation: "replace managed audio")
                published.append((newURL, backup))
                recording.audioAssets[index] = asset
            }
            try save(recording)
        } catch {
            for (url, backup) in published.reversed() {
                do {
                    if let backup {
                        try atomicallyMove(from: backup, to: url, operation: "restore original audio")
                    } else {
                        try manager.removeItem(at: url)
                    }
                } catch {
                    preserveBackups = true
                }
            }
            throw error
        }
        obsolete.forEach { try? manager.removeItem(at: $0) }
        return recording
    }

    /// Publish the unified file and manifest before removing any source tracks.
    func replaceAllAudio(
        of recordingID: Recording.ID,
        expectedAssetIDs: Set<AudioAsset.ID>,
        with asset: AudioAsset,
        from source: URL
    ) throws -> Recording {
        var recording = try read(id: recordingID)
        let originals = recording.audioAssets
        guard Set(originals.map(\.id)) == expectedAssetIDs, !expectedAssetIDs.contains(asset.id) else {
            throw RecordingStoreError.invalidManifest("Las pistas de la conversación cambiaron durante la compresión.")
        }
        let destination = managedAudioURL(recordingID: recordingID, asset: asset)
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(".audio-\(asset.id.uuidString).tmp")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: staged) }
        try manager.copyItem(at: source, to: staged)
        DurableFile.restrictToOwner(staged)
        try atomicallyMove(from: staged, to: destination, operation: "publish unified audio")
        do {
            recording.audioAssets = [asset]
            try save(recording)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
        for original in originals {
            try? manager.removeItem(at: managedAudioURL(recordingID: recordingID, asset: original))
        }
        return recording
    }

    /// Returns audio from a publication that never wrote its manifest (Bardo quit or
    /// crashed halfway) to the capture's staging directory, so recovery sees every source
    /// again. Returns true when an incomplete publication was reclaimed.
    @discardableResult
    func reclaimIncompletePublication(recordingID: Recording.ID, into stagingDirectory: URL) throws -> Bool {
        let directory = recordingDirectoryURL(for: recordingID)
        guard FileManager.default.fileExists(atPath: directory.path),
              !FileManager.default.fileExists(atPath: manifestURL(for: recordingID).path) else {
            return false
        }

        let audioDirectory = audioDirectoryURL(for: recordingID)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: audioDirectory,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []

        for entry in entries {
            let name = entry.lastPathComponent
            let assetName: String
            let fileExtension: String
            if name.hasPrefix(".audio-"), entry.pathExtension == "tmp" {
                assetName = String(name.dropFirst(".audio-".count).dropLast(".tmp".count))
                fileExtension = Self.detectedAudioExtension(of: entry)
            } else {
                assetName = entry.deletingPathExtension().lastPathComponent
                fileExtension = entry.pathExtension
            }
            guard UUID(uuidString: assetName) != nil, !fileExtension.isEmpty else { continue }

            let destination = stagingDirectory.appendingPathComponent("\(assetName).\(fileExtension)")
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try FileManager.default.moveItem(at: entry, to: destination)
        }

        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: audioDirectory.path)) ?? []
        if leftovers.isEmpty {
            try FileManager.default.removeItem(at: directory)
        }
        return true
    }

    /// Identifies a staged audio container from its header.
    private static func detectedAudioExtension(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "m4a" }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 12)) ?? Data()
        if header.starts(with: Data("caff".utf8)) { return "caf" }
        if header.starts(with: Data("RIFF".utf8)) { return "wav" }
        if header.starts(with: Data("FORM".utf8)) { return "aiff" }
        return "m4a"
    }

    func read(id: Recording.ID) throws -> Recording {
        let url = manifestURL(for: id)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RecordingStoreError.recordingNotFound(id)
        }

        do {
            let data = try Data(contentsOf: url)
            let recording = try decode(data)
            guard recording.id == id else {
                throw RecordingStoreError.identityMismatch(expected: id, actual: recording.id)
            }
            return recording
        } catch let error as RecordingStoreError {
            throw error
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "read",
                entry: id.uuidString,
                description: error.localizedDescription
            )
        }
    }

    func managedAudioURL(recordingID: Recording.ID, audioAssetID: AudioAsset.ID) throws -> URL {
        let recording = try read(id: recordingID)
        guard let asset = recording.audioAssets.first(where: { $0.id == audioAssetID }) else {
            throw RecordingStoreError.audioAssetNotFound(
                recordingID: recordingID,
                audioAssetID: audioAssetID
            )
        }

        let url = managedAudioURL(recordingID: recordingID, asset: asset)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw RecordingStoreError.managedAudioMissing(
                recordingID: recordingID,
                audioAssetID: audioAssetID
            )
        }
        return url
    }

    /// Whether anything, complete or not, already occupies this recording's folder.
    func recordingDirectoryExists(recordingID: Recording.ID) -> Bool {
        FileManager.default.fileExists(atPath: recordingDirectoryURL(for: recordingID).path)
    }

    func recordingDirectoryURL(recordingID: Recording.ID) throws -> URL {
        // UUIDs cannot introduce path traversal. Returning a path derived only from the
        // store root keeps Finder actions scoped to Bardo's managed library.
        rootURL.appendingPathComponent(recordingID.uuidString, isDirectory: true)
    }

    func loadLibrary() throws -> LibrarySnapshot {
        try ensureDirectoryExists(rootURL)
        // Recordings are private. Tighten folders created by earlier builds (0755).
        DurableFile.restrictToOwner(rootURL.deletingLastPathComponent(), permissions: DurableFile.privateDirectoryPermissions)

        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "list",
                entry: "library",
                description: error.localizedDescription
            )
        }

        var recordings: [Recording] = []
        var issues: [RecordingStoreIssue] = []

        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values: URLResourceValues
            do {
                values = try entry.resourceValues(forKeys: [.isDirectoryKey])
            } catch {
                issues.append(issue(
                    kind: .unreadableEntry,
                    recordingID: nil,
                    entryName: entry.lastPathComponent,
                    message: "A library entry could not be inspected and was left untouched."
                ))
                continue
            }

            guard values.isDirectory == true,
                  let id = UUID(uuidString: entry.lastPathComponent) else {
                issues.append(issue(
                    kind: .unexpectedEntry,
                    recordingID: nil,
                    entryName: entry.lastPathComponent,
                    message: "An unexpected library entry was preserved and ignored."
                ))
                continue
            }
            DurableFile.restrictToOwner(entry, permissions: DurableFile.privateDirectoryPermissions)

            issues.append(contentsOf: temporaryManifestArtifactIssues(in: entry, recordingID: id))
            issues.append(contentsOf: temporaryAudioArtifactIssues(in: entry, recordingID: id))

            let manifestURL = entry.appendingPathComponent(Self.manifestFileName)
            guard FileManager.default.fileExists(atPath: manifestURL.path) else {
                issues.append(issue(
                    kind: .missingManifest,
                    recordingID: id,
                    entryName: id.uuidString,
                    message: "Recording \(id.uuidString) has no complete manifest and was left untouched."
                ))
                continue
            }

            do {
                let data = try Data(contentsOf: manifestURL)
                let recording = try decode(data)
                guard recording.id == id else {
                    issues.append(issue(
                        kind: .identityMismatch,
                        recordingID: id,
                        entryName: id.uuidString,
                        message: "A recording manifest has a mismatched identity and was not loaded."
                    ))
                    continue
                }
                recordings.append(recording)
                issues.append(contentsOf: managedAudioIssues(for: recording))
            } catch RecordingStoreError.unsupportedSchemaVersion(let version) {
                issues.append(issue(
                    kind: .unsupportedSchemaVersion,
                    recordingID: id,
                    entryName: id.uuidString,
                    message: "Recording \(id.uuidString) uses unsupported manifest schema version \(version) and was preserved."
                ))
            } catch {
                issues.append(issue(
                    kind: .corruptManifest,
                    recordingID: id,
                    entryName: id.uuidString,
                    message: "Recording \(id.uuidString) has an unreadable or incomplete manifest and was preserved."
                ))
            }
        }

        recordings.sort {
            if $0.createdAt == $1.createdAt {
                return $0.id.uuidString < $1.id.uuidString
            }
            return $0.createdAt > $1.createdAt
        }

        return LibrarySnapshot(recordings: recordings, issues: issues)
    }

    func delete(id: Recording.ID) throws {
        let directoryURL = recordingDirectoryURL(for: id)
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            throw RecordingStoreError.recordingNotFound(id)
        }

        do {
            try FileManager.default.removeItem(at: directoryURL)
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "delete",
                entry: id.uuidString,
                description: error.localizedDescription
            )
        }
    }

    func moveToTrash(id: Recording.ID) throws {
        let directoryURL = recordingDirectoryURL(for: id)
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            throw RecordingStoreError.recordingNotFound(id)
        }

        do {
            try FileManager.default.trashItem(at: directoryURL, resultingItemURL: nil)
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "move recording to Trash",
                entry: id.uuidString,
                description: error.localizedDescription
            )
        }
    }

    /// The file or folder a Library issue refers to, inside the managed Library only.
    func itemURL(for issue: RecordingStoreIssue) -> URL? {
        // Names come from listing the Library; still refuse anything that could leave it.
        guard !issue.entryName.isEmpty,
              !issue.entryName.contains("/"),
              issue.entryName != ".",
              issue.entryName != ".." else {
            return nil
        }
        let url: URL
        switch issue.kind {
        case .missingManifest, .corruptManifest, .unsupportedSchemaVersion, .identityMismatch,
             .unexpectedEntry, .unreadableEntry:
            url = rootURL.appendingPathComponent(issue.entryName)
        case .temporaryArtifact:
            guard let recordingID = issue.recordingID else { return nil }
            url = recordingDirectoryURL(for: recordingID).appendingPathComponent(issue.entryName)
        case .temporaryAudioArtifact:
            guard let recordingID = issue.recordingID else { return nil }
            url = audioDirectoryURL(for: recordingID).appendingPathComponent(issue.entryName)
        case .missingAudioFile, .missingDerivedAudioFile:
            guard let recordingID = issue.recordingID else { return nil }
            url = recordingDirectoryURL(for: recordingID)
        }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Moves what a Library issue refers to into the macOS Trash, where it can be
    /// recovered. Only issues that cannot take a loadable conversation with them.
    func moveIssueItemToTrash(_ issue: RecordingStoreIssue) throws {
        guard issue.canMoveToTrash, let url = itemURL(for: issue) else {
            throw RecordingStoreError.fileSystem(
                operation: "move library item to Trash",
                entry: issue.entryName,
                description: "This item cannot be moved to the Trash from Parlans."
            )
        }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "move library item to Trash",
                entry: issue.entryName,
                description: error.localizedDescription
            )
        }
    }

    private func encode(_ recording: Recording) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(RecordingManifestV3(recording: recording))
    }

    private func decode(_ data: Data) throws -> Recording {
        let decoder = JSONDecoder()
        let header: RecordingManifestHeader
        do {
            header = try decoder.decode(RecordingManifestHeader.self, from: data)
        } catch {
            throw RecordingStoreError.invalidManifest(error.localizedDescription)
        }

        do {
            switch header.schemaVersion {
            case RecordingManifestV1.schemaVersion:
                return try decoder.decode(RecordingManifestV1.self, from: data).recording
            case RecordingManifestV2.currentSchemaVersion:
                return try decoder.decode(RecordingManifestV2.self, from: data).recording
            case RecordingManifestV3.currentSchemaVersion:
                return try decoder.decode(RecordingManifestV3.self, from: data).recording
            default:
                throw RecordingStoreError.unsupportedSchemaVersion(header.schemaVersion)
            }
        } catch let error as RecordingStoreError {
            throw error
        } catch {
            throw RecordingStoreError.invalidManifest(error.localizedDescription)
        }
    }

    private func recordingDirectoryURL(for id: Recording.ID) -> URL {
        rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func manifestURL(for id: Recording.ID) -> URL {
        recordingDirectoryURL(for: id).appendingPathComponent(Self.manifestFileName)
    }

    private func audioDirectoryURL(for id: Recording.ID) -> URL {
        recordingDirectoryURL(for: id)
            .appendingPathComponent(Self.audioDirectoryName, isDirectory: true)
    }

    private func managedAudioURL(recordingID: Recording.ID, asset: AudioAsset) -> URL {
        audioDirectoryURL(for: recordingID)
            .appendingPathComponent("\(asset.id.uuidString).\(asset.fileExtension)")
    }

    private func ensureDirectoryExists(_ url: URL) throws {
        do {
            try DurableFile.createPrivateDirectory(at: url)
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "create directory for",
                entry: url.lastPathComponent,
                description: error.localizedDescription
            )
        }
    }

    /// Flushes the manifest to disk before it replaces the previous one, so a power
    /// loss leaves either the old or the new manifest, never an empty file.
    private func atomicallyWrite(_ data: Data, to destinationURL: URL, in directoryURL: URL) throws {
        do {
            try DurableFile.write(data, to: destinationURL, temporaryPrefix: ".manifest")
        } catch {
            throw RecordingStoreError.fileSystem(
                operation: "atomically replace manifest",
                entry: destinationURL.lastPathComponent,
                description: error.localizedDescription
            )
        }
    }

    private func atomicallyMove(from sourceURL: URL, to destinationURL: URL, operation: String) throws {
        let result = sourceURL.path.withCString { sourcePath in
            destinationURL.path.withCString { destinationPath in
                rename(sourcePath, destinationPath)
            }
        }

        guard result == 0 else {
            let code = errno
            throw RecordingStoreError.fileSystem(
                operation: operation,
                entry: destinationURL.lastPathComponent,
                description: String(cString: strerror(code))
            )
        }
    }

    private func temporaryManifestArtifactIssues(in directoryURL: URL, recordingID: UUID) -> [RecordingStoreIssue] {
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []

        return entries
            .filter { $0.lastPathComponent.hasPrefix(".manifest-") && $0.pathExtension == "tmp" }
            .map { temporaryURL in
                issue(
                    kind: .temporaryArtifact,
                    recordingID: recordingID,
                    entryName: temporaryURL.lastPathComponent,
                    message: "An incomplete manifest write was detected for recording \(recordingID.uuidString) and was preserved."
                )
            }
    }

    private func temporaryAudioArtifactIssues(in recordingDirectoryURL: URL, recordingID: UUID) -> [RecordingStoreIssue] {
        let audioDirectory = recordingDirectoryURL
            .appendingPathComponent(Self.audioDirectoryName, isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: audioDirectory,
            includingPropertiesForKeys: nil,
            options: []
        )) ?? []

        return entries
            .filter { $0.lastPathComponent.hasPrefix(".audio-") && $0.pathExtension == "tmp" }
            .map { temporaryURL in
                issue(
                    kind: .temporaryAudioArtifact,
                    recordingID: recordingID,
                    entryName: temporaryURL.lastPathComponent,
                    message: "An incomplete audio publication was detected for recording \(recordingID.uuidString) and was preserved."
                )
            }
    }

    private func managedAudioIssues(for recording: Recording) -> [RecordingStoreIssue] {
        recording.audioAssets.compactMap { asset in
            let url = managedAudioURL(recordingID: recording.id, asset: asset)
            guard !FileManager.default.fileExists(atPath: url.path) else { return nil }

            if asset.role.isDerived {
                return issue(
                    kind: .missingDerivedAudioFile,
                    recordingID: recording.id,
                    entryName: asset.id.uuidString,
                    message: "A derived playback asset for \(recording.title) is missing. Original source audio was preserved."
                )
            }

            return issue(
                kind: .missingAudioFile,
                recordingID: recording.id,
                entryName: asset.id.uuidString,
                message: "Managed source audio for \(recording.title) is missing. Its manifest was preserved."
            )
        }
    }

    private func issue(
        kind: RecordingStoreIssue.Kind,
        recordingID: UUID?,
        entryName: String,
        message: String
    ) -> RecordingStoreIssue {
        RecordingStoreIssue(
            kind: kind,
            recordingID: recordingID,
            entryName: entryName,
            message: message
        )
    }
}
