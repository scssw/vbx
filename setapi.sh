#!/bin/bash
# 一键修改 V2bX 面板 API 地址 (保留所有节点/密钥/证书配置，自动加固 DoH 与出站防泄露)
# 用法:
#   curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/setapi.sh | tr -d '\r' | bash -s -- https://api.example.com
#   curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/setapi.sh | tr -d '\r' | bash -s -- api.example.com 新ApiKey
#   curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/setapi.sh | tr -d '\r' | bash

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

[[ $EUID -ne 0 ]] && echo -e "${red}错误：必须使用 root 用户运行此脚本！${plain}" && exit 1

CONFIG_FILE="/etc/V2bX/config.json"
SING_ORIGIN="/etc/V2bX/sing_origin.json"
ROUTE_FILE="/etc/V2bX/route.json"

if [[ ! -s "$CONFIG_FILE" ]]; then
    echo -e "${red}未找到 ${CONFIG_FILE}，请先安装并配置 V2bX！${plain}"
    exit 1
fi

trim_whitespace() {
    local s="$1"
    s="${s#"${s%%[![:space:]]*}"}"
    s="${s%"${s##*[![:space:]]}"}"
    printf '%s' "$s"
}

normalize_api_host() {
    local raw="$1"
    raw=$(trim_whitespace "$raw")
    [[ -z "$raw" ]] && return 0
    if [[ ! "$raw" =~ ^https?:// ]]; then
        raw="https://${raw}"
    fi
    while [[ "$raw" == */ ]]; do
        raw="${raw%/}"
    done
    raw=$(printf '%s' "$raw" | sed -E 's|/api/v[12]/server(/.*)?$||')
    printf '%s' "$raw"
}

extract_host_from_url() {
    local url="$1"
    url="${url#http://}"
    url="${url#https://}"
    url="${url%%/*}"
    url="${url%%:*}"
    printf '%s' "$url"
}

mask_secret() {
    local s="$1"
    local len=${#s}
    if [[ $len -le 6 ]]; then
        printf '***'
    else
        printf '%s****%s' "${s:0:4}" "${s: -4}"
    fi
}

is_v2bx_running() {
    if [[ -f /etc/alpine-release ]] || grep -qi alpine /etc/issue 2>/dev/null; then
        service V2bX status 2>/dev/null | grep -qi started
    else
        systemctl is-active --quiet V2bX 2>/dev/null
    fi
}

restart_v2bx() {
    if [[ -f /etc/alpine-release ]] || grep -qi alpine /etc/issue 2>/dev/null; then
        service V2bX restart
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl restart V2bX
    elif command -v V2bX >/dev/null 2>&1; then
        V2bX restart
    fi
}

# 读取当前配置中的所有 ApiHost
old_hosts=$(sed -n 's/.*"ApiHost"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$CONFIG_FILE" | sort -u)
echo -e "${yellow}当前配置的面板 API 地址：${plain}"
if [[ -n "$old_hosts" ]]; then
    while IFS= read -r h; do
        [[ -n "$h" ]] && echo -e "  - ${green}${h}${plain}"
    done <<< "$old_hosts"
else
    echo -e "  ${red}(未检测到 ApiHost)${plain}"
fi

NEW_HOST=""
NEW_KEY=""

if [[ $# -ge 1 ]]; then
    NEW_HOST=$(normalize_api_host "$1")
    if [[ $# -ge 2 ]]; then
        NEW_KEY=$(trim_whitespace "$2")
    fi
else
    echo -e "${yellow}提示：可直接输入新域名（如 get.example.com），或「新地址 新密钥」用空格分隔${plain}"
    api_input=""
    if [[ -t 0 ]]; then
        read -rp "请输入新的面板 API 地址 (可附带新 Key): " api_input
    elif [[ -r /dev/tty ]]; then
        read -rp "请输入新的面板 API 地址 (可附带新 Key): " api_input </dev/tty
    fi
    api_input=$(trim_whitespace "$api_input")
    if [[ -z "$api_input" ]]; then
        echo -e "${red}未输入新地址，已取消${plain}"
        exit 1
    fi
    if [[ "$api_input" =~ ^([^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
        NEW_HOST=$(normalize_api_host "${BASH_REMATCH[1]}")
        NEW_KEY=$(trim_whitespace "${BASH_REMATCH[2]}")
    else
        NEW_HOST=$(normalize_api_host "$api_input")
    fi
fi

if [[ -z "$NEW_HOST" ]]; then
    echo -e "${red}新地址无效，已取消${plain}"
    exit 1
fi

echo -e "${green}目标面板 API 地址：${NEW_HOST}${plain}"
[[ -n "$NEW_KEY" ]] && echo -e "${green}同时更新 API Key：$(mask_secret "$NEW_KEY")${plain}"

# 备份旧配置
cp -af "$CONFIG_FILE" "${CONFIG_FILE}.bak"
[[ -s "$SING_ORIGIN" ]] && cp -af "$SING_ORIGIN" "${SING_ORIGIN}.bak"
[[ -s "$ROUTE_FILE" ]] && cp -af "$ROUTE_FILE" "${ROUTE_FILE}.bak"

# 更新 config.json 及出站防泄露加固
updated_via=""
if command -v python3 >/dev/null 2>&1; then
    python3 - "$CONFIG_FILE" "$SING_ORIGIN" "$ROUTE_FILE" "$NEW_HOST" "$NEW_KEY" <<'PY'
import json, os, sys

cfg_path, sing_path, route_path, new_host, new_key = sys.argv[1:6]

def host_from_url(u):
    u = str(u or "").strip()
    for p in ("https://", "http://"):
        if u.startswith(p):
            u = u[len(p):]
    u = u.split("/", 1)[0].split(":", 1)[0].strip().lower()
    return u

MULTI_TLD = {
    "co.uk", "org.uk", "ac.uk", "gov.uk",
    "com.cn", "net.cn", "org.cn", "gov.cn",
    "com.hk", "com.tw", "com.au", "co.jp",
    "pages.dev", "workers.dev", "github.io", "eu.org", "us.kg"
}

def collect_block_domains(urls):
    out = []
    for u in urls:
        h = host_from_url(u)
        if not h or "." not in h or ":" in h or all(ch.isdigit() or ch == "." for ch in h):
            continue
        parts = h.split(".")
        if len(parts) >= 3:
            last2 = ".".join(parts[-2:])
            target = h if last2 in MULTI_TLD else last2
        else:
            target = h
        if target not in out:
            out.append(target)
    return out

with open(cfg_path, "r", encoding="utf-8") as f:
    cfg = json.load(f)

nodes = cfg.get("Nodes") or []
old_urls = []
changed = 0
for n in nodes:
    if isinstance(n, dict) and "ApiHost" in n:
        if n.get("ApiHost"):
            old_urls.append(n["ApiHost"])
        n["ApiHost"] = new_host
        if new_key:
            n["ApiKey"] = new_key
        changed += 1

with open(cfg_path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=4, ensure_ascii=False)
    f.write("\n")

print(f"UPDATED_NODES={changed}")

block_domains = collect_block_domains(old_urls + [new_host])

if block_domains and os.path.isfile(sing_path) and os.path.getsize(sing_path) > 0:
    try:
        with open(sing_path, "r", encoding="utf-8") as f:
            so = json.load(f)
        for srv in (so.get("dns") or {}).get("servers") or []:
            if isinstance(srv, dict) and srv.get("address") == "1.1.1.1":
                srv["address"] = "https://1.1.1.1/dns-query"
        rules = (so.get("route") or {}).get("rules")
        if isinstance(rules, list):
            existing = set()
            for r in rules:
                if isinstance(r, dict) and r.get("outbound") == "block":
                    for d in (r.get("domain_suffix") or []):
                        existing.add(str(d).lower())
            missing = [d for d in block_domains if d not in existing]
            if missing:
                insert_idx = 1 if len(rules) > 0 else 0
                rules.insert(insert_idx, {"domain_suffix": missing, "outbound": "block"})
        with open(sing_path, "w", encoding="utf-8") as f:
            json.dump(so, f, indent=2, ensure_ascii=False)
            f.write("\n")
    except Exception as e:
        print(f"WARN_SING={e}", file=sys.stderr)

if block_domains and os.path.isfile(route_path) and os.path.getsize(route_path) > 0:
    try:
        with open(route_path, "r", encoding="utf-8") as f:
            rt = json.load(f)
        rules = rt.get("rules")
        if isinstance(rules, list):
            existing = set()
            for r in rules:
                if isinstance(r, dict) and r.get("outboundTag") == "block":
                    for d in (r.get("domain") or []):
                        existing.add(str(d).lower())
            missing = [f"domain:{d}" for d in block_domains if f"domain:{d}" not in existing]
            if missing:
                insert_idx = 1 if len(rules) > 0 else 0
                rules.insert(insert_idx, {"outboundTag": "block", "domain": missing})
        with open(route_path, "w", encoding="utf-8") as f:
            json.dump(rt, f, indent=4, ensure_ascii=False)
            f.write("\n")
    except Exception as e:
        print(f"WARN_ROUTE={e}", file=sys.stderr)
PY
    updated_via="python3"
elif command -v jq >/dev/null 2>&1; then
    tmp_cfg=$(mktemp)
    if [[ -n "$NEW_KEY" ]]; then
        jq --arg h "$NEW_HOST" --arg k "$NEW_KEY" '(.Nodes[]? | select(has("ApiHost"))) |= (.ApiHost = $h | .ApiKey = $k)' "$CONFIG_FILE" > "$tmp_cfg"
    else
        jq --arg h "$NEW_HOST" '(.Nodes[]? | select(has("ApiHost"))) |= (.ApiHost = $h)' "$CONFIG_FILE" > "$tmp_cfg"
    fi
    if [[ -s "$tmp_cfg" ]]; then
        mv -f "$tmp_cfg" "$CONFIG_FILE"
        updated_via="jq"
    else
        rm -f "$tmp_cfg"
    fi
fi

if [[ -z "$updated_via" ]]; then
    esc_host=$(printf '%s' "$NEW_HOST" | sed 's/[&|\\]/\\&/g')
    sed -i -E "s|(\"ApiHost\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")|\1${esc_host}\2|g" "$CONFIG_FILE"
    if [[ -n "$NEW_KEY" ]]; then
        esc_key=$(printf '%s' "$NEW_KEY" | sed 's/[&|\\]/\\&/g')
        sed -i -E "s|(\"ApiKey\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")|\1${esc_key}\2|g" "$CONFIG_FILE"
    fi
    updated_via="sed"
fi

echo -e "${green}已更新 ${CONFIG_FILE} (${updated_via})${plain}"

# 连通性快速检测（使用首个节点信息测试 UniProxy 接口）
if command -v curl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
    probe=$(python3 - "$CONFIG_FILE" <<'PY' 2>/dev/null
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
nodes = d.get("Nodes") or []
if nodes:
    n = nodes[0]
    print(f"{n.get('NodeID','')}|{n.get('NodeType','')}|{n.get('ApiKey','')}")
PY
)
    IFS='|' read -r p_id p_type p_key <<< "$probe"
    if [[ -n "$p_id" && -n "$p_type" && -n "$p_key" ]]; then
        http_code=$(curl -sS -o /dev/null -w "%{http_code}" --connect-timeout 8 --max-time 12 \
            "${NEW_HOST}/api/v1/server/UniProxy/config?node_id=${p_id}&node_type=${p_type}&token=${p_key}" 2>/dev/null || echo "000")
        if [[ "$http_code" == "200" || "$http_code" == "304" ]]; then
            echo -e "${green}接口连通测试通过 (HTTP ${http_code})${plain}"
        else
            echo -e "${yellow}接口测试返回 HTTP ${http_code}（若非 UniProxy 协议可忽略，否则请检查地址/密钥或证书）${plain}"
        fi
    fi
fi

# 重启 V2bX 并检查状态（若旧版 sing-box 不兼容 DoH 则自动回退 DNS）
echo -e "${yellow}正在重启 V2bX...${plain}"
restart_v2bx
sleep 3

if ! is_v2bx_running && [[ -s "${SING_ORIGIN}.bak" ]]; then
    echo -e "${yellow}检测到 V2bX 重启异常，尝试回退 sing_origin.json DNS 配置后重试...${plain}"
    cp -af "${SING_ORIGIN}.bak" "$SING_ORIGIN"
    restart_v2bx
    sleep 3
fi

if is_v2bx_running; then
    echo -e "${green}修改完成！V2bX 已成功重启并运行正常${plain}"
    echo -e "${green}当前面板 API 地址：${NEW_HOST}${plain}"
else
    echo -e "${red}V2bX 重启后未处于运行状态，请执行 V2bX log 查看详细日志（旧配置备份在 ${CONFIG_FILE}.bak）${plain}"
    exit 1
fi
