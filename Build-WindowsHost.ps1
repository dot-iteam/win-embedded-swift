[CmdletBinding()]
param(
    [string]$Zig = $env:WIN_EMBEDDED_ZIG,
    [ValidateSet('x64', 'arm64')]
    [string]$Architecture = $(if ($env:VSCMD_ARG_TGT_ARCH) { $env:VSCMD_ARG_TGT_ARCH } else {
        [System.Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant()
    })
)

$ErrorActionPreference = 'Stop'
if (!$Zig) { $Zig = (Get-Command zig.exe -ErrorAction Stop).Source }
$Zig = (Get-Command $Zig -ErrorAction Stop).Source
$build = Join-Path $PSScriptRoot '.build'
$zigArch = if ($Architecture -eq 'arm64') { 'aarch64' } else { 'x86_64' }
$objectName = if ($Architecture -eq 'arm64') { 'WindowsHost-arm64.obj' } else { 'WindowsHost.obj' }
$object = Join-Path $build $objectName
New-Item -ItemType Directory -Force -Path $build | Out-Null
Push-Location -LiteralPath $PSScriptRoot
try {
    & $Zig build-obj Native/WindowsHost.zig -target "$zigArch-windows-msvc" -O ReleaseSafe -fllvm "-femit-bin=$object"
    if ($LASTEXITCODE) { throw 'Zig Windows host bridge compilation failed.' }
} finally {
    Pop-Location
}
