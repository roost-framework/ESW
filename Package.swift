// swift-tools-version: 6.3

import CompilerPluginSupport
import PackageDescription

let package = Package(
    name: "swift-esw",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "ESWLive", targets: ["ESWLive"]),
        .library(
            name: "ESW",
            targets: ["ESW"]
        ),
        .library(
            name: "ESWCompilerLib",
            targets: ["ESWCompilerLib"]
        ),
        // Renderer naming rule (`studio.esw` -> `renderStudio`); no dependencies, so tools can use it without swift-syntax.
        .library(name: "ESWNaming", targets: ["ESWNaming"]),
        .plugin(
            name: "ESWBuildPlugin",
            targets: ["ESWBuildPlugin"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "600.0.0"),
    ],
    targets: [
        .target(name: "ESWLive", dependencies: ["ESW"], resources: [.copy("Resources")]),
        .testTarget(name: "ESWLiveTests", dependencies: ["ESWLive"]),
        // Runtime library — ESWValue + escape() + macro declarations.
        .target(
            name: "ESW",
            dependencies: ["ESWMacros"]
        ),

        // Compile-time macro implementation — #render and #esw.
        .macro(
            name: "ESWMacros",
            dependencies: [
                .product(name: "SwiftDiagnostics", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntaxMacros", package: "swift-syntax"),
                .product(name: "SwiftCompilerPlugin", package: "swift-syntax"),
                "ESWCompilerLib",
            ]
        ),

        // Tokenizer + code generator, testable library.
        .target(name: "ESWNaming"),
        .target(
            name: "ESWCompilerLib",
            dependencies: [
                "ESWNaming",
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
            ]
        ),

        // Thin CLI wrapper around ESWCompilerLib.
        .executableTarget(
            name: "ESWCompilerCLI",
            dependencies: ["ESWCompilerLib"]
        ),

        // SPM Build Tool Plugin.
        .plugin(
            name: "ESWBuildPlugin",
            capability: .buildTool(),
            dependencies: ["ESWCompilerCLI"]
        ),

        // Tests
        .testTarget(
            name: "ESWTests",
            dependencies: ["ESW"]
        ),
        .testTarget(
            name: "ESWCompilerLibTests",
            dependencies: ["ESWCompilerLib"]
        ),

        // Rendering benchmark: swift run -c release ESWBenchmarks
        .executableTarget(
            name: "ESWBenchmarks",
            dependencies: ["ESW"],
            path: "Benchmarks/ESWBenchmarks"
        ),
    ],
    swiftLanguageModes: [.v6]
)
