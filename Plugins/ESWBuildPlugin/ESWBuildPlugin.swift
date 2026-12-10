import Foundation
import PackagePlugin

@main
struct ESWBuildPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }
        let templates = target.sourceFiles.filter {
            ["esw", "hesw", "heex"].contains($0.url.pathExtension)
        }.map(\.url).sorted { $0.path < $1.path }
        let viewSources = target.sourceFiles.map(\.url).filter {
            $0.pathExtension == "swift"
        }.sorted { $0.path < $1.path }
        guard !templates.isEmpty || !viewSources.isEmpty else { return [] }
        let tool = try context.tool(named: "ESWCompilerCLI")
        let directory = context.pluginWorkDirectoryURL
        // One file per template, so that editing a template makes Swift compile only that one again.
        // File names must be unique in a module, so each is the template's path under the target
        // with "/" written as "+". A literal "+" or "=" gets a leading "=" to keep names distinct.
        let root = target.directoryURL.path
        let outputs = templates.map { template in
            let path = template.path.hasPrefix(root + "/") ? String(template.path.dropFirst(root.count + 1)) : template.path
            let name = path.replacingOccurrences(of: "=", with: "==").replacingOccurrences(of: "+", with: "=+")
                .replacingOccurrences(of: "/", with: "+")
            return directory.appending(path: name + ".swift")
        } + [directory.appending(path: "ESWStyles.swift")]
        return [.buildCommand(
            displayName: "Compiling ESW templates for \(target.name)",
            executable: tool.url,
            arguments: ["--batch", "--root", root, "--source-location",
                        "--cache", directory.appending(path: "ESWSources.json").path]
                + outputs.flatMap { ["--output", $0.path] }
                + viewSources.flatMap { ["--view-source", $0.path] } + templates.map(\.path),
            inputFiles: templates + viewSources,
            outputFiles: outputs
        )]
    }
}
