import Foundation
import Network

/// One parsed HTTP/1.1 request.
public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// Lower-cased header names.
    public var headers: [String: String]
    public var body: Data
    /// Remote host (for per-client rate limiting).
    public var remote: String
}

public enum HTTPReply: Sendable {
    case response(status: Int, contentType: String, body: Data)
    /// Keeps the connection open as a Server-Sent Events stream; `initial` is sent right away.
    case eventStream(initial: String)

    public static func json(_ data: Data, status: Int = 200) -> HTTPReply {
        .response(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    public static func text(_ s: String, status: Int) -> HTTPReply {
        .response(status: status, contentType: "text/plain; charset=utf-8", body: Data(s.utf8))
    }
}

/// Minimal HTTP/1.1 server on Network.framework (no third-party code): one request per connection
/// (`Connection: close`), plus Server-Sent Events streams that stay open and receive `broadcast`s.
/// Everything except the handler runs on the server's private queue.
public final class HTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPReply

    private let queue = DispatchQueue(label: "muzicbox.http")
    private let handler: Handler
    private var listener: NWListener?
    /// Open event streams → sends not yet completed (slow clients get meter frames dropped).
    private var streams: [ObjectIdentifier: (connection: NWConnection, pending: Int)] = [:]
    private var clientCountObserver: (@Sendable (Int) -> Void)?

    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 256 * 1024
    static let maxPendingPerStream = 20

    public static let defaultRequestTimeout: TimeInterval = 10

    private let requestTimeout: TimeInterval
    private var awaitingRequest: Set<ObjectIdentifier> = []

    public init(requestTimeout: TimeInterval = HTTPServer.defaultRequestTimeout, handler: @escaping Handler) {
        self.requestTimeout = requestTimeout
        self.handler = handler
    }

    /// Called (on the server queue) whenever the number of open event streams changes.
    public func onClientCountChange(_ f: @escaping @Sendable (Int) -> Void) {
        queue.async { self.clientCountObserver = f }
    }

    /// Starts on the first port of `ports` that is free (0 = any). Returns the bound port.
    public func start(ports: [UInt16]) async throws -> UInt16 {
        var lastError: Error = NWError.posix(.EADDRINUSE)
        for p in ports {
            do { return try await start(port: p) } catch { lastError = error }
        }
        throw lastError
    }

    private func start(port: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            // All listener callbacks run on `queue` (serial), so this flag needs no lock.
            final class Once: @unchecked Sendable { var done = false }
            let once = Once()
            l.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    guard !once.done else { return }
                    once.done = true
                    self?.listener = l
                    cont.resume(returning: l.port?.rawValue ?? port)
                case .failed(let e):
                    l.cancel()
                    guard !once.done else { return }
                    once.done = true
                    cont.resume(throwing: e)
                default:
                    break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.start(queue: queue)
        }
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            for (_, s) in streams { s.connection.cancel() }
            streams.removeAll()
            clientCountObserver?(0)
        }
    }

    /// Sends one SSE event to every open stream. `droppable` events (meters) are skipped for clients
    /// that are falling behind instead of piling up.
    public func broadcast(event: String, data: String, droppable: Bool = false) {
        let payload = Data("event: \(event)\ndata: \(data)\n\n".utf8)
        queue.async {
            for (id, s) in self.streams {
                if droppable && s.pending > Self.maxPendingPerStream { continue }
                self.streams[id]?.pending += 1
                s.connection.send(content: payload, completion: .contentProcessed { error in
                    self.streams[id]?.pending -= 1
                    if error != nil { self.dropStream(id) }
                })
            }
        }
    }

    // MARK: - Connections (server queue)

    private func accept(_ c: NWConnection) {
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .failed, .cancelled:
                self.awaitingRequest.remove(ObjectIdentifier(c))
                self.dropStream(ObjectIdentifier(c))
            default: break
            }
        }
        c.start(queue: queue)
        let id = ObjectIdentifier(c)
        awaitingRequest.insert(id)
        queue.asyncAfter(deadline: .now() + requestTimeout) { [weak self, weak c] in
            guard let self, let c, self.awaitingRequest.remove(ObjectIdentifier(c)) != nil else { return }
            self.reply(.text("Request timeout", status: 408), on: c)
        }
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            switch Self.parse(buf, remote: Self.host(of: c)) {
            case .complete(let req):
                self.awaitingRequest.remove(ObjectIdentifier(c))
                self.dispatch(req, on: c)
            case .invalid(let status):
                self.awaitingRequest.remove(ObjectIdentifier(c))
                self.reply(.text("Bad request", status: status), on: c)
            case .needMore:
                if isComplete || error != nil { c.cancel() } else { self.receive(c, buffer: buf) }
            }
        }
    }

    private func dispatch(_ req: HTTPRequest, on c: NWConnection) {
        let handler = self.handler
        Task {
            let r = await handler(req)
            self.queue.async { self.reply(r, on: c) }
        }
    }

    private func reply(_ r: HTTPReply, on c: NWConnection) {
        switch r {
        case .response(let status, let type, let body):
            var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
            head += "Content-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
            head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
            var out = Data(head.utf8)
            out.append(body)
            c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
        case .eventStream(let initial):
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\n"
                + "Cache-Control: no-store\r\nConnection: keep-alive\r\nX-Accel-Buffering: no\r\n\r\n"
                + "retry: 1000\n\n" + initial
            let id = ObjectIdentifier(c)
            streams[id] = (c, 0)
            clientCountObserver?(streams.count)
            c.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
                if error != nil { self?.dropStream(id) }
            })
            watchClose(c)
        }
    }

    /// An event stream never sends us anything; a completed receive means the client went away.
    private func watchClose(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil { self?.dropStream(ObjectIdentifier(c)) } else { self?.watchClose(c) }
        }
    }

    private func dropStream(_ id: ObjectIdentifier) {
        guard let s = streams.removeValue(forKey: id) else { return }
        s.connection.cancel()
        clientCountObserver?(streams.count)
    }

    // MARK: - Parsing

    enum ParseResult {
        case complete(HTTPRequest)
        case needMore
        case invalid(Int)
    }

    static func parse(_ buf: Data, remote: String) -> ParseResult {
        let sep = Data("\r\n\r\n".utf8)
        guard let end = buf.range(of: sep) else {
            return buf.count > maxHeaderBytes ? .invalid(431) : .needMore
        }
        guard let head = String(data: buf[buf.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid(400) }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .invalid(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBodyBytes else { return .invalid(413) }
        let bodyStart = end.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= length else { return .needMore }
        let body = buf[bodyStart..<(bodyStart + length)]
        let target = String(requestLine[1])
        let comps = URLComponents(string: "http://h" + target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return .complete(HTTPRequest(method: String(requestLine[0]).uppercased(), path: comps?.path ?? target,
                                     query: query, headers: headers, body: Data(body), remote: remote))
    }

    static func host(of c: NWConnection) -> String {
        if case .hostPort(let host, _) = c.endpoint { return "\(host)" }
        return "?"
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        default: return "Error"
        }
    }
}
