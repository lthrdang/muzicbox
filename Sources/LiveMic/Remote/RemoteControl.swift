import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import LiveMicCore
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
        model?.engine.record("Remote: đổi PIN")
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
            model?.engine.record("Remote: bật, \(urls.first ?? "port \(p)")")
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
        model?.engine.record("Remote: tắt")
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
        let d = e.dynamics
        let fixed = e.feedback.notches.filter(\.isFixed).count
        let meters: [Float] = [
            e.live.input.peakDb, e.live.input.rmsDb, e.live.output.peakDb, e.live.output.rmsDb,
            d.preampReductionDb, d.compressorReductionDb, d.gateOpen ? 1 : 0,
            d.tuneHz, d.tuneTargetMidi, d.tuneCents, e.stats.cpuLoad * 100,
            e.live.input.clipped ? 1 : 0, e.live.output.clipped ? 1 : 0,
            Float(fixed), Float(e.feedback.notches.count - fixed),
            e.live.app.peakDb, e.live.app.rmsDb, e.live.app.clipped ? 1 : 0,
            e.live.sub.peakDb, e.live.sub.rmsDb, e.live.sub.clipped ? 1 : 0,
            e.stats.cpuPeak * 100,
        ]
        server.broadcast(event: "m", data: "[" + meters.map { String(format: "%.1f", $0.isFinite ? $0 : -120) }.joined(separator: ",") + "]",
                         droppable: true)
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
        var st = RemoteState(run: run, runError: err, muted: e.isMuted, masterDb: e.masterVolumeDb,
                           channelDb: e.channelFaderDb, channelMuted: e.channelMuted, learning: e.isLearning,
                           latencyMs: e.session?.estimatedLatencyMs,
                           input: m.devices.selectedInput?.name ?? "—", output: m.devices.selectedOutput?.name ?? "—",
                           preset: m.currentPresetName, presets: m.presets.all.map(\.name), modified: m.presetModified,
                           settings: e.settings)
        st.app.source = e.appSource.key
        st.app.label = e.appSource.label
        st.app.faderDb = e.appFaderDb
        st.app.muted = e.appMuted
        st.app.active = e.appActive
        st.app.status = e.appStatus
        st.app.choices = [["off", "Tắt", ""], ["all", "Tất cả app", ""]]
            + m.audioApps.map { ["bundle:" + $0.bundleID, $0.name, $0.isPlaying ? "1" : ""] }
        if case .app(let id, let name) = e.appSource, !m.audioApps.contains(where: { $0.bundleID == id }) {
            st.app.choices.append(["bundle:" + id, name, ""])
        }
        st.mainEQ = e.mainEQ
        st.mainOutMuted = e.mainOutMuted
        st.sub.settings = e.sub
        st.sub.device = m.devices.selectedSubOutputUID ?? ""
        st.sub.deviceName = m.devices.selectedSubOutput?.name ?? ""
        st.sub.choices = [["", "Không dùng"]] + m.devices.outputDevices
            .filter { $0.uid != m.devices.selectedOutputUID && !$0.uid.hasPrefix(AggregateDevice.uidPrefix) }
            .map { [$0.uid, $0.name] }
        st.sub.active = e.subActive
        st.sub.status = e.subStatus
        return st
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

    private func apply(_ c: RemoteCommand) throws {
        guard let model else { return }
        let e = model.engine
        if let name = c.preset {
            guard model.presets.preset(named: name) != nil else { throw RemoteCommand.Invalid(description: "no such preset") }
            model.loadPreset(name)
        }
        if let patch = c.settingsPatch {
            let s = try e.settings.applying(patch: patch)
            if s != e.settings { e.settings = s }
        }
        if let v = c.masterDb { e.masterVolumeDb = v }
        if let v = c.channelDb { e.channelFaderDb = v }
        if let v = c.channelMuted { e.channelMuted = v }
        if let v = c.muted { e.isMuted = v }
        if let v = c.appDb { e.appFaderDb = v }
        if let v = c.appMuted { e.appMuted = v }
        if let patch = c.mainEQPatch {
            let q = try e.mainEQ.applying(patch: patch)
            if q != e.mainEQ { e.mainEQ = q }
        }
        if let v = c.mainOutMuted { e.mainOutMuted = v }
        if let patch = c.subPatch {
            let s = try e.sub.applying(patch: patch)
            if s != e.sub { e.sub = s }
        }
        if let uid = c.subDevice {
            if !uid.isEmpty {
                guard let d = model.devices.device(uid: uid), d.hasOutput, uid != model.devices.selectedOutputUID else {
                    throw RemoteCommand.Invalid(description: "bad subDevice")
                }
            }
            model.setSubDevice(uid.isEmpty ? nil : uid)
        }
        if let key = c.appSource {
            guard let src = AppInputSource.from(key: key, apps: model.audioApps) else { throw RemoteCommand.Invalid(description: "bad appSource") }
            model.setAppSource(src)
        }
        switch c.action {
        case "panic": e.panicMute()
        case "start": Task { await e.start() }
        case "stop": e.stop()
        case "learn": if e.isRunning { e.isLearning = true }
        case "stopLearn": e.isLearning = false
        case "resetNotches": e.resetNotches(includeFixed: false)
        default: break
        }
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
