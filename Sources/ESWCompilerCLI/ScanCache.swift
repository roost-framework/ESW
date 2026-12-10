import Foundation
import ESWCompilerLib

/// What one Swift source contributes to generation.
struct SourceScan: Codable {
    /// The source's size and modification time when it was parsed.
    var stamp: String
    var views: [TemplateView]
    var signatures: ComponentSignatures
}

/// Scans kept between runs. Parsing every Swift source of a target takes far longer than
/// generating its templates, and a build usually changes one source.
struct ScanCache: Codable {
    /// The tool that wrote these scans. Another build of the tool may parse differently.
    var tool = ScanCache.stamp(Bundle.main.executablePath ?? "")
    var sources: [String: SourceScan] = [:]

    init() {}

    /// The scans at `path`, or nil when there are none this tool can trust.
    init?(path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let cache = try? JSONDecoder().decode(ScanCache.self, from: data), cache.tool == ScanCache().tool else { return nil }
        self = cache
    }

    /// A failure to save only costs the next run its speed, so it is not an error.
    func save(to path: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else { return }
        try? ESWCompilerCLI.write(String(decoding: data, as: UTF8.self), to: path)
    }

    /// Size and modification time, which is also what the build system compares.
    static func stamp(_ path: String) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? -1
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
        return "\(size) \(modified)"
    }
}
