// Verifikasi bahwa bundle runtime (folder dist hasil CI) benar-benar bisa
// memuat auth guard dari source mentah — persis seperti yang dilakukan
// custom-server.js saat start. Dipakai di GitHub Actions supaya build gagal
// cepat bila ada paket runtime yang hilang.
//
// Pakai: node scripts/verify-termux-bundle.mjs [dir]   (default: dist)
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { createRequire } from "node:module";

const dir = path.resolve(process.argv[2] || "dist");
const resolve = (rel) =>
  [dir, path.join(dir, "..")].map((d) => path.join(d, rel)).find((p) => fs.existsSync(p));

const hooksPath = resolve("scripts/auth-guard-hooks.mjs");
const guardPath = resolve("src/dashboardGuard.js");
if (!hooksPath || !guardPath) {
  console.error(`[verify] missing guard files in ${dir}`);
  process.exit(1);
}

process.chdir(dir);
createRequire(path.join(dir, "package.json"))("node:module").register(pathToFileURL(hooksPath).href);

const mod = await import(pathToFileURL(guardPath).href);
if (typeof mod.proxy !== "function") {
  console.error("[verify] dashboardGuard.proxy is not a function");
  process.exit(1);
}
console.log("[verify] auth guard loaded OK from", dir);