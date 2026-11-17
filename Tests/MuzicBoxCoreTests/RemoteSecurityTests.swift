import Darwin
import Foundation
import Testing
@testable import MuzicBoxCore

/// Real `HTTPServer` and `RemoteAuth`; the routes mirror the app-private `RemoteControl.handle`.
@Suite(.serialized) struct RemoteSecurityTests {
    static let pin = "4821"

    final class Fixture: @unchecked Sendable {
        private let lock = NSLock()
        private var auth = RemoteAuth(pin: RemoteSecurityTests.pin)
        let server: HTTPServer
        let port: UInt16

        init() async throws {
            let box = Box()
            let s = HTTPServer { req in await box.handle(req) }
            let p = try await s.start(ports: [0])
            server = s
            port = p
            box.fixture = self
        }

        func check(_ candidate: String?, remote: String) -> HTTPReply? {
            lock.lock(); defer { lock.unlock() }
            switch auth.check(candidate, from: remote) {
            case .ok: return nil
            case .wrong: return .text("Sai PIN", status: 401)
            case .locked: return .text("Locked", status: 429)
            }
        }

        final class Box: @unchecked Sendable {
            weak var fixture: Fixture?
            func handle(_ req: HTTPRequest) async -> HTTPReply {
                guard let f = fixture else { return .text("Gone", status: 404) }
                switch (req.method, req.path) {
                case ("GET", "/"), ("GET", "/index.html"):
                    return .response(status: 200, contentType: "text/html; charset=utf-8", body: Data("<html>page</html>".utf8))
                case ("GET", "/api/auth"):
                    if let deny = f.check(req.query["pin"], remote: req.remote) { return deny }
                    return .response(status: 204, contentType: "text/plain", body: Data())
                case ("GET", "/api/state"), ("GET", "/api/debug"):
                    if let deny = f.check(req.headers["x-pin"] ?? req.query["pin"], remote: req.remote) { return deny }
                    return .json(Data("{}".utf8))
                case ("POST", "/api/cmd"):
                    if let deny = f.check(req.headers["x-pin"], remote: req.remote) { return deny }
                    do { _ = try RemoteCommand.decode(req.body); return .json(Data("{}".utf8)) }
                    catch { return .text("\(error)", status: 400) }
                case (_, "/"), (_, "/api/cmd"), (_, "/api/debug"), (_, "/api/events"), (_, "/api/auth"), (_, "/api/state"):
                    return .text("Method not allowed", status: 405)
                default:
                    return .text("Not found", status: 404)
                }
            }
        }
    }

    struct Reply {
        var status: Int?
        var text: String
        var closedByServer: Bool
    }

    static func raw(port: UInt16, _ bytes: Data, timeout: TimeInterval = 5) -> Reply {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return Reply(status: nil, text: "socket failed", closedByServer: false) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard rc == 0 else { return Reply(status: nil, text: "connect failed", closedByServer: false) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        bytes.withUnsafeBytes { p in
            var sent = 0
            while sent < bytes.count {
                let n = send(fd, p.baseAddress! + sent, bytes.count - sent, 0)
                if n <= 0 { break }  // the server may answer and close before reading everything
                sent += n
            }
        }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        var closed = false
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 { out.append(buf, count: n) } else { closed = (n == 0) || errno == ECONNRESET; break }
        }
        let text = String(decoding: out, as: UTF8.self)
        let status = text.hasPrefix("HTTP/1.1 ") ? Int(text.dropFirst(9).prefix(3)) : nil
        return Reply(status: status, text: text, closedByServer: closed)
    }

    static func request(port: UInt16, _ method: String, _ target: String, headers: [String: String] = [:],
                        body: Data = Data()) -> Reply {
        var head = "\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        if !body.isEmpty { head += "Content-Length: \(body.count)\r\n" }
        head += "\r\n"
        return raw(port: port, Data(head.utf8) + body)
    }

    @Test func missingAndWrongPINAreRejected() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        #expect(Self.request(port: f.port, "GET", "/api/auth").status == 401, "no pin")
        #expect(Self.request(port: f.port, "GET", "/api/auth?pin=").status == 401, "empty pin")
        #expect(Self.request(port: f.port, "GET", "/api/auth?pin=0000").status == 401, "wrong pin")
        #expect(Self.request(port: f.port, "POST", "/api/cmd", body: Data(#"{"action":"panic"}"#.utf8)).status == 401,
                "a command without X-PIN")
        #expect(Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": "1"], body: Data(#"{"action":"panic"}"#.utf8)).status == 401,
                "a command with a wrong X-PIN")
        #expect(Self.request(port: f.port, "GET", "/api/state").status == 401)
        #expect(Self.request(port: f.port, "GET", "/api/debug").status == 401)
        #expect(Self.request(port: f.port, "POST", "/api/cmd?pin=\(Self.pin)", body: Data(#"{"action":"panic"}"#.utf8)).status == 401)
        #expect(Self.request(port: f.port, "GET", "/api/auth?pin=\(Self.pin)").status == 204, "the right PIN works")
    }

    @Test func repeatedWrongPINsLockTheClientOut() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        for _ in 0..<RemoteAuth.maxFailures {
            #expect(Self.request(port: f.port, "GET", "/api/auth?pin=0000").status == 401)
        }
        #expect(Self.request(port: f.port, "GET", "/api/auth?pin=0000").status == 429, "locked")
        #expect(Self.request(port: f.port, "GET", "/api/auth?pin=\(Self.pin)").status == 429, "the right PIN waits out the lockout too")
    }

    @Test func bodyOverTheLimitIsRejected() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        let limit = HTTPServer.maxBodyBytes
        let head = "POST /api/cmd HTTP/1.1\r\nX-PIN: \(Self.pin)\r\nContent-Length: \(limit + 1)\r\n\r\n"
        #expect(Self.raw(port: f.port, Data(head.utf8)).status == 413)
        let huge = "POST /api/cmd HTTP/1.1\r\nX-PIN: \(Self.pin)\r\nContent-Length: 99999999999\r\n\r\n"
        #expect(Self.raw(port: f.port, Data(huge.utf8)).status == 413)
        let atLimit = Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": Self.pin],
                                   body: Data(repeating: UInt8(ascii: " "), count: limit))
        #expect(atLimit.status == 400, "a body of exactly the limit reaches the handler")
    }

    @Test func malformedRequestsAreRejectedWithoutCrashing() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        let cases: [(String, Data)] = [
            ("request line without a target", Data("GARBAGE\r\n\r\n".utf8)),
            ("empty request line", Data("\r\n\r\n\r\n".utf8)),
            ("binary garbage", Data([0xFF, 0xFE, 0x00, 0x80, 0xC0, 0xAF, 0x0D, 0x0A, 0x0D, 0x0A])),
            ("negative content-length", Data("POST /api/cmd HTTP/1.1\r\nContent-Length: -5\r\n\r\n".utf8)),
            ("non-numeric content-length", Data("POST /api/cmd HTTP/1.1\r\nContent-Length: abc\r\n\r\n".utf8)),
            ("headers over 16 kB", Data(("GET / HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: 20_000)).utf8)),
        ]
        for (name, bytes) in cases {
            let r = Self.raw(port: f.port, bytes)
            #expect(r.status.map { (400...499).contains($0) } == true, "\(name): expected a 4xx, got \(r.status.map(String.init) ?? "none")")
        }
        let odd = Self.raw(port: f.port, Data("GET / HTTP/1.1\r\nnot a header\r\nX-A: b\u{0}c\r\n\r\n".utf8))
        #expect(odd.status != nil)
        let bad = Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": Self.pin], body: Data("{not json".utf8))
        #expect(bad.status == 400)
        #expect(Self.request(port: f.port, "GET", "/").status == 200, "still serving afterwards")
    }

    @Test func pathTraversalDoesNotServeFiles() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        let targets = [
            "/../etc/passwd", "/..%2f..%2fetc/passwd", "/%2e%2e/%2e%2e/etc/passwd", "/%2E%2E/etc/passwd",
            "/api/../../etc/passwd", "/./../etc/hosts", "//etc/passwd", "/..\\..\\etc\\passwd", "/%00/etc/passwd",
            "/Package.swift", "/../Package.swift",
        ]
        for t in targets {
            let r = Self.request(port: f.port, "GET", t)
            #expect(r.status == 404 || r.status == 400, "\(t) → \(r.status.map(String.init) ?? "none")")
            #expect(!r.text.contains("root:") && !r.text.contains("swift-tools-version"), "\(t) leaked a file")
        }
    }

    @Test func unknownMethodsAreRejected() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        for m in ["PUT", "DELETE", "PATCH", "TRACE", "CONNECT", "BREW", "OPTIONS", "HEAD"] {
            for path in ["/", "/api/cmd", "/api/state"] {
                let r = Self.request(port: f.port, m, path, headers: ["X-PIN": Self.pin])
                #expect(r.status == 405, "\(m) \(path) → \(r.status.map(String.init) ?? "none")")
            }
        }
        #expect(Self.request(port: f.port, "GET", "/api/cmd", headers: ["X-PIN": Self.pin]).status == 405)
        #expect(Self.request(port: f.port, "GET", "/nope").status == 404)
    }

    @Test func stalledPartialRequestDoesNotBlockOtherClients() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        var fds: [Int32] = []
        for partial in ["GET / HTT", "POST /api/cmd HTTP/1.1\r\nContent-Length: 100\r\n\r\n{", "GET /api/auth?pi"] {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = f.port.bigEndian
            a.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            _ = Array(partial.utf8).withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
            fds.append(fd)
        }
        defer { fds.forEach { close($0) } }
        let start = Date()
        let r = Self.request(port: f.port, "GET", "/")
        #expect(r.status == 200, "a healthy client is still served")
        #expect(Date().timeIntervalSince(start) < 3)
        fds.forEach { close($0) }
        fds.removeAll()
        #expect(Self.request(port: f.port, "GET", "/").status == 200)
    }

    @Test(.disabled("follow-up: HTTPServer has no idle/read timeout; a half-sent request is held open indefinitely (slowloris). Add a per-connection deadline, then enable this test."))
    func stalledPartialRequestIsClosedByTheServer() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        let r = Self.raw(port: f.port, Data("GET / HTT".utf8), timeout: 20)
        #expect(r.closedByServer, "the server must close a connection that stays silent mid-request")
    }
}
