// Reads bounded ID3v2 lyrics frames and converts synchronized MP3 cues to enhanced LRC.
import Foundation

enum ID3Lyrics {
    private static func number(_ bytes: [UInt8], _ offset: Int, _ count: Int, safe: Bool = false) -> Int? {
        guard offset >= 0, offset + count <= bytes.count else { return nil }
        var value = 0
        for byte in bytes[offset..<(offset + count)] {
            if safe && byte > 127 { return nil }
            value = (value << (safe ? 7 : 8)) | Int(byte)
        }
        return value
    }

    private static func restored(_ bytes: ArraySlice<UInt8>) -> [UInt8] {
        var result = [UInt8]()
        var previous: UInt8 = 0
        for byte in bytes {
            if previous != 0xff || byte != 0 { result.append(byte) }
            previous = byte
        }
        return result
    }

    static func tagLength(_ header: [UInt8]) -> Int? {
        guard header.count >= 10, header.starts(with: "ID3".utf8), (2...4).contains(header[3]),
              let size = number(header, 6, 4, safe: true), size <= EmbeddedLyrics.maxTagBytes else { return nil }
        return size
    }

    static func read(_ bytes: [UInt8]) -> String? {
        guard let length = tagLength(bytes), length + 10 <= bytes.count else { return nil }
        let version = bytes[3]
        let flags = bytes[5]
        let unsync = flags & 0x80 != 0
        let body = bytes[10..<(10 + length)]
        let tag = unsync && version < 4 ? restored(body) : Array(body)
        var offset = 0
        if flags & 0x40 != 0 {
            // v2.2 uses this bit for compression. Only v2.4 counts the size field itself.
            guard version != 2, let extended = number(tag, 0, 4, safe: version == 4), extended >= 6 else { return nil }
            offset = extended + (version == 3 ? 4 : 0)
        }
        let idSize = version == 2 ? 3 : 4
        let header = version == 2 ? 6 : 10
        var fallback: String?
        while offset + header <= tag.count, tag[offset] != 0 {
            let id = String(decoding: tag[offset..<(offset + idSize)], as: UTF8.self)
            guard let size = number(tag, offset + idSize, idSize, safe: version == 4),
                  size > 0, offset + header + size <= tag.count else { break }
            let format = version == 2 ? 0 : tag[offset + 9]
            let start = offset + header
            offset = start + size
            let synced = id == "SYLT" || id == "SLT"
            guard synced || id == "USLT" || id == "ULT", size <= 1_048_576 else { continue }
            // Skip encrypted or compressed lyrics without losing a usable alternative.
            guard format & (version == 3 ? 0xc0 : 0x0c) == 0 else { continue }
            let payload = tag[start..<offset]
            let frame = version == 4 && (unsync || format & 2 != 0) ? restored(payload) : Array(payload)
            var index = format & (version == 3 ? 0x20 : 0x40) == 0 ? 0 : 1
            if version == 4 && format & 1 != 0 { index += 4 }
            guard index + (synced ? 6 : 4) < frame.count, frame[index] <= 3 else { continue }
            var text = TextReader(frame: frame, encoding: frame[index], cursor: index + (synced ? 6 : 4))
            guard text.next() != nil else { continue } // content descriptor
            if synced {
                guard frame[index + 5] <= 2 else { continue }
                let unit: Double
                switch frame[index + 4] {
                case 1:
                    let audio = 10 + length + (version == 4 && flags & 0x10 != 0 ? 10 : 0)
                    guard let duration = frameMilliseconds(bytes, at: audio) else { continue }
                    unit = duration
                case 2: unit = 1
                default: continue
                }
                if let lrc = synchronized(&text, unit: unit), !lrc.isEmpty { return lrc }
            } else if let raw = text.next(terminated: false), !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if fallback == nil || raw.range(of: #"\[\d{1,3}:\d{2}[.:]\d{2,3}\]"#, options: .regularExpression) != nil {
                    fallback = raw
                }
            }
        }
        return fallback
    }

    // MPEG Layer III timestamps in frames depend on the version and the sample rate.
    private static func frameMilliseconds(_ bytes: [UInt8], at i: Int) -> Double? {
        guard i + 4 <= bytes.count, bytes[i] == 0xff, bytes[i + 1] & 0xe6 == 0xe2 else { return nil }
        let version = (bytes[i + 1] >> 3) & 3
        let rate = Int((bytes[i + 2] >> 2) & 3)
        guard version != 1, rate < 3 else { return nil }
        let hz = [44100.0, 48000.0, 32000.0][rate]
        return (version == 0 ? 2 : 1) * 1_152_000 / hz
    }

    private struct TextReader {
        let frame: [UInt8]
        let encoding: UInt8
        var cursor: Int
        var endian: String.Encoding = .utf16LittleEndian

        mutating func next(terminated: Bool = true) -> String? {
            let width = encoding == 1 || encoding == 2 ? 2 : 1
            let start = cursor
            while cursor + width <= frame.count {
                if frame[cursor] == 0 && (width == 1 || frame[cursor + 1] == 0) { break }
                cursor += width
            }
            let end = cursor
            if cursor + width <= frame.count { cursor += width }
            else if terminated || cursor != frame.count { return nil }
            var data = frame[start..<end]
            switch encoding {
            case 0: return String(String.UnicodeScalarView(data.map { Unicode.Scalar($0) }))
            case 1:
                if data.starts(with: [0xff, 0xfe]) { endian = .utf16LittleEndian; data = data.dropFirst(2) }
                else if data.starts(with: [0xfe, 0xff]) { endian = .utf16BigEndian; data = data.dropFirst(2) }
            case 2: endian = .utf16BigEndian
            default: return String(bytes: data, encoding: .utf8)
            }
            return String(bytes: data, encoding: endian)
        }
    }

    private static func synchronized(_ reader: inout TextReader, unit: Double) -> String? {
        var cues: [(String, Int)] = []
        var explicitLines = false
        while reader.cursor < reader.frame.count {
            guard cues.count < 32_768, let piece = reader.next(),
                  let stamp = number(reader.frame, reader.cursor, 4) else { return nil }
            reader.cursor += 4
            let ms = Int((Double(stamp) * unit).rounded())
            guard ms < 60_000_000, ms >= (cues.last?.1 ?? 0) else { return nil }
            if piece.contains(where: { $0.isNewline }) { explicitLines = true }
            cues.append((piece, ms))
        }
        // Taggers write either complete lines or fragments with the whitespace on either side.
        let fragments = explicitLines || cues.contains { $0.0.first?.isWhitespace == true || $0.0.last?.isWhitespace == true }
        var rows: [String] = []
        var row = ""
        var firstStamp = ""
        var hasWords = false
        func clock(_ ms: Int) -> String {
            String(format: "%02d:%02d.%03d", ms / 60_000, ms / 1000 % 60, ms % 1000)
        }
        func finish(_ ms: Int) {
            guard !row.isEmpty else { return }
            if hasWords { row += "<" + clock(ms) + ">" }
            rows.append("[" + firstStamp + "]" + row)
            row = ""
            hasWords = false
        }
        for (piece, ms) in cues {
            if !fragments {
                if !piece.isEmpty { rows.append("[" + clock(ms) + "]" + piece) }
                continue
            }
            if piece.isEmpty { finish(ms); continue }
            for (i, part) in piece.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).enumerated() {
                if i > 0 || (!explicitLines && row.utf8.count >= 110 && part.first?.isWhitespace == true) { finish(ms) }
                guard !part.isEmpty else { continue }
                if row.isEmpty {
                    guard !part.allSatisfy({ $0.isWhitespace }) else { continue }
                    firstStamp = clock(ms)
                } else if part.first?.isWhitespace == true || row.last?.isWhitespace == true {
                    // A single cue per line is line-synced. Add word markers only on a second cue.
                    if !hasWords { row = "<" + firstStamp + ">" + row }
                    hasWords = true
                    row += "<" + clock(ms) + ">"
                }
                row += part
            }
        }
        if !row.isEmpty { rows.append("[" + firstStamp + "]" + row) }
        return rows.isEmpty ? nil : rows.joined(separator: "\n")
    }
}
