import Foundation

struct RecordingCleanupEntry: Identifiable {
    var id: String { url.path }
    let url: URL
    let sessionID: String
    let startedAt: Double
    let markCount: Int
    let byteCount: Int64
    fileprivate let manifest: Data
    fileprivate let fingerprint: [String: CleanupFileIdentity]
}

struct RecordingCleanupListing {
    var entries: [RecordingCleanupEntry] = []
    var skippedUnfinished = 0
    var skippedProtected = 0
    var skippedInvalid = 0
}

struct RecordingCleanupFailure {
    let url: URL
    let message: String
}

struct RecordingCleanupResult {
    var moved: [URL] = []
    var failures: [RecordingCleanupFailure] = []
    var bytesMoved: Int64 = 0
}

fileprivate struct CleanupFileIdentity: Equatable {
    let device: UInt64
    let inode: UInt64
    let byteCount: Int64
    let modifiedAt: Date
    let directory: Bool
}

/// Deletes nothing permanently. Only completed, recognized sessions directly inside the
/// configured folder are eligible, and every selected snapshot is rechecked.
struct RecordingCleanup {
    typealias Trash = (URL) throws -> Void
    let location: StorageLocation
    let protectedDirectories: [URL]
    private let trash: Trash
    private let files = FileManager.default

    init(location: StorageLocation, protectedDirectories: [URL] = [], trash: @escaping Trash = RecordingCleanup.systemTrash) {
        self.location = location
        self.protectedDirectories = protectedDirectories
        self.trash = trash
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "ScreenFeedback.Cleanup", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    static func systemTrash(_ url: URL) throws {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
    }

    private func validatedRoot() throws -> URL {
        try location.validate()
        let root = URL(fileURLWithPath: location.directory, isDirectory: true).standardizedFileURL
        guard root.path == root.resolvingSymlinksInPath().path else {
            throw Self.error(L("storage.link"))
        }
        return root
    }

    private func isProtected(_ candidate: URL) -> Bool {
        protectedDirectories.contains {
            let protected = $0.standardizedFileURL.resolvingSymlinksInPath().path
            return protected == candidate.path || protected.hasPrefix(candidate.path + "/")
        }
    }

    private func identity(_ url: URL) throws -> CleanupFileIdentity {
        let attributes = try files.attributesOfItem(atPath: url.path)
        let type = attributes[.type] as? FileAttributeType
        guard type == .typeDirectory || type == .typeRegular else {
            throw Self.error(L("cleanup.unsupported"))
        }
        guard let device = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let modifiedAt = attributes[.modificationDate] as? Date else {
            throw Self.error(L("cleanup.identity"))
        }
        return CleanupFileIdentity(device: device, inode: inode,
            byteCount: type == .typeRegular ? (attributes[.size] as? NSNumber)?.int64Value ?? 0 : 0,
            modifiedAt: modifiedAt, directory: type == .typeDirectory)
    }

    private func tree(_ directory: URL) throws -> (Int64, [String: CleanupFileIdentity]) {
        var fingerprint: [String: CleanupFileIdentity] = [:]
        var pending = [directory]
        var size: Int64 = 0
        while let path = pending.popLast() {
            guard fingerprint.count < 100_000 else { throw Self.error(L("cleanup.fileCount")) }
            let info = try identity(path)
            let relative = path == directory ? "." : String(path.path.dropFirst(directory.path.count + 1))
            fingerprint[relative] = info
            if info.directory {
                pending += try files.contentsOfDirectory(atPath: path.path).map { path.appendingPathComponent($0) }
            } else {
                let addition = size.addingReportingOverflow(info.byteCount)
                guard !addition.overflow else { throw Self.error(L("cleanup.size")) }
                size = addition.partialValue
            }
        }
        return (size, fingerprint)
    }

    private enum Inspection {
        case entry(RecordingCleanupEntry)
        case unfinished
        case protected
    }

    private func inspect(_ candidate: URL, root: URL) throws -> Inspection {
        let url = candidate.standardizedFileURL
        guard candidate.path == url.path,
              url.deletingLastPathComponent().path == root.path,
              url.lastPathComponent.hasPrefix("unified-"),
              url.lastPathComponent.count > "unified-".count,
              url.resolvingSymlinksInPath().path == url.path,
              try identity(url).directory else {
            throw Self.error(L("cleanup.scope"))
        }
        if isProtected(url) { return .protected }
        let manifestURL = url.appendingPathComponent("session-input.json")
        let manifestInfo = try identity(manifestURL)
        guard !manifestInfo.directory, manifestInfo.byteCount > 0, manifestInfo.byteCount <= 16 * 1024 * 1024 else {
            throw Self.error(L("cleanup.manifest"))
        }
        let data = try Data(contentsOf: manifestURL)
        guard let input = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              input["schema"] as? String == "screen-feedback.unified.v1",
              let sessionID = input["sessionId"] as? String, !sessionID.isEmpty,
              let startedAt = input["startTime"] as? Double, startedAt.isFinite, startedAt > 0,
              let marks = input["marks"] as? [Any] else {
            throw Self.error(L("cleanup.unrecognized"))
        }
        guard input["state"] as? String == "stopped", input["activeRecordingSegment"] == nil,
              let end = input["endTime"] as? Double, end.isFinite, end >= startedAt else { return .unfinished }
        let statusURL = url.appendingPathComponent("processing-status.json")
        if files.fileExists(atPath: statusURL.path) {
            let statusInfo = try identity(statusURL)
            guard !statusInfo.directory, statusInfo.byteCount <= 1024 * 1024,
                  let status = try JSONSerialization.jsonObject(with: Data(contentsOf: statusURL)) as? [String: Any],
                  let state = status["state"] as? String else { throw Self.error(L("cleanup.status")) }
            if !["complete", "error", "failed"].contains(state) { return .unfinished }
        }
        let (size, fingerprint) = try tree(url)
        return .entry(RecordingCleanupEntry(url: url, sessionID: sessionID, startedAt: startedAt,
            markCount: marks.count, byteCount: size, manifest: data, fingerprint: fingerprint))
    }

    func list() throws -> RecordingCleanupListing {
        let root = try validatedRoot()
        var listing = RecordingCleanupListing()
        // Build each immediate child using the same root spelling. URL enumeration
        // can expand /var to /private/var, which would fail the strict scope check.
        for name in try files.contentsOfDirectory(atPath: root.path) where name.hasPrefix("unified-") {
            let url = root.appendingPathComponent(name, isDirectory: true)
            do {
                switch try inspect(url, root: root) {
                case .entry(let entry): listing.entries.append(entry)
                case .unfinished: listing.skippedUnfinished += 1
                case .protected: listing.skippedProtected += 1
                }
            } catch { listing.skippedInvalid += 1 }
        }
        listing.entries.sort { $0.startedAt == $1.startedAt ? $0.id < $1.id : $0.startedAt > $1.startedAt }
        return listing
    }

    func moveToTrash(_ selected: [RecordingCleanupEntry]) -> RecordingCleanupResult {
        var result = RecordingCleanupResult()
        var seen = Set<String>()
        for selection in selected where seen.insert(selection.id).inserted {
            do {
                let root = try validatedRoot()
                guard case .entry(let current) = try inspect(selection.url, root: root),
                      current.sessionID == selection.sessionID,
                      current.manifest == selection.manifest,
                      current.fingerprint == selection.fingerprint else {
                    throw Self.error(L("cleanup.stale"))
                }
                try trash(current.url)
                result.moved.append(current.url)
                result.bytesMoved += current.byteCount
            } catch {
                result.failures.append(RecordingCleanupFailure(url: selection.url, message: error.localizedDescription))
            }
        }
        return result
    }
}
