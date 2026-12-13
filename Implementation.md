# Implementation and resource paths

## Effective Swift resource directory

The effective resource directory comes from paths.runtimeResourcePath reported by the selected swiftc -print-target-info. The CLI probes with Embedded mode and the applicable -target, -sdk, -resource-dir, and -static-stdlib options. It locates the matching installed Windows.sdk when the caller has supplied neither -sdk nor SDKROOT. The following command shows the library and module paths for your default compiler:

~~~powershell
swiftc -enable-experimental-feature Embedded -target x86_64-unknown-windows-msvc -print-target-info
~~~

For a standard per-user Swift 6.4.2 installation, the resource directory is typically under the toolchain's usr/lib/swift, even though the Windows platform SDK is under Platforms. The Windows SDK provides platform and Clang modules. The Embedded module installed here goes under the effective Swift resource root returned by the compiler.

~~~text
<effective Swift resource directory>/
  embedded/
    Swift.swiftmodule/<module-target-triple>.swiftmodule
    WinEmbeddedSwiftPlatform.lib
    win-embedded-swift.json
    _Concurrency.swiftmodule/<module-target-triple>.swiftmodule  (optional)
    WinEmbeddedSwiftConcurrency.lib                                         (optional)
    InternalShims/                                                   (optional)
~~~

The Swift frontend searches the embedded subdirectory when Embedded mode is enabled. Resource overrides can therefore select an independent SDK installation. The selected directory must exist and be writable to install there. An existing toolchain-owned Embedded standard library is preserved. [Swift 6.4.2 frontend search-path implementation](https://github.com/swiftlang/swift/blob/swift-6.4.2-RELEASE/lib/Frontend/CompilerInvocation.cpp#L185-L231)

The Swift frontend discovers Swift.swiftmodule and _Concurrency.swiftmodule there when Embedded mode is enabled. Their names and target-specific filenames are Swift module conventions. WinEmbeddedSwiftPlatform.lib and WinEmbeddedSwiftConcurrency.lib are this project's static COFF libraries. They live alongside the modules so the launcher selects the matching archives from the same resource tree. The layout above shows x64 archives and metadata in embedded/. ARM64 keeps its archives, InternalShims, and install metadata under embedded/aarch64-unknown-windows-msvc/. Swift modules for both architectures are under their shared .swiftmodule directories, with one file per target triple. The compiler does not search that directory for those archive names automatically. The proxy and Package.swift supply the library names explicitly. For existing managed installs, setup checks the manifest, adds the new archive names using the existing bytes, and leaves the old archive names usable by older commands.

## What the production executable does

1. Native/WinEmbeddedSwift.swift implements argument forwarding, resource directory discovery, compiler identity checks, source verification, SDK installation, and command dispatch in Embedded Swift. Native/WindowsHost.zig provides native process startup, Win32 filesystem and process operations, and SHA-256. The C ABI in Native/WindowsHost.h is imported by Swift. The bridge uses bounded stack buffers and caller-provided result storage. The Zig build uses ReleaseSafe, so bounds and other runtime safety checks remain enabled. The launcher reserves a 4 MiB stack and bounds the depth of directory walks. The stack-only design applies to the bridge. The Embedded Swift SDK still provides application allocation through sdk/Platform.c. Child arguments are quoted for Windows and sent to CreateProcessW without going through a shell.
2. The native CLI probes the real swiftc with the same target, SDK, and resource options used for compilation. The native launcher and the Python bootstrap serialize installs for each target using the same exclusive Windows file handle. It publishes complete staged files and records the compiler identity.
3. Native/CoreRecipe.swift extracts the verified Swift release sources, selects Embedded files, adapts the ManagedBuffer allocation-size call, drives upstream GYB, and invokes swift-frontend, cl, and lib. The Windows platform hook source is sdk/Platform.c.
4. Native/ConcurrencyRecipe.swift stages the matching source tree, applies sdk/windows-embedded-cooperative.patch, runs upstream GYB, compiles _Concurrency and the C++ runtime, and publishes the static archive and shim headers. Python executes the upstream templates during both build recipes. Set WIN_EMBEDDED_PYTHON to the absolute path of a Python interpreter if the default search picks a different installation. Set WIN_EMBEDDED_SWIFTC to select the Swift compiler.
5. The compiler proxy adds the Embedded and whole-module flags. It adds the Windows support library at link time, plus the concurrency library if installed. Both swift and swiftc subcommands select ahead-of-time compilation through the real swiftc.

## Build input and process boundaries

A bare tool name resolves through absolute PATH entries. Use an explicit path to select a local executable. The native launcher sends arguments directly to CreateProcessW. For captured output, it passes only the three standard handles to the child. [Win32 process creation](https://learn.microsoft.com/en-us/windows/win32/procthread/creating-processes)

SDK generation hashes a staged copy of the Swift source archive and extracts that copy. The selected compiler, SDK directory, local checkout passed to setup --concurrency, and the project recipes are trusted build inputs. The launcher uses an HTTPS-only curl invocation and verifies the archive checksum before using downloaded bytes.

## Bootstrap and self-build

Build-Production.ps1 uses the old launcher for generation one and the Embedded Swift executable for generation two. Both invocations compile to the same explicit object path and link to the same PE output path with /Brepro. Separate copies go to .build/bootstrap and .build/self-hosted. The script requires identical SHA-256 hashes before publishing to production. The production executable and its SDK recipes do not use the old Python CLI or batch launcher.

## Build with Swift Package Manager

The root manifest builds the native CLI, desktop example, and concurrency example as Embedded Swift targets. It queries the selected compiler for its resource directory and links against the provisioned SDK. The SwiftPM-built CLI tries the checkout sdk directory for recipe inputs when an adjacent sdk folder is unavailable. The production executable continues to use its adjacent sdk directory.

The verified Windows package command sets the static CRT, selects Microsoft LINK, and disables the DWARF linker flag. The [command examples](Examples/README.md) show the full invocation alongside stock swiftc and swift -frontend commands.

## Link with stock swiftc

Use the same target and resource options used at setup. For the default resource path and standard Swift installation:

~~~powershell
$target = 'x86_64-unknown-windows-msvc'
$info = swiftc -enable-experimental-feature Embedded -target $target -print-target-info | ConvertFrom-Json
$embedded = Join-Path $info.paths.runtimeResourcePath 'embedded'
$flags = @('-enable-experimental-feature', 'Embedded', '-wmo', '-target', $target,
           '-nostartfiles', '-libc', 'MT', '-L', $embedded, '-lWinEmbeddedSwiftPlatform', '-Xlinker', 'kernel32.lib')
swiftc @flags -Osize Examples/Desktop.swift -o Desktop.exe
~~~

On Windows, Swift 6.4.2 Embedded mode requires an explicit import _Concurrency for actors, async functions, and task groups. For concurrency, add -I "$embedded/InternalShims", -lWinEmbeddedSwiftConcurrency, and -Xlinker mincore.lib. Add -parse-as-library for the provided @main example. Installing modules enables stock compiler discovery. Linking uses the platform support library and the selected link options.


Stock swift also accepts a frontend-only object build when you provide the Windows platform SDK explicitly:

~~~powershell
$windowsSdk = 'C:\path\to\Windows.sdk'
swift -frontend -c -sdk $windowsSdk -enable-experimental-feature Embedded -wmo -target x86_64-unknown-windows-msvc Examples/Desktop.swift -o Desktop.obj
~~~

The stock swift script interpreter rejects the whole-module mode required for Embedded builds. The win-embedded-swift.exe swift command selects ahead-of-time compilation using swiftc.

## Embedded concurrency and linked code

Swift 6.4.2 sets DisableImplicitConcurrencyModuleImport in Embedded mode for every non-WASI target. Explicit import _Concurrency is used by upstream Embedded tests as well. [Swift frontend import rule](https://github.com/swiftlang/swift/blob/swift-6.4.2-RELEASE/lib/Frontend/CompilerInvocation.cpp#L1699-L1702)

Swift 6.4.2's Embedded runtime only enables the custom Swift serial-executor dispatch path for WASI. The task-preference API withTaskExecutorPreference is marked unavailable in Embedded mode. The upstream custom-executor test replaces the scheduler through C hooks, which is a separate mechanism. The Windows port targets the shared Embedded baseline. [Upstream actor dispatch](https://github.com/swiftlang/swift/blob/swift-6.4.2-RELEASE/stdlib/public/Concurrency/Actor.cpp) [Task executor API](https://github.com/swiftlang/swift/blob/swift-6.4.2-RELEASE/stdlib/public/Concurrency/Task%2BTaskExecutor.swift) [C scheduler test](https://github.com/swiftlang/swift/blob/swift-6.4.2-RELEASE/test/embedded/custom-executor.swift)

The runtime is a static COFF archive. Its C++ functions and data use separate sections so unused code can be discarded. The proxy puts kernel32.lib before the optional mincore.lib so general Windows imports resolve the same way in both profiles. On both x64 and ARM64, the desktop example produced byte-identical PE binaries with and without the optional concurrency link inputs.

## Versioning

The launcher reads the compiler's release tag and runtimeResourcePath from -print-target-info. For core setup, it selects the matching official release archive, parses the Embedded source list and feature flags from Swift's source files, and serializes the module with the selected compiler. Swift 6.4.2 has a bundled source checksum. For another release, supply the verified SHA-256 using --archive-sha256 or WIN_EMBEDDED_SWIFT_ARCHIVE_SHA256. A source archive supplied via --archive or WIN_EMBEDDED_SWIFT_ARCHIVE must match that checksum and the selected release. The core recipe checks its source layout and ManagedBuffer hook before installing.

The install manifest ties the generated SDK to the compiler identity, target, and Windows SDK path. Embedded Swift's ABI and serialized modules are compiler-dependent. An upstream SDK already installed for the selected toolchain can be used directly. The bundled concurrency patch is specific to Swift 6.4.2 and is required only when provisioning this project's optional concurrency runtime from source. [Embedded Swift ABI documentation](https://docs.swift.org/latest/documentation/embeddedswift/abi/)
