#!/usr/bin/env bash
# Install or upgrade Clash Verge Rev on Bazzite without rpm-ostree layering.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

CHANNEL=""
FORCE=0
AUTOSTART=0
WITH_SERVICE=1

usage() {
  cat <<EOF
用法: install.sh [选项]
  --channel stable|dev  发布渠道（默认: 沿用已安装渠道，否则 stable）
  --force               即使版本相同也重新安装
  --autostart           同时安装登录自启项
  --no-service          不安装 TUN 所需的特权服务
  --offline             只用本地缓存，不访问网络
  --dry-run             只打印将要执行的操作
  -h, --help            显示帮助
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel) CHANNEL="${2:?--channel 需要一个参数}"; shift 2 ;;
    --force) FORCE=1; shift ;;
    --autostart) AUTOSTART=1; shift ;;
    --no-service) WITH_SERVICE=0; shift ;;
    --offline) OFFLINE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "未知参数: $1 (使用 --help)" ;;
  esac
done

check_runtime
check_tun_driver || warn "TUN 驱动检查未通过；安装会继续，但 TUN 模式可能不可用"
load_state
CHANNEL="${CHANNEL:-stable}"

log "渠道: ${CHANNEL}  架构: $(map_arch)"
read -r VERSION SHA URL TAG < <(pick_asset "$CHANNEL")
log "目标版本: ${VERSION} (tag: ${TAG})"

if [[ -n "$INSTALLED_VERSION" && "$VERSION" == "$INSTALLED_VERSION" && $FORCE -eq 0 ]]; then
  ok "已安装相同版本 ${VERSION}，无需更新（如需重装请加 --force）"
  exit 0
fi

RPM="$(fetch_rpm "$VERSION" "$SHA" "$URL")"
STAGE="${BASE_DIR}/stage.$$"
cleanup() { [[ $DRY_RUN -eq 1 ]] || rm -rf "$STAGE"; }
trap cleanup EXIT

log "解包到临时目录"
extract_rpm "$RPM" "$STAGE"

BIN="$(find "$STAGE" -type f -name clash-verge -print -quit 2>/dev/null || true)"
SOURCE_DESKTOP="$(find "$STAGE" -type f -name '*.desktop' -print -quit 2>/dev/null || true)"
if [[ $DRY_RUN -eq 1 ]]; then
  BIN="${BIN:-${APP_DIR}/usr/bin/clash-verge}"
  SOURCE_DESKTOP="${SOURCE_DESKTOP:-${APP_DIR}/usr/share/applications/clash-verge.desktop}"
else
  [[ -n "$BIN" ]] || die "RPM 中找不到主程序 clash-verge"
  [[ -n "$SOURCE_DESKTOP" ]] || die "RPM 中找不到 .desktop 文件"
fi

# --- swap application directory -------------------------------------------
if [[ $DRY_RUN -eq 1 ]]; then
  printf '\033[1;35m[dry-run]\033[0m swap %s -> %s\n' "$STAGE" "$APP_DIR"
else
  mkdir -p "$BASE_DIR"
  if [[ -d "$APP_DIR" ]]; then
    rm -rf "$PREV_DIR"
    mv "$APP_DIR" "$PREV_DIR"
  fi
  mv "$STAGE" "$APP_DIR"
  trap - EXIT
fi

# Paths were computed inside the staging dir; remap them to the final app dir.
BIN="${BIN//"$STAGE"/$APP_DIR}"
SOURCE_DESKTOP="${SOURCE_DESKTOP//"$STAGE"/$APP_DIR}"

# --- desktop integration ---------------------------------------------------
reset_file_list
run mkdir -p "$(dirname "$DESKTOP_FILE")"
if [[ $DRY_RUN -eq 1 ]]; then
  printf '\033[1;35m[dry-run]\033[0m install desktop file %s\n' "$DESKTOP_FILE"
else
  python3 - "$SOURCE_DESKTOP" "$DESKTOP_FILE" "$BIN" <<'PY'
import sys, pathlib
src, dst, bin_path = map(pathlib.Path, sys.argv[1:4])
text = src.read_text(encoding="utf-8")
lines = []
for line in text.splitlines():
    if line.startswith("Categories="):
        # Upstream ships Categories=Development; users expect it under Internet.
        lines.append("Categories=Network;")
    elif line.startswith("Exec=") or line.startswith("TryExec="):
        key, _, rest = line.partition("=")
        args = "" if key == "TryExec" else (" " + rest.split(None, 1)[1] if len(rest.split(None, 1)) > 1 else "")
        lines.append(f"{key}={bin_path}{args}")
    else:
        lines.append(line)
dst.parent.mkdir(parents=True, exist_ok=True)
dst.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY
  chmod 0644 "$DESKTOP_FILE"
fi
register_file "$DESKTOP_FILE"

for icon in $(find "$APP_DIR/usr/share/icons/hicolor" -type f -path '*/apps/*' 2>/dev/null || true); do
  size="${icon#*/hicolor/}"; size="${size%%/*}"
  target="${XDG_DATA_HOME:-${HOME}/.local/share}/icons/hicolor/${size}/apps/$(basename "$icon")"
  run mkdir -p "$(dirname "$target")"
  if [[ $DRY_RUN -eq 0 ]]; then cp -a "$icon" "$target"; chmod 0644 "$target"; fi
  register_file "$target"
done

if [[ $AUTOSTART -eq 1 ]]; then
  run mkdir -p "$(dirname "$AUTOSTART_FILE")"
  if [[ $DRY_RUN -eq 0 ]]; then cp "$DESKTOP_FILE" "$AUTOSTART_FILE"; fi
  register_file "$AUTOSTART_FILE"
fi

write_state "$CHANNEL" "$VERSION" "$SHA"

# --- privileged service for TUN mode --------------------------------------
SERVICE_RC=0
if [[ $WITH_SERVICE -eq 1 ]]; then
  log "安装/刷新 TUN 特权服务"
  if [[ $DRY_RUN -eq 1 ]]; then
    "${SCRIPT_DIR}/service.sh" install --dry-run || SERVICE_RC=$?
  else
    "${SCRIPT_DIR}/service.sh" install || SERVICE_RC=$?
  fi
fi

ok "安装完成: ${VERSION}"
cat <<EOF

下一步:
  1. 从应用菜单启动 Clash Verge（或运行: $APP_DIR/usr/bin/clash-verge）
  2. 关闭应用内的自动更新（本方案由脚本管理升级）
  3. 导入订阅，确认设置页显示“服务模式”已启用
  4. 开启 TUN 模式，并检查路由: ip route | grep -i tun
  5. 需要更新时运行: scripts/update.sh --channel ${CHANNEL}
EOF
exit "$SERVICE_RC"
