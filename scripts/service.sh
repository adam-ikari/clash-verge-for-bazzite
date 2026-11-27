#!/usr/bin/env bash
# Manage the privileged systemd helper required by Clash Verge Rev TUN mode.
# Mirrors upstream clash-verge-service-ipc's install layout, but uses files
# extracted from the same release RPM (important for the dev/autobuild channel).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UNIT_TEMPLATE="$(cd "$SCRIPT_DIR/.." && pwd)/systemd/clash-verge-service.service"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

BIN_DIR="${SERVICE_DIR}/bin"
CORES_DIR="${SERVICE_DIR}/cores"
SOCKET_DIR="/run/clash-verge-service"
SOCKET="${SOCKET_DIR}/service.sock"
TUN_MODULE_CONF="/etc/modules-load.d/clash-verge-tun.conf"

ACTION=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    install|status|remove|restart) ACTION="$1"; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help)
      cat <<'EOF'
用法: service.sh {install|status|remove|restart} [--dry-run]
  install   安装/刷新 TUN 特权服务与已批准的 mihomo 内核（需要 sudo）
  status    查看服务、IPC 套接字和内核状态
  restart   重启服务（升级后使用）
  remove    停止并删除服务、单元文件与 SELinux 规则
EOF
      exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done
[[ -n "$ACTION" ]] || die "请指定子命令: install|status|remove|restart"

current_group() {
  local user="${SUDO_USER:-}"
  if [[ -n "$user" && "$user" != "root" ]]; then
    id -gn "$user"
  else
    id -gn
  fi
}

current_gid() {
  local user="${SUDO_USER:-}"
  if [[ -n "$user" && "$user" != "root" ]]; then
    id -g "$user"
  else
    id -g
  fi
}

selinux_active() {
  command -v semanage >/dev/null 2>&1 &&
    command -v restorecon >/dev/null 2>&1 &&
    [[ "$(getenforce 2>/dev/null || echo Disabled)" != "Disabled" ]]
}

cmd_install() {
  local service_src cores=() group_name gid dst rendered core
  need_cmd sudo

  group_name="$(current_group)"
  gid="$(current_gid)"

  # The tun.ko module and /dev/net/tun belong to the base-image kernel on
  # Bazzite. They are updated by `rpm-ostree upgrade` + reboot, never by us.
  if ! modinfo tun >/dev/null 2>&1; then
    die "当前内核缺少 tun 模块：请运行 rpm-ostree upgrade 并重启后再启用 TUN"
  fi
  local mod_conf_tmp
  mod_conf_tmp="$(mktemp)"
  printf 'tun\n' > "$mod_conf_tmp"
  log "确保 tun 模块开机加载 ($TUN_MODULE_CONF)"
  sudo_run install -o root -g root -m 0644 "$mod_conf_tmp" "$TUN_MODULE_CONF"
  rm -f "$mod_conf_tmp"
  sudo_run modprobe tun
  if [[ $DRY_RUN -eq 0 && ! -c /dev/net/tun ]]; then
    die "/dev/net/tun 不存在；请重启进入已更新内核后重试"
  fi

  if [[ $DRY_RUN -eq 1 && ! -d "$APP_DIR" ]]; then
    service_src="<new-app>/clash-verge-service"
    cores=("<new-app>/verge-mihomo")
  else
    service_src="$(find_in_app clash-verge-service)"
    while IFS= read -r core; do cores+=("$core"); done < <(
      find "$APP_DIR" -type f \( -name verge-mihomo -o -name verge-mihomo-alpha \) -print 2>/dev/null | sort -u
    )
    [[ ${#cores[@]} -gt 0 ]] || die "在 $APP_DIR 中找不到 verge-mihomo 内核"
  fi

  log "准备目录 (root 所有，禁止组/其他人写)"
  sudo_run install -d -o root -g root -m 0755 "$SERVICE_DIR" "$BIN_DIR" "$CORES_DIR"

  log "安装服务二进制: ${BIN_DIR}/clash-verge-service"
  sudo_run install -o root -g root -m 0550 "$service_src" "${BIN_DIR}/clash-verge-service"

  log "安装已批准的内核到 ${CORES_DIR}/"
  for core in "${cores[@]}"; do
    dst="${CORES_DIR}/$(basename "$core")"
    sudo_run install -o root -g "$gid" -m 0550 "$core" "$dst"
  done

  # Bazzite has SELinux enforcing. The RPM's post-install script normally
  # adds these fcontext rules; we extracted the RPM instead of installing it.
  if selinux_active; then
    log "修复 SELinux 标签 (bin_t)"
    sudo_run semanage fcontext -a -t bin_t "${BIN_DIR}(/.*)?" 2>/dev/null ||
      sudo_run semanage fcontext -m -t bin_t "${BIN_DIR}(/.*)?" 2>/dev/null || true
    sudo_run semanage fcontext -a -t bin_t "${CORES_DIR}(/.*)?" 2>/dev/null ||
      sudo_run semanage fcontext -m -t bin_t "${CORES_DIR}(/.*)?" 2>/dev/null || true
    sudo_run restorecon -RF "$SERVICE_DIR"
  else
    warn "未检测到启用中的 SELinux/semanage，跳过 fcontext 设置"
  fi

  rendered="$(mktemp)"
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '\033[1;35m[dry-run]\033[0m 生成 unit: Group=%s -> %s\n' "$group_name" "$UNIT_PATH"
    rm -f "$rendered"
  else
    sed "s|@SERVICE_GROUP@|${group_name}|g" "$UNIT_TEMPLATE" > "$rendered"
    sudo_run install -o root -g root -m 0644 "$rendered" "$UNIT_PATH"
    rm -f "$rendered"
    sudo_run systemctl daemon-reload
    sudo_run systemctl enable --now "$UNIT_NAME"
    sudo_run systemctl restart "$UNIT_NAME"

    for _ in {1..20}; do
      [[ -S "$SOCKET" ]] && break
      sleep 0.5
    done
    if [[ -S "$SOCKET" ]]; then
      ok "IPC 套接字已就绪: $SOCKET"
    else
      warn "服务已启动，但 $SOCKET 尚未出现；请运行: bash scripts/service.sh status"
    fi
  fi

  ok "特权服务已安装；在应用设置页确认显示“服务模式”后再开启 TUN"
}

cmd_status() {
  echo "== unit LoadState =="
  systemctl show --property=LoadState --value "$UNIT_NAME" || true
  echo "== service status =="
  systemctl status "$UNIT_NAME" --no-pager -l || true
  echo "== IPC / binaries / cores =="
  ls -ld "$SOCKET_DIR" 2>/dev/null || true
  ls -l "$SOCKET" "${BIN_DIR}/clash-verge-service" 2>/dev/null || true
  ls -l "$CORES_DIR" 2>/dev/null || true
  if [[ ! -r "$SERVICE_DIR" ]]; then
    echo "(服务目录仅 root 可读；如需查看文件: sudo ls -lR $SERVICE_DIR)"
  fi
  echo "== TUN kernel driver =="
  printf 'kernel: %s\n' "$(uname -r)"
  modinfo tun 2>/dev/null | grep -E '^(filename|version):' || echo "modinfo tun: 未找到"
  lsmod 2>/dev/null | grep -i '^tun' || echo "tun 模块未加载"
  ls -l /dev/net/tun 2>/dev/null || echo "/dev/net/tun 不存在"
}

cmd_remove() {
  need_cmd sudo
  if [[ -f "$UNIT_PATH" ]]; then
    sudo_run systemctl disable --now "$UNIT_NAME" || true
    sudo_run rm -f "$UNIT_PATH"
    sudo_run systemctl daemon-reload
  fi
  if selinux_active; then
    sudo_run semanage fcontext -d "${BIN_DIR}(/.*)?" 2>/dev/null || true
    sudo_run semanage fcontext -d "${CORES_DIR}(/.*)?" 2>/dev/null || true
  fi
  sudo_run rm -rf "$SERVICE_DIR"
  sudo_run rm -f "$TUN_MODULE_CONF"
  ok "特权服务已移除（tun 内核模块属于系统内核，未改动）"
}

case "$ACTION" in
  install) cmd_install ;;
  status)  cmd_status ;;
  restart) sudo_run systemctl restart "$UNIT_NAME" ;;
  remove)  cmd_remove ;;
esac
