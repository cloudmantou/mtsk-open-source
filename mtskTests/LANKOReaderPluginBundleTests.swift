import Foundation
import XCTest
@testable import mtsk

final class LANKOReaderPluginBundleTests: XCTestCase {
    func testContainsAllRequiredKOReaderPluginFiles() {
        XCTAssertEqual(LANKOReaderPluginBundle.version, "1.3.0")
        let paths = LANKOReaderPluginBundle.files.map(\.relativePath)
        XCTAssertEqual(paths, [
            "hjmy.koplugin/_meta.lua",
            "hjmy.koplugin/hjmy_api.lua",
            "hjmy.koplugin/hjmy_cache.lua",
            "hjmy.koplugin/hjmy_prefetch.lua",
            "hjmy.koplugin/hjmy_xhtml.lua",
            "hjmy.koplugin/main.lua"
        ])
        for file in LANKOReaderPluginBundle.files {
            XCTAssertFalse(file.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, file.relativePath)
            XCTAssertFalse(file.content.lowercased().contains("hqmy"), "不应残留旧拼写 hqmy：\(file.relativePath)")
        }
        let mainLua = LANKOReaderPluginBundle.files.first { $0.relativePath == "hjmy.koplugin/main.lua" }?.content ?? ""
        XCTAssertTrue(mainLua.contains("getFullDataDir"))
        XCTAssertTrue(mainLua.contains("reloadDocument"))
        XCTAssertTrue(mainLua.contains("showSourceSwitchFlow"))
        XCTAssertTrue(mainLua.contains("migrate_book_sdr"))
        XCTAssertTrue(mainLua.contains("sync_progress_async"))
        XCTAssertTrue(mainLua.contains("checkAndUpdatePlugin"))
        XCTAssertTrue(mainLua.contains("promptCatalogJumpDialog"))
        XCTAssertTrue(mainLua.contains("sorting_hint = \"tools\""))
        XCTAssertTrue(mainLua.contains("expects_past_first_page"))
        XCTAssertFalse(mainLua.contains("require(\"lfs\")"))
        XCTAssertFalse(mainLua.contains("require(\"_meta\")"))
        let xhtmlLua = LANKOReaderPluginBundle.files.first { $0.relativePath == "hjmy.koplugin/hjmy_xhtml.lua" }?.content ?? ""
        XCTAssertFalse(xhtmlLua.contains("hjmy-sub"))
        XCTAssertTrue(xhtmlLua.contains("first_paragraph_duplicates_title"))
        XCTAssertTrue(xhtmlLua.contains("fraction_to_utf16"))
        let cacheLua = LANKOReaderPluginBundle.files.first { $0.relativePath == "hjmy.koplugin/hjmy_cache.lua" }?.content ?? ""
        XCTAssertTrue(cacheLua.contains("libs/libkoreader-lfs"))
        let prefetchLua = LANKOReaderPluginBundle.files.first { $0.relativePath == "hjmy.koplugin/hjmy_prefetch.lua" }?.content ?? ""
        XCTAssertTrue(prefetchLua.contains("sync_progress_async"))
        XCTAssertFalse(prefetchLua.contains("require(\"lfs\")"))
        let apiLua = LANKOReaderPluginBundle.files.first { $0.relativePath == "hjmy.koplugin/hjmy_api.lua" }?.content ?? ""
        XCTAssertTrue(apiLua.contains("X-HJMY-Client"))
        XCTAssertTrue(apiLua.contains("/api/v1/koreader/plugin"))
        XCTAssertTrue(apiLua.contains("/api/v1/sources/candidates"))
        XCTAssertTrue(apiLua.contains("/api/v1/sources/switch"))
    }

    func testCRC32MatchesStandardIEEE8023Vector() {
        XCTAssertEqual(LANKOReaderPluginBundle.crc32(Data("123456789".utf8)), 0xCBF43926)
        XCTAssertEqual(LANKOReaderPluginBundle.crc32(Data()), 0x00000000)
    }

    func testZipDataBuildsValidStoredArchiveWithMatchingEntries() {
        let archive = LANKOReaderPluginBundle.zipData()
        let bytes = [UInt8](archive)
        XCTAssertGreaterThan(bytes.count, 100)

        var cursor = 0
        var parsedEntries: [(name: String, content: Data)] = []
        while cursor + 30 <= bytes.count, readLE32(bytes, cursor) == 0x04034B50 {
            let compression = readLE16(bytes, cursor + 8)
            let expectedCRC = readLE32(bytes, cursor + 14)
            let compressedSize = Int(readLE32(bytes, cursor + 18))
            let uncompressedSize = Int(readLE32(bytes, cursor + 22))
            let nameLen = Int(readLE16(bytes, cursor + 26))
            let extraLen = Int(readLE16(bytes, cursor + 28))

            XCTAssertEqual(compression, 0)
            XCTAssertEqual(compressedSize, uncompressedSize)

            let nameStart = cursor + 30
            let nameEnd = nameStart + nameLen
            let dataStart = nameEnd + extraLen
            let dataEnd = dataStart + compressedSize
            XCTAssertLessThanOrEqual(dataEnd, bytes.count)

            let name = String(decoding: bytes[nameStart..<nameEnd], as: UTF8.self)
            let payload = Data(bytes[dataStart..<dataEnd])
            XCTAssertEqual(LANKOReaderPluginBundle.crc32(payload), expectedCRC)
            parsedEntries.append((name: name, content: payload))
            cursor = dataEnd
        }

        XCTAssertEqual(parsedEntries.count, LANKOReaderPluginBundle.files.count)
        for (expected, actual) in zip(LANKOReaderPluginBundle.files, parsedEntries) {
            XCTAssertEqual(actual.name, expected.relativePath)
            XCTAssertEqual(actual.content, Data(expected.content.utf8))
        }

        // Verify End of Central Directory record at archive tail.
        XCTAssertGreaterThanOrEqual(bytes.count, 22)
        let eocdOffset = bytes.count - 22
        XCTAssertEqual(readLE32(bytes, eocdOffset), 0x06054B50)
        XCTAssertEqual(Int(readLE16(bytes, eocdOffset + 8)), LANKOReaderPluginBundle.files.count)
        XCTAssertEqual(Int(readLE16(bytes, eocdOffset + 10)), LANKOReaderPluginBundle.files.count)
        let centralStart = Int(readLE32(bytes, eocdOffset + 16))
        XCTAssertEqual(centralStart, cursor)
        XCTAssertEqual(readLE32(bytes, centralStart), 0x02014B50)
    }

    private func readLE16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private func readLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
