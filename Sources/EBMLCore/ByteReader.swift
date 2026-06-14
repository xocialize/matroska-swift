//
// ByteReader.swift — EBMLCore
//
// A minimal cursor over a byte source. The protocol abstracts the source (an in-memory `Data` /
// mmap whole-file today; a streaming buffer later). All reads advance the cursor and throw
// `EBMLError.unexpectedEOF` when the source is exhausted.
//

import Foundation

public protocol ByteReader: AnyObject {
    /// Current read offset.
    var position: Int { get }
    /// Total length of the source (known for in-memory / mmap sources).
    var count: Int { get }
    var isAtEnd: Bool { get }

    func seek(to position: Int) throws
    func readByte() throws -> UInt8
    func peekByte() throws -> UInt8
    func readBytes(_ n: Int) throws -> Data
    /// Advance the cursor by `n` without materializing the bytes (skip an element's data).
    func skip(_ n: Int) throws
}

public extension ByteReader {
    var isAtEnd: Bool { position >= count }
}

/// In-memory `ByteReader` over a `Data` value (handles non-zero `startIndex` slices correctly).
public final class MemoryReader: ByteReader {
    private let data: Data
    public private(set) var position: Int

    public init(_ data: Data) {
        self.data = data
        self.position = 0
    }

    public var count: Int { data.count }

    public func seek(to position: Int) throws {
        guard position >= 0, position <= data.count else { throw EBMLError.unexpectedEOF }
        self.position = position
    }

    public func readByte() throws -> UInt8 {
        guard position < data.count else { throw EBMLError.unexpectedEOF }
        defer { position += 1 }
        return data[data.startIndex + position]
    }

    public func peekByte() throws -> UInt8 {
        guard position < data.count else { throw EBMLError.unexpectedEOF }
        return data[data.startIndex + position]
    }

    public func readBytes(_ n: Int) throws -> Data {
        guard n >= 0, position + n <= data.count else { throw EBMLError.unexpectedEOF }
        let lo = data.startIndex + position
        let slice = data[lo ..< lo + n]
        position += n
        return Data(slice)
    }

    public func skip(_ n: Int) throws {
        guard n >= 0, position + n <= data.count else { throw EBMLError.unexpectedEOF }
        position += n
    }
}
