#!/usr/bin/env bash
set -euo pipefail

OUTPUT_ROOT="${1:-}"
RECOVERY_PARENT="${2:-}"
PROJECT_ROOT="${3:-}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROCESS_GUARD="$SCRIPT_DIR/app_bundle_process_guard.sh"
PATH_GUARD="$SCRIPT_DIR/build_path_guard.sh"

if [[ "${SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD:-}" != "1" ]]; then
  echo "remove_build_output_tree.sh is internal; run the owning make target so the workflow lock is held." >&2
  exit 2
fi
is_safe_absolute_path() {
  local path="${1%/}"
  [[ "$path" == /* && "$path" != "/" && "$path" != *$'\n'* ]]
}

if ! is_safe_absolute_path "$OUTPUT_ROOT" \
    || ! is_safe_absolute_path "$RECOVERY_PARENT" \
    || ! is_safe_absolute_path "$PROJECT_ROOT"; then
  echo "usage: $0 /absolute/output-root /absolute/recovery-parent /absolute/project-root" >&2
  exit 2
fi

OUTPUT_ROOT="${OUTPUT_ROOT%/}"
RECOVERY_PARENT="${RECOVERY_PARENT%/}"
PROJECT_ROOT="${PROJECT_ROOT%/}"

case "$OUTPUT_ROOT" in
  "$PROJECT_ROOT"/*) ;;
  *) echo "refusing to clean an output outside the project: $OUTPUT_ROOT" >&2; exit 2 ;;
esac
if [[ "$OUTPUT_ROOT" == "$PROJECT_ROOT" ]]; then
  echo "refusing to clean the project root" >&2
  exit 2
fi

"$PATH_GUARD" disjoint "$OUTPUT_ROOT" "$RECOVERY_PARENT"
/bin/mkdir -p "$RECOVERY_PARENT"

checked_find() {
  local root="$1"
  local kind="$2"
  local output_file="$3"

  : > "$output_file"
  case "$kind" in
    apps)
      /usr/bin/find "$root" -type d -name '*.[aA][pP][pP]' -print0 \
        > "$output_file"
      ;;
    clean-markers)
      /usr/bin/find "$root" -type f -name '.safe-to-retire-clean' -print0 \
        > "$output_file"
      ;;
    seals)
      /usr/bin/find "$root" -type d -name '.SpellType-MacOS-removing' -print0 \
        > "$output_file"
      ;;
    *)
      echo "unknown internal find kind: $kind" >&2
      return 2
      ;;
  esac
}

remove_recovery_tree_with_retries() {
  local path="$1"
  local attempt

  case "$path" in
    "$RECOVERY_PARENT"/.spelltype-clean.*|"$RECOVERY_PARENT"/.spelltype-retire-enum.*) ;;
    *)
      echo "Refusing to remove an unexpected recovery path: $path" >&2
      return 2
      ;;
  esac

  for attempt in 1 2 3 4 5; do
    /bin/rm -rf -- "$path" || true
    if [[ ! -e "$path" && ! -L "$path" ]]; then
      return 0
    fi
    /bin/sleep "$attempt"
  done

  echo "Could not remove recovery path after retries: $path" >&2
  return 1
}

# Retirement is two-phase: every marker and app enumeration must succeed before
# any old quarantine is removed. A malformed or unreadable recovery tree keeps
# every candidate intact.
retire_aged_quarantines() {
  local enum_dir marker_list retire_list now marker marker_time work_dir app_list app safe index

  enum_dir="$(/usr/bin/mktemp -d "$RECOVERY_PARENT/.spelltype-retire-enum.XXXXXX")" \
    || return $?
  marker_list="$enum_dir/markers.nul"
  retire_list="$enum_dir/retire.nul"
  : > "$retire_list"
  if ! checked_find "$RECOVERY_PARENT" clean-markers "$marker_list"; then
    remove_recovery_tree_with_retries "$enum_dir"
    echo "Could not enumerate deferred clean quarantines; preserving all of them." >&2
    return 1
  fi

  now="$(/bin/date +%s)"
  index=0
  while IFS= read -r -d '' marker; do
    work_dir="$(dirname "$marker")"
    case "$work_dir" in
      "$RECOVERY_PARENT"/.spelltype-clean.*) ;;
      *)
        remove_recovery_tree_with_retries "$enum_dir"
        echo "Unexpected deferred clean marker path: $marker" >&2
        return 1
        ;;
    esac
    if [[ -L "$work_dir" ]]; then
      remove_recovery_tree_with_retries "$enum_dir"
      echo "Deferred clean work directory must not be a symbolic link: $work_dir" >&2
      return 1
    fi
    marker_time="$(/usr/bin/stat -f '%m' "$marker")" || {
      remove_recovery_tree_with_retries "$enum_dir"
      return 1
    }
    ((now - marker_time >= 5)) || continue

    app_list="$enum_dir/apps-$index.nul"
    index=$((index + 1))
    if ! checked_find "$work_dir" apps "$app_list"; then
      remove_recovery_tree_with_retries "$enum_dir"
      echo "Could not enumerate a deferred clean quarantine; preserving all candidates." >&2
      return 1
    fi
    safe=true
    while IFS= read -r -d '' app; do
      if [[ -d "$app/Contents/MacOS" \
            || ! -d "$app/Contents/.SpellType-MacOS-removing" ]] \
          || ! "$PROCESS_GUARD" check "$app"; then
        safe=false
      fi
    done < "$app_list"
    if [[ "$safe" == true ]]; then
      printf '%s\0' "$work_dir" >> "$retire_list"
    fi
  done < "$marker_list"

  while IFS= read -r -d '' work_dir; do
    remove_recovery_tree_with_retries "$work_dir"
  done < "$retire_list"
  remove_recovery_tree_with_retries "$enum_dir"
}
retire_aged_quarantines

if [[ ! -e "$OUTPUT_ROOT" && ! -L "$OUTPUT_ROOT" ]]; then
  exit 0
fi
if [[ ! -d "$OUTPUT_ROOT" ]]; then
  echo "build output is not a directory: $OUTPUT_ROOT" >&2
  exit 2
fi
"$PATH_GUARD" contains "$PROJECT_ROOT" "$OUTPUT_ROOT"

if [[ "$(/usr/bin/stat -f '%d' "$OUTPUT_ROOT")" \
      != "$(/usr/bin/stat -f '%d' "$RECOVERY_PARENT")" ]]; then
  echo "build output and recovery directory must be on the same filesystem" >&2
  exit 2
fi

WORK_DIR="$(/usr/bin/mktemp -d "$RECOVERY_PARENT/.spelltype-clean.XXXXXX")"
QUARANTINED_ROOT="$WORK_DIR/$(basename "$OUTPUT_ROOT")"
APP_LIST_FILE="$WORK_DIR/apps.nul"
OUTPUT_ID="$(/usr/bin/stat -f '%d:%i' "$OUTPUT_ROOT")"

restore_launch_paths_in_root() {
  local root="$1"
  local seal_list="$WORK_DIR/rollback-seals.nul"
  local sealed launch_dir

  [[ -d "$root" ]] || return 1
  if ! checked_find "$root" seals "$seal_list"; then
    return 1
  fi

  # Validate the complete set before changing any path.
  while IFS= read -r -d '' sealed; do
    launch_dir="$(dirname "$sealed")/MacOS"
    if [[ -e "$launch_dir" || -L "$launch_dir" ]]; then
      return 1
    fi
  done < "$seal_list"

  while IFS= read -r -d '' sealed; do
    launch_dir="$(dirname "$sealed")/MacOS"
    /bin/mv "$sealed" "$launch_dir" || return 1
    [[ -d "$launch_dir" && ! -e "$sealed" ]] || return 1
  done < "$seal_list"
}

root_matches_id() {
  local root="$1"
  [[ -d "$root" && ! -L "$root" \
      && "$(/usr/bin/stat -f '%d:%i' "$root")" == "$OUTPUT_ID" ]]
}

# Derive state from filesystem identity on every invocation. No Boolean can be
# updated atomically with mv, so rollback never trusts one.
rollback() {
  local output_matches=false
  local quarantine_matches=false

  if root_matches_id "$OUTPUT_ROOT"; then
    output_matches=true
  fi
  if root_matches_id "$QUARANTINED_ROOT"; then
    quarantine_matches=true
  fi

  if [[ "$output_matches" == true && "$quarantine_matches" == false \
        && ! -e "$QUARANTINED_ROOT" && ! -L "$QUARANTINED_ROOT" ]]; then
    restore_launch_paths_in_root "$OUTPUT_ROOT"
    return
  fi

  if [[ "$quarantine_matches" != true || "$output_matches" == true \
        || -e "$OUTPUT_ROOT" || -L "$OUTPUT_ROOT" ]]; then
    return 1
  fi

  restore_launch_paths_in_root "$QUARANTINED_ROOT" || return 1
  /bin/mv -n "$QUARANTINED_ROOT" "$(dirname "$OUTPUT_ROOT")/" || return 1
  if [[ -e "$QUARANTINED_ROOT" || ! -d "$OUTPUT_ROOT" \
        || "$(/usr/bin/stat -f '%d:%i' "$OUTPUT_ROOT")" != "$OUTPUT_ID" ]]; then
    return 1
  fi
}

cleanup() {
  local exit_code=$?
  local rollback_result=0
  trap - EXIT INT TERM

  if [[ "$exit_code" -ne 0 ]]; then
    rollback || rollback_result=$?
    if [[ "$rollback_result" -ne 0 ]]; then
      echo "Clean rollback could not prove a complete restoration." >&2
    fi
    echo "Preserving recovery artifacts at $WORK_DIR" >&2
    exit "$exit_code"
  fi

  # A normal exit before the explicit trap removal is not expected. Preserve
  # the work directory rather than guessing whether a mutation completed.
  echo "Preserving unexpected clean recovery state at $WORK_DIR" >&2
  exit 1
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if ! checked_find "$OUTPUT_ROOT" apps "$APP_LIST_FILE"; then
  echo "Could not enumerate app bundles; build output was not moved." >&2
  exit 1
fi
while IFS= read -r -d '' app; do
  "$PROCESS_GUARD" check "$app"
done < "$APP_LIST_FILE"

/bin/mv -n "$OUTPUT_ROOT" "$WORK_DIR/"
if [[ -e "$OUTPUT_ROOT" || ! -d "$QUARANTINED_ROOT" \
      || "$(/usr/bin/stat -f '%d:%i' "$QUARANTINED_ROOT")" != "$OUTPUT_ID" ]]; then
  echo "could not atomically quarantine build output: $OUTPUT_ROOT" >&2
  exit 1
fi

while IFS= read -r -d '' app; do
  relative="${app#"$OUTPUT_ROOT"/}"
  "$PROCESS_GUARD" check "$OUTPUT_ROOT/$relative"
  "$PROCESS_GUARD" check "$QUARANTINED_ROOT/$relative"
done < "$APP_LIST_FILE"

sealed_count=0
while IFS= read -r -d '' app; do
  relative="${app#"$OUTPUT_ROOT"/}"
  quarantined_app="$QUARANTINED_ROOT/$relative"
  if [[ -d "$quarantined_app/Contents/MacOS" ]]; then
    if [[ -e "$quarantined_app/Contents/.SpellType-MacOS-removing" \
          || -L "$quarantined_app/Contents/.SpellType-MacOS-removing" ]]; then
      echo "ambiguous app launch-path seal: $quarantined_app" >&2
      exit 1
    fi
    /bin/mv "$quarantined_app/Contents/MacOS" \
      "$quarantined_app/Contents/.SpellType-MacOS-removing"
    sealed_count=$((sealed_count + 1))
  fi
done < "$APP_LIST_FILE"

while IFS= read -r -d '' app; do
  relative="${app#"$OUTPUT_ROOT"/}"
  "$PROCESS_GUARD" check "$QUARANTINED_ROOT/$relative"
done < "$APP_LIST_FILE"

/usr/bin/touch "$WORK_DIR/.safe-to-retire-clean"
trap - EXIT INT TERM
