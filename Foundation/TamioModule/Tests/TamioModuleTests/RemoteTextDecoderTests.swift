//
//  RemoteTextDecoderTests.swift
//  TamioModuleTests
//
//  A server's output read as text, however the network cuts it into pieces.
//

import NSRemoteShell
import XCTest

final class RemoteTextDecoderTests: XCTestCase {
    /// One to four byte characters: what btop draws with, Chinese, emoji.
    private let sample = "CPU ⣿⣿⡇ 0% │ é 中文 🚀\r\n"

    private func decode(_ pieces: [[UInt8]]) -> String {
        let decoder = NSRemoteTextDecoder()
        return pieces.map { read($0, with: decoder) }.joined() + decoder.finish()
    }

    /// Takes bytes: a bare literal would reach the pointer as an array of Int.
    private func read(_ bytes: [UInt8], with decoder: NSRemoteTextDecoder) -> String {
        decoder.decode(bytes, length: UInt(bytes.count))
    }

    func testACutAnywhereReadsTheSame() {
        let bytes = Array(sample.utf8)
        for first in 0 ... bytes.count {
            for second in first ... bytes.count {
                let pieces = [Array(bytes[..<first]), Array(bytes[first ..< second]), Array(bytes[second...])]
                XCTAssertEqual(decode(pieces), sample, "cut at \(first) and \(second)")
            }
        }
        XCTAssertEqual(decode(bytes.map { [$0] }), sample)
    }

    func testACutCharacterWaitsForItsRest() {
        let decoder = NSRemoteTextDecoder()
        XCTAssertEqual(read([0x61, 0xE2, 0xA3], with: decoder), "a")
        XCTAssertEqual(read([0xBF, 0x62], with: decoder), "⣿b")
        XCTAssertEqual(decoder.finish(), "")
    }

    func testStreamsAreCutIndependently() {
        let output = NSRemoteTextDecoder()
        let error = NSRemoteTextDecoder()
        XCTAssertEqual(read([0xE2, 0xA3], with: output), "")
        XCTAssertEqual(read([0xC3], with: error), "")
        XCTAssertEqual(read([0xBF], with: output), "⣿")
        XCTAssertEqual(read([0xA9], with: error), "é")
    }

    /// One bad byte used to turn everything read along with it into Latin-1.
    func testABadByteLeavesTheRestAlone() {
        XCTAssertEqual(decode([Array("⣿".utf8) + [0xFF] + Array("中".utf8)]), "⣿\u{FFFD}中")
        XCTAssertEqual(decode([[0xE2, 0xA3], Array("ls".utf8)]), "\u{FFFD}ls")
    }

    func testACharacterTheStreamEndsInIsReplaced() {
        let decoder = NSRemoteTextDecoder()
        XCTAssertEqual(read([0x61, 0xF0, 0x9F, 0x9A], with: decoder), "a")
        XCTAssertEqual(decoder.finish(), "\u{FFFD}")
        XCTAssertEqual(decoder.finish(), "")
        XCTAssertEqual(read([0x62], with: decoder), "b")
    }

    /// Any bytes at all, such as a binary file printed by mistake, read as
    /// Swift reads them whole.
    func testAnyBytesReadAsSwiftReadsThem() {
        var random = SystemRandomNumberGenerator()
        // Leads, continuations and the edges of their ranges, to meet often.
        let bytes: [UInt8] = [0x00, 0x41, 0x7F, 0x80, 0x8F, 0x90, 0x9F, 0xA0, 0xBF, 0xC0, 0xC2, 0xDF, 0xE0, 0xE2, 0xED, 0xEF, 0xF0, 0xF1, 0xF4, 0xF5, 0xFF]
        for _ in 0 ..< 5000 {
            let all = (0 ..< 24).map { _ in bytes.randomElement(using: &random)! }
            let cut = Int.random(in: 0 ... all.count, using: &random)
            XCTAssertEqual(decode([Array(all[..<cut]), Array(all[cut...])]), String(decoding: all, as: UTF8.self), "\(all) cut at \(cut)")
        }
    }
}
