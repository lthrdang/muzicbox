struct DeviceReturn: Equatable {
    enum Decision: Equatable { case wait, restart, abandon }

    let inputUID: String?
    let outputUID: String
    /// `DeviceManager.selectionPicks` when the device was lost. Automatic fallbacks while devices come
    /// and go (sleep/wake) do not count; only a device picked on purpose drops the watch.
    let selectionPicks: Int
    let wasMuted: Bool

    func decide(present: Set<String>, selectionPicks: Int) -> Decision {
        guard selectionPicks == self.selectionPicks else { return .abandon }
        guard present.contains(outputUID) else { return .wait }
        if let inputUID, !present.contains(inputUID) { return .wait }
        return .restart
    }
}
