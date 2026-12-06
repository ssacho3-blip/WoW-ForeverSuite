"""Tests for ForeverSuite offline all-in-one Windows SFX (.exe) builder & trailer integrity."""

from __future__ import annotations

import hashlib
import struct
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

import build_windows_sfx  # noqa: E402
import build_windows_zip  # noqa: E402


class WindowsSfxTests(unittest.TestCase):
    def test_sfx_assembly_trailer_verification_and_latest_alias_parity(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            fake_stub = out_dir / "win-sfx-stub.exe"
            # Minimal MZ header + dummy PE stub bytes
            fake_stub.write_bytes(b"MZ" + b"\x00" * 510)

            zip_path, _, zip_digest = build_windows_zip.build_windows_zip(REPO_ROOT, out_dir)
            ver = build_windows_zip.read_toc_version(REPO_ROOT / "v2" / "ForeverSuite" / "ForeverSuite.toc")

            res = build_windows_sfx.build_windows_sfx(
                stub_path=fake_stub,
                zip_path=zip_path,
                out_dir=out_dir,
                version=ver,
            )

            ver_exe = out_dir / f"ForeverSuite-Setup-Windows-v{ver}.exe"
            latest_exe = out_dir / "ForeverSuite-Setup-Windows.exe"
            ver_sha = out_dir / f"ForeverSuite-Setup-Windows-v{ver}.exe.sha256"
            latest_sha = out_dir / "ForeverSuite-Setup-Windows.exe.sha256"

            self.assertEqual(res["versioned_exe"], ver_exe)
            self.assertEqual(res["latest_exe"], latest_exe)
            for p in (ver_exe, latest_exe, ver_sha, latest_sha):
                self.assertTrue(p.is_file(), f"Missing output artifact: {p}")

            # Versioned and stable-latest EXE MUST be byte-identical
            ver_bytes = ver_exe.read_bytes()
            latest_bytes = latest_exe.read_bytes()
            self.assertEqual(ver_bytes, latest_bytes)

            exe_sha = hashlib.sha256(ver_bytes).hexdigest()
            self.assertEqual(res["exe_sha256"], exe_sha)
            ver_sha_bytes = ver_sha.read_bytes()
            latest_sha_bytes = latest_sha.read_bytes()
            self.assertNotIn(b"\r", ver_sha_bytes, ".sha256 must use LF only (no Windows CRLF)")
            self.assertNotIn(b"\r", latest_sha_bytes, ".sha256 must use LF only (no Windows CRLF)")
            self.assertEqual(ver_sha_bytes.decode("utf-8"), f"{exe_sha}  {ver_exe.name}\n")
            self.assertEqual(latest_sha_bytes.decode("utf-8"), f"{exe_sha}  {latest_exe.name}\n")

            # Verify 56-byte trailer parses & matches embedded ZIP SHA-256
            meta = build_windows_sfx.verify_sfx_file(ver_exe)
            self.assertEqual(meta["payload_offset"], 512)
            self.assertEqual(meta["payload_len"], zip_path.stat().st_size)
            self.assertEqual(meta["payload_sha256"], zip_digest)

    def test_sfx_verify_rejects_corrupted_payload_or_bad_magic(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            out_dir = Path(td)
            fake_stub = out_dir / "stub.exe"
            fake_stub.write_bytes(b"MZ" + b"\x90" * 126)
            fake_zip = out_dir / "payload.zip"
            fake_zip.write_bytes(b"PK\x03\x04dummy-zip-payload")

            res = build_windows_sfx.build_windows_sfx(
                stub_path=fake_stub,
                zip_path=fake_zip,
                out_dir=out_dir,
                version="6.13.0",
            )
            exe_path = res["versioned_exe"]

            # Flip 1 byte in payload -> MUST fail closed
            tampered = bytearray(exe_path.read_bytes())
            tampered[132] ^= 0xFF
            tampered_path = out_dir / "tampered.exe"
            tampered_path.write_bytes(bytes(tampered))
            with self.assertRaises(ValueError):
                build_windows_sfx.verify_sfx_file(tampered_path)

            # Corrupt magic -> MUST fail closed
            bad_magic = bytearray(exe_path.read_bytes())
            bad_magic[-56:-48] = b"BADMAGIC"
            bad_magic_path = out_dir / "bad_magic.exe"
            bad_magic_path.write_bytes(bytes(bad_magic))
            with self.assertRaises(ValueError):
                build_windows_sfx.verify_sfx_file(bad_magic_path)

            # Truncated file -> MUST fail closed
            trunc = out_dir / "trunc.exe"
            trunc.write_bytes(struct.pack("<Q", 0))
            with self.assertRaises(ValueError):
                build_windows_sfx.verify_sfx_file(trunc)


if __name__ == "__main__":
    unittest.main()
