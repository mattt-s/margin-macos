#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
bundle="$scratch/Margin Verification.app"
ditto "${1:-Margin.app}" "$bundle"
test_id="local.margin.native-test.$(uuidgen)"
plutil -replace CFBundleIdentifier -string "$test_id" "$bundle/Contents/Info.plist"
swiftc -swift-version 5 -O -target arm64-apple-macos13 Tests/Integration/main.swift Sources/AppDelegate.swift Sources/Reader.swift Sources/Speech.swift Sources/Store.swift Sources/Views.swift Sources/Ollama.swift Sources/ModelManager.swift Sources/ModelStorage.swift Sources/PartialResult.swift Sources/Study.swift Sources/StudyView.swift Sources/StudyTheme.swift Sources/RemoteAPI.swift -o "$bundle/Contents/MacOS/Margin"
codesign --force --sign - "$bundle"
python3 Tests/Integration/fixture.py "$scratch/port" >"$scratch/fixture.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true; defaults delete "$test_id" 2>/dev/null || true; rm -rf "$scratch"' EXIT
if [ "${MARGIN_TEST:-}" = engine ] || [ "${MARGIN_TEST:-}" = model-storage ]; then
  python3 scripts/import-ollama.py "$scratch/data/Engine/models" qwen3.5:4b
fi
for i in $(seq 1 100); do [ -f "$scratch/port" ] && break; sleep .1; done
"$bundle/Contents/MacOS/Margin" "$scratch/data" "http://127.0.0.1:$(cat "$scratch/port")"
if [ "${MARGIN_TEST:-}" = study-design ]; then
  MARGIN_TEST=study-boundaries "$bundle/Contents/MacOS/Margin" "$scratch/boundaries" "http://127.0.0.1:$(cat "$scratch/port")"
  MARGIN_TEST=divider-restore "$bundle/Contents/MacOS/Margin" "$scratch/boundaries" "http://127.0.0.1:$(cat "$scratch/port")"
elif [ "${MARGIN_TEST:-}" = study-boundaries ] || [ "${MARGIN_TEST:-}" = study-panel ] || [ "${MARGIN_TEST:-}" = analysis-reveal ]; then
  MARGIN_TEST=divider-restore "$bundle/Contents/MacOS/Margin" "$scratch/data" "http://127.0.0.1:$(cat "$scratch/port")"
fi
