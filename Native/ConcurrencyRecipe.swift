import WindowsHost

private func sourceList(_ cmake: String, _ variable: String) throws(Failure) -> [String] {
    let marker = Array(("set(" + variable).utf8)
    let bytes = Array(cmake.utf8)
    guard bytes.count > marker.count else { throw Failure("Missing Swift build definitions.") }
    for index in 0..<(bytes.count - marker.count) where bytes[index] == 115 {
        let next = index + marker.count
        guard bytes[index..<next].elementsEqual(marker),
              [UInt8(9), 10, 13, 32].contains(bytes[next]),
              let end = bytes[next...].firstIndex(of: 41) else { continue }
        return bytes[next..<end].split { [UInt8(9), 10, 13, 32].contains($0) }
            .map { String(decoding: $0, as: UTF8.self) }
    }
    throw Failure("Missing \(variable) in Swift's build definitions.")
}

private func filename(_ path: String) -> String {
    let bytes = Array(path.utf8)
    let begin = bytes.lastIndex(where: { $0 == 47 || $0 == 92 }).map { $0 + 1 } ?? 0
    return String(decoding: bytes[begin...], as: UTF8.self)
}

func buildConcurrencySDK(toolchain: Toolchain, swiftSource: String, llvmSource: String, llvmBuild: String,
                         staging: String, output: String, recipes: String) throws(Failure) {
    let directory = join(swiftSource, "stdlib/public/Concurrency")
    let sources = join(staging, "ConcurrencySources")
    let outputShims = join(output, "InternalShims")
    let module = join(output, toolchain.concurrencyModule)
    guard directoryExistsForConcurrency(directory, llvmBuild: llvmBuild),
          mkdir(sources), mkdir(outputShims), mkdir(parent(module)) else {
        throw Failure("Missing Swift concurrency sources or configured LLVM include files.")
    }
    guard cString(directory, { from in cString(sources) { host_copy_tree(from, $0) != 0 } }) else {
        throw Failure("Could not stage the Swift concurrency sources.")
    }
    let patch = join(recipes, "windows-embedded-cooperative.patch")
    let git = try windowsTool("git.exe")
    try checked([git, "-C", sources, "apply", "--no-index", patch], "Could not apply the pinned Swift concurrency patch.")
    guard let cmake = read(join(directory, "CMakeLists.txt")),
          let coreCMake = read(join(swiftSource, "stdlib/public/core/CMakeLists.txt")),
          let availability = read(join(swiftSource, "utils/availability-macros.def")),
          let configTemplate = read(join(swiftSource, "include/swift/Runtime/CMakeConfig.h.in")) else {
        throw Failure("Incomplete Swift 6.4.2 source tree.")
    }

    var flags = ["-emit-module", "-static", "-module-name", "_Concurrency", "-parse-stdlib", "-parse-as-library",
                 "-I", toolchain.destination, "-I", join(directory, "InternalShims"), "-sdk", toolchain.sdk,
                 "-target", toolchain.target, "-swift-version", "5", "-disable-implicit-string-processing-module-import",
                 "-DSWIFT_CONCURRENCY_EMBEDDED", "-O", "-wmo"]
    let features = embeddedLanguageFeatures(coreCMake) +
        ["IsolatedAny", "AllowUnsafeAttribute", "Extern"]
    for feature in features { flags += ["-enable-experimental-feature", feature] }
    for line in lines(availability) where line.utf8.first != 35 {
        if let colon = line.utf8.firstIndex(of: 58) {
            let macro = String(decoding: line.utf8[..<colon], as: UTF8.self)
            flags += ["-define-availability", macro + ":*"]
            if macro.utf8.starts(with: "SwiftStdlib ".utf8) {
                flags += ["-define-availability", replacing(macro, from: "SwiftStdlib", to: "StdlibDeploymentTarget").text + ":*"]
            }
        }
    }
    let swiftNames = try sourceList(cmake, "SWIFT_RUNTIME_CONCURRENCY_SWIFT_SOURCES")
    let templateNames = try sourceList(cmake, "SWIFT_CONCURRENCY_GYB_SOURCES")
    flags += ["-o", module] + swiftNames.map { join(sources, $0) }
    let engine = try python(for: toolchain)
    let utils = join(swiftSource, "utils")
    for name in templateNames {
        let generated = join(staging, String(decoding: name.utf8.dropLast(4), as: UTF8.self))
        try checked([engine, "-c", gybCommand, utils, "--line-directive", "", "-o", generated, join(directory, name)],
                    "GYB generation failed for \(name).")
        flags.append(generated)
    }
    try compileSwiftModule(toolchain, flags: flags, response: join(staging, "concurrency.rsp"))

    for name in ["module.modulemap", "stdlib_shims.h"] {
        guard let shim = read(join(directory, "InternalShims/" + name)) else { throw Failure("Missing \(name).") }
        try write(join(outputShims, name), shim)
    }
    let config = join(staging, "include/swift/Runtime/CMakeConfig.h")
    guard mkdir(parent(config)) else { throw Failure("Could not create the runtime header directory.") }
    let major = replacing(configTemplate, from: "@SWIFT_VERSION_MAJOR@", to: "6").text
    try write(config, replacing(major, from: "@SWIFT_VERSION_MINOR@", to: "4").text)

    var cxx = ["--target=" + toolchain.target, "-std=c++17", "-fms-runtime-lib=static", "-O2", "-DNDEBUG",
               "-D_ENABLE_EXTENDED_ALIGNED_STORAGE", "-ffunction-sections", "-fdata-sections", "-fno-exceptions",
               "-DSWIFT_THREADING_WIN32=1", "-DSWIFT_STATIC_STDLIB", "-DSWIFT_TARGET_LIBRARY_NAME=swift_Concurrency",
               "-DSWIFT_CONCURRENCY_EMBEDDED=1", "-DSWIFT_RUNTIME_EMBEDDED=1", "-DSWIFT_CONCURRENCY_ENABLE_DISPATCH=0"]
    if toolchain.developerArchitecture == "x64" { cxx.append("-mcx16") }
    for include in [join(staging, "include"), llvmBuild, llvmSource, join(swiftSource, "include"),
                    join(toolchain.sdk, "usr/lib"), directory] {
        cxx += ["-I", include]
    }
    let clang = try windowsTool("clang++.exe")
    let runtime = try sourceList(cmake, "SWIFT_RUNTIME_CONCURRENCY_C_SOURCES")
    var objects: [String] = []
    for name in runtime + ["CooperativeGlobalExecutor.cpp", "../../../lib/Threading/WindowsThreading.cpp"] {
        guard name.utf8.suffix(4).elementsEqual(".cpp".utf8) else { continue }
        let object = join(staging, String(decoding: filename(name).utf8.dropLast(4), as: UTF8.self) + ".obj")
        let source = join(name.utf8.starts(with: "..".utf8) ? directory : sources, name)
        try checked([clang] + cxx + ["-c", source, "-o", object], "Could not compile \(name).")
        objects.append(object)
    }

    let unicode = join(swiftSource, "stdlib/public/stubs/Unicode")
    for name in ["UnicodeData", "UnicodeNormalization"] {
        var source = join(unicode, name + ".cpp")
        let object = join(staging, name + ".obj")
        if name == "UnicodeNormalization" {
            guard var text = read(source) else { throw Failure("Missing Unicode normalization sources.") }
            for suffix in ["getNormData", "getComposition", "getDecompositionEntry", "nfd_decompositions"] {
                let symbol = "_swift_stdlib_" + suffix
                text += "\nextern \"C\" decltype(&\(symbol)) const __imp_\(symbol) = &\(symbol);\n"
            }
            source = join(staging, name + ".cpp")
            try write(source, text)
        }
        try checked([clang] + cxx + ["-I", unicode, "-DSWIFT_STDLIB_ENABLE_UNICODE_DATA=1",
                                     "-c", source, "-o", object], "Could not compile \(name).")
        objects.append(object)
    }
    let lib = try windowsTool("lib.exe")
    try checked([lib, "/nologo", "/out:" + join(output, concurrencyLibrary)] + objects,
                "Could not archive the Windows concurrency runtime.")
}

private func directoryExistsForConcurrency(_ sources: String, llvmBuild: String) -> Bool {
    file(join(sources, "CMakeLists.txt")) &&
        file(join(llvmBuild, "llvm/Config/llvm-config.h")) &&
        file(join(llvmBuild, "llvm/Config/abi-breaking.h"))
}
