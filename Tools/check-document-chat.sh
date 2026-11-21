#!/bin/sh
# Document import, persistence and prompt-context checks on the macOS SDK.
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
  Everly/Services/Documents/*.swift \
  Everly/Services/Media/MediaStore.swift \
  Everly/Services/Memory/ConversationMemoryTypes.swift \
  Everly/Services/Chat/ChatCompletionTypes.swift \
  Everly/Domain/ConfirmedRelationship.swift \
  Everly/Services/Memory/SemanticMemoryIndex.swift \
  Everly/Services/Chat/DirectChatContextBuilder.swift \
  Everly/Services/Chat/GroupChatServices.swift \
  Tools/DocumentChatCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
