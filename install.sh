#!/usr/bin/env bash
# Portloom 一键安装/升级脚本（Linux x86_64 + systemd）
# 公开仓库: https://github.com/LOVEYIKANUOSI/portloom-release
#
# 快速安装:
#   bash <(curl -Ls https://raw.githubusercontent.com/LOVEYIKANUOSI/portloom-release/main/install.sh)
# 或:
#   curl -fsSL https://raw.githubusercontent.com/LOVEYIKANUOSI/portloom-release/main/install.sh | sudo bash
#
# 查看全部参数: bash install.sh --help
set -Eeuo pipefail

REPO="${PORTLOOM_REPO:-LOVEYIKANUOSI/portloom-release}"
VERSION="${PORTLOOM_VERSION:-latest}"
BIN_PATH="/usr/local/bin/portloom"
ETC_DIR="/etc/portloom"
CONFIG_PATH="${ETC_DIR}/config.toml"
ENV_PATH="${ETC_DIR}/portloom.env"
STATE_DIR="/var/lib/portloom"
UNIT_PATH="/etc/systemd/system/portloom.service"

ACTION="install"
FORCE_CONFIG=0
NO_START=0
CONFIG_SRC=""
CONFIG_URL=""
PANEL_URL=""
FORWARDER_ID=""
TOKEN_FILE=""
PURGE=0

log() { printf '[portloom] %s\n' "$*"; }
warn() { printf '[portloom] 警告: %s\n' "$*" >&2; }
die() { printf '[portloom] 错误: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Portloom 一键安装脚本（Linux x86_64 + systemd）

用法:
  bash <(curl -Ls https://raw.githubusercontent.com/LOVEYIKANUOSI/portloom-release/main/install.sh) [选项]
  curl -fsSL https://raw.githubusercontent.com/LOVEYIKANUOSI/portloom-release/main/install.sh | sudo bash -s -- [选项]

常见选项:
  --version <latest|x.y.z>   安装指定版本，默认 latest
  --config <本地文件>        使用本地 TOML 配置文件（仅写入尚不存在的目标配置）
  --config-url <https URL>   从 HTTPS 下载 TOML 配置文件
  --force-config             覆盖已有 /etc/portloom/config.toml（会先备份为 .bak.<时间>）
  --panel-url <URL>          面板模式：面板根地址（https://；仅本机回环允许 http）
  --forwarder-id <数字>      面板模式：转发器实例 ID
  --token-file <本地文件>    面板模式：读取 token 的文件（只写入 0640 的 portloom.env，不回显）
  --no-start                 只安装文件与配置，不 enable/启动 systemd 服务
  --uninstall                卸载服务与二进制（保留配置与状态目录）
  --purge                    与 --uninstall 合用：同时删除配置、状态目录与 portloom 用户
  -h, --help                 显示本帮助

说明:
  - 首次安装若未指定配置，会写入一份 0 条规则的基线配置并启动（不监听端口），
    编辑 /etc/portloom/config.toml 添加 [[rules]] 后重启服务即可。
  - 已存在 /etc/portloom/config.toml 时默认保留，不会被安装脚本覆盖。
  - 面板模式与 --config / --config-url 互斥。
  - 升级：再次执行本脚本即可，默认保留原配置。

示例:
  # 安装最新版并用本地配置
  sudo bash install.sh --config ./config.toml

  # 面板模式
  sudo bash install.sh --panel-url https://panel.example.com --forwarder-id 12 --token-file ./forwarder.token

  # 卸载并保留配置
  sudo bash install.sh --uninstall
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --version)
        [[ $# -ge 2 ]] || die "--version 需要一个参数"
        VERSION="$2"; shift 2 ;;
      --config)
        [[ $# -ge 2 ]] || die "--config 需要一个参数"
        CONFIG_SRC="$2"; shift 2 ;;
      --config-url)
        [[ $# -ge 2 ]] || die "--config-url 需要一个参数"
        CONFIG_URL="$2"; shift 2 ;;
      --force-config) FORCE_CONFIG=1; shift ;;
      --panel-url)
        [[ $# -ge 2 ]] || die "--panel-url 需要一个参数"
        PANEL_URL="$2"; shift 2 ;;
      --forwarder-id)
        [[ $# -ge 2 ]] || die "--forwarder-id 需要一个参数"
        FORWARDER_ID="$2"; shift 2 ;;
      --token-file)
        [[ $# -ge 2 ]] || die "--token-file 需要一个参数"
        TOKEN_FILE="$2"; shift 2 ;;
      --no-start) NO_START=1; shift ;;
      --uninstall) ACTION="uninstall"; shift ;;
      --purge) PURGE=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "未知参数: $1（--help 查看帮助）" ;;
    esac
  done
}

require_root() {
  [[ "$(id -u)" -eq 0 ]] || die "请用 root 运行（例如：curl -fsSL <install.sh> | sudo bash）"
}

check_platform() {
  [[ "$(uname -s)" == "Linux" ]] || die "仅支持 Linux；当前系统: $(uname -s)"
  local arch
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64) ;;
    *) die "当前版本仅提供 linux-amd64 (x86_64) 预编译二进制；当前架构: ${arch}" ;;
  esac
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "缺少依赖命令: $1"
}

fetch_url() {
  local url="$1" out="$2"
  if command -v curl >/dev/null 2>&1; then
    # 源卡死时（连接建立但几乎无数据）在 30 秒内放弃并切下一个镜像，避免白等 2 分钟
    curl -fsSL --connect-timeout 10 --max-time 120 --speed-limit 4096 --speed-time 30 "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -q --timeout=20 --read-timeout=30 --tries=1 -O "$out" "$url"
  else
    die "需要 curl 或 wget 以下载文件"
  fi
}

validate_config() {
  local cfg="$1" env_name=""
  if [[ -f "$cfg" ]]; then
    env_name="$(awk -F'"' '/^[[:space:]]*token_env[[:space:]]*=/{print $2; exit}' "$cfg" 2>/dev/null || true)"
  fi
  if [[ "$env_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ && -z "${!env_name:-}" ]]; then
    # 面板 token 由 systemd 的 EnvironmentFile 注入；安装阶段校验配置只需确认
    # token_env 指向的环境变量存在，用占位值即可（不把真实 token 放进环境/命令行）。
    env "${env_name}=portloom-config-check" "$bin_tmp" check --config "$cfg" >/dev/null
  else
    "$bin_tmp" check --config "$cfg" >/dev/null
  fi
}

uninstall_portloom() {
  if command -v systemctl >/dev/null 2>&1; then
    systemctl disable --now portloom >/dev/null 2>&1 || true
  fi
  rm -f "$UNIT_PATH"
  if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  rm -f "$BIN_PATH"
  if [[ "$PURGE" -eq 1 ]]; then
    rm -rf "$ETC_DIR" "$STATE_DIR"
    if id portloom >/dev/null 2>&1; then
      userdel portloom >/dev/null 2>&1 || true
    fi
    if getent group portloom >/dev/null 2>&1; then
      groupdel portloom >/dev/null 2>&1 || true
    fi
    log "已卸载 Portloom，并删除配置、状态目录与 portloom 用户。"
  else
    log "已卸载 Portloom 服务与二进制；保留 ${ETC_DIR} 与 ${STATE_DIR}（彻底清理用 --uninstall --purge）。"
  fi
}

write_default_config() {
  cat > "$1" <<'EOF'
# Portloom configuration — installed by install.sh
# 默认没有任何转发规则，不监听端口。添加 [[rules]] 后执行：
#   sudo portloom check --config /etc/portloom/config.toml
#   sudo systemctl restart portloom
# 完整字段与示例见公开仓库的 config.example.toml / README.md。

[forwarder]
bind_host = "0.0.0.0"

[limits]
max_connections = 4096
connect_timeout_ms = 5000
handshake_timeout_ms = 5000
idle_timeout_sec = 300
max_sni_bytes = 16384
max_udp_sessions = 2048
udp_session_timeout_sec = 60
dns_cache_ttl_sec = 60
allow_private_targets = false
EOF
}

write_unit() {
  cat > "$1" <<'EOF'
[Unit]
Description=Portloom TCP/UDP + SNI forwarder
Documentation=https://github.com/LOVEYIKANUOSI/portloom-release
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=portloom
Group=portloom
Environment=RUST_LOG=info
EnvironmentFile=-/etc/portloom/portloom.env
ExecStart=/usr/local/bin/portloom run --config /etc/portloom/config.toml
Restart=on-failure
RestartSec=2
LimitNOFILE=65535
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true
ReadWritePaths=/var/lib/portloom

[Install]
WantedBy=multi-user.target
EOF
}

main() {
  parse_args "$@"

  if [[ "$PURGE" -eq 1 && "$ACTION" != "uninstall" ]]; then
    die "--purge 只能与 --uninstall 一起使用"
  fi

  require_root

  if [[ "$ACTION" == "uninstall" ]]; then
    uninstall_portloom
    exit 0
  fi

  check_platform
  need_cmd sha256sum
  need_cmd awk
  need_cmd mktemp
  need_cmd install
  need_cmd chmod
  need_cmd chown
  need_cmd mv
  need_cmd rm
  need_cmd cp
  need_cmd id
  need_cmd useradd
  if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    die "需要 curl 或 wget"
  fi
  if [[ "$NO_START" -eq 0 ]]; then
    need_cmd systemctl
  fi

  # 规范化版本号
  VERSION="${VERSION#v}"
  if [[ ! "$VERSION" =~ ^(latest|[A-Za-z0-9._-]+)$ ]]; then
    die "非法 --version: ${VERSION}"
  fi

  # 参数互斥与校验
  local has_panel=0
  if [[ -n "$PANEL_URL" || -n "$FORWARDER_ID" || -n "$TOKEN_FILE" ]]; then
    has_panel=1
  fi
  if [[ "$has_panel" -eq 1 ]]; then
    [[ -n "$PANEL_URL" && -n "$FORWARDER_ID" && -n "$TOKEN_FILE" ]] || die "面板模式必须同时提供 --panel-url、--forwarder-id、--token-file"
    [[ -z "$CONFIG_SRC" && -z "$CONFIG_URL" ]] || die "面板模式与 --config / --config-url 不能同时使用"
    [[ "$FORWARDER_ID" =~ ^[1-9][0-9]*$ ]] || die "--forwarder-id 必须是正整数"
    [[ "$PANEL_URL" =~ ^https://[^[:space:]]+$ || "$PANEL_URL" =~ ^http://(127\.0\.0\.1|localhost)(:[0-9]+)?(/[^[:space:]]*)?$ ]] || die "--panel-url 必须是 https:// 地址（仅本机回环允许 http://）"
    [[ "$PANEL_URL" != *'"'* && "$PANEL_URL" != *'\'* ]] || die "--panel-url 含有非法字符"
    [[ -f "$TOKEN_FILE" && -r "$TOKEN_FILE" ]] || die "--token-file 不存在或不可读: ${TOKEN_FILE}"
    local extra
    extra="$(tail -n +2 "$TOKEN_FILE" 2>/dev/null | tr -d '[:space:]' || true)"
    [[ -z "$extra" ]] || die "--token-file 只能包含一行 token"
  fi
  if [[ -n "$CONFIG_SRC" && -n "$CONFIG_URL" ]]; then
    die "--config 与 --config-url 只能二选一"
  fi
  if [[ -n "$CONFIG_SRC" && ! -f "$CONFIG_SRC" ]]; then
    die "本地配置文件不存在: ${CONFIG_SRC}"
  fi
  if [[ -n "$CONFIG_URL" ]]; then
    [[ "$CONFIG_URL" =~ ^https://[^[:space:]]+$ ]] || die "--config-url 必须是 https:// 地址"
  fi

  tmp_dir="$(mktemp -d /tmp/portloom-install.XXXXXX)"
  trap 'rm -rf "${tmp_dir:-}"' EXIT

  # 下载源：仓库 dist/ 的 raw 镜像 → jsDelivr 镜像 → GitHub Releases 资产；
  # 每个源都必须通过同一份 SHA-256 校验，任一源超时/校验失败自动切换下一个。
  local raw_base="https://raw.githubusercontent.com/${REPO}/main"
  local asset="portloom-linux-amd64"
  local bin_tmp="${tmp_dir}/${asset}"
  local -a sources=()
  if [[ "$VERSION" == "latest" ]]; then
    sources+=("${raw_base}/dist")
    sources+=("https://cdn.jsdelivr.net/gh/${REPO}@main/dist")
    sources+=("https://github.com/${REPO}/releases/latest/download")
  else
    sources+=("${raw_base}/dist/v${VERSION}")
    sources+=("https://cdn.jsdelivr.net/gh/${REPO}@v${VERSION}/dist/v${VERSION}")
    sources+=("https://github.com/${REPO}/releases/download/v${VERSION}")
  fi
  local fetched=0 src expected_sha actual_sha version_line
  for src in "${sources[@]}"; do
    log "下载 Portloom ${VERSION} (${asset}) ← ${src}"
    rm -f "$bin_tmp" "${tmp_dir}/${asset}.sha256"
    if ! fetch_url "${src}/${asset}" "$bin_tmp"; then
      warn "下载失败，尝试下一个源"
      continue
    fi
    if ! fetch_url "${src}/${asset}.sha256" "${tmp_dir}/${asset}.sha256"; then
      warn "下载校验文件失败，尝试下一个源"
      continue
    fi
    expected_sha="$(awk 'NR==1 {print tolower($1)}' "${tmp_dir}/${asset}.sha256" 2>/dev/null || true)"
    if [[ ! "$expected_sha" =~ ^[0-9a-f]{64}$ ]]; then
      warn "校验文件格式异常，尝试下一个源"
      continue
    fi
    actual_sha="$(sha256sum "$bin_tmp" | awk '{print $1}')"
    if [[ "$expected_sha" != "$actual_sha" ]]; then
      warn "SHA-256 校验失败（期望 ${expected_sha}，实际 ${actual_sha}），尝试下一个源"
      continue
    fi
    chmod 0755 "$bin_tmp"
    version_line="$("$bin_tmp" version 2>/dev/null || true)"
    if [[ -z "$version_line" ]]; then
      warn "下载的二进制无法执行，尝试下一个源"
      continue
    fi
    if [[ "$VERSION" != "latest" && "$version_line" != *"$VERSION"* ]]; then
      warn "下载版本（${version_line}）与请求版本（${VERSION}）不符，尝试下一个源"
      continue
    fi
    fetched=1
    log "SHA-256 校验通过: ${actual_sha}（来源: ${src}）"
    break
  done
  [[ "$fetched" -eq 1 ]] || die "下载 Portloom 失败：所有下载源均不可用或校验未通过"
  "$bin_tmp" version >/dev/null 2>&1 || die "二进制无法执行（需要 glibc Linux x86_64）"

  # 准备候选配置与可选 token env（暂不改动系统）
  local tmp_cfg="${tmp_dir}/config.toml"
  local tmp_env=""
  local have_cfg=0
  local used_panel=0

  if [[ "$has_panel" -eq 1 ]]; then
    local token_val
    token_val="$(head -n 1 "$TOKEN_FILE" | tr -d '\r\n')"
    [[ "$token_val" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || die "token 含有非法字符或为空"
    cat > "$tmp_cfg" <<EOF
# Generated by Portloom install.sh (panel mode)
[forwarder]
id = ${FORWARDER_ID}
panel_url = "${PANEL_URL}"
token_env = "PORTLOOM_TOKEN"
poll_interval_sec = 10
bind_host = "0.0.0.0"
cache_dir = "${STATE_DIR}"

[limits]
max_connections = 4096
connect_timeout_ms = 5000
handshake_timeout_ms = 5000
idle_timeout_sec = 300
max_sni_bytes = 16384
max_udp_sessions = 2048
udp_session_timeout_sec = 60
dns_cache_ttl_sec = 60
allow_private_targets = false
EOF
    tmp_env="${tmp_dir}/portloom.env"
    printf 'PORTLOOM_TOKEN=%s\n' "$token_val" > "$tmp_env"
    chmod 0600 "$tmp_env"
    have_cfg=1
    used_panel=1
  elif [[ -n "$CONFIG_URL" ]]; then
    log "下载配置: ${CONFIG_URL}"
    fetch_url "$CONFIG_URL" "$tmp_cfg" || die "下载配置失败"
    have_cfg=1
  elif [[ -n "$CONFIG_SRC" ]]; then
    cp "$CONFIG_SRC" "$tmp_cfg"
    have_cfg=1
  fi

  if [[ "$have_cfg" -eq 1 ]]; then
    [[ -s "$tmp_cfg" ]] || die "配置文件为空"
    if [[ "$(wc -c < "$tmp_cfg")" -gt 1048576 ]]; then
      die "配置文件超过 1 MiB 限制"
    fi
  fi

  local install_config=0 install_env=0 config_to_use=""
  if [[ -f "$CONFIG_PATH" && "$FORCE_CONFIG" -ne 1 ]]; then
    log "保留已有配置: ${CONFIG_PATH}（如需覆盖请加 --force-config）"
    config_to_use="$CONFIG_PATH"
    if [[ "$have_cfg" -eq 1 ]]; then
      warn "已有配置保持不变，本次未应用 --config / --config-url / 面板参数。"
    fi
  else
    if [[ "$have_cfg" -eq 0 ]]; then
      write_default_config "$tmp_cfg"
      have_cfg=1
    fi
    install_config=1
    config_to_use="$tmp_cfg"
    if [[ "$used_panel" -eq 1 ]]; then
      install_env=1
    fi
  fi

  # 用新二进制校验将要使用的配置；不通过则不改动系统
  validate_config "$config_to_use" || die "配置校验失败，未修改系统。请检查 ${config_to_use}"

  # 安装用户、目录与文件（二进制/配置采用覆盖前写临时文件再 rename）
  if ! id portloom >/dev/null 2>&1; then
    useradd --system --home-dir "$STATE_DIR" --shell /usr/sbin/nologin portloom || die "创建 portloom 用户失败"
  fi
  install -d -m 0755 /usr/local/bin
  install -d -m 0750 -o root -g portloom "$ETC_DIR"
  install -d -m 0700 -o portloom -g portloom "$STATE_DIR"
  chown -R portloom:portloom "$STATE_DIR"

  install -m 0755 -o root -g root "$bin_tmp" "${BIN_PATH}.new"
  mv -f "${BIN_PATH}.new" "$BIN_PATH"

  if [[ "$install_config" -eq 1 ]]; then
    if [[ -f "$CONFIG_PATH" ]]; then
      local backup="${CONFIG_PATH}.bak.$(date +%Y%m%d-%H%M%S)"
      cp -p "$CONFIG_PATH" "$backup"
      chmod 0600 "$backup"
      log "已备份旧配置: ${backup}"
    fi
    install -m 0640 -o root -g portloom "$tmp_cfg" "${CONFIG_PATH}.new"
    mv -f "${CONFIG_PATH}.new" "$CONFIG_PATH"
  else
    chown root:portloom "$CONFIG_PATH"
    chmod 0640 "$CONFIG_PATH"
  fi

  if [[ "$install_env" -eq 1 ]]; then
    install -m 0640 -o root -g portloom "$tmp_env" "${ENV_PATH}.new"
    mv -f "${ENV_PATH}.new" "$ENV_PATH"
    log "已写入面板 token 到 ${ENV_PATH}（0640 root:portloom，不回显）"
  elif [[ -f "$ENV_PATH" ]]; then
    chown root:portloom "$ENV_PATH"
    chmod 0640 "$ENV_PATH"
  fi

  write_unit "${tmp_dir}/portloom.service"
  install -m 0644 -o root -g root "${tmp_dir}/portloom.service" "$UNIT_PATH"

  if [[ "$NO_START" -eq 1 ]]; then
    log "已安装（--no-start：未 enable/启动服务）。"
  else
    systemctl daemon-reload
    systemctl enable portloom >/dev/null 2>&1
    systemctl restart portloom
    sleep 1
    if systemctl is-active --quiet portloom; then
      log "服务已启动: $(systemctl is-active portloom) / $(/usr/local/bin/portloom version 2>/dev/null || echo portloom)"
    else
      warn "服务启动失败，最近日志："
      journalctl -u portloom -n 20 --no-pager >&2 || true
      die "安装完成但服务未处于 active 状态，请检查配置与日志。"
    fi
  fi

  local default_cfg=0
  if [[ "$install_config" -eq 1 && "$used_panel" -eq 0 && -z "$CONFIG_SRC" && -z "$CONFIG_URL" ]]; then
    default_cfg=1
  fi
  if [[ "$default_cfg" -eq 1 ]]; then
    warn "当前使用默认基线配置（0 条规则、不监听端口）。"
    warn "请编辑 ${CONFIG_PATH} 添加 [[rules]]，然后执行："
    warn "  portloom check --config ${CONFIG_PATH} && systemctl restart portloom"
  else
    log "配置: ${CONFIG_PATH}；状态: systemctl status portloom；日志: journalctl -u portloom -f"
  fi
}

main "$@"
