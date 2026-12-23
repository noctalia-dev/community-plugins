#!/usr/bin/env python3
"""Raijin VPN manager: subscription -> Xray TUN (VLESS/VMess/Trojan/Shadowsocks) and Hysteria2."""
import base64
import concurrent.futures
import ipaddress
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.parse

HOME = os.path.expanduser("~")
CONFIG_DIR = os.path.join(HOME, ".config", "raijin-vpn")
STATE_DIR = os.path.join(HOME, ".local", "state", "raijin-vpn")
RUNTIME_DIR = os.path.join(STATE_DIR, "runtime")
CONFIG_FILE = os.path.join(CONFIG_DIR, "config.json")
SUBS_CACHE = os.path.join(STATE_DIR, "subscription.json")
SERVERS_FILE = os.path.join(STATE_DIR, "servers.json")
PINGS_FILE = os.path.join(STATE_DIR, "pings.json")
STATE_FILE = os.path.join(STATE_DIR, "state.json")
XRAY_CONFIG = os.path.join(RUNTIME_DIR, "xray.json")
HYSTERIA_CONFIG = os.path.join(RUNTIME_DIR, "hysteria.yaml")
def _find_binary(env_name, legacy_path, command):
    value = os.environ.get(env_name)
    if value:
        return value
    if os.path.isfile(legacy_path) and os.access(legacy_path, os.X_OK):
        return legacy_path
    return shutil.which(command) or command


XRAY_BIN = _find_binary("RAIJIN_VPN_XRAY", "/usr/local/libexec/raijin-vpn/xray", "xray")
HYSTERIA_BIN = _find_binary("RAIJIN_VPN_HYSTERIA", "/usr/local/libexec/raijin-vpn/hysteria", "hysteria")
UNIT = "raijin-vpn.service"
HYSTERIA_UNIT = "raijin-vpn-hysteria.service"
HYSTERIA_SOCKS_PORT = 1081
SCRIPT_PATH = os.path.abspath(__file__)
PYTHON_BIN = sys.executable or "/usr/bin/python3"
UNITS_DIR = os.path.join(HOME, ".config", "systemd", "user")

SUPPORTED_LANGS = ("ru", "en", "zh-Hans", "tr", "ar", "vi", "uk-UA", "be")
SUPPORTED_XRAY_PROTOCOLS = ("vless", "vmess", "trojan", "shadowsocks")
SUPPORTED_XRAY_TRANSPORTS = ("xhttp", "splithttp", "ws", "grpc", "httpupgrade", "tcp", "raw", "http", "h2")

PLACE_NAMES = {
    "frankfurt": {
        "ru": "Франкфурт", "en": "Frankfurt", "zh-Hans": "法兰克福",
        "tr": "Frankfurt", "ar": "فرانكفورت", "vi": "Frankfurt", "uk-UA": "Франкфурт",
        "be": "Франкфурт",
    },
    "amsterdam": {
        "ru": "Амстердам", "en": "Amsterdam", "zh-Hans": "阿姆斯特丹",
        "tr": "Amsterdam", "ar": "أمستردام", "vi": "Amsterdam", "uk-UA": "Амстердам",
        "be": "Амстэрдам",
    },
    "tirana": {
        "ru": "Тирана", "en": "Tirana", "zh-Hans": "地拉那",
        "tr": "Tiran", "ar": "تيرانا", "vi": "Tirana", "uk-UA": "Тірана",
        "be": "Тырана",
    },
    "stockholm": {
        "ru": "Стокгольм", "en": "Stockholm", "zh-Hans": "斯德哥尔摩",
        "tr": "Stockholm", "ar": "ستوكهولم", "vi": "Stockholm", "uk-UA": "Стокгольм",
        "be": "Стакгольм",
    },
    "warsaw": {
        "ru": "Варшава", "en": "Warsaw", "zh-Hans": "华沙",
        "tr": "Varşova", "ar": "وارسو", "vi": "Warsaw", "uk-UA": "Варшава",
        "be": "Варшава",
    },
    "tokyo": {
        "ru": "Токио", "en": "Tokyo", "zh-Hans": "东京",
        "tr": "Tokyo", "ar": "طوكيو", "vi": "Tokyo", "uk-UA": "Токіо",
        "be": "Токіа",
    },
    "talinn": {
        "ru": "Таллин", "en": "Tallinn", "zh-Hans": "塔林",
        "tr": "Tallinn", "ar": "تالين", "vi": "Tallinn", "uk-UA": "Таллінн",
        "be": "Талін",
    },
    "tallinn": {
        "ru": "Таллин", "en": "Tallinn", "zh-Hans": "塔林",
        "tr": "Tallinn", "ar": "تالين", "vi": "Tallinn", "uk-UA": "Таллінн",
        "be": "Талін",
    },
}

WHITE_LIST_LABEL = {
    "ru": "белый список", "en": "white list", "zh-Hans": "白名单",
    "tr": "beyaz liste", "ar": "القائمة البيضاء", "vi": "danh sách trắng",
    "uk-UA": "білий список", "be": "белы спіс",
}


def normalize_lang(value):
    raw = (value or "").strip()
    if raw.lower() == "uk":
        return "uk-UA"
    for code in SUPPORTED_LANGS:
        if code.lower() == raw.lower():
            return code
    return None


def ensure_dirs():
    for d in (CONFIG_DIR, STATE_DIR, RUNTIME_DIR):
        os.makedirs(d, exist_ok=True)
        try:
            os.chmod(d, 0o700)
        except OSError:
            pass


def write_json(path, data, mode=0o600):
    tmp = f"{path}.tmp.{os.getpid()}.{time.time_ns()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write("\n")
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def read_json(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def load_config():
    cfg = read_json(CONFIG_FILE) or {}
    if not isinstance(cfg, dict):
        cfg = {}
    return cfg


def save_config(cfg):
    ensure_dirs()
    write_json(CONFIG_FILE, cfg, 0o600)


def run(cmd, timeout=30, check=False):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except Exception as e:
        class R:
            returncode = 1
            stdout = ""
            stderr = str(e)
        r = R()
        if check:
            raise RuntimeError(r.stderr)
        return r
    if check and p.returncode != 0:
        raise RuntimeError((p.stderr or p.stdout or "").strip())
    return p


def fetch_subscription(url):
    res = run(
        [
            "curl", "-sS", "-L", "-A", "raijin-vpn/1.0",
            "--max-time", "25", url,
        ],
        timeout=35,
    )
    if res.returncode != 0:
        raise RuntimeError("failed to fetch subscription: " + (res.stderr or "").strip()[:200])
    raw = (res.stdout or "").strip()
    if not raw:
        raise RuntimeError("empty subscription response")
    text = raw
    if "://" not in text:
        try:
            text = base64.b64decode(raw + "=" * (-len(raw) % 4)).decode("utf-8", "replace")
        except Exception:
            pass
    return text


def b64_decode_text(value):
    if not value:
        return None
    s = value.strip().replace("-", "+").replace("_", "/")
    s += "=" * (-len(s) % 4)
    try:
        return base64.b64decode(s).decode("utf-8", "replace")
    except Exception:
        return None


def parse_host_port(hostport):
    hostport = (hostport or "").strip()
    if not hostport:
        return "", 0
    if hostport.startswith("["):
        end = hostport.find("]")
        if end < 0:
            return "", 0
        host = hostport[1:end]
        tail = hostport[end + 1:].lstrip(":")
        try:
            port = int(tail)
        except ValueError:
            port = 0
        return host, port
    host, sep, port_s = hostport.rpartition(":")
    if not sep:
        return "", 0
    try:
        port = int(port_s)
    except ValueError:
        port = 0
    return host, port


def parse_vmess_link(line):
    body = line[len("vmess://"):].split("#", 1)[0].strip()
    decoded = b64_decode_text(urllib.parse.unquote(body))
    if not decoded:
        return None
    try:
        d = json.loads(decoded)
    except ValueError:
        return None
    if not isinstance(d, dict):
        return None
    host = str(d.get("add") or "").strip()
    try:
        port = int(d.get("port") or 0)
    except (TypeError, ValueError):
        port = 0
    uuid = str(d.get("id") or "").strip()
    if not host or not uuid or port <= 0:
        return None
    tag = str(d.get("ps") or d.get("remark") or "").strip()
    tls_value = str(d.get("tls") or "").strip().lower()
    security = "tls" if tls_value in ("tls", "reality", "1", "true") else "none"
    net = str(d.get("net") or "tcp").strip().lower()
    header_type = str(d.get("type") or "").strip().lower()
    path = str(d.get("path") or "/").strip() or "/"
    host_header = str(d.get("host") or "").strip()
    sni = str(d.get("sni") or "").strip() or host_header or host
    try:
        alter_id = int(d.get("aid") or 0)
    except (TypeError, ValueError):
        alter_id = 0
    return {
        "id": f"vmess-{host}-{port}",
        "protocol": "vmess",
        "tag": tag,
        "host": host,
        "port": port,
        "uuid": uuid,
        "alter_id": alter_id,
        "cipher": str(d.get("scy") or "auto").strip() or "auto",
        "security": security,
        "transport": net,
        "header_type": header_type if net in ("tcp", "raw") else "",
        "sni": sni,
        "fp": str(d.get("fp") or "chrome").strip() or "chrome",
        "host_header": host_header,
        "path": path,
        "service_name": path.strip("/"),
        "alpn": str(d.get("alpn") or "").strip(),
        "mode": "auto",
        "extra": "",
    }


def parse_shadowsocks_link(line):
    rest = line[len("ss://"):]
    main, _, fragment = rest.partition("#")
    body, _, query = main.partition("?")
    q = {k: v[0] for k, v in urllib.parse.parse_qs(query).items()}
    if "@" in body:
        userinfo, hostport = body.rsplit("@", 1)
        decoded = b64_decode_text(urllib.parse.unquote(userinfo))
        if not decoded or ":" not in decoded:
            decoded = urllib.parse.unquote(userinfo)
    else:
        decoded_full = b64_decode_text(urllib.parse.unquote(body))
        if not decoded_full or "@" not in decoded_full:
            return None
        decoded, hostport = decoded_full.rsplit("@", 1)
    if not decoded or ":" not in decoded:
        return None
    method, password = decoded.split(":", 1)
    host, port = parse_host_port(hostport)
    if not host or port <= 0 or not method:
        return None
    plugin_raw = q.get("plugin", "") or ""
    plugin_name, plugin_opts = "", ""
    if plugin_raw:
        parts = plugin_raw.split(";", 1)
        plugin_name = parts[0].strip()
        plugin_opts = parts[1] if len(parts) > 1 else ""
    return {
        "id": f"shadowsocks-{host}-{port}",
        "protocol": "shadowsocks",
        "tag": urllib.parse.unquote(fragment or "").strip(),
        "host": host,
        "port": port,
        "method": method.strip(),
        "password": password,
        "plugin": plugin_name,
        "plugin_opts": plugin_opts,
    }


def _strip_yaml_comment(line):
    quote = None
    escaped = False
    for i, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if quote == '"' and ch == "\\":
            escaped = True
            continue
        if quote:
            if ch == quote:
                quote = None
            continue
        if ch in ("'", '"'):
            quote = ch
        elif ch == "#" and (i == 0 or line[i - 1].isspace()):
            return line[:i].rstrip()
    return line.rstrip()


def _unquote_yaml(value):
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        inner = value[1:-1]
        if value[0] == '"':
            inner = inner.replace('\\"', '"').replace("\\\\", "\\").replace("\\n", "\n")
        else:
            inner = inner.replace("''", "'")
        return inner
    return value


def _split_yaml_commas(text):
    parts = []
    cur = []
    quote = None
    escaped = False
    depth = 0
    for ch in text:
        if escaped:
            cur.append(ch)
            escaped = False
            continue
        if quote == '"' and ch == "\\":
            cur.append(ch)
            escaped = True
            continue
        if quote:
            cur.append(ch)
            if ch == quote:
                quote = None
            continue
        if ch in ("'", '"'):
            quote = ch
            cur.append(ch)
        elif ch in "[{":
            depth += 1
            cur.append(ch)
        elif ch in "]}":
            depth -= 1
            cur.append(ch)
        elif ch == "," and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(ch)
    tail = "".join(cur).strip()
    if tail:
        parts.append(tail)
    return parts


def _split_yaml_key_value(text):
    quote = None
    escaped = False
    depth = 0
    for i, ch in enumerate(text):
        if escaped:
            escaped = False
            continue
        if quote == '"' and ch == "\\":
            escaped = True
            continue
        if quote:
            if ch == quote:
                quote = None
            continue
        if ch in ("'", '"'):
            quote = ch
        elif ch in "[{":
            depth += 1
        elif ch in "]}":
            depth -= 1
        elif ch == ":" and depth == 0:
            return text[:i].strip(), text[i + 1:].strip()
    return None, None


def _parse_yaml_scalar(value):
    value = value.strip()
    if value == "":
        return ""
    if value[0] in "[{":
        return _parse_yaml_flow(value)
    if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
        return _unquote_yaml(value)
    lowered = value.lower()
    if lowered in ("null", "~"):
        return None
    if lowered in ("true", "yes", "on"):
        return True
    if lowered in ("false", "no", "off"):
        return False
    try:
        if re.fullmatch(r"-?\d+", value):
            return int(value)
        if re.fullmatch(r"-?\d+\.\d+", value):
            return float(value)
    except ValueError:
        pass
    return value


def _parse_yaml_flow(text):
    text = text.strip()
    if text.startswith("{") and text.endswith("}"):
        out = {}
        inner = text[1:-1].strip()
        if not inner:
            return out
        for part in _split_yaml_commas(inner):
            key, value = _split_yaml_key_value(part)
            if key is None:
                continue
            out[_unquote_yaml(key)] = _parse_yaml_scalar(value) if value != "" else ""
        return out
    if text.startswith("[") and text.endswith("]"):
        inner = text[1:-1].strip()
        if not inner:
            return []
        return [_parse_yaml_scalar(part) for part in _split_yaml_commas(inner)]
    return _parse_yaml_scalar(text)


def _yaml_parse_mapping(lines, idx, indent):
    out = {}
    while idx < len(lines):
        ind, text = lines[idx]
        if ind < indent:
            break
        if ind > indent:
            idx += 1
            continue
        if text.startswith("- ") or text == "-":
            break
        key_raw, value_raw = _split_yaml_key_value(text)
        if key_raw is None:
            idx += 1
            continue
        key = _unquote_yaml(key_raw)
        if value_raw == "":
            if idx + 1 < len(lines) and lines[idx + 1][0] > indent:
                nxt_ind, nxt_text = lines[idx + 1]
                if nxt_text.startswith("- ") or nxt_text == "-":
                    value, idx = _yaml_parse_sequence(lines, idx + 1, nxt_ind)
                else:
                    value, idx = _yaml_parse_mapping(lines, idx + 1, nxt_ind)
            else:
                value = ""
                idx += 1
        else:
            value = _parse_yaml_scalar(value_raw)
            idx += 1
        out[key] = value
    return out, idx


def _yaml_parse_sequence(lines, idx, indent):
    out = []
    while idx < len(lines):
        ind, text = lines[idx]
        if ind < indent:
            break
        if ind > indent:
            idx += 1
            continue
        if not (text.startswith("- ") or text == "-"):
            break
        content = text[2:].strip() if text.startswith("- ") else ""
        if content == "":
            if idx + 1 < len(lines) and lines[idx + 1][0] > indent:
                nxt_ind, nxt_text = lines[idx + 1]
                if nxt_text.startswith("- ") or nxt_text == "-":
                    value, idx = _yaml_parse_sequence(lines, idx + 1, nxt_ind)
                else:
                    value, idx = _yaml_parse_mapping(lines, idx + 1, nxt_ind)
            else:
                value = None
                idx += 1
            out.append(value)
        elif content.startswith("{") or content.startswith("["):
            out.append(_parse_yaml_flow(content))
            idx += 1
        elif _split_yaml_key_value(content)[0] is not None:
            item_lines = [(indent + 2, content)]
            j = idx + 1
            while j < len(lines) and lines[j][0] > indent:
                item_lines.append(lines[j])
                j += 1
            value, _ = _yaml_parse_mapping(item_lines, 0, indent + 2)
            out.append(value)
            idx = j
        else:
            out.append(_parse_yaml_scalar(content))
            idx += 1
    return out, idx


def parse_clash_yaml(text):
    lines = []
    for raw in text.splitlines():
        cleaned = _strip_yaml_comment(raw).rstrip()
        if not cleaned.strip():
            continue
        expanded = cleaned.replace("\t", "  ")
        indent = len(expanded) - len(expanded.lstrip(" "))
        lines.append((indent, expanded.strip()))
    proxies = []
    for i, (indent, content) in enumerate(lines):
        key, value = _split_yaml_key_value(content)
        if key != "proxies" or indent != 0:
            continue
        if value:
            if value.startswith("["):
                parsed = _parse_yaml_flow(value)
                if isinstance(parsed, list):
                    proxies = [p for p in parsed if isinstance(p, dict)]
            break
        block = []
        j = i + 1
        while j < len(lines):
            ind, text = lines[j]
            if ind <= indent and not (text.startswith("- ") or text == "-"):
                break
            block.append((ind, text))
            j += 1
        if block:
            item_indents = [ind for ind, text in block if text.startswith("- ") or text == "-"]
            if item_indents:
                base_indent = min(item_indents)
                parsed, _ = _yaml_parse_sequence(block, 0, base_indent)
                proxies = [p for p in parsed if isinstance(p, dict)]
        break
    return proxies


def _clash_get(mapping, *names, default=None):
    if not isinstance(mapping, dict):
        return default
    lowered = {str(k).lower(): v for k, v in mapping.items()}
    for name in names:
        if name.lower() in lowered and lowered[name.lower()] not in (None, ""):
            return lowered[name.lower()]
    return default


def _clash_bool(value):
    if isinstance(value, bool):
        return value
    return str(value or "").strip().lower() in ("1", "true", "yes", "on")


def _clash_str(value):
    if isinstance(value, list):
        return ",".join(str(x) for x in value if x is not None)
    return "" if value is None else str(value)


def _clash_entry_from_proxy(proxy):
    ptype = str(_clash_get(proxy, "type", default="")).strip().lower()
    host = str(_clash_get(proxy, "server", default="")).strip()
    try:
        port = int(_clash_get(proxy, "port", default=0) or 0)
    except (TypeError, ValueError):
        port = 0
    if not host or port <= 0:
        return None
    tag = str(_clash_get(proxy, "name", "ps", default="") or "").strip()
    if not tag:
        tag = host

    if ptype in ("hysteria2", "hy2"):
        auth = _clash_get(proxy, "password", "auth", default="")
        ports = str(_clash_get(proxy, "ports", "mport", default="") or "").strip()
        mport = ports if "-" in ports else ""
        entry = {
            "id": f"hysteria2-{host}-{port}",
            "protocol": "hysteria2",
            "tag": tag,
            "host": host,
            "port": port,
            "auth": str(auth or ""),
            "sni": str(_clash_get(proxy, "sni", "servername", default="") or ""),
            "obfs": str(_clash_get(proxy, "obfs", default="") or ""),
            "obfs_password": str(_clash_get(proxy, "obfs-password", "obfs_password", default="") or ""),
            "mport": mport,
            "alpn": _clash_str(_clash_get(proxy, "alpn", default="")),
            "allow_insecure": _clash_bool(_clash_get(proxy, "skip-cert-verify", "skip_cert_verify", default=False)),
        }
        return entry

    if ptype in ("ss", "shadowsocks"):
        method = str(_clash_get(proxy, "cipher", "method", default="") or "").strip()
        password = str(_clash_get(proxy, "password", default="") or "")
        if not method:
            return None
        plugin = str(_clash_get(proxy, "plugin", default="") or "").strip()
        plugin_opts = _clash_get(proxy, "plugin-opts", "plugin_opts", default={})
        opts_parts = []
        if isinstance(plugin_opts, dict):
            for k, v in plugin_opts.items():
                if isinstance(v, bool):
                    if v:
                        opts_parts.append(str(k))
                elif isinstance(v, dict):
                    for sk, sv in v.items():
                        opts_parts.append(f"{sk}={sv}")
                elif v not in (None, ""):
                    opts_parts.append(f"{k}={v}")
        elif plugin_opts:
            opts_parts.append(str(plugin_opts))
        return {
            "id": f"shadowsocks-{host}-{port}",
            "protocol": "shadowsocks",
            "tag": tag,
            "host": host,
            "port": port,
            "method": method,
            "password": password,
            "plugin": plugin,
            "plugin_opts": ";".join(opts_parts),
        }

    if ptype not in ("vless", "vmess", "trojan"):
        return None

    network = str(_clash_get(proxy, "network", default="tcp") or "tcp").strip().lower()
    ws_opts = _clash_get(proxy, "ws-opts", "ws_opts", default={})
    grpc_opts = _clash_get(proxy, "grpc-opts", "grpc_opts", default={})
    xhttp_opts = _clash_get(proxy, "xhttp-opts", "xhttp_opts", "splithttp-opts", default={})
    http_opts = _clash_get(proxy, "http-opts", "http_opts", default={})
    if not isinstance(ws_opts, dict):
        ws_opts = {}
    if not isinstance(grpc_opts, dict):
        grpc_opts = {}
    if not isinstance(xhttp_opts, dict):
        xhttp_opts = {}
    if not isinstance(http_opts, dict):
        http_opts = {}
    ws_headers = _clash_get(ws_opts, "headers", default={})
    if not isinstance(ws_headers, dict):
        ws_headers = {}
    ws_host = _clash_get(ws_headers, "Host", "host", default="")
    if isinstance(ws_host, list):
        ws_host = ws_host[0] if ws_host else ""
    path = _clash_get(ws_opts, "path", default="")
    host_header = str(ws_host or _clash_get(xhttp_opts, "host", default="") or "")
    service_name = str(_clash_get(grpc_opts, "grpc-service-name", "serviceName", "service_name", default="") or "")
    if network == "grpc":
        path = path or ("/" + service_name if service_name else "/")
    elif network in ("xhttp", "splithttp"):
        path = _clash_get(xhttp_opts, "path", default="") or path or "/"
        host_header = str(_clash_get(xhttp_opts, "host", default="") or host_header)
    elif network in ("tcp", "raw"):
        http_path = _clash_get(http_opts, "path", default="")
        http_hosts = _clash_get(http_opts, "headers", default={})
        if isinstance(http_path, list) and http_path:
            path = str(http_path[0])
        elif http_path:
            path = str(http_path)
        else:
            path = "/"
        if isinstance(http_hosts, dict):
            host_list = _clash_get(http_hosts, "Host", "host", default="")
            if isinstance(host_list, list) and host_list:
                host_header = str(host_list[0])
            elif host_list:
                host_header = str(host_list)
    path = str(path or "/")

    reality = _clash_get(proxy, "reality-opts", "reality_opts", default={})
    if not isinstance(reality, dict):
        reality = {}
    pbk = str(_clash_get(reality, "public-key", "public_key", "pbk", default="") or "")
    sid = str(_clash_get(reality, "short-id", "short_id", "sid", default="") or "")
    tls_on = _clash_bool(_clash_get(proxy, "tls", default=False)) or bool(pbk)
    security = "reality" if pbk else ("tls" if tls_on else "none")
    sni = str(_clash_get(proxy, "servername", "sni", default="") or host_header or host)
    fp = str(_clash_get(proxy, "client-fingerprint", "client_fingerprint", "fingerprint", default="") or ("firefox" if ptype == "vless" else "chrome"))
    allow_insecure = _clash_bool(_clash_get(proxy, "skip-cert-verify", "skip_cert_verify", default=False))
    alpn = _clash_str(_clash_get(proxy, "alpn", default=""))
    entry = {
        "id": f"{ptype}-{host}-{port}",
        "protocol": ptype,
        "tag": tag,
        "host": host,
        "port": port,
        "security": security,
        "transport": network,
        "sni": sni,
        "fp": fp,
        "pbk": pbk,
        "sid": sid,
        "spx": str(_clash_get(reality, "spider-x", "spider_x", "spx", default="") or ""),
        "host_header": host_header,
        "path": path,
        "service_name": service_name or path.strip("/"),
        "mode": str(_clash_get(xhttp_opts, "mode", default="auto") or "auto"),
        "alpn": alpn,
        "allow_insecure": allow_insecure,
        "extra": "",
    }
    if ptype == "vless":
        entry.update({
            "uuid": str(_clash_get(proxy, "uuid", default="") or ""),
            "encryption": str(_clash_get(proxy, "encryption", default="none") or "none"),
            "flow": str(_clash_get(proxy, "flow", default="") or ""),
        })
    elif ptype == "vmess":
        try:
            alter_id = int(_clash_get(proxy, "alterId", "alter-id", "alter_id", default=0) or 0)
        except (TypeError, ValueError):
            alter_id = 0
        entry.update({
            "uuid": str(_clash_get(proxy, "uuid", default="") or ""),
            "alter_id": alter_id,
            "cipher": str(_clash_get(proxy, "cipher", "scy", default="auto") or "auto"),
            "header_type": "http" if network in ("tcp", "raw") and http_opts else "",
        })
    else:
        entry["password"] = str(_clash_get(proxy, "password", default="") or "")
        entry["security"] = security if security != "none" else "tls"
    if not entry.get("uuid") and ptype == "vless":
        return None
    if ptype == "vmess" and not entry.get("uuid"):
        return None
    if ptype == "trojan" and not entry.get("password"):
        return None
    return entry


def parse_clash_proxies(text):
    proxies = parse_clash_yaml(text)
    out = []
    for proxy in proxies:
        entry = _clash_entry_from_proxy(proxy)
        if entry:
            out.append(entry)
    return out


def parse_links(text):
    entries = []
    if "proxies:" in text or re.search(r"^\s*proxies\s*:", text, re.M):
        entries.extend(parse_clash_proxies(text))
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        scheme = line.split("://", 1)[0].lower() if "://" in line else ""
        if scheme == "vmess":
            entry = parse_vmess_link(line)
            if entry:
                entries.append(entry)
            continue
        if scheme == "ss":
            entry = parse_shadowsocks_link(line)
            if entry:
                entries.append(entry)
            continue
        if scheme not in ("vless", "trojan", "hysteria2", "hy2"):
            continue
        try:
            u = urllib.parse.urlsplit(line)
        except ValueError:
            continue
        q = {k: v[0] for k, v in urllib.parse.parse_qs(u.query).items()}
        tag = urllib.parse.unquote(u.fragment or "").strip()
        if scheme == "vless":
            proto = "vless"
        elif scheme == "trojan":
            proto = "trojan"
        else:
            proto = "hysteria2"
        host = u.hostname or ""
        port = u.port or 443
        if not host:
            continue
        entry = {
            "id": f"{proto}-{host}-{port}",
            "protocol": proto,
            "tag": tag,
            "host": host,
            "port": port,
        }
        if proto in ("vless", "trojan"):
            security_default = "none" if proto == "vless" else "tls"
            entry.update({
                "uuid": urllib.parse.unquote(u.username or ""),
                "password": urllib.parse.unquote(u.username or ""),
                "encryption": q.get("encryption", "none") or "none",
                "security": q.get("security", security_default) or security_default,
                "transport": q.get("type", "tcp") or "tcp",
                "flow": q.get("flow", ""),
                "service_name": q.get("serviceName") or q.get("service_name") or "",
                "sni": q.get("sni", ""),
                "fp": q.get("fp", "firefox" if proto == "vless" else "chrome") or "firefox",
                "pbk": q.get("pbk", ""),
                "sid": q.get("sid", ""),
                "spx": q.get("spx", ""),
                "host_header": q.get("host", ""),
                "path": q.get("path", "/") or "/",
                "mode": q.get("mode", "auto") or "auto",
                "alpn": q.get("alpn", ""),
                "extra": q.get("extra", ""),
                "allow_insecure": str(q.get("allowInsecure") or q.get("insecure") or "").lower() in ("1", "true", "yes"),
            })
        else:
            entry.update({
                "auth": urllib.parse.unquote(u.username or ""),
                "sni": q.get("sni", ""),
                "obfs": q.get("obfs", ""),
                "obfs_password": q.get("obfs-password", ""),
                "mport": q.get("mport", ""),
                "alpn": q.get("alpn", ""),
            })
        entries.append(entry)
    seen = {}
    for entry in entries:
        base_id = entry.get("id") or "server"
        count = seen.get(base_id, 0) + 1
        seen[base_id] = count
        if count > 1:
            entry["id"] = f"{base_id}-{count}"
    return entries


def protocol_full(entry):
    proto = entry.get("protocol")
    if proto == "hysteria2":
        return "Hysteria2"
    if proto == "shadowsocks":
        return "Shadowsocks"
    base = {
        "vless": "VLESS",
        "vmess": "VMess",
        "trojan": "Trojan",
    }.get(proto, (proto or "unknown").upper())
    parts = [base]
    transport = (entry.get("transport") or "tcp").lower()
    tmap = {
        "xhttp": "XHTTP",
        "splithttp": "XHTTP",
        "tcp": "TCP",
        "raw": "TCP",
        "ws": "WS",
        "grpc": "gRPC",
        "http": "HTTP",
        "h2": "HTTP/2",
        "httpupgrade": "HTTPUpgrade",
        "kcp": "mKCP",
        "quic": "QUIC",
    }
    if proto == "trojan" and transport in ("tcp", "raw") and (entry.get("security") or "tls").lower() == "tls":
        pass
    else:
        parts.append(tmap.get(transport, transport.upper() or "TCP"))
    security = (entry.get("security") or "none").lower()
    if security == "reality":
        parts.append("REALITY")
    elif security == "tls":
        parts.append("TLS")
    return " + ".join(parts)


def location_key(entry):
    tag = entry.get("tag", "")
    for c in tag:
        if 0x1F1E6 <= ord(c) <= 0x1F1FF:
            tag = tag.replace(c, "")
    tag = tag.replace("(no ads)", "")
    tag = re.sub(r"\balt\b", "", tag, flags=re.I)
    tag = re.sub(r"[-\s]*white\s*list", "", tag, flags=re.I)
    return tag.strip(" -—").lower()


def fallback_server(entries, server):
    if "white" in (server.get("tag") or "").lower():
        return None
    loc = location_key(server)
    other = "hysteria2" if server.get("protocol") == "vless" else "vless"
    return next(
        (
            e for e in entries
            if e.get("protocol") == other
            and e.get("id") != server.get("id")
            and location_key(e) == loc
            and "white" not in (e.get("tag") or "").lower()
        ),
        None,
    )


def pretty_label(entry, lang=None):
    if lang is None:
        lang = load_config().get("language") or "ru"
    if lang not in SUPPORTED_LANGS:
        lang = "en"
    tag = entry.get("tag", "")
    flag_chars = [c for c in tag if 0x1F1E6 <= ord(c) <= 0x1F1FF]
    flag = "".join(flag_chars)
    name = tag
    for c in flag_chars:
        name = name.replace(c, "")
    name = name.replace("(no ads)", "").strip()
    name = re.sub(r"\balt\b", "", name, flags=re.I)
    white = bool(re.search(r"white\s*list", name, re.I))
    name = re.sub(r"[-\s]*white\s*list", "", name, flags=re.I).strip(" -—")
    key = name.lower().strip()
    names = PLACE_NAMES.get(key)
    if names:
        place = names.get(lang) or names.get("en") or name
    else:
        place = name
    proto_label = protocol_full(entry)
    label = f"{flag} {place} · {proto_label}".strip()
    if white:
        suffix = WHITE_LIST_LABEL.get(lang) or WHITE_LIST_LABEL["en"]
        label += " (" + suffix + ")"
    return label


def load_entries(refresh=False):
    cfg = load_config()
    url = cfg.get("subscription_url", "")
    if not url:
        raise RuntimeError("subscription_url is not set in config.json")
    cache = read_json(SUBS_CACHE)
    if refresh or not isinstance(cache, dict) or not cache.get("entries"):
        text = fetch_subscription(url)
        entries = parse_links(text)
        if not entries:
            raise RuntimeError("no supported configurations found in subscription")
        cache = {"updated": time.time(), "entries": entries}
        ensure_dirs()
        write_json(SUBS_CACHE, cache, 0o600)
    return cache["entries"]


def public_servers(entries):
    cfg = load_config()
    lang = cfg.get("language") or "ru"
    if lang not in SUPPORTED_LANGS:
        lang = "en"
    out = []
    for e in entries:
        proto = e.get("protocol")
        transport = (e.get("transport") or "tcp").lower()
        if proto in ("vless", "vmess", "trojan"):
            supported = transport in SUPPORTED_XRAY_TRANSPORTS
        else:
            supported = proto in ("shadowsocks", "hysteria2")
        labels = {code: pretty_label(e, code) for code in SUPPORTED_LANGS}
        out.append({
            "id": e["id"],
            "label": labels.get(lang) or labels.get("en"),
            "labels": labels,
            "label_ru": labels.get("ru"),
            "label_en": labels.get("en"),
            "protocol": proto,
            "tag": e.get("tag", ""),
            "supported": supported,
        })
    order = ["frankfurt", "amsterdam", "tirana", "warsaw", "stockholm", "tokyo", "tallinn"]
    def sort_key(item):
        tag_l = (item.get("tag") or "").lower()
        lab = item.get("label_en") or item["label"]
        proto_order = {"vless": 0, "vmess": 1, "trojan": 2, "shadowsocks": 3, "hysteria2": 4}.get(item.get("protocol"), 5)
        for i, name in enumerate(order):
            if name in tag_l:
                wl = 1 if "white" in tag_l else 0
                return (i, wl, proto_order, lab)
        return (len(order), 0, proto_order, lab)
    out.sort(key=sort_key)
    return out


def publish_servers(entries):
    ensure_dirs()
    servers = public_servers(entries)
    write_json(SERVERS_FILE, servers, 0o644)
    return servers


def write_state(connected, server=None, error=None):
    ensure_dirs()
    cfg = load_config()
    lang = cfg.get("language") or "ru"
    st = {
        "connected": bool(connected),
        "server_id": server.get("id") if server else None,
        "label": pretty_label(server, lang) if server else None,
        "protocol": server.get("protocol") if server else None,
        "language": lang,
        "port_hopping": bool(cfg.get("port_hopping")),
        "keepalive": int(cfg.get("keepalive") or 10),
        "tls_fragment": bool(cfg.get("tls_fragment")),
        "error": error,
        "updated": time.time(),
    }
    write_json(STATE_FILE, st, 0o644)
    return st


def build_xhttp(entry):
    xs = {}
    raw = entry.get("extra") or ""
    if raw:
        try:
            decoded = json.loads(raw)
            if isinstance(decoded, dict):
                xs = decoded
        except ValueError:
            pass
    xs = dict(xs)
    if entry.get("host_header"):
        xs["host"] = entry["host_header"]
    xs["path"] = entry.get("path") or "/"
    xs["mode"] = entry.get("mode") or "auto"
    return xs


def build_stream_settings(entry, cfg):
    security = (entry.get("security") or "none").lower()
    transport = (entry.get("transport") or "tcp").lower()
    host_header = entry.get("host_header") or ""
    path = entry.get("path") or "/"

    if transport in ("xhttp", "splithttp"):
        stream = {"network": "xhttp", "xhttpSettings": build_xhttp(entry)}
    elif transport in ("tcp", "raw"):
        if entry.get("header_type") == "http":
            request = {"path": [path]}
            if host_header:
                request["headers"] = {"Host": [host_header]}
            stream = {
                "network": "tcp",
                "tcpSettings": {"header": {"type": "http", "request": request}},
            }
        else:
            stream = {"network": "tcp"}
    elif transport == "ws":
        ws = {"path": path}
        if host_header:
            ws["headers"] = {"Host": host_header}
        stream = {"network": "ws", "wsSettings": ws}
    elif transport == "grpc":
        stream = {
            "network": "grpc",
            "grpcSettings": {"serviceName": entry.get("service_name") or path.strip("/")},
        }
    elif transport in ("http", "h2"):
        # Xray 26 removed the legacy HTTP transport; map it to XHTTP stream-one (H2/H3).
        hs = {"path": path, "mode": "stream-one"}
        if host_header:
            hs["host"] = host_header
        stream = {"network": "xhttp", "xhttpSettings": hs}
    elif transport == "httpupgrade":
        hs = {"path": path}
        if host_header:
            hs["host"] = host_header
        stream = {"network": "httpupgrade", "httpupgradeSettings": hs}
    else:
        stream = {"network": "tcp"}

    if security == "reality":
        stream["security"] = "reality"
        stream["realitySettings"] = {
            "show": False,
            "fingerprint": entry.get("fp") or "firefox",
            "serverName": entry.get("sni") or "",
            "publicKey": entry.get("pbk") or "",
            "shortId": entry.get("sid") or "",
            "spiderX": entry.get("spx") or "",
        }
    elif security == "tls":
        tls = {
            "serverName": entry.get("sni") or entry.get("host") or "",
            "fingerprint": entry.get("fp") or "chrome",
        }
        alpn = entry.get("alpn") or ""
        if alpn:
            tls["alpn"] = [a.strip() for a in alpn.split(",") if a.strip()]
        if entry.get("allow_insecure"):
            tls["allowInsecure"] = True
        stream["security"] = "tls"
        stream["tlsSettings"] = tls
    else:
        stream["security"] = "none"

    if cfg.get("tls_fragment") and security in ("tls", "reality"):
        stream["fragment"] = {
            "packets": "tlshello",
            "length": "100-200",
            "interval": "10-20",
        }
    return stream


def build_xray_config(entry):
    cfg = load_config()
    proto = (entry.get("protocol") or "vless").lower()
    if proto == "shadowsocks":
        ss_settings = {
            "address": entry["host"],
            "port": int(entry["port"]),
            "method": entry.get("method") or "",
            "password": entry.get("password") or "",
        }
        if entry.get("plugin"):
            ss_settings["plugin"] = entry["plugin"]
            if entry.get("plugin_opts"):
                ss_settings["pluginOpts"] = entry["plugin_opts"]
        proxy = {
            "tag": "proxy",
            "protocol": "shadowsocks",
            "settings": ss_settings,
        }
    else:
        stream = build_stream_settings(entry, cfg)
        if proto == "vmess":
            try:
                alter_id = int(entry.get("alter_id") or 0)
            except (TypeError, ValueError):
                alter_id = 0
            settings = {
                "address": entry["host"],
                "port": int(entry["port"]),
                "id": entry.get("uuid") or "",
                "alterId": alter_id,
                "security": entry.get("cipher") or "auto",
            }
        elif proto == "trojan":
            settings = {
                "address": entry["host"],
                "port": int(entry["port"]),
                "password": entry.get("password") or "",
            }
        else:
            settings = {
                "address": entry["host"],
                "port": int(entry["port"]),
                "id": entry.get("uuid") or "",
                "encryption": entry.get("encryption") or "none",
            }
            if entry.get("flow"):
                settings["flow"] = entry["flow"]
        proxy = {
            "tag": "proxy",
            "protocol": proto,
            "settings": settings,
            "streamSettings": stream,
        }

    cfg_out = {
        "log": {"loglevel": "warning"},
        "dns": {
            "tag": "dns_inbound",
            "servers": [
                "https://cloudflare-dns.com/dns-query",
                "https://dns.google/dns-query",
                "1.1.1.1",
                "8.8.8.8",
            ],
        },
        "inbounds": [{
            "tag": "tun-in",
            "protocol": "tun",
            "settings": {
                "name": "xray0",
                "mtu": 1500,
                "gateway": ["172.19.0.1/30", "fc00::1/126"],
                "autoSystemRoutingTable": ["0.0.0.0/0", "::/0"],
                "autoOutboundsInterface": "auto",
                "autoSystemDnsToGateway": True,
            },
        }],
        "outbounds": [
            proxy,
            {"tag": "direct", "protocol": "freedom"},
            {"tag": "dns-out", "protocol": "dns", "settings": {}},
        ],
        "routing": {
            "rules": [{
                "type": "field",
                "inboundTag": ["tun-in"],
                "port": 53,
                "outboundTag": "dns-out",
            }],
        },
    }
    return cfg_out


def resolve_ipv4(host):
    try:
        infos = socket.getaddrinfo(host, None, socket.AF_INET, socket.SOCK_STREAM)
    except OSError:
        return []
    return sorted({ai[4][0] for ai in infos if ai[4]})


def cidrs_excluding_v4(ips):
    ints = sorted({int(ipaddress.IPv4Address(ip)) for ip in ips})
    ranges = []
    cur = 0
    for n in ints:
        if n > cur:
            ranges.append((cur, n - 1))
        cur = n + 1
    if cur < 2 ** 32:
        ranges.append((cur, 2 ** 32 - 1))
    routes = []
    for a, b in ranges:
        routes.extend(
            str(net)
            for net in ipaddress.summarize_address_range(
                ipaddress.IPv4Address(a), ipaddress.IPv4Address(b)
            )
        )
    return routes


def build_hysteria_config(entry, socks_port=None, allow_hopping=True):
    def q(s):
        return "'" + str(s).replace("'", "''") + "'"
    socks_port = socks_port or HYSTERIA_SOCKS_PORT
    cfg = load_config()
    host = str(entry["host"])
    port = str(int(entry["port"]))
    hopping = allow_hopping and bool(cfg.get("port_hopping")) and bool(entry.get("mport"))
    server_addr = f"{host}:{entry['mport']}" if hopping else f"{host}:{port}"
    obfs_type = (entry.get("obfs") or "salamander").strip().lower()
    if obfs_type not in ("salamander", "gecko"):
        obfs_type = "salamander"
    lines = [
        f"server: {q(server_addr)}",
        f"auth: {q(entry.get('auth') or '')}",
        "tls:",
        f"  sni: {q(entry.get('sni') or entry['host'])}",
        f"  insecure: {'true' if entry.get('allow_insecure') else 'false'}",
    ]
    alpn_values = [a.strip() for a in str(entry.get("alpn") or "").split(",") if a.strip()]
    if alpn_values:
        lines.append("  alpn:")
        lines.extend(f"    - {q(a)}" for a in alpn_values)
    lines += [
        "obfs:",
        f"  type: {q(obfs_type)}",
        f"  {obfs_type}:",
        f"    password: {q(entry.get('obfs_password') or '')}",
    ]
    if hopping:
        lines += [
            "transport:",
            "  udp:",
            "    hopInterval: 30s",
        ]
    try:
        keepalive = int(cfg.get("keepalive") or 10)
    except (TypeError, ValueError):
        keepalive = 10
    keepalive = max(2, min(60, keepalive))
    lines += [
        "quic:",
        f"  keepAlivePeriod: {keepalive}s",
        "socks5:",
        f"  listen: 127.0.0.1:{socks_port}",
    ]
    return "\n".join(lines) + "\n"


def build_xray_ping_config(entry, port):
    base = build_xray_config(entry)
    return {
        "log": {"loglevel": "error"},
        "inbounds": [{
            "listen": "127.0.0.1",
            "port": port,
            "protocol": "socks",
            "settings": {"auth": "noauth", "udp": True},
        }],
        "outbounds": [base["outbounds"][0]],
    }


def build_xray_hysteria_config(entry, server_ips):
    routes = cidrs_excluding_v4(server_ips)
    if not routes:
        routes = ["0.0.0.0/0"]
    cfg = {
        "log": {"loglevel": "warning"},
        "inbounds": [{
            "tag": "tun-in",
            "protocol": "tun",
            "settings": {
                "name": "xray0",
                "mtu": 1500,
                "gateway": ["172.19.0.1/30"],
                "autoSystemRoutingTable": routes,
                "autoOutboundsInterface": "auto",
            },
        }],
        "outbounds": [
            {
                "tag": "proxy",
                "protocol": "socks",
                "settings": {
                    "address": "127.0.0.1",
                    "port": HYSTERIA_SOCKS_PORT,
                },
            },
            {"tag": "direct", "protocol": "freedom"},
        ],
        "routing": {"rules": []},
    }
    return cfg


def _systemd_arg(value):
    text = str(value)
    if any(c.isspace() or c in '"\'\\' for c in text):
        return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'
    return text


def _systemd_bin(value, fallback):
    if os.path.isabs(value) and os.path.isfile(value):
        return value
    found = shutil.which(value)
    return found or fallback


def ensure_units():
    ensure_dirs()
    os.makedirs(UNITS_DIR, exist_ok=True)
    xray_bin = _systemd_bin(XRAY_BIN, "/usr/bin/xray")
    hysteria_bin = _systemd_bin(HYSTERIA_BIN, "/usr/bin/hysteria")
    sync_cmd = _systemd_arg(PYTHON_BIN) + " " + _systemd_arg(SCRIPT_PATH) + " sync-state"
    xray_unit = (
        "[Unit]\n"
        "Description=VPN Xray TUN\n"
        "After=network-online.target\n"
        "Wants=network-online.target\n\n"
        "[Service]\n"
        "Type=simple\n"
        f"ExecStart={_systemd_arg(xray_bin)} run -c %h/.local/state/raijin-vpn/runtime/xray.json\n"
        f"ExecStartPost={sync_cmd}\n"
        f"ExecStopPost={sync_cmd}\n"
        "Restart=no\n"
        "KillSignal=SIGTERM\n"
        "TimeoutStopSec=15\n\n"
        "[Install]\n"
        "WantedBy=default.target\n"
    )
    hysteria_unit = (
        "[Unit]\n"
        "Description=VPN Hysteria2 transport (local SOCKS5 for Xray TUN)\n"
        "After=network-online.target\n"
        "Wants=network-online.target\n\n"
        "[Service]\n"
        "Type=simple\n"
        f"ExecStart={_systemd_arg(hysteria_bin)} client -c %h/.local/state/raijin-vpn/runtime/hysteria.yaml\n"
        f"ExecStopPost={sync_cmd}\n"
        "Restart=no\n"
        "KillSignal=SIGTERM\n"
        "TimeoutStopSec=15\n\n"
        "[Install]\n"
        "WantedBy=default.target\n"
    )
    changed = False
    for name, content in ((UNIT, xray_unit), (HYSTERIA_UNIT, hysteria_unit)):
        path = os.path.join(UNITS_DIR, name)
        old = None
        try:
            with open(path, "r", encoding="utf-8") as f:
                old = f.read()
        except OSError:
            pass
        if old != content:
            tmp = f"{path}.tmp.{os.getpid()}.{time.time_ns()}"
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(content)
            os.chmod(tmp, 0o644)
            os.replace(tmp, path)
            changed = True
    if changed:
        run(["systemctl", "--user", "daemon-reload"], timeout=10)


def unit_active(unit):
    r = run(["systemctl", "--user", "is-active", unit], timeout=8)
    return (r.stdout or "").strip() == "active"


def service_active():
    return unit_active(UNIT)


def tunnel_exists():
    r = run(["ip", "link", "show", "xray0"], timeout=5)
    return r.returncode == 0


def port_open(port, timeout=0.5):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=timeout):
            return True
    except OSError:
        return False


def stop_service():
    run(["systemctl", "--user", "stop", UNIT, HYSTERIA_UNIT], timeout=25)
    deadline = time.time() + 8
    while time.time() < deadline:
        if not service_active() and not unit_active(HYSTERIA_UNIT) and not tunnel_exists():
            break
        time.sleep(0.3)
    return not service_active() and not unit_active(HYSTERIA_UNIT)


def probe_tunnel():
    probes = (
        ("https://www.google.com/generate_204", "204"),
        ("https://example.com", "200"),
    )
    for url, ok_code in probes:
        res = run(
            ["curl", "-sS", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", "6", url],
            timeout=9,
        )
        if res.returncode == 0 and (res.stdout or "").strip() == ok_code:
            return True
    return False


def cmd_update(refresh=True):
    entries = load_entries(refresh=refresh)
    servers = publish_servers(entries)
    print(json.dumps(servers, ensure_ascii=False))


def cmd_get_url():
    print(load_config().get("subscription_url", ""))
    return 0


def refresh_state_for_config():
    entries = []
    try:
        entries = load_entries(refresh=False)
    except Exception:
        pass
    cfg = load_config()
    sid = cfg.get("active_server")
    server = next((e for e in entries if e.get("id") == sid), None)
    connected = service_active()
    prev = read_json(STATE_FILE) or {}
    error = None if connected else prev.get("error")
    write_state(connected, server=server, error=error)


def cmd_set_lang(lang):
    norm = normalize_lang(lang)
    if not norm:
        raise RuntimeError("language must be one of: " + ", ".join(SUPPORTED_LANGS))
    cfg = load_config()
    cfg["language"] = norm
    save_config(cfg)
    entries = load_entries(refresh=False)
    publish_servers(entries)
    refresh_state_for_config()
    return 0


def cmd_set_port_hopping(enabled):
    cfg = load_config()
    cfg["port_hopping"] = bool(enabled)
    save_config(cfg)
    refresh_state_for_config()
    return 0


def cmd_set_keepalive(value):
    try:
        ka = int(value)
    except (TypeError, ValueError):
        raise RuntimeError("keepalive must be a number of seconds between 2 and 60")
    if ka < 2 or ka > 60:
        raise RuntimeError("keepalive must be between 2 and 60 seconds")
    cfg = load_config()
    cfg["keepalive"] = ka
    save_config(cfg)
    refresh_state_for_config()
    return 0


def cmd_set_settings(lang, hop, keepalive, fragment="off"):
    norm = normalize_lang(lang)
    if not norm:
        raise RuntimeError("language must be one of: " + ", ".join(SUPPORTED_LANGS))
    try:
        ka = int(keepalive)
    except (TypeError, ValueError):
        raise RuntimeError("keepalive must be a number of seconds between 2 and 60")
    ka = max(2, min(60, ka))
    cfg = load_config()
    cfg["language"] = norm
    cfg["port_hopping"] = (hop or "").strip().lower() in ("1", "on", "true", "yes")
    cfg["keepalive"] = ka
    cfg["tls_fragment"] = (fragment or "").strip().lower() in ("1", "on", "true", "yes")
    save_config(cfg)
    entries = load_entries(refresh=False)
    publish_servers(entries)
    refresh_state_for_config()
    return 0


def cmd_set_url(url):
    url = (url or "").strip()
    if not re.match(r"^https?://", url):
        raise RuntimeError("subscription URL must start with http:// or https://")
    text = fetch_subscription(url)
    entries = parse_links(text)
    if not entries:
        raise RuntimeError("no supported configurations found in the new subscription")
    cfg = load_config()
    ids = {e.get("id") for e in entries}
    if cfg.get("active_server") not in ids:
        cfg["active_server"] = None
    cfg["subscription_url"] = url
    save_config(cfg)
    ensure_dirs()
    write_json(SUBS_CACHE, {"updated": time.time(), "entries": entries}, 0o600)
    servers = publish_servers(entries)
    print(json.dumps(servers, ensure_ascii=False))
    return 0


def cmd_servers(refresh=False):
    entries = load_entries(refresh=refresh)
    servers = publish_servers(entries)
    print(json.dumps(servers, ensure_ascii=False))


def free_port():
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]
    finally:
        s.close()


def ping_curl(port, per_url_timeout=3, total_timeout=13):
    # One curl process, several requests on the same keep-alive connection.
    # The first successful request establishes TLS/REALITY/XHTTP or QUIC and
    # TCP/TLS to the probe target; the following requests reuse that connection
    # and show the tunnel round-trip without a repeated handshake. A short
    # per-URL timeout lets curl try a fresh connection when a node has an
    # occasional stalled handshake instead of losing the whole probe, and the
    # best warmed request filters transient scheduler/network spikes.
    url = "https://www.google.com/generate_204"
    cmd = [
        "curl", "-sS", "--max-time", str(per_url_timeout),
        "--socks5-hostname", f"127.0.0.1:{port}",
        "-o", "/dev/null", "-w", "%{http_code} %{time_total}\n",
    ]
    for i in range(4):
        cmd.append(url)
        if i < 3:
            cmd += ["-o", "/dev/null"]
    res = run(cmd, timeout=total_timeout)
    samples = []
    for line in (res.stdout or "").splitlines():
        parts = line.split()
        if len(parts) >= 2 and parts[0] in ("200", "204"):
            try:
                samples.append(max(1, int(round(float(parts[1]) * 1000))))
            except ValueError:
                continue
    if not samples:
        return None
    if len(samples) >= 2:
        return min(samples[1:])
    return samples[-1]


def ping_once(entry, allow_hopping=True):
    port = free_port()
    tmp = tempfile.mkdtemp(prefix="raijin-vpn-ping-")
    proc = None
    try:
        os.chmod(tmp, 0o700)
        if entry.get("protocol") == "hysteria2":
            cfg_path = os.path.join(tmp, "hy.yaml")
            with open(cfg_path, "w", encoding="utf-8") as f:
                f.write(build_hysteria_config(entry, port, allow_hopping=allow_hopping))
            os.chmod(cfg_path, 0o600)
            proc = subprocess.Popen(
                [HYSTERIA_BIN, "client", "-c", cfg_path, "-l", "error"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            deadline = time.time() + 8
        else:
            cfg = build_xray_ping_config(entry, port)
            cfg_path = os.path.join(tmp, "x.json")
            write_json(cfg_path, cfg, 0o600)
            proc = subprocess.Popen(
                [XRAY_BIN, "run", "-c", cfg_path],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            deadline = time.time() + 3
        ready = False
        while time.time() < deadline:
            if proc.poll() is not None:
                break
            if port_open(port, 0.2):
                ready = True
                break
            time.sleep(0.15)
        return ping_curl(port) if ready else None
    except Exception:
        return None
    finally:
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(3)
            except Exception:
                proc.kill()
                proc.wait()
        shutil.rmtree(tmp, ignore_errors=True)


def ping_one(entry):
    if entry.get("protocol") == "hysteria2":
        # Latency does not depend on the destination port; probe the advertised
        # port so a node that does not forward the whole mport range does not
        # waste time on a hop-range timeout.
        ms = ping_once(entry, False)
    else:
        ms = ping_once(entry, True)
    return entry["id"], ms


def cmd_ping():
    entries = load_entries(refresh=False)
    ensure_dirs()
    results = {}
    write_json(PINGS_FILE, {"updated": time.time(), "results": results}, 0o644)
    with concurrent.futures.ThreadPoolExecutor(max_workers=min(8, max(1, len(entries)))) as ex:
        futures = [ex.submit(ping_one, e) for e in entries]
        for fut in concurrent.futures.as_completed(futures):
            try:
                sid, ms = fut.result()
            except Exception:
                continue
            results[sid] = {"ok": ms is not None, "ms": ms}
            write_json(PINGS_FILE, {"updated": time.time(), "results": results}, 0o644)
    data = {"updated": time.time(), "results": results}
    write_json(PINGS_FILE, data, 0o644)
    print(json.dumps(data, ensure_ascii=False))
    return 0


def cmd_select(server_id):
    if service_active():
        return cmd_connect(server_id)
    entries = load_entries(refresh=False)
    server = next((e for e in entries if e.get("id") == server_id), None)
    if not server:
        raise RuntimeError(f"server {server_id} not found")
    cfg = load_config()
    cfg["active_server"] = server_id
    save_config(cfg)
    write_state(False, server=server, error=None)
    publish_servers(entries)
    print(json.dumps({"selected": pretty_label(server), "id": server_id}, ensure_ascii=False))
    return 0


def cmd_sync_state():
    refresh_state_for_config()
    return 0


def cmd_connect(server_id, allow_fallback=True):
    entries = load_entries()
    server = next((e for e in entries if e.get("id") == server_id), None)
    if not server:
        err = f"server {server_id} not found"
        write_state(False, error=err)
        print(err, file=sys.stderr)
        return 1
    proto = server.get("protocol")
    if proto not in ("vless", "vmess", "trojan", "shadowsocks", "hysteria2"):
        err = f"unsupported protocol: {proto}"
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    if proto in ("vless", "vmess", "trojan"):
        transport = (server.get("transport") or "tcp").lower()
        if transport not in SUPPORTED_XRAY_TRANSPORTS:
            err = f"unsupported transport: {transport}"
            write_state(False, server=server, error=err)
            print(err, file=sys.stderr)
            return 1
    if not os.path.exists(XRAY_BIN):
        err = f"missing binary: {XRAY_BIN}"
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    if proto == "hysteria2" and not os.path.exists(HYSTERIA_BIN):
        err = f"missing binary: {HYSTERIA_BIN}"
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    publish_servers(entries)
    stop_service()
    ensure_dirs()
    ensure_units()

    if proto == "hysteria2":
        def start_hysteria(allow_hop):
            hy_cfg = build_hysteria_config(server, allow_hopping=allow_hop)
            tmp = HYSTERIA_CONFIG + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                f.write(hy_cfg)
            os.chmod(tmp, 0o600)
            os.replace(tmp, HYSTERIA_CONFIG)
            run(["systemctl", "--user", "reset-failed", HYSTERIA_UNIT], timeout=5)
            res = run(["systemctl", "--user", "start", HYSTERIA_UNIT], timeout=20)
            if res.returncode != 0:
                return False
            deadline = time.time() + 10
            while time.time() < deadline:
                if not unit_active(HYSTERIA_UNIT):
                    break
                if port_open(HYSTERIA_SOCKS_PORT):
                    return True
                time.sleep(0.2)
            return False

        hop_enabled = bool(load_config().get("port_hopping")) and bool(server.get("mport"))
        hy_ready = start_hysteria(hop_enabled)
        if not hy_ready and hop_enabled:
            # Some nodes do not forward the mport range: retry with the advertised port.
            run(["systemctl", "--user", "stop", HYSTERIA_UNIT], timeout=15)
            time.sleep(0.5)
            hy_ready = start_hysteria(False)
        if not hy_ready:
            stop_service()
            if allow_fallback:
                alt = fallback_server(entries, server)
                if alt is not None:
                    return cmd_connect(alt["id"], allow_fallback=False)
            err = "Hysteria2 failed to start (SOCKS port did not open)"
            write_state(False, server=server, error=err)
            print(err, file=sys.stderr)
            return 1
        server_ips = resolve_ipv4(server.get("host") or "")
        if not server_ips:
            stop_service()
            err = "failed to resolve the Hysteria2 server IP"
            write_state(False, server=server, error=err)
            print(err, file=sys.stderr)
            return 1
        cfg = build_xray_hysteria_config(server, server_ips)
    else:
        cfg = build_xray_config(server)

    write_json(XRAY_CONFIG, cfg, 0o600)
    test = run([XRAY_BIN, "run", "-test", "-c", XRAY_CONFIG], timeout=15)
    if test.returncode != 0:
        stop_service()
        err = (test.stderr or test.stdout or "Xray configuration error").strip().splitlines()[-1][:240]
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    res = run(["systemctl", "--user", "start", UNIT], timeout=20)
    if res.returncode != 0:
        stop_service()
        err = (res.stderr or res.stdout or "failed to start the service").strip().splitlines()[-1][:240]
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    deadline = time.time() + 10
    ready = False
    while time.time() < deadline:
        if not service_active():
            break
        if tunnel_exists():
            ready = True
            break
        time.sleep(0.25)
    if not ready:
        stop_service()
        if allow_fallback:
            alt = fallback_server(entries, server)
            if alt is not None:
                return cmd_connect(alt["id"], allow_fallback=False)
        j = run(["journalctl", "--user", "-u", UNIT, "-n", "12", "--no-pager"], timeout=8)
        lines = [l.strip() for l in (j.stdout or "").splitlines() if l.strip()]
        err = "VPN failed to start" + (": " + lines[-1][:220] if lines else "")
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    # Xray TUN protocols: switch DNS immediately (Xray also applies this itself
    # after verification). Hysteria2 uses a local SOCKS transport and keeps the
    # system resolver outside the TUN.
    if proto != "hysteria2":
        for args in (
            ["resolvectl", "dns", "xray0", "172.19.0.2"],
            ["resolvectl", "domain", "xray0", "~."],
            ["resolvectl", "default-route", "xray0", "true"],
        ):
            run(args, timeout=5)
    if not probe_tunnel():
        stop_service()
        if allow_fallback:
            alt = fallback_server(entries, server)
            if alt is not None:
                return cmd_connect(alt["id"], allow_fallback=False)
        err = "server did not respond: tunnel probe failed"
        write_state(False, server=server, error=err)
        print(err, file=sys.stderr)
        return 1
    active = load_config()
    active["active_server"] = server_id
    save_config(active)
    write_state(True, server=server, error=None)
    print(json.dumps({"connected": True, "server": pretty_label(server), "id": server_id}, ensure_ascii=False))
    return 0


def cmd_disconnect():
    ok = stop_service()
    entries = []
    try:
        entries = load_entries(refresh=False)
    except Exception:
        pass
    cfg = load_config()
    sid = cfg.get("active_server")
    server = next((e for e in entries if e.get("id") == sid), None)
    write_state(False, server=server, error=None if ok else "service did not stop cleanly")
    print(json.dumps({"connected": service_active()}, ensure_ascii=False))
    return 0 if ok else 1


def cmd_status():
    entries = []
    try:
        entries = load_entries(refresh=False)
    except Exception:
        pass
    prev = read_json(STATE_FILE) or {}
    active = service_active()
    cfg = load_config()
    sid = cfg.get("active_server")
    server = next((e for e in entries if e.get("id") == sid), None)
    if active and not server:
        server = {"id": sid, "protocol": "vless", "tag": sid or ""}
    error = None if active else prev.get("error")
    st = write_state(active, server=server, error=error) if (active or server or prev.get("error")) else write_state(active, server=None, error=None)
    st["connected"] = active
    if server:
        st["server_id"] = server.get("id")
        st["label"] = pretty_label(server)
        st["protocol"] = server.get("protocol", "vless")
    print(json.dumps(st, ensure_ascii=False))
    return 0


def cmd_toggle():
    if service_active():
        return cmd_disconnect()
    cfg = load_config()
    sid = cfg.get("active_server")
    entries = load_entries()
    server = next((e for e in entries if e.get("id") == sid), None)
    if not server:
        server = next((e for e in entries if e.get("protocol") == "vless" and "Frankfurt alt" in e.get("tag", "")), None)
        if not server:
            server = next((e for e in entries if e.get("protocol") == "vless"), None)
        if not server:
            server = entries[0] if entries else None
    if not server:
        err = "no servers in subscription"
        write_state(False, error=err)
        print(err, file=sys.stderr)
        return 1
    return cmd_connect(server["id"])


def main():
    if len(sys.argv) < 2:
        print("usage: raijin-vpn {update|servers|connect <id>|disconnect|toggle|status}", file=sys.stderr)
        return 2
    cmd = sys.argv[1]
    try:
        if cmd == "update":
            cmd_update(True); return 0
        if cmd == "servers":
            cmd_servers("--refresh" in sys.argv[2:]); return 0
        if cmd == "get-url":
            return cmd_get_url()
        if cmd == "set-lang":
            if len(sys.argv) < 3:
                print("set-lang requires ru|en", file=sys.stderr); return 2
            return cmd_set_lang(sys.argv[2])
        if cmd == "set-port-hopping":
            if len(sys.argv) < 3:
                print("set-port-hopping requires on|off", file=sys.stderr); return 2
            return cmd_set_port_hopping(sys.argv[2].lower() in ("1", "on", "true", "yes"))
        if cmd == "set-keepalive":
            if len(sys.argv) < 3:
                print("set-keepalive requires seconds 2-60", file=sys.stderr); return 2
            return cmd_set_keepalive(sys.argv[2])
        if cmd == "set-settings":
            if len(sys.argv) < 5:
                print("set-settings requires lang on|off keepalive [fragment on|off]", file=sys.stderr); return 2
            return cmd_set_settings(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5] if len(sys.argv) > 5 else "off")
        if cmd == "set-url":
            if len(sys.argv) < 3:
                print("set-url requires a URL", file=sys.stderr); return 2
            return cmd_set_url(sys.argv[2])
        if cmd == "connect":
            if len(sys.argv) < 3:
                print("connect requires server id", file=sys.stderr); return 2
            return cmd_connect(sys.argv[2])
        if cmd == "select":
            if len(sys.argv) < 3:
                print("select requires server id", file=sys.stderr); return 2
            return cmd_select(sys.argv[2])
        if cmd == "ping":
            return cmd_ping()
        if cmd == "sync-state":
            return cmd_sync_state()
        if cmd == "disconnect":
            return cmd_disconnect()
        if cmd == "toggle":
            return cmd_toggle()
        if cmd == "status":
            return cmd_status()
        print("unknown command: " + cmd, file=sys.stderr)
        return 2
    except Exception as e:
        err = str(e)[:300]
        try:
            write_state(False, error=err)
        except Exception:
            pass
        print(err, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
