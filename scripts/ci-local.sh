#!/usr/bin/env bash
# Local mirror of .github/workflows/ios-tests.yml — run this instead of
# hosted GitHub Actions when billing / spending limits block runners.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail=0

echo "== Regression lint =="

echo "-- brand = nil (must be brand = \"\") --"
if rg -n --glob '*.swift' 'brand[[:space:]]*=[[:space:]]*nil' ios/; then
  echo "FAIL: Found brand = nil — NotchQuickState.brand is non-optional String"
  fail=1
else
  echo "ok: no brand = nil"
fi

echo "-- undeclared live-watch presentation flags --"
if rg -n --glob '*.swift' \
  '\.(showBoatFactsLiveWatch|showWayLiveWatch|showWayPersonHandoff)[[:space:]]*=' \
  ios/PPSRVINCheckV2; then
  echo "FAIL: Found undeclared presentation-flag assignment"
  fail=1
else
  echo "ok: no undeclared live-watch flag assignments"
fi

echo "-- Config EXPO_PUBLIC secrets must stay empty in source --"
if rg -n --glob 'Config.swift' \
  'EXPO_PUBLIC_[A-Z0-9_]+[[:space:]]*=[[:space:]]*"[^"]+"' \
  ios/PPSRVINCheckV2; then
  echo "FAIL: Found non-empty EXPO_PUBLIC literal in Config.swift"
  fail=1
else
  echo "ok: Config EXPO_PUBLIC literals empty"
fi

echo
if [[ "$fail" -ne 0 ]]; then
  echo "Regression lint FAILED"
  exit 1
fi
echo "Regression lint PASSED"

if command -v xcodebuild >/dev/null 2>&1; then
  echo
  echo "== iOS unit tests (xcodebuild) =="
  DEVICES="$(xcrun simctl list devices available 2>/dev/null || true)"
  if echo "$DEVICES" | grep -F 'iPhone 16 (' >/dev/null; then
    DEST='platform=iOS Simulator,name=iPhone 16'
  elif echo "$DEVICES" | grep -F 'iPhone 16 Pro (' >/dev/null; then
    DEST='platform=iOS Simulator,name=iPhone 16 Pro'
  else
    NAME="$(echo "$DEVICES" | awk -F '[()]' '/iPhone / && /Booted|Shutdown/ {gsub(/^ +| +$/, "", $1); print $1; exit}')"
    DEST="platform=iOS Simulator,name=${NAME:-iPhone 16}"
  fi
  echo "Using destination: $DEST"
  xcodebuild test \
    -project ios/PPSRVINCheckV2.xcodeproj \
    -scheme PPSRVINCheckV2 \
    -destination "$DEST" \
    -only-testing:PPSRVINCheckV2Tests
else
  echo
  echo "== iOS unit tests SKIPPED (no xcodebuild on this machine) =="
  echo "Run on a Mac with Xcode, or re-enable hosted CI after billing is restored."
fi

echo
echo "ci-local complete"
