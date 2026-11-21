#!/bin/sh
# Verifies local file storage on the Mac host without starting the app.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -disable-sandbox -sdk "$mac_sdk" -target arm64-apple-macosx14.0 \
  Everly/Localization/AppLocalization.swift \
  Everly/Domain/AdultEligibility.swift \
  Everly/Domain/CharacterIdentity.swift \
  Everly/Domain/EverlyDomainModels.swift \
  Everly/Domain/DocumentAttachmentLimits.swift \
  Everly/Services/Diagnostics/EverlyError.swift \
  Everly/Services/Media/MediaStore.swift \
  Tools/MediaStorageCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
