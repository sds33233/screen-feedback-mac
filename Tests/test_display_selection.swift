import Foundation

@main struct DisplaySelectionTests {
    static func main() throws {
        var passed: [String] = []
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw NSError(domain: "DisplayTests", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
            passed.append(name)
        }
        let main = CaptureDisplay(id: 1, identifier: "builtin-uuid", name: "Laptop", isBuiltin: true, isMain: true)
        let external = CaptureDisplay(id: 4, identifier: "hdmi-uuid", name: "HDMI", isBuiltin: false, isMain: false)
        let external2 = CaptureDisplay(id: 5, identifier: "second-uuid", name: "HDMI", isBuiltin: false, isMain: false)
        let selected = DisplaySelection(identifier: main.identifier, name: main.title)
        try check(DisplaySelection.automatic.resolve(in: [main, external]) == external, "automatic_prefers_external")
        try check(DisplaySelection.automatic.resolve(in: [main]) == main, "automatic_single_screen")
        try check(DisplaySelection.automatic.resolve(in: []) == nil, "no_displays")
        try check(selected.resolve(in: [main, external]) == main, "explicit_main_overrides_external")
        let ext = DisplaySelection(identifier: external.identifier, name: external.title)
        try check(ext.resolve(in: [main]) == nil, "missing_explicit_display_never_falls_back")
        try check(ext.resolve(in: [external2, external]) == external, "same_names_do_not_confuse_identity")
        let reconnected = CaptureDisplay(id: 9, identifier: external.identifier, name: external.name, isBuiltin: false, isMain: true)
        try check(ext.resolve(in: [main, reconnected]) == reconnected, "stable_uuid_survives_id_change")
        let suite = "ScreenFeedback.DisplayTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try check(DisplaySelection.load(defaults: defaults) == .automatic, "initial_default")
        DisplaySelection(identifier: DisplaySelection.automatic.identifier, name: "stale translation").save(defaults: defaults)
        try check(DisplaySelection.load(defaults: defaults).name == L("display.automatic"), "automatic_title_relocalized")
        selected.save(defaults: defaults)
        try check(DisplaySelection.load(defaults: UserDefaults(suiteName: suite)!) == selected, "selection_persists")
        ext.save(defaults: defaults)
        try check(DisplaySelection.load(defaults: defaults) == ext, "selection_changes")
        try check(main.title.contains(L("display.main")) && external.title.contains(L("display.secondary")), "roles_visible")
        print(String(data: try JSONSerialization.data(withJSONObject: ["ok": true, "count": passed.count, "cases": passed], options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}
