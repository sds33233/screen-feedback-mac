import Foundation

@main
struct HandoffTests {
    final class App {
        let regular: Bool
        var terminated = false
        init(regular: Bool = true) { self.regular = regular }
    }

    static func main() throws {
        let menu = App(), agent = App(regular: false), first = App(), second = App()
        var selection = ReturnSelection<App> { $0 !== menu && $0.regular && !$0.terminated }
        var requests: [App] = []
        func activate(_ app: App) -> Bool { requests.append(app); return true }
        var cases: [String] = []
        func check(_ ok: Bool, _ name: String) {
            precondition(ok, name)
            cases.append(name)
        }

        selection.observed(agent)
        selection.capture(menu)
        check(!selection.returnAfterCopy(foreground: menu, activate: activate), "no_app_is_guessed")
        check(requests.isEmpty, "accessories_and_self_are_ignored")

        selection.observed(first)
        selection.observed(agent)
        selection.capture(menu)
        check(selection.returnAfterCopy(foreground: menu, activate: activate), "restore_previous_regular_app")
        check(requests.count == 1 && requests.last === first, "only_recorded_instance_is_activated")
        check(!selection.returnAfterCopy(foreground: menu, activate: activate), "snapshot_consumed_once")

        selection.capture(second)
        selection.observed(first)
        check(selection.returnAfterCopy(foreground: agent, activate: activate), "resume_when_accessory_is_frontmost")
        check(requests.count == 2 && requests.last === second, "menu_snapshot_survives_late_notifications")
        selection.capture(second)
        check(selection.returnAfterCopy(foreground: first, activate: activate), "new_foreground_app_wins")
        check(requests.count == 2, "already_frontmost_app_needs_no_activation")

        selection.capture(second)
        selection.observed(first)
        second.terminated = true
        check(!selection.returnAfterCopy(foreground: menu, activate: activate), "closed_origin_never_replaced")
        check(requests.count == 2, "no_activation_on_closed_origin")
        selection.capture(first)
        check(!selection.returnAfterCopy(foreground: nil, activate: { _ in false }), "activation_failure_reported")
        selection.capture(first)
        selection.clear()
        selection.capture(nil)
        check(!selection.returnAfterCopy(foreground: menu, activate: activate), "clear_discards_session_state")

        print(String(data: try JSONSerialization.data(withJSONObject: [
            "ok": true, "count": cases.count, "cases": cases, "apps_activated": false, "clipboard_changed": false
        ], options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
    }
}
