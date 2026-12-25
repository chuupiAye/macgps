#!/bin/sh
# MacGPS (Mac位置修改) one-line installer & in-place upgrader for macOS
# Usage:
#   curl -fsSL 'https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh
#   curl -fsSL 'https://ghfast.top/https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh -s -- --mirror 'https://ghfast.top/'
# Options:
#   --mirror <prefix>   HTTPS GitHub mirror prefix (e.g. https://ghfast.top/)
#   --proxy <url>       HTTP/SOCKS proxy passed to curl (e.g. http://127.0.0.1:7890)
#   --version <tag>     Install a specific release tag (e.g. v1.3 or 1.3)
#   --dest <dir>        Target Applications directory (default: /Applications or ~/Applications)
#   --uninstall         Remove Mac位置修改.app (preserves /var/db/mac-location-preferences-probe/)

set -eu

REPO="chuupiAye/macgps"
BUNDLE_ID="local.movepin.desktop"
APP_NAME="Mac位置修改.app"
BACKUP_DIR="/var/db/mac-location-preferences-probe"

MIRROR="${MACGPS_MIRROR:-}"
PROXY="${MACGPS_PROXY:-}"
VERSION=""
DEST_OVERRIDE=""
UNINSTALL=0

print_usage() {
  cat <<'EOF'
MacGPS (Mac位置修改) one-line installer & upgrader for macOS

Usage:
  curl -fsSL 'https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh
  curl -fsSL 'https://ghfast.top/https://raw.githubusercontent.com/chuupiAye/macgps/main/install.sh' | sh -s -- --mirror 'https://ghfast.top/'

Options:
  --mirror <prefix>   HTTPS GitHub mirror prefix (e.g. https://ghfast.top/)
  --proxy <url>       HTTP/SOCKS proxy passed to curl (e.g. http://127.0.0.1:7890)
  --version <tag>     Install a specific release tag (e.g. v1.3)
  --dest <dir>        Target Applications directory (default: /Applications or ~/Applications)
  --uninstall         Remove Mac位置修改.app (does NOT delete system location backups)
  -h, --help          Show this help message
EOF
}

need_val() {
  if [ "$2" -lt 2 ] || [ -z "${3:-}" ]; then
    echo "Error: option '$1' requires a value." >&2
    exit 1
  fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mirror)
      need_val "$1" "$#" "${2:-}"
      MIRROR="$2"
      shift 2
      ;;
    --mirror=*)
      MIRROR="${1#--mirror=}"
      shift
      ;;
    --proxy)
      need_val "$1" "$#" "${2:-}"
      PROXY="$2"
      shift 2
      ;;
    --proxy=*)
      PROXY="${1#--proxy=}"
      shift
      ;;
    --version)
      need_val "$1" "$#" "${2:-}"
      VERSION="$2"
      shift 2
      ;;
    --version=*)
      VERSION="${1#--version=}"
      shift
      ;;
    --dest)
      need_val "$1" "$#" "${2:-}"
      DEST_OVERRIDE="$2"
      shift 2
      ;;
    --dest=*)
      DEST_OVERRIDE="${1#--dest=}"
      shift
      ;;
    --uninstall)
      UNINSTALL=1
      shift
      ;;
    -h|--help)
      print_usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      print_usage >&2
      exit 1
      ;;
  esac
done

normalize_mirror() {
  m="$(printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  if [ -z "$m" ]; then
    printf ''
    return 0
  fi
  case "$m" in
    *[[:space:]]*|*[\'\"\`\$\;\|\&\<\>\\\(\)\{\}\[\]\?\#\@]*)
      echo "Error: invalid mirror prefix '$m' (contains spaces, credentials, query, or shell metacharacters)." >&2
      return 1
      ;;
  esac
  m_lower="$(printf '%s' "$m" | tr '[:upper:]' '[:lower:]')"
  case "$m_lower" in
    http://*)
      echo "Error: mirror prefix must use https:// (example: https://ghfast.top/)." >&2
      return 1
      ;;
    https://*)
      rest="${m#????????}"
      ;;
    *://*)
      # Distinguish explicit non-HTTPS scheme (e.g. ftp://...) from bare host with pasted tail (e.g. ghfast.top/https://github.com/...)
      before_scheme="${m_lower%%://*}"
      case "$before_scheme" in
        */*|*.*)
          rest="$m"
          ;;
        *)
          echo "Error: unsupported mirror scheme in '$m' (must use https://)." >&2
          return 1
          ;;
      esac
      ;;
    *)
      rest="$m"
      ;;
  esac
  # Strip accidentally pasted GitHub target URL suffix (cut at first occurrence)
  rest="${rest%%[Hh][Tt][Tt][Pp][Ss]://[Gg][Ii][Tt][Hh][Uu][Bb].[Cc][Oo][Mm]*}"
  rest="${rest%%[Hh][Tt][Tt][Pp]://[Gg][Ii][Tt][Hh][Uu][Bb].[Cc][Oo][Mm]*}"
  rest="${rest%%[Hh][Tt][Tt][Pp][Ss]://[Rr][Aa][Ww].[Gg][Ii][Tt][Hh][Uu][Bb][Uu][Ss][Ee][Rr][Cc][Oo][Nn][Tt][Ee][Nn][Tt].[Cc][Oo][Mm]*}"
  rest="${rest%%[Hh][Tt][Tt][Pp]://[Rr][Aa][Ww].[Gg][Ii][Tt][Hh][Uu][Bb][Uu][Ss][Ee][Rr][Cc][Oo][Nn][Tt][Ee][Nn][Tt].[Cc][Oo][Mm]*}"
  rest="${rest%%[Hh][Tt][Tt][Pp][Ss]://[Aa][Pp][Ii].[Gg][Ii][Tt][Hh][Uu][Bb].[Cc][Oo][Mm]*}"
  rest="${rest%%[Hh][Tt][Tt][Pp]://[Aa][Pp][Ii].[Gg][Ii][Tt][Hh][Uu][Bb].[Cc][Oo][Mm]*}"
  m="https://$rest"
  # Validate scheme + host
  if ! printf '%s' "$m" | grep -Eq '^https://[A-Za-z0-9.-]+\.[A-Za-z0-9.-]+(:[0-9]+)?(/.*)?$'; then
    echo "Error: invalid mirror URL '$m' (example: https://ghfast.top/)." >&2
    return 1
  fi
  host="$(printf '%s' "$m" | sed -E 's|^https://([^/:]+).*|\1|' | tr '[:upper:]' '[:lower:]')"
  case "$host" in
    github.com|www.github.com|raw.githubusercontent.com|api.github.com|localhost|*.localhost|127.*|169.254.*|0.0.0.0|*..*|.*|*.)
      echo "Error: disallowed mirror host '$host'. Leave --mirror empty for direct GitHub or use e.g. https://ghfast.top/." >&2
      return 1
      ;;
  esac
  # Collapse trailing slashes to a single '/'
  while :; do
    case "$m" in
      */) m="${m%/}" ;;
      *) break ;;
    esac
  done
  printf '%s/' "$m"
}

validate_proxy() {
  p="$(printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  if [ -z "$p" ]; then
    printf ''
    return 0
  fi
  case "$p" in
    *[[:space:]]*|*[\'\"\`\$\;\|\&\<\>\\]*)
      echo "Error: invalid proxy URL '$p'." >&2
      return 1
      ;;
    http://*|https://*|socks5://*|socks5h://*|socks4://*)
      printf '%s' "$p"
      return 0
      ;;
    *)
      echo "Error: proxy must start with http://, https://, socks5://, socks5h://, or socks4://." >&2
      return 1
      ;;
  esac
}

validate_version() {
  v="$(printf '%s' "$1" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  if [ -z "$v" ]; then
    printf ''
    return 0
  fi
  case "$v" in
    *..*|*/*|*[[:space:]]*)
      echo "Error: invalid release tag '$v'." >&2
      return 1
      ;;
  esac
  if ! printf '%s' "$v" | grep -Eq '^[A-Za-z0-9._+-]+$'; then
    echo "Error: invalid release tag '$v'." >&2
    return 1
  fi
  printf '%s' "$v"
}

MIRROR="$(normalize_mirror "$MIRROR")"
PROXY="$(validate_proxy "$PROXY")"
VERSION="$(validate_version "$VERSION")"

OS="$(uname -s)"
if [ "$OS" != "Darwin" ]; then
  echo "Error: MacGPS is a native macOS application (requires macOS 13 or later)." >&2
  exit 1
fi

if [ "$UNINSTALL" -eq 1 ]; then
  echo "🧹 Uninstalling MacGPS ($APP_NAME)..."
  if [ -d "$BACKUP_DIR" ]; then
    echo "⚠️  Reminder: system location backup directory '$BACKUP_DIR' still exists."
    echo "   If simulated location is currently active, restore it inside MacGPS before uninstalling."
    echo "   This script will NOT remove '$BACKUP_DIR'."
  fi
  pkill -f "$APP_NAME/Contents/MacOS/MacLocation" >/dev/null 2>&1 || true
  for target in "/Applications/$APP_NAME" "$HOME/Applications/$APP_NAME"; do
    if [ -d "$target" ] && [ ! -L "$target" ]; then
      if [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist" 2>/dev/null || true)" = "$BUNDLE_ID" ]; then
        rm -rf "$target"
        echo "✅ Removed: $target"
      fi
    fi
  done
  exit 0
fi

if ! command -v curl >/dev/null 2>&1; then
  echo "❌ curl is required to run this installer." >&2
  exit 1
fi

curl_fetch() {
  if [ -n "$PROXY" ]; then
    curl -fsSL --connect-timeout 10 --max-time 180 -x "$PROXY" "$@"
  else
    curl -fsSL --connect-timeout 10 --max-time 180 "$@"
  fi
}

wrap_url() {
  if [ -z "$MIRROR" ]; then
    printf '%s' "$1"
    return
  fi
  case "$1" in
    "$MIRROR"*) printf '%s' "$1" ;;
    *) printf '%s%s' "$MIRROR" "$1" ;;
  esac
}

extract_api_asset_url() {
  api_file="$1"
  # Pick the first .zip or .dmg release asset on github.com excluding source archives
  grep -Eo '"browser_download_url"[[:space:]]*:[[:space:]]*"https://github\.com/[^"]+"' "$api_file" 2>/dev/null \
    | sed -E 's/^"browser_download_url"[[:space:]]*:[[:space:]]*"([^"]+)"$/\1/' \
    | grep -Ei '\.(zip|dmg)$' \
    | grep -Eiv '(source|src|%E6%BA%90%E7%A0%81|源码)' \
    | head -n 1 || true
}

resolve_latest_release() {
  tag=""
  asset_url=""
  api_file="$TMP_DIR/release.json"

  # Path 1: Direct GitHub Releases API (fastest & richest metadata when direct)
  if [ -z "$MIRROR" ]; then
    if curl_fetch -H "Accept: application/vnd.github+json" -o "$api_file" "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null; then
      tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$api_file" | head -n 1)"
      asset_url="$(extract_api_asset_url "$api_file")"
    fi
  fi

  # Path 2: Mirror-compatible redirect URL & HTML body probe
  if [ -z "$tag" ]; then
    latest_probe="$(wrap_url "https://github.com/$REPO/releases/latest")"
    probe_body="$TMP_DIR/latest.html"
    final_url="$(curl_fetch -o "$probe_body" -w '%{url_effective}' "$latest_probe" 2>/dev/null || true)"
    case "$final_url" in
      *"/releases/tag/"*)
        tag="$(printf '%s' "$final_url" | sed 's|.*/releases/tag/||; s|[/?#].*||')"
        ;;
    esac
    if [ -z "$tag" ] && [ -f "$probe_body" ]; then
      tag="$(grep -Eo '/releases/tag/[A-Za-z0-9._+-]+' "$probe_body" | head -n 1 | sed 's|.*/releases/tag/||')"
    fi
  fi

  # Path 3: Fallback to Direct GitHub API if mirror could not resolve tag metadata
  if [ -z "$tag" ] && [ -n "$MIRROR" ]; then
    if curl_fetch -H "Accept: application/vnd.github+json" -o "$api_file" "https://api.github.com/repos/$REPO/releases/latest" 2>/dev/null; then
      tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$api_file" | head -n 1)"
      asset_url="$(extract_api_asset_url "$api_file")"
    fi
  fi

  RESOLVED_TAG="$tag"
  RESOLVED_ASSET_URL="$asset_url"
}

echo "📍 Installing / upgrading MacGPS ($APP_NAME) for macOS..."
if [ -n "$MIRROR" ]; then
  echo "   Using HTTPS mirror prefix: $MIRROR"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macgps-install.XXXXXX")"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

RESOLVED_TAG=""
RESOLVED_ASSET_URL=""
if [ -z "$VERSION" ]; then
  resolve_latest_release
  VERSION="$(validate_version "$RESOLVED_TAG")"
else
  # Best-effort API lookup for exact asset URL of pinned version
  tag_api="$TMP_DIR/release-tag.json"
  if curl_fetch -H "Accept: application/vnd.github+json" -o "$tag_api" "https://api.github.com/repos/$REPO/releases/tags/$VERSION" 2>/dev/null; then
    RESOLVED_ASSET_URL="$(extract_api_asset_url "$tag_api")"
  fi
fi

if [ -z "$VERSION" ]; then
  echo "❌ Could not resolve the latest GitHub release for $REPO." >&2
  echo "   Tip: try passing --mirror 'https://ghfast.top/' or check https://github.com/$REPO/releases" >&2
  exit 1
fi

echo "📦 Target release: $VERSION"
CLEAN_VER="${VERSION#v}"
CLEAN_VER="${CLEAN_VER#V}"

try_extract_zip() {
  zip_file="$1"
  rm -rf "$TMP_DIR/unzipped"
  mkdir -p "$TMP_DIR/unzipped"
  if ditto -xk "$zip_file" "$TMP_DIR/unzipped" 2>/dev/null; then
    found="$(find "$TMP_DIR/unzipped" -maxdepth 3 -name "$APP_NAME" -type d | head -n 1)"
    if [ -n "$found" ]; then
      APP_SRC="$found"
      return 0
    fi
  fi
  return 1
}

try_extract_dmg() {
  dmg_file="$1"
  mount_pt="$TMP_DIR/mnt"
  mkdir -p "$mount_pt"
  if hdiutil attach "$dmg_file" -mountpoint "$mount_pt" -nobrowse -quiet 2>/dev/null; then
    found="$(find "$mount_pt" -maxdepth 2 -name "$APP_NAME" -type d | head -n 1)"
    if [ -n "$found" ]; then
      rm -rf "$TMP_DIR/$APP_NAME"
      ditto "$found" "$TMP_DIR/$APP_NAME"
      APP_SRC="$TMP_DIR/$APP_NAME"
    fi
    hdiutil detach "$mount_pt" -quiet || true
    if [ -n "$APP_SRC" ]; then
      return 0
    fi
  fi
  return 1
}

APP_SRC=""

# 1. Prefer exact asset URL returned by GitHub Releases API
if [ -n "$RESOLVED_ASSET_URL" ]; then
  dl_u="$(wrap_url "$RESOLVED_ASSET_URL")"
  case "$RESOLVED_ASSET_URL" in
    *.dmg|*.DMG)
      if curl_fetch -o "$TMP_DIR/app.dmg" "$dl_u" 2>/dev/null; then
        echo "💿 Mounting release DMG..."
        try_extract_dmg "$TMP_DIR/app.dmg" || true
      fi
      ;;
    *)
      if curl_fetch -o "$TMP_DIR/app.zip" "$dl_u" 2>/dev/null; then
        echo "📂 Extracting release ZIP..."
        try_extract_zip "$TMP_DIR/app.zip" || true
      fi
      ;;
  esac
fi

# 2. Candidate Universal ZIP URLs (matches Tools/package.sh and standard MacGPS naming)
if [ -z "$APP_SRC" ]; then
  ZIP_CANDIDATES="
https://github.com/$REPO/releases/download/$VERSION/Mac%E4%BD%8D%E7%BD%AE%E4%BF%AE%E6%94%B9-$CLEAN_VER.zip
https://github.com/$REPO/releases/download/$VERSION/Mac%E4%BD%8D%E7%BD%AE%E4%BF%AE%E6%94%B9-$VERSION.zip
https://github.com/$REPO/releases/download/$VERSION/MacGPS-$VERSION-macos-universal.zip
https://github.com/$REPO/releases/download/$VERSION/MacGPS-macos-universal.zip
https://github.com/$REPO/releases/download/$VERSION/MacGPS-$CLEAN_VER.zip
"
  for raw_u in $ZIP_CANDIDATES; do
    dl_u="$(wrap_url "$raw_u")"
    if curl_fetch -o "$TMP_DIR/app.zip" "$dl_u" 2>/dev/null; then
      echo "📂 Extracting macOS ZIP..."
      if try_extract_zip "$TMP_DIR/app.zip"; then
        break
      fi
    fi
  done
fi

# 3. Candidate Universal DMG URLs
if [ -z "$APP_SRC" ]; then
  DMG_CANDIDATES="
https://github.com/$REPO/releases/download/$VERSION/MacGPS-$VERSION-macos-universal.dmg
https://github.com/$REPO/releases/download/$VERSION/MacGPS-macos-universal.dmg
https://github.com/$REPO/releases/download/$VERSION/Mac%E4%BD%8D%E7%BD%AE%E4%BF%AE%E6%94%B9-$CLEAN_VER.dmg
"
  for raw_u in $DMG_CANDIDATES; do
    dl_u="$(wrap_url "$raw_u")"
    if curl_fetch -o "$TMP_DIR/app.dmg" "$dl_u" 2>/dev/null; then
      echo "💿 Mounting macOS DMG..."
      if try_extract_dmg "$TMP_DIR/app.dmg"; then
        break
      fi
    fi
  done
fi

if [ -z "$APP_SRC" ] || [ ! -d "$APP_SRC" ]; then
  echo "❌ Failed to download $APP_NAME for release $VERSION." >&2
  echo "   Tip: try passing --mirror 'https://ghfast.top/' or download manually from https://github.com/$REPO/releases" >&2
  exit 1
fi

# Verify bundle identity & signature integrity before touching the target Applications folder
FOUND_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_SRC/Contents/Info.plist" 2>/dev/null || true)"
if [ "$FOUND_BUNDLE_ID" != "$BUNDLE_ID" ]; then
  echo "❌ Downloaded bundle identifier mismatch ('$FOUND_BUNDLE_ID' != '$BUNDLE_ID'). Aborting." >&2
  exit 1
fi
if ! /usr/bin/codesign --verify --deep --strict --all-architectures -- "$APP_SRC" >/dev/null 2>&1; then
  echo "❌ Downloaded app bundle failed code signature integrity check. Aborting." >&2
  exit 1
fi

if [ -n "$DEST_OVERRIDE" ]; then
  DEST_DIR="$DEST_OVERRIDE"
  mkdir -p "$DEST_DIR"
elif [ ! -d "/Applications/$APP_NAME" ] && [ -d "$HOME/Applications/$APP_NAME" ]; then
  DEST_DIR="$HOME/Applications"
elif [ -w "/Applications" ]; then
  DEST_DIR="/Applications"
else
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi

DEST_APP="$DEST_DIR/$APP_NAME"
if [ -L "$DEST_APP" ]; then
  echo "❌ Refusing to overwrite symbolic link at $DEST_APP." >&2
  exit 1
fi
if [ -d "$DEST_APP" ]; then
  EXISTING_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST_APP/Contents/Info.plist" 2>/dev/null || true)"
  if [ "$EXISTING_ID" != "$BUNDLE_ID" ]; then
    echo "❌ Refusing to replace unrelated bundle at $DEST_APP." >&2
    exit 1
  fi
fi

STAGE_APP="$DEST_DIR/.MacLocation.app.new.$$"
BACKUP_APP="$DEST_DIR/.MacLocation.app.bak.$$"

echo "📲 Staging update into $DEST_DIR..."
rm -rf "$STAGE_APP" "$BACKUP_APP"
ditto "$APP_SRC" "$STAGE_APP"
# Remove Gatekeeper quarantine attribute so ad-hoc signed community builds launch cleanly
xattr -cr "$STAGE_APP" >/dev/null 2>&1 || true

echo "🔄 Stopping previous instance (if running)..."
pkill -f "$APP_NAME/Contents/MacOS/MacLocation" >/dev/null 2>&1 || true
sleep 0.5

if [ -d "$DEST_APP" ]; then
  mv "$DEST_APP" "$BACKUP_APP"
fi
if mv "$STAGE_APP" "$DEST_APP"; then
  rm -rf "$BACKUP_APP"
else
  if [ -d "$BACKUP_APP" ]; then
    mv "$BACKUP_APP" "$DEST_APP" || true
  fi
  rm -rf "$STAGE_APP"
  echo "❌ Failed to move staged app into $DEST_APP." >&2
  exit 1
fi

echo "🎉 Installed MacGPS ($VERSION) to $DEST_APP!"
echo "   Tip: Open it from Applications (or run: open -a \"$DEST_APP\")."
echo "   Note: System location backups under $BACKUP_DIR are untouched."
