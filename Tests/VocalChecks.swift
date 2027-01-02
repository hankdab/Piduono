import AVFoundation
import Foundation

/// Exercises the production models with generated audio only. Pitch decisions
/// may vary across Core ML devices; the sample clock and file lifetime may not.
@main enum VocalChecks {
  static let join = 480 * 1024

  // A voiced vowel with vibrato and a slow glide. Its nonperiodic phase lets
  // us detect a missing or duplicated FFT hop on either side of the join.
  static func vowel(rate: Double, count: Int) -> [Float] {
    var signal = [Float](repeating: 0, count: count)
    var phase = 0.0
    for i in signal.indices {
      let t = Double(i) / rate - Double(join) / 44_100
      if abs(t) > 0.75 { continue }
      let hz = 205 + 37 * t + 5 * sin(34 * t)
      phase += 2 * Double.pi * hz / rate
      let level = min(1, (0.75 - abs(t)) * 16)
      let body = sin(phase) + 0.63 * sin(2 * phase) + 0.87 * sin(3 * phase)
      let air = 0.38 * sin(4 * phase) + 0.29 * sin(6 * phase) + 0.11 * sin(12 * phase)
      signal[i] = Float(0.16 * level * (body + air))
    }
    return signal
  }

  static func separate(_ model: URL) throws -> VocalPreview {
    let rate = 48_000.0
    let input = vowel(rate: rate, count: 12 * 48_000 + 113)
    let right = input.map { $0 * 0.95 }
    let separator = try VocalSeparator(rate: rate, modelURL: model)
    var output = [Float]()
    try input.withUnsafeBufferPointer { l in
      try right.withUnsafeBufferPointer { r in
        do {
          try separator.append(l, UnsafeBufferPointer(rebasing: r.dropLast())) { _ in
            preconditionFailure("unequal channels emitted samples")
          }
          preconditionFailure("unequal channels accepted")
        } catch VocalSeparator.Failure.samples {}
        // Non-aligned reads force several resampler carry-overs.
        for start in stride(from: 0, to: l.count, by: 4093) {
          let range = start..<min(start + 4093, l.count)
          try separator.append(.init(rebasing: l[range]), .init(rebasing: r[range])) {
            output.append(contentsOf: $0)
          }
        }
      }
    }
    precondition(output.count == join, "expected one complete block before finish")
    try separator.finish { output.append(contentsOf: $0) }
    let count = Int(ceil(Double(input.count) * 44_100 / rate))
    precondition(output.count == count && output.allSatisfy { $0.isFinite })
    for start in [join - 8192, join] {
      var energy = 0.0, reference = 0.0, product = 0.0
      for i in start..<(start + 8192) {
        let x = Double(input[Int((Double(i) * rate / 44_100).rounded())])
        let y = Double(output[i])
        energy += y * y
        reference += x * x
        product += x * y
      }
      precondition(energy > 1e-6 && product > 0.1 * sqrt(reference * energy),
                   "silent or misaligned voice near the block boundary")
    }
    return separator.preview
  }

  static func verifyFile(_ preview: VocalPreview) throws -> URL {
    let file = try AVAudioFile(forReading: preview.url)
    precondition(file.processingFormat.channelCount == 1 && file.processingFormat.sampleRate == 44_100)
    precondition(file.length == Int64(ceil(Double(12 * 48_000 + 113) * 44_100 / 48_000)))
    return preview.url
  }

  static func checkSilence() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("caf")
    defer { try? FileManager.default.removeItem(at: url) }
    try autoreleasepool {
      let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
      let file = try AVAudioFile(forWriting: url, settings: format.settings)
      let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
      pcm.frameLength = pcm.frameCapacity
      pcm.floatChannelData![0].update(repeating: 0, count: Int(pcm.frameLength))
      try file.write(from: pcm)
    }
    do {
      _ = try Transcriber.analyze(url: url, start: 0.25, duration: 1.5,
                                  sourceType: .mix, separateVocals: true)
      preconditionFailure("silent excerpt produced notes")
    } catch Transcriber.Problem.noVoice {}
  }

  static func main() async throws {
    guard let model = Bundle.main.url(forResource: "Stems", withExtension: "mlmodelc") else {
      preconditionFailure("expected compiled Stems model beside executable")
    }
    let url = try autoreleasepool { try verifyFile(separate(model)) }
    precondition(!FileManager.default.fileExists(atPath: url.path), "orphan vocal preview")
    try checkSilence()
    let cancelled = Task.detached {
      let separator = try VocalSeparator(rate: 44_100, modelURL: model)
      withUnsafeCurrentTask { $0?.cancel() }
      do {
        try separator.finish { _ in preconditionFailure("cancelled task produced audio") }
        preconditionFailure("cancellation ignored")
      } catch is CancellationError {}
      return separator.preview.url
    }
    let partial = try await cancelled.value
    precondition(!FileManager.default.fileExists(atPath: partial.path), "orphan cancelled preview")
    print("PASS vocal block timing, 48 kHz resampling, preview lifetime, silence and cancellation")
  }
}
