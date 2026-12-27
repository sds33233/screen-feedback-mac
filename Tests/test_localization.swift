import Foundation

@main
struct LocalizationTests {
    static func main() throws {
        let domain = "ScreenFeedback.Languages." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var count = 0
        func check(_ ok: Bool, _ message: String) {
            precondition(ok, message)
            count += 1
        }
        let languages = Languages(defaults: defaults, preferred: ["xx", "zh-HK"])
        check(languages.code == "zh-Hant", "system fallback")
        check(languages.speech == "auto", "speech detection default")
        for (tag, expected) in [("zh_CN", "zh-Hans"), ("zh-TW", "zh-Hant"), ("zh-Hans-HK", "zh-Hans"),
                                ("zh-MO", "zh-Hant"), ("ja-JP", "ja"), ("pt-PT", "pt-BR"), ("xx", "en")] {
            check(Languages.resolve([tag]) == expected, tag)
        }
        for (code, _) in Languages.names {
            languages.setUI(code)
            languages.setSpeech("es")
            let reopened = Languages(defaults: defaults)
            check(reopened.code == code && reopened.speech == "es", "persisted language pair")
            let path = "/tmp/テスト {0} {1} & café/feedback-report.md"
            check(reopened.text("prompt", [path]).contains(path), "path unchanged")
            check(!reopened.text("copyReturn").lowercased().contains("codex"), "app-independent action")
            check(reopened.text("display.builtin") != "display.builtin", "display labels")
            check(reopened.text("copied", [42]).contains("42"), "mark count")
            check(reopened.text("start") != "start", "main button")
        }
        for (code, _) in Languages.speechNames {
            languages.setSpeech(code)
            check(Languages(defaults: defaults).speech == code, "speech persisted")
        }
        languages.setUI("zh-Hans")
        check(languages.text("copyReturn") == "复制并返回", "Chinese generic action")
        languages.setUI("system")
        check(languages.code == "zh-Hant", "restore system")
        languages.setSpeech("auto")
        languages.setSpeech("../../en")
        check(languages.speech == "auto", "unrecognized speech code ignored")
        print("{\"ok\":true,\"count\":\(count)}")
    }
}
