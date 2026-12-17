#!/usr/bin/env bash
set -euo pipefail

mkdir -p \
  "${HOME}/.claude" \
  "${HOME}/.codex" \
  "${HOME}/.kafdino"

chmod 0700 "${HOME}/.claude" "${HOME}/.codex" "${HOME}/.kafdino"

kafdino-refresh-ca

# Always keep the loopback proxy alive. With no configured node (or with node
# tunnelling disabled), Xray deliberately routes through its direct outbound so
# programs using the proxy environment do not lose first-run connectivity.
kafdino-network start
if ! kafdino-network refresh-if-due >/dev/null; then
  printf 'Kafdino：订阅自动更新失败；将继续使用已有节点。请稍后在宿主机打开 Panel.vbs 的网络配置，或运行 maintenance\Network.cmd。\n' >&2
fi

cat >"${HOME}/.kafdino/tls-env.sh" <<'EOF'
if [[ -s "${HOME}/.kafdino/combined-ca.pem" ]]; then
  export SSL_CERT_FILE="${HOME}/.kafdino/combined-ca.pem"
  export CURL_CA_BUNDLE="${HOME}/.kafdino/combined-ca.pem"
  export GIT_SSL_CAINFO="${HOME}/.kafdino/combined-ca.pem"
  export REQUESTS_CA_BUNDLE="${HOME}/.kafdino/combined-ca.pem"
fi
EOF
chmod 0600 "${HOME}/.kafdino/tls-env.sh"

if ! grep -Fq '# Kafdino TLS environment' "${HOME}/.bashrc" 2>/dev/null; then
  cat >>"${HOME}/.bashrc" <<'EOF'

# Kafdino TLS environment
source "${HOME}/.kafdino/tls-env.sh"
EOF
fi

install_baseline() {
  local source="$1"
  local destination="$2"
  local temporary

  temporary="$(mktemp "${destination}.kafdino.XXXXXX")"
  if ! cp "$source" "$temporary"; then
    rm -f "$temporary"
    return 1
  fi
  chmod 0600 "$temporary"
  mv -f "$temporary" "$destination"
}

# 与 v1 一致：配置策略来自只读 master，并在每次启动时恢复。
# 登录凭据位于其他文件，不会因覆盖 settings.json/config.toml 而丢失。
install_baseline \
  /opt/kafdino-config/claude-settings.template.json \
  "${HOME}/.claude/settings.json"
install_baseline \
  /opt/kafdino-config/codex-config.template.toml \
  "${HOME}/.codex/config.toml"

# Codex's top-level notify hook currently covers completed turns, but the VS
# Code app-server does not forward request_user_input to that hook. Keep a
# single low-cost watcher alive so a new choice prompt still reaches the same
# host notification bridge.
if command -v kafdino-watch-codex-input >/dev/null 2>&1; then
  kafdino-watch-codex-input --ensure
fi

if [[ ! -e "${HOME}/KAFDINO-README.txt" ]]; then
  cat >"${HOME}/KAFDINO-README.txt" <<'EOF'
这是 Kafdino Sandbox v2 的容器内部。

首次登录：
  claude
  codex login
  gh auth login

网络节点管理：
  kafdino-network menu

容器内的工作区、登录状态和配置会持久保存，但容器代理也能读取它们。
宿主机的 Git、SSH、Docker、Claude 和 Codex 凭据不会自动转入这里。
诊断或修复请在 Windows 上打开 Panel.vbs 的“检查与维护”；面板无法启动时可运行 maintenance\Doctor.cmd 或 maintenance\Repair.cmd。
EOF
fi
