import CMuzicBoxDSP
import Foundation

/// Frequency / transfer responses of the chain's blocks, for drawing curves in the UI.
/// RBJ cookbook biquads, evaluated on the unit circle. (Apple's EQ shelves are close to RBJ S = 1;
/// the curves are for display, the audio itself is never computed here.)
public enum Response {
    struct Biquad {
        var b0, b1, b2, a0, a1, a2: Double

        /// Magnitude in dB at frequency `f`.
        func db(at f: Double, sampleRate: Double) -> Double {
            let w = 2 * Double.pi * f / sampleRate
            let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
            let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
            let dr = a0 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
            let mag2 = (nr * nr + ni * ni) / max(1e-30, dr * dr + di * di)
            return 10 * log10(max(1e-30, mag2))
        }
    }

    static func peaking(_ f0: Double, gainDb: Double, q: Double, sr: Double) -> Biquad {
        let a = pow(10, gainDb / 40), w0 = 2 * Double.pi * f0 / sr
        let alpha = sin(w0) / (2 * q), c = cos(w0)
        return Biquad(b0: 1 + alpha * a, b1: -2 * c, b2: 1 - alpha * a, a0: 1 + alpha / a, a1: -2 * c, a2: 1 - alpha / a)
    }

    static func peaking(_ f0: Double, gainDb: Double, octaves bw: Double, sr: Double) -> Biquad {
        let w0 = 2 * Double.pi * f0 / sr
        // Bandwidth in octaves → Q (RBJ, digital).
        let alphaOverSin = sinh(log(2) / 2 * bw * w0 / sin(w0))
        return peaking(f0, gainDb: gainDb, q: 1 / (2 * alphaOverSin), sr: sr)
    }

    static func shelf(_ f0: Double, gainDb: Double, high: Bool, sr: Double) -> Biquad {
        let a = pow(10, gainDb / 40), w0 = 2 * Double.pi * f0 / sr
        let c = cos(w0), alpha = sin(w0) / 2 * sqrt(2.0), sa = 2 * sqrt(a) * alpha
        if high {
            return Biquad(b0: a * ((a + 1) + (a - 1) * c + sa), b1: -2 * a * ((a - 1) + (a + 1) * c),
                          b2: a * ((a + 1) + (a - 1) * c - sa), a0: (a + 1) - (a - 1) * c + sa,
                          a1: 2 * ((a - 1) - (a + 1) * c), a2: (a + 1) - (a - 1) * c - sa)
        }
        return Biquad(b0: a * ((a + 1) - (a - 1) * c + sa), b1: 2 * a * ((a - 1) - (a + 1) * c),
                      b2: a * ((a + 1) - (a - 1) * c - sa), a0: (a + 1) + (a - 1) * c + sa,
                      a1: -2 * ((a - 1) + (a + 1) * c), a2: (a + 1) + (a - 1) * c - sa)
    }

    static func lowPass(_ f0: Double, q: Double, sr: Double) -> Biquad {
        let w0 = 2 * Double.pi * f0 / sr, c = cos(w0), alpha = sin(w0) / (2 * q)
        return Biquad(b0: (1 - c) / 2, b1: 1 - c, b2: (1 - c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
    }

    /// Sub output (level, subsonic, LR4 low-pass, 2 EQ bands), as in lm_sub_process.
    public static func subDb(_ s: SubOutSettings, at f: Double, sampleRate sr: Double = 48_000) -> Double {
        guard s.enabled, !s.muted, s.levelDb > -90 else { return -120 }
        var db = Double(s.levelDb)
        let x = Double(s.crossoverHz)
        db += 2 * lowPass(x, q: 0.5.squareRoot(), sr: sr).db(at: f, sampleRate: sr)
        if s.subsonicOn {
            db += highPass(Double(s.subsonicHz), q: 0.54119610, sr: sr).db(at: f, sampleRate: sr)
                + highPass(Double(s.subsonicHz), q: 1.30656296, sr: sr).db(at: f, sampleRate: sr)
        }
        for b in [s.eq1, s.eq2] {
            db += peaking(Double(b.frequency), gainDb: Double(b.gainDb), q: Double(b.q), sr: sr).db(at: f, sampleRate: sr)
        }
        return db
    }

    /// Main pair after the sub stage's optional LR4 high-pass.
    public static func subMainDb(_ s: SubOutSettings, at f: Double, sampleRate sr: Double = 48_000) -> Double {
        guard s.enabled, s.mainHighPass else { return 0 }
        return 2 * highPass(Double(s.crossoverHz), q: 0.5.squareRoot(), sr: sr).db(at: f, sampleRate: sr)
    }

    static func highPass(_ f0: Double, q: Double, sr: Double) -> Biquad {
        let w0 = 2 * Double.pi * f0 / sr, c = cos(w0), alpha = sin(w0) / (2 * q)
        return Biquad(b0: (1 + c) / 2, b1: -(1 + c), b2: (1 + c) / 2, a0: 1 + alpha, a1: -2 * c, a2: 1 - alpha)
    }

    /// 3-band EQ (0 dB when bypassed).
    public static func eqDb(_ eq: ChainSettings.EQ, at f: Double, sampleRate sr: Double = 48_000) -> Double {
        guard eq.enabled else { return 0 }
        return shelf(Double(eq.lowFrequency), gainDb: Double(eq.lowGainDb), high: false, sr: sr).db(at: f, sampleRate: sr)
            + peaking(Double(eq.midFrequency), gainDb: Double(eq.midGainDb), octaves: Double(eq.midBandwidth), sr: sr).db(at: f, sampleRate: sr)
            + shelf(Double(eq.highFrequency), gainDb: Double(eq.highGainDb), high: true, sr: sr).db(at: f, sampleRate: sr)
    }

    /// One PEQ band (RBJ: shelves S = 1, peak with its Q, HPF/LPF 12 dB/oct Butterworth).
    public static func bandDb(_ b: PEQ.Band, at f: Double, sampleRate sr: Double = 48_000) -> Double {
        let f0 = Double(b.frequency), g = Double(b.gainDb)
        switch b.type {
        case .lowShelf: return shelf(f0, gainDb: g, high: false, sr: sr).db(at: f, sampleRate: sr)
        case .highShelf: return shelf(f0, gainDb: g, high: true, sr: sr).db(at: f, sampleRate: sr)
        case .peak: return peaking(f0, gainDb: g, q: Double(b.q), sr: sr).db(at: f, sampleRate: sr)
        case .highPass: return highPass(f0, q: 0.5.squareRoot(), sr: sr).db(at: f, sampleRate: sr)
        case .lowPass: return lowPass(f0, q: 0.5.squareRoot(), sr: sr).db(at: f, sampleRate: sr)
        }
    }

    /// 4-band PEQ (0 dB when bypassed).
    public static func peqDb(_ e: PEQ, at f: Double, sampleRate sr: Double = 48_000) -> Double {
        guard e.enabled else { return 0 }
        return e.bands.reduce(0) { $0 + bandDb($1, at: f, sampleRate: sr) }
    }

    /// 24 dB/oct Butterworth high-pass (two biquads, as in the DSP).
    public static func highPassDb(_ hp: ChainSettings.HighPass, at f: Double, sampleRate sr: Double = 48_000) -> Double {
        guard hp.enabled else { return 0 }
        let fc = Double(hp.frequency)
        return highPass(fc, q: 0.54119610, sr: sr).db(at: f, sampleRate: sr)
            + highPass(fc, q: 1.30656296, sr: sr).db(at: f, sampleRate: sr)
    }

    /// Notch filters of the feedback suppressor (each a peaking cut with its own Q).
    public static func notchesDb(_ notches: [(frequency: Float, depthDb: Float, q: Float)], at f: Double,
                                 sampleRate sr: Double = 48_000) -> Double {
        notches.reduce(0) { sum, n in
            sum + peaking(Double(n.frequency), gainDb: Double(n.depthDb), q: Double(n.q), sr: sr).db(at: f, sampleRate: sr)
        }
    }

    /// Preamp compressor: threshold, ratio, knee and automatic make-up for an amount (0…100 %).
    public static func preampCurve(amountPercent: Float) -> (thresholdDb: Float, ratio: Float, kneeDb: Float, makeupDb: Float) {
        var t: Float = 0, r: Float = 0, w: Float = 0, m: Float = 0
        lm_precomp_curve(amountPercent / 100, &t, &r, &w, &m)
        return (t, r, w, m)
    }

    /// Static curve of the preamp compressor (output level for an input level).
    public static func preampOutDb(_ p: ChainSettings.PreampComp, inputDb: Float) -> Float {
        guard p.enabled else { return inputDb }
        let c = preampCurve(amountPercent: p.amountPercent)
        return inputDb + lm_comp_gain_db(inputDb, c.thresholdDb, c.ratio, c.kneeDb) + c.makeupDb + p.outputDb
    }

    /// Static compressor curve: output level for an input level (MuzicBox compressor, makeup included).
    public static func compressorOutDb(_ c: ChainSettings.Compressor, inputDb: Float) -> Float {
        guard c.enabled else { return inputDb }
        if c.type == .apple {
            // DynamicsProcessor has no ratio knob; headroom ≈ how far above threshold the output may go.
            let over = max(0, inputDb - c.thresholdDb)
            let squashed = c.headroomDb * (1 - exp(-over / max(0.1, c.headroomDb)))
            return (inputDb > c.thresholdDb ? c.thresholdDb + squashed : inputDb) + c.makeupGainDb
        }
        return inputDb + lm_comp_gain_db(inputDb, c.thresholdDb, c.ratio, c.kneeDb) + c.makeupGainDb
    }
}
