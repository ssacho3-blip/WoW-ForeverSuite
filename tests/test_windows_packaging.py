"""Tests for Windows 1-click installer scripts and portable ZIP packager."""

from __future__ import annotations

import hashlib
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import build_windows_zip  # noqa: E402


class WindowsPackagingTests(unittest.TestCase):
    def test_ps1_encoding_bom_crlf_and_safety_markers(self) -> None:
        ps1 = REPO_ROOT / "scripts" / "install_windows.ps1"
        raw = ps1.read_bytes()
        self.assertTrue(raw.startswith(b"\xef\xbb\xbf"), "install_windows.ps1 must have UTF-8 BOM for PowerShell 5.1")
        self.assertIn(b"\r\n", raw, "install_windows.ps1 must use CRLF line endings")
        text = raw.decode("utf-8-sig")
        for addon in build_windows_zip.EXPECTED_ADDONS:
            self.assertIn(f'"{addon}"', text, f"Missing addon {addon} in install_windows.ps1")
        self.assertIn("WOW6432Node\\Blizzard Entertainment\\World of Warcraft", text)
        self.assertIn("FolderBrowserDialog", text)
        self.assertIn("prev_backup_", text)
        self.assertIn("WTF_backup_", text)
        self.assertIn("ZipFile]::CreateFromDirectory", text)
        self.assertIn("Invoke-AtomicAddonSwap", text)
        self.assertIn("installer.lock", text)
        self.assertIn("backup.complete", text)
        self.assertIn(".tmp_backup_", text)
        self.assertIn("$keepOldDir", text)
        self.assertIn("$promoted", text)
        self.assertIn("ReparsePoint", text)
        self.assertEqual(text.count("{"), text.count("}"), "Unbalanced curly braces in install_windows.ps1")

    def test_bat_wrappers_are_pure_ascii_crlf(self) -> None:
        for name, extra in [
            ("Install_ForeverSuite_Windows.bat", "-PauseOnExit"),
            ("Rollback_ForeverSuite_Windows.bat", "-Rollback"),
        ]:
            p = REPO_ROOT / name
            raw = p.read_bytes()
            text = raw.decode("ascii")
            self.assertIn("\r\n", text, f"{name} must use CRLF")
            self.assertIn("pushd", text, f"{name} must use pushd for UNC compatibility")
            self.assertIn("popd", text, f"{name} must pair popd")
            self.assertIn("install_windows.ps1", text)
            self.assertIn(extra, text)

    def test_build_windows_zip_complete_and_clean(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            zip_path, sha_path, digest = build_windows_zip.build_windows_zip(REPO_ROOT, out_dir)
            self.assertTrue(zip_path.is_file())
            self.assertTrue(sha_path.is_file())

            # Verify SHA-256 matches file contents
            actual_sha = hashlib.sha256(zip_path.read_bytes()).hexdigest()
            self.assertEqual(digest, actual_sha)
            self.assertIn(f"{actual_sha}  {zip_path.name}", sha_path.read_text(encoding="utf-8"))

            ver = build_windows_zip.read_toc_version(REPO_ROOT / "v2" / "ForeverSuite" / "ForeverSuite.toc")
            prefix = f"ForeverSuite-Windows-v{ver}"

            with zipfile.ZipFile(zip_path, "r") as zf:
                names = set(zf.namelist())
                self.assertIn(f"{prefix}/Install_ForeverSuite_Windows.bat", names)
                self.assertIn(f"{prefix}/Rollback_ForeverSuite_Windows.bat", names)
                self.assertIn(f"{prefix}/scripts/install_windows.ps1", names)
                self.assertIn(f"{prefix}/README_WINDOWS.txt", names)

                # All 15 addon TOCs present
                for addon in build_windows_zip.EXPECTED_ADDONS:
                    self.assertIn(f"{prefix}/v2/{addon}/{addon}.toc", names)

                # Zero forbidden files
                for n in names:
                    self.assertFalse(build_windows_zip.is_forbidden(n), f"Forbidden file in ZIP: {n}")

    def test_cli_invocation_and_tag_mismatch_fail_closed(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            res = subprocess.run(
                [sys.executable, str(REPO_ROOT / "scripts" / "build_windows_zip.py"), "--out", td, "--tag", "v9.9.9"],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(res.returncode, 0, "Mismatched tag must fail closed")


if __name__ == "__main__":
    unittest.main()
