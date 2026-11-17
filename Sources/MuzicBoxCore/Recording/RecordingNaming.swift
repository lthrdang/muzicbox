import Foundation

/// File names of a take: flat files in one folder sharing a timestamp prefix, e.g.
/// `2026-11-15_20-31-05_Mix.wav`, `2026-11-15_20-31-05_CH1-Mic.wav`. Never overwrites a file.
public enum RecordingNaming {
    /// Stem of the mix file.
    public static let mixStem = "Mix"
    /// Longest sanitized channel name kept, in characters.
    public static let maxNameLength = 40
    /// Longest sanitized channel name kept, in UTF-8 bytes, so prefix + stem + suffixes stay far
    /// below the 255-byte file-name limit whatever the characters are.
    public static let maxNameBytes = 120

    /// `yyyy-MM-dd_HH-mm-ss` in the given time zone (Gregorian calendar, ASCII digits).
    public static func prefix(for date: Date, timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ v: Int?) -> String { String(format: "%02ld", v ?? 0) }
        let day = [String(format: "%04ld", c.year ?? 0), two(c.month), two(c.day)].joined(separator: "-")
        let time = [two(c.hour), two(c.minute), two(c.second)].joined(separator: "-")
        return day + "_" + time
    }

    /// Makes a channel name safe as part of a file name on macOS and on drives later read by other
    /// systems: path separators and reserved characters become `-`, control and format characters
    /// are dropped, whitespace runs become one space, leading dots and surrounding spaces, dots and
    /// dashes are trimmed, and the result is cut to `maxLength` characters and `maxNameBytes`
    /// UTF-8 bytes. Letters with diacritics
    /// (Vietnamese) are kept, in precomposed (NFC) form. May return an empty string.
    public static func sanitize(_ name: String, maxLength: Int = maxNameLength) -> String {
        let reserved: Set<Unicode.Scalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        // Scalar pass first, so dropping an invisible scalar never drops the letter it clings to,
        // and a reserved scalar is caught even inside a multi-scalar character ("/" + accent).
        var scalars = String.UnicodeScalarView()
        for s in name.precomposedStringWithCanonicalMapping.unicodeScalars {
            if s.properties.isWhitespace { scalars.append(" "); continue }
            if reserved.contains(s) { scalars.append("-"); continue }
            switch s.properties.generalCategory {
            case .control, .format, .surrogate, .unassigned, .privateUse: continue
            default: scalars.append(s)
            }
        }
        var out = ""
        var pendingSpace = false
        for ch in String(scalars) {
            if ch.isWhitespace { pendingSpace = true; continue }
            if pendingSpace && !out.isEmpty { out.append(" ") }
            pendingSpace = false
            out.append(ch)
        }
        let edge: Set<Character> = [" ", ".", "-"]
        func trimmed(_ s: Substring) -> String {
            var s = s
            while let f = s.first, edge.contains(f) { s.removeFirst() }
            while let l = s.last, edge.contains(l) { s.removeLast() }
            return String(s)
        }
        let first = trimmed(Substring(out))
        var cut = first.prefix(max(0, maxLength))
        // A character has no size bound (flags, stacked accents): also cap the UTF-8 bytes.
        while cut.utf8.count > maxNameBytes { cut.removeLast() }
        return trimmed(cut)
    }

    /// Stem of a channel file: `CH<n>-<sanitized name>`, or `CH<n>` when the name sanitizes to
    /// nothing. `number` is the 1-based channel number shown in the UI.
    public static func channelStem(number: Int, name: String) -> String {
        let clean = sanitize(name)
        return clean.isEmpty ? "CH\(number)" : "CH\(number)-\(clean)"
    }

    /// `<prefix>_<stem>.<ext>`.
    public static func fileName(prefix: String, stem: String, format: RecordingFormat) -> String {
        "\(prefix)_\(stem).\(format.fileExtension)"
    }

    /// File URLs for every stem of one take, all sharing one prefix. When any of them (or its
    /// `_part2` continuation) already exists, the prefix gets a numeric suffix (`…_20-31-05-2`,
    /// `-3`, …) so no file of an earlier take is overwritten and the take keeps one prefix.
    /// Duplicate stems are made unique with the same kind of suffix.
    public static func takeURLs(directory: URL, date: Date, stems: [String], format: RecordingFormat,
                                timeZone: TimeZone = .current,
                                fileManager: FileManager = .default) -> [URL] {
        let base = prefix(for: date, timeZone: timeZone)
        var unique: [String] = []
        for stem in stems {
            var candidate = stem, n = 2
            while unique.contains(candidate) { candidate = "\(stem)-\(n)"; n += 1 }
            unique.append(candidate)
        }
        var attempt = 1
        while true {
            let p = attempt == 1 ? base : "\(base)-\(attempt)"
            let urls = unique.map { directory.appendingPathComponent(fileName(prefix: p, stem: $0, format: format)) }
            let taken = urls.contains { url in
                fileManager.fileExists(atPath: url.path)
                    || fileManager.fileExists(atPath: WAVFileWriter.partURL(url, part: 2).path)
            }
            if !taken { return urls }
            attempt += 1
        }
    }
}
