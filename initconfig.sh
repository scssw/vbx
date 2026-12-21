#!/bin/bash
# 一键配置

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

# 检查系统是否有 IPv6 地址
check_ipv6_support() {
    if ip -6 addr | grep -q "inet6"; then
        echo "1"  # 支持 IPv6
    else
        echo "0"  # 不支持 IPv6
    fi
}

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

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

register_saved_cert() {
    local mode="$1"
    local domain="$2"
    local cert_file="$3"
    local key_file="$4"
    local cert_json="$5"
    [[ -z "$mode" || "${mode,,}" == "none" || -z "$cert_json" ]] && return 0

    local i
    for i in "${!SAVED_CERT_JSONS[@]}"; do
        if [[ "${SAVED_CERT_MODES[$i]}" == "$mode" && "${SAVED_CERT_DOMAINS[$i]}" == "$domain" && "${SAVED_CERT_FILES[$i]}" == "$cert_file" && "${SAVED_CERT_KEY_FILES[$i]}" == "$key_file" && "${SAVED_CERT_JSONS[$i]}" == "$cert_json" ]]; then
            return 0
        fi
    done

    SAVED_CERT_MODES+=("$mode")
    SAVED_CERT_DOMAINS+=("$domain")
    SAVED_CERT_FILES+=("$cert_file")
    SAVED_CERT_KEY_FILES+=("$key_file")
    SAVED_CERT_JSONS+=("$cert_json")

    if [[ -z "$saved_cert_domain" && -n "$domain" && "$domain" != "example.com" ]]; then
        saved_cert_domain="$domain"
    fi
    if [[ -z "$saved_cert_file" && -n "$cert_file" ]]; then
        saved_cert_file="$cert_file"
    fi
    if [[ -z "$saved_key_file" && -n "$key_file" ]]; then
        saved_key_file="$key_file"
    fi
    if [[ "$cert_file" == "/etc/V2bX/fullchain.cer" && -n "$domain" && "$domain" != "example.com" && -z "$DEFAULT_CERTFILE_DOMAIN" ]]; then
        DEFAULT_CERTFILE_DOMAIN="$domain"
    fi
}

format_cert_config_block() {
    local compact_json="$1"
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$compact_json" <<'PY' 2>/dev/null
import json, sys
obj = json.loads(sys.argv[1])
text = json.dumps(obj, indent=4, ensure_ascii=False)
lines = text.splitlines()
out = [lines[0]] + [("            " + l) for l in lines[1:]]
print("\n".join(out))
PY
        return 0
    elif command -v jq >/dev/null 2>&1; then
        printf '%s' "$compact_json" | jq --indent 4 '.' 2>/dev/null | awk 'NR==1{print; next}{print "            " $0}'
        return 0
    fi
    printf '%s' "$compact_json"
}

configure_dns_cert_params() {
    cert_provider="${saved_dns_provider:-cloudflare}"
    cert_email="v2bx@github.com"
    dns_env_block='                    "EnvName": "env1"'
    dns_configured=false

    read -rp "请输入DNS服务商 (直接回车默认 ${cert_provider}，如 cloudflare/alidns/dnspod): " input_provider
    input_provider=$(trim_whitespace "$input_provider")
    [[ -n "$input_provider" ]] && cert_provider="$input_provider"
    saved_dns_provider="$cert_provider"

    if [[ "${cert_provider,,}" == "cloudflare" ]]; then
        cert_provider="cloudflare"
        echo -e "${yellow}提示：直接粘贴 Cloudflare API Token 即可（兼容 CLOUDFLARE_DNS_API_TOKEN=xxx / CF_API_TOKEN=xxx，或「邮箱 GlobalKey」）${plain}"
        local dns_api_input=""
        if [[ -n "$saved_cf_token" ]]; then
            read -rp "请输入 Cloudflare API Token (直接回车复用已有Token): " dns_api_input
        elif [[ -n "$saved_cf_email" && -n "$saved_cf_api_key" ]]; then
            read -rp "请输入 Cloudflare API Token 或「邮箱 GlobalKey」(直接回车复用已有配置): " dns_api_input
        else
            read -rp "请输入 Cloudflare API Token (或「邮箱 GlobalKey」): " dns_api_input
        fi
        dns_api_input=$(trim_whitespace "$dns_api_input")

        if [[ -z "$dns_api_input" ]]; then
            if [[ -n "$saved_cf_token" ]]; then
                dns_env_block="                    \"CLOUDFLARE_DNS_API_TOKEN\": \"$(json_escape "$saved_cf_token")\""
                dns_configured=true
                echo -e "${green}已复用已有 Cloudflare API Token${plain}"
            elif [[ -n "$saved_cf_email" && -n "$saved_cf_api_key" ]]; then
                cert_email="$saved_cf_email"
                dns_env_block=$(printf '                    "CLOUDFLARE_EMAIL": "%s",\n                    "CLOUDFLARE_API_KEY": "%s"' "$(json_escape "$saved_cf_email")" "$(json_escape "$saved_cf_api_key")")
                dns_configured=true
                echo -e "${green}已复用已有 Cloudflare Email + API Key${plain}"
            fi
        elif [[ "$dns_api_input" =~ ^([Cc][Ll][Oo][Uu][Dd][Ff][Ll][Aa][Rr][Ee]_[Dd][Nn][Ss]_[Aa][Pp][Ii]_[Tt][Oo][Kk][Ee][Nn]|[Cc][Ff]_[Dd][Nn][Ss]_[Aa][Pp][Ii]_[Tt][Oo][Kk][Ee][Nn]|[Cc][Ff]_[Aa][Pp][Ii]_[Tt][Oo][Kk][Ee][Nn]|[Cc][Ff]_[Tt][Oo][Kk][Ee][Nn]|[Aa][Pp][Ii]_[Tt][Oo][Kk][Ee][Nn]|[Tt][Oo][Kk][Ee][Nn])[[:space:]]*=[[:space:]]*(.+)$ ]]; then
            local token_val
            token_val=$(trim_whitespace "${BASH_REMATCH[2]}")
            token_val="${token_val%\"}"
            token_val="${token_val#\"}"
            saved_cf_token="$token_val"
            dns_env_block="                    \"CLOUDFLARE_DNS_API_TOKEN\": \"$(json_escape "$token_val")\""
            dns_configured=true
            echo -e "${green}已自动识别并写入 CLOUDFLARE_DNS_API_TOKEN${plain}"
        elif [[ "$dns_api_input" =~ ^([^[:space:],|，]+@[^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
            local cf_email cf_key
            cf_email=$(trim_whitespace "${BASH_REMATCH[1]}")
            cf_key=$(trim_whitespace "${BASH_REMATCH[2]}")
            saved_cf_email="$cf_email"
            saved_cf_api_key="$cf_key"
            cert_email="$cf_email"
            dns_env_block=$(printf '                    "CLOUDFLARE_EMAIL": "%s",\n                    "CLOUDFLARE_API_KEY": "%s"' "$(json_escape "$cf_email")" "$(json_escape "$cf_key")")
            dns_configured=true
            echo -e "${green}已自动拆分并写入 CLOUDFLARE_EMAIL 与 CLOUDFLARE_API_KEY${plain}"
        elif [[ "$dns_api_input" == *"="* ]]; then
            local pairs=() item k v
            for item in $dns_api_input; do
                if [[ "$item" == *"="* ]]; then
                    k="${item%%=*}"
                    v="${item#*=}"
                    [[ "${k^^}" == "CF_API_TOKEN" || "${k^^}" == "CF_TOKEN" ]] && k="CLOUDFLARE_DNS_API_TOKEN"
                    pairs+=("                    \"$(json_escape "$k")\": \"$(json_escape "$v")\"")
                fi
            done
            if [[ ${#pairs[@]} -gt 0 ]]; then
                dns_env_block=$(local joined=""; local idx; for idx in "${!pairs[@]}"; do [[ $idx -gt 0 ]] && joined+=","$'\n'; joined+="${pairs[$idx]}"; done; printf '%s' "$joined")
                dns_configured=true
                echo -e "${green}已写入 Cloudflare DNS 环境变量${plain}"
            fi
        else
            saved_cf_token="$dns_api_input"
            dns_env_block="                    \"CLOUDFLARE_DNS_API_TOKEN\": \"$(json_escape "$dns_api_input")\""
            dns_configured=true
            echo -e "${green}已写入 CLOUDFLARE_DNS_API_TOKEN${plain}"
        fi
    else
        echo -e "${yellow}提示：请输入 ${cert_provider} 的环境变量，格式 KEY=VALUE，多个参数可用空格分隔${plain}"
        read -rp "请输入DNS API参数: " dns_api_input
        dns_api_input=$(trim_whitespace "$dns_api_input")
        if [[ -n "$dns_api_input" ]]; then
            local pairs=() item k v
            for item in $dns_api_input; do
                if [[ "$item" == *"="* ]]; then
                    k="${item%%=*}"
                    v="${item#*=}"
                    pairs+=("                    \"$(json_escape "$k")\": \"$(json_escape "$v")\"")
                fi
            done
            if [[ ${#pairs[@]} -gt 0 ]]; then
                dns_env_block=$(local joined=""; local idx; for idx in "${!pairs[@]}"; do [[ $idx -gt 0 ]] && joined+=","$'\n'; joined+="${pairs[$idx]}"; done; printf '%s' "$joined")
                dns_configured=true
                echo -e "${green}已写入 ${cert_provider} DNS 环境变量${plain}"
            fi
        fi
    fi
}

configure_node_cert() {
    local is_reality="$1"
    local is_tls="$2"

    certmode="none"
    certdomain="example.com"
    certfile="/etc/V2bX/fullchain.cer"
    keyfile="/etc/V2bX/cert.key"
    cert_email="v2bx@github.com"
    cert_provider="cloudflare"
    dns_env_block='                    "EnvName": "env1"'
    dns_configured=false
    cert_config_block=""

    if [[ "$is_reality" == "y" || "$is_reality" == "Y" || ( "$is_tls" != "y" && "$is_tls" != "Y" ) ]]; then
        cert_config_block=$(cat <<EOF
{
                "CertMode": "none",
                "RejectUnknownSni": false,
                "CertDomain": "example.com",
                "CertFile": "/etc/V2bX/fullchain.cer",
                "KeyFile": "/etc/V2bX/cert.key",
                "Email": "v2bx@github.com",
                "Provider": "cloudflare",
                "DNSEnv": {
                    "EnvName": "env1"
                }
            }
EOF
)
        return 0
    fi

    if [[ ${#SAVED_CERT_JSONS[@]} -eq 1 ]]; then
        echo -e "${yellow}检测到已有证书配置：${plain}"
        echo -e "  模式: ${green}${SAVED_CERT_MODES[0]}${plain} | 域名: ${green}${SAVED_CERT_DOMAINS[0]}${plain} | 证书: ${green}${SAVED_CERT_FILES[0]}${plain}"
        read -rp "是否直接复用该证书配置？(y/n，默认y): " reuse_cert
        reuse_cert=$(trim_whitespace "$reuse_cert")
        if [[ -z "$reuse_cert" || "$reuse_cert" == "y" || "$reuse_cert" == "Y" ]]; then
            certmode="${SAVED_CERT_MODES[0]}"
            certdomain="${SAVED_CERT_DOMAINS[0]}"
            certfile="${SAVED_CERT_FILES[0]}"
            keyfile="${SAVED_CERT_KEY_FILES[0]}"
            cert_config_block=$(format_cert_config_block "${SAVED_CERT_JSONS[0]}")
            echo -e "${green}已复用已有证书配置 (${certmode} / ${certdomain})${plain}"
            return 0
        fi
    elif [[ ${#SAVED_CERT_JSONS[@]} -gt 1 ]]; then
        echo -e "${yellow}检测到已有的多个证书配置：${plain}"
        local idx
        for idx in "${!SAVED_CERT_JSONS[@]}"; do
            echo -e "  ${green}$((idx + 1)).${plain} 模式: ${SAVED_CERT_MODES[$idx]} | 域名: ${SAVED_CERT_DOMAINS[$idx]} | 证书: ${SAVED_CERT_FILES[$idx]}"
        done
        echo -e "  ${green}0.${plain} 手动配置新证书"
        while true; do
            read -rp "请选择要复用的证书 [默认1]: " cert_choice
            cert_choice=$(trim_whitespace "$cert_choice")
            [[ -z "$cert_choice" ]] && cert_choice="1"
            if [[ "$cert_choice" == "0" ]]; then
                break
            elif [[ "$cert_choice" =~ ^[0-9]+$ ]] && [[ "$cert_choice" -ge 1 && "$cert_choice" -le ${#SAVED_CERT_JSONS[@]} ]]; then
                local ci=$((cert_choice - 1))
                certmode="${SAVED_CERT_MODES[$ci]}"
                certdomain="${SAVED_CERT_DOMAINS[$ci]}"
                certfile="${SAVED_CERT_FILES[$ci]}"
                keyfile="${SAVED_CERT_KEY_FILES[$ci]}"
                cert_config_block=$(format_cert_config_block "${SAVED_CERT_JSONS[$ci]}")
                echo -e "${green}已复用已有证书配置 (${certmode} / ${certdomain})${plain}"
                return 0
            else
                echo -e "${red}无效选择，请输入 0-${#SAVED_CERT_JSONS[@]}${plain}"
            fi
        done
    fi

    echo -e "${yellow}请选择证书申请模式：${plain}"
    echo -e "${green}1. http模式自动申请，节点域名已正确解析${plain}"
    echo -e "${green}2. dns模式自动申请，需填入正确域名服务商API参数${plain}"
    echo -e "${green}3. self模式，自签证书${plain}"
    echo -e "${green}4. file模式，使用已有证书文件${plain}"
    while true; do
        read -rp "请输入 [1-4]: " certmode_choice
        certmode_choice=$(trim_whitespace "$certmode_choice")
        case "$certmode_choice" in
            1 ) certmode="http"; break ;;
            2 ) certmode="dns"; break ;;
            3 ) certmode="self"; break ;;
            4 ) certmode="file"; break ;;
            * ) echo -e "${red}无效的选择，请输入 1-4。${plain}" ;;
        esac
    done

    if [[ -n "$saved_cert_domain" && "$saved_cert_domain" != "example.com" ]]; then
        read -rp "请输入节点证书域名 (直接回车默认 ${saved_cert_domain}): " input_domain
        input_domain=$(trim_whitespace "$input_domain")
        certdomain="${input_domain:-$saved_cert_domain}"
    else
        read -rp "请输入节点证书域名(example.com)：" input_domain
        input_domain=$(trim_whitespace "$input_domain")
        certdomain="${input_domain:-example.com}"
    fi

    if [[ "$certmode" == "file" ]]; then
        local def_cf="${saved_cert_file:-/etc/V2bX/fullchain.cer}"
        local def_kf="${saved_key_file:-/etc/V2bX/cert.key}"
        read -rp "请输入证书文件路径 (直接回车默认 ${def_cf}): " input_cf
        input_cf=$(trim_whitespace "$input_cf")
        certfile="${input_cf:-$def_cf}"
        read -rp "请输入私钥文件路径 (直接回车默认 ${def_kf}): " input_kf
        input_kf=$(trim_whitespace "$input_kf")
        keyfile="${input_kf:-$def_kf}"
    else
        local matched_idx=-1 i
        for i in "${!SAVED_CERT_DOMAINS[@]}"; do
            if [[ "${SAVED_CERT_DOMAINS[$i]}" == "$certdomain" && -n "${SAVED_CERT_FILES[$i]}" && -n "${SAVED_CERT_KEY_FILES[$i]}" ]]; then
                matched_idx=$i
                break
            fi
        done
        if [[ $matched_idx -ge 0 ]]; then
            certfile="${SAVED_CERT_FILES[$matched_idx]}"
            keyfile="${SAVED_CERT_KEY_FILES[$matched_idx]}"
        elif [[ -n "$DEFAULT_CERTFILE_DOMAIN" && "$DEFAULT_CERTFILE_DOMAIN" != "$certdomain" && "$certdomain" != "example.com" ]]; then
            local safe_dom="${certdomain//\*/wildcard}"
            safe_dom="${safe_dom//\//_}"
            certfile="/etc/V2bX/${safe_dom}.cer"
            keyfile="/etc/V2bX/${safe_dom}.key"
            echo -e "${yellow}检测到默认证书路径已被 ${DEFAULT_CERTFILE_DOMAIN} 使用，已为 ${certdomain} 分配独立证书路径：${certfile}${plain}"
        fi
    fi

    if [[ "$certmode" == "dns" ]]; then
        configure_dns_cert_params
        if [[ "$dns_configured" != true ]]; then
            echo -e "${red}未填写 DNS API 凭据，请手动修改配置文件后重启V2bX！${plain}"
        fi
    elif [[ "$certmode" == "file" ]]; then
        if [[ ! -s "$certfile" || ! -s "$keyfile" ]]; then
            echo -e "${yellow}提示：当前证书文件 ${certfile} 或私钥 ${keyfile} 尚不存在，请确保重启前已放置好证书文件${plain}"
        fi
    elif [[ "$certmode" != "http" && "$certmode" != "self" ]]; then
        echo -e "${red}请手动修改配置文件后重启V2bX！${plain}"
    fi

    cert_config_block=$(cat <<EOF
{
                "CertMode": "$(json_escape "$certmode")",
                "RejectUnknownSni": false,
                "CertDomain": "$(json_escape "$certdomain")",
                "CertFile": "$(json_escape "$certfile")",
                "KeyFile": "$(json_escape "$keyfile")",
                "Email": "$(json_escape "$cert_email")",
                "Provider": "$(json_escape "$cert_provider")",
                "DNSEnv": {
${dns_env_block}
                }
            }
EOF
)

    local compact_new_cert
    if command -v python3 >/dev/null 2>&1; then
        compact_new_cert=$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.stdin.read()), ensure_ascii=False, separators=(",",":")))' <<< "$cert_config_block" 2>/dev/null)
    elif command -v jq >/dev/null 2>&1; then
        compact_new_cert=$(jq -c '.' <<< "$cert_config_block" 2>/dev/null)
    else
        compact_new_cert=$(printf '%s' "$cert_config_block" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g')
    fi
    [[ -n "$compact_new_cert" ]] && register_saved_cert "$certmode" "$certdomain" "$certfile" "$keyfile" "$compact_new_cert"
}

add_node_config() {
    while true; do
        echo -e "${green}请选择节点核心类型：${plain}"
        echo -e "${green}1. xray${plain}"
        echo -e "${green}2. singbox${plain}"
        echo -e "${green}3. hysteria2${plain}"
        read -rp "请输入：" core_type
        core_type=$(trim_whitespace "$core_type")
        if [ "$core_type" == "1" ]; then
            core="xray"
            core_xray=true
            break
        elif [ "$core_type" == "2" ]; then
            core="sing"
            core_sing=true
            break
        elif [ "$core_type" == "3" ]; then
            core="hysteria2"
            core_hysteria2=true
            break
        else
            echo -e "${red}无效的选择，请输入 1、2 或 3。${plain}"
        fi
    done
    while true; do
        read -rp "请输入节点Node ID：" NodeID
        NodeID=$(trim_whitespace "$NodeID")
        # 判断NodeID是否为正整数
        if [[ "$NodeID" =~ ^[0-9]+$ ]]; then
            break  # 输入正确，退出循环
        else
            echo "错误：请输入正确的数字作为Node ID。"
        fi
    done

    if [ "$core" == "hysteria2" ]; then
        NodeType="hysteria2"
        echo -e "${green}hysteria2 核心自动使用 hysteria2 协议${plain}"
    else
        echo -e "${yellow}请选择节点传输协议：${plain}"
        echo -e "${green}1. Shadowsocks${plain}"
        echo -e "${green}2. Vless${plain}"
        echo -e "${green}3. Vmess${plain}"
        if [ "$core" == "sing" ]; then
            echo -e "${green}4. Hysteria${plain}"
            echo -e "${green}5. Hysteria2${plain}"
        fi
        echo -e "${green}6. Trojan${plain}"
        if [ "$core" == "sing" ]; then
            echo -e "${green}7. Tuic${plain}"
            echo -e "${green}8. AnyTLS${plain}"
        fi
        read -rp "请输入：" NodeType
        NodeType=$(trim_whitespace "$NodeType")
        case "$NodeType" in
            1 ) NodeType="shadowsocks" ;;
            2 ) NodeType="vless" ;;
            3 ) NodeType="vmess" ;;
            4 ) NodeType="hysteria" ;;
            5 ) NodeType="hysteria2" ;;
            6 ) NodeType="trojan" ;;
            7 ) NodeType="tuic" ;;
            8 ) NodeType="anytls" ;;
            * ) NodeType="shadowsocks" ;;
        esac
    fi
    fastopen=true
    isreality=""
    istls=""
    if [ "$NodeType" == "vless" ]; then
        read -rp "请选择是否为reality节点？(y/n): " isreality
    elif [ "$NodeType" == "hysteria" ] || [ "$NodeType" == "hysteria2" ] || [ "$NodeType" == "tuic" ] || [ "$NodeType" == "anytls" ]; then
        fastopen=false
        istls="y"
    fi

    if [[ "$isreality" != "y" && "$isreality" != "Y" && "$istls" != "y" ]]; then
        read -rp "请选择是否进行TLS配置？(y/n): " istls
    fi

    configure_node_cert "$isreality" "$istls"

    ipv6_support=$(check_ipv6_support)
    listen_ip="0.0.0.0"
    if [ "$ipv6_support" -eq 1 ]; then
        listen_ip="::"
    fi

    local esc_host esc_key
    esc_host=$(json_escape "$ApiHost")
    esc_key=$(json_escape "$ApiKey")

    node_config=""
    if [ "$core_type" == "1" ]; then
        node_config=$(cat <<EOF
{
            "Core": "$core",
            "ApiHost": "$esc_host",
            "ApiKey": "$esc_key",
            "NodeID": $NodeID,
            "NodeType": "$NodeType",
            "Timeout": 30,
            "ListenIP": "0.0.0.0",
            "SendIP": "0.0.0.0",
            "DeviceOnlineMinTraffic": 200,
            "MinReportTraffic": 0,
            "EnableProxyProtocol": false,
            "EnableUot": true,
            "EnableTFO": true,
            "DNSType": "UseIPv4",
            "CertConfig": ${cert_config_block}
        },
EOF
)
    elif [ "$core_type" == "2" ]; then
        node_config=$(cat <<EOF
{
            "Core": "$core",
            "ApiHost": "$esc_host",
            "ApiKey": "$esc_key",
            "NodeID": $NodeID,
            "NodeType": "$NodeType",
            "Timeout": 30,
            "ListenIP": "$listen_ip",
            "SendIP": "0.0.0.0",
            "DeviceOnlineMinTraffic": 200,
            "MinReportTraffic": 0,
            "TCPFastOpen": $fastopen,
            "SniffEnabled": true,
            "CertConfig": ${cert_config_block}
        },
EOF
)
    elif [ "$core_type" == "3" ]; then
        node_config=$(cat <<EOF
{
            "Core": "$core",
            "ApiHost": "$esc_host",
            "ApiKey": "$esc_key",
            "NodeID": $NodeID,
            "NodeType": "$NodeType",
            "Hysteria2ConfigPath": "/etc/V2bX/hy2config.yaml",
            "Timeout": 30,
            "ListenIP": "",
            "SendIP": "0.0.0.0",
            "DeviceOnlineMinTraffic": 200,
            "MinReportTraffic": 0,
            "CertConfig": ${cert_config_block}
        },
EOF
)
    fi
    nodes_config+=("$node_config")
}

generate_config_file() {
    echo -e "${yellow}V2bX 配置文件生成向导${plain}"
    echo -e "${red}请阅读以下注意事项：${plain}"
    echo -e "${red}1. 目前该功能正处测试阶段${plain}"
    echo -e "${red}2. 生成的配置文件会保存到 /etc/V2bX/config.json${plain}"
    echo -e "${red}3. 原来的配置文件会保存到 /etc/V2bX/config.json.bak${plain}"
    echo -e "${red}4. 目前仅部分支持TLS${plain}"
    echo -e "${red}5. 使用此功能生成的配置文件会自带审计${plain}"
    echo -e "${green}已自动确认继续...${plain}"
    
    nodes_config=()
    first_node=true
    core_xray=false
    core_sing=false
    core_hysteria2=false
    fixed_api_info=false
    check_api=false
    
    saved_ApiHost=""
    saved_ApiKey=""
    saved_dns_provider="cloudflare"
    saved_cf_token=""
    saved_cf_email=""
    saved_cf_api_key=""
    saved_cert_domain=""
    saved_cert_file=""
    saved_key_file=""
    DEFAULT_CERTFILE_DOMAIN=""
    SAVED_CERT_MODES=()
    SAVED_CERT_DOMAINS=()
    SAVED_CERT_FILES=()
    SAVED_CERT_KEY_FILES=()
    SAVED_CERT_JSONS=()
    if [[ -s "/etc/V2bX/config.json" ]]; then
        saved_ApiHost=$(sed -n 's/.*"ApiHost":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
        saved_ApiKey=$(sed -n 's/.*"ApiKey":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
        local p
        p=$(sed -n 's/.*"Provider":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
        [[ -n "$p" ]] && saved_dns_provider="$p"
        saved_cf_token=$(sed -n 's/.*"CLOUDFLARE_DNS_API_TOKEN":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
        [[ -z "$saved_cf_token" ]] && saved_cf_token=$(sed -n 's/.*"CF_DNS_API_TOKEN":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
        saved_cf_email=$(sed -n 's/.*"CLOUDFLARE_EMAIL":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
        saved_cf_api_key=$(sed -n 's/.*"CLOUDFLARE_API_KEY":[[:space:]]*"\([^"]*\)".*/\1/p' "/etc/V2bX/config.json" | head -n 1)
    fi
    
    while true; do
        if [ "$first_node" = true ]; then
            if [[ -n "${saved_ApiHost}" && -n "${saved_ApiKey}" ]]; then
                read -rp "面板API地址 (回车直接复用 ${saved_ApiHost}): " ApiHost
                [[ -z "${ApiHost}" ]] && ApiHost="${saved_ApiHost}"
                ApiHost=$(normalize_api_host "$ApiHost")
                read -rp "API Key (回车直接复用已有密钥): " ApiKey
                [[ -z "${ApiKey}" ]] && ApiKey="${saved_ApiKey}"
            else
                echo -e "${yellow}提示：建议使用独立隐藏 API 域名或接口地址（支持直接粘贴「地址 密钥」，自动补全 https://）${plain}"
                read -rp "请输入面板API地址和API Key：" api_input
                if [[ "$api_input" =~ ^[[:space:]]*([^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
                    ApiHost=$(normalize_api_host "${BASH_REMATCH[1]}")
                    ApiKey=$(trim_whitespace "${BASH_REMATCH[2]}")
                    echo -e "${green}已自动拆分：站点=${ApiHost} 密钥=${ApiKey}${plain}"
                elif [[ -n "$api_input" ]]; then
                    ApiHost=$(normalize_api_host "$api_input")
                    read -rp "请输入面板对接API Key：" ApiKey
                    ApiKey=$(trim_whitespace "$ApiKey")
                else
                    echo -e "${red}未输入面板API地址，已退出${plain}"
                    return 1
                fi
                read -rp "是否设置固定的面板API地址和API Key？(y/n，默认y): " fixed_api
                [[ -z "$fixed_api" ]] && fixed_api="y"
            fi
            saved_ApiHost="${ApiHost}"
            saved_ApiKey="${ApiKey}"
            if [ "$fixed_api" = "y" ] || [ "$fixed_api" = "Y" ]; then
                fixed_api_info=true
                echo -e "${green}成功固定站点与密钥配置${plain}"
            fi
            first_node=false
            add_node_config
        else
            read -rp "是否继续添加节点配置？(回车继续，输入n或no退出)" continue_adding_node
            if [[ "$continue_adding_node" =~ ^[Nn][Oo]? ]]; then
                break
            elif [ "$fixed_api_info" = false ] && [[ -n "${saved_ApiHost}" && -n "${saved_ApiKey}" ]]; then
                ApiHost="${saved_ApiHost}"
                ApiKey="${saved_ApiKey}"
                echo -e "${green}复用已有机场网址与密钥配置${plain}"
            elif [ "$fixed_api_info" = false ]; then
                echo -e "${yellow}提示：建议使用独立隐藏 API 域名或接口地址（支持直接粘贴「地址 密钥」，自动补全 https://）${plain}"
                read -rp "请输入面板API地址和API Key：" api_input
                if [[ "$api_input" =~ ^[[:space:]]*([^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
                    ApiHost=$(normalize_api_host "${BASH_REMATCH[1]}")
                    ApiKey=$(trim_whitespace "${BASH_REMATCH[2]}")
                    echo -e "${green}已自动拆分：站点=${ApiHost} 密钥=${ApiKey}${plain}"
                elif [[ -n "$api_input" ]]; then
                    ApiHost=$(normalize_api_host "$api_input")
                    read -rp "请输入面板对接API Key：" ApiKey
                    ApiKey=$(trim_whitespace "$ApiKey")
                fi
                saved_ApiHost="${ApiHost}"
                saved_ApiKey="${ApiKey}"
            fi
            add_node_config
        fi
    done

    # 初始化核心配置数组
    cores_config="["

    # 检查并添加xray核心配置
    if [ "$core_xray" = true ]; then
        cores_config+="
    {
        \"Type\": \"xray\",
        \"Log\": {
            \"Level\": \"error\",
            \"ErrorPath\": \"/etc/V2bX/error.log\"
        },
        \"OutboundConfigPath\": \"/etc/V2bX/custom_outbound.json\",
        \"RouteConfigPath\": \"/etc/V2bX/route.json\"
    },"
    fi

    # 检查并添加sing核心配置
    if [ "$core_sing" = true ]; then
        cores_config+="
    {
        \"Type\": \"sing\",
        \"Log\": {
            \"Level\": \"error\",
            \"Timestamp\": true
        },
        \"NTP\": {
            \"Enable\": false,
            \"Server\": \"time.apple.com\",
            \"ServerPort\": 0
        },
        \"OriginalPath\": \"/etc/V2bX/sing_origin.json\"
    },"
    fi

    # 检查并添加hysteria2核心配置
    if [ "$core_hysteria2" = true ]; then
        cores_config+="
    {
        \"Type\": \"hysteria2\",
        \"Log\": {
            \"Level\": \"error\"
        }
    },"
    fi

    # 移除最后一个逗号并关闭数组
    cores_config+="]"
    cores_config=$(echo "$cores_config" | sed 's/},]$/}]/')

    # 切换到配置文件目录
    cd /etc/V2bX
    
    # 备份旧的配置文件
    mv config.json config.json.bak
    nodes_config_str="${nodes_config[*]}"
    formatted_nodes_config="${nodes_config_str%,}"

    # 创建 config.json 文件
    cat <<EOF > /etc/V2bX/config.json
{
    "Log": {
        "Level": "error",
        "Output": ""
    },
    "Cores": $cores_config,
    "Nodes": [$formatted_nodes_config]
}
EOF
    
    # 创建 custom_outbound.json 文件
    cat <<EOF > /etc/V2bX/custom_outbound.json
[
    {
        "tag": "IPv4_out",
        "protocol": "freedom",
        "settings": {
            "domainStrategy": "UseIPv4v6"
        }
    },
    {
        "tag": "IPv6_out",
        "protocol": "freedom",
        "settings": {
            "domainStrategy": "UseIPv6"
        }
    },
    {
        "protocol": "blackhole",
        "tag": "block"
    }
]
EOF
    
    # 自动屏蔽面板 API 域名出站，避免代理流量回连暴露面板域名
    local api_block_host xray_api_block_rule="" sing_api_block_rule=""
    api_block_host=$(extract_host_from_url "${saved_ApiHost:-$ApiHost}")
    if [[ -n "$api_block_host" && ! "$api_block_host" =~ ^[0-9.]+$ && "$api_block_host" != *:* && "$api_block_host" == *.* ]]; then
        xray_api_block_rule="        {
            \"outboundTag\": \"block\",
            \"domain\": [
                \"domain:$(json_escape "$api_block_host")\"
            ]
        },"$'\n'
        sing_api_block_rule="      {
        \"domain_suffix\": [
          \"$(json_escape "$api_block_host")\"
        ],
        \"outbound\": \"block\"
      },"$'\n'
    fi

    # 创建 route.json 文件
    cat <<EOF > /etc/V2bX/route.json
{
    "domainStrategy": "AsIs",
    "rules": [
        {
            "outboundTag": "block",
            "ip": [
                "geoip:private"
            ]
        },
${xray_api_block_rule}        {
            "outboundTag": "block",
            "domain": [
                "regexp:(api|ps|sv|offnavi|newvector|ulog.imap|newloc)(.map|).(baidu|n.shifen).com",
                "regexp:(.+.|^)(360|so).(cn|com)",
                "regexp:(Subject|HELO|SMTP)",
                "regexp:(torrent|.torrent|peer_id=|info_hash|get_peers|find_node|BitTorrent|announce_peer|announce.php?passkey=)",
                "regexp:(^.@)(guerrillamail|guerrillamailblock|sharklasers|grr|pokemail|spam4|bccto|chacuo|027168).(info|biz|com|de|net|org|me|la)",
                "regexp:(.?)(xunlei|sandai|Thunder|XLLiveUD)(.)",
                "regexp:(..||)(dafahao|mingjinglive|botanwang|minghui|dongtaiwang|falunaz|epochtimes|ntdtv|falundafa|falungong|wujieliulan|zhengjian).(org|com|net)",
                "regexp:(ed2k|.torrent|peer_id=|announce|info_hash|get_peers|find_node|BitTorrent|announce_peer|announce.php?passkey=|magnet:|xunlei|sandai|Thunder|XLLiveUD|bt_key)",
                "regexp:(.+.|^)(360).(cn|com|net)",
                "regexp:(.*.||)(guanjia.qq.com|qqpcmgr|QQPCMGR)",
                "regexp:(.*.||)(rising|kingsoft|duba|xindubawukong|jinshanduba).(com|net|org)",
                "regexp:(.*.||)(netvigator|torproject).(com|cn|net|org)",
                "regexp:(..||)(visa|mycard|gash|beanfun|bank).",
                "regexp:(.*.||)(gov|12377|12315|talk.news.pts.org|creaders|zhuichaguoji|efcc.org|cyberpolice|aboluowang|tuidang|epochtimes|zhengjian|110.qq|mingjingnews|inmediahk|xinsheng|breakgfw|chengmingmag|jinpianwang|qi-gong|mhradio|edoors|renminbao|soundofhope|xizang-zhiye|bannedbook|ntdtv|12321|secretchina|dajiyuan|boxun|chinadigitaltimes|dwnews|huaglad|oneplusnews|epochweekly|cn.rfi).(cn|com|org|net|club|net|fr|tw|hk|eu|info|me)",
                "regexp:(.*.||)(miaozhen|cnzz|talkingdata|umeng).(cn|com)",
                "regexp:(.*.||)(mycard).(com|tw)",
                "regexp:(.*.||)(gash).(com|tw)",
                "regexp:(.bank.)",
                "regexp:(.*.||)(pincong).(rocks)",
                "regexp:(.*.||)(taobao).(com)",
                "regexp:(.*.||)(laomoe|jiyou|ssss|lolicp|vv1234|0z|4321q|868123|ksweb|mm126).(com|cloud|fun|cn|gs|xyz|cc)",
                "regexp:(flows|miaoko).(pages).(dev)"
            ]
        },
        {
            "outboundTag": "block",
            "ip": [
                "127.0.0.1/32",
                "10.0.0.0/8",
                "fc00::/7",
                "fe80::/10",
                "172.16.0.0/12"
            ]
        },
        {
            "outboundTag": "block",
            "protocol": [
                "bittorrent"
            ]
        },
        {
            "outboundTag": "IPv4_out",
            "network": "udp,tcp"
        }
    ]
}
EOF
    ipv6_support=$(check_ipv6_support)
    dnsstrategy="ipv4_only"
    if [ "$ipv6_support" -eq 1 ]; then
        dnsstrategy="prefer_ipv4"
    fi
    # 创建 sing_origin.json 文件
    cat <<EOF > /etc/V2bX/sing_origin.json
{
  "dns": {
    "servers": [
      {
        "tag": "cf",
        "address": "https://1.1.1.1/dns-query"
      }
    ],
    "strategy": "$dnsstrategy"
  },
  "outbounds": [
    {
      "tag": "direct",
      "type": "direct",
      "domain_resolver": {
        "server": "cf",
        "strategy": "$dnsstrategy"
      }
    },
    {
      "type": "block",
      "tag": "block"
    }
  ],
  "route": {
    "rules": [
      {
        "ip_is_private": true,
        "outbound": "block"
      },
${sing_api_block_rule}      {
        "domain_regex": [
            "(api|ps|sv|offnavi|newvector|ulog.imap|newloc)(.map|).(baidu|n.shifen).com",
            "(.+.|^)(360|so).(cn|com)",
            "(Subject|HELO|SMTP)",
            "(torrent|.torrent|peer_id=|info_hash|get_peers|find_node|BitTorrent|announce_peer|announce.php?passkey=)",
            "(^.@)(guerrillamail|guerrillamailblock|sharklasers|grr|pokemail|spam4|bccto|chacuo|027168).(info|biz|com|de|net|org|me|la)",
            "(.?)(xunlei|sandai|Thunder|XLLiveUD)(.)",
            "(..||)(dafahao|mingjinglive|botanwang|minghui|dongtaiwang|falunaz|epochtimes|ntdtv|falundafa|falungong|wujieliulan|zhengjian).(org|com|net)",
            "(ed2k|.torrent|peer_id=|announce|info_hash|get_peers|find_node|BitTorrent|announce_peer|announce.php?passkey=|magnet:|xunlei|sandai|Thunder|XLLiveUD|bt_key)",
            "(.+.|^)(360).(cn|com|net)",
            "(.*.||)(guanjia.qq.com|qqpcmgr|QQPCMGR)",
            "(.*.||)(rising|kingsoft|duba|xindubawukong|jinshanduba).(com|net|org)",
            "(.*.||)(netvigator|torproject).(com|cn|net|org)",
            "(..||)(visa|mycard|gash|beanfun|bank).",
            "(.*.||)(gov|12377|12315|talk.news.pts.org|creaders|zhuichaguoji|efcc.org|cyberpolice|aboluowang|tuidang|epochtimes|zhengjian|110.qq|mingjingnews|inmediahk|xinsheng|breakgfw|chengmingmag|jinpianwang|qi-gong|mhradio|edoors|renminbao|soundofhope|xizang-zhiye|bannedbook|ntdtv|12321|secretchina|dajiyuan|boxun|chinadigitaltimes|dwnews|huaglad|oneplusnews|epochweekly|cn.rfi).(cn|com|org|net|club|net|fr|tw|hk|eu|info|me)",
            "(.*.||)(miaozhen|cnzz|talkingdata|umeng).(cn|com)",
            "(.*.||)(mycard).(com|tw)",
            "(.*.||)(gash).(com|tw)",
            "(.bank.)",
            "(.*.||)(pincong).(rocks)",
            "(.*.||)(taobao).(com)",
            "(.*.||)(laomoe|jiyou|ssss|lolicp|vv1234|0z|4321q|868123|ksweb|mm126).(com|cloud|fun|cn|gs|xyz|cc)",
            "(flows|miaoko).(pages).(dev)"
        ],
        "outbound": "block"
      },
      {
        "outbound": "direct",
        "network": [
          "udp","tcp"
        ]
      }
    ]
  },
  "experimental": {
    "cache_file": {
      "enabled": true
    }
  }
}
EOF

    # 创建 hy2config.yaml 文件           
    cat <<EOF > /etc/V2bX/hy2config.yaml
quic:
  initStreamReceiveWindow: 8388608
  maxStreamReceiveWindow: 8388608
  initConnReceiveWindow: 20971520
  maxConnReceiveWindow: 20971520
  maxIdleTimeout: 30s
  maxIncomingStreams: 1024
  disablePathMTUDiscovery: true
ignoreClientBandwidth: false
disableUDP: false
udpIdleTimeout: 60s
resolver:
  type: system
acl:
  inline:
    - direct(geosite:google)
    - reject(geosite:cn)
    - reject(geoip:cn)
masquerade:
  type: 404
EOF
    echo -e "${green}V2bX 配置文件生成完成,正在重新启动服务${plain}"
    if command -v V2bX >/dev/null 2>&1; then
        V2bX restart
    elif command -v v2bx >/dev/null 2>&1; then
        v2bx restart
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl restart V2bX
    elif command -v service >/dev/null 2>&1; then
        service V2bX restart
    fi
}
