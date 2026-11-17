import Foundation
import Testing
@testable import MuzicBoxCore

@Suite struct RemoteTests {
    @Test func patchChangesOnlyGivenKeysAndClamps() throws {
        var base = ChainSettings()
        base.eq.low.gainDb = -2
        let s = try base.applying(patch: ["eq": ["lowMid": ["gainDb": 4]], "inputGainDb": 99, "bogus": 1,
                                          "preampComp": ["enabled": true, "amountPercent": 150]])
        #expect(s.eq.lowMid.gainDb == 4)
        #expect(s.eq.low.gainDb == -2, "untouched key kept")
        #expect(s.inputGainDb == 24, "clamped to the UI range")
        #expect(s.preampComp.enabled && s.preampComp.amountPercent == 100)
    }

    @Test func patchWithWrongTypeIsIgnoredOrRejected() throws {
        // A string where a number belongs keeps the old value (lenient merge).
        let s = try ChainSettings().applying(patch: ["eq": ["lowMid": ["gainDb": "loud"]]])
        #expect(s.eq.lowMid.gainDb == ChainSettings().eq.lowMid.gainDb)
        // An unknown enum value cannot be decoded.
        #expect(throws: (any Error).self) { try ChainSettings().applying(patch: ["reverb": ["preset": "stadium"]]) }
    }

    @Test func commandDecoding() throws {
        let c = try RemoteCommand.decode(Data(#"{"masterDb": 12, "muted": false, "channelDb": -200, "action": "panic"}"#.utf8))
        #expect(c.masterDb == 0, "master never above 0 dB")
        #expect(c.channelDb == -90)
        #expect(c.muted == false && c.action == "panic")
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"action": "format"}"#.utf8)) }
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data(#"{"muted": 1}"#.utf8)) }
        #expect(throws: RemoteCommand.Invalid.self) { try RemoteCommand.decode(Data("[]".utf8)) }
    }

    @Test func recordingActionsDecode() throws {
        #expect(try RemoteCommand.decode(Data(#"{"action": "recStart"}"#.utf8)).action == "recStart")
        #expect(try RemoteCommand.decode(Data(#"{"action": "recStop"}"#.utf8)).action == "recStop")
    }

    @Test func recBlockEncodesAndOldStateStillDecodes() throws {
        var state = RemoteState(run: "running", runError: nil, muted: false, masterDb: -20, channelDb: 0, channelMuted: false,
                                learning: false, latencyMs: nil, input: "", output: "", preset: "", presets: [],
                                modified: false, settings: ChainSettings())
        var rec = RemoteState.Rec()
        rec.recording = true
        rec.elapsed = 75
        rec.sources = ["MIX"]
        rec.format = "WAV 24-bit"
        rec.error = "Đĩa đầy"
        state.rec = rec

        let data = try JSONEncoder().encode(state)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let block = try #require(json["rec"] as? [String: Any])
        #expect(block["recording"] as? Bool == true)
        #expect(block["elapsed"] as? Int == 75)
        #expect(block["sources"] as? [String] == ["MIX"])
        #expect(block["error"] as? String == "Đĩa đầy")
        #expect(try JSONDecoder().decode(RemoteState.self, from: data) == state)

        var old = json
        old["rec"] = nil
        let decoded = try JSONDecoder().decode(RemoteState.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded.rec == nil)
    }

    @Test func pinLockout() {
        var a = RemoteAuth(pin: "1234")
        let t0 = Date()
        #expect(a.check("1234", from: "A", now: t0) == .ok)
        for _ in 0..<RemoteAuth.maxFailures { #expect(a.check("0000", from: "A", now: t0) == .wrong) }
        #expect(a.check("1234", from: "A", now: t0) == .locked, "even the right PIN waits out the lockout")
        #expect(a.check("1234", from: "B", now: t0) == .ok, "other clients unaffected")
        #expect(a.check("1234", from: "A", now: t0.addingTimeInterval(61)) == .ok)
    }

    @Test func httpParsing() {
        let raw = "POST /api/cmd?x=1 HTTP/1.1\r\nHost: a\r\nX-PIN: 0042\r\nContent-Length: 4\r\n\r\nab"
        guard case .needMore = HTTPServer.parse(Data(raw.utf8), remote: "r") else { Issue.record("partial body"); return }
        guard case .complete(let req) = HTTPServer.parse(Data((raw + "cd").utf8), remote: "r") else { Issue.record("complete"); return }
        #expect(req.method == "POST" && req.path == "/api/cmd" && req.query["x"] == "1")
        #expect(req.headers["x-pin"] == "0042" && String(data: req.body, encoding: .utf8) == "abcd")
        guard case .invalid(413) = HTTPServer.parse(Data("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8), remote: "r") else {
            Issue.record("oversized body"); return
        }
    }

    @Test func serverRoundTripAndEventStream() async throws {
        let server = HTTPServer { req in
            switch req.path {
            case "/hello": return .text("hi " + (req.query["n"] ?? ""), status: 200)
            case "/echo": return .json(req.body)
            case "/events": return .eventStream(initial: "event: s\ndata: {\"a\":1}\n\n")
            default: return .text("nope", status: 404)
            }
        }
        let port = try await server.start(ports: [0])
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"

        let (d1, r1) = try await URLSession.shared.data(from: URL(string: base + "/hello?n=x")!)
        #expect((r1 as? HTTPURLResponse)?.statusCode == 200 && String(data: d1, encoding: .utf8) == "hi x")

        var post = URLRequest(url: URL(string: base + "/echo")!)
        post.httpMethod = "POST"
        post.httpBody = Data(#"{"k":2}"#.utf8)
        let (d2, _) = try await URLSession.shared.data(for: post)
        #expect(String(data: d2, encoding: .utf8) == #"{"k":2}"#)

        let (_, r3) = try await URLSession.shared.data(from: URL(string: base + "/missing")!)
        #expect((r3 as? HTTPURLResponse)?.statusCode == 404)

        // Event stream: initial event, then a broadcast.
        let (bytes, r4) = try await URLSession.shared.bytes(from: URL(string: base + "/events")!)
        #expect((r4 as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("text/event-stream") == true)
        var lines: [String] = []
        var sent = false
        for try await line in bytes.lines {
            lines.append(line)
            if line == "data: {\"a\":1}" && !sent {
                sent = true
                server.broadcast(event: "m", data: "[1,2]")
            }
            if line == "data: [1,2]" { break }
        }
        #expect(lines.contains("event: m"))
    }
}
