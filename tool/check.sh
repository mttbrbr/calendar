#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export FLUTTER_SUPPRESS_ANALYTICS=true
if [[ -d "$PWD/.tools/android-sdk" && -z "${ANDROID_HOME:-}" ]]; then
  export ANDROID_HOME="$PWD/.tools/android-sdk"
  export ANDROID_SDK_ROOT="$ANDROID_HOME"
fi
flutter pub get --enforce-lockfile
dart --suppress-analytics format --output=none --set-exit-if-changed apps/calendar/lib apps/calendar/test packages test
python3 tool/check_boundaries.py
python3 -m unittest discover -s tool/iana -p 'test_*.py'
flutter analyze --no-pub
# Run from the Flutter application so native SQLite assets are built for tests.
cd apps/calendar
flutter test --no-pub ../../packages/*/test test
# Host-zone regressions need separate processes: the VM snapshots the local
# timezone. These exercise actual pickers/gestures, including a skipped date.
for calendar_test_zone in Europe/Rome Pacific/Apia; do
  TZ="$calendar_test_zone" flutter test --no-pub test/civil_datetime_test.dart
done
