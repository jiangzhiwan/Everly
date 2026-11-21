import Foundation
import XCTest
@testable import Everly

final class LocalizationTests: XCTestCase {
    private let languages = AppLocalization.supportedLanguageCodes

    func testEverySupportedLanguageContainsTheSameProductStrings() throws {
        let tables = try Dictionary(
            uniqueKeysWithValues: languages.map { language in
                (language, try stringsTable(language: language, name: "Localizable"))
            }
        )
        let simplifiedKeys = Set(try XCTUnwrap(tables["zh-Hans"]?.keys))

        XCTAssertFalse(simplifiedKeys.isEmpty)
        for language in languages {
            XCTAssertEqual(Set(try XCTUnwrap(tables[language]?.keys)), simplifiedKeys, language)
        }
    }

    func testKeyInterfaceCopyIsTranslated() {
        XCTAssertEqual(localized("消息", language: "zh-Hans"), "消息")
        XCTAssertEqual(localized("消息", language: "zh-Hant"), "訊息")
        XCTAssertEqual(localized("消息", language: "en"), "Messages")
        XCTAssertEqual(localized("还没有会话", language: "zh-Hant"), "還沒有對話")
        XCTAssertEqual(localized("还没有会话", language: "en"), "No Conversations Yet")
        XCTAssertEqual(localized("本地存储暂不可用，请稍后重试。", language: "en"),
                       "Local storage is temporarily unavailable. Try again later.")
    }

    func testEverySupportedLanguageContainsPermissionPurposeStrings() throws {
        let requiredKeys: Set<String> = [
            "NSCameraUsageDescription",
            "NSPhotoLibraryUsageDescription",
            "NSPhotoLibraryAddUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSLocationWhenInUseUsageDescription",
            "NSCalendarsFullAccessUsageDescription",
            "NSHealthShareUsageDescription",
            "NSLocalNetworkUsageDescription"
        ]

        for language in languages {
            let table = try stringsTable(language: language, name: "InfoPlist")
            XCTAssertTrue(requiredKeys.isSubset(of: Set(table.keys)), language)
            XCTAssertTrue(requiredKeys.allSatisfy { !(table[$0] ?? "").isEmpty }, language)
        }
    }

    private func localized(_ key: String, language: String) -> String {
        AppLocalization.string(key, languageCode: language, bundle: .main)
    }

    private func stringsTable(language: String, name: String) throws -> [String: String] {
        let languageURL = try XCTUnwrap(Bundle.main.url(forResource: language, withExtension: "lproj"))
        let tableURL = languageURL.appendingPathComponent("\(name).strings")
        let data = try Data(contentsOf: tableURL)
        let propertyList = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try XCTUnwrap(propertyList as? [String: String])
    }
}
