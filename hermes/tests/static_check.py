#!/usr/bin/env python3
from __future__ import annotations

import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
failures: list[str] = []


def expect(condition: bool, message: str) -> None:
    if not condition:
        failures.append(message)


compose = (ROOT / "compose.yaml").read_text(encoding="utf-8")
guard = (ROOT / "netguard/entrypoint.sh").read_text(encoding="utf-8")
runtime = (ROOT / "runtime/run-stack.sh").read_text(encoding="utf-8")
supervisor = (ROOT / "runtime/supervisor.py").read_text(encoding="utf-8")
versions = (ROOT / "versions.env").read_text(encoding="utf-8")
cli = (ROOT / "scripts/hermes-v2.ps1").read_text(encoding="utf-8")
launcher = (ROOT / "scripts/launcher.ps1").read_text(encoding="utf-8-sig")

expect("\n  mihomo:" not in compose, "mihomo service must not exist")
expect("9090:9090" not in compose, "mihomo controller port must not exist")
expect("tinyproxy" not in compose.lower(), "tinyproxy must not exist")
expect("HTTP_PROXY:" not in compose, "HTTP_PROXY must not be configured")
expect("HTTPS_PROXY:" not in compose, "HTTPS_PROXY must not be configured")
expect("ALL_PROXY:" not in compose, "ALL_PROXY must not be configured")

expect('user: "10000:10000"' in compose, "Hermes non-root user is missing")
expect("network_mode: \"service:egress-guard\"" in compose, "Hermes must share the guard namespace")
expect('read_only: true' in compose, "read-only root filesystem declarations are missing")
expect('cap_drop:\n      - ALL' in compose, "capability drop is missing")
expect('"127.0.0.1:${DASHBOARD_PORT:-9119}:9119"' in compose, "Dashboard must bind loopback")
expect("network_mode: \"host\"" not in compose, "host networking must not be used")
expect("docker.sock" not in compose and "docker_engine" not in compose, "Docker control must not be mounted")

expect("192.168.0.0/16" in guard, "LAN block is missing")
expect("169.254.0.0/16" in guard, "link-local block is missing")
expect('--uid-owner "$HERMES_UID" -p tcp -j ACCEPT' in guard, "public TCP allowance is missing")
expect('--uid-owner "$HERMES_UID" -p udp -j ACCEPT' in guard, "public UDP allowance is missing")
expect("setpriv" in guard and "--bounding-set=-all" in guard, "guard capability drop is missing")

expect('if [ "$(id -u)" -eq 0 ]' in runtime, "Hermes root assertion is missing")
expect("/input is writable" in runtime, "read-only input assertion is missing")
expect("HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH" in supervisor, "Dashboard auth requirement is missing")
expect('"--host",\n                "0.0.0.0"' in supervisor, "Dashboard container bind is missing")

expect(":latest" not in versions, "version baseline must not use latest tags")
expect("v2026.7.20" in versions, "Hermes stable release baseline is unexpected")
expect("'login-plus'" in cli and "'openai-codex'" in cli, "Plus login command is missing")
expect("api-import" in cli and "AllowedSecretKeys" in cli, "allowlisted API import is missing")
expect("pre-update-" in cli and "pre-restore-" in cli, "lifecycle backups are missing")
expect("validate_backup.py" in cli and "ARCHIVE_SHA256" in cli, "restore pre-validation is missing")
expect("HERMES_V2_DATA_ROOT" in cli and "LOCALAPPDATA" in cli, "location-independent state root is missing")
expect("Ensure-DashboardPortAvailable" in cli, "automatic Dashboard port conflict handling is missing")
expect("9120..9199" in cli, "Dashboard fallback port range is missing")
expect("'--follow'" not in cli, "GUI log command must terminate instead of following forever")
expect("[switch]$GuiTask" in cli and "if ($GuiTask)" in cli, "GUI task exit codes must be explicit")
expect("ifconfig.me/ip" in cli and "icanhazip.com" in cli and "api.ipify.org" in cli, "public egress diagnostics need independent fallbacks")
expect((ROOT / "Hermes-V2.vbs").is_file(), "windowless GUI entrypoint is missing")
expect((ROOT / "Start-Hermes-V2.vbs").is_file(), "windowless start entrypoint is missing")
expect((ROOT / "Stop-Hermes-V2.vbs").is_file(), "windowless stop entrypoint is missing")
expect("Hermes-V2.vbs" in cli, "desktop shortcut must target the windowless launcher")
expect("-WindowStyle Hidden" in launcher, "routine GUI operations must run without console windows")
expect("Refresh-DashboardLocation" in launcher, "GUI must refresh an automatically changed Dashboard port")
expect("'-GuiTask'" in launcher and "CurrentTask.Refresh()" in launcher, "GUI process result handling is incomplete")
expect(
    "explicitGuiSuccess" in launcher
    and "GUI-SUCCESS" in launcher
    and "legacySemanticSuccess" in launcher,
    "GUI must not report failure after a verified successful command",
)
expect("HermesRoundedButton" in launcher and "HermesRoundedPanel" in launcher, "refined GUI controls are missing")

for required in (
    "README.md",
    "docs/ARCHITECTURE.md",
    "docs/SECURITY.md",
    "docs/V2RAY-TUN.md",
    "docs/AUTH.md",
    "docs/OPERATIONS.md",
    "docs/UPDATE.md",
    "docs/TESTING.md",
    "docs/decisions/0001-transparent-tun.md",
    "docs/decisions/0002-hermes-codex-auth.md",
):
    expect((ROOT / required).is_file(), f"missing maintenance document: {required}")

if failures:
    print("STATIC CHECK FAILED")
    for failure in failures:
        print(f" - {failure}")
    sys.exit(1)

print("STATIC CHECK PASSED")
