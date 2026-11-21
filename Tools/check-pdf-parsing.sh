#!/bin/sh
# Real PDFKit and Vision checks on the Mac; no iOS SDK, simulator, or provider calls.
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
  Tools/PDFParsingCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
