"""Resolve build tools without implicit Windows current-directory search."""

from contextlib import contextmanager
import csv
import ctypes
from ctypes import wintypes
import os
from pathlib import Path
import subprocess
import time


def resolve_executable(name):
    name = os.fspath(name)
    path = Path(name)
    if not path.suffix:
        path = path.with_suffix(".exe")
    if path.suffix.lower() != ".exe":
        raise ValueError(f"Expected a Windows executable: {name}")

    if any(separator in name for separator in "\\/:"):
        if path.is_file():
            return path.resolve()
    else:
        entries = next(csv.reader([os.environ.get("PATH", "")], delimiter=";", skipinitialspace=True), [])
        for entry in entries:
            directory = Path(entry.strip())
            if directory.is_absolute() and (directory / path).is_file():
                return (directory / path).resolve()

    raise FileNotFoundError(f"Could not locate {name}. Use a developer shell with the tool on PATH or specify its path.")


def run_tool(name, *arguments, **options):
    return subprocess.run([resolve_executable(name), *arguments], check=True, **options)


def write_response_file(path, arguments):
    lines = []
    for argument in arguments:
        value = str(argument).replace("\\", "/")
        if any(character in value for character in ('"', "\0", "\r", "\n")):
            raise ValueError(f"Invalid character in Swift frontend response file argument: {value!r}")
        lines.append(f'"{value}"')
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


@contextmanager
def installation_lock(directory, timeout=600):
    """Use the same exclusive Win32 file handle as the native launcher."""
    directory.mkdir(parents=True, exist_ok=True)
    filename = directory / ".win-embedded-swift.lock"
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    open_file = kernel.CreateFileW
    open_file.argtypes = (
        wintypes.LPCWSTR, wintypes.DWORD, wintypes.DWORD, wintypes.LPVOID,
        wintypes.DWORD, wintypes.DWORD, wintypes.HANDLE,
    )
    open_file.restype = wintypes.HANDLE
    close_handle = kernel.CloseHandle
    close_handle.argtypes = (wintypes.HANDLE,)
    close_handle.restype = wintypes.BOOL
    invalid_handle = ctypes.c_void_p(-1).value
    deadline = time.monotonic() + timeout

    while True:
        # GENERIC_READ | GENERIC_WRITE, no sharing, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL.
        handle = open_file(str(filename), 0xC0000000, 0, None, 4, 0x80, None)
        if handle != invalid_handle:
            try:
                yield
            finally:
                close_handle(handle)
            return
        error = ctypes.get_last_error()
        if error != 32:  # ERROR_SHARING_VIOLATION
            raise ctypes.WinError(error)
        if time.monotonic() >= deadline:
            raise TimeoutError(f"Timed out waiting for SDK setup in {directory}.")
        time.sleep(0.1)
