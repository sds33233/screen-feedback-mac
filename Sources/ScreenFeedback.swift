import AppKit
import AVFoundation
import ScreenCaptureKit
import Carbon
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import ColorSync

private let taskFiles = FileManager.default
private let userHome = taskFiles.homeDirectoryForCurrentUser
private func nowMS() -> Double { Date().timeIntervalSince1970 * 1000 }
private func writeJSON(_ value: [String: Any], to url: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: url, options: .atomic)
}
private func appError(_ text: String) -> NSError { NSError(domain: "ScreenFeedback", code: 1, userInfo: [NSLocalizedDescriptionKey: text]) }
private struct FeedbackShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String
    static let activationDefault = FeedbackShortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | optionKey), keyLabel: "F")
    static let escape = FeedbackShortcut(keyCode: UInt32(kVK_Escape), modifiers: 0, keyLabel: "Esc")
    static let space = FeedbackShortcut(keyCode: UInt32(kVK_Space), modifiers: 0, keyLabel: L("space"))
    private static let functionKeys: Set<UInt32> = [UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4), UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8), UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12), UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16), UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20)]
    private static let modifierKeys: Set<UInt32> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]
    var label: String {
        var result = ""
        for (flag, symbol) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] where modifiers & UInt32(flag) != 0 { result += symbol }
        if keyCode == UInt32(kVK_Space) { return result + L("space") }
        if keyCode == UInt32(kVK_ForwardDelete) { return result + L("forwardDelete") }
        return result + keyLabel
    }
    var isSingleKey: Bool { modifiers == 0 && keyCode <= 127 && !Self.modifierKeys.contains(keyCode) && !keyLabel.isEmpty }
    var isValidActivation: Bool {
        let allowed = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        return keyCode <= 127 && !Self.modifierKeys.contains(keyCode) && !keyLabel.isEmpty && modifiers & ~allowed == 0 && (modifiers & UInt32(controlKey | optionKey | cmdKey) != 0 || Self.functionKeys.contains(keyCode))
    }
    func sameBinding(as other: FeedbackShortcut) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }
    static func from(_ event: NSEvent) -> FeedbackShortcut {
        var modifiers: UInt32 = 0
        for (flag, carbon) in [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)] where event.modifierFlags.contains(flag) { modifiers |= UInt32(carbon) }
        let specials: [UInt16: String] = [UInt16(kVK_Escape): "Esc", UInt16(kVK_Space): L("space"), UInt16(kVK_Return): "Return", UInt16(kVK_Tab): "Tab", UInt16(kVK_Delete): "Delete", UInt16(kVK_ForwardDelete): L("forwardDelete"), UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→", UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓"]
        let functionCodes = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        let functionLabel = functionCodes.firstIndex(of: Int(event.keyCode)).map { "F\($0 + 1)" }
        let label = specials[event.keyCode] ?? functionLabel ?? event.charactersIgnoringModifiers?.uppercased() ?? ""
        return FeedbackShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyLabel: label)
    }
    static func load(_ key: String, fallback: FeedbackShortcut, singleKey: Bool, defaults: UserDefaults = .standard) -> FeedbackShortcut {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(FeedbackShortcut.self, from: data), singleKey ? value.isSingleKey : value.isValidActivation else { return fallback }
        return value
    }
    func store(_ key: String, defaults: UserDefaults = .standard) { if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) } }
}

private final class ShortcutRecorderView: NSView {
    var shortcut: FeedbackShortcut { didSet { caption.stringValue = shortcut.label; setAccessibilityValue(shortcut.label) } }
    let singleKey: Bool
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.45; setAccessibilityEnabled(isEnabled) } }
    private let caption = NSTextField(labelWithString: "")
    init(shortcut: FeedbackShortcut, singleKey: Bool, frame: NSRect) {
        self.shortcut = shortcut; self.singleKey = singleKey
        super.init(frame: frame)
        wantsLayer = true; layer?.cornerRadius = 7; layer?.borderWidth = 1; layer?.borderColor = NSColor.separatorColor.cgColor; layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        caption.frame = bounds.insetBy(dx: 10, dy: 8); caption.autoresizingMask = [.width, .height]; caption.alignment = .center; caption.font = .systemFont(ofSize: 14, weight: .semibold); caption.stringValue = shortcut.label
        addSubview(caption)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(singleKey ? L("recordExit") : L("recordStart"))
        setAccessibilityValue(shortcut.label)
        caption.setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
    override var acceptsFirstResponder: Bool { isEnabled }
    private func beginRecordingKey() { guard isEnabled else { return }; window?.makeFirstResponder(self); caption.stringValue = L("pressKey") }
    override func mouseDown(with event: NSEvent) { beginRecordingKey() }
    override func accessibilityPerformPress() -> Bool { guard isEnabled else { return false }; beginRecordingKey(); return true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, isEnabled else { return false }
        keyDown(with: event); return true
    }
    override func keyDown(with event: NSEvent) {
        guard isEnabled, !event.isARepeat else { return }
        let candidate = FeedbackShortcut.from(event)
        guard singleKey ? candidate.isSingleKey : candidate.isValidActivation else {
            caption.stringValue = singleKey ? L("singleKey") : L("modifierKey")
            return
        }
        shortcut = candidate
    }
}

private final class DrawingView: NSView {
    var paths: [NSBezierPath] = []
    var vectors: [[[String: Double]]] = []
    var acceptingInput = true
    var exitShortcut = FeedbackShortcut.escape
    var saveAndExit: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.01).setFill()
        bounds.fill()
        NSColor.systemRed.setStroke()
        for path in paths { path.stroke() }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) {
        guard acceptingInput else { return }
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let path = NSBezierPath()
        path.lineWidth = 5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: point)
        path.line(to: NSPoint(x: point.x + 0.1, y: point.y + 0.1))
        paths.append(path)
        vectors.append([["x": point.x, "y": point.y]])
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard acceptingInput, let path = paths.last else { return }
        let point = convert(event.locationInWindow, from: nil)
        path.line(to: point)
        vectors[vectors.count - 1].append(["x": point.x, "y": point.y])
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { mouseDragged(with: event) }
    override func keyDown(with event: NSEvent) {
        guard acceptingInput, !event.isARepeat else { return }
        if FeedbackShortcut.from(event).sameBinding(as: exitShortcut) {
            acceptingInput = false
            saveAndExit?()
        }
    }
    func clear() { paths.removeAll(); vectors.removeAll(); needsDisplay = true }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class FlippedPanelView: NSView {
    override var isFlipped: Bool { true }
}

private enum Phase { case idle, preparing, starting, recording, savingMark, pausing, paused, stopping, processing, ready, failed }
private typealias StopReason = RecordingCompletion.Reason
private struct SavedReport {
    let url: URL
    let startedAt: Double
    let count: Int
    let warning: String
}

final class ScreenFeedbackApp: NSObject, NSApplicationDelegate, NSPopoverDelegate, SCStreamDelegate, SCRecordingOutputDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var stateLabel: NSTextField!
    private var messageLabel: NSTextField!
    private var resultLabel: NSTextField!
    private var primaryButton: NSButton!
    private var pauseButton: NSButton!
    private var finishButton: NSButton!
    private var recordingControls: NSStackView!
    private var resultSection: NSStackView!
    private var contentStack: NSStackView!
    private var handoffButton: NSButton!
    private let returnTarget = ReturnTarget()
    private var copyOnlyButton: NSButton!
    private var languagePicker: NSPopUpButton!
    private var speechPicker: NSPopUpButton!
    private var runtimeNotice: NSTextField!
    private var scroll: NSScrollView!
    private let panelWidth: CGFloat = 446
    private var destinationLabel: NSTextField!
    private var previewButton: NSButton!
    private var videoButton: NSButton!
    private var historyButton: NSButton!
    private var keyHint: NSTextField!
    private var shortcutSettingsButton: NSButton!
    private var storageLabel: NSTextField!
    private var storageButton: NSButton!
    private var cleanupButton: NSButton!
    private var isEditingCleanup = false
    private var isEditingStorage = false
    private var sessionStorage: StorageLocation?
    private var lastStorageCheck = Date.distantPast
    private var storagePauseMessage: String?
    private var screenPicker: NSPopUpButton!
    private var screenChoices: [CaptureDisplay] = []
    private var preferredScreen = DisplaySelection.load()
    private var sessionDisplayIdentifier = ""
    private var captureFrame = NSRect.zero
    private var capturePixelSize = CGSize.zero
    private var activationShortcut = FeedbackShortcut.load("activationShortcut", fallback: .activationDefault, singleKey: false)
    private var drawingExitShortcut = FeedbackShortcut.load("drawingExitShortcut", fallback: .escape, singleKey: true)
    private var isEditingShortcuts = false
    private var settingsExitPicker: NSPopUpButton?
    private var settingsExitRecorder: ShortcutRecorderView?
    private var overlay: OverlayWindow?
    private var drawingView: DrawingView?
    private var phase: Phase = .idle
    private var isDrawing = false
    private var activeScreen: NSScreen?
    private var displayID: CGDirectDisplayID = 0
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var pendingStopReason: StopReason?
    private var sessionDirectory: URL?
    private var sessionID = ""
    private var sessionStartTime = 0.0
    private var sessionEndTime = 0.0
    private var segmentStartTime = 0.0
    private var segmentEndTime = 0.0
    private var captureRequestedAt = 0.0
    private var segmentPath = ""
    private var segments: [[String: Any]] = []
    private var markStartedAt = 0.0
    private var marks: [[String: Any]] = []
    private var selectedReport: SavedReport?
    private var historicalReport: SavedReport?
    private var timer: Timer?
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?
    private var processingProcess: Process?
    private var stopTimeout: DispatchWorkItem?
    private var quittingAfterStop = false
    private var canRetryProcessing = false
    private var autoCopyOnReady = false
    private var stickyMessage = L("welcome")
    private var segmentGeneration = UUID()
    private var segmentCompletion = RecordingCompletion()
    private var streamStoppedExternally = false
    private var streamStopRequested = false
    private var sessionWarnings: [String] = []

    private func text(_ value: String, size: CGFloat = 13, bold: Bool = false, color: NSColor = .labelColor) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: value)
        field.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        field.textColor = color
        field.preferredMaxLayoutWidth = panelWidth - 46
        field.maximumNumberOfLines = 0
        field.setContentCompressionResistancePriority(.required, for: .vertical)
        return field
    }
    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.bezelStyle = .rounded
        control.controlSize = .large
        control.font = .systemFont(ofSize: primary ? 16 : 13, weight: .semibold)
        control.heightAnchor.constraint(equalToConstant: primary ? 40 : 32).isActive = true
        if primary { control.bezelColor = .systemBlue; control.contentTintColor = .white }
        return control
    }
    private func row(_ controls: [NSView]) -> NSStackView {
        let stack = NSStackView(views: controls)
        stack.orientation = .horizontal; stack.spacing = 8; stack.distribution = .fillEqually
        return stack
    }
    private func externalScreen() -> NSScreen? {
        let all = NSScreen.screens.filter { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(id.uint32Value) == 0
        }
        return all.first
    }
    private func availableDisplays() -> [(screen: NSScreen, info: CaptureDisplay)] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
            let identifier = CFUUIDCreateString(nil, uuid) as String
            return (screen, CaptureDisplay(id: number.uint32Value, identifier: identifier, name: screen.localizedName, isBuiltin: CGDisplayIsBuiltin(number.uint32Value) != 0, isMain: CGDisplayIsMain(number.uint32Value) != 0))
        }
    }
    private func refreshScreenPicker() {
        guard screenPicker != nil else { return }
        let choices = availableDisplays().map(\.info)
        if screenChoices != choices || screenPicker.numberOfItems == 0 {
            screenChoices = choices; screenPicker.removeAllItems()
            screenPicker.addItem(withTitle: DisplaySelection.automatic.name)
            screenPicker.lastItem?.representedObject = DisplaySelection.automatic.identifier
            for (index, choice) in choices.enumerated() {
                let repeated = choices.filter { $0.title == choice.title }.count > 1
                screenPicker.addItem(withTitle: choice.title + (repeated ? " · \(index + 1)" : ""))
                screenPicker.lastItem?.representedObject = choice.identifier
            }
            if preferredScreen.identifier != DisplaySelection.automatic.identifier && !choices.contains(where: { $0.identifier == preferredScreen.identifier }) {
                screenPicker.addItem(withTitle: L("offline", preferredScreen.name))
                screenPicker.lastItem?.representedObject = preferredScreen.identifier
            }
        }
        if let item = screenPicker.itemArray.first(where: { $0.representedObject as? String == preferredScreen.identifier }) { screenPicker.select(item) }
        screenPicker.isEnabled = !isBusy && phase != .recording && phase != .paused && !isEditingStorage && !isEditingShortcuts && !isEditingCleanup
    }
    @objc private func chooseCaptureDisplay() {
        guard !isBusy, phase != .recording, phase != .paused, !isEditingStorage, !isEditingShortcuts,
              let item = screenPicker.selectedItem, let identifier = item.representedObject as? String else { refreshScreenPicker(); return }
        preferredScreen = DisplaySelection(identifier: identifier, name: item.title)
        preferredScreen.save()
        let resolved = preferredScreen.resolve(in: availableDisplays().map(\.info))
        stickyMessage = resolved.map { L("chosen", $0.title) } ?? L("chooseAgain")
        updateUI()
    }
    func displayDiagnostics() -> [String: Any] {
        let choices = availableDisplays()
        return ["selected_identifier": preferredScreen.identifier,
                "resolved_id": preferredScreen.resolve(in: choices.map(\.info))?.id ?? 0,
                "displays": choices.map { ["id": $0.info.id, "identifier": $0.info.identifier, "name": $0.info.title, "width": $0.screen.frame.width, "height": $0.screen.frame.height, "x": $0.screen.frame.minX, "y": $0.screen.frame.minY] as [String: Any] }, "application_launched": false]
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if activationShortcut.sameBinding(as: drawingExitShortcut) { drawingExitShortcut = .escape }
        returnTarget.start()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "ScreenFeedbackMenuBar"
        buildPanel()
        registerHotKey()
        restoreCompletedReport()
        updateUI()
        timer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in self?.tick() }
        NotificationCenter.default.addObserver(self, selector: #selector(screenConfigurationChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showPopover()
    }

    private func languageControl(speech: Bool) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        let items = speech ? [("auto", L("detect"))] + Languages.speechNames
                           : [("system", L("system"))] + Languages.names
        let selected = speech ? Languages.shared.speech : Languages.shared.choice
        for (code, name) in items {
            picker.addItem(withTitle: name)
            picker.lastItem?.representedObject = code
            if code == selected { picker.selectItem(at: picker.numberOfItems - 1) }
        }
        picker.controlSize = .regular
        picker.target = self
        picker.action = speech ? #selector(changeSpeech) : #selector(changeLanguage)
        picker.setAccessibilityLabel(L(speech ? "speech" : "language"))
        picker.toolTip = L(speech ? "speech" : "switchHint")
        return picker
    }

    private var canSetLanguage: Bool {
        !isBusy && phase != .paused && phase != .recording && !isEditingStorage && !isEditingShortcuts && !isEditingCleanup
    }

    @objc private func changeSpeech() {
        guard canSetLanguage, let code = speechPicker.selectedItem?.representedObject as? String else { return }
        Languages.shared.setSpeech(code)
    }

    @objc private func changeLanguage() {
        guard canSetLanguage, let code = languagePicker.selectedItem?.representedObject as? String else { return }
        Languages.shared.setUI(code)
        popover.performClose(nil)
        if phase == .ready {
            stickyMessage = L("saved")
            if let warning = selectedReport?.warning, !warning.isEmpty { stickyMessage += "\n" + warning }
        }
        else if phase == .idle { stickyMessage = L("welcome") }
        // Do not clear a recording error or the selected report when rebuilding.
        buildPanel()
        showPopover()
    }

    private func buildPanel() {
        let menu = NSMenu()
        let appItem = NSMenuItem(); menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("showApp"), action: #selector(togglePopover), keyEquivalent: "")
        appMenu.addItem(withTitle: L("quitApp"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; NSApp.mainMenu = menu
        if let button = statusItem?.button {
            button.title = L("menu")
            button.imagePosition = .imageLeading
            button.image = NSImage(systemSymbolName: "pencil.circle", accessibilityDescription: L("appName"))
            button.image?.isTemplate = true
            button.toolTip = L("appName")
            button.setAccessibilityLabel(L("appName"))
            button.target = self; button.action = #selector(togglePopover)
        }
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: panelWidth, height: 530))
        stateLabel = text(L("idle"), size: 15, bold: true)
        messageLabel = text(stickyMessage, color: .secondaryLabelColor)
        primaryButton = button(L("start"), #selector(primaryAction), primary: true)
        pauseButton = button(L("pause"), #selector(pauseOrResume))
        finishButton = button(L("finish"), #selector(finishAction))
        recordingControls = row([pauseButton, finishButton])
        keyHint = text("", size: 11, color: .secondaryLabelColor)
        shortcutSettingsButton = button(L("shortcuts"), #selector(showShortcutSettings))
        storageLabel = text("", size: 11, color: .secondaryLabelColor)
        storageButton = button(L("changeStorage"), #selector(chooseStorageLocation))
        screenPicker = NSPopUpButton(frame: .zero, pullsDown: false)
        screenPicker.target = self; screenPicker.action = #selector(chooseCaptureDisplay)
        screenPicker.controlSize = .large
        screenPicker.setAccessibilityLabel(L("display"))
        screenPicker.toolTip = L("displayHint")
        refreshScreenPicker()
        let screenRow = NSStackView(views: [text(L("display"), size: 12), screenPicker])
        screenRow.orientation = .horizontal; screenRow.spacing = 8; screenRow.distribution = .fill
        screenRow.arrangedSubviews[0].setContentHuggingPriority(.required, for: .horizontal)
        resultLabel = text("", size: 12, bold: true, color: .secondaryLabelColor)
        handoffButton = button(L("copyReturn"), #selector(copyAndReturn), primary: true)
        destinationLabel = text("", size: 12, bold: true)
        copyOnlyButton = button(L("copyOnly"), #selector(copyToExisting))
        previewButton = button(L("preview"), #selector(openPreview))
        videoButton = button(L("videos"), #selector(openVideo))
        historyButton = button(L("previous"), #selector(selectHistory))
        let quit = button(L("quit"), #selector(NSApplication.terminate(_:)))
        quit.target = NSApp
        cleanupButton = button(L("cleanup"), #selector(cleanupRecordings))
        cleanupButton.controlSize = .small
        cleanupButton.font = .systemFont(ofSize: 11)
        let resultViews: [NSView] = [resultLabel, destinationLabel, handoffButton, text(L("pasteHint"), size: 11, color: .secondaryLabelColor), copyOnlyButton, row([previewButton, videoButton]), historyButton]
        resultSection = NSStackView(views: resultViews)
        resultSection.orientation = .vertical; resultSection.alignment = .leading; resultSection.spacing = 8
        for view in resultViews { view.widthAnchor.constraint(equalTo: resultSection.widthAnchor).isActive = true }
        languagePicker = languageControl(speech: false)
        speechPicker = languageControl(speech: true)
        let languageRow = row([languagePicker, speechPicker])
        let languageTitles = row([text("🌐  " + L("language"), size: 12, bold: true),
                                  text(L("speech"), size: 12, bold: true)])
        runtimeNotice = text("", size: 12, color: .secondaryLabelColor)
        refreshRuntimeNotice()
        let contents: [NSView] = [
            text(L("appName"), size: 20, bold: true), stateLabel, messageLabel,
            screenRow, primaryButton, recordingControls, keyHint, resultSection, runtimeNotice,
            languageTitles, languageRow, storageLabel,
            row([storageButton, button(L("openFolder"), #selector(openStorageFolder))]),
            row([cleanupButton, shortcutSettingsButton, quit])
        ]
        let stack = NSStackView(views: contents)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 9
        contentStack = stack
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = FlippedPanelView()
        document.addSubview(stack)
        scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: controller.view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor),
            stack.widthAnchor.constraint(equalToConstant: panelWidth - 46),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 18),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16)
        ])
        for view in contents { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentSize = NSSize(width: panelWidth, height: 545)
    }

    private func refreshRuntimeNotice() {
        if let checks = try? ProcessingRuntime().checks {
            if checks["python"] != true || checks["processor"] != true { runtimeNotice.stringValue = L("noPython") }
            else { runtimeNotice.stringValue = checks.values.allSatisfy { $0 } ? "" : L("noModel") }
        } else { runtimeNotice.stringValue = L("badConfig") }
        runtimeNotice.isHidden = runtimeNotice.stringValue.isEmpty
    }
    @objc private func togglePopover() {
        if popover.isShown { popover.performClose(nil) } else { showPopover() }
    }
    private func showPopover() {
        guard let button = statusItem?.button else { return }
        if !popover.isShown {
            returnTarget.capture()
            refreshRuntimeNotice()
            scroll.documentView?.scroll(.zero)
        }
        updateUI()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }
    func popoverDidShow(_ notification: Notification) {
        guard phase == .recording, let currentStream = stream else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard self.stream === currentStream, let display = content.displays.first(where: { $0.displayID == self.displayID }) else { return }
                try await currentStream.updateContentFilter(self.contentFilter(content, display: display))
            } catch { /* Saved marks always use a fresh exclusion filter. */ }
        }
    }
    func popoverDidClose(_ notification: Notification) {
        guard isDrawing, phase == .recording, !isEditingShortcuts, let overlay, let drawingView else { return }
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(drawingView)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showPopover(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        switch phase {
        case .preparing, .starting, .savingMark, .pausing, .stopping, .processing:
            stickyMessage = L("waitForSave"); showPopover(); return .terminateCancel
        case .recording, .paused:
            quittingAfterStop = true; finishCurrentSession(copyResult: false); return .terminateCancel
        default: return .terminateNow
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        returnTarget.stop()
        if let key = hotKey { UnregisterEventHotKey(key) }
        if let handler = hotKeyHandler { RemoveEventHandler(handler) }
        overlay?.orderOut(nil)
    }
    private func registerHotKey() {
        _ = bindActivationShortcut(activationShortcut)
        updateShortcutHint()
        refreshScreenPicker()
    }
    private func bindActivationShortcut(_ shortcut: FeedbackShortcut) -> Bool {
        guard shortcut.isValidActivation else { return false }
        if hotKeyHandler == nil {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let handlerStatus = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return noErr }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier) == noErr,
                  identifier.signature == 0x53434642, identifier.id == 1 else { return noErr }
            let app = Unmanaged<ScreenFeedbackApp>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { if !app.isEditingShortcuts { app.primaryAction() } }
            return noErr
        }, 1, &kind, context, &hotKeyHandler)
        guard handlerStatus == noErr else { return false }
        }
        let id = EventHotKeyID(signature: 0x53434642, id: 1)
        var nextKey: EventHotKeyRef?
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(), 0, &nextKey) == noErr else { return false }
        if let old = hotKey { UnregisterEventHotKey(old) }
        hotKey = nextKey
        return true
    }
    private func updateShortcutHint() {
        guard keyHint != nil else { return }
        keyHint.stringValue = hotKey == nil ? L("shortcutUnavailable", drawingExitShortcut.label) : L("shortcutHint", activationShortcut.label, drawingExitShortcut.label)
    }
    @objc private func showShortcutSettings() {
        guard !isBusy, phase != .recording, !isEditingShortcuts else { stickyMessage = L("pauseToEdit"); updateUI(); return }
        isEditingShortcuts = true
        popover.performClose(nil)
        if let old = hotKey { UnregisterEventHotKey(old); hotKey = nil }
        let previousActivation = activationShortcut, previousExit = drawingExitShortcut
        let alert = NSAlert()
        alert.messageText = L("shortcutTitle")
        alert.informativeText = L("shortcutHelp")
        alert.addButton(withTitle: L("save"))
        alert.addButton(withTitle: L("cancel"))
        alert.addButton(withTitle: L("reset"))
        let accessory = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 208))
        let activationLabel = text(L("startShortcut"), bold: true)
        activationLabel.frame = NSRect(x: 0, y: 182, width: 380, height: 22); accessory.addSubview(activationLabel)
        let activationRecorder = ShortcutRecorderView(shortcut: activationShortcut, singleKey: false, frame: NSRect(x: 0, y: 140, width: 380, height: 36)); accessory.addSubview(activationRecorder)
        let exitLabel = text(L("exitShortcut"), bold: true)
        exitLabel.frame = NSRect(x: 0, y: 108, width: 380, height: 22); accessory.addSubview(exitLabel)
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 70, width: 380, height: 30), pullsDown: false)
        picker.addItems(withTitles: [L("defaultEsc"), L("space"), L("customKey")])
        picker.selectItem(at: drawingExitShortcut.sameBinding(as: .escape) ? 0 : drawingExitShortcut.sameBinding(as: .space) ? 1 : 2)
        picker.target = self; picker.action = #selector(exitShortcutChoiceChanged)
        accessory.addSubview(picker)
        let exitRecorder = ShortcutRecorderView(shortcut: drawingExitShortcut, singleKey: true, frame: NSRect(x: 0, y: 24, width: 380, height: 36))
        exitRecorder.isEnabled = picker.indexOfSelectedItem == 2; accessory.addSubview(exitRecorder)
        settingsExitPicker = picker; settingsExitRecorder = exitRecorder
        alert.accessoryView = accessory
        if let screen = externalScreen() ?? NSScreen.main {
            let frame = screen.visibleFrame
            alert.window.setFrameOrigin(NSPoint(x: frame.midX - alert.window.frame.width / 2, y: frame.midY - alert.window.frame.height / 2))
        }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        settingsExitPicker = nil; settingsExitRecorder = nil
        var candidateActivation = previousActivation, candidateExit = previousExit
        if response == .alertFirstButtonReturn {
            candidateActivation = activationRecorder.shortcut
            candidateExit = picker.indexOfSelectedItem == 0 ? .escape : picker.indexOfSelectedItem == 1 ? .space : exitRecorder.shortcut
        } else if response == .alertThirdButtonReturn { candidateActivation = .activationDefault; candidateExit = .escape }
        let valid = candidateActivation.isValidActivation && candidateExit.isSingleKey && !candidateActivation.sameBinding(as: candidateExit)
        if valid && bindActivationShortcut(candidateActivation) {
            activationShortcut = candidateActivation; drawingExitShortcut = candidateExit
            if response != .alertSecondButtonReturn {
                activationShortcut.store("activationShortcut"); drawingExitShortcut.store("drawingExitShortcut")
                stickyMessage = L("keysSaved", activationShortcut.label, drawingExitShortcut.label)
            }
        } else {
            _ = bindActivationShortcut(previousActivation)
            stickyMessage = valid ? L("taken") : L("sameKeys")
        }
        drawingView?.exitShortcut = drawingExitShortcut
        isEditingShortcuts = false
        updateShortcutHint(); showPopover()
    }
    @objc private func exitShortcutChoiceChanged() {
        guard let picker = settingsExitPicker, let recorder = settingsExitRecorder else { return }
        recorder.isEnabled = picker.indexOfSelectedItem == 2
        if picker.indexOfSelectedItem == 0 { recorder.shortcut = .escape }
        else if picker.indexOfSelectedItem == 1 { recorder.shortcut = .space }
    }
    private var isBusy: Bool { [.preparing, .starting, .savingMark, .pausing, .stopping, .processing].contains(phase) }
    private var recordedSeconds: Int {
        let saved = segments.reduce(0.0) { $0 + max(0, (($1["endTime"] as? Double) ?? 0) - (($1["startTime"] as? Double) ?? 0)) }
        let live = (phase == .recording || phase == .savingMark) && segmentStartTime > 0 ? nowMS() - segmentStartTime : 0
        return max(0, Int((saved + live) / 1000))
    }
    private func updateUI() {
        guard stateLabel != nil else { return }
        updateShortcutHint()
        refreshScreenPicker()
        languagePicker.isEnabled = canSetLanguage
        speechPicker.isEnabled = canSetLanguage
        cleanupButton?.isEnabled = !isBusy && phase != .recording && phase != .paused && !isEditingCleanup
        if let location = try? StorageLocation.load() {
            storageLabel.stringValue = L("saveTo", (location.directory as NSString).abbreviatingWithTildeInPath)
        }
        else { storageLabel.stringValue = L("badFolder") }
        storageButton.isEnabled = !isBusy && phase != .recording && phase != .paused && !isEditingStorage
        shortcutSettingsButton.isEnabled = !isBusy && phase != .recording && !isEditingShortcuts
        destinationLabel?.stringValue = L("currentApp")
        let seconds = recordedSeconds
        let duration = String(format: "%02d:%02d", seconds / 60, seconds % 60)
        switch phase {
        case .recording: stateLabel.stringValue = L("recording", duration, marks.count)
        case .savingMark: stateLabel.stringValue = L("saving")
        case .paused: stateLabel.stringValue = L("paused", duration, marks.count)
        case .pausing: stateLabel.stringValue = L("pausing")
        case .stopping: stateLabel.stringValue = L("stopping")
        case .preparing, .starting: stateLabel.stringValue = L("preparing")
        case .processing: stateLabel.stringValue = L("processing")
        case .ready: stateLabel.stringValue = L("ready")
        case .failed: stateLabel.stringValue = L("failed")
        case .idle: stateLabel.stringValue = L("idle")
        }
        messageLabel.stringValue = stickyMessage
        primaryButton.title = phase == .recording ? (isDrawing ? L("continueWork") : L("draw")) : phase == .paused ? L("resumeRecording") : phase == .failed && canRetryProcessing ? L("retry") : L("start")
        primaryButton.isEnabled = !isBusy
        recordingControls.isHidden = !(phase == .recording || phase == .paused || phase == .savingMark || phase == .pausing || phase == .stopping)
        pauseButton.title = phase == .paused ? L("resume") : L("pause")
        pauseButton.isEnabled = phase == .recording || phase == .paused
        finishButton.isEnabled = phase == .recording || phase == .paused
        let available = selectedReport != nil && !isBusy && phase != .recording && phase != .paused
        resultSection.isHidden = isBusy || phase == .recording || phase == .paused || (selectedReport == nil && historicalReport == nil)
        for button in [handoffButton, copyOnlyButton, previewButton, videoButton] { button?.isEnabled = available }
        if let report = selectedReport { resultLabel.stringValue = L("last", report.count, dateLabel(report.startedAt)) }
        else { resultLabel.stringValue = L("afterRecording") }
        historyButton.isHidden = historicalReport == nil || selectedReport?.url == historicalReport?.url
        historyButton.isEnabled = !isBusy && phase != .recording && phase != .paused
        if let history = historicalReport { historyButton.title = L("history", history.count, dateLabel(history.startedAt)) }
        let symbol = phase == .recording || phase == .savingMark ? "record.circle.fill" : phase == .paused ? "pause.circle" : "pencil.circle"
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L("appName"))
        statusItem?.button?.image?.isTemplate = true
        statusItem?.button?.toolTip = L("tooltip", stateLabel.stringValue)
        if let popover {
            popover.contentViewController?.view.layoutSubtreeIfNeeded()
            let height = max(220, contentStack.fittingSize.height + 32)
            let availableHeight = (statusItem?.button?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
            scroll.documentView?.setFrameSize(NSSize(width: panelWidth - 16, height: height))
            let size = NSSize(width: panelWidth, height: min(height, max(220, availableHeight - 70)))
            if popover.contentSize != size { popover.contentSize = size }
        }
    }
    private func dateLabel(_ milliseconds: Double) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Languages.shared.code)
        formatter.setLocalizedDateFormatFromTemplate("MMMdjm")
        return formatter.string(from: Date(timeIntervalSince1970: milliseconds / 1000))
    }
    private func tick() {
        if phase == .recording, Date().timeIntervalSince(lastStorageCheck) >= 2, let location = sessionStorage {
            lastStorageCheck = Date()
            do {
                let free = try location.validate()
                if free < StorageLocation.stopReserve {
                    storagePauseMessage = L("lowSpace")
                    closeSegment(reason: .pause)
                }
            } catch { fail(error.localizedDescription); return }
        }
        if phase == .processing, let folder = sessionDirectory,
           let status = readDictionary(folder.appendingPathComponent("processing-status.json")), let message = status["message"] as? String {
            stickyMessage = message
        }
        updateUI()
    }
    @objc private func primaryAction() {
        guard !isEditingShortcuts, !isEditingStorage, !isEditingCleanup else { return }
        switch phase {
        case .failed where canRetryProcessing: processSession()
        case .idle, .ready, .failed: Task { @MainActor in await beginNewSession() }
        case .paused: Task { @MainActor in await beginSegment(resuming: true) }
        case .recording:
            if isDrawing { Task { @MainActor in _ = await saveMark() } } else { beginMark() }
        default: break
        }
    }
    @objc private func pauseOrResume() {
        if phase == .paused { Task { @MainActor in await beginSegment(resuming: true) } }
        else if phase == .recording { closeSegment(reason: .pause) }
    }
    @MainActor private func beginNewSession() async {
        guard !isBusy && phase != .recording && phase != .paused else { return }
        let choices = availableDisplays()
        guard let chosen = preferredScreen.resolve(in: choices.map(\.info)) else {
            stickyMessage = L("chooseDisplay"); showPopover(); return
        }
        phase = .preparing; selectedReport = nil; canRetryProcessing = false; autoCopyOnReady = false; quittingAfterStop = false
        stickyMessage = L("checking"); updateUI()
        do {
            let configured = try StorageLocation.load()
            let location = try StorageLocation.inspect(URL(fileURLWithPath: configured.directory), expectedVolumePath: configured.volumePath, expectedUUID: configured.volumeUUID, requiredBytes: StorageLocation.startReserve).0
            try location.validate(requiredBytes: StorageLocation.startReserve, createDirectory: true)
            try location.save()
            sessionStorage = location; storagePauseMessage = nil
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw appError(L("allowMic")) }
            if !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() { throw appError(L("allowScreen")) }
            try location.validate(requiredBytes: StorageLocation.startReserve)
            guard let current = availableDisplays().first(where: { $0.info.identifier == chosen.identifier }) else { throw appError(L("lostDisplay")) }
            let screen = current.screen
            activeScreen = screen; displayID = current.info.id; sessionDisplayIdentifier = chosen.identifier
            sessionID = UUID().uuidString; sessionStartTime = 0; sessionEndTime = 0
            segmentStartTime = 0; segmentEndTime = 0; marks = []; segments = []; sessionWarnings = []; isDrawing = false
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.dateFormat = "yyyyMMdd-HHmmss"
            let base = URL(fileURLWithPath: location.directory, isDirectory: true)
            let directory = base.appendingPathComponent("unified-\(formatter.string(from: Date()))-\(sessionID.prefix(8))", isDirectory: true)
            try taskFiles.createDirectory(at: directory.appendingPathComponent("marks"), withIntermediateDirectories: true)
            try taskFiles.createDirectory(at: directory.appendingPathComponent("recordings"), withIntermediateDirectories: true)
            sessionDirectory = directory; captureRequestedAt = nowMS()
            try writeSession(state: "starting")
            createOverlay(on: screen)
            await beginSegment(resuming: false)
        } catch { fail(error.localizedDescription) }
    }
    @MainActor private func beginSegment(resuming: Bool) async {
        guard let directory = sessionDirectory, !resuming || phase == .paused else { return }
        if resuming {
            do { try sessionStorage?.validate(requiredBytes: StorageLocation.startReserve) }
            catch { stickyMessage = error.localizedDescription; showPopover(); return }
            guard availableDisplays().contains(where: { $0.info.identifier == sessionDisplayIdentifier }) else { stickyMessage = L("reconnect"); showPopover(); return }
        }
        phase = .starting; pendingStopReason = nil
        stickyMessage = resuming ? L("resuming") : L("starting"); updateUI()
        do {
            guard let location = sessionStorage else { throw appError(L("unknownStorage")) }
            try location.validate(requiredBytes: StorageLocation.startReserve)
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard phase == .starting else { return }
            guard let current = availableDisplays().first(where: { $0.info.identifier == sessionDisplayIdentifier }),
                  let display = content.displays.first(where: { $0.displayID == current.info.id }) else { throw appError(L("noDisplay")) }
            let screen = current.screen; displayID = current.info.id
            captureFrame = screen.frame; capturePixelSize = CGSize(width: CGDisplayPixelsWide(displayID), height: CGDisplayPixelsHigh(displayID))
            activeScreen = screen; createOverlay(on: screen)
            segmentPath = String(format: "recordings/part-%03d.mp4", segments.count + 1)
            segmentStartTime = 0; segmentEndTime = 0
            let configuration = streamConfiguration(display)
            configuration.captureMicrophone = true; configuration.capturesAudio = false; configuration.excludesCurrentProcessAudio = true
            let outputConfiguration = SCRecordingOutputConfiguration()
            outputConfiguration.outputURL = directory.appendingPathComponent(segmentPath)
            outputConfiguration.outputFileType = .mp4; outputConfiguration.videoCodecType = .h264
            let output = SCRecordingOutput(configuration: outputConfiguration, delegate: self)
            let newStream = SCStream(filter: contentFilter(content, display: display), configuration: configuration, delegate: self)
            try newStream.addRecordingOutput(output)
            stream = newStream; recordingOutput = output; captureRequestedAt = nowMS()
            let generation = UUID(); segmentGeneration = generation
            segmentCompletion = RecordingCompletion(generation: generation)
            streamStoppedExternally = false; streamStopRequested = false
            try writeSession(state: "starting")
            captureEvent("starting")
            try await newStream.startCapture()
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self, self.phase == .starting, self.segmentGeneration == generation else { return }
                self.fail(L("startTimeout"))
            }
        } catch { fail(error.localizedDescription) }
    }
    private func createOverlay(on screen: NSScreen) {
        overlay?.orderOut(nil)
        let window = OverlayWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isOpaque = false; window.title = L("canvas"); window.backgroundColor = .clear; window.hasShadow = false
        window.level = .floating; window.hidesOnDeactivate = false; window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.ignoresMouseEvents = true
        let canvas = DrawingView(frame: NSRect(origin: .zero, size: screen.frame.size))
        canvas.setAccessibilityElement(true); canvas.setAccessibilityRole(.group); canvas.setAccessibilityLabel(L("canvasName", screen.localizedName))
        canvas.setAccessibilityHelp(L("canvasHelp", drawingExitShortcut.label, activationShortcut.label))
        canvas.exitShortcut = drawingExitShortcut
        canvas.saveAndExit = { [weak self] in
            guard let self, self.phase == .recording, self.isDrawing, !self.isEditingShortcuts else { return }
            Task { @MainActor in _ = await self.saveMark() }
        }
        canvas.autoresizingMask = [.width, .height]
        window.contentView = canvas; overlay = window; drawingView = canvas
    }
    private func contentFilter(_ content: SCShareableContent, display: SCDisplay) -> SCContentFilter {
        let canvasID = overlay.map { CGWindowID($0.windowNumber) }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excluded = content.windows.filter { $0.owningApplication?.processID == ownPID && $0.windowID != canvasID }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)
        filter.includeMenuBar = true
        return filter
    }
    private func streamConfiguration(_ display: SCDisplay) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = display.width; configuration.height = display.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30); configuration.queueDepth = 5; configuration.showsCursor = true
        return configuration
    }
    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let actualStart = nowMS()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.phase == .starting, self.recordingOutput === recordingOutput else { return }
            self.segmentStartTime = actualStart
            self.captureEvent("output_started")
            if self.sessionStartTime == 0 { self.sessionStartTime = actualStart }
            self.phase = .recording
            self.stickyMessage = L("nowRecording", self.activeScreen?.localizedName ?? L("selectedDisplay"), self.activationShortcut.label)
            do { try self.writeSession(state: "recording") } catch { self.fail(L("sessionError", error.localizedDescription)) }
            self.updateUI()
        }
    }
    private func beginMark() {
        guard phase == .recording, let overlay, let drawingView else { return }
        markStartedAt = nowMS(); drawingView.clear(); drawingView.acceptingInput = true
        overlay.ignoresMouseEvents = false
        isDrawing = true; stickyMessage = L("drawHint", drawingExitShortcut.label)
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        overlay.makeKeyAndOrderFront(nil)
        overlay.makeFirstResponder(drawingView)
        updateUI()
    }
    @MainActor private func saveMark() async -> Bool {
        guard phase == .recording, isDrawing, let directory = sessionDirectory else { return true }
        let generation = segmentGeneration
        phase = .savingMark; drawingView?.acceptingInput = false
        stickyMessage = L("saveNow"); updateUI()
        do {
            try sessionStorage?.validate()
            popover.performClose(nil)
            drawingView?.displayIfNeeded()
            let capturedAt = nowMS()
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            guard generation == segmentGeneration, phase == .savingMark else { return false }
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw appError(L("noScreenshot")) }
            let image = try await SCScreenshotManager.captureImage(contentFilter: contentFilter(content, display: display), configuration: streamConfiguration(display))
            guard generation == segmentGeneration, phase == .savingMark else { return false }
            let ordinal = marks.count + 1, relative = String(format: "marks/mark-%03d.png", marks.count + 1)
            guard let destination = CGImageDestinationCreateWithURL(directory.appendingPathComponent(relative) as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw appError(L("createError")) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw appError(L("writeError")) }
            let mark: [String: Any] = ["id": UUID().uuidString, "ordinal": ordinal, "recordedAt": capturedAt, "screenshotPath": relative, "commentStartTime": markStartedAt, "commentEndTime": capturedAt, "strokeCount": drawingView?.paths.count ?? 0, "strokes": drawingView?.vectors ?? [], "viewport": ["width": activeScreen?.frame.width ?? 0, "height": activeScreen?.frame.height ?? 0], "capture": "ScreenCaptureKit-including-native-overlay"]
            marks.append(mark)
            do { try writeSession(state: "recording") } catch { marks.removeLast(); throw error }
            overlay?.ignoresMouseEvents = true; overlay?.orderOut(nil); drawingView?.clear(); isDrawing = false
            phase = .recording; stickyMessage = L("markSaved", marks.count)
            popover.performClose(nil); updateUI(); return true
        } catch {
            guard generation == segmentGeneration, phase == .savingMark else { return false }
            phase = .recording; drawingView?.acceptingInput = true
            stickyMessage = L("keepDrawing", error.localizedDescription); showPopover(); return false
        }
    }
    @objc private func finishAction() { finishCurrentSession(copyResult: true) }
    private func finishCurrentSession(copyResult: Bool) {
        guard phase == .recording || phase == .paused else { return }
        autoCopyOnReady = copyResult
        if phase == .paused {
            sessionEndTime = nowMS()
            do { try writeSession(state: "stopped"); canRetryProcessing = true; processSession() }
            catch { fail(L("sessionError", error.localizedDescription)) }
        } else { closeSegment(reason: .finish) }
    }
    private func closeSegment(reason: StopReason) {
        guard phase == .recording else { return }
        let generation = segmentGeneration
        Task { @MainActor [self] in
            if isDrawing {
                let saved = await saveMark()
                if !saved {
                    guard generation == segmentGeneration, phase == .recording else { return }
                    if storagePauseMessage != nil {
                        storagePauseMessage = L("diskFull")
                        isDrawing = false
                    } else {
                        quittingAfterStop = false
                        return
                    }
                }
            }
            guard phase == .recording, generation == segmentGeneration, segmentCompletion.requestStop(reason, generation: generation) else { return }
            pendingStopReason = reason
            phase = reason == .pause ? .pausing : .stopping
            segmentEndTime = nowMS()
            if reason == .finish { sessionEndTime = segmentEndTime }
            releaseDrawingInput()
            stickyMessage = reason == .pause ? L("stopDevices") : L("stopping")
            updateUI()
            captureEvent(reason == .pause ? "pause_requested" : "finish_requested")
            armOutputDeadline()
            requestCaptureStop()
        }
    }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recordingOutput === recordingOutput else { return }
            self.captureEvent("output_finished")
            self.completeRecordingOutput(recordingOutput, recovered: false)
        }
    }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recordingOutput === recordingOutput else { return }
            self.captureEvent("output_failed", error: error)
            self.addRecordingWarning(L("checkClip"))
            self.requestCaptureStop()
            self.completeRecordingOutput(recordingOutput, recovered: true)
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.stream === stream, let output = self.recordingOutput else { return }
            self.streamStoppedExternally = true
            self.captureEvent("stream_stopped", error: error)
            guard self.segmentCompletion.requestStop(.finish) else { return }
            self.pendingStopReason = .finish; self.segmentEndTime = nowMS(); self.sessionEndTime = self.segmentEndTime
            self.noteUnsavedDrawing()
            self.releaseDrawingInput()
            self.phase = .stopping
            let nsError = error as NSError
            let expected = nsError.domain == SCStreamErrorDomain && [-3817, -3821].contains(nsError.code)
            self.addRecordingWarning(expected ? L("systemStop") : L("interrupted", error.localizedDescription))
            self.stickyMessage = L("stoppedSaving"); self.showPopover()
            self.armOutputDeadline()
            // Keep the delegate identity until the file completion callback. Removing
            // the output requests its final write even if capture has already stopped.
            try? stream.removeRecordingOutput(output)
        }
    }

    private func addRecordingWarning(_ message: String) {
        let bounded = String(message.prefix(1000))
        if sessionWarnings.count < 20 && !sessionWarnings.contains(bounded) { sessionWarnings.append(bounded) }
    }
    private func noteUnsavedDrawing() {
        if isDrawing, !(drawingView?.paths.isEmpty ?? true) {
            addRecordingWarning(L("unsaved"))
        }
    }
    private func releaseDrawingInput() {
        isDrawing = false; drawingView?.acceptingInput = false
        overlay?.ignoresMouseEvents = true; overlay?.orderOut(nil)
    }
    private func captureEvent(_ event: String, error: Error? = nil) {
        guard let directory = sessionDirectory, (try? sessionStorage?.validate()) != nil else { return }
        var value: [String: Any] = ["event": event, "time": nowMS(), "phase": String(describing: phase), "generation": segmentGeneration.uuidString]
        if let error { let e = error as NSError; value["errorDomain"] = e.domain; value["errorCode"] = e.code }
        let url = directory.appendingPathComponent("capture-events.jsonl")
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
              let data = try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys) else { return }
        if !taskFiles.fileExists(atPath: url.path) { taskFiles.createFile(atPath: url.path, contents: nil) }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            do { try handle.seekToEnd(); try handle.write(contentsOf: data + Data([10])) } catch { }
        }
    }
    private func requestCaptureStop() {
        guard !streamStopRequested, !streamStoppedExternally, let current = stream else { return }
        streamStopRequested = true
        let generation = segmentGeneration
        Task { @MainActor [weak self] in
            do {
                try await current.stopCapture()
                guard let self, self.segmentGeneration == generation, self.stream === current else { return }
                self.streamStoppedExternally = true; self.captureEvent("capture_stop_completed")
            } catch {
                guard let self, self.segmentGeneration == generation, self.stream === current else { return }
                self.captureEvent("capture_stop_error", error: error)
                // System-menu cancellation may have won the race. Do not throw away
                // a completed output or its later completion callback here.
            }
        }
    }
    private func armOutputDeadline() {
        stopTimeout?.cancel()
        let generation = segmentGeneration
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.segmentGeneration == generation,
                  self.phase == .pausing || self.phase == .stopping else { return }
            self.captureEvent("output_deadline")
            if self.segmentCompletion.stage != .settling, self.streamStoppedExternally, let output = self.recordingOutput {
                self.completeRecordingOutput(output, recovered: true)
            } else { self.fail(L("incomplete")) }
        }
        stopTimeout = timeout; DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: timeout)
    }
    private func completeRecordingOutput(_ output: SCRecordingOutput, recovered: Bool) {
        guard recordingOutput === output, let reason = segmentCompletion.claimFinalization(generation: segmentGeneration),
              let directory = sessionDirectory else { return }
        let generation = segmentGeneration
        if pendingStopReason == nil {
            addRecordingWarning(L("externalStop"))
        }
        noteUnsavedDrawing(); releaseDrawingInput(); requestCaptureStop()
        pendingStopReason = reason; phase = reason == .pause ? .pausing : .stopping
        stickyMessage = L("verifying"); updateUI(); armOutputDeadline()
        let path = segmentPath
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try self.sessionStorage?.validate()
                let asset = AVURLAsset(url: directory.appendingPathComponent(path))
                let duration = CMTimeGetSeconds(try await asset.load(.duration))
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard self.segmentGeneration == generation, self.recordingOutput === output, self.segmentCompletion.stage == .settling else { return }
                guard duration.isFinite, duration > 0, !tracks.isEmpty else { throw appError(L("unreadable")) }
                // Finishing the output file does not by itself stop the stream or
                // microphone. Keep both identities until stopCapture or its delegate
                // confirms shutdown; the deadline releases a stalled UI with an error.
                while !self.streamStoppedExternally {
                    try await Task.sleep(nanoseconds: 50_000_000)
                    guard self.segmentGeneration == generation, self.recordingOutput === output,
                          self.segmentCompletion.stage == .settling else { return }
                }
                let start = self.segmentStartTime > 0 ? self.segmentStartTime : self.captureRequestedAt
                if self.sessionStartTime == 0 { self.sessionStartTime = start }
                let end = start + duration * 1000
                self.segmentEndTime = end
                if recovered { self.addRecordingWarning(L("recovered")) }
                let segment: [String: Any] = ["path": path, "startTime": start, "endTime": end, "audioStartTime": start, "recordingStartDelayMs": max(0, start - self.captureRequestedAt), "timingUncertaintyMs": max(250, start - self.captureRequestedAt)]
                self.segments.append(segment)
                if reason == .pause {
                    try self.writeSession(state: "paused")
                } else {
                    self.sessionEndTime = max(end, self.marks.compactMap { $0["recordedAt"] as? Double }.max() ?? end)
                    try self.writeSession(state: "stopped")
                }
                self.stopTimeout?.cancel(); self.segmentCompletion.markComplete(generation: generation)
                self.captureEvent("segment_committed")
                self.stream = nil; self.recordingOutput = nil; self.pendingStopReason = nil
                if reason == .pause {
                    self.phase = .paused
                    self.stickyMessage = self.storagePauseMessage ?? L("stopped")
                    self.storagePauseMessage = nil; self.showPopover()
                } else {
                    self.canRetryProcessing = true; self.processSession()
                }
            } catch {
                guard self.segmentGeneration == generation, self.recordingOutput === output else { return }
                self.captureEvent("finalization_failed", error: error)
                self.segmentCompletion.markComplete(generation: generation)
                self.fail(L("keptFiles", error.localizedDescription))
            }
        }
    }
    private func writeSession(state: String) throws {
        guard let directory = sessionDirectory else { return }
        try sessionStorage?.validate()
        var value: [String: Any] = ["schema": "screen-feedback.unified.v1", "state": state, "sessionId": sessionID, "startTime": sessionStartTime > 0 ? sessionStartTime : captureRequestedAt, "endTime": sessionEndTime, "recordingSegments": segments, "timingBasis": "recordingOutputDidStartRecording-per-segment", "source": ["id": "screen:\(displayID):0", "name": activeScreen?.localizedName ?? L("selectedDisplay"), "displayUUID": sessionDisplayIdentifier], "marks": marks]
        if sessionStartTime > 0 { value["audioStartTime"] = sessionStartTime }
        if !sessionWarnings.isEmpty { value["recordingWarnings"] = sessionWarnings }
        if state != "stopped" && state != "paused", recordingOutput != nil && segmentStartTime > 0 && (phase == .recording || phase == .savingMark || phase == .pausing || phase == .stopping) { value["activeRecordingSegment"] = ["path": segmentPath, "startTime": segmentStartTime] }
        try writeJSON(value, to: directory.appendingPathComponent("session-input.json"))
    }
    private func processSession() {
        guard let directory = sessionDirectory else { return }
        do { try sessionStorage?.validate(requiredBytes: 134_217_728) }
        catch { fail(error.localizedDescription); return }
        phase = .processing; overlay?.orderOut(nil)
        stickyMessage = L("savedProcessing"); showPopover()
        let runtime: ProcessingRuntime
        do { runtime = try ProcessingRuntime() } catch { fail(L("configError")); return }
        guard runtime.checks["processor"] == true, runtime.checks["python"] == true else { fail(L("missingTools")); return }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: runtime.python)
        process.arguments = runtime.arguments(directory, languages: .shared)
        var environment = ProcessInfo.processInfo.environment; environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let temporary = directory.appendingPathComponent("processing/tmp", isDirectory: true)
        do { try taskFiles.createDirectory(at: temporary, withIntermediateDirectories: true) }
        catch { fail(L("mkdirError", error.localizedDescription)); return }
        environment["TMPDIR"] = temporary.path; environment["TMP"] = temporary.path; environment["TEMP"] = temporary.path
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = environment
        process.standardOutput = pipe
        let logURL = directory.appendingPathComponent("native-processing.log"); taskFiles.createFile(atPath: logURL.path, contents: nil)
        let log = try? FileHandle(forWritingTo: logURL); process.standardError = log ?? FileHandle.nullDevice
        processingProcess = process
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try process.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit(); try? log?.close()
                let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
                DispatchQueue.main.async {
                    guard let self else { return }; self.processingProcess = nil
                    guard process.terminationStatus == 0, payload["ok"] as? Bool == true, let path = payload["report_path"] as? String, let report = self.verifyReport(URL(fileURLWithPath: path)) else {
                        self.fail(payload["message"] as? String ?? L("notProcessed")); return
                    }
                    self.selectedReport = report; self.historicalReport = report; self.phase = .ready
                    self.stickyMessage = payload["message"] as? String ?? L("saved")
                    if self.autoCopyOnReady {
                        self.stickyMessage = self.copyPrompt(report)
                            ? L("copied", report.count)
                            : L("notCopied", report.count)
                        if !report.warning.isEmpty { self.stickyMessage += "\n" + report.warning }
                    }
                    self.showPopover()
                    if self.quittingAfterStop { NSApp.terminate(nil) }
                }
            } catch { DispatchQueue.main.async { self?.fail(L("processingError", error.localizedDescription)) } }
        }
    }
    private func fail(_ message: String) {
        let oldStream = stream; stream = nil; recordingOutput = nil; pendingStopReason = nil
        if oldStream != nil { Task { try? await oldStream?.stopCapture() } }
        stopTimeout?.cancel(); phase = .failed
        releaseDrawingInput()
        captureEvent("failed")
        stickyMessage = message; showPopover()
    }
    private func readDictionary(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url), data.count <= 16 * 1024 * 1024 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private func verifyReport(_ url: URL) -> SavedReport? {
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL, directory = url.deletingLastPathComponent()
        guard canonical.path == url.standardizedFileURL.path, canonical.lastPathComponent == "feedback-report.md",
              let input = readDictionary(directory.appendingPathComponent("session-input.json")), input["state"] as? String == "stopped",
              let trace = readDictionary(directory.appendingPathComponent("processing-trace.json")), trace["completedAt"] is String,
              let tracePath = trace["reportPath"] as? String, URL(fileURLWithPath: tracePath).resolvingSymlinksInPath().standardizedFileURL == canonical,
              let expected = trace["generatedOutputSHA256"] as? [String: String],
              let metadata = readDictionary(directory.appendingPathComponent("metadata.json")), let start = metadata["startTime"] as? Double,
              metadata["sessionId"] as? String == input["sessionId"] as? String else { return nil }
        for name in ["feedback-report.md", "metadata.json", "transcript.json"] {
            guard let hash = expected[name], let data = try? Data(contentsOf: directory.appendingPathComponent(name)), !data.isEmpty else { return nil }
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == hash else { return nil }
        }
        let status = readDictionary(directory.appendingPathComponent("processing-status.json"))
        let warning = status?["status"] as? String == "ready_with_warnings" ? (status?["message"] as? String ?? L("noSpeech")) : ""
        return SavedReport(url: canonical, startedAt: start, count: (metadata["markedIssues"] as? [Any])?.count ?? 0, warning: warning)
    }
    private func restoreCompletedReport() {
        let base: URL
        do {
            let storage = try StorageLocation.load()
            base = URL(fileURLWithPath: storage.directory)
            if !taskFiles.fileExists(atPath: StorageLocation.configURL.path) && !taskFiles.fileExists(atPath: base.path) { return }
            try storage.validate()
        }
        catch { stickyMessage = error.localizedDescription; return }
        let folders = (try? taskFiles.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        var latestStart = 0.0, latestComplete = false
        var complete: [SavedReport] = []
        for folder in folders where folder.lastPathComponent.hasPrefix("unified-") {
            guard folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path,
                  let input = readDictionary(folder.appendingPathComponent("session-input.json")), let start = input["startTime"] as? Double else { continue }
            let report = verifyReport(folder.appendingPathComponent("feedback-report.md"))
            if let report { complete.append(report) }
            if start > latestStart { latestStart = start; latestComplete = report != nil }
        }
        guard let latest = complete.max(by: { $0.startedAt < $1.startedAt }) else { return }
        historicalReport = latest
        if latestStart > latest.startedAt && !latestComplete {
            stickyMessage = L("recentPending")
        } else {
            selectedReport = latest; phase = .ready
            stickyMessage = L("restored")
            if !latest.warning.isEmpty { stickyMessage += "\n" + latest.warning }
        }
    }
    func recoveryDiagnostics() -> [String: Any] {
        restoreCompletedReport()
        return ["selected_report": selectedReport?.url.path ?? "", "selected_marks": selectedReport?.count ?? 0,
                "historical_report": historicalReport?.url.path ?? "", "historical_marks": historicalReport?.count ?? 0,
                "message": stickyMessage, "phase": String(describing: phase), "clipboard_changed": false, "application_launched": false]
    }
    @objc private func selectHistory() {
        guard let history = historicalReport, let verified = verifyReport(history.url), !isBusy, phase != .recording, phase != .paused else { return }
        selectedReport = verified; phase = .ready
        stickyMessage = L("selectedReport", dateLabel(verified.startedAt))
        if !verified.warning.isEmpty { stickyMessage += "\n" + verified.warning }
        updateUI()
    }
    @objc private func chooseStorageLocation() {
        guard !isBusy, phase != .recording, phase != .paused, !isEditingStorage else { return }
        isEditingStorage = true
        popover.performClose(nil)
        let panel = NSOpenPanel()
        panel.title = L("folderTitle")
        panel.message = L("folderMessage")
        panel.prompt = L("chooseFolder")
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
        if let storage = try? StorageLocation.load(), taskFiles.fileExists(atPath: storage.directory) { panel.directoryURL = URL(fileURLWithPath: storage.directory) }
        else { panel.directoryURL = userHome }
        if let screen = externalScreen() { panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - panel.frame.width / 2, y: screen.visibleFrame.midY - panel.frame.height / 2)) }
        NSApp.activate(ignoringOtherApps: true)
        let result = panel.runModal()
        isEditingStorage = false
        if result == .OK, let url = panel.url {
            do {
                let storage = try StorageLocation.choose(url)
                try storage.save()
                selectedReport = nil; historicalReport = nil; phase = .idle
                restoreCompletedReport()
                stickyMessage = L("newFolder", storage.directory)
            } catch { stickyMessage = L("unchanged", error.localizedDescription) }
        }
        showPopover()
    }
    @objc private func openStorageFolder() {
        do {
            let storage = try StorageLocation.load(); try storage.validate(createDirectory: true)
            NSWorkspace.shared.open(URL(fileURLWithPath: storage.directory)); popover.performClose(nil)
        } catch { stickyMessage = error.localizedDescription; showPopover() }
    }
    @objc private func cleanupRecordings() {
        guard !isBusy, phase != .recording, phase != .paused, !isEditingCleanup else { return }
        isEditingCleanup = true; popover.performClose(nil)
        defer { isEditingCleanup = false; showPopover() }
        do {
            let location = try StorageLocation.load()
            let protected = [sessionDirectory, selectedReport?.url.deletingLastPathComponent(), historicalReport?.url.deletingLastPathComponent()].compactMap { $0 }
            let cleaner = RecordingCleanup(location: location, protectedDirectories: protected)
            let listing = try cleaner.list()
            guard !listing.entries.isEmpty else {
                stickyMessage = L("noCleanup"); return
            }
            let alert = NSAlert()
            alert.messageText = L("cleanupTitle")
            alert.informativeText = L("cleanupMessage", location.directory)
            alert.addButton(withTitle: L("next")); alert.addButton(withTitle: L("cancel"))
            let height = CGFloat(listing.entries.count) * 48
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 470, height: height))
            var checkboxes: [NSButton] = []
            for (index, entry) in listing.entries.enumerated() {
                let y = height - CGFloat(index + 1) * 48
                let checkbox = NSButton(checkboxWithTitle: dateLabel(entry.startedAt), target: nil, action: nil)
                checkbox.frame = NSRect(x: 0, y: y + 22, width: 460, height: 24)
                checkbox.setAccessibilityLabel(L("selectRecording", dateLabel(entry.startedAt), entry.markCount))
                content.addSubview(checkbox); checkboxes.append(checkbox)
                let detail = NSTextField(labelWithString: L("markCount", entry.markCount, ByteCountFormatter.string(fromByteCount: entry.byteCount, countStyle: .file)))
                detail.frame = NSRect(x: 24, y: y + 3, width: 430, height: 18)
                detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor
                content.addSubview(detail)
            }
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: min(300, height)))
            scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder; scroll.documentView = content
            alert.accessoryView = scroll
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            let selected = zip(listing.entries, checkboxes).filter { $0.1.state == .on }.map(\.0)
            guard !selected.isEmpty else { stickyMessage = L("nothingRemoved"); return }
            let total = selected.reduce(Int64(0)) { $0 + $1.byteCount }
            let confirmation = NSAlert()
            confirmation.messageText = L("confirmTrash", selected.count)
            confirmation.informativeText = L("trashInfo", ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
            confirmation.addButton(withTitle: L("trash")); confirmation.addButton(withTitle: L("cancel"))
            guard confirmation.runModal() == .alertFirstButtonReturn else { return }
            let result = cleaner.moveToTrash(selected)
            stickyMessage = L("trashed", result.moved.count)
            if !result.failures.isEmpty { stickyMessage += L("trashErrors", result.failures.count, result.failures[0].message) }
        } catch { stickyMessage = L("cleanupError", error.localizedDescription) }
    }
    private func prompt(_ report: SavedReport) -> String {
        return L("prompt", report.url.path)
    }
    private func copyPrompt(_ report: SavedReport) -> Bool {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(prompt(report), forType: .string)
    }
    private func currentVerifiedReport() -> SavedReport? {
        guard let selectedReport, let verified = verifyReport(selectedReport.url) else { stickyMessage = L("unverified"); updateUI(); return nil }
        return verified
    }
    @objc private func copyAndReturn() {
        guard let report = currentVerifiedReport() else { return }
        guard copyPrompt(report) else { stickyMessage = L("copyError"); updateUI(); return }
        popover.performClose(nil)
        stickyMessage = returnTarget.returnAfterCopy() ? L("pasted") : L("manualPaste")
        if !report.warning.isEmpty { stickyMessage += "\n" + report.warning }
        updateUI()
    }
    @objc private func copyToExisting() {
        guard let report = currentVerifiedReport() else { return }
        stickyMessage = copyPrompt(report)
            ? L("anyChat")
            : L("copyError")
        if !report.warning.isEmpty { stickyMessage += "\n" + report.warning }
        updateUI()
    }
    @objc private func openPreview() {
        guard let report = currentVerifiedReport() else { return }
        let html = report.url.deletingLastPathComponent().appendingPathComponent("feedback-preview.html")
        NSWorkspace.shared.open(taskFiles.fileExists(atPath: html.path) ? html : report.url)
        popover.performClose(nil)
    }
    @objc private func openVideo() {
        guard let report = currentVerifiedReport() else { return }
        let folder = report.url.deletingLastPathComponent()
        let input = readDictionary(folder.appendingPathComponent("session-input.json")) ?? [:]
        let clipPaths = (input["recordingSegments"] as? [[String: Any]])?.compactMap { $0["path"] as? String } ?? [input["recordingPath"] as? String ?? "screen-recording.mp4"]
        let paths = clipPaths.map { folder.appendingPathComponent($0) }.filter { taskFiles.fileExists(atPath: $0.path) }
        if paths.count == 1 { NSWorkspace.shared.open(paths[0]); popover.performClose(nil) }
        else if !paths.isEmpty {
            let menu = NSMenu()
            for (index, url) in paths.enumerated() { let item = NSMenuItem(title: L("clip", index + 1), action: #selector(openClip(_:)), keyEquivalent: ""); item.target = self; item.representedObject = url; menu.addItem(item) }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: videoButton.bounds.height), in: videoButton)
        } else { stickyMessage = L("missingVideo"); updateUI() }
    }
    @objc private func openClip(_ sender: NSMenuItem) { if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url); popover.performClose(nil) } }
    @objc private func screenConfigurationChanged() {
        refreshScreenPicker()
        guard phase == .recording || phase == .savingMark || phase == .starting else { return }
        let current = availableDisplays().first { $0.info.identifier == sessionDisplayIdentifier }
        let changed = current.map { $0.info.id != displayID || $0.screen.frame != captureFrame || CGSize(width: CGDisplayPixelsWide($0.info.id), height: CGDisplayPixelsHigh($0.info.id)) != capturePixelSize } ?? true
        if changed {
            let message = current == nil ? L("displayPause") : L("layoutPause")
            overlay?.orderOut(nil)
            if phase == .recording || phase == .savingMark {
                storagePauseMessage = message + (isDrawing ? L("checkDrawing") : "")
                isDrawing = false; phase = .recording; closeSegment(reason: .pause)
            } else { fail(L("layoutAbort")) }
        }
    }
}

@main
struct ScreenFeedbackMain {
    private static func checkShortcuts() throws -> [String: Any] {
        var cases: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw appError("Shortcut check failed: " + name) }
            cases.append(name)
        }
        let letter = FeedbackShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: 0, keyLabel: "K")
        let custom = FeedbackShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(controlKey | shiftKey), keyLabel: "K")
        try check(FeedbackShortcut.activationDefault.isValidActivation && FeedbackShortcut.activationDefault.label == "⌃⌥F", "default_activation")
        try check(!letter.isValidActivation && letter.isSingleKey, "letter_only_scoped_exit")
        try check(!FeedbackShortcut(keyCode: UInt32(kVK_ANSI_K), modifiers: UInt32(shiftKey), keyLabel: "K").isValidActivation, "shift_only_activation_rejected")
        try check(FeedbackShortcut(keyCode: UInt32(kVK_F8), modifiers: 0, keyLabel: "F8").isValidActivation, "function_key_activation")
        try check(custom.isValidActivation && !custom.isSingleKey, "modified_key_not_single_exit")
        try check(FeedbackShortcut.escape.isSingleKey && FeedbackShortcut.space.isSingleKey, "escape_and_space")
        try check(custom.sameBinding(as: FeedbackShortcut(keyCode: custom.keyCode, modifiers: custom.modifiers, keyLabel: "k")), "binding_collision_ignores_label")
        let suite = "ScreenFeedback.ShortcutTest." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { throw appError("Test defaults unavailable") }
        defer { defaults.removePersistentDomain(forName: suite) }
        custom.store("activation", defaults: defaults)
        letter.store("exit", defaults: defaults)
        try check(FeedbackShortcut.load("activation", fallback: .activationDefault, singleKey: false, defaults: defaults) == custom, "activation_persistence")
        try check(FeedbackShortcut.load("exit", fallback: .escape, singleKey: true, defaults: defaults) == letter, "exit_persistence")
        letter.store("invalid", defaults: defaults)
        try check(FeedbackShortcut.load("invalid", fallback: .activationDefault, singleKey: false, defaults: defaults) == .activationDefault, "invalid_saved_activation_falls_back")
        let view = DrawingView(frame: .zero)
        view.exitShortcut = .space
        var exits = 0
        view.saveAndExit = { exits += 1 }
        func key(_ code: Int, text: String, flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: UInt16(code))!
        }
        try check(FeedbackShortcut.from(key(kVK_ANSI_F, text: "f", flags: [.control, .option])) == .activationDefault, "event_modifiers_and_letter_translation")
        try check(FeedbackShortcut.from(key(kVK_F8, text: "")).label == "F8", "event_function_key_label")
        view.keyDown(with: key(kVK_Escape, text: "\u{1b}"))
        try check(exits == 0, "other_key_does_not_exit")
        view.keyDown(with: key(kVK_Space, text: " ", flags: .control))
        try check(exits == 0, "modified_exit_key_ignored")
        view.keyDown(with: key(kVK_Space, text: " "))
        try check(exits == 1, "configured_single_key_requests_save")
        view.keyDown(with: key(kVK_Space, text: " "))
        try check(exits == 1, "pending_save_dispatches_only_once")
        view.keyDown(with: key(kVK_Space, text: " ", repeatKey: true))
        try check(exits == 1, "repeat_does_not_duplicate_save")
        view.acceptingInput = false
        view.keyDown(with: key(kVK_Space, text: " "))
        try check(exits == 1, "saving_state_ignores_exit")
        return ["ok": true, "cases": cases, "count": cases.count, "user_shortcuts_changed": false, "key_events_posted": false, "application_launched": false]
    }
    static func main() throws {
        #if PANEL_TEST
        if CommandLine.arguments.contains("--check-layout") {
            _ = NSApplication.shared
            do { try ScreenFeedbackApp().validateLayout() }
            catch { fputs(error.localizedDescription + "\n", stderr); exit(2) }
            return
        }
        #endif
        if CommandLine.arguments.contains("--inspect-displays") {
            let result = ScreenFeedbackApp().displayDiagnostics()
            print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
            return
        }
        if CommandLine.arguments.contains("--inspect-storage") {
            do {
                let location = try StorageLocation.load()
                let free = try location.validate(requiredBytes: StorageLocation.startReserve)
                let result: [String: Any] = ["ok": true, "directory": location.directory, "volume_uuid": location.volumeUUID, "available_bytes": free, "screen_capture_authorized": CGPreflightScreenCaptureAccess(), "application_launched": false]
                print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(2) }
            return
        }
        if CommandLine.arguments.contains("--check-shortcuts") || CommandLine.arguments.contains("--test-shortcuts") {
            do {
                let result = try checkShortcuts()
                print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
                return
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(2) }
        }
        if CommandLine.arguments.contains("--inspect-recovery") {
            let result = ScreenFeedbackApp().recoveryDiagnostics()
            print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
            exit(0)
        }
        if CommandLine.arguments.contains("--self-check") {
            do {
                let checks = try ProcessingRuntime().checks
                let ok = checks["python"] == true && checks["processor"] == true && L("start") != "start"
                let result: [String: Any] = ["ok": ok, "checks": checks, "transcriptionToolsPresent": checks.values.allSatisfy { $0 },
                    "locale": Languages.shared.code, "speech": Languages.shared.speech, "languages": Languages.names.map { $0.0 },
                    "screen_capture_started": false, "microphone_started": false, "hotkey_registered": false, "clipboard_changed": false]
                print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), encoding: .utf8)!)
                exit(ok ? 0 : 2)
            } catch { fputs("Self-check failed: \(error.localizedDescription)\n", stderr); exit(2) }
        }
        let application = NSApplication.shared
        let controller = ScreenFeedbackApp()
        application.delegate = controller
        application.setActivationPolicy(.accessory)
        application.run()
    }
}
