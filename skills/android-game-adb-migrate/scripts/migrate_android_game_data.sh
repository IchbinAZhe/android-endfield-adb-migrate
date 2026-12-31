#!/system/bin/sh
# Android 11-16 ADB Cross-Package Game Resource Migrator (POSIX/mksh compatible)
# Safely migrates large game resource directories across /sdcard/Android/data/<pkg>/files/
# without hitting EXDEV low-space failures or shell-UID EACCES permission traps.

set -u

SRC_PKG=""
DST_PKG=""
MOVE_DIRS=""
COPY_FILES=""
CLEAN_DST=""
MODE="move"
DRY_RUN=0
FORCE_CREATE_DST=0
PRESET=""

usage() {
  cat <<'EOF'
Usage: migrate_android_game_data.sh [OPTIONS]

Presets:
  --preset endfield-off-to-bili   Arknights: Endfield CN Official -> Bilibili
  --preset endfield-bili-to-off   Arknights: Endfield CN Bilibili -> Official

Generic Options:
  --src-pkg <package>             Source Android package name
  --dst-pkg <package>             Target Android package name
  --move-dirs <csv>               Comma-separated dirs under files/ to migrate (e.g. VFS)
  --copy-files <csv>              Comma-separated files under files/ to copy (source kept)
  --clean-dst <csv>               Comma-separated paths under target files/ to remove (stale download tasks)
  --mode <move|copy>              move = file-by-file copy+verify+rm (default, low-space safe)
                                  copy = keep source files intact (requires enough free space)
  --dry-run                       Audit layout, versions, and disk space without modifying files
  --force-create-dst              Create target files/ if missing (NOT recommended; launch target once first)
  -h, --help                      Show this help message
EOF
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

validate_rel_path() {
  p="$1"
  [ -n "$p" ] || die "Empty relative path provided"
  case "$p" in
    /*|*..* ) die "Unsafe relative path rejected: $p" ;;
  esac
}

apply_preset() {
  case "$1" in
    endfield-off-to-bili)
      SRC_PKG="com.hypergryph.endfield"
      DST_PKG="com.hypergryph.endfield.bilibili"
      MOVE_DIRS="VFS"
      COPY_FILES="index_initial.json,pref_initial.json,index_main.json,pref_main.json"
      CLEAN_DST="HGGameUpdate/HGDownload"
      ;;
    endfield-bili-to-off)
      SRC_PKG="com.hypergryph.endfield.bilibili"
      DST_PKG="com.hypergryph.endfield"
      MOVE_DIRS="VFS"
      COPY_FILES="index_initial.json,pref_initial.json,index_main.json,pref_main.json"
      CLEAN_DST="HGGameUpdate/HGDownload"
      ;;
    *)
      die "Unknown preset: $1"
      ;;
  esac
}

while [ $# -gt 0 ]; do
  case "$1" in
    --preset)
      [ $# -ge 2 ] || die "--preset requires a value"
      PRESET="$2"
      apply_preset "$PRESET"
      shift 2
      ;;
    --src-pkg)
      [ $# -ge 2 ] || die "--src-pkg requires a value"
      SRC_PKG="$2"
      shift 2
      ;;
    --dst-pkg)
      [ $# -ge 2 ] || die "--dst-pkg requires a value"
      DST_PKG="$2"
      shift 2
      ;;
    --move-dirs)
      [ $# -ge 2 ] || die "--move-dirs requires a value"
      MOVE_DIRS="$2"
      shift 2
      ;;
    --copy-files)
      [ $# -ge 2 ] || die "--copy-files requires a value"
      COPY_FILES="$2"
      shift 2
      ;;
    --clean-dst)
      [ $# -ge 2 ] || die "--clean-dst requires a value"
      CLEAN_DST="$2"
      shift 2
      ;;
    --mode)
      [ $# -ge 2 ] || die "--mode requires move or copy"
      MODE="$2"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --force-create-dst)
      FORCE_CREATE_DST=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

[ -n "$SRC_PKG" ] || die "Missing --src-pkg (or --preset)"
[ -n "$DST_PKG" ] || die "Missing --dst-pkg (or --preset)"
[ "$SRC_PKG" != "$DST_PKG" ] || die "Source and target packages must differ"
[ -n "$MOVE_DIRS" ] || die "Missing --move-dirs (or --preset)"
case "$MODE" in
  move|copy) ;;
  *) die "Invalid --mode: $MODE (expected move or copy)" ;;
esac

SRC_BASE="/sdcard/Android/data/$SRC_PKG"
DST_BASE="/sdcard/Android/data/$DST_PKG"
SRC_ROOT="$SRC_BASE/files"
DST_ROOT="$DST_BASE/files"

echo "=== CONFIGURATION ==="
echo "Preset:     ${PRESET:-custom}"
echo "Mode:       $MODE (dry_run=$DRY_RUN)"
echo "Source:     $SRC_ROOT"
echo "Target:     $DST_ROOT"
echo "Move dirs:  $MOVE_DIRS"
echo "Copy files: ${COPY_FILES:-<none>}"
echo "Clean dst:  ${CLEAN_DST:-<none>}"

# 1. Stop both apps before touching files
if [ "$DRY_RUN" = "0" ]; then
  am force-stop "$SRC_PKG" 2>/dev/null || true
  am force-stop "$DST_PKG" 2>/dev/null || true
  sleep 1
fi

# 2. Validate package directories exist
[ -d "$SRC_ROOT" ] || die "Source files dir not found: $SRC_ROOT"
[ -d "$DST_BASE" ] || die "Target package dir not found (is $DST_PKG installed?): $DST_BASE"

if [ ! -d "$DST_ROOT" ]; then
  if [ "$FORCE_CREATE_DST" = "1" ]; then
    if [ "$DRY_RUN" = "0" ]; then
      mkdir -p "$DST_ROOT" || die "Failed to create $DST_ROOT"
      chmod 2777 "$DST_ROOT" || echo "WARN: chmod 2777 failed on $DST_ROOT"
    else
      echo "DRY_RUN: would create $DST_ROOT with mode 2777"
    fi
  else
    die "Target files/ does not exist ($DST_ROOT). Launch $DST_PKG once up to login/download screen (do NOT tap download), force-stop it, and re-run (or pass --force-create-dst)."
  fi
fi

echo "=== STORAGE & PRE-FLIGHT ==="
df -h /sdcard
avail_kb=$(df -k /sdcard | awk 'NR==2 {print $4}')

# Parse comma-separated lists safely via IFS
OLD_IFS="$IFS"
IFS=","

total_files=0
for rel_dir in $MOVE_DIRS; do
  IFS="$OLD_IFS"
  validate_rel_path "$rel_dir"
  src_dir="$SRC_ROOT/$rel_dir"
  [ -d "$src_dir" ] || die "Source resource dir missing: $src_dir"
  dir_sz=$(du -sh "$src_dir" | awk '{print $1}')
  cnt=$(find "$src_dir" -type f | wc -l | tr -d ' ')
  total_files=$((total_files + cnt))
  echo "Source dir '$rel_dir': size=$dir_sz files=$cnt"
  IFS=","
done
IFS="$OLD_IFS"

echo "Total files to process: $total_files (available space: ${avail_kb:-unknown} KB)"

if [ "$DRY_RUN" = "1" ]; then
  echo "=== DRY RUN CHECKS ==="
  IFS=","
  for rel_file in $COPY_FILES; do
    IFS="$OLD_IFS"
    [ -n "$rel_file" ] || { IFS=","; continue; }
    validate_rel_path "$rel_file"
    if [ -f "$SRC_ROOT/$rel_file" ]; then
      if [ -f "$DST_ROOT/$rel_file" ]; then
        if cmp "$SRC_ROOT/$rel_file" "$DST_ROOT/$rel_file" >/dev/null 2>&1; then
          echo "Manifest '$rel_file': already present in target & BYTE-IDENTICAL (will keep)"
        else
          echo "Manifest '$rel_file': present in target & DIFFERS (will overwrite with source copy)"
        fi
      else
        echo "Manifest '$rel_file': missing in target (will copy from source)"
      fi
    else
      echo "Manifest '$rel_file': not found in source (will skip)"
    fi
    IFS=","
  done
  for rel_clean in $CLEAN_DST; do
    IFS="$OLD_IFS"
    [ -n "$rel_clean" ] || { IFS=","; continue; }
    validate_rel_path "$rel_clean"
    if [ -e "$DST_ROOT/$rel_clean" ]; then
      echo "Stale target path '$rel_clean': EXISTS (will remove)"
    else
      echo "Stale target path '$rel_clean': not present (no-op)"
    fi
    IFS=","
  done
  IFS="$OLD_IFS"
  echo "DRY_RUN complete. No files were modified."
  exit 0
fi

# 3. Migrate directories file-by-file (arbitrary nesting depth supported)
moved=0
skipped_identical=0
errors=0

ensure_dst_dir() {
  target_d="$1"
  if [ -d "$target_d" ]; then
    return 0
  fi
  # Walk up to DST_ROOT so every newly created intermediate directory gets 2777
  parent_d="${target_d%/*}"
  if [ "$parent_d" != "$target_d" ] && [ ! -d "$parent_d" ]; then
    ensure_dst_dir "$parent_d" || return 1
  fi
  mkdir "$target_d" || return 1
  chmod 2777 "$target_d" || echo "WARN: chmod 2777 failed on $target_d"
  return 0
}

TMP_LIST="/data/local/tmp/.adb_migrate_list.$$"
rm -f "$TMP_LIST"

IFS=","
for rel_dir in $MOVE_DIRS; do
  IFS="$OLD_IFS"
  validate_rel_path "$rel_dir"
  src_top="$SRC_ROOT/$rel_dir"
  dst_top="$DST_ROOT/$rel_dir"
  ensure_dst_dir "$dst_top" || die "Failed to prepare target dir: $dst_top"

  # Enumerate all files (relative to src_top) into a temp list
  (cd "$src_top" && find . -type f) > "$TMP_LIST"

  while IFS= read -r rel_item; do
    rel_clean="${rel_item#./}"
    [ -n "$rel_clean" ] || continue
    src="$src_top/$rel_clean"
    dst="$dst_top/$rel_clean"
    dst_parent="${dst%/*}"
    tmp="$dst.adb_tmp"

    if ! ensure_dst_dir "$dst_parent"; then
      echo "ERROR: mkdir failed for $dst_parent"
      errors=$((errors + 1))
      continue
    fi

    src_sz=$(stat -c %s "$src" 2>/dev/null || echo "")
    if [ -z "$src_sz" ]; then
      echo "ERROR: stat failed for $src"
      errors=$((errors + 1))
      continue
    fi

    if [ -f "$dst" ]; then
      dst_sz=$(stat -c %s "$dst" 2>/dev/null || echo "")
      if [ "$dst_sz" = "$src_sz" ] && cmp "$src" "$dst" >/dev/null 2>&1; then
        if [ "$MODE" = "move" ]; then
          rm -f "$src"
        fi
        skipped_identical=$((skipped_identical + 1))
        continue
      fi
    fi

    rm -f "$tmp"
    if ! cp "$src" "$tmp"; then
      echo "ERROR: cp failed for $rel_dir/$rel_clean"
      rm -f "$tmp"
      errors=$((errors + 1))
      continue
    fi

    tmp_sz=$(stat -c %s "$tmp" 2>/dev/null || echo "")
    if [ "$tmp_sz" != "$src_sz" ]; then
      echo "ERROR: copy size mismatch for $rel_dir/$rel_clean ($src_sz != $tmp_sz)"
      rm -f "$tmp"
      errors=$((errors + 1))
      continue
    fi

    chmod 666 "$tmp" || echo "WARN: chmod 666 failed for $rel_dir/$rel_clean"

    if ! mv "$tmp" "$dst"; then
      echo "ERROR: atomic mv failed for $rel_dir/$rel_clean"
      rm -f "$tmp"
      errors=$((errors + 1))
      continue
    fi

    final_sz=$(stat -c %s "$dst" 2>/dev/null || echo "")
    if [ "$final_sz" != "$src_sz" ]; then
      echo "ERROR: final size mismatch for $rel_dir/$rel_clean ($src_sz != $final_sz)"
      errors=$((errors + 1))
      continue
    fi

    if [ "$MODE" = "move" ]; then
      rm -f "$src"
    fi
    moved=$((moved + 1))

    if [ $((moved % 100)) -eq 0 ]; then
      echo "PROGRESS: moved=$moved skipped=$skipped_identical errors=$errors / total=$total_files"
    fi
  done < "$TMP_LIST"

  rm -f "$TMP_LIST"

  # Remove empty subdirectories left behind in move mode (safe: rmdir never deletes files)
  if [ "$MODE" = "move" ]; then
    find "$src_top" -mindepth 1 -type d | sort -r | while IFS= read -r empty_d; do
      rmdir "$empty_d" 2>/dev/null || true
    done
  fi
  echo "DIR_DONE: $rel_dir (moved=$moved skipped=$skipped_identical errors=$errors)"
  IFS=","
done
IFS="$OLD_IFS"

# 4. Copy small manifest / index files (keep source intact)
IFS=","
for rel_file in $COPY_FILES; do
  IFS="$OLD_IFS"
  [ -n "$rel_file" ] || { IFS=","; continue; }
  validate_rel_path "$rel_file"
  src_f="$SRC_ROOT/$rel_file"
  dst_f="$DST_ROOT/$rel_file"
  if [ -f "$src_f" ]; then
    if [ -f "$dst_f" ] && cmp "$src_f" "$dst_f" >/dev/null 2>&1; then
      echo "MANIFEST_IDENTICAL: $rel_file (kept native target file)"
    else
      ensure_dst_dir "${dst_f%/*}"
      if cp "$src_f" "$dst_f.adb_tmp" && chmod 666 "$dst_f.adb_tmp" && mv "$dst_f.adb_tmp" "$dst_f"; then
        echo "MANIFEST_COPIED: $rel_file"
      else
        rm -f "$dst_f.adb_tmp"
        echo "ERROR: failed copying manifest $rel_file"
        errors=$((errors + 1))
      fi
    fi
  fi
  IFS=","
done
IFS="$OLD_IFS"

# 5. Clean stale target downloader state (e.g. HGGameUpdate/HGDownload)
IFS=","
for rel_clean in $CLEAN_DST; do
  IFS="$OLD_IFS"
  [ -n "$rel_clean" ] || { IFS=","; continue; }
  validate_rel_path "$rel_clean"
  if [ -e "$DST_ROOT/$rel_clean" ]; then
    rm -rf "$DST_ROOT/$rel_clean"
    echo "CLEANED_STALE: $rel_clean (rc=$?)"
  fi
  IFS=","
done
IFS="$OLD_IFS"

# 6. Post-migration verification audit
echo "=== POST-MIGRATION AUDIT ==="
tmp_left=$(find "$DST_ROOT" -name "*.adb_tmp" | wc -l | tr -d ' ')
bad_files=0
bad_dirs=0
IFS=","
for rel_dir in $MOVE_DIRS; do
  IFS="$OLD_IFS"
  dst_top="$DST_ROOT/$rel_dir"
  bf=$(find "$dst_top" -user shell -type f ! -perm -0006 | wc -l | tr -d ' ')
  bd=$(find "$dst_top" -user shell -type d ! -perm -0007 | wc -l | tr -d ' ')
  bad_files=$((bad_files + bf))
  bad_dirs=$((bad_dirs + bd))
  cnt_dst=$(find "$dst_top" -type f | wc -l | tr -d ' ')
  sz_dst=$(du -sh "$dst_top" | awk '{print $1}')
  echo "Target '$rel_dir': size=$sz_dst files=$cnt_dst"
  IFS=","
done
IFS="$OLD_IFS"

echo "Temp files remaining:            $tmp_left"
echo "Permission-blocked shell files:  $bad_files"
echo "Permission-blocked shell dirs:   $bad_dirs"
df -h /sdcard
echo "FINISHED: total=$total_files moved=$moved skipped_identical=$skipped_identical errors=$errors"

if [ "$errors" != "0" ] || [ "$tmp_left" != "0" ] || [ "$bad_files" != "0" ] || [ "$bad_dirs" != "0" ]; then
  exit 2
fi
exit 0
