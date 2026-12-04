import CZlib
import Foundation

/// One file inside a zip archive, uncompressed.
public struct ZipEntry: Equatable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }
}

public enum ZipError: Error, CustomStringConvertible {
    case notAZip
    case unsupported(String)
    case corrupt(String)

    public var description: String {
        switch self {
        case .notAZip: return "The file isn't a zip archive."
        case .unsupported(let what): return "The file uses a zip feature Lean Sheets can't read yet (\(what))."
        case .corrupt(let what): return "The file is damaged (\(what))."
        }
    }
}

/// The small part of the zip format an .xlsx needs: stored and deflated entries, no encryption, no ZIP64.
/// An .xlsx is a zip of XML files, so this and zlib are all it takes to open one.
public enum Zip {
    public static func read(_ data: Data) throws -> [ZipEntry] {
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw ZipError.notAZip }

        // The end-of-central-directory record sits in the last 22 bytes plus up to 64 KB of comment.
        var eocd = -1
        var i = bytes.count - 22
        let lowest = max(0, bytes.count - 22 - 65_535)
        while i >= lowest {
            if bytes.u32(at: i) == 0x0605_4B50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipError.notAZip }

        let count = Int(bytes.u16(at: eocd + 10))
        let directoryOffset = Int(bytes.u32(at: eocd + 16))
        if bytes.u32(at: eocd + 16) == 0xFFFF_FFFF || count == 0xFFFF { throw ZipError.unsupported("ZIP64") }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(count)
        var p = directoryOffset
        for _ in 0..<count {
            guard p + 46 <= bytes.count, bytes.u32(at: p) == 0x0201_4B50 else {
                throw ZipError.corrupt("central directory")
            }
            let flags = bytes.u16(at: p + 8)
            let method = bytes.u16(at: p + 10)
            let compressedSize = Int(bytes.u32(at: p + 20))
            let size = Int(bytes.u32(at: p + 24))
            let nameLength = Int(bytes.u16(at: p + 28))
            let extraLength = Int(bytes.u16(at: p + 30))
            let commentLength = Int(bytes.u16(at: p + 32))
            let localOffset = Int(bytes.u32(at: p + 42))
            guard p + 46 + nameLength <= bytes.count else { throw ZipError.corrupt("entry name") }
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nameLength)], as: UTF8.self)
            p += 46 + nameLength + extraLength + commentLength

            if flags & 1 != 0 { throw ZipError.unsupported("encryption") }
            guard localOffset + 30 <= bytes.count, bytes.u32(at: localOffset) == 0x0403_4B50 else {
                throw ZipError.corrupt("local header for \(name)")
            }
            let start = localOffset + 30 + Int(bytes.u16(at: localOffset + 26)) + Int(bytes.u16(at: localOffset + 28))
            guard start + compressedSize <= bytes.count else { throw ZipError.corrupt("data for \(name)") }
            let raw = bytes[start..<(start + compressedSize)]

            let content: Data
            switch method {
            case 0: content = Data(raw)
            case 8: content = try inflate(raw, expectedSize: size)
            default: throw ZipError.unsupported("compression method \(method)")
            }
            if name.hasSuffix("/") && content.isEmpty { continue }  // a directory
            entries.append(ZipEntry(name: name, data: content))
        }
        return entries
    }

    public static func write(_ entries: [ZipEntry]) -> Data {
        var out = [UInt8]()
        var directory = [UInt8]()
        // A fixed timestamp (1 Jan 2000) keeps saves of the same content byte-identical.
        let dosTime: UInt16 = 0
        let dosDate: UInt16 = UInt16((2000 - 1980) << 9 | 1 << 5 | 1)

        for entry in entries {
            let name = Array(entry.name.utf8)
            let raw = [UInt8](entry.data)
            let checksum = crc(raw)
            var payload = deflate(raw)
            var method: UInt16 = 8
            if payload.count >= raw.count {
                payload = raw
                method = 0
            }
            let offset = UInt32(out.count)

            out.append32(0x0403_4B50)
            out.append16(20)
            out.append16(0x0800)  // names are UTF-8
            out.append16(method)
            out.append16(dosTime)
            out.append16(dosDate)
            out.append32(checksum)
            out.append32(UInt32(payload.count))
            out.append32(UInt32(raw.count))
            out.append16(UInt16(name.count))
            out.append16(0)
            out.append(contentsOf: name)
            out.append(contentsOf: payload)

            directory.append32(0x0201_4B50)
            directory.append16(20)
            directory.append16(20)
            directory.append16(0x0800)
            directory.append16(method)
            directory.append16(dosTime)
            directory.append16(dosDate)
            directory.append32(checksum)
            directory.append32(UInt32(payload.count))
            directory.append32(UInt32(raw.count))
            directory.append16(UInt16(name.count))
            directory.append16(0)
            directory.append16(0)
            directory.append16(0)
            directory.append16(0)
            directory.append32(0)
            directory.append32(offset)
            directory.append(contentsOf: name)
        }

        let directoryOffset = UInt32(out.count)
        out.append(contentsOf: directory)
        out.append32(0x0605_4B50)
        out.append16(0)
        out.append16(0)
        out.append16(UInt16(entries.count))
        out.append16(UInt16(entries.count))
        out.append32(UInt32(directory.count))
        out.append32(directoryOffset)
        out.append16(0)
        return Data(out)
    }

    static func crc(_ bytes: [UInt8]) -> UInt32 {
        bytes.withUnsafeBufferPointer { buffer in
            UInt32(crc32(0, buffer.baseAddress, uInt(buffer.count)))
        }
    }

    static func inflate(_ input: ArraySlice<UInt8>, expectedSize: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw ZipError.corrupt("zlib init")
        }
        defer { inflateEnd(&stream) }

        var output = [UInt8](repeating: 0, count: max(expectedSize, 1024))
        var produced = 0
        let source = Array(input)
        var status: Int32 = Z_OK
        source.withUnsafeBufferPointer { inBuffer in
            stream.next_in = UnsafeMutablePointer(mutating: inBuffer.baseAddress)
            stream.avail_in = uInt(inBuffer.count)
            repeat {
                if produced == output.count { output.append(contentsOf: [UInt8](repeating: 0, count: output.count)) }
                output.withUnsafeMutableBufferPointer { outBuffer in
                    stream.next_out = outBuffer.baseAddress! + produced
                    stream.avail_out = uInt(outBuffer.count - produced)
                    status = CZlib.inflate(&stream, Z_NO_FLUSH)
                    produced = outBuffer.count - Int(stream.avail_out)
                }
            } while status == Z_OK
        }
        guard status == Z_STREAM_END else { throw ZipError.corrupt("deflate stream") }
        return Data(output[0..<produced])
    }

    static func deflate(_ input: [UInt8]) -> [UInt8] {
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                            zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return input }
        defer { deflateEnd(&stream) }
        let bound = Int(deflateBound(&stream, uLong(input.count))) + 16
        var output = [UInt8](repeating: 0, count: bound)
        var status: Int32 = Z_OK
        input.withUnsafeBufferPointer { inBuffer in
            output.withUnsafeMutableBufferPointer { outBuffer in
                stream.next_in = UnsafeMutablePointer(mutating: inBuffer.baseAddress)
                stream.avail_in = uInt(inBuffer.count)
                stream.next_out = outBuffer.baseAddress
                stream.avail_out = uInt(outBuffer.count)
                status = CZlib.deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return input }
        return Array(output[0..<Int(stream.total_out)])
    }
}

extension Array where Element == UInt8 {
    func u16(at i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func u32(at i: Int) -> UInt32 {
        UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
    mutating func append16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func append32(_ v: UInt32) {
        append(UInt8(v & 0xFF)); append(UInt8((v >> 8) & 0xFF)); append(UInt8((v >> 16) & 0xFF)); append(UInt8(v >> 24))
    }
}
