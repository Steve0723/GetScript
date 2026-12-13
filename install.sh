#!/usr/bin/env bash
#
# 合并安装管理脚本
#   - EasyTier 模块（来自 Steve0723/easytier-installer v1.3.1）
#   - Certbot 模块（来自 Steve0723/certbot-installer）
#
# 一键运行：
#   sudo bash -c "$(curl -fsSL <raw-url>/install.sh)"
#
# 新增模块步骤：
#   1. 编写模块函数，统一使用模块前缀（如 xx_xxx），避免与现有函数重名；
#   2. 编写模块入口函数 xx_menu，提供自己的子菜单，"0) 返回主菜单"；
#   3. 在“模块注册”区域调用 register_module <id> <显示名> <入口函数>。
#
set -Eeuo pipefail

SCRIPT_VERSION="1.0.0"
SCRIPT_NAME="install.sh"

CURL_BIN=""
WGET_BIN=""

# Certbot 模块可选的默认域名（第一个位置参数）
CERTBOT_DOMAIN=""

# ====================================================================
# 公共内核
# ====================================================================

log() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"
}

warn() {
    printf '警告：%s\n' "$*" >&2
}

die() {
    printf '错误：%s\n' "$*" >&2
    exit 1
}

trim() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "${value}"
}

require_root() {
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        die "请使用 root 权限运行：sudo bash ${SCRIPT_NAME}"
    fi
}

# 探测可用的下载工具，结果写入 CURL_BIN / WGET_BIN
detect_download_tool() {
    if [[ -n ${CURL_BIN} || -n ${WGET_BIN} ]]; then
        return 0
    fi

    if command -v curl >/dev/null 2>&1; then
        CURL_BIN="$(command -v curl)"
    elif command -v wget >/dev/null 2>&1; then
        WGET_BIN="$(command -v wget)"
    else
        return 1
    fi
}

install_system_packages() {
    local packages=("$@")

    if [[ ${#packages[@]} -eq 0 ]]; then
        return 0
    fi

    log "检测到缺少系统依赖：${packages[*]}"

    if command -v apt-get >/dev/null 2>&1; then
        log "更新 apt 软件包索引"
        apt-get update
        DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y "${packages[@]}"
    elif command -v yum >/dev/null 2>&1; then
        yum install -y "${packages[@]}"
    elif command -v zypper >/dev/null 2>&1; then
        zypper --non-interactive install "${packages[@]}"
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm "${packages[@]}"
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache "${packages[@]}"
    else
        die "无法自动安装系统依赖：${packages[*]}，请手动安装后重试"
    fi

    log "系统依赖安装完成"
}

# ====================================================================
# 模块注册表（新增模块在这里登记）
# ====================================================================

MODULE_IDS=()
MODULE_LABELS=()
MODULE_ENTRIES=()

register_module() {
    MODULE_IDS+=("$1")
    MODULE_LABELS+=("$2")
    MODULE_ENTRIES+=("$3")
}

# ====================================================================
# 模块：EasyTier
# ====================================================================

ET_MODULE_VERSION="1.3.1"

ET_REPO="EasyTier/EasyTier"
GITHUB_API_BASE="${GITHUB_API_BASE:-https://api.github.com}"
GITHUB_DOWNLOAD_BASE="${GITHUB_DOWNLOAD_BASE:-https://github.com}"
ET_WORK_DIR="/etc/easytier"
ET_BIN_DIR="/usr/bin"
ET_SERVICE_NAME="easytier"
ET_SERVICE_FILE="/etc/systemd/system/${ET_SERVICE_NAME}.service"
ET_COMPOSE_DIR="${COMPOSE_DIR:-/opt/easytier}"
ET_COMPOSE_FILE="${ET_COMPOSE_DIR}/docker-compose.yml"
ET_DATA_DIR="/etc/easytier"
ET_CONTAINER_NAME="easytier"
TIME_ZONE="${TIME_ZONE:-Asia/Shanghai}"
ET_CLIENT_BINARIES=(easytier-core easytier-cli easytier-web easytier-web-embed)
ET_COMPOSE_CMD=()

# Web 控制台（easytier-web-embed）
ET_WEB_SERVICE_NAME="easytier-web"
ET_WEB_CONTAINER_NAME="easytier-web"
ET_WEB_DATA_DIR="${EASYTIER_WEB_DATA_DIR:-/opt/easytier-web}"
ET_WEB_API_PORT="${EASYTIER_WEB_PORT:-11211}"
ET_WEB_CONFIG_PORT="${EASYTIER_WEB_CONFIG_PORT:-22020}"
ET_WEB_CONFIG_PROTOCOL="${EASYTIER_WEB_CONFIG_PROTOCOL:-udp}"
ET_WEB_DEFAULT_ENABLED="${EASYTIER_WEB_CONSOLE:-y}"

et_download_to() {
    local url="$1"
    local output="$2"

    if [[ -n ${CURL_BIN} ]]; then
        "${CURL_BIN}" -fL --retry 3 --connect-timeout 15 -o "${output}" "${url}"
    else
        "${WGET_BIN}" -q --timeout=15 --tries=3 -O "${output}" "${url}"
    fi
}

et_fetch() {
    local url="$1"

    if [[ -n ${CURL_BIN} ]]; then
        "${CURL_BIN}" -fsSL --retry 3 --connect-timeout 15 "${url}"
    else
        "${WGET_BIN}" -q --timeout=15 --tries=3 -O - "${url}"
    fi
}

et_get_latest_tag() {
    local release_json=""
    local tag=""

    if [[ -n ${EASYTIER_VERSION:-} ]]; then
        tag="${EASYTIER_VERSION}"
    elif release_json="$(et_fetch "${GITHUB_API_BASE}/repos/${ET_REPO}/releases/latest" 2>/dev/null)"; then
        tag="$(printf '%s\n' "${release_json}" \
            | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
            | head -n 1)"
    fi

    if [[ -z ${tag} && -n ${CURL_BIN} ]]; then
        tag="$("${CURL_BIN}" -fsSL -o /dev/null -w '%{url_effective}' \
            "${GITHUB_DOWNLOAD_BASE}/${ET_REPO}/releases/latest" 2>/dev/null || true)"
        tag="${tag%/}"
        tag="${tag##*/}"
    fi

    if [[ -z ${tag} ]]; then
        die "无法获取 EasyTier 最新版本，请检查网络或使用 EASYTIER_VERSION 指定版本"
    fi

    [[ ${tag} == v* ]] || tag="v${tag}"
    if [[ ! ${tag} =~ ^v[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        die "获取到的版本号格式不正确：${tag}"
    fi

    printf '%s\n' "${tag}"
}

et_get_arch() {
    local machine=""
    local arch=""

    if [[ -n ${EASYTIER_ARCH:-} ]]; then
        arch="${EASYTIER_ARCH}"
    else
        machine="$(uname -m)"
        case "${machine}" in
            x86_64|amd64) arch="x86_64" ;;
            aarch64|arm64) arch="aarch64" ;;
            armv7l|armv7) arch="armv7hf" ;;
            armv6l|armv6|arm) arch="arm" ;;
            riscv64) arch="riscv64" ;;
            loongarch64) arch="loongarch64" ;;
            mips) arch="mips" ;;
            mipsel) arch="mipsel" ;;
            *)
                die "不支持的架构：${machine}。可使用 EASYTIER_ARCH 手动指定架构"
                ;;
        esac
    fi

    printf '%s\n' "${arch}"
}

et_valid_ipv4() {
    local value="$1"
    local -a octets
    local octet=""

    [[ ${value} =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
    IFS=. read -r -a octets <<<"${value}"
    for octet in "${octets[@]}"; do
        [[ ${octet} =~ ^[0-9]+$ ]] || return 1
        ((10#${octet} <= 255)) || return 1
    done
    return 0
}

et_valid_identifier() {
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

et_valid_peer() {
    [[ $1 =~ ^[A-Za-z][A-Za-z0-9+.-]*://[^[:space:]]+$ ]]
}

et_valid_port() {
    local value="$1"

    [[ ${value} =~ ^[0-9]{1,5}$ ]] || return 1
    ((10#${value} >= 1 && 10#${value} <= 65535)) || return 1
    return 0
}

# 域名或 IP（IPv4/IPv6 字面量），用于生成 Web 控制台访问地址
et_valid_host() {
    [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9._:-]*[A-Za-z0-9])?$ ]]
}

et_valid_web_protocol() {
    [[ $1 =~ ^(tcp|udp|ws)$ ]]
}

et_detect_public_host() {
    local host=""

    if detect_download_tool; then
        if [[ -n ${CURL_BIN} ]]; then
            host="$("${CURL_BIN}" -fsSL --connect-timeout 5 https://api.ipify.org 2>/dev/null || true)"
        else
            host="$("${WGET_BIN}" -q --timeout=5 --tries=1 -O - https://api.ipify.org 2>/dev/null || true)"
        fi
    fi

    host="$(trim "${host}")"
    if [[ -z ${host} || ! ${host} =~ ^[0-9a-fA-F.:]+$ ]]; then
        host=""
    fi

    printf '%s\n' "${host}"
}

# 读取并校验输入；提示信息输出到 stderr，取值输出到 stdout
et_prompt_value() {
    local label="$1"
    local kind="${2:-any}"
    local default="${3:-}"
    local value=""

    while true; do
        if [[ -n ${default} ]]; then
            printf '%s [%s]：' "${label}" "${default}" >&2
        else
            printf '%s：' "${label}" >&2
        fi
        IFS= read -r value || die "读取输入失败"
        value="$(trim "${value}")"
        [[ -n ${value} ]] || value="${default}"

        if [[ -z ${value} ]]; then
            printf '该项不能为空，请重新输入。\n' >&2
            continue
        fi

        case "${kind}" in
            identifier)
                if ! et_valid_identifier "${value}"; then
                    printf '只允许字母、数字、点、下划线和连字符，请重新输入。\n' >&2
                    continue
                fi
                ;;
            ipv4)
                if ! et_valid_ipv4 "${value}"; then
                    printf '请输入有效的 IPv4 地址，例如 10.128.1.14。\n' >&2
                    continue
                fi
                ;;
            peer)
                if ! et_valid_peer "${value}"; then
                    printf '请输入完整地址，例如 tcp://example.com:11010。\n' >&2
                    continue
                fi
                ;;
            port)
                if ! et_valid_port "${value}"; then
                    printf '请输入 1-65535 之间的端口号。\n' >&2
                    continue
                fi
                ;;
            host)
                if ! et_valid_host "${value}"; then
                    printf '请输入域名或 IP 地址，例如 example.com 或 203.0.113.10。\n' >&2
                    continue
                fi
                ;;
            protocol)
                if ! et_valid_web_protocol "${value}"; then
                    printf '只支持 tcp、udp 或 ws。\n' >&2
                    continue
                fi
                ;;
            any)
                if [[ ${value} =~ [[:space:]\\\"$%] ]]; then
                    printf '不能包含空格、反斜杠、双引号、$ 或 %% 字符，请重新输入。\n' >&2
                    continue
                fi
                ;;
        esac

        printf '%s\n' "${value}"
        return
    done
}

et_systemd_quote() {
    local value="$1"
    local result=""
    local index=""
    local char=""

    for ((index = 0; index < ${#value}; index++)); do
        char="${value:index:1}"
        case "${char}" in
            '\') result+='\\' ;;
            '"') result+='\"' ;;
            '$') result+='$$' ;;
            '%') result+='%%' ;;
            *) result+="${char}" ;;
        esac
    done

    printf '%s' "${result}"
}

et_write_service() {
    local hostname_value="$1"
    local ipv4_value="$2"
    local network_name="$3"
    local network_secret="$4"
    shift 4
    local peers=("$@")
    local exec_line=""
    local peer=""

    hostname_value="$(et_systemd_quote "${hostname_value}")"
    network_name="$(et_systemd_quote "${network_name}")"
    network_secret="$(et_systemd_quote "${network_secret}")"

    exec_line="/usr/bin/easytier-core"
    exec_line+=" --hostname \"${hostname_value}\""
    exec_line+=" --ipv4 \"${ipv4_value}\""
    exec_line+=" --network-name \"${network_name}\""
    exec_line+=" --network-secret \"${network_secret}\""
    exec_line+=" --latency-first"
    for peer in "${peers[@]}"; do
        exec_line+=" --peers \"$(et_systemd_quote "${peer}")\""
    done

    cat >"${ET_SERVICE_FILE}" <<EOF
[Unit]
Description=EasyTier network client
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
ExecStart=${exec_line}
Restart=always
RestartSec=5
User=root
Group=root
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
}

et_install_binaries() {
    local version="$1"
    local arch="$2"
    local asset_name=""
    local download_url=""
    local archive=""
    local extract_dir=""
    local source_dir=""
    local binary=""
    local found_binary=false

    asset_name="easytier-linux-${arch}-${version}.zip"
    download_url="${GITHUB_DOWNLOAD_BASE}/${ET_REPO}/releases/download/${version}/${asset_name}"
    archive="${ET_WORK_DIR}/${asset_name}"
    extract_dir="${ET_WORK_DIR}/easytier-extract-$$"

    mkdir -p "${ET_WORK_DIR}"
    log "下载 EasyTier ${version}（${arch}）"
    et_download_to "${download_url}" "${archive}"

    log "校验并解压安装包"
    unzip -tq "${archive}" >/dev/null || die "安装包校验失败"
    mkdir -p "${extract_dir}"
    unzip -oq "${archive}" -d "${extract_dir}"

    source_dir="$(find "${extract_dir}" -mindepth 1 -maxdepth 1 -type d -print -quit)"
    if [[ -z ${source_dir} ]]; then
        die "未在安装包中找到二进制目录"
    fi

    for binary in "${ET_CLIENT_BINARIES[@]}"; do
        if [[ -f "${source_dir}/${binary}" ]]; then
            install -m 0755 "${source_dir}/${binary}" "${ET_BIN_DIR}/${binary}"
            found_binary=true
        fi
    done

    if [[ ${found_binary} != true ]]; then
        die "安装包中没有找到 easytier 可执行文件"
    fi

    rm -rf "${extract_dir}" "${archive}"
}

et_check_server_prerequisites() {
    if ! command -v docker >/dev/null 2>&1; then
        die "未找到 Docker，请先安装 Docker"
    fi

    if docker compose version >/dev/null 2>&1; then
        ET_COMPOSE_CMD=(docker compose)
    elif command -v docker-compose >/dev/null 2>&1; then
        ET_COMPOSE_CMD=(docker-compose)
    else
        die "未找到 Docker Compose，请安装 docker compose 插件或 docker-compose"
    fi

    if ! docker info >/dev/null 2>&1; then
        die "Docker 服务未运行，请先启动 Docker：systemctl enable --now docker"
    fi
}

et_write_compose() {
    local hostname_value="$1"
    local ipv4_value="$2"
    local network_name="$3"
    local network_secret="$4"
    local web_enabled="${5:-n}"
    local web_api_url="${6:-}"
    local web_api_port="${7:-${ET_WEB_API_PORT}}"
    local web_config_port="${8:-${ET_WEB_CONFIG_PORT}}"
    local web_config_protocol="${9:-${ET_WEB_CONFIG_PROTOCOL}}"
    local tmp_file="${ET_COMPOSE_FILE}.tmp.$$"

    mkdir -p "${ET_COMPOSE_DIR}"

    cat >"${tmp_file}" <<EOF
version: "3.8"

services:
  watchtower:
    command: --interval 3600 --cleanup --label-enable
    container_name: watchtower
    environment:
      - TZ=${TIME_ZONE}
      - WATCHTOWER_NO_STARTUP_MESSAGE
    image: containrrr/watchtower
    restart: always
    volumes:
      - /var/run/docker.sock:/var/run/docker.sock

  easytier:
    restart: always
    labels:
      com.centurylinklabs.watchtower.enable: "true"
    privileged: true
    container_name: ${ET_CONTAINER_NAME}
    hostname: ${hostname_value}
    network_mode: host
    volumes:
      - ${ET_DATA_DIR}:/root
    environment:
      - TZ=${TIME_ZONE}
    image: easytier/easytier:latest
    command:
      - "-i"
      - "${ipv4_value}"
      - "--network-name"
      - "${network_name}"
      - "--network-secret"
      - "${network_secret}"
      - "--listeners"
      - "tcp://0.0.0.0:11010"
      - "--listeners"
      - "udp://0.0.0.0:11010"
      - "--listeners"
      - "wss://0.0.0.0:11011"
      - "--latency-first"
      - "--relay-all-peer-rpc"
      - "--relay-network-whitelist"
      - "*"
EOF

    if [[ ${web_enabled} == "y" ]]; then
        cat >>"${tmp_file}" <<EOF

  ${ET_WEB_SERVICE_NAME}:
    restart: always
    labels:
      com.centurylinklabs.watchtower.enable: "true"
    container_name: ${ET_WEB_CONTAINER_NAME}
    network_mode: host
    environment:
      - TZ=${TIME_ZONE}
    image: easytier/easytier:latest
    entrypoint: ["/sbin/tini", "--", "easytier-web-embed"]
    volumes:
      - ${ET_WEB_DATA_DIR}:/data
    command:
      - "--api-server-port"
      - "${web_api_port}"
      - "--api-host"
      - "${web_api_url}"
      - "--config-server-port"
      - "${web_config_port}"
      - "--config-server-protocol"
      - "${web_config_protocol}"
      - "--db"
      - "/data/et.db"
EOF
    fi

    mv "${tmp_file}" "${ET_COMPOSE_FILE}"
}

et_check_client_prerequisites() {
    local missing_packages=()

    if ! command -v systemctl >/dev/null 2>&1; then
        die "当前系统未检测到 systemd，客户端模式仅支持 systemd 环境"
    fi

    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        missing_packages+=(curl)
    fi

    if ! command -v unzip >/dev/null 2>&1; then
        missing_packages+=(unzip)
    fi

    if [[ ${#missing_packages[@]} -gt 0 ]]; then
        install_system_packages "${missing_packages[@]}"
    fi

    if ! detect_download_tool; then
        die "未找到 curl 或 wget，请先安装其中一个"
    fi

    if ! command -v unzip >/dev/null 2>&1; then
        die "未找到 unzip，请手动安装后重试"
    fi
}

et_run_client() {
    local version=""
    local arch=""
    local confirm=""
    local peer=""
    local invalid_peer=false
    local node_hostname=""
    local node_ipv4=""
    local network_name=""
    local network_secret=""
    local -a peer_array=()

    log "开始安装 EasyTier 客户端"

    version="$(et_get_latest_tag)"
    arch="$(et_get_arch)"

    printf '\n请按提示输入 EasyTier 客户端配置：\n'
    node_hostname="$(et_prompt_value "Hostname（节点名称）" identifier)"
    node_ipv4="$(et_prompt_value "IPv4 地址（例如 10.128.1.14）" ipv4)"
    network_name="$(et_prompt_value "Network name（网络名称）" identifier)"
    network_secret="$(et_prompt_value "Network secret（网络密钥）" any)"

    while true; do
        printf 'Peers（多个地址用空格分隔，例如 tcp://example.com:11010 udp://example.com:11010）：'
        read -r -a peer_array || die "读取输入失败"
        if [[ ${#peer_array[@]} -eq 0 ]]; then
            printf '该项不能为空，请重新输入。\n' >&2
            continue
        fi

        invalid_peer=false
        for peer in "${peer_array[@]}"; do
            if ! et_valid_peer "${peer}"; then
                printf '无效地址：%s。请使用 tcp://、udp://、ws://、wss:// 或 quic:// 开头。\n' "${peer}" >&2
                invalid_peer=true
            fi
        done
        [[ ${invalid_peer} == false ]] && break
    done

    printf '\n即将写入以下配置：\n'
    printf '  Hostname:       %s\n' "${node_hostname}"
    printf '  IPv4:           %s\n' "${node_ipv4}"
    printf '  Network name:   %s\n' "${network_name}"
    printf '  Network secret: %s\n' "${network_secret}"
    printf '  Peers:          %s\n' "${peer_array[*]}"
    printf '  Service:        %s\n\n' "${ET_SERVICE_FILE}"

    read -r -p "确认安装并启动 EasyTier？[y/N] " confirm || die "读取输入失败"
    if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
        log "已取消安装"
        return 0
    fi

    if systemctl is-active --quiet "${ET_SERVICE_NAME}.service"; then
        log "停止正在运行的 EasyTier 服务"
        systemctl stop "${ET_SERVICE_NAME}.service"
    fi

    et_install_binaries "${version}" "${arch}"
    et_write_service \
        "${node_hostname}" \
        "${node_ipv4}" \
        "${network_name}" \
        "${network_secret}" \
        "${peer_array[@]}"

    log "加载 systemd 配置并启动服务"
    systemctl daemon-reload
    if systemctl is-active --quiet "${ET_SERVICE_NAME}.service"; then
        systemctl restart "${ET_SERVICE_NAME}.service"
    else
        systemctl enable --now "${ET_SERVICE_NAME}.service"
    fi

    log "EasyTier ${version} 安装完成"
    log "查看状态：systemctl status ${ET_SERVICE_NAME}"
    log "查看节点：easytier-cli node"
}

et_run_server() {
    local confirm=""
    local server_hostname=""
    local server_ipv4=""
    local network_name=""
    local network_secret=""
    local web_enabled="n"
    local web_host=""
    local web_api_url=""
    local web_api_port="${ET_WEB_API_PORT}"
    local web_config_port="${ET_WEB_CONFIG_PORT}"
    local web_config_protocol="${ET_WEB_CONFIG_PROTOCOL}"
    local detected_host=""

    log "开始安装 EasyTier 服务端"

    printf '\n请按提示输入 EasyTier 服务端配置：\n'
    server_hostname="$(et_prompt_value "Hostname（容器主机名）" identifier "server")"
    server_ipv4="$(et_prompt_value "IPv4 地址（服务端虚拟 IP）" ipv4)"
    network_name="$(et_prompt_value "Network name（网络名称）" identifier)"
    network_secret="$(et_prompt_value "Network secret（网络密钥）" any)"

    printf '\n是否同时部署 Web 控制台（easytier-web-embed）？\n'
    read -r -p "启用 Web 控制台？[${ET_WEB_DEFAULT_ENABLED}/n] " confirm || die "读取输入失败"
    confirm="$(trim "${confirm}")"
    [[ -n ${confirm} ]] || confirm="${ET_WEB_DEFAULT_ENABLED}"
    if [[ ${confirm} == "y" || ${confirm} == "Y" ]]; then
        web_enabled="y"
    fi

    if [[ ${web_enabled} == "y" ]]; then
        detected_host="$(et_detect_public_host)"
        web_host="$(et_prompt_value "Web 控制台访问地址（域名或 IP，浏览器访问用）" host "${detected_host}")"
        web_api_port="$(et_prompt_value "Web/API 端口" port "${web_api_port}")"
        web_config_port="$(et_prompt_value "配置下发端口（easytier-core 接入用）" port "${web_config_port}")"
        web_config_protocol="$(et_prompt_value "配置下发协议（tcp/udp/ws）" protocol "${web_config_protocol}")"
        web_api_url="http://${web_host}:${web_api_port}"
    fi

    printf '\n即将写入以下配置：\n'
    printf '  Hostname:       %s\n' "${server_hostname}"
    printf '  IPv4:           %s\n' "${server_ipv4}"
    printf '  Network name:   %s\n' "${network_name}"
    printf '  Network secret: %s\n' "${network_secret}"
    printf '  Compose file:   %s\n' "${ET_COMPOSE_FILE}"
    if [[ ${web_enabled} == "y" ]]; then
        printf '  Web 控制台:     %s\n' "${web_api_url}"
        printf '  配置下发:       %s://%s:%s\n' \
            "${web_config_protocol}" "${web_host}" "${web_config_port}"
        printf '  Web 数据目录:   %s\n' "${ET_WEB_DATA_DIR}"
    else
        printf '  Web 控制台:     未启用\n'
    fi
    printf '\n'

    read -r -p "确认写入配置并启动服务端？[y/N] " confirm || die "读取输入失败"
    if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
        log "已取消安装"
        return 0
    fi

    mkdir -p "${ET_DATA_DIR}"
    if [[ ${web_enabled} == "y" ]]; then
        mkdir -p "${ET_WEB_DATA_DIR}"
    fi

    et_write_compose \
        "${server_hostname}" \
        "${server_ipv4}" \
        "${network_name}" \
        "${network_secret}" \
        "${web_enabled}" \
        "${web_api_url}" \
        "${web_api_port}" \
        "${web_config_port}" \
        "${web_config_protocol}"

    log "拉取 Docker 镜像"
    "${ET_COMPOSE_CMD[@]}" -f "${ET_COMPOSE_FILE}" pull

    log "启动 EasyTier 服务端和 Watchtower"
    "${ET_COMPOSE_CMD[@]}" -f "${ET_COMPOSE_FILE}" up -d --remove-orphans

    log "EasyTier 服务端安装完成"
    log "查看容器：docker ps"
    log "查看日志：${ET_COMPOSE_CMD[*]} -f ${ET_COMPOSE_FILE} logs -f easytier"
    log "请确保防火墙已放行 TCP/UDP 11010 和 TCP 11011"

    if [[ ${web_enabled} == "y" ]]; then
        log "Web 控制台：${web_api_url}"
        log "首次访问请先注册账号；控制台内置 admin/admin 与 user/user 账户，请立即修改密码"
        log "节点接入控制台：easytier-core -w ${web_config_protocol}://${web_host}:${web_config_port}/<控制台用户名>"
        log "Web 控制台日志：${ET_COMPOSE_CMD[*]} -f ${ET_COMPOSE_FILE} logs -f ${ET_WEB_SERVICE_NAME}"
        if [[ ${web_config_protocol} == "udp" ]]; then
            log "请确保防火墙已放行 TCP ${web_api_port} 和 UDP ${web_config_port}"
        else
            log "请确保防火墙已放行 TCP ${web_api_port} 和 TCP ${web_config_port}"
        fi
    fi
}

et_client_installed() {
    [[ -f "${ET_SERVICE_FILE}" ]] && return 0

    local binary=""
    for binary in "${ET_CLIENT_BINARIES[@]}"; do
        [[ -f "${ET_BIN_DIR}/${binary}" ]] && return 0
    done

    return 1
}

et_server_installed() {
    [[ -f "${ET_COMPOSE_FILE}" ]]
}

et_uninstall_client() {
    local confirm=""
    local binary=""
    local first=true

    if ! et_client_installed; then
        log "未检测到 EasyTier 客户端安装"
        return 0
    fi

    printf '\n将卸载 EasyTier 客户端：\n'
    if [[ -f "${ET_SERVICE_FILE}" ]]; then
        printf '  停止并移除 systemd 服务：%s\n' "${ET_SERVICE_NAME}"
        printf '  删除服务文件：%s\n' "${ET_SERVICE_FILE}"
    fi

    printf '  删除二进制文件：'
    for binary in "${ET_CLIENT_BINARIES[@]}"; do
        if [[ -f "${ET_BIN_DIR}/${binary}" ]]; then
            if [[ ${first} == false ]]; then
                printf ', '
            fi
            printf '%s' "${binary}"
            first=false
        fi
    done
    printf '\n'

    read -r -p "确认卸载 EasyTier 客户端？[y/N] " confirm || die "读取输入失败"
    if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
        log "已取消卸载"
        return 0
    fi

    if systemctl list-unit-files "${ET_SERVICE_NAME}.service" >/dev/null 2>&1; then
        log "停止并禁用 ${ET_SERVICE_NAME} 服务"
        systemctl disable --now "${ET_SERVICE_NAME}.service" || true
    fi

    rm -f "${ET_SERVICE_FILE}"
    systemctl daemon-reload

    for binary in "${ET_CLIENT_BINARIES[@]}"; do
        if [[ -f "${ET_BIN_DIR}/${binary}" ]]; then
            rm -f "${ET_BIN_DIR}/${binary}"
        fi
    done

    log "EasyTier 客户端卸载完成"
}

et_uninstall_server() {
    local confirm=""
    local remove_data=""
    local -a compose_cmd=()

    if [[ ! -f "${ET_COMPOSE_FILE}" && ! -d "${ET_COMPOSE_DIR}" ]]; then
        log "未检测到 EasyTier 服务端安装"
        return 0
    fi

    printf '\n将卸载 EasyTier 服务端：\n'
    if [[ -f "${ET_COMPOSE_FILE}" ]]; then
        printf '  停止并删除 Docker Compose 容器（含 Web 控制台）\n'
    fi
    printf '  删除配置目录：%s\n' "${ET_COMPOSE_DIR}"
    if [[ -d "${ET_WEB_DATA_DIR}" ]]; then
        printf '  Web 控制台数据目录：%s\n' "${ET_WEB_DATA_DIR}"
    fi
    if [[ -d "${ET_DATA_DIR}" ]]; then
        printf '  数据目录：%s\n' "${ET_DATA_DIR}"
    fi

    read -r -p "确认卸载 EasyTier 服务端？[y/N] " confirm || die "读取输入失败"
    if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
        log "已取消卸载"
        return 0
    fi

    if [[ -f "${ET_COMPOSE_FILE}" ]]; then
        if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
            compose_cmd=(docker compose)
        elif command -v docker-compose >/dev/null 2>&1; then
            compose_cmd=(docker-compose)
        fi

        if [[ ${#compose_cmd[@]} -gt 0 ]] && docker info >/dev/null 2>&1; then
            log "停止并删除 EasyTier 服务端容器"
            "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" down --remove-orphans
        else
            log "未检测到可用的 Docker Compose，跳过容器清理"
        fi
    fi

    rm -rf "${ET_COMPOSE_DIR}"

    if [[ -d "${ET_WEB_DATA_DIR}" ]]; then
        read -r -p "是否同时删除 Web 控制台数据目录 ${ET_WEB_DATA_DIR}（含账号与数据库）？[y/N] " remove_data || die "读取输入失败"
        if [[ ${remove_data} == "y" || ${remove_data} == "Y" ]]; then
            rm -rf "${ET_WEB_DATA_DIR}"
        else
            log "已保留 Web 控制台数据目录：${ET_WEB_DATA_DIR}"
        fi
    fi

    if [[ -d "${ET_DATA_DIR}" ]]; then
        read -r -p "是否同时删除数据目录 ${ET_DATA_DIR}？[y/N] " remove_data || die "读取输入失败"
        if [[ ${remove_data} == "y" || ${remove_data} == "Y" ]]; then
            rm -rf "${ET_DATA_DIR}"
        else
            log "已保留数据目录：${ET_DATA_DIR}"
        fi
    fi

    log "EasyTier 服务端卸载完成"
}

et_status_client() {
    local cli_bin="${ET_BIN_DIR}/easytier-cli"

    if ! et_client_installed; then
        log "未检测到 EasyTier 客户端安装"
        return 0
    fi

    printf '\n客户端服务状态：\n'
    if systemctl is-active --quiet "${ET_SERVICE_NAME}.service"; then
        printf '运行状态：运行中\n'
    else
        printf '运行状态：未运行\n'
    fi

    systemctl status --no-pager --lines=0 "${ET_SERVICE_NAME}.service" || true

    if [[ -x "${cli_bin}" ]]; then
        printf '\n节点信息：\n'
        "${cli_bin}" node || log "无法获取节点信息，请检查客户端是否正常运行"
    else
        log "未找到 easytier-cli，无法查看节点信息"
    fi
}

et_status_server() {
    local -a compose_cmd=()

    if ! et_server_installed; then
        log "未检测到 EasyTier 服务端安装"
        return 0
    fi

    if [[ ! -f "${ET_COMPOSE_FILE}" ]]; then
        log "未找到 Compose 文件：${ET_COMPOSE_FILE}"
        return 0
    fi

    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        compose_cmd=(docker compose)
    elif command -v docker-compose >/dev/null 2>&1; then
        compose_cmd=(docker-compose)
    else
        log "未检测到可用的 Docker Compose"
        return 0
    fi

    printf '\n容器状态：\n'
    "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" ps || true

    printf '\nEasyTier 服务端最近日志：\n'
    "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" logs --tail=20 easytier || true

    if grep -q "^  ${ET_WEB_SERVICE_NAME}:" "${ET_COMPOSE_FILE}" 2>/dev/null; then
        printf '\nWeb 控制台最近日志：\n'
        "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" logs --tail=20 "${ET_WEB_SERVICE_NAME}" || true
    fi
}

et_config_menu() {
    local choice=""

    while true; do
        printf '\n%s\n' "================ 修改 EasyTier 配置 ================"
        printf '%s\n' " 1) 修改客户端配置"
        printf '%s\n' " 2) 修改服务端配置"
        printf '%s\n' " 0) 返回上级菜单"
        printf '%s\n' "===================================================="

        IFS= read -r -p "请选择 [0-2]：" choice || die "读取输入失败"

        case "${choice}" in
            1)
                if ! et_client_installed; then
                    log "未检测到 EasyTier 客户端，请先安装"
                    return 0
                fi
                et_check_client_prerequisites
                et_run_client
                return 0
                ;;
            2)
                if ! et_server_installed; then
                    log "未检测到 EasyTier 服务端，请先安装"
                    return 0
                fi
                et_check_server_prerequisites
                et_run_server
                return 0
                ;;
            0)
                return 0
                ;;
            *)
                printf '请输入 0、1 或 2。\n' >&2
                ;;
        esac
    done
}

et_uninstall_menu() {
    local choice=""

    while true; do
        printf '\n%s\n' "================ 卸载 EasyTier ================"
        printf '%s\n' " 1) 卸载客户端"
        printf '%s\n' " 2) 卸载服务端"
        printf '%s\n' " 0) 返回上级菜单"
        printf '%s\n' "==============================================="

        IFS= read -r -p "请选择 [0-2]：" choice || die "读取输入失败"

        case "${choice}" in
            1)
                et_uninstall_client
                return 0
                ;;
            2)
                et_uninstall_server
                return 0
                ;;
            0)
                return 0
                ;;
            *)
                printf '请输入 0、1 或 2。\n' >&2
                ;;
        esac
    done
}

et_status_menu() {
    local choice=""

    while true; do
        printf '\n%s\n' "================ 查看 EasyTier 状态 ================"
        printf '%s\n' " 1) 查看客户端状态"
        printf '%s\n' " 2) 查看服务端状态"
        printf '%s\n' " 0) 返回上级菜单"
        printf '%s\n' "===================================================="

        IFS= read -r -p "请选择 [0-2]：" choice || die "读取输入失败"

        case "${choice}" in
            1)
                et_status_client
                return 0
                ;;
            2)
                et_status_server
                return 0
                ;;
            0)
                return 0
                ;;
            *)
                printf '请输入 0、1 或 2。\n' >&2
                ;;
        esac
    done
}

# EasyTier 模块入口
et_menu() {
    local choice=""

    while true; do
        printf '\n%s\n' "================ EasyTier 管理 ================"
        printf '模块版本：%s\n' "${ET_MODULE_VERSION}"
        printf '%s\n' " 1) 安装客户端"
        printf '%s\n' " 2) 安装服务端"
        printf '%s\n' " 3) 修改配置"
        printf '%s\n' " 4) 查看状态"
        printf '%s\n' " 5) 卸载"
        printf '%s\n' " 0) 返回主菜单"
        printf '%s\n' "=============================================="

        IFS= read -r -p "请选择操作 [0-5]：" choice || die "读取输入失败"

        case "${choice}" in
            1)
                et_check_client_prerequisites
                et_run_client
                ;;
            2)
                et_check_server_prerequisites
                et_run_server
                ;;
            3)
                et_config_menu
                ;;
            4)
                et_status_menu
                ;;
            5)
                et_uninstall_menu
                ;;
            0)
                return 0
                ;;
            *)
                printf '请输入 0、1、2、3、4 或 5。\n' >&2
                ;;
        esac
    done
}

# ====================================================================
# 模块：Certbot
# ====================================================================

CB_REQUIRED_PACKAGES=(
    certbot
    python3-certbot-nginx
    python3-certbot-dns-cloudflare
)

cb_package_installed() {
    [[ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" == "install ok installed" ]]
}

cb_packages_installed() {
    local package
    for package in "${CB_REQUIRED_PACKAGES[@]}"; do
        if ! cb_package_installed "$package"; then
            return 1
        fi
    done
    return 0
}

cb_install_certbot() {
    local -a missing_packages=()
    local package

    if cb_packages_installed; then
        printf 'Certbot 及插件已安装，无需重复安装。\n'
        return 0
    fi

    for package in "${CB_REQUIRED_PACKAGES[@]}"; do
        if ! cb_package_installed "$package"; then
            missing_packages+=("$package")
        fi
    done

    printf '即将安装：%s\n' "${missing_packages[*]}"
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get update; then
        printf '错误：apt-get update 失败。\n' >&2
        return 1
    fi
    if ! apt-get install -y "${missing_packages[@]}"; then
        printf '错误：Certbot 软件包安装失败。\n' >&2
        return 1
    fi

    printf 'Certbot 安装完成。\n'
}

cb_prepare_cloudflare_credentials() {
    local secrets_dir credentials_file cloudflare_email cloudflare_api_key replace_credentials

    secrets_dir="${CERTBOT_SECRETS_DIR:-/root/.secrets/certbot}"
    credentials_file="${CLOUDFLARE_CREDENTIALS_FILE:-$secrets_dir/cloudflare.ini}"
    install -d -m 700 "$secrets_dir"

    if [[ -s "$credentials_file" ]]; then
        read -r -p "已存在 Cloudflare 凭据文件，是否重新输入邮箱和 API Key？[y/N]: " replace_credentials
        if [[ ! "$replace_credentials" =~ ^[Yy]$ ]]; then
            printf '继续使用已有 Cloudflare 凭据文件：%s\n' "$credentials_file" >&2
            chmod 400 "$credentials_file"
            printf '%s\n' "$credentials_file"
            return 0
        fi
    fi

    read -r -p 'Cloudflare 邮箱: ' cloudflare_email
    read -r -s -p 'Cloudflare Global API Key: ' cloudflare_api_key
    printf '\n' >&2

    if [[ -z "$cloudflare_email" || -z "$cloudflare_api_key" ]]; then
        printf '错误：Cloudflare 邮箱和 Global API Key 不能为空。\n' >&2
        return 1
    fi

    umask 077
    cat > "$credentials_file" <<EOF
dns_cloudflare_email = $cloudflare_email
dns_cloudflare_api_key = $cloudflare_api_key
EOF
    chmod 400 "$credentials_file"
    unset cloudflare_email cloudflare_api_key
    printf '%s\n' "$credentials_file"
}

cb_configure_renewal() {
    local cron_file credentials_file
    credentials_file="$1"
    cron_file="/etc/cron.d/certbot-renew"

    cat > "$cron_file" <<EOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
0 0 1 * * root /usr/bin/certbot renew --dns-cloudflare --dns-cloudflare-credentials $credentials_file --dns-cloudflare-propagation-seconds 30 --quiet && /usr/sbin/nginx -s reload
EOF
    chmod 644 "$cron_file"
}

cb_generate_certificate() {
    local credentials_file certbot_email certificate_dir

    if ! cb_packages_installed; then
        printf '错误：请先选择 1 安装 Certbot。\n' >&2
        return 1
    fi

    if [[ -z "$CERTBOT_DOMAIN" ]]; then
        read -r -p '要签发证书的域名: ' CERTBOT_DOMAIN
    fi
    if [[ -z "$CERTBOT_DOMAIN" || ! "$CERTBOT_DOMAIN" =~ ^(\*\.)?([a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}$ ]]; then
        printf '错误：域名格式无效。\n' >&2
        CERTBOT_DOMAIN=""
        return 1
    fi

    if [[ ! -x /usr/sbin/nginx ]]; then
        printf '警告：未找到 /usr/sbin/nginx，续期后的 reload 命令会失败。\n' >&2
    fi

    credentials_file="$(cb_prepare_cloudflare_credentials)" || return 1
    certificate_dir="/etc/letsencrypt/live/$CERTBOT_DOMAIN"

    if [[ -d "$certificate_dir" ]]; then
        printf '证书已存在，跳过初始签发：%s\n' "$certificate_dir"
    else
        read -r -p "Let's Encrypt 通知邮箱: " certbot_email
        if [[ -z "$certbot_email" ]]; then
            printf "错误：Let's Encrypt 通知邮箱不能为空。\n" >&2
            return 1
        fi

        if ! certbot certonly \
            --domain "$CERTBOT_DOMAIN" \
            --dns-cloudflare \
            --dns-cloudflare-credentials "$credentials_file" \
            --dns-cloudflare-propagation-seconds 30 \
            --email "$certbot_email" \
            --agree-tos \
            --non-interactive; then
            printf '错误：证书签发失败。\n' >&2
            return 1
        fi
    fi

    cb_configure_renewal "$credentials_file"
    printf '证书目录：%s\n' "$certificate_dir"
    printf '定时任务：/etc/cron.d/certbot-renew\n'
    printf '证书处理完成。\n'
}

cb_list_certificates() {
    local certificate_count

    if ! cb_packages_installed; then
        printf '错误：请先选择 1 安装 Certbot。\n' >&2
        return 1
    fi

    if [[ ! -d /etc/letsencrypt/renewal ]]; then
        printf '证书数量：0\n'
        printf '暂无证书。\n'
        return 0
    fi

    certificate_count="$(find /etc/letsencrypt/renewal -maxdepth 1 -type f -name '*.conf' -printf '.' | wc -c)"
    printf '证书数量：%s\n' "$certificate_count"

    if ((certificate_count == 0)); then
        printf '暂无证书。\n'
        return 0
    fi

    if ! certbot certificates; then
        printf '错误：读取证书信息失败。\n' >&2
        return 1
    fi
}

cb_delete_certificate() {
    local renewal_config certificate_name confirm
    local -a renewal_configs

    if ! cb_packages_installed; then
        printf '错误：请先选择 1 安装 Certbot。\n' >&2
        return 1
    fi

    if [[ ! -d /etc/letsencrypt/renewal ]]; then
        printf '暂无可删除的证书。\n'
        return 0
    fi

    mapfile -d '' renewal_configs < <(find /etc/letsencrypt/renewal -maxdepth 1 -type f -name '*.conf' -print0 | sort -z)
    if ((${#renewal_configs[@]} == 0)); then
        printf '暂无可删除的证书。\n'
        return 0
    fi

    printf '当前证书名称：\n'
    for renewal_config in "${renewal_configs[@]}"; do
        printf '  %s\n' "$(basename "$renewal_config" .conf)"
    done

    read -r -p '要删除的证书名称: ' certificate_name
    if [[ -z "$certificate_name" || ! "$certificate_name" =~ ^[A-Za-z0-9._-]+$ ]]; then
        printf '错误：证书名称无效。\n' >&2
        return 1
    fi

    renewal_config="/etc/letsencrypt/renewal/$certificate_name.conf"
    if [[ ! -f "$renewal_config" ]]; then
        printf '错误：证书不存在：%s\n' "$certificate_name" >&2
        return 1
    fi

    read -r -p "确认删除证书 $certificate_name 及其续期配置？[y/N]: " confirm
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        printf '已取消删除。\n'
        return 0
    fi

    if ! certbot delete --cert-name "$certificate_name"; then
        printf '错误：证书删除失败。\n' >&2
        return 1
    fi

    printf '证书已删除：%s\n' "$certificate_name"
}

# Certbot 模块入口
cb_menu() {
    local choice=""

    if ! command -v apt-get >/dev/null 2>&1; then
        warn "未找到 apt-get，Certbot 模块仅支持 Debian/Ubuntu。"
        return 0
    fi

    while true; do
        printf '\n%s\n' "================ Certbot 证书管理 ================"
        printf '%s\n' " 1) 安装 Certbot"
        printf '%s\n' " 2) 生成证书"
        printf '%s\n' " 3) 查看证书"
        printf '%s\n' " 4) 删除证书"
        printf '%s\n' " 0) 返回主菜单"
        printf '%s\n' "=================================================="

        IFS= read -r -p "请选择 [0-4]：" choice || die "读取输入失败"

        case "${choice}" in
            1)
                cb_install_certbot || true
                ;;
            2)
                cb_generate_certificate || true
                ;;
            3)
                cb_list_certificates || true
                ;;
            4)
                cb_delete_certificate || true
                ;;
            0)
                return 0
                ;;
            *)
                printf '请输入 0、1、2、3 或 4。\n' >&2
                ;;
        esac
    done
}

# ====================================================================
# 模块注册
# ====================================================================

register_module "easytier" "EasyTier 组网（客户端 / 服务端）" et_menu
register_module "certbot" "Certbot 证书管理" cb_menu

# ====================================================================
# 主程序
# ====================================================================

usage() {
    cat <<EOF
用法: sudo bash ${SCRIPT_NAME} [选项] [域名]

选项:
  -h, --help     显示本帮助
  --version      显示脚本版本

参数:
  域名           可选，Certbot 模块生成证书时的默认域名

模块:
EOF
    local index
    for index in "${!MODULE_IDS[@]}"; do
        printf '  %d) %s\n' "$((index + 1))" "${MODULE_LABELS[index]}"
    done
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                usage
                exit 0
                ;;
            --version)
                printf '%s %s\n' "${SCRIPT_NAME}" "${SCRIPT_VERSION}"
                exit 0
                ;;
            -*)
                die "未知选项：$1（使用 --help 查看用法）"
                ;;
            *)
                CERTBOT_DOMAIN="$1"
                ;;
        esac
        shift
    done
}

main_menu() {
    local choice=""
    local index=0

    while true; do
        printf '\n%s\n' "================ 安装管理程序 ================"
        printf '脚本版本：%s\n' "${SCRIPT_VERSION}"
        for index in "${!MODULE_IDS[@]}"; do
            printf ' %d) %s\n' "$((index + 1))" "${MODULE_LABELS[index]}"
        done
        printf '%s\n' " 0) 退出"
        printf '%s\n' "=============================================="

        IFS= read -r -p "请选择操作 [0-${#MODULE_IDS[@]}]：" choice || die "读取输入失败"

        if [[ ${choice} == "0" ]]; then
            log "已退出安装管理程序"
            exit 0
        fi

        if [[ ${choice} =~ ^[0-9]+$ ]] \
            && ((10#${choice} >= 1 && 10#${choice} <= ${#MODULE_IDS[@]})); then
            index=$((10#${choice} - 1))
            "${MODULE_ENTRIES[index]}"
        else
            printf '请输入 0 或 1-%d。\n' "${#MODULE_IDS[@]}" >&2
        fi
    done
}

parse_args "$@"
require_root
main_menu
