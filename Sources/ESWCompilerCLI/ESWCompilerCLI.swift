import Foundation
import ESWCompilerLib

@main
struct ESWCompilerCLI {
    static func main() {
        do {
            let options = try Options(arguments: Array(CommandLine.arguments.dropFirst()))
            if options.help {
                print(Options.usage)
                return
            }
            let inputPaths = Set(options.inputs.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
            var views: [String: TemplateView] = [:]
            let previous = options.cache.flatMap(ScanCache.init(path:))
            var scans = ScanCache()
            for sourceFile in options.viewSources {
                let stamp = ScanCache.stamp(sourceFile)
                let scan: SourceScan
                if let kept = previous?.sources[sourceFile], kept.stamp == stamp {
                    scan = kept
                } else {
                    let source = try String(contentsOfFile: sourceFile, encoding: .utf8)
                    scan = SourceScan(stamp: stamp, views: try TemplateView.discover(source: source, sourceFile: sourceFile),
                                      signatures: ComponentSignatures(sources: [source]))
                }
                scans.sources[sourceFile] = scan
                for view in scan.views {
                    let path = URL(fileURLWithPath: sourceFile).deletingLastPathComponent()
                        .appendingPathComponent(view.templatePath!).standardizedFileURL.path
                    guard inputPaths.contains(path) else {
                        throw ESWTemplateError("\(sourceFile):1:1: error: template '\(view.templatePath!)' is missing or is not a template input in this target")
                    }
                    if let previous = views[path] {
                        throw ESWTemplateError("\(sourceFile):1:1: error: template '\(view.templatePath!)' is already associated with '\(previous.typeName)' in '\(previous.sourceFile)'")
                    }
                    views[path] = view
                }
            }
            var templates = try options.inputs.map { path in
                let view = views[URL(fileURLWithPath: path).standardizedFileURL.path]
                return TemplateSource(name: try options.templateName(for: path),
                                      source: try String(contentsOfFile: path, encoding: .utf8),
                                      sourceFile: path, view: view)
            }
            if options.batch, options.sourceLocations, let output = options.outputs.first {
                templates = try linkSourceLocations(templates, beside: output)
            }
            let components = ComponentSignatures(merging: scans.sources.values.map(\.signatures))
            if options.outputs.count > 1 {
                let files = try compileTemplateFiles(templates, emitSourceLocations: options.sourceLocations, components: components)
                let outputs = Dictionary(zip(options.inputs, options.outputs)) { first, _ in first }
                for file in files {
                    try write(file.swift, to: file.sourceFile.flatMap { outputs[$0] } ?? options.outputs[options.inputs.count])
                }
            } else {
                let result: String
                if options.batch {
                    result = try compileTemplates(templates, emitSourceLocations: options.sourceLocations, components: components)
                } else {
                    let template = templates[0]
                    result = try compile(source: template.source, filename: template.name, sourceFile: template.sourceFile,
                                         emitSourceLocations: options.sourceLocations, syntax: options.syntax, view: template.view,
                                         components: components)
                }
                if let output = options.outputs.first {
                    try write(result, to: output)
                } else {
                    print(result, terminator: "")
                }
            }
            if let cache = options.cache { scans.save(to: cache) }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }

    /// Keep a Swift diagnostic clickable when several templates have the same basename.
    private static func linkSourceLocations(_ inputs: [TemplateSource], beside output: String) throws -> [TemplateSource] {
        let folder = URL(fileURLWithPath: output).deletingLastPathComponent().appendingPathComponent("ESWSourceLinks")
        let templates = locatingTemplates(inputs, directory: folder.path + "/")
        let manager = FileManager.default
        for template in templates {
            guard let link = template.locationFile else { continue }
            let source = URL(fileURLWithPath: template.sourceFile).standardizedFileURL.path
            if let target = try? manager.destinationOfSymbolicLink(atPath: link) {
                if target == source { continue }
                try manager.removeItem(atPath: link)
            }
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try manager.createSymbolicLink(atPath: link, withDestinationPath: source)
        }
        return templates
    }

    /// Leaves a file that already has these contents alone: a new modification time
    /// would make Swift compile it again.
    static func write(_ contents: String, to path: String) throws {
        let data = Data(contents.utf8)
        guard FileManager.default.contents(atPath: path) != data else { return }
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
