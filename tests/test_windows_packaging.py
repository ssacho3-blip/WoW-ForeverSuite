"""Tests for Windows 1-click installer, auto-updater, bootstrap, and portable ZIP packager."""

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
    def test_ps1_scripts_bom_crlf_balanced_braces_and_safety_markers(self) -> None:
        for rel in ("scripts/install_windows.ps1", "scripts/auto_update_windows.ps1"):
            p = REPO_ROOT / rel
            raw = p.read_bytes()
            self.assertTrue(raw.startswith(b"\xef\xbb\xbf"), f"{rel} must have UTF-8 BOM for PowerShell 5.1")
            self.assertIn(b"\r\n", raw, f"{rel} must use CRLF line endings")
            text = raw.decode("utf-8-sig")
            self.assertNotIn("\n", text.replace("\r\n", ""), f"{rel} must use pure CRLF (no bare LF)")
            self.assertEqual(text.count("{"), text.count("}"), f"Unbalanced curly braces in {rel}")

        boot_raw = (REPO_ROOT / "scripts/bootstrap_windows.ps1").read_bytes()
        self.assertFalse(boot_raw.startswith(b"\xef\xbb\xbf"), "bootstrap_windows.ps1 must be BOM-free for irm | iex on PS 5.1")
        boot = boot_raw.decode("ascii")
        self.assertIn("\r\n", boot, "bootstrap_windows.ps1 must use CRLF")
        self.assertEqual(boot.count("{"), boot.count("}"), "Unbalanced curly braces in bootstrap_windows.ps1")

        inst = (REPO_ROOT / "scripts/install_windows.ps1").read_text(encoding="utf-8-sig")
        self.assertNotIn(", $null)", inst, "install_windows.ps1 must use [NullString]::Value instead of $null in File::Replace for PS 5.1")
        self.assertIn("[NullString]::Value", inst)
        # P0-1 regression (WIN-OWN-01): Invoke-AtomicAddonSwap MUST NEVER wildcard-delete ForeverSuite_* outside $ExpectedAddOns!
        self.assertNotIn('-like "ForeverSuite_*"', inst, "WIN-OWN-01: install_windows.ps1 must NEVER wildcard-delete non-managed ForeverSuite_* folders")
        self.assertIn("-BackupMode", inst, "WIN-OWN-01: backup copy must preserve all files inside managed folders")
        # P1-9 & Sol #3 regression: installer validates ExpectedVersion, ExpectedCurrentVersion, EnforceRollbackHold & ClearRollbackHold INSIDE installer.lock
        for marker in (
            "$ExpectedVersion",
            "$ExpectedCurrentVersion",
            "$EnforceRollbackHold",
            "$ClearRollbackHold",
            "$backupLockPath",
            "Get-TocVersion $installedToc",
            "swap_journal*.json",
        ):
            self.assertIn(marker, inst, f"P1-9: missing marker {marker} in install_windows.ps1")
        for addon in build_windows_zip.EXPECTED_ADDONS:
            self.assertIn(f'"{addon}"', inst, f"Missing addon {addon} in install_windows.ps1")
        for marker in (
            "WOW6432Node\\Blizzard Entertainment\\World of Warcraft",
            "FolderBrowserDialog",
            "prev_backup_",
            "WTF_backup_",
            "ZipFile]::CreateFromDirectory",
            "Invoke-AtomicAddonSwap",
            "installer.lock",
            "backup.complete",
            ".tmp_backup_",
            "$keepOldDir",
            "$promoted",
            "ReparsePoint",
            "config.json",
            "auto_update_windows.ps1",
            "Test-WowProcessRunning",
            "$orderedNames",
            "rollback_hold.json",
            "$wtfTmp",
            "WindowsPowerShell\\v1.0\\powershell.exe",
        ):
            self.assertIn(marker, inst, f"Missing marker {marker} in install_windows.ps1")

        auto = (REPO_ROOT / "scripts/auto_update_windows.ps1").read_text(encoding="utf-8-sig")
        self.assertNotIn('$Repo = [string]$cfg.repo', auto, "auto_update_windows.ps1 must NOT allow config.json repo hijack")
        self.assertNotIn(", $null)", auto, "auto_update_windows.ps1 must use [NullString]::Value instead of $null in File::Replace for PS 5.1")
        # Sol #3 regression: auto_update_windows.ps1 MUST NEVER delete rollback_hold.json outside installer.lock!
        self.assertNotIn("Remove-Item -LiteralPath $RollbackHoldPath", auto, "Sol #3: auto_update_windows.ps1 must delegate rollback_hold deletion to installer.lock via -ClearRollbackHold")
        self.assertIn("[NullString]::Value", auto)
        for marker in (
            "ForeverSuite_AutoUpdate",
            "autoupdate.lock",
            "run_hidden.vbs",
            "Assert-TrustedGitHubUrl",
            "Assert-SafeAddonTree",
            "$PinnedRepo",
            "rollback_hold.json",
            "$remoteVer -le $heldVer",
            "Expand-ZipSafe",
            "512L * 1024L * 1024L",
            "Test-WowProcessRunning",
            "Get-FileHash",
            "SHA256",
            "Zip-Slip",
            "RepetitionDuration",
            "Register-ScheduledTask",
            "schtasks.exe",
            "-Encoding Unicode",
            "1439",
            "WindowsPowerShell\\v1.0\\powershell.exe",
            "-ExpectedVersion",
            "-ExpectedCurrentVersion",
            "-EnforceRollbackHold",
            "-ClearRollbackHold",
            "Get-LocalInstalledVersion $pkgSourceV2",
            "$installerParams.ContainsKey(",
            "$siblingInstaller",
            "$resolvedSelfDir",
            "매개변수 메타데이터 검증에 실패했습니다",
            "[switch]$Scheduled",
            "-Quiet -Scheduled",
        ):
            self.assertIn(marker, auto, f"Missing marker {marker} in auto_update_windows.ps1")

        for marker in (
            "SecurityProtocolType]::Tls12",
            "Get-FileHash",
            "shaFileName -cne $zipName",
            "install_windows.ps1",
            "releases/latest",
            "512L * 1024L * 1024L",
            "WindowsPowerShell\\v1.0\\powershell.exe",
        ):
            self.assertIn(marker, boot, f"Missing marker {marker} in bootstrap_windows.ps1")

    def test_bat_wrappers_are_pure_ascii_crlf(self) -> None:
        for name, target_ps, extra in [
            ("Install_ForeverSuite_Windows.bat", "install_windows.ps1", "-PauseOnExit"),
            ("Rollback_ForeverSuite_Windows.bat", "install_windows.ps1", "-Rollback"),
            ("Update_Now_Windows.bat", "auto_update_windows.ps1", "-PauseOnExit"),
            ("Disable_AutoUpdate_Windows.bat", "auto_update_windows.ps1", "-UnregisterTask"),
        ]:
            p = REPO_ROOT / name
            raw = p.read_bytes()
            text = raw.decode("ascii")
            self.assertIn("\r\n", text, f"{name} must use CRLF")
            self.assertIn("setlocal DisableDelayedExpansion", text, f"{name} must disable delayed expansion")
            self.assertIn(
                "%SystemRoot%\\System32\\WindowsPowerShell\\v1.0\\powershell.exe",
                text,
                f"{name} must invoke absolute WindowsPowerShell path",
            )
            self.assertIn("pushd", text, f"{name} must use pushd for UNC compatibility")
            self.assertIn("popd", text, f"{name} must pair popd")
            self.assertIn(target_ps, text)
            self.assertIn(extra, text)

    def test_build_windows_zip_complete_and_clean(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            zip_path, sha_path, digest = build_windows_zip.build_windows_zip(REPO_ROOT, out_dir)
            self.assertTrue(zip_path.is_file())
            self.assertTrue(sha_path.is_file())

            actual_sha = hashlib.sha256(zip_path.read_bytes()).hexdigest()
            self.assertEqual(digest, actual_sha)
            self.assertIn(f"{actual_sha}  {zip_path.name}", sha_path.read_text(encoding="utf-8"))

            ver = build_windows_zip.read_toc_version(REPO_ROOT / "v2" / "ForeverSuite" / "ForeverSuite.toc")
            prefix = f"ForeverSuite-Windows-v{ver}"

            with zipfile.ZipFile(zip_path, "r") as zf:
                names = set(zf.namelist())
                for req in (
                    f"{prefix}/Install_ForeverSuite_Windows.bat",
                    f"{prefix}/Rollback_ForeverSuite_Windows.bat",
                    f"{prefix}/Update_Now_Windows.bat",
                    f"{prefix}/Disable_AutoUpdate_Windows.bat",
                    f"{prefix}/scripts/install_windows.ps1",
                    f"{prefix}/scripts/auto_update_windows.ps1",
                    f"{prefix}/README_WINDOWS.txt",
                ):
                    self.assertIn(req, names)

                for addon in build_windows_zip.EXPECTED_ADDONS:
                    self.assertIn(f"{prefix}/v2/{addon}/{addon}.toc", names)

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

    def test_build_windows_zip_with_bundled_addons_and_validation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            out_dir = root / "out"
            bundle_dir = root / "Baganator"
            bundle_dir.mkdir()
            (bundle_dir / "Baganator.toc").write_text("## Interface: 16001\n", encoding="utf-8")
            (bundle_dir / "Core.lua").write_text("local x = 1\n", encoding="utf-8")

            zip_path, _, _ = build_windows_zip.build_windows_zip(
                REPO_ROOT,
                out_dir,
                bundle_addons=[bundle_dir],
            )
            ver = build_windows_zip.read_toc_version(REPO_ROOT / "v2" / "ForeverSuite" / "ForeverSuite.toc")
            self.assertEqual(
                zip_path.name,
                f"ForeverSuite-Windows-v{ver}-bundled-local.zip",
                "Local bundled build must use -bundled-local.zip filename to never overwrite official release ZIP",
            )
            prefix = f"ForeverSuite-Windows-v{ver}"
            with zipfile.ZipFile(zip_path, "r") as zf:
                names = set(zf.namelist())
                self.assertIn(f"{prefix}/bundled_addons/Baganator/Baganator.toc", names)
                self.assertIn(f"{prefix}/bundled_addons/Baganator/Core.lua", names)
                readme = zf.read(f"{prefix}/README_WINDOWS.txt").decode("utf-8-sig")
                self.assertIn(f"v{ver}", readme)
                self.assertNotIn("v7.1.1", readme)

            bad_bliz = root / "Blizzard_Bad"
            bad_bliz.mkdir()
            (bad_bliz / "Blizzard_Bad.toc").write_text("## Interface: 16001\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                build_windows_zip.build_windows_zip(REPO_ROOT, out_dir, bundle_addons=[bad_bliz])

            no_toc = root / "NoTocAddon"
            no_toc.mkdir()
            (no_toc / "Init.lua").write_text("local x = 1\n", encoding="utf-8")
            with self.assertRaises(FileNotFoundError):
                build_windows_zip.build_windows_zip(REPO_ROOT, out_dir, bundle_addons=[no_toc])

            # Reject symlink root BEFORE resolve()
            sym_bundle = root / "SymAddon"
            sym_bundle.symlink_to(bundle_dir)
            with self.assertRaises(ValueError):
                build_windows_zip.build_windows_zip(REPO_ROOT, out_dir, bundle_addons=[sym_bundle])

            # Reject forbidden root name (Private)
            priv_dir = root / "Private"
            priv_dir.mkdir()
            (priv_dir / "Private.toc").write_text("## Interface: 16001\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                build_windows_zip.build_windows_zip(REPO_ROOT, out_dir, bundle_addons=[priv_dir])

            # Reject Windows reserved filename inside bundled addon
            res_dir = root / "ReservedFileAddon"
            res_dir.mkdir()
            (res_dir / "ReservedFileAddon.toc").write_text("## Interface: 16001\n", encoding="utf-8")
            (res_dir / "CON.lua").write_text("local x = 1\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                build_windows_zip.build_windows_zip(REPO_ROOT, out_dir, bundle_addons=[res_dir])

            # Reject retired legacy ForeverSuiteV2 folder name (matches Rust SFX denylist)
            leg_dir = root / "ForeverSuiteV2"
            leg_dir.mkdir()
            (leg_dir / "ForeverSuiteV2.toc").write_text("## Interface: 16001\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                build_windows_zip.build_windows_zip(REPO_ROOT, out_dir, bundle_addons=[leg_dir])


if __name__ == "__main__":
    unittest.main()
