#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-}"
APP_BUNDLE="${2:-}"

if [[ "$MODE" != "check" && "$MODE" != "stop" \
      && "$MODE" != "running" && "$MODE" != "classify" ]] \
    || [[ "$APP_BUNDLE" != /* ]]; then
  echo "usage: $0 <check|stop|running|classify> /absolute/path/to/App.app" >&2
  exit 2
fi

APP_BUNDLE="${APP_BUNDLE%/}"
if [[ -z "$APP_BUNDLE" || "$APP_BUNDLE" == "/" \
      || "$APP_BUNDLE" != *.app || "$APP_BUNDLE" == *$'\n'* ]]; then
  echo "refusing unsafe app-bundle path: $APP_BUNDLE" >&2
  exit 2
fi
APP_NAME="$(basename "$APP_BUNDLE" .app)"
APP_BUNDLE_BASENAME="$(basename "$APP_BUNDLE")"

physical_path() {
  local path="$1"
  local parent
  local parent_physical

  if [[ -d "$path" ]]; then
    (cd "$path" && pwd -P)
    return
  fi

  parent="$(dirname "$path")"
  if [[ -d "$parent" ]]; then
    parent_physical="$(cd "$parent" && pwd -P)"
    printf '%s/%s\n' "$parent_physical" "$(basename "$path")"
    return
  fi

  printf '%s\n' "$path"
}

APP_BUNDLE_PHYSICAL="$(physical_path "$APP_BUNDLE")"
APP_BUNDLE_ID=""
if [[ -d "$APP_BUNDLE" ]]; then
  APP_BUNDLE_ID="$(/usr/bin/stat -f '%d:%i' "$APP_BUNDLE")"
fi

executable_is_physically_within_bundle() {
  local executable="$1"
  local cursor
  local parent

  [[ -n "$APP_BUNDLE_ID" && -e "$executable" ]] || return 1
  if [[ -d "$executable" ]]; then
    cursor="$(cd "$executable" && pwd -P)"
  else
    cursor="$(cd "$(dirname "$executable")" && pwd -P)"
  fi

  while true; do
    if [[ "$(/usr/bin/stat -f '%d:%i' "$cursor")" == "$APP_BUNDLE_ID" ]]; then
      return 0
    fi
    parent="$(dirname "$cursor")"
    [[ "$parent" != "$cursor" ]] || return 1
    cursor="$parent"
  done
}

classify_bundle_pids() {
  while read -r pid executable || [[ -n "${pid:-}" ]]; do
    [[ "$pid" =~ ^[0-9]+$ ]] || continue
    case "$executable" in
      "$APP_BUNDLE"/*)
        printf '%s\n' "$pid"
        continue
        ;;
    esac
    case "$executable" in
      */"$APP_BUNDLE_BASENAME"/*) ;;
      *) continue ;;
    esac
    executable="$(physical_path "$executable")"
    case "$executable" in
      "$APP_BUNDLE_PHYSICAL"/*)
        printf '%s\n' "$pid"
        continue
        ;;
    esac
    if executable_is_physically_within_bundle "$executable"; then
      printf '%s\n' "$pid"
    fi
  done
}

if [[ "$MODE" == "classify" ]]; then
  classify_bundle_pids
  exit 0
fi

running_bundle_pids() {
  /bin/ps -axo pid=,comm= | classify_bundle_pids
}

PIDS="$(running_bundle_pids)"

if [[ "$MODE" == "running" ]]; then
  [[ -n "$PIDS" ]]
  exit
fi

if [[ "$MODE" == "check" ]]; then
  if [[ -n "$PIDS" ]]; then
    echo \
      "Refusing to rebuild $APP_BUNDLE while its process is running (PID(s): ${PIDS//$'\n'/, })." \
      >&2
    exit 1
  fi
  exit 0
fi

if [[ -z "$PIDS" ]]; then
  exit 0
fi

echo "Stopping the existing $APP_NAME process before replacing its bundle..."
/bin/kill -TERM $PIDS >/dev/null 2>&1 || true

for ((attempt = 0; attempt < 50; attempt += 1)); do
  PIDS="$(running_bundle_pids)"
  if [[ -z "$PIDS" ]]; then
    exit 0
  fi
  sleep 0.1
done

echo "$APP_NAME did not stop after SIGTERM; sending SIGKILL." >&2
/bin/kill -KILL $PIDS >/dev/null 2>&1 || true

for ((attempt = 0; attempt < 20; attempt += 1)); do
  PIDS="$(running_bundle_pids)"
  if [[ -z "$PIDS" ]]; then
    exit 0
  fi
  sleep 0.1
done

echo "Refusing to rebuild while $APP_NAME is still running from $APP_BUNDLE." >&2
exit 1
