import Foundation

protocol CharacterCardCoding: Sendable {
    func decode(_ data: Data) throws -> ParsedCharacterCard
    func encode(_ character: EverlyCharacter) throws -> Data
}

/// Parses Character Card V2 JSON and PNG text chunks without exposing transport details.
struct CharacterCardCodec: CharacterCardCoding, Sendable {
    private enum Constants {
        static let pngSignature = Data([137, 80, 78, 71, 13, 10, 26, 10])
        static let preservedFieldsKey = "com.everly.preserved-v2-fields"
    }

    func decode(_ data: Data) throws -> ParsedCharacterCard {
        guard !data.isEmpty else { throw CharacterCardError.fileEmpty }
        if data.starts(with: Constants.pngSignature) {
            return try decodePNG(data)
        }
        return try decodeJSON(data, avatarData: nil)
    }

    func encode(_ character: EverlyCharacter) throws -> Data {
        var extensions = jsonObject(from: character.extensionsJSON) ?? [:]
        let preservedFields = extensions.removeValue(forKey: Constants.preservedFieldsKey) as? [String: Any]

        var cardData: [String: Any] = [
            "name": character.name,
            "description": character.persona,
            "personality": character.status,
            "scenario": character.scenario,
            "first_mes": character.firstMessage,
            "mes_example": character.exampleDialogue,
            "system_prompt": character.systemPrompt,
            "alternate_greetings": character.alternateGreetings,
            "extensions": extensions
        ]

        if let lorebook = jsonObject(from: character.lorebookJSON) {
            cardData["character_book"] = lorebook
        }
        preservedFields?.forEach { key, value in
            cardData[key] = value
        }

        let document: [String: Any] = [
            "spec": "chara_card_v2",
            "spec_version": "2.0",
            "data": cardData
        ]
        guard JSONSerialization.isValidJSONObject(document) else {
            throw CharacterCardError.invalidJSON
        }
        do {
            return try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
        } catch {
            throw CharacterCardError.invalidJSON
        }
    }

    private func decodeJSON(_ data: Data, avatarData: Data?) throws -> ParsedCharacterCard {
        let rootObject: Any
        do {
            rootObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw CharacterCardError.invalidJSON
        }
        guard let root = rootObject as? [String: Any],
              root["spec"] as? String == "chara_card_v2",
              let cardData = root["data"] as? [String: Any] else {
            throw CharacterCardError.unsupportedSpecification
        }

        let name = string(cardData["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CharacterCardError.missingName }

        var extensions = cardData["extensions"] as? [String: Any] ?? [:]
        var preservedFields: [String: Any] = [:]
        for key in ["creator_notes", "post_history_instructions", "tags", "creator", "character_version"] {
            if let value = cardData[key], !(value is NSNull) {
                preservedFields[key] = value
            }
        }
        if !preservedFields.isEmpty {
            extensions[Constants.preservedFieldsKey] = preservedFields
        }

        return ParsedCharacterCard(
            name: name,
            status: string(cardData["personality"]),
            persona: string(cardData["description"]),
            scenario: string(cardData["scenario"]),
            firstMessage: string(cardData["first_mes"]),
            exampleDialogue: string(cardData["mes_example"]),
            systemPrompt: string(cardData["system_prompt"]),
            lorebookJSON: jsonData(cardData["character_book"]),
            alternateGreetings: stringArray(cardData["alternate_greetings"]),
            extensionsJSON: extensions.isEmpty ? nil : jsonData(extensions),
            avatarData: avatarData
        )
    }

    private func decodePNG(_ data: Data) throws -> ParsedCharacterCard {
        guard data.count >= Constants.pngSignature.count,
              data.prefix(Constants.pngSignature.count) == Constants.pngSignature else {
            throw CharacterCardError.invalidPNG
        }

        var offset = Constants.pngSignature.count
        while offset + 12 <= data.count {
            guard let length = unsignedInteger(in: data, at: offset) else {
                throw CharacterCardError.invalidPNG
            }
            let typeStart = offset + 4
            let contentStart = typeStart + 4
            let contentEnd = contentStart + length
            let chunkEnd = contentEnd + 4
            guard length >= 0, chunkEnd <= data.count else {
                throw CharacterCardError.invalidPNG
            }

            let typeData = data.subdata(in: typeStart..<(typeStart + 4))
            let type = String(data: typeData, encoding: .ascii) ?? ""
            let content = data.subdata(in: contentStart..<contentEnd)
            if let cardData = characterMetadata(from: content, chunkType: type) {
                do {
                    return try decodeJSON(cardData, avatarData: data)
                } catch let error as CharacterCardError {
                    throw error == .invalidJSON ? CharacterCardError.invalidPNGMetadata : error
                } catch {
                    throw CharacterCardError.invalidPNGMetadata
                }
            }
            if type == "IEND" { break }
            offset = chunkEnd
        }
        throw CharacterCardError.missingPNGMetadata
    }

    private func characterMetadata(from content: Data, chunkType: String) -> Data? {
        switch chunkType {
        case "tEXt":
            guard let separator = content.firstIndex(of: 0) else { return nil }
            let keyword = String(data: content[..<separator], encoding: .isoLatin1)
            guard keyword == "chara" || keyword == "ccv3" else { return nil }
            let textStart = content.index(after: separator)
            return decodedMetadata(Data(content[textStart...]))
        case "iTXt":
            return internationalTextMetadata(content)
        default:
            return nil
        }
    }

    private func internationalTextMetadata(_ content: Data) -> Data? {
        guard let keywordEnd = content.firstIndex(of: 0) else { return nil }
        let keyword = String(data: content[..<keywordEnd], encoding: .utf8)
        guard keyword == "chara" || keyword == "ccv3" else { return nil }

        var cursor = content.index(after: keywordEnd)
        guard cursor < content.endIndex else { return nil }
        let compressionFlag = content[cursor]
        cursor = content.index(after: cursor)
        guard cursor < content.endIndex else { return nil }
        cursor = content.index(after: cursor)
        guard compressionFlag == 0 else { return nil }

        for _ in 0..<2 {
            guard cursor < content.endIndex,
                  let separator = content[cursor...].firstIndex(of: 0) else { return nil }
            cursor = content.index(after: separator)
        }
        guard cursor <= content.endIndex else { return nil }
        return decodedMetadata(Data(content[cursor...]))
    }

    private func decodedMetadata(_ data: Data) -> Data? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first == "{" {
            return Data(trimmed.utf8)
        }
        return Data(base64Encoded: trimmed, options: [.ignoreUnknownCharacters])
    }

    private func unsignedInteger(in data: Data, at offset: Int) -> Int? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return data[offset..<(offset + 4)].reduce(0) { partial, byte in
            (partial << 8) | Int(byte)
        }
    }

    private func string(_ value: Any?) -> String {
        value as? String ?? ""
    }

    private func stringArray(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap { $0 as? String }
    }

    private func jsonData(_ object: Any?) -> Data? {
        guard let object, !(object is NSNull), JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func jsonObject(from data: Data?) -> [String: Any]? {
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }
}
