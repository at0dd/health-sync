import Foundation

/// Just enough of the ZIP format to unpack Garmin's activity downloads: stored and deflated entries,
/// found through the central directory. Not a general-purpose unzipper (no ZIP64, encryption or spanning).
enum ZipArchive {
    struct Entry {
        var name: String
        var data: Data
    }

    enum ZipError: Error {
        case notAZip
        case unsupportedCompression(UInt16)
        case corrupt
    }

    static func entries(in archive: Data) throws -> [Entry] {
        let bytes = [UInt8](archive)
        func u16(_ i: Int) throws -> Int {
            guard i + 2 <= bytes.count else { throw ZipError.corrupt }
            return Int(bytes[i]) | Int(bytes[i + 1]) << 8
        }
        func u32(_ i: Int) throws -> Int {
            guard i + 4 <= bytes.count else { throw ZipError.corrupt }
            return try u16(i) | u16(i + 2) << 16
        }

        // The end-of-central-directory record is in the last 22 bytes plus up to 64 KB of comment.
        let lowest = max(0, bytes.count - 22 - 65_535)
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: lowest, by: -1).first(where: { (try? u32($0)) == 0x0605_4B50 })
        else { throw ZipError.notAZip }

        let count = try u16(end + 10)
        var offset = try u32(end + 16)
        var entries: [Entry] = []
        for _ in 0..<count {
            guard try u32(offset) == 0x0201_4B50 else { throw ZipError.corrupt }
            let method = UInt16(try u16(offset + 10))
            let compressedSize = try u32(offset + 20)
            let size = try u32(offset + 24)
            let nameLength = try u16(offset + 28)
            let extraLength = try u16(offset + 30)
            let commentLength = try u16(offset + 32)
            let localHeader = try u32(offset + 42)
            guard offset + 46 + nameLength <= bytes.count else { throw ZipError.corrupt }
            let name = String(decoding: bytes[(offset + 46)..<(offset + 46 + nameLength)], as: UTF8.self)
            offset += 46 + nameLength + extraLength + commentLength

            guard try u32(localHeader) == 0x0403_4B50 else { throw ZipError.corrupt }
            let dataStart = localHeader + 30 + (try u16(localHeader + 26)) + (try u16(localHeader + 28))
            guard dataStart + compressedSize <= bytes.count else { throw ZipError.corrupt }
            let raw = archive.subdata(in: (archive.startIndex + dataStart)..<(archive.startIndex + dataStart + compressedSize))

            let data: Data
            switch method {
            case 0:
                data = raw
            case 8:
                // NSData's `.zlib` is raw DEFLATE (RFC 1951), which is what ZIP stores.
                data = try (raw as NSData).decompressed(using: .zlib) as Data
            default:
                throw ZipError.unsupportedCompression(method)
            }
            guard data.count == size else { throw ZipError.corrupt }
            entries.append(Entry(name: name, data: data))
        }
        return entries
    }
}
