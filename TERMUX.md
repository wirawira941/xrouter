# X Router di Termux (Android)

Menjalankan [xrouter](https://github.com/johsua092-ui/xrouter) di Termux. Karena
project ini adalah aplikasi **Next.js yang butuh compiler SWC native saat build**
(binary glibc yang tidak ada untuk Android/bionic), build dilakukan di
**GitHub Actions** (native, cepat) lalu hasilnya dijalankan apa adanya di HP.

> SWC hanya dipakai saat *build*. Runtime tidak membutuhkannya, jadi artifact
> hasil CI bisa jalan di Termux tanpa kompilasi.

## Kenapa begini?

| Masalah di Termux/Android | Penanganan |
| --- | --- |
| `@next/swc` native hanya untuk glibc/musl, tidak untuk bionic | Build di runner Ubuntu (SWC native), Termux hanya menjalankan output |
| Build wasm SWC sangat lambat & sempat `EPIPE` di worker | `workerThreads: true` saat platform `android` (lihat `next.config.mjs`) dan build dipindah ke CI |
| `better-sqlite3` tidak punya prebuilt aarch64-android | Driver DB otomatis pakai **`node:sqlite`** bawaan (Node ≥ 22.5); app juga skip `better-sqlite3` di Node ≥ 24 |
| `sharp` native tidak jalan di bionic | Hanya dipakai di route claim voucher (`antiAbuseEngine`); endpoint lain normal |
| `LD_LIBRARY_PATH` dari tool lain menimpa `libc++_shared.so` sistem → `node` gagal | Semua perintah & service runit menjalankan `unset LD_LIBRARY_PATH` |

## Build (otomatis di GitHub Actions)

Workflow: `.github/workflows/termux-build.yml`

* Trigger: push ke `main` (atau manual `workflow_dispatch`).
* Runner: `ubuntu-latest`, Node 22, `npm install --ignore-scripts`, `npm run build` (SWC native).
* Merakit layout runtime seperti `Dockerfile` upstream: isi `.next/standalone`
  di root + `public`, `.next/static`, `custom-server.js`, `scripts/`, `src/`,
  `open-sse/`, plus beberapa `node_modules` yang tak ter-trace.
* Output: `xrouter-native.tar.gz` (+ `.sha256`) sebagai artifact dan asset di
  release bergulir **`termux-latest`**.

## Install di Termux

Sekali jalan:

```bash
curl -fsSL https://raw.githubusercontent.com/wirawira941/xrouter/main/install-termux.sh | bash
```

Atau dari repo:

```bash
git clone https://github.com/wirawira941/xrouter.git ~/xrouter
bash ~/xrouter/install-termux.sh --port 20129
```

Opsi penting:

```bash
bash install-termux.sh --port 20129 --dir ~/xrouter-app
bash install-termux.sh --from-file ~/xrouter-native.tar.gz   # offline
```

> Port default **20129** karena **9router** (upstream) biasanya sudah memakai
> **20128**. Ganti dengan `--port` bila perlu.

Script akan: unduh tarball → ekstrak ke `~/xrouter-app` → tulis `.env`
(`DATA_DIR=~/.xrouter`) → pasang service runit `xrouter` → start.

## Menjalankan manual

```bash
cd ~/xrouter-app
unset LD_LIBRARY_PATH
env PORT=20129 HOSTNAME=0.0.0.0 node --expose-gc --max-old-space-size=512 custom-server.js
```

Buka `http://127.0.0.1:20129/dashboard`. Password ada di `~/xrouter-app/.env`
(`INITIAL_PASSWORD`).

## Service (termux-services / runit)

```bash
sv up xrouter
sv status xrouter
sv restart xrouter
sv down xrouter
tail -f ~/logs/sv/xrouter/current
```

Service memanggil `termux-wake-lock` (`wake-lock-once`) agar tidak dibunuh saat
layar mati.

## Update

Push ke `main` → CI build ulang → di Termux tinggal jalankan lagi
`install-termux.sh` (data di `~/.xrouter` tidak disentuh), lalu
`sv restart xrouter`.

## Migrasi konfigurasi dari 9router

X Router adalah fork 9router, dan schema DB-nya **superset** + punya auto-upgrade,
jadi data 9router bisa dipindah langsung:

```bash
curl -fsSL https://raw.githubusercontent.com/wirawira941/xrouter/main/migrate-from-9router.sh -o m.sh
bash m.sh --dry-run     # lihat jumlah data sumber vs target
bash m.sh               # migrasi sesungguhnya
```

Yang dipindah dari `~/.9router` → `~/.xrouter`:
`db/data.sqlite` (provider connections, API keys, combos, provider nodes, proxy
pools, settings, usage/riwayat, kv) + `jwt-secret`, `machine-id`, `api-key-secret`,
`auth/cli-secret`.

Aman karena:
- Validasi API key = lookup string langsung di tabel `apiKeys` → key lama tetap valid.
- Token koneksi dienkripsi dengan kunci turunan `machineIdSync()` (sama di perangkat
  ini) + salt tetap → tetap bisa didekripsi.
- Saat boot, xrouter membuat **backup pre-schema** lalu menjalankan migrasi versi +
  auto-sync schema (`CREATE TABLE`/`ALTER TABLE ADD COLUMN`).
- DB 9router dibaca read-only; 9router yang sedang jalan (port 20128) tidak terganggu.

Setelah migrasi, DB adalah **salinan snapshot**: perubahan di 9router tidak otomatis
masuk ke xrouter (dan sebaliknya). Rollback: hentikan service, pulihkan file dari
`~/.xrouter/db/backups/pre-9router-<timestamp>/`.

## Catatan

* Artifact build Ubuntu aman dijalankan di arm64 karena isinya JS; hanya modul
  native opsional (`sharp`, `wreq-js`, `better-sqlite3`) yang tidak tersedia —
  semuanya punya fallback / hanya dipakai fitur tertentu.
* Data (db, auth, mitm, model-catalog) ada di `~/.xrouter`.