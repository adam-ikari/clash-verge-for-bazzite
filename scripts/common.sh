#!/usr/bin/env bash
# Shared helpers for the clash-verge-for-bazzite scripts.
# Sourced by install.sh / update.sh / uninstall.sh / service.sh — do not execute directly.

set -euo pipefail

REPO="clash-verge-rev/clash-verge-rev"
API_STABLE="https://api.github.com/repos/${REPO}/releases/latest"
API_DEV="https://api.github.com/repos/${REPO}/releases/tags/autobuild"

BASE_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/clash-verge-bazzite"
APP_DIR="${BASE_DIR}/app"
PREV_DIR="${BASE_DIR}/app.prev"
CACHE_DIR="${BASE_DIR}/cache"
STATE_FILE="${BASE_DIR}/state.env"
FILE_LIST="${BASE_DIR}/installed-files.txt"
DESKTOP_FILE="${XDG_DATA_HOME:-${HOME}/.local/share}/applications/clash-verge.desktop"
AUTOSTART_FILE="${XDG_CONFIG_HOME:-${HOME}/.config}/autostart/clash-verge.desktop"
UNIT_NAME="clash-verge-service.service"
UNIT_PATH="/etc/systemd/system/${UNIT_NAME}"
SERVICE_DIR="/var/lib/clash-verge-service"

DRY_RUN="${DRY_RUN:-0}"
OFFLINE="${OFFLINE:-0}"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m OK \033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m警告\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m错误\033[0m %s\n' "$*" >&2; exit 1; }

run() {
  # Run a command unless DRY_RUN is set. Commands that only read state are
  # called directly and are not routed through this helper.
  if [[ $DRY_RUN -eq 1 ]]; then
    { printf '\033[1;35m[dry-run]\033[0m'; printf ' %q' "$@"; printf '\n'; } >&2
    return 0
  fi
  "$@"
}

sudo_run() {
  if [[ $DRY_RUN -eq 1 ]]; then
    { printf '\033[1;35m[dry-run] sudo\033[0m'; printf ' %q' "$@"; printf '\n'; } >&2
    return 0
  fi
  sudo "$@"
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "缺少命令: $1"
}

check_runtime() {
  local missing=0
  for c in curl python3 rpm2cpio cpio sha256sum; do
    if ! command -v "$c" >/dev/null 2>&1; then
      warn "缺少命令: $c"
      missing=1
    fi
  done
  [[ $missing -eq 0 ]] || die "请先补齐上述命令后重试"
  if ! command -v sudo >/dev/null 2>&1; then
    die "需要 sudo 来安装特权服务（TUN 模式）"
  fi
  if ! [[ -d /etc/ostree || -e /run/ostree-booted ]]; then
    warn "当前系统看起来不是 ostree/immutable 发行版；本方案主要针对 Bazzite"
  fi
}

# TUN needs the kernel's tun.ko and /dev/net/tun. On Bazzite these come from
# the rpm-ostree base image kernel, so they are updated by system upgrades.
check_tun_driver() {
  local healthy=1
  if command -v modinfo >/dev/null 2>&1; then
    if ! modinfo tun >/dev/null 2>&1; then
      warn "当前内核没有 tun 模块；请运行 rpm-ostree upgrade 并重启后再启用 TUN"
      healthy=0
    fi
  else
    warn "找不到 modinfo，无法检查 tun 驱动"
  fi
  if [[ ! -c /dev/net/tun ]]; then
    warn "/dev/net/tun 不存在；可尝试 sudo modprobe tun，或升级系统并重启"
    healthy=0
  fi
  [[ $healthy -eq 1 ]]
}

map_arch() {
  case "$(uname -m)" in
    x86_64|amd64)   printf 'x86_64' ;;
    aarch64|arm64)  printf 'aarch64' ;;
    armv7l|armhf)   printf 'armhfp' ;;
    *) die "不支持的架构: $(uname -m)" ;;
  esac
}

api_url() {
  case "$1" in
    stable) printf '%s' "$API_STABLE" ;;
    dev)    printf '%s' "$API_DEV" ;;
    *) die "未知渠道: $1（应为 stable 或 dev）" ;;
  esac
}

# Fetch (or reuse) the release JSON and pick the RPM asset for this machine.
# Prints tab-separated: version<TAB>sha256<TAB>download_url<TAB>tag
pick_asset() {
  local channel="$1" arch json_file
  arch="$(map_arch)"
  json_file="${CACHE_DIR}/release-${channel}.json"

  if [[ $OFFLINE -eq 1 ]]; then
    [[ -s "$json_file" ]] || die "离线模式没有缓存的 release JSON: $json_file"
  else
    run mkdir -p "$CACHE_DIR"
    if [[ $DRY_RUN -eq 1 ]]; then
      printf '\033[1;35m[dry-run]\033[0m curl -fsSL %s > %s\n' "$(api_url "$channel")" "$json_file"
      printf '0.0.0-dryrun\tdryrun\t%s\t%s\n' "$(api_url "$channel")" "${channel}"
      return 0
    fi
    local -a headers=(-H 'Accept: application/vnd.github+json')
    if [[ -n "${GITHUB_TOKEN:-}" ]]; then
      headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    fi
    if curl -fsSL --retry 3 --connect-timeout 20 "${headers[@]}" \
        "$(api_url "$channel")" -o "${json_file}.tmp"; then
      mv "${json_file}.tmp" "$json_file"
    elif [[ -s "$json_file" ]]; then
      warn "GitHub API 请求失败（可能触发匿名限流），改用缓存元数据: $json_file"
      rm -f "${json_file}.tmp"
    else
      rm -f "${json_file}.tmp"
      die "获取 GitHub Release 元数据失败，请检查网络/代理或设置 GITHUB_TOKEN"
    fi
  fi

  # Use the GitHub *API* asset URL rather than browser_download_url: some
  # networks block github.com/objects but allow api.github.com. The API endpoint
  # 302s to the same CDN and is authenticated by the same TLS chain.
  python3 - "$json_file" "$arch" "$REPO" <<'PY'
import json, sys
path, arch, repo = sys.argv[1:4]
with open(path, encoding="utf-8") as f:
    rel = json.load(f)
suffix = "-1." + arch + ".rpm"
assets = [a for a in rel.get("assets", [])
          if a["name"].startswith("Clash.Verge") and a["name"].endswith(suffix)]
if not assets:
    sys.exit("未在 Release 中找到匹配 %s 的 RPM 资产" % suffix)
a = assets[0]
name = a["name"]
version = name[len("Clash.Verge-"):-len(suffix)]
digest = a.get("digest", "")
if not digest.startswith("sha256:"):
    sys.exit("资产缺少 sha256 摘要: " + name)
asset_url = "https://api.github.com/repos/%s/releases/assets/%s" % (repo, a["id"])
print("\t".join([version, digest[7:], asset_url, rel.get("tag_name", "")]))
PY
}

# Download + verify an asset. Echoes ONLY the cached RPM path on stdout;
# all diagnostics go to stderr so callers can safely capture it.
fetch_rpm() {
  local version="$1" sha="$2" url="$3" name rpm_path tmp_path actual
  name="Clash.Verge-${version}-1.$(map_arch).rpm"
  rpm_path="${CACHE_DIR}/${name}"
  tmp_path="${rpm_path}.part"

  if [[ $DRY_RUN -eq 1 && ! -s "$rpm_path" ]]; then
    { printf '\033[1;35m[dry-run]\033[0m 跳过下载 %s\n' "$name"; } >&2
    printf '%s' "$rpm_path"
    return 0
  fi

  if [[ -s "$rpm_path" ]]; then
    actual="$(sha256sum "$rpm_path" | awk '{print $1}')"
    if [[ "$actual" == "$sha" ]]; then
      ok "使用已校验的缓存: $rpm_path" >&2
      printf '%s' "$rpm_path"
      return 0
    fi
    if [[ $OFFLINE -eq 1 ]]; then
      die "离线缓存的 RPM 校验失败: $rpm_path（期望 $sha，实际 $actual）"
    fi
    warn "缓存校验失败，重新下载: $rpm_path" >&2
  fi

  if [[ $OFFLINE -eq 1 ]]; then
    die "离线模式没有可用的 RPM 缓存: $rpm_path"
  fi

  log "下载 $name (~100 MB，经 GitHub API 资产接口)" >&2
  local -a dl_headers=(-H 'Accept: application/octet-stream')
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    dl_headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
  fi
  run curl -fL --retry 3 --connect-timeout 30 --max-time 900 \
    "${dl_headers[@]}" -o "$tmp_path" "$url" \
    || die "下载失败: $url"

  if [[ $DRY_RUN -eq 0 ]]; then
    actual="$(sha256sum "$tmp_path" | awk '{print $1}')"
    [[ "$actual" == "$sha" ]] || die "SHA256 校验失败（期望 $sha，实际 $actual）"
    mv "$tmp_path" "$rpm_path"
    ok "SHA256 校验通过" >&2
  fi
  printf '%s' "$rpm_path"
}

extract_rpm() {
  local rpm="$1" dest="$2"
  run mkdir -p "$dest"
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '\033[1;35m[dry-run]\033[0m rpm2cpio %s | cpio -idm --quiet (cwd=%s)\n' "$rpm" "$dest"
    return 0
  fi
  ( cd "$dest" && rpm2cpio "$rpm" | cpio -idm --quiet ) || die "RPM 解包失败: $rpm"
}

find_in_app() {
  local name="$1" root="${2:-$APP_DIR}" found
  found="$(find "$root" -type f -name "$name" -print -quit 2>/dev/null || true)"
  [[ -n "$found" ]] || die "在 $root 中找不到 $name"
  printf '%s' "$found"
}

load_state() {
  local arg_channel="${CHANNEL:-}"
  CHANNEL=""; INSTALLED_VERSION=""; ASSET_SHA=""
  if [[ -f "$STATE_FILE" ]]; then
    # shellcheck disable=SC1090
    source "$STATE_FILE"
  fi
  # Command-line choices take precedence over the remembered channel.
  if [[ -n "$arg_channel" ]]; then CHANNEL="$arg_channel"; fi
}

write_state() {
  local channel="$1" version="$2" sha="$3"
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '\033[1;35m[dry-run]\033[0m write state channel=%s version=%s\n' "$channel" "$version"
    return 0
  fi
  mkdir -p "$BASE_DIR"
  cat > "$STATE_FILE" <<EOF
# clash-verge-for-bazzite state (generated)
CHANNEL="$channel"
VERSION="$version"
ASSET_SHA="$sha"
INSTALLED_AT="$(date -Is)"
EOF
}

# Register a file we created so uninstall.sh can remove exactly those files.
register_file() {
  local path="$1"
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '\033[1;35m[dry-run]\033[0m register %s\n' "$path"
    return 0
  fi
  mkdir -p "$BASE_DIR"
  printf '%s\n' "$path" >> "$FILE_LIST"
}

reset_file_list() {
  if [[ $DRY_RUN -eq 1 ]]; then
    printf '\033[1;35m[dry-run]\033[0m reset installed-files list\n'
    return 0
  fi
  mkdir -p "$BASE_DIR"
  : > "$FILE_LIST"
}
