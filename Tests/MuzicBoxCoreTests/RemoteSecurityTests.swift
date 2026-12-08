import Darwin
import Foundation
import Testing
@testable import MuzicBoxCore

/// Real `HTTPServer`, `RemoteRouter` and `RemoteAuth`, with a stub backend behind the router.
@Suite(.serialized) struct RemoteSecurityTests {
    static let pin = "4821"

    final class StubBackend: RemoteBackend, @unchecked Sendable {
        func remoteStateJSON() async -> String { "{}" }
        func remoteApply(_ command: RemoteCommand) async throws -> String { "{}" }
        func remoteDebugReport() async -> String { "debug" }
    }

    final class Fixture: @unchecked Sendable {
        let server: HTTPServer
        let port: UInt16
        private let backend: StubBackend

        init(requestTimeout: TimeInterval = HTTPServer.defaultRequestTimeout) async throws {
            let backend = StubBackend()
            self.backend = backend
            let router = RemoteRouter(pin: RemoteSecurityTests.pin, page: "<html>page</html>", backend: backend)
            let s = HTTPServer(requestTimeout: requestTimeout) { req in await router.handle(req) }
            port = try await s.start(ports: [0])
            server = s
        }
    }

    struct Reply {
        var status: Int?
        var text: String
        var closedByServer: Bool
    }

    /// Socket I/O blocks, so it runs on GCD, never on the Swift concurrency pool: the server's
    /// handler runs in a `Task`, and a test holding a pool thread in `recv` while CPU-heavy suites
    /// hold the rest starves it (CI saw 5 s timeouts with no reply).
    private static let io = DispatchQueue(label: "RemoteSecurityTests.io", attributes: .concurrent)

    /// The read timeout only bounds a hung test; replies normally take milliseconds. It is long so a
    /// loaded runner that is slow to schedule the handler still gets a reply.
    static func raw(port: UInt16, _ bytes: Data, timeout: TimeInterval = 30) async -> Reply {
        await withCheckedContinuation { done in
            io.async { done.resume(returning: rawBlocking(port: port, bytes, timeout: timeout)) }
        }
    }

    private static func rawBlocking(port: UInt16, _ bytes: Data, timeout: TimeInterval) -> Reply {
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
                        body: Data = Data()) async -> Reply {
        var head = "\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        if !body.isEmpty { head += "Content-Length: \(body.count)\r\n" }
        head += "\r\n"
        return await raw(port: port, Data(head.utf8) + body)
    }

    @Test func missingAndWrongPINAreRejected() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        #expect(await Self.request(port: f.port, "GET", "/api/auth").status == 401, "no pin")
        #expect(await Self.request(port: f.port, "GET", "/api/auth?pin=").status == 401, "empty pin")
        #expect(await Self.request(port: f.port, "GET", "/api/auth?pin=0000").status == 401, "wrong pin")
        #expect(await Self.request(port: f.port, "POST", "/api/cmd", body: Data(#"{"action":"panic"}"#.utf8)).status == 401,
                "a command without X-PIN")
        #expect(await Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": "1"], body: Data(#"{"action":"panic"}"#.utf8)).status == 401,
                "a command with a wrong X-PIN")
        #expect(await Self.request(port: f.port, "GET", "/api/state").status == 401)
        #expect(await Self.request(port: f.port, "GET", "/api/debug").status == 401)
        #expect(await Self.request(port: f.port, "POST", "/api/cmd?pin=\(Self.pin)", body: Data(#"{"action":"panic"}"#.utf8)).status == 401)
        #expect(await Self.request(port: f.port, "GET", "/api/auth?pin=\(Self.pin)").status == 204, "the right PIN works")
    }

    @Test func repeatedWrongPINsLockTheClientOut() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        for _ in 0..<RemoteAuth.maxFailures {
            #expect(await Self.request(port: f.port, "GET", "/api/auth?pin=0000").status == 401)
        }
        #expect(await Self.request(port: f.port, "GET", "/api/auth?pin=0000").status == 429, "locked")
        #expect(await Self.request(port: f.port, "GET", "/api/auth?pin=\(Self.pin)").status == 429, "the right PIN waits out the lockout too")
    }

    @Test func bodyOverTheLimitIsRejected() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        let limit = HTTPServer.maxBodyBytes
        let head = "POST /api/cmd HTTP/1.1\r\nX-PIN: \(Self.pin)\r\nContent-Length: \(limit + 1)\r\n\r\n"
        #expect(await Self.raw(port: f.port, Data(head.utf8)).status == 413)
        let huge = "POST /api/cmd HTTP/1.1\r\nX-PIN: \(Self.pin)\r\nContent-Length: 99999999999\r\n\r\n"
        #expect(await Self.raw(port: f.port, Data(huge.utf8)).status == 413)
        let atLimit = await Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": Self.pin],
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
            let r = await Self.raw(port: f.port, bytes)
            #expect(r.status.map { (400...499).contains($0) } == true, "\(name): expected a 4xx, got \(r.status.map(String.init) ?? "none")")
        }
        let odd = await Self.raw(port: f.port, Data("GET / HTTP/1.1\r\nnot a header\r\nX-A: b\u{0}c\r\n\r\n".utf8))
        #expect(odd.status != nil)
        let bad = await Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": Self.pin], body: Data("{not json".utf8))
        #expect(bad.status == 400)
        #expect(await Self.request(port: f.port, "GET", "/").status == 200, "still serving afterwards")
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
            let r = await Self.request(port: f.port, "GET", t)
            #expect(r.status == 404 || r.status == 400, "\(t) → \(r.status.map(String.init) ?? "none")")
            #expect(!r.text.contains("root:") && !r.text.contains("swift-tools-version"), "\(t) leaked a file")
        }
    }

    @Test func unknownMethodsAreRejected() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        for m in ["PUT", "DELETE", "PATCH", "TRACE", "CONNECT", "BREW", "OPTIONS", "HEAD"] {
            for path in ["/", "/api/cmd", "/api/state"] {
                let r = await Self.request(port: f.port, m, path, headers: ["X-PIN": Self.pin])
                #expect(r.status == 405, "\(m) \(path) → \(r.status.map(String.init) ?? "none")")
            }
        }
        #expect(await Self.request(port: f.port, "GET", "/api/cmd", headers: ["X-PIN": Self.pin]).status == 405)
        #expect(await Self.request(port: f.port, "GET", "/nope").status == 404)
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
        let r = await Self.request(port: f.port, "GET", "/")
        #expect(r.status == 200, "a healthy client is still served")
        #expect(Date().timeIntervalSince(start) < 3)
        fds.forEach { close($0) }
        fds.removeAll()
        #expect(await Self.request(port: f.port, "GET", "/").status == 200)
    }

    @Test func authorizedRoutesReachTheBackend() async throws {
        let f = try await Fixture()
        defer { f.server.stop() }
        let page = await Self.request(port: f.port, "GET", "/")
        #expect(page.text.contains("<html>page</html>"))
        #expect(await Self.request(port: f.port, "GET", "/api/state", headers: ["X-PIN": Self.pin]).text.hasSuffix("{}"))
        #expect(await Self.request(port: f.port, "GET", "/api/debug?pin=\(Self.pin)").text.hasSuffix("debug"))
        let cmd = await Self.request(port: f.port, "POST", "/api/cmd", headers: ["X-PIN": Self.pin], body: Data(#"{"action":"panic"}"#.utf8))
        #expect(cmd.status == 200)
        #expect(await Self.request(port: f.port, "GET", "/api/events").status == 401, "the event stream needs the PIN too")
    }

    @Test func changingThePINInvalidatesTheOldOne() async {
        let backend = StubBackend()
        let router = RemoteRouter(pin: "1111", page: "", backend: backend)
        let req = HTTPRequest(method: "GET", path: "/api/auth", query: ["pin": "1111"], headers: [:], body: Data(), remote: "t")
        guard case .response(let before, _, _) = await router.handle(req) else { Issue.record("not a response"); return }
        #expect(before == 204)
        router.setPIN("2222")
        guard case .response(let after, _, _) = await router.handle(req) else { Issue.record("not a response"); return }
        #expect(after == 401)
        withExtendedLifetime(backend) {}
    }

    @Test func stalledPartialRequestIsClosedByTheServer() async throws {
        let f = try await Fixture(requestTimeout: 1)
        defer { f.server.stop() }
        let r = await Self.raw(port: f.port, Data("GET / HTT".utf8), timeout: 8)
        #expect(r.closedByServer, "the server must close a connection that stays silent mid-request")
    }
}
