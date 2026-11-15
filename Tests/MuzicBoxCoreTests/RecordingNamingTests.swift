import Foundation
import Testing
@testable import MuzicBoxCore

@Suite("Recording naming")
struct RecordingNamingTests {
    private let utc = TimeZone(identifier: "UTC")!

    /// 2026-11-15 20:31:05 UTC.
    private var date: Date {
        DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: utc,
                       year: 2026, month: 11, day: 15, hour: 20, minute: 31, second: 5).date!
    }

    @Test func prefixIsDeterministic() {
        #expect(RecordingNaming.prefix(for: date, timeZone: utc) == "2026-11-15_20-31-05")
        #expect(RecordingNaming.prefix(for: date, timeZone: TimeZone(secondsFromGMT: 7 * 3600)!)
                == "2026-11-16_03-31-05")
        #expect(RecordingNaming.prefix(for: date.addingTimeInterval(0.9), timeZone: utc) == "2026-11-15_20-31-05")
    }

    @Test func sanitizing() {
        #expect(RecordingNaming.sanitize("Mic/Vocal:1") == "Mic-Vocal-1")
        #expect(RecordingNaming.sanitize("a\\b*c?d\"e<f>g|h") == "a-b-c-d-e-f-g-h")
        #expect(RecordingNaming.sanitize("Giọng hát chính") == "Giọng hát chính")
        // Decomposed diacritics are kept, in precomposed form.
        #expect(RecordingNaming.sanitize("Gio\u{0323}ng") == "Gi\u{1ECD}ng")
        #expect(RecordingNaming.sanitize("\u{0007}Bell\tName\n") == "Bell Name")
        #expect(RecordingNaming.sanitize("Lead\u{200B}Vox\u{0000}") == "LeadVox")
        #expect(RecordingNaming.sanitize("..hidden") == "hidden")
        #expect(RecordingNaming.sanitize("  a   b  ") == "a b")
        #expect(RecordingNaming.sanitize("name.") == "name")
        #expect(RecordingNaming.sanitize("///") == "")
        #expect(RecordingNaming.sanitize("") == "")
        let long = String(repeating: "ư", count: 100)
        #expect(RecordingNaming.sanitize(long) == String(repeating: "ư", count: RecordingNaming.maxNameLength))
        // A cut that lands after a space does not leave it dangling.
        let spaced = String(repeating: "a", count: 39) + " tail"
        #expect(RecordingNaming.sanitize(spaced) == String(repeating: "a", count: 39))
        #expect(RecordingNaming.sanitize("abcdef", maxLength: 3) == "abc")
        // A reserved scalar inside a multi-scalar character is still replaced.
        #expect(!RecordingNaming.sanitize("a/\u{0301}b").contains("/"))
        #expect(!RecordingNaming.sanitize("\u{0D4E}/x").unicodeScalars.contains("/"))
        // Characters with no size bound are capped in bytes too.
        let flags = RecordingNaming.sanitize(String(repeating: "🇻🇳", count: 40))
        #expect(flags.utf8.count <= RecordingNaming.maxNameBytes && !flags.isEmpty)
        let stacked = RecordingNaming.sanitize(String(repeating: "a" + String(repeating: "\u{0301}", count: 15), count: 16))
        #expect(stacked.utf8.count <= RecordingNaming.maxNameBytes)
    }

    @Test func stemsAndFileNames() {
        #expect(RecordingNaming.channelStem(number: 1, name: "Mic") == "CH1-Mic")
        #expect(RecordingNaming.channelStem(number: 3, name: "  ") == "CH3")
        #expect(RecordingNaming.channelStem(number: 8, name: "Tất cả app") == "CH8-Tất cả app")
        #expect(RecordingNaming.fileName(prefix: "2026-11-15_20-31-05", stem: RecordingNaming.mixStem,
                                         format: .wav24) == "2026-11-15_20-31-05_Mix.wav")
        #expect(RecordingNaming.fileName(prefix: "P", stem: "CH1-Mic", format: .m4a) == "P_CH1-Mic.m4a")
        #expect(WAVFileWriter.partURL(URL(fileURLWithPath: "/x/P_Mix.wav"), part: 2).path == "/x/P_Mix_part2.wav")
    }

    @Test func takeSharesOnePrefixAndNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MuzicBoxNamingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stems = [RecordingNaming.mixStem, RecordingNaming.channelStem(number: 1, name: "Mic")]

        let first = RecordingNaming.takeURLs(directory: dir, date: date, stems: stems, format: .wav24, timeZone: utc)
        #expect(first.map(\.lastPathComponent) == ["2026-11-15_20-31-05_Mix.wav", "2026-11-15_20-31-05_CH1-Mic.wav"])
        #expect(first.allSatisfy { $0.deletingLastPathComponent().path == dir.path })

        // Only one file of the earlier take exists: the whole new take moves to "-2".
        try Data().write(to: first[1])
        let second = RecordingNaming.takeURLs(directory: dir, date: date, stems: stems, format: .wav24, timeZone: utc)
        #expect(second.map(\.lastPathComponent) == ["2026-11-15_20-31-05-2_Mix.wav", "2026-11-15_20-31-05-2_CH1-Mic.wav"])

        // A split continuation counts as taken too.
        try Data().write(to: WAVFileWriter.partURL(second[0], part: 2))
        let third = RecordingNaming.takeURLs(directory: dir, date: date, stems: stems, format: .wav24, timeZone: utc)
        #expect(third[0].lastPathComponent == "2026-11-15_20-31-05-3_Mix.wav")

        // Another extension does not collide.
        let m4a = RecordingNaming.takeURLs(directory: dir, date: date, stems: stems, format: .m4a, timeZone: utc)
        #expect(m4a[0].lastPathComponent == "2026-11-15_20-31-05_Mix.m4a")

        // Duplicate stems in one take stay distinct.
        let dup = RecordingNaming.takeURLs(directory: dir, date: date.addingTimeInterval(60),
                                           stems: ["CH1", "CH1", "CH1"], format: .wav24, timeZone: utc)
        #expect(dup.map(\.lastPathComponent) == ["2026-11-15_20-32-05_CH1.wav", "2026-11-15_20-32-05_CH1-2.wav",
                                                 "2026-11-15_20-32-05_CH1-3.wav"])
    }
}
