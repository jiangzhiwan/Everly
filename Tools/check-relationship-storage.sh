#!/bin/sh
# Runs the relationship state and storage against temporary Mac data.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -disable-sandbox -sdk "$mac_sdk" -target arm64-apple-macosx14.0 \
  Everly/Localization/AppLocalization.swift \
  Everly/Models/PresentationModels.swift \
  Everly/Models/DomainPresentationMapper.swift \
  Everly/Domain/*.swift \
  Everly/Persistence/*.swift \
  Everly/Repositories/RepositoryProtocols.swift \
  Everly/Repositories/SwiftDataConfirmedRelationshipRepository.swift \
  Everly/Repositories/SwiftDataMediaReferences.swift \
  Everly/Repositories/SwiftDataRepositories.swift \
  Everly/Repositories/SwiftDataLocalWorkTracker.swift \
  Everly/Repositories/SwiftDataCharacterActivityRepository.swift \
  Everly/Services/Data/LocalDataService.swift \
  Everly/Services/Diagnostics/EverlyError.swift \
  Everly/Services/Diagnostics/SafeLogger.swift \
  Everly/Services/Media/MediaStore.swift \
  Everly/Services/Memory/ConversationMemoryTypes.swift \
  Everly/Features/Relationships/ViewModels/RelationshipsFeatureViewModel.swift \
  Tools/RelationshipStorageCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
