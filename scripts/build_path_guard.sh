#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-}"
LEFT_PATH="${2:-}"
RIGHT_PATH="${3:-}"

is_safe_absolute_path() {
  local path="$1"
  [[ "$path" == /* && "$path" != "/" && "$path" != *$'\n'* \
      && "$path" != *$'\r'* && "$path" != *$'\t'* \
      && "$path" != */../* && "$path" != */./* \
      && "$path" != */.. && "$path" != */. ]]
}

if [[ "$MODE" != "disjoint" && "$MODE" != "contains" \
      && "$MODE" != "within" && "$MODE" != "build-root" ]] \
    || ! is_safe_absolute_path "$LEFT_PATH" \
    || ! is_safe_absolute_path "$RIGHT_PATH"; then
  echo "usage: $0 <disjoint|contains|within|build-root> /absolute/path /absolute/path" >&2
  exit 2
fi

LEFT_PATH="${LEFT_PATH%/}"
RIGHT_PATH="${RIGHT_PATH%/}"

entry_id() {
  /usr/bin/stat -f '%d:%i' "$1"
}

# Describe an intended directory without creating it. The existing anchor is
# identified by device/inode rather than spelling, so macOS firmlinks such as
# /Users and /System/Volumes/Data/Users compare as the same filesystem entry.
describe_path() {
  local requested="$1"
  local cursor="$requested"
  local suffix=""
  local component

  while [[ ! -d "$cursor" ]]; do
    if [[ -e "$cursor" || -L "$cursor" ]]; then
      echo "path component is not a directory: $cursor" >&2
      return 2
    fi
    component="$(basename "$cursor")"
    suffix="$component${suffix:+/$suffix}"
    cursor="$(dirname "$cursor")"
    if [[ "$cursor" == "/" ]]; then
      break
    fi
  done

  if [[ ! -d "$cursor" ]]; then
    echo "cannot resolve an existing directory ancestor for $requested" >&2
    return 2
  fi

  DESCRIBED_ANCHOR="$(cd "$cursor" && pwd -P)"
  DESCRIBED_ANCHOR_ID="$(entry_id "$DESCRIBED_ANCHOR")"
  DESCRIBED_SUFFIX="$suffix"
}

# If the inode identified by $1 is an ancestor of the physical directory $2,
# return the relative path from that inode to $2.
relative_from_ancestor() {
  local ancestor_id="$1"
  local cursor="$2"
  local relative=""
  local parent

  while true; do
    if [[ "$(entry_id "$cursor")" == "$ancestor_id" ]]; then
      RELATIVE_PATH="$relative"
      return 0
    fi
    parent="$(dirname "$cursor")"
    if [[ "$parent" == "$cursor" ]]; then
      return 1
    fi
    relative="$(basename "$cursor")${relative:+/$relative}"
    cursor="$parent"
  done
}

paths_overlap_from_common_anchor() {
  local left="$1"
  local right="$2"

  [[ "$left" == "$right" || -z "$left" || -z "$right" \
      || "$left" == "$right"/* || "$right" == "$left"/* ]]
}

describe_path "$LEFT_PATH"
LEFT_ANCHOR="$DESCRIBED_ANCHOR"
LEFT_ANCHOR_ID="$DESCRIBED_ANCHOR_ID"
LEFT_SUFFIX="$DESCRIBED_SUFFIX"

describe_path "$RIGHT_PATH"
RIGHT_ANCHOR="$DESCRIBED_ANCHOR"
RIGHT_ANCHOR_ID="$DESCRIBED_ANCHOR_ID"
RIGHT_SUFFIX="$DESCRIBED_SUFFIX"

paths_overlap() {
  local left_from_common
  local right_from_common

  if [[ "$LEFT_ANCHOR_ID" == "$RIGHT_ANCHOR_ID" ]]; then
    paths_overlap_from_common_anchor "$LEFT_SUFFIX" "$RIGHT_SUFFIX"
    return
  fi

  if relative_from_ancestor "$LEFT_ANCHOR_ID" "$RIGHT_ANCHOR"; then
    left_from_common="$LEFT_SUFFIX"
    right_from_common="$RELATIVE_PATH${RIGHT_SUFFIX:+/$RIGHT_SUFFIX}"
    paths_overlap_from_common_anchor "$left_from_common" "$right_from_common"
    return
  fi

  if relative_from_ancestor "$RIGHT_ANCHOR_ID" "$LEFT_ANCHOR"; then
    left_from_common="$RELATIVE_PATH${LEFT_SUFFIX:+/$LEFT_SUFFIX}"
    right_from_common="$RIGHT_SUFFIX"
    paths_overlap_from_common_anchor "$left_from_common" "$right_from_common"
    return
  fi

  return 1
}

right_is_strict_descendant() {
  local left_from_common
  local right_from_common

  if [[ "$LEFT_ANCHOR_ID" == "$RIGHT_ANCHOR_ID" ]]; then
    left_from_common="$LEFT_SUFFIX"
    right_from_common="$RIGHT_SUFFIX"
  elif relative_from_ancestor "$LEFT_ANCHOR_ID" "$RIGHT_ANCHOR"; then
    left_from_common="$LEFT_SUFFIX"
    right_from_common="$RELATIVE_PATH${RIGHT_SUFFIX:+/$RIGHT_SUFFIX}"
  else
    return 1
  fi

  if [[ -z "$left_from_common" ]]; then
    [[ -n "$right_from_common" ]]
  else
    [[ "$right_from_common" == "$left_from_common"/* ]]
  fi
}

if [[ "$MODE" == "disjoint" ]]; then
  if paths_overlap; then
    echo "paths must be physically disjoint: $LEFT_PATH and $RIGHT_PATH" >&2
    exit 1
  fi
  exit 0
fi

if [[ "$MODE" == "within" || "$MODE" == "build-root" ]]; then
  if ! right_is_strict_descendant; then
    echo "$RIGHT_PATH must be a strict physical descendant of $LEFT_PATH" >&2
    exit 1
  fi
  if [[ "$MODE" == "build-root" ]]; then
    # Check the resolved existing anchor as well as the unresolved suffix. This
    # rejects aliases into an app bundle and every case spelling of `.app` on
    # the default case-insensitive macOS filesystem.
    EFFECTIVE_RIGHT_PATH="$RIGHT_ANCHOR${RIGHT_SUFFIX:+/$RIGHT_SUFFIX}/"
    case "$EFFECTIVE_RIGHT_PATH" in
      *.[aA][pP][pP]/*)
        echo "build output paths must not be inside an app bundle: $RIGHT_PATH" >&2
        exit 1
        ;;
    esac
  fi
  exit 0
fi

if [[ ! -d "$LEFT_PATH" || ! -d "$RIGHT_PATH" ]]; then
  echo "contains requires two existing directories" >&2
  exit 2
fi

LEFT_PHYSICAL="$(cd "$LEFT_PATH" && pwd -P)"
RIGHT_PHYSICAL="$(cd "$RIGHT_PATH" && pwd -P)"
LEFT_ID="$(entry_id "$LEFT_PHYSICAL")"
if ! relative_from_ancestor "$LEFT_ID" "$RIGHT_PHYSICAL" \
    || [[ -z "$RELATIVE_PATH" ]]; then
  echo "$RIGHT_PATH must be physically contained by $LEFT_PATH" >&2
  exit 1
fi
