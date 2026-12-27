import Foundation

@main struct RecordingCleanupTests {
    static func main() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("cleanup-test-" + UUID().uuidString, isDirectory: true)
        let location = try StorageLocation.choose(base.appendingPathComponent("recordings"))
        let root = URL(fileURLWithPath: location.directory)
        defer { try? files.removeItem(at: base) }
        var cases: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw StorageLocation.error("Cleanup test failed: " + name) }
            cases.append(name)
        }
        func json(_ value: [String: Any], to url: URL) throws {
            try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: url, options: .atomic)
        }
        func make(_ name: String, state: String = "stopped", processing: String? = "complete", in parent: URL? = nil) throws -> URL {
            let url = (parent ?? root).appendingPathComponent(name)
            try files.createDirectory(at: url.appendingPathComponent("recordings"), withIntermediateDirectories: true)
            try Data("only synthetic recording bytes".utf8).write(to: url.appendingPathComponent("recordings/part-001.mp4"))
            var input: [String: Any] = ["schema": "screen-feedback.unified.v1", "sessionId": UUID().uuidString,
                "state": state, "startTime": 1000.0, "endTime": 2000.0, "marks": [["ordinal": 1]], "recordingSegments": []]
            if state != "stopped" { input["activeRecordingSegment"] = ["path": "recordings/part-001.mp4", "startTime": 1000.0] }
            try json(input, to: url.appendingPathComponent("session-input.json"))
            if let processing { try json(["state": processing], to: url.appendingPathComponent("processing-status.json")) }
            return url
        }
        let eligible = try make("unified-complete")
        let protected = try make("unified-selected-report")
        _ = try make("unified-active", state: "recording")
        _ = try make("unified-paused", state: "paused")
        _ = try make("unified-processing", processing: "transcribing")
        let unknown = try make("unrelated-folder")
        let nested = try make("unified-nested", in: unknown)
        let external = try make("unified-outside", in: base)
        let outsideBytes = try Data(contentsOf: external.appendingPathComponent("recordings/part-001.mp4"))
        try files.createSymbolicLink(at: root.appendingPathComponent("unified-symlink"), withDestinationURL: external)
        let badManifest = try make("unified-manifest-link")
        try files.removeItem(at: badManifest.appendingPathComponent("session-input.json"))
        try files.createSymbolicLink(at: badManifest.appendingPathComponent("session-input.json"), withDestinationURL: external.appendingPathComponent("session-input.json"))
        let linkedChild = try make("unified-child-link")
        try files.createSymbolicLink(at: linkedChild.appendingPathComponent("linked-recording"), withDestinationURL: external)
        let service = RecordingCleanup(location: location, protectedDirectories: [protected.appendingPathComponent("feedback-report.md")])
        let initial = try service.list()
        try check(initial.entries.map(\.id) == [eligible.path], "only_recognized_direct_completed_session_is_listed")
        try check(initial.skippedProtected == 1, "selected_report_descendant_protects_whole_session")
        try check(initial.skippedUnfinished == 3, "recording_paused_and_transcribing_are_not_eligible")
        try check(initial.skippedInvalid == 3, "folder_manifest_and_child_symlinks_are_rejected")
        try check(!initial.entries.contains(where: { $0.url.path == nested.path || $0.url.path == unknown.path }), "unrelated_and_nested_directories_are_excluded")
        try check(initial.entries.first?.markCount == 1 && initial.entries.first!.byteCount > 29, "list_reports_mark_count_and_recursive_byte_size")
        try check(try Data(contentsOf: external.appendingPathComponent("recordings/part-001.mp4")) == outsideBytes, "inspection_never_changes_outside_files")

        let trashFolder = base.appendingPathComponent("test-trash")
        try files.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        var trashCalls: [URL] = []
        let mover = RecordingCleanup(location: location, protectedDirectories: [protected], trash: { url in
            trashCalls.append(url)
            try files.moveItem(at: url, to: trashFolder.appendingPathComponent(url.lastPathComponent))
        })
        let moved = mover.moveToTrash([initial.entries[0], initial.entries[0]])
        try check(moved.moved.map(\.path) == [eligible.path] && moved.failures.isEmpty && trashCalls.map(\.path) == [eligible.path], "selected_session_moves_once_and_duplicates_are_deduplicated")
        try check(!files.fileExists(atPath: eligible.path) && files.fileExists(atPath: trashFolder.appendingPathComponent("unified-complete/recordings/part-001.mp4").path), "move_preserves_recording_in_recoverable_destination")
        try check(moved.bytesMoved == initial.entries[0].byteCount, "summary_counts_only_successful_moved_bytes")

        let changed = try make("unified-changed")
        let changedEntry = try mover.list().entries.first { $0.url.path == changed.path }!
        try Data("a different recording".utf8).write(to: changed.appendingPathComponent("recordings/part-001.mp4"), options: .atomic)
        let rejectedChanged = mover.moveToTrash([changedEntry])
        try check(rejectedChanged.moved.isEmpty && rejectedChanged.failures.count == 1 && files.fileExists(atPath: changed.path), "revalidates_all_file_identities_before_trash")

        let newActive = try make("unified-became-active")
        let activeEntry = try mover.list().entries.first { $0.url.path == newActive.path }!
        var activeInput = try JSONSerialization.jsonObject(with: Data(contentsOf: newActive.appendingPathComponent("session-input.json"))) as! [String: Any]
        activeInput["state"] = "recording"
        try json(activeInput, to: newActive.appendingPathComponent("session-input.json"))
        try check(mover.moveToTrash([activeEntry]).failures.count == 1 && files.fileExists(atPath: newActive.path), "session_becoming_active_after_selection_is_rejected")

        let replaced = try make("unified-replaced")
        let replacedEntry = try mover.list().entries.first { $0.url.path == replaced.path }!
        let oldDirectory = base.appendingPathComponent("replaced-original")
        try files.moveItem(at: replaced, to: oldDirectory)
        try files.copyItem(at: oldDirectory, to: replaced)
        try check(mover.moveToTrash([replacedEntry]).failures.count == 1 && files.fileExists(atPath: replaced.path), "same_content_replacement_directory_is_rejected")

        let nowProtected = RecordingCleanup(location: location, protectedDirectories: [replaced], trash: { _ in throw StorageLocation.error("Must not call trash") })
        let currentReplaced = try mover.list().entries.first { $0.url.path == replaced.path }!
        try check(nowProtected.moveToTrash([currentReplaced]).failures.count == 1, "protection_is_rechecked_when_action_runs")

        let otherRoot = try StorageLocation.choose(base.appendingPathComponent("other-recordings"))
        _ = try make("unified-other-root", in: URL(fileURLWithPath: otherRoot.directory))
        let otherEntry = try RecordingCleanup(location: otherRoot).list().entries[0]
        try check(mover.moveToTrash([otherEntry]).failures.count == 1, "entry_from_other_root_cannot_be_moved")

        let rootLink = base.appendingPathComponent("linked-root")
        try files.createSymbolicLink(at: rootLink, withDestinationURL: root)
        let linkLocation = StorageLocation(directory: rootLink.path, volumePath: location.volumePath, volumeUUID: location.volumeUUID)
        var rootRejected = false
        do { _ = try RecordingCleanup(location: linkLocation).list() } catch { rootRejected = true }
        try check(rootRejected, "symlink_root_is_rejected")

        let wrongDisk = StorageLocation(directory: location.directory, volumePath: location.volumePath, volumeUUID: "wrong-disk")
        try check(RecordingCleanup(location: wrongDisk, trash: { _ in throw StorageLocation.error("Must not call trash") }).moveToTrash([currentReplaced]).failures.count == 1, "mounted_volume_identity_rechecked_before_trash")

        let fails = try make("unified-trash-error")
        let succeeds = try make("unified-trash-success")
        let select = try mover.list().entries.filter { [$0.url.path == fails.path, $0.url.path == succeeds.path].contains(true) }
        let partialMover = RecordingCleanup(location: location, trash: { url in
            if url.path == fails.path { throw StorageLocation.error("Trash unavailable") }
            try files.moveItem(at: url, to: trashFolder.appendingPathComponent(url.lastPathComponent))
        })
        let partial = partialMover.moveToTrash(select)
        try check(partial.moved.map(\.path) == [succeeds.path] && partial.failures.count == 1 && files.fileExists(atPath: fails.path), "trash_errors_are_reported_without_permanent_delete_fallback")
        try check(files.fileExists(atPath: root.path) && files.fileExists(atPath: protected.path) && files.fileExists(atPath: external.path), "root_protected_and_outside_records_remain")
        print(String(data: try JSONSerialization.data(withJSONObject: ["ok": true, "count": cases.count, "cases": cases,
            "scope": "Synthetic files only, temporary directory on a real volume, injected recoverable move; system Trash UI was not invoked."], options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}
