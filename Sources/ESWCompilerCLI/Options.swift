import Foundation
import ESWCompilerLib

struct Options {
    static let usage = """
    Usage: ESWCompilerCLI <input.esw|input.hesw> [--output <file.swift>] [--source-location] [--hesw]
           ESWCompilerCLI --batch --root <target-directory> --output <file.swift> <templates...>

    A batch with one --output for each template, in the same order, followed by one for ESWStyles
    writes a file per template, so that editing a template changes only its file.
    Pass --view-source <file.swift> for each source containing @ESWTemplate views.
    Pass --cache <file> to keep what each view source declares between runs.
    """
    var inputs: [String] = []
    var viewSources: [String] = []
    var outputs: [String] = []
    var cache: String?
    var root: String?
    var sourceLocations = false
    var syntax: TemplateSyntax?
    var batch = false
    var help = false

    init(arguments: [String]) throws {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--output", "--root", "--view-source", "--cache":
                guard index + 1 < arguments.count else {
                    throw ESWTemplateError("error: \(argument) requires a path")
                }
                index += 1
                if argument == "--output" { outputs.append(arguments[index]) }
                else if argument == "--view-source" { viewSources.append(arguments[index]) }
                else if argument == "--cache" { cache = arguments[index] }
                else { root = arguments[index] }
            case "--source-location": sourceLocations = true
            case "--hesw", "--heex": syntax = .hesw
            case "--batch": batch = true
            case "--help", "-h": help = true
            default:
                guard !argument.hasPrefix("--") else {
                    throw ESWTemplateError("error: unknown argument '\(argument)'")
                }
                inputs.append(argument)
            }
            index += 1
        }
        if help { return }
        guard batch || inputs.count == 1 else {
            throw ESWTemplateError("error: supply one template, or use --batch for multiple templates\n" + Self.usage)
        }
        guard !batch || syntax == nil else {
            throw ESWTemplateError("error: --batch selects syntax by file extension; --hesw is for single-file compilation")
        }
        guard outputs.count <= 1 || (batch && outputs.count == inputs.count + 1) else {
            throw ESWTemplateError("error: supply one --output, or with --batch one --output for each template followed by one for ESWStyles")
        }
    }

    func templateName(for path: String) throws -> String {
        let file = URL(fileURLWithPath: path).standardizedFileURL
        guard let root else { return file.lastPathComponent }
        let directory = URL(fileURLWithPath: root).standardizedFileURL
        let prefix = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        guard file.path.hasPrefix(prefix) else {
            throw ESWTemplateError("error: template '\(path)' is outside root '\(root)'")
        }
        var name = String(file.path.dropFirst(prefix.count))
        if name.hasPrefix("Views/") { name = String(name.dropFirst(6)) }
        return name
    }
}
