import AppKit

/// One in-memory menu invocation. Keep the actual running instance so a restart
/// or a reused process ID can never redirect the request to a different app.
struct ReturnSelection<App> {
    private let eligible: (App) -> Bool
    private var latest: App?
    private var origin: App?

    init(eligible: @escaping (App) -> Bool) { self.eligible = eligible }

    mutating func observed(_ app: App?) {
        if let app, eligible(app) { latest = app }
    }

    mutating func capture(_ foreground: App?) {
        observed(foreground)
        origin = latest.flatMap { eligible($0) ? $0 : nil }
    }

    mutating func returnAfterCopy(foreground: App?, activate: (App) -> Bool) -> Bool {
        defer { origin = nil }
        // A regular app already has focus. Leave that exact app and window alone.
        if let foreground, eligible(foreground) { return true }
        // Ignore late focus notifications while this menu was open. In particular,
        // don't fall back to another app if the original process has exited.
        guard let origin, eligible(origin) else { return false }
        return activate(origin)
    }

    mutating func clear() { latest = nil; origin = nil }
}

/// Called by the menu bar controller on the main thread. No history is persisted.
final class ReturnTarget {
    private var observer: NSObjectProtocol?
    private var selection = ReturnSelection<NSRunningApplication> { app in
        app != NSRunningApplication.current && app.activationPolicy == .regular && !app.isTerminated
    }

    func start() {
        guard observer == nil else { return }
        let workspace = NSWorkspace.shared
        observer = workspace.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            self?.selection.observed(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
        selection.observed(workspace.frontmostApplication)
    }

    func capture() {
        selection.capture(NSWorkspace.shared.frontmostApplication)
    }

    @discardableResult func returnAfterCopy() -> Bool {
        selection.returnAfterCopy(foreground: NSWorkspace.shared.frontmostApplication) { app in
            app.activate(options: [])
        }
    }

    func stop() {
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        selection.clear()
    }

    deinit { stop() }
}
