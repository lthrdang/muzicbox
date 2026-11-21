import Foundation

/// What the router needs from the app: live state, applying a command, and the debug report.
public protocol RemoteBackend: AnyObject, Sendable {
    /// The current state as JSON, after refreshing it.
    func remoteStateJSON() async -> String
    /// Applies a decoded command and returns the resulting state as JSON.
    func remoteApply(_ command: RemoteCommand) async throws -> String
    func remoteDebugReport() async -> String
}

/// Request → response routing for the web remote, including PIN checks.
public final class RemoteRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var auth: RemoteAuth
    private let page: Data
    private weak var backend: RemoteBackend?

    public init(pin: String, page: String, backend: RemoteBackend) {
        auth = RemoteAuth(pin: pin)
        self.page = Data(page.utf8)
        self.backend = backend
    }

    /// Replaces the PIN and clears the failure history.
    public func setPIN(_ pin: String) {
        lock.lock(); defer { lock.unlock() }
        auth = RemoteAuth(pin: pin)
    }

    public func handle(_ req: HTTPRequest) async -> HTTPReply {
        guard let backend else { return .text("Gone", status: 404) }
        switch (req.method, req.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            return .response(status: 200, contentType: "text/html; charset=utf-8", body: page)
        case ("GET", "/api/auth"):
            if let deny = checkPIN(req.query["pin"], req) { return deny }
            return .response(status: 204, contentType: "text/plain", body: Data())
        case ("GET", "/api/events"):
            if let deny = checkPIN(req.query["pin"], req) { return deny }
            return .eventStream(initial: "event: s\ndata: \(await backend.remoteStateJSON())\n\n")
        case ("GET", "/api/state"):
            if let deny = checkPIN(req.headers["x-pin"] ?? req.query["pin"], req) { return deny }
            return .json(Data(await backend.remoteStateJSON().utf8))
        case ("GET", "/api/debug"):
            if let deny = checkPIN(req.headers["x-pin"] ?? req.query["pin"], req) { return deny }
            return .text(await backend.remoteDebugReport(), status: 200)
        case ("POST", "/api/cmd"):
            if let deny = checkPIN(req.headers["x-pin"], req) { return deny }
            do {
                let command = try RemoteCommand.decode(req.body)
                return .json(Data(try await backend.remoteApply(command).utf8))
            } catch {
                return .text("\(error)", status: 400)
            }
        case (_, "/"), (_, "/api/cmd"), (_, "/api/debug"), (_, "/api/events"), (_, "/api/auth"), (_, "/api/state"):
            return .text("Method not allowed", status: 405)
        default:
            return .text("Not found", status: 404)
        }
    }

    private func checkPIN(_ candidate: String?, _ req: HTTPRequest) -> HTTPReply? {
        lock.lock()
        let verdict = auth.check(candidate, from: req.remote)
        lock.unlock()
        switch verdict {
        case .ok: return nil
        case .wrong: return .text("Sai PIN", status: 401)
        case .locked: return .text("Nhập sai quá nhiều lần, thử lại sau 1 phút", status: 429)
        }
    }
}
