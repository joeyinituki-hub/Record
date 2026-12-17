#!/usr/bin/env python3
"""Validate a Hermes backup before any persistent state is replaced."""

from __future__ import annotations

import hashlib
import os
import re
import sys
import tarfile
from pathlib import Path, PurePosixPath

BACKUP_ROOT = Path("/backup")
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,95}\.tar\.gz$")
MAX_ENTRIES = 200_000
MAX_TOTAL = 20 * 1024 * 1024 * 1024
FORBIDDEN = {
    "home/.env",
    "home/auth.json",
    "home/.hermes/auth.json",
    "home/.codex/auth.json",
}


def validate_member(member: tarfile.TarInfo) -> str:
    name = member.name.rstrip("/")
    path = PurePosixPath(name)
    normalized = path.as_posix()
    if (
        not name
        or "\\" in name
        or path.is_absolute()
        or name != normalized
        or any(part in {"", ".", ".."} for part in path.parts)
        or path.parts[0] not in {"home", "workspace"}
    ):
        raise ValueError(f"unsafe archive path: {member.name!r}")
    if normalized in FORBIDDEN or normalized.startswith("home/.codex/"):
        raise ValueError(f"credential path is forbidden: {normalized}")
    if not (member.isfile() or member.isdir()) or getattr(member, "sparse", None):
        raise ValueError(f"links and special files are forbidden: {normalized}")
    return normalized


def validate_archive(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while block := source.read(1024 * 1024):
            digest.update(block)

    seen: set[str] = set()
    total = 0
    count = 0
    with tarfile.open(path, "r:gz") as archive:
        for member in archive:
            normalized = validate_member(member)
            if normalized in seen:
                raise ValueError(f"duplicate archive entry: {normalized}")
            seen.add(normalized)
            count += 1
            total += member.size
            if count > MAX_ENTRIES:
                raise ValueError("archive exceeds entry limit")
            if total > MAX_TOTAL:
                raise ValueError("archive exceeds uncompressed size limit")
    return digest.hexdigest()


def main() -> int:
    if os.geteuid() == 0:
        print("Refusing to validate as root", file=sys.stderr)
        return 70
    name = os.environ.get("ARCHIVE_NAME", "")
    if not NAME_RE.fullmatch(name):
        print("ARCHIVE_NAME is missing or invalid", file=sys.stderr)
        return 71
    try:
        print(validate_archive(BACKUP_ROOT / name))
    except Exception as exc:
        print(f"Backup validation failed: {exc}", file=sys.stderr)
        return 72
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
