import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import MuzicBoxCore
import Observation

/// Browser remote control over the local network: serves the web page, checks the PIN, applies
/// commands to the engine and pushes state + meters to every open page.
/// If the network drops, only control is lost — the audio keeps running exactly as it was.
@MainActor
@Observable
final class RemoteControl {
    private(set) var isEnabled = false
    private(set) var port: UInt16?
    private(set) var urls: [String] = []
    private(set) var clients = 0 {
        didSet { if clients != oldValue { onClientsChange?() } }
    }
    @ObservationIgnored var onClientsChange: (() -> Void)?
    private(set) var lastError: String?
    private(set) var pin: String
    private(set) var qrImage: NSImage?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var server: HTTPServer?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var auth: RemoteAuth
    @ObservationIgnored private var lastState: RemoteState?
    @ObservationIgnored private var lastStateJSON = "{}"
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var rev = 0
    @ObservationIgnored private let boot = String(UInt32.random(in: 0...UInt32.max), radix: 36)

    static let ports: [UInt16] = [8080, 8088, 8090, 8181, 0]
    private static let enabledKey = "remote.enabled"
    private static let pinKey = "remote.pin"

    init() {
        let stored = UserDefaults.standard.string(forKey: Self.pinKey)
        let p = stored.flatMap { $0.count == 4 && Int($0) != nil ? $0 : nil } ?? RemoteAuth.randomPIN()
        pin = p
        auth = RemoteAuth(pin: p)
        UserDefaults.standard.set(p, forKey: Self.pinKey)
    }

    func attach(_ model: AppModel) { self.model = model }

    /// Restores the switch from the last session.
    func startIfEnabled() {
        if UserDefaults.standard.bool(forKey: Self.enabledKey) { Task { await setEnabled(true) } }
    }

    func setEnabled(_ on: Bool) async {
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { await start() } else { stop() }
    }

    func newPIN() {
        pin = RemoteAuth.randomPIN()
        auth = RemoteAuth(pin: pin)
        UserDefaults.standard.set(pin, forKey: Self.pinKey)
        // Open pages must log in again.
        server?.broadcast(event: "auth", data: "\"pin\"")
        model?.engine.record("Remote: PIN changed")
    }

    private func start() async {
        guard server == nil else { return }
        let s = HTTPServer { [weak self] req in
            await MainActor.run { self?.handle(req) ?? .text("Gone", status: 404) }
        }
        s.onClientCountChange { [weak self] n in
            Task { @MainActor in self?.clients = n }
        }
        do {
            let p = try await s.start(ports: Self.ports)
            server = s
            port = p
            isEnabled = true
            lastError = nil
            lastState = nil
            refreshAddresses()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.push() }
            }
            model?.engine.record("Remote: on, \(urls.first ?? "port \(p)")")
        } catch {
            isEnabled = false
            lastError = "Không mở được cổng mạng: \(error.localizedDescription)"
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        server?.stop()
        server = nil
        port = nil
        isEnabled = false
        clients = 0
        urls = []
        qrImage = nil
        model?.engine.record("Remote: off")
    }

    /// LAN addresses can change (Wi-Fi joins later); the Setup page calls this when shown.
    func refreshAddresses() {
        guard let port else { return }
        let suffix = port == 80 ? "" : ":\(port)"
        urls = Self.lanAddresses().map { "http://\($0)\(suffix)" }
        qrImage = urls.first.flatMap(Self.qr)
    }

    // MARK: - Push

    private func push() {
        guard let server, clients > 0, let model else { return }
        let e = model.engine
        let d = e.stripDynamics[0]
        let fb = e.channelFeedback[0]
        let fixed = fb.notches.filter(\.isFixed).count
        // The single-channel frame (CH 1 = mic, CH 2 = app), then the mixer (`RemoteMeters`).
        let legacy: [Float] = [
            e.live.channels[0].input.peakDb, e.live.channels[0].input.rmsDb, e.live.output.peakDb, e.live.output.rmsDb,
            d.preampReductionDb, d.compressorReductionDb, d.gateOpen ? 1 : 0,
            d.tuneHz, d.tuneTargetMidi, d.tuneCents, e.stats.cpuLoad * 100,
            e.live.channels[0].input.clipped ? 1 : 0, e.live.output.clipped ? 1 : 0,
            Float(fixed), Float(fb.notches.count - fixed),
            e.live.channels[1].input.peakDb, e.live.channels[1].input.rmsDb, e.live.channels[1].input.clipped ? 1 : 0,
            e.live.sub.peakDb, e.live.sub.rmsDb, e.live.sub.clipped ? 1 : 0,
            e.stats.cpuPeak * 100,
        ]
        server.broadcast(event: "m", data: RemoteMeters.encode(legacy + RemoteMeters.mixerValues(e.live)), droppable: true)
        tick += 1
        // Full state on change (sent by `current()`), and every ~2 s anyway as a keep-alive.
        let before = rev
        _ = current()
        if rev == before && tick % 30 == 0 { server.broadcast(event: "s", data: lastStateJSON) }
    }

    /// The live state, stamped with a revision that increases whenever it changes. A change is
    /// pushed to every page right away, so all pages and command replies agree on the order.
    private func current() -> RemoteState {
        var st = state()
        st.boot = boot
        st.rev = lastState?.rev ?? 0
        if let last = lastState, st == last { return last }
        rev += 1
        st.rev = rev
        lastState = st
        lastStateJSON = Self.json(st)
        server?.broadcast(event: "s", data: lastStateJSON)
        return st
    }

    private func state() -> RemoteState {
        let m = model!
        let e = m.engine
        let run: String
        var err: String?
        switch e.runState {
        case .stopped: run = "stopped"
        case .starting: run = "starting"
        case .running: run = "running"
        case .failed(let msg): run = "failed"; err = msg
        }
        let routing = ChannelRouting.normalized(e.channelRouting)
        var st = RemoteState(run: run, runError: err, muted: e.isMuted, masterDb: e.masterVolumeDb,
                           channelDb: routing[0].faderDb, channelMuted: routing[0].muted, learning: e.learning.first ?? false,
                           latencyMs: e.session?.estimatedLatencyMs,
                           input: e.micEnabled ? m.devices.selectedInput?.name ?? "—" : "MIC OFF", output: m.devices.selectedOutput?.name ?? "—",
                           preset: m.currentPresetName, presets: m.presets.all.map(\.name), modified: m.presetModified,
                           settings: RemoteLegacy.chain(from: e.mixer))
        // CH 2 in the single-channel shape (old pages).
        let app = routing[1].source.appSource ?? .off
        st.app.source = app.key
        st.app.label = app.label
        st.app.faderDb = routing[1].faderDb
        st.app.muted = routing[1].muted
        st.app.active = e.channelActive.count > 1 && e.channelActive[1]
        st.app.status = e.channelStatus.count > 1 ? e.channelStatus[1] : nil
        st.app.choices = [["off", "Tắt", ""], ["all", "Tất cả app", ""]]
            + m.audioApps.map { ["bundle:" + $0.bundleID, $0.name, $0.isPlaying ? "1" : ""] }
        if case .app(let id, let name) = app, !m.audioApps.contains(where: { $0.bundleID == id }) {
            st.app.choices.append(["bundle:" + id, name, ""])
        }
        // The mixer.
        st.channels = RemoteState.channels(mixer: e.mixer, routing: routing, active: e.channelActive,
                                           status: e.channelStatus, learning: e.learning)
        st.fx = e.mixer.fx
        st.key = RemoteState.Key(e.keySnapshot)
        st.sources = RemoteState.sourceChoices(inputChannels: m.devices.selectedInput?.inputChannels ?? 0,
                                               apps: m.audioApps, assigned: routing.map(\.source))
        st.monitor.levelDb = e.monitorLevelDb
        st.monitor.muted = e.monitorMuted
        st.monitor.active = e.monitorActive
        st.monitor.status = e.monitorStatus
        st.monitor.device = m.devices.selectedMonitorOutputUID ?? ""
        st.monitor.deviceName = m.devices.selectedMonitorOutput?.name ?? ""
        st.monitor.choices = [["", "Không dùng"]] + outputChoices(m)
        st.mainEQ = e.mainEQ
        st.mainOutMuted = e.mainOutMuted
        st.micEnabled = e.micEnabled
        st.micStatus = e.micStatus
        st.sub.settings = e.sub
        st.sub.device = m.devices.selectedSubOutputUID ?? ""
        st.sub.deviceName = m.devices.selectedSubOutput?.name ?? ""
        st.sub.choices = [["", "Không dùng"]] + outputChoices(m)
        st.sub.active = e.subActive
        st.sub.status = e.subStatus
        st.rec = recState(m)
        return st
    }

    private func recState(_ m: AppModel) -> RemoteState.Rec {
        var r = RemoteState.Rec()
        r.recording = m.isRecording
        r.busy = m.recordingBusy
        r.canStart = m.canStartRecording
        r.elapsed = m.isRecording ? Int(m.recordingElapsed) : 0
        r.sources = m.recordableSources.filter { m.recordingSettings.contains($0.source) }.map(\.label)
        r.format = m.recordingSettings.format.label
        r.error = m.recordingErrorMessage
        return r
    }

    /// Output devices other than the main output (for the sub and monitor pickers).
    private func outputChoices(_ m: AppModel) -> [[String]] {
        m.devices.outputDevices
            .filter { $0.uid != m.devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }
            .map { [$0.uid, $0.name] }
    }

    // MARK: - Requests

    private func handle(_ req: HTTPRequest) -> HTTPReply {
        switch (req.method, req.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            return .response(status: 200, contentType: "text/html; charset=utf-8", body: Data(RemotePage.html.utf8))
        case ("GET", "/api/auth"):
            if let deny = checkPIN(req.query["pin"], req) { return deny }
            return .response(status: 204, contentType: "text/plain", body: Data())
        case ("GET", "/api/events"):
            if let deny = checkPIN(req.query["pin"], req) { return deny }
            _ = current()
            return .eventStream(initial: "event: s\ndata: \(lastStateJSON)\n\n")
        case ("GET", "/api/state"):
            if let deny = checkPIN(req.headers["x-pin"] ?? req.query["pin"], req) { return deny }
            _ = current()
            return .json(Data(lastStateJSON.utf8))
        case ("GET", "/api/debug"):
            if let deny = checkPIN(req.headers["x-pin"] ?? req.query["pin"], req) { return deny }
            return .text(model?.engine.debugReport() ?? "", status: 200)
        case ("POST", "/api/cmd"):
            if let deny = checkPIN(req.headers["x-pin"], req) { return deny }
            do {
                try apply(RemoteCommand.decode(req.body))
                _ = current()
                return .json(Data(lastStateJSON.utf8))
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
        switch auth.check(candidate, from: req.remote) {
        case .ok: return nil
        case .wrong: return .text("Sai PIN", status: 401)
        case .locked: return .text("Nhập sai quá nhiều lần, thử lại sau 1 phút", status: 429)
        }
    }

    /// Applies a command through the engine's mixer API. Values are validated at decode time; the
    /// scene/routing changes are computed on copies and written once. A feedback/autotune switch refused
    /// by the 2-channel limit is skipped (everything else is applied) and reported as the error.
    private func apply(_ c: RemoteCommand) throws {
        guard let model else { return }
        let e = model.engine
        if let name = c.preset {
            guard model.presets.preset(named: name) != nil else { throw RemoteCommand.Invalid(description: "no such preset") }
            model.loadPreset(name)
        }
        // Validate everything that can fail before changing anything.
        let patches = c.allChannelPatches.sorted { $0.key < $1.key }
        var sources: [(Int, ChannelSource)] = []
        let inputChannels = model.devices.selectedInput?.inputChannels ?? 0
        for (i, p) in patches {
            guard let key = p.source else { continue }
            sources.append((i, try ChannelSource.fromRemote(key: key, apps: model.audioApps, inputChannels: inputChannels)))
        }
        for uid in [c.subDevice, c.monitorDevice].compactMap({ $0 }) where !uid.isEmpty {
            guard let d = model.devices.device(uid: uid), d.hasOutput, uid != model.devices.selectedOutputUID else {
                throw RemoteCommand.Invalid(description: "bad output device")
            }
        }
        var mixer = e.mixer
        var routing = ChannelRouting.normalized(e.channelRouting)
        var refused: [String] = []
        if let patch = c.settingsPatch { refused += try RemoteLegacy.apply(patch: patch, to: &mixer) }
        for (i, p) in patches { refused += try p.apply(channel: i, mixer: &mixer, routing: &routing) }
        if let patch = c.fxPatch { mixer.fx = try mixer.fx.applying(patch: patch) }
        let mainEQ = try c.mainEQPatch.map { try e.mainEQ.applying(patch: $0) }
        let sub = try c.subPatch.map { try e.sub.applying(patch: $0) }

        if mixer != e.mixer { e.mixer = mixer }
        // Sources are changed only through `setSource` (it restarts the engine); keep the live ones here.
        for i in routing.indices where i < e.channelRouting.count { routing[i].source = e.channelRouting[i].source }
        if routing != e.channelRouting { e.channelRouting = routing }
        if let v = c.masterDb { e.masterVolumeDb = v }
        if let v = c.muted { e.isMuted = v }
        if let q = mainEQ, q != e.mainEQ { e.mainEQ = q }
        if let v = c.mainOutMuted { e.mainOutMuted = v }
        if let s = sub, s != e.sub { e.sub = s }
        if let v = c.monitorDb { e.monitorLevelDb = v }
        if let v = c.monitorMuted { e.monitorMuted = v }
        if let v = c.micEnabled, v != e.micEnabled { model.setMicEnabled(v) }
        if let uid = c.subDevice { model.setSubDevice(uid.isEmpty ? nil : uid) }
        if let uid = c.monitorDevice { model.setMonitorDevice(uid.isEmpty ? nil : uid) }
        let changed = sources.filter { i, src in i < e.channelRouting.count && e.channelRouting[i].source != src }
        if !changed.isEmpty {
            Task { for (i, src) in changed { await e.setSource(src, channel: i) } }
        }
        let ch = c.actionChannel ?? 0
        switch c.action {
        case "panic": e.panicMute()
        case "start": Task { await e.start() }
        case "stop": e.stop()
        case "learn": if e.isRunning { e.learning[ch] = true }
        case "stopLearn": e.learning[ch] = false
        case "resetNotches": e.resetNotches(channel: ch, includeFixed: false)
        case "recStart": _ = model.startRecording()
        case "recStop": model.stopRecording()
        default: break
        }
        if !refused.isEmpty { throw RemoteCommand.Invalid(description: refused.joined(separator: "\n")) }
    }

    // MARK: - Helpers

    private static func json(_ s: RemoteState) -> String {
        (try? String(data: JSONEncoder().encode(s), encoding: .utf8) ?? "{}") ?? "{}"
    }

    /// IPv4 addresses of the active, non-loopback interfaces (Wi-Fi / Ethernet first).
    static func lanAddresses() -> [String] {
        var out: [(name: String, ip: String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let ifa = p {
            defer { p = ifa.pointee.ifa_next }
            let flags = Int32(ifa.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let addr = ifa.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            let name = String(cString: ifa.pointee.ifa_name)
            if ip.hasPrefix("169.254.") || name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw") { continue }
            out.append((name, ip))
        }
        return out.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }.map(\.ip)
    }

    private static func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let img = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(img, from: img.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: img.extent.width / 2, height: img.extent.height / 2))
    }
}
