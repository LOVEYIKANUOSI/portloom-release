# Portloom（织流）公开版本

独立的 TCP/UDP 四层透明转发器 + TLS SNI 透传，适合把入口机的端口或域名转发到落地/源站。

- **公开仓库只提供**：一键安装脚本、示例配置、systemd 单元与预编译二进制（GitHub Releases）。
- **源码仓库为私有**，不在本仓库公开。
- 当前版本：**v0.1.0**（Linux x86_64 / glibc / systemd）。

## 一键安装

推荐（jsDelivr 镜像，通常比 GitHub raw 更快；固定当前版本 `v0.1.0`）：

```bash
bash <(curl -Ls https://cdn.jsdelivr.net/gh/LOVEYIKANUOSI/portloom-release@v0.1.0/install.sh)
```

备用（GitHub raw，固定 `v0.1.0` 标签）：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/LOVEYIKANUOSI/portloom-release/v0.1.0/install.sh)
```

或者管道给 `sudo`：

```bash
curl -fsSL https://cdn.jsdelivr.net/gh/LOVEYIKANUOSI/portloom-release@v0.1.0/install.sh | sudo bash
```

脚本以 root 运行，自动完成：

1. 依次尝试 `dist/` 的 raw.githubusercontent.com 镜像、jsDelivr 镜像与 GitHub Releases 的同一资产，下载 `portloom-linux-amd64` 并强制校验 SHA-256（校验文件为 `portloom-linux-amd64.sha256`）；
2. 创建非 root 系统用户 `portloom` 与目录 `/etc/portloom`、`/var/lib/portloom`；
3. 安装 `/usr/local/bin/portloom` 与 systemd 服务 `portloom.service`；
4. 首次安装且无配置时，写入一份 **0 条规则的基线配置** `/etc/portloom/config.toml` 并启动（服务已运行，但暂不监听端口）；
5. 已有 `/etc/portloom/config.toml` 时默认保留，适合直接再次运行本脚本升级二进制。

> 安装完成后需要添加转发规则才会开始监听端口，见下文「配置」。

卸载：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/LOVEYIKANUOSI/portloom-release/main/install.sh) --uninstall
```

## 配置

编辑 `/etc/portloom/config.toml`（权限应为 `0640 root:portloom`），然后校验并重启：

```bash
sudo portloom check --config /etc/portloom/config.toml
sudo systemctl restart portloom
```

最小示例（TLS SNI 透传转发 + 四层 TCP 转发）：

```toml
[forwarder]
bind_host = "0.0.0.0"

[limits]
allow_private_targets = false

# TLS SNI 透传：按 ClientHello 里的域名选路，TLS 不终止，证书由目标服务器出示
[[rules]]
name = "https-passthrough"
mode = "sni"
protocol = "tcp"
listen_port = 443
domains = ["files.example.com", "*.files.example.com"]
target_host = "origin.example.com"
target_port = 443

# 四层 TCP：原样转发 TCP 字节流（SS/Trojan/VLESS/HTTPS/WebSocket 等均可承载）
[[rules]]
name = "tcp-forward"
mode = "l4"
protocol = "tcp"
listen_port = 8443
target_host = "203.0.113.10"
target_port = 443
# proxy_protocol = true   # 可选：向上游发送 HAProxy PROXY protocol v2（仅 TCP）
```

- 四层 UDP：`mode = "l4"`、`protocol = "udp"`；同时转发 TCP+UDP 用 `protocol = "both"`。
- SNI 分流：同一 `listen_port` 可配置多条 `sni` 规则（精确域名、单级 `*.example.com` 通配、可选 `is_default = true` 默认目标）；域名大小写不敏感。
- 一个端口上，TCP 的 `l4` 规则与 `sni` 规则不能混用；同端口 UDP 只能有一条 `l4` 规则。
- 完整字段、限制与安全默认值见 [`config.example.toml`](config.example.toml)。

> **自回环提醒**：如果被代理域名已经解析到本机入口 IP，规则里的 `target_host` **不能**再填同一个域名（会解析回入口本身形成回环）。应填写真实源站 IP/主机名，或该域名背后 CDN 的可用回源主机名；同时保持 `domains` 里的访问域名不变，TLS 证书才能匹配。

## 安装脚本选项

```text
--version <latest|x.y.z>   安装指定版本，默认 latest
--config <本地文件>        使用本地 TOML 配置文件（目标配置已存在时默认保留）
--config-url <https URL>   从 HTTPS 下载 TOML 配置文件
--force-config             覆盖已有 /etc/portloom/config.toml（旧文件会备份为 .bak.<时间>）
--panel-url <URL>          面板模式：面板根地址（仅本机回环允许 http://）
--forwarder-id <数字>      面板模式：转发器实例 ID
--token-file <本地文件>    面板模式：从文件读取 token（写入 0640 的 portloom.env，不回显）
--no-start                 只安装文件与配置，不 enable/启动服务
--uninstall                卸载服务与二进制（保留配置与状态目录）
--purge                    与 --uninstall 合用：同时删除配置、状态与用户
-h, --help                 显示帮助
```

示例：

```bash
# 用本地配置安装
sudo bash install.sh --config ./config.toml

# 固定版本
sudo bash install.sh --version 0.1.0

# 面板模式（token 从本地文件读取，不进入命令行/日志）
sudo bash install.sh --panel-url https://panel.example.com --forwarder-id 12 --token-file ./forwarder.token

# 覆盖已有配置（会先备份）
sudo bash install.sh --config ./config.toml --force-config

# 卸载并彻底清理
sudo bash install.sh --uninstall --purge
```

### 面板模式

设置 `panel_url` 后，Portloom 通过 HTTPS 以 `ETag / If-None-Match` 轮询规则（304 不重载），支持热更新、失败时保留 last-good 配置，并周期上报状态；`[limits]`、`bind_host` 始终来自本地配置。面板服务端不在本仓库内，需要兼容的接口（`GET {panel_url}/api/v1/forwarder/config`、`POST {panel_url}/api/v1/forwarder/report`）。

`--panel-url / --forwarder-id / --token-file` 会生成面板模式配置，并把 token 写入 `/etc/portloom/portloom.env`（`0640 root:portloom`）；systemd 通过 `EnvironmentFile` 读取 `PORTLOOM_TOKEN`。不要把 token 写在命令行参数、URL 或公开配置里。

面板模式下手动校验配置前需先加载环境文件：

```bash
sudo bash -c 'set -a; . /etc/portloom/portloom.env; set +a; portloom check --config /etc/portloom/config.toml'
```

## 运行与监听

| 模式 | 匹配依据 | 说明 |
|---|---|---|
| `l4` + `tcp` | 监听端口 | 原样转发 TCP 字节流；可选向上游发送 PROXY protocol v2 |
| `l4` + `udp` | 监听端口 | 按客户端源地址维护 UDP 会话与独立上游 socket |
| `l4` + `both` | 同一端口 | TCP 与 UDP 同时监听转发 |
| `sni` + `tcp` | TLS ClientHello 的 SNI | 透传 TLS，不终止、不解密；同一端口按域名分流 |

常用运维命令：

```bash
systemctl status portloom
journalctl -u portloom -f
sudo portloom status --config /etc/portloom/config.toml
sudo systemctl restart portloom
sudo systemctl kill -s HUP portloom      # 重读本地配置（等价于 SIGHUP 热加载）
sudo portloom version
```

文件位置：

- 二进制：`/usr/local/bin/portloom`
- 配置：`/etc/portloom/config.toml`（`0640 root:portloom`）
- 可选环境文件：`/etc/portloom/portloom.env`（`0640 root:portloom`）
- 状态与缓存：`/var/lib/portloom/`（`status.json`、last-good 配置缓存，归 `portloom` 用户）
- systemd 单元：`/etc/systemd/system/portloom.service`

## 安全与限制（务必阅读）

- **SNI 透传不终止 TLS**：客户端校验的是目标证书。直连源站时源站必须为访问域名提供有效证书；目标在 CDN 后面时由 CDN 出示证书。
- **只换线路**：不做缓存、连接池、FEC/多路径、协议转换或 HTTP 改写；端到端性能仍受入口、路径和目标影响。对跨境高延迟/丢包链路，建议在入口机启用系统级 BBR（脚本不自动改 `sysctl`）。
- **HTTP/3 / QUIC 不经过 443 的 SNI 分流**（除非客户端被强制走 TCP/TLS 入口）；UDP 模式不发送 PROXY protocol。
- **`allow_private_targets` 必须保持 `false`**：设为 `true` 会放开私网/回环目标过滤，仅限隔离测试；程序仍拒绝云元数据地址。
- **PROXY protocol v2 仅作用于 TCP**；落地/源站必须支持解析该头，否则看到的是入口 IP。
- **L7 HTTP 反向代理/证书管理/ACME 不在本期范围**（`mode = "http"` 会被拒绝）。
- 不认证用户、不计费、不解析代理协议；端口对所有能访问入口的客户端开放，请自行用防火墙/安全组限制来源。
- 当前仅发布 **linux-amd64**（x86_64 glibc）二进制；其他架构需自行构建/等待后续版本。

## 版本与校验

| 版本 | 文件 | SHA-256 |
|---|---|---|
| v0.1.0 | `portloom-linux-amd64` | `34c8252e70896c9dd147718a63ab0b2c574ea9be51609587dce450d7237a6226` |

每个 Release 同时提供 `portloom-linux-amd64.sha256`。安装脚本会强制校验；手动下载后可用 `sha256sum -c portloom-linux-amd64.sha256` 核对。

## 许可

见 [LICENSE](LICENSE)。
