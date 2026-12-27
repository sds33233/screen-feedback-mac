#if PANEL_TEST
extension ScreenFeedbackApp {
    /// Instantiate actual AppKit controls without installing a status item, showing a
    /// window, opening a recording, writing to the system clipboard or binding keys.
    func validateLayout() throws {
        buildPanel()
        let sample = SavedReport(url: URL(fileURLWithPath: "/tmp/example/feedback-report.md"),
                                 startedAt: 1_700_000_000_000, count: 3, warning: "")
        let code = Languages.shared.code
        guard languagePicker.numberOfItems == Languages.names.count + 1,
              speechPicker.numberOfItems == Languages.speechNames.count + 1,
              handoffButton.title == L("copyReturn") else { throw appError("Unexpected picker data") }
        for state in [Phase.idle, .recording, .paused, .processing, .ready] {
            phase = state
            selectedReport = state == .ready ? sample : nil
            stickyMessage = state == .ready ? L("copied", 3) : L("welcome")
            updateUI()
            guard languagePicker.isEnabled == (state == .idle || state == .ready),
                  languagePicker.isEnabled == speechPicker.isEnabled,
                  resultSection.isHidden == (state != .ready) else { throw appError("Bad controls for \(state)") }
            guard let doc = scroll.documentView else { throw appError("Missing panel document") }
            storageLabel.stringValue = L("saveTo", "~/Movies/Screen Feedback")
            doc.layoutSubtreeIfNeeded()
            let size = doc.frame.size
            guard size.height > 260 && size.width > 400 else { throw appError("Invalid panel size \(size)") }
            var overflow = [String]()
            func inspect(_ view: NSView) {
                guard !view.isHidden else { return }
                if let button = view as? NSButton, !(button is NSPopUpButton) {
                    let required = (button.title as NSString).size(withAttributes: [.font: button.font ?? NSFont.systemFont(ofSize: 13)]).width
                    if required + 16 > button.bounds.width { overflow.append("\(button.title) \(required) \(button.bounds.width)") }
                }
                if let stack = view as? NSStackView { stack.arrangedSubviews.forEach(inspect) }
            }
            inspect(contentStack)
            guard overflow.isEmpty else { throw appError("Button text overflow \(code) \(state) \(overflow)") }
            if let out = ProcessInfo.processInfo.environment["PANEL_TEST_DIR"], state == .ready,
               let bitmap = doc.bitmapImageRepForCachingDisplay(in: doc.bounds) {
                doc.cacheDisplay(in: doc.bounds, to: bitmap)
                let url = URL(fileURLWithPath: out).appendingPathComponent("\(code).png")
                try bitmap.representation(using: .png, properties: [:])?.write(to: url)
            }
        }
        print("\(code) · five native panel states verified")
    }
}
#endif
