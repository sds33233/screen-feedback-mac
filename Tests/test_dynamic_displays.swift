import Foundation

// Selection regression checks for adding, removing, and reconnecting displays.
// These exercise the production resolver; native drawing/capture is tested separately.
@main struct DynamicDisplayTests {
    static func main() throws {
        var passed: [String] = []
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw NSError(domain: "DynamicDisplayTests", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
            passed.append(name)
        }
        let builtin = CaptureDisplay(id: 1, identifier: "builtin-uuid", name: "Laptop", isBuiltin: true, isMain: true)
        let hdmi = CaptureDisplay(id: 4, identifier: "hdmi-uuid", name: "HDMI", isBuiltin: false, isMain: false)
        let ipad = CaptureDisplay(id: 7, identifier: "ipad-uuid", name: "Sidecar Display (AirPlay)", isBuiltin: false, isMain: false)
        let fourth = CaptureDisplay(id: 8, identifier: "fourth-uuid", name: "HDMI", isBuiltin: false, isMain: false)
        let fifth = CaptureDisplay(id: 10, identifier: "fifth-uuid", name: "Sidecar Display (AirPlay)", isBuiltin: false, isMain: false)
        let chosenIPad = DisplaySelection(identifier: ipad.identifier, name: ipad.title)
        let chosenHDMI = DisplaySelection(identifier: hdmi.identifier, name: hdmi.title)
        let chosenMain = DisplaySelection(identifier: builtin.identifier, name: builtin.title)
        let all = [builtin, hdmi, ipad, fourth, fifth]

        try check(chosenIPad.resolve(in: [builtin, hdmi]) == nil, "not_connected_ipad_cannot_resolve")
        try check(chosenIPad.resolve(in: [builtin, hdmi, ipad]) == ipad, "new_third_screen_resolves_without_selection_recreation")
        try check(chosenHDMI.resolve(in: [builtin, hdmi, ipad]) == hdmi, "third_screen_does_not_steal_explicit_hdmi_selection")
        try check(chosenMain.resolve(in: all) == builtin, "adding_multiple_screens_preserves_explicit_main")
        try check(chosenIPad.resolve(in: all) == ipad, "five_screens_and_duplicate_names_preserve_ipad_identity")
        try check(chosenIPad.resolve(in: all.reversed()) == ipad, "enumeration_reorder_preserves_explicit_selection")
        try check(chosenIPad.resolve(in: [builtin, hdmi, fourth, fifth]) == nil, "removed_ipad_does_not_fall_back_to_other_same_named_screen")
        try check(chosenIPad.resolve(in: [builtin, ipad]) == ipad, "removing_unselected_hdmi_keeps_ipad_selected")

        let reconnected = CaptureDisplay(id: 29, identifier: ipad.identifier, name: "iPad", isBuiltin: false, isMain: false)
        try check(chosenIPad.resolve(in: [builtin, reconnected]) == reconnected, "reconnect_with_new_runtime_id_and_name_uses_stable_uuid")
        let changedIdentity = CaptureDisplay(id: 7, identifier: "new-ipad-identity", name: ipad.name, isBuiltin: false, isMain: false)
        try check(chosenIPad.resolve(in: [builtin, changedIdentity]) == nil, "reused_runtime_id_with_changed_uuid_requires_reselection")
        try check(DisplaySelection.automatic.resolve(in: [builtin, ipad]) == ipad, "automatic_accepts_sidecar_as_only_external_screen")
        try check(DisplaySelection.automatic.resolve(in: [builtin]) == builtin, "automatic_can_resolve_after_all_external_screens_removed")
        let suite = "ScreenFeedback.DynamicDisplayTest." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        chosenIPad.save(defaults: defaults)
        let persisted = DisplaySelection.load(defaults: UserDefaults(suiteName: suite)!)
        try check(persisted.resolve(in: all) == ipad && persisted.resolve(in: [builtin, reconnected]) == reconnected,
                  "persisted_ipad_selection_survives_reenumeration_and_reconnection")

        print(String(data: try JSONSerialization.data(withJSONObject: ["ok": true, "count": passed.count, "cases": passed,
            "scope": "Pure production display selection only; no claim of native capture, hardware hotplug, mirroring, or Apple Pencil input."],
            options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}
