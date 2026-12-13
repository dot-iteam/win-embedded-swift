import WindowsHost

func lines(_ text: String) -> [String] {
    text.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 })
        .map { String(decoding: $0, as: UTF8.self) }
}

func replacing(_ text: String, from: String, to: String) -> (text: String, count: Int) {
    let source = Array(text.utf8)
    let pattern = Array(from.utf8)
    var output: [UInt8] = []
    var index = 0
    var count = 0
    while index < source.count {
        if index + pattern.count <= source.count &&
            source[index..<(index + pattern.count)].elementsEqual(pattern) {
            output.append(contentsOf: to.utf8)
            index += pattern.count
            count += 1
        } else {
            output.append(source[index])
            index += 1
        }
    }
    return (String(decoding: output, as: UTF8.self), count)
}

func write(_ path: String, _ text: String) throws(Failure) {
    guard cString(path, { file in cString(text) { host_write(file, $0) != 0 } }) else {
        throw Failure("Could not write \(path).")
    }
}

private func words(_ line: String) -> [String] {
    line.utf8.split(whereSeparator: { $0 == 32 || $0 == 9 }).map { String(decoding: $0, as: UTF8.self) }
}

func windowsTool(_ name: String) throws(Failure) -> String {
    guard let tool = executable(name) else {
        throw Failure("Could not find \(name) in the targeted Visual Studio developer environment.")
    }
    return tool
}

func buildCoreSDK(toolchain: Toolchain, archive: String, staging: String, output: String,
                  recipes: String) throws(Failure) {
    let prefix = "swift-" + toolchain.releaseTag
    // Extract the core and GYB inputs. Other upstream tools include Unix-only symlinks.
    let wanted = ["--include", prefix + "/stdlib/public/core/*",
                  "--include", prefix + "/utils/*.py",
                  "--include", prefix + "/utils/availability-macros.def"]
    let tar = try windowsTool("tar.exe")
    try checked([tar, "-xf", archive, "-C", staging] + wanted, "Could not extract the verified Swift sources.")
    let sources = join(staging, prefix)
    let core = join(sources, "stdlib/public/core")
    let utils = join(sources, "utils")
    guard let cmake = read(join(core, "CMakeLists.txt")),
          let availability = read(join(utils, "availability-macros.def")) else {
        throw Failure("Missing core CMake or availability definitions.")
    }

    let names = embeddedSources(cmake)
    guard !names.isEmpty else { throw Failure("No Embedded sources were found in Swift's build definitions.") }
    let features = embeddedLanguageFeatures(cmake)

    let module = join(output, toolchain.coreModule)
    guard mkdir(parent(module)) else { throw Failure("Could not create the module output directory.") }
    var flags = ["-emit-module", "-module-name", "Swift", "-parse-stdlib", "-parse-as-library",
                 "-target", toolchain.target, "-sdk", toolchain.sdk, "-O", "-wmo", "-disable-objc-interop",
                 "-disable-implicit-concurrency-module-import", "-disable-implicit-string-processing-module-import",
                 "-swift-version", "5", "-enable-upcoming-feature", "MemberImportVisibility",
                 "-D", "SWIFT_USE_EMBEDDED_SWIFT_PLATFORM", "-D", "SWIFT_STDLIB_ENABLE_VECTOR_TYPES",
                 "-suppress-warnings", "-o", module]
    for feature in features { flags += ["-enable-experimental-feature", feature] }
    for line in lines(availability) where line.utf8.first != 35 {
        if let colon = line.utf8.firstIndex(of: 58) {
            flags += ["-define-availability", String(decoding: line.utf8[..<colon], as: UTF8.self) + ":*"]
        }
    }

    let engine = try python(for: toolchain)

    for name in names {
        var source = join(core, name)
        if name.utf8.suffix(4).elementsEqual(".gyb".utf8) {
            let outputName = String(decoding: name.utf8.dropLast(4), as: UTF8.self)
            let generated = join(staging, outputName)
            guard mkdir(parent(generated)) else { throw Failure("Could not create the generated-source directory.") }
            try checked([engine, "-c", gybCommand, utils, "-D", "CMAKE_SIZEOF_VOID_P=8",
                         "--line-directive", "", "-o", generated, source], "GYB generation failed for \(name).")
            source = generated
        }
        flags.append(source)
    }

    let managedBuffer = join(core, "ManagedBuffer.swift")
    guard let original = read(managedBuffer) else { throw Failure("Missing ManagedBuffer.swift.") }
    let patched = replacing(original, from: "_swift_stdlib_malloc_size(", to: "_swift_embedded_allocationSize(")
    guard patched.count == 2 else { throw Failure("Unexpected ManagedBuffer allocation-size calls.") }
    try write(managedBuffer, patched.text + """
    
    @_extern(c, "_swift_embedded_allocationSize")
    public func _swift_embedded_allocationSize(_ pointer: UnsafeRawPointer) -> Int
    
    """)
    try compileSwiftModule(toolchain, flags: flags, response: join(staging, "stdlib.rsp"))

    let object = join(staging, "Platform.obj")
    let cl = try windowsTool("cl.exe")
    try checked([cl, "/nologo", "/std:c11", "/MT", "/O2", "/c", join(recipes, "Platform.c"), "/Fo" + object],
                "Windows platform hook compilation failed.")
    let lib = try windowsTool("lib.exe")
    try checked([lib, "/nologo", "/out:" + join(output, platformLibrary), object], "Windows platform library creation failed.")
}

let gybCommand = "import runpy,sys; sys.path.insert(0,sys.argv.pop(1)); runpy.run_module('gyb',run_name='__main__')"

private func embeddedSources(_ cmake: String) -> [String] {
    var names: [String] = []
    var appending = false
    for line in lines(cmake) {
        let code = line.utf8.prefix { $0 != 35 }
        let parts = words(String(decoding: code, as: UTF8.self))
        if parts.count >= 2 && parts[0] == "EMBEDDED" {
            let name = parts[1]
            if name.utf8.suffix(6).elementsEqual(".swift".utf8) ||
                name.utf8.suffix(10).elementsEqual(".swift.gyb".utf8) {
                if !names.contains(name) { names.append(name) }
            }
        }

        let beginsAppend = parts.count >= 2 && parts[0] == "list(APPEND" &&
            parts[1] == "SWIFTLIB_EMBEDDED_SOURCES"
        if !beginsAppend && !appending { continue }
        for part in parts.dropFirst(beginsAppend ? 2 : 0) {
            let name = String(decoding: part.utf8.prefix { $0 != 41 }, as: UTF8.self)
            if name.utf8.suffix(6).elementsEqual(".swift".utf8) && !names.contains(name) {
                names.append(name)
            }
        }
        appending = !code.contains(41)
    }
    return names
}

func embeddedLanguageFeatures(_ cmake: String) -> [String] {
    var features = ["Embedded", "NonescapableTypes", "LifetimeDependence",
                    "InoutLifetimeDependence", "LifetimeDependenceMutableAccessors"]
    for line in lines(cmake) {
        let parts = words(line)
        if parts.count >= 4 && parts[0] == "list(APPEND" && parts[1] == "swift_stdlib_compile_flags" &&
            parts[2] == "\"-enable-experimental-feature\"" {
            let value = parts[3].utf8.prefix { $0 != 41 }.filter { $0 != 34 }
            let feature = String(decoding: value, as: UTF8.self)
            if !features.contains(feature) { features.append(feature) }
        }
    }
    return features
}

func compileSwiftModule(_ toolchain: Toolchain, flags: [String], response: String) throws(Failure) {
    var responseText = ""
    for flag in flags {
        guard !flag.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 || $0 == 34 }) else {
            throw Failure("Invalid character in Swift frontend response file argument.")
        }
        responseText += "\"" + replacing(flag, from: "\\", to: "/").text + "\"\n"
    }
    try write(response, responseText)
    let frontend = join(parent(toolchain.compiler), "swift-frontend.exe")
    try checked([frontend, "@" + response], "Embedded Swift module compilation failed.")
}