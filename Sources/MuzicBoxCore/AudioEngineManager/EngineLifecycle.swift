/// Sleep/wake bookkeeping: whether a wake owes the engine a start, and whether a later sleep
/// superseded the wake that is still waiting.
struct SleepWatch: Equatable {
    private(set) var resumeOwed = false
    private(set) var sleeps = 0

    mutating func willSleep(engineActive: Bool) {
        sleeps += 1
        if engineActive { resumeOwed = true }
    }

    mutating func takeResume(wakeOf sleep: Int) -> Bool {
        guard sleep == sleeps, resumeOwed else { return false }
        resumeOwed = false
        return true
    }

    mutating func cancel() { resumeOwed = false }
}

enum EngineLifecycle {
    enum WakeAction: Equatable { case none, start, waitForOutput }

    static func wakeAction(engineStopped: Bool, outputMissing: Bool) -> WakeAction {
        guard engineStopped else { return .none }
        return outputMissing ? .waitForOutput : .start
    }

    static func keepTapsOnFailure(userStart: Bool, superseded: Bool) -> Bool { superseded || !userStart }

    static func micShouldRejoin(running: Bool, micMissing: Bool, inputPresent: Bool) -> Bool {
        running && micMissing && inputPresent
    }
}
