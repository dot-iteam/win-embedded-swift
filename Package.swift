// swift-tools-version: 6.2

import Foundation
import PackageDescription

#if os(Windows)
let environment = ProcessInfo.processInfo.environment
let compiler = environment["WIN_EMBEDDED_SWIFTC"] ?? environment["SWIFT_EXEC"] ??
    environment.first(where: { $0.key.lowercased() == "path" })?.value
        .split(separator: ";")
        .map { URL(fileURLWithPath: String($0)).appendingPathComponent("swiftc.exe").path }
        .first(where: { FileManager.default.fileExists(atPath: $0) })

struct TargetInfo: Decodable {
    struct Paths: Decodable { let runtimeResourcePath: String }
    let paths: Paths
}

func embeddedResourceDirectory() throws -> String {
    if let override = environment["WIN_EMBEDDED_SWIFT_RESOURCE_DIR"] { return override }
    guard let compiler else { throw CocoaError(.fileNoSuchFile) }
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: compiler)
    process.arguments = ["-print-target-info", "-enable-experimental-feature", "Embedded"]
    process.standardOutput = output
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return try JSONDecoder().decode(TargetInfo.self, from: data).paths.runtimeResourcePath
}

let resource = try embeddedResourceDirectory()
let modules = URL(fileURLWithPath: resource).appendingPathComponent("embedded").path
#if arch(arm64)
let nativeTarget = "aarch64-unknown-windows-msvc"
#else
let nativeTarget = "x86_64-unknown-windows-msvc"
#endif
let target = environment["WIN_EMBEDDED_SWIFT_TARGET"] ?? nativeTarget
let isARM64 = target == "aarch64-unknown-windows-msvc"
precondition(isARM64 || target == "x86_64-unknown-windows-msvc", "Select a supported Windows target triple.")
let artifacts = isARM64 ? URL(fileURLWithPath: modules).appendingPathComponent(target).path : modules
let shims = URL(fileURLWithPath: artifacts).appendingPathComponent("InternalShims").path
let coreFlags = ["-wmo", "-resource-dir", resource, "-libc", "MT"]
let embedded: [SwiftSetting] = [
    .enableExperimentalFeature("Embedded"),
    .unsafeFlags(coreFlags),
]
let link: [LinkerSetting] = [
    .unsafeFlags(["-enable-experimental-feature", "Embedded", "-resource-dir", resource,
                  "-nostartfiles", "-libc", "MT", "-L", artifacts]),
    .linkedLibrary("WinEmbeddedSwiftPlatform"),
    .linkedLibrary("kernel32"),
]
let hostObject = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(isARM64 ? ".build/WindowsHost-arm64.obj" : ".build/WindowsHost.obj").path
let nativeSwift = ["WinEmbeddedSwift.swift", "CoreRecipe.swift", "ConcurrencyRecipe.swift"]

let package = Package(
    name: "win-embedded-swift",
    products: [
        .executable(name: "win-embedded-swift", targets: ["WinEmbeddedSwift"]),
        .executable(name: "embedded-desktop", targets: ["EmbeddedDesktop"]),
        .executable(name: "embedded-concurrency", targets: ["EmbeddedConcurrency"]),
    ],
    targets: [
        .systemLibrary(name: "WindowsHost", path: "Native"),
        .executableTarget(
            name: "WinEmbeddedSwift",
            dependencies: ["WindowsHost"],
            path: "Native",
            exclude: ["WindowsHost.zig", "WindowsHost.h", "module.modulemap"],
            sources: nativeSwift,
            swiftSettings: embedded + [.define("WIN_EMBEDDED_SWIFT_PACKAGE"), .unsafeFlags(["-parse-as-library"])],
            linkerSettings: link + [
                .linkedLibrary("WinEmbeddedSwiftConcurrency"),
                .linkedLibrary("mincore"),
                .unsafeFlags([hostObject, "-Xlinker", "/STACK:4194304"]),
            ]
        ),
        .executableTarget(
            name: "EmbeddedDesktop",
            path: "Examples",
            exclude: ["Concurrency.swift", "README.md"],
            sources: ["Desktop.swift"],
            swiftSettings: embedded,
            linkerSettings: link
        ),
        .executableTarget(
            name: "EmbeddedConcurrency",
            path: "Examples",
            exclude: ["Desktop.swift", "README.md"],
            sources: ["Concurrency.swift"],
            swiftSettings: embedded + [.unsafeFlags(["-I", shims, "-parse-as-library"])],
            linkerSettings: link + [.linkedLibrary("WinEmbeddedSwiftConcurrency"), .linkedLibrary("mincore")]
        ),
    ]
)
#else
#error("win-embedded-swift requires an x64 or ARM64 Windows Swift toolchain and Visual Studio C++ tools.")
#endif
