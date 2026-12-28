//
//  PacketDerivation.swift
//  needletail-irc
//
//  Created by Cole M on 6/19/24.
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
import Algorithms
import BinaryCodable
import NeedleTailAsyncSequence
import NeedleTailLogger
import NIOCore

/// Represents authentication information for IRC connections.
///
/// `AuthPacket` contains the JWT token and nickname required for authenticating
/// with IRC servers that support JWT-based authentication.
///
/// ## Usage
///
/// ```swift
/// let authPacket = AuthPacket(
///     jwt: "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9...",
///     nick: "alice_12345678-1234-1234-1234-123456789abc"
/// )
/// ```
///
/// ## Thread Safety
///
/// This struct is thread-safe and can be used concurrently from multiple threads.
public struct AuthPacket: Codable, Sendable {
    /// The JWT token for authentication.
    public let jwt: String?
    /// The nickname associated with the authentication.
    public let nick: String?
    
    /// Initializes a new authentication packet.
    /// - Parameters:
    ///   - jwt: The JWT token for authentication.
    ///   - nick: The nickname for the user.
    public init(
        jwt: String,
        nick: String
    ) {
        self.jwt = jwt
        self.nick = nick
    }
}

/// Represents a multipart packet for handling large messages and data transfers.
///
/// `MultipartPacket` is used to break down large messages or data into smaller chunks
/// that can be transmitted over IRC protocol limitations. Each packet contains metadata
/// about its position in the overall message and the data itself.
///
/// ## Usage
///
/// ```swift
/// let packet = MultipartPacket(
///     groupId: "msg-123",
///     date: Date(),
///     partNumber: 1,
///     totalParts: 5,
///     message: "Hello, this is part 1 of 5"
/// )
/// ```
///
/// ## Thread Safety
///
/// This struct is thread-safe and can be used concurrently from multiple threads.
public struct MultipartPacket: Sendable, Codable, Hashable {
    /// Unique identifier for the group of packets that make up a complete message.
    public let groupId: String
    /// Timestamp when the packet was created.
    public var date: Date
    /// The position of this packet within the complete message (1-based).
    public var partNumber: Int
    /// Total number of parts that make up the complete message.
    public let totalParts: Int
    /// The message content for this packet (for text-based messages).
    public var message: String?
    /// The binary data for this packet (for file transfers).
    public var data: Data?
    
    /// Initializes a new multipart packet.
    /// - Parameters:
    ///   - groupId: Unique identifier for the packet group.
    ///   - date: Timestamp for the packet creation.
    ///   - partNumber: Position of this packet within the complete message.
    ///   - totalParts: Total number of parts in the complete message.
    ///   - message: Text content for this packet.
    ///   - data: Binary data for this packet.
    public init(
        groupId: String,
        date: Date = Date(),
        partNumber: Int = 0,
        totalParts: Int,
        message: String? = nil,
        data: Data? = nil
    ) {
        self.groupId = groupId
        self.date = date
        self.partNumber = partNumber
        self.totalParts = totalParts
        self.message = message
        self.data = data
    }
    
    func encode(into buffer: inout ByteBuffer) throws {
        try buffer.writeLengthPrefixedUTF8(groupId)
        
        let timeInterval = date.timeIntervalSince1970
        let bitPattern = timeInterval.bitPattern // UInt64
        buffer.writeInteger(bitPattern, endianness: .big)
        
        guard let encodedPartNumber = Int32(exactly: partNumber),
              let encodedTotalParts = Int32(exactly: totalParts)
        else {
            throw NIODecodeError.malformed("Multipart part values exceed Int32")
        }
        buffer.writeInteger(encodedPartNumber)
        buffer.writeInteger(encodedTotalParts)
        
        // Encode optional message
        if let message = message {
            buffer.writeInteger(UInt8(1))
            try buffer.writeLengthPrefixedUTF8(message)
        } else {
            buffer.writeInteger(UInt8(0))
        }
        
        // Encode optional data
        if let data = data {
            guard data.count <= Int(UInt32.max) else {
                throw NIODecodeError.malformed("Data field is too large to encode")
            }
            buffer.writeInteger(UInt8(1))
            buffer.writeInteger(UInt32(data.count))
            buffer.writeBytes(data)
        } else {
            buffer.writeInteger(UInt8(0))
        }
    }
    
    static func decode(
        from buffer: inout ByteBuffer,
        maxFieldLength: Int
    ) throws -> MultipartPacket {
        let groupId = try buffer.readLengthPrefixedUTF8(
            field: "groupId",
            maxLength: maxFieldLength
        )
        
        guard let bitPattern = buffer.readInteger(endianness: .big, as: UInt64.self) else {
            throw NIODecodeError.incomplete("Missing timestamp bits")
        }
        let timeInterval = TimeInterval(bitPattern: bitPattern)
        let date = Date(timeIntervalSince1970: timeInterval)
        
        guard let partNumber = buffer.readInteger(as: Int32.self),
              let totalParts = buffer.readInteger(as: Int32.self) else {
            throw NIODecodeError.incomplete("Missing part info")
        }
        
        var message: String? = nil
        guard let hasMessage = buffer.readInteger(as: UInt8.self) else {
            throw NIODecodeError.incomplete("Missing message presence flag")
        }
        switch hasMessage {
        case 0:
            break
        case 1:
            message = try buffer.readLengthPrefixedUTF8(
                field: "message",
                maxLength: maxFieldLength
            )
        default:
            throw NIODecodeError.malformed("Invalid message presence flag")
        }
        
        var data: Data? = nil
        guard let hasData = buffer.readInteger(as: UInt8.self) else {
            throw NIODecodeError.incomplete("Missing data presence flag")
        }
        switch hasData {
        case 0:
            break
        case 1:
            guard let dataLength = buffer.readInteger(as: UInt32.self) else {
                throw NIODecodeError.incomplete("Missing data length")
            }
            guard Int(dataLength) <= maxFieldLength else {
                throw NIODecodeError.malformed("Data field exceeds configured limit")
            }
            guard let bytes = buffer.readBytes(length: Int(dataLength)) else {
                throw NIODecodeError.incomplete("Incomplete data field")
            }
            data = Data(bytes)
        default:
            throw NIODecodeError.malformed("Invalid data presence flag")
        }
        
        return MultipartPacket(
            groupId: groupId,
            date: date,
            partNumber: Int(partNumber),
            totalParts: Int(totalParts),
            message: message,
            data: data
        )
    }
}

/// A utility for breaking down large messages and data into smaller packets for IRC transmission.
///
/// `PacketDerivation` splits text or data into numbered pieces that share a group id, so a
/// receiver can put them back together. ``IRCMessageGenerator`` uses it to send one piece per
/// IRC line.
///
/// ## Features
///
/// - **Text Chunking**: Splits large text messages into smaller chunks
/// - **Binary Data Chunking**: Splits binary data into manageable packets
/// - **Async Stream Support**: Provides async streams for processing packets
/// - **Configurable Chunk Size**: Allows customization of packet sizes
/// - **Metadata Tracking**: Maintains packet ordering and grouping information
///
/// ## Usage
///
/// ```swift
/// let packetDeriver = PacketDerivation()
///
/// // Split a large text message
/// let textStream = await packetDeriver.calculateAndDispense(
///     text: "This is a very long message that needs to be split...",
///     chunkCount: 512
/// )
///
/// // Split binary data
/// let dataStream = await packetDeriver.calculateAndDispense(
///     data: largeFileData,
///     chunkCount: 512
/// )
///
/// // Process the packets
/// for await packet in textStream {
///     print("Part \(packet.partNumber) of \(packet.totalParts): \(packet.message ?? "")")
/// }
/// ```
///
/// ## Chunk size
///
/// Text is measured in UTF-8 bytes. ``IRCMessageGenerator`` picks the size for PRIVMSG and NOTICE
/// so each line, as a server relays it, fits RFC 2812's 512 bytes.
///
/// ## Thread Safety
///
/// This struct is thread-safe and can be used concurrently from multiple threads.
public struct PacketDerivation: Sendable {
    
    /// Initializes a new packet derivation instance.
    public init() {}
    
    /// Calculates and dispenses packets from text or binary data as an async stream.
    ///
    /// This method takes either text or binary data and breaks it down into smaller packets
    /// that can be transmitted over IRC. It returns an async stream that yields packets
    /// in the correct order.
    ///
    /// ## Text Processing
    ///
    /// When processing text, the method:
    /// - Splits the text into chunks of the specified size
    /// - Creates packets with message content
    /// - Maintains proper ordering and grouping
    ///
    /// ## Binary Data Processing
    ///
    /// When processing binary data, the method:
    /// - Splits the data into chunks of the specified size
    /// - Creates packets with binary data content
    /// - Maintains proper ordering and grouping
    ///
    /// ## Examples
    ///
    /// ```swift
    /// let packetDeriver = PacketDerivation()
    ///
    /// // Process text
    /// let textStream = await packetDeriver.calculateAndDispense(
    ///     text: "Hello, this is a long message that needs splitting",
    ///     chunkCount: 20
    /// )
    ///
    /// // Process binary data
    /// let dataStream = await packetDeriver.calculateAndDispense(
    ///     data: imageData,
    ///     chunkCount: 1024
    /// )
    ///
    /// // Process with custom buffering policy
    /// let customStream = await packetDeriver.calculateAndDispense(
    ///     text: longMessage,
    ///     chunkCount: 512,
    ///     bufferingPolicy: .bufferingNewest(10)
    /// )
    /// ```
    ///
    /// ## Chunk size
    ///
    /// Text is cut every `chunkCount` UTF-8 bytes, on a Character boundary when one fits and a
    /// Unicode scalar boundary otherwise, so each piece is valid UTF-8 and the pieces join back
    /// to the original. ``IRCMessageGenerator`` sends PRIVMSG and NOTICE pieces in the line's
    /// trailing parameter, sized so the relayed line fits RFC 2812's 512 bytes, and also in a
    /// base64 `packet-metadata` tag of about 800 bytes, under the 4096 bytes of tags a client may send.
    ///
    /// - Parameters:
    ///   - text: The text content to split into packets (optional).
    ///   - data: The binary data to split into packets (optional).
    ///   - chunkCount: The maximum size of each packet in UTF-8 bytes for text, or bytes for data
    ///     (default: 512). A single Unicode scalar wider than this stays whole.
    ///   - bufferingPolicy: The buffering policy for the async stream (default: .unbounded).
    /// - Returns: An async stream that yields `MultipartPacket` instances.
    public func calculateAndDispense(
        text: String? = nil,
        data: Data? = nil,
        chunkCount: Int = 512,
        bufferingPolicy: AsyncStream<MultipartPacket>.Continuation.BufferingPolicy = .unbounded
    ) async -> AsyncStream<MultipartPacket> {
        var streamContinuation: AsyncStream<MultipartPacket>.Continuation?
        let stream = AsyncStream<MultipartPacket>(bufferingPolicy: bufferingPolicy) { continuation in
            streamContinuation = continuation
        }
        let groupId = UUID().uuidString
        let packetDate = Date()
        
        if let text {
            let chunks = Self.utf8Chunks(of: text, maxBytes: chunkCount)
            let totalParts = chunks.count
            var packets = [MultipartPacket]()
            packets.reserveCapacity(totalParts)
            for (index, chunk) in chunks.enumerated() {
                let packet = MultipartPacket(
                    groupId: groupId,
                    date: packetDate,
                    partNumber: index + 1, // Use index for part number
                    totalParts: totalParts,
                    message: String(chunk) // Convert Substring to String
                )
                packets.append(packet)
            }
            
            for packet in packets.sorted(by: { $0.partNumber < $1.partNumber }) {
                streamContinuation?.yield(packet)
            }
            
            // Finish the stream if all packets have been yielded
            if totalParts > 0 {
                streamContinuation?.finish()
            }
            
        } else if let data {
            let chunks = data.chunks(ofCount: chunkCount)
            let totalParts = chunks.count
            var packets = [MultipartPacket]()
            packets.reserveCapacity(totalParts)
            
            for (index, chunk) in chunks.enumerated() {
                let packet = MultipartPacket(
                    groupId: groupId,
                    date: packetDate,
                    partNumber: index + 1, // Use index for part number
                    totalParts: totalParts,
                    data: chunk
                )
                packets.append(packet)
            }
            
            for packet in packets.sorted(by: { $0.partNumber < $1.partNumber }) {
                streamContinuation?.yield(packet)
            }
            
            // Finish the stream if all packets have been yielded
            if totalParts > 0 {
                streamContinuation?.finish()
            }
        }
        return stream
    }

    /// Splits `text` into pieces of at most `maxBytes` UTF-8 bytes. A piece ends on a Character
    /// boundary when one fits, otherwise on a Unicode scalar boundary, so it is always valid UTF-8;
    /// a scalar wider than `maxBytes` becomes a piece of its own.
    static func utf8Chunks(of text: String, maxBytes: Int) -> [String] {
        let utf8 = text.utf8
        func isContinuation(_ index: String.UTF8View.Index) -> Bool {
            index < utf8.endIndex && utf8[index] & 0xC0 == 0x80
        }
        var chunks: [String] = []
        var start = utf8.startIndex
        while start < utf8.endIndex {
            var end = utf8.index(start, offsetBy: max(maxBytes, 1), limitedBy: utf8.endIndex) ?? utf8.endIndex
            // Step back off UTF-8 continuation bytes (10xxxxxx) so no scalar is cut.
            while end > start, isContinuation(end) { utf8.formIndex(before: &end) }
            // Prefer a Character boundary, so a line shown on its own doesn't split a grapheme.
            var characterEnd = end
            while characterEnd > start, characterEnd < utf8.endIndex, String.Index(characterEnd, within: text) == nil {
                utf8.formIndex(before: &characterEnd)
            }
            if characterEnd > start { end = characterEnd }
            if end == start {
                // One scalar is wider than `maxBytes`: keep it whole.
                end = utf8.index(after: start)
                while isContinuation(end) { utf8.formIndex(after: &end) }
            }
            chunks.append(String(decoding: utf8[start..<end], as: UTF8.self))
            start = end
        }
        return chunks
    }
}


/// Limits for incomplete multipart group tracking in ``PacketBuilder``.
///
/// Defaults match production ``PacketBuilder`` property defaults. Pass a value to
/// ``PacketBuilder/init(executor:limits:)`` or ``PacketBuilder/configure(_:)``.
public struct PacketReassemblyLimits: Sendable, Equatable {
    public var timeout: TimeInterval
    public var maxBytesPerGroup: Int
    public var maxTotalBufferedBytes: Int
    public var maxConcurrentGroups: Int
    public var maxTotalPartsPerGroup: Int

    public static let `default` = PacketReassemblyLimits(
        timeout: 30.0,
        maxBytesPerGroup: 2 * 1024 * 1024,
        maxTotalBufferedBytes: 8 * 1024 * 1024,
        maxConcurrentGroups: 64,
        maxTotalPartsPerGroup: 4_096
    )

    public init(
        timeout: TimeInterval = Self.default.timeout,
        maxBytesPerGroup: Int = Self.default.maxBytesPerGroup,
        maxTotalBufferedBytes: Int = Self.default.maxTotalBufferedBytes,
        maxConcurrentGroups: Int = Self.default.maxConcurrentGroups,
        maxTotalPartsPerGroup: Int = Self.default.maxTotalPartsPerGroup
    ) {
        self.timeout = timeout
        self.maxBytesPerGroup = maxBytesPerGroup
        self.maxTotalBufferedBytes = maxTotalBufferedBytes
        self.maxConcurrentGroups = maxConcurrentGroups
        self.maxTotalPartsPerGroup = maxTotalPartsPerGroup
    }
}

/// An actor responsible for reassembling multipart packets into complete messages or data.
///
/// `PacketBuilder` manages the process of collecting and reassembling multipart packets
/// that were split for transmission over IRC. It maintains state for multiple packet groups
/// and ensures proper ordering and completion detection.
///
/// ## Features
///
/// - **Packet Grouping**: Organizes packets by their group ID
/// - **Completion Detection**: Automatically detects when all parts are received
/// - **Message Reassembly**: Reconstructs text messages from packet parts
/// - **Data Reassembly**: Reconstructs binary data from packet parts
/// - **Thread Safety**: Uses actor isolation for safe concurrent access
///
/// ## Usage
///
/// ```swift
/// let executor = // ... your executor
/// let packetBuilder = PacketBuilder(executor: executor)
///
/// // Process incoming packets
/// let result = await packetBuilder.processPacket(packet)
/// switch result {
/// case .message(let completeMessage):
///     print("Complete message: \(completeMessage)")
/// case .data(let completeData):
///     print("Complete data: \(completeData.count) bytes")
/// case .none:
///     print("Packet processed, but message not yet complete")
/// }
/// ```
///
/// ## Thread Safety
///
/// This actor is thread-safe and can be used concurrently from multiple threads.
public actor PacketBuilder {
    
    private let executor: any AnyExecutor
    // Array-based structure (simpler, works well for typical use cases)
    private var packets = [[MultipartPacket]]()
    // Security tracking for abuse prevention
    private var groupFirstSeen: [Date] = []
    private var groupBytes: [Int] = []
    private var totalBufferedBytes: Int = 0

    /// Max number of concurrent multipart groups to track.
    /// Production default: 64 groups per connection prevents memory exhaustion from incomplete reassembly.
    public var maxConcurrentGroups: Int = PacketReassemblyLimits.default.maxConcurrentGroups
    /// Max buffered bytes (message UTF-8 + data bytes) per group before dropping it.
    /// Production default: 2MB per group prevents single large message from consuming excessive memory.
    public var maxBytesPerGroup: Int = PacketReassemblyLimits.default.maxBytesPerGroup
    /// Max buffered bytes across all groups before dropping oldest groups.
    /// Production default: 8MB total prevents aggregate memory exhaustion across all concurrent reassemblies.
    public var maxTotalBufferedBytes: Int = PacketReassemblyLimits.default.maxTotalBufferedBytes
    /// Timeout after which an incomplete group is dropped.
    /// Production default: 30 seconds prevents stale incomplete groups from consuming memory indefinitely.
    public var timeout: TimeInterval = PacketReassemblyLimits.default.timeout
    /// Sanity cap on total parts claimed by a group.
    /// Production default: 4,096 parts (with 512-byte chunks ≈ 2MB max, consistent with maxBytesPerGroup).
    public var maxTotalPartsPerGroup: Int = PacketReassemblyLimits.default.maxTotalPartsPerGroup

    /// Snapshot of the current reassembly limit properties.
    public var limits: PacketReassemblyLimits {
        PacketReassemblyLimits(
            timeout: timeout,
            maxBytesPerGroup: maxBytesPerGroup,
            maxTotalBufferedBytes: maxTotalBufferedBytes,
            maxConcurrentGroups: maxConcurrentGroups,
            maxTotalPartsPerGroup: maxTotalPartsPerGroup
        )
    }
    
    /// Initializes a new packet builder with the specified executor and default limits.
    /// - Parameter executor: The executor to use for task management.
    public init(executor: any AnyExecutor) {
        self.executor = executor
    }

    /// Initializes a packet builder with custom ``PacketReassemblyLimits``.
    ///
    /// Values are applied to the existing public limit properties (`timeout`, etc.).
    public init(executor: any AnyExecutor, limits: PacketReassemblyLimits) {
        self.executor = executor
        self.timeout = limits.timeout
        self.maxBytesPerGroup = limits.maxBytesPerGroup
        self.maxTotalBufferedBytes = limits.maxTotalBufferedBytes
        self.maxConcurrentGroups = limits.maxConcurrentGroups
        self.maxTotalPartsPerGroup = limits.maxTotalPartsPerGroup
    }

    /// Replaces all reassembly limits. Required because actor-isolated stored properties
    /// cannot be assigned from outside the actor.
    public func configure(_ limits: PacketReassemblyLimits) {
        timeout = limits.timeout
        maxBytesPerGroup = limits.maxBytesPerGroup
        maxTotalBufferedBytes = limits.maxTotalBufferedBytes
        maxConcurrentGroups = limits.maxConcurrentGroups
        maxTotalPartsPerGroup = limits.maxTotalPartsPerGroup
    }

    /// Updates selected reassembly limits. Omitted arguments leave the current value unchanged.
    public func configure(
        timeout: TimeInterval? = nil,
        maxBytesPerGroup: Int? = nil,
        maxTotalBufferedBytes: Int? = nil,
        maxConcurrentGroups: Int? = nil,
        maxTotalPartsPerGroup: Int? = nil
    ) {
        if let timeout { self.timeout = timeout }
        if let maxBytesPerGroup { self.maxBytesPerGroup = maxBytesPerGroup }
        if let maxTotalBufferedBytes { self.maxTotalBufferedBytes = maxTotalBufferedBytes }
        if let maxConcurrentGroups { self.maxConcurrentGroups = maxConcurrentGroups }
        if let maxTotalPartsPerGroup { self.maxTotalPartsPerGroup = maxTotalPartsPerGroup }
    }
    
    /// Returns the unowned executor for this actor.
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }
    
    /// Represents the result of processing a packet.
    public enum ProcessedResult: Sendable {
        /// A complete text message has been assembled.
        case message(String)
        /// Complete binary data has been assembled.
        case data(Data)
        /// No complete message or data is ready yet.
        case none
    }
    
    /// Processes a multipart packet and returns the result if a complete message is assembled.
    ///
    /// This method adds the packet to the appropriate group and checks if all parts
    /// have been received. If so, it reassembles the complete message or data.
    ///
    /// ## Processing Logic
    ///
    /// 1. **Group Identification**: Finds or creates a group for the packet's group ID
    /// 2. **Packet Addition**: Adds the packet to the appropriate group
    /// 3. **Completion Check**: Determines if all parts have been received
    /// 4. **Reassembly**: If complete, reassembles the message or data
    /// 5. **Cleanup**: Removes the completed group from memory
    ///
    /// ## Examples
    ///
    /// ```swift
    /// let packetBuilder = PacketBuilder(executor: executor)
    ///
    /// // Process first packet
    /// let result1 = await packetBuilder.processPacket(packet1)
    /// // Returns .none (not complete yet)
    ///
    /// // Process final packet
    /// let result2 = await packetBuilder.processPacket(packet5)
    /// // Returns .message("Complete message content")
    /// ```
    ///
    /// - Parameter packet: The multipart packet to process.
    /// - Returns: A `ProcessedResult` indicating the processing outcome.
    public func processPacket(_ packet: MultipartPacket) -> ProcessedResult {
        // The piece is decoded from `packet-metadata` (or taken from the parsed body), never from
        // raw line text, so a leading `:` is part of the text and is kept.
        cleanupExpiredGroups(now: Date())

        // Basic sanity checks to prevent abuse.
        guard packet.totalParts > 0,
              packet.totalParts <= maxTotalPartsPerGroup,
              packet.partNumber > 0,
              packet.partNumber <= packet.totalParts else {
            return .none
        }

        let packetSize = estimatePacketSize(packet)

        // Find the index of the group that contains the packet (array-based lookup)
        if let groupIndex = packets.firstIndex(where: { $0.first?.groupId == packet.groupId }) {
            // Reject packets that disagree with the group's established totalParts.
            if let groupTotal = packets[groupIndex].first?.totalParts, groupTotal != packet.totalParts {
                return .none
            }

            // Check for duplicate partNumber
            if packets[groupIndex].contains(where: { $0.partNumber == packet.partNumber }) {
                return finishProcess(groupIndex: groupIndex)
            }
            
            // Enforce per-group and global byte budgets.
            let existingGroupBytes = groupBytes[groupIndex]
            if existingGroupBytes + packetSize > maxBytesPerGroup {
                dropGroup(groupIndex)
                return .none
            }
            if totalBufferedBytes + packetSize > maxTotalBufferedBytes {
                evictOldestGroups(toFitAdditionalBytes: packetSize)
                if totalBufferedBytes + packetSize > maxTotalBufferedBytes {
                    // Still cannot fit; drop this group.
                    dropGroup(groupIndex)
                    return .none
                }
            }
            
            // Append the packet to the existing group
            packets[groupIndex].append(packet)
            groupBytes[groupIndex] = existingGroupBytes + packetSize
            totalBufferedBytes += packetSize
            
            return finishProcess(groupIndex: groupIndex)
        } else {
            // Create a new group with the packet
            // Check capacity first
            if packets.count >= maxConcurrentGroups {
                evictOldestGroups(toFitAdditionalBytes: packetSize)
                if packets.count >= maxConcurrentGroups {
                    // Still at capacity; drop the new group.
                    return .none
                }
            }
            
            // Check global byte budget
            if totalBufferedBytes + packetSize > maxTotalBufferedBytes {
                evictOldestGroups(toFitAdditionalBytes: packetSize)
                if totalBufferedBytes + packetSize > maxTotalBufferedBytes {
                    return .none
                }
            }
            
            packets.append([packet])
            groupFirstSeen.append(Date())
            groupBytes.append(packetSize)
            totalBufferedBytes += packetSize
            
            return finishProcess(groupIndex: packets.count - 1)
        }
    }

    private func estimatePacketSize(_ packet: MultipartPacket) -> Int {
        let msgBytes = packet.message?.utf8.count ?? 0
        let dataBytes = packet.data?.count ?? 0
        return msgBytes + dataBytes
    }

    private func cleanupExpiredGroups(now: Date) {
        guard timeout > 0 else { return }
        // Remove expired groups (iterate backwards to maintain indices)
        for index in stride(from: packets.count - 1, through: 0, by: -1) {
            if now.timeIntervalSince(groupFirstSeen[index]) > timeout {
                dropGroup(index)
            }
        }
    }

    private func evictOldestGroups(toFitAdditionalBytes additional: Int) {
        // Evict oldest groups until we have room or no groups remain.
        while totalBufferedBytes + additional > maxTotalBufferedBytes, let oldestIndex = oldestGroupIndex() {
            dropGroup(oldestIndex)
        }
    }

    private func oldestGroupIndex() -> Int? {
        guard !groupFirstSeen.isEmpty else { return nil }
        return groupFirstSeen.enumerated().min(by: { $0.element < $1.element })?.offset
    }

    private func dropGroup(_ groupIndex: Int) {
        guard groupIndex < packets.count else { return }
        if groupIndex < groupBytes.count {
            totalBufferedBytes = max(0, totalBufferedBytes - groupBytes[groupIndex])
        }
        packets.remove(at: groupIndex)
        if groupIndex < groupFirstSeen.count {
            groupFirstSeen.remove(at: groupIndex)
        }
        if groupIndex < groupBytes.count {
            groupBytes.remove(at: groupIndex)
        }
    }
    
    /// Finishes processing a packet group and reassembles the complete message or data.
    ///
    /// This method checks if all parts of a packet group have been received and,
    /// if so, reassembles the complete content. It handles both text messages
    /// and binary data appropriately.
    ///
    /// ## Reassembly Process
    ///
    /// 1. **Completion Check**: Verifies all parts are present
    /// 2. **Sorting**: Orders packets by part number
    /// 3. **Content Assembly**: Combines message or data content
    /// 4. **Cleanup**: Resets state for the completed group
    ///
    /// - Parameter groupIndex: The index of the packet group to process.
    /// - Returns: A `ProcessedResult` with the assembled content or .none if incomplete.
    private func finishProcess(groupIndex: Int) -> ProcessedResult {
        guard groupIndex < packets.count else { return .none }
        let groupPackets = packets[groupIndex]
        guard let first = groupPackets.first else { return .none }
        // Too few pieces to be complete: skip building the sets on every arrival.
        guard groupPackets.count >= first.totalParts else { return .none }
        
        // Require the exact part-number set {1...totalParts}, not merely matching count.
        let partNumbers = Set(groupPackets.map(\.partNumber))
        let expectedParts = Set(1...first.totalParts)
        guard partNumbers == expectedParts else {
            return .none
        }
        
        let sortedParts = groupPackets.sorted { $0.partNumber < $1.partNumber }
        
        // Use local variables - each group gets its own reassembly state (bug fix)
        var joinedMessage: String? = nil
        var builtData: Data? = nil
        
        for packet in sortedParts {
            if let message = packet.message {
                if joinedMessage == nil {
                    joinedMessage = ""
                }
                joinedMessage = (joinedMessage ?? "") + message
            } else if let data = packet.data {
                if builtData == nil {
                    builtData = Data()
                }
                builtData?.append(data)
            }
        }
        
        // Remove the completed group before returning
        dropGroup(groupIndex)
        
        // Return the reassembled content
        // For single-part messages, return even if empty to indicate completion
        if let joinedMessage, !joinedMessage.isEmpty {
            return .message(joinedMessage)
        } else if let builtData, !builtData.isEmpty {
            return .data(builtData)
        } else if first.totalParts == 1 {
            // Single-part message with empty content - still return completion
            return .message("")
        }
        return .none
    }
}


/// An actor responsible for generating IRC messages from commands and handling multipart transmission.
///
/// `IRCMessageGenerator` creates properly formatted IRC messages from commands and manages
/// the process of breaking down large content into multipart packets for transmission.
/// It integrates with the packet derivation system to handle message size limitations.
///
/// ## Features
///
/// - **Message Generation**: Creates IRC messages from commands
/// - **Multipart Handling**: Breaks down large content into packets
/// - **Tag Management**: Handles IRCv3 message tags
/// - **Authentication**: Supports JWT-based authentication
/// - **Async Streams**: Provides async streams for message transmission
/// - **Packet Reassembly**: Can reassemble chunked messages
///
/// ## Usage
///
/// ```swift
/// let executor = // ... your executor
/// let messageGenerator = IRCMessageGenerator(executor: executor)
///
/// // Generate messages for a command
/// let messageStream = await messageGenerator.createMessages(
///     origin: "alice",
///     command: .privMsg([.channel(channel)], "Hello, world!"),
///     tags: [IRCTag(key: "time", value: "2023-01-01T12:00:00Z")],
///     logger: NeedleTailLogger()
/// )
///
/// // Process the generated messages
/// for try await message in messageStream {
///     // Send the message
///     try await sendMessage(message)
/// }
/// ```
///
/// ## Thread Safety
///
/// This actor is thread-safe and can be used concurrently from multiple threads.
public actor IRCMessageGenerator: Sendable {
    
    let executor: any AnyExecutor
    
    private let packetBuilder: PacketBuilder
    private let binaryEncoder: any BinaryEncoding

    /// The protocol level this connection speaks.
    ///
    /// With ``IRCVersion/v3`` every frame carries its tags: `packet-metadata`, `irc-protected` and
    /// the caller's. IRCv3 lets a client send tags only after the server acknowledges the
    /// `message-tags` capability, so on a connection without it use ``IRCVersion/v1``: frames
    /// carry no tags, each PRIVMSG and NOTICE piece travels in the line's body only, and the
    /// server relays the pieces as consecutive lines.
    public private(set) var version: IRCVersion

    /// Changes ``version``, for example once CAP negotiation shows whether `message-tags` was
    /// acknowledged.
    public func setVersion(_ version: IRCVersion) {
        self.version = version
    }

    /// Set internally from ``version``: only IRCv3 lines carry tags.
    var sendsTags: Bool { version == .v3 }
    
    /// The longest relayed prefix a server puts in front of a PRIVMSG: `nick!user@host`, with
    /// RFC 2812's 63-byte host and the 30-byte nicks and 11-byte users modern servers allow.
    static let relayedPrefixBytes = 106

    /// UTF-8 bytes of text one PRIVMSG or NOTICE frame carries in its body, so the line as a
    /// server relays it, `:<prefix> PRIVMSG <targets> :<piece>\r\n`, fits RFC 2812's 512 bytes.
    static func bodyChunkBytes(origin: String, command: IRCCommand) -> Int {
        let empty: IRCCommand
        switch command {
        case .privMsg(let recipients, _): empty = .privMsg(recipients, "")
        case .notice(let recipients, _): empty = .notice(recipients, "")
        default: return 512
        }
        let prefix = 1 + max(origin.utf8.count, relayedPrefixBytes) + 1
        let head = NeedleTailIRCEncoder.encode(value: IRCMessage(command: empty)).utf8.count
        return max(512 - IRCMessage.lineTerminator.utf8.count - prefix - head, 64)
    }

    /// Initializes a new IRC message generator with the specified executor.
    /// - Parameters:
    ///   - executor: The executor to use for task management.
    ///   - binaryEncoder: Encoder used for `packet-metadata` / auth tags (injectable for tests).
    ///   - version: The protocol level the connection speaks. ``IRCVersion/v3``, the default,
    ///     sends tags; ``IRCVersion/v1`` sends none.
    public init(
        executor: any AnyExecutor,
        binaryEncoder: any BinaryEncoding = BinaryEncoder(),
        version: IRCVersion = .v3
    ) {
        self.executor = executor
        self.packetBuilder = PacketBuilder(executor: executor)
        self.binaryEncoder = binaryEncoder
        self.version = version
    }
    
    /// Returns the unowned executor for this actor.
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        executor.asUnownedSerialExecutor()
    }
    
    
    
    /// Creates an IRC message with the specified parameters.
    ///
    /// This method constructs an IRC message from the given command and parameters,
    /// handling authentication tags and packet metadata as needed.
    ///
    /// ## Message Construction
    ///
    /// The method handles:
    /// - Command formatting and parameter extraction
    /// - Authentication packet encoding (if provided)
    /// - IRCv3 tag management
    /// - Packet metadata for multipart messages
    ///
    /// - Parameters:
    ///   - command: The IRC command to create a message for.
    ///   - origin: The origin of the message.
    ///   - tags: Optional IRCv3 tags to include.
    ///   - authPacket: Optional authentication packet.
    ///   - logger: Logger instance for error reporting.
    ///   - currentPacket: The current multipart packet being processed.
    ///   - continuation: The async stream continuation for yielding messages.
    func createIRCMessage(
        for command: IRCCommand,
        origin: String,
        target: String? = nil,
        tags: [IRCTag]? = nil,
        authPacket: AuthPacket? = nil,
        logger: NeedleTailLogger,
        currentPacket: MultipartPacket,
        continuation: AsyncThrowingStream<IRCMessage, Error>.Continuation
    ) async -> Bool {
        var mutableTags = [IRCTag]()
        
        if let authPacket {
            do {
                let value = try binaryEncoder.encode(authPacket).base64EncodedString()
                mutableTags.append(IRCTag(key: "irc-protected", value: value))
            } catch {
                logger.log(level: .error, message: "Error Encoding Auth Packet, \(error)")
                continuation.finish(throwing: IRCMessageGeneratorError.authPacketEncodeFailed)
                return false
            }
        }
        if let tags {
            mutableTags.append(contentsOf: tags)
        }
        
        var modifiedCommand = command
        // Allow empty messages for commands that don't require content (like PONG)
        let packetMessage = currentPacket.message ?? ""
        switch command {
        case .privMsg(let recipients, _):
            // The piece goes in the body as well as in `packet-metadata`: a standard server
            // answers an empty PRIVMSG with 412 and doesn't relay the tag.
            modifiedCommand = .privMsg(recipients, packetMessage)
        case .notice(let recipients, _):
            modifiedCommand = .notice(recipients, packetMessage)
        case .quit(_):
            modifiedCommand = .quit(packetMessage)
        case .otherCommand(let otherCommand, _):
            modifiedCommand = .otherCommand(otherCommand, [])
        case .otherNumeric(let otherNumeric, _):
            modifiedCommand = .otherNumeric(otherNumeric, [])
        default:
            break
        }
        
        var modifiedPacket = currentPacket
        modifiedPacket.message = ""
        
        let packetMetadata: String
        do {
            packetMetadata = try binaryEncoder.encode(currentPacket).base64EncodedString()
        } catch {
            logger.log(level: .error, message: "Failed to encode IRCTag for packet metadata: \(error)")
            // Do not yield a contentless frame — recipient reassembly would discard it silently.
            continuation.finish(throwing: IRCMessageGeneratorError.packetMetadataEncodeFailed)
            return false
        }
        mutableTags.append(IRCTag(key: "packet-metadata", value: packetMetadata))
        
        let message = IRCMessage(
            origin: origin,
            target: target,
            command: modifiedCommand,
            tags: sendsTags ? mutableTags : nil)
        
        continuation.yield(message)
        if modifiedPacket.partNumber == modifiedPacket.totalParts {
            continuation.finish()
        }
        return true
    }
    
    /// Creates a stream of IRC messages from a command, handling multipart content as needed.
    ///
    /// This method is the main entry point for message generation. It takes an IRC command
    /// and creates an async stream of properly formatted IRC messages. Text is cut into pieces,
    /// one line each, with ordering in a `packet-metadata` tag. PRIVMSG and NOTICE lines also
    /// carry their piece in the body, sized so the relayed line fits RFC 2812's 512 bytes.
    ///
    /// ## Message Generation Process
    ///
    /// 1. **Command Analysis**: Determines the type of command and its content
    /// 2. **Content Assessment**: Checks if content needs to be split into packets
    /// 3. **Packet Creation**: Uses `PacketDerivation` to create multipart packets
    /// 4. **Message Generation**: Creates IRC messages for each packet
    /// 5. **Stream Yielding**: Yields messages through the async stream
    ///
    /// ## Examples
    ///
    /// ```swift
    /// let messageGenerator = IRCMessageGenerator(executor: executor)
    ///
    /// // Simple message
    /// let simpleStream = await messageGenerator.createMessages(
    ///     origin: "alice",
    ///     command: .privMsg([.channel(channel)], "Hello!"),
    ///     logger: NeedleTailLogger()
    /// )
    ///
    /// // Message with tags
    /// let taggedStream = await messageGenerator.createMessages(
    ///     origin: "alice",
    ///     command: .privMsg([.channel(channel)], "Hello!"),
    ///     tags: [IRCTag(key: "time", value: "2023-01-01T12:00:00Z")],
    ///     logger: NeedleTailLogger()
    /// )
    ///
    /// // Large message (automatically split)
    /// let largeMessage = String(repeating: "Hello, world! ", count: 100)
    /// let largeStream = await messageGenerator.createMessages(
    ///     origin: "alice",
    ///     command: .privMsg([.channel(channel)], largeMessage),
    ///     logger: NeedleTailLogger()
    /// )
    /// ```
    ///
    /// ## Command Support
    ///
    /// The generator supports all IRC commands including:
    /// - **Messaging**: PRIVMSG, NOTICE
    /// - **Connection**: NICK, USER, QUIT
    /// - **Channels**: JOIN, PART, MODE
    /// - **Information**: WHOIS, WHO, ISON
    /// - **Custom**: Other commands and numeric responses
    ///
    /// - Parameters:
    ///   - origin: The origin of the messages.
    ///   - target: The recipient's nick, written as the first parameter of numeric and CAP
    ///     replies (RFC 2812 §2.4). `nil` keeps the target-less NeedleTail form.
    ///   - command: The IRC command to create messages for.
    ///   - tags: Optional IRCv3 tags to include in messages.
    ///   - authPacket: Optional authentication packet for JWT-based auth.
    ///   - logger: Logger instance for error reporting.
    /// - Returns: A throwing async stream that yields `IRCMessage` instances.
    public func createMessages(
        origin: String,
        target: String? = nil,
        command: IRCCommand,
        tags: [IRCTag]? = nil,
        authPacket: AuthPacket? = nil,
        logger: NeedleTailLogger
    ) async -> AsyncThrowingStream<IRCMessage, Error> {
        let packetDeriver = PacketDerivation()
        var streamContinuation: AsyncThrowingStream<IRCMessage, Error>.Continuation?
        let stream = AsyncThrowingStream<IRCMessage, Error>(bufferingPolicy: .unbounded) { continuation in
            streamContinuation = continuation
        }
        
        // Helper function to handle empty messages
        func handleEmptyMessage(for command: IRCCommand) async {
            let packet = await createEmptyPacket()
            guard let continuation = streamContinuation else { return }
            _ = await createIRCMessage(
                for: command,
                origin: origin,
                target: target,
                tags: tags,
                authPacket: authPacket,
                logger: logger,
                currentPacket: packet,
                continuation: continuation)
        }
        
        // Helper function to process packets and create IRC messages
        func processPackets(
            packets: AsyncStream<MultipartPacket>,
            command: IRCCommand
        ) async {
            guard let continuation = streamContinuation else { return }
            for await packet in packets {
                let succeeded = await createIRCMessage(
                    for: command,
                    origin: origin,
                    target: target,
                    tags: tags,
                    authPacket: authPacket,
                    logger: logger,
                    currentPacket: packet,
                    continuation: continuation)
                if !succeeded {
                    break
                }
            }
        }
        
        // Function to handle message processing
        func handleMessage(for command: IRCCommand, message: String, chunkCount: Int = 512) async {
            if message.isEmpty {
                await handleEmptyMessage(for: command)
            } else {
                let packets = await packetDeriver.calculateAndDispense(text: message, chunkCount: chunkCount)
                await processPackets(packets: packets, command: command)
            }
        }
        
        switch command {
        case .privMsg(_, let message), .notice(_, let message):
            await handleMessage(for: command, message: message, chunkCount: Self.bodyChunkBytes(origin: origin, command: command))
            
        case .quit(let message):
            if let message = message {
                await handleMessage(for: command, message: message)
            } else {
                await handleEmptyMessage(for: command)
            }
            
        case .otherCommand(let otherCommand, let messageArray):
            // Large payloads belong in `IRCBinaryMessage`, which has no line or base64 overhead.
            let message = messageArray.joined(separator: Constants.comma.rawValue)
            await handleMessage(for: .otherCommand(otherCommand, [message]), message: message)
        case .otherNumeric(let otherNumeric, let messageArray):
            let message = messageArray.joined(separator: Constants.comma.rawValue)
            await handleMessage(for: .otherNumeric(otherNumeric, [message]), message: message)
            
        default:
            await handleEmptyMessage(for: command)
        }
        return stream
    }
    
    /// Creates an empty packet for commands that don't require content.
    /// - Returns: A `MultipartPacket` representing an empty packet.
    private func createEmptyPacket() async -> MultipartPacket {
        return MultipartPacket(
            groupId: UUID().uuidString,
            date: Date(),
            partNumber: 1,
            totalParts: 1,
            message: ""
        )
    }
    
    /// Reassembles a chunked IRC message from its packet metadata.
    ///
    /// This method takes a wrapper IRC message that contains packet metadata in its tags
    /// and reassembles the complete message by processing the individual packets.
    ///
    /// ## Reassembly Process
    ///
    /// 1. **Metadata Extraction**: Extracts packet metadata from IRC tags
    /// 2. **Packet Processing**: Uses `PacketBuilder` to process the packet
    /// 3. **Message Reconstruction**: Rebuilds the complete IRC message
    /// 4. **Command Restoration**: Restores the original command with complete content
    ///
    /// ## Examples
    ///
    /// ```swift
    /// let messageGenerator = IRCMessageGenerator(executor: executor)
    ///
    /// // Reassemble a chunked message
    /// let reassembledMessage = try await messageGenerator.messageReassembler(ircMessage: chunkedMessage)
    /// if let completeMessage = reassembledMessage {
    ///     print("Complete message: \(completeMessage)")
    /// }
    /// ```
    ///
    /// ## Supported Commands
    ///
    /// The reassembler supports:
    /// - **PRIVMSG**: Private messages
    /// - **NOTICE**: Notice messages
    /// - **QUIT**: Quit messages
    /// - **Other Commands**: Custom commands with array parameters
    /// - **Numeric Commands**: Server responses
    ///
    /// - Parameter ircMessage: The wrapper IRC message containing packet metadata.
    /// - Returns: A reassembled `IRCMessage` with complete content, or `nil` if reassembly fails.
    public func messageReassembler(ircMessage: IRCMessage) async throws -> IRCMessage? {
        var ircMessage = ircMessage
        
        // Accept the legacy "@packet-metadata" spelling from old tag serialization, and the IRCv3
        // client-only "+packet-metadata", the form a standard server relays between clients.
        guard let packetTag = ircMessage.tags?.first(where: { ["packet-metadata", "@packet-metadata", "+packet-metadata"].contains($0.key) }) else { return nil }
        guard let data = Data(base64Encoded: packetTag.value) else { return nil }
        var packet = try BinaryDecoder().decode(MultipartPacket.self, from: data)
        // The piece is in the body too; use it when the tag carries no text.
        if packet.message?.isEmpty ?? true {
            switch ircMessage.command {
            case .privMsg(_, let body), .notice(_, let body):
                if !body.isEmpty { packet.message = body }
            default:
                break
            }
        }
        
        switch ircMessage.command {
        case .privMsg(let recipients, _):
            switch await packetBuilder.processPacket(packet) {
            case .message(let processedMessage):
                if !processedMessage.isEmpty {
                    ircMessage.command = .privMsg(recipients, processedMessage)
                } else {
                    ircMessage.command = .privMsg(recipients, "")
                }
            default:
                return nil
            }
        case .notice(let recipients, _):
            switch await packetBuilder.processPacket(packet) {
            case .message(let processedMessage):
                if !processedMessage.isEmpty {
                    ircMessage.command = .notice(recipients, processedMessage)
                } else {
                    ircMessage.command = .notice(recipients, "")
                }
            default:
                return nil
            }
        case .quit(_):
            switch await packetBuilder.processPacket(packet) {
            case .message(let processedMessage):
                if !processedMessage.isEmpty {
                    ircMessage.command = .quit(processedMessage)
                } else {
                    ircMessage.command = .quit("")
                }
            default:
                return nil
            }
        case .otherCommand(let command, _):
            switch await packetBuilder.processPacket(packet) {
            case .message(let processedMessage):
                if !processedMessage.isEmpty {
                    let rebuiltArray = processedMessage.components(separatedBy: Constants.comma.rawValue)
                    ircMessage.command = .otherCommand(command, rebuiltArray)
                } else {
                    ircMessage.command = .otherCommand(command, [])
                }
            default:
                return nil
            }
        case .otherNumeric(let command, _):
            switch await packetBuilder.processPacket(packet) {
            case .message(let processedMessage):
                if !processedMessage.isEmpty {
                    let rebuiltArray = processedMessage.components(separatedBy: Constants.comma.rawValue)
                    ircMessage.command = .otherNumeric(command, rebuiltArray)
                } else {
                    ircMessage.command = .otherNumeric(command, [])
                }
            default:
                return nil
            }
        case .pong(let server, let server2):
            // PONG commands may have empty messages - still process the packet
            switch await packetBuilder.processPacket(packet) {
            case .message(_):
                // PONG doesn't use the message content, but we process it for consistency
                ircMessage.command = .pong(server: server, server2: server2)
            default:
                // Even if no message, return the message as-is for single-part packets
                if packet.totalParts == 1 {
                    return ircMessage
                }
                return nil
            }
        case .ping(let server, let server2):
            // PING commands may have empty messages
            switch await packetBuilder.processPacket(packet) {
            case .message(_):
                ircMessage.command = .ping(server: server, server2: server2)
            default:
                if packet.totalParts == 1 {
                    return ircMessage
                }
                return nil
            }
        default:
            // For other commands, process the packet but return the message even if empty
            switch await packetBuilder.processPacket(packet) {
            case .message(_), .data(_):
                // Packet was processed successfully
                return ircMessage
            case .none:
                // For single-part messages, return even if empty
                if packet.totalParts == 1 {
                    return ircMessage
                }
                return nil
            }
        }
        return ircMessage
    }
}
