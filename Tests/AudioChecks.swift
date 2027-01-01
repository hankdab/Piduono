#if DUO_AUDIO_CHECKS
  // From DuoPiano, on macOS with the Xcode toolchain:
  // swiftc -O -D DUO_AUDIO_CHECKS App/Audio.swift Tests/AudioChecks.swift -o /tmp/duo-audio-check
  // /tmp/duo-audio-check
  import AVFoundation
  import Foundation

  @main
  enum AudioChecks {
    enum Failure: Error { case check(String) }

    private static func check(_ value: Bool, _ why: String) throws {
      if !value { throw Failure.check(why) }
    }
    private static func readSamples(_ url: URL, format: AudioFormatID) throws -> [Float] {
      let file = try AVAudioFile(forReading: url)
      try check(file.fileFormat.streamDescription.pointee.mFormatID == format, "wrong encoding")
      try check(file.processingFormat.sampleRate == 48000, "wrong sample rate")
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat,
        frameCapacity: AVAudioFrameCount(file.length))!
      try file.read(into: buffer)
      let x = Array(
        UnsafeBufferPointer(
          start: buffer.floatChannelData![0],
          count: Int(buffer.frameLength)))
      try check(x.allSatisfy { $0.isFinite && abs($0) < 1 }, "nonfinite or clipped samples")
      return x
    }
    private static func rms(_ x: [Float], _ first: Double, _ last: Double) -> Float {
      let part = x[Int(first * 48000)..<Int(last * 48000)]
      return (part.reduce(Float(0)) { $0 + $1 * $1 } / Float(part.count)).squareRoot()
    }
    private static func validateMIDI(_ url: URL) throws {
      let bytes = [UInt8](try Data(contentsOf: url))
      try check(
        bytes.starts(with: Array("MThd".utf8)) && bytes[14..<18].elementsEqual("MTrk".utf8),
        "SMF header")
      let length = bytes[18..<22].reduce(0) { 256 * $0 + Int($1) }
      try check(length == bytes.count - 22, "track length")
      var i = 22
      var total = 0
      var events = [String]()
      while i < bytes.count {
        var delta = 0
        repeat {
          delta = 128 * delta + Int(bytes[i] & 127)
          i += 1
        } while bytes[i - 1] >= 128
        total += delta
        let status = bytes[i]
        i += 1
        if status == 255 {
          i += 2 + Int(bytes[i + 1])
        } else if status & 0xF0 == 0xC0 {
          i += 1
        } else {
          events.append("\(total) \(status) \(bytes[i]) \(bytes[i+1])")
          i += 2
        }
      }
      try check(total == 2880, "wrong end tick")
      try check(
        events.contains("192 144 60 92") && events.contains("576 128 60 0"),
        "grand note or original note-off channel")
      try check(
        events.contains("1728 146 64 92") && events.contains("2112 130 64 0"),
        "electric note or original note-off channel")
      for c in 176...181 {
        try check(
          events.contains("384 \(c) 64 127") && events.contains("2880 \(c) 64 0"),
          "CC64 missing")
      }
    }

    static func main() {
      do { try verify() } catch {
        FileHandle.standardError.write(Data("Audio checks failed: \(error)\n".utf8))
        exit(1)
      }
    }
    private static func verify() throws {
      let fm = FileManager.default
      let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try fm.createDirectory(at: dir, withIntermediateDirectories: false)
      defer { try? fm.removeItem(at: dir) }
      func event(_ t: Double, _ key: Int, _ down: Bool, _ tone: Tone = .grand) -> PlayEvent {
        PlayEvent(time: t, key: key, down: down, tone: tone)
      }
      let seq = [
        event(0.1, 60, true), event(0.2, -1, true), event(0.3, 60, false, .electric),
        event(0.9, 64, true, .electric), event(1.1, 64, false, .guitar), event(1.5, -1, false),
      ]
      for kind in ["wav", "m4a", "mid"] {
        let file = dir.appendingPathComponent("output." + kind)
        do {
          try PianoAudio.export(seq, format: kind, to: file)
        } catch {
          var aac = kAudioFormatMPEG4AAC
          var size: UInt32 = 0
          let status = AudioFormatGetPropertyInfo(kAudioFormatProperty_Encoders, 4, &aac, &size)
          if kind == "m4a" && status == noErr && size == 0 {
            print("SKIP m4a: no AAC encoder reported by Core Audio. ", error.localizedDescription)
            try check(!fm.fileExists(atPath: file.path), "failed file persisted")
            continue
          }
          throw error
        }
        if kind == "mid" {
          try validateMIDI(file)
        } else {
          let samples = try readSamples(
            file,
            format: kind == "wav" ? kAudioFormatLinearPCM : kAudioFormatMPEG4AAC)
          try check(abs(samples.count - 120000) < 2048, "length")
          try check(rms(samples, 0.0, 0.05) < 0.0005, "pre-roll")
          try check(rms(samples, 0.64, 0.83) > 0.005, "pedal did not hold")
          try check(rms(samples, 2.28, 2.40) < 0.0005, "release did not finish")
        }
        print("PASS", kind)
      }
      var fingerprints = Set<Data>()
      for tone in Tone.allCases {
        let file = dir.appendingPathComponent("voice-\(tone.id).wav")
        let pair = [
          event(0, 60, true, tone), event(0, 67, true, tone),
          event(0.25, 60, false), event(0.25, 67, false),
        ]
        try PianoAudio.export(pair, format: "wav", to: file)
        let samples = try readSamples(file, format: kAudioFormatLinearPCM)
        try check(rms(samples, 0.08, 0.22) > 0.02, "silent timbre")
        try check(rms(samples, 1.15, 1.23) < 0.0005, "stuck release")
        fingerprints.insert(samples.prefix(4096).withUnsafeBytes { Data($0) })
      }
      try check(fingerprints.count == 6, "missing timbres")
      let existing = dir.appendingPathComponent("output.mid")
      let original = try Data(contentsOf: existing)
      var failures = 0
      for invalid in [[], [event(.nan, 60, true)], [event(0, 128, true)], seq] {
        do { try PianoAudio.export(invalid, format: "mid", to: existing) } catch { failures += 1 }
      }
      try check(
        failures == 4 && original == (try Data(contentsOf: existing)), "overwrite protection")
      print("PASS six distinct polyphonic timbres, invalid events and existing file protection")
    }
  }
#endif
