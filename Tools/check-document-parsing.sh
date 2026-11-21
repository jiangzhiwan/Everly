#!/bin/sh
# Pure text parsing on the macOS SDK, with no App or network dependency.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -disable-sandbox -sdk "$mac_sdk" -target arm64-apple-macosx14.0 \
  Everly/Domain/DocumentAttachmentLimits.swift \
  Everly/Domain/DocumentAttachmentMetadata.swift \
  Everly/Domain/DocumentExtraction.swift \
  Everly/Services/Documents/*.swift \
  Tools/DocumentParsingCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
