"""Build the Windows Embedded SDK from matching Swift release sources."""

import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from windows_tools import run_tool, write_response_file


def extract_sources(archive, workspace, tag, expected_hash):
    # GYB templates execute Python. Verify the trusted hash before extracting.
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected_hash:
        sys.exit(f"Swift source archive SHA-256 mismatch for {tag}.")
    prefix = f"swift-{tag}/"
    with tarfile.open(archive, "r|gz") as bundle:
        for member in bundle:
            if not member.name.startswith(prefix):
                continue
            relative = member.name.removeprefix(prefix)
            if not member.isfile() or not relative.startswith(("stdlib/public/core/", "utils/")):
                continue
            dest = (workspace / relative).resolve()
            if not dest.is_relative_to(workspace):
                raise ValueError(f"Invalid source archive member: {member.name}")
            dest.parent.mkdir(parents=True, exist_ok=True)
            with dest.open("wb") as output:
                shutil.copyfileobj(bundle.extractfile(member), output)


def build_module(workspace, output, target):
    core = workspace / "stdlib/public/core"
    utils = workspace / "utils"
    cmake = (core / "CMakeLists.txt").read_text(encoding="utf-8")
    # Use the same source selection and availability macros as upstream's embedded-stdlib.
    names = re.findall(r"^\s*EMBEDDED ([\w./+_-]+\.swift(?:\.gyb)?)", cmake, re.MULTILINE)
    for block in re.findall(r"list\(APPEND\s+SWIFTLIB_EMBEDDED_SOURCES\s+([^)]*)\)", cmake):
        for name in re.findall(r"(?:^|\s)([\w./+_-]+\.swift)(?=\s|$)", block):
            if name not in names:
                names.append(name)
    if not names:
        raise ValueError("No Embedded sources were found in Swift's build definitions.")
    features = re.findall(r'list\(APPEND swift_stdlib_compile_flags "-enable-experimental-feature" "([^"]+)"\)', cmake)
    features += ["Embedded", "NonescapableTypes", "LifetimeDependence",
                 "InoutLifetimeDependence", "LifetimeDependenceMutableAccessors"]

    module = output / "Swift.swiftmodule" / (target + ".swiftmodule")
    module.parent.mkdir()
    flags = ["-emit-module", "-module-name", "Swift", "-parse-stdlib", "-parse-as-library",
             "-target", target, "-sdk", os.environ["SDKROOT"], "-O", "-wmo", "-disable-objc-interop",
             "-disable-implicit-concurrency-module-import", "-disable-implicit-string-processing-module-import",
             "-swift-version", "5", "-enable-upcoming-feature", "MemberImportVisibility",
             "-D", "SWIFT_USE_EMBEDDED_SWIFT_PLATFORM", "-D", "SWIFT_STDLIB_ENABLE_VECTOR_TYPES",
             "-suppress-warnings", "-o", module.as_posix()]
    for feature in features:
        flags.extend(["-enable-experimental-feature", feature])
    for line in (utils / "availability-macros.def").read_text(encoding="utf-8").splitlines():
        if not line.startswith("#") and ":" in line:
            flags.extend(["-define-availability", line.partition(":")[0] + ":*"])

    for name in names:
        source = core / name
        if source.suffix == ".gyb":
            generated = workspace / source.stem
            # Swift's bundled Python uses an isolated module search path.
            runner = "import runpy,sys; sys.path.insert(0,sys.argv.pop(1)); runpy.run_module('gyb',run_name='__main__')"
            subprocess.run([sys.executable, "-c", runner, str(utils), "-D", "CMAKE_SIZEOF_VOID_P=8",
                            "--line-directive", "", "-o", generated, source], check=True)
            source = generated
        flags.append(source.as_posix())
    # The aligned Windows allocation has its own size header. CRT _msize is
    # valid only for the original malloc pointer, not the aligned object.
    managed_buffer = core / "ManagedBuffer.swift"
    original = managed_buffer.read_text(encoding="utf-8")
    if original.count("_swift_stdlib_malloc_size(") != 2:
        raise ValueError("Unexpected ManagedBuffer allocation size calls")
    managed_buffer.write_text(
        original.replace("_swift_stdlib_malloc_size(", "_swift_embedded_allocationSize(")
        + '\n@_extern(c, "_swift_embedded_allocationSize")\n'
          'public func _swift_embedded_allocationSize(_ pointer: UnsafeRawPointer) -> Int\n',
        encoding="utf-8",
    )
    response = workspace / "stdlib.rsp"
    write_response_file(response, flags)
    run_tool("swift-frontend", "@" + str(response))


def main():
    archive, output = (Path(path).resolve() for path in sys.argv[1:3])
    tag, expected_hash, target, architecture = sys.argv[3:]
    if os.environ.get("VSCMD_ARG_TGT_ARCH", "").lower() != architecture:
        sys.exit(f"Select a Visual Studio developer shell targeting {architecture}.")
    with tempfile.TemporaryDirectory() as scratch:
        workspace = Path(scratch).resolve()
        snapshot = workspace / "swift-source.tar.gz"
        shutil.copyfile(archive, snapshot)
        extract_sources(snapshot, workspace, tag, expected_hash)
        build_module(workspace, output, target)
        obj = workspace / "Platform.obj"
        run_tool("cl", "/nologo", "/MT", "/O2", "/c", Path(__file__).with_name("Platform.c"), "/Fo" + str(obj))
        run_tool("lib", "/nologo", "/out:" + str(output / "WinEmbeddedSwiftPlatform.lib"), obj)


if __name__ == "__main__":
    main()
