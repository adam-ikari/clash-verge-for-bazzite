#!/usr/bin/env bash
# Check for or install a newer Clash Verge Rev release on the same channel.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

CHECK_ONLY=0
CHANNEL_ARG=""
ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --check) CHECK_ONLY=1; shift ;;
    --channel) CHANNEL_ARG="${2:?--channel 需要一个参数}"; shift 2 ;;
    -h|--help)
      cat <<'EOF'
用法: update.sh [--check] [--channel stable|dev] [install.sh 的选项]
  --check   只比较本地版本与发布渠道最新版本，不安装
其余参数（如 --dry-run、--offline）会转发给 install.sh
EOF
      exit 0 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done

load_state
CHANNEL="${CHANNEL_ARG:-${CHANNEL:-stable}}"

if [[ $CHECK_ONLY -eq 1 ]]; then
  need_cmd curl
  read -r NEW SHA URL TAG < <(pick_asset "$CHANNEL")
  printf '渠道: %s\n当前: %s\n最新: %s\n' "$CHANNEL" "${INSTALLED_VERSION:-未安装}" "$NEW"
  if [[ "$NEW" == "$INSTALLED_VERSION" ]]; then
    ok "已是最新版本"
  else
    log "发现新版本，可运行: scripts/update.sh --channel $CHANNEL"
  fi
  exit 0
fi

if [[ -n "$CHANNEL_ARG" ]]; then
  ARGS=(--channel "$CHANNEL_ARG" "${ARGS[@]}")
fi
exec "${SCRIPT_DIR}/install.sh" "${ARGS[@]}"
