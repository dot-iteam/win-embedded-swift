"""Install and use the Windows Embedded Swift SDK with the selected compiler."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent
# The bundled Swift Python can omit the script directory from sys.path.
sys.path.insert(0, str(ROOT / "sdk"))
from windows_tools import installation_lock, resolve_executable, run_tool
TARGET_ARCHITECTURES = {"x86_64-unknown-windows-msvc": "x64", "aarch64-unknown-windows-msvc": "arm64"}
VERIFIED_TAG = "swift-6.4.2-RELEASE"
VERIFIED_SHA256 = "c9c0c37995aa69994807eeb62c1e7e89bdd9f1a366dd8fc98a4bf65753dc6cbb"
PLATFORM = "WinEmbeddedSwiftPlatform.lib"
LEGACY_PLATFORM = "SwiftlyEmbeddedWindows.lib"
CONCURRENCY = "WinEmbeddedSwiftConcurrency.lib"
LEGACY_CONCURRENCY = "EmbeddedConcurrency.lib"
MANIFEST = "win-embedded-swift.json"
EMBEDDED = ["-enable-experimental-feature", "Embedded"]
SEARCH_OPTIONS = {"-target", "-sdk", "-resource-dir", "-static-stdlib"}
NO_LINK = {"-c", "-emit-object", "-emit-module", "-emit-assembly",
           "-S", "-emit-ir", "-emit-irgen", "-emit-bc", "-emit-sil", "-emit-silgen",
           "-typecheck", "-parse", "-dump-ast", "-print-ast", "-dump-parse", "-index-file"}


def digest(path):
    hasher = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def compiler_path():
    return resolve_executable(os.environ.get("WIN_EMBEDDED_SWIFTC", "swiftc.exe"))

def search_options(args):
    """Forward path-affecting driver options to the target-info probe."""
    options = {}
    i = 0
    while i < len(args):
        argument = args[i]
        if argument == "--":
            break
        if argument == "-static-stdlib":
            options[argument] = None
        elif argument in SEARCH_OPTIONS:
            i += 1
            if i >= len(args):
                raise ValueError(f"{argument} requires a value")
            options[argument] = args[i]
        i += 1
    return options


def driver_flags(options):
    return [value for item in options.items() for value in item if value is not None]


def target_info(compiler, options):
    probe = subprocess.run(
        [compiler, *EMBEDDED, *driver_flags(options), "-print-target-info"],
        check=True, stdout=subprocess.PIPE, encoding="utf-8",
    )
    return json.loads(probe.stdout)


def release_version(tag):
    match = re.fullmatch(r"swift-([0-9]+\.[0-9]+(?:\.[0-9]+)?)-RELEASE", tag)
    return match[1] if match else None


def available_windows_sdk(compiler, info, options):
    if "-sdk" in options:
        sdk = Path(options["-sdk"])
    elif os.environ.get("SDKROOT"):
        sdk = Path(os.environ["SDKROOT"])
    else:
        toolchain = compiler.parents[2]
        version = release_version(info.get("swiftCompilerTag", ""))
        if version is None:
            raise ValueError("Could not infer Windows.sdk from the release tag. Supply -sdk or set SDKROOT.")
        sdk = toolchain.parent.parent / "Platforms" / version / "Windows.platform/Developer/SDKs/Windows.sdk"
    if not (sdk / "usr/lib/swift").is_dir():
        raise ValueError("Could not find the installed Swift Windows.sdk. Supply -sdk or set SDKROOT.")
    return sdk.resolve()


def locate(compiler, options):
    initial = target_info(compiler, options)
    target = initial["target"]["moduleTriple"]
    if target not in TARGET_ARCHITECTURES:
        raise ValueError(f"This port supports {', '.join(TARGET_ARCHITECTURES)}, got {target}.")
    sdk = available_windows_sdk(compiler, initial, options)
    options["-sdk"] = str(sdk)
    info = target_info(compiler, options)
    resource = Path(info["paths"]["runtimeResourcePath"]).resolve()
    if not resource.is_dir():
        raise ValueError(f"Swift resource directory does not exist: {resource}")
    return info, sdk, resource / "embedded"


def download_archive(tag, setup):
    if release_version(tag) is None:
        raise ValueError("Core SDK generation needs an official Swift release tag. Supply an existing SDK via -resource-dir.")
    supplied_hash = ((setup.archive_sha256 if setup else None)
                     or os.environ.get("WIN_EMBEDDED_SWIFT_ARCHIVE_SHA256", "")).lower()
    if tag == VERIFIED_TAG:
        if supplied_hash and supplied_hash != VERIFIED_SHA256:
            raise ValueError(f"The supplied source checksum differs from the published pin for {tag}.")
        expected_hash = VERIFIED_SHA256
    else:
        if re.fullmatch(r"[0-9a-f]{64}", supplied_hash) is None:
            raise ValueError(f"For {tag}, provide the verified Swift source archive SHA-256 "
                             "with --archive-sha256 or WIN_EMBEDDED_SWIFT_ARCHIVE_SHA256.")
        expected_hash = supplied_hash
    supplied = (setup.archive if setup else None) or os.environ.get("WIN_EMBEDDED_SWIFT_ARCHIVE")
    if supplied:
        archive = Path(supplied).resolve(strict=True)
        if digest(archive) != expected_hash:
            raise ValueError(f"Swift source archive SHA-256 mismatch for {tag}.")
        return archive, expected_hash

    cache = Path(os.environ.get("LOCALAPPDATA", Path.home())) / "win-embedded-swift" / "sources"
    cache.mkdir(parents=True, exist_ok=True)
    archive = cache / (f"{tag}.tar.gz" if tag == VERIFIED_TAG else f"{tag}-{expected_hash}.tar.gz")
    if archive.is_file() and digest(archive) == expected_hash:
        return archive, expected_hash
    with tempfile.TemporaryDirectory(dir=cache) as temporary:
        download = Path(temporary) / archive.name
        url = f"https://codeload.github.com/swiftlang/swift/tar.gz/refs/tags/{tag}"
        run_tool("curl.exe", "--disable", "--fail", "--location", "--proto", "=https",
                 "--proto-redir", "=https", "--retry", "2", "--output", download, url)
        if digest(download) != expected_hash:
            raise ValueError(f"Downloaded source archive SHA-256 mismatch for {tag}.")
        os.replace(download, archive)
    return archive, expected_hash

def install_file(source, destination):
    """Publish a complete file with an exclusive destination name."""
    destination.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.link(source, destination)
    except FileExistsError:
        if digest(source) != digest(destination):
            raise ValueError(f"File already exists with different content: {destination}")


def recipe_environment(compiler, sdk, target):
    architecture = TARGET_ARCHITECTURES[target]
    if os.environ.get("VSCMD_ARG_TGT_ARCH", "").lower() != architecture:
        raise ValueError(f"Select a Visual Studio developer shell targeting {architecture} to build the SDK.")
    env = os.environ.copy()
    env["PATH"] = str(compiler.parent) + os.pathsep + env.get("PATH", "")
    env["SDKROOT"] = str(sdk)
    return env


def artifact_directory(modules, target):
    return modules if TARGET_ARCHITECTURES[target] == "x64" else modules / target


def ensure_installed(compiler, info, sdk, modules, setup=None):
    target = info["target"]["moduleTriple"]
    destination = artifact_directory(modules, target)
    module = modules / "Swift.swiftmodule" / f"{target}.swiftmodule"
    if module.is_file() and not (destination / MANIFEST).is_file():
        return install_sdk(compiler, info, sdk, modules, setup)
    with installation_lock(destination):
        return install_sdk(compiler, info, sdk, modules, setup)


def install_sdk(compiler, info, sdk, modules, setup):
    target = info["target"]["moduleTriple"]
    core_module = Path("Swift.swiftmodule") / f"{target}.swiftmodule"
    concurrency_module = Path("_Concurrency.swiftmodule") / f"{target}.swiftmodule"
    module = modules / core_module
    destination = artifact_directory(modules, target)
    manifest = destination / MANIFEST
    wants_concurrency = bool(setup and setup.concurrency)
    if module.is_file() and not manifest.is_file():
        if wants_concurrency:
            raise ValueError(f"Found a toolchain-owned module at {module}. It will not be replaced.")
        return False, False

    identity = {"compiler": info["compilerVersion"], "sha256": digest(compiler),
                "target": target, "recipe": 1, "windowsSdk": str(sdk)}
    if manifest.is_file():
        if json.loads(manifest.read_text(encoding="utf-8")) != identity:
            raise ValueError(f"The installed SDK in {destination} belongs to another toolchain or recipe.")
        for legacy_name, name in [(LEGACY_PLATFORM, PLATFORM), (LEGACY_CONCURRENCY, CONCURRENCY)]:
            legacy = destination / legacy_name
            output = destination / name
            if legacy.is_file() and not output.exists():
                install_file(legacy, output)
    elif any((destination / name).is_file() for name in (PLATFORM, CONCURRENCY, LEGACY_PLATFORM, LEGACY_CONCURRENCY)):
        raise ValueError(f"The resource directory contains an SDK owned by another installer: {destination}.")
    core_ready = module.is_file() and (destination / PLATFORM).is_file() and manifest.is_file()
    concurrency_ready = ((modules / concurrency_module).is_file()
                         and (destination / CONCURRENCY).is_file()
                         and (destination / "InternalShims/module.modulemap").is_file()
                         and (destination / "InternalShims/stdlib_shims.h").is_file())
    if core_ready and (not wants_concurrency or concurrency_ready):
        return True, concurrency_ready

    tag = info.get("swiftCompilerTag", "")
    if wants_concurrency and not concurrency_ready and tag != VERIFIED_TAG:
        raise ValueError(f"The bundled Windows concurrency patch supports {VERIFIED_TAG}.")
    env = recipe_environment(compiler, sdk, target)
    with tempfile.TemporaryDirectory(prefix=".win-embedded-swift-", dir=destination) as scratch:
        work = Path(scratch)
        core = modules
        if not core_ready:
            print(f"Building the Embedded standard library for {target} in {destination}", file=sys.stderr)
            core = work / "core"
            core.mkdir()
            archive, expected_hash = download_archive(tag, setup)
            subprocess.run([sys.executable, ROOT / "sdk/build.py", archive, core, tag, expected_hash, target, TARGET_ARCHITECTURES[target]], check=True, env=env)
            metadata = work / MANIFEST
            metadata.write_text(json.dumps(identity, indent=2) + "\n", encoding="utf-8")
            install_file(metadata, manifest)
            install_file(core / PLATFORM, destination / PLATFORM)
            install_file(core / core_module, module)
        if wants_concurrency and not concurrency_ready:
            print(f"Building Embedded concurrency in {destination}", file=sys.stderr)
            concurrency = work / "concurrency"
            subprocess.run(
                [sys.executable, ROOT / "sdk/build-windows-embedded-concurrency.py",
                 setup.swift_source, setup.llvm_source_include, setup.llvm_build_include,
                 core, concurrency, "--target", target], check=True, env=env,
            )
            for path in (concurrency / "InternalShims").rglob("*"):
                if path.is_file():
                    install_file(path, destination / path.relative_to(concurrency))
            install_file(concurrency / CONCURRENCY, destination / CONCURRENCY)
            install_file(concurrency / concurrency_module, modules / concurrency_module)
            concurrency_ready = True
    return True, concurrency_ready


def main(args):
    parser = argparse.ArgumentParser(prog="win-embedded-swift", description=__doc__)
    parser.add_argument("command", choices=["setup", "swift", "swiftc"])
    if not args or args[0] in {"-h", "--help"}:
        parser.print_help()
        print("Use setup --help for installation options. Pass compiler arguments after swift or swiftc.")
        return 0
    command = parser.parse_args(args[:1]).command
    compiler = compiler_path()
    passthrough = args[1:]
    if command == "setup":
        setup_parser = argparse.ArgumentParser(prog="win-embedded-swift setup")
        setup_parser.add_argument("--archive", type=Path, help="Local source archive matching the compiler release")
        setup_parser.add_argument("--archive-sha256", help="Trusted source archive SHA-256 for an unpinned release")
        setup_parser.add_argument("-target")
        setup_parser.add_argument("-sdk", type=Path)
        setup_parser.add_argument("-resource-dir", type=Path)
        setup_parser.add_argument("--concurrency", action="store_true")
        for name in ("swift-source", "llvm-source-include", "llvm-build-include"):
            setup_parser.add_argument(f"--{name}", type=Path)
        setup = setup_parser.parse_args(passthrough)
        if setup.concurrency and not all((setup.swift_source, setup.llvm_source_include,
                                         setup.llvm_build_include)):
            setup_parser.error("--concurrency requires all three Swift and LLVM source/include paths")
        options = {key: str(value) for key, value in (
            ("-target", setup.target), ("-sdk", setup.sdk), ("-resource-dir", setup.resource_dir)) if value}
        info, sdk, destination = locate(compiler, options)
        managed, concurrency = ensure_installed(compiler, info, sdk, destination, setup)
        print(f"Swift resource directory: {destination.parent}")
        profile = "core and concurrency" if concurrency else "core" if managed else "toolchain-owned"
        print(f"Embedded modules: {destination} ({profile})")
        if managed:
            print(f"Windows support archives: {artifact_directory(destination, info['target']['moduleTriple'])}")
        return 0

    if not passthrough or any(arg in {"-h", "-help", "--help", "-version", "--version"}
                              for arg in passthrough):
        return subprocess.call([compiler, *(passthrough or ["-help"])])
    options = search_options(passthrough)
    info, sdk, destination = locate(compiler, options)
    managed, concurrency = ensure_installed(compiler, info, sdk, destination)
    flags = [] if any(passthrough[i:i+2] == EMBEDDED for i in range(len(passthrough))) else EMBEDDED.copy()
    if "-wmo" not in passthrough and "-whole-module-optimization" not in passthrough:
        flags += ["-wmo"]
    if "-sdk" not in passthrough:
        flags += ["-sdk", str(sdk)]
    if managed and concurrency:
        flags += ["-I", str(artifact_directory(destination, info["target"]["moduleTriple"]) / "InternalShims")]
    inspecting = any(arg in NO_LINK or arg.startswith("-print-") for arg in passthrough)
    if managed and not inspecting:
        flags += ["-nostartfiles", "-libc", "MT", "-L", str(artifact_directory(destination, info["target"]["moduleTriple"])), "-lWinEmbeddedSwiftPlatform",
                  "-Xlinker", "kernel32.lib", "-Xlinker", "/OPT:REF"]
        if concurrency:
            flags += ["-lWinEmbeddedSwiftConcurrency", "-Xlinker", "mincore.lib"]
    return subprocess.call([compiler, *flags, *passthrough])


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"win-embedded-swift: {error}", file=sys.stderr)
        sys.exit(1)
