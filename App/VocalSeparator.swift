import Accelerate
import AVFoundation
import CoreML

/// Owns a temporary, selection-relative mono track. Never included in saved scores.
final class VocalPreview: Sendable {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
  deinit { try? FileManager.default.removeItem(at: url) }
}

/// Stream the stereo mix through Spleeter 2stems. Each prediction keeps the
/// middle 480 frames, with context on both sides. Reconstruct at the original
/// sample positions so any excerpt has the same clock as its piano score.
final class VocalSeparator {
  enum Failure: Error { case format, model, samples }
  private static let n = 4096, hop = 1024, frames = 512, margin = 16
  static let rate = 44100.0
  private static let core = frames - 2 * margin
  private static let advance = core * hop
  private static let span = (frames + 3) * hop
  private static let prefix = margin * hop
  private static let window = (0..<n).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(n))) }

  private let model: MLModel
  private let spectrum: MLMultiArray
  private let provider: MLDictionaryFeatureProvider
  private let fft: FFTSetup
  private let resamplers: [PitchResampler]
  private var channels = [[Float]](repeating: .init(repeating: 0, count: prefix), count: 2)
  private var emitted = 0
  private var file: AVAudioFile?
  let preview = VocalPreview()
  let guide = VocalGuide()
  private let format: AVAudioFormat

  init(rate: Double, modelURL: URL) throws {
    let configuration = MLModelConfiguration()
    configuration.computeUnits = .all
    model = try MLModel(contentsOf: modelURL, configuration: configuration)
    spectrum = try MLMultiArray(shape: [2, 512, 1024], dataType: .float32)
    provider = try MLDictionaryFeatureProvider(dictionary: ["spectrum": spectrum])
    resamplers = rate == Self.rate ? [] : (0..<2).map { _ in
      PitchResampler(rate: rate, target: Self.rate)
    }
    guard let output = AVAudioFormat(standardFormatWithSampleRate: Self.rate, channels: 1) else {
      throw Failure.format
    }
    format = output
    file = try AVAudioFile(forWriting: preview.url, settings: output.settings)
    guard let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2)) else { throw Failure.format }
    fft = setup
  }

  deinit { vDSP_destroy_fftsetup(fft) }

  func append(_ left: UnsafeBufferPointer<Float>, _ right: UnsafeBufferPointer<Float>,
              consume: ([Float]) throws -> Void) throws {
    try Task.checkCancellation()
    guard left.count == right.count else { throw Failure.samples }
    for c in 0..<2 {
      let x = c == 0 ? left : right
      if resamplers.isEmpty { channels[c].append(contentsOf: x) }
      else { resamplers[c].append(x, to: &channels[c]) }
    }
    while channels[0].count >= Self.span {
      try process(count: Self.advance, consume: consume)
    }
  }

  func finish(consume: ([Float]) throws -> Void) throws {
    try Task.checkCancellation()
    for c in resamplers.indices { resamplers[c].finish(to: &channels[c]) }
    let total = emitted + channels[0].count - Self.prefix
    while total > emitted {
      for i in 0..<2 where channels[i].count < Self.span {
        channels[i].append(contentsOf: repeatElement(0, count: Self.span - channels[i].count))
      }
      try process(count: min(Self.advance, total - emitted), consume: consume)
    }
    file = nil
  }

  private func process(count: Int, consume: ([Float]) throws -> Void) throws {
    try Task.checkCancellation()
    let samples = try autoreleasepool { try isolate() }
    try Task.checkCancellation()
    // Also reconstruct the three frames starting before the first required
    // sample. Trim that negative-time support, including at internal joins.
    let out = Array(samples.dropFirst(3 * Self.hop).prefix(count))
    guard let file, let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
      let dst = pcm.floatChannelData, out.allSatisfy({ $0.isFinite }) else { throw Failure.samples }
    pcm.frameLength = AVAudioFrameCount(count)
    out.withUnsafeBufferPointer { dst[0].update(from: $0.baseAddress!, count: count) }
    try file.write(from: pcm)
    try consume(out)
    emitted += count
    for i in 0..<2 { channels[i].removeFirst(Self.advance) }
  }

  /// vDSP complex FFT uses unit forward scaling. Retain phase for the model's
  /// low 1024 bins, then restore conjugate symmetry for a real-valued output.
  private func isolate() throws -> [Float] {
    let h = Self.hop, n = Self.n, frames = Self.frames
    let plane = h * frames
    var real = [Float](repeating: 0, count: n), imag = real
    var phaseR = [Float](repeating: 0, count: 2 * plane), phaseI = phaseR
    var mixed = [Float](repeating: 0, count: Self.advance + 6 * h)
    try real.withUnsafeMutableBufferPointer { rp in
      try imag.withUnsafeMutableBufferPointer { ip in
        var z = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
        try spectrum.withUnsafeMutableBytes { raw, strides in
          guard strides == [plane, h, 1], raw.count >= 2 * plane * 4 else { throw Failure.model }
          let magnitude = raw.bindMemory(to: Float.self).baseAddress!
          for c in 0..<2 {
            try channels[c].withUnsafeBufferPointer { source in
              for t in 0..<frames {
                if t % 64 == 0 { try Task.checkCancellation() }
                let j = c * plane + t * h
                vDSP_vmul(source.baseAddress! + t*h, 1, Self.window, 1, z.realp, 1, vDSP_Length(n))
                vDSP_vclr(z.imagp, 1, vDSP_Length(n))
                vDSP_fft_zip(fft, &z, 1, 12, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&z, 1, magnitude + j, 1, vDSP_Length(h))
                phaseR.withUnsafeMutableBufferPointer { ($0.baseAddress! + j).update(from: z.realp, count: h) }
                phaseI.withUnsafeMutableBufferPointer { ($0.baseAddress! + j).update(from: z.imagp, count: h) }
              }
            }
          }
        }
        try Task.checkCancellation()
        let prediction = try model.prediction(from: provider)
        let mask = try Self.mask(prediction)
        try mixed.withUnsafeMutableBufferPointer { out in
          // The first and last three windows extend beyond the emitted block.
          let first = Self.margin - 3
          guard out.count >= (frames - Self.margin - first - 1) * h + n else {
            throw Failure.samples
          }
          var vocal = [Float](repeating: 0, count: h), mix = vocal
          for t in first..<(frames - Self.margin) {
            if t % 64 == 0 { try Task.checkCancellation() }
            let offset = t * h
            for k in 0..<h {
              let a = offset + k, b = a + plane
              z.realp[k] = phaseR[a] * mask[a] + phaseR[b] * mask[b]
              z.imagp[k] = phaseI[a] * mask[a] + phaseI[b] * mask[b]
              let re = phaseR[a] + phaseR[b], im = phaseI[a] + phaseI[b]
              mix[k] = 0.5 * sqrt(re*re + im*im)
              let vr = z.realp[k], vi = z.imagp[k]
              vocal[k] = 0.5 * sqrt(vr*vr + vi*vi)
              if k > 0 {
                z.realp[n-k] = z.realp[k]
                z.imagp[n-k] = -z.imagp[k]
              }
            }
            // The FFT frame is centered two hops after its left edge.
            if t > first && t <= first + Self.core { guide.append(vocal: vocal, mix: mix) }
            vDSP_vclr(z.realp + h, 1, vDSP_Length(n-2*h+1))
            vDSP_vclr(z.imagp + h, 1, vDSP_Length(n-2*h+1))
            vDSP_fft_zip(fft, &z, 1, 12, FFTDirection(FFT_INVERSE))
            // Sum of four overlapping squared Hann windows = 1.5;
            // divide by 2 for stereo downmix and n for inverse FFT.
            var scale = 1 / Float(3 * n)
            let dest = out.baseAddress! + (t - first) * h
            vDSP_vmul(z.realp, 1, Self.window, 1, z.realp, 1, vDSP_Length(n))
            vDSP_vsma(z.realp, 1, &scale, dest, 1, dest, 1, vDSP_Length(n))
          }
        }
      }
    }
    return mixed
  }

  private static func mask(_ result: MLFeatureProvider) throws -> [Float] {
    var values = [Float](repeating: 0, count: 2 * frames * hop)
    for name in ["voice", "music"] {
      guard let a = result.featureValue(for: name)?.multiArrayValue,
            a.shape.map(\.intValue) == [2, frames, hop], a.dataType == .float32 else {
        throw Failure.model
      }
      let stride = a.strides.map(\.intValue)
      try a.withUnsafeBytes { raw in
        let p = raw.bindMemory(to: Float.self)
        guard stride.allSatisfy({ $0 > 0 }),
              stride[0] + (frames-1) * stride[1] + (hop-1) * stride[2] < p.count else {
          throw Failure.model
        }
        let voice = name == "voice"
        for c in 0..<2 {
          for t in 0..<frames {
            let first = c * stride[0] + t * stride[1]
            let j = (c * frames + t) * hop
            for k in 0..<hop {
              let x = p[first + k * stride[2]]
              guard x.isFinite else { throw Failure.model }
              let power = x * x + 5e-11
              if voice { values[j+k] = power }
              else { values[j+k] /= values[j+k] + power }
            }
          }
        }
      }
    }
    return values
  }
}

/// Basic Pitch can lock onto the first overtone when the separator removes
/// the fundamental of a low voice. Check both harmonic stacks before moving
/// any evidence to the octave below. The mix alone cannot create an onset.
final class VocalGuide {
  private static let low = 42, width = 39
  private static let size = 1024
  private struct Probe {
    let distance: Int
    let bins: [Int]
    let weight: Float
  }
  private static let probes: [Probe] = {
    var table = [Probe]()
    for key in low..<(low + width) {
      for offset in -2...2 {
        let midi = Double(key) + Double(offset) / 5
        let bin = 440 * exp2((midi - 69) / 12) * 4096 / VocalSeparator.rate
        let distance = min(13, max(3, Int((bin * 0.36).rounded())))
        let bins = (1...16).map { Int((bin * Double($0)).rounded()) }.filter { $0 + distance < size }
        table.append(Probe(distance: distance, bins: bins, weight: 1 - 0.076 * Float(abs(offset))))
      }
    }
    return table
  }()

  private var voice = [Float]()
  private var original = [Float]()
  private var presence = [Float]()
  private var origin = 0
  private var logMagnitude = [Float](repeating: 0, count: size)

  func append(vocal: [Float], mix: [Float]) {
    // Very faint instrumental bleed can still have a strong pitch estimate.
    // Keep a soft transition so the ends of syllables are not hard-clipped.
    var power: Float = 0, total: Float = 0
    vDSP_svesq(vocal, 1, &power, vDSP_Length(Self.size))
    vDSP_svesq(mix, 1, &total, vDSP_Length(Self.size))
    let ratio = sqrt(power / (total + 1e-6))
    presence.append(min(1, max(0, (ratio - 0.018) / 0.055)))
    measure(vocal, into: &voice)
    measure(mix, into: &original)
  }

  private func measure(_ magnitude: [Float], into result: inout [Float]) {
    var n = Int32(Self.size)
    var gain: Float = 1 / 1.8
    vDSP_vsmul(magnitude, 1, &gain, &logMagnitude, 1, vDSP_Length(Self.size))
    logMagnitude.withUnsafeMutableBufferPointer {
      vvlog1pf($0.baseAddress!, $0.baseAddress!, &n)
    }
    for key in 0..<Self.width {
      var best: Float = 0
      for step in 0..<5 {
        let probe = Self.probes[key * 5 + step]
        let d = probe.distance
        var odd: Float = 0, even: Float = 0
        for (h, k) in probe.bins.enumerated() {
          let floor = magnitude[abs(k - d)] + magnitude[k + d]
          let value = logMagnitude[k] * min(1, magnitude[k] / (1.5 + floor))
          if h.isMultiple(of: 2) { odd += value } else { even += value }
        }
        let contrast = 0.6 * (odd + even) + 0.8 * min(odd, even)
        best = max(best, contrast * probe.weight)
      }
      result.append(best)
    }
  }

  func refine(time: Double, notes: inout [Float], offset: Int) {
    let width = Self.width
    let frame = Int((time * VocalSeparator.rate / 1024).rounded()) - origin
    guard frame >= 0, frame < voice.count / width else { return }
    let row = frame * width
    let peak = max(0.01, voice[row..<(row + width)].max() ?? 0)
    func unit(_ x: Float) -> Float { min(1, max(0, x)) }
    let amount = 0.4 * unit((peak - 3) / 10)
    for k in 0..<88 {
      let j = k + 21 - Self.low
      let ratio = (0..<width).contains(j) ? voice[row + j] / peak : 0
      notes[offset + k] = presence[frame] * ((1 - amount) * notes[offset + k] + amount * ratio * ratio)
    }
    for j in 0..<(width - 12) {
      let i = row + j, lower = voice[i]
      let support = unit((lower / (voice[i+12] + 0.2) - 0.4) / 0.25)
      let contrast = unit((original[i] / (original[i+12] + 0.3) - 1.12) / 0.20)
      let strength = unit(1.8 * lower / (peak + 0.1) * unit(lower / 5)) * unit(original[i] / 20)
      let index = offset + Self.low - 21 + j
      let transfer = 0.42 * support * contrast * strength * notes[index+12]
      notes[index] = min(1, notes[index] + transfer)
      notes[index+12] -= transfer
    }
  }

  func discard(before time: Double) {
    let frames = min(voice.count / Self.width, Int(time * VocalSeparator.rate / 1024) - origin - 1)
    guard frames > 0 else { return }
    voice.removeFirst(frames * Self.width)
    original.removeFirst(frames * Self.width)
    presence.removeFirst(frames)
    origin += frames
  }
}
