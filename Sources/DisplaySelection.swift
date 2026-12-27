import Foundation

struct CaptureDisplay: Equatable {
    let id: UInt32
    let identifier: String
    let name: String
    let isBuiltin: Bool
    let isMain: Bool
    var title: String {
        "\(isMain ? L("display.main") : L("display.secondary")) · \(isBuiltin ? L("display.builtin") : name)"
    }
}

struct DisplaySelection: Codable, Equatable {
    let identifier: String
    let name: String
    private static let automaticID = "auto-external"
    static var automatic: DisplaySelection {
        DisplaySelection(identifier: automaticID, name: L("display.automatic"))
    }
    static let defaultsKey = "captureDisplaySelection"
    func resolve(in displays: [CaptureDisplay]) -> CaptureDisplay? {
        guard identifier == Self.automaticID else { return displays.first { $0.identifier == identifier } }
        return displays.first { !$0.isMain && !$0.isBuiltin }
            ?? displays.first { !$0.isBuiltin }
            ?? displays.first { $0.isMain }
            ?? displays.first
    }
    static func load(defaults: UserDefaults = .standard) -> DisplaySelection {
        guard let data = defaults.data(forKey: defaultsKey), let value = try? JSONDecoder().decode(Self.self, from: data), !value.identifier.isEmpty else { return .automatic }
        return value.identifier == automaticID ? .automatic : value
    }
    func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
