import AVFoundation
// swiftc -O App/{Audio,Music,Take}.swift Tests/TakeChecks.swift -o /tmp/duo-take
// /tmp/duo-take
import Foundation

@main
struct TakeChecks {
  enum Check: Error { case failed(String) }
  static func assertCheck(_ ok: Bool, _ reason: String) throws {
    if !ok { throw Check.failed(reason) }
  }

  static func main() {
    do { try run() } catch {
      FileHandle.standardError.write(Data("Take checks failed: \(error)\n".utf8))
      exit(1)
    }
  }
  static func run() throws {
    func e(_ t: Double, _ key: Int, _ down: Bool, _ tone: Tone = .grand) -> PlayEvent {
      PlayEvent(time: t, key: key, down: down, tone: tone)
    }
    let take = Take(
      title: "裁剪检查",
      events: [
        e(0, 60, true), e(0.1, -1, true), e(0.2, 60, false),
        e(0.5, 60, true, .electric), e(0.75, 64, true, .guitar),
        e(1, 60, false, .electric), e(1.2, -1, false),
        e(1.4, 64, false, .guitar), e(1.5, 67, true), e(2, 67, false),
      ])
    func checkSpan(_ events: [PlayEvent], _ length: Double) throws {
      var held = Set<Int>()
      var last = 0.0
      for note in events {
        try assertCheck(note.time >= last && note.time <= length + 1e-8, "event time")
        if note.down {
          try assertCheck(held.insert(note.key).inserted, "duplicate attack")
        } else {
          try assertCheck(held.remove(note.key) != nil, "unmatched release")
        }
        last = note.time
      }
      try assertCheck(held.isEmpty, "missing release")
    }
    let original = take.clipped(0, 2, tone: nil)
    try checkSpan(original, 2)
    try assertCheck(original.count == take.events.count, "full take event count")
    for (x, y) in zip(original, take.events) {
      try assertCheck(
        x.key == y.key && x.down == y.down && x.time == y.time && x.tone == y.tone,
        "unexpected edit to untrimmed performance")
    }
    let sustained = take.clipped(0.25, 0.5, tone: nil)
    try checkSpan(sustained, 0.25)
    try assertCheck(
      sustained.map(\.key) == [-1, 60, 60, -1]
        && sustained.map(\.down) == [true, true, false, false], "pedal-only overlap")
    try assertCheck(sustained[2].time == 0 && sustained[3].time == 0.25, "overlap timing")
    let reattack = take.clipped(0.5, 1.2, tone: nil)
    try checkSpan(reattack, 0.7)
    try assertCheck(
      reattack.filter { $0.down && $0.key == 60 }.map(\.tone) == [.grand, .electric],
      "repeated pitch on sustained old timbre")
    let lifted = take.clipped(1.2, 1.5, tone: nil)
    try checkSpan(lifted, 0.3)
    try assertCheck(lifted.map(\.key) == [64, 64], "pedal release on left or new note on right")
    let twoRinging = take.clipped(1.05, 1.12, tone: .strings)
    try checkSpan(twoRinging, 0.07)
    try assertCheck(
      twoRinging.filter { $0.key == 60 && $0.down }.count == 2
        && twoRinging.allSatisfy { $0.tone == .strings }, "sustained repeat and tone override")
    for (a, b) in [(1.4, 1.5), (1.5, 1.5), (1.5, 0.5), (-1, 0), (.nan, 2), (0, .infinity)] {
      try assertCheck(take.clipped(a, b, tone: nil).isEmpty, "empty range accepted")
    }
    try assertCheck(take.events[0].tone == .grand && take.events.count == 10, "mutated source")
    print(
      "PASS complete take, sustain, repeated pitch, tone override, cut boundaries and empty ranges")

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("sustained.wav")
    try PianoAudio.export(sustained, format: "wav", to: url)
    let f = try AVAudioFile(forReading: url)
    let buf = AVAudioPCMBuffer(
      pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try f.read(into: buf)
    let samples = buf.floatChannelData![0]
    let rate = f.processingFormat.sampleRate
    func peak(_ start: Double, _ end: Double) -> Float {
      (Int(rate * start)..<Int(rate * end)).reduce(0) { max($0, abs(samples[$1])) }
    }
    try assertCheck(Int(buf.frameLength) > Int(rate * 0.99), "truncated wav")
    try assertCheck(peak(0.03, 0.2) > 0.02, "silent pedal-only cut")
    try assertCheck(peak(0.95, 0.98) < 0.001, "pedal stuck after cut")
    print("PASS rendered pedal-only cut is audible and releases on time")
  }
}
