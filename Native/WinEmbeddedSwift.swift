import WindowsHost

private let x64Target = "x86_64-unknown-windows-msvc"
private let arm64Target = "aarch64-unknown-windows-msvc"
let verifiedReleaseTag = "swift-6.4.2-RELEASE"
private let verifiedReleaseArchiveHash = "c9c0c37995aa69994807eeb62c1e7e89bdd9f1a366dd8fc98a4bf65753dc6cbb"
let platformLibrary = "WinEmbeddedSwiftPlatform.lib"
let concurrencyLibrary = "WinEmbeddedSwiftConcurrency.lib"
private let legacyPlatformLibrary = "SwiftlyEmbeddedWindows.lib"
private let legacyConcurrencyLibrary = "EmbeddedConcurrency.lib"
private let manifestName = "win-embedded-swift.json"
private let embeddedFlags = ["-enable-experimental-feature", "Embedded"]

struct Failure: Error {
    let message: String
    let status: Int32
    init(_ message: String, status: Int32 = 1) {
        self.message = message
        self.status = status
    }
}

func cString<T>(_ text: String, _ body: (UnsafePointer<CChar>) -> T) -> T {
    var bytes = text.utf8.map { CChar(bitPattern: $0) }
    bytes.append(0)
    return bytes.withUnsafeBufferPointer { body($0.baseAddress!) }
}

private func decoded(_ pointer: UnsafePointer<CChar>) -> String {
    var length = 0
    while pointer[length] != 0 { length += 1 }
    return pointer.withMemoryRebound(to: UInt8.self, capacity: length + 1) {
        String(decoding: UnsafeBufferPointer(start: $0, count: length), as: UTF8.self)
    }
}

private func decoded(_ buffer: UnsafeMutableBufferPointer<CChar>) -> String? {
    guard let end = buffer.firstIndex(of: 0), let start = buffer.baseAddress else { return nil }
    return start.withMemoryRebound(to: UInt8.self, capacity: end + 1) {
        String(decoding: UnsafeBufferPointer(start: $0, count: end), as: UTF8.self)
    }
}

private let pathCapacity = 98_305
private let textCapacity = 262_144

private func hostString(capacity: Int, _ operation: (UnsafeMutablePointer<CChar>, Int) -> Int32) -> String? {
    withUnsafeTemporaryAllocation(of: CChar.self, capacity: capacity) { buffer in
        guard let base = buffer.baseAddress, operation(base, capacity) != 0 else { return nil }
        return decoded(buffer)
    }
}

func read(_ path: String) -> String? {
    hostString(capacity: textCapacity) { out, count in cString(path) { host_read($0, out, count) } }
}
private func environment(_ key: String) -> String? {
    hostString(capacity: pathCapacity) { out, count in cString(key) { host_getenv($0, out, count) } }
}
func file(_ path: String) -> Bool { cString(path) { host_is_file($0) != 0 } }
private func directory(_ path: String) -> Bool { cString(path) { host_is_directory($0) != 0 } }
func mkdir(_ path: String) -> Bool { cString(path) { host_mkdir($0) != 0 } }
private func hash(_ path: String) -> String? {
    hostString(capacity: 65) { out, count in cString(path) { host_sha256($0, out, count) } }
}
private func absolute(_ path: String) -> String? {
    guard let full = hostString(capacity: pathCapacity, { out, count in
        cString(path) { host_absolute_path($0, out, count) }
    }) else { return nil }
    var bytes = Array(full.utf8)
    while bytes.count > 3 && (bytes.last == 47 || bytes.last == 92) { bytes.removeLast() }
    return String(decoding: bytes, as: UTF8.self)
}
func executable(_ name: String) -> String? {
    hostString(capacity: pathCapacity) { out, count in cString(name) { host_executable($0, out, count) } }
}

private func setEnvironment(_ key: String, _ value: String?) {
    cString(key) { name in
        if let value {
            _ = cString(value) { host_setenv(name, $0) }
        } else {
            _ = host_setenv(name, nil)
        }
    }
}

func join(_ directory: String, _ name: String) -> String { directory + "/" + name }

func parent(_ path: String) -> String {
    let bytes = Array(path.utf8)
    guard let end = bytes.lastIndex(where: { $0 == 47 || $0 == 92 }) else { return "." }
    return String(decoding: bytes[..<end], as: UTF8.self)
}

private func run(_ arguments: [String], capture: Bool = false) -> (Int32, String?) {
    var packed: [CChar] = []
    for argument in arguments {
        packed.append(contentsOf: argument.utf8.map { CChar(bitPattern: $0) })
        packed.append(0)
    }
    return packed.withUnsafeBufferPointer { packed in
        if !capture {
            return (host_run(Int32(arguments.count), packed.baseAddress!, packed.count, nil, 0), nil)
        }
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: textCapacity) { output in
            let base = output.baseAddress!
            let status = host_run(Int32(arguments.count), packed.baseAddress!, packed.count, base, output.count)
            return (status, status == 0 ? decoded(output) : nil)
        }
    }
}

func checked(_ arguments: [String], _ message: String) throws(Failure) {
    let (status, _) = run(arguments)
    if status != 0 { throw Failure(message, status: status) }
}

// Swift's target-info and our install manifest contain unique string keys.
// Decode the JSON strings, including backslashes and UTF-16 escape pairs.
private func jsonString(_ document: String, key: String) -> String? {
    let bytes = Array(document.utf8)
    let needle = Array(("\"" + key + "\"").utf8)
    func skipSpace(_ index: inout Int) {
        while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
    }
    func hex(_ index: inout Int) -> UInt32? {
        guard index + 4 <= bytes.count else { return nil }
        var scalar: UInt32 = 0
        for _ in 0..<4 {
            let byte = bytes[index]
            let digit: UInt8
            switch byte {
            case 48...57: digit = byte - 48
            case 65...70: digit = byte - 55
            case 97...102: digit = byte - 87
            default: return nil
            }
            scalar = scalar * 16 + UInt32(digit)
            index += 1
        }
        return scalar
    }
    guard bytes.count > needle.count else { return nil }
    for start in 0...(bytes.count - needle.count) {
        guard bytes[start] == 34, bytes[start..<(start + needle.count)].elementsEqual(needle) else { continue }
        var i = start + needle.count
        skipSpace(&i)
        guard i < bytes.count && bytes[i] == 58 else { continue }
        i += 1
        skipSpace(&i)
        guard i < bytes.count && bytes[i] == 34 else { return nil }
        i += 1
        var result: [UInt8] = []
        while i < bytes.count {
            let byte = bytes[i]
            i += 1
            if byte == 34 { return String(decoding: result, as: UTF8.self) }
            if byte != 92 {
                guard byte >= 32 else { return nil }
                result.append(byte)
                continue
            }
            guard i < bytes.count else { return nil }
            let escape = bytes[i]
            i += 1
            switch escape {
            case 34, 47, 92: result.append(escape)
            case 98: result.append(8)
            case 102: result.append(12)
            case 110: result.append(10)
            case 114: result.append(13)
            case 116: result.append(9)
            case 117:
                guard var code = hex(&i) else { return nil }
                if (0xd800...0xdbff).contains(code) {
                    guard i + 2 <= bytes.count && bytes[i] == 92 && bytes[i + 1] == 117 else { return nil }
                    i += 2
                    guard let low = hex(&i), (0xdc00...0xdfff).contains(low) else { return nil }
                    code = 0x10000 + (code - 0xd800) * 0x400 + low - 0xdc00
                }
                guard code != 0, let scalar = Unicode.Scalar(code) else { return nil }
                result.append(contentsOf: String(scalar).utf8)
            default: return nil
            }
        }
        return nil
    }
    return nil
}

private func jsonQuote(_ value: String) -> String {
    let hex = Array("0123456789abcdef".utf8)
    var result: [UInt8] = [34]
    for byte in value.utf8 {
        if byte < 32 {
            result.append(contentsOf: [92, 117, 48, 48, hex[Int(byte / 16)], hex[Int(byte % 16)]])
        } else {
            if byte == 34 || byte == 92 { result.append(92) }
            result.append(byte)
        }
    }
    result.append(34)
    return String(decoding: result, as: UTF8.self)
}

private struct SearchOptions {
    var targetTriple: String?
    var sdk: String?
    var resource: String?
    var staticStdlib = false

    var arguments: [String] {
        var result: [String] = []
        if let targetTriple { result += ["-target", targetTriple] }
        if let sdk { result += ["-sdk", sdk] }
        if let resource { result += ["-resource-dir", resource] }
        if staticStdlib { result += ["-static-stdlib"] }
        return result
    }
}

private struct SetupOptions {
    var archive: String?
    var archiveSHA256: String?
    var concurrency = false
    var swiftSource: String?
    var llvmSource: String?
    var llvmBuild: String?
}

private func parseOptions(_ arguments: [String], isSetup: Bool) throws(Failure) -> (SearchOptions, SetupOptions) {
    var search = SearchOptions()
    var setup = SetupOptions()
    var i = 0
    while i < arguments.count {
        let arg = arguments[i]
        i += 1
        if arg == "--" && !isSetup { break }
        if arg == "--concurrency" && isSetup { setup.concurrency = true; continue }
        if arg == "-static-stdlib" { search.staticStdlib = true; continue }
        let searchKeys = ["-target", "-sdk", "-resource-dir"]
        let setupKeys = ["--archive", "--archive-sha256", "--swift-source", "--llvm-source-include", "--llvm-build-include"]
        if !searchKeys.contains(arg) && !(isSetup && setupKeys.contains(arg)) {
            if isSetup { throw Failure("Unknown setup option: \(arg)") }
            continue
        }
        guard i < arguments.count else { throw Failure("\(arg) requires a value.") }
        let value = arguments[i]
        i += 1
        switch arg {
        case "-target": search.targetTriple = value
        case "-sdk": search.sdk = value
        case "-resource-dir": search.resource = value
        case "--archive": setup.archive = value
        case "--archive-sha256": setup.archiveSHA256 = value
        case "--swift-source": setup.swiftSource = value
        case "--llvm-source-include": setup.llvmSource = value
        case "--llvm-build-include": setup.llvmBuild = value
        default: break
        }
    }
    if setup.concurrency && (setup.swiftSource == nil || setup.llvmSource == nil || setup.llvmBuild == nil) {
        throw Failure("--concurrency requires --swift-source, --llvm-source-include and --llvm-build-include.")
    }
    return (search, setup)
}

struct Toolchain {
    let compiler: String
    let identity: String
    let version: String
    let releaseTag: String
    let sdk: String
    let resource: String
    let target: String

    var destination: String { join(resource, "embedded") }
    var artifacts: String { target == x64Target ? destination : join(destination, target) }
    var developerArchitecture: String { target == x64Target ? "x64" : "arm64" }
    var coreModule: String { "Swift.swiftmodule/\(target).swiftmodule" }
    var concurrencyModule: String { "_Concurrency.swiftmodule/\(target).swiftmodule" }
}

private func probe(_ compiler: String, options: SearchOptions) throws(Failure) -> String {
    let (status, document) = run([compiler] + embeddedFlags + options.arguments + ["-print-target-info"], capture: true)
    guard status == 0, let document else { throw Failure("Could not inspect the compiler's target info.", status: status == 0 ? 1 : status) }
    return document
}

private func releaseVersion(_ tag: String) -> String? {
    let bytes = tag.utf8
    guard bytes.starts(with: "swift-".utf8), bytes.suffix(8).elementsEqual("-RELEASE".utf8) else { return nil }
    let version = bytes.dropFirst(6).dropLast(8)
    let parts = version.split(separator: 46, omittingEmptySubsequences: false)
    guard (2...3).contains(parts.count),
          parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { (48...57).contains($0) } }) else { return nil }
    return String(decoding: version, as: UTF8.self)
}

private func discover(_ compiler: String, options: SearchOptions) throws(Failure) -> Toolchain {
    var options = options
    let initial = try probe(compiler, options: options)
    guard let target = jsonString(initial, key: "moduleTriple"), [x64Target, arm64Target].contains(target) else {
        throw Failure("This SDK supports \(x64Target) and \(arm64Target).")
    }
    guard let version = jsonString(initial, key: "compilerVersion") else { throw Failure("Compiler version was missing from target info.") }
    let releaseTag = jsonString(initial, key: "swiftCompilerTag") ?? ""
    let install = parent(parent(parent(parent(parent(compiler)))))
    let installedSDK = releaseVersion(releaseTag).map {
        join(install, "Platforms/\($0)/Windows.platform/Developer/SDKs/Windows.sdk")
    }
    guard let sdkInput = options.sdk ?? environment("SDKROOT") ?? installedSDK else {
        throw Failure("Could not infer Windows.sdk from the compiler release tag. Pass -sdk or set SDKROOT.")
    }
    guard let sdk = absolute(sdkInput), directory(join(sdk, "usr/lib/swift")) else {
        throw Failure("Could not find Swift Windows.sdk. Pass -sdk or set SDKROOT.")
    }
    options.sdk = sdk
    let effective = try probe(compiler, options: options)
    guard jsonString(effective, key: "moduleTriple") == target else {
        throw Failure("The selected Windows SDK changed the compiler target.")
    }
    guard let resourcePath = jsonString(effective, key: "runtimeResourcePath"),
          let resource = absolute(resourcePath), directory(resource) else {
        throw Failure("The compiler's effective resource directory does not exist.")
    }
    guard let identity = hash(compiler) else { throw Failure("Could not hash the selected compiler.") }
    return Toolchain(compiler: compiler, identity: identity, version: version,
                     releaseTag: releaseTag, sdk: sdk, resource: resource, target: target)
}

private func publish(_ source: String, _ destination: String) throws(Failure) {
    guard mkdir(parent(destination)) else { throw Failure("Could not create the directory for \(destination).") }
    let moved = cString(source) { from in cString(destination) { host_publish(from, $0) != 0 } }
    if !moved {
        guard let expected = hash(source), hash(destination) == expected else {
            throw Failure("Could not publish \(destination). An existing different file was preserved.")
        }
    }
}

func python(for toolchain: Toolchain) throws(Failure) -> String {
    if let override = environment("WIN_EMBEDDED_PYTHON") {
        guard let path = executable(override) else { throw Failure("Could not resolve WIN_EMBEDDED_PYTHON.") }
        return path
    }
    let bundled = join(parent(parent(parent(parent(parent(toolchain.compiler))))), "Python-3.10.1/usr/bin/python.exe")
    if file(bundled) { return bundled }
    if let installed = executable("python.exe") { return installed }
    throw Failure("SDK generation requires Python. Set WIN_EMBEDDED_PYTHON to its executable.")
}

private func recipeDirectory() throws(Failure) -> String {
    if let override = environment("WIN_EMBEDDED_RECIPE_DIR"), file(join(override, "Platform.c")),
       let path = absolute(override) { return path }
    if let myself = hostString(capacity: pathCapacity, host_executable_path) {
        let path = join(parent(myself), "sdk")
        if file(join(path, "Platform.c")) { return path }
    }
    #if WIN_EMBEDDED_SWIFT_PACKAGE
    let checkoutRecipes = join(parent(parent(#filePath)), "sdk")
    if file(join(checkoutRecipes, "Platform.c")) { return checkoutRecipes }
    #endif
    throw Failure("SDK recipes are missing. Keep the sdk folder next to the executable.")
}

private func copyFile(_ source: String, to destination: String) -> Bool {
    cString(source) { from in cString(destination) { host_copy_file(from, $0) != 0 } }
}

private func sourceArchive(for toolchain: Toolchain, setup: SetupOptions, staging: String) throws(Failure) -> String {
    let tag = toolchain.releaseTag
    guard releaseVersion(tag) != nil else {
        throw Failure("Core SDK generation needs an official Swift release tag. This compiler reports '\(tag)'. Supply an SDK built for this compiler via -resource-dir.")
    }
    let configuredHash = setup.archiveSHA256 ?? environment("WIN_EMBEDDED_SWIFT_ARCHIVE_SHA256")
    let suppliedHash = configuredHash.map {
        String(decoding: $0.utf8.map { (65...70).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }
    let expectedHash: String
    if tag == verifiedReleaseTag {
        if let suppliedHash, suppliedHash != verifiedReleaseArchiveHash {
            throw Failure("The supplied source checksum differs from the published pin for \(tag).")
        }
        expectedHash = verifiedReleaseArchiveHash
    } else {
        guard let suppliedHash, suppliedHash.utf8.count == 64,
              suppliedHash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw Failure("For \(tag), provide the verified Swift source archive SHA-256 with --archive-sha256 or WIN_EMBEDDED_SWIFT_ARCHIVE_SHA256.")
        }
        expectedHash = suppliedHash
    }
    if let input = setup.archive ?? environment("WIN_EMBEDDED_SWIFT_ARCHIVE") {
        let snapshot = join(staging, "provided-source.tar.gz")
        guard let path = absolute(input), copyFile(path, to: snapshot) else {
            throw Failure("Could not copy the supplied Swift source archive for \(tag).")
        }
        guard hash(snapshot) == expectedHash else {
            throw Failure("Swift source archive SHA-256 mismatch for \(tag).")
        }
        return snapshot
    }
    guard let local = environment("LOCALAPPDATA") else { throw Failure("LOCALAPPDATA is unavailable. Provide --archive.") }
    let cache = join(local, "win-embedded-swift/sources")
    guard mkdir(cache) else { throw Failure("Could not prepare the source cache. Provide --archive.") }
    let cacheName = (tag == verifiedReleaseTag ? tag : tag + "-" + expectedHash) + ".tar.gz"
    let archive = join(cache, cacheName)
    let snapshot = join(staging, "cached-source.tar.gz")
    if file(archive), copyFile(archive, to: snapshot), hash(snapshot) == expectedHash {
        return snapshot
    }
    guard let curl = executable("curl.exe") else { throw Failure("Could not find curl.exe. Provide --archive.") }
    let download = join(staging, "downloaded-source.tar.gz")
    try checked([curl, "--disable", "--fail", "--location", "--proto", "=https", "--proto-redir", "=https",
                 "--retry", "2", "--output", download,
                 "https://codeload.github.com/swiftlang/swift/tar.gz/refs/tags/\(tag)"], "Source archive download failed.")
    guard hash(download) == expectedHash else { throw Failure("Downloaded source archive SHA-256 mismatch for \(tag).") }
    // Keep the verified build input private even when another process uses the cache.
    let cacheCopy = join(staging, "source-for-cache.tar.gz")
    if copyFile(download, to: cacheCopy) {
        _ = cString(cacheCopy) { from in cString(archive) { host_publish(from, $0) } }
    }
    return download
}

private func stagingDirectory(in destination: String) throws(Failure) -> String {
    guard let staging = hostString(capacity: pathCapacity, { out, count in
        cString(destination) { host_stage($0, out, count) }
    }) else { throw Failure("Could not create an SDK staging directory.") }
    return staging
}

private func removeStaging(_ staging: String) {
    cString(staging) { host_remove_stage($0) }
}

private func migrateArchive(in destination: String, from legacyName: String, to name: String) throws(Failure) {
    let legacy = join(destination, legacyName)
    let output = join(destination, name)
    guard file(legacy), !file(output) else { return }
    let staging = try stagingDirectory(in: destination)
    defer { removeStaging(staging) }
    let copy = join(staging, name)
    guard copyFile(legacy, to: copy) else {
        throw Failure("Could not copy \(legacyName) to the new SDK archive name.")
    }
    try publish(copy, output)
}

private func provision(_ toolchain: Toolchain, setup: SetupOptions) throws(Failure) -> (managed: Bool, concurrency: Bool) {
    let destination = toolchain.artifacts
    let module = join(toolchain.destination, toolchain.coreModule)
    let concurrencyModule = join(toolchain.destination, toolchain.concurrencyModule)
    let manifest = join(destination, manifestName)
    if file(module) && !file(manifest) {
        if setup.concurrency { throw Failure("The toolchain owns the installed Swift module. Choose a separate -resource-dir to add this concurrency SDK.") }
        return (false, false)
    }

    guard mkdir(destination),
          let lock = cString(join(destination, ".win-embedded-swift.lock"), { host_lock($0) }) else {
        throw Failure("Cannot lock the Embedded SDK directory. Check access to \(destination).")
    }
    defer { host_unlock(lock) }

    if let installed = read(manifest) {
        guard jsonString(installed, key: "compiler") == toolchain.version,
              jsonString(installed, key: "sha256") == toolchain.identity,
              jsonString(installed, key: "target") == toolchain.target,
              let installedSDK = jsonString(installed, key: "windowsSdk"),
              absolute(installedSDK) == toolchain.sdk else {
            throw Failure("The installed SDK belongs to another toolchain or SDK path. Choose a separate -resource-dir. Stored SDK: \(jsonString(installed, key: "windowsSdk") ?? "missing"); selected SDK: \(toolchain.sdk).")
        }
        try migrateArchive(in: destination, from: legacyPlatformLibrary, to: platformLibrary)
        try migrateArchive(in: destination, from: legacyConcurrencyLibrary, to: concurrencyLibrary)
    } else if file(module) || file(join(destination, platformLibrary)) ||
                file(join(destination, legacyPlatformLibrary)) || file(join(destination, concurrencyLibrary)) ||
                file(join(destination, legacyConcurrencyLibrary)) {
        throw Failure("The resource directory contains an SDK owned by another installer.")
    }
    let coreReady = file(module) && file(join(destination, platformLibrary))
    let concurrencyReady = file(concurrencyModule) &&
        file(join(destination, concurrencyLibrary)) && file(join(destination, "InternalShims/module.modulemap")) &&
        file(join(destination, "InternalShims/stdlib_shims.h"))
    if coreReady && (!setup.concurrency || concurrencyReady) { return (true, concurrencyReady) }

    if setup.concurrency && !concurrencyReady && toolchain.releaseTag != verifiedReleaseTag {
        throw Failure("The bundled Windows concurrency patch supports \(verifiedReleaseTag). Core SDK generation and toolchain-owned SDKs are selected separately.")
    }
    let architecture = environment("VSCMD_ARG_TGT_ARCH")
    guard architecture == toolchain.developerArchitecture || architecture == (toolchain.developerArchitecture == "x64" ? "X64" : "ARM64") else {
        throw Failure("Select a Visual Studio developer shell targeting \(toolchain.developerArchitecture) to build the SDK.")
    }
    let staging = try stagingDirectory(in: destination)
    defer { removeStaging(staging) }
    let recipes = try recipeDirectory()

    let oldPath = environment("PATH")
    let oldSDK = environment("SDKROOT")
    setEnvironment("PATH", parent(toolchain.compiler) + ";" + (oldPath ?? ""))
    setEnvironment("SDKROOT", toolchain.sdk)
    defer {
        setEnvironment("PATH", oldPath)
        setEnvironment("SDKROOT", oldSDK)
    }

    if !coreReady {
        print("Building Embedded Swift for \(toolchain.target)")
        let archive = try sourceArchive(for: toolchain, setup: setup, staging: staging)
        let core = join(staging, "core")
        guard mkdir(core) else { throw Failure("Could not create core SDK staging directory.") }
        try buildCoreSDK(toolchain: toolchain, archive: archive, staging: staging, output: core, recipes: recipes)
        if !file(manifest) {
            let metadata = "{\"compiler\":\(jsonQuote(toolchain.version)),\"sha256\":\(jsonQuote(toolchain.identity)),\"target\":\(jsonQuote(toolchain.target)),\"recipe\":1,\"windowsSdk\":\(jsonQuote(toolchain.sdk))}\n"
            let stagedManifest = join(staging, manifestName)
            let written = cString(stagedManifest) { path in cString(metadata) { host_write(path, $0) != 0 } }
            guard written else { throw Failure("Could not write SDK metadata.") }
            try publish(stagedManifest, manifest)
        }
        if !file(join(destination, platformLibrary)) {
            try publish(join(core, platformLibrary), join(destination, platformLibrary))
        }
        if !file(module) { try publish(join(core, toolchain.coreModule), module) }
    }
    if setup.concurrency && !concurrencyReady {
        guard let swift = setup.swiftSource, let llvm = setup.llvmSource, let headers = setup.llvmBuild else {
            throw Failure("Missing concurrency sources.")
        }
        print("Building Embedded concurrency for \(toolchain.target)")
        let augmented = join(staging, "concurrency")
        try buildConcurrencySDK(toolchain: toolchain, swiftSource: swift, llvmSource: llvm, llvmBuild: headers,
                                staging: staging, output: augmented, recipes: recipes)
        for item in ["InternalShims/module.modulemap", "InternalShims/stdlib_shims.h",
                     concurrencyLibrary] {
            let output = join(destination, item)
            if !file(output) { try publish(join(augmented, item), output) }
        }
        if !file(concurrencyModule) { try publish(join(augmented, toolchain.concurrencyModule), concurrencyModule) }
        return (true, true)
    }
    return (true, concurrencyReady)
}

private func help() {
    print("""
    Usage:
      win-embedded-swift setup [--archive PATH] [--archive-sha256 HASH] [-target TRIPLE] [-sdk PATH] [-resource-dir PATH]
      win-embedded-swift setup --concurrency --swift-source PATH --llvm-source-include PATH --llvm-build-include PATH
      win-embedded-swift swiftc [compiler arguments]
      win-embedded-swift swift [compiler arguments]
    """)
}

private func main(_ arguments: [String]) throws(Failure) -> Int32 {
    guard let command = arguments.first, command != "--help", command != "-h" else { help(); return 0 }
    guard ["setup", "swift", "swiftc"].contains(command) else { throw Failure("Unknown command: \(command). Run --help.") }
    let forwarded = Array(arguments.dropFirst())
    if command == "setup" && (forwarded.contains("--help") || forwarded.contains("-h")) { help(); return 0 }
    guard let compiler = executable(environment("WIN_EMBEDDED_SWIFTC") ?? "swiftc.exe") else {
        throw Failure("Could not find swiftc.exe. Put Swift on PATH or set WIN_EMBEDDED_SWIFTC.")
    }
    if command != "setup" {
        if forwarded.isEmpty { return run([compiler, "-help"]).0 }
        if forwarded.contains(where: { ["-h", "-help", "--help", "-version", "--version"].contains($0) }) {
            return run([compiler] + forwarded).0
        }
    }
    let (options, setup) = try parseOptions(forwarded, isSetup: command == "setup")
    let toolchain = try discover(compiler, options: options)
    let state = try provision(toolchain, setup: setup)
    if command == "setup" {
        print("Swift resource directory: \(toolchain.resource)")
        let profile = state.concurrency ? "core and concurrency" : state.managed ? "core" : "toolchain-owned"
        print("Embedded modules: \(toolchain.destination) (\(profile))")
        if state.managed { print("Windows support archives: \(toolchain.artifacts)") }
        return 0
    }
    var flags: [String] = []
    let alreadyEmbedded = forwarded.indices.dropLast().contains {
        forwarded[$0] == "-enable-experimental-feature" && forwarded[$0 + 1] == "Embedded"
    }
    if !alreadyEmbedded { flags += embeddedFlags }
    if !forwarded.contains("-wmo") && !forwarded.contains("-whole-module-optimization") { flags.append("-wmo") }
    if options.sdk == nil { flags += ["-sdk", toolchain.sdk] }
    if state.managed && state.concurrency { flags += ["-I", join(toolchain.artifacts, "InternalShims")] }

    let compileOnly = ["-c", "-emit-object", "-emit-module", "-emit-assembly", "-S", "-emit-ir", "-emit-irgen",
                       "-emit-bc", "-emit-sil", "-emit-silgen", "-typecheck", "-parse", "-dump-ast",
                       "-print-ast", "-dump-parse", "-index-file"]
    let inspecting = forwarded.contains { compileOnly.contains($0) || $0.utf8.starts(with: "-print-".utf8) }
    if state.managed && !inspecting {
        flags += ["-nostartfiles", "-libc", "MT", "-L", toolchain.artifacts, "-lWinEmbeddedSwiftPlatform",
                  "-Xlinker", "kernel32.lib", "-Xlinker", "/OPT:REF"]
        if state.concurrency { flags += ["-lWinEmbeddedSwiftConcurrency", "-Xlinker", "mincore.lib"] }
    }
    return run([compiler] + flags + forwarded).0
}

@_cdecl("win_embedded_main")
public func winEmbeddedMain(_ argc: Int32, _ arguments: UnsafePointer<UnsafePointer<CChar>?>) -> Int32 {
    var args: [String] = []
    for index in 1..<Int(argc) {
        if let value = arguments[index] { args.append(decoded(value)) }
    }
    do {
        return try main(args)
    } catch {
        cString("win-embedded-swift: \(error.message)") { host_error($0) }
        return error.status
    }
}
