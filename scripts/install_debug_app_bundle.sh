#!/usr/bin/env bash
set -euo pipefail

SOURCE_APP="${1:-}"
TARGET_APP="${2:-}"
RECOVERY_PARENT="${3:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROCESS_GUARD="$SCRIPT_DIR/app_bundle_process_guard.sh"
PATH_GUARD="$SCRIPT_DIR/build_path_guard.sh"

if [[ "${SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD:-}" != "1" ]]; then
  echo "install_debug_app_bundle.sh is internal; run the owning make target so the workflow lock is held." >&2
  exit 2
fi
is_safe_app_path() {
  local path="${1%/}"
  [[ "$path" == /* && "$path" != "/" && "$path" == *.app \
      && "$path" != *$'\n'* ]]
}

is_safe_directory_path() {
  local path="${1%/}"
  [[ "$path" == /* && "$path" != "/" && "$path" != *$'\n'* ]]
}

if ! is_safe_app_path "$SOURCE_APP" || ! is_safe_app_path "$TARGET_APP" \
    || ! is_safe_directory_path "$RECOVERY_PARENT"; then
  echo "usage: $0 /absolute/staged/App.app /absolute/target/App.app /absolute/recovery-directory" >&2
  exit 2
fi

SOURCE_APP="${SOURCE_APP%/}"
TARGET_APP="${TARGET_APP%/}"
RECOVERY_PARENT="${RECOVERY_PARENT%/}"
if [[ ! -d "$SOURCE_APP" ]]; then
  echo "staged app does not exist: $SOURCE_APP" >&2
  exit 2
fi
if [[ -L "$SOURCE_APP" || -L "$TARGET_APP" ]]; then
  echo "staged and target app paths must not be symbolic links" >&2
  exit 2
fi

TARGET_PARENT="$(dirname "$TARGET_APP")"
"$PATH_GUARD" disjoint "$SOURCE_APP" "$TARGET_APP"
"$PATH_GUARD" disjoint "$SOURCE_APP" "$RECOVERY_PARENT"
"$PATH_GUARD" disjoint "$TARGET_PARENT" "$RECOVERY_PARENT"
/bin/mkdir -p "$TARGET_PARENT" "$RECOVERY_PARENT"

SOURCE_DEVICE="$(/usr/bin/stat -f '%d' "$SOURCE_APP")"
TARGET_DEVICE="$(/usr/bin/stat -f '%d' "$TARGET_PARENT")"
RECOVERY_DEVICE="$(/usr/bin/stat -f '%d' "$RECOVERY_PARENT")"
if [[ "$SOURCE_DEVICE" != "$TARGET_DEVICE" \
      || "$TARGET_DEVICE" != "$RECOVERY_DEVICE" ]]; then
  echo "staged, target, and recovery paths must be on the same filesystem" >&2
  exit 2
fi
APP_BASENAME="$(basename "$TARGET_APP")"

checked_installer_find() {
  local root="$1"
  local kind="$2"
  local output_file="$3"

  : > "$output_file"
  case "$kind" in
    apps)
      # Frameworks can expose a versioned app through a signed symbolic-link
      # alias. Inventory each physical bundle directory once; sealing its
      # canonical Contents/MacOS also closes every alias to that directory.
      /usr/bin/find "$root" -type d -name '*.[aA][pP][pP]' -print0 \
        > "$output_file"
      ;;
    app-markers)
      /usr/bin/find "$root" -type f -name '.safe-to-retire-app' -print0 \
        > "$output_file"
      ;;
    *) return 2 ;;
  esac
}

restore_listed_app_seals() {
  local app_list="$1"
  local app launch_dir sealed_dir sealed_id

  [[ -f "$app_list" ]] || return 1

  # Validate every recorded path before reopening any of them. A path may be
  # untouched (for example, if sealing failed before its mv) or fully sealed.
  while IFS= read -r -d '' app; do
    launch_dir="$app/Contents/MacOS"
    sealed_dir="$app/Contents/.SpellType-MacOS-removing"
    [[ -d "$app" && ! -L "$app" && ! -L "$app/Contents" ]] || return 1
    if [[ -d "$launch_dir" && ! -L "$launch_dir" \
          && ! -e "$sealed_dir" && ! -L "$sealed_dir" ]]; then
      continue
    fi
    if [[ ! -e "$launch_dir" && ! -L "$launch_dir" \
          && -d "$sealed_dir" && ! -L "$sealed_dir" ]]; then
      continue
    fi
    return 1
  done < "$app_list"

  while IFS= read -r -d '' app; do
    launch_dir="$app/Contents/MacOS"
    sealed_dir="$app/Contents/.SpellType-MacOS-removing"
    if [[ -d "$sealed_dir" && ! -L "$sealed_dir" ]]; then
      sealed_id="$(/usr/bin/stat -f '%d:%i' "$sealed_dir")" || return 1
      /bin/mv "$sealed_dir" "$launch_dir" || return 1
      if [[ -e "$sealed_dir" || -L "$sealed_dir" \
            || ! -d "$launch_dir" || -L "$launch_dir" \
            || "$(/usr/bin/stat -f '%d:%i' "$launch_dir")" != "$sealed_id" ]]; then
        return 1
      fi
    fi
  done < "$app_list"
}

retire_aged_backups() {
  local enum_dir marker_list retire_list now marker marker_time work_dir app_list app safe index
  local open_app_list newly_sealed_list app_count outer_count expected_app outer_sealed
  local launch_dir sealed_dir launch_id migration_failed post_guard_failed

  enum_dir="$(/usr/bin/mktemp -d "$RECOVERY_PARENT/.spelltype-retire-enum.XXXXXX")" \
    || return $?
  marker_list="$enum_dir/markers.nul"
  retire_list="$enum_dir/retire.nul"
  : > "$retire_list"
  if ! checked_installer_find "$RECOVERY_PARENT" app-markers "$marker_list"; then
    /bin/rm -rf -- "$enum_dir"
    echo "Could not enumerate deferred app backups; preserving all of them." >&2
    return 1
  fi

  now="$(/bin/date +%s)"
  index=0
  while IFS= read -r -d '' marker; do
    work_dir="$(dirname "$marker")"
    case "$work_dir" in
      "$RECOVERY_PARENT"/.spelltype-app-install.*) ;;
      *)
        /bin/rm -rf -- "$enum_dir"
        echo "Unexpected deferred app marker path: $marker" >&2
        return 1
        ;;
    esac
    if [[ -L "$work_dir" ]]; then
      /bin/rm -rf -- "$enum_dir"
      return 1
    fi
    marker_time="$(/usr/bin/stat -f '%m' "$marker")" || {
      /bin/rm -rf -- "$enum_dir"
      return 1
    }
    ((now - marker_time >= 5)) || continue

    app_list="$enum_dir/apps-$index.nul"
    open_app_list="$enum_dir/open-apps-$index.nul"
    newly_sealed_list="$enum_dir/newly-sealed-apps-$index.nul"
    index=$((index + 1))
    : > "$open_app_list"
    : > "$newly_sealed_list"
    if ! checked_installer_find "$work_dir/backup" apps "$app_list"; then
      /bin/rm -rf -- "$enum_dir"
      echo "Could not enumerate a deferred app backup; preserving all candidates." >&2
      return 1
    fi
    safe=true
    app_count=0
    outer_count=0
    expected_app="$work_dir/backup/$APP_BASENAME"
    outer_sealed=false
    while IFS= read -r -d '' app; do
      app_count=$((app_count + 1))
      case "$app" in
        "$expected_app") outer_count=$((outer_count + 1)) ;;
        "$expected_app"/*) ;;
        *) safe=false ;;
      esac
      launch_dir="$app/Contents/MacOS"
      sealed_dir="$app/Contents/.SpellType-MacOS-removing"
      if [[ ! -d "$app" || -L "$app" || -L "$app/Contents" ]]; then
        safe=false
      elif [[ -d "$launch_dir" && ! -L "$launch_dir" \
              && ! -e "$sealed_dir" && ! -L "$sealed_dir" ]]; then
        if [[ "$app" == "$expected_app" ]]; then
          # The outer launch path was always sealed before legacy markers were
          # written. Do not reinterpret a marker with a runnable outer bundle.
          safe=false
        else
          printf '%s\0' "$app" >> "$open_app_list"
        fi
      elif [[ ! -e "$launch_dir" && ! -L "$launch_dir" \
              && -d "$sealed_dir" && ! -L "$sealed_dir" ]]; then
        if [[ "$app" == "$expected_app" ]]; then
          outer_sealed=true
        fi
      else
        safe=false
      fi
      if ! "$PROCESS_GUARD" check "$app"; then
        safe=false
      fi
    done < "$app_list"
    if [[ "$app_count" -eq 0 || "$outer_count" -ne 1 \
          || "$outer_sealed" != true ]]; then
      safe=false
    fi
    [[ "$safe" == true ]] || continue

    # Older installers sealed only the outer app. Upgrade those marked backups
    # by sealing every remaining physical nested app before retirement.
    migration_failed=false
    while IFS= read -r -d '' app; do
      launch_dir="$app/Contents/MacOS"
      sealed_dir="$app/Contents/.SpellType-MacOS-removing"
      if [[ ! -d "$launch_dir" || -L "$launch_dir" \
            || -e "$sealed_dir" || -L "$sealed_dir" ]]; then
        migration_failed=true
        break
      fi
      launch_id="$(/usr/bin/stat -f '%d:%i' "$launch_dir")" || {
        migration_failed=true
        break
      }
      # Record intent first so an mv failure can still be classified and
      # reversed without guessing which paths changed.
      printf '%s\0' "$app" >> "$newly_sealed_list"
      if ! /bin/mv "$launch_dir" "$sealed_dir" \
          || [[ -e "$launch_dir" || -L "$launch_dir" \
                || ! -d "$sealed_dir" || -L "$sealed_dir" \
                || "$(/usr/bin/stat -f '%d:%i' "$sealed_dir")" != "$launch_id" ]]; then
        migration_failed=true
        break
      fi
    done < "$open_app_list"
    if [[ "$migration_failed" == true ]]; then
      if ! restore_listed_app_seals "$newly_sealed_list"; then
        echo "Could not fully restore a legacy deferred app backup: $work_dir" >&2
      fi
      /bin/rm -rf -- "$enum_dir"
      echo "Could not safely seal a legacy deferred app backup; preserving all candidates." >&2
      return 1
    fi

    post_guard_failed=false
    while IFS= read -r -d '' app; do
      if ! "$PROCESS_GUARD" check "$app"; then
        post_guard_failed=true
      fi
    done < "$app_list"
    if [[ "$post_guard_failed" == true ]]; then
      if ! restore_listed_app_seals "$newly_sealed_list"; then
        echo "Could not fully restore a raced legacy deferred app backup: $work_dir" >&2
      fi
      /bin/rm -rf -- "$enum_dir"
      echo "A legacy deferred app backup became active while sealing; preserving all candidates." >&2
      return 1
    fi

    printf '%s\0' "$work_dir" >> "$retire_list"
  done < "$marker_list"

  while IFS= read -r -d '' work_dir; do
    /bin/rm -rf -- "$work_dir"
  done < "$retire_list"
  /bin/rm -rf -- "$enum_dir"
}
retire_aged_backups

WORK_DIR="$(/usr/bin/mktemp -d "$RECOVERY_PARENT/.spelltype-app-install.XXXXXX")"
PREPARED_DIR="$WORK_DIR/prepared"
BACKUP_DIR="$WORK_DIR/backup"
/bin/mkdir "$PREPARED_DIR" "$BACKUP_DIR"
PREPARED_APP="$PREPARED_DIR/$APP_BASENAME"
BACKUP_APP="$BACKUP_DIR/$APP_BASENAME"
BACKUP_APP_LIST_FILE="$WORK_DIR/backup-apps.nul"
: > "$BACKUP_APP_LIST_FILE"
BACKUP_ID=""
TARGET_MOVED=false
INSTALLED=false
BACKUP_SEALING_STARTED=false

backup_app_path_is_valid() {
  local app="$1"
  local relative

  if [[ "$app" != /* || "$app" == *$'\n'* ]]; then
    return 1
  fi
  case "$app" in
    "$BACKUP_APP") return 0 ;;
    "$BACKUP_APP"/*) ;;
    *) return 1 ;;
  esac

  # Moving an ancestor Contents/MacOS would relocate this nested bundle and
  # invalidate the inventory used for post-seal checks and rollback.
  relative="${app#"$BACKUP_APP"/}"
  case "/$relative/" in
    */Contents/MacOS/*) return 1 ;;
  esac
  return 0
}

validate_backup_app_set() {
  local app app_count=0 outer_count=0

  while IFS= read -r -d '' app; do
    app_count=$((app_count + 1))
    if ! backup_app_path_is_valid "$app"; then
      echo "Unsafe or unsupported nested app path in previous bundle: $app" >&2
      return 1
    fi
    if [[ "$app" == "$BACKUP_APP" ]]; then
      outer_count=$((outer_count + 1))
    fi
    if [[ ! -d "$app" || -L "$app" || -L "$app/Contents" \
          || ! -d "$app/Contents/MacOS" || -L "$app/Contents/MacOS" \
          || -e "$app/Contents/.SpellType-MacOS-removing" \
          || -L "$app/Contents/.SpellType-MacOS-removing" ]]; then
      echo "Previous bundle has an ambiguous or unsealable app launch path: $app" >&2
      return 1
    fi
  done < "$BACKUP_APP_LIST_FILE"

  if [[ "$app_count" -eq 0 || "$outer_count" -ne 1 ]]; then
    echo "Previous bundle inventory did not contain exactly one outer app: $BACKUP_APP" >&2
    return 1
  fi
}

process_guard_backup_app_set() {
  local app

  while IFS= read -r -d '' app; do
    "$PROCESS_GUARD" check "$app" || return 1
  done < "$BACKUP_APP_LIST_FILE"
}

inventory_validate_and_guard_backup_app_set() {
  local invalid=false

  checked_installer_find "$BACKUP_APP" apps "$BACKUP_APP_LIST_FILE" || return 1
  if ! validate_backup_app_set; then
    invalid=true
  fi
  if ! process_guard_backup_app_set; then
    invalid=true
  fi
  [[ "$invalid" == false ]]
}

seal_backup_launch_paths() {
  local app launch_dir sealed_dir launch_id

  while IFS= read -r -d '' app; do
    launch_dir="$app/Contents/MacOS"
    sealed_dir="$app/Contents/.SpellType-MacOS-removing"
    if [[ ! -d "$launch_dir" || -L "$launch_dir" \
          || -e "$sealed_dir" || -L "$sealed_dir" ]]; then
      echo "App launch path changed before it could be sealed: $app" >&2
      return 1
    fi
    launch_id="$(/usr/bin/stat -f '%d:%i' "$launch_dir")" || return 1
    /bin/mv "$launch_dir" "$sealed_dir" || return 1
    if [[ -e "$launch_dir" || -L "$launch_dir" \
          || ! -d "$sealed_dir" || -L "$sealed_dir" \
          || "$(/usr/bin/stat -f '%d:%i' "$sealed_dir")" != "$launch_id" ]]; then
      echo "Could not prove the app launch path was sealed: $app" >&2
      return 1
    fi
  done < "$BACKUP_APP_LIST_FILE"
}

restore_backup_launch_paths() {
  local app
  local app_count=0 outer_count=0

  if [[ "$BACKUP_SEALING_STARTED" != true ]]; then
    return 0
  fi
  if [[ ! -d "$BACKUP_APP" || -L "$BACKUP_APP" \
        || ! -f "$BACKUP_APP_LIST_FILE" ]]; then
    return 1
  fi

  # Validate inventory ownership before the shared helper checks every launch
  # path state and reopens all paths that this install sealed.
  while IFS= read -r -d '' app; do
    app_count=$((app_count + 1))
    backup_app_path_is_valid "$app" || return 1
    if [[ "$app" == "$BACKUP_APP" ]]; then
      outer_count=$((outer_count + 1))
    fi
  done < "$BACKUP_APP_LIST_FILE"
  if [[ "$app_count" -eq 0 || "$outer_count" -ne 1 ]]; then
    return 1
  fi
  restore_listed_app_seals "$BACKUP_APP_LIST_FILE" || return 1
  BACKUP_SEALING_STARTED=false
}

restore_previous_bundle() {
  if [[ "$TARGET_MOVED" != true ]]; then
    return 0
  fi
  restore_backup_launch_paths || return 1
  if [[ -e "$TARGET_APP" || -L "$TARGET_APP" \
        || ! -d "$BACKUP_APP" ]]; then
    return 1
  fi
  /usr/bin/codesign --verify --deep --strict "$BACKUP_APP" || return 1

  # Supplying the parent as the destination makes -n a true no-clobber move
  # for the target basename; it can never nest the backup inside a racing app.
  /bin/mv -n "$BACKUP_APP" "$TARGET_PARENT/" || return 1
  if [[ -e "$BACKUP_APP" || ! -d "$TARGET_APP" \
        || "$(/usr/bin/stat -f '%d:%i' "$TARGET_APP")" != "$BACKUP_ID" ]]; then
    return 1
  fi
  /usr/bin/codesign --verify --deep --strict "$TARGET_APP" || return 1
  TARGET_MOVED=false
  return 0
}

cleanup() {
  local status=$?
  local rollback_failed=false
  trap - EXIT INT TERM

  if [[ "$status" -ne 0 && "$BACKUP_SEALING_STARTED" == true \
        && ! -e "$WORK_DIR/.safe-to-retire-app" ]]; then
    if ! restore_backup_launch_paths; then
      rollback_failed=true
      echo "Could not reopen every preserved previous-bundle launch path at $BACKUP_APP" >&2
    fi
  fi

  if [[ "$status" -ne 0 && "$rollback_failed" == false \
        && "$TARGET_MOVED" == true \
        && "$INSTALLED" == false ]]; then
    if ! restore_previous_bundle; then
      rollback_failed=true
      echo "Install rollback failed; the untouched previous bundle is preserved at $BACKUP_APP" >&2
    fi
  fi

  if [[ "$rollback_failed" == true ]]; then
    echo "Recovery artifacts were not deleted: $WORK_DIR" >&2
    exit "$status"
  fi

  if [[ "$status" -ne 0 ]]; then
    echo "Failed install artifacts were preserved at $WORK_DIR" >&2
    exit "$status"
  fi

  if [[ -d "$WORK_DIR" ]]; then
    if [[ -e "$BACKUP_APP" || -L "$BACKUP_APP" ]]; then
      echo "Preserving recovery artifacts at $WORK_DIR" >&2
    else
      /bin/rm -rf -- "$WORK_DIR"
    fi
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Copy and validate the complete signed product before touching the launch path.
/usr/bin/ditto "$SOURCE_APP" "$PREPARED_APP"
/usr/bin/codesign --verify --deep --strict "$PREPARED_APP"

# The first check rejects an already-running target. Moving the intact old
# bundle aside closes the advertised launch path; the two post-move checks catch
# a process that raced the first check under either its old or new path.
"$PROCESS_GUARD" check "$TARGET_APP"
if [[ -e "$TARGET_APP" || -L "$TARGET_APP" ]]; then
  /bin/mv -n "$TARGET_APP" "$BACKUP_DIR/"
  if [[ -e "$TARGET_APP" || ! -d "$BACKUP_APP" ]]; then
    echo "could not atomically preserve the previous target bundle" >&2
    exit 1
  fi
  BACKUP_ID="$(/usr/bin/stat -f '%d:%i' "$BACKUP_APP")"
  TARGET_MOVED=true
fi

if ! "$PROCESS_GUARD" check "$TARGET_APP"; then
  echo "An app launch raced installation; restoring the untouched prior bundle." >&2
  exit 1
fi
if [[ -d "$BACKUP_APP" ]]; then
  if ! inventory_validate_and_guard_backup_app_set; then
    echo "The complete previous-bundle app set was not safe to replace; restoring it untouched." >&2
    exit 1
  fi
elif ! "$PROCESS_GUARD" check "$BACKUP_APP"; then
  echo "An app launch raced installation; restoring the untouched prior bundle." >&2
  exit 1
fi

# Destination-parent + no-clobber semantics prevent a concurrently recreated
# target from turning this into a nested move. Identity verification proves the
# exact prepared directory, rather than a racing replacement, was published.
PREPARED_ID="$(/usr/bin/stat -f '%d:%i' "$PREPARED_APP")"
/bin/mv -n "$PREPARED_APP" "$TARGET_PARENT/"
if [[ -e "$PREPARED_APP" || ! -d "$TARGET_APP" \
      || "$(/usr/bin/stat -f '%d:%i' "$TARGET_APP")" != "$PREPARED_ID" ]]; then
  echo "target path was concurrently recreated; preserving the prior bundle for recovery" >&2
  exit 1
fi
/usr/bin/codesign --verify --deep --strict "$TARGET_APP"
INSTALLED=true

if [[ -d "$BACKUP_APP" ]]; then
  if [[ "$BACKUP_ID" == "" \
        || "$(/usr/bin/stat -f '%d:%i' "$BACKUP_APP")" != "$BACKUP_ID" ]]; then
    echo "Previous bundle identity changed during installation; preserving it at $BACKUP_APP" >&2
    exit 1
  fi
  if ! inventory_validate_and_guard_backup_app_set; then
    echo "The complete previous-bundle app set was not safe to seal; preserving it at $BACKUP_APP" >&2
    exit 1
  fi

  # Close every standard LaunchServices executable path before the final
  # process checks. A launch that already resolved an executable has a PID and
  # is rejected; later launches cannot resolve any inventoried Contents/MacOS.
  BACKUP_SEALING_STARTED=true
  seal_backup_launch_paths
  if ! process_guard_backup_app_set; then
    echo "The previous bundle became active during cleanup; preserving it at $BACKUP_APP" >&2
    exit 1
  fi
  /usr/bin/touch "$WORK_DIR/.safe-to-retire-app"
fi

if [[ ! -e "$WORK_DIR/.safe-to-retire-app" ]]; then
  /bin/rm -rf -- "$WORK_DIR"
  WORK_DIR=""
fi
trap - EXIT INT TERM
