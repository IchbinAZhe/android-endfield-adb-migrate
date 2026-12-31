# Arknights: Endfield (CN) Android Directory Layout & Verification Notes

Verified on **Android 16** (`Samsung Galaxy Tab S10+ / SM-X828U`), **Arknights: Endfield v1.7.2 (`versionCode=71`)**.

## Package Names

| Server / Channel | Android Package Name | Account System |
| :--- | :--- | :--- |
| Official CN (官服) | `com.hypergryph.endfield` | Hypergryph Pass (鹰角通行证) |
| Bilibili CN (B服) | `com.hypergryph.endfield.bilibili` | Bilibili Account (哔哩哔哩账号) |

> **Account data is NOT shared across servers.** This migration only reuses the local ~32 GB game assets so you skip redownloading them when switching to your existing account on the other server.

## `Android/data/<pkg>/files/` Breakdown

| Path inside `files/` | Typical Size (v1.7.2) | Purpose | Action |
| :--- | :--- | :--- | :--- |
| `VFS/` | **~32 GB** (26 hex subdirs, ~1,301 `.blc`/`.chk` files; largest single `.chk` ≈ 1.61 GB) | Core virtual filesystem asset chunks and block manifests | **Migrate file-by-file** (`move` or `copy`) |
| `index_initial.json` | ~2.7 KB | Initial boot VFS manifest | **Keep target's if byte-identical**, else copy |
| `pref_initial.json` | ~2.0 KB | Initial VFS preference state | **Copy** (keep source intact) |
| `index_main.json` | ~312 KB | Master VFS manifest | **Copy** (keep source intact) |
| `pref_main.json` | ~308 KB | Master VFS preference/completion state | **Copy** (keep source intact) |
| `HGGameUpdate/HGDownload/` | 0 KB (completed) or ~18 MB+ (mid-download) | Active downloader resume task (`index.json`, `*.downloading`) | **Delete in target** if target auto-started an initial download |
| `HGGameUpdate/gameupdate/` | Empty dir | Static updater subdir | Leave untouched |
| `ClientData/` | ~7–26 KB | Local + per-UID (`User/<UID>/`) client settings | **Do NOT move** (account-specific) |
| `geetest/` | ~12 KB | Hypergryph OneLogin SDK log (`onelogin_log.txt`) | **Do NOT move** (channel SDK) |
| `il2cpp/` | ~63 MB | APK-generated Unity IL2CPP metadata cache | **Do NOT move** (APK-specific) |
| `Graphics/` | ~7.5 KB | `GraphicsApiSettings.txt` | **Do NOT move** |
| `Logs/`, `Download/`, `HGDownload/` | ~3.5 KB each | Logs & download temp dirs | **Do NOT move** |
| `Temp/` | ~150–350 MB | Runtime temp/cached files | **Do NOT move** |
| `vulkan_pso_cache.bin` | ~412 KB – 131 MB | Vulkan shader pipeline cache | **Do NOT move** (regenerates cleanly) |
| `../cache/` | ~17 MB | `web-font` and transient app cache | **Do NOT move** |

## Empirical Byte-Identical Verification

Before migrating the 32 GB `VFS/` from `com.hypergryph.endfield` to `com.hypergryph.endfield.bilibili` (both `v1.7.2` / `versionCode=71`):

1. After launching `com.hypergryph.endfield.bilibili` once up to the login/download screen, Bilibili downloaded initial files from the exact same Hypergryph CDN path (`beyond.hycdn.cn/.../1.7/resource/Android/initial/...`).
2. `cmp` confirmed **100% byte-for-byte identity (`rc=0`)** across all 7 overlapping files:
   - `index_initial.json` (2,712 bytes)
   - `VFS/07A1BB91/07A1BB91.blc` & `A9C54F2F7CEC891F6EA412AC85F043F9.chk`
   - `VFS/DAFE52C9/DAFE52C9.blc` & `3759AF29ED25AB5D0B42E503ABE39B0C.chk`
   - `VFS/0CE8FA57/0CE8FA57.blc`
   - `VFS/3C9D9D2D/3C9D9D2D.blc`
3. After migrating the remaining 1,295 files (total 1,301 files, 32 GB, ~5m49s over Android 16 FUSE), copying `pref_initial.json` / `index_main.json` / `pref_main.json`, fixing permissions (`chmod 2777` dirs / `chmod 666` files), and removing Bilibili's interrupted `HGGameUpdate/HGDownload/` task:
   - Launching Bilibili Endfield recognized all 32 GB resources without triggering a full redownload and entered the game cleanly.

## Troubleshooting

| Symptom after migration | Likely Cause | Fix |
| :--- | :--- | :--- |
| Game still asks to download full 32 GB | `shell`-owned files left at `0660`/`2770` so target app gets `EACCES`, OR `VFS/` nested as `files/VFS/VFS/` | Check nesting level; run permission audit (`find .../VFS -user shell -type f ! -perm -0006`) and fix with `chmod 2777` (dirs) / `chmod 666` (files) |
| Game prompts "资源完整性异常" / manifest error | Version mismatch between Official and Bilibili APKs, OR stale `HGGameUpdate/HGDownload/` left behind, OR corrupt manifest | Verify identical `versionCode`; delete target `HGGameUpdate/HGDownload/`; if still failing, remove only `index_main.json` & `pref_main.json` (keep `VFS/`) and let the game re-verify locally |
| `mv` crashes with `No space left on device` | Ran directory-level `mv` across packages on Android 11–16 FUSE/F2FS (`EXDEV` forces full copy before unlink) | Always use `migrate_android_game_data.sh` (file-by-file copy + size verify + unlink; peak extra space = 1 file ≈ 1.6 GB) |
| `adb shell` returns syntax errors (`no closing quote`, `inaccessible or not found`) | Windows PowerShell / `adb.exe` stripped nested quotes or CRLF `\r` broke Android `mksh` | Push an **LF-only** script to `/data/local/tmp/` and execute via `sh /data/local/tmp/...` (handled automatically by `run_migrate.ps1`) |
