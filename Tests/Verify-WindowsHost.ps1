[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$architecture = $env:VSCMD_ARG_TGT_ARCH
if ($architecture -notin 'x64', 'arm64') {
    throw 'Use a Visual Studio developer shell targeting the architecture this machine can run.'
}

$root = Split-Path -Parent $PSScriptRoot
& "$root/Build-WindowsHost.ps1" -Architecture $architecture
$hostObject = if ($architecture -eq 'arm64') { 'WindowsHost-arm64.obj' } else { 'WindowsHost.obj' }
$previousTest = $env:WIN_EMBEDDED_HOST_TEST
$build = New-Item -ItemType Directory -Force (Join-Path $root ".build/Tests/$architecture")
Push-Location -LiteralPath $build.FullName
try {
    $flags = @('/nologo', '/std:c11', '/W4', '/WX', '/MT', "/I$root/Native", "$PSScriptRoot/WindowsHostTests.c",
               "$root/sdk/Platform.c", "$root/.build/$hostObject", '/Fehost-regression.exe', '/link', '/STACK:4194304')
    & cl.exe @flags
    if ($LASTEXITCODE) { throw 'Building the Windows host tests failed.' }
    & ./host-regression.exe $build.FullName
    if ($LASTEXITCODE) { throw 'The Windows host tests failed.' }
    $env:WIN_EMBEDDED_HOST_TEST = Join-Path $build.FullName 'host-regression.exe'
    $python = if ($env:WIN_EMBEDDED_PYTHON) { $env:WIN_EMBEDDED_PYTHON } else { 'python.exe' }
    & $python -m unittest discover -s "$root/Tests"
    if ($LASTEXITCODE) { throw 'The Python host interoperability tests failed.' }
} finally {
    $env:WIN_EMBEDDED_HOST_TEST = $previousTest
    Pop-Location
}
