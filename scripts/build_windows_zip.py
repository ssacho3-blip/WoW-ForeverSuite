#!/usr/bin/env python3
"""Build a self-contained Windows All-in-One portable installer ZIP for ForeverSuite.

Includes all 15 v2/ForeverSuite* addon folders plus 1-click Windows installer/rollback
wrappers (Install_ForeverSuite_Windows.bat, Rollback_ForeverSuite_Windows.bat,
scripts/install_windows.ps1, README_WINDOWS.txt) and writes a paired .sha256 file.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import sys
import zipfile
from pathlib import Path

EXPECTED_ADDONS = [
    "ForeverSuite",
    "ForeverSuite_Data",
    "ForeverSuite_Data_Atlas",
    "ForeverSuite_Data_BiS",
    "ForeverSuite_Data_Dungeon",
    "ForeverSuite_Data_Items",
    "ForeverSuite_Data_MapExtra",
    "ForeverSuite_Data_MapPins",
    "ForeverSuite_Data_Pet",
    "ForeverSuite_Data_Profession",
    "ForeverSuite_Data_QuestExtra",
    "ForeverSuite_Data_Reward",
    "ForeverSuite_Fonts_Global",
    "ForeverSuite_Media",
    "ForeverSuite_Media_Assets",
]

FORBIDDEN_SEGMENTS = {
    "private",
    "foreversuite_dev",
    ".git",
    ".ds_store",
    "thumbs.db",
    "__pycache__",
}

RETIRED_LEGACY_ADDONS = {
    "foreversuitev2",
    "foreversuite_gjbridge",
}

MAX_ZIP_ENTRIES = 15_000
MAX_UNCOMPRESSED_BYTES = 768 * 1024 * 1024
WINDOWS_RESERVED_NAMES = {
    "CON", "PRN", "AUX", "NUL",
    *(f"COM{i}" for i in range(1, 10)),
    *(f"LPT{i}" for i in range(1, 10)),
}


def _raise_walk_error(err: OSError) -> None:
    raise err


def _validate_archive_rel_path(rel_posix: str) -> None:
    if not rel_posix or "\\" in rel_posix or "\0" in rel_posix:
        raise ValueError(f"Unsafe Windows archive path: {rel_posix!r}")
    for seg in rel_posix.split("/"):
        if (
            not seg
            or seg in {".", ".."}
            or any(ch in '<>:"|?*' or ord(ch) < 0x20 for ch in seg)
            or seg.endswith(".")
            or seg.endswith(" ")
        ):
            raise ValueError(f"Disallowed Windows path segment in archive: {rel_posix!r}")
        stem = seg.split(".", 1)[0].upper()
        if stem in WINDOWS_RESERVED_NAMES:
            raise ValueError(f"Windows reserved device name in archive: {rel_posix!r}")


def read_toc_version(toc_path: Path) -> str:
    text = toc_path.read_text(encoding="utf-8-sig")
    for line in text.splitlines():
        m = re.match(r"^\s*##\s*Version:\s*(.+?)\s*$", line)
        if m:
            return m.group(1).strip()
    raise ValueError(f"Missing ## Version header in {toc_path}")


def is_forbidden(rel_posix: str) -> bool:
    for seg in rel_posix.lower().split("/"):
        if seg in FORBIDDEN_SEGMENTS:
            return True
    return False


def build_readme(version: str) -> bytes:
    lines = [
        f"ForeverSuite v{version} — Windows 원클릭 설치 패키지 (WoW Forever _forever_)",
        "=" * 72,
        "",
        "[설치 방법 — 10초 완료]",
        "1. 이 ZIP 파일의 압축을 아무 폴더에나 해제합니다 (ZIP 내부에서 직접 실행하지 마세요).",
        "2. 'Install_ForeverSuite_Windows.bat' 파일을 더블클릭합니다.",
        "   (Windows SmartScreen 경고가 뜨면 '추가 정보' -> '실행' 클릭)",
        "3. WoW '_forever_' 설치 경로를 자동 감지하고 WTF 백업 + 15개 애드온 폴더를 자동 설치합니다.",
        "4. 설치 완료 시 Windows 작업 스케줄러(ForeverSuite_AutoUpdate)가 자동 등록되어",
        "   이후 새 버전이 나오면 로그인 시 + 30분마다 백그라운드로 자동 업데이트됩니다(창 깜빡임 없음).",
        "   (WoW 실행 중이면 파일 잠금을 피해 게임 종료 후 자동으로 적용됩니다.)",
        "5. 설치 완료 후 WoW 게임에서 '/reload' (또는 재실행) 후 '/fs' 로 확인합니다.",
        "",
        "[수동 즉시 업데이트 / 자동 업데이트 해제 / 롤백]",
        "- 즉시 업데이트 확인: 'Update_Now_Windows.bat' 더블클릭",
        "- 자동 업데이트 끄기: 'Disable_AutoUpdate_Windows.bat' 더블클릭",
        "- 직전 버전으로 롤백: 'Rollback_ForeverSuite_Windows.bat' 더블클릭",
        "",
        "[참고]",
        f"- 오프라인 원클릭 Setup.exe는 작업 스케줄러를 변경하지 않습니다. 기존 백그라운드 자동 업데이트를 켜 두었던 경우 Update_Now_Windows.bat 또는 Install_ForeverSuite_Windows.bat을 1회 실행하면 %USERPROFILE%\\.foreversuite\\updater\\ 스크립트도 v{version}으로 갱신됩니다.",
        "- 기본 설치는 타사 애드온(Baganator, WeakAuras 등)을 보존합니다 (단, Setup.exe 클린 설치 선택 시 타사 애드온은 백업 후 정리되며, 로컬 전용 동봉 빌드에서는 동봉 애드온이 함께 갱신됩니다).",
        "- 백업 및 로그 경로: %USERPROFILE%\\.foreversuite\\",
        "- WTF 폴더는 macOS와 Windows 간 그래픽/해상도 차이 때문에 별도 동기화하지 마세요.",
        "",
    ]
    return ("\r\n".join(lines)).encode("utf-8-sig")


def normalize_crlf_utf8_bom(data: bytes) -> bytes:
    text = data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    return text.replace("\n", "\r\n").encode("utf-8-sig")


def normalize_crlf_ascii(data: bytes) -> bytes:
    text = data.decode("utf-8-sig").replace("\r\n", "\n").replace("\r", "\n")
    return text.replace("\n", "\r\n").encode("ascii")


def build_windows_zip(
    repo_root: Path,
    out_dir: Path,
    tag: str | None = None,
    bundle_addons: list[Path] | None = None,
) -> tuple[Path, Path, str]:
    v2_root = repo_root / "v2"
    core_toc = v2_root / "ForeverSuite" / "ForeverSuite.toc"
    version = read_toc_version(core_toc)
    if tag:
        expected_ver = tag.lstrip("v")
        if expected_ver != version:
            raise ValueError(f"Tag version {expected_ver} != ForeverSuite.toc version {version}")

    for addon in EXPECTED_ADDONS:
        toc = v2_root / addon / f"{addon}.toc"
        if not toc.is_file():
            raise FileNotFoundError(f"Missing required addon TOC: {toc}")
        ver = read_toc_version(toc)
        if ver != version:
            raise ValueError(f"TOC version mismatch in {addon}: {ver} != {version}")

    install_bat = repo_root / "Install_ForeverSuite_Windows.bat"
    rollback_bat = repo_root / "Rollback_ForeverSuite_Windows.bat"
    update_bat = repo_root / "Update_Now_Windows.bat"
    disable_bat = repo_root / "Disable_AutoUpdate_Windows.bat"
    install_ps1 = repo_root / "scripts" / "install_windows.ps1"
    auto_ps1 = repo_root / "scripts" / "auto_update_windows.ps1"
    for req in (install_bat, rollback_bat, update_bat, disable_bat, install_ps1, auto_ps1):
        if not req.is_file():
            raise FileNotFoundError(f"Missing Windows installer file: {req}")

    is_bundled_local = bool(bundle_addons)
    effective_out_dir = out_dir
    if is_bundled_local and out_dir.resolve() == (repo_root / "dist").resolve():
        effective_out_dir = out_dir / "local-bundled"
    effective_out_dir.mkdir(parents=True, exist_ok=True)
    zip_name = (
        f"ForeverSuite-Windows-v{version}-bundled-local.zip"
        if is_bundled_local
        else f"ForeverSuite-Windows-v{version}.zip"
    )
    zip_path = effective_out_dir / zip_name
    sha_path = effective_out_dir / f"{zip_name}.sha256"
    top_prefix = f"ForeverSuite-Windows-v{version}"

    entries: dict[str, bytes] = {}
    entries[f"{top_prefix}/Install_ForeverSuite_Windows.bat"] = normalize_crlf_ascii(install_bat.read_bytes())
    entries[f"{top_prefix}/Rollback_ForeverSuite_Windows.bat"] = normalize_crlf_ascii(rollback_bat.read_bytes())
    entries[f"{top_prefix}/Update_Now_Windows.bat"] = normalize_crlf_ascii(update_bat.read_bytes())
    entries[f"{top_prefix}/Disable_AutoUpdate_Windows.bat"] = normalize_crlf_ascii(disable_bat.read_bytes())
    entries[f"{top_prefix}/scripts/install_windows.ps1"] = normalize_crlf_utf8_bom(install_ps1.read_bytes())
    entries[f"{top_prefix}/scripts/auto_update_windows.ps1"] = normalize_crlf_utf8_bom(auto_ps1.read_bytes())
    entries[f"{top_prefix}/README_WINDOWS.txt"] = build_readme(version)

    for addon in EXPECTED_ADDONS:
        addon_dir = v2_root / addon
        for root, dirs, files in os.walk(addon_dir, followlinks=False):
            root_path = Path(root)
            dirs[:] = sorted(d for d in dirs if not is_forbidden(d))
            for fname in sorted(files):
                fpath = root_path / fname
                if fpath.is_symlink():
                    raise ValueError(f"Symlink rejected during Windows packaging: {fpath}")
                rel_posix = fpath.relative_to(addon_dir).as_posix()
                if is_forbidden(rel_posix):
                    continue
                entries[f"{top_prefix}/v2/{addon}/{rel_posix}"] = fpath.read_bytes()

    if bundle_addons:
        seen_bundled_lower: set[str] = set()
        for raw_dir in bundle_addons:
            if raw_dir.is_symlink() or not raw_dir.exists() or not raw_dir.is_dir():
                raise ValueError(f"Invalid bundled addon directory (missing, non-dir, or symlink): {raw_dir}")
            addon_dir = raw_dir.resolve()
            addon_name = raw_dir.name
            low_name = addon_name.lower()
            if (
                not addon_name
                or addon_name.startswith(".")
                or "~" in addon_name
                or is_forbidden(addon_name)
                or low_name.startswith("blizzard_")
                or low_name == "foreversuite"
                or low_name.startswith("foreversuite_")
                or low_name in RETIRED_LEGACY_ADDONS
            ):
                raise ValueError(f"Disallowed bundled addon folder name: {addon_name}")
            _validate_archive_rel_path(addon_name)
            if low_name in seen_bundled_lower:
                raise ValueError(f"Duplicate bundled addon folder name: {addon_name}")
            seen_bundled_lower.add(low_name)
            has_toc = any(
                not p.is_symlink() and p.is_file() and p.name.lower() == f"{low_name}.toc"
                for p in addon_dir.iterdir()
            )
            if not has_toc:
                raise FileNotFoundError(f"Missing required TOC in bundled addon: {addon_dir / (addon_name + '.toc')}")
            for root, dirs, files in os.walk(addon_dir, followlinks=False, onerror=_raise_walk_error):
                root_path = Path(root)
                kept_dirs: list[str] = []
                for d in sorted(dirs):
                    dpath = root_path / d
                    if dpath.is_symlink():
                        raise ValueError(f"Symlink directory rejected during bundled addon packaging: {dpath}")
                    if not is_forbidden(d):
                        kept_dirs.append(d)
                dirs[:] = kept_dirs
                for fname in sorted(files):
                    fpath = root_path / fname
                    if fpath.is_symlink():
                        raise ValueError(f"Symlink rejected during bundled addon packaging: {fpath}")
                    rel_posix = fpath.relative_to(addon_dir).as_posix()
                    if is_forbidden(rel_posix):
                        continue
                    _validate_archive_rel_path(rel_posix)
                    entries[f"{top_prefix}/bundled_addons/{addon_name}/{rel_posix}"] = fpath.read_bytes()

    if len(entries) > MAX_ZIP_ENTRIES:
        raise ValueError(f"Archive entry count exceeds SFX limit: {len(entries)} > {MAX_ZIP_ENTRIES}")
    seen_archive_lower: set[str] = set()
    seen_dirs_lower: set[str] = set()
    total_uncompressed = 0
    for arcname, payload in entries.items():
        _validate_archive_rel_path(arcname)
        low_arc = arcname.lower()
        if low_arc in seen_archive_lower:
            raise ValueError(f"Case-insensitive duplicate archive path detected: {arcname}")
        seen_archive_lower.add(low_arc)
        parts = low_arc.split("/")
        for i in range(1, len(parts)):
            seen_dirs_lower.add("/".join(parts[:i]))
        total_uncompressed += len(payload)
    for low_arc in seen_archive_lower:
        if low_arc in seen_dirs_lower:
            raise ValueError(f"File/directory path collision detected in archive: {low_arc}")
    if total_uncompressed > MAX_UNCOMPRESSED_BYTES:
        raise ValueError(
            f"Archive uncompressed size exceeds SFX limit: {total_uncompressed} > {MAX_UNCOMPRESSED_BYTES}"
        )

    tmp_zip = effective_out_dir / f".{zip_name}.tmp"
    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for arcname in sorted(entries.keys()):
            zi = zipfile.ZipInfo(arcname, date_time=(2026, 1, 1, 0, 0, 0))
            zi.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(zi, entries[arcname])
    os.replace(tmp_zip, zip_path)

    digest = hashlib.sha256(zip_path.read_bytes()).hexdigest()
    sha_path.write_text(f"{digest}  {zip_name}\n", encoding="utf-8")
    return zip_path, sha_path, digest


def main() -> int:
    parser = argparse.ArgumentParser(description="Build ForeverSuite Windows portable installer ZIP")
    parser.add_argument("--repo-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--out", type=Path, default=None)
    parser.add_argument("--tag", type=str, default=None)
    parser.add_argument(
        "--bundle-addon",
        type=Path,
        action="append",
        default=[],
        help="Optional local-only companion addon folder to bundle under bundled_addons/ (repeatable)",
    )
    args = parser.parse_args()

    repo_root = args.repo_root.resolve()
    default_out = (repo_root / "dist" / "local-bundled") if args.bundle_addon else (repo_root / "dist")
    out_dir = (args.out or default_out).resolve()
    zip_path, sha_path, digest = build_windows_zip(
        repo_root,
        out_dir,
        tag=args.tag,
        bundle_addons=args.bundle_addon or None,
    )
    size_mb = zip_path.stat().st_size / (1024 * 1024)
    print(f"[OK] Windows ZIP built: {zip_path} ({size_mb:.2f} MB)")
    print(f"[OK] SHA-256: {digest} ({sha_path})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
