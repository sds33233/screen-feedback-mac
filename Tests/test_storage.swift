import Foundation

@main struct StorageTests {
    static func main() throws {
        var cases: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw StorageLocation.error("Test failed: " + name) }; cases.append(name)
        }
        func rejected(_ name: String, _ body: () throws -> Void) throws {
            do { try body() } catch { cases.append(name); return }
            throw StorageLocation.error("Expected rejection: " + name)
        }
        let files = FileManager.default
        let base = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("storage-test-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: base) }
        let location = try StorageLocation.choose(base)
        try check(!location.volumePath.isEmpty && !location.volumeUUID.isEmpty, "real_volume")
        try check(try location.validate(requiredBytes: StorageLocation.startReserve) >= StorageLocation.startReserve,
                  "write_and_capacity")
        let config = base.appendingPathComponent("settings.json")
        try location.save(to: config)
        try check(try StorageLocation.load(from: config) == location, "custom_path_persists")
        let second = try StorageLocation.choose(base.appendingPathComponent("café/テスト folder"))
        try second.save(to: config)
        try check(try StorageLocation.load(from: config) == second, "change_destination_persists")
        let initial = try StorageLocation.load(from: base.appendingPathComponent("absent.json"))
        try check(initial.directory == StorageLocation.defaultDirectory && !initial.volumeUUID.isEmpty,
                  "fresh_install_defaults_to_movies")
        try Data("bad json".utf8).write(to: config)
        try rejected("invalid_config_no_fallback") { _ = try StorageLocation.load(from: config) }
        let absent = "/Volumes/ScreenFeedback-Unmounted-" + UUID().uuidString
        try rejected("missing_disk_no_local_creation") {
            _ = try StorageLocation(directory: absent + "/output", volumePath: absent, volumeUUID: "missing")
                .validate(createDirectory: true)
        }
        try rejected("missing_mount_not_local_storage") {
            _ = try StorageLocation.inspect(URL(fileURLWithPath: absent + "/output"))
        }
        try check(!files.fileExists(atPath: absent), "missing_mount_not_created")
        try rejected("different_disk_same_name_rejected") {
            _ = try StorageLocation(directory: location.directory, volumePath: location.volumePath, volumeUUID: "wrong-uuid").validate()
        }
        try rejected("changed_mount_path_rejected") {
            _ = try StorageLocation(directory: location.directory, volumePath: absent, volumeUUID: location.volumeUUID).validate()
        }
        try rejected("full_disk_rejected") {
            try StorageLocation.checkCapacity(100, required: StorageLocation.startReserve)
        }
        let symlink = base.appendingPathComponent("linked-folder")
        try files.createSymbolicLink(at: symlink, withDestinationURL: URL(fileURLWithPath: second.directory))
        try rejected("symlink_rejected") { _ = try StorageLocation.choose(symlink) }
        try rejected("symlink_ancestor_rejected") { _ = try StorageLocation.choose(symlink.appendingPathComponent("new")) }
        try check(!files.contentsOfDirectory(atPath: base.path).contains(where: { $0.hasPrefix(".write-check") }),
                  "probe_files_cleaned")
        print(String(data: try JSONSerialization.data(withJSONObject: ["ok": true, "cases": cases, "count": cases.count],
            options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}
