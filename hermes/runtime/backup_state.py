#!/usr/bin/env python3
"""Create a consistent, bounded backup without API keys or OAuth tokens."""

from __future__ import annotations

import os
import re
import stat
import sys
import tarfile
from pathlib import Path

SOURCE = Path("/source")
BACKUP_ROOT = Path("/backup")
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$")
MAX_ENTRIES = int(os.environ.get("BACKUP_MAX_ENTRIES", "200000"))
MAX_TOTAL = int(os.environ.get("BACKUP_MAX_TOTAL_BYTES", str(20 * 1024 * 1024 * 1024)))

# Restoring these is intentionally replaced by a fresh login/secret import.
EXCLUDED = {
    "home/.env",
    "home/auth.json",
    "home/.hermes/auth.json",
    "home/.codex/auth.json",
}
EXCLUDED_PREFIXES = (
    "home/.codex/",
)


def is_excluded(relative: str) -> bool:
    return relative in EXCLUDED or any(
        relative.startswith(prefix) for prefix in EXCLUDED_PREFIXES
    )


def iter_entries() -> list[tuple[Path, str]]:
    entries: list[tuple[Path, str]] = []
    total = 0
    for root_name in ("home", "workspace"):
        root = SOURCE / root_name
        if not root.is_dir():
            raise ValueError(f"missing backup source: {root}")
        for directory, dirnames, filenames in os.walk(root, followlinks=False):
            base = Path(directory)
            relative_base = base.relative_to(SOURCE)
            dirnames[:] = sorted(dirnames, key=str.casefold)
            filenames.sort(key=str.casefold)
            for name in [*dirnames, *filenames]:
                path = base / name
                relative = (relative_base / name).as_posix()
                if is_excluded(relative):
                    if path.is_dir():
                        dirnames.remove(name)
                    continue
                metadata = path.lstat()
                if stat.S_ISLNK(metadata.st_mode):
                    raise ValueError(f"symbolic links are not backed up: {relative}")
                if not (stat.S_ISDIR(metadata.st_mode) or stat.S_ISREG(metadata.st_mode)):
                    raise ValueError(f"special file is not backed up: {relative}")
                if stat.S_ISREG(metadata.st_mode):
                    total += metadata.st_size
                    if total > MAX_TOTAL:
                        raise ValueError("backup exceeds total size limit")
                entries.append((path, relative))
                if len(entries) > MAX_ENTRIES:
                    raise ValueError("backup exceeds entry limit")
    return entries


def main() -> int:
    if os.geteuid() == 0:
        print("Refusing to back up as root", file=sys.stderr)
        return 70
    name = os.environ.get("BACKUP_NAME", "")
    if not NAME_RE.fullmatch(name):
        print("BACKUP_NAME is missing or invalid", file=sys.stderr)
        return 71
    destination = BACKUP_ROOT / f"{name}.tar.gz"
    temporary = destination.with_suffix(".partial")
    if destination.exists() or temporary.exists():
        print(f"Backup already exists: {destination}", file=sys.stderr)
        return 72
    try:
        entries = iter_entries()
        with tarfile.open(temporary, "x:gz", format=tarfile.PAX_FORMAT) as archive:
            for path, relative in entries:
                archive.add(path, arcname=relative, recursive=False)
        os.chmod(temporary, 0o600)
        os.replace(temporary, destination)
    except Exception as exc:
        try:
            temporary.unlink()
        except FileNotFoundError:
            pass
        print(f"Backup failed: {exc}", file=sys.stderr)
        return 73
    print(f"Created {destination.name}; credentials were excluded.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
