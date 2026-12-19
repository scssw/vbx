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

add_node_config() {
    echo -e "${green}请选择节点核心类型：${plain}"
    echo -e "${green}1. xray${plain}"
    echo -e "${green}2. singbox${plain}"
    echo -e "${green}3. hysteria2${plain}"
    read -rp "请输入：" core_type
    if [ "$core_type" == "1" ]; then
        core="xray"
        core_xray=true
    elif [ "$core_type" == "2" ]; then
        core="sing"
        core_sing=true
    elif [ "$core_type" == "3" ]; then
        core="hysteria2"
        core_hysteria2=true
    else
        echo "无效的选择。请选择 1 2 3。"
        continue
    fi
    while true; do
        read -rp "请输入节点Node ID：" NodeID
        # 判断NodeID是否为正整数
        if [[ "$NodeID" =~ ^[0-9]+$ ]]; then
            break  # 输入正确，退出循环
        else
            echo "错误：请输入正确的数字作为Node ID。"
        fi
    done

    if [ "$core_hysteria2" = true ] && [ "$core_xray" = false ] && [ "$core_sing" = false ]; then
        NodeType="hysteria2"
    else
        echo -e "${yellow}请选择节点传输协议：${plain}"
        echo -e "${green}1. Shadowsocks${plain}"
        echo -e "${green}2. Vless${plain}"
        echo -e "${green}3. Vmess${plain}"
        if [ "$core_sing" == true ]; then
            echo -e "${green}4. Hysteria${plain}"
            echo -e "${green}5. Hysteria2${plain}"
        fi
        if [ "$core_hysteria2" == true ] && [ "$core_sing" = false ]; then
            echo -e "${green}5. Hysteria2${plain}"
        fi
        echo -e "${green}6. Trojan${plain}"  
        if [ "$core_sing" == true ]; then
            echo -e "${green}7. Tuic${plain}"
            echo -e "${green}8. AnyTLS${plain}"
        fi
        read -rp "请输入：" NodeType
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
        read -rp "请选择是否为reality节点？(y/n)" isreality
    elif [ "$NodeType" == "hysteria" ] || [ "$NodeType" == "hysteria2" ] || [ "$NodeType" == "tuic" ] || [ "$NodeType" == "anytls" ]; then
        fastopen=false
        istls="y"
    fi

    if [[ "$isreality" != "y" && "$isreality" != "Y" &&  "$istls" != "y" ]]; then
        read -rp "请选择是否进行TLS配置？(y/n)" istls
    fi

    certmode="none"
    certdomain="example.com"
    cert_email="v2bx@github.com"
    cert_provider="cloudflare"
    dns_env_block='                    "EnvName": "env1"'
    dns_configured=false
    if [[ "$isreality" != "y" && "$isreality" != "Y" && ( "$istls" == "y" || "$istls" == "Y" ) ]]; then
        echo -e "${yellow}请选择证书申请模式：${plain}"
        echo -e "${green}1. http模式自动申请，节点域名已正确解析${plain}"
        echo -e "${green}2. dns模式自动申请，需填入正确域名服务商API参数${plain}"
        echo -e "${green}3. self模式，自签证书或提供已有证书文件${plain}"
        read -rp "请输入：" certmode
        case "$certmode" in
            1 ) certmode="http" ;;
            2 ) certmode="dns" ;;
            3 ) certmode="self" ;;
        esac
        read -rp "请输入节点证书域名(example.com)：" certdomain
        certdomain=$(trim_whitespace "$certdomain")
        if [ "$certmode" == "dns" ]; then
            configure_dns_cert_params
            if [ "$dns_configured" != true ]; then
                echo -e "${red}未填写 DNS API 凭据，请手动修改配置文件后重启V2bX！${plain}"
            fi
        elif [ "$certmode" != "http" ]; then
            echo -e "${red}请手动修改配置文件后重启V2bX！${plain}"
        fi
    fi
    ipv6_support=$(check_ipv6_support)
    listen_ip="0.0.0.0"
    if [ "$ipv6_support" -eq 1 ]; then
        listen_ip="::"
    fi
    node_config=""
    if [ "$core_type" == "1" ]; then 
    node_config=$(cat <<EOF
{
            "Core": "$core",
            "ApiHost": "$ApiHost",
            "ApiKey": "$ApiKey",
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
            "CertConfig": {
                "CertMode": "$certmode",
                "RejectUnknownSni": false,
                "CertDomain": "$certdomain",
                "CertFile": "/etc/V2bX/fullchain.cer",
                "KeyFile": "/etc/V2bX/cert.key",
                "Email": "$cert_email",
                "Provider": "$cert_provider",
                "DNSEnv": {
${dns_env_block}
                }
            }
        },
EOF
)
    elif [ "$core_type" == "2" ]; then
    node_config=$(cat <<EOF
{
            "Core": "$core",
            "ApiHost": "$ApiHost",
            "ApiKey": "$ApiKey",
            "NodeID": $NodeID,
            "NodeType": "$NodeType",
            "Timeout": 30,
            "ListenIP": "$listen_ip",
            "SendIP": "0.0.0.0",
            "DeviceOnlineMinTraffic": 200,
            "MinReportTraffic": 0,
            "TCPFastOpen": $fastopen,
            "SniffEnabled": true,
            "CertConfig": {
                "CertMode": "$certmode",
                "RejectUnknownSni": false,
                "CertDomain": "$certdomain",
                "CertFile": "/etc/V2bX/fullchain.cer",
                "KeyFile": "/etc/V2bX/cert.key",
                "Email": "$cert_email",
                "Provider": "$cert_provider",
                "DNSEnv": {
${dns_env_block}
                }
            }
        },
EOF
)
    elif [ "$core_type" == "3" ]; then
    node_config=$(cat <<EOF
{
            "Core": "$core",
            "ApiHost": "$ApiHost",
            "ApiKey": "$ApiKey",
            "NodeID": $NodeID,
            "NodeType": "$NodeType",
            "Hysteria2ConfigPath": "/etc/V2bX/hy2config.yaml",
            "Timeout": 30,
            "ListenIP": "",
            "SendIP": "0.0.0.0",
            "DeviceOnlineMinTraffic": 200,
            "MinReportTraffic": 0,
            "CertConfig": {
                "CertMode": "$certmode",
                "RejectUnknownSni": false,
                "CertDomain": "$certdomain",
                "CertFile": "/etc/V2bX/fullchain.cer",
                "KeyFile": "/etc/V2bX/cert.key",
                "Email": "$cert_email",
                "Provider": "$cert_provider",
                "DNSEnv": {
${dns_env_block}
                }
            }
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
                read -rp "机场网址 (回车直接复用 ${saved_ApiHost}): " ApiHost
                [[ -z "${ApiHost}" ]] && ApiHost="${saved_ApiHost}"
                read -rp "API Key (回车直接复用已有密钥): " ApiKey
                [[ -z "${ApiKey}" ]] && ApiKey="${saved_ApiKey}"
            else
                echo -e "${yellow}提示：支持直接粘贴「网址 密钥」(可用空格、制表符、逗号或竖线分隔)，也可以分开输入${plain}"
                read -rp "请输入机场网址和API Key：" api_input
                if [[ "$api_input" =~ ^[[:space:]]*([^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
                    ApiHost="${BASH_REMATCH[1]}"
                    ApiKey="${BASH_REMATCH[2]}"
                    ApiHost="$(echo "$ApiHost" | xargs)"
                    ApiKey="$(echo "$ApiKey" | xargs)"
                    echo -e "${green}已自动拆分：站点=${ApiHost} 密钥=${ApiKey}${plain}"
                elif [[ -n "$api_input" ]]; then
                    ApiHost="$(echo "$api_input" | xargs)"
                    read -rp "请输入面板对接API Key：" ApiKey
                    ApiKey="$(echo "$ApiKey" | xargs)"
                else
                    echo -e "${red}未输入机场网址，已退出${plain}"
                    return 1
                fi
                read -rp "是否设置固定的机场网址和API Key？(y/n，默认y): " fixed_api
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
                echo -e "${yellow}提示：支持直接粘贴「网址 密钥」(可用空格、制表符、逗号或竖线分隔)，也可以分开输入${plain}"
                read -rp "请输入机场网址和API Key：" api_input
                if [[ "$api_input" =~ ^[[:space:]]*([^[:space:],|]+)[[:space:],|]+(.+)$ ]]; then
                    ApiHost="${BASH_REMATCH[1]}"
                    ApiKey="${BASH_REMATCH[2]}"
                    ApiHost="$(echo "$ApiHost" | xargs)"
                    ApiKey="$(echo "$ApiKey" | xargs)"
                    echo -e "${green}已自动拆分：站点=${ApiHost} 密钥=${ApiKey}${plain}"
                elif [[ -n "$api_input" ]]; then
                    ApiHost="$(echo "$api_input" | xargs)"
                    read -rp "请输入面板对接API Key：" ApiKey
                    ApiKey="$(echo "$ApiKey" | xargs)"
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
        {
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
        "address": "1.1.1.1"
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
      {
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
  disablePathMTUDiscovery: false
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
