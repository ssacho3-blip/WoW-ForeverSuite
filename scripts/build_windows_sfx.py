#!/usr/bin/env python3
"""Assemble and verify ForeverSuite offline all-in-one Windows Setup.exe (PE overlay + 56B SHA-256 trailer).

Produces BOTH:
  - ForeverSuite-Setup-Windows-v{VERSION}.exe (+ .sha256)
  - ForeverSuite-Setup-Windows.exe            (+ .sha256)  [byte-identical stable latest download URL]
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import shutil
import struct
import sys
from pathlib import Path

TRAILER_MAGIC = b"FSESFX01"
TRAILER_LEN = 56  # 8B magic + 8B offset LE + 8B len LE + 32B sha256


def _sha256_file(path: Path) -> bytes:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.digest()


def verify_sfx_file(sfx_path: Path) -> dict[str, object]:
    """Fail-closed verifier for an assembled ForeverSuite Windows SFX .exe."""
    if not sfx_path.is_file():
        raise ValueError(f"SFX file not found: {sfx_path}")
    file_size = sfx_path.stat().st_size
    if file_size < TRAILER_LEN + 2:
        raise ValueError(f"SFX file too small ({file_size} bytes)")

    with sfx_path.open("rb") as f:
        header = f.read(2)
        if header != b"MZ":
            raise ValueError("SFX stub does not start with valid PE MZ header")
        f.seek(file_size - TRAILER_LEN)
        trailer = f.read(TRAILER_LEN)
        magic = trailer[:8]
        if magic != TRAILER_MAGIC:
            raise ValueError(f"Invalid SFX trailer magic: {magic!r}")
        payload_offset, payload_len = struct.unpack("<QQ", trailer[8:24])
        expected_sha = trailer[24:56]

        if payload_len == 0 or payload_offset + payload_len > file_size - TRAILER_LEN:
            raise ValueError(
                f"Invalid payload bounds: offset={payload_offset}, len={payload_len}, total={file_size}"
            )

        f.seek(payload_offset)
        h = hashlib.sha256()
        remaining = payload_len
        while remaining > 0:
            chunk = f.read(min(1024 * 1024, remaining))
            if not chunk:
                raise ValueError("Unexpected EOF while hashing SFX payload")
            h.update(chunk)
            remaining -= len(chunk)
        actual_sha = h.digest()
        if actual_sha != expected_sha:
            raise ValueError(
                f"SFX payload SHA-256 mismatch (expected={expected_sha.hex()}, actual={actual_sha.hex()})"
            )

    return {
        "file_size": file_size,
        "payload_offset": payload_offset,
        "payload_len": payload_len,
        "payload_sha256": expected_sha.hex(),
    }


def build_windows_sfx(
    stub_path: Path,
    zip_path: Path,
    out_dir: Path,
    version: str,
) -> dict[str, object]:
    """Assemble versioned and stable-latest byte-identical Windows offline Setup.exe artifacts."""
    if not stub_path.is_file():
        raise FileNotFoundError(f"Missing SFX stub binary: {stub_path}")
    if not zip_path.is_file():
        raise FileNotFoundError(f"Missing Windows payload ZIP: {zip_path}")

    stub_header = stub_path.read_bytes()[:2]
    if stub_header != b"MZ":
        raise ValueError(f"Stub binary is not a valid Windows PE executable (missing MZ): {stub_path}")

    clean_ver = version.lstrip("vV").strip()
    if not clean_ver or not re.match(r"^[0-9A-Za-z][0-9A-Za-z._-]*$", clean_ver) or ".." in clean_ver:
        raise ValueError(f"Invalid release version string: {version!r}")

    out_dir.mkdir(parents=True, exist_ok=True)
    versioned_name = f"ForeverSuite-Setup-Windows-v{clean_ver}.exe"
    latest_name = "ForeverSuite-Setup-Windows.exe"
    versioned_exe = out_dir / versioned_name
    latest_exe = out_dir / latest_name
    versioned_sha = out_dir / f"{versioned_name}.sha256"
    latest_sha = out_dir / f"{latest_name}.sha256"

    payload_offset = stub_path.stat().st_size
    payload_len = zip_path.stat().st_size
    payload_sha_bytes = _sha256_file(zip_path)
    trailer = TRAILER_MAGIC + struct.pack("<QQ", payload_offset, payload_len) + payload_sha_bytes
    assert len(trailer) == TRAILER_LEN

    tmp_exe = out_dir / f".{versioned_name}.tmp"
    exe_hasher = hashlib.sha256()
    with tmp_exe.open("wb") as out_f:
        for src in (stub_path, zip_path):
            with src.open("rb") as in_f:
                while True:
                    chunk = in_f.read(1024 * 1024)
                    if not chunk:
                        break
                    out_f.write(chunk)
                    exe_hasher.update(chunk)
        out_f.write(trailer)
        exe_hasher.update(trailer)

    os.replace(tmp_exe, versioned_exe)
    exe_sha_hex = exe_hasher.hexdigest()

    # Self-verify assembled SFX before creating stable latest alias
    meta = verify_sfx_file(versioned_exe)

    tmp_latest = out_dir / f".{latest_name}.tmp"
    shutil.copyfile(versioned_exe, tmp_latest)
    os.replace(tmp_latest, latest_exe)

    # Double-check byte parity via SHA-256
    latest_sha_hex = _sha256_file(latest_exe).hex()
    if latest_sha_hex != exe_sha_hex:
        raise RuntimeError("Latest alias EXE SHA-256 diverged from versioned EXE")

    versioned_sha.write_bytes(f"{exe_sha_hex}  {versioned_name}\n".encode("utf-8"))
    latest_sha.write_bytes(f"{exe_sha_hex}  {latest_name}\n".encode("utf-8"))

    return {
        "versioned_exe": versioned_exe,
        "latest_exe": latest_exe,
        "versioned_sha": versioned_sha,
        "latest_sha": latest_sha,
        "exe_sha256": exe_sha_hex,
        "payload_sha256": meta["payload_sha256"],
        "file_size": meta["file_size"],
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Build ForeverSuite Windows offline 1-click Setup.exe")
    parser.add_argument("--stub", type=Path, required=True, help="Path to compiled win-sfx-stub.exe")
    parser.add_argument("--zip", type=Path, required=True, help="Path to ForeverSuite-Windows-vX.Y.Z.zip")
    parser.add_argument("--out", type=Path, required=True, help="Output directory")
    parser.add_argument("--version", type=str, required=True, help="Release semver (e.g. 6.13.0 or v6.13.0)")
    args = parser.parse_args()

    res = build_windows_sfx(
        stub_path=args.stub.resolve(),
        zip_path=args.zip.resolve(),
        out_dir=args.out.resolve(),
        version=args.version,
    )
    size_mb = int(res["file_size"]) / (1024 * 1024)
    print(f"[OK] Windows Offline Setup EXE built: {res['versioned_exe']} ({size_mb:.2f} MB)")
    print(f"[OK] Stable Latest Alias EXE built:   {res['latest_exe']} (byte-identical)")
    print(f"[OK] EXE SHA-256:     {res['exe_sha256']}")
    print(f"[OK] Payload SHA-256: {res['payload_sha256']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
