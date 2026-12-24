#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

# check root
[[ $EUID -ne 0 ]] && echo -e "${red}错误: ${plain} 必须使用root用户运行此脚本！\n" && exit 1

# check os
if [[ -f /etc/redhat-release ]]; then
    release="centos"
elif cat /etc/issue | grep -Eqi "alpine"; then
    release="alpine"
elif cat /etc/issue | grep -Eqi "debian"; then
    release="debian"
elif cat /etc/issue | grep -Eqi "ubuntu"; then
    release="ubuntu"
elif cat /etc/issue | grep -Eqi "centos|red hat|redhat|rocky|alma|oracle linux"; then
    release="centos"
elif cat /proc/version | grep -Eqi "debian"; then
    release="debian"
elif cat /proc/version | grep -Eqi "ubuntu"; then
    release="ubuntu"
elif cat /proc/version | grep -Eqi "centos|red hat|redhat|rocky|alma|oracle linux"; then
    release="centos"
elif cat /proc/version | grep -Eqi "arch"; then
    release="arch"
else
    echo -e "${red}未检测到系统版本，请联系脚本作者！${plain}\n" && exit 1
fi

# os version
if [[ -f /etc/os-release ]]; then
    os_version=$(awk -F'[= ."]' '/VERSION_ID/{print $3}' /etc/os-release)
fi
if [[ -z "$os_version" && -f /etc/lsb-release ]]; then
    os_version=$(awk -F'[= ."]+' '/DISTRIB_RELEASE/{print $2}' /etc/lsb-release)
fi

if [[ x"${release}" == x"centos" ]]; then
    if [[ ${os_version} -le 6 ]]; then
        echo -e "${red}请使用 CentOS 7 或更高版本的系统！${plain}\n" && exit 1
    fi
    if [[ ${os_version} -eq 7 ]]; then
        echo -e "${red}注意： CentOS 7 无法使用hysteria1/2协议！${plain}\n"
    fi
elif [[ x"${release}" == x"ubuntu" ]]; then
    if [[ ${os_version} -lt 16 ]]; then
        echo -e "${red}请使用 Ubuntu 16 或更高版本的系统！${plain}\n" && exit 1
    fi
elif [[ x"${release}" == x"debian" ]]; then
    if [[ ${os_version} -lt 8 ]]; then
        echo -e "${red}请使用 Debian 8 或更高版本的系统！${plain}\n" && exit 1
    fi
fi

# 检查系统是否有 IPv6 地址
check_ipv6_support() {
    if ip -6 addr | grep -q "inet6"; then
        echo "1"  # 支持 IPv6
    else
        echo "0"  # 不支持 IPv6
    fi
}

confirm() {
    if [[ $# > 1 ]]; then
        echo && read -rp "$1 [默认$2]: " temp
        if [[ x"${temp}" == x"" ]]; then
            temp=$2
        fi
    else
        read -rp "$1 [y/n]: " temp
    fi
    if [[ x"${temp}" == x"y" || x"${temp}" == x"Y" ]]; then
        return 0
    else
        return 1
    fi
}

confirm_restart() {
    confirm "是否重启V2bX" "y"
    if [[ $? == 0 ]]; then
        restart
    else
        show_menu
    fi
}

before_show_menu() {
    echo && echo -n -e "${yellow}按回车返回主菜单: ${plain}" && read temp
    show_menu
}

install() {
    bash <(curl -Ls https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/install.sh)
    if [[ $? == 0 ]]; then
        if [[ $# == 0 ]]; then
            start
        else
            start 0
        fi
    fi
}

update() {
    if [[ $# == 0 ]]; then
        echo && echo -n -e "输入指定版本(默认最新版): " && read version
    else
        version=$2
    fi
    bash <(curl -Ls https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/install.sh) $version
    if [[ $? == 0 ]]; then
        echo -e "${green}更新完成，已自动重启 V2bX，请使用 V2bX log 查看运行日志${plain}"
        exit
    fi

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

config() {
    echo "V2bX在修改配置后会自动尝试重启"
    vi /etc/V2bX/config.json
    sleep 2
    restart
    check_status
    case $? in
        0)
            echo -e "V2bX状态: ${green}已运行${plain}"
            ;;
        1)
            echo -e "检测到您未启动V2bX或V2bX自动重启失败，是否查看日志？[Y/n]" && echo
            read -e -rp "(默认: y):" yn
            [[ -z ${yn} ]] && yn="y"
            if [[ ${yn} == [Yy] ]]; then
               show_log
            fi
            ;;
        2)
            echo -e "V2bX状态: ${red}未安装${plain}"
    esac
}

uninstall() {
    confirm "确定要卸载 V2bX 吗?" "n"
    if [[ $? != 0 ]]; then
        if [[ $# == 0 ]]; then
            show_menu
        fi
        return 0
    fi
    if [[ x"${release}" == x"alpine" ]]; then
        service V2bX stop
        rc-update del V2bX
        rm /etc/init.d/V2bX -f
    else
        systemctl stop V2bX
        systemctl disable V2bX
        rm /etc/systemd/system/V2bX.service -f
        systemctl daemon-reload
        systemctl reset-failed
    fi
    rm /etc/V2bX/ -rf
    rm /usr/local/V2bX/ -rf

    rm -f /usr/bin/v2bx
    echo ""
    echo -e "卸载成功，如果你想删除管理脚本命令，请运行：${green}rm -f /usr/bin/V2bX /usr/bin/v2bx${plain}"
    echo ""

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

PORT80_CANDIDATE_SERVICES=("sniproxy" "nginx" "caddy" "apache2" "httpd" "haproxy" "traefik" "lighttpd" "openresty" "tengine")
STOPPED_PORT80_SERVICES=()
PORT80_RESTORED=false

get_acme_cert_entries() {
    local cfg="/etc/V2bX/config.json"
    [[ -s "$cfg" ]] || return 0

    if command -v python3 >/dev/null 2>&1; then
        python3 - "$cfg" <<'PY' 2>/dev/null
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        data = json.load(f)
except Exception:
    sys.exit(0)
for node in data.get("Nodes") or []:
    cc = node.get("CertConfig") or {}
    mode = str(cc.get("CertMode", "")).lower()
    if mode in ("http", "dns"):
        domain = str(cc.get("CertDomain", "")).strip()
        cert_file = str(cc.get("CertFile", "")).strip()
        key_file = str(cc.get("KeyFile", "")).strip()
        if cert_file and key_file:
            print(f"{mode}|{domain}|{cert_file}|{key_file}")
PY
        return 0
    fi

    awk '
        /"CertConfig"[[:space:]]*:/ { in_cc=1; mode=""; domain=""; cert=""; key="" }
        in_cc && /"CertMode"[[:space:]]*:/ {
            if (match($0, /"CertMode"[[:space:]]*:[[:space:]]*"([^"]*)"/, m)) mode=tolower(m[1])
        }
        in_cc && /"CertDomain"[[:space:]]*:/ {
            if (match($0, /"CertDomain"[[:space:]]*:[[:space:]]*"([^"]*)"/, m)) domain=m[1]
        }
        in_cc && /"CertFile"[[:space:]]*:/ {
            if (match($0, /"CertFile"[[:space:]]*:[[:space:]]*"([^"]*)"/, m)) cert=m[1]
        }
        in_cc && /"KeyFile"[[:space:]]*:/ {
            if (match($0, /"KeyFile"[[:space:]]*:[[:space:]]*"([^"]*)"/, m)) key=m[1]
        }
        in_cc && /}/ {
            if ((mode == "http" || mode == "dns") && cert != "" && key != "") {
                print mode "|" domain "|" cert "|" key
            }
            in_cc=0
        }
    ' "$cfg" 2>/dev/null
}

get_http_cert_entries() {
    get_acme_cert_entries | awk -F'|' '$1 == "http" {print $2 "|" $3 "|" $4}'
}

cert_matches_domain() {
    local domain="$1"
    local cert_file="$2"
    [[ -z "$domain" || "$domain" == "example.com" ]] && return 0
    command -v openssl >/dev/null 2>&1 || return 0
    local escaped_domain="${domain//./\\.}"
    openssl x509 -noout -text -in "$cert_file" 2>/dev/null | grep -Eqi "(DNS:${escaped_domain}|CN[[:space:]]*=[[:space:]]*${escaped_domain})([^a-zA-Z0-9.-]|$)"
}

cert_entry_ready() {
    local domain="$1"
    local cert_file="$2"
    local key_file="$3"

    [[ -s "$cert_file" && -s "$key_file" ]] || return 1

    if command -v openssl >/dev/null 2>&1; then
        # 证书有效期不足 30 天则视为需要续签
        openssl x509 -checkend 2592000 -noout -in "$cert_file" >/dev/null 2>&1 || return 1
        cert_matches_domain "$domain" "$cert_file" || return 1
    fi
    return 0
}

cleanup_mismatched_http_certs() {
    local entries
    entries=$(get_acme_cert_entries)
    [[ -n "$entries" ]] || return 0

    local mode domain cert_file key_file
    while IFS='|' read -r mode domain cert_file key_file; do
        [[ -z "$cert_file" || ! -s "$cert_file" ]] && continue
        if ! cert_matches_domain "$domain" "$cert_file"; then
            echo -e "${yellow}检测到旧证书 ${cert_file} 与目标域名 ${domain} 不匹配，已备份并清理以便重新申请${plain}"
            mv -f "$cert_file" "${cert_file}.bak" 2>/dev/null || rm -f "$cert_file"
            [[ -e "$key_file" ]] && { mv -f "$key_file" "${key_file}.bak" 2>/dev/null || rm -f "$key_file"; }
        fi
    done <<< "$entries"
}

need_http_cert_acquire() {
    local entries
    entries=$(get_http_cert_entries)
    [[ -n "$entries" ]] || return 1

    local line domain cert_file key_file
    while IFS='|' read -r domain cert_file key_file; do
        [[ -z "$cert_file" ]] && continue
        if ! cert_entry_ready "$domain" "$cert_file" "$key_file"; then
            return 0
        fi
    done <<< "$entries"
    return 1
}

is_port80_in_use() {
    if command -v ss >/dev/null 2>&1; then
        ss -H -tln 'sport = :80' 2>/dev/null | grep -q .
        return $?
    elif command -v netstat >/dev/null 2>&1; then
        netstat -tln 2>/dev/null | awk '$4 ~ /:80$/ {found=1} END {exit !found}'
        return $?
    elif command -v lsof >/dev/null 2>&1; then
        lsof -nP -iTCP:80 -sTCP:LISTEN >/dev/null 2>&1
        return $?
    fi
    return 1
}

get_port80_pids() {
    if command -v ss >/dev/null 2>&1; then
        ss -H -tlnp 'sport = :80' 2>/dev/null | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u
    elif command -v lsof >/dev/null 2>&1; then
        lsof -t -nP -iTCP:80 -sTCP:LISTEN 2>/dev/null | sort -u
    elif command -v netstat >/dev/null 2>&1; then
        netstat -tlnp 2>/dev/null | awk '$4 ~ /:80$/ {split($7,a,"/"); if(a[1] ~ /^[0-9]+$/) print a[1]}' | sort -u
    fi
}

service_is_active() {
    local svc="$1"
    if [[ x"${release}" == x"alpine" ]]; then
        if command -v rc-service >/dev/null 2>&1; then
            rc-service "$svc" status >/dev/null 2>&1
        else
            service "$svc" status >/dev/null 2>&1
        fi
    else
        systemctl is-active --quiet "$svc" 2>/dev/null
    fi
}

service_stop_unit() {
    local svc="$1"
    if [[ x"${release}" == x"alpine" ]]; then
        if command -v rc-service >/dev/null 2>&1; then
            rc-service "$svc" stop >/dev/null 2>&1
        else
            service "$svc" stop >/dev/null 2>&1
        fi
    else
        systemctl stop "$svc" >/dev/null 2>&1
    fi
}

service_start_unit() {
    local svc="$1"
    if [[ x"${release}" == x"alpine" ]]; then
        if command -v rc-service >/dev/null 2>&1; then
            rc-service "$svc" start >/dev/null 2>&1
        else
            service "$svc" start >/dev/null 2>&1
        fi
    else
        systemctl start "$svc" >/dev/null 2>&1
    fi
}

array_contains() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        [[ "$item" == "$needle" ]] && return 0
    done
    return 1
}

restore_port80_services() {
    [[ "$PORT80_RESTORED" == "true" ]] && return 0
    [[ ${#STOPPED_PORT80_SERVICES[@]} -eq 0 ]] && return 0
    PORT80_RESTORED=true

    local svc
    for svc in "${STOPPED_PORT80_SERVICES[@]}"; do
        echo -e "${yellow}正在自动恢复服务: ${svc}...${plain}"
        service_start_unit "$svc"
        sleep 1
        if service_is_active "$svc"; then
            echo -e "${green}已恢复服务: ${svc}${plain}"
        else
            echo -e "${red}恢复服务 ${svc} 失败，请手动检查服务状态${plain}"
        fi
    done
    STOPPED_PORT80_SERVICES=()
    trap - EXIT INT TERM
}

pause_port80_services() {
    STOPPED_PORT80_SERVICES=()
    PORT80_RESTORED=false

    if ! is_port80_in_use; then
        echo -e "${green}80 端口空闲，开始申请证书...${plain}"
        return 0
    fi

    # 优先识别实际占用 80 端口的 systemd 服务
    if [[ x"${release}" != x"alpine" ]] && command -v systemctl >/dev/null 2>&1; then
        local pid unit comm
        for pid in $(get_port80_pids); do
            comm=$(cat "/proc/${pid}/comm" 2>/dev/null)
            [[ "$comm" == "V2bX" ]] && continue
            unit=$(systemctl status "$pid" 2>/dev/null | awk 'NR==1 {for(i=1;i<=NF;i++) if($i ~ /\.service$/){print $i; exit}}')
            if [[ -z "$unit" && -r "/proc/${pid}/cgroup" ]]; then
                unit=$(grep -oE '[^/]+\.service$' "/proc/${pid}/cgroup" | head -n 1)
            fi
            unit="${unit%.service}"
            if [[ -n "$unit" && "$unit" != "V2bX" ]] && ! array_contains "$unit" "${STOPPED_PORT80_SERVICES[@]}"; then
                if service_is_active "$unit"; then
                    echo -e "${yellow}检测到 80 端口被 ${unit} 占用，正在临时暂停以申请证书...${plain}"
                    service_stop_unit "$unit"
                    STOPPED_PORT80_SERVICES+=("$unit")
                fi
            fi
        done
    fi

    # 兜底检查常见 80 端口服务（sniproxy / nginx / caddy 等）
    sleep 1
    if is_port80_in_use; then
        local svc
        for svc in "${PORT80_CANDIDATE_SERVICES[@]}"; do
            if ! array_contains "$svc" "${STOPPED_PORT80_SERVICES[@]}" && service_is_active "$svc"; then
                echo -e "${yellow}检测到 ${svc} 正在运行，正在临时暂停以释放 80 端口...${plain}"
                service_stop_unit "$svc"
                STOPPED_PORT80_SERVICES+=("$svc")
                sleep 1
                if ! is_port80_in_use; then
                    break
                fi
            fi
        done
    fi

    if [[ ${#STOPPED_PORT80_SERVICES[@]} -gt 0 ]]; then
        trap restore_port80_services EXIT INT TERM
    fi

    local i
    for i in 1 2 3 4 5; do
        is_port80_in_use || break
        sleep 1
    done

    if is_port80_in_use; then
        echo -e "${red}警告：80 端口仍被以下进程占用，证书申请可能失败：${plain}"
        if command -v ss >/dev/null 2>&1; then
            ss -tlnp 'sport = :80' 2>/dev/null
        elif command -v lsof >/dev/null 2>&1; then
            lsof -nP -iTCP:80 -sTCP:LISTEN 2>/dev/null
        fi
    else
        echo -e "${green}80 端口已释放，开始申请证书...${plain}"
    fi
}

wait_for_http_certs() {
    local since_time="$1"
    local max_wait=45
    local i logs

    echo -e "${yellow}正在等待 V2bX 完成 HTTP 证书申请（最多 ${max_wait} 秒）...${plain}"
    for ((i=1; i<=max_wait; i++)); do
        if ! need_http_cert_acquire; then
            # 等待 V2bX 释放临时 80 端口监听
            local w
            for w in 1 2 3; do
                is_port80_in_use || break
                sleep 1
            done
            echo -e "${green}V2bX 证书申请成功！${plain}"
            return 0
        fi

        if [[ x"${release}" != x"alpine" && $i -ge 3 ]] && command -v journalctl >/dev/null 2>&1; then
            logs=$(journalctl -u V2bX --since "$since_time" --no-pager 2>/dev/null)
            if echo "$logs" | grep -Eqi "rateLimited|acme: error: 429"; then
                echo -e "${red}证书申请触发 Let's Encrypt 频次限制，请稍后重试：${plain}"
                echo "$logs" | grep -Ei "rateLimited|acme: error: 429" | tail -n 1
                return 2
            elif echo "$logs" | grep -qi "bind: address already in use"; then
                echo -e "${red}证书申请失败：80 端口仍被占用${plain}"
                echo "$logs" | grep -i "bind: address already in use" | tail -n 1
                return 1
            elif echo "$logs" | grep -qi "Run nodes failed"; then
                echo -e "${red}V2bX 申请证书或启动节点失败：${plain}"
                echo "$logs" | grep -i "Run nodes failed" | tail -n 1
                return 1
            fi
        fi
        sleep 1
    done

    echo -e "${yellow}等待证书生成超时（${max_wait}秒），将先恢复被暂停的服务，请使用 V2bX log 查看详细日志${plain}"
    return 1
}

get_safe_nofile() {
    local target=524288
    local nr_open pid1_hard

    if [[ -r /proc/sys/fs/nr_open ]]; then
        nr_open=$(cat /proc/sys/fs/nr_open 2>/dev/null)
        if [[ "$nr_open" =~ ^[0-9]+$ && "$nr_open" -gt 0 && "$nr_open" -lt "$target" ]]; then
            target="$nr_open"
        fi
    fi

    if [[ -r /proc/1/limits ]]; then
        pid1_hard=$(awk '/^Max open files/{print $(NF-1)}' /proc/1/limits 2>/dev/null)
        if [[ "$pid1_hard" =~ ^[0-9]+$ && "$pid1_hard" -gt 0 && "$pid1_hard" -lt "$target" ]]; then
            target="$pid1_hard"
        fi
    fi

    echo "$target"
}

pid1_limit_is_unlimited() {
    local name="$1"
    [[ -r /proc/1/limits ]] || return 0
    local hard
    hard=$(awk -v k="$name" 'index($0, k) == 1 {print $(NF-1); exit}' /proc/1/limits 2>/dev/null)
    [[ -z "$hard" || "$hard" == "unlimited" ]]
}

ensure_v2bx_service_limits() {
    [[ x"${release}" == x"alpine" ]] && return 0
    command -v systemctl >/dev/null 2>&1 || return 0

    local unit_file="/etc/systemd/system/V2bX.service"
    [[ -f "$unit_file" ]] || return 0

    local safe_nofile need_reload=false
    safe_nofile=$(get_safe_nofile)

    local cur_nofile
    cur_nofile=$(sed -n 's/^[[:space:]]*LimitNOFILE[[:space:]]*=[[:space:]]*//p' "$unit_file" | tail -n 1 | tr -d '[:space:]')
    if [[ -n "$cur_nofile" ]]; then
        local too_high=false
        if [[ "$cur_nofile" == "infinity" ]]; then
            too_high=true
        else
            local part
            IFS=':' read -ra _parts <<< "$cur_nofile"
            for part in "${_parts[@]}"; do
                if [[ "$part" == "infinity" ]] || { [[ "$part" =~ ^[0-9]+$ ]] && [[ "$part" -gt "$safe_nofile" ]]; }; then
                    too_high=true
                    break
                fi
            done
        fi
        if [[ "$too_high" == "true" ]]; then
            sed -i -E "s|^[[:space:]]*LimitNOFILE[[:space:]]*=.*|LimitNOFILE=${safe_nofile}|" "$unit_file"
            echo -e "${yellow}检测到 V2bX.service 中 LimitNOFILE=${cur_nofile} 超出系统上限(${safe_nofile})，已自动调整为 LimitNOFILE=${safe_nofile}${plain}"
            need_reload=true
        fi
    fi

    if grep -Eq '^[[:space:]]*LimitAS[[:space:]]*=[[:space:]]*infinity' "$unit_file" && ! pid1_limit_is_unlimited "Max address space"; then
        sed -i -E '/^[[:space:]]*LimitAS[[:space:]]*=[[:space:]]*infinity/d' "$unit_file"
        need_reload=true
    fi
    if grep -Eq '^[[:space:]]*LimitRSS[[:space:]]*=[[:space:]]*infinity' "$unit_file" && ! pid1_limit_is_unlimited "Max resident set"; then
        sed -i -E '/^[[:space:]]*LimitRSS[[:space:]]*=[[:space:]]*infinity/d' "$unit_file"
        need_reload=true
    fi
    if grep -Eq '^[[:space:]]*LimitCORE[[:space:]]*=[[:space:]]*infinity' "$unit_file" && ! pid1_limit_is_unlimited "Max core file size"; then
        sed -i -E '/^[[:space:]]*LimitCORE[[:space:]]*=[[:space:]]*infinity/d' "$unit_file"
        need_reload=true
    fi

    if [[ "$need_reload" == "true" ]] || [[ "$(systemctl show V2bX -p NeedDaemonReload --value 2>/dev/null)" == "yes" ]]; then
        systemctl daemon-reload
        echo -e "${yellow}已自动执行 systemctl daemon-reload 使 V2bX.service 配置生效${plain}"
    fi
}

run_v2bx_service_action() {
    local action="$1"
    local need_cert=false
    local since_time=""

    ensure_v2bx_service_limits
    cleanup_mismatched_http_certs

    if need_http_cert_acquire; then
        need_cert=true
        since_time=$(date '+%Y-%m-%d %H:%M:%S')
        pause_port80_services
    fi

    if [[ x"${release}" == x"alpine" ]]; then
        service V2bX "$action"
    else
        systemctl "$action" V2bX
    fi

    if [[ "$need_cert" == "true" ]]; then
        wait_for_http_certs "$since_time"
        local cert_rc=$?
        if [[ $cert_rc == 2 ]]; then
            echo -e "${yellow}已临时停止 V2bX 以避免继续触发 Let's Encrypt 频次限制，待限流解除后执行 V2bX cert 或 V2bX restart 即可${plain}"
            service_stop_unit V2bX
        fi
        restore_port80_services
    fi
}

apply_cert() {
    if ! get_http_cert_entries | grep -q .; then
        echo -e "${yellow}当前 /etc/V2bX/config.json 中未检测到 CertMode 为 http 的节点配置${plain}"
        if [[ $# == 0 ]]; then
            before_show_menu
        fi
        return 0
    fi

    if ! need_http_cert_acquire; then
        echo -e "${green}检测到所有 HTTP 模式证书均已存在且有效期充足，无需重新申请${plain}"
        if [[ $# == 0 ]]; then
            before_show_menu
        fi
        return 0
    fi

    local since_time
    ensure_v2bx_service_limits
    since_time=$(date '+%Y-%m-%d %H:%M:%S')
    cleanup_mismatched_http_certs
    pause_port80_services
    if [[ x"${release}" == x"alpine" ]]; then
        service V2bX restart
    else
        systemctl restart V2bX
    fi
    wait_for_http_certs "$since_time"
    local cert_rc=$?
    if [[ $cert_rc == 2 ]]; then
        echo -e "${yellow}已临时停止 V2bX 以避免继续触发 Let's Encrypt 频次限制，待限流解除后执行 V2bX cert 或 V2bX restart 即可${plain}"
        service_stop_unit V2bX
    fi
    restore_port80_services

    sleep 2
    check_status
    if [[ $? == 0 && $cert_rc == 0 ]]; then
        echo -e "${green}证书申请完成，V2bX 运行正常${plain}"
    else
        echo -e "${red}证书申请未完成或 V2bX 未处于运行状态，请使用 V2bX log 查看详情${plain}"
    fi

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

start() {
    check_status
    if [[ $? == 0 ]]; then
        echo ""
        echo -e "${green}V2bX已运行，无需再次启动，如需重启请选择重启${plain}"
    else
        run_v2bx_service_action start
        sleep 2
        check_status
        if [[ $? == 0 ]]; then
            echo -e "${green}V2bX 启动成功，请使用 V2bX log 查看运行日志${plain}"
        else
            echo -e "${red}V2bX可能启动失败，请稍后使用 V2bX log 查看日志信息${plain}"
        fi
    fi

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

stop() {
    if [[ x"${release}" == x"alpine" ]]; then
        service V2bX stop
    else
        systemctl stop V2bX
    fi
    sleep 2
    check_status
    if [[ $? == 1 ]]; then
        echo -e "${green}V2bX 停止成功${plain}"
    else
        echo -e "${red}V2bX停止失败，可能是因为停止时间超过了两秒，请稍后查看日志信息${plain}"
    fi

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

restart() {
    run_v2bx_service_action restart
    sleep 2
    check_status
    if [[ $? == 0 ]]; then
        echo -e "${green}V2bX 重启成功，请使用 V2bX log 查看运行日志${plain}"
    else
        echo -e "${red}V2bX可能启动失败，请稍后使用 V2bX log 查看日志信息${plain}"
    fi
    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

status() {
    if [[ x"${release}" == x"alpine" ]]; then
        service V2bX status
    else
        systemctl status V2bX --no-pager -l
    fi
    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

enable() {
    if [[ x"${release}" == x"alpine" ]]; then
        rc-update add V2bX
    else
        systemctl enable V2bX
    fi
    if [[ $? == 0 ]]; then
        echo -e "${green}V2bX 设置开机自启成功${plain}"
    else
        echo -e "${red}V2bX 设置开机自启失败${plain}"
    fi

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

disable() {
    if [[ x"${release}" == x"alpine" ]]; then
        rc-update del V2bX
    else
        systemctl disable V2bX
    fi
    if [[ $? == 0 ]]; then
        echo -e "${green}V2bX 取消开机自启成功${plain}"
    else
        echo -e "${red}V2bX 取消开机自启失败${plain}"
    fi

    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

show_log() {
    if [[ x"${release}" == x"alpine" ]]; then
        echo -e "${red}alpine系统暂不支持日志查看${plain}\n" && exit 1
    else
        journalctl -u V2bX.service -e --no-pager -f
    fi
    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

install_bbr() {
    bash <(curl -L -s https://github.com/ylx2016/Linux-NetSpeed/raw/master/tcpx.sh)
}

update_shell() {
    curl -sL https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/V2bX.sh | tr -d '\r' > /usr/bin/V2bX
    if [[ $? != 0 || ! -s /usr/bin/V2bX ]]; then
        echo ""
        echo -e "${red}下载脚本失败，请检查本机能否连接 Github${plain}"
        before_show_menu
    else
        chmod +x /usr/bin/V2bX
        rm -f /usr/bin/v2bx
        ln -sf /usr/bin/V2bX /usr/bin/v2bx
        chmod +x /usr/bin/v2bx
        echo -e "${green}升级脚本成功，请重新运行脚本${plain}" && exit 0
    fi
}

# 0: running, 1: not running, 2: not installed
check_status() {
    if [[ ! -f /usr/local/V2bX/V2bX ]]; then
        return 2
    fi
    if [[ x"${release}" == x"alpine" ]]; then
        temp=$(service V2bX status | awk '{print $3}')
        if [[ x"${temp}" == x"started" ]]; then
            return 0
        else
            return 1
        fi
    else
        temp=$(systemctl status V2bX | grep Active | awk '{print $3}' | cut -d "(" -f2 | cut -d ")" -f1)
        if [[ x"${temp}" == x"running" ]]; then
            return 0
        else
            return 1
        fi
    fi
}

check_enabled() {
    if [[ x"${release}" == x"alpine" ]]; then
        temp=$(rc-update show | grep V2bX)
        if [[ x"${temp}" == x"" ]]; then
            return 1
        else
            return 0
        fi
    else
        temp=$(systemctl is-enabled V2bX)
        if [[ x"${temp}" == x"enabled" ]]; then
            return 0
        else
            return 1;
        fi
    fi
}

check_uninstall() {
    check_status
    if [[ $? != 2 ]]; then
        echo ""
        echo -e "${red}V2bX已安装，请不要重复安装${plain}"
        if [[ $# == 0 ]]; then
            before_show_menu
        fi
        return 1
    else
        return 0
    fi
}

check_install() {
    check_status
    if [[ $? == 2 ]]; then
        echo ""
        echo -e "${red}请先安装V2bX${plain}"
        if [[ $# == 0 ]]; then
            before_show_menu
        fi
        return 1
    else
        return 0
    fi
}

show_status() {
    check_status
    case $? in
        0)
            echo -e "V2bX状态: ${green}已运行${plain}"
            show_enable_status
            ;;
        1)
            echo -e "V2bX状态: ${yellow}未运行${plain}"
            show_enable_status
            ;;
        2)
            echo -e "V2bX状态: ${red}未安装${plain}"
    esac
}

show_enable_status() {
    check_enabled
    if [[ $? == 0 ]]; then
        echo -e "是否开机自启: ${green}是${plain}"
    else
        echo -e "是否开机自启: ${red}否${plain}"
    fi
}

generate_x25519_key() {
    echo -n "正在生成 x25519 密钥："
    /usr/local/V2bX/V2bX x25519
    echo ""
    if [[ $# == 0 ]]; then
        before_show_menu
    fi
}

show_V2bX_version() {
    echo -n "V2bX 版本："
    /usr/local/V2bX/V2bX version
    echo ""
    if [[ $# == 0 ]]; then
        before_show_menu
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

mask_secret() {
    local s="$1"
    local len=${#s}
    if [[ $len -le 6 ]]; then
        printf '***'
    else
        printf '%s****%s' "${s:0:4}" "${s: -4}"
    fi
}

register_saved_api() {
    local host="$1"
    local key="$2"
    [[ -z "$host" || -z "$key" ]] && return 0
    local i
    for i in "${!SAVED_API_HOSTS[@]}"; do
        if [[ "${SAVED_API_HOSTS[$i]}" == "$host" && "${SAVED_API_KEYS[$i]}" == "$key" ]]; then
            return 0
        fi
    done
    SAVED_API_HOSTS+=("$host")
    SAVED_API_KEYS+=("$key")
    if [[ -z "$saved_ApiHost" ]]; then
        saved_ApiHost="$host"
        saved_ApiKey="$key"
    fi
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

get_cert_domain_from_file() {
    local cert_file="$1"
    [[ -s "$cert_file" ]] || return 0
    command -v openssl >/dev/null 2>&1 || return 0
    local domain=""
    domain=$(openssl x509 -noout -ext subjectAltName -in "$cert_file" 2>/dev/null | grep -oE 'DNS:[^,[:space:]]+' | head -n 1 | sed 's/^DNS://')
    if [[ -z "$domain" ]]; then
        domain=$(openssl x509 -noout -subject -in "$cert_file" 2>/dev/null | sed -n 's/.*CN[[:space:]]*=[[:space:]]*\([^,/]*\).*/\1/p' | head -n 1)
    fi
    trim_whitespace "$domain"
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

parse_existing_config_records() {
    local cfg="$1"
    [[ -s "$cfg" ]] || return 0

    if command -v python3 >/dev/null 2>&1; then
        python3 - "$cfg" <<'PY' 2>/dev/null
import json, re, sys

def strip_jsonc(text):
    out = []
    i, n = 0, len(text)
    in_str = False
    esc = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if esc:
                esc = False
            elif ch == '\\':
                esc = True
            elif ch == '"':
                in_str = False
            i += 1
        else:
            if ch == '"':
                in_str = True
                out.append(ch)
                i += 1
            elif ch == '/' and i + 1 < n and text[i + 1] == '/':
                i += 2
                while i < n and text[i] != '\n':
                    i += 1
            elif ch == '/' and i + 1 < n and text[i + 1] == '*':
                i += 2
                while i + 1 < n and not (text[i] == '*' and text[i + 1] == '/'):
                    i += 1
                i += 2
            else:
                out.append(ch)
                i += 1
    cleaned = "".join(out)
    cleaned = re.sub(r',(\s*[}\]])', r'\1', cleaned)
    return cleaned

with open(sys.argv[1], "r", encoding="utf-8", errors="replace") as f:
    raw = f.read()

try:
    data = json.loads(raw)
except Exception:
    try:
        data = json.loads(strip_jsonc(raw))
    except Exception:
        sys.exit(1)

if not isinstance(data, dict):
    sys.exit(1)

SEP = "\x1f"
nodes = data.get("Nodes") or []
if not isinstance(nodes, list):
    nodes = []

seen_apis = []
seen_certs = []
default_cert_domain = ""
dns_best = None
dns_fallback = None

def is_placeholder_api(h, k):
    return h in ("http://127.0.0.1:667", "https://example.com", "") or k in ("123", "123456", "")

for node in nodes:
    if not isinstance(node, dict):
        continue
    core = str(node.get("Core") or "").strip()
    nid = str(node.get("NodeID") if node.get("NodeID") is not None else "").strip()
    ntype = str(node.get("NodeType") or "").strip()
    host = str(node.get("ApiHost") or "").strip()
    key = str(node.get("ApiKey") or "").strip()
    cc = node.get("CertConfig") if isinstance(node.get("CertConfig"), dict) else {}
    cmode = str(cc.get("CertMode") or "none").strip()
    cdomain = str(cc.get("CertDomain") or "").strip()
    cfile = str(cc.get("CertFile") or "").strip()
    kfile = str(cc.get("KeyFile") or "").strip()
    provider = str(cc.get("Provider") or "").strip()
    dns_env = cc.get("DNSEnv") if isinstance(cc.get("DNSEnv"), dict) else {}

    print(SEP.join(["NODE", core, nid, ntype, host, cmode, cdomain]))

    if host and key and (host, key) not in seen_apis:
        seen_apis.append((host, key))

    if cmode.lower() != "none" and cmode != "":
        if (cdomain and cdomain != "example.com") or cfile:
            compact = json.dumps(cc, ensure_ascii=False, separators=(",", ":"))
            sig = (cmode, cdomain, cfile, kfile, compact)
            if sig not in seen_certs:
                seen_certs.append(sig)
            if cfile == "/etc/V2bX/fullchain.cer" and cdomain and cdomain != "example.com" and not default_cert_domain:
                default_cert_domain = cdomain

    cf_token = str(dns_env.get("CLOUDFLARE_DNS_API_TOKEN") or dns_env.get("CF_DNS_API_TOKEN") or "").strip()
    cf_email = str(dns_env.get("CLOUDFLARE_EMAIL") or "").strip()
    cf_key = str(dns_env.get("CLOUDFLARE_API_KEY") or "").strip()
    if provider or cf_token or (cf_email and cf_key):
        entry = (provider or "cloudflare", cf_token, cf_email, cf_key)
        if cmode.lower() == "dns" or cf_token or (cf_email and cf_key):
            if dns_best is None:
                dns_best = entry
        elif dns_fallback is None:
            dns_fallback = entry

# Put non-placeholder panels before placeholder ones
seen_apis.sort(key=lambda x: 1 if is_placeholder_api(x[0], x[1]) else 0)
for host, key in seen_apis:
    print(SEP.join(["API", host, key]))

for cmode, cdomain, cfile, kfile, compact in seen_certs:
    print(SEP.join(["CERT", cmode, cdomain, cfile, kfile, compact]))

if default_cert_domain:
    print(SEP.join(["DEFAULT_CERT_DOMAIN", default_cert_domain]))

chosen_dns = dns_best or dns_fallback
if chosen_dns:
    print(SEP.join(["DNS", chosen_dns[0], chosen_dns[1], chosen_dns[2], chosen_dns[3]]))
PY
        return $?
    elif command -v jq >/dev/null 2>&1; then
        jq -r '
def sep: "\u001f";
def nodes: (.Nodes // []);
(nodes[] | [
  "NODE",
  (.Core // ""),
  ((.NodeID // "") | tostring),
  (.NodeType // ""),
  (.ApiHost // ""),
  (.CertConfig.CertMode // "none"),
  (.CertConfig.CertDomain // "")
] | join(sep)),
(nodes | map(select((.ApiHost // "") != "" and (.ApiKey // "") != "")) | unique_by([.ApiHost, .ApiKey])[] | [
  "API",
  .ApiHost,
  .ApiKey
] | join(sep)),
(nodes | map(.CertConfig // empty) | map(select(((.CertMode // "none") | ascii_downcase) != "none" and (((.CertDomain // "") != "" and (.CertDomain // "") != "example.com") or ((.CertFile // "") != "")))) | unique_by([(.CertMode // ""), (.CertDomain // ""), (.CertFile // ""), (.KeyFile // ""), tojson])[] | [
  "CERT",
  (.CertMode // ""),
  (.CertDomain // ""),
  (.CertFile // ""),
  (.KeyFile // ""),
  tojson
] | join(sep)),
(nodes | map(.CertConfig // empty) | map(select((.CertFile // "") == "/etc/V2bX/fullchain.cer" and (.CertDomain // "") != "" and (.CertDomain // "") != "example.com")) | .[0] | if . then ["DEFAULT_CERT_DOMAIN", .CertDomain] | join(sep) else empty end),
(
  (nodes | map(.CertConfig // empty) | map(select(((.CertMode // "") | ascii_downcase) == "dns" or ((.DNSEnv // {}) | has("CLOUDFLARE_DNS_API_TOKEN")) or ((.DNSEnv // {}) | has("CF_DNS_API_TOKEN")) or ((.DNSEnv // {}) | has("CLOUDFLARE_API_KEY")))) | .[0]) // (nodes | map(.CertConfig // empty) | .[0])
  | if . then [
      "DNS",
      (.Provider // "cloudflare"),
      (.DNSEnv.CLOUDFLARE_DNS_API_TOKEN // .DNSEnv.CF_DNS_API_TOKEN // ""),
      (.DNSEnv.CLOUDFLARE_EMAIL // ""),
      (.DNSEnv.CLOUDFLARE_API_KEY // "")
    ] | join(sep) else empty end
)
' "$cfg" 2>/dev/null
        return $?
    fi

    # Fallback: minimal awk parser for environments without python3/jq
    awk -v sep=$'\x1f' '
        function extract_str(line, key,    p, s, r) {
            p = index(line, "\"" key "\"")
            if (p == 0) return ""
            s = substr(line, p + length(key) + 2)
            sub(/^[[:space:]]*:[[:space:]]*"/, "", s)
            r = index(s, "\"")
            if (r == 0) return ""
            return substr(s, 1, r - 1)
        }
        function extract_num(line, key,    p, s) {
            p = index(line, "\"" key "\"")
            if (p == 0) return ""
            s = substr(line, p + length(key) + 2)
            sub(/^[[:space:]]*:[[:space:]]*/, "", s)
            sub(/[^0-9].*$/, "", s)
            return s
        }
        function emit_cert(cmode, cdomain, cfile, kfile, cemail, cprov, ctok, cem, cak,    sig, env_json, cert_json) {
            if (tolower(cmode) == "none" || cmode == "") return
            if (!((cdomain != "" && cdomain != "example.com") || cfile != "")) return
            if (cfile == "") cfile = "/etc/V2bX/fullchain.cer"
            if (kfile == "") kfile = "/etc/V2bX/cert.key"
            if (cemail == "") cemail = "v2bx@github.com"
            if (cprov == "") cprov = "cloudflare"
            if (ctok != "") env_json = "{\"CLOUDFLARE_DNS_API_TOKEN\":\"" ctok "\"}"
            else if (cem != "" && cak != "") env_json = "{\"CLOUDFLARE_EMAIL\":\"" cem "\",\"CLOUDFLARE_API_KEY\":\"" cak "\"}"
            else env_json = "{\"EnvName\":\"env1\"}"
            cert_json = "{\"CertMode\":\"" cmode "\",\"RejectUnknownSni\":false,\"CertDomain\":\"" cdomain "\",\"CertFile\":\"" cfile "\",\"KeyFile\":\"" kfile "\",\"Email\":\"" cemail "\",\"Provider\":\"" cprov "\",\"DNSEnv\":" env_json "}"
            sig = cmode sep cdomain sep cfile sep kfile sep cert_json
            if (!seen_cert[sig]++) print "CERT" sep cmode sep cdomain sep cfile sep kfile sep cert_json
            if (cfile == "/etc/V2bX/fullchain.cer" && cdomain != "" && cdomain != "example.com" && def_dom == "") def_dom = cdomain
        }
        /"Nodes"[[:space:]]*:/ { in_nodes=1 }
        in_nodes && /"Core"[[:space:]]*:/ {
            if (has_node) {
                print "NODE" sep core sep nid sep ntype sep host sep cmode sep cdomain
                if (host != "" && key != "" && !seen_api[host sep key]++) print "API" sep host sep key
                emit_cert(cmode, cdomain, cfile, kfile, cemail, cprov, n_cf_tok, n_cf_em, n_cf_ak)
            }
            has_node=1; core=extract_str($0, "Core"); nid=""; ntype=""; host=""; key=""; cmode="none"; cdomain=""; cfile=""; kfile=""; cemail=""; cprov=""; n_cf_tok=""; n_cf_em=""; n_cf_ak=""
        }
        in_nodes && /"ApiHost"[[:space:]]*:/ { host=extract_str($0, "ApiHost") }
        in_nodes && /"ApiKey"[[:space:]]*:/ { key=extract_str($0, "ApiKey") }
        in_nodes && /"NodeID"[[:space:]]*:/ { nid=extract_num($0, "NodeID") }
        in_nodes && /"NodeType"[[:space:]]*:/ { ntype=extract_str($0, "NodeType") }
        in_nodes && /"CertMode"[[:space:]]*:/ { cmode=extract_str($0, "CertMode") }
        in_nodes && /"CertDomain"[[:space:]]*:/ { cdomain=extract_str($0, "CertDomain") }
        in_nodes && /"CertFile"[[:space:]]*:/ { cfile=extract_str($0, "CertFile") }
        in_nodes && /"KeyFile"[[:space:]]*:/ { kfile=extract_str($0, "KeyFile") }
        in_nodes && /"Email"[[:space:]]*:/ { cemail=extract_str($0, "Email") }
        in_nodes && /"Provider"[[:space:]]*:/ { cprov=extract_str($0, "Provider"); if (cprov != "" && dns_p == "") dns_p=cprov }
        in_nodes && /"CLOUDFLARE_DNS_API_TOKEN"[[:space:]]*:/ { n_cf_tok=extract_str($0, "CLOUDFLARE_DNS_API_TOKEN"); if (n_cf_tok != "" && cf_tok == "") cf_tok=n_cf_tok }
        in_nodes && /"CF_DNS_API_TOKEN"[[:space:]]*:/ { t=extract_str($0, "CF_DNS_API_TOKEN"); if (n_cf_tok == "") n_cf_tok=t; if (t != "" && cf_tok == "") cf_tok=t }
        in_nodes && /"CLOUDFLARE_EMAIL"[[:space:]]*:/ { n_cf_em=extract_str($0, "CLOUDFLARE_EMAIL"); if (n_cf_em != "" && cf_em == "") cf_em=n_cf_em }
        in_nodes && /"CLOUDFLARE_API_KEY"[[:space:]]*:/ { n_cf_ak=extract_str($0, "CLOUDFLARE_API_KEY"); if (n_cf_ak != "" && cf_ak == "") cf_ak=n_cf_ak }
        END {
            if (has_node) {
                print "NODE" sep core sep nid sep ntype sep host sep cmode sep cdomain
                if (host != "" && key != "" && !seen_api[host sep key]++) print "API" sep host sep key
                emit_cert(cmode, cdomain, cfile, kfile, cemail, cprov, n_cf_tok, n_cf_em, n_cf_ak)
            }
            if (def_dom != "") print "DEFAULT_CERT_DOMAIN" sep def_dom
            if (dns_p != "" || cf_tok != "" || cf_em != "" || cf_ak != "") {
                print "DNS" sep (dns_p != "" ? dns_p : "cloudflare") sep cf_tok sep cf_em sep cf_ak
            }
        }
    ' "$cfg" 2>/dev/null
}

load_saved_api_info() {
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
    SAVED_API_HOSTS=()
    SAVED_API_KEYS=()
    SAVED_CERT_MODES=()
    SAVED_CERT_DOMAINS=()
    SAVED_CERT_FILES=()
    SAVED_CERT_KEY_FILES=()
    SAVED_CERT_JSONS=()
    EXISTING_NODE_IDS=()
    EXISTING_NODES_SUMMARY=()

    local current_config="/etc/V2bX/config.json"
    if [[ -s "${current_config}" ]]; then
        local records
        records=$(parse_existing_config_records "${current_config}")
        if [[ -n "$records" ]]; then
            local rec_type f1 f2 f3 f4 f5 f6
            while IFS=$'\x1f' read -r rec_type f1 f2 f3 f4 f5 f6; do
                case "$rec_type" in
                    NODE)
                        [[ -n "$f2" ]] && EXISTING_NODE_IDS+=("$f2")
                        local cert_info="${f5:-none}"
                        if [[ "${cert_info,,}" != "none" && -n "$f6" && "$f6" != "example.com" ]]; then
                            cert_info="${cert_info} (${f6})"
                        fi
                        EXISTING_NODES_SUMMARY+=("Core=${f1:-?} | NodeID=${f2:-?} | 协议=${f3:-?} | 证书=${cert_info}")
                        ;;
                    API)
                        register_saved_api "$f1" "$f2"
                        ;;
                    CERT)
                        register_saved_cert "$f1" "$f2" "$f3" "$f4" "$f5"
                        ;;
                    DEFAULT_CERT_DOMAIN)
                        [[ -n "$f1" ]] && DEFAULT_CERTFILE_DOMAIN="$f1"
                        ;;
                    DNS)
                        [[ -n "$f1" ]] && saved_dns_provider="$f1"
                        [[ -n "$f2" ]] && saved_cf_token="$f2"
                        [[ -n "$f3" ]] && saved_cf_email="$f3"
                        [[ -n "$f4" ]] && saved_cf_api_key="$f4"
                        ;;
                esac
            done <<< "$records"
        fi
    fi

    # 若 config.json 中无可用证书配置，但磁盘已存在默认证书文件，则自动识别以便 file 模式复用
    if [[ ${#SAVED_CERT_JSONS[@]} -eq 0 && -s "/etc/V2bX/fullchain.cer" && -s "/etc/V2bX/cert.key" ]]; then
        local disk_domain
        disk_domain=$(get_cert_domain_from_file "/etc/V2bX/fullchain.cer")
        [[ -z "$disk_domain" ]] && disk_domain="example.com"
        local disk_cert_json
        disk_cert_json="{\"CertMode\":\"file\",\"RejectUnknownSni\":false,\"CertDomain\":\"$(json_escape "$disk_domain")\",\"CertFile\":\"/etc/V2bX/fullchain.cer\",\"KeyFile\":\"/etc/V2bX/cert.key\",\"Email\":\"v2bx@github.com\",\"Provider\":\"cloudflare\",\"DNSEnv\":{\"EnvName\":\"env1\"}}"
        register_saved_cert "file" "$disk_domain" "/etc/V2bX/fullchain.cer" "/etc/V2bX/cert.key" "$disk_cert_json"
    fi
}

prompt_api_credentials() {
    local allow_reuse="${1:-true}"
    ApiHost=""
    ApiKey=""

    if [[ "$allow_reuse" == "true" && ${#SAVED_API_HOSTS[@]} -eq 1 ]]; then
        echo -e "${yellow}检测到已保存的面板配置：${plain}"
        echo -e "  机场网址: ${green}${SAVED_API_HOSTS[0]}${plain}"
        echo -e "  API Key : ${green}$(mask_secret "${SAVED_API_KEYS[0]}")${plain}"
        read -rp "是否直接复用该机场网址和密钥？(y/n，默认y): " reuse_api
        reuse_api=$(trim_whitespace "$reuse_api")
        if [[ -z "$reuse_api" || "$reuse_api" == "y" || "$reuse_api" == "Y" ]]; then
            ApiHost="${SAVED_API_HOSTS[0]}"
            ApiKey="${SAVED_API_KEYS[0]}"
            echo -e "${green}已复用面板配置：${ApiHost}${plain}"
            return 0
        fi
    elif [[ "$allow_reuse" == "true" && ${#SAVED_API_HOSTS[@]} -gt 1 ]]; then
        echo -e "${yellow}检测到已保存的多个面板配置：${plain}"
        local idx
        for idx in "${!SAVED_API_HOSTS[@]}"; do
            echo -e "  ${green}$((idx + 1)).${plain} ${SAVED_API_HOSTS[$idx]} (密钥: $(mask_secret "${SAVED_API_KEYS[$idx]}"))"
        done
        echo -e "  ${green}0.${plain} 手动输入新的机场网址和密钥"
        while true; do
            read -rp "请选择要复用的面板 [默认1]: " api_choice
            api_choice=$(trim_whitespace "$api_choice")
            [[ -z "$api_choice" ]] && api_choice="1"
            if [[ "$api_choice" == "0" ]]; then
                break
            elif [[ "$api_choice" =~ ^[0-9]+$ ]] && [[ "$api_choice" -ge 1 && "$api_choice" -le ${#SAVED_API_HOSTS[@]} ]]; then
                ApiHost="${SAVED_API_HOSTS[$((api_choice - 1))]}"
                ApiKey="${SAVED_API_KEYS[$((api_choice - 1))]}"
                echo -e "${green}已复用面板配置：${ApiHost}${plain}"
                return 0
            else
                echo -e "${red}无效选择，请输入 0-${#SAVED_API_HOSTS[@]}${plain}"
            fi
        done
    fi

    echo -e "${yellow}提示：建议使用独立隐藏 API 域名或接口地址（支持直接粘贴「地址 密钥」，自动补全 https://）${plain}"
    local api_input=""
    if [[ -n "$saved_ApiHost" ]]; then
        read -rp "请输入面板API地址和API Key (直接回车复用 ${saved_ApiHost}): " api_input
    else
        read -rp "请输入面板API地址和API Key：" api_input
    fi
    api_input=$(trim_whitespace "$api_input")

    if [[ -z "$api_input" ]]; then
        if [[ -n "$saved_ApiHost" && -n "$saved_ApiKey" ]]; then
            ApiHost="$saved_ApiHost"
            ApiKey="$saved_ApiKey"
            echo -e "${green}已复用面板配置：${ApiHost}${plain}"
            return 0
        fi
        echo -e "${red}未输入面板API地址，已取消${plain}"
        return 1
    fi

    if [[ "$api_input" =~ ^([^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
        ApiHost=$(normalize_api_host "${BASH_REMATCH[1]}")
        ApiKey=$(trim_whitespace "${BASH_REMATCH[2]}")
        echo -e "${green}已自动拆分：站点=${ApiHost} 密钥=$(mask_secret "$ApiKey")${plain}"
    else
        ApiHost=$(normalize_api_host "$api_input")
        if [[ -n "$saved_ApiKey" ]]; then
            read -rp "请输入面板对接API Key (回车复用已有密钥): " ApiKey
            ApiKey=$(trim_whitespace "$ApiKey")
            [[ -z "$ApiKey" ]] && ApiKey="$saved_ApiKey"
        else
            read -rp "请输入面板对接API Key：" ApiKey
            ApiKey=$(trim_whitespace "$ApiKey")
        fi
        if [[ -z "$ApiKey" ]]; then
            echo -e "${red}未输入 API Key，已取消${plain}"
            return 1
        fi
    fi

    saved_ApiHost="$ApiHost"
    saved_ApiKey="$ApiKey"
    register_saved_api "$ApiHost" "$ApiKey"
    return 0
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
                dns_env_block="                    \"CLOUDFLARE_EMAIL\": \"$(json_escape "$saved_cf_email")\",\n                    \"CLOUDFLARE_API_KEY\": \"$(json_escape "$saved_cf_api_key")\""
                dns_env_block=$(printf '%b' "$dns_env_block")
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
                dns_env_block=$(IFS=$'\n'; local joined=""; local idx; for idx in "${!pairs[@]}"; do [[ $idx -gt 0 ]] && joined+=","$'\n'; joined+="${pairs[$idx]}"; done; printf '%s' "$joined")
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

    # 优先提供复用已有证书配置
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
        # 若已有同域名证书路径则直接沿用；若默认路径已被其他域名占用则自动分配独立路径防止冲突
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

    # 注册到当前会话缓存，方便同一轮继续新增节点时直接复用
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
            if array_contains "$NodeID" "${EXISTING_NODE_IDS[@]}"; then
                echo -e "${yellow}警告：NodeID ${NodeID} 已存在于当前配置中。${plain}"
                confirm "是否仍要使用 NodeID ${NodeID}" "n"
                if [[ $? != 0 ]]; then
                    continue
                fi
            fi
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
    EXISTING_NODE_IDS+=("$NodeID")
    local added_cert_desc="${certmode}"
    if [[ "${certmode,,}" != "none" && -n "$certdomain" && "$certdomain" != "example.com" ]]; then
        added_cert_desc="${certmode} (${certdomain})"
    fi
    ADDED_NODES_SUMMARY+=("Core=${core} | NodeID=${NodeID} | 协议=${NodeType} | 证书=${added_cert_desc}")
}

write_xray_support_files() {
    local force="${1:-false}"
    if [[ "$force" == "true" || ! -s /etc/V2bX/custom_outbound.json ]]; then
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
    fi

    if [[ "$force" == "true" || ! -s /etc/V2bX/route.json ]]; then
        local api_block_host xray_api_block_rule=""
        api_block_host=$(extract_host_from_url "${saved_ApiHost:-$ApiHost}")
        if [[ -n "$api_block_host" && ! "$api_block_host" =~ ^[0-9.]+$ && "$api_block_host" != *:* && "$api_block_host" == *.* ]]; then
            xray_api_block_rule="            {
                \"type\": \"field\",
                \"outboundTag\": \"block\",
                \"domain\": [
                    \"domain:$(json_escape "$api_block_host")\"
                ]
            },"$'\n'
        fi
        cat <<EOF > /etc/V2bX/route.json
    {
        "domainStrategy": "AsIs",
        "rules": [
            {
                "type": "field",
                "outboundTag": "block",
                "ip": [
                    "geoip:private"
                ]
            },
${xray_api_block_rule}            {
                "type": "field",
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
                "type": "field",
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
                "type": "field",
                "outboundTag": "block",
                "protocol": [
                    "bittorrent"
                ]
            }
        ]
    }
EOF
    fi
}

write_sing_support_files() {
    local force="${1:-false}"
    if [[ "$force" == "true" || ! -s /etc/V2bX/sing_origin.json ]]; then
        local ipv6_support dnsstrategy="ipv4_only"
        ipv6_support=$(check_ipv6_support)
        if [ "$ipv6_support" -eq 1 ]; then
            dnsstrategy="prefer_ipv4"
        fi
        local sing_api_host sing_api_block_rule=""
        sing_api_host=$(extract_host_from_url "${saved_ApiHost:-$ApiHost}")
        if [[ -n "$sing_api_host" && ! "$sing_api_host" =~ ^[0-9.]+$ && "$sing_api_host" != *:* && "$sing_api_host" == *.* ]]; then
            sing_api_block_rule="      {
        \"domain_suffix\": [
          \"$(json_escape "$sing_api_host")\"
        ],
        \"outbound\": \"block\"
      },"$'\n'
        fi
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
    fi
}

write_hy2_support_files() {
    local force="${1:-false}"
    if [[ "$force" == "true" || ! -s /etc/V2bX/hy2config.yaml ]]; then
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
    fi
}

build_cores_json_array() {
    local want_xray="${1:-false}"
    local want_sing="${2:-false}"
    local want_hy2="${3:-false}"
    local out="["
    local first=true

    if [[ "$want_xray" == "true" ]]; then
        [[ "$first" == "false" ]] && out+=","
        first=false
        out+='
    {
        "Type": "xray",
        "Log": {
            "Level": "error",
            "ErrorPath": "/etc/V2bX/error.log"
        },
        "OutboundConfigPath": "/etc/V2bX/custom_outbound.json",
        "RouteConfigPath": "/etc/V2bX/route.json"
    }'
    fi

    if [[ "$want_sing" == "true" ]]; then
        [[ "$first" == "false" ]] && out+=","
        first=false
        out+='
    {
        "Type": "sing",
        "Log": {
            "Level": "error",
            "Timestamp": true
        },
        "NTP": {
            "Enable": false,
            "Server": "time.apple.com",
            "ServerPort": 0
        },
        "OriginalPath": "/etc/V2bX/sing_origin.json"
    }'
    fi

    if [[ "$want_hy2" == "true" ]]; then
        [[ "$first" == "false" ]] && out+=","
        first=false
        out+='
    {
        "Type": "hysteria2",
        "Log": {
            "Level": "error"
        }
    }'
    fi

    out+=$'\n]'
    printf '%s' "$out"
}

merge_nodes_into_config() {
    local cfg_file="/etc/V2bX/config.json"
    local nodes_config_str="${nodes_config[*]}"
    local formatted_nodes_config="${nodes_config_str%,}"
    local new_nodes_json="[${formatted_nodes_config}]"
    local new_cores_json
    new_cores_json=$(build_cores_json_array "$core_xray" "$core_sing" "$core_hysteria2")

    local tmp_nodes tmp_cores tmp_out
    tmp_nodes=$(mktemp)
    tmp_cores=$(mktemp)
    tmp_out="${cfg_file}.tmp.$$"

    printf '%s\n' "$new_nodes_json" > "$tmp_nodes"
    printf '%s\n' "$new_cores_json" > "$tmp_cores"

    local merge_rc=1
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$cfg_file" "$tmp_nodes" "$tmp_cores" "$tmp_out" <<'PY'
import json, re, sys

def strip_jsonc(text):
    out = []
    i, n = 0, len(text)
    in_str = False
    esc = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if esc:
                esc = False
            elif ch == '\\':
                esc = True
            elif ch == '"':
                in_str = False
            i += 1
        else:
            if ch == '"':
                in_str = True
                out.append(ch)
                i += 1
            elif ch == '/' and i + 1 < n and text[i + 1] == '/':
                i += 2
                while i < n and text[i] != '\n':
                    i += 1
            elif ch == '/' and i + 1 < n and text[i + 1] == '*':
                i += 2
                while i + 1 < n and not (text[i] == '*' and text[i + 1] == '/'):
                    i += 1
                i += 2
            else:
                out.append(ch)
                i += 1
    cleaned = "".join(out)
    cleaned = re.sub(r',(\s*[}\]])', r'\1', cleaned)
    return cleaned

cfg_path, nodes_path, cores_path, out_path = sys.argv[1:5]
with open(cfg_path, "r", encoding="utf-8", errors="replace") as f:
    raw = f.read()
try:
    cfg = json.loads(raw)
except Exception:
    cfg = json.loads(strip_jsonc(raw))

with open(nodes_path, "r", encoding="utf-8") as f:
    new_nodes = json.load(f)
with open(cores_path, "r", encoding="utf-8") as f:
    new_cores = json.load(f)

if not isinstance(cfg, dict):
    raise ValueError("config.json root must be a JSON object")

cores = cfg.get("Cores")
if not isinstance(cores, list):
    cores = []
existing_types = {str(c.get("Type", "")).strip().lower() for c in cores if isinstance(c, dict)}
for c in new_cores:
    t = str(c.get("Type", "")).strip().lower()
    if t and t not in existing_types:
        cores.append(c)
        existing_types.add(t)
cfg["Cores"] = cores

nodes = cfg.get("Nodes")
if not isinstance(nodes, list):
    nodes = []
nodes.extend(new_nodes)
cfg["Nodes"] = nodes

with open(out_path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=4, ensure_ascii=False)
    f.write("\n")
PY
        merge_rc=$?
    elif command -v jq >/dev/null 2>&1; then
        jq --slurpfile new_nodes "$tmp_nodes" --slurpfile new_cores "$tmp_cores" '
            .Cores = ((.Cores // []) as $existing |
                $existing + [
                    ($new_cores[0][]) | select((.Type | ascii_downcase) as $t | ($existing | map(.Type | ascii_downcase) | index($t)) | not)
                ]) |
            .Nodes = ((.Nodes // []) + $new_nodes[0])
        ' "$cfg_file" > "$tmp_out"
        merge_rc=$?
    else
        # Pure POSIX awk fallback (JSON-string-aware bracket matcher)
        local missing_cores_items=""
        local existing_cfg_lower
        existing_cfg_lower=$(tr '[:upper:]' '[:lower:]' < "$cfg_file")
        local need_x=false need_s=false need_h=false
        if [[ "$core_xray" == "true" ]] && ! echo "$existing_cfg_lower" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"xray"'; then
            need_x=true
        fi
        if [[ "$core_sing" == "true" ]] && ! echo "$existing_cfg_lower" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"sing"'; then
            need_s=true
        fi
        if [[ "$core_hysteria2" == "true" ]] && ! echo "$existing_cfg_lower" | grep -Eq '"type"[[:space:]]*:[[:space:]]*"hysteria2"'; then
            need_h=true
        fi
        if [[ "$need_x" == "true" || "$need_s" == "true" || "$need_h" == "true" ]]; then
            missing_cores_items=$(build_cores_json_array "$need_x" "$need_s" "$need_h")
            missing_cores_items="${missing_cores_items#\[}"
            missing_cores_items="${missing_cores_items%\]}"
        fi

        local tmp_mc tmp_mn
        tmp_mc=$(mktemp)
        tmp_mn=$(mktemp)
        printf '%s' "$missing_cores_items" > "$tmp_mc"
        printf '%s' "$formatted_nodes_config" > "$tmp_mn"

        awk -v cores_f="$tmp_mc" -v nodes_f="$tmp_mn" '
            function read_all(path,    line, s) {
                s = ""
                while ((getline line < path) > 0) {
                    s = (s == "" ? line : s "\n" line)
                }
                close(path)
                return s
            }
            function find_array(str, key, res,    n, i, ch, in_str, esc, bd, kd, s_start, tok, j, open_p, close_p, k, nonws) {
                n = length(str)
                in_str = 0; esc = 0; bd = 0; kd = 0
                res["found"] = 0
                for (i = 1; i <= n; i++) {
                    ch = substr(str, i, 1)
                    if (in_str) {
                        if (esc) { esc = 0 }
                        else if (ch == "\\") { esc = 1 }
                        else if (ch == "\"") {
                            in_str = 0
                            if (bd == 1 && kd == 0) {
                                tok = substr(str, s_start + 1, i - s_start - 1)
                                if (tok == key) {
                                    j = i + 1
                                    while (j <= n && substr(str, j, 1) ~ /[ \t\r\n]/) j++
                                    if (substr(str, j, 1) == ":") {
                                        j++
                                        while (j <= n && substr(str, j, 1) ~ /[ \t\r\n]/) j++
                                        if (substr(str, j, 1) == "[") {
                                            open_p = j
                                            kd = 1; in_str = 0; esc = 0
                                            for (k = open_p + 1; k <= n; k++) {
                                                ch = substr(str, k, 1)
                                                if (in_str) {
                                                    if (esc) esc = 0
                                                    else if (ch == "\\") esc = 1
                                                    else if (ch == "\"") in_str = 0
                                                } else {
                                                    if (ch == "\"") in_str = 1
                                                    else if (ch == "[") kd++
                                                    else if (ch == "]") {
                                                        kd--
                                                        if (kd == 0) { close_p = k; break }
                                                    }
                                                }
                                            }
                                            if (close_p > open_p) {
                                                nonws = substr(str, open_p + 1, close_p - open_p - 1)
                                                gsub(/[ \t\r\n]/, "", nonws)
                                                res["found"] = 1
                                                res["close"] = close_p
                                                res["empty"] = (nonws == "" ? 1 : 0)
                                                return
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        if (ch == "\"") { in_str = 1; s_start = i }
                        else if (ch == "{") bd++
                        else if (ch == "}") bd--
                        else if (ch == "[") kd++
                        else if (ch == "]") kd--
                    }
                }
            }
            { content = (NR == 1 ? $0 : content "\n" $0) }
            END {
                add_c = read_all(cores_f)
                add_n = read_all(nodes_f)
                find_array(content, "Nodes", nr)
                if (!nr["found"]) exit 2
                find_array(content, "Cores", cr)

                # Insert from back to front so offsets stay valid
                if (add_c != "" && cr["found"] && cr["close"] > nr["close"]) {
                    ins = (cr["empty"] ? "\n" add_c "\n" : ",\n" add_c "\n")
                    content = substr(content, 1, cr["close"] - 1) ins substr(content, cr["close"])
                    ins = (nr["empty"] ? "\n" add_n "\n" : ",\n" add_n "\n")
                    content = substr(content, 1, nr["close"] - 1) ins substr(content, nr["close"])
                } else {
                    ins = (nr["empty"] ? "\n" add_n "\n" : ",\n" add_n "\n")
                    content = substr(content, 1, nr["close"] - 1) ins substr(content, nr["close"])
                    if (add_c != "" && cr["found"]) {
                        ins = (cr["empty"] ? "\n" add_c "\n" : ",\n" add_c "\n")
                        content = substr(content, 1, cr["close"] - 1) ins substr(content, cr["close"])
                    }
                }
                print content
            }
        ' "$cfg_file" > "$tmp_out"
        merge_rc=$?
        rm -f "$tmp_mc" "$tmp_mn"
    fi

    rm -f "$tmp_nodes" "$tmp_cores"

    if [[ $merge_rc -ne 0 || ! -s "$tmp_out" ]]; then
        rm -f "$tmp_out"
        echo -e "${red}合并配置文件失败，已保留原 /etc/V2bX/config.json 未做修改${plain}"
        return 1
    fi

    cp -f "$cfg_file" "${cfg_file}.bak"
    mv -f "$tmp_out" "$cfg_file"

    # 仅补充缺失的内核配套文件，绝不覆盖用户已有自定义路由/出站配置
    [[ "$core_xray" == "true" ]] && write_xray_support_files false
    [[ "$core_sing" == "true" ]] && write_sing_support_files false
    [[ "$core_hysteria2" == "true" ]] && write_hy2_support_files false
    return 0
}

add_node() {
    local cli_mode=false
    [[ $# -gt 0 ]] && cli_mode=true

    echo -e "${yellow}V2bX 新增节点向导 (保留已有节点)${plain}"

    if [[ ! -s /etc/V2bX/config.json ]]; then
        echo -e "${yellow}未检测到现有配置文件 /etc/V2bX/config.json${plain}"
        confirm "是否改为运行「生成 V2bX 配置文件」来创建新配置" "y"
        if [[ $? == 0 ]]; then
            generate_config_file
            return $?
        fi
        if [[ "$cli_mode" == "false" ]]; then
            before_show_menu
        fi
        return 1
    fi

    nodes_config=()
    ADDED_NODES_SUMMARY=()
    core_xray=false
    core_sing=false
    core_hysteria2=false
    load_saved_api_info

    if [[ ${#EXISTING_NODES_SUMMARY[@]} -gt 0 ]]; then
        echo -e "${green}当前已有节点列表 (共 ${#EXISTING_NODES_SUMMARY[@]} 个)：${plain}"
        local idx
        for idx in "${!EXISTING_NODES_SUMMARY[@]}"; do
            echo -e "  $((idx + 1)). ${EXISTING_NODES_SUMMARY[$idx]}"
        done
        echo ""
    else
        echo -e "${yellow}当前 /etc/V2bX/config.json 中暂无节点记录，将直接追加新节点${plain}"
    fi

    if ! prompt_api_credentials true; then
        if [[ "$cli_mode" == "false" ]]; then
            before_show_menu
        fi
        return 1
    fi

    while true; do
        add_node_config

        echo ""
        read -rp "是否继续新增其他节点？(y继续 / c切换面板后继续 / n完成并保存，默认n): " continue_adding_node
        continue_adding_node=$(trim_whitespace "$continue_adding_node")
        if [[ "$continue_adding_node" == "y" || "$continue_adding_node" == "Y" ]]; then
            echo -e "${green}继续使用当前面板配置：${ApiHost}${plain}"
        elif [[ "$continue_adding_node" == "c" || "$continue_adding_node" == "C" ]]; then
            if ! prompt_api_credentials true; then
                echo -e "${yellow}已取消切换面板，将保存已配置的节点${plain}"
                break
            fi
        else
            break
        fi
    done

    if [[ ${#nodes_config[@]} -eq 0 ]]; then
        echo -e "${yellow}未添加任何新节点${plain}"
        if [[ "$cli_mode" == "false" ]]; then
            before_show_menu
        fi
        return 0
    fi

    if ! merge_nodes_into_config; then
        if [[ "$cli_mode" == "false" ]]; then
            before_show_menu
        fi
        return 1
    fi

    echo -e "${green}成功新增 ${#ADDED_NODES_SUMMARY[@]} 个节点 (旧配置已备份至 /etc/V2bX/config.json.bak)：${plain}"
    local item
    for item in "${ADDED_NODES_SUMMARY[@]}"; do
        echo -e "  + ${item}"
    done

    check_status
    if [[ $? != 2 ]]; then
        echo -e "${green}正在重新启动 V2bX 使新节点生效...${plain}"
        restart 0
    else
        echo -e "${yellow}检测到 V2bX 尚未安装，配置已保存至 /etc/V2bX/config.json${plain}"
    fi

    if [[ "$cli_mode" == "false" ]]; then
        before_show_menu
    fi
}

generate_config_file() {
    echo -e "${yellow}V2bX 配置文件生成向导 (将重新生成并覆盖 config.json)${plain}"
    echo -e "${red}请阅读以下注意事项：${plain}"
    echo -e "${red}1. 目前该功能正处测试阶段${plain}"
    echo -e "${red}2. 生成的配置文件会保存到 /etc/V2bX/config.json${plain}"
    echo -e "${red}3. 原来的配置文件会保存到 /etc/V2bX/config.json.bak${plain}"
    echo -e "${red}4. 如需保留旧节点仅新增节点，请使用菜单 18 或执行 V2bX add${plain}"
    echo -e "${red}5. 使用此功能生成的配置文件会自带审计${plain}"
    echo -e "${green}已自动确认继续...${plain}"

    nodes_config=()
    ADDED_NODES_SUMMARY=()
    first_node=true
    core_xray=false
    core_sing=false
    core_hysteria2=false
    fixed_api_info=false
    check_api=false
    load_saved_api_info
    # 重新生成配置时不按旧节点 NodeID 报重复警告
    EXISTING_NODE_IDS=()

    while true; do
        if [ "$first_node" = true ]; then
            if ! prompt_api_credentials true; then
                exit 0
            fi
            fixed_api_info=true
            first_node=false
            add_node_config
        else
            read -rp "是否继续添加节点配置？(回车继续，输入c切换面板，输入n或no退出): " continue_adding_node
            continue_adding_node=$(trim_whitespace "$continue_adding_node")
            if [[ "$continue_adding_node" =~ ^[Nn][Oo]? ]]; then
                break
            elif [[ "$continue_adding_node" == "c" || "$continue_adding_node" == "C" ]]; then
                if ! prompt_api_credentials true; then
                    break
                fi
            else
                echo -e "${green}复用已有机场网址与密钥配置：${ApiHost}${plain}"
            fi
            add_node_config
        fi
    done

    local cores_config
    cores_config=$(build_cores_json_array "$core_xray" "$core_sing" "$core_hysteria2")

    # 切换到配置文件目录
    mkdir -p /etc/V2bX
    cd /etc/V2bX

    # 备份旧的配置文件
    [[ -f config.json ]] && cp -f config.json config.json.bak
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

    write_xray_support_files true
    write_sing_support_files true
    write_hy2_support_files true

    echo -e "${green}V2bX 配置文件生成完成，正在重新启动 V2bX 服务${plain}"
    restart 0
    before_show_menu
}

change_api_host() {
    local no_menu=false
    if [[ "${1:-}" == "0" ]]; then
        no_menu=true
        shift
    fi

    local config_file="/etc/V2bX/config.json"
    local sing_origin="/etc/V2bX/sing_origin.json"
    local route_file="/etc/V2bX/route.json"

    if [[ ! -s "$config_file" ]]; then
        echo -e "${red}未找到 ${config_file}，请先生成 V2bX 配置文件！${plain}"
        [[ "$no_menu" == false ]] && before_show_menu
        return 1
    fi

    local old_hosts
    old_hosts=$(sed -n 's/.*"ApiHost"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$config_file" | sort -u)
    echo -e "${yellow}当前配置的面板 API 地址：${plain}"
    if [[ -n "$old_hosts" ]]; then
        local h
        while IFS= read -r h; do
            [[ -n "$h" ]] && echo -e "  - ${green}${h}${plain}"
        done <<< "$old_hosts"
    fi

    local new_host="" new_key=""
    if [[ $# -ge 1 && -n "$1" ]]; then
        new_host=$(normalize_api_host "$1")
        [[ $# -ge 2 && -n "$2" ]] && new_key=$(trim_whitespace "$2")
    else
        echo -e "${yellow}提示：可直接输入新域名（如 get.example.com），或「新地址 新密钥」用空格分隔${plain}"
        local api_input=""
        read -rp "请输入新的面板 API 地址 (可附带新 Key): " api_input
        api_input=$(trim_whitespace "$api_input")
        if [[ -z "$api_input" ]]; then
            echo -e "${red}未输入新地址，已取消${plain}"
            [[ "$no_menu" == false ]] && before_show_menu
            return 1
        fi
        if [[ "$api_input" =~ ^([^[:space:],|，]+)[[:space:],|，]+(.+)$ ]]; then
            new_host=$(normalize_api_host "${BASH_REMATCH[1]}")
            new_key=$(trim_whitespace "${BASH_REMATCH[2]}")
        else
            new_host=$(normalize_api_host "$api_input")
        fi
    fi

    if [[ -z "$new_host" ]]; then
        echo -e "${red}新地址无效，已取消${plain}"
        [[ "$no_menu" == false ]] && before_show_menu
        return 1
    fi

    cp -af "$config_file" "${config_file}.bak"
    [[ -s "$sing_origin" ]] && cp -af "$sing_origin" "${sing_origin}.bak"
    [[ -s "$route_file" ]] && cp -af "$route_file" "${route_file}.bak"

    local updated_via=""
    if command -v python3 >/dev/null 2>&1; then
        python3 - "$config_file" "$sing_origin" "$route_file" "$new_host" "$new_key" <<'PY'
import json, os, sys

cfg_path, sing_path, route_path, new_host, new_key = sys.argv[1:6]

def host_from_url(u):
    u = str(u or "").strip()
    for p in ("https://", "http://"):
        if u.startswith(p):
            u = u[len(p):]
    return u.split("/", 1)[0].split(":", 1)[0].strip().lower()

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
        target = h if (len(parts) < 3 or ".".join(parts[-2:]) in MULTI_TLD) else ".".join(parts[-2:])
        if target not in out:
            out.append(target)
    return out

with open(cfg_path, "r", encoding="utf-8") as f:
    cfg = json.load(f)

old_urls = []
for n in cfg.get("Nodes") or []:
    if isinstance(n, dict) and "ApiHost" in n:
        if n.get("ApiHost"):
            old_urls.append(n["ApiHost"])
        n["ApiHost"] = new_host
        if new_key:
            n["ApiKey"] = new_key

with open(cfg_path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=4, ensure_ascii=False)
    f.write("\n")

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
            existing = {str(d).lower() for r in rules if isinstance(r, dict) and r.get("outbound") == "block" for d in (r.get("domain_suffix") or [])}
            missing = [d for d in block_domains if d not in existing]
            if missing:
                rules.insert(1 if rules else 0, {"domain_suffix": missing, "outbound": "block"})
        with open(sing_path, "w", encoding="utf-8") as f:
            json.dump(so, f, indent=2, ensure_ascii=False)
            f.write("\n")
    except Exception:
        pass

if block_domains and os.path.isfile(route_path) and os.path.getsize(route_path) > 0:
    try:
        with open(route_path, "r", encoding="utf-8") as f:
            rt = json.load(f)
        rules = rt.get("rules")
        if isinstance(rules, list):
            existing = {str(d).lower() for r in rules if isinstance(r, dict) and r.get("outboundTag") == "block" for d in (r.get("domain") or [])}
            missing = [f"domain:{d}" for d in block_domains if f"domain:{d}" not in existing]
            if missing:
                rules.insert(1 if rules else 0, {"outboundTag": "block", "domain": missing})
        with open(route_path, "w", encoding="utf-8") as f:
            json.dump(rt, f, indent=4, ensure_ascii=False)
            f.write("\n")
    except Exception:
        pass
PY
        updated_via="python3"
    elif command -v jq >/dev/null 2>&1; then
        local tmp_cfg
        tmp_cfg=$(mktemp)
        if [[ -n "$new_key" ]]; then
            jq --arg h "$new_host" --arg k "$new_key" '(.Nodes[]? | select(has("ApiHost"))) |= (.ApiHost = $h | .ApiKey = $k)' "$config_file" > "$tmp_cfg"
        else
            jq --arg h "$new_host" '(.Nodes[]? | select(has("ApiHost"))) |= (.ApiHost = $h)' "$config_file" > "$tmp_cfg"
        fi
        if [[ -s "$tmp_cfg" ]]; then
            mv -f "$tmp_cfg" "$config_file"
            updated_via="jq"
        else
            rm -f "$tmp_cfg"
        fi
    fi

    if [[ -z "$updated_via" ]]; then
        local esc_host esc_key
        esc_host=$(printf '%s' "$new_host" | sed 's/[&|\\]/\\&/g')
        sed -i -E "s|(\"ApiHost\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")|\1${esc_host}\2|g" "$config_file"
        if [[ -n "$new_key" ]]; then
            esc_key=$(printf '%s' "$new_key" | sed 's/[&|\\]/\\&/g')
            sed -i -E "s|(\"ApiKey\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")|\1${esc_key}\2|g" "$config_file"
        fi
    fi

    echo -e "${green}已将面板 API 地址更新为：${new_host}${plain}"
    [[ -n "$new_key" ]] && echo -e "${green}已同步更新 API Key：$(mask_secret "$new_key")${plain}"
    restart 0
    check_status
    if [[ $? != 0 && -s "${sing_origin}.bak" ]]; then
        echo -e "${yellow}检测到重启异常，回退 sing_origin.json DNS 后重试...${plain}"
        cp -af "${sing_origin}.bak" "$sing_origin"
        restart 0
    fi

    [[ "$no_menu" == false ]] && before_show_menu
}

# 管理节点落地出站 (支持为指定 NodeID 绑定/移除 socks5:// 或 vless:// 出站，兼容 xray 与 sing 内核)
manage_outbound() {
    local no_menu=false
    if [[ "${1:-}" == "0" ]]; then
        no_menu=true
        shift
    fi

    local config_file="/etc/V2bX/config.json"
    local outbound_file="/etc/V2bX/custom_outbound.json"
    local route_file="/etc/V2bX/route.json"
    local sing_origin="/etc/V2bX/sing_origin.json"

    if [[ ! -s "$config_file" ]]; then
        echo -e "${red}未找到 ${config_file}，请先生成 V2bX 配置文件！${plain}"
        [[ "$no_menu" == false ]] && before_show_menu
        return 1
    fi

    if ! command -v python3 >/dev/null 2>&1; then
        echo -e "${red}当前环境缺少 python3，无法解析落地链接并更新 JSON 配置。请先安装 python3 后重试！${plain}"
        [[ "$no_menu" == false ]] && before_show_menu
        return 1
    fi

    local sub_action="${1:-}"
    local cli_node_id="${2:-}"
    local cli_uri="${3:-}"

    _outbound_py_exec() {
        python3 - "$config_file" "$outbound_file" "$route_file" "$sing_origin" "$@" <<'PY'
import base64
import json
import os
import sys
import urllib.parse

config_file, outbound_file, route_file, sing_origin = sys.argv[1:5]
action = sys.argv[5] if len(sys.argv) > 5 else "list"
arg_node_id = sys.argv[6] if len(sys.argv) > 6 else ""
arg_uri = sys.argv[7] if len(sys.argv) > 7 else ""

def load_json(path, default):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return default
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)

def save_json(path, data):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=4)
        f.write("\n")

def compute_node_tag(node):
    name = (node.get("Name") or "").strip()
    if name:
        return name
    api_host = (node.get("ApiHost") or "").strip()
    ntype = (node.get("NodeType") or "").strip().lower()
    if ntype == "v2ray":
        ntype = "vmess"
    nid = node.get("NodeID")
    return f"[{api_host}]-{ntype}:{nid}"

def mask_secret(s):
    if not s:
        return ""
    if len(s) <= 4:
        return "*" * len(s)
    return s[:2] + "***" + s[-2:]

def describe_outbound(ob, core):
    if not isinstance(ob, dict):
        return "未知"
    if core == "xray":
        proto = ob.get("protocol", "?")
        if proto == "socks":
            srv = (ob.get("settings") or {}).get("servers", [{}])[0]
            addr = srv.get("address", "?")
            port = srv.get("port", "?")
            users = srv.get("users") or []
            auth = f" (user={users[0].get('user','')})" if users else ""
            return f"socks5://{addr}:{port}{auth}"
        if proto == "vless":
            vnext = (ob.get("settings") or {}).get("vnext", [{}])[0]
            addr = vnext.get("address", "?")
            port = vnext.get("port", "?")
            ss = ob.get("streamSettings") or {}
            net = ss.get("network", "tcp")
            sec = ss.get("security", "none")
            return f"vless://{addr}:{port} ({net}/{sec})"
        return proto
    else:
        proto = ob.get("type", "?")
        addr = ob.get("server", "?")
        port = ob.get("server_port", "?")
        if proto == "socks":
            u = ob.get("username", "")
            auth = f" (user={u})" if u else ""
            return f"socks5://{addr}:{port}{auth}"
        if proto == "vless":
            net = (ob.get("transport") or {}).get("type", "tcp")
            tls = ob.get("tls") or {}
            sec = "reality" if (tls.get("reality") or {}).get("enabled") else ("tls" if tls.get("enabled") else "none")
            return f"vless://{addr}:{port} ({net}/{sec})"
        return proto

def parse_socks_uri(uri):
    parsed = urllib.parse.urlsplit(uri)
    scheme = parsed.scheme.lower()
    if scheme not in ("socks5", "socks5h", "socks"):
        raise ValueError("不支持的 socks 协议头")
    host = parsed.hostname
    port = parsed.port
    if not host or not port:
        raise ValueError("socks5 链接缺少主机或端口，格式示例: socks5://user:pass@1.2.3.4:1080")
    user = urllib.parse.unquote(parsed.username) if parsed.username is not None else ""
    password = urllib.parse.unquote(parsed.password) if parsed.password is not None else ""
    # 兼容 socks://base64(user:pass)@host:port 格式
    if scheme == "socks" and user and not password:
        try:
            padded = user + "=" * ((4 - len(user) % 4) % 4)
            decoded = base64.b64decode(padded).decode("utf-8")
            if ":" in decoded:
                user, password = decoded.split(":", 1)
        except Exception:
            pass
    return {"proto": "socks5", "host": host, "port": int(port), "user": user, "pass": password}

def parse_vless_uri(uri):
    parsed = urllib.parse.urlsplit(uri)
    if parsed.scheme.lower() != "vless":
        raise ValueError("不是有效的 vless:// 链接")
    uuid = urllib.parse.unquote(parsed.username or "")
    host = parsed.hostname
    port = parsed.port
    if not uuid or not host or not port:
        raise ValueError("vless 链接缺少 UUID、主机或端口")
    q = {k: v[-1] for k, v in urllib.parse.parse_qs(parsed.query, keep_blank_values=True).items()}
    security = (q.get("security") or "none").lower()
    net = (q.get("type") or "tcp").lower()
    if net == "raw":
        net = "tcp"
    flow = q.get("flow") or ""
    encryption = q.get("encryption") or "none"
    sni = q.get("sni") or q.get("servername") or ""
    fp = q.get("fp") or ""
    alpn = [x.strip() for x in (q.get("alpn") or "").split(",") if x.strip()]
    allow_insecure = (q.get("allowInsecure") or q.get("insecure") or "0").lower() in ("1", "true", "yes")
    pbk = q.get("pbk") or ""
    sid = q.get("sid") or ""
    spx = q.get("spx") or ""
    path = q.get("path") or "/"
    ws_host = q.get("host") or ""
    service_name = q.get("serviceName") or ""
    mode = q.get("mode") or ""
    if security == "reality" and not pbk:
        raise ValueError("VLESS Reality 链接缺少 pbk (publicKey) 参数")
    return {
        "proto": "vless",
        "uuid": uuid,
        "host": host,
        "port": int(port),
        "security": security,
        "network": net,
        "flow": flow,
        "encryption": encryption,
        "sni": sni,
        "fp": fp,
        "alpn": alpn,
        "allow_insecure": allow_insecure,
        "pbk": pbk,
        "sid": sid,
        "spx": spx,
        "path": path,
        "ws_host": ws_host,
        "service_name": service_name,
        "mode": mode,
    }

def build_xray_outbound(tag, info):
    if info["proto"] == "socks5":
        srv = {"address": info["host"], "port": info["port"]}
        if info["user"] or info["pass"]:
            srv["users"] = [{"user": info["user"], "pass": info["pass"]}]
        return {
            "tag": tag,
            "protocol": "socks",
            "settings": {"servers": [srv]},
        }
    # vless
    user_obj = {
        "id": info["uuid"],
        "encryption": info["encryption"] or "none",
    }
    if info["flow"]:
        user_obj["flow"] = info["flow"]
    stream = {"network": info["network"], "security": info["security"]}
    if info["security"] == "tls":
        tls_cfg = {"allowInsecure": info["allow_insecure"]}
        if info["sni"]:
            tls_cfg["serverName"] = info["sni"]
        if info["fp"]:
            tls_cfg["fingerprint"] = info["fp"]
        if info["alpn"]:
            tls_cfg["alpn"] = info["alpn"]
        stream["tlsSettings"] = tls_cfg
    elif info["security"] == "reality":
        stream["realitySettings"] = {
            "show": False,
            "fingerprint": info["fp"] or "chrome",
            "serverName": info["sni"] or info["host"],
            "publicKey": info["pbk"],
            "shortId": info["sid"],
            "spiderX": info["spx"] or "/",
        }
    if info["network"] == "ws":
        ws_cfg = {"path": info["path"] or "/"}
        if info["ws_host"]:
            ws_cfg["headers"] = {"Host": info["ws_host"]}
        stream["wsSettings"] = ws_cfg
    elif info["network"] == "grpc":
        grpc_cfg = {"serviceName": info["service_name"]}
        if info["mode"] == "multi":
            grpc_cfg["multiMode"] = True
        stream["grpcSettings"] = grpc_cfg
    elif info["network"] == "httpupgrade":
        hu_cfg = {"path": info["path"] or "/"}
        if info["ws_host"]:
            hu_cfg["host"] = info["ws_host"]
        stream["httpupgradeSettings"] = hu_cfg
    elif info["network"] in ("xhttp", "splithttp"):
        stream["network"] = "xhttp"
        xh_cfg = {"path": info["path"] or "/"}
        if info["ws_host"]:
            xh_cfg["host"] = info["ws_host"]
        if info["mode"]:
            xh_cfg["mode"] = info["mode"]
        stream["xhttpSettings"] = xh_cfg
    return {
        "tag": tag,
        "protocol": "vless",
        "settings": {
            "vnext": [
                {
                    "address": info["host"],
                    "port": info["port"],
                    "users": [user_obj],
                }
            ]
        },
        "streamSettings": stream,
    }

def build_sing_outbound(tag, info):
    if info["proto"] == "socks5":
        ob = {
            "tag": tag,
            "type": "socks",
            "server": info["host"],
            "server_port": info["port"],
            "version": "5",
        }
        if info["user"]:
            ob["username"] = info["user"]
        if info["pass"]:
            ob["password"] = info["pass"]
        return ob
    # vless
    ob = {
        "tag": tag,
        "type": "vless",
        "server": info["host"],
        "server_port": info["port"],
        "uuid": info["uuid"],
    }
    if info["flow"]:
        ob["flow"] = info["flow"]
    if info["security"] in ("tls", "reality"):
        tls_cfg = {
            "enabled": True,
            "server_name": info["sni"] or info["host"],
            "insecure": info["allow_insecure"],
        }
        if info["alpn"]:
            tls_cfg["alpn"] = info["alpn"]
        if info["fp"] or info["security"] == "reality":
            tls_cfg["utls"] = {"enabled": True, "fingerprint": info["fp"] or "chrome"}
        if info["security"] == "reality":
            tls_cfg["reality"] = {
                "enabled": True,
                "public_key": info["pbk"],
                "short_id": info["sid"],
            }
        ob["tls"] = tls_cfg
    if info["network"] == "ws":
        tr = {"type": "ws", "path": info["path"] or "/"}
        if info["ws_host"]:
            tr["headers"] = {"Host": info["ws_host"]}
        ob["transport"] = tr
    elif info["network"] == "grpc":
        ob["transport"] = {"type": "grpc", "service_name": info["service_name"]}
    elif info["network"] == "httpupgrade":
        tr = {"type": "httpupgrade", "path": info["path"] or "/"}
        if info["ws_host"]:
            tr["host"] = info["ws_host"]
        ob["transport"] = tr
    return ob

cfg = load_json(config_file, {})
nodes = cfg.get("Nodes") or []
if not isinstance(nodes, list) or not nodes:
    print("ERROR: config.json 中没有有效节点", file=sys.stderr)
    sys.exit(2)

xray_obs = load_json(outbound_file, [])
if not isinstance(xray_obs, list):
    xray_obs = []
xray_route = load_json(route_file, {"domainStrategy": "AsIs", "rules": []})
if not isinstance(xray_route, dict):
    xray_route = {"domainStrategy": "AsIs", "rules": []}
xray_route.setdefault("domainStrategy", "AsIs")
xray_route.setdefault("rules", [])

sing_cfg = load_json(sing_origin, {})
if not isinstance(sing_cfg, dict):
    sing_cfg = {}

def get_binding(node):
    core = (node.get("Core") or "xray").lower()
    nid = node.get("NodeID")
    out_tag = f"landing_node_{nid}"
    if core == "xray":
        ob = next((x for x in xray_obs if isinstance(x, dict) and x.get("tag") == out_tag), None)
        return describe_outbound(ob, "xray") if ob else None
    elif core == "sing":
        obs = sing_cfg.get("outbounds") or []
        ob = next((x for x in obs if isinstance(x, dict) and x.get("tag") == out_tag), None)
        return describe_outbound(ob, "sing") if ob else None
    return None

if action == "list":
    for idx, n in enumerate(nodes, 1):
        nid = n.get("NodeID")
        core = (n.get("Core") or "xray").lower()
        ntype = n.get("NodeType") or "?"
        tag = compute_node_tag(n)
        bind = get_binding(n)
        status = f"已绑定 -> {bind}" if bind else "未绑定 (直连)"
        if core not in ("xray", "sing"):
            status = f"当前核心 {core} 不支持自定义落地出站"
        print(f"  [{idx}] NodeID={nid} | Core={core} | 协议={ntype} | 落地={status}")
    sys.exit(0)

if action == "default_node":
    if len(nodes) == 1:
        print(nodes[0].get("NodeID", ""))
    sys.exit(0)

# Match target node(s) by NodeID
try:
    target_nid = int(arg_node_id)
except Exception:
    print(f"ERROR: 无效的 NodeID: {arg_node_id}", file=sys.stderr)
    sys.exit(3)

matched = [n for n in nodes if int(n.get("NodeID", -1)) == target_nid]
if not matched:
    print(f"ERROR: 在 config.json 中未找到 NodeID={target_nid}", file=sys.stderr)
    sys.exit(4)

node = matched[0]
core = (node.get("Core") or "xray").lower()
if core not in ("xray", "sing"):
    print(f"ERROR: NodeID={target_nid} 使用的是 {core} 核心，不支持通过 route.json/sing_origin.json 绑定落地出站（如需支持请改用 sing 核心）", file=sys.stderr)
    sys.exit(5)

in_tag = compute_node_tag(node)
out_tag = f"landing_node_{target_nid}"

if action == "set":
    uri = arg_uri.strip()
    low = uri.lower()
    if low.startswith(("socks5://", "socks5h://", "socks://")):
        info = parse_socks_uri(uri)
    elif low.startswith("vless://"):
        info = parse_vless_uri(uri)
    else:
        print("ERROR: 仅支持 socks5://、socks:// 或 vless:// 开头的落地链接", file=sys.stderr)
        sys.exit(6)

    if core == "xray":
        # Ensure config.json xray core points to OutboundConfigPath & RouteConfigPath
        cfg_changed = False
        for c in cfg.get("Cores") or []:
            if isinstance(c, dict) and (c.get("Type") or "").lower() == "xray":
                if not c.get("OutboundConfigPath"):
                    c["OutboundConfigPath"] = outbound_file
                    cfg_changed = True
                if not c.get("RouteConfigPath"):
                    c["RouteConfigPath"] = route_file
                    cfg_changed = True
        if cfg_changed:
            save_json(config_file, cfg)

        # Update custom_outbound.json (keep default freedom outbound at index 0)
        new_ob = build_xray_outbound(out_tag, info)
        xray_obs = [x for x in xray_obs if not (isinstance(x, dict) and x.get("tag") == out_tag)]
        xray_obs.append(new_ob)
        save_json(outbound_file, xray_obs)

        # Update route.json: remove old rule for this out_tag / in_tag and insert BEFORE any catch-all rule (e.g. IPv4_out network=udp,tcp)
        rules = []
        for r in xray_route.get("rules") or []:
            if isinstance(r, dict) and (r.get("outboundTag") == out_tag or (r.get("inboundTag") == [in_tag] and r.get("outboundTag", "").startswith("landing_node_"))):
                continue
            rules.append(r)
        new_rule = {
            "type": "field",
            "inboundTag": [in_tag],
            "outboundTag": out_tag,
        }
        insert_pos = len(rules)
        for i, r in enumerate(rules):
            if isinstance(r, dict) and r.get("outboundTag") != "block" and not r.get("inboundTag") and set(r.keys()) <= {"type", "outboundTag", "network"}:
                insert_pos = i
                break
        rules.insert(insert_pos, new_rule)
        xray_route["rules"] = rules
        save_json(route_file, xray_route)
        print(f"OK|xray|{target_nid}|{in_tag}|{out_tag}|{describe_outbound(new_ob, 'xray')}")
    else:
        # sing core
        if not sing_cfg:
            print("ERROR: 未找到有效的 sing_origin.json，请先生成 sing 核心配置", file=sys.stderr)
            sys.exit(7)
        cfg_changed = False
        for c in cfg.get("Cores") or []:
            if isinstance(c, dict) and (c.get("Type") or "").lower() == "sing":
                if not c.get("OriginalPath"):
                    c["OriginalPath"] = sing_origin
                    cfg_changed = True
        if cfg_changed:
            save_json(config_file, cfg)

        new_ob = build_sing_outbound(out_tag, info)
        obs = [x for x in (sing_cfg.get("outbounds") or []) if not (isinstance(x, dict) and x.get("tag") == out_tag)]
        obs.append(new_ob)
        sing_cfg["outbounds"] = obs

        route_obj = sing_cfg.setdefault("route", {})
        old_rules = route_obj.get("rules") or []
        clean_rules = []
        for r in old_rules:
            if isinstance(r, dict) and (r.get("outbound") == out_tag or (r.get("inbound") == [in_tag] and str(r.get("outbound", "")).startswith("landing_node_"))):
                continue
            clean_rules.append(r)
        new_rule = {"inbound": [in_tag], "outbound": out_tag}
        # Insert BEFORE the catch-all direct rule (e.g., {"outbound": "direct", "network": ["udp","tcp"]})
        insert_pos = len(clean_rules)
        for i, r in enumerate(clean_rules):
            if isinstance(r, dict) and r.get("outbound") == "direct" and set(r.keys()) <= {"outbound", "network"}:
                insert_pos = i
                break
        clean_rules.insert(insert_pos, new_rule)
        route_obj["rules"] = clean_rules
        save_json(sing_origin, sing_cfg)
        print(f"OK|sing|{target_nid}|{in_tag}|{out_tag}|{describe_outbound(new_ob, 'sing')}")
    sys.exit(0)

if action == "del":
    removed = False
    if core == "xray":
        new_obs = [x for x in xray_obs if not (isinstance(x, dict) and x.get("tag") == out_tag)]
        if len(new_obs) != len(xray_obs):
            save_json(outbound_file, new_obs)
            removed = True
        old_rules = xray_route.get("rules") or []
        new_rules = [r for r in old_rules if not (isinstance(r, dict) and (r.get("outboundTag") == out_tag or (r.get("inboundTag") == [in_tag] and r.get("outboundTag", "").startswith("landing_node_"))))]
        if len(new_rules) != len(old_rules):
            xray_route["rules"] = new_rules
            save_json(route_file, xray_route)
            removed = True
    else:
        obs = sing_cfg.get("outbounds") or []
        new_obs = [x for x in obs if not (isinstance(x, dict) and x.get("tag") == out_tag)]
        if len(new_obs) != len(obs):
            sing_cfg["outbounds"] = new_obs
            removed = True
        route_obj = sing_cfg.get("route") or {}
        old_rules = route_obj.get("rules") or []
        new_rules = [r for r in old_rules if not (isinstance(r, dict) and (r.get("outbound") == out_tag or (r.get("inbound") == [in_tag] and str(r.get("outbound", "")).startswith("landing_node_"))))]
        if len(new_rules) != len(old_rules):
            route_obj["rules"] = new_rules
            sing_cfg["route"] = route_obj
            removed = True
        if removed:
            save_json(sing_origin, sing_cfg)
    if removed:
        print(f"DEL_OK|{core}|{target_nid}|{out_tag}")
    else:
        print(f"DEL_NONE|{core}|{target_nid}|{out_tag}")
    sys.exit(0)
PY
    }

    _outbound_backup() {
        cp -af "$config_file" "${config_file}.outbound.bak" 2>/dev/null || true
        [[ -s "$outbound_file" ]] && cp -af "$outbound_file" "${outbound_file}.outbound.bak" 2>/dev/null || true
        [[ -s "$route_file" ]] && cp -af "$route_file" "${route_file}.outbound.bak" 2>/dev/null || true
        [[ -s "$sing_origin" ]] && cp -af "$sing_origin" "${sing_origin}.outbound.bak" 2>/dev/null || true
    }

    _outbound_rollback() {
        [[ -s "${config_file}.outbound.bak" ]] && cp -af "${config_file}.outbound.bak" "$config_file" 2>/dev/null || true
        [[ -s "${outbound_file}.outbound.bak" ]] && cp -af "${outbound_file}.outbound.bak" "$outbound_file" 2>/dev/null || true
        [[ -s "${route_file}.outbound.bak" ]] && cp -af "${route_file}.outbound.bak" "$route_file" 2>/dev/null || true
        [[ -s "${sing_origin}.outbound.bak" ]] && cp -af "${sing_origin}.outbound.bak" "$sing_origin" 2>/dev/null || true
    }

    # Ensure support files exist if xray/sing is in config.json
    if grep -qi '"xray"' "$config_file" 2>/dev/null; then
        write_xray_support_files false
    fi
    if grep -qi '"sing"' "$config_file" 2>/dev/null; then
        write_sing_support_files false
    fi

    # Direct CLI mode: V2bX outbound list | set <NodeID> <URI> | del <NodeID>
    if [[ "$sub_action" == "list" || "$sub_action" == "ls" ]]; then
        echo -e "${yellow}当前节点及落地出站状态：${plain}"
        _outbound_py_exec list
        return $?
    elif [[ "$sub_action" == "set" || "$sub_action" == "add" ]]; then
        if [[ -z "$cli_node_id" || -z "$cli_uri" ]]; then
            echo -e "${red}用法: V2bX outbound set <NodeID> <socks5://... 或 vless://...>${plain}"
            return 1
        fi
        _outbound_backup
        local res
        if ! res=$(_outbound_py_exec set "$cli_node_id" "$cli_uri"); then
            _outbound_rollback
            return 1
        fi
        IFS='|' read -r _ r_core r_nid r_intag r_outtag r_desc <<< "$res"
        echo -e "${green}已为 NodeID=${r_nid} (${r_core}) 绑定落地出站：${r_desc}${plain}"
        echo -e "  入站标签 (inboundTag): ${yellow}${r_intag}${plain} -> 出站标签: ${green}${r_outtag}${plain}"
        restart 0
        check_status
        if [[ $? != 0 ]]; then
            echo -e "${red}检测到 V2bX 启动失败，正在自动回滚配置并重启...${plain}"
            _outbound_rollback
            restart 0
            return 1
        fi
        echo -e "${green}V2bX 重启成功，落地出站已生效！${plain}"
        return 0
    elif [[ "$sub_action" == "del" || "$sub_action" == "rm" || "$sub_action" == "remove" ]]; then
        if [[ -z "$cli_node_id" ]]; then
            echo -e "${red}用法: V2bX outbound del <NodeID>${plain}"
            return 1
        fi
        _outbound_backup
        local res
        if ! res=$(_outbound_py_exec del "$cli_node_id"); then
            _outbound_rollback
            return 1
        fi
        if [[ "$res" == DEL_NONE* ]]; then
            echo -e "${yellow}NodeID=${cli_node_id} 当前未绑定落地出站，无需移除。${plain}"
            return 0
        fi
        echo -e "${green}已移除 NodeID=${cli_node_id} 的落地出站配置，正在重启 V2bX...${plain}"
        restart 0
        echo -e "${green}已恢复直连出站！${plain}"
        return 0
    fi

    # Interactive mode
    echo -e "${yellow}========== 节点落地出站管理 (类似 3x-ui 出站分流) ==========${plain}"
    if ! _outbound_py_exec list; then
        [[ "$no_menu" == false ]] && before_show_menu
        return 1
    fi
    echo -e "------------------------------------------------------------"
    echo -e "  ${green}1.${plain} 绑定 / 修改节点落地出站 (粘贴 socks5:// 或 vless:// 链接)"
    echo -e "  ${green}2.${plain} 移除节点落地出站 (恢复直连)"
    echo -e "  ${green}0.${plain} 返回主菜单"
    echo ""
    local op=""
    read -rp "请选择操作 [0-2]: " op
    case "$op" in
        1)
            local def_nid="" target_nid="" uri_input=""
            def_nid=$(_outbound_py_exec default_node 2>/dev/null || true)
            if [[ -n "$def_nid" ]]; then
                read -rp "请输入要绑定落地的 NodeID (默认 ${def_nid}): " target_nid
                target_nid=${target_nid:-$def_nid}
            else
                read -rp "请输入要绑定落地的 NodeID: " target_nid
            fi
            target_nid=$(trim_whitespace "$target_nid")
            if [[ -z "$target_nid" ]]; then
                echo -e "${red}未输入 NodeID，已取消${plain}"
                [[ "$no_menu" == false ]] && before_show_menu
                return 1
            fi
            echo -e "${yellow}支持格式：${plain}"
            echo -e "  - ${green}socks5://用户名:密码@IP:端口${plain} (也支持无密码 socks5://IP:端口)"
            echo -e "  - ${green}vless://UUID@域名或IP:端口?security=reality|tls&type=tcp|ws|grpc...${plain}"
            read -rp "请粘贴落地节点链接: " uri_input
            uri_input=$(trim_whitespace "$uri_input")
            if [[ -z "$uri_input" ]]; then
                echo -e "${red}未输入落地链接，已取消${plain}"
                [[ "$no_menu" == false ]] && before_show_menu
                return 1
            fi
            _outbound_backup
            local res=""
            if ! res=$(_outbound_py_exec set "$target_nid" "$uri_input"); then
                _outbound_rollback
                [[ "$no_menu" == false ]] && before_show_menu
                return 1
            fi
            IFS='|' read -r _ r_core r_nid r_intag r_outtag r_desc <<< "$res"
            echo -e "${green}配置已写入！${plain}"
            echo -e "  NodeID     : ${green}${r_nid}${plain} (核心: ${r_core})"
            echo -e "  入站标签   : ${yellow}${r_intag}${plain}"
            echo -e "  落地出站   : ${green}${r_desc}${plain} (tag: ${r_outtag})"
            restart 0
            check_status
            if [[ $? != 0 ]]; then
                echo -e "${red}检测到 V2bX 重启失败，已自动回滚到修改前配置并重启！请检查落地链接参数是否正确。${plain}"
                _outbound_rollback
                restart 0
                [[ "$no_menu" == false ]] && before_show_menu
                return 1
            fi
            echo -e "${green}V2bX 重启成功！NodeID=${r_nid} 现已通过落地节点出站（对所有客户端透明生效，落地密码不暴露）。${plain}"
            ;;
        2)
            local def_nid="" target_nid=""
            def_nid=$(_outbound_py_exec default_node 2>/dev/null || true)
            if [[ -n "$def_nid" ]]; then
                read -rp "请输入要移除落地的 NodeID (默认 ${def_nid}): " target_nid
                target_nid=${target_nid:-$def_nid}
            else
                read -rp "请输入要移除落地的 NodeID: " target_nid
            fi
            target_nid=$(trim_whitespace "$target_nid")
            if [[ -z "$target_nid" ]]; then
                echo -e "${red}未输入 NodeID，已取消${plain}"
                [[ "$no_menu" == false ]] && before_show_menu
                return 1
            fi
            _outbound_backup
            local res=""
            if ! res=$(_outbound_py_exec del "$target_nid"); then
                _outbound_rollback
                [[ "$no_menu" == false ]] && before_show_menu
                return 1
            fi
            if [[ "$res" == DEL_NONE* ]]; then
                echo -e "${yellow}NodeID=${target_nid} 当前未绑定落地出站。${plain}"
            else
                echo -e "${green}已移除 NodeID=${target_nid} 的落地出站配置，正在重启 V2bX...${plain}"
                restart 0
                echo -e "${green}已恢复直连出站！${plain}"
            fi
            ;;
        0|"")
            ;;
        *)
            echo -e "${red}无效选择${plain}"
            ;;
    esac

    [[ "$no_menu" == false ]] && before_show_menu
}

# 放开防火墙端口
open_ports() {
    systemctl stop firewalld.service 2>/dev/null
    systemctl disable firewalld.service 2>/dev/null
    setenforce 0 2>/dev/null
    ufw disable 2>/dev/null
    iptables -P INPUT ACCEPT 2>/dev/null
    iptables -P FORWARD ACCEPT 2>/dev/null
    iptables -P OUTPUT ACCEPT 2>/dev/null
    iptables -t nat -F 2>/dev/null
    iptables -t mangle -F 2>/dev/null
    iptables -F 2>/dev/null
    iptables -X 2>/dev/null
    netfilter-persistent save 2>/dev/null
    echo -e "${green}放开防火墙端口成功！${plain}"
}

show_usage() {
    echo "V2bX 管理脚本使用方法: "
    echo "------------------------------------------"
    echo "V2bX              - 显示管理菜单 (功能更多)"
    echo "V2bX start        - 启动 V2bX"
    echo "V2bX stop         - 停止 V2bX"
    echo "V2bX restart      - 重启 V2bX"
    echo "V2bX status       - 查看 V2bX 状态"
    echo "V2bX enable       - 设置 V2bX 开机自启"
    echo "V2bX disable      - 取消 V2bX 开机自启"
    echo "V2bX log          - 查看 V2bX 日志"
    echo "V2bX x25519       - 生成 x25519 密钥"
    echo "V2bX generate     - 生成 V2bX 配置文件"
    echo "V2bX add          - 新增节点 (保留已有节点，复用地址/密钥/证书)"
    echo "V2bX setapi [URL] - 一键修改面板API地址 (可选附带新Key，自动加固并重启)"
    echo "V2bX outbound     - 配置节点落地出站 (支持 socks5:// 和 vless://，也可 V2bX outbound set <ID> <链接>)"
    echo "V2bX cert         - 申请/续签 HTTP 证书 (自动暂停并恢复80端口服务)"
    echo "V2bX update       - 更新 V2bX"
    echo "V2bX update x.x.x - 安装 V2bX 指定版本"
    echo "V2bX install      - 安装 V2bX"
    echo "V2bX uninstall    - 卸载 V2bX"
    echo "V2bX version      - 查看 V2bX 版本"
    echo "------------------------------------------"
}

show_menu() {
    echo -e "
  ${green}V2bX 后端管理脚本，${plain}${red}后端备份wyusgw${plain}
--- https://github.com/wyusgw/V2bX ---
  ${green}0.${plain} 修改配置
————————————————
  ${green}1.${plain} 安装 V2bX
  ${green}2.${plain} 更新 V2bX
  ${green}3.${plain} 卸载 V2bX
————————————————
  ${green}4.${plain} 启动 V2bX
  ${green}5.${plain} 停止 V2bX
  ${green}6.${plain} 重启 V2bX
  ${green}7.${plain} 查看 V2bX 状态
  ${green}8.${plain} 查看 V2bX 日志
————————————————
  ${green}9.${plain} 设置 V2bX 开机自启
  ${green}10.${plain} 取消 V2bX 开机自启
————————————————
  ${green}11.${plain} 一键安装 bbr (最新内核)
  ${green}12.${plain} 查看 V2bX 版本
  ${green}13.${plain} 生成 X25519 密钥
  ${green}14.${plain} 升级 V2bX 维护脚本
  ${green}15.${plain} 生成 V2bX 配置文件 (覆盖重生成)
  ${green}16.${plain} 放行 VPS 的所有网络端口
  ${green}17.${plain} 申请/续签证书 (自动暂停并恢复80端口服务)
  ${green}18.${plain} 新增节点 (保留已有节点，复用地址/密钥/证书)
  ${green}19.${plain} 一键修改面板 API 地址 (保留所有节点/证书并重启)
  ${green}20.${plain} 配置节点落地出站 (绑定/移除 socks5:// 或 vless:// 落地)
  ${green}21.${plain} 退出脚本
 "
 #后续更新可加入上方字符串中
    show_status
    echo && read -rp "请输入选择 [0-21]: " num

    case "${num}" in
        0) config ;;
        1) check_uninstall && install ;;
        2) check_install && update ;;
        3) check_install && uninstall ;;
        4) check_install && start ;;
        5) check_install && stop ;;
        6) check_install && restart ;;
        7) check_install && status ;;
        8) check_install && show_log ;;
        9) check_install && enable ;;
        10) check_install && disable ;;
        11) install_bbr ;;
        12) check_install && show_V2bX_version ;;
        13) check_install && generate_x25519_key ;;
        14) update_shell ;;
        15) generate_config_file ;;
        16) open_ports ;;
        17) check_install && apply_cert ;;
        18) add_node ;;
        19) change_api_host ;;
        20) manage_outbound ;;
        21) exit ;;
        *) echo -e "${red}请输入正确的数字 [0-21]${plain}" ;;
    esac
}


if [[ $# > 0 ]]; then
    case $1 in
        "start") check_install 0 && start 0 ;;
        "stop") check_install 0 && stop 0 ;;
        "restart") check_install 0 && restart 0 ;;
        "status") check_install 0 && status 0 ;;
        "enable") check_install 0 && enable 0 ;;
        "disable") check_install 0 && disable 0 ;;
        "log") check_install 0 && show_log 0 ;;
        "update") check_install 0 && update 0 $2 ;;
        "config") config $* ;;
        "generate") generate_config_file ;;
        "add"|"add_node"|"addnode") add_node 0 ;;
        "setapi"|"api"|"host") shift; change_api_host 0 "$@" ;;
        "outbound"|"out"|"landing") shift; manage_outbound 0 "$@" ;;
        "cert") check_install 0 && apply_cert 0 ;;
        "install") check_uninstall 0 && install 0 ;;
        "uninstall") check_install 0 && uninstall 0 ;;
        "x25519") check_install 0 && generate_x25519_key 0 ;;
        "version") check_install 0 && show_V2bX_version 0 ;;
        "update_shell") update_shell ;;
        *) show_usage
    esac
else
    show_menu
fi
