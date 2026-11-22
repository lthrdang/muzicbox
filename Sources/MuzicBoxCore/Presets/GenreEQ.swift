import Foundation

public struct GenreEQ: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    /// LOW, LOW-MID, HIGH-MID, HIGH gain in dB at the default PEQ frequencies.
    public let gains: [Float]

    public static let maxGainDb: Float = 6
    public static let defaultsKey = "simple.eqPreset"

    public var eq: PEQ {
        var e = PEQ()
        for (key, gain) in zip(PEQ.bandKeys, gains) { e[keyPath: key].gainDb = gain }
        return e
    }

    public static let flat = GenreEQ(id: "flat", name: "Phẳng", gains: [0, 0, 0, 0])

    public static let all: [GenreEQ] = [
        flat,
        GenreEQ(id: "pop", name: "Pop", gains: [2, -1, 1, 3]),
        GenreEQ(id: "ballad", name: "Ballad / Nhạc vàng", gains: [3, 0, -1, 1]),
        GenreEQ(id: "bolero", name: "Bolero", gains: [2, 1, 0, 1]),
        GenreEQ(id: "rock", name: "Rock", gains: [4, -2, 2, 3]),
        GenreEQ(id: "edm", name: "EDM / Remix", gains: [6, -2, 0, 4]),
        GenreEQ(id: "hiphop", name: "Rap / Hip-hop", gains: [5, 0, 1, 1]),
        GenreEQ(id: "acoustic", name: "Acoustic", gains: [1, 1, 2, 2]),
        GenreEQ(id: "speech", name: "Giọng nói / Podcast", gains: [-3, 1, 3, 0]),
        GenreEQ(id: "karaoke", name: "Karaoke (mic)", gains: [-2, 0, 2, 2]),
    ]

    public static func preset(id: String) -> GenreEQ? { all.first { $0.id == id } }

    public static func matching(_ eq: PEQ) -> GenreEQ? { all.first { $0.eq == eq } }

    /// The preset chosen per channel (nil = none chosen), always `MixerSettings.channelCount` entries.
    public static func loadChoices(_ defaults: UserDefaults = .standard) -> [GenreEQ?] {
        let ids = defaults.stringArray(forKey: defaultsKey) ?? []
        return (0..<MixerSettings.channelCount).map { i in i < ids.count ? preset(id: ids[i]) : nil }
    }

    public static func saveChoice(_ genre: GenreEQ?, channel: Int, _ defaults: UserDefaults = .standard) {
        guard (0..<MixerSettings.channelCount).contains(channel) else { return }
        var ids = loadChoices(defaults).map { $0?.id ?? "" }
        ids[channel] = genre?.id ?? ""
        defaults.set(ids, forKey: defaultsKey)
    }
}
