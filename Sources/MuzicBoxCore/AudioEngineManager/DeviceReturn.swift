struct DeviceReturn: Equatable {
    enum Decision: Equatable { case wait, restart, abandon }

    let inputUID: String?
    let outputUID: String
    let fallbackInputUID: String?
    let fallbackOutputUID: String?
    let wasMuted: Bool

    func decide(present: Set<String>, selectedInputUID: String?, selectedOutputUID: String?) -> Decision {
        guard selectedInputUID == fallbackInputUID, selectedOutputUID == fallbackOutputUID else { return .abandon }
        guard present.contains(outputUID) else { return .wait }
        if let inputUID, !present.contains(inputUID) { return .wait }
        return .restart
    }
}
