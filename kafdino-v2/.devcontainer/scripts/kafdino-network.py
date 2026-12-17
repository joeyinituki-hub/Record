#!/usr/bin/env python3
"""Kafdino's local Xray controller.

The human CLI and the future control panel share this command.  Secrets are
accepted on stdin and never returned by the JSON API.
"""

from __future__ import annotations

import argparse
import base64
import contextlib
import datetime as dt
import getpass
import hashlib
import http.client
import json
import os
from pathlib import Path
import signal
import socket
import ssl
import subprocess
import sys
import time
from typing import Any, Iterable
from urllib.parse import parse_qs, unquote, urlsplit
from urllib.error import HTTPError
from urllib.request import ProxyHandler, Request, build_opener, urlopen

try:
    import fcntl
except ImportError:  # Windows-only developer self-tests; the runtime is Debian.
    fcntl = None  # type: ignore[assignment]


SCHEMA_VERSION = 1
HTTP_PORT = 10809
SOCKS_PORT = 10808
METRICS_PORT = 11111
SUPPORTED_SCHEMES = {"vless", "vmess", "trojan", "ss"}
PROBE_URL = "https://www.google.com/generate_204"
SUBSCRIPTION_CLIENTS = {"default": "Kafdino-Network/1", "v2rayn": "v2rayN"}


class NetworkError(Exception):
    """A recoverable error suitable for CLI/UI display."""

    def __init__(self, message: str, code: str = "network_error") -> None:
        super().__init__(message)
        self.code = code


def utc_now() -> str:
    return dt.datetime.now(dt.timezone.utc).replace(microsecond=0).isoformat()


def network_root() -> Path:
    configured = os.environ.get("KAFDINO_NETWORK_HOME")
    return Path(configured).expanduser() if configured else Path.home() / ".kafdino" / "network"


def paths() -> dict[str, Path]:
    root = network_root()
    return {
        "root": root,
        "state": root / "state.json",
        "config": root / "xray.json",
        "pid": root / "xray.pid",
        "log": root / "xray.log",
        "lock": root / ".lock",
    }


def ensure_root() -> None:
    root = paths()["root"]
    root.mkdir(parents=True, exist_ok=True)
    os.chmod(root, 0o700)


@contextlib.contextmanager
def state_lock() -> Iterable[None]:
    ensure_root()
    with paths()["lock"].open("a+", encoding="utf-8") as handle:
        os.chmod(handle.name, 0o600)
        if fcntl is not None:
            fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        yield


def default_state() -> dict[str, Any]:
    return {
        "schemaVersion": SCHEMA_VERSION,
        "enabled": True,
        "mode": "auto",
        "activeNodeId": None,
        "subscriptions": [],
        "nodes": [],
        "updatedAt": utc_now(),
    }


def load_state() -> dict[str, Any]:
    ensure_root()
    target = paths()["state"]
    if not target.exists():
        state = default_state()
        atomic_json(target, state)
        return state
    try:
        state = json.loads(target.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise NetworkError(f"网络状态文件损坏：{exc}", "invalid_state") from exc
    if state.get("schemaVersion") != SCHEMA_VERSION:
        raise NetworkError("网络状态版本不受支持", "unsupported_state")
    state.setdefault("enabled", True)
    state.setdefault("mode", "auto")
    state.setdefault("activeNodeId", None)
    state.setdefault("subscriptions", [])
    state.setdefault("nodes", [])
    return state


def atomic_text(target: Path, content: str, mode: int = 0o600) -> None:
    ensure_root()
    temporary = target.with_name(f".{target.name}.{os.getpid()}.tmp")
    try:
        with temporary.open("w", encoding="utf-8", newline="\n") as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, target)
    finally:
        temporary.unlink(missing_ok=True)


def atomic_json(target: Path, value: Any) -> None:
    atomic_text(target, json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def save_state(state: dict[str, Any]) -> None:
    state["updatedAt"] = utc_now()
    atomic_json(paths()["state"], state)


def stable_id(prefix: str, value: str) -> str:
    return f"{prefix}-{hashlib.sha256(value.encode('utf-8')).hexdigest()[:12]}"


def loose_b64decode(value: str) -> bytes:
    compact = "".join(value.strip().split())
    compact += "=" * ((4 - len(compact) % 4) % 4)
    try:
        return base64.urlsafe_b64decode(compact.encode("ascii"))
    except (ValueError, UnicodeEncodeError) as exc:
        raise NetworkError("Base64 内容无效", "invalid_base64") from exc


def first(query: dict[str, list[str]], *names: str, default: str = "") -> str:
    for name in names:
        values = query.get(name)
        if values and values[0] != "":
            return values[0]
    return default


def as_bool(value: str) -> bool:
    return value.strip().lower() in {"1", "true", "yes", "on"}


def as_int(value: str, field: str) -> int:
    try:
        number = int(value)
    except (TypeError, ValueError) as exc:
        raise NetworkError(f"{field} 不是有效数字", "invalid_node") from exc
    if not 1 <= number <= 65535:
        raise NetworkError(f"{field} 超出端口范围", "invalid_node")
    return number


def split_alpn(value: str) -> list[str]:
    return [item.strip() for item in value.replace("|", ",").split(",") if item.strip()]


def stream_settings(query: dict[str, list[str]], address: str) -> dict[str, Any]:
    source_network = first(query, "type", "net", default="tcp").lower()
    network_aliases = {
        "tcp": "raw",
        "raw": "raw",
        "ws": "ws",
        "websocket": "ws",
        "grpc": "grpc",
        "xhttp": "xhttp",
        "splithttp": "xhttp",
        "httpupgrade": "httpupgrade",
        "kcp": "kcp",
        "mkcp": "kcp",
    }
    if source_network not in network_aliases:
        raise NetworkError(f"暂不支持传输类型：{source_network}", "unsupported_transport")
    network = network_aliases[source_network]
    settings: dict[str, Any] = {"network": network, "security": "none"}

    path_value = unquote(first(query, "path", default="/")) or "/"
    host_value = first(query, "host")
    header_type = first(query, "headerType", "header", default="none")
    if network == "raw":
        settings["rawSettings"] = {"header": {"type": header_type if header_type == "http" else "none"}}
    elif network == "ws":
        ws: dict[str, Any] = {"path": path_value}
        if host_value:
            ws["host"] = host_value
        heartbeat = first(query, "heartbeatPeriod")
        if heartbeat.isdigit():
            ws["heartbeatPeriod"] = int(heartbeat)
        settings["wsSettings"] = ws
    elif network == "grpc":
        grpc: dict[str, Any] = {
            "serviceName": unquote(first(query, "serviceName", default=path_value.lstrip("/")))
        }
        if first(query, "mode").lower() == "multi" or as_bool(first(query, "multiMode")):
            grpc["multiMode"] = True
        settings["grpcSettings"] = grpc
    elif network == "xhttp":
        xhttp: dict[str, Any] = {"path": path_value}
        if host_value:
            xhttp["host"] = host_value
        mode = first(query, "mode")
        if mode:
            xhttp["mode"] = mode
        settings["xhttpSettings"] = xhttp
    elif network == "httpupgrade":
        upgrade: dict[str, Any] = {"path": path_value}
        if host_value:
            upgrade["host"] = host_value
        settings["httpupgradeSettings"] = upgrade
    elif network == "kcp":
        kcp: dict[str, Any] = {"header": {"type": header_type or "none"}}
        seed = first(query, "seed")
        if seed:
            kcp["seed"] = seed
        settings["kcpSettings"] = kcp

    security = first(query, "security", "tls", default="none").lower()
    if security in {"", "none", "false", "0"}:
        return settings
    if security == "tls":
        tls: dict[str, Any] = {
            "serverName": first(query, "sni", "serverName", default=address),
            "allowInsecure": False,
            "fingerprint": first(query, "fp", "fingerprint", default="chrome"),
        }
        alpn = split_alpn(first(query, "alpn"))
        if alpn:
            tls["alpn"] = alpn
        pinned = first(query, "pinnedPeerCertSha256", "pinSHA256", "pin")
        if pinned:
            tls["pinnedPeerCertSha256"] = pinned.replace(":", "")
        settings["security"] = "tls"
        settings["tlsSettings"] = tls
        return settings
    if security == "reality":
        public_key = first(query, "pbk", "publicKey", "password")
        if not public_key:
            raise NetworkError("REALITY 节点缺少公钥", "invalid_node")
        reality: dict[str, Any] = {
            "serverName": first(query, "sni", "serverName", default=address),
            "fingerprint": first(query, "fp", "fingerprint", default="chrome"),
            "publicKey": public_key,
            "shortId": first(query, "sid", "shortId"),
            "spiderX": unquote(first(query, "spx", "spiderX", default="/")),
        }
        settings["security"] = "reality"
        settings["realitySettings"] = reality
        return settings
    raise NetworkError(f"暂不支持传输安全类型：{security}", "unsupported_security")


def node_name(parsed_fragment: str, fallback: str) -> str:
    value = unquote(parsed_fragment).strip()
    return value[:120] if value else fallback


def parse_standard_uri(uri: str, scheme: str) -> tuple[str, dict[str, Any]]:
    parsed = urlsplit(uri)
    if not parsed.hostname or not parsed.port:
        raise NetworkError("节点缺少服务器地址或端口", "invalid_node")
    secret = unquote(parsed.username or "")
    if not secret:
        raise NetworkError("节点缺少认证信息", "invalid_node")
    query = parse_qs(parsed.query, keep_blank_values=True)
    tag = stable_id("proxy", uri)
    stream = stream_settings(query, parsed.hostname)
    if scheme == "vless":
        user: dict[str, Any] = {
            "id": secret,
            "encryption": first(query, "encryption", default="none"),
        }
        flow = first(query, "flow")
        if flow:
            user["flow"] = flow
        outbound = {
            "tag": tag,
            "protocol": "vless",
            "settings": {"vnext": [{"address": parsed.hostname, "port": parsed.port, "users": [user]}]},
            "streamSettings": stream,
        }
    else:
        outbound = {
            "tag": tag,
            "protocol": "trojan",
            "settings": {
                "servers": [{"address": parsed.hostname, "port": parsed.port, "password": secret}]
            },
            "streamSettings": stream,
        }
    return node_name(parsed.fragment, f"{scheme.upper()} 节点"), outbound


def parse_vmess(uri: str) -> tuple[str, dict[str, Any]]:
    payload = uri.split("://", 1)[1].split("#", 1)[0]
    try:
        data = json.loads(loose_b64decode(payload).decode("utf-8-sig"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise NetworkError("VMess 分享链接内容无效", "invalid_node") from exc
    address = str(data.get("add", "")).strip()
    user_id = str(data.get("id", "")).strip()
    if not address or not user_id:
        raise NetworkError("VMess 节点缺少服务器或 UUID", "invalid_node")
    port = as_int(str(data.get("port", "")), "VMess 端口")
    query: dict[str, list[str]] = {}
    mapping = {
        "net": "type",
        "type": "headerType",
        "host": "host",
        "path": "path",
        "tls": "security",
        "sni": "sni",
        "fp": "fp",
        "alpn": "alpn",
    }
    for source, target in mapping.items():
        value = data.get(source)
        if value not in (None, ""):
            query[target] = [str(value)]
    stream = stream_settings(query, address)
    security = str(data.get("scy") or data.get("security") or "auto")
    alter_id = int(data.get("aid") or 0)
    tag = stable_id("proxy", uri)
    outbound = {
        "tag": tag,
        "protocol": "vmess",
        "settings": {
            "vnext": [{
                "address": address,
                "port": port,
                "users": [{"id": user_id, "alterId": alter_id, "security": security}],
            }]
        },
        "streamSettings": stream,
    }
    return str(data.get("ps") or "VMess 节点")[:120], outbound


def parse_ss(uri: str) -> tuple[str, dict[str, Any]]:
    parsed = urlsplit(uri)
    name = node_name(parsed.fragment, "Shadowsocks 节点")
    body = uri.split("://", 1)[1].split("#", 1)[0]
    if "@" not in body:
        decoded = loose_b64decode(body).decode("utf-8")
        body = decoded
    userinfo, endpoint = body.rsplit("@", 1)
    if ":" not in userinfo:
        userinfo = loose_b64decode(unquote(userinfo)).decode("utf-8")
    method, password = userinfo.split(":", 1)
    endpoint_parsed = urlsplit(f"ss://x@{endpoint}")
    if not endpoint_parsed.hostname or not endpoint_parsed.port:
        raise NetworkError("Shadowsocks 节点地址无效", "invalid_node")
    tag = stable_id("proxy", uri)
    outbound = {
        "tag": tag,
        "protocol": "shadowsocks",
        "settings": {
            "servers": [{
                "address": endpoint_parsed.hostname,
                "port": endpoint_parsed.port,
                "method": unquote(method),
                "password": unquote(password),
            }]
        },
    }
    return name, outbound


def parse_share_uri(uri: str) -> dict[str, Any]:
    clean = uri.strip()
    if not clean or "://" not in clean:
        raise NetworkError("不是有效的分享链接", "invalid_node")
    scheme = clean.split("://", 1)[0].lower()
    if scheme not in SUPPORTED_SCHEMES:
        raise NetworkError(f"暂不支持节点协议：{scheme}", "unsupported_protocol")
    if scheme in {"vless", "trojan"}:
        name, outbound = parse_standard_uri(clean, scheme)
    elif scheme == "vmess":
        name, outbound = parse_vmess(clean)
    else:
        name, outbound = parse_ss(clean)
    return {
        "id": outbound["tag"].removeprefix("proxy-"),
        "tag": outbound["tag"],
        "name": name,
        "scheme": scheme,
        "uri": clean,
        "outbound": outbound,
        "sourceId": None,
        "importedAt": utc_now(),
    }


def extract_links(payload: bytes) -> list[str]:
    text = payload.decode("utf-8-sig", errors="strict").strip()
    candidates = [text]
    if not any(f"{scheme}://" in text.lower() for scheme in SUPPORTED_SCHEMES):
        try:
            candidates.insert(0, loose_b64decode(text).decode("utf-8-sig"))
        except (NetworkError, UnicodeDecodeError):
            pass
    for candidate in candidates:
        links = []
        for line in candidate.replace("\r", "\n").split("\n"):
            clean = line.strip()
            if clean and clean.split("://", 1)[0].lower() in SUPPORTED_SCHEMES:
                links.append(clean)
        if links:
            return links
    raise NetworkError("订阅中没有发现受支持的 Xray 分享链接", "empty_subscription")


def public_node(node: dict[str, Any], observations: dict[str, Any]) -> dict[str, Any]:
    observed = observations.get(node["tag"], {})
    return {
        "id": node["id"],
        "name": node["name"],
        "scheme": node["scheme"],
        "sourceId": node.get("sourceId"),
        "alive": observed.get("alive"),
        "delayMs": observed.get("delay"),
        "lastSeenAt": observed.get("lastSeenAt"),
    }


def build_config(state: dict[str, Any]) -> dict[str, Any]:
    inbounds = [
        {
            "tag": "http-in",
            "listen": "127.0.0.1",
            "port": HTTP_PORT,
            "protocol": "http",
            "settings": {},
            "sniffing": {"enabled": True, "destOverride": ["http", "tls"], "routeOnly": True},
        },
        {
            "tag": "socks-in",
            "listen": "127.0.0.1",
            "port": SOCKS_PORT,
            "protocol": "socks",
            "settings": {"auth": "noauth", "udp": True, "ip": "127.0.0.1"},
            "sniffing": {"enabled": True, "destOverride": ["http", "tls", "quic"], "routeOnly": True},
        },
    ]
    nodes = state.get("nodes", []) if state.get("enabled", True) else []
    outbounds = [node["outbound"] for node in nodes]
    outbounds.extend([
        {"tag": "direct", "protocol": "freedom", "settings": {"domainStrategy": "UseIP"}},
        {"tag": "block", "protocol": "blackhole", "settings": {}},
    ])
    private_ranges = [
        "0.0.0.0/8", "10.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16",
        "172.16.0.0/12", "192.168.0.0/16", "224.0.0.0/4", "::1/128",
        "fc00::/7", "fe80::/10",
    ]
    rules: list[dict[str, Any]] = [{"ip": private_ranges, "outboundTag": "direct"}]
    routing: dict[str, Any] = {"domainStrategy": "AsIs", "rules": rules, "balancers": []}
    config: dict[str, Any] = {
        "version": {"min": "26.3.27", "max": "26.3.27"},
        "log": {"loglevel": "warning", "maskAddress": "half"},
        "inbounds": inbounds,
        "outbounds": outbounds,
        "routing": routing,
        "metrics": {"listen": f"127.0.0.1:{METRICS_PORT}"},
    }
    if not nodes:
        rules.append({"inboundTag": ["http-in", "socks-in"], "outboundTag": "direct"})
        return config

    active_id = state.get("activeNodeId")
    node_ids = {node["id"] for node in nodes}
    if active_id not in node_ids:
        active_id = nodes[0]["id"]
    active_tag = f"proxy-{active_id}"
    if state.get("mode") == "manual":
        rules.append({"inboundTag": ["http-in", "socks-in"], "outboundTag": active_tag})
    else:
        routing["balancers"] = [{
            "tag": "proxy-auto",
            "selector": ["proxy-"],
            "fallbackTag": active_tag,
            "strategy": {"type": "leastPing", "settings": {}},
        }]
        rules.append({"inboundTag": ["http-in", "socks-in"], "balancerTag": "proxy-auto"})
    config["observatory"] = {
        "subjectSelector": ["proxy-"],
        "probeUrl": PROBE_URL,
        "probeInterval": "2m",
        "enableConcurrency": True,
    }
    return config


def xray_binary() -> str:
    return os.environ.get("XRAY_BINARY", "/usr/local/bin/xray")


def validate_config(config: dict[str, Any]) -> None:
    json.dumps(config, ensure_ascii=False)
    binary = Path(xray_binary())
    if not binary.exists() or os.environ.get("KAFDINO_NETWORK_NO_PROCESS") == "1":
        return
    temporary = paths()["config"].with_name(".xray.validate.json")
    atomic_json(temporary, config)
    try:
        result = subprocess.run(
            [str(binary), "run", "-test", "-config", str(temporary)],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=15,
            check=False,
        )
        if result.returncode != 0:
            detail = (result.stdout or "配置校验失败").strip().splitlines()[-1]
            raise NetworkError(f"Xray 拒绝新配置：{detail}", "invalid_xray_config")
    finally:
        temporary.unlink(missing_ok=True)


def render_config(state: dict[str, Any]) -> dict[str, Any]:
    config = build_config(state)
    validate_config(config)
    atomic_json(paths()["config"], config)
    return config


def pid_is_xray(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        command = Path(f"/proc/{pid}/cmdline").read_bytes().replace(b"\0", b" ").decode("utf-8")
        return "xray" in command and str(paths()["config"]) in command
    except (OSError, UnicodeDecodeError):
        return False


def current_pid() -> int | None:
    try:
        pid = int(paths()["pid"].read_text(encoding="ascii").strip())
    except (OSError, ValueError):
        return None
    if pid_is_xray(pid):
        return pid
    paths()["pid"].unlink(missing_ok=True)
    return None


def stop_xray() -> bool:
    pid = current_pid()
    if pid is None:
        return False
    with contextlib.suppress(ProcessLookupError):
        os.kill(pid, signal.SIGTERM)
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline and pid_is_xray(pid):
        time.sleep(0.1)
    if pid_is_xray(pid):
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGKILL)
    paths()["pid"].unlink(missing_ok=True)
    return True


def start_xray(state: dict[str, Any], restart: bool = False) -> dict[str, Any]:
    render_config(state)
    running = current_pid()
    if running and not restart:
        return {"running": True, "pid": running, "restarted": False}
    if running:
        stop_xray()
    if os.environ.get("KAFDINO_NETWORK_NO_PROCESS") == "1":
        return {"running": False, "pid": None, "restarted": restart, "simulated": True}
    binary = Path(xray_binary())
    if not binary.exists():
        raise NetworkError("镜像中缺少 Xray Core", "xray_missing")
    log_path = paths()["log"]
    if log_path.exists() and log_path.stat().st_size > 1024 * 1024:
        rotated = log_path.with_suffix(".log.1")
        rotated.unlink(missing_ok=True)
        os.replace(log_path, rotated)
    with log_path.open("ab", buffering=0) as log_handle:
        os.chmod(log_path, 0o600)
        process = subprocess.Popen(
            [str(binary), "run", "-config", str(paths()["config"])],
            stdin=subprocess.DEVNULL,
            stdout=log_handle,
            stderr=subprocess.STDOUT,
            start_new_session=True,
            close_fds=True,
        )
    atomic_text(paths()["pid"], f"{process.pid}\n")
    time.sleep(0.35)
    if process.poll() is not None:
        paths()["pid"].unlink(missing_ok=True)
        raise NetworkError("Xray 启动失败；请运行 kafdino-network status", "xray_start_failed")
    return {"running": True, "pid": process.pid, "restarted": restart}


def observations() -> dict[str, Any]:
    try:
        connection = http.client.HTTPConnection("127.0.0.1", METRICS_PORT, timeout=1.5)
        connection.request("GET", "/debug/vars")
        response = connection.getresponse()
        body = response.read()
        if response.status != 200:
            return {}
        raw = json.loads(body.decode("utf-8"))
    except (OSError, ValueError, json.JSONDecodeError):
        return {}
    result: dict[str, Any] = {}
    for value in (raw.get("observatory") or {}).values():
        if not isinstance(value, dict):
            continue
        tag = value.get("outbound_tag")
        if not tag:
            continue
        seen = value.get("last_seen_time")
        result[tag] = {
            "alive": value.get("alive"),
            "delay": value.get("delay"),
            "lastSeenAt": dt.datetime.fromtimestamp(seen, dt.timezone.utc).isoformat() if seen else None,
        }
    return result


def status_data(state: dict[str, Any]) -> dict[str, Any]:
    observed = observations()
    public_nodes = [public_node(node, observed) for node in state.get("nodes", [])]
    alive_nodes = [node for node in public_nodes if node.get("alive") is True]
    effective = None
    if state.get("mode") == "manual":
        effective = state.get("activeNodeId")
    elif alive_nodes:
        effective = min(alive_nodes, key=lambda item: item.get("delayMs") or 10**9)["id"]
    return {
        "subscriptionDownload": download_settings(strict=False),
        "subscriptionClients": list(SUBSCRIPTION_CLIENTS),
        "enabled": bool(state.get("enabled", True)),
        "running": current_pid() is not None,
        "mode": state.get("mode", "auto"),
        "activeNodeId": state.get("activeNodeId"),
        "effectiveNodeId": effective,
        "nodeCount": len(public_nodes),
        "subscriptionCount": len(state.get("subscriptions", [])),
        "subscriptions": [
            {
                "id": item["id"],
                "name": item["name"],
                "updatedAt": item.get("updatedAt"),
                "nodeCount": item.get("nodeCount", 0),
                "hasError": bool(item.get("lastError")),
                "clientProfile": item.get("clientProfile", "default"),
            }
            for item in state.get("subscriptions", [])
        ],
        "proxy": {
            "http": f"http://127.0.0.1:{HTTP_PORT}",
            "socks": f"socks5h://127.0.0.1:{SOCKS_PORT}",
        },
        "nodes": public_nodes,
    }


def read_secret(prompt: str, multiline: bool = False) -> str:
    if not sys.stdin.isatty():
        return sys.stdin.read().strip()
    if not multiline:
        return getpass.getpass(prompt).strip()
    print(prompt)
    print("输入完成后按 Ctrl+D。")
    return sys.stdin.read().strip()


def import_links(state: dict[str, Any], content: str, source_id: str | None = None) -> dict[str, Any]:
    links = []
    for line in content.replace("\r", "\n").split("\n"):
        clean = line.strip()
        if clean:
            links.append(clean)
    accepted: list[dict[str, Any]] = []
    rejected: list[dict[str, str]] = []
    for link in links:
        try:
            node = parse_share_uri(link)
            node["sourceId"] = source_id
            accepted.append(node)
        except NetworkError as exc:
            rejected.append({"reason": str(exc), "code": exc.code})
    if not accepted:
        reason = rejected[0]["reason"] if rejected else "没有收到节点链接"
        raise NetworkError(reason, "no_supported_nodes")

    if source_id:
        remaining = [node for node in state["nodes"] if node.get("sourceId") != source_id]
    else:
        remaining = list(state["nodes"])
    merged: dict[str, dict[str, Any]] = {node["id"]: node for node in remaining}
    for node in accepted:
        merged[node["id"]] = node
    candidate = dict(state)
    candidate["nodes"] = list(merged.values())
    if candidate.get("activeNodeId") not in merged:
        candidate["activeNodeId"] = accepted[0]["id"]
    validate_config(build_config(candidate))
    state.clear()
    state.update(candidate)
    return {"accepted": len(accepted), "rejected": len(rejected), "nodeCount": len(state["nodes"])}


def download_settings(strict: bool = True) -> dict[str, Any]:
    root = Path(os.environ.get("KAFDINO_RUNTIME_STATE", "/opt/kafdino-runtime/state"))
    try:
        path = root / "subscription-download.json"
        if not path.exists():
            return {"mode": "auto", "endpoint": "", "needsConfirmation": False}
        settings = json.loads(path.read_text(encoding="utf-8-sig"))
        mode = settings["mode"]
        if settings.get("schemaVersion") != 1 or mode not in {"auto", "local", "custom"}:
            raise ValueError()
        endpoint = settings.get("endpoint", "")
        if mode != "auto":
            parsed = urlsplit(endpoint)
            if (parsed.scheme != "http" or not parsed.hostname or (parsed.port is not None and parsed.port < 1)
                    or parsed.username or parsed.password or parsed.query or parsed.fragment
                    or parsed.path not in {"", "/"}):
                raise ValueError()
            if mode == "local" and (parsed.hostname != "host.docker.internal" or not parsed.port):
                raise ValueError()
            machine_path = root / "subscription-machine.json"
            machine = json.loads(machine_path.read_text(encoding="utf-8-sig")) if machine_path.exists() else {}
            needs_confirmation = not settings.get("machineId") or settings["machineId"] != machine.get("machineId")
        else:
            needs_confirmation = False
        result = {"mode": mode, "endpoint": endpoint, "needsConfirmation": needs_confirmation}
        if strict and needs_confirmation:
            raise NetworkError("电脑已变更，请在订阅下载设置中确认并重新保存代理。已有节点保持不变。", "download_proxy_moved")
        return result
    except (ValueError, KeyError, TypeError, AttributeError, OSError):
        if strict:
            raise NetworkError("订阅下载设置无法读取，请在面板重新保存。", "download_settings_invalid") from None
        return {"mode": "invalid", "endpoint": "", "needsConfirmation": True}


def download_error(exc: Exception) -> str:
    # Do not include exception text: URLs, redirect targets and tokens can occur there.
    reason = getattr(exc, "reason", exc)
    if isinstance(reason, ssl.SSLError):
        return "TLS 加密连接失败或被关闭"
    if isinstance(reason, (TimeoutError, socket.timeout)):
        return "连接超时"
    if isinstance(reason, ConnectionRefusedError):
        return "代理或服务器拒绝连接，请确认代理正在运行并允许容器访问"
    if isinstance(reason, socket.gaierror):
        return "域名解析失败"
    return "连接失败，请检查代理与网络"


class DownloadProxyHandler(ProxyHandler):
    def proxy_open(self, req: Request, proxy: str, protocol: str) -> None:
        # An explicitly chosen HTTP proxy must not be bypassed by NO_PROXY.
        parsed = urlsplit(proxy)
        req.set_proxy(parsed.netloc, "http")
        return None


def fetch_subscription(url: str, client_profile: str = "default") -> bytes:
    if client_profile not in SUBSCRIPTION_CLIENTS:
        raise NetworkError("不支持此订阅客户端模式，请选择默认或 v2rayN 兼容模式。", "subscription_client_invalid")
    if urlsplit(url).scheme not in {"http", "https"}:
        raise NetworkError("订阅地址必须使用 HTTP 或 HTTPS", "invalid_subscription")
    errors: list[str] = []
    # Prefer the current Xray route so a working subscription update remains
    # inside the container tunnel. If every configured node is dead, fall back
    # to Docker's direct egress so the subscription can repair the node list.
    settings = download_settings()
    direct_opener = build_opener(ProxyHandler({}))
    if settings["mode"] == "auto":
        # Explicit proxy selection is independent of inherited shell variables.
        proxy = f"http://127.0.0.1:{HTTP_PORT}"
        opener = build_opener(DownloadProxyHandler({"http": proxy, "https": proxy}))
        routes = [("容器节点", opener), ("直连", direct_opener)]
    else:
        proxy = settings["endpoint"]
        opener = build_opener(DownloadProxyHandler({"http": proxy, "https": proxy}))
        routes = [("指定订阅代理", opener)]
    body: bytes | None = None
    for route, opener in routes:
        try:
            request = Request(url, headers={"User-Agent": SUBSCRIPTION_CLIENTS[client_profile]})
            with opener.open(request, timeout=15) as response:
                if response.status != 200:
                    raise NetworkError(f"订阅服务器返回 HTTP {response.status}", "subscription_http")
                body = response.read(4 * 1024 * 1024 + 1)
            break
        except HTTPError as exc:
            if exc.code == 403:
                raise NetworkError("订阅服务器返回 HTTP 403：请求被拒绝。若同一地址在其他客户端可更新，可尝试该订阅的 v2rayN 兼容模式。", "subscription_http") from None
            raise NetworkError(f"订阅服务器返回 HTTP {exc.code}", "subscription_http") from exc
        except NetworkError:
            raise
        except Exception as exc:
            errors.append(f"{route}：{download_error(exc)}")
    if body is None:
        raise NetworkError("无法更新订阅；" + "；".join(errors), "subscription_fetch")
    if len(body) > 4 * 1024 * 1024:
        raise NetworkError("订阅内容超过 4 MiB 限制", "subscription_too_large")
    return body


def test_subscription_download(state: dict[str, Any]) -> dict[str, Any]:
    settings = download_settings()
    if settings["mode"] != "auto":
        parsed = urlsplit(settings["endpoint"])
        try:
            with socket.create_connection((parsed.hostname, parsed.port or 80), timeout=5):
                pass
        except OSError as exc:
            raise NetworkError("代理端口不可达：" + download_error(exc), "download_proxy_unreachable") from None
    subscriptions = state.get("subscriptions", [])
    if not subscriptions:
        return {"message": "代理端口可达；尚无订阅，未验证 HTTPS 下载。" if settings["mode"] != "auto" else "当前为自动路径；尚无订阅，未验证下载。"}
    body = fetch_subscription(subscriptions[0]["url"], subscriptions[0].get("clientProfile", "default"))
    links = extract_links(body)
    if not links:
        raise NetworkError("订阅下载成功，但未识别到支持的节点链接。", "subscription_content_invalid")
    return {"message": f"订阅下载成功，识别到 {len(links)} 个节点链接；未修改现有节点。"}


def add_subscription(state: dict[str, Any], url: str, name: str | None, client_profile: str | None = None) -> dict[str, Any]:
    subscription_id = stable_id("subscription", url).removeprefix("subscription-")
    existing = next((item for item in state["subscriptions"] if item["id"] == subscription_id), None)
    profile = client_profile if client_profile is not None else (existing or {}).get("clientProfile", "default")
    body = fetch_subscription(url, profile)
    links = extract_links(body)
    result = import_links(state, "\n".join(links), subscription_id)
    record = {
        "clientProfile": profile,
        "id": subscription_id,
        "name": (name or (existing or {}).get("name") or f"订阅 {len(state['subscriptions']) + 1}")[:120],
        "url": url,
        "updatedAt": utc_now(),
        "nodeCount": result["accepted"],
        "lastError": None,
    }
    state["subscriptions"] = [item for item in state["subscriptions"] if item["id"] != subscription_id]
    state["subscriptions"].append(record)
    return {"subscriptionId": subscription_id, **result}


def update_subscriptions(state: dict[str, Any], selected_id: str | None = None, client_profile: str | None = None) -> dict[str, Any]:
    if client_profile is not None and selected_id is None:
        raise NetworkError("更改客户端模式时必须选择单个订阅。", "subscription_client_invalid")
    targets = [
        item for item in state["subscriptions"] if selected_id is None or item["id"] == selected_id
    ]
    if not targets:
        raise NetworkError("没有可更新的订阅", "subscription_not_found")
    results = []
    failures = []
    for item in targets:
        try:
            profile = client_profile if client_profile is not None else item.get("clientProfile", "default")
            body = fetch_subscription(item["url"], profile)
            links = extract_links(body)
            result = import_links(state, "\n".join(links), item["id"])
            item["clientProfile"] = profile
            item["updatedAt"] = utc_now()
            item["nodeCount"] = result["accepted"]
            item["lastError"] = None
            results.append({"id": item["id"], **result})
        except NetworkError as exc:
            item["lastError"] = str(exc)
            failures.append({"id": item["id"], "code": exc.code, "message": str(exc)})
    if not results:
        raise NetworkError(f"所有订阅更新失败：{failures[0]['message']}", "subscription_update_failed")
    return {"updated": results, "failed": failures}


def remove_subscription(state: dict[str, Any], subscription_id: str) -> dict[str, Any]:
    before = len(state["subscriptions"])
    state["subscriptions"] = [item for item in state["subscriptions"] if item["id"] != subscription_id]
    if len(state["subscriptions"]) == before:
        raise NetworkError("找不到该订阅", "subscription_not_found")
    state["nodes"] = [node for node in state["nodes"] if node.get("sourceId") != subscription_id]
    if state.get("activeNodeId") not in {node["id"] for node in state["nodes"]}:
        state["activeNodeId"] = state["nodes"][0]["id"] if state["nodes"] else None
    return {"removed": subscription_id, "nodeCount": len(state["nodes"])}


def restart_after_change(state: dict[str, Any]) -> dict[str, Any]:
    save_state(state)
    return start_xray(state, restart=True)


def print_human(command: str, data: dict[str, Any]) -> None:
    if command in {"status", "list"}:
        status = data
        print("\nKafdino 网络")
        print(f"  状态：{'运行中' if status['running'] else '未运行'}")
        print(f"  模式：{'自动选择' if status['mode'] == 'auto' else '手动选择'}")
        print(f"  节点：{status['nodeCount']} 个；订阅：{status['subscriptionCount']} 个")
        if status["nodes"]:
            print("\n  #  节点                         协议      状态       延迟")
            for index, node in enumerate(status["nodes"], 1):
                marker = "*" if node["id"] == status.get("effectiveNodeId") else " "
                alive = "可用" if node["alive"] is True else "不可用" if node["alive"] is False else "检测中"
                delay = f"{node['delayMs']} ms" if node.get("delayMs") is not None else "—"
                print(f" {marker}{index:<2} {node['name'][:26]:<28} {node['scheme']:<9} {alive:<10} {delay}")
        else:
            print("\n  尚未配置节点；当前代理端口会安全地直接出网。")
    elif command == "subscribe":
        print(f"已加入订阅，导入 {data['accepted']} 个节点。")
    elif command == "update":
        print(f"已更新 {len(data['updated'])} 个订阅；失败 {len(data['failed'])} 个。")
    elif command == "import":
        print(f"已导入 {data['accepted']} 个节点；跳过 {data['rejected']} 个。")
    elif command == "switch":
        print("已切换到指定节点。")
    elif command == "auto":
        print("已启用自动选择：Xray 将使用可用节点中延迟最低者。")
    elif command in {"start", "restart", "enable"}:
        print("Xray 已启动。")
    elif command == "stop":
        print("Xray 已停止。")
    elif command == "disable":
        print("节点代理已关闭；本地代理端口仍运行并直接出网。")
    else:
        print(json.dumps(data, ensure_ascii=False, indent=2))


def envelope(ok: bool, data: Any = None, error: dict[str, str] | None = None) -> dict[str, Any]:
    return {
        "schemaVersion": SCHEMA_VERSION,
        "ok": ok,
        "data": data,
        "error": error,
        "timestamp": utc_now(),
    }


def interactive_switch(state: dict[str, Any]) -> str:
    status = status_data(state)
    print_human("list", status)
    choice = input("\n输入节点编号：").strip()
    try:
        index = int(choice) - 1
        return state["nodes"][index]["id"]
    except (ValueError, IndexError):
        raise NetworkError("节点编号无效", "invalid_selection")


def interactive_subscription(state: dict[str, Any]) -> str:
    subscriptions = state.get("subscriptions", [])
    if not subscriptions:
        raise NetworkError("尚未添加订阅", "subscription_not_found")
    print("\n订阅")
    for index, item in enumerate(subscriptions, 1):
        print(f"  {index}. {item['name']}")
    choice = input("\n输入要删除的订阅编号：").strip()
    try:
        return subscriptions[int(choice) - 1]["id"]
    except (ValueError, IndexError):
        raise NetworkError("订阅编号无效", "invalid_selection")


def menu() -> None:
    while True:
        with state_lock():
            state = load_state()
            print_human("status", status_data(state))
        print("\n操作")
        print("  1. 更新订阅")
        print("  2. 手动选择节点")
        print("  3. 自动选择节点")
        print("  4. 添加订阅")
        print("  5. 导入分享链接")
        print("  6. 重启网络服务")
        print("  7. 删除订阅")
        print("  0. 退出")
        choice = input("请选择：").strip()
        if choice == "0":
            return
        arguments = {
            "1": ["update"],
            "2": ["switch"],
            "3": ["auto"],
            "4": ["subscribe"],
            "5": ["import"],
            "6": ["restart"],
            "7": ["remove-subscription"],
        }.get(choice)
        if not arguments:
            print("请输入 0–7。")
            continue
        try:
            dispatch(parse_args(arguments), nested=True)
        except NetworkError as exc:
            print(f"操作失败：{exc}")
        input("\n按回车继续……")


def self_test() -> dict[str, Any]:
    samples = [
        "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls&type=ws&host=example.com&path=%2Fx#VLESS",
        "trojan://secret@example.com:443?security=tls&type=tcp&sni=example.com#Trojan",
        "ss://YWVzLTEyOC1nY206cGFzc3dvcmQ@example.com:8388#SS",
    ]
    vmess = {
        "v": "2", "ps": "VMess", "add": "example.com", "port": "443",
        "id": "11111111-1111-1111-1111-111111111111", "aid": "0",
        "scy": "auto", "net": "ws", "type": "none", "host": "example.com",
        "path": "/x", "tls": "tls", "sni": "example.com", "fp": "chrome",
    }
    samples.append("vmess://" + base64.b64encode(json.dumps(vmess).encode()).decode())
    nodes = [parse_share_uri(sample) for sample in samples]
    state = default_state()
    state["nodes"] = nodes
    state["activeNodeId"] = nodes[0]["id"]
    auto_config = build_config(state)
    if auto_config["routing"]["balancers"][0]["strategy"]["type"] != "leastPing":
        raise NetworkError("自动选择配置未生成", "self_test_failed")
    validate_config(auto_config)
    state["mode"] = "manual"
    manual_config = build_config(state)
    if manual_config["routing"]["rules"][-1]["outboundTag"] != nodes[0]["tag"]:
        raise NetworkError("手动选择配置未生成", "self_test_failed")
    validate_config(manual_config)
    encoded = base64.b64encode("\n".join(samples).encode())
    if len(extract_links(encoded)) != len(samples):
        raise NetworkError("订阅解析测试失败", "self_test_failed")
    return {"passed": True, "protocols": sorted({node["scheme"] for node in nodes})}


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="kafdino-network", description="Kafdino 容器网络管理")
    parser.add_argument("--json", action="store_true", help="输出稳定的 JSON 响应")
    sub = parser.add_subparsers(dest="command", required=True)
    for command in (
        "status", "list", "start", "stop", "restart", "auto", "enable",
        "disable", "menu", "self-test", "refresh-if-due", "test-download",
    ):
        sub.add_parser(command)
    subscribe = sub.add_parser("subscribe")
    subscribe.add_argument("--name")
    subscribe.add_argument("--client-profile", choices=SUBSCRIPTION_CLIENTS)
    update = sub.add_parser("update")
    update.add_argument("subscription_id", nargs="?")
    update.add_argument("--client-profile", choices=SUBSCRIPTION_CLIENTS)
    import_parser = sub.add_parser("import")
    switch = sub.add_parser("switch")
    switch.add_argument("node_id", nargs="?")
    remove = sub.add_parser("remove-subscription")
    remove.add_argument("subscription_id", nargs="?")
    return parser.parse_args(argv)


def dispatch(args: argparse.Namespace, nested: bool = False) -> dict[str, Any]:
    command = args.command
    if command == "menu":
        menu()
        return {"closed": True}
    if command == "self-test":
        return self_test()
    with state_lock():
        state = load_state()
        if command == "test-download":
            return test_subscription_download(state)
        if command in {"status", "list"}:
            return status_data(state)
        if command == "start":
            return start_xray(state)
        if command == "stop":
            return {"stopped": stop_xray()}
        if command == "restart":
            return start_xray(state, restart=True)
        if command == "enable":
            state["enabled"] = True
            return {**restart_after_change(state), "enabled": True}
        if command == "disable":
            state["enabled"] = False
            return {**restart_after_change(state), "enabled": False}
        if command == "auto":
            if not state["nodes"]:
                raise NetworkError("尚未配置节点", "no_nodes")
            state["mode"] = "auto"
            return {**restart_after_change(state), "mode": "auto"}
        if command == "switch":
            node_id = args.node_id or (interactive_switch(state) if sys.stdin.isatty() else None)
            if node_id not in {node["id"] for node in state["nodes"]}:
                raise NetworkError("找不到该节点", "node_not_found")
            state["mode"] = "manual"
            state["activeNodeId"] = node_id
            return {**restart_after_change(state), "mode": "manual", "activeNodeId": node_id}
        if command == "import":
            content = read_secret("粘贴分享链接（输入不显示）：", multiline=False)
            result = import_links(state, content)
            restart_after_change(state)
            return result
        if command == "subscribe":
            url = read_secret("粘贴订阅地址（输入不显示）：")
            if not url:
                raise NetworkError("订阅地址不能为空", "invalid_subscription")
            result = add_subscription(state, url, args.name, args.client_profile)
            restart_after_change(state)
            return result
        if command == "update":
            result = update_subscriptions(state, args.subscription_id, args.client_profile)
            restart_after_change(state)
            return result
        if command == "refresh-if-due":
            subscriptions = state.get("subscriptions", [])
            if not subscriptions:
                return {"updated": False, "reason": "no_subscriptions"}
            due_before = dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=24)
            is_due = any(
                not item.get("updatedAt")
                or dt.datetime.fromisoformat(item["updatedAt"]) < due_before
                for item in subscriptions
            )
            if not is_due:
                return {"updated": False, "reason": "not_due"}
            result = update_subscriptions(state)
            restart_after_change(state)
            return {"updated": True, **result}
        if command == "remove-subscription":
            subscription_id = args.subscription_id or (
                interactive_subscription(state) if sys.stdin.isatty() else None
            )
            if not subscription_id:
                raise NetworkError("缺少订阅 ID", "subscription_not_found")
            result = remove_subscription(state, subscription_id)
            restart_after_change(state)
            return result
    raise NetworkError("未知命令", "unknown_command")


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        data = dispatch(args)
        if args.json:
            print(json.dumps(envelope(True, data=data), ensure_ascii=False))
        elif args.command != "menu":
            print_human(args.command, data)
        return 0
    except NetworkError as exc:
        if args.json:
            print(json.dumps(envelope(False, error={"code": exc.code, "message": str(exc)}), ensure_ascii=False))
        else:
            print(f"错误：{exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
