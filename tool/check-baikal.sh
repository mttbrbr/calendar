#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../apps/calendar"
export CALENDAR_BAIKAL_URL="${CALENDAR_BAIKAL_URL:-http://127.0.0.1:8089/dav.php/}"
flutter test --no-pub ../../test/baikal_integration_test.dart
