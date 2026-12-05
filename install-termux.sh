#!/data/data/com.termux/files/usr/bin/bash
# ==============================================================================
# X Router — Termux / Android installer (prebuilt native bundle)
# https://github.com/wirawira941/xrouter
#
# Alur: GitHub Actions membangun aplikasi dengan SWC native (ubuntu runner),
# lalu merakit layout runtime persis seperti Dockerfile upstream. Script ini
# mengunduh tarball hasil build itu dan menjalankannya di Termux — TIDAK ada
# kompilasi di HP (SWC hanya perlu saat build).
#
# Pakai:
#   bash install-termux.sh                       # unduh build terbaru
#   bash install-termux.sh --port 20129 --dir ~/xrouter-app
#   bash install-termux.sh --from-file ~/xrouter-native.tar.gz   # offline
#
# Opsi: --repo OWNER/REPO  --tag TAG  --port N  --dir PATH  --password PW
#       --no-service  --no-start  --from-file FILE  -y
# ==============================================================================
set -euo pipefail

CYAN='\033[0;36m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'; BOLD='\033[1m'
die() { echo -e "${RED}error: $*${NC}" >&2; exit 1; }

REPO="wirawira941/xrouter"
TAG="termux-latest"
PORT="20129"
APP_DIR="$HOME/xrouter-app"
PASSWORD=""
FROM_FILE=""
DO_SERVICE=true
DO_START=true
NON_INTERACTIVE=false

while [[ "$#" -gt 0 ]]; do
  case $1 in
    --repo) REPO="$2"; shift ;;
    --tag) TAG="$2"; shift ;;
    --port) PORT="$2"; shift ;;
    --dir) APP_DIR="$2"; shift ;;
    --password) PASSWORD="$2"; shift ;;
    --from-file) FROM_FILE="$2"; shift ;;
    --no-service) DO_SERVICE=false ;;
    --no-start) DO_START=false ;;
    --yes|-y) NON_INTERACTIVE=true ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "opsi tidak dikenal: $1" ;;
  esac
  shift
done

# Termux: buang LD_LIBRARY_PATH yang bisa menimpa libc++ sistem (bikin node gagal).
# Harus dilakukan SEBELUM memanggil node, kalau tidak cek versi ikut gagal.
unset LD_LIBRARY_PATH

command -v node >/dev/null 2>&1 || die "node tidak ada. Jalankan: pkg install nodejs"
command -v tar  >/dev/null 2>&1 || die "tar tidak ada."
[ "$(node -p 'process.versions.node.split(".")[0]')" -ge 22 ] || die "butuh Node >= 22 (node:sqlite)"

gh_token() {
  [ -n "${GH_TOKEN:-}" ] && { echo "$GH_TOKEN"; return; }
  [ -n "${GITHUB_TOKEN:-}" ] && { echo "$GITHUB_TOKEN"; return; }
  if [ -f "$HOME/.git-credentials" ]; then
    python3 - "$HOME/.git-credentials" <<'PY' 2>/dev/null || true
import re,sys
for l in open(sys.argv[1]):
    if 'github.com' in l:
        m=re.match(r'https://([^@]+)@github\.com',l.strip())
        if m:
            ui=m.group(1); print(ui.split(':',1)[1] if ':' in ui else ui); break
PY
  fi
}

WORK="$(mktemp -d "${TMPDIR:-$PREFIX/tmp}/xrouter.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TARBALL="$WORK/xrouter-native.tar.gz"

echo -e "${CYAN}${BOLD}X Router → Termux${NC}  (repo: ${REPO}, tag: ${TAG})"

if [ -n "$FROM_FILE" ]; then
  [ -f "$FROM_FILE" ] || die "file tidak ada: $FROM_FILE"
  cp "$FROM_FILE" "$TARBALL"
  echo -e "${GREEN}✓ pakai file lokal: $FROM_FILE${NC}"
else
  URL="https://github.com/${REPO}/releases/download/${TAG}/xrouter-native.tar.gz"
  echo -e "${CYAN}↓ mengunduh ${URL}${NC}"
  if curl -fL --retry 3 --connect-timeout 20 -o "$TARBALL" "$URL"; then
    echo -e "${GREEN}✓ unduhan selesai${NC}"
  else
    TOK="$(gh_token || true)"
    [ -n "$TOK" ] || die "unduhan gagal. Repo private? set GH_TOKEN, atau pakai --from-file."
    echo -e "${YELLOW}fallback: unduh via GitHub API (token)${NC}"
    ASSET_URL="$(curl -fsSL -H "Authorization: Bearer $TOK" \
      "https://api.github.com/repos/${REPO}/releases/tags/${TAG}" \
      | python3 -c 'import sys,json;d=json.load(sys.stdin);print(next(a["url"] for a in d["assets"] if a["name"]=="xrouter-native.tar.gz"))')" \
      || die "release/asset tidak ditemukan"
    curl -fL -H "Authorization: Bearer $TOK" -H "Accept: application/octet-stream" -o "$TARBALL" "$ASSET_URL"
  fi
fi

# verifikasi sha256 bila tersedia di samping file
SHA_FILE="${FROM_FILE:+$FROM_FILE.sha256}"
if [ -n "${SHA_FILE:-}" ] && [ -f "$SHA_FILE" ]; then
  ( cd "$WORK" && sha256sum -c "$SHA_FILE" 2>/dev/null ) || echo -e "${YELLOW}warn: sha256 tidak cocok/diabaikan${NC}"
fi

echo -e "${CYAN}→ mengekstrak ke ${APP_DIR}${NC}"
mkdir -p "$APP_DIR"
tar xzf "$TARBALL" -C "$APP_DIR"
[ -f "$APP_DIR/custom-server.js" ] || die "isi tarball tidak valid (custom-server.js tidak ada)"

# --- .env (jangan timpa kalau sudah ada; simpan data lama) -------------------
if [ ! -f "$APP_DIR/.env" ]; then
  gen() { openssl rand -hex "${1:-16}" 2>/dev/null || node -e "console.log(require('crypto').randomBytes(${1:-16}).toString('hex'))"; }
  PASSWORD="${PASSWORD:-$(gen 8)}"
  cat > "$APP_DIR/.env" <<EOF
# X Router — Termux (generated $(date -u +"%Y-%m-%dT%H:%M:%SZ"))
JWT_SECRET=$(gen 32)
INITIAL_PASSWORD=${PASSWORD}
API_KEY_SECRET=$(gen 16)
MACHINE_ID_SALT=$(gen 16)

PORT=${PORT}
HOSTNAME=0.0.0.0
NODE_ENV=production
DATA_DIR=${HOME}/.xrouter
ENABLE_REQUEST_LOGS=false
OBSERVABILITY_ENABLED=false
AUTH_COOKIE_SECURE=false
REQUIRE_API_KEY=false

BASE_URL=http://localhost:${PORT}
NEXT_PUBLIC_BASE_URL=http://localhost:${PORT}
CLOUD_URL=https://xrouter.com
NEXT_PUBLIC_CLOUD_URL=https://xrouter.com
EOF
  chmod 600 "$APP_DIR/.env"
  echo -e "${GREEN}✓ .env dibuat. Password dashboard: ${BOLD}${PASSWORD}${NC}"
else
  echo -e "${GREEN}✓ .env sudah ada (tidak ditimpa)${NC}"
fi
mkdir -p "$HOME/.xrouter"

# --- service runit (termux-services) -----------------------------------------
if [ "$DO_SERVICE" = true ]; then
  if command -v sv >/dev/null 2>&1 && [ -d "$PREFIX/var/service" ]; then
    XROUTER_SVDIR="$PREFIX/var/service/xrouter"
    echo -e "${CYAN}→ memasang service 'xrouter'${NC}"
    mkdir -p "$XROUTER_SVDIR/log"

    cat > "$XROUTER_SVDIR/run" <<RUN
#!/data/data/com.termux/files/usr/bin/sh
# X Router (runit). Dashboard: http://127.0.0.1:${PORT}/dashboard
# Kelola: sv up|down|restart|status xrouter
wake-lock-once 2>/dev/null
cd "${APP_DIR}" || exit 1
unset LD_LIBRARY_PATH
export NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 HOSTNAME=0.0.0.0
export PORT="\${XROUTER_PORT:-${PORT}}"
exec node --expose-gc --max-old-space-size=512 custom-server.js --port "\$PORT"
RUN

    cat > "$XROUTER_SVDIR/log/run" <<'RUNLOG'
#!/data/data/com.termux/files/usr/bin/sh
mkdir -p "$HOME/logs/sv/xrouter"
exec svlogd -tt "$HOME/logs/sv/xrouter"
RUNLOG

    chmod +x "$XROUTER_SVDIR/run" "$XROUTER_SVDIR/log/run"
    [ "$DO_START" = true ] && { sv up xrouter 2>/dev/null || true; sleep 2; sv status xrouter 2>&1 | head -2 || true; }
  else
    echo -e "${YELLOW}lewati service: termux-services/runit belum ada (pkg install termux-services)${NC}"
  fi
fi

echo -e "\n${GREEN}${BOLD}Selesai 🎉${NC}"
echo -e "Dashboard : ${BOLD}http://127.0.0.1:${PORT}/dashboard${NC}"
echo -e "API base  : ${BOLD}http://127.0.0.1:${PORT}/v1${NC}"
echo -e "App dir   : ${APP_DIR}"
echo -e "Data dir  : ${HOME}/.xrouter"
if [ "$DO_SERVICE" = true ] && [ "$DO_START" = true ]; then
  echo -e "Log       : tail -f ~/logs/sv/xrouter/current"
else
  echo -e "Jalankan manual:"
  echo -e "  cd ${APP_DIR} && unset LD_LIBRARY_PATH && node --expose-gc --max-old-space-size=512 custom-server.js"
fi