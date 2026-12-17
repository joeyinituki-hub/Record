#!/usr/bin/env bash
set -euo pipefail

failures=0

pass() { printf '[PASS] %s\n' "$1"; }
fail() { printf '[FAIL] %s\n' "$1" >&2; failures=$((failures + 1)); }

if touch /workspace/.kafdino-write-test 2>/dev/null; then
  rm -f /workspace/.kafdino-write-test
  pass "workspace 可写"
else
  fail "workspace 不可写"
fi

if touch "${HOME}/.kafdino-write-test" 2>/dev/null; then
  rm -f "${HOME}/.kafdino-write-test"
  pass "工具状态目录可写"
else
  fail "工具状态目录不可写"
fi

if touch /kafdino-root-write-test 2>/dev/null; then
  rm -f /kafdino-root-write-test
  fail "容器根文件系统意外可写"
else
  pass "容器根文件系统只读"
fi

if [[ -S /var/run/docker.sock || -S /run/docker.sock ]]; then
  fail "发现宿主 Docker socket"
else
  pass "未挂载宿主 Docker socket"
fi

ssh_socket="${SSH_AUTH_SOCK:-}"
if [[ -z "$ssh_socket" || ! -S "$ssh_socket" ]]; then
  ssh_socket="$(find /tmp -maxdepth 2 -type s -iname '*ssh*' -print -quit 2>/dev/null || true)"
fi
if [[ -n "$ssh_socket" ]] && SSH_AGENT_SOCKET="$ssh_socket" node <<'NODE'
const net = require("node:net");
const socket = net.createConnection({ path: process.env.SSH_AGENT_SOCKET });
let settled = false;
function finish(code) {
  if (settled) return;
  settled = true;
  socket.destroy();
  process.exit(code);
}
socket.setTimeout(1000, () => finish(1));
socket.on("error", () => finish(1));
socket.on("connect", () => {
  // SSH2_AGENTC_REQUEST_IDENTITIES: uint32 length 1, byte type 11.
  socket.write(Buffer.from([0, 0, 0, 1, 11]));
});
socket.on("data", data => {
  // SSH2_AGENT_IDENTITIES_ANSWER contains a uint32 key count after type 12.
  // VS Code may create a proxy socket for the deliberately nonexistent host
  // endpoint.  That socket is harmless when it exposes zero identities; any
  // positive count proves that usable host credentials crossed the boundary.
  const hasKeys =
    data.length >= 9 &&
    data[4] === 12 &&
    data.readUInt32BE(5) > 0;
  finish(hasKeys ? 0 : 1);
});
NODE
then
  fail "发现可用的宿主 SSH agent 身份"
elif [[ -n "$ssh_socket" ]]; then
  pass "VS Code SSH 端点没有可用的宿主身份"
else
  pass "未发现宿主 SSH agent socket"
fi

git_helpers="$(git config --global --get-all credential.helper 2>/dev/null || true)"
if grep -Eqi 'vscode|remote-containers|credential-helper-selector' <<<"$git_helpers"; then
  fail "发现疑似宿主注入的 Git credential helper"
else
  pass "未发现宿主注入的 Git credential helper"
fi

for command_name in claude codex git node npm python3 gcc curl openssl jq rg playwright xray kafdino-network; do
  if command -v "$command_name" >/dev/null 2>&1; then
    pass "已安装 ${command_name}"
  else
    fail "缺少 ${command_name}"
  fi
done

profile_name=""
if [[ -r /opt/kafdino/image-build.env ]]; then
  profile_name="$(sed -n 's/^KAFDINO_PROFILE=//p' /opt/kafdino/image-build.env | head -n 1)"
fi
if [[ "$profile_name" == "extended" ]]; then
  if command -v soffice >/dev/null 2>&1 && soffice --headless --version >/dev/null 2>&1; then
    pass "已安装 LibreOffice（soffice 无界面模式）"
  else
    fail "缺少可运行的 LibreOffice（soffice）"
  fi
fi

if [[ "${NODE_TLS_REJECT_UNAUTHORIZED:-}" == "0" ]]; then
  fail "全局 NODE_TLS_REJECT_UNAUTHORIZED=0"
else
  pass "未全局关闭 TLS 校验"
fi

exit "$failures"
