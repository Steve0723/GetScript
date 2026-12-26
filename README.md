# GetScript · 运维安装管理脚本

一个脚本集成多个运维工具的安装与管理，通过菜单选择模块。目前包含：

- **EasyTier**：客户端 / 服务端一键安装，服务端可选部署 Web 控制台
- **Certbot**：证书申请、查看与删除（Debian/Ubuntu）
- **Realm**：端口转发（规则管理 / 守护 / 自动更新）

## 一键安装

脚本约 190KB，超过了 Linux 单个命令行参数的上限（约 128KB），**不能用 `bash -c "$(curl ...)"` 的方式运行**，会报 `Argument list too long`。请先下载到本地再执行：

```bash
curl -fsSL https://raw.githubusercontent.com/Steve0723/GetScript/main/GetScript -o GetScript
sudo bash GetScript
```

没有 `curl` 时：

```bash
wget -qO GetScript https://raw.githubusercontent.com/Steve0723/GetScript/main/GetScript
sudo bash GetScript
```

建议装到固定路径（Realm 定时任务需要脚本的真实落盘路径，也方便自更新）：

```bash
sudo curl -fsSL https://raw.githubusercontent.com/Steve0723/GetScript/main/GetScript -o /usr/local/bin/GetScript
sudo chmod +x /usr/local/bin/GetScript
sudo bash /usr/local/bin/GetScript
```

可选参数：

```bash
sudo bash GetScript example.com   # 预填 Certbot 域名
sudo bash GetScript --lang en     # 英文界面（等同 --lang=zh|en）
sudo bash GetScript --update      # 从 GitHub 更新脚本自身
sudo bash GetScript --help
sudo bash GetScript --version
```

## 脚本自更新

无需每次从 GitHub 手动重新下载，脚本可以直接更新自己：

- 主菜单选择「更新脚本（从 GitHub 拉取最新版）」，或执行 `sudo bash GetScript --update`
- 流程：下载最新脚本 → 校验（`bash -n` 与 `SCRIPT_VERSION` 标记）→ 内容一致则提示已是最新 → 确认后原子替换当前脚本文件
- 当前运行的进程不受影响，**重新运行脚本后新版本生效**
- 默认从 `raw.githubusercontent.com` 拉取，失败时自动回退到 jsDelivr 镜像；可用环境变量覆盖：
  - `GETSCRIPT_UPDATE_URL`：自定义更新地址（如自己的镜像）
  - `GETSCRIPT_UPDATE_MIRROR`：自定义备用镜像（设为空字符串 `GETSCRIPT_UPDATE_MIRROR=` 可关闭回退）

## GitHub 代理

脚本支持为 GitHub 访问开启加速代理（URL 前缀代理，例如 `https://gh-proxy.com/`），开启后会按「代理前缀 + 原 GitHub 地址」的格式访问。

主菜单选择 `5) GitHub 代理设置` 可交互操作：

- 开启 / 关闭 GitHub 代理
- 修改代理前缀
- 测试代理连接（通过代理拉取本脚本并校验内容）

生效范围：

- 脚本自更新（`raw.githubusercontent.com`）
- EasyTier：GitHub API 查询最新版本、Release 安装包下载
- Realm：GitHub API 查询最新版本、Release 安装包下载

说明：

- 代理失败时会自动回退尝试直连 GitHub，仍失败再按原有逻辑报错或回退 jsDelivr 镜像
- 代理开关保存在 `/etc/getscript.conf`（可用 `GETSCRIPT_CONFIG_FILE` 指定其他路径），脚本自更新后配置保留
- 环境变量优先级高于配置文件：
  - `GITHUB_PROXY_ENABLED=1|0`
  - `GITHUB_PROXY_PREFIX=https://gh-proxy.com/`
- 首次手动下载 `GetScript` 这一步不经过脚本内代理，需要自备网络或自行用镜像地址下载

## 界面语言

脚本支持中文（默认）与英文两种界面，部分 VNC / 串口终端无法显示中文时可切换。

语言按以下优先级确定：

1. 命令行参数 `--lang zh` 或 `--lang en`（也支持 `--lang=zh` / `--lang=en`）
2. 环境变量 `GETSCRIPT_LANG=zh|en`
3. 进入主菜单前交互询问一次（仅当终端可交互）
4. 以上都没有时使用中文

说明：

- `realm` 子命令（供 cron 定时任务调用）不会询问语言，未指定时按中文运行。
- 翻译采用运行时翻译层：菜单、提示、日志、错误都会翻译；个别未收录的字符串会回退显示中文原文，不影响功能。

## 主菜单

```
================ 安装管理程序 ================
脚本版本：1.3.0
 1) EasyTier 组网（客户端 / 服务端）
 2) Certbot 证书管理
 3) Realm 端口转发（规则 / 守护 / 更新）
 4) 更新脚本（从 GitHub 拉取最新版）
 5) GitHub 代理设置
 0) 退出
==============================================
```

## EasyTier 模块

子菜单：

- `1` 安装客户端
- `2` 安装服务端
- `3` 修改配置
- `4` 查看状态
- `5` 卸载
- `6` 清理 Web 控制台默认账户（admin / user）
- `7` 升级
- `0` 返回主菜单

### 客户端

脚本从 GitHub 获取最新稳定版，自动识别 Linux 架构，下载二进制并安装到 `/usr/bin`。安装前检查 `systemd`、`curl`/`wget`、`unzip`，缺 `curl`/`wget` 或 `unzip` 时自动调用系统包管理器安装。

安装时先选择配置方式：

```
  1) CLI 组网：配置写在本机，不受控制台管理
  2) 接入 Web 控制台：配置由控制台下发，节点可在面板中管理
```

#### 方式 1：CLI 组网

交互输入：

- `--hostname`
- `--ipv4`
- `--network-name`
- `--network-secret`
- `--peers`（多个地址用空格分隔，脚本会生成多个 `--peers` 参数）

生成的 `ExecStart`：

```
/usr/bin/easytier-core --hostname "节点名" --ipv4 "10.128.1.14" \
  --network-name "网络名" --network-secret "密钥" --latency-first \
  --peers "tcp://example.com:11010"
```

**注意**：CLI 组网的节点**不会出现在 Web 控制台里**，配置由机器本地管理。想确认连通性用 `easytier-cli node` / `easytier-cli peer`。

#### 方式 2：接入 Web 控制台

交互输入：

| 项 | 默认值 | 说明 |
| --- | --- | --- |
| 控制台地址 | 无 | 域名或 IP |
| 配置下发端口 | `22020` | 需与服务端一致 |
| 配置下发协议 | `udp` | `udp` / `tcp` / `ws` / `wss` |
| 控制台用户名 | 无 | 必须与控制台注册账号完全一致 |

生成的 `ExecStart`：

```
/usr/bin/easytier-core --hostname "节点名" \
  --config-server "udp://203.0.113.10:22020/你的用户名" --latency-first
```

接入后**网络参数（网络名称 / 密钥 / IP / 对等节点）由控制台下发**，脚本不再写入这些参数。安装完成后用该用户名登录控制台，确认节点出现后再下发网络配置。

> **安全提醒**：请勿使用默认的 `admin` / `user` 账户接入节点。任何能登录该用户名的人都能管理该节点，官方 FAQ 明确指出「这反而会使它的所有内网服务暴露在你面前」。

客户端由 systemd 管理，服务文件为 `/etc/systemd/system/easytier.service`。

### 服务端

生成 `/opt/easytier/docker-compose.yml`，包含：

- `easytier/easytier:latest`（easytier-core）
- `containrrr/watchtower`（自动更新）
- `easytier/easytier:latest`（easytier-web-embed，**可选**）

默认监听：

- `tcp://0.0.0.0:11010`
- `udp://0.0.0.0:11010`
- `wss://0.0.0.0:11011`

### Web 控制台

安装服务端时会询问是否启用 Web 控制台，默认启用。启用后追加一个 `easytier-web` 服务，与 easytier-core 并行运行，**不改变原有组网配置**。

交互输入：

| 项 | 默认值 | 说明 |
| --- | --- | --- |
| Web/API 监听端口 | `11211` | `--api-server-port`，容器实际监听端口 |
| API 访问地址 | `http://<探测到的公网IP>:11211` | `--api-host`，**完整 URL，可留空** |
| 配置下发地址 | 自动探测公网 IP | 域名或 IP，`easytier-core` 接入用 |
| 配置下发端口 | `22020` | `--config-server-port` |
| 配置下发协议 | `udp` | `--config-server-protocol`，支持 `tcp`/`udp`/`ws` |

#### `--api-host` 是什么

EasyTier Web 控制台是前后端分离的：前端页面和 API 后端默认监听同一端口，但前端必须知道一个**浏览器能访问到的 API 地址**才能发请求。`--api-host` 就是告诉前端「后端在哪」。

- 填写时：前端自动使用该地址，直接可用。
- 留空时：脚本不写该参数，需要在控制台页面手动指定 API 后端地址。
- 填错时：典型症状是**注册页验证码加载不出来**。

所以用 Nginx 反代时不是「不填」，而是**填成反代对外的完整 URL**（如 `https://easytier.example.com`），而不是内网 `IP:端口`。

#### 用 Nginx 反向代理

反代场景下 API 访问地址填 Nginx 对外的 URL，Web/API 监听端口保持 `11211`（Nginx 转发到这个端口）。

```nginx
server {
    listen 443 ssl http2;
    server_name easytier.example.com;

    ssl_certificate     /etc/letsencrypt/live/easytier.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/easytier.example.com/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:11211;
        proxy_http_version 1.1;

        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;

        # WebSocket 支持（控制台可能用到）
        proxy_set_header Upgrade    $http_upgrade;
        proxy_set_header Connection "upgrade";

        proxy_read_timeout 300s;
    }
}
```

对应脚本输入：

```
Web/API 监听端口 [11211]：
API 访问地址（完整 URL，可留空）[http://203.0.113.10:11211]：https://easytier.example.com
配置下发地址（easytier-core 接入用，域名或 IP）[203.0.113.10]：203.0.113.10
配置下发端口 [22020]：
配置下发协议（tcp/udp/ws）[udp]：
```

注意：

- **配置下发端口不要走 Nginx 反代**。`22020` 是 `easytier-core` 接入用的（默认 UDP），Nginx 只代理 `11211` 即可；配置下发地址填服务器真实 IP 或能解析到本机的域名。
- **防火墙 / 安全组必须放行配置下发端口**。节点端 `easytier-cli node` 报 `no running instances found` 时，最常见的原因就是服务端没放行 `22020`（默认 UDP）。检查方式：服务端执行 `sudo ss -lunp | grep 22020`——Compose 用的是 `network_mode: host`，`docker ps` 里看不到端口映射，只能用 `ss` 确认。
- 如果 `11211` 已被 Nginx 独占且不想暴露公网，可在防火墙上只放行 Nginx 的 443。
- 建议给控制台套 HTTPS，因为登录态和配置都在里面。

#### 安装完成后

- 打开 API 访问地址即可进入控制台
- 首次访问先注册账号；控制台内置 `admin`/`admin` 与 `user`/`user`，**请立即修改密码**
- 节点接入自建控制台（也可在客户端安装时选「方式 2」，脚本会自动生成）：

```bash
easytier-core -w udp://<配置下发地址>:22020/<控制台用户名>
```

#### 注册自己的账号

打开控制台页面，点 **Register** 标签注册。

- **如果验证码刷不出来，说明 `--api-host` 填错了**（官方文档明确指出此症状）。
- 注册的用户名就是节点 `-w` 参数斜杠后面那个，两边必须完全一致。
- 建议注册完成后关闭自助注册，避免控制台暴露公网时被陌生人注册。`easytier-web-embed` 支持 `--disable-registration` 参数，可在 compose 的 `command` 中追加：

```yaml
      - "--disable-registration"
```

#### 删除默认账户 admin / user

控制台内置 `admin`/`admin` 与 `user`/`user` 两个硬编码弱口令账户（写死在数据库初始化脚本里，公开可查）。**官方没有提供删除或禁用功能**——`--disable-registration` 只挡新注册，对已存在账户无效。

脚本提供了菜单项：**EasyTier → `6) 清理 Web 控制台默认账户`**，执行流程：

1. 检查服务端与 Web 控制台是否已部署，数据库是否存在
2. 缺 `sqlite3` 时自动安装
3. 列出当前所有账户，并统计默认账户与自有账号数量
4. **若无自有账号**，要求输入 `yes` 二次确认（避免删完无法登录）
5. 备份数据库到 `et.db.bak.<时间戳>`（含 `-wal` / `-shm`）
6. 停止 `easytier-web` 容器
7. 删除 `users_groups` 关联与 `users` 记录
8. 重新启动容器并校验结果

**务必先注册自己的账号并确认能登录，再执行清理。** 误删可用备份恢复：

```bash
sudo docker compose -f /opt/easytier/docker-compose.yml stop easytier-web
sudo cp /opt/easytier-web/et.db.bak.<时间戳> /opt/easytier-web/et.db
sudo docker compose -f /opt/easytier/docker-compose.yml start easytier-web
```

注意：数据库文件 `/opt/easytier-web/et.db` 一旦被删除（例如重装时清空数据目录），初始化脚本会把 `admin` / `user` 重新插回来，需要再次清理。

Web 控制台数据（账号、数据库 `et.db`）保存在 `/opt/easytier-web`，卸载服务端时会单独询问是否删除。

### 环境变量

客户端：

| 变量 | 说明 |
| --- | --- |
| `EASYTIER_VERSION` | 指定版本，默认取 GitHub 最新稳定版 |
| `EASYTIER_ARCH` | 指定架构，默认自动检测 |
| `GITHUB_API_BASE` | GitHub API 地址，可配置代理前缀 |
| `GITHUB_DOWNLOAD_BASE` | 下载地址，可配置代理前缀 |

服务端：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `COMPOSE_DIR` | `/opt/easytier` | Docker Compose 项目目录 |
| `TIME_ZONE` | `Asia/Shanghai` | 容器时区 |
| `EASYTIER_WEB_CONSOLE` | `y` | Web 控制台默认是否启用（`y`/`n`） |
| `EASYTIER_WEB_PORT` | `11211` | Web/API 端口默认值 |
| `EASYTIER_WEB_CONFIG_PORT` | `22020` | 配置下发端口默认值 |
| `EASYTIER_WEB_CONFIG_PROTOCOL` | `udp` | 配置下发协议默认值 |
| `EASYTIER_WEB_DATA_DIR` | `/opt/easytier-web` | Web 控制台数据目录 |

非交互示例：

```bash
sudo env \
  EASYTIER_VERSION=v2.6.4 \
  EASYTIER_ARCH=x86_64 \
  bash GetScript
```

### 查看状态

菜单选择 `4`，再选择客户端或服务端。客户端显示 systemd 状态和节点信息；服务端显示容器状态、easytier 日志，以及启用 Web 控制台时的 web 日志。

客户端状态里，如果 `easytier-cli node` 返回 `no running instances found`，脚本会明确提示「core 进程正常，但没有任何运行中的网络实例」并列出三类常见原因（连不上配置服务器 / 控制台用户名不存在 / 控制台未下发网络配置），同时给出 `journalctl -u easytier -n 60 --no-pager` 排查命令。

手动查看：

```bash
systemctl status easytier
easytier-cli node
journalctl -u easytier -n 60 --no-pager
docker compose -f /opt/easytier/docker-compose.yml ps
docker compose -f /opt/easytier/docker-compose.yml logs -f easytier
docker compose -f /opt/easytier/docker-compose.yml logs -f easytier-web
```

### 升级

菜单选择 `7`，再选择客户端或服务端。

- **客户端**：读取本机 `easytier-core --version` 与 GitHub 最新版本比对，版本一致时直接提示无需升级；确认后**不停止服务**，下载并原子替换 `/usr/bin` 下的二进制，最后通过 `systemd-run`（无 `systemd-run` 时回退 `setsid`）延迟在后台重启服务。因此通过 EasyTier 隧道 SSH 连接时，升级过程中断线或 5 秒后重启导致 SSH 断开都不会中断升级，重连后用 `easytier-core --version` 确认版本即可。**不改动 systemd 服务文件**，CLI 组网与控制台接入两种模式都适用。
- **服务端**：Compose 中固定使用 `easytier/easytier:latest`，升级前会先把 Web 控制台数据库 `/opt/easytier-web/et.db`（含 `-wal`/`-shm`）备份为 `et.db.bak.<时间戳>`（2.7+ 控制台升级会执行数据库迁移），随后 `pull` 最新镜像并 `up -d --remove-orphans` 重建容器；`/etc/easytier` 与 `/opt/easytier-web` 中的数据保留。

回退客户端版本：

```bash
sudo env EASYTIER_VERSION=v2.6.4 bash GetScript   # 重新走一遍客户端安装
```

### 卸载

菜单选择 `5`，再选择客户端或服务端。

- 客户端：停止并移除 systemd 服务，删除 `/usr/bin` 中的 EasyTier 二进制
- 服务端：停止并删除 Compose 容器（含 Web 控制台），删除 `/opt/easytier`；`/opt/easytier-web` 与 `/etc/easytier` 是否删除会单独询问

## Certbot 模块

仅支持 Debian/Ubuntu（需要 `apt-get`），不满足时提示并返回主菜单。

子菜单：

- `1` 安装 Certbot
- `2` 生成证书
- `3` 查看证书
- `4` 删除证书
- `0` 返回主菜单

行为：

- 仅在缺失时安装 `certbot`、`python3-certbot-nginx`、`python3-certbot-dns-cloudflare`
- Cloudflare 凭据存放在 `/root/.secrets/certbot/cloudflare.ini`，权限 `400`
- 生成证书时询问 Cloudflare 邮箱与 Global API Key，已有凭据可复用或替换
- 证书路径使用 Certbot 默认的 `/etc/letsencrypt/live/<域名>`
- 在 `/etc/cron.d/certbot-renew` 创建每月续期任务，续期成功后 reload Nginx
- 删除证书前需要确认

环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `CERTBOT_SECRETS_DIR` | `/root/.secrets/certbot` | 凭据目录 |
| `CLOUDFLARE_CREDENTIALS_FILE` | `<凭据目录>/cloudflare.ini` | 凭据文件路径 |

### 安全提示

- 脚本需要 `sudo` 运行
- 不要提交或分享 Cloudflare 凭据
- 当前使用 Cloudflare Global API Key，建议条件允许时换成权限受限的 API Token
- 部署 Web 控制台后请立即修改 `admin` / `user` 默认密码

## Realm 模块

子菜单：

- `1` 安装/更新 Realm
- `2` 添加转发规则
- `3` 查看转发规则
- `4` 修改转发规则
- `5` 删除转发规则
- `6` 启动服务 / `7` 停止服务 / `8` 重启服务
- `9` 定时任务管理（自动重启守护、每日更新）
- `10` 查看日志
- `11` 完全卸载
- `0` 返回主菜单

规则管理说明：

- `2` 添加规则：交互输入监听 IP/端口、目标 IP/域名/端口，再选择传输类型（TCP / UDP / TCP+UDP / WS / WSS / TLS）；写入前校验配置，服务运行中会自动重启应用。
- `4` 修改规则：先列出规则并输入序号（输入 `0` 取消），监听地址与目标地址的提示会默认填入当前值，**直接回车保留当前值**；随后询问是否修改传输类型，选是时默认选中当前传输类型与角色（可重新设置 WS/TLS 参数）。修改时同样先校验配置再原子替换，校验失败自动回滚；服务运行中会自动重启应用。
- `5` 删除规则：选择序号删除，删除后校验失败会自动取消。

环境变量：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `REALM_BIN` | `/usr/local/bin/realm` | Realm 可执行文件路径 |
| `REALM_CONFIG_DIR` | `/etc/realm` | 配置目录 |
| `REALM_LOG_FILE` | `/var/log/realm.log` | 日志文件路径 |
| `REALM_PID_FILE` | `/var/run/realm.pid` | PID 文件 |
| `REALM_INIT_SYSTEM` | 自动检测 | `systemd` / `openrc` / `process` |
| `REALM_SKIP_CONFIG_TEST` | 未设置 | 设为 `1` 跳过启动前配置测试 |

### 定时任务与子命令

定时任务（守护/更新）会调用脚本自身，合并后通过 `realm` 子命令触发：

```bash
sudo bash GetScript realm guard    # 守护：服务异常时自动重启
sudo bash GetScript realm update   # 更新：拉取最新版本
sudo bash GetScript realm check    # 检查依赖
```

**重要**：定时任务需要脚本的真实落盘路径。添加定时任务前，请先把脚本保存到固定位置（这也是推荐的安装方式）：

```bash
sudo curl -fsSL https://raw.githubusercontent.com/Steve0723/GetScript/main/GetScript -o /usr/local/bin/GetScript
sudo chmod +x /usr/local/bin/GetScript
```

脚本会自动识别自身路径；若无法识别，会回退查找 `/usr/local/bin/GetScript`、`/usr/local/bin/getscript.sh` 或 `/usr/local/bin/install.sh`（兼容旧安装）。

## 新增模块

1. 编写模块函数，统一使用模块前缀（如 `xx_`），避免重名；
2. 编写入口函数 `xx_menu()`，提供自己的子菜单，`0) 返回主菜单`；
3. 在脚本的「模块注册」区域登记一行：

```bash
register_module "xxx" "显示名称" xx_menu
```

主菜单会自动多出这一项，无需改动菜单代码。

**体积提醒**：脚本目前约 190KB，已超过 Linux 单个命令行参数上限（约 128KB），因此不能用 `bash -c "$(curl ...)"` 方式运行。继续新增模块会让体积更大，安装方式必须保持「先下载到文件再执行」。

## 目录结构

```
GetScript       合并后的脚本（公共内核 + 各模块）
README.md       本文档
LICENSE         MIT 许可证
.gitignore      Git 忽略规则
.gitattributes  固定 shell 脚本为 LF 换行
```

## 许可证

[MIT](LICENSE)

## 来源

- EasyTier 部分来自 [Steve0723/easytier-installer](https://github.com/Steve0723/easytier-installer) v1.3.1，新增 Web 控制台支持
- Certbot 部分来自 [Steve0723/certbot-installer](https://github.com/Steve0723/certbot-installer)
- Realm 部分来自 [Steve0723/realm-forward](https://github.com/Steve0723/realm-forward)
- Web 控制台参数参考 [EasyTier 官方文档](https://easytier.cn/guide/network/web-console.html)
