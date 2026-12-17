"""Inspect tracked archive inputs without executing project entry points."""
import ast
import json
import re
import subprocess
import tomllib
from pathlib import Path

root = Path(__file__).resolve().parents[1]
entries = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().split("\0")
files = {name for name in entries if name}
required = {
    "kafdino-v1/.devcontainer/devcontainer.json",
    "kafdino-v1/notify-bridge/listener.ps1",
    "kafdino-v1/sandbox-settings.example.json",
    "kafdino-v1/codex-config.example.toml",
    "kafdino-v2/.devcontainer/devcontainer.template.json",
    "kafdino-v2/host/VsCodeWindowIcon.cs",
    "kafdino-v2/config/npm-tools/package-lock.json",
    "kafdino-v2/maintenance/Prepare-Archive.ps1",
    "hermes/compose.yaml",
    "hermes/legacy/compose.yaml",
    "hermes/secrets/hermes.env.example",
    "hermes/legacy/secrets/hermes.env.example",
    "hermes/legacy/proxy/mihomo.yaml.example",
}
errors = [f"Missing {name}" for name in sorted(required - files)]
for name in sorted(files):
    path = root / name
    if (set(path.parts[len(root.parts):]) & {".local", ".runtime", "node_modules", "exports", "exchange", "__pycache__"}
            or path.name in {".env", "token.txt", "auth.json", "sandbox-settings.json", "codex-config.toml", "mihomo.yaml"}
            or path.suffix.lower() in {".log", ".vsix", ".exe", ".pem", ".key", ".zip", ".bak", ".pyc"}
            or ("/secrets/" in name and not name.endswith("/hermes.env.example"))
            or name == "kafdino-v2/.devcontainer/devcontainer.json"):
        errors.append(f"Unexpected local artifact in {name}")
    if path.suffix == ".ico":
        continue
    text = path.read_text(encoding="utf-8-sig")
    if path.suffix == ".json":
        json.loads(text)
    if path.suffix == ".toml":
        tomllib.loads(text)
    if path.suffix == ".py":
        ast.parse(text, filename=name)
    if re.search(r"sk-[\w-]{20,}|gh[pousr]_[\w]{20,}|github_pat_\w{25,}|BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY|X-Notify-Token:\s*[A-Za-z0-9+/]{32,}", text):
        errors.append(f"Possible credential in {name}")
    if name.endswith(".example") and re.search(r"(?mi)^[A-Z_]*(?:KEY|TOKEN|PASSWORD_HASH|AUTH_SECRET)[ \t]*=[ \t]*\S", text):
        errors.append(f"Nonempty credential field in {name}")
    if path.suffix == ".md":
        for link in re.findall(r"\]\(([^ )#]+)(?:#[^ )]*)?\)", text):
            if "://" not in link and not (path.parent / link).exists():
                errors.append(f"Unresolved link in {name}: {link}")
if errors:
    raise SystemExit("\n".join(errors))
print(f"Archive checks passed for {len(files)} tracked files.")
