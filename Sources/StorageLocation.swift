import Foundation

struct StorageLocation: Codable, Equatable {
    var schema = "screen-feedback.storage.v1"
    let directory: String
    let volumePath: String
    let volumeUUID: String
    static var defaultDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Movies/Screen Feedback", isDirectory: true).path
    }
    static let startReserve: Int64 = 1_073_741_824
    static let stopReserve: Int64 = 536_870_912
    static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ScreenFeedbackMac/storage-location.json")
    }
    static func error(_ message: String) -> NSError {
        NSError(domain: "ScreenFeedback.Storage", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    static func load(from config: URL = configURL) throws -> StorageLocation {
        do {
            let location = try JSONDecoder().decode(Self.self, from: Data(contentsOf: config))
            guard location.schema == "screen-feedback.storage.v1", location.directory.hasPrefix("/"),
                  location.volumePath.hasPrefix("/"), !location.volumeUUID.isEmpty else {
                throw error(L("storage.settings"))
            }
            return location
        } catch CocoaError.fileReadNoSuchFile {
            // Only a fresh installation gets the default. A missing disk or unreadable
            // configuration must never redirect an existing recording to another disk.
            return try inspect(URL(fileURLWithPath: defaultDirectory, isDirectory: true)).0
        } catch {
            throw Self.error(L("storage.settings"))
        }
    }
    func save(to config: URL = configURL) throws {
        guard !volumeUUID.isEmpty else { throw Self.error(L("storage.unverified")) }
        try FileManager.default.createDirectory(at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: config, options: .atomic)
    }
    static func checkCapacity(_ free: Int64, required: Int64) throws {
        guard free >= required else { throw error(L("storage.full")) }
    }

    // Check the nearest existing ancestor before creating anything. Never synthesize
    // a local /Volumes/<name> directory when a removable disk has been disconnected.
    static func inspect(_ directory: URL, expectedVolumePath: String? = nil,
                        expectedUUID: String? = nil, requiredBytes: Int64 = 0) throws -> (StorageLocation, Int64) {
        let files = FileManager.default
        let target = directory.standardizedFileURL
        var parent = target
        while !files.fileExists(atPath: parent.path) {
            guard parent.path != "/" else { throw error(L("storage.missing")) }
            parent.deleteLastPathComponent()
        }
        guard parent.path == parent.resolvingSymlinksInPath().path else { throw error(L("storage.link")) }
        let values = try parent.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey,
                                                         .volumeIsLocalKey, .volumeIsReadOnlyKey])
        guard let volume = values.volume, values.volumeIsLocal == true,
              let uuid = values.volumeUUIDString, !uuid.isEmpty else {
            throw error(L("storage.unverified"))
        }
        let root = volume.standardizedFileURL.path
        if root == "/" && (target.path == "/Volumes" || target.path.hasPrefix("/Volumes/")) {
            throw error(L("storage.missing"))
        }
        if let expectedVolumePath, root != URL(fileURLWithPath: expectedVolumePath).standardizedFileURL.path {
            throw error(L("storage.missing"))
        }
        if let expectedUUID, !expectedUUID.isEmpty, expectedUUID.caseInsensitiveCompare(uuid) != .orderedSame {
            throw error(L("storage.changed"))
        }
        guard values.volumeIsReadOnly != true else { throw error(L("storage.readOnly")) }
        let attributes = try files.attributesOfFileSystem(forPath: parent.path)
        guard let available = (attributes[.systemFreeSize] as? NSNumber)?.int64Value else {
            throw error(L("storage.capacity"))
        }
        try checkCapacity(available, required: requiredBytes)
        return (StorageLocation(directory: target.path, volumePath: root, volumeUUID: uuid), available)
    }

    @discardableResult func validate(requiredBytes: Int64 = 0, createDirectory: Bool = false) throws -> Int64 {
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        let files = FileManager.default
        let (_, available) = try Self.inspect(folder, expectedVolumePath: volumePath,
                                            expectedUUID: volumeUUID, requiredBytes: requiredBytes)
        if createDirectory && !files.fileExists(atPath: folder.path) {
            var missing = [URL]()
            var ancestor = folder
            while !files.fileExists(atPath: ancestor.path) {
                guard ancestor.path != volumePath, ancestor.path != "/" else { throw Self.error(L("storage.missing")) }
                missing.append(ancestor)
                ancestor.deleteLastPathComponent()
            }
            for component in missing.reversed() {
                try files.createDirectory(at: component, withIntermediateDirectories: false)
            }
            _ = try Self.inspect(folder, expectedVolumePath: volumePath, expectedUUID: volumeUUID, requiredBytes: requiredBytes)
        }
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Self.error(L("storage.missingFolder"))
        }
        guard files.isWritableFile(atPath: folder.path) else { throw Self.error(L("storage.notWritable")) }
        if createDirectory {
            let probe = folder.appendingPathComponent(".write-check-" + UUID().uuidString)
            try Data("screen-feedback".utf8).write(to: probe, options: .withoutOverwriting)
            try files.removeItem(at: probe)
        }
        return available
    }
    static func choose(_ url: URL) throws -> StorageLocation {
        let (location, _) = try inspect(url, requiredBytes: startReserve)
        try location.validate(requiredBytes: startReserve, createDirectory: true)
        return location
    }
}
