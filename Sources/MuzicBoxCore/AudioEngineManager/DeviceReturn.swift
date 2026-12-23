struct DeviceReturn: Equatable {
    enum Decision: Equatable { case wait, restart, abandon }

    let inputUID: String?
    let outputUID: String
    /// `DeviceManager.selectionPicks` when the device was lost. Automatic fallbacks while devices come
    /// and go (sleep/wake) do not count; only a device picked on purpose drops the watch.
    let selectionPicks: Int
    let wasMuted: Bool
    /// The last MUTE ALL state set while waiting (Space, Esc, remote, scene); it wins over `wasMuted`.
    private(set) var muteSetWhileWaiting: Bool?

    init(inputUID: String?, outputUID: String, selectionPicks: Int, wasMuted: Bool) {
        self.inputUID = inputUID
        self.outputUID = outputUID
        self.selectionPicks = selectionPicks
        self.wasMuted = wasMuted
    }

    var muteAfterRestart: Bool { muteSetWhileWaiting ?? wasMuted }

    mutating func muteSet(_ muted: Bool) { muteSetWhileWaiting = muted }

    func decide(present: Set<String>, selectionPicks: Int) -> Decision {
        guard selectionPicks == self.selectionPicks else { return .abandon }
        guard present.contains(outputUID) else { return .wait }
        if let inputUID, !present.contains(inputUID) { return .wait }
        return .restart
    }
}
