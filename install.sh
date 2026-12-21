#!/bin/bash

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
plain='\033[0m'

cur_dir=$(pwd)

# check root
[[ $EUID -ne 0 ]] && echo -e "${red}错误：${plain} 必须使用root用户运行此脚本！\n" && exit 1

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

arch=$(uname -m)

if [[ $arch == "x86_64" || $arch == "x64" || $arch == "amd64" ]]; then
    arch="64"
elif [[ $arch == "aarch64" || $arch == "arm64" ]]; then
    arch="arm64-v8a"
elif [[ $arch == "s390x" ]]; then
    arch="s390x"
else
    arch="64"
    echo -e "${red}检测架构失败，使用默认架构: ${arch}${plain}"
fi

echo "架构: ${arch}"

if [ "$(getconf WORD_BIT)" != '32' ] && [ "$(getconf LONG_BIT)" != '64' ] ; then
    echo "本软件不支持 32 位系统(x86)，请使用 64 位系统(x86_64)，如果检测有误，请联系作者"
    exit 2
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

install_base() {
    local missing_pkgs=()
    local need_ca_update=false

    command -v wget >/dev/null 2>&1 || missing_pkgs+=("wget")
    command -v curl >/dev/null 2>&1 || missing_pkgs+=("curl")
    command -v unzip >/dev/null 2>&1 || missing_pkgs+=("unzip")
    command -v tar >/dev/null 2>&1 || missing_pkgs+=("tar")
    command -v socat >/dev/null 2>&1 || missing_pkgs+=("socat")

    if [[ x"${release}" != x"alpine" ]]; then
        if ! command -v crontab >/dev/null 2>&1; then
            if [[ x"${release}" == x"centos" ]]; then
                missing_pkgs+=("crontabs")
            else
                missing_pkgs+=("cron")
            fi
        fi
    fi

    if [[ ! -s /etc/ssl/certs/ca-certificates.crt && ! -s /etc/pki/tls/certs/ca-bundle.crt && ! -s /etc/ssl/cert.pem ]]; then
        missing_pkgs+=("ca-certificates")
        need_ca_update=true
    fi

    if [[ ${#missing_pkgs[@]} -eq 0 ]]; then
        echo -e "${green}基础依赖已满足，跳过包管理器更新${plain}"
        return 0
    fi

    echo -e "${yellow}正在安装缺失依赖: ${missing_pkgs[*]}${plain}"

    if [[ x"${release}" == x"centos" ]]; then
        yum install -y epel-release "${missing_pkgs[@]}" >/dev/null 2>&1
        if [[ $need_ca_update == true ]]; then
            update-ca-trust force-enable >/dev/null 2>&1
        fi
    elif [[ x"${release}" == x"alpine" ]]; then
        apk add --no-cache "${missing_pkgs[@]}" >/dev/null 2>&1
        if [[ $need_ca_update == true ]]; then
            update-ca-certificates >/dev/null 2>&1
        fi
    elif [[ x"${release}" == x"debian" || x"${release}" == x"ubuntu" ]]; then
        export DEBIAN_FRONTEND=noninteractive
        export NEEDRESTART_MODE=a
        export NEEDRESTART_SUSPEND=1
        local apt_conf
        apt_conf=$(mktemp)
        cat <<'EOF' > "$apt_conf"
#clear APT::Update::Post-Invoke-Success;
#clear APT::Update::Post-Invoke;
#clear APT::Update::Post-Invoke-Stats;
#clear DPkg::Post-Invoke;
EOF
        apt-get -c "$apt_conf" update -y -qq
        apt-get -c "$apt_conf" install -y -qq --no-install-recommends \
            -o Dpkg::Options::="--force-confdef" \
            -o Dpkg::Options::="--force-confold" \
            "${missing_pkgs[@]}"
        rm -f "$apt_conf"
        if [[ $need_ca_update == true ]]; then
            update-ca-certificates >/dev/null 2>&1
        fi
    elif [[ x"${release}" == x"arch" ]]; then
        pacman -Sy --noconfirm >/dev/null 2>&1
        pacman -S --noconfirm --needed "${missing_pkgs[@]}" >/dev/null 2>&1
    fi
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

install_V2bX() {
    if [[ -e /usr/local/V2bX/ ]]; then
        rm -rf /usr/local/V2bX/
    fi

    mkdir /usr/local/V2bX/ -p
    cd /usr/local/V2bX/

    if  [ $# == 0 ] ;then
        last_version=$(curl -fsSL --connect-timeout 10 --max-time 30 "https://api.github.com/repos/wyusgw/V2bX/releases/latest" | grep '"tag_name":' | sed -E 's/.*"([^"]+)".*/\1/')
        if [[ ! -n "$last_version" ]]; then
            echo -e "${red}检测 V2bX 版本失败，可能是超出 Github API 限制，请稍后再试，或手动指定 V2bX 版本安装${plain}"
            exit 1
        fi
        echo -e "检测到 V2bX 最新版本：${last_version}，开始安装"
        wget --no-check-certificate --tries=3 --timeout=15 --progress=bar:force -O /usr/local/V2bX/V2bX-linux.zip https://github.com/wyusgw/V2bX/releases/download/${last_version}/V2bX-linux-${arch}.zip
        if [[ $? -ne 0 ]]; then
            echo -e "${red}下载 V2bX 失败，请确保你的服务器能够下载 Github 的文件${plain}"
            exit 1
        fi
    else
        last_version=$1
        url="https://github.com/wyusgw/V2bX/releases/download/${last_version}/V2bX-linux-${arch}.zip"
        echo -e "开始安装 V2bX $1"
        wget --no-check-certificate --tries=3 --timeout=15 --progress=bar:force -O /usr/local/V2bX/V2bX-linux.zip ${url}
        if [[ $? -ne 0 ]]; then
            echo -e "${red}下载 V2bX $1 失败，请确保此版本存在${plain}"
            exit 1
        fi
    fi

    unzip -o -q V2bX-linux.zip
    rm V2bX-linux.zip -f
    chmod +x V2bX
    mkdir /etc/V2bX/ -p
    cp geoip.dat /etc/V2bX/
    cp geosite.dat /etc/V2bX/
    if [[ x"${release}" == x"alpine" ]]; then
        rm /etc/init.d/V2bX -f
        cat <<EOF > /etc/init.d/V2bX
#!/sbin/openrc-run

name="V2bX"
description="V2bX"

command="/usr/local/V2bX/V2bX"
command_args="server"
command_user="root"

pidfile="/run/V2bX.pid"
command_background="yes"

depend() {
        need net
}
EOF
        chmod +x /etc/init.d/V2bX
        rc-update add V2bX default
        echo -e "${green}V2bX ${last_version}${plain} 安装完成，已设置开机自启"
    else
        local safe_nofile limit_lines=""
        safe_nofile=$(get_safe_nofile)
        pid1_limit_is_unlimited "Max address space" && limit_lines+="LimitAS=infinity"$'\n'
        pid1_limit_is_unlimited "Max resident set" && limit_lines+="LimitRSS=infinity"$'\n'
        pid1_limit_is_unlimited "Max core file size" && limit_lines+="LimitCORE=infinity"$'\n'
        limit_lines+="LimitNOFILE=${safe_nofile}"

        rm /etc/systemd/system/V2bX.service -f
        cat <<EOF > /etc/systemd/system/V2bX.service
[Unit]
Description=V2bX Service
After=network.target nss-lookup.target
Wants=network.target

[Service]
User=root
Group=root
Type=simple
${limit_lines}
WorkingDirectory=/usr/local/V2bX/
ExecStart=/usr/local/V2bX/V2bX server
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl stop V2bX >/dev/null 2>&1 || true
        systemctl enable V2bX
        echo -e "${green}V2bX ${last_version}${plain} 安装完成，已设置开机自启 (LimitNOFILE=${safe_nofile})"
    fi

    if [[ ! -f /etc/V2bX/dns.json ]]; then
        cp dns.json /etc/V2bX/
    fi
    if [[ ! -f /etc/V2bX/route.json ]]; then
        cp route.json /etc/V2bX/
    fi
    if [[ ! -f /etc/V2bX/custom_outbound.json ]]; then
        cp custom_outbound.json /etc/V2bX/
    fi
    if [[ ! -f /etc/V2bX/custom_inbound.json ]]; then
        cp custom_inbound.json /etc/V2bX/
    fi
    curl -fsSL --connect-timeout 10 --max-time 30 https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/V2bX.sh | tr -d '\r' > /usr/bin/V2bX
    chmod +x /usr/bin/V2bX
    rm -f /usr/bin/v2bx
    ln -sf /usr/bin/V2bX /usr/bin/v2bx
    chmod +x /usr/bin/v2bx

    if [[ ! -f /etc/V2bX/config.json ]]; then
        cp config.json /etc/V2bX/
        echo -e ""
        echo -e "全新安装，请先参看教程：https://v2bx.v-50.me/，配置必要的内容"
        first_install=true
    else
        /usr/bin/V2bX restart
        first_install=false
    fi
    cd $cur_dir
    rm -f install.sh
    echo -e ""
    echo "V2bX 管理脚本使用方法 (兼容使用V2bX执行，大小写不敏感): "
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
    echo "V2bX cert         - 申请/续签 HTTP 证书 (自动暂停并恢复80端口服务)"
    echo "V2bX update       - 更新 V2bX"
    echo "V2bX update x.x.x - 更新 V2bX 指定版本"
    echo "V2bX install      - 安装 V2bX"
    echo "V2bX uninstall    - 卸载 V2bX"
    echo "V2bX version      - 查看 V2bX 版本"
    echo "------------------------------------------"
    # 首次安装询问是否生成配置文件
    if [[ $first_install == true ]]; then
        if [[ -t 0 ]]; then
            read -rp "检测到你为第一次安装V2bX,是否自动直接生成配置文件？(y/n): " if_generate
        elif [[ -r /dev/tty ]]; then
            read -rp "检测到你为第一次安装V2bX,是否自动直接生成配置文件？(y/n): " if_generate </dev/tty
        else
            if_generate="n"
        fi
        if [[ $if_generate == [Yy] ]]; then
            curl -fsSL --connect-timeout 10 --max-time 30 https://raw.githubusercontent.com/scssw/vbx/refs/heads/main/initconfig.sh | tr -d '\r' > ./initconfig.sh
            source ./initconfig.sh
            rm -f ./initconfig.sh
            if [[ -t 0 ]]; then
                generate_config_file
            elif [[ -r /dev/tty ]]; then
                generate_config_file </dev/tty
            fi
        fi
    fi
}

echo -e "${green}开始安装${plain}"
install_base
install_V2bX $1
