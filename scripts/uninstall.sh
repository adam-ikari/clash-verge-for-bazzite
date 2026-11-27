#!/usr/bin/env bash
# Remove the user-space Clash Verge Rev installation and its privileged service.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

PURGE=0
KEEP_CACHE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --purge-config) PURGE=1; shift ;;
    --keep-cache) KEEP_CACHE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help)
      cat <<'EOF'
用法: uninstall.sh [选项]
  --purge-config  同时删除 ~/.config/clash-verge 等订阅/配置数据
  --keep-cache    保留下载好的 RPM 缓存
  --dry-run       只打印操作
EOF
      exit 0 ;;
    *) die "未知参数: $1" ;;
  esac
done

if pgrep -f 'clash-verge' >/dev/null 2>&1; then
  warn "检测到 Clash Verge 正在运行，建议先退出应用再卸载"
fi

if [[ -e "$UNIT_PATH" || -d "$SERVICE_DIR" ]]; then
  log "移除 TUN 特权服务"
  if [[ $DRY_RUN -eq 1 ]]; then
    "${SCRIPT_DIR}/service.sh" remove --dry-run
  else
    "${SCRIPT_DIR}/service.sh" remove
  fi
fi

if [[ -f "$FILE_LIST" ]]; then
  log "删除桌面集成文件"
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    run rm -f "$f"
  done < "$FILE_LIST"
fi

log "删除应用目录与状态"
run rm -rf "$APP_DIR" "$PREV_DIR" "$STATE_FILE" "$FILE_LIST"
if [[ $KEEP_CACHE -eq 0 ]]; then
  run rm -rf "$CACHE_DIR"
fi
run rmdir "$BASE_DIR" 2>/dev/null || true

if [[ $PURGE -eq 1 ]]; then
  warn "正在删除订阅/配置数据（不可恢复）"
  run rm -rf "${XDG_CONFIG_HOME:-${HOME}/.config}/clash-verge" \
              "${XDG_DATA_HOME:-${HOME}/.local/share}/clash-verge" \
              "${XDG_CONFIG_HOME:-${HOME}/.config}/io.github.clash-verge-rev.clash-verge-rev" \
              "${XDG_DATA_HOME:-${HOME}/.local/share}/io.github.clash-verge-rev.clash-verge-rev"
fi

ok "卸载完成"
