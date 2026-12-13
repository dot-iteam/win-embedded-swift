"""Build experimental Swift 6.4.2 concurrency objects for Windows.

Run in a VS developer shell for the target architecture with Swift 6.4.2 on PATH and SDKROOT set.
Inputs are an extracted swift-6.4.2-RELEASE source tree, the corresponding
LLVM source and configured build include directories, and the Embedded core
module directory from win-embedded-swift setup. Output is a development SDK.
Use the output with win-embedded-swift and the matching Swift compiler.
"""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from windows_tools import run_tool, write_response_file


X64_TARGET = "x86_64-unknown-windows-msvc"
ARM64_TARGET = "aarch64-unknown-windows-msvc"


def source_list(cmake, variable):
    match = re.search(r"set\(" + variable + r"\s+(.*?)\)", cmake, re.S)
    if match is None:
        raise ValueError(f"Missing {variable} in the Swift release sources")
    return match.group(1).split()


def build(args, work):
    src = args.swift_source.resolve()
    directory = src / "stdlib/public/Concurrency"
    compiler_sources = work / "Concurrency"
    shutil.copytree(directory, compiler_sources)
    patch = Path(__file__).with_name("windows-embedded-cooperative.patch").resolve()
    run_tool("git", "apply", "--no-index", patch, cwd=compiler_sources)
    cmake = (directory / "CMakeLists.txt").read_text(encoding="utf-8")
    sdk = Path(os.environ["SDKROOT"])
    target_dir = args.output.resolve()
    target_dir.mkdir(parents=True, exist_ok=True)
    core = args.embedded_core.resolve()
    if core == target_dir:
        raise ValueError("Choose a separate output directory for the concurrency SDK")
    core_module = Path("Swift.swiftmodule") / (args.target + ".swiftmodule")
    platform_archive = core / "WinEmbeddedSwiftPlatform.lib"
    if args.target == ARM64_TARGET and (core / args.target).is_dir():
        platform_archive = core / args.target / platform_archive.name
    if not (core / core_module).is_file() or not platform_archive.is_file():
        raise ValueError("Expected a complete Windows Embedded core SDK")
    module = target_dir / "_Concurrency.swiftmodule" / (args.target + ".swiftmodule")
    module.parent.mkdir(exist_ok=True)

    sources = [compiler_sources / name for name in source_list(cmake, "SWIFT_RUNTIME_CONCURRENCY_SWIFT_SOURCES")]
    # The cooperative runtime supplies its main and global executors in C++.
    for name in source_list(cmake, "SWIFT_CONCURRENCY_GYB_SOURCES"):
        output = work / Path(name).stem
        # The Python distributed with Swift on Windows uses an isolated sys.path.
        runner = "import runpy,sys; sys.path.insert(0,sys.argv.pop(1)); runpy.run_module('gyb',run_name='__main__')"
        subprocess.run([sys.executable, "-c", runner, src / "utils", "--line-directive", "",
                        "-o", output, directory / name], check=True)
        sources.append(output)

    flags = ["-emit-module", "-static", "-module-name", "_Concurrency", "-parse-stdlib", "-parse-as-library",
             "-I", args.embedded_core.resolve(), "-I", directory / "InternalShims", "-sdk", sdk,
             "-target", args.target, "-swift-version", "5", "-disable-implicit-string-processing-module-import",
             "-DSWIFT_CONCURRENCY_EMBEDDED", "-O", "-wmo"]
    core_cmake = (src / "stdlib/public/core/CMakeLists.txt").read_text(encoding="utf-8")
    features = re.findall(r'list\(APPEND swift_stdlib_compile_flags "-enable-experimental-feature" "([^"]+)"', core_cmake)
    features += ["Embedded", "IsolatedAny", "AllowUnsafeAttribute", "Extern", "NonescapableTypes",
                 "LifetimeDependence", "InoutLifetimeDependence", "LifetimeDependenceMutableAccessors"]
    for feature in dict.fromkeys(features):
        flags += ["-enable-experimental-feature", feature]
    for line in (src / "utils/availability-macros.def").read_text(encoding="utf-8").splitlines():
        if line.startswith("#") or ":" not in line:
            continue
        macro = line.partition(":")[0]
        flags.extend(["-define-availability", macro + ":*"])
        if macro.startswith("SwiftStdlib "):
            flags.extend(["-define-availability", macro.replace("SwiftStdlib", "StdlibDeploymentTarget") + ":*"])
    response = work / "concurrency.rsp"
    write_response_file(response, [*flags, "-o", module, *sources])
    run_tool("swift-frontend", "@" + str(response))
    shutil.copytree(directory / "InternalShims", target_dir / "InternalShims", dirs_exist_ok=True)

    config = work / "include/swift/Runtime/CMakeConfig.h"
    config.parent.mkdir(parents=True)
    template = (src / "include/swift/Runtime/CMakeConfig.h.in").read_text(encoding="utf-8")
    config.write_text(template.replace("@SWIFT_VERSION_MAJOR@", "6").replace("@SWIFT_VERSION_MINOR@", "4"))
    cppflags = ["--target=" + args.target, "-std=c++17", "-fms-runtime-lib=static", "-O2", "-DNDEBUG",
                "-D_ENABLE_EXTENDED_ALIGNED_STORAGE", "-ffunction-sections", "-fdata-sections", "-fno-exceptions",
                "-DSWIFT_THREADING_WIN32=1", "-DSWIFT_STATIC_STDLIB", "-DSWIFT_TARGET_LIBRARY_NAME=swift_Concurrency",
                "-DSWIFT_CONCURRENCY_EMBEDDED=1", "-DSWIFT_RUNTIME_EMBEDDED=1", "-DSWIFT_CONCURRENCY_ENABLE_DISPATCH=0"]
    if args.target == X64_TARGET:
        cppflags.append("-mcx16")
    for include in (work / "include", args.llvm_build_include, args.llvm_include, src / "include", sdk / "usr/lib"):
        cppflags += ["-I", include]
    cppflags += ["-I", directory]
    objects = []
    runtime_sources = source_list(cmake, "SWIFT_RUNTIME_CONCURRENCY_C_SOURCES") + ["CooperativeGlobalExecutor.cpp"]
    runtime_sources += ["../../../lib/Threading/WindowsThreading.cpp"]
    for name in runtime_sources:
        if name.endswith(".c"):  # Darwin install-name metadata
            continue
        obj = work / (Path(name).stem + ".obj")
        source = directory / name if name.startswith("..") else compiler_sources / name
        run_tool("clang++", *cppflags, "-c", source, "-o", obj)
        objects.append(obj)
    unicode_sources = src / "stdlib/public/stubs/Unicode"
    for name in ("UnicodeData", "UnicodeNormalization"):
        obj = work / (name + ".obj")
        source = unicode_sources / (name + ".cpp")
        if name == "UnicodeNormalization":
            # The Swift frontend references these through COFF import pointers.
            # Keep the pointers and definitions in the same archive member.
            source_text = source.read_text(encoding="utf-8")
            source = work / source.name
            imports = ("getNormData", "getComposition", "getDecompositionEntry", "nfd_decompositions")
            with source.open("w", encoding="utf-8") as stream:
                stream.write(source_text)
                for suffix in imports:
                    symbol = "_swift_stdlib_" + suffix
                    stream.write(f'\nextern "C" decltype(&{symbol}) const __imp_{symbol} = &{symbol};\n')
        run_tool("clang++", *cppflags, "-I", unicode_sources, "-DSWIFT_STDLIB_ENABLE_UNICODE_DATA=1",
                 "-c", source, "-o", obj)
        objects.append(obj)
    archive = work / "WinEmbeddedSwiftConcurrency.lib"
    run_tool("lib", "/nologo", "/out:" + str(archive), *objects)
    (target_dir / core_module.parent).mkdir(exist_ok=True)
    shutil.copy2(core / core_module, target_dir / core_module)
    shutil.copy2(platform_archive, target_dir)
    shutil.copy2(archive, target_dir)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for argument in ("swift_source", "llvm_include", "llvm_build_include", "embedded_core", "output"):
        parser.add_argument(argument, type=Path)
    parser.add_argument("--target", choices=(X64_TARGET, ARM64_TARGET), default=X64_TARGET)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory() as scratch:
        build(options, Path(scratch))
