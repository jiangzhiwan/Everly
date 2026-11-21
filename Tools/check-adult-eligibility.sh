#!/bin/sh
# Exercise age confirmation and its local record without launching the app.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -disable-sandbox -sdk "$mac_sdk" -target arm64-apple-macosx14.0 \
  Everly/Domain/AdultEligibility.swift \
  Everly/Persistence/EverlyStorageLocation.swift \
  Everly/Persistence/AdultConfirmationStore.swift \
  Everly/Localization/AppLocalization.swift \
  Everly/Services/Diagnostics/EverlyError.swift \
  Everly/Features/Profile/ViewModels/AdultGateViewModel.swift \
  Tools/AdultEligibilityCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
