import Foundation

/// Interface language and spoken language are independent. OS consent sheets use
/// the app bundle's localized InfoPlist.strings and follow macOS preferences.
final class Languages {
    static let shared = Languages()
    static let names: [(String, String)] = [
        ("en", "English"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"),
        ("ja", "日本語"), ("ko", "한국어"), ("es", "Español"),
        ("fr", "Français"), ("de", "Deutsch"), ("pt-BR", "Português (Brasil)"),
        ("it", "Italiano"), ("ru", "Русский")
    ]
    static let speechNames: [(String, String)] = [
        ("en", "English"), ("zh", "中文"), ("ja", "日本語"), ("ko", "한국어"),
        ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
        ("pt", "Português"), ("it", "Italiano"), ("ru", "Русский")
    ]
    private let defaults: UserDefaults
    private let preferred: [String]
    private let root: URL
    private var strings: [String: String] = [:]
    private(set) var code = "en"
    private(set) var choice = "system"
    private(set) var speech = "auto"

    static func resolve(_ preferences: [String]) -> String {
        for value in preferences {
            let parts = value.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
            guard let base = parts.first else { continue }
            if base == "zh" {
                if parts.contains("hans") { return "zh-Hans" }
                return parts.contains(where: { ["hant", "tw", "hk", "mo"].contains($0) }) ? "zh-Hant" : "zh-Hans"
            }
            if base == "pt" { return "pt-BR" }
            if let lang = names.first(where: { $0.0 == base }) { return lang.0 }
        }
        return "en"
    }

    init(defaults: UserDefaults = .standard, preferred: [String] = Locale.preferredLanguages, resources: URL? = nil) {
        self.defaults = defaults
        self.preferred = preferred
        let bundled = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("i18n")
        let source = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/i18n")
        root = resources ?? (Bundle.main.bundleURL.pathExtension == "app" ? bundled : source)
        let lang = defaults.string(forKey: "uiLanguage") ?? "system"
        let spoken = defaults.string(forKey: "speechLanguage") ?? "auto"
        if Self.speechNames.contains(where: { $0.0 == spoken }) { speech = spoken }
        if Self.names.contains(where: { $0.0 == lang }) { choice = lang }
        reload()
    }
    func setUI(_ value: String) {
        guard value == "system" || Self.names.contains(where: { $0.0 == value }) else { return }
        choice = value
        defaults.set(value, forKey: "uiLanguage")
        reload()
    }
    func setSpeech(_ value: String) {
        guard value == "auto" || Self.speechNames.contains(where: { $0.0 == value }) else { return }
        speech = value
        defaults.set(value, forKey: "speechLanguage")
    }
    private func reload() {
        code = choice == "system" ? Self.resolve(preferred) : choice
        strings.removeAll(keepingCapacity: true)
        for locale in (code == "en" ? ["en"] : ["en", code]) {
            for table in ["ui", "storage"] {
                let path = root.appendingPathComponent("\(table)/\(locale).json")
                guard let data = try? Data(contentsOf: path),
                      let catalog = try? JSONDecoder().decode([String: String].self, from: data) else { continue }
                strings.merge(catalog) { _, new in new }
            }
        }
    }
    // Substitute once, so a file name containing another placeholder stays intact.
    private static let placeholder = try! NSRegularExpression(pattern: #"\{([0-9]+)\}"#)
    func text(_ key: String, _ arguments: [Any] = []) -> String {
        let source = strings[key] ?? key
        guard !arguments.isEmpty else { return source }
        var result = source
        for match in Self.placeholder.matches(in: source, range: NSRange(source.startIndex..., in: source)).reversed() {
            guard let number = Range(match.range(at: 1), in: source), let index = Int(source[number]),
                  arguments.indices.contains(index), let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: String(describing: arguments[index]))
        }
        return result
    }
}

func L(_ key: String, _ arguments: Any...) -> String {
    Languages.shared.text(key, arguments)
}
