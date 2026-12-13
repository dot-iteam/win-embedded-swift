# Embedded Swift command examples

Open a Visual Studio developer shell for the target architecture and run from the repository root with a compatible Swift toolchain. These examples were verified with Swift 6.4.2. Provision the Embedded SDK into the compiler resource directory with the [standalone installer](../README.md). If you are reusing an older managed install, run setup to add the current library names before using these commands. The desktop target needs the core SDK. The concurrency example and package-built CLI need the augmented SDK because they link runtime and Unicode support from it.

## Select the architecture

The examples below use x64 by default. For ARM64, provision the SDK with -target aarch64-unknown-windows-msvc and use an ARM64 Visual Studio developer shell. The proxy accepts the same -target flag for compilation. For a SwiftPM cross-build from x64, run SDK provisioning first in the ARM64 shell. Then use an x64 developer shell so SwiftPM can run its manifest. With the package flags below, add the ARM64 linker library paths explicitly: 
~~~powershell
$env:WIN_EMBEDDED_SWIFT_TARGET = 'aarch64-unknown-windows-msvc'
$packageFlags += @('--triple', $env:WIN_EMBEDDED_SWIFT_TARGET)
foreach ($path in ($env:LIB -split ';')) {
    if ($path -notmatch '[\\/]x64[\\/]?$') { continue }
    $arm64Path = $path -replace 'x64([\\/]?)$', 'arm64$1'
    if (Test-Path -LiteralPath $arm64Path) {
        $packageFlags += @('-Xlinker', "/LIBPATH:$arm64Path")
    }
}
~~~

Compile the Zig bridge with Build-WindowsHost.ps1 -Architecture arm64 before building the launcher product. Run ARM64 outputs on Windows ARM64.

With stock swiftc on ARM64, use -target aarch64-unknown-windows-msvc and use embedded/aarch64-unknown-windows-msvc for -L and the InternalShims include path. Leave -resource-dir at the Swift resource root.

## Build the Swift package with swift build

Install Zig 0.15.2 and run .\Build-WindowsHost.ps1 before building the CLI product. The script compiles the host bridge to .build/WindowsHost.obj. Set WIN_EMBEDDED_ZIG to the full path to zig.exe if it is outside PATH. Building either example by itself skips the host bridge. After changing the Zig source, rerun the script and use a fresh --scratch-path so SwiftPM relinks the CLI.

The repository root Package.swift defines three executable products. It enables Embedded mode on their Swift targets. The following command also passes the flag explicitly through SwiftPM and selects the Windows linker and CRT options used by this port.

~~~powershell
.\Build-WindowsHost.ps1
$packageFlags = @(
    '--scratch-path', '.build/package-release',
    '--build-system', 'native', '-c', 'release', '-debug-info-format', 'none',
    '-Xswiftc', '-enable-experimental-feature', '-Xswiftc', 'Embedded',
    '-Xswiftc', '-use-ld=link', '-Xswiftc', '-libc', '-Xswiftc', 'MT',
    '-Xlinker', '/NODEFAULTLIB:msvcrt'
)
swift build @packageFlags
if ($LASTEXITCODE) { throw 'Embedded package build failed.' }
$bin = swift build @packageFlags --show-bin-path
& (Join-Path $bin 'win-embedded-swift.exe') --help
& (Join-Path $bin 'embedded-desktop.exe')
& (Join-Path $bin 'embedded-concurrency.exe')
~~~

The examples print 210 and 55. Concurrency.swift explicitly imports _Concurrency because Swift 6.4.2 Embedded mode requires it on Windows. To build only the desktop example with the core SDK, use swift build @packageFlags --product embedded-desktop. To run a built package product through SwiftPM:

~~~powershell
swift run @packageFlags --skip-build embedded-desktop
~~~

The static CRT and Microsoft linker overrides need to come from the command line because SwiftPM appends its default Windows CRT and linker arguments after the target settings. Disable DWARF debug info because Microsoft LINK rejects the DWARF linker option.

## Build a Swift program directly with swiftc

SwiftPM evaluates Package.swift and builds package products. The swiftc command takes Swift source and object files directly. This example compiles the same desktop source without evaluating the manifest.

~~~powershell
$target = 'x86_64-unknown-windows-msvc'
$info = swiftc -enable-experimental-feature Embedded -target $target -print-target-info | ConvertFrom-Json
$modules = Join-Path $info.paths.runtimeResourcePath 'embedded'

# Set this to the Windows.sdk installed for the selected Swift toolchain.
$windowsSdk = "$env:LOCALAPPDATA/Programs/Swift/Platforms/6.4.2/Windows.platform/Developer/SDKs/Windows.sdk"
$core = @('-enable-experimental-feature','Embedded','-wmo','-target',$target,'-sdk',$windowsSdk)
$link = @('-nostartfiles','-libc','MT','-L',$modules,'-lWinEmbeddedSwiftPlatform','-Xlinker','kernel32.lib')
$out = '.build/command-examples'
New-Item -ItemType Directory -Force $out | Out-Null

swiftc @core @link -Osize Examples/Desktop.swift -o "$out/Desktop.exe"
& "$out/Desktop.exe"
~~~

For the concurrency example, use the same variables and add the shim path and runtime libraries:

~~~powershell
swiftc @core @link -I "$modules/InternalShims" -lWinEmbeddedSwiftConcurrency -Xlinker mincore.lib -parse-as-library -Osize Examples/Concurrency.swift -o "$out/Concurrent.exe"
& "$out/Concurrent.exe"
~~~

## Compile to an object with swift -frontend

Stock swift can invoke the frontend explicitly. This compiles an object, and swiftc drives the final link. The stock swift script interpreter cannot run in Embedded whole-module mode.

~~~powershell
swift -frontend @core -c -Osize Examples/Desktop.swift -o "$out/Desktop.obj"
swiftc @core @link "$out/Desktop.obj" -o "$out/DesktopFromFrontend.exe"
& "$out/DesktopFromFrontend.exe"
~~~

The final command prints 210. These commands use the implicit Embedded module path from the selected Swift resource directory. If you provisioned a custom resource directory, set WIN_EMBEDDED_SWIFT_RESOURCE_DIR for the package and pass -resource-dir with that same path for direct compiler commands.
