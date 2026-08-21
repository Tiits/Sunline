#!/usr/bin/env bash
#
# Verify that OFP extraction reproduces the committed positioned-text fixture on
# the iOS Simulator, not just on macOS.
#
# Why this exists: the extractor depends on PDFKit's *layout engine*
# (selection geometry), which is a different implementation on iOS than on
# macOS. The `swift test` suite runs on macOS only, and the SunlineImport
# package's auto-generated xcodebuild scheme reports "empty supported platforms",
# so `xcodebuild test -destination 'platform=iOS Simulator,...'` will not target
# iOS. Until an iOS unit-test target exists (it belongs with the import UI in a
# later part), this script gives a repeatable iOS parity check: it compiles the
# real extraction pipeline for the simulator, runs it there via `simctl spawn`,
# and compares the produced fixture's SHA-256 to the committed one.
#
# Like the extraction test, it SKIPS cleanly (exit 0) when the local OFP PDF is
# absent, so it is safe to call from any environment.
#
# Usage: tools/verify_ios_extraction.sh ["iPhone 16" | <sim-udid>]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PDF="$ROOT/Fixtures/local/LX19_OFP.pdf"
FIXTURE="$ROOT/Packages/SunlineCore/Tests/SunlineCoreTests/Fixtures/lx19_ofp.postext.json"
DEVICE="${1:-iPhone 16}"
TARGET="arm64-apple-ios18.0-simulator"

if [[ ! -f "$PDF" ]]; then
  echo "skip: no local OFP PDF at $PDF — iOS extraction check skipped"
  exit 0
fi

# The real pipeline sources, assembled into one module (cross-module imports
# stripped) so they can be compiled standalone for the simulator.
SOURCES=(
  "Packages/SunlineCore/Sources/SunlineCore/OFP/PositionedText.swift"
  "Packages/SunlineCore/Sources/SunlineCore/OFP/OFPImportError.swift"
  "Packages/SunlineCore/Sources/SunlineCore/OFP/OFPTableLocator.swift"
  "Packages/SunlineCore/Sources/SunlineCore/OFP/OFPFixtureRedaction.swift"
  "Packages/SunlineImport/Sources/SunlineImport/PDFPositionedTextExtractor.swift"
)

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
for src in "${SOURCES[@]}"; do
  grep -vE '^import SunlineCore$|^import SunlineImport$' "$ROOT/$src" \
    > "$WORK/$(basename "$src")"
done

cat > "$WORK/main.swift" <<'SWIFT'
import CryptoKit
import Foundation
import PDFKit

func run() {
    let doc = try! PDFPositionedTextExtractor.extract(
        pdfAt: URL(fileURLWithPath: CommandLine.arguments[1]))
    let redacted = OFPFixtureRedaction.redactedForFixture(doc)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var data = try! encoder.encode(redacted)
    data.append(0x0A)
    print(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
}
run()
SWIFT

echo "compiling extraction pipeline for $TARGET…"
xcrun -sdk iphonesimulator swiftc -swift-version 5 -O -target "$TARGET" \
  "$WORK"/*.swift -o "$WORK/probe_ios"

echo "booting $DEVICE…"
xcrun simctl boot "$DEVICE" 2>/dev/null || true

IOS_SHA="$(xcrun simctl spawn "$DEVICE" "$WORK/probe_ios" "$PDF")"
COMMITTED_SHA="$(shasum -a 256 "$FIXTURE" | cut -d' ' -f1)"

echo "iOS-sim fixture SHA-256:  $IOS_SHA"
echo "committed fixture SHA-256: $COMMITTED_SHA"
if [[ "$IOS_SHA" == "$COMMITTED_SHA" ]]; then
  echo "PASS: iOS extraction reproduces the committed fixture byte-for-byte."
else
  echo "FAIL: iOS extraction diverges from the committed fixture." >&2
  exit 1
fi
