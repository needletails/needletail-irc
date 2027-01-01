//
//  EncodeOnceTests.swift
//  needletail-irc
//
//  Copyright (c) 2025 NeedleTails Organization.
//  This project is licensed under the MIT License.
//
//  See the LICENSE file for more information.
//
//  This file is part of the NeedleTailIRC SDK, which provides
//  IRC protocol implementation and messaging capabilities.
//

import Foundation
import Testing
@testable import NeedleTailIRC

/// `wireLine()` checks a line and writes it from one encoding of its command. These tests hold
/// the bytes to what the encoder writes for the whole message, with and without tags and origin.
@Suite struct EncodeOnceTests {
    static let alice = NeedleTailNick(name: "alice", deviceId: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!)!
    static let chan = NeedleTailChannel("#travel")!

    static let commands: [IRCCommand] = [
        .numeric(.replyISON, ["alice:1", "bob:2"]),
        .numeric(.replyISON, []),
        .numeric(.replyWelcome, ["Welcome to the  network "]),
        .privMsg([.channel(chan)], "hello  there "),
        .privMsg([.nick(alice)], "line\r\nQUIT :x\0"),
        .notice([.channel(chan)], ""),
        .join(channels: [chan], keys: nil),
        .join(channels: [chan], keys: ["k"]),
        .part(channels: [chan]),
        .ping(server: "a", server2: nil),
        .ping(server: "a", server2: "b"),
        .quit("bye now"),
        .quit(nil),
        .nick(alice),
        .isOn([alice]),
        .otherCommand("FOO", ["a", "b c"]),
        .otherCommand("FOO", ["one"]),
        .otherCommand("FOO", []),
    ]
    static let prefixes: [(origin: String?, target: String?, tags: [IRCTag]?)] = [
        (nil, nil, nil),
        ("srv.example", nil, nil),
        ("srv.example", "alice", nil),
        (nil, nil, [IRCTag(key: "packet-metadata", value: "a b;c\\d\r\n")]),
        ("srv.example", "alice", [IRCTag(key: "+x/y", value: ""), IRCTag(key: "k", value: "v")]),
        ("", nil, []),
    ]
    static var corpus: [IRCMessage] {
        prefixes.flatMap { p in commands.map { IRCMessage(origin: p.origin, target: p.target, command: $0, tags: p.tags) } }
    }

    @Test("A checked line is the encoder's line for the whole message, less NUL, CR and LF")
    func sameBytes() throws {
        var lines = 0
        for message in Self.corpus {
            guard let line = try? message.wireLine() else {
                #expect(throws: (any Error).self) { try message.validateWireLine() }
                continue
            }
            #expect(line == IRCMessage.removingForbiddenScalars(NeedleTailIRCEncoder.encode(value: message)))
            #expect(try NeedleTailIRCParser.parseMessage(line).command.commandAsString == message.command.commandAsString)
            #expect(throws: Never.self) { try message.validateWireLine() }
            // The two parts are the whole line, and the command part is the line without tags and origin.
            let parts = NeedleTailIRCEncoder.encodeParts(value: message)
            #expect(parts.prefix + parts.core == NeedleTailIRCEncoder.encode(value: message))
            let bare = IRCMessage(target: message.target, command: message.command)
            #expect(parts.core == NeedleTailIRCEncoder.encode(value: bare))
            #expect(NeedleTailIRCEncoder.encodeParts(value: message, withPrefix: false) == ("", parts.core))
            lines += 1
        }
        #expect(lines > 80)
    }

    @Test("NUL, CR and LF are removed wherever they stand, and every other line comes back as it was")
    func forbiddenScalars() {
        let untouched = ["", "PRIVMSG #a :hello", "caf\u{E9} \u{1F600} na\u{303}o", "tab\tand\u{B}vertical", "\u{2028}line separator\u{85}"]
        for line in untouched {
            let result = IRCMessage.removingForbiddenScalars(line)
            #expect(result == line)
            #expect(Array(result.utf8) == Array(line.utf8))
        }
        let cases: [(String, String)] = [
            ("a\0b", "ab"), ("a\rb", "ab"), ("a\nb", "ab"), ("a\r\nb", "ab"), ("\r\n", ""), ("\0\r\n\0", ""),
            ("x\r\u{301}y", "x\u{301}y"), ("caf\u{E9}\n\u{1F600}\r", "caf\u{E9}\u{1F600}"),
            ("PRIVMSG a :hi\r\nQUIT :x", "PRIVMSG a :hiQUIT :x"),
        ]
        for (line, expected) in cases {
            #expect(Array(IRCMessage.removingForbiddenScalars(line).unicodeScalars) == Array(expected.unicodeScalars), "\(Array(line.utf8))")
        }
    }

    @Test("A command that is empty or only spaces keeps the encoder's old bytes")
    func emptyCommand() {
        let tags = [IRCTag(key: "k", value: "v")]
        #expect(NeedleTailIRCEncoder.encode(value: IRCMessage(origin: "o", command: .otherCommand("", []), tags: tags)) == "@k=v :o")
        #expect(NeedleTailIRCEncoder.encode(value: IRCMessage(origin: "o", command: .otherCommand("", []))) == ":o")
        #expect(NeedleTailIRCEncoder.encode(value: IRCMessage(command: .otherCommand("", []))) == "")
        #expect(NeedleTailIRCEncoder.encode(value: IRCMessage(origin: "o", command: .join(channels: [], keys: nil), tags: tags)) == "")
    }
}
