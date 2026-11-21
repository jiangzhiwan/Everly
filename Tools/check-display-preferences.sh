#!/bin/sh
# Checks the settings view model using a temporary preferences domain on the Mac.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -disable-sandbox -sdk "$mac_sdk" -target arm64-apple-macosx14.0 \
  Everly/Localization/AppLocalization.swift \
  Everly/Domain/DisplayPreferences.swift \
  Everly/Persistence/DisplayPreferencesStore.swift \
  Everly/Features/Settings/ViewModels/DisplaySettingsViewModel.swift \
  Tools/DisplayPreferencesCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
