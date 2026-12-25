#!/usr/bin/env bash
#
# 合并安装管理脚本
#   - EasyTier 模块（来自 Steve0723/easytier-installer v1.3.1）
#   - Certbot 模块（来自 Steve0723/certbot-installer）
#   - Realm 模块（来自 Steve0723/realm-forward）
#
# 运行（脚本约 160KB，超过 Linux 单参数上限约 128KB，
#       不能用 bash -c "$(curl ...)"，会报 Argument list too long）：
#   curl -fsSL <raw-url>/install.sh -o install.sh
#   sudo bash install.sh
#
# 新增模块步骤：
#   1. 编写模块函数，统一使用模块前缀（如 xx_xxx），避免与现有函数重名；
#   2. 编写模块入口函数 xx_menu，提供自己的子菜单，"0) 返回主菜单"；
#   3. 在“模块注册”区域调用 register_module <id> <显示名> <入口函数>。
#   注意：脚本已超过 128KB，必须使用「下载到文件再执行」的方式，不要改回 bash -c "$(curl ...)"。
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
# 多语言（i18n）
# ====================================================================
# 语言：zh（默认） / en
# 优先级：--lang 参数 > GETSCRIPT_LANG 环境变量 > 启动时交互选择 > zh
#
# 实现方式：运行时翻译层，不改动各模块的调用点。
#   - printf / read 被同名函数包装，输出前把中文字符串替换为英文；
#   - 先查精确词典，再查正则规则（处理带变量的消息），都查不到则保持中文原文；
#   - 语言不是 en 时包装函数直接透传，行为与原脚本一致。
# 词典与规则见下方 I18N_CATALOG / I18N_RULES 两段 heredoc。

SCRIPT_LANG=""
I18N_READY=0
I18N_SUPPORTED=0
I18N_OUT=""
I18N_RULE_RE=()
I18N_RULE_EN=()

if ((BASH_VERSINFO[0] >= 4)); then
    declare -A I18N_DICT=()
    I18N_SUPPORTED=1
else
    I18N_DICT=()
fi

# 载入词典与规则。词典每行：中文原文<TAB>英文；规则每行：正则<TAB>英文模板
i18n_load() {
    local line=""
    local key=""

    while IFS=$'\t' builtin read -r line || [[ -n ${line} ]]; do
        if [[ -z ${line} || ${line} == \#* ]]; then
            continue
        fi
        if [[ ${line} != *$'\t'* ]]; then
            continue
        fi
        key="${line%%$'\t'*}"
        I18N_DICT["${key}"]="${line#*$'\t'}"
    done <<'I18N_CATALOG'
警告：%s\n	Warning: %s\n
错误：%s\n	Error: %s\n
更新 apt 软件包索引	Updating apt package index
系统依赖安装完成	System dependencies installed
无法获取 EasyTier 最新版本，请检查网络或使用 EASYTIER_VERSION 指定版本	Cannot get the latest EasyTier version, check the network or specify a version with EASYTIER_VERSION
%s（直接回车=留空；参考：%s）：	%s (press Enter to leave empty; reference: %s): 
%s（直接回车=留空）：	%s (press Enter to leave empty): 
%s [%s]：	%s [%s]: 
%s：	%s: 
读取输入失败	Failed to read input
该项不能为空，请重新输入。\n	This field cannot be empty, please re-enter.\n
只允许字母、数字、点、下划线和连字符，请重新输入。\n	Only letters, digits, dots, underscores and hyphens are allowed, please re-enter.\n
请输入有效的 IPv4 地址，例如 10.128.1.14。\n	Please enter a valid IPv4 address, e.g. 10.128.1.14.\n
请输入完整地址，例如 tcp://example.com:11010。\n	Please enter the full address, e.g. tcp://example.com:11010.\n
请输入 1-65535 之间的端口号。\n	Please enter a port number between 1 and 65535.\n
请输入域名或 IP 地址，例如 example.com 或 203.0.113.10。\n	Please enter a domain or IP address, e.g. example.com or 203.0.113.10.\n
请输入完整 URL，例如 https://easytier.example.com 或 http://203.0.113.10:11211。\n	Please enter the full URL, e.g. https://easytier.example.com or http://203.0.113.10:11211.\n
只支持 tcp、udp 或 ws。\n	Only tcp, udp or ws are supported.\n
只支持 udp、tcp、ws 或 wss。\n	Only udp, tcp, ws or wss are supported.\n
只允许字母、数字、点、下划线和连字符，且需以字母或数字开头。\n	Only letters, digits, dots, underscores and hyphens are allowed, and it must start with a letter or digit.\n
不能包含空格、反斜杠、双引号、$ 或 %% 字符，请重新输入。\n	Must not contain spaces, backslashes, double quotes, $ or %% characters, please re-enter.\n
校验并解压安装包	Verifying and extracting the package
安装包校验失败	Package verification failed
未在安装包中找到二进制目录	Binary directory not found in the package
安装包中没有找到 easytier 可执行文件	The easytier executable was not found in the package
未找到 Docker，请先安装 Docker	Docker not found, please install Docker first
未找到 Docker Compose，请安装 docker compose 插件或 docker-compose	Docker Compose not found, please install the docker compose plugin or docker-compose
Docker 服务未运行，请先启动 Docker：systemctl enable --now docker	The Docker service is not running, please start Docker first: systemctl enable --now docker
当前系统未检测到 systemd，客户端模式仅支持 systemd 环境	systemd not detected on this system, client mode only supports systemd
未找到 curl 或 wget，请先安装其中一个	Neither curl nor wget found, please install one of them first
未找到 unzip，请手动安装后重试	unzip not found, please install it manually and retry
开始安装 EasyTier 客户端	Installing the EasyTier client
\n请选择客户端配置方式：\n	\nSelect the client configuration mode:\n
  1) CLI 组网：配置写在本机，不受控制台管理\n	  1) CLI networking: config is stored locally and not managed by the console\n
  2) 接入 Web 控制台：配置由控制台下发，节点可在面板中管理\n	  2) Join the web console: config is delivered by the console, nodes can be managed in the panel\n
请选择 [1-2]：	Select [1-2]: 
请输入 1 或 2。\n	Please enter 1 or 2.\n
\n请按提示输入 EasyTier 客户端配置：\n	\nEnter the EasyTier client configuration as prompted:\n
\n接入控制台说明：\n	\nNotes on joining the console:\n
  - 用户名必须与控制台中注册的账号完全一致\n	  - The username must exactly match the account registered in the console\n
  - 请勿使用默认的 admin / user 账户，否则节点会被任意登录者管理\n	  - Do not use the default admin / user accounts, otherwise the node can be managed by anyone who logs in\n
  - 接入后网络参数（网络名称/密钥/IP/对等节点）由控制台下发\n	  - After joining, network parameters (network name/secret/IP/peer) are delivered by the console\n
  - 服务端防火墙/安全组必须放行配置下发端口，且协议与端口要和下面填写的一致，\n	  - The server firewall/security group must allow the config delivery port, and the protocol and port must match what you enter below,\n
    否则节点会一直拿不到配置（easytier-cli node 提示 no running instances found）\n\n	    otherwise the node will never get the config (easytier-cli node reports no running instances found)\n\n
\n即将写入以下配置：\n	\nThe following configuration will be written:\n
  配置服务器:     %s\n	  Config server:   %s\n
  网络参数:       由控制台下发\n	  Network params:  delivered by the console\n
确认安装并启动 EasyTier？[y/N] 	Install and start EasyTier? [y/N] 
已取消安装	Installation cancelled
停止正在运行的 EasyTier 服务	Stopping the running EasyTier service
加载 systemd 配置并启动服务	Reloading the systemd config and starting the service
查看节点：easytier-cli node	View node: easytier-cli node
Peers（多个地址用空格分隔，例如 tcp://example.com:11010 udp://example.com:11010）：	Peers (separate multiple addresses with spaces, e.g. tcp://example.com:11010 udp://example.com:11010): 
无效地址：%s。请使用 tcp://、udp://、ws://、wss:// 或 quic:// 开头。\n	Invalid address: %s. Please start with tcp://, udp://, ws://, wss:// or quic://.\n
开始安装 EasyTier 服务端	Installing the EasyTier server
\n请按提示输入 EasyTier 服务端配置：\n	\nEnter the EasyTier server configuration as prompted:\n
\n是否同时部署 Web 控制台（easytier-web-embed）？\n	\nDeploy the web console (easytier-web-embed) as well?\n
\nWeb 控制台地址说明：\n	\nWeb console address notes:\n
  --api-host 告诉前端「API 后端在哪」，必须是浏览器能访问的完整 URL。\n	  --api-host tells the frontend where the API backend is; it must be a full URL the browser can access.\n
  用 Nginx 反代时填反代地址，例如 https://easytier.example.com；\n	  When using Nginx as a reverse proxy, enter the proxy address, e.g. https://easytier.example.com;\n
  直接用 IP 访问时填 http://<公网IP>:<端口>；\n	  When accessing by IP directly, enter http://<public IP>:<port>;\n
  留空则不写该参数，需要在控制台页面手动指定 API 后端地址。\n\n	  Leave empty to omit this parameter; you must then set the API backend address manually on the console page.\n\n
  API 访问地址:   %s\n	  API address:     %s\n
  API 访问地址:   未设置（需在控制台页面手动指定）\n	  API address:     not set (must be set manually on the console page)\n
  Web/API 端口:   %s\n	  Web/API port:    %s\n
  配置下发:       %s://%s:%s\n	  Config delivery: %s://%s:%s\n
  Web 数据目录:   %s\n	  Web data dir:    %s\n
  Web 控制台:     未启用\n	  Web console:     disabled\n
确认写入配置并启动服务端？[y/N] 	Write the config and start the server? [y/N] 
拉取 Docker 镜像	Pulling the Docker image
启动 EasyTier 服务端和 Watchtower	Starting the EasyTier server and Watchtower
EasyTier 服务端安装完成	EasyTier server installed
查看容器：docker ps	View containers: docker ps
请确保防火墙已放行 TCP/UDP 11010 和 TCP 11011	Make sure the firewall allows TCP/UDP 11010 and TCP 11011
Web 控制台：未设置 API 地址，打开页面后需手动指定 API 后端地址	Web console: API address not set; you must specify the API backend address manually after opening the page
首次访问请先注册账号；控制台内置 admin/admin 与 user/user 账户，请立即修改密码	On first visit, register an account first; the console ships with admin/admin and user/user accounts, change the passwords immediately
注意：配置下发端口需能被节点直连，Nginx 反代不会转发 UDP	Note: the config delivery port must be directly reachable by nodes; an Nginx reverse proxy does not forward UDP
      节点端若提示 no running instances found，通常是这里未放行或协议填错	      If the node reports no running instances found, it is usually because this port is not allowed or the protocol is wrong
未检测到 EasyTier 客户端安装	EasyTier client installation not detected
\n将卸载 EasyTier 客户端：\n	\nThe EasyTier client will be uninstalled:\n
  停止并移除 systemd 服务：%s\n	  Stop and remove the systemd service: %s\n
  删除服务文件：%s\n	  Delete the service file: %s\n
  删除二进制文件：	  Delete the binary file: 
确认卸载 EasyTier 客户端？[y/N] 	Uninstall the EasyTier client? [y/N] 
已取消卸载	Uninstall cancelled
EasyTier 客户端卸载完成	EasyTier client uninstalled
未检测到 EasyTier 服务端安装	EasyTier server installation not detected
\n将卸载 EasyTier 服务端：\n	\nThe EasyTier server will be uninstalled:\n
  停止并删除 Docker Compose 容器（含 Web 控制台）\n	  Stop and remove the Docker Compose containers (including the web console)\n
  删除配置目录：%s\n	  Delete the config directory: %s\n
  Web 控制台数据目录：%s\n	  Web console data directory: %s\n
  数据目录：%s\n	  Data directory: %s\n
确认卸载 EasyTier 服务端？[y/N] 	Uninstall the EasyTier server? [y/N] 
停止并删除 EasyTier 服务端容器	Stopping and removing the EasyTier server containers
未检测到可用的 Docker Compose，跳过容器清理	No usable Docker Compose detected, skipping container cleanup
EasyTier 服务端卸载完成	EasyTier server uninstalled
未知	Unknown
未检测到 EasyTier 客户端，请先安装	EasyTier client not detected, please install it first
\n客户端升级信息：\n	\nClient upgrade info:\n
  当前版本：%s\n	  Current version: %s\n
  目标版本：%s\n	  Target version:  %s\n
  架构：    %s\n	  Architecture:   %s\n
  说明：    只替换二进制文件，不改动 %s\n\n	  Note:           only the binary is replaced, %s is left untouched\n\n
客户端已是最新版本，无需升级	The client is already up to date, no upgrade needed
确认升级 EasyTier 客户端？[y/N] 	Upgrade the EasyTier client? [y/N] 
已取消升级	Upgrade cancelled
升级失败，尝试恢复原服务	Upgrade failed, trying to restore the previous service
EasyTier 客户端升级失败，请检查网络后重试	EasyTier client upgrade failed, please check the network and retry
重启 EasyTier 服务	Restarting the EasyTier service
正在下载并替换二进制文件，期间服务保持运行	Downloading and replacing binaries while the service stays running
EasyTier 客户端升级失败，服务未受影响，请检查网络后重试	EasyTier client upgrade failed; the service was not affected, check the network and retry
EasyTier 服务将在后台延迟重启：若你正通过 EasyTier 隧道 SSH 连接，当前会话会断开，服务重启后请稍等重连	The EasyTier service will restart in the background shortly: if your SSH session goes through the EasyTier tunnel, it will disconnect; reconnect once the service is back
SSH 断开不会中断升级，重连后请用 easytier-core --version 确认版本	An SSH disconnect will not interrupt the upgrade; after reconnecting, verify the version with easytier-core --version
无法安排后台重启，请手动重启 EasyTier 服务	Could not schedule a background restart; please restart the EasyTier service manually
服务当前未运行，二进制已替换，请手动启动服务	The service is not currently running; binaries were replaced, please start the service manually
写入临时文件失败	Failed to write temporary file
替换二进制文件失败	Failed to replace binary file
未找到 Web 控制台数据库，跳过备份	Web console database not found, skipping backup
升级前未启用 Web 控制台，跳过数据库备份	Web console is not enabled before upgrade, skipping database backup
数据库备份失败，已中止升级	Database backup failed, upgrade aborted
未检测到 EasyTier 服务端，请先安装	EasyTier server not detected, please install it first
\n服务端升级信息：\n	\nServer upgrade info:\n
  目标版本：镜像 easytier/easytier:latest（Compose 中固定使用 latest）\n	  Target version: image easytier/easytier:latest (Compose always uses latest)\n
  Compose： %s\n	  Compose:       %s\n
  说明：    只拉取最新镜像并重建容器，%s 与 %s 中的数据保留\n\n	  Note:          only the latest image is pulled and the container is recreated; data in %s and %s is kept\n\n
确认升级 EasyTier 服务端？[y/N] 	Upgrade the EasyTier server? [y/N] 
拉取最新镜像	Pulling the latest image
重建并启动容器	Recreating and starting the containers
EasyTier 服务端升级完成	EasyTier server upgraded
提示：Compose 中启用了 Watchtower，镜像有新版本时也会自动更新	Note: Watchtower is enabled in Compose, so the image is also updated automatically when a new version is available
\n客户端服务状态：\n	\nClient service status:\n
运行状态：运行中\n	Running status: running\n
运行状态：未运行\n	Running status: not running\n
未找到 easytier-cli，无法查看节点信息	easytier-cli not found, cannot view node info
\n节点信息：\n	\nNode info:\n
easytier-core 进程正常，但当前没有任何运行中的网络实例	The easytier-core process is running, but there is no running network instance
常见原因：	Common causes: 
  1) 客户端连不上配置服务器（服务端防火墙/安全组未放行配置下发端口，或协议与端口不一致）	  1) The client cannot reach the config server (the server firewall/security group does not allow the config delivery port, or the protocol and port do not match)
  2) 控制台中不存在该用户名（配置服务器 URL 路径即 token，服务端默认不自动创建用户）	  2) The username does not exist in the console (the config server URL path is the token; the server does not create users automatically by default)
  3) 控制台尚未给该设备下发网络配置	  3) The console has not delivered the network config to this device yet
  failed to connect to config server; retrying → 网络 / 防火墙 / 协议	  failed to connect to config server; retrying → network / firewall / protocol
  config-server heartbeat failed            → 控制台用户名不存在	  config-server heartbeat failed            → console username does not exist
无法获取节点信息	Failed to get node info
未检测到可用的 Docker Compose	No usable Docker Compose detected
\n容器状态：\n	\nContainer status:\n
\nEasyTier 服务端最近日志：\n	\nRecent EasyTier server logs:\n
\nWeb 控制台最近日志：\n	\nRecent web console logs:\n
当前 Compose 未启用 Web 控制台，无需清理	The web console is not enabled in the current Compose, nothing to clean up
未找到 sqlite3，尝试自动安装	sqlite3 not found, trying to install it automatically
未找到 sqlite3，请手动安装后重试：apt-get install -y sqlite3	sqlite3 not found, please install it manually and retry: apt-get install -y sqlite3
未检测到可用的 Docker Compose，无法安全停止容器	No usable Docker Compose detected, cannot stop the containers safely
\n当前控制台账户：\n	\nCurrent console accounts:\n
未发现 admin / user 默认账户，无需清理	No default admin / user accounts found, nothing to clean up
检测到你还没有注册自己的账号！	You have not registered your own account yet!
删除默认账户后将没有任何账号可以登录控制台。	After deleting the default accounts, no account will be able to log in to the console.
请先在控制台注册自己的账号并确认能登录，再回来执行本操作。	Register your own account in the console and confirm you can log in, then come back to run this operation.
仍要继续？（输入 yes 确认，其他取消）	Continue anyway? (type yes to confirm, anything else cancels)
已取消	Cancelled
除默认账户外，另有 %s 个自有账号。\n	Besides the default accounts, you have %s account(s) of your own.\n
请确认这些账号你都能正常登录，否则删除后可能无法进入控制台。	Make sure you can log in to all of these accounts, otherwise you may not be able to access the console after deletion.
确认删除默认账户？[y/N] 	Delete the default accounts? [y/N] 
数据库备份失败，已中止	Database backup failed, aborted
停止 Web 控制台容器	Stopping the web console container
停止容器失败，已中止	Failed to stop the container, aborted
删除默认账户及其分组关联	Deleting the default accounts and their group associations
启动 Web 控制台容器	Starting the web console container
\n清理后账户：\n	\nAccounts after cleanup:\n
默认账户已删除	Default accounts deleted
建议同时在 compose 的 command 中加入 --disable-registration，防止他人注册	It is recommended to also add --disable-registration to the compose command to prevent others from registering
================ 升级 EasyTier ================	================ Upgrade EasyTier ================
 1) 升级客户端（替换二进制，保留现有配置）	 1) Upgrade the client (replace the binary, keep the existing config)
 2) 升级服务端（拉取最新镜像并重建容器）	 2) Upgrade the server (pull the latest image and recreate the container)
 0) 返回上级菜单	 0) Back to the previous menu
请选择 [0-2]：	Select [0-2]: 
请输入 0、1 或 2。\n	Please enter 0, 1 or 2.\n
================ 修改 EasyTier 配置 ================	================ Modify EasyTier Config ================
 1) 修改客户端配置	 1) Modify the client config
 2) 修改服务端配置	 2) Modify the server config
================ 卸载 EasyTier ================	================ Uninstall EasyTier ================
 1) 卸载客户端	 1) Uninstall the client
 2) 卸载服务端	 2) Uninstall the server
================ 查看 EasyTier 状态 ================	================ EasyTier Status ================
 1) 查看客户端状态	 1) View client status
 2) 查看服务端状态	 2) View server status
================ EasyTier 管理 ================	================ EasyTier Management ================
模块版本：%s\n	Module version: %s\n
 1) 安装客户端	 1) Install the client
 2) 安装服务端	 2) Install the server
 3) 修改配置	 3) Modify config
 4) 查看状态	 4) View status
 5) 卸载	 5) Uninstall
 6) 清理 Web 控制台默认账户（admin / user）	 6) Clean up the default web console accounts (admin / user)
 7) 升级	 7) Upgrade
 0) 返回主菜单	 0) Back to the main menu
请选择操作 [0-7]：	Select an action [0-7]: 
请输入 0、1、2、3、4、5、6 或 7。\n	Please enter 0, 1, 2, 3, 4, 5, 6 or 7.\n
Certbot 及插件已安装，无需重复安装。\n	Certbot and its plugins are already installed, no need to install again.\n
即将安装：%s\n	About to install: %s\n
错误：apt-get update 失败。\n	Error: apt-get update failed.\n
错误：Certbot 软件包安装失败。\n	Error: failed to install the Certbot packages.\n
Certbot 安装完成。\n	Certbot installed.\n
已存在 Cloudflare 凭据文件，是否重新输入邮箱和 API Key？[y/N]: 	A Cloudflare credentials file already exists. Re-enter the email and API Key? [y/N]: 
继续使用已有 Cloudflare 凭据文件：%s\n	Keeping the existing Cloudflare credentials file: %s\n
Cloudflare 邮箱: 	Cloudflare email: 
错误：Cloudflare 邮箱和 Global API Key 不能为空。\n	Error: the Cloudflare email and Global API Key cannot be empty.\n
错误：请先选择 1 安装 Certbot。\n	Error: please select 1 to install Certbot first.\n
要签发证书的域名: 	Domain for the certificate: 
错误：域名格式无效。\n	Error: invalid domain format.\n
警告：未找到 /usr/sbin/nginx，续期后的 reload 命令会失败。\n	Warning: /usr/sbin/nginx not found, the reload command after renewal will fail.\n
证书已存在，跳过初始签发：%s\n	The certificate already exists, skipping the initial issuance: %s\n
Let's Encrypt 通知邮箱: 	Let's Encrypt notification email: 
错误：Let's Encrypt 通知邮箱不能为空。\n	Error: the Let's Encrypt notification email cannot be empty.\n
错误：证书签发失败。\n	Error: certificate issuance failed.\n
证书目录：%s\n	Certificate directory: %s\n
定时任务：/etc/cron.d/certbot-renew\n	Cron job: /etc/cron.d/certbot-renew\n
证书处理完成。\n	Certificate processing done.\n
证书数量：0\n	Certificate count: 0\n
暂无证书。\n	No certificates.\n
证书数量：%s\n	Certificate count: %s\n
错误：读取证书信息失败。\n	Error: failed to read certificate info.\n
暂无可删除的证书。\n	No certificates to delete.\n
当前证书名称：\n	Current certificate name:\n
要删除的证书名称: 	Certificate name to delete: 
错误：证书名称无效。\n	Error: invalid certificate name.\n
错误：证书不存在：%s\n	Error: the certificate does not exist: %s\n
已取消删除。\n	Deletion cancelled.\n
错误：证书删除失败。\n	Error: failed to delete the certificate.\n
证书已删除：%s\n	Certificate deleted: %s\n
未找到 apt-get，Certbot 模块仅支持 Debian/Ubuntu。	apt-get not found, the Certbot module only supports Debian/Ubuntu.
================ Certbot 证书管理 ================	================ Certbot Certificate Management ================
 1) 安装 Certbot	 1) Install Certbot
 2) 生成证书	 2) Generate a certificate
 3) 查看证书	 3) View certificates
 4) 删除证书	 4) Delete a certificate
请选择 [0-4]：	Select [0-4]: 
请输入 0、1、2、3 或 4。\n	Please enter 0, 1, 2, 3 or 4.\n
按回车键返回主菜单...	Press Enter to return to the main menu...
运行依赖：	Runtime dependencies: 
  %-10s %s已安装%s\n	  %-10s %sinstalled%s\n
  %-10s %s缺失%s\n	  %-10s %smissing%s\n
下载工具：	Download tools: 
Realm：	Realm: 
  %-10s %s未安装%s\n	  %-10s %snot installed%s\n
依赖已安装	Dependencies installed
请先安装缺少的依赖后重试	Please install the missing dependencies and retry
未找到 curl 或 wget，无法下载 Realm	Neither curl nor wget found, cannot download Realm
未安装	Not installed
未能读取 GitHub 最新版本号，将直接使用 latest 下载地址	Could not read the latest GitHub version, falling back to the latest download URL
Realm 下载或安装失败，请检查网络后重试	Failed to download or install Realm, please check the network and retry
正在停止旧服务以完成更新...	Stopping the old service to complete the update...
更新完成，服务已重新启动	Update complete, the service has been restarted
Realm 已更新，但服务重启失败，请检查日志	Realm has been updated, but the service restart failed; please check the logs
当前版本：%s\n	Current version: %s\n
systemd 配置重载失败	Failed to reload the systemd config
服务自启动设置失败	Failed to enable the service at boot
无法识别初始化系统，将使用进程方式管理服务	Cannot identify the init system; the service will be managed as a process
Realm 启动失败，日志尾部：	Realm failed to start, log tail: 
配置验证失败，服务未启动	Config validation failed, the service was not started
不支持的服务管理方式	Unsupported service management mode
运行中	Running
已停止	Stopped
Realm 配置或运行检查失败：	Realm config or runtime check failed: 
监听 IP 不能为空	The listen IP cannot be empty
监听 IP 仅支持 IPv4 或 IPv6，例如 0.0.0.0、127.0.0.1、::	The listen IP only supports IPv4 or IPv6, e.g. 0.0.0.0, 127.0.0.1, ::
目标 IP/域名不能为空	The target IP/domain cannot be empty
WebSocket 路径必须以 / 开头	The WebSocket path must start with /
WebSocket 路径不能包含反斜杠、分号或双引号	The WebSocket path must not contain backslashes, semicolons or double quotes
UDP 明文	UDP plaintext
TCP+UDP 明文	TCP+UDP plaintext
WSS 服务端（加密）	WSS server (encrypted)
WSS 客户端（加密）	WSS client (encrypted)
WS 服务端（明文）	WS server (plaintext)
WS 客户端（明文）	WS client (plaintext)
TLS 服务端（加密）	TLS server (encrypted)
TLS 客户端（加密）	TLS client (encrypted)
TCP 明文	TCP plaintext
当前没有转发规则	No forwarding rules
序号	No.
监听地址	Listen address
目标地址	Target address
类型	Type
添加转发规则	Add a forwarding rule
选择传输类型：	Select the transport type: 
  %s1%s. TCP 明文\n	  %s1%s. TCP plaintext\n
  %s2%s. UDP 明文\n	  %s2%s. UDP plaintext\n
  %s3%s. TCP+UDP 明文\n	  %s3%s. TCP+UDP plaintext\n
  %s4%s. WS WebSocket 明文\n	  %s4%s. WS WebSocket plaintext\n
  %s5%s. WSS WebSocket 加密\n	  %s5%s. WSS WebSocket encrypted\n
  %s6%s. TLS 加密\n	  %s6%s. TLS encrypted\n
请选择 [1-6]，默认 1： 	Select [1-6], default 1: 
选择本机在链路中的角色：	Select the role of this host in the link: 
  %s1%s. 服务端：本机监听并接收 WebSocket/TLS 连接\n	  %s1%s. Server: this host listens for and accepts WebSocket/TLS connections\n
  %s2%s. 客户端：本机主动连接远端 Realm\n	  %s2%s. Client: this host actively connects to the remote Realm\n
请选择 [1-2]，默认 1： 	Select [1-2], default 1: 
角色选择无效	Invalid role selection
服务端证书：	Server certificate: 
  %s1%s. 自动生成自签名证书\n	  %s1%s. Generate a self-signed certificate automatically\n
  %s2%s. 使用现有证书和私钥\n	  %s2%s. Use an existing certificate and private key\n
证书模式选择无效	Invalid certificate mode selection
跳过证书校验（自签名证书或测试环境请选择是）	Skip certificate verification (choose yes for self-signed certificates or test environments)
传输类型选择无效	Invalid transport type selection
服务正在运行，正在应用新规则...	The service is running, applying the new rules...
服务重启成功	Service restarted successfully
规则已写入，但服务重启失败，请查看日志	The rules were written, but the service restart failed; please check the logs
规则验证失败，已撤销本次修改	Rule validation failed, this change has been reverted
Host/域名不能为空	The host/domain cannot be empty
 [默认 %s]	 [default %s]
：	: 
连续输入错误 3 次，已返回主菜单	3 consecutive invalid inputs, returning to the main menu
当前没有可删除的规则	No rules to delete
请输入要删除的规则序号，输入 0 取消： 	Enter the number of the rule to delete, or 0 to cancel: 
删除后的配置验证失败，操作已取消	Config validation after deletion failed, the operation was cancelled
规则已删除	Rule deleted
服务正在运行，正在应用变更...	The service is running, applying the changes...
服务重启失败，请查看日志	Service restart failed, please check the logs
当前系统未安装 crontab，无法管理定时任务	crontab is not installed on this system, cannot manage cron jobs
健康检查间隔分钟数（1-60），默认 5： 	Health check interval in minutes (1-60), default 5: 
间隔必须是 1-60 的整数	The interval must be an integer between 1 and 60
已添加每日 04:00 Realm 更新任务	Added the daily 04:00 Realm update job
服务健康检查任务已删除	The service health check job has been deleted
每日更新任务已删除	The daily update job has been deleted
当前没有由本脚本添加的定时任务	There are no cron jobs added by this script
定时任务管理	Cron job management
  %s1%s. 添加服务自动重启任务\n	  %s1%s. Add an automatic service restart job\n
  %s2%s. 添加每日 Realm 更新任务\n	  %s2%s. Add a daily Realm update job\n
  %s3%s. 查看定时任务\n	  %s3%s. View cron jobs\n
  %s4%s. 删除自动重启任务\n	  %s4%s. Delete the automatic restart job\n
  %s5%s. 删除每日更新任务\n	  %s5%s. Delete the daily update job\n
  %s0%s. 返回主菜单\n	  %s0%s. Back to the main menu\n
请选择 [0-5]： 	Select [0-5]: 
选择无效	Invalid selection
暂无日志	No logs
确定完全卸载 Realm（包括配置、日志、服务和定时任务）？	Completely uninstall Realm (including config, logs, service and cron jobs)?
当前不是 root，系统服务文件可能无法删除，已跳过系统服务清理	Not running as root, the system service files may not be removable; system service cleanup skipped
Realm 已完全卸载，本管理脚本已保留	Realm has been completely uninstalled; this management script has been kept
%s Realm 转发管理脚本 v%s %s\n	%s Realm forwarding management script v%s %s\n
 程序：%s\n	 Program: %s\n
 服务：%s\n	 Service: %s\n
 规则：%s 条\n	 Rules: %s\n
 %s1%s. 安装/更新 Realm\n	 %s1%s. Install/update Realm\n
 %s2%s. 添加转发规则\n	 %s2%s. Add a forwarding rule\n
 %s3%s. 查看转发规则\n	 %s3%s. View forwarding rules\n
 %s4%s. 删除转发规则\n	 %s4%s. Delete a forwarding rule\n
 %s5%s. 启动服务\n	 %s5%s. Start the service\n
 %s6%s. 停止服务\n	 %s6%s. Stop the service\n
 %s7%s. 重启服务\n	 %s7%s. Restart the service\n
 %s8%s. 定时任务管理\n	 %s8%s. Cron job management\n
 %s9%s. 查看日志\n	 %s9%s. View logs\n
 %s10%s. 完全卸载\n	 %s10%s. Uninstall completely\n
 %s0%s. 退出脚本\n	 %s0%s. Exit the script\n
Realm 未安装	Realm is not installed
Realm 未安装，请从主菜单选择第 1 项安装	Realm is not installed; select item 1 in the main menu to install it
guard: Realm 未安装	guard: Realm is not installed
guard: Realm 服务未运行，尝试重启	guard: the Realm service is not running, trying to restart
guard: Realm 服务已恢复	guard: the Realm service has recovered
guard: Realm 服务恢复失败	guard: failed to recover the Realm service
正在检查依赖...	Checking dependencies...
缺少下载工具，无法自动安装 Realm	No download tool available, cannot install Realm automatically
Realm 未安装，请从主菜单选择第 1 项手动安装	Realm is not installed; select item 1 in the main menu to install it manually
请选择 [0-10]： 	Select [0-10]: 
Realm 未安装，请先选择第 1 项安装	Realm is not installed, please select item 1 to install it first
Realm 服务已在运行	The Realm service is already running
服务启动失败	Failed to start the service
Realm 服务已停止	The Realm service has been stopped
Realm 服务未运行	The Realm service is not running
Realm 服务已重启	The Realm service has been restarted
服务重启失败	Failed to restart the service
已返回主菜单	Returned to the main menu
EasyTier 组网（客户端 / 服务端）	EasyTier networking (client / server)
Certbot 证书管理	Certbot certificate management
Realm 端口转发（规则 / 守护 / 更新）	Realm port forwarding (rules / watchdog / update)
未知选项：$1（使用 --help 查看用法）	Unknown option: $1 (use --help to see the usage)
================ 安装管理程序 ================	================ Install Manager ================
脚本版本：%s\n	Script version: %s\n
 0) 退出	 0) Exit
已退出安装管理程序	Exited the install manager
请输入 0 或 1-%d。\n	Please enter 0 or 1-%d.\n
用法: sudo bash %s [选项] [域名]\n	Usage: sudo bash %s [options] [domain]\n
选项:\n	Options:\n
  -h, --help     显示本帮助\n	  -h, --help     Show this help\n
  --version      显示脚本版本\n	  --version      Show script version\n
  --lang zh|en   界面语言 / interface language\n	  --lang zh|en   Interface language\n
参数:\n	Arguments:\n
  域名           可选，Certbot 模块生成证书时的默认域名\n	  domain         Optional, default domain used by the Certbot module\n
子命令（供 Realm 定时任务使用，一般无需手动执行）:\n	Subcommands (for Realm cron jobs, usually not needed manually):\n
模块:\n	Modules:\n
用法：sudo bash install.sh realm [check|install|update|show|run|guard|help]\n	Usage: sudo bash install.sh realm [check|install|update|show|run|guard|help]\n
不带参数或使用 menu 时进入交互菜单。\n	Without arguments, or with "menu", the interactive menu is shown.\n
该子命令主要供 cron 守护/更新任务调用。\n	This subcommand is mainly called by cron watchdog/update jobs.\n
常用环境变量：\n	Common environment variables:\n
  REALM_BIN               Realm 可执行文件路径\n	  REALM_BIN               Path to the Realm binary\n
  REALM_CONFIG_DIR        配置目录\n	  REALM_CONFIG_DIR        Config directory\n
  REALM_LOG_FILE          日志文件路径\n	  REALM_LOG_FILE          Log file path\n
  REALM_PID_FILE          进程管理 PID 文件\n	  REALM_PID_FILE          PID file for process management\n
  REALM_SKIP_CONFIG_TEST  设为 1 时跳过启动前配置测试\n	  REALM_SKIP_CONFIG_TEST  Set to 1 to skip the pre-start config test\n
错误：	Error: 
文件	file
I18N_CATALOG

    while IFS=$'\t' builtin read -r line || [[ -n ${line} ]]; do
        if [[ -z ${line} || ${line} == \#* ]]; then
            continue
        fi
        if [[ ${line} != *$'\t'* ]]; then
            continue
        fi
        I18N_RULE_RE+=("${line%%$'\t'*}")
        I18N_RULE_EN+=("${line#*$'\t'}")
    done <<'I18N_RULES'
^请使用 root 权限运行：sudo bash (.+)$	Please run as root: sudo bash $1
^检测到缺少系统依赖：(.+)$	Missing system dependencies detected: $1
^无法自动安装系统依赖：(.+)，请手动安装后重试$	Cannot install the system dependencies automatically: $1, please install them manually and retry
^获取到的版本号格式不正确：(.+)$	The version obtained has an invalid format: $1
^不支持的架构：(.+)。可使用 EASYTIER_ARCH 手动指定架构$	Unsupported architecture: $1. You can set the architecture manually with EASYTIER_ARCH
^下载 EasyTier ([^[:space:]]+)（([^[:space:]]+)）$	Downloading EasyTier $1 ($2)
^EasyTier (.+) 安装完成$	EasyTier $1 installed
^请在控制台用 (.+) 登录，确认节点已出现后再下发网络配置$	Log in to the console with $1, confirm the node appears, then deliver the network config
^请确认服务端防火墙/安全组已放行 ([^[:space:]]+) 端口 ([^[:space:]]+)，否则节点拿不到配置$	Make sure the server firewall/security group allows $1 port $2, otherwise the node cannot get the config
^查看状态：systemctl status (.+)$	View status: systemctl status $1
^启用 Web 控制台？\[(.+)/n\] $	Enable the web console? [$1/n] 
^查看日志：(.+) -f ([^[:space:]]+) logs -f easytier$	View logs: $1 -f $2 logs -f easytier
^Web 控制台：(.+)$	Web console: $1
^节点接入控制台：easytier-core -w ([^[:space:]]+)://([^[:space:]]+):([^[:space:]]+)/<控制台用户名>$	Join the console from the node: easytier-core -w $1://$2:$3/<console username>
^Web 控制台日志：(.+) -f ([^[:space:]]+) logs -f ([^[:space:]]+)$	Web console logs: $1 -f $2 logs -f $3
^请确保防火墙已放行 TCP ([^[:space:]]+) 和 UDP ([^[:space:]]+)$	Make sure the firewall allows TCP $1 and UDP $2
^请确保防火墙已放行 TCP ([^[:space:]]+) 和 TCP ([^[:space:]]+)$	Make sure the firewall allows TCP $1 and TCP $2
^停止并禁用 (.+) 服务$	Stopping and disabling the $1 service
^是否同时删除 Web 控制台数据目录 (.+)（含账号与数据库）？\[y/N\] $	Also delete the web console data directory $1 (including accounts and database)? [y/N] 
^已保留 Web 控制台数据目录：(.+)$	The web console data directory has been kept: $1
^是否同时删除数据目录 (.+)？\[y/N\] $	Also delete the data directory $1? [y/N] 
^已保留数据目录：(.+)$	The data directory has been kept: $1
^未找到 (.+)，仅替换了二进制文件，请手动启动客户端$	$1 not found, only the binary was replaced; please start the client manually
^EasyTier 客户端已升级到 (.+)$	The EasyTier client has been upgraded to $1
^如需回退：EASYTIER_VERSION=vX\.Y\.Z bash (.+) 后重新安装客户端$	To roll back: run EASYTIER_VERSION=vX.Y.Z bash $1 to reinstall the client
^排查日志：journalctl -u (.+) -n 60 --no-pager$	Check the logs: journalctl -u $1 -n 60 --no-pager
^未找到 Compose 文件：(.+)$	Compose file not found: $1
^未找到控制台数据库：(.+)（Web 控制台可能尚未启动过）$	Console database not found: $1 (the web console may never have been started)
^即将永久删除 ([0-9]+) 个默认账户（admin / user）$	About to permanently delete $1 default accounts (admin / user)
^备份数据库到 (.+)$	Backing up the database to $1
^删除失败，数据库未改动；可从 (.+) 恢复$	Deletion failed, the database was not modified; you can restore it from $1
^容器启动失败，请手动检查：(.+) -f ([^[:space:]]+) ps$	Failed to start the container, please check manually: $1 -f $2 ps
^仍残留 ([0-9]+) 个默认账户，请检查数据库$	$1 default accounts still remain, please check the database
^备份文件：(.+)（如误删可用它恢复）$	Backup file: $1 (you can use it to recover from an accidental deletion)
^确认删除证书 (.+) 及其续期配置？\[y/N\]: $	Delete the certificate $1 and its renewal config? [y/N]: 
^缺少必要依赖：(.+)$	Missing required dependencies: $1
^依赖自动安装失败，请手动安装：(.+)$	Automatic dependency installation failed, please install manually: $1
^暂不支持当前架构：(.+)$	The current architecture is not supported yet: $1
^检测到 Realm 最新版本：(.+)$	Latest Realm version detected: $1
^下载：(.+)$	Downloading: $1
^下载失败，尝试下一个安装包：(.+)$	Download failed, trying the next package: $1
^解压失败：(.+)$	Extraction failed: $1
^安装包中未找到 realm 可执行文件：(.+)$	The realm executable was not found in the package: $1
^二进制不可用：(.+)$	Binary not usable: $1
^安装完成：(.+)$	Installation complete: $1
^无法创建配置目录：(.+)$	Cannot create the config directory: $1
^无法创建日志目录：(.+)$	Cannot create the log directory: $1
^已创建配置文件：(.+)$	Config file created: $1
^Realm 已在运行，PID：([0-9]+)$	Realm is already running, PID: $1
^Realm 已启动，PID：([0-9]+)$	Realm started, PID: $1
^端口必须是 1-65535 的整数，当前为：(.+)$	The port must be an integer between 1 and 65535, current value: $1
^端口必须是 1-65535，当前为：(.+)$	The port must be 1-65535, current value: $1
^监听 IP 格式无效：(.+)$	Invalid listen IP format: $1
^目标 IP/域名格式无效：(.+)$	Invalid target IP/domain format: $1
^(.+) 请填写绝对路径$	$1 please enter an absolute path
^(.+)不存在：(.+)$	$1 does not exist: $2
^(.+)路径不能包含分号$	$1 path must not contain semicolons
^本机端口 (.+) 已被占用$	Local port $1 is already in use
^监听地址 (.+) 已存在，不能重复添加$	The listen address $1 already exists and cannot be added twice
^规则已添加：([^[:space:]]+) -> ([^[:space:]]+)$	Rule added: $1 -> $2
^Host/域名格式无效：(.+)$	Invalid host/domain format: $1
^序号无效：(.+)$	Invalid number: $1
^已添加服务健康检查任务，每 ([0-9]+) 分钟检查一次$	Service health check job added, checking every $1 minutes
^日志文件：(.+)$	Log file: $1
^选择无效：(.+)$	Invalid selection: $1
^请选择操作 \[0-([0-9]+)\]：$	Select an action [0-$1]: 
I18N_RULES

    I18N_READY=1
}

# 翻译一个字符串，结果写入 I18N_OUT（避免命令替换丢失结尾换行）
i18n_t() {
    local s="$1"
    local i=0
    local n=0
    local cap=""
    local out=""

    I18N_OUT="${s}"

    if [[ ${SCRIPT_LANG} != "en" || ${I18N_READY} -ne 1 || ${I18N_SUPPORTED} -ne 1 ]]; then
        return 0
    fi

    if [[ -n ${I18N_DICT["${s}"]+x} ]]; then
        I18N_OUT="${I18N_DICT["${s}"]}"
        return 0
    fi

    for i in "${!I18N_RULE_RE[@]}"; do
        if [[ ${s} =~ ${I18N_RULE_RE[i]} ]]; then
            out="${I18N_RULE_EN[i]}"
            for n in 1 2 3 4 5 6 7 8 9; do
                if [[ -n ${BASH_REMATCH[n]+x} ]]; then
                    cap="${BASH_REMATCH[n]}"
                    if [[ -n ${I18N_DICT["${cap}"]+x} ]]; then
                        cap="${I18N_DICT["${cap}"]}"
                    fi
                    out="${out//\$$n/${cap}}"
                fi
            done
            I18N_OUT="${out}"
            return 0
        fi
    done

    return 0
}

# 包装 printf：翻译格式串与含非 ASCII 字符的参数
printf() {
    if [[ ${SCRIPT_LANG} != "en" || ${I18N_READY} -ne 1 || ${I18N_SUPPORTED} -ne 1 || $# -eq 0 || $1 == -* ]]; then
        builtin printf "$@"
        return $?
    fi

    local __i18n_fmt="$1"
    shift
    local -a __i18n_args=()
    local __i18n_a=""

    i18n_t "${__i18n_fmt}"
    __i18n_fmt="${I18N_OUT}"

    for __i18n_a in "$@"; do
        if [[ ${__i18n_a} == *[![:ascii:]]* ]]; then
            i18n_t "${__i18n_a}"
            __i18n_args+=("${I18N_OUT}")
        else
            __i18n_args+=("${__i18n_a}")
        fi
    done

    builtin printf "${__i18n_fmt}" "${__i18n_args[@]}"
}

# 包装 read：翻译 -p 提示
read() {
    local -a __i18n_rargs=("$@")
    local __i18n_i=0

    if [[ ${SCRIPT_LANG} == "en" && ${I18N_READY} -eq 1 && ${I18N_SUPPORTED} -eq 1 ]]; then
        for __i18n_i in "${!__i18n_rargs[@]}"; do
            if [[ ${__i18n_rargs[__i18n_i]} == "-p" && -n ${__i18n_rargs[__i18n_i+1]+x} ]]; then
                i18n_t "${__i18n_rargs[__i18n_i+1]}"
                __i18n_rargs[__i18n_i+1]="${I18N_OUT}"
                break
            fi
        done
    fi

    builtin read "${__i18n_rargs[@]}"
}

# 启动时载入词典，并读取环境变量中的语言设置
i18n_init() {
    case "${GETSCRIPT_LANG:-}" in
        zh|en) SCRIPT_LANG="${GETSCRIPT_LANG}" ;;
    esac

    if [[ ${I18N_SUPPORTED} -eq 1 ]]; then
        i18n_load
    fi
}

# 未通过参数/环境变量指定语言时，进入主菜单前询问一次（非交互环境默认中文）
i18n_select_lang() {
    local choice=""

    if [[ -n ${SCRIPT_LANG} ]]; then
        return 0
    fi

    if [[ ! -t 0 || ! -t 1 ]]; then
        SCRIPT_LANG="zh"
        return 0
    fi

    builtin printf '\n请选择语言 / Select language:\n'
    builtin printf '  1) 中文\n'
    builtin printf '  2) English\n'
    while true; do
        if ! IFS= builtin read -r -p "请选择 [1-2] / Choose [1-2]: " choice; then
            SCRIPT_LANG="zh"
            return 0
        fi
        choice="$(trim "${choice}")"
        case "${choice}" in
            1)
                SCRIPT_LANG="zh"
                return 0
                ;;
            2)
                SCRIPT_LANG="en"
                return 0
                ;;
            *)
                builtin printf '请输入 1 或 2 / Please enter 1 or 2.\n' >&2
                ;;
        esac
    done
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

ET_MODULE_VERSION="1.4.1"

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
            ppc64le) arch="ppc64le" ;;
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

# 域名或 IP（IPv4/IPv6 字面量），用于配置下发地址
et_valid_host() {
    [[ $1 =~ ^[A-Za-z0-9]([A-Za-z0-9._:-]*[A-Za-z0-9])?$ ]]
}

# 完整 URL（http/https，可带端口与路径），用于 --api-host
et_valid_url() {
    [[ $1 =~ ^https?://[A-Za-z0-9]([A-Za-z0-9._:-]*[A-Za-z0-9])?(/[^[:space:]\"\'\\]*)?$ ]]
}

et_valid_web_protocol() {
    [[ $1 =~ ^(tcp|udp|ws)$ ]]
}

# 节点接入控制台时 -w 支持的协议（比服务端下发协议多一个 wss）
et_valid_console_protocol() {
    [[ $1 =~ ^(tcp|udp|ws|wss)$ ]]
}

# 控制台用户名：需与控制台注册的用户名完全一致
et_valid_console_username() {
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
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
        if [[ ${kind} == "url_optional" ]]; then
            # 不显示为默认值，避免误以为回车即采用
            if [[ -n ${default} ]]; then
                printf '%s（直接回车=留空；参考：%s）：' "${label}" "${default}" >&2
            else
                printf '%s（直接回车=留空）：' "${label}" >&2
            fi
        elif [[ -n ${default} ]]; then
            printf '%s [%s]：' "${label}" "${default}" >&2
        else
            printf '%s：' "${label}" >&2
        fi
        IFS= read -r value || die "读取输入失败"
        value="$(trim "${value}")"

        # url_optional：直接回车表示留空，不套用默认值
        # （留空 = 不写 --api-host，由用户在控制台页面手动指定）
        if [[ ${kind} == "url_optional" && -z ${value} ]]; then
            printf '\n'
            return
        fi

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
            url|url_optional)
                if ! et_valid_url "${value}"; then
                    printf '请输入完整 URL，例如 https://easytier.example.com 或 http://203.0.113.10:11211。\n' >&2
                    continue
                fi
                ;;
            protocol)
                if ! et_valid_web_protocol "${value}"; then
                    printf '只支持 tcp、udp 或 ws。\n' >&2
                    continue
                fi
                ;;
            console_protocol)
                if ! et_valid_console_protocol "${value}"; then
                    printf '只支持 udp、tcp、ws 或 wss。\n' >&2
                    continue
                fi
                ;;
            console_username)
                if ! et_valid_console_username "${value}"; then
                    printf '只允许字母、数字、点、下划线和连字符，且需以字母或数字开头。\n' >&2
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

# 接入 Web 控制台的客户端：配置由控制台下发，
# 因此不再写 --network-name / --network-secret / --peers。
et_write_service_console() {
    local hostname_value="$1"
    local config_server="$2"
    local exec_line=""

    hostname_value="$(et_systemd_quote "${hostname_value}")"

    exec_line="/usr/bin/easytier-core"
    exec_line+=" --hostname \"${hostname_value}\""
    exec_line+=" --config-server \"$(et_systemd_quote "${config_server}")\""
    exec_line+=" --latency-first"

    cat >"${ET_SERVICE_FILE}" <<EOF
[Unit]
Description=EasyTier network client (managed by web console)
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
    local target=""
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

    # 先写到同目录临时文件再原子替换：服务未停止时也不会报 Text file busy，
    # 替换完成前运行中的进程仍使用旧二进制，网络与 SSH 不会中断。
    for binary in "${ET_CLIENT_BINARIES[@]}"; do
        if [[ -f "${source_dir}/${binary}" ]]; then
            target="${ET_BIN_DIR}/.${binary}.new.$$"
            install -m 0755 "${source_dir}/${binary}" "${target}" || die "写入临时文件失败"
            mv -f "${target}" "${ET_BIN_DIR}/${binary}" || {
                rm -f "${target}"
                die "替换二进制文件失败"
            }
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
    local web_config_host="${10:-}"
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
    # 镜像自带针对 easytier-core 的 HEALTHCHECK，Web 容器里执行会一直失败，这里禁用
    healthcheck:
      test: ["NONE"]
    environment:
      - TZ=${TIME_ZONE}
    image: easytier/easytier:latest
    entrypoint: ["/sbin/tini", "--", "easytier-web-embed"]
    volumes:
      - ${ET_WEB_DATA_DIR}:/data
    command:
      - "--api-server-port"
      - "${web_api_port}"
EOF
        # 留空则不写 --api-host，前端需手动指定 API 后端地址
        if [[ -n ${web_api_url} ]]; then
            cat >>"${tmp_file}" <<EOF
      - "--api-host"
      - "${web_api_url}"
EOF
        fi
        # 2.7.2+ 支持 --config-server-host：控制台生成设备接入命令时使用该地址
        if [[ -n ${web_config_host} ]]; then
            cat >>"${tmp_file}" <<EOF
      - "--config-server-host"
      - "${web_config_host}"
EOF
        fi
        cat >>"${tmp_file}" <<EOF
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
    local mode=""
    local console_host=""
    local console_port="${ET_WEB_CONFIG_PORT}"
    local console_protocol="${ET_WEB_CONFIG_PROTOCOL}"
    local console_username=""
    local config_server=""
    local -a peer_array=()

    log "开始安装 EasyTier 客户端"

    version="$(et_get_latest_tag)"
    arch="$(et_get_arch)"

    printf '\n请选择客户端配置方式：\n'
    printf '  1) CLI 组网：配置写在本机，不受控制台管理\n'
    printf '  2) 接入 Web 控制台：配置由控制台下发，节点可在面板中管理\n'
    while true; do
        IFS= read -r -p "请选择 [1-2]：" mode || die "读取输入失败"
        mode="$(trim "${mode}")"
        case "${mode}" in
            1|2) break ;;
            *) printf '请输入 1 或 2。\n' >&2 ;;
        esac
    done

    printf '\n请按提示输入 EasyTier 客户端配置：\n'
    node_hostname="$(et_prompt_value "Hostname（节点名称）" identifier)"

    if [[ ${mode} == "2" ]]; then
        printf '\n接入控制台说明：\n'
        printf '  - 用户名必须与控制台中注册的账号完全一致\n'
        printf '  - 请勿使用默认的 admin / user 账户，否则节点会被任意登录者管理\n'
        printf '  - 接入后网络参数（网络名称/密钥/IP/对等节点）由控制台下发\n'
        printf '  - 服务端防火墙/安全组必须放行配置下发端口，且协议与端口要和下面填写的一致，\n'
        printf '    否则节点会一直拿不到配置（easytier-cli node 提示 no running instances found）\n\n'

        console_host="$(et_prompt_value "控制台地址（域名或 IP）" host)"
        console_port="$(et_prompt_value "配置下发端口" port "${console_port}")"
        console_protocol="$(et_prompt_value "配置下发协议（udp/tcp/ws/wss）" console_protocol "${console_protocol}")"
        console_username="$(et_prompt_value "控制台用户名" console_username)"
        config_server="${console_protocol}://${console_host}:${console_port}/${console_username}"

        printf '\n即将写入以下配置：\n'
        printf '  Hostname:       %s\n' "${node_hostname}"
        printf '  配置服务器:     %s\n' "${config_server}"
        printf '  网络参数:       由控制台下发\n'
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
        et_write_service_console "${node_hostname}" "${config_server}"

        log "加载 systemd 配置并启动服务"
        systemctl daemon-reload
        if systemctl is-active --quiet "${ET_SERVICE_NAME}.service"; then
            systemctl restart "${ET_SERVICE_NAME}.service"
        else
            systemctl enable --now "${ET_SERVICE_NAME}.service"
        fi

        log "EasyTier ${version} 安装完成"
        log "请在控制台用 ${console_username} 登录，确认节点已出现后再下发网络配置"
        log "请确认服务端防火墙/安全组已放行 ${console_protocol} 端口 ${console_port}，否则节点拿不到配置"
        log "查看状态：systemctl status ${ET_SERVICE_NAME}"
        log "查看节点：easytier-cli node"
        return 0
    fi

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
    local web_api_url=""
    local web_api_port="${ET_WEB_API_PORT}"
    local web_config_host=""
    local web_config_port="${ET_WEB_CONFIG_PORT}"
    local web_config_protocol="${ET_WEB_CONFIG_PROTOCOL}"
    local detected_host=""
    local api_url_default=""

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

        printf '\nWeb 控制台地址说明：\n'
        printf '  --api-host 告诉前端「API 后端在哪」，必须是浏览器能访问的完整 URL。\n'
        printf '  用 Nginx 反代时填反代地址，例如 https://easytier.example.com；\n'
        printf '  直接用 IP 访问时填 http://<公网IP>:<端口>；\n'
        printf '  留空则不写该参数，需要在控制台页面手动指定 API 后端地址。\n\n'

        web_api_port="$(et_prompt_value "Web/API 监听端口" port "${web_api_port}")"
        if [[ -n ${detected_host} ]]; then
            api_url_default="http://${detected_host}:${web_api_port}"
        else
            api_url_default=""
        fi
        web_api_url="$(et_prompt_value "API 访问地址（完整 URL，可留空）" url_optional "${api_url_default}")"

        web_config_host="$(et_prompt_value "配置下发地址（easytier-core 接入用，域名或 IP）" host "${detected_host}")"
        web_config_port="$(et_prompt_value "配置下发端口" port "${web_config_port}")"
        web_config_protocol="$(et_prompt_value "配置下发协议（tcp/udp/ws）" protocol "${web_config_protocol}")"
    fi

    printf '\n即将写入以下配置：\n'
    printf '  Hostname:       %s\n' "${server_hostname}"
    printf '  IPv4:           %s\n' "${server_ipv4}"
    printf '  Network name:   %s\n' "${network_name}"
    printf '  Network secret: %s\n' "${network_secret}"
    printf '  Compose file:   %s\n' "${ET_COMPOSE_FILE}"
    if [[ ${web_enabled} == "y" ]]; then
        if [[ -n ${web_api_url} ]]; then
            printf '  API 访问地址:   %s\n' "${web_api_url}"
        else
            printf '  API 访问地址:   未设置（需在控制台页面手动指定）\n'
        fi
        printf '  Web/API 端口:   %s\n' "${web_api_port}"
        printf '  配置下发:       %s://%s:%s\n' \
            "${web_config_protocol}" "${web_config_host}" "${web_config_port}"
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
        "${web_config_protocol}" \
        "${web_config_host}"

    log "拉取 Docker 镜像"
    "${ET_COMPOSE_CMD[@]}" -f "${ET_COMPOSE_FILE}" pull

    log "启动 EasyTier 服务端和 Watchtower"
    "${ET_COMPOSE_CMD[@]}" -f "${ET_COMPOSE_FILE}" up -d --remove-orphans

    log "EasyTier 服务端安装完成"
    log "查看容器：docker ps"
    log "查看日志：${ET_COMPOSE_CMD[*]} -f ${ET_COMPOSE_FILE} logs -f easytier"
    log "请确保防火墙已放行 TCP/UDP 11010 和 TCP 11011"

    if [[ ${web_enabled} == "y" ]]; then
        if [[ -n ${web_api_url} ]]; then
            log "Web 控制台：${web_api_url}"
        else
            log "Web 控制台：未设置 API 地址，打开页面后需手动指定 API 后端地址"
        fi
        log "首次访问请先注册账号；控制台内置 admin/admin 与 user/user 账户，请立即修改密码"
        log "节点接入控制台：easytier-core -w ${web_config_protocol}://${web_config_host}:${web_config_port}/<控制台用户名>"
        log "Web 控制台日志：${ET_COMPOSE_CMD[*]} -f ${ET_COMPOSE_FILE} logs -f ${ET_WEB_SERVICE_NAME}"
        if [[ ${web_config_protocol} == "udp" ]]; then
            log "请确保防火墙已放行 TCP ${web_api_port} 和 UDP ${web_config_port}"
        else
            log "请确保防火墙已放行 TCP ${web_api_port} 和 TCP ${web_config_port}"
        fi
        log "注意：配置下发端口需能被节点直连，Nginx 反代不会转发 UDP"
        log "      节点端若提示 no running instances found，通常是这里未放行或协议填错"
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

# 提取版本号中的 x.y.z 部分，便于比较。
# easytier-core --version 的输出形如 "easytier-core 2.6.4-<commit>-<date>"，可能带后缀。
et_norm_version() {
    local value="$1"

    value="$(trim "${value}")"
    value="${value##* }"
    value="${value#v}"
    value="${value%%-*}"
    value="${value%%~*}"
    printf '%s' "${value}"
}

# 读取本机客户端版本（原始输出），失败返回非 0
et_client_version() {
    local binary="${ET_BIN_DIR}/easytier-core"
    local raw=""

    [[ -x "${binary}" ]] || return 1

    raw="$("${binary}" --version 2>/dev/null)" || return 1
    raw="${raw%%$'\n'*}"
    raw="$(trim "${raw}")"
    [[ -n ${raw} ]] || return 1

    printf '%s' "${raw}"
}

# 读取服务端容器内版本（原始输出），失败返回非 0
et_server_version() {
    local raw=""

    command -v docker >/dev/null 2>&1 || return 1
    docker inspect "${ET_CONTAINER_NAME}" >/dev/null 2>&1 || return 1

    raw="$(docker exec "${ET_CONTAINER_NAME}" easytier-core --version 2>/dev/null)" || return 1
    raw="${raw%%$'\n'*}"
    raw="$(trim "${raw}")"
    [[ -n ${raw} ]] || return 1

    printf '%s' "${raw}"
}

# 延迟重启 systemd 服务：通过 systemd-run 定时器或脱离当前会话的后台进程执行，
# 这样即使重启导致 EasyTier 隧道断开、SSH 会话被关闭，重启也会完整执行。
et_schedule_service_restart() {
    local svc="${ET_SERVICE_NAME}.service"
    local delay="${1:-5}"
    local systemctl_bin=""

    systemctl_bin="$(command -v systemctl || true)"
    [[ -n ${systemctl_bin} ]] || return 1

    if command -v systemd-run >/dev/null 2>&1; then
        if systemd-run --quiet --collect --unit="easytier-restart-$$" \
            --on-active="${delay}s" --timer-property=AccuracySec=100ms \
            "${systemctl_bin}" restart "${svc}" >/dev/null 2>&1; then
            return 0
        fi
    fi

    # 兜底：新会话 + 忽略 SIGHUP，SSH 断开不会杀掉重启命令
    if command -v setsid >/dev/null 2>&1; then
        setsid nohup /bin/sh -c "sleep ${delay}; '${systemctl_bin}' restart '${svc}'" >/dev/null 2>&1 &
    else
        nohup /bin/sh -c "sleep ${delay}; '${systemctl_bin}' restart '${svc}'" >/dev/null 2>&1 &
    fi
    return 0
}

# 升级客户端：只替换二进制文件，不改动 systemd 服务文件（CLI 组网与控制台接入都适用）
# 升级期间服务保持运行，最后再延迟重启，避免通过 EasyTier 隧道 SSH 连接时中途断线导致升级中断
et_upgrade_client() {
    local current_raw="未知"
    local current=""
    local raw=""
    local latest=""
    local arch=""
    local confirm=""

    if ! et_client_installed; then
        log "未检测到 EasyTier 客户端，请先安装"
        return 0
    fi

    et_check_client_prerequisites

    latest="$(et_get_latest_tag)"
    arch="$(et_get_arch)"

    if raw="$(et_client_version)"; then
        current_raw="${raw}"
        current="$(et_norm_version "${raw}")"
    fi

    printf '\n客户端升级信息：\n'
    printf '  当前版本：%s\n' "${current_raw}"
    printf '  目标版本：%s\n' "${latest}"
    printf '  架构：    %s\n' "${arch}"
    printf '  说明：    只替换二进制文件，不改动 %s\n\n' "${ET_SERVICE_FILE}"

    if [[ -n ${current} && ${current} == "$(et_norm_version "${latest}")" ]]; then
        log "客户端已是最新版本，无需升级"
        return 0
    fi

    read -r -p "确认升级 EasyTier 客户端？[y/N] " confirm || die "读取输入失败"
    if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
        log "已取消升级"
        return 0
    fi

    # 升级期间不停止服务：先下载、校验并原子替换二进制（运行中的进程继续使用旧文件），
    # 最后再延迟重启服务，因此通过 EasyTier 隧道 SSH 连接时断开也不会中断升级。
    log "正在下载并替换二进制文件，期间服务保持运行"
    if ! ( et_install_binaries "${latest}" "${arch}" ); then
        die "EasyTier 客户端升级失败，服务未受影响，请检查网络后重试"
    fi

    if [[ ! -f "${ET_SERVICE_FILE}" ]]; then
        warn "未找到 ${ET_SERVICE_FILE}，仅替换了二进制文件，请手动启动客户端"
        log "EasyTier 客户端已升级到 ${latest}"
        return 0
    fi

    if systemctl is-active --quiet "${ET_SERVICE_NAME}.service"; then
        systemctl daemon-reload
        if et_schedule_service_restart 5; then
            log "EasyTier 服务将在后台延迟重启：若你正通过 EasyTier 隧道 SSH 连接，当前会话会断开，服务重启后请稍等重连"
            log "SSH 断开不会中断升级，重连后请用 easytier-core --version 确认版本"
        else
            warn "无法安排后台重启，请手动重启 EasyTier 服务"
        fi
    else
        log "服务当前未运行，二进制已替换，请手动启动服务"
    fi

    log "EasyTier 客户端已升级到 ${latest}"
    log "如需回退：EASYTIER_VERSION=vX.Y.Z bash ${SCRIPT_NAME} 后重新安装客户端"
}

# 升级服务端：拉取最新镜像并重建容器，数据目录保持不变
et_upgrade_server() {
    local current_raw="未知"
    local raw=""
    local confirm=""
    local db_backup=""
    local ext=""

    if ! et_server_installed; then
        log "未检测到 EasyTier 服务端，请先安装"
        return 0
    fi

    et_check_server_prerequisites

    if raw="$(et_server_version)"; then
        current_raw="${raw}"
    fi

    printf '\n服务端升级信息：\n'
    printf '  当前版本：%s\n' "${current_raw}"
    printf '  目标版本：镜像 easytier/easytier:latest（Compose 中固定使用 latest）\n'
    printf '  Compose： %s\n' "${ET_COMPOSE_FILE}"
    printf '  说明：    只拉取最新镜像并重建容器，%s 与 %s 中的数据保留\n\n' \
        "${ET_DATA_DIR}" "${ET_WEB_DATA_DIR}"

    read -r -p "确认升级 EasyTier 服务端？[y/N] " confirm || die "读取输入失败"
    if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
        log "已取消升级"
        return 0
    fi

    # 2.7+ 的 Web 管理端升级后会执行数据库迁移，升级前先备份数据库（失败则中止）
    if grep -qE "^[[:space:]]+${ET_WEB_SERVICE_NAME}:" "${ET_COMPOSE_FILE}" 2>/dev/null; then
        if [[ -f "${ET_WEB_DATA_DIR}/et.db" ]]; then
            db_backup="${ET_WEB_DATA_DIR}/et.db.bak.$(date '+%Y%m%d%H%M%S')"
            log "备份数据库到 ${db_backup}"
            cp -a "${ET_WEB_DATA_DIR}/et.db" "${db_backup}" || die "数据库备份失败，已中止升级"
            for ext in wal shm; do
                if [[ -f "${ET_WEB_DATA_DIR}/et.db-${ext}" ]]; then
                    cp -a "${ET_WEB_DATA_DIR}/et.db-${ext}" "${db_backup}-${ext}" || true
                fi
            done
        else
            warn "未找到 Web 控制台数据库，跳过备份"
        fi
    else
        log "升级前未启用 Web 控制台，跳过数据库备份"
    fi

    log "拉取最新镜像"
    "${ET_COMPOSE_CMD[@]}" -f "${ET_COMPOSE_FILE}" pull

    log "重建并启动容器"
    "${ET_COMPOSE_CMD[@]}" -f "${ET_COMPOSE_FILE}" up -d --remove-orphans

    log "EasyTier 服务端升级完成"
    log "查看容器：docker ps"
    log "查看日志：${ET_COMPOSE_CMD[*]} -f ${ET_COMPOSE_FILE} logs -f easytier"
    log "提示：Compose 中启用了 Watchtower，镜像有新版本时也会自动更新"
}

et_status_client() {
    local cli_bin="${ET_BIN_DIR}/easytier-cli"
    local node_output=""
    local node_rc=0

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

    if [[ ! -x "${cli_bin}" ]]; then
        log "未找到 easytier-cli，无法查看节点信息"
        return 0
    fi

    printf '\n节点信息：\n'
    node_output="$("${cli_bin}" node 2>&1)" || node_rc=$?
    if [[ -n ${node_output} ]]; then
        printf '%s\n' "${node_output}"
    fi

    if [[ ${node_rc} -eq 0 ]]; then
        return 0
    fi

    if [[ ${node_output} == *"no running instances found"* ]]; then
        warn "easytier-core 进程正常，但当前没有任何运行中的网络实例"
        log "常见原因："
        log "  1) 客户端连不上配置服务器（服务端防火墙/安全组未放行配置下发端口，或协议与端口不一致）"
        log "  2) 控制台中不存在该用户名（配置服务器 URL 路径即 token，服务端默认不自动创建用户）"
        log "  3) 控制台尚未给该设备下发网络配置"
        log "排查日志：journalctl -u ${ET_SERVICE_NAME} -n 60 --no-pager"
        log "  failed to connect to config server; retrying → 网络 / 防火墙 / 协议"
        log "  config-server heartbeat failed            → 控制台用户名不存在"
        return 0
    fi

    warn "无法获取节点信息"
    log "排查日志：journalctl -u ${ET_SERVICE_NAME} -n 60 --no-pager"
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

    if grep -qE "^[[:space:]]+${ET_WEB_SERVICE_NAME}:" "${ET_COMPOSE_FILE}" 2>/dev/null; then
        printf '\nWeb 控制台最近日志：\n'
        "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" logs --tail=20 "${ET_WEB_SERVICE_NAME}" || true
    fi
}

# 删除 Web 控制台内置的 admin / user 默认账户。
# 官方未提供删除功能（--disable-registration 只挡新注册），只能直接操作 SQLite。
et_clean_default_accounts() {
    local db_file="${ET_WEB_DATA_DIR}/et.db"
    local backup_file=""
    local confirm=""
    local remaining=0
    local default_count=0
    local -a compose_cmd=()

    if ! et_server_installed; then
        log "未检测到 EasyTier 服务端安装"
        return 0
    fi

    if ! grep -qE "^[[:space:]]+${ET_WEB_SERVICE_NAME}:" "${ET_COMPOSE_FILE}" 2>/dev/null; then
        log "当前 Compose 未启用 Web 控制台，无需清理"
        return 0
    fi

    if [[ ! -f ${db_file} ]]; then
        die "未找到控制台数据库：${db_file}（Web 控制台可能尚未启动过）"
    fi

    if ! command -v sqlite3 >/dev/null 2>&1; then
        log "未找到 sqlite3，尝试自动安装"
        install_system_packages sqlite3
        if ! command -v sqlite3 >/dev/null 2>&1; then
            die "未找到 sqlite3，请手动安装后重试：apt-get install -y sqlite3"
        fi
    fi

    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        compose_cmd=(docker compose)
    elif command -v docker-compose >/dev/null 2>&1; then
        compose_cmd=(docker-compose)
    else
        die "未检测到可用的 Docker Compose，无法安全停止容器"
    fi

    printf '\n当前控制台账户：\n'
    sqlite3 "${db_file}" "select printf('  %s', username) from users order by id;" || true

    default_count="$(sqlite3 "${db_file}" \
        "select count(*) from users where username in ('admin','user');" 2>/dev/null || printf '0')"
    if [[ ${default_count} == "0" ]]; then
        log "未发现 admin / user 默认账户，无需清理"
        return 0
    fi

    remaining="$(sqlite3 "${db_file}" \
        "select count(*) from users where username not in ('admin','user');" 2>/dev/null || printf '0')"

    printf '\n'
    warn "即将永久删除 ${default_count} 个默认账户（admin / user）"
    if [[ ${remaining} == "0" ]]; then
        printf '\n%s\n' "检测到你还没有注册自己的账号！"
        printf '%s\n' "删除默认账户后将没有任何账号可以登录控制台。"
        printf '%s\n' "请先在控制台注册自己的账号并确认能登录，再回来执行本操作。"
        read -r -p "仍要继续？（输入 yes 确认，其他取消）" confirm || die "读取输入失败"
        if [[ ${confirm} != "yes" ]]; then
            log "已取消"
            return 0
        fi
    else
        printf '除默认账户外，另有 %s 个自有账号。\n' "${remaining}"
        printf '%s\n' "请确认这些账号你都能正常登录，否则删除后可能无法进入控制台。"
        read -r -p "确认删除默认账户？[y/N] " confirm || die "读取输入失败"
        if [[ ${confirm} != "y" && ${confirm} != "Y" ]]; then
            log "已取消"
            return 0
        fi
    fi

    backup_file="${db_file}.bak.$(date '+%Y%m%d%H%M%S')"
    log "备份数据库到 ${backup_file}"
    cp -a "${db_file}" "${backup_file}" || die "数据库备份失败，已中止"
    for ext in wal shm; do
        if [[ -f "${db_file}-${ext}" ]]; then
            cp -a "${db_file}-${ext}" "${backup_file}-${ext}" || true
        fi
    done

    log "停止 Web 控制台容器"
    "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" stop "${ET_WEB_SERVICE_NAME}" || die "停止容器失败，已中止"

    log "删除默认账户及其分组关联"
    if ! sqlite3 "${db_file}" \
        "delete from users_groups where user_id in (select id from users where username in ('admin','user')); \
         delete from users where username in ('admin','user');"; then
        "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" start "${ET_WEB_SERVICE_NAME}" || true
        die "删除失败，数据库未改动；可从 ${backup_file} 恢复"
    fi

    log "启动 Web 控制台容器"
    "${compose_cmd[@]}" -f "${ET_COMPOSE_FILE}" start "${ET_WEB_SERVICE_NAME}" || \
        warn "容器启动失败，请手动检查：${compose_cmd[*]} -f ${ET_COMPOSE_FILE} ps"

    local left
    left="$(sqlite3 "${db_file}" \
        "select count(*) from users where username in ('admin','user');" 2>/dev/null || printf '未知')"

    printf '\n清理后账户：\n'
    sqlite3 "${db_file}" "select printf('  %s', username) from users order by id;" || true

    if [[ ${left} == "0" ]]; then
        log "默认账户已删除"
    else
        warn "仍残留 ${left} 个默认账户，请检查数据库"
    fi

    log "备份文件：${backup_file}（如误删可用它恢复）"
    log "建议同时在 compose 的 command 中加入 --disable-registration，防止他人注册"
}

et_upgrade_menu() {
    local choice=""

    while true; do
        printf '\n%s\n' "================ 升级 EasyTier ================"
        printf '%s\n' " 1) 升级客户端（替换二进制，保留现有配置）"
        printf '%s\n' " 2) 升级服务端（拉取最新镜像并重建容器）"
        printf '%s\n' " 0) 返回上级菜单"
        printf '%s\n' "==============================================="

        IFS= read -r -p "请选择 [0-2]：" choice || die "读取输入失败"

        case "${choice}" in
            1)
                et_upgrade_client
                return 0
                ;;
            2)
                et_upgrade_server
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
        printf '%s\n' " 6) 清理 Web 控制台默认账户（admin / user）"
        printf '%s\n' " 7) 升级"
        printf '%s\n' " 0) 返回主菜单"
        printf '%s\n' "=============================================="

        IFS= read -r -p "请选择操作 [0-7]：" choice || die "读取输入失败"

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
            6)
                et_clean_default_accounts
                ;;
            7)
                et_upgrade_menu
                ;;
            0)
                return 0
                ;;
            *)
                printf '请输入 0、1、2、3、4、5、6 或 7。\n' >&2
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
# 模块：Realm 转发
# ====================================================================


# Realm 转发管理脚本
# 官方仓库：https://github.com/zhboner/realm

RL_SCRIPT_VERSION="1.0.0"
# 定时任务需要脚本的真实落盘路径。
# 若脚本不是从真实文件启动（如被管道或 bash -c 传入），回退到已安装的副本。
RL_SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]:-}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]:-}")"
if [[ -z ${RL_SCRIPT_PATH} || ! -f ${RL_SCRIPT_PATH} ]]; then
    if [[ -f /usr/local/bin/getscript.sh ]]; then
        RL_SCRIPT_PATH="/usr/local/bin/getscript.sh"
    elif [[ -f /usr/local/bin/install.sh ]]; then
        RL_SCRIPT_PATH="/usr/local/bin/install.sh"
    fi
fi

RL_GITHUB_REPO="zhboner/realm"
RL_GITHUB_RELEASES="https://github.com/${RL_GITHUB_REPO}/releases"
RL_DOWNLOAD_BASE="${RL_GITHUB_RELEASES}/latest/download"
RL_GITHUB_API="https://api.github.com/repos/${RL_GITHUB_REPO}/releases/latest"

RL_SERVICE_NAME="realm"
RL_INIT_SYSTEM=""
RL_TMP_DOWNLOAD_DIR=""

# 路径可以在运行前用环境变量覆盖：
#   REALM_BIN=/usr/local/bin/realm
#   REALM_CONFIG_DIR=/etc/realm
#   REALM_LOG_FILE=/var/log/realm.log
#   REALM_PID_FILE=/var/run/realm.pid
#   REALM_INIT_SYSTEM=systemd|openrc|process
rl_resolve_paths() {
    local home_dir="${HOME:-/tmp}"

    if [[ -z "${RL_REALM_BIN:-}" ]]; then
        if [[ ${EUID} -eq 0 ]]; then
            RL_REALM_BIN="/usr/local/bin/realm"
        else
            RL_REALM_BIN="${home_dir}/.local/bin/realm"
        fi
    fi

    if [[ -z "${RL_REALM_CONFIG_DIR:-}" ]]; then
        if [[ ${EUID} -eq 0 ]]; then
            RL_REALM_CONFIG_DIR="/etc/realm"
        else
            RL_REALM_CONFIG_DIR="${home_dir}/.config/realm"
        fi
    fi

    RL_CONFIG_FILE="${RL_REALM_CONFIG_DIR}/config.toml"

    if [[ -z "${RL_REALM_LOG_FILE:-}" ]]; then
        if [[ ${EUID} -eq 0 ]]; then
            RL_REALM_LOG_FILE="/var/log/realm.log"
        else
            RL_REALM_LOG_FILE="${home_dir}/.local/state/realm/realm.log"
        fi
    fi

    if [[ -z "${RL_REALM_PID_FILE:-}" ]]; then
        if [[ ${EUID} -eq 0 ]]; then
            RL_REALM_PID_FILE="/var/run/realm.pid"
        else
            RL_REALM_PID_FILE="/tmp/realm-${UID}.pid"
        fi
    fi

    RL_SYSTEMD_SERVICE_FILE="/etc/systemd/system/${RL_SERVICE_NAME}.service"
    RL_OPENRC_SERVICE_FILE="/etc/init.d/${RL_SERVICE_NAME}"
}

# ---------- 输出工具 ----------

if [[ -t 1 ]]; then
    RL_C_RED=$'\033[31m'
    RL_C_GREEN=$'\033[32m'
    RL_C_YELLOW=$'\033[33m'
    RL_C_CYAN=$'\033[36m'
    RL_C_BOLD=$'\033[1m'
    RL_C_RESET=$'\033[0m'
else
    RL_C_RED=""
    RL_C_GREEN=""
    RL_C_YELLOW=""
    RL_C_CYAN=""
    RL_C_BOLD=""
    RL_C_RESET=""
fi

rl_info() {
    i18n_t "$1"
    printf '%b\n' "${RL_C_CYAN}${I18N_OUT}${RL_C_RESET}"
}

rl_ok() {
    i18n_t "$1"
    printf '%b\n' "${RL_C_GREEN}${I18N_OUT}${RL_C_RESET}"
}

rl_warn() {
    i18n_t "$1"
    printf '%b\n' "${RL_C_YELLOW}${I18N_OUT}${RL_C_RESET}" >&2
}

rl_err() {
    local __rl_msg=""
    i18n_t "$1"
    __rl_msg="${I18N_OUT}"
    i18n_t "错误："
    printf '%b\n' "${RL_C_RED}${I18N_OUT}${__rl_msg}${RL_C_RESET}" >&2
}

rl_die() {
    rl_err "$1"
    return 1
}

rl_log_message() {
    local level="${1:-info}"
    local message="${2:-}"
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${level}" "${message}"
}

rl_press_enter() {
    printf '\n'
    read -r -p "按回车键返回主菜单..." _ || true
}

rl_confirm() {
    local prompt="$1"
    local default="${2:-N}"
    local answer

    read -r -p "${prompt} [y/N]: " answer || answer=""
    answer="${answer:-${default}}"

    case "${answer}" in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

rl_command_exists() {
    command -v "$1" >/dev/null 2>&1
}

rl_toml_escape() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# ---------- 依赖检查与安装 ----------

rl_detect_package_manager() {
    if rl_command_exists apt-get; then
        printf 'apt'
    elif rl_command_exists apk; then
        printf 'apk'
    elif rl_command_exists dnf; then
        printf 'dnf'
    elif rl_command_exists yum; then
        printf 'yum'
    elif rl_command_exists zypper; then
        printf 'zypper'
    else
        printf 'unknown'
    fi
}

rl_install_packages() {
    local manager
    manager="$(rl_detect_package_manager)"

    case "${manager}" in
        apt)
            apt-get update -qq
            DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
            ;;
        apk)
            apk add --no-cache "$@"
            ;;
        dnf)
            dnf install -y "$@"
            ;;
        yum)
            yum install -y "$@"
            ;;
        zypper)
            zypper install -y "$@"
            ;;
        *)
            return 1
            ;;
    esac
}

rl_check_dependencies() {
    local missing_required=()
    local tool
    local status=0

    rl_info "运行依赖："
    for tool in bash sed grep awk tar gzip; do
        if rl_command_exists "${tool}"; then
            printf '  %-10s %s已安装%s\n' "${tool}" "${RL_C_GREEN}" "${RL_C_RESET}"
        else
            printf '  %-10s %s缺失%s\n' "${tool}" "${RL_C_RED}" "${RL_C_RESET}"
            missing_required+=("${tool}")
            status=1
        fi
    done

    rl_info "下载工具："
    if rl_command_exists curl || rl_command_exists wget; then
        rl_command_exists curl && printf '  %-10s %s已安装%s\n' "curl" "${RL_C_GREEN}" "${RL_C_RESET}"
        rl_command_exists wget && printf '  %-10s %s已安装%s\n' "wget" "${RL_C_GREEN}" "${RL_C_RESET}"
    else
        printf '  %-10s %s缺失%s\n' "curl/wget" "${RL_C_RED}" "${RL_C_RESET}"
        missing_required+=("curl")
        status=1
    fi

    rl_info "Realm："
    if rl_realm_installed; then
        printf '  %-10s %s%s%s\n' "realm" "${RL_C_GREEN}" "$(rl_realm_version)" "${RL_C_RESET}"
    else
        printf '  %-10s %s未安装%s\n' "realm" "${RL_C_YELLOW}" "${RL_C_RESET}"
        status=1
    fi

    if [[ ${#missing_required[@]} -gt 0 ]]; then
        printf '\n'
        rl_warn "缺少必要依赖：${missing_required[*]}"
        if [[ ${EUID} -eq 0 ]] && (rl_command_exists apt-get || rl_command_exists apk || rl_command_exists dnf || rl_command_exists yum || rl_command_exists zypper); then
            if rl_install_packages "${missing_required[@]}"; then
                rl_ok "依赖已安装"
                status=0
            else
                rl_err "依赖自动安装失败，请手动安装：${missing_required[*]}"
            fi
        else
            rl_err "请先安装缺少的依赖后重试"
        fi
    fi

    return "${status}"
}

rl_download_file() {
    local url="$1"
    local output="$2"

    if rl_command_exists curl; then
        curl -fsSL --connect-timeout 15 --retry 3 "${url}" -o "${output}"
    elif rl_command_exists wget; then
        wget -q --timeout=15 --tries=3 -O "${output}" "${url}"
    else
        rl_err "未找到 curl 或 wget，无法下载 Realm"
        return 1
    fi
}

rl_get_latest_version() {
    local tag=""

    if rl_command_exists curl; then
        tag="$(curl -fsSL --connect-timeout 10 "${RL_GITHUB_API}" 2>/dev/null | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -n1)"
    elif rl_command_exists wget; then
        tag="$(wget -qO- --timeout=10 "${RL_GITHUB_API}" 2>/dev/null | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -n1)"
    fi

    [[ ${tag:-} =~ ^v[0-9] ]] || tag=""
    printf '%s' "${tag}"
}

rl_realm_installed() {
    [[ -x "${RL_REALM_BIN}" ]] || return 1
    "${RL_REALM_BIN}" --version >/dev/null 2>&1
}

rl_realm_version() {
    if rl_realm_installed; then
        "${RL_REALM_BIN}" --version 2>/dev/null | head -n1 | sed 's/^Realm[[:space:]]*//'
    else
        printf '未安装'
    fi
}

rl_is_musl_system() {
    [[ -f /etc/alpine-release ]] && return 0
    rl_command_exists ldd && ldd --version 2>&1 | grep -Eqi '(^| )musl'
}

rl_realm_asset_candidates() {
    local arch
    local libc="gnu"
    local prefix

    arch="$(uname -m)"
    rl_is_musl_system && libc="musl"

    case "${arch}" in
        x86_64|amd64) prefix="x86_64" ;;
        aarch64|arm64) prefix="aarch64" ;;
        armv7l) prefix="armv7" ;;
        armv6l|arm) prefix="arm" ;;
        *)
            rl_err "暂不支持当前架构：${arch}"
            return 1
            ;;
    esac

    if [[ "${prefix}" == "armv7" || "${prefix}" == "arm" ]]; then
        libc="gnueabihf"
        printf '%s\n' "realm-${prefix}-unknown-linux-${libc}.tar.gz"
        printf '%s\n' "realm-${prefix}-unknown-linux-musl.tar.gz"
        return 0
    fi

    if [[ "${libc}" == "musl" ]]; then
        printf '%s\n' "realm-${prefix}-unknown-linux-musl.tar.gz"
        printf '%s\n' "realm-${prefix}-unknown-linux-gnu.tar.gz"
    else
        printf '%s\n' "realm-${prefix}-unknown-linux-gnu.tar.gz"
        printf '%s\n' "realm-${prefix}-unknown-linux-gnu-glibc2.28.tar.gz"
        printf '%s\n' "realm-${prefix}-unknown-linux-musl.tar.gz"
    fi
}

# ---------- Realm 安装 ----------

rl_install_realm() {
    local latest
    local candidate
    local download_url
    local archive
    local tmp_dir
    local extracted
    local verify_error
    local was_active=0

    latest="$(rl_get_latest_version)"
    if [[ -n "${latest}" ]]; then
        rl_info "检测到 Realm 最新版本：${latest}"
    else
        rl_warn "未能读取 GitHub 最新版本号，将直接使用 latest 下载地址"
    fi

    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/realm-download.XXXXXX")"
    RL_TMP_DOWNLOAD_DIR="${tmp_dir}"
    trap 'rm -rf "${TMP_DOWNLOAD_DIR}"; TMP_DOWNLOAD_DIR=""' RETURN

    local found_binary=""
    while read -r candidate; do
        [[ -n "${candidate}" ]] || continue
        download_url="${RL_DOWNLOAD_BASE}/${candidate}"
        archive="${tmp_dir}/${candidate}"

        rl_info "下载：${download_url}"
        if ! rl_download_file "${download_url}" "${archive}"; then
            rl_warn "下载失败，尝试下一个安装包：${candidate}"
            rm -f "${archive}"
            continue
        fi

        if ! tar -xzf "${archive}" -C "${tmp_dir}"; then
            rl_warn "解压失败：${candidate}"
            rm -f "${archive}"
            continue
        fi

        rm -f "${archive}"
        extracted="$(find "${tmp_dir}" -type f -name realm -perm -u+x 2>/dev/null | head -n1)"
        if [[ -z "${extracted}" ]]; then
            rl_warn "安装包中未找到 realm 可执行文件：${candidate}"
            continue
        fi

        if ! verify_error="$("${extracted}" --version 2>&1)"; then
            rl_warn "二进制不可用：${verify_error}"
            continue
        fi

        found_binary="${extracted}"
        break
    done < <(rl_realm_asset_candidates)

    if [[ -z "${found_binary}" ]]; then
        rl_err "Realm 下载或安装失败，请检查网络后重试"
        return 1
    fi

    if [[ -e "${RL_REALM_BIN}" ]]; then
        cp -a "${RL_REALM_BIN}" "${tmp_dir}/realm.old" 2>/dev/null || true
    fi

    rl_service_is_active && was_active=1
    if [[ ${was_active} -eq 1 ]]; then
        rl_info "正在停止旧服务以完成更新..."
        rl_service_stop >/dev/null 2>&1 || true
    fi

    mkdir -p "$(dirname "${RL_REALM_BIN}")"
    install -m 0755 "${found_binary}" "${RL_REALM_BIN}"

    rl_ensure_config_file
    rl_install_service_unit

    if [[ ${was_active} -eq 1 ]]; then
        if rl_service_start >/dev/null 2>&1; then
            rl_ok "更新完成，服务已重新启动"
        else
            rl_warn "Realm 已更新，但服务重启失败，请检查日志"
        fi
    else
        rl_ok "安装完成：${RL_REALM_BIN}"
        printf '当前版本：%s\n' "$(rl_realm_version)"
    fi
}

rl_ensure_config_file() {
    local log_dir
    local log_path

    mkdir -p "${RL_REALM_CONFIG_DIR}" || { rl_err "无法创建配置目录：${RL_REALM_CONFIG_DIR}"; return 1; }
    log_dir="$(dirname "${RL_REALM_LOG_FILE}")"
    mkdir -p "${log_dir}" || { rl_err "无法创建日志目录：${log_dir}"; return 1; }
    log_path="$(rl_toml_escape "${RL_REALM_LOG_FILE}")"

    if [[ ! -s "${RL_CONFIG_FILE}" ]]; then
        cat >"${RL_CONFIG_FILE}" <<EOF
[log]
level = "info"
output = "${log_path}"

[network]
use_udp = false
EOF
        rl_ok "已创建配置文件：${RL_CONFIG_FILE}"
    fi
}

# ---------- 初始化系统 ----------

rl_detect_init_system() {
    if [[ -n "${REALM_INIT_SYSTEM:-}" ]]; then
        RL_INIT_SYSTEM="${REALM_INIT_SYSTEM}"
        return
    fi

    if rl_command_exists systemctl; then
        local pid1
        pid1="$(ps -p 1 -o comm= 2>/dev/null | tr -d '[:space:]')"
        if [[ "${pid1}" == "systemd" ]] && systemctl is-system-running >/dev/null 2>&1; then
            RL_INIT_SYSTEM="systemd"
            return
        fi
    fi

    if rl_command_exists rc-service && rl_command_exists rc-update; then
        RL_INIT_SYSTEM="openrc"
        return
    fi

    RL_INIT_SYSTEM="process"
}

rl_write_systemd_service() {
    local user_line=""
    [[ ${EUID} -eq 0 ]] && user_line="User=root"

    cat >"${RL_SYSTEMD_SERVICE_FILE}" <<EOF
[Unit]
Description=Realm Forwarding Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
${user_line}
ExecStart=${RL_REALM_BIN} -c ${RL_CONFIG_FILE}
Restart=on-failure
RestartSec=5s
TimeoutStopSec=10s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF

    chmod 0644 "${RL_SYSTEMD_SERVICE_FILE}"
}

rl_write_openrc_service() {
    cat >"${RL_OPENRC_SERVICE_FILE}" <<EOF
#!/sbin/openrc-run
name="Realm Forwarding Service"
description="Realm relay service"
command="${RL_REALM_BIN}"
command_args="-c ${RL_CONFIG_FILE}"
pidfile="${RL_REALM_PID_FILE}"
command_background="true"
output_log="${RL_REALM_LOG_FILE}"
error_log="${RL_REALM_LOG_FILE}"
EOF
    chmod 0755 "${RL_OPENRC_SERVICE_FILE}"
}

rl_install_service_unit() {
    case "${RL_INIT_SYSTEM}" in
        systemd)
            rl_write_systemd_service
            systemctl daemon-reload || rl_warn "systemd 配置重载失败"
            systemctl enable "${RL_SERVICE_NAME}" >/dev/null 2>&1 || rl_warn "服务自启动设置失败"
            ;;
        openrc)
            rl_write_openrc_service
            rc-update add "${RL_SERVICE_NAME}" default >/dev/null 2>&1 || rl_warn "服务自启动设置失败"
            ;;
        process)
            ;;
        *)
            rl_warn "无法识别初始化系统，将使用进程方式管理服务"
            RL_INIT_SYSTEM="process"
            ;;
    esac
}

rl_service_daemon_reload() {
    case "${RL_INIT_SYSTEM}" in
        systemd) systemctl daemon-reload || rl_warn "systemd 配置重载失败" ;;
        openrc|process) : ;;
    esac
}

rl_service_enable() {
    case "${RL_INIT_SYSTEM}" in
        systemd) systemctl enable "${RL_SERVICE_NAME}" >/dev/null 2>&1 ;;
        openrc) rc-update add "${RL_SERVICE_NAME}" default >/dev/null 2>&1 ;;
        process) : ;;
    esac
}

rl_service_disable() {
    case "${RL_INIT_SYSTEM}" in
        systemd) systemctl disable "${RL_SERVICE_NAME}" >/dev/null 2>&1 ;;
        openrc) rc-update del "${RL_SERVICE_NAME}" default >/dev/null 2>&1 ;;
        process) : ;;
    esac
}

rl_process_pids() {
    local pid
    local candidate
    local cmdline

    if [[ -f "${RL_REALM_PID_FILE}" ]]; then
        pid="$(tr -d '[:space:]' <"${RL_REALM_PID_FILE}" 2>/dev/null)"
        if [[ ${pid:-} =~ ^[0-9]+$ ]] && kill -0 "${pid}" 2>/dev/null; then
            cmdline="$(tr '\0' ' ' </proc/${pid}/cmdline 2>/dev/null)"
            if [[ "${cmdline}" == *"${RL_REALM_BIN}"* && "${cmdline}" == *"${RL_CONFIG_FILE}"* ]]; then
                printf '%s\n' "${pid}"
                return
            fi
        fi
    fi

    if rl_command_exists pgrep; then
        while read -r candidate; do
            [[ -n "${candidate}" ]] || continue
            cmdline="$(tr '\0' ' ' </proc/${candidate}/cmdline 2>/dev/null)"
            if [[ "${cmdline}" == *"${RL_REALM_BIN}"* && "${cmdline}" == *"${RL_CONFIG_FILE}"* ]]; then
                printf '%s\n' "${candidate}"
            fi
        done < <(pgrep -f "${RL_CONFIG_FILE}" 2>/dev/null)
    fi
}

rl_process_start() {
    local pid
    local count=0

    pid="$(rl_process_pids | head -n1)"
    if [[ -n "${pid}" ]]; then
        rl_ok "Realm 已在运行，PID：${pid}"
        return 0
    fi

    mkdir -p "$(dirname "${RL_REALM_LOG_FILE}")" "$(dirname "${RL_REALM_PID_FILE}")"
    nohup "${RL_REALM_BIN}" -c "${RL_CONFIG_FILE}" >>"${RL_REALM_LOG_FILE}" 2>&1 &
    pid=$!
    printf '%s\n' "${pid}" >"${RL_REALM_PID_FILE}"

    while [[ ${count} -lt 20 ]]; do
        if ! kill -0 "${pid}" 2>/dev/null; then
            wait "${pid}" 2>/dev/null || true
            rm -f "${RL_REALM_PID_FILE}"
            rl_err "Realm 启动失败，日志尾部："
            tail -n 20 "${RL_REALM_LOG_FILE}" 2>/dev/null || true
            return 1
        fi
        sleep 0.1
        count=$((count + 1))
    done

    rl_ok "Realm 已启动，PID：${pid}"
}

rl_process_stop() {
    local pids=()
    local pid
    local count
    mapfile -t pids < <(rl_process_pids)

    if [[ ${#pids[@]} -eq 0 ]]; then
        return 0
    fi

    for pid in "${pids[@]}"; do
        kill -TERM "${pid}" 2>/dev/null || true
    done

    count=0
    while [[ ${count} -lt 50 ]]; do
        mapfile -t pids < <(rl_process_pids)
        [[ ${#pids[@]} -eq 0 ]] && break
        sleep 0.1
        count=$((count + 1))
    done

    mapfile -t pids < <(rl_process_pids)
    for pid in "${pids[@]}"; do
        kill -KILL "${pid}" 2>/dev/null || true
    done

    rm -f "${RL_REALM_PID_FILE}"
}

rl_service_is_active() {
    case "${RL_INIT_SYSTEM}" in
        systemd)
            systemctl is-active --quiet "${RL_SERVICE_NAME}"
            ;;
        openrc)
            rc-service "${RL_SERVICE_NAME}" status >/dev/null 2>&1
            ;;
        process)
            [[ -n "$(rl_process_pids | head -n1)" ]]
            ;;
        *)
            return 1
            ;;
    esac
}

rl_service_start() {
    if ! rl_validate_config; then
        rl_err "配置验证失败，服务未启动"
        return 1
    fi

    case "${RL_INIT_SYSTEM}" in
        systemd)
            rl_install_service_unit >/dev/null 2>&1 || true
            rl_service_daemon_reload
            rl_service_enable
            systemctl start "${RL_SERVICE_NAME}"
            ;;
        openrc)
            rl_install_service_unit >/dev/null 2>&1 || true
            rl_service_enable
            rc-service "${RL_SERVICE_NAME}" start
            ;;
        process)
            rl_process_start
            ;;
        *)
            rl_err "不支持的服务管理方式"
            return 1
            ;;
    esac
}

rl_service_stop() {
    case "${RL_INIT_SYSTEM}" in
        systemd)
            systemctl stop "${RL_SERVICE_NAME}"
            ;;
        openrc)
            rc-service "${RL_SERVICE_NAME}" stop
            ;;
        process)
            rl_process_stop
            ;;
        *)
            rl_err "不支持的服务管理方式"
            return 1
            ;;
    esac
}

rl_service_restart() {
    case "${RL_INIT_SYSTEM}" in
        systemd)
            rl_service_daemon_reload
            systemctl restart "${RL_SERVICE_NAME}"
            ;;
        openrc)
            rc-service "${RL_SERVICE_NAME}" restart
            ;;
        process)
            rl_process_stop
            rl_process_start
            ;;
        *)
            rl_err "不支持的服务管理方式"
            return 1
            ;;
    esac
}

rl_service_status() {
    if ! rl_realm_installed; then
        printf '未安装'
    elif rl_service_is_active; then
        printf '运行中'
    else
        printf '已停止'
    fi
}

rl_validate_config() {
    local config_file="${1:-${CONFIG_FILE}}"

    if [[ "${REALM_SKIP_CONFIG_TEST:-0}" == "1" ]]; then
        return 0
    fi

    if ! rl_realm_installed; then
        return 1
    fi

    if [[ ! -s "${config_file}" ]]; then
        return 0
    fi

    local tmp_log
    local pid
    local rc=0
    local i
    tmp_log="$(mktemp "${TMPDIR:-/tmp}/realm-validate.XXXXXX")"

    "${RL_REALM_BIN}" -c "${config_file}" >"${tmp_log}" 2>&1 &
    pid=$!

    for ((i=0; i<20; i++)); do
        if ! kill -0 "${pid}" 2>/dev/null; then
            wait "${pid}" 2>/dev/null
            rc=$?
            break
        fi
        sleep 0.1
    done

    if kill -0 "${pid}" 2>/dev/null; then
        kill -TERM "${pid}" 2>/dev/null || true
        wait "${pid}" 2>/dev/null || true
        rm -f "${tmp_log}"
        return 0
    fi

    if [[ ${rc} -eq 0 ]]; then
        rm -f "${tmp_log}"
        return 0
    fi

    rl_warn "Realm 配置或运行检查失败："
    tail -n 30 "${tmp_log}" 2>/dev/null || true
    rm -f "${tmp_log}"
    return 1
}

# ---------- 配置与规则 ----------

rl_port_from_address() {
    local address="$1"

    if [[ "${address}" =~ ^\[[^]]+\]:([0-9]+)$ ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        printf '%s' "${address##*:}"
    fi
}

rl_validate_port() {
    local value="$1"
    local port

    [[ "${value}" =~ ^[0-9]{1,5}$ ]] || {
        rl_err "端口必须是 1-65535 的整数，当前为：${value}"
        return 1
    }

    port=$((10#${value}))
    [[ "${port}" -ge 1 && "${port}" -le 65535 ]] || {
        rl_err "端口必须是 1-65535，当前为：${value}"
        return 1
    }

    printf '%s' "${port}"
}

rl_validate_listen_ip() {
    local value="$1"

    if [[ "${value}" =~ ^\[([^]]+)\]$ ]]; then
        value="${BASH_REMATCH[1]}"
    fi
    [[ -n "${value}" ]] || {
        rl_err "监听 IP 不能为空"
        return 1
    }
    [[ "${value}" != *[][\\\;\"]* ]] || {
        rl_err "监听 IP 格式无效：${value}"
        return 1
    }
    [[ "${value}" =~ ^[0-9A-Fa-f:.]+$ ]] || {
        rl_err "监听 IP 仅支持 IPv4 或 IPv6，例如 0.0.0.0、127.0.0.1、::"
        return 1
    }

    printf '%s' "${value}"
}

rl_validate_remote_host() {
    local value="$1"

    if [[ "${value}" =~ ^\[([^]]+)\]$ ]]; then
        value="${BASH_REMATCH[1]}"
    fi
    [[ -n "${value}" ]] || {
        rl_err "目标 IP/域名不能为空"
        return 1
    }
    [[ "${value}" =~ ^[A-Za-z0-9._:-]+$ ]] || {
        rl_err "目标 IP/域名格式无效：${value}"
        return 1
    }

    printf '%s' "${value}"
}

rl_format_host_port() {
    local host="$1"
    local port="$2"

    if [[ "${host}" =~ ^\[([^]]+)\]$ ]]; then
        host="${BASH_REMATCH[1]}"
    fi

    if [[ "${host}" == *:* ]]; then
        printf '[%s]:%s' "${host}" "${port}"
    else
        printf '%s:%s' "${host}" "${port}"
    fi
}

rl_validate_ws_path() {
    local value="$1"

    [[ "${value}" == /* ]] || {
        rl_err "WebSocket 路径必须以 / 开头"
        return 1
    }
    [[ "${value}" != *[\\\;\"]* ]] || {
        rl_err "WebSocket 路径不能包含反斜杠、分号或双引号"
        return 1
    }
}

rl_validate_cert_path() {
    local value="$1"
    local label="${2:-文件}"

    [[ "${value}" == /* ]] || {
        rl_err "${label} 请填写绝对路径"
        return 1
    }
    [[ -f "${value}" ]] || {
        rl_err "${label}不存在：${value}"
        return 1
    }
    [[ "${value}" != *\;* ]] || {
        rl_err "${label}路径不能包含分号"
        return 1
    }
}

rl_host_from_address() {
    local address="$1"

    if [[ "${address}" =~ ^\[([^]]+)\]: ]]; then
        printf '%s' "${BASH_REMATCH[1]}"
    else
        printf '%s' "${address%:*}"
    fi
}

rl_check_port_available() {
    local port="$1"
    local bound

    if rl_command_exists ss; then
        if bound="$(ss -H -tuln 2>/dev/null | awk '{print $5}' | sed -E 's/.*:([0-9]+)$/\1/' | grep -x "${port}" | head -n1)"; then
            rl_err "本机端口 ${port} 已被占用"
            return 1
        fi
    elif rl_command_exists lsof; then
        if lsof -iTCP:"${port}" -sTCP:LISTEN -P -n >/dev/null 2>&1; then
            rl_err "本机端口 ${port} 已被占用"
            return 1
        fi
    fi

    return 0
}

rl_count_rules() {
    if [[ ! -f "${RL_CONFIG_FILE}" ]]; then
        printf '0'
        return
    fi
    grep -c '^\[\[endpoints\]\]' "${RL_CONFIG_FILE}" 2>/dev/null || true
}

rl_get_rule_field() {
    local index="$1"
    local field="$2"

    awk -v n="${index}" -v key="${field}" '
        BEGIN { count = 0; in_block = 0 }
        /^\[\[endpoints\]\]/ {
            count++
            in_block = (count == n)
            next
        }
        in_block && $1 == key {
            line = $0
            sub(/^[^=]*=[[:space:]]*/, "", line)
            if (line ~ /^"/) {
                sub(/^"/, "", line)
                sub(/".*$/, "", line)
            }
            print line
        }
    ' "${RL_CONFIG_FILE}"
}

rl_describe_rule() {
    local listen_transport="$1"
    local remote_transport="$2"
    local network="$3"

    if [[ "${network}" == *"no_tcp = true"* ]]; then
        printf 'UDP 明文'
        return
    fi

    if [[ "${network}" == *"use_udp = true"* ]]; then
        printf 'TCP+UDP 明文'
        return
    fi

    if [[ "${listen_transport}" == *"ws"* && "${listen_transport}" == *"tls"* ]]; then
        printf 'WSS 服务端（加密）'
        return
    fi
    if [[ "${remote_transport}" == *"ws"* && "${remote_transport}" == *"tls"* ]]; then
        printf 'WSS 客户端（加密）'
        return
    fi
    if [[ "${listen_transport}" == *"ws"* ]]; then
        printf 'WS 服务端（明文）'
        return
    fi
    if [[ "${remote_transport}" == *"ws"* ]]; then
        printf 'WS 客户端（明文）'
        return
    fi
    if [[ "${listen_transport}" == *"tls"* ]]; then
        printf 'TLS 服务端（加密）'
        return
    fi
    if [[ "${remote_transport}" == *"tls"* ]]; then
        printf 'TLS 客户端（加密）'
        return
    fi

    printf 'TCP 明文'
}

rl_list_rules() {
    local total
    local i
    local listen
    local remote
    local listen_transport
    local remote_transport
    local network
    local description

    total="$(rl_count_rules)"
    if [[ "${total}" == "0" ]]; then
        rl_info "当前没有转发规则"
        return
    fi

    printf '\n'
    printf '%s%-5s %-28s %-28s %s%s\n' "${RL_C_BOLD}" "序号" "监听地址" "目标地址" "类型" "${RL_C_RESET}"
    printf '%s\n' "---------------------------------------------------------------------------------------------"

    for ((i=1; i<=total; i++)); do
        listen="$(rl_get_rule_field "${i}" "listen" || true)"
        remote="$(rl_get_rule_field "${i}" "remote" || true)"
        listen_transport="$(rl_get_rule_field "${i}" "listen_transport" || true)"
        remote_transport="$(rl_get_rule_field "${i}" "remote_transport" || true)"
        network="$(rl_get_rule_field "${i}" "network" || true)"
        description="$(rl_describe_rule "${listen_transport}" "${remote_transport}" "${network}")"

        printf '%-5s %-28s %-28s %s\n' "${i}" "${listen}" "${remote}" "${description}"
    done
}

rl_add_forward_rule() {
    local listen=""
    local remote=""
    local listen_ip=""
    local listen_port=""
    local remote_host=""
    local remote_port=""
    local mode=""
    local side=""
    local transport=""
    local listen_transport=""
    local remote_transport=""
    local network_line="network = { use_udp = false }"
    local ws_host=""
    local ws_path="/"
    local cert_mode=""
    local cert_file=""
    local key_file=""
    local insecure=""
    local backup

    rl_info "添加转发规则"
    printf '%s\n' "-------------------------------------------------------------"

    listen_ip="$(rl_ask_valid "本机监听 IP（IPv4 或 IPv6）" rl_validate_listen_ip "0.0.0.0")" || return 0
    listen_port="$(rl_ask_valid "本机监听端口" rl_validate_port "8080")" || return 0
    remote_host="$(rl_ask_valid "目标 IP/域名" rl_validate_remote_host "127.0.0.1")" || return 0
    remote_port="$(rl_ask_valid "目标端口" rl_validate_port "80")" || return 0

    listen="$(rl_format_host_port "${listen_ip}" "${listen_port}")"
    remote="$(rl_format_host_port "${remote_host}" "${remote_port}")"

    if grep -Fq "listen = \"${listen}\"" "${RL_CONFIG_FILE}" 2>/dev/null; then
        rl_err "监听地址 ${listen} 已存在，不能重复添加"
        return 0
    fi
    rl_check_port_available "${listen_port}" || return 0

    printf '\n%s\n' "选择传输类型："
    printf '  %s1%s. TCP 明文\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '  %s2%s. UDP 明文\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '  %s3%s. TCP+UDP 明文\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '  %s4%s. WS WebSocket 明文\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '  %s5%s. WSS WebSocket 加密\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '  %s6%s. TLS 加密\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    read -r -p "请选择 [1-6]，默认 1： " mode || mode=""
    mode="${mode:-1}"

    case "${mode}" in
        1)
            network_line="network = { use_udp = false }"
            ;;
        2)
            network_line="network = { no_tcp = true, use_udp = true }"
            ;;
        3)
            network_line="network = { use_udp = true }"
            ;;
        4|5|6)
            network_line="network = { use_udp = false }"
            printf '\n%s\n' "选择本机在链路中的角色："
            printf '  %s1%s. 服务端：本机监听并接收 WebSocket/TLS 连接\n' "${RL_C_GREEN}" "${RL_C_RESET}"
            printf '  %s2%s. 客户端：本机主动连接远端 Realm\n' "${RL_C_GREEN}" "${RL_C_RESET}"
            read -r -p "请选择 [1-2]，默认 1： " side || side=""
            side="${side:-1}"
            [[ "${side}" == "1" || "${side}" == "2" ]] || {
                rl_err "角色选择无效"
                return 0
            }

            ws_host="$(rl_host_from_address "${remote}")"
            if [[ "${mode}" == "4" || "${mode}" == "5" ]]; then
                ws_host="$(rl_ask_valid "WebSocket Host，通常填域名" rl_validate_ws_host "${ws_host}")" || return 0
                ws_path="$(rl_ask_valid "WebSocket 路径" rl_validate_ws_path "/")" || return 0
            else
                ws_host="$(rl_ask_valid "TLS 域名/SNI/自签名名称" rl_validate_ws_host "${ws_host}")" || return 0
            fi

            if [[ "${mode}" == "5" && "${side}" == "1" ]] || [[ "${mode}" == "6" && "${side}" == "1" ]]; then
                printf '\n%s\n' "服务端证书："
                printf '  %s1%s. 自动生成自签名证书\n' "${RL_C_GREEN}" "${RL_C_RESET}"
                printf '  %s2%s. 使用现有证书和私钥\n' "${RL_C_GREEN}" "${RL_C_RESET}"
                read -r -p "请选择 [1-2]，默认 1： " cert_mode || cert_mode=""
                cert_mode="${cert_mode:-1}"
                if [[ "${cert_mode}" == "2" ]]; then
                    cert_file="$(rl_ask_valid "证书文件绝对路径（PEM）" rl_validate_cert_path "")" || return 0
                    key_file="$(rl_ask_valid "私钥文件绝对路径（PEM）" rl_validate_cert_path "")" || return 0
                elif [[ "${cert_mode}" != "1" ]]; then
                    rl_err "证书模式选择无效"
                    return 0
                fi
            elif [[ "${mode}" == "5" || "${mode}" == "6" ]]; then
                if rl_confirm "跳过证书校验（自签名证书或测试环境请选择是）" "N"; then
                    insecure=";insecure"
                else
                    insecure=""
                fi
            fi

            if [[ "${mode}" == "4" || "${mode}" == "5" ]]; then
                transport="ws;host=${ws_host};path=${ws_path}"
                if [[ "${mode}" == "5" ]]; then
                    transport+=";tls"
                    if [[ "${side}" == "1" ]]; then
                        if [[ "${cert_mode}" == "2" ]]; then
                            transport+=";cert=${cert_file};key=${key_file}"
                        else
                            transport+=";servername=${ws_host}"
                        fi
                    else
                        transport+=";sni=${ws_host}${insecure}"
                    fi
                fi
            else
                transport="tls"
                if [[ "${side}" == "1" ]]; then
                    if [[ "${cert_mode}" == "2" ]]; then
                        transport+=";cert=${cert_file};key=${key_file}"
                    else
                        transport+=";servername=${ws_host}"
                    fi
                else
                    transport+=";sni=${ws_host}${insecure}"
                fi
            fi

            if [[ "${side}" == "1" ]]; then
                listen_transport="${transport}"
            else
                remote_transport="${transport}"
            fi
            ;;
        *)
            rl_err "传输类型选择无效"
            return 0
            ;;
    esac

    backup="${RL_CONFIG_FILE}.bak.$$"
    cp -a "${RL_CONFIG_FILE}" "${backup}" 2>/dev/null || rl_ensure_config_file

    {
        printf '\n[[endpoints]]\n'
        printf 'listen = "%s"\n' "$(rl_toml_escape "${listen}")"
        printf 'remote = "%s"\n' "$(rl_toml_escape "${remote}")"
        [[ -n "${listen_transport}" ]] && printf 'listen_transport = "%s"\n' "$(rl_toml_escape "${listen_transport}")"
        [[ -n "${remote_transport}" ]] && printf 'remote_transport = "%s"\n' "$(rl_toml_escape "${remote_transport}")"
        printf '%s\n' "${network_line}"
    } >>"${RL_CONFIG_FILE}"

    if rl_validate_config; then
        rm -f "${backup}"
        rl_ok "规则已添加：${listen} -> ${remote}"
        rl_list_rules
        if rl_service_is_active; then
            rl_info "服务正在运行，正在应用新规则..."
            if rl_service_restart >/dev/null 2>&1; then
                rl_ok "服务重启成功"
            else
                rl_warn "规则已写入，但服务重启失败，请查看日志"
            fi
        fi
    else
        cp -a "${backup}" "${RL_CONFIG_FILE}"
        rm -f "${backup}"
        rl_err "规则验证失败，已撤销本次修改"
    fi
}

rl_validate_ws_host() {
    local value="$1"

    [[ -n "${value}" ]] || {
        rl_err "Host/域名不能为空"
        return 1
    }
    [[ "${value}" =~ ^[A-Za-z0-9._:-]+$ ]] || {
        rl_err "Host/域名格式无效：${value}"
        return 1
    }
}

rl_ask_valid() {
    local prompt="$1"
    local validator="$2"
    local default="$3"
    local value
    local validated
    local attempts=0

    while true; do
        printf '%s' "${RL_C_CYAN}${prompt}${RL_C_RESET}" >&2
        if [[ -n "${default}" ]]; then
            printf ' [默认 %s]' "${default}" >&2
        fi
        printf '：' >&2
        if ! read -r -e value; then
            printf '\n' >&2
            return 1
        fi
        value="${value%$'\r'}"
        [[ -n "${value}" ]] || value="${default}"

        if validated="$("${validator}" "${value}")"; then
            if [[ -n "${validated}" ]]; then
                value="${validated}"
            fi
            printf '%s\n' "${value}"
            return 0
        fi

        attempts=$((attempts + 1))
        if [[ ${attempts} -ge 3 ]]; then
            rl_err "连续输入错误 3 次，已返回主菜单"
            return 1
        fi
    done
}

rl_delete_forward_rule() {
    local total
    local choice
    local backup

    total="$(rl_count_rules)"
    if [[ "${total}" == "0" ]]; then
        rl_info "当前没有可删除的规则"
        return
    fi

    rl_list_rules
    printf '\n'
    read -r -p "请输入要删除的规则序号，输入 0 取消： " choice || choice="0"
    choice="${choice:-0}"

    [[ "${choice}" == "0" ]] && return
    if [[ ! "${choice}" =~ ^[0-9]+$ ]] || [[ "${choice}" -lt 1 || "${choice}" -gt "${total}" ]]; then
        rl_err "序号无效：${choice}"
        return
    fi

    backup="${RL_CONFIG_FILE}.bak.$$"
    cp -a "${RL_CONFIG_FILE}" "${backup}"
    awk -v target="${choice}" '
        BEGIN { count = 0; skip = 0 }
        /^\[\[endpoints\]\]/ {
            count++
            skip = (count == target)
            if (!skip) print
            next
        }
        !skip { print }
    ' "${RL_CONFIG_FILE}" >"${backup}.new"

    if rl_validate_config "${backup}.new" >/dev/null 2>&1; then
        mv -f "${backup}.new" "${RL_CONFIG_FILE}"
        rm -f "${backup}"
    else
        rm -f "${backup}.new"
        rl_err "删除后的配置验证失败，操作已取消"
        rm -f "${backup}"
        return
    fi

    rl_ok "规则已删除"
    rl_list_rules
    if rl_service_is_active; then
        rl_info "服务正在运行，正在应用变更..."
        rl_service_restart >/dev/null 2>&1 || rl_warn "服务重启失败，请查看日志"
    fi
}

# ---------- 定时任务 ----------

rl_cron_guard_command() {
    if rl_command_exists flock; then
        printf 'flock -n /tmp/realm-forward-guard.lock %s %s realm guard >> /tmp/realm-forward-cron.log 2>&1' \
            "\"$(command -v bash)\"" "\"${RL_SCRIPT_PATH}\""
    else
        printf '%s %s realm guard >> /tmp/realm-forward-cron.log 2>&1' \
            "\"$(command -v bash)\"" "\"${RL_SCRIPT_PATH}\""
    fi
}

rl_cron_update_command() {
    if rl_command_exists flock; then
        printf 'flock -n /tmp/realm-forward-update.lock %s %s realm update >> /tmp/realm-forward-update.log 2>&1' \
            "\"$(command -v bash)\"" "\"${RL_SCRIPT_PATH}\""
    else
        printf '%s %s realm update >> /tmp/realm-forward-update.log 2>&1' \
            "\"$(command -v bash)\"" "\"${RL_SCRIPT_PATH}\""
    fi
}

rl_cron_block() {
    crontab -l 2>/dev/null | sed -n '/^# BEGIN realm-forward-manager$/,/^# END realm-forward-manager$/p'
}

rl_cron_save_block() {
    local block="$1"
    local base
    local content

    base="$(crontab -l 2>/dev/null | sed '/^# BEGIN realm-forward-manager$/,/^# END realm-forward-manager$/d' | sed '/^[[:space:]]*$/d')"
    if [[ -n "${block}" ]]; then
        content="$(printf '%s\n\n# BEGIN realm-forward-manager\n%s\n# END realm-forward-manager\n' "${base}" "${block}")"
    else
        content="${base}"
    fi

    if [[ -z "${content}" ]]; then
        crontab -r 2>/dev/null || true
    else
        printf '%s\n' "${content}" | crontab -
    fi
}

rl_cron_replace_line() {
    local kind="$1"
    local new_line="$2"
    local old_block
    local filtered
    local final_block

    old_block="$(rl_cron_block)"
    filtered="$(printf '%s\n' "${old_block}" | sed '/^# BEGIN realm-forward-manager$/d; /^# END realm-forward-manager$/d' | sed '/^[[:space:]]*$/d' | grep -v " ${kind} " || true)"
    if [[ -n "${new_line}" ]]; then
        final_block="$(printf '%s\n%s\n' "${filtered}" "${new_line}" | sed '/^[[:space:]]*$/d')"
    else
        final_block="${filtered}"
    fi

    rl_cron_save_block "${final_block}"
}

rl_add_guard_cron() {
    local interval
    local command

    rl_command_exists crontab || {
        rl_err "当前系统未安装 crontab，无法管理定时任务"
        return
    }

    read -r -p "健康检查间隔分钟数（1-60），默认 5： " interval || interval=""
    interval="${interval:-5}"
    [[ "${interval}" =~ ^[0-9]+$ && "${interval}" -ge 1 && "${interval}" -le 60 ]] || {
        rl_err "间隔必须是 1-60 的整数"
        return
    }

    command="$(rl_cron_guard_command)"
    rl_cron_replace_line "guard" "*/${interval} * * * * ${command}"
    rl_ok "已添加服务健康检查任务，每 ${interval} 分钟检查一次"
}

rl_add_update_cron() {
    rl_command_exists crontab || {
        rl_err "当前系统未安装 crontab，无法管理定时任务"
        return
    }

    command="$(rl_cron_update_command)"
    rl_cron_replace_line "update" "0 4 * * * ${command}"
    rl_ok "已添加每日 04:00 Realm 更新任务"
}

rl_remove_guard_cron() {
    rl_cron_replace_line "guard" ""
    rl_ok "服务健康检查任务已删除"
}

rl_remove_update_cron() {
    rl_cron_replace_line "update" ""
    rl_ok "每日更新任务已删除"
}

rl_view_cron() {
    local block
    block="$(rl_cron_block)"

    if [[ -z "${block}" ]]; then
        rl_info "当前没有由本脚本添加的定时任务"
    else
        printf '\n%s\n' "${block}"
    fi
}

rl_cron_management() {
    while true; do
        clear
        rl_info "定时任务管理"
        printf '%s\n' "-------------------------------------------------------------"
        printf '  %s1%s. 添加服务自动重启任务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
        printf '  %s2%s. 添加每日 Realm 更新任务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
        printf '  %s3%s. 查看定时任务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
        printf '  %s4%s. 删除自动重启任务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
        printf '  %s5%s. 删除每日更新任务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
        printf '  %s0%s. 返回主菜单\n' "${RL_C_GREEN}" "${RL_C_RESET}"

        local choice
        read -r -p "请选择 [0-5]： " choice || choice="0"

        case "${choice}" in
            1) rl_add_guard_cron ;;
            2) rl_add_update_cron ;;
            3) rl_view_cron ;;
            4) rl_remove_guard_cron ;;
            5) rl_remove_update_cron ;;
            0) return ;;
            *) rl_err "选择无效" ;;
        esac

        rl_press_enter
    done
}

# ---------- 日志 ----------

rl_view_logs() {
    if [[ "${RL_INIT_SYSTEM}" == "systemd" ]] && rl_command_exists journalctl; then
        journalctl -u "${RL_SERVICE_NAME}" -n 100 --no-pager
    else
        rl_info "日志文件：${RL_REALM_LOG_FILE}"
        if [[ -f "${RL_REALM_LOG_FILE}" ]]; then
            tail -n 100 "${RL_REALM_LOG_FILE}"
        else
            rl_info "暂无日志"
        fi
    fi
}

# ---------- 卸载 ----------

rl_uninstall_realm() {
    if ! rl_confirm "确定完全卸载 Realm（包括配置、日志、服务和定时任务）？" "N"; then
        return
    fi

    rl_service_stop >/dev/null 2>&1 || true
    rl_service_disable >/dev/null 2>&1 || true

    if [[ ${EUID} -ne 0 && "${RL_INIT_SYSTEM}" != "process" ]]; then
        rl_warn "当前不是 root，系统服务文件可能无法删除，已跳过系统服务清理"
    else
        case "${RL_INIT_SYSTEM}" in
            systemd)
                rm -f "${RL_SYSTEMD_SERVICE_FILE}"
                systemctl daemon-reload || rl_warn "systemd 配置重载失败"
                ;;
            openrc)
                rm -f "${RL_OPENRC_SERVICE_FILE}"
                ;;
        esac
    fi

    if rl_command_exists crontab; then
        rl_cron_save_block "" || true
    fi

    rm -f "${RL_REALM_BIN}"
    rm -f "${RL_REALM_PID_FILE}"
    rm -f "${RL_REALM_LOG_FILE}"
    rm -f "${RL_CONFIG_FILE}" "${RL_CONFIG_FILE}.bak."* 2>/dev/null || true
    rmdir "${RL_REALM_CONFIG_DIR}" 2>/dev/null || true

    rl_ok "Realm 已完全卸载，本管理脚本已保留"
}

# ---------- 菜单 ----------

rl_show_menu() {
    clear
    printf '%s\n' "============================================="
    printf '%s Realm 转发管理脚本 v%s %s\n' "${RL_C_BOLD}" "${RL_SCRIPT_VERSION}" "${RL_C_RESET}"
    printf '%s\n' "============================================="
    printf ' 程序：%s\n' "$(rl_realm_version)"
    printf ' 服务：%s\n' "$(rl_service_status)"
    printf ' 规则：%s 条\n' "$(rl_count_rules)"
    printf '%s\n' "---------------------------------------------"
    printf ' %s1%s. 安装/更新 Realm\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '%s\n' "---------------------------------------------"
    printf ' %s2%s. 添加转发规则\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf ' %s3%s. 查看转发规则\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf ' %s4%s. 删除转发规则\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '%s\n' "---------------------------------------------"
    printf ' %s5%s. 启动服务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf ' %s6%s. 停止服务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf ' %s7%s. 重启服务\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '%s\n' "---------------------------------------------"
    printf ' %s8%s. 定时任务管理\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf ' %s9%s. 查看日志\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '%s\n' "---------------------------------------------"
    printf ' %s10%s. 完全卸载\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '%s\n' "---------------------------------------------"
    printf ' %s0%s. 退出脚本\n' "${RL_C_GREEN}" "${RL_C_RESET}"
    printf '%s\n' "============================================="
}

rl_dispatch_command() {
    case "${1:-menu}" in
        help|-h|--help)
            rl_usage
            return
            ;;
    esac

    rl_resolve_paths
    rl_detect_init_system

    case "${1:-menu}" in
        check)
            rl_check_dependencies
            ;;
        install|update)
            rl_check_dependencies
            rl_install_realm
            ;;
        show)
            if ! rl_realm_installed; then
                rl_err "Realm 未安装"
                exit 1
            fi
            rl_list_rules
            ;;
        run)
            if ! rl_realm_installed; then
                rl_err "Realm 未安装，请从主菜单选择第 1 项安装"
                exit 1
            fi
            rl_ensure_config_file
            rl_install_service_unit
            rl_service_start
            ;;
        guard)
            if ! rl_realm_installed; then
                rl_log_message "warn" "guard: Realm 未安装"
                exit 0
            fi
            if rl_service_is_active; then
                exit 0
            fi
            rl_log_message "warn" "guard: Realm 服务未运行，尝试重启"
            if rl_service_start; then
                rl_log_message "info" "guard: Realm 服务已恢复"
            else
                rl_log_message "error" "guard: Realm 服务恢复失败"
                exit 1
            fi
            ;;
        *)
            rl_usage >&2
            exit 1
            ;;
    esac
}

rl_usage() {
    printf '用法：sudo bash install.sh realm [check|install|update|show|run|guard|help]\n'
    printf '\n'
    printf '不带参数或使用 menu 时进入交互菜单。\n'
    printf '该子命令主要供 cron 守护/更新任务调用。\n'
    printf '\n'
    printf '常用环境变量：\n'
    printf '  REALM_BIN               Realm 可执行文件路径\n'
    printf '  REALM_CONFIG_DIR        配置目录\n'
    printf '  REALM_LOG_FILE          日志文件路径\n'
    printf '  REALM_PID_FILE          进程管理 PID 文件\n'
    printf '  REALM_INIT_SYSTEM       systemd / openrc / process\n'
    printf '  REALM_SKIP_CONFIG_TEST  设为 1 时跳过启动前配置测试\n'
}

rl_bootstrap() {
    rl_resolve_paths
    rl_detect_init_system

    rl_info "正在检查依赖..."
    if ! rl_check_dependencies; then
        if ! rl_command_exists curl && ! rl_command_exists wget; then
            rl_err "缺少下载工具，无法自动安装 Realm"
            return 1
        fi
    fi

    if ! rl_realm_installed; then
        rl_warn "Realm 未安装，请从主菜单选择第 1 项手动安装"
    else
        rl_ensure_config_file || return 1
        rl_install_service_unit || return 1
    fi
}

# realm 模块入口
rl_menu() {
    local choice=""

    rl_bootstrap || return 0

    while true; do
        rl_show_menu
        IFS= read -r -p "请选择 [0-10]： " choice || choice="0"

        case "${choice}" in
            1) rl_install_realm ;;
            2) rl_add_forward_rule ;;
            3) rl_list_rules ;;
            4) rl_delete_forward_rule ;;
            5)
                if ! rl_realm_installed; then
                    rl_err "Realm 未安装，请先选择第 1 项安装"
                elif rl_service_is_active; then
                    rl_warn "Realm 服务已在运行"
                elif ! rl_service_start; then
                    rl_err "服务启动失败"
                fi
                ;;
            6)
                if rl_service_is_active; then
                    rl_service_stop && rl_ok "Realm 服务已停止"
                else
                    rl_warn "Realm 服务未运行"
                fi
                ;;
            7)
                if ! rl_realm_installed; then
                    rl_err "Realm 未安装，请先选择第 1 项安装"
                elif rl_service_restart; then
                    rl_ok "Realm 服务已重启"
                else
                    rl_err "服务重启失败"
                fi
                ;;
            8) rl_cron_management ;;
            9) rl_view_logs ;;
            10) rl_uninstall_realm ;;
            0)
                printf '\n'
                rl_ok "已返回主菜单"
                return 0
                ;;
            *) rl_err "选择无效：${choice}" ;;
        esac

        [[ "${choice}" == "8" ]] || rl_press_enter
    done
}

# ====================================================================
# 模块注册
# ====================================================================

register_module "easytier" "EasyTier 组网（客户端 / 服务端）" et_menu
register_module "certbot" "Certbot 证书管理" cb_menu
register_module "realm" "Realm 端口转发（规则 / 守护 / 更新）" rl_menu

# ====================================================================
# 主程序
# ====================================================================

usage() {
    printf '用法: sudo bash %s [选项] [域名]\n' "${SCRIPT_NAME}"
    printf '\n'
    printf '选项:\n'
    printf '  -h, --help     显示本帮助\n'
    printf '  --version      显示脚本版本\n'
    printf '  --lang zh|en   界面语言 / interface language\n'
    printf '\n'
    printf '参数:\n'
    printf '  域名           可选，Certbot 模块生成证书时的默认域名\n'
    printf '\n'
    printf '子命令（供 Realm 定时任务使用，一般无需手动执行）:\n'
    printf '  realm check|install|update|show|run|guard\n'
    printf '\n'
    printf '模块:\n'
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
            --lang)
                shift
                case "${1:-}" in
                    zh|en) SCRIPT_LANG="$1" ;;
                    *) die "未知语言 / Unknown language: ${1:-}（仅支持 zh / en / only zh or en）" ;;
                esac
                ;;
            --lang=*)
                case "${1#--lang=}" in
                    zh|en) SCRIPT_LANG="${1#--lang=}" ;;
                    *) die "未知语言 / Unknown language: ${1#--lang=}（仅支持 zh / en / only zh or en）" ;;
                esac
                ;;
            realm)
                # Realm 的非交互子命令，供 cron 守护/更新任务调用
                shift
                require_root
                rl_dispatch_command "${1:-menu}"
                exit $?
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

i18n_init
parse_args "$@"
require_root
i18n_select_lang
main_menu
