import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "sdk"))
from windows_tools import installation_lock, resolve_executable, write_response_file


class WindowsToolTests(unittest.TestCase):
    def test_bare_tool_requires_absolute_path_entry(self):
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            tool = directory / "fixture.exe"
            tool.touch()
            original_directory = Path.cwd()
            try:
                os.chdir(directory)
                with patch.dict(os.environ, {"PATH": ".;;"}):
                    with self.assertRaises(FileNotFoundError):
                        resolve_executable("fixture")
                    self.assertEqual(resolve_executable(r".\fixture.exe"), tool.resolve())
                with patch.dict(os.environ, {"PATH": f'"{directory}"'}):
                    self.assertEqual(resolve_executable("fixture.exe"), tool.resolve())
            finally:
                os.chdir(original_directory)

    def test_installation_lock_times_out_and_reopens_after_release(self):
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            with installation_lock(directory):
                with self.assertRaises(TimeoutError):
                    with installation_lock(directory, timeout=0):
                        self.fail("Acquired the SDK lock twice")
            with installation_lock(directory, timeout=0):
                self.assertTrue((directory / ".win-embedded-swift.lock").exists())

    def test_native_and_python_share_the_installation_lock(self):
        native = os.environ.get("WIN_EMBEDDED_HOST_TEST")
        if not native:
            self.skipTest("Run Verify-WindowsHost.ps1 to test cross-language locking.")
        with tempfile.TemporaryDirectory() as work:
            directory = Path(work)
            path = directory / ".win-embedded-swift.lock"
            with subprocess.Popen([native, "--hold-lock", path], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True) as child:
                try:
                    self.assertEqual(child.stdout.readline().strip(), "locked")
                    with self.assertRaises(TimeoutError):
                        with installation_lock(directory, timeout=0):
                            self.fail("Acquired a lock already held by Zig")
                finally:
                    child.communicate("\n", timeout=10)
                self.assertEqual(child.returncode, 0)
            with installation_lock(directory, timeout=0):
                self.assertTrue(path.exists())

    def test_response_file_rejects_multiline_and_unescaped_arguments(self):
        with tempfile.TemporaryDirectory() as work:
            response = Path(work) / "flags.rsp"
            for invalid in ('foo"bar', "foo\nbar", "foo\rbar", "foo\0bar"):
                with self.subTest(argument=invalid), self.assertRaises(ValueError):
                    write_response_file(response, ["-I", invalid])
            self.assertFalse(response.exists())
            write_response_file(response, ["-I", r"C:\Swift SDK"])
            self.assertEqual(response.read_text(encoding="utf-8"), '"-I"\n"C:/Swift SDK"\n')


if __name__ == "__main__":
    unittest.main()
