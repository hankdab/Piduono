import AVFoundation
// Standalone macOS harness. No user audio, downloads or third-party dependencies.
// swiftc -O App/{Transcriber,MelodyTracker,MelodyTempo,PitchNetwork,MelodyPath,VocalSeparator}.swift Tests/PitchChecks.swift -o /tmp/duo-pitch
// /tmp/duo-pitch --train   # prints deterministic logistic fit and held-out diagnostics
// /tmp/duo-pitch           # checks models + local audio decoding
import Foundation

@main
struct PitchChecks {
  enum Check: Error { case failed(String) }
  struct Random {
    var state: UInt64
    mutating func unit() -> Double {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Double(state >> 11) / 9007199254740992.0
    }
  }
  struct Example {
    let x: [Double]
    let y: Double
  }
  /// Independently seeded synthetic test frames. Label true if the pitch agrees
  /// with the known source within half a semitone and no near-equal rival is present.
  static func data(seed: UInt64, count: Int, rate: Double) -> [Example] {
    let detector = Transcriber.Detector(rate: rate)
    var rng = Random(state: seed)
    var rows = [Example]()
    for i in 0..<count {
      let key = 39.0 + floor(47 * rng.unit())
      let expected = key + 0.42 * (rng.unit() - 0.5)
      let omega = 2 * Double.pi * 440 * pow(2, (expected - 69) / 12) / rate
      let rival = omega * pow(2, (1 + floor(18 * rng.unit())) / 12)
      let phase = rng.unit() * 2 * .pi
      let phase2 = rng.unit() * 2 * .pi
      let harmonic = 0.2 + rng.unit() * 0.85
      let vibrato = 0.05 * rng.unit()
      let noise = rng.unit() * (i % 5 == 0 ? 1.05 : 0.19)
      let mix = i % 4 == 0 ? 0.65 + rng.unit() * 0.5 : rng.unit() * 0.23
      let tail = i % 6 == 0 ? 0.13 + rng.unit() * 0.3 : 1
      var samples = [Float]()
      for j in 0..<detector.size {
        let x = Double(j)
        let f = x / Double(detector.size)
        let p = phase + omega * x * (1 + vibrato * (f - 0.5))
        let wave = sin(p) + harmonic * sin(2 * p + phase2) + 0.24 * sin(3 * p)
        let v = (f < 0.5 ? wave : tail * wave) + mix * sin(rival * x + phase2)
        samples.append(Float(v + noise * (rng.unit() * 2 - 1)) * 0.3)
      }
      let obs = samples.withUnsafeBufferPointer { detector.measure($0.baseAddress!) }
      // Evaluate on observations that can actually reach the note aggregator.
      guard obs.clarity > 0.59 else { continue }
      let good = abs(obs.pitch - expected) <= 0.5 && mix < 0.65
      rows.append(Example(x: obs.features, y: good ? 1 : 0))
    }
    return rows
  }
  static func logistic(_ w: [Double], _ x: [Double]) -> Double {
    let v = zip(w, x).reduce(0.0) { $0 + $1.0 * $1.1 }
    return 1 / (1 + exp(-v))
  }
  static func fit(_ data: [Example]) -> [Double] {
    let n = Double(data.count)
    var center = Array(repeating: 0.0, count: 5)
    var scale = Array(repeating: 1.0, count: 5)
    for j in 1..<5 {
      center[j] = data.reduce(0.0) { $0 + $1.x[j] } / n
      let s = data.reduce(0.0) { $0 + pow($1.x[j] - center[j], 2) }
      scale[j] = max(1e-5, sqrt(s / n))
    }
    let rows = data.map { e in
      Example(x: (0..<5).map { (e.x[$0] - center[$0]) / scale[$0] }, y: e.y)
    }
    var w = Array(repeating: 0.0, count: 5)
    for _ in 0..<160 {
      var grad = Array(repeating: 0.0, count: 5)
      for row in rows {
        let residual = logistic(w, row.x) - row.y
        for j in 0..<5 { grad[j] += residual * row.x[j] }
      }
      for j in 0..<5 { w[j] -= 0.7 * (grad[j] / n + (j == 0 ? 0 : 0.003 * w[j])) }
    }
    for j in 1..<5 {
      w[j] /= scale[j]
      w[0] -= w[j] * center[j]
    }
    return w
  }

  static func validateModel(train: Bool) {
    var w = Transcriber.Observation.weights
    if train {
      let training = data(seed: 9769, count: 7200, rate: 11025)
      w = fit(training)
      print("training frames", training.count, "weights", w)
    }
    let test = data(seed: 19104, count: 2700, rate: 12000)
    let expected = test.reduce(0.0) { $0 + $1.y }
    var positive = 0
    var brier = 0.0
    var raw = 0.0
    for row in test {
      let score = logistic(w, row.x)
      brier += pow(score - row.y, 2)
      raw += pow(row.x[1] - row.y, 2)
      if (score >= 0.5) == (row.y == 1) { positive += 1 }
    }
    print(
      "held out", test.count, "reliable", Int(expected), "classified correctly", positive,
      "Brier (model, raw YIN)", brier / Double(test.count), raw / Double(test.count))
    precondition(brier < raw && expected > 0 && expected < Double(test.count))
  }

  static func write(_ url: URL, keys: [Int], rate: Double, bpm: Int, channels: Int) throws {
    let frames = Int(60 * rate / Double(bpm))
    let header = Int(rate * 0.75)
    let size = frames * keys.count + header * 2
    let format = AVAudioFormat(
      standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))!
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size))!
    b.frameLength = b.frameCapacity
    for ch in 0..<channels {
      let p = b.floatChannelData![ch]
      p.update(repeating: 0, count: size)
      for (i, key) in keys.enumerated() where key != 0 {
        let omega = 2 * Double.pi * 440 * pow(2, Double(key - 69) / 12) / rate
        for j in 0..<frames {
          let t = Double(j) / rate
          let ph = Double(j) * omega
          let env =
            min(1, t / 0.018) * exp(-1.8 * t)
            * min(1, max(0, Double(frames - j) / rate - 0.065) * 50)
          let wave = sin(ph) + 0.39 * sin(ph * 2 + 0.7) + 0.10 * sin(ph * 3)
          p[header + i * frames + j] = Float(env * wave * (ch == 0 ? 0.31 : 0.18))
        }
      }
    }
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    let file = try AVAudioFile(forWriting: url, settings: settings)
    try file.write(from: b)
  }
  static func main() {
    do { try run() } catch {
      print("Failed:", error)
      exit(1)
    }
  }
  static func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.first == "--train" {
      validateModel(train: true)
      return
    }
    let keys = [60, 62, 64, 65, 67, 69, 71, 72, 72, 71, 69, 67, 65, 64, 62, 60]
    if args.first == "--make" {
      try write(URL(fileURLWithPath: args[1]), keys: keys, rate: 44100, bpm: 120, channels: 2)
      return
    }
    if args.first == "--encoded" {
      for a in args.dropFirst() {
        let d = try Transcriber.analyze(url: URL(fileURLWithPath: a), start: 0.75, duration: 8)
        print(a, d.notes.map(\.key), d.bpm, d.tonic)
        if d.notes.map(\.key) != keys { throw Check.failed(a) }
      }
      return
    }
    validateModel(train: false)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for i in 0..<4 {
      let bpm = [120, 90, 100, 144][i]
      let transpose = [0, 2, -5, 3][i]
      let expected = keys.map { $0 + transpose }
      let url = dir.appendingPathComponent("example-\(i).wav")
      let sr = [44100.0, 48000.0, 22050.0, 16000.0][i]
      try write(url, keys: expected, rate: sr, bpm: bpm, channels: 1 + i % 2)
      let dt = 60 / Double(bpm)
      let d = try Transcriber.analyze(url: url, start: 0.75, duration: dt * 16)
      let maxOffset =
        d.notes.enumerated().map { abs($0.element.start - Double($0.offset) * dt) }.max() ?? 99
      print(
        "Hz", sr, "notes", d.notes.map(\.key), "BPM", d.bpm, "key", d.tonic, "max offset", maxOffset
      )
      precondition(d.notes.map(\.key) == expected && maxOffset < 0.05)
      precondition(abs(d.bpm - Double(bpm)) <= 2 && d.tonic == (12 + transpose) % 12)
      let excerpt = try Transcriber.analyze(url: url, start: 0.75 + dt * 3, duration: dt * 4)
      precondition(excerpt.notes.map(\.key) == Array(expected[3...6]))
      precondition(
        excerpt.notes.allSatisfy { $0.start >= 0 && $0.start + $0.length <= 4 * dt + 0.001 })
      do {
        _ = try Transcriber.analyze(url: url, start: 0, duration: 0.5)
        preconditionFailure("Silence was transcribed")
      } catch Transcriber.Problem.noMelody {}
    }
    print("PASSED 64 notes, 16 excerpt notes and 4 silence checks")
  }
}
