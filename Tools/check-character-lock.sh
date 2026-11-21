#!/bin/sh
# Tests the character use cases and SwiftData repositories with temporary Mac storage.
set -eu
cd "$(dirname "$0")/.."
check_dir=$(mktemp -d)
trap 'rm -rf "$check_dir"' EXIT
mac_sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc -disable-sandbox -sdk "$mac_sdk" -target arm64-apple-macosx14.0 \
  Everly/Localization/AppLocalization.swift \
  Everly/Models/PresentationModels.swift \
  Everly/Domain/*.swift \
  Everly/Persistence/*.swift \
  Everly/Repositories/RepositoryProtocols.swift \
  Everly/Repositories/SwiftDataConfirmedRelationshipRepository.swift \
  Everly/Repositories/SwiftDataMediaReferences.swift \
  Everly/Repositories/SwiftDataRepositories.swift \
  Everly/Repositories/SwiftDataLocalWorkTracker.swift \
  Everly/Repositories/SwiftDataCharacterActivityRepository.swift \
  Everly/Services/Characters/CharacterCardTypes.swift \
  Everly/Services/Characters/CharacterDraftAssistant.swift \
  Everly/Services/Characters/CharacterLifecycleService.swift \
  Everly/Services/Chat/ChatCompletionTypes.swift \
  Everly/Domain/ConfirmedRelationship.swift \
  Everly/Services/Memory/SemanticMemoryIndex.swift \
  Everly/Services/Chat/DirectChatContextBuilder.swift \
  Everly/Services/Chat/GroupChatServices.swift \
  Everly/Services/Diagnostics/EverlyError.swift \
  Everly/Services/Diagnostics/SafeLogger.swift \
  Everly/Services/Media/MediaStore.swift \
  Everly/Services/Media/PhotoLibraryImageLoader.swift \
  Everly/Services/Memory/ConversationMemoryTypes.swift \
  Everly/Services/Models/ModelServiceTypes.swift \
  Everly/Features/Relationships/ViewModels/CharacterManagementViewModel.swift \
  Tools/CharacterLockCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
