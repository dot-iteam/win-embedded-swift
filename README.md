# win-embedded-swift

The CLI is built with Embedded Swift for x64 and ARM64 Windows. It uses the selected Windows Swift toolchain and Visual Studio C++ tools for the target architecture. Select a compiler with WIN_EMBEDDED_SWIFTC or let the launcher find swiftc.exe on PATH.

## Use the native executable

From this repository, enter the production directory. If the executable and sdk folder are already in your current directory, run the commands directly.

~~~powershell
Set-Location production
.\win-embedded-swift.exe swiftc -Osize Examples/Desktop.swift -o Desktop.exe
.\Desktop.exe
~~~

The program prints 210. You can use the swift subcommand as a spelling for the same ahead-of-time compile. The arguments are passed through to the selected swiftc. The proxy adds Embedded mode and whole-module optimization.

On the first compilation for a resource directory, the CLI installs the matching standard library and Windows support library. Use a Visual Studio developer shell targeting the architecture you are building. The CLI uses the release tag reported by that compiler and verifies the corresponding Swift source archive before running GYB. Swift 6.4.2 has a built-in checksum. Other official releases require a trusted checksum and must be compatible with the core build recipe below.

## Install without compiling an app

~~~powershell
.\win-embedded-swift.exe setup
.\win-embedded-swift.exe setup --archive C:\src\swift-swift-6.4.2-RELEASE.tar.gz
~~~

Setup prints the compiler's effective resource directory and the installed Embedded directory. Stock swiftc can then find the module when you explicitly enable Embedded mode. The proxy also supplies the Windows support library and link options for executables. Existing compiler-owned files are preserved.

Use -sdk or SDKROOT for a custom Swift Windows platform SDK and -resource-dir for a separate writable resource tree. Use the same resource override for subsequent builds. Keep the sdk folder beside the executable.

Python runs the Swift release's upstream GYB templates when building SDK modules. The native CLI uses WIN_EMBEDDED_PYTHON if set, then Swift's bundled Python if available, then python.exe on PATH. Cached SDK compilation and the CLI itself run without a Python launcher.

## Use another Swift release

If your compiler already ships a Windows Embedded SDK, the launcher uses its modules and linker defaults. You can also use -resource-dir to select an existing resource tree built for that compiler.

To build the core SDK for another official Swift release, obtain a trusted SHA-256 for the GitHub source tarball for that compiler's exact release tag. Set WIN_EMBEDDED_SWIFT_ARCHIVE_SHA256 before running the first proxy compile, or use it explicitly with setup:

~~~powershell
.\win-embedded-swift.exe setup --archive-sha256 $expectedHash
# For offline setup, also supply the matching release source tarball.
.\win-embedded-swift.exe setup --archive $sourceArchive --archive-sha256 $expectedHash
~~~

The launcher resolves the selected compiler's effective resource directory and builds with that compiler. Cached SDKs are checked against the compiler and Windows SDK path. Use a separate resource directory when two toolchains would otherwise share one. The core recipe requires compatible Embedded Swift source layout and Windows platform hooks. Swift 6.4.2 is the verified toolchain here. Custom builds or snapshots can use a compatible preinstalled SDK and an explicit -sdk if needed.

## Target Windows ARM64

Use an ARM64 Visual Studio developer shell. On an x64 machine, open an x64-to-ARM64 developer shell, where VSCMD_ARG_TGT_ARCH is arm64. Use the x64 launcher on the x64 build machine:

~~~powershell
$target = 'aarch64-unknown-windows-msvc'
.\production\win-embedded-swift.exe setup -target $target
.\production\win-embedded-swift.exe swiftc -target $target -Osize Examples/Desktop.swift -o Desktop-arm64.exe
.\Build-Production.ps1 -Architecture arm64
~~~

Run Desktop-arm64.exe on Windows ARM64. The ARM64 build of the launcher is published under production/arm64. When building on Windows ARM64, the production script also runs the ARM64 bootstrap and compares its self-hosted build. The x64 launcher remains at production/win-embedded-swift.exe.

Both targets can share a Swift resource directory. Each has its own Swift module, archives, and install metadata. To build the ARM64 concurrency SDK, pass the same -target option to setup --concurrency.

## Optional concurrency

The bundled source patch for building the optional concurrency SDK is specific to Swift 6.4.2. Provide the matching Swift source tree and the LLVM source and configured include directories. Git applies the Windows concurrency patch.

~~~powershell
.\win-embedded-swift.exe setup --concurrency --swift-source C:/src/swift --llvm-source-include C:/src/llvm-project/llvm/include --llvm-build-include C:/build/llvm/include
.\win-embedded-swift.exe swiftc -parse-as-library -Osize Examples/Concurrency.swift -o Concurrent.exe
.\Concurrent.exe
~~~

The example prints 55. Swift 6.4.2 intentionally disables implicit concurrency imports in Embedded mode on non-WASI targets, so the example explicitly imports _Concurrency. If a future toolchain moves these APIs and removes the old module, a canImport(_Concurrency) guard can keep that import conditional. The installed profile includes the static runtime and shim module map.

## Rebuild production from source

Install Zig 0.15.2 for source builds and put zig.exe on PATH, or set WIN_EMBEDDED_ZIG to its full path. The production build compiles the Zig host bridge before compiling the CLI. From the repository root, run this in a Visual Studio developer shell targeting x64 or ARM64:

~~~powershell
.\Build-Production.ps1
~~~

The original Python and batch launcher creates the first Embedded executable. The bootstrap launcher uses the same release and checksum selection as the native launcher. When the build machine can run the target executable, the first Embedded executable compiles and links a second copy of itself. The script uses the same intermediate object and output paths for both builds and checks SHA-256 equality before publishing to production. Pass -ResourceDirectory to link both builds against a specific SDK resource directory. The original launcher remains available for bootstrap. The production directory contains the native executable, SDK inputs, examples, and verification report.

## Build the Swift package or compile examples with the stock compiler

The repository root also has a Swift package. See the [command examples](Examples/README.md) for tested builds using swift build, swift run, swiftc, and swift -frontend. The two application sources can be built as package products or as standalone programs.

## Run regression checks

Use a Visual Studio developer shell targeting the architecture this Windows installation can run.

~~~powershell
.\Tests\Verify-WindowsHost.ps1
~~~

The host checks cover executable lookup, captured child handles, and platform allocation hooks. The script also runs Python checks for tool lookup, Swift frontend response files, and lock interoperability. To use updated platform hooks in newly linked programs, provision an SDK into a fresh resource directory.

[Implementation and resource paths](Implementation.md)
