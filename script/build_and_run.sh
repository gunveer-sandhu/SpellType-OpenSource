#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
case "$MODE" in
  run|--debug|debug|--logs|logs|--telemetry|telemetry|--verify|verify) ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
APP_BUNDLE="$ROOT_DIR/.build/Build/Products/Debug/SpellType.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/SpellType"
APP_PROCESS_GUARD="$ROOT_DIR/scripts/app_bundle_process_guard.sh"
DEBUG_MODEL_BUNDLE="${SPELLTYPE_DEBUG_MODEL_BUNDLE:-}"
DEBUG_MODEL_BUNDLE_ARGUMENT="--spelltype-debug-model-bundle"

if [[ -n "$DEBUG_MODEL_BUNDLE" ]] && [[ "$DEBUG_MODEL_BUNDLE" != /* || ! -d "$DEBUG_MODEL_BUNDLE" ]]; then
  echo "SPELLTYPE_DEBUG_MODEL_BUNDLE must be an existing absolute directory" >&2
  exit 2
fi

"$APP_PROCESS_GUARD" stop "$APP_BUNDLE"
make -C "$ROOT_DIR" build DERIVED_DATA=.build

open_app() {
  local command=(/usr/bin/open -n)
  if [[ "${SPELLTYPE_ENABLE_LOCAL_DIAGNOSTICS:-}" == 1 ]]; then
    command+=(--env SPELLTYPE_ENABLE_LOCAL_DIAGNOSTICS=1)
  fi
  command+=("$APP_BUNDLE")
  if [[ -n "$DEBUG_MODEL_BUNDLE" ]]; then
    command+=(--args "$DEBUG_MODEL_BUNDLE_ARGUMENT" "$DEBUG_MODEL_BUNDLE")
  fi
  "${command[@]}"
}

verify_process() {
  for _ in {1..40}; do
    if "$APP_PROCESS_GUARD" running "$APP_BUNDLE"; then
      return 0
    fi
    sleep 0.25
  done
  echo "The local SpellType build did not remain running after launch" >&2
  return 1
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    debug_command=(lldb -- "$APP_BINARY")
    if [[ -n "$DEBUG_MODEL_BUNDLE" ]]; then
      debug_command+=("$DEBUG_MODEL_BUNDLE_ARGUMENT" "$DEBUG_MODEL_BUNDLE")
    fi
    "${debug_command[@]}"
    ;;
  --logs|logs|--telemetry|telemetry)
    open_app
    predicate_path="${APP_BINARY//\\/\\\\}"
    predicate_path="${predicate_path//\"/\\\"}"
    /usr/bin/log stream --info --style compact \
      --predicate "processImagePath == \"$predicate_path\""
    ;;
  --verify|verify)
    open_app
    verify_process
    ;;
esac
