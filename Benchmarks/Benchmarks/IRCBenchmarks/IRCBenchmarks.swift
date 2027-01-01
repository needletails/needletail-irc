import Benchmark
import Foundation
import NIOCore
import NIOEmbedded
import NeedleTailIRC
import NeedleTailLogger

struct WrongResult: Error {}

let benchmarks: @Sendable () -> Void = {
    Benchmark.defaultConfiguration = .init(
        metrics: [.wallClock, .instructions, .mallocCountTotal],
        warmupIterations: 5,
        maxDuration: .seconds(1)
    )

    let bob = NeedleTailNick(name: "bob", deviceId: UUID(uuidString: "0D8E6F0A-3B63-4B8B-8E57-2F1E5C1B7A02")!)!
    let auth = AuthPacket(jwt: String(repeating: "j", count: 4_600), nick: "alice")
    let logger = NeedleTailLogger()

    let short = IRCMessage(origin: "alice", command: .privMsg([.nick(bob)], "Are we still on for lunch?"))
    let tagged = IRCMessage(
        origin: "alice",
        command: .privMsg([.nick(bob)], "Are we still on for lunch?"),
        tags: [IRCTag(key: "msgid", value: "5B0E3C1A"), IRCTag(key: "time", value: "2026-12-27T18:00:00.000Z")])

    // What a send does: the checks and the line, as the socket encoder writes it. The list is the
    // notice a server sends to everyone when someone goes offline with 100 still online.
    let online = IRCMessage(
        origin: "server.example",
        command: .numeric(.replyISON, (0..<100).map { "user\($0)_\(UUID().uuidString)" }),
        tags: [IRCTag(key: "packet-metadata", value: UUID().uuidString)])
    for (name, message) in [("a short line", short), ("a line with tags", tagged), ("a list of 100 online", online)] {
        Benchmark("Check and write \(name)", configuration: .init(scalingFactor: .kilo)) { benchmark in
            for _ in benchmark.scaledIterations { blackHole(try message.wireLine()) }
        }
    }

    for (name, message) in [("a short line", short), ("a line with tags", tagged)] {
        let line = NeedleTailIRCEncoder.encode(value: message)
        Benchmark("Encode \(name)", configuration: .init(scalingFactor: .kilo)) { benchmark in
            for _ in benchmark.scaledIterations { blackHole(NeedleTailIRCEncoder.encode(value: message)) }
        }
        Benchmark("Parse \(name)", configuration: .init(scalingFactor: .kilo)) { benchmark in
            for _ in benchmark.scaledIterations { blackHole(try NeedleTailIRCParser.parseMessage(line)) }
        }
    }

    // What the server reads from a socket: the decoder it installs, in a channel without a network.
    func readFrames(_ name: String, _ frame: IRCFrame, scale: BenchmarkScalingFactor) {
        Benchmark("Read \(name) from the socket", configuration: .init(scalingFactor: scale)) { benchmark in
            var bytes = ByteBuffer()
            try frame.encode(into: &bytes)
            let channel = EmbeddedChannel(handler: ByteToMessageHandler(IRCFrameDecoder.serverIRC(logger: logger)))
            benchmark.startMeasurement()
            for _ in benchmark.scaledIterations {
                try channel.writeInbound(bytes)
                guard let read = try channel.readInbound(as: IRCFrame.self) else { throw WrongResult() }
                blackHole(read)
            }
            benchmark.stopMeasurement()
            _ = try channel.finish()
        }
    }
    readFrames("a text frame", .text(short), scale: .kilo)
    for (name, size, scale) in [("a 3 KB binary frame", 3_000, BenchmarkScalingFactor.kilo), ("a 256 KB binary frame", 256 * 1_024, .one)] {
        readFrames(name, .binary(IRCBinaryMessage(origin: bob.stringValue, recipients: [.nick(bob)], payload: Data(repeating: 0xA5, count: size))), scale: scale)
    }

    // A text command is cut into frames by the sender and put together again by the receiver.
    for size in [200, 4_000, 40_000] {
        let text = String(repeating: "x", count: size)
        Benchmark("Split \(size) characters into frames and rebuild them") { benchmark in
            let sender = IRCMessageGenerator(executor: QueueExecutor())
            let receiver = IRCMessageGenerator(executor: QueueExecutor())
            benchmark.startMeasurement()
            var rebuilt: IRCMessage?
            for try await frame in await sender.createMessages(origin: "alice", command: .privMsg([.nick(bob)], text), authPacket: auth, logger: logger) {
                if let done = try await receiver.messageReassembler(ircMessage: frame) { rebuilt = done }
            }
            benchmark.stopMeasurement()
            guard case .privMsg(_, text)? = rebuilt?.command else { throw WrongResult() }
        }
    }
}
