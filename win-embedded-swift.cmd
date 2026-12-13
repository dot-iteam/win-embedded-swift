@echo off
setlocal
if defined WIN_EMBEDDED_PYTHON goto explicit
set "compiler=%WIN_EMBEDDED_SWIFTC%"
if not defined compiler for %%I in (swiftc.exe) do set "compiler=%%~$PATH:I"
if not defined compiler goto fallback
for %%I in ("%compiler%") do set "bundled=%%~dpI..\..\..\..\Python-3.10.1\usr\bin\python.exe"
if not exist "%bundled%" goto fallback
"%bundled%" "%~dp0win_embedded_swift.py" %*
exit /b %errorlevel%
:explicit
"%WIN_EMBEDDED_PYTHON%" "%~dp0win_embedded_swift.py" %*
exit /b %errorlevel%
:fallback
set "launcher="
for %%I in (py.exe) do set "launcher=%%~$PATH:I"
if not defined launcher goto python
"%launcher%" -3 "%~dp0win_embedded_swift.py" %*
exit /b %errorlevel%
:python
for %%I in (python.exe) do set "launcher=%%~$PATH:I"
if not defined launcher (
    >&2 echo Could not find Python on PATH. Set WIN_EMBEDDED_PYTHON.
    exit /b 1
)
"%launcher%" "%~dp0win_embedded_swift.py" %*
exit /b %errorlevel%
