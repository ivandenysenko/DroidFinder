// Synthesizes a light, upbeat background track for the promo (original, no samples).
// Usage: swift -O music.swift <out.wav> <bars>      110 BPM, D – A – Bm – G
import Foundation

let out = CommandLine.arguments[1]
let bars = Int(CommandLine.arguments[2]) ?? 22
let sr = 44100.0, bpm = 110.0
let beat = 60 / bpm, bar = beat * 4
let total = Double(bars) * bar + 3.0
let n = Int(total * sr)
var L = [Float](repeating: 0, count: n), R = [Float](repeating: 0, count: n)
var revIn = [Float](repeating: 0, count: n)        // mono send to the reverb
var delayIn = [Float](repeating: 0, count: n)      // send to the ping-pong delay
var duck = [Float](repeating: 1, count: n)         // sidechain gain driven by the kick

func hz(_ m: Double) -> Double { 440 * pow(2, (m - 69) / 12) }
func idx(_ t: Double) -> Int { Int(t * sr) }
var seed: UInt64 = 0x9E3779B97F4A7C15
func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: seed >> 11) % 2_000_000) / 1_000_000 - 1 }

func add(_ buf: inout [Float], _ i: Int, _ v: Float) { if i >= 0 && i < n { buf[i] += v } }

let chords: [[Double]] = [[50, 54, 57, 62], [49, 52, 57, 61], [50, 54, 59, 62], [50, 55, 59, 62]]   // D A Bm G
let roots: [Double] = [38, 45, 47, 43]
let arps: [[Double]] = [[62, 66, 69, 74, 78, 74, 69, 66], [61, 64, 69, 73, 76, 73, 69, 64],
                        [62, 66, 71, 74, 78, 74, 71, 66], [62, 67, 71, 74, 79, 74, 71, 67]]
let lastBar = bars - 1
func full(_ b: Int) -> Bool { b >= 2 && b < lastBar }          // drums/bass after a 2-bar intro

for b in 0..<bars {
    let c = b % 4, t0 = Double(b) * bar
    let ending = b == lastBar
    // Pad: soft saw-ish chord, slow attack; the last bar rings out.
    let padLen = ending ? bar * 2.4 : bar
    for m in chords[c] {
        for d in [-0.06, 0.06] {             // two detuned voices → chorus
            let f = hz(m + d)
            for i in 0..<idx(padLen) {
                let t = Double(i) / sr
                let env = min(1, t / 0.35) * (ending ? exp(-t / 1.6) : min(1, (padLen - t) / 0.12))
                var s = 0.0
                for h in 1...5 { s += sin(2 * .pi * f * Double(h) * t + Double(h)) / Double(h * h) }
                let v = Float(s * env * 0.032)
                let k = idx(t0) + i
                add(&L, k, v * (d < 0 ? 1.0 : 0.6)); add(&R, k, v * (d < 0 ? 0.6 : 1.0)); add(&revIn, k, v * 0.8)
            }
        }
    }
    // Pluck arpeggio, eighth notes.
    for (j, m) in arps[c].enumerated() {
        if ending && j > 0 { break }
        let ts = t0 + Double(j) * beat / 2, f = hz(m)
        let len = ending ? 2.5 : 0.6
        for i in 0..<idx(len) {
            let t = Double(i) / sr
            let env = min(1, t / 0.003) * exp(-t / (ending ? 0.9 : 0.18))
            let s = sin(2 * .pi * f * t) + 0.35 * sin(4 * .pi * f * t) * exp(-t / 0.05) + 0.12 * sin(6 * .pi * f * t)
            let v = Float(s * env * (j % 2 == 0 ? 0.15 : 0.115))
            let k = idx(ts) + i
            add(&L, k, v * 0.9); add(&R, k, v * 0.75); add(&delayIn, k, v * 0.5); add(&revIn, k, v * 0.35)
        }
    }
    guard full(b) else { continue }
    // Bass: off-beat eighths.
    for j in 0..<8 where j % 2 == 1 || j == 0 {
        let ts = t0 + Double(j) * beat / 2, f = hz(roots[c])
        for i in 0..<idx(beat * 0.45) {
            let t = Double(i) / sr
            let env = min(1, t / 0.004) * exp(-t / 0.16)
            let v = Float((sin(2 * .pi * f * t) + 0.25 * sin(4 * .pi * f * t)) * env * 0.10)
            add(&L, idx(ts) + i, v); add(&R, idx(ts) + i, v)
        }
    }
    // Kick on every beat (soft), clap on 2 and 4, hats on the off-beats.
    for q in 0..<4 {
        let ts = t0 + Double(q) * beat
        var ph = 0.0
        for i in 0..<idx(0.28) {
            let t = Double(i) / sr
            ph += 2 * .pi * (48 + 90 * exp(-t / 0.035)) / sr
            let v = Float(sin(ph) * exp(-t / 0.11) * 0.17)
            add(&L, idx(ts) + i, v); add(&R, idx(ts) + i, v)
        }
        for i in 0..<idx(0.22) {          // sidechain dip
            let k = idx(ts) + i
            if k < n { duck[k] = min(duck[k], Float(0.55 + 0.45 * min(1, Double(i) / sr / 0.22))) }
        }
        if q % 2 == 1 {
            var lp: Float = 0, hpPrev: Float = 0, hp: Float = 0
            for i in 0..<idx(0.18) {
                let t = Double(i) / sr
                let x = noise()
                hp = 0.92 * (hp + x - hpPrev); hpPrev = x
                lp += 0.35 * (hp - lp)
                let env = Float(exp(-t / 0.05) + 0.4 * exp(-max(0, t - 0.012) / 0.04))
                let v = lp * env * 0.10
                add(&L, idx(ts) + i, v); add(&R, idx(ts) + i, v); add(&revIn, idx(ts) + i, v * 0.6)
            }
        }
        var hpPrev: Float = 0, hp: Float = 0
        let th = ts + beat / 2
        for i in 0..<idx(0.05) {
            let t = Double(i) / sr
            let x = noise()
            hp = 0.6 * (hp + x - hpPrev); hpPrev = x
            let v = hp * Float(exp(-t / 0.012)) * 0.05
            add(&L, idx(th) + i, v * 0.7); add(&R, idx(th) + i, v)
        }
    }
}

// Pump the pad/pluck slightly with the kick: apply duck to the whole bed before adding drums would be ideal;
// a gentle overall dip is close enough here.
for i in 0..<n { L[i] *= 0.85 + 0.15 * duck[i]; R[i] *= 0.85 + 0.15 * duck[i] }

// Ping-pong delay (dotted eighth).
let dly = idx(beat * 0.75)
var dl = [Float](repeating: 0, count: n), dr = [Float](repeating: 0, count: n)
for i in 0..<n {
    let a = i >= dly ? dr[i - dly] : 0, b = i >= dly ? dl[i - dly] : 0
    dl[i] = delayIn[i] + a * 0.45
    dr[i] = b * 0.45
    L[i] += (i >= dly ? dl[i - dly] : 0) * 0.5
    R[i] += (i >= dly ? dr[i - dly] + dl[i - dly] * 0.3 : 0) * 0.5
}

// Schroeder reverb.
func comb(_ x: [Float], _ d: Int, _ g: Float) -> [Float] {
    var y = [Float](repeating: 0, count: x.count); var lp: Float = 0
    for i in 0..<x.count { let fb = i >= d ? y[i - d] : 0; lp = lp + 0.3 * (fb - lp); y[i] = x[i] + lp * g }
    return y
}
func allpass(_ x: [Float], _ d: Int, _ g: Float) -> [Float] {
    var y = [Float](repeating: 0, count: x.count)
    for i in 0..<x.count { let xd = i >= d ? x[i - d] : 0, yd = i >= d ? y[i - d] : 0; y[i] = -g * x[i] + xd + g * yd }
    return y
}
var wetL = [Float](repeating: 0, count: n), wetR = [Float](repeating: 0, count: n)
for (d, side) in [(1557, 0), (1617, 1), (1491, 0), (1422, 1), (1277, 0), (1356, 1), (1188, 0), (1116, 1)] {
    let c = comb(revIn, d, 0.84)
    for i in 0..<n { if side == 0 { wetL[i] += c[i] } else { wetR[i] += c[i] } }
}
wetL = allpass(allpass(wetL, 225, 0.5), 556, 0.5)
wetR = allpass(allpass(wetR, 341, 0.5), 441, 0.5)
for i in 0..<n { L[i] += wetL[i] * 0.06; R[i] += wetR[i] * 0.06 }

// Normalize and soft-clip, write 16-bit WAV.
let peak = max(L.map(abs).max() ?? 1, R.map(abs).max() ?? 1)
let g = 0.89 / peak
var data = Data()
func le<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
data.append(contentsOf: Array("RIFF".utf8)); le(UInt32(36 + n * 4)); data.append(contentsOf: Array("WAVEfmt ".utf8))
le(UInt32(16)); le(UInt16(1)); le(UInt16(2)); le(UInt32(sr)); le(UInt32(sr * 4)); le(UInt16(4)); le(UInt16(16))
data.append(contentsOf: Array("data".utf8)); le(UInt32(n * 4))
for i in 0..<n {
    for s in [L[i], R[i]] { le(Int16(max(-1, min(1, tanh(s * g * 1.1))) * 32000)) }
}
try! data.write(to: URL(fileURLWithPath: out))
print("ok \(String(format: "%.1f", total)) s")
