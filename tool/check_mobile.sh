#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 || ( "$1" != android && "$1" != ios ) ]]; then
  echo "Usage: FLUTTER_BIN=/path/to/flutter bash tool/check_mobile.sh android|ios device-id [prepare|test|build|cleanup]" >&2
  exit 2
fi

platform="$1"
device="$2"
package_root="$(cd "$(dirname "$0")/.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
phase="${3:-all}"
case "$phase" in
  all|prepare|test|build|cleanup) ;;
  *) echo "Unknown mobile check phase." >&2; exit 2 ;;
esac
if [[ "$phase" == all ]]; then
  workspace="$(mktemp -d "${TMPDIR:-/tmp}/ndjson-mobile.XXXXXX")"
else
  workspace="${NDJSON_MOBILE_WORKSPACE:?Set NDJSON_MOBILE_WORKSPACE for separate phases}"
fi
cleanup() {
  if [[ -f "$workspace/app-started" ]]; then
    (cd "$workspace/app" && "$flutter_bin" install --uninstall-only -d "$device") || true
  fi
}
if [[ "$phase" == cleanup ]]; then
  if [[ ! -f "$workspace/.ndjson-mobile-check" ]]; then
    echo "Refusing to remove an unrecognized workspace." >&2
    exit 2
  fi
  trap 'rm -rf "$workspace"' EXIT
elif [[ "$phase" == all ]]; then
  trap 'cleanup; rm -rf "$workspace"' EXIT
fi

prepare() {
  if [[ -e "$workspace" && ( ! -d "$workspace" || -n "$(ls -A "$workspace")" ) ]]; then
    echo "Mobile checks require an empty workspace." >&2
    exit 2
  fi
  mkdir -p "$workspace"
  touch "$workspace/.ndjson-mobile-check"
  "$flutter_bin" create --no-pub --platforms="$platform" --project-name ndjson_mobile_check "$workspace/app"
  cat > "$workspace/app/pubspec.yaml" <<YAML
name: ndjson_mobile_check
version: 1.0.0+1
publish_to: none
environment:
  sdk: ^3.10.0
dependencies:
  flutter:
    sdk: flutter
  ndjson_ingest:
    path: '$package_root'
  sqlite3: ^3.9.1
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
YAML
  mkdir -p "$workspace/app/integration_test"
  cp "$package_root/tool/mobile/import_test.dart.txt" "$workspace/app/integration_test/import_test.dart"
  cd "$workspace/app"
  "$flutter_bin" pub get
}
run_test() {
  cd "$workspace/app"
  touch "$workspace/app-started"
  if [[ "$platform" == ios ]]; then
    "$flutter_bin" test integration_test/import_test.dart -d "$device" --reporter expanded --verbose
  else
    "$flutter_bin" test integration_test/import_test.dart -d "$device" --reporter expanded
  fi
}
build() {
  cd "$workspace/app"
  if [[ "$platform" == android ]]; then
    "$flutter_bin" build apk --release --target=integration_test/import_test.dart
  else
    "$flutter_bin" build ios --release --no-codesign --target=integration_test/import_test.dart
  fi
}
case "$phase" in
  all) prepare; run_test; build ;;
  prepare) prepare ;;
  test) run_test ;;
  build) build ;;
  cleanup) cleanup ;;
esac
