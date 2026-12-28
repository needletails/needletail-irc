//
//  TagEscapingTests.swift
//  needletail-irc
//

import Foundation
import Testing
@testable import NeedleTailIRC

@Suite("Tag value escaping")
struct TagEscapingTests {
    /// The escaping as five replacements, backslash first, that the single pass stands in for.
    private func replacing(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\:")
            .replacingOccurrences(of: " ", with: "\\s")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    @Test("Escapes as five replacements in turn would, and unescapes to the same value")
    func sameAsReplacing() {
        let pieces = ["", "a", "\\", ";", " ", "\r", "\n", "\r\n", ":", "s", "é", "👩‍👩‍👧", "\u{0}", "=", "日本", "\u{301}", "e\u{301}"]
        for first in pieces {
            for second in pieces {
                for third in pieces {
                    let value = first + second + third
                    let escaped = IRCTag.ircv3EscapeTagValue(value)
                    #expect(escaped == replacing(value), "\(value.debugDescription)")
                    #expect(IRCTag.ircv3UnescapeTagValue(escaped) == value, "\(value.debugDescription)")
                }
            }
        }
    }

    @Test("A value comes back whole from an encoded line, also under a combining mark")
    func throughAWholeLine() throws {
        for value in [";\u{301}", " \u{301}", "\\\u{301}", "\r\n;", "a\r\n QUIT", "two words; and more\\", "plain"] {
            let message = IRCMessage(command: .ping(server: "a", server2: nil), tags: [IRCTag(key: "k", value: value)])
            let parsed = try NeedleTailIRCParser.parseMessage(NeedleTailIRCEncoder.encode(value: message))
            #expect(parsed.tags?.first?.value == value, "\(value.debugDescription)")
        }
    }
}
