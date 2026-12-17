#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import io
import os
import tarfile
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_env_parser() -> None:
    supervisor = load_module("v2_supervisor", ROOT / "runtime/supervisor.py")
    with tempfile.TemporaryDirectory() as temporary:
        path = Path(temporary) / "env"
        path.write_text(
            "# comment\n"
            "PLAIN=value\n"
            "HASH=scrypt$16384$8$1$abc$def\n"
            "QUOTED='hello world'\n",
            encoding="utf-8",
        )
        parsed = supervisor.load_env_file(path)
        assert parsed["PLAIN"] == "value"
        assert parsed["HASH"].startswith("scrypt$")
        assert parsed["QUOTED"] == "hello world"


def test_exporter() -> None:
    exporter = load_module("v2_exporter", ROOT / "runtime/export_outbox.py")
    with tempfile.TemporaryDirectory() as temporary:
        base = Path(temporary)
        source = base / "source"
        destination = base / "destination"
        source.mkdir()
        (source / "nested").mkdir()
        (source / "hello.txt").write_text("hello", encoding="utf-8")
        (source / "nested/data.bin").write_bytes(b"abc")
        count, total, manifest = exporter.copy_tree(source, destination)
        assert count == 2
        assert total == 8
        assert (destination / "hello.txt").read_text(encoding="utf-8") == "hello"
        assert len(manifest) == 2

        link_source = base / "link-source"
        link_destination = base / "link-destination"
        link_source.mkdir()
        try:
            os.symlink(source / "hello.txt", link_source / "bad-link")
        except (OSError, NotImplementedError):
            return
        try:
            exporter.copy_tree(link_source, link_destination)
        except ValueError as exc:
            assert "symbolic links" in str(exc)
        else:
            raise AssertionError("symbolic link was not rejected")


def test_backup_exclusions() -> None:
    backup = load_module("v2_backup", ROOT / "runtime/backup_state.py")
    with tempfile.TemporaryDirectory() as temporary:
        base = Path(temporary)
        source = base / "source"
        (source / "home/.hermes").mkdir(parents=True)
        (source / "home/.codex").mkdir(parents=True)
        (source / "workspace").mkdir()
        (source / "home/config.yaml").write_text("safe", encoding="utf-8")
        (source / "home/auth.json").write_text("secret", encoding="utf-8")
        (source / "home/.hermes/auth.json").write_text("secret", encoding="utf-8")
        (source / "home/.codex/auth.json").write_text("secret", encoding="utf-8")
        (source / "workspace/project.txt").write_text("data", encoding="utf-8")

        old_source = backup.SOURCE
        try:
            backup.SOURCE = source
            relative = {name for _, name in backup.iter_entries()}
        finally:
            backup.SOURCE = old_source

        assert "home/config.yaml" in relative
        assert "workspace/project.txt" in relative
        assert "home/auth.json" not in relative
        assert "home/.hermes/auth.json" not in relative
        assert "home/.codex/auth.json" not in relative


def test_restore_validation() -> None:
    validator = load_module("v2_backup_validator", ROOT / "runtime/validate_backup.py")
    with tempfile.TemporaryDirectory() as temporary:
        base = Path(temporary)

        def make_archive(name: str, members: list[tuple[str, bytes, bytes | None]]) -> Path:
            path = base / name
            with tarfile.open(path, "w:gz") as archive:
                for member_name, kind, payload in members:
                    info = tarfile.TarInfo(member_name)
                    info.type = kind
                    if payload is not None:
                        info.size = len(payload)
                        archive.addfile(info, io.BytesIO(payload))
                    else:
                        archive.addfile(info)
            return path

        valid = make_archive(
            "valid.tar.gz",
            [
                ("home/config.yaml", tarfile.REGTYPE, b"safe"),
                ("workspace/project.txt", tarfile.REGTYPE, b"data"),
            ],
        )
        assert len(validator.validate_archive(valid)) == 64

        for name, members in (
            ("traversal.tar.gz", [("../escape", tarfile.REGTYPE, b"bad")]),
            ("secret.tar.gz", [("home/.env", tarfile.REGTYPE, b"secret")]),
            ("link.tar.gz", [("workspace/link", tarfile.SYMTYPE, None)]),
            (
                "duplicate.tar.gz",
                [
                    ("workspace/file", tarfile.REGTYPE, b"one"),
                    ("workspace/file", tarfile.REGTYPE, b"two"),
                ],
            ),
        ):
            try:
                validator.validate_archive(make_archive(name, members))
            except ValueError:
                pass
            else:
                raise AssertionError(f"unsafe archive was accepted: {name}")


if __name__ == "__main__":
    test_env_parser()
    test_exporter()
    test_backup_exclusions()
    test_restore_validation()
    print("RUNTIME TESTS PASSED")
