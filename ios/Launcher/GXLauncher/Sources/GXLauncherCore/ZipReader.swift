/*
**	Command & Conquer Generals Zero Hour(tm)
**	Copyright 2025 Electronic Arts Inc.
**
**	This program is free software: you can redistribute it and/or modify
**	it under the terms of the GNU General Public License as published by
**	the Free Software Foundation, either version 3 of the License, or
**	(at your option) any later version.
**
**	This program is distributed in the hope that it will be useful,
**	but WITHOUT ANY WARRANTY; without even the implied warranty of
**	MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
**	GNU General Public License for more details.
**
**	You should have received a copy of the GNU General Public License
**	along with this program.  If not, see <http://www.gnu.org/licenses/>.
*/

// GeneralsX @feature iOS launcher 08/12/2026 (Ahmed Hasanen) A small ZIP extractor for mod imports.
// iOS has no ZIP API, and mods come as .zip. Reads the central directory (ZIP64 included), and
// extracts stored and deflated entries by streaming through the Compression framework (raw DEFLATE),
// so a 2 GB archive inside a mod never has to fit in memory. Encrypted entries are refused, and
// every name is checked so nothing can be written outside the destination folder.

import Foundation
#if canImport(Compression)
import Compression
#endif

public enum ZipReader {
    public enum ZipError: Error, Equatable {
        case notAZip
        case unsupported(String)
        case encrypted
        case unsafePath(String)
        case corrupt(String)
        case cancelled
    }

    public struct Entry {
        public let name: String
        public let method: UInt16
        public let flags: UInt16
        public let compressedSize: UInt64
        public let uncompressedSize: UInt64
        public let localHeaderOffset: UInt64
        public var isDirectory: Bool { name.hasSuffix("/") }
    }

    // MARK: Reading the directory

    public static func entries(of url: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.notAZip }

        // End of central directory: in the last 64 KiB + 22 bytes.
        let tailLength = min(fileSize, 65_557)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard let eocd = lastIndex(of: [0x50, 0x4b, 0x05, 0x06], in: tail) else { throw ZipError.notAZip }

        var count = UInt64(le16(tail, eocd + 10))
        var dirSize = UInt64(le32(tail, eocd + 12))
        var dirOffset = UInt64(le32(tail, eocd + 16))

        if count == 0xFFFF || dirSize == 0xFFFF_FFFF || dirOffset == 0xFFFF_FFFF {
            // ZIP64: the locator sits right before the EOCD.
            guard eocd >= 20, le32(tail, eocd - 20) == 0x0706_4b50 else { throw ZipError.corrupt("zip64 locator") }
            let zip64Offset = le64(tail, eocd - 20 + 8)
            try handle.seek(toOffset: zip64Offset)
            let record = try handle.read(upToCount: 56) ?? Data()
            guard record.count == 56, le32(record, 0) == 0x0606_4b50 else { throw ZipError.corrupt("zip64 record") }
            count = le64(record, 32)
            dirSize = le64(record, 40)
            dirOffset = le64(record, 48)
        }
        guard dirOffset + dirSize <= fileSize, count < 1_000_000 else { throw ZipError.corrupt("directory bounds") }

        try handle.seek(toOffset: dirOffset)
        let dir = try handle.read(upToCount: Int(dirSize)) ?? Data()
        var result: [Entry] = []
        result.reserveCapacity(Int(count))
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= dir.count, le32(dir, p) == 0x0201_4b50 else { throw ZipError.corrupt("central entry") }
            let flags = le16(dir, p + 8)
            let method = le16(dir, p + 10)
            var compressed = UInt64(le32(dir, p + 20))
            var uncompressed = UInt64(le32(dir, p + 24))
            let nameLength = Int(le16(dir, p + 28))
            let extraLength = Int(le16(dir, p + 30))
            let commentLength = Int(le16(dir, p + 32))
            var localOffset = UInt64(le32(dir, p + 42))
            guard p + 46 + nameLength + extraLength + commentLength <= dir.count else { throw ZipError.corrupt("entry length") }
            let nameData = dir.subdata(in: (p + 46)..<(p + 46 + nameLength))
            let name = (flags & 0x0800) != 0
                ? String(decoding: nameData, as: UTF8.self)
                : (String(data: nameData, encoding: .utf8) ?? String(data: nameData, encoding: .isoLatin1) ?? "")

            // ZIP64 extra field: the 64-bit values, in order, for the fields that overflowed.
            var e = p + 46 + nameLength
            let extraEnd = e + extraLength
            while e + 4 <= extraEnd {
                let id = le16(dir, e)
                let size = Int(le16(dir, e + 2))
                if id == 0x0001 {
                    var q = e + 4
                    if uncompressed == 0xFFFF_FFFF, q + 8 <= e + 4 + size { uncompressed = le64(dir, q); q += 8 }
                    if compressed == 0xFFFF_FFFF, q + 8 <= e + 4 + size { compressed = le64(dir, q); q += 8 }
                    if localOffset == 0xFFFF_FFFF, q + 8 <= e + 4 + size { localOffset = le64(dir, q); q += 8 }
                }
                e += 4 + size
            }
            result.append(Entry(name: name, method: method, flags: flags, compressedSize: compressed,
                                uncompressedSize: uncompressed, localHeaderOffset: localOffset))
            p += 46 + nameLength + extraLength + commentLength
        }
        return result
    }

    /// A safe relative path for an entry name, or nil for the root itself. Throws on traversal.
    public static func safeRelativePath(_ raw: String) throws -> String? {
        let name = raw.replacingOccurrences(of: "\\", with: "/")
        if name.hasPrefix("/") || name.contains(":") { throw ZipError.unsafePath(raw) }
        var parts: [String] = []
        for part in name.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { throw ZipError.unsafePath(raw) }
            parts.append(String(part))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    // MARK: Extracting

    /// Extracts every entry into `destination` (created). `progress` gets bytes written so far and
    /// the total; return false from `shouldContinue` to cancel. `include`, when given, picks the
    /// entries (by their name in the archive) to extract; the others are skipped.
    public static func extract(_ url: URL, to destination: URL,
                               include: ((String) -> Bool)? = nil,
                               progress: ((UInt64, UInt64) -> Void)? = nil,
                               shouldContinue: (() -> Bool)? = nil) throws {
        let list = try entries(of: url).filter { include?($0.name) ?? true }
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let total = list.reduce(UInt64(0)) { $0 + $1.uncompressedSize }
        var written: UInt64 = 0

        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }

        for entry in list {
            if let shouldContinue, !shouldContinue() { throw ZipError.cancelled }
            guard let relative = try safeRelativePath(entry.name) else { continue }
            let target = destination.appendingPathComponent(relative)
            if entry.isDirectory {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                continue
            }
            if (entry.flags & 0x0001) != 0 { throw ZipError.encrypted }
            guard entry.method == 0 || entry.method == 8 else {
                throw ZipError.unsupported("compression method \(entry.method) in \(entry.name)")
            }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

            try input.seek(toOffset: entry.localHeaderOffset)
            let header = try input.read(upToCount: 30) ?? Data()
            guard header.count == 30, le32(header, 0) == 0x0403_4b50 else { throw ZipError.corrupt("local header of \(entry.name)") }
            let dataStart = entry.localHeaderOffset + 30 + UInt64(le16(header, 26)) + UInt64(le16(header, 28))
            try input.seek(toOffset: dataStart)

            fm.createFile(atPath: target.path, contents: nil)
            let output = try FileHandle(forWritingTo: target)
            defer { try? output.close() }

            if entry.method == 0 {
                var remaining = entry.compressedSize
                while remaining > 0 {
                    let chunk = try input.read(upToCount: Int(min(remaining, 1 << 20))) ?? Data()
                    if chunk.isEmpty { throw ZipError.corrupt("truncated \(entry.name)") }
                    output.write(chunk)
                    remaining -= UInt64(chunk.count)
                    written += UInt64(chunk.count)
                    progress?(written, total)
                }
            } else {
                try inflate(from: input, compressedSize: entry.compressedSize, to: output) { produced in
                    written += produced
                    progress?(written, total)
                }
            }
        }
    }

    private static func inflate(from input: FileHandle, compressedSize: UInt64, to output: FileHandle,
                                produced: (UInt64) -> Void) throws {
#if canImport(Compression)
        let bufferSize = 1 << 18
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { destination.deallocate() }
        var stream = compression_stream(dst_ptr: destination, dst_size: bufferSize,
                                        src_ptr: UnsafePointer(destination), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw ZipError.unsupported("deflate")
        }
        defer { compression_stream_destroy(&stream) }

        var remaining = compressedSize
        var finished = false
        while !finished {
            let chunk = remaining > 0 ? (try input.read(upToCount: Int(min(remaining, UInt64(bufferSize)))) ?? Data()) : Data()
            if remaining > 0 && chunk.isEmpty { throw ZipError.corrupt("truncated deflate data") }
            remaining -= UInt64(chunk.count)
            let isLast = remaining == 0
            try chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stream.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(destination)
                stream.src_size = chunk.count
                repeat {
                    stream.dst_ptr = destination
                    stream.dst_size = bufferSize
                    let status = compression_stream_process(&stream, isLast ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0)
                    let count = bufferSize - stream.dst_size
                    if count > 0 {
                        output.write(Data(bytes: destination, count: count))
                        produced(UInt64(count))
                    }
                    switch status {
                    case COMPRESSION_STATUS_END: finished = true
                    case COMPRESSION_STATUS_OK: break
                    default: throw ZipError.corrupt("deflate stream")
                    }
                } while !finished && (stream.src_size > 0 || (isLast && stream.dst_size == 0))
            }
            if isLast && !finished && chunk.isEmpty { throw ZipError.corrupt("deflate stream ended early") }
        }
#else
        throw ZipError.unsupported("deflate")
#endif
    }

    // MARK: Little-endian helpers

    static func le16(_ d: Data, _ o: Int) -> UInt16 {
        UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8
    }
    static func le32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(le16(d, o)) | UInt32(le16(d, o + 2)) << 16
    }
    static func le64(_ d: Data, _ o: Int) -> UInt64 {
        UInt64(le32(d, o)) | UInt64(le32(d, o + 4)) << 32
    }
    static func lastIndex(of pattern: [UInt8], in data: Data) -> Int? {
        guard data.count >= pattern.count else { return nil }
        var i = data.count - pattern.count
        while i >= 0 {
            if data[data.startIndex + i] == pattern[0],
               data[data.startIndex + i + 1] == pattern[1],
               data[data.startIndex + i + 2] == pattern[2],
               data[data.startIndex + i + 3] == pattern[3] {
                return i
            }
            i -= 1
        }
        return nil
    }
}
