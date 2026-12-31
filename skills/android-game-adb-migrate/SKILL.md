---
name: android-game-adb-migrate
description: >-
  Safely migrates large Android mobile game resource directories (such as Arknights:
  Endfield 32 GB VFS assets) between channel packages (e.g. Official <-> Bilibili)
  over ADB on Android 11-16 without triggering full redownloads. Use when a user
  connects an Android phone or tablet via USB Debugging and wants to move or reuse
  large /sdcard/Android/data/<pkg>/files/ assets across different package names,
  especially when free storage is smaller than the game data or on Android 11-16
  FUSE/F2FS systems.
---

# Android Cross-Package Game Resource Migration via ADB

Moves or copies large game asset trees between `/sdcard/Android/data/<src_pkg>/files/` and `/sdcard/Android/data/<dst_pkg>/files/` over ADB while avoiding the two most common silent failures on Android 11–16:

1. **Cross-package `EXDEV` disk-full crash**: Each `/Android/data/<pkg>` directory carries a distinct F2FS/ext4 project quota ID, so directory-level `mv` across packages falls back to copying the entire tree before deleting anything—filling storage when free space < asset size.
2. **Shell UID `EACCES` permission trap**: Files/dirs written by `adb shell` (UID `2000`) default to `shell:ext_data_rw` `0660`/`2770` (no `other` bits). Normal app UIDs (`u0_aXXX`) are not in `ext_data_rw` and access `/Android/data` via `/mnt/pass_through`, causing silent `EACCES` unless `shell`-created dirs are `chmod 2777` and files are `chmod 666`.

## Safety Rules (Non-Negotiable)

- **Never uninstall the source app** until the user confirms the target client recognized the assets and entered the game.
- **Never run a raw directory-level `mv`** across `/sdcard/Android/data/<pkgA>` and `/sdcard/Android/data/<pkgB>`. Always move file-by-file with per-file size verification before unlinking the source.
- **Never blindly copy the entire `files/` directory**. Keep channel SDKs, account configs, logs, IL2CPP caches, and shader caches isolated (`ClientData/`, `geetest/`, `il2cpp/`, `Graphics/`, `Logs/`, `Temp/`, `cache/`).
- **Always push LF-only scripts to `/data/local/tmp/`** on Windows hosts instead of passing complex quoted loops directly through PowerShell → `adb shell`.

## Workflow

### 1. Pre-flight Device & Package Inspection

Check device connectivity, installed packages, exact version match, launch state, and storage layout:

```bash
adb devices -l
adb shell "df -h /sdcard"
adb shell "dumpsys package <src_pkg> | grep -E 'versionCode|versionName|notLaunched'"
adb shell "dumpsys package <dst_pkg> | grep -E 'versionCode|versionName|notLaunched'"
adb shell "du -sh /sdcard/Android/data/<src_pkg>/files/*"
adb shell "ls -la /sdcard/Android/data/<dst_pkg>/"
```

Verify all four preconditions before moving anything:
- Both packages have identical `versionName` and `versionCode`.
- Target package has been launched once (`notLaunched=false` and `files/` exists natively owned by target `u0_aXXX`). If `notLaunched=true`, pause and ask the user to open the target app once up to the login/download prompt (without tapping download), then continue.
- Identify the single largest file in the source resource tree (`find ... -type f -exec ls -l {} + | sort -k5 -nr | head -n 5`) and verify free space on `/sdcard` comfortably exceeds it (plus ~1–2 GB margin).
- If the target app already generated initial manifests or asset chunks, byte-compare them with `cmp` against the source to confirm channel resource compatibility.

For *Arknights: Endfield* CN (`com.hypergryph.endfield` ↔ `com.hypergryph.endfield.bilibili`), see [endfield-cn-layout.md](./references/endfield-cn-layout.md) for the verified directory breakdown and presets.

### 2. Force-Stop & Dry-Run

Always force-stop both apps and run a dry-run first using the bundled scripts:

- **Windows (PowerShell)**:
  ```powershell
  powershell -ExecutionPolicy Bypass -File .\scripts\run_migrate.ps1 -Preset endfield-off-to-bili -DryRun
  ```
- **macOS / Linux**:
  ```bash
  adb push ./scripts/migrate_android_game_data.sh /data/local/tmp/migrate_android_game_data.sh
  adb shell "sh /data/local/tmp/migrate_android_game_data.sh --preset endfield-off-to-bili --dry-run"
  ```

For other games, replace `--preset` with explicit parameters:

```bash
--src-pkg <source_package> \
--dst-pkg <target_package> \
--move-dirs "<Dir1,Dir2>" \
--copy-files "<manifest1.json,manifest2.json>" \
--clean-dst "<stale_downloader_dir>" \
--mode move   # or copy if free space > total asset size
```

### 3. Execute Migration

Remove `--dry-run` (or `-DryRun`) and run the migration script. For each file, [migrate_android_game_data.sh](./scripts/migrate_android_game_data.sh) executes:

1. Ensure target parent directory exists; apply `chmod 2777` to every newly created directory.
2. Skip copying if target already contains a byte-identical file (`stat -c %s` + `cmp`); in `move` mode, remove the duplicate source file.
3. Copy to `<dst>.adb_tmp`, verify exact byte size (`stat -c %s`, compared as strings to avoid 32-bit `mksh` integer overflow), apply `chmod 666`, atomically `mv` within the target package to `<dst>`, re-verify byte size, and only then unlink `<src>`.
4. Copy specified small manifest/index files (keeping source originals intact) with `chmod 666`.
5. Remove any specified stale incomplete download task folders in the target (e.g., `HGGameUpdate/HGDownload`).

> Large migrations (e.g. 32 GB) over Android FUSE typically take 5–8 minutes depending on storage thermals. Keep USB connected and do not open either game until finished.

### 4. Mandatory Post-Migration Audit

The script automatically runs an audit before exiting and returns non-zero if any check fails. Confirm all of the following:
- `errors=0`
- `Temp files remaining: 0` (no leftover `*.adb_tmp`)
- `Permission-blocked shell files: 0` (`find ... -user shell -type f ! -perm -0006`)
- `Permission-blocked shell dirs: 0` (`find ... -user shell -type d ! -perm -0007`)
- Target resource directory size and file count match expected totals with exact directory nesting (no doubled `VFS/VFS/` or `files/files/`).
- Remote script `/data/local/tmp/migrate_android_game_data.sh` is deleted.

### 5. User In-Game Verification Gate

Instruct the user to:
1. Launch the target client, log in with the target channel account, and observe resource verification (should skip the multi-GB redownload).
2. Confirm entry into the game with their expected account data **before** uninstalling the source client.

## Common Pitfalls

- **32-bit integer overflow in Android `mksh`**: `/system/bin/sh` arithmetic (`$((...))`) overflows at 2 GB (`2^31 - 1`). Never sum multi-GB byte totals in shell math; compare individual file sizes as strings and measure totals via `du -sh`.
- **Stale downloader resume state**: If the user opened the target app and it auto-started an initial download before being closed, leaving `HGGameUpdate/HGDownload` behind can cause the updater to resume downloading over the migrated assets.
- **Security of `chmod 2777`/`666` inside target `files/`**: Because `/sdcard/Android/data/<dst_pkg>` itself remains owned by `u0_aXXX:ext_data_rw` with mode `2770` (`drwxrws---`), no other untrusted app can traverse into `<dst_pkg>/files/`, while `<dst_pkg>` gains full RWX access to the migrated files.
