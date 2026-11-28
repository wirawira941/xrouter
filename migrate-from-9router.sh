#!/data/data/com.termux/files/usr/bin/bash
# ==============================================================================
# Migrasi konfigurasi + data dari 9router (~/.9router) ke X Router (~/.xrouter)
#
# Yang dipindah:
#   * db/data.sqlite (+ WAL/SHM)  -> provider connections, API keys, combos,
#     provider nodes, proxy pools, settings, usage/riwayat, kv (token terenkripsi)
#   * jwt-secret, machine-id, api-key-secret, auth/cli-secret (kontinuitas)
#
# Kenapa aman:
#   * Validasi API key = lookup string langsung di tabel apiKeys, jadi key lama
#     tetap valid tanpa peduli API_KEY_SECRET.
#   * Token koneksi dienkripsi dengan kunci turunan `machineIdSync()` (sama di
#     perangkat ini) + salt tetap, jadi tetap bisa didekripsi.
#   * xrouter menjalankan migrasi versi + auto-sync schema (CREATE TABLE /
#     ALTER TABLE ADD COLUMN) saat boot, sehingga DB 9router (schemaVersion 1)
#     otomatis naik ke schema xrouter. Backup pre-schema dibuat otomatis.
#
# Pakai:
#   bash migrate-from-9router.sh                 # migrasi penuh
#   bash migrate-from-9router.sh --dry-run       # hanya laporkan, tanpa ubah
#   bash migrate-from-9router.sh --src ~/.9router --dst ~/.xrouter --port 20129
# ==============================================================================
set -euo pipefail

CYAN='\033[0;36m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'; BOLD='\033[1m'
die() { echo -e "${RED}error: $*${NC}" >&2; exit 1; }

SRC_HOME="$HOME/.9router"
DST_HOME="$HOME/.xrouter"
PORT="20129"
DRY_RUN=false
while [[ "$#" -gt 0 ]]; do
  case $1 in
    --src) SRC_HOME="$2"; shift ;;
    --dst) DST_HOME="$2"; shift ;;
    --port) PORT="$2"; shift ;;
    --dry-run) DRY_RUN=true ;;
    -h|--help) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "opsi tidak dikenal: $1" ;;
  esac
  shift
done

unset LD_LIBRARY_PATH
command -v node >/dev/null 2>&1 || die "node tidak ada"

SRC_DB="$SRC_HOME/db/data.sqlite"
DST_DB="$DST_HOME/db/data.sqlite"
[ -f "$SRC_DB" ] || die "DB 9router tidak ditemukan: $SRC_DB"

counts() { # $1 = db path ; prints "table count" lines for shared tables
  node - "$1" <<'JS' 2>/dev/null
import { DatabaseSync } from "node:sqlite";
import fs from "node:fs"; import path from "node:path"; import os from "node:os";
const src = process.argv[2];
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "cnt-"));
for (const s of ["", "-wal", "-shm"]) { const f = src + s; if (fs.existsSync(f)) fs.copyFileSync(f, path.join(dir, "data.sqlite" + s)); }
const db = new DatabaseSync(path.join(dir, "data.sqlite"));
const tables = ["providerConnections","providerNodes","proxyPools","apiKeys","combos","settings","usageHistory","usageDaily","requestDetails","kv"];
for (const t of tables) { let c="-"; try { c = db.prepare(`select count(*) c from "${t}"`).get().c; } catch {} console.log(`${t} ${c}`); }
JS
}

echo -e "${CYAN}${BOLD}9router → X Router migration${NC}"
echo -e "source DB : ${SRC_DB}"
echo -e "target DB : ${DST_DB}"
echo
echo -e "${BOLD}Sumber (9router):${NC}"; counts "$SRC_DB" 2>/dev/null | sed 's/^/  /' || true
echo -e "${BOLD}Target (xrouter, sebelum):${NC}"; [ -f "$DST_DB" ] && counts "$DST_DB" 2>/dev/null | sed 's/^/  /' || echo "  (belum ada)"

if [ "$DRY_RUN" = true ]; then
  echo -e "\n${YELLOW}--dry-run: tidak ada perubahan.${NC}"; exit 0
fi

TS="$(date +%Y%m%d-%H%M%S)"
BK="$DST_HOME/db/backups/pre-9router-$TS"
mkdir -p "$BK"

# 1) hentikan xrouter
if command -v sv >/dev/null 2>&1 && sv status xrouter >/dev/null 2>&1; then
  echo -e "\n${CYAN}→ stop service xrouter${NC}"; sv down xrouter || true; sleep 3
fi

# 2) backup target lama
for suf in "" "-wal" "-shm"; do [ -f "$DST_DB$suf" ] && cp -a "$DST_DB$suf" "$BK/data.sqlite$suf"; done
echo -e "${GREEN}✓ backup target lama → $BK${NC}"

# 3) copy DB 9router (read-only -> aman, 9router tetap jalan)
mkdir -p "$DST_HOME/db"
rm -f "$DST_DB" "$DST_DB-wal" "$DST_DB-shm"
for suf in "" "-wal" "-shm"; do [ -f "$SRC_DB$suf" ] && cp -a "$SRC_DB$suf" "$DST_DB$suf"; done
echo -e "${GREEN}✓ DB 9router disalin ke target${NC}"

# 4) secret untuk kontinuitas (jika ada)
for f in jwt-secret machine-id api-key-secret; do
  [ -f "$SRC_HOME/$f" ] && cp -a "$SRC_HOME/$f" "$DST_HOME/$f" && echo "  + $f"
done
mkdir -p "$DST_HOME/auth"
[ -f "$SRC_HOME/auth/cli-secret" ] && cp -a "$SRC_HOME/auth/cli-secret" "$DST_HOME/auth/cli-secret" && echo "  + auth/cli-secret"

# 5) start xrouter + picu migrasi (query pertama memicu init DB)
if command -v sv >/dev/null 2>&1 && [ -d "$PREFIX/var/service/xrouter" ]; then
  echo -e "${CYAN}→ start service xrouter (migrasi schema berjalan saat boot)${NC}"
  sv up xrouter || true
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 1
    curl -s -o /dev/null "http://127.0.0.1:${PORT}/login" && break || true
  done
  sleep 4
fi

echo
echo -e "${BOLD}Target (xrouter, sesudah):${NC}"; counts "$DST_DB" 2>/dev/null | sed 's/^/  /' || true
echo
echo -e "${GREEN}${BOLD}Selesai.${NC} Dashboard: http://127.0.0.1:${PORT}/dashboard"
echo -e "Rollback bila perlu: hentikan service, lalu pulihkan file dari:"
echo -e "  ${BK}/"
echo -e "Cek log migrasi: grep -E 'migrate|sync' ~/logs/sv/xrouter/current | tail"