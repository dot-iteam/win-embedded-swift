[CmdletBinding()]
param(
    [string]$Archive,
    [string]$ResourceDirectory,
    [ValidateSet('x64', 'arm64')]
    [string]$Architecture = $env:VSCMD_ARG_TGT_ARCH
)

$ErrorActionPreference = 'Stop'
if (!$Architecture -or $env:VSCMD_ARG_TGT_ARCH -ne $Architecture) {
    throw 'Run from a Visual Studio developer shell targeting x64 or arm64, matching -Architecture.'
}
$osArchitecture = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
$runBootstrap = $Architecture -eq 'x64' -or $osArchitecture -eq 'Arm64'
$isArm = $Architecture -eq 'arm64'
$target = if ($isArm) { 'aarch64-unknown-windows-msvc' } else { 'x86_64-unknown-windows-msvc' }
$build = if ($isArm) { '.build/arm64' } else { '.build' }
$production = if ($isArm) { 'production/arm64' } else { 'production' }
$hostObject = if ($isArm) { '.build/WindowsHost-arm64.obj' } else { '.build/WindowsHost.obj' }
if ($Archive) { $Archive = (Resolve-Path -LiteralPath $Archive).Path }
$resourceFlags = @()
if ($ResourceDirectory) {
    $resource = Get-Item -LiteralPath $ResourceDirectory
    if (!$resource.PSIsContainer) { throw '-ResourceDirectory must point to an existing directory.' }
    $resourceFlags = @('-resource-dir', $resource.FullName)
}
$originalArchive = $env:WIN_EMBEDDED_SWIFT_ARCHIVE
Push-Location -LiteralPath $PSScriptRoot
try {
    if ($Archive) { $env:WIN_EMBEDDED_SWIFT_ARCHIVE = $Archive }
    New-Item -ItemType Directory -Force -Path "$build/repro","$build/bootstrap","$build/self-hosted" | Out-Null
    & "$PSScriptRoot/Build-WindowsHost.ps1" -Architecture $Architecture

    # The linker stamps the PE with a content-derived value. Compile both
    # generations to the same explicit object path to stabilize Swift's hash.
    $object = "$build/repro/WinEmbeddedSwift.obj"
    $binary = "$build/repro/win-embedded-swift.exe"
    $bootstrap = "$build/bootstrap/win-embedded-swift.exe"
    $selfHosted = "$build/self-hosted/win-embedded-swift.exe"
    $compile = @('-target', $target, '-c', '-Osize', '-parse-as-library', '-module-name', 'WinEmbeddedSwift',
        '-I', 'Native', 'Native/WinEmbeddedSwift.swift', 'Native/CoreRecipe.swift',
        'Native/ConcurrencyRecipe.swift', '-o', $object) + $resourceFlags
    $linkArgs = @('-target', $target, '-Xlinker', '/Brepro', '-Xlinker', '/STACK:4194304', $object, $hostObject, '-o', $binary) + $resourceFlags

    & .\win-embedded-swift.cmd swiftc @compile
    if ($LASTEXITCODE) { throw 'Legacy launcher failed to compile the bootstrap.' }
    & .\win-embedded-swift.cmd swiftc @linkArgs
    if ($LASTEXITCODE) { throw 'Legacy launcher failed to link the bootstrap.' }
    Copy-Item -LiteralPath $binary -Destination $bootstrap -Force

    $first = (Get-FileHash -LiteralPath $bootstrap -Algorithm SHA256).Hash
    $artifact = $bootstrap
    $report = @("Cross-compiled $target SHA-256  $first", 'Run this artifact on Windows ARM64 to verify self-hosting.')
    if ($runBootstrap) {
        & $bootstrap swiftc @compile
        if ($LASTEXITCODE) { throw 'The Embedded Swift bootstrap failed to compile itself.' }
        & $bootstrap swiftc @linkArgs
        if ($LASTEXITCODE) { throw 'The Embedded Swift bootstrap failed to link itself.' }
        Copy-Item -LiteralPath $binary -Destination $selfHosted -Force

        $second = (Get-FileHash -LiteralPath $selfHosted -Algorithm SHA256).Hash
        if ($first -ne $second) { throw "Executable SHA-256 mismatch. Bootstrap $first. Self-hosted $second." }
        $artifact = $selfHosted
        $report = @("Bootstrap SHA-256    $first", "Self-hosted SHA-256  $second", 'The executable files match byte for byte.')
    }

    New-Item -ItemType Directory -Force -Path "$production/sdk","$production/Examples" | Out-Null
    Copy-Item -LiteralPath $artifact -Destination "$production/win-embedded-swift.exe" -Force
    Copy-Item -LiteralPath sdk/Platform.c,sdk/windows-embedded-cooperative.patch -Destination "$production/sdk" -Force
    Copy-Item -LiteralPath Examples/Desktop.swift,Examples/Concurrency.swift,Examples/README.md -Destination "$production/Examples" -Force
    Copy-Item -LiteralPath LICENSE.txt,NOTICE.txt -Destination $production -Force
    Copy-Item -LiteralPath README.md,Implementation.md -Destination $production -Force
    $report | Set-Content -Encoding ascii -LiteralPath "$production/verification.txt"
    Get-Content "$production/verification.txt"
    Write-Host "Published $production/win-embedded-swift.exe"
} finally {
    $env:WIN_EMBEDDED_SWIFT_ARCHIVE = $originalArchive
    Pop-Location
}
