import Foundation

struct ProcessingRuntime {
    let python: String
    let processor: String
    let whisper: String
    let model: String
    let ffmpeg: String

    init() throws {
        let fm = FileManager.default
        let support = StorageLocation.configURL.deletingLastPathComponent()
        let config = support.appendingPathComponent("runtime-config.json")
        var overrides: [String: String] = [:]
        if fm.fileExists(atPath: config.path) {
            overrides = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: config))
            guard overrides.values.allSatisfy({ $0.hasPrefix("/") }) else {
                throw StorageLocation.error(L("badConfig"))
            }
        }
        func tool(_ key: String, _ name: String, extra: [String] = []) -> String {
            if let override = overrides[key] { return override }
            let candidates = ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name } + extra
            return candidates.first(where: fm.isExecutableFile(atPath:)) ?? candidates[0]
        }
        python = tool("python", "python3", extra: ["/usr/bin/python3"])
        ffmpeg = tool("ffmpeg", "ffmpeg")
        whisper = tool("whisperBinary", "whisper-cli")
        model = overrides["whisperModel"] ?? support.appendingPathComponent("ggml-base.bin").path
        processor = (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("process_session.py").path
    }

    var checks: [String: Bool] {
        let fm = FileManager.default
        return ["python": fm.isExecutableFile(atPath: python), "processor": fm.isReadableFile(atPath: processor),
                "whisperBinary": fm.isExecutableFile(atPath: whisper), "whisperModel": fm.isReadableFile(atPath: model),
                "ffmpeg": fm.isExecutableFile(atPath: ffmpeg)]
    }

    func arguments(_ directory: URL, languages: Languages) -> [String] {
        ["-I", "-B", processor, directory.path, "--locale", languages.code, "--speech-language", languages.speech,
         "--whisper-binary", whisper, "--model", model, "--ffmpeg", ffmpeg]
    }
}
