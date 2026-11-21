#!/bin/sh
# Runs a storage component check on the Mac host, not the iOS App or an emulator.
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
  Everly/Domain/CharacterLock.swift \
  Everly/Domain/RelationshipGrowth.swift \
  Everly/Domain/ConfirmedRelationship.swift \
  Everly/Domain/ConversationHistory.swift \
  Everly/Domain/DocumentAttachmentMetadata.swift \
  Everly/Domain/DocumentExtraction.swift \
  Everly/Domain/DocumentIndex.swift \
  Everly/Domain/LocalWork.swift \
  Everly/Domain/CharacterActivity.swift \
  Everly/Services/Diagnostics/EverlyError.swift \
  Everly/Persistence/DocumentAttachmentRecord.swift \
  Everly/Persistence/MemoryMetadataRecord.swift \
  Everly/Persistence/CharacterLockRecord.swift \
  Everly/Persistence/ConfirmedRelationshipRecords.swift \
  Everly/Persistence/EverlyStorageLocation.swift \
  Everly/Persistence/CharacterIdentityRecord.swift \
  Everly/Persistence/CharacterActivityRecords.swift \
  Everly/Domain/ChatEvent.swift \
  Everly/Persistence/ChatEventRecord.swift \
  Everly/Persistence/EverlySchema.swift \
  Everly/Persistence/DocumentExtractionRecord.swift \
  Everly/Persistence/DocumentIndexRecord.swift \
  Everly/Persistence/VisibleContentVectorRecord.swift \
  Everly/Domain/ChatExcerpt.swift \
  Everly/Persistence/ChatExcerptRecord.swift \
  Everly/Persistence/RelationshipGrowthRecord.swift \
  Everly/Persistence/GroupMessageAudienceRecord.swift \
  Everly/Persistence/LocalWorkRecord.swift \
  Everly/Persistence/SwiftDataConversationHistory.swift \
  Tools/ConversationHistoryCheck.swift \
  -o "$check_dir/check"
"$check_dir/check"
