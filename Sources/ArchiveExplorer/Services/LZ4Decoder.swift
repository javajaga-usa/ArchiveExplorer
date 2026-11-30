import Foundation

/// Pure-Swift decoder for `.lz4` files (the standard LZ4 *frame* format written by the
/// `lz4` command, plus the legacy format of `lz4 -l`). macOS ships no `lz4` tool and its
/// Compression framework only reads Apple's own LZ4 framing, so this keeps `.lz4` and
/// `.tar.lz4` working on any Mac with nothing installed.
enum LZ4Decoder {

    enum DecodeError: LocalizedError {
        case notLZ4, corrupt(String), io(String)
        var errorDescription: String? {
            switch self {
            case .notLZ4: return "Not an LZ4 file."
            case .corrupt(let s): return "Corrupt LZ4 data (\(s))."
            case .io(let s): return s
            }
        }
    }

    private static let frameMagic: UInt32 = 0x184D2204
    private static let legacyMagic: UInt32 = 0x184C2102
    private static let window = 65_536

    /// Decompresses `input` into `output`. `isCancelled` is polled between blocks.
    static func decompress(_ input: URL, to output: URL, isCancelled: () -> Bool = { false }) throws {
        let data: Data
        do { data = try Data(contentsOf: input, options: .alwaysMapped) } catch {
            throw DecodeError.io("Could not read \(input.lastPathComponent): \(error.localizedDescription)")
        }
        FileManager.default.createFile(atPath: output.path, contents: nil)
        guard let sink = try? FileHandle(forWritingTo: output) else {
            throw DecodeError.io("Could not create \(output.lastPathComponent)")
        }
        defer { try? sink.close() }

        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let src = raw.bindMemory(to: UInt8.self)
            var pos = 0
            var out: [UInt8] = []
            out.reserveCapacity(8 << 20)

            func u32(_ at: Int) throws -> UInt32 {
                guard at + 4 <= src.count else { throw DecodeError.corrupt("truncated") }
                return UInt32(src[at]) | UInt32(src[at + 1]) << 8 | UInt32(src[at + 2]) << 16 | UInt32(src[at + 3]) << 24
            }
            /// Writes everything but the last 64 KB (kept as match history) once the buffer is big.
            func flush(all: Bool) throws {
                let keep = all ? 0 : window
                guard out.count > keep, all || out.count > (4 << 20) else { return }
                let n = out.count - keep
                do { try sink.write(contentsOf: out[0..<n]) } catch { throw DecodeError.io(error.localizedDescription) }
                out.removeFirst(n)
            }

            var frames = 0
            while pos < src.count {
                let magic = try u32(pos)
                if magic & 0xFFFF_FFF0 == 0x184D_2A50 {          // skippable frame
                    pos += 8 + Int(try u32(pos + 4)); continue
                }
                if magic == legacyMagic {
                    pos += 4
                    while pos + 4 <= src.count {
                        let size = Int(try u32(pos))
                        if size == Int(legacyMagic) || size == Int(frameMagic) { break }   // next frame
                        pos += 4
                        guard pos + size <= src.count else { throw DecodeError.corrupt("legacy block") }
                        try decodeBlock(src, pos, pos + size, into: &out)
                        pos += size
                        if isCancelled() { throw CancellationError() }
                        try flush(all: true)   // legacy blocks are independent
                    }
                    frames += 1
                    continue
                }
                guard magic == frameMagic else {
                    if frames > 0 { break }   // trailing garbage after a valid frame
                    throw DecodeError.notLZ4
                }
                pos += 4
                guard pos + 2 <= src.count else { throw DecodeError.corrupt("header") }
                let flg = src[pos]; pos += 2   // FLG, BD
                guard flg >> 6 == 1 else { throw DecodeError.corrupt("unsupported version") }
                let blockChecksum = flg & 0x10 != 0
                let contentSize = flg & 0x08 != 0
                let contentChecksum = flg & 0x04 != 0
                let dictID = flg & 0x01 != 0
                if contentSize { pos += 8 }
                if dictID { throw DecodeError.corrupt("preset dictionaries are not supported") }
                pos += 1   // header checksum

                while true {
                    let word = try u32(pos); pos += 4
                    if word == 0 { break }   // end mark
                    let size = Int(word & 0x7FFF_FFFF)
                    guard pos + size <= src.count else { throw DecodeError.corrupt("block size") }
                    if word & 0x8000_0000 != 0 {
                        out.append(contentsOf: UnsafeBufferPointer(rebasing: src[pos..<(pos + size)]))
                    } else {
                        try decodeBlock(src, pos, pos + size, into: &out)
                    }
                    pos += size
                    if blockChecksum { pos += 4 }
                    if isCancelled() { throw CancellationError() }
                    try flush(all: false)
                }
                if contentChecksum { pos += 4 }
                frames += 1
            }
            try flush(all: true)
        }
    }

    /// Decodes one LZ4 block (sequences of literals + back-references) onto `out`.
    /// Back-references may reach into earlier blocks still held in `out`.
    private static func decodeBlock(_ src: UnsafeBufferPointer<UInt8>, _ start: Int, _ end: Int,
                                    into out: inout [UInt8]) throws {
        var i = start
        while i < end {
            let token = src[i]; i += 1
            var litLen = Int(token >> 4)
            if litLen == 15 {
                while true {
                    guard i < end else { throw DecodeError.corrupt("literal length") }
                    let b = src[i]; i += 1; litLen += Int(b)
                    if b != 255 { break }
                }
            }
            guard i + litLen <= end else { throw DecodeError.corrupt("literals") }
            out.append(contentsOf: UnsafeBufferPointer(rebasing: src[i..<(i + litLen)]))
            i += litLen
            if i >= end { break }   // the last sequence has literals only

            guard i + 2 <= end else { throw DecodeError.corrupt("offset") }
            let offset = Int(src[i]) | Int(src[i + 1]) << 8; i += 2
            guard offset > 0, offset <= out.count else { throw DecodeError.corrupt("offset out of range") }
            var matchLen = Int(token & 0x0F) + 4
            if token & 0x0F == 15 {
                while true {
                    guard i < end else { throw DecodeError.corrupt("match length") }
                    let b = src[i]; i += 1; matchLen += Int(b)
                    if b != 255 { break }
                }
            }
            var from = out.count - offset
            if offset >= matchLen {
                out.append(contentsOf: out[from..<(from + matchLen)])
            } else {
                // Overlapping copy (run-length style): byte by byte.
                out.reserveCapacity(out.count + matchLen)
                for _ in 0..<matchLen { out.append(out[from]); from += 1 }
            }
        }
    }
}
