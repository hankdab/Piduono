import Foundation

@main enum MelodyPathChecks {
  static func checkPulse() {
    // Alternate loud and soft attacks. The same accents can support a slow
    // melody, while a line marking both attacks should retain the faster grid.
    let fast = (0..<240).map {
      HeardNote(key: 62, start: Double($0) * 0.5, length: 0.4, confidence: 0.9)
    }
    let slow = (0..<120).map {
      HeardNote(key: 62, start: Double($0), length: 0.85, confidence: 0.9)
    }
    for weak: Float in [0, 0.013] {
      var detector = MelodyTempo.Detector()
      let quiet = [Float](repeating: 0, count: 72)
      let strong = [Float](repeating: 0.5, count: 72)
      let other = [Float](repeating: weak, count: 72)
      for i in 0..<12000 {
        let block = i % 100 == 0 ? strong : (i % 50 == 0 ? other : quiet)
        detector.append(block, size: block.count)
      }
      precondition(detector.grid(dt: 0.01, notes: slow)?.bpm == 60)
      precondition(detector.grid(dt: 0.01, notes: fast)?.bpm == (weak == 0 ? 60 : 120))
    }
    print("PASS slow pulse, alternating accents and half-tempo ambiguity")
  }

  static func reject(_ t: [Double], _ p: [Float], _ o: [Float]) throws {
    do {
      _ = try MelodyPath.decode(times: t, notes: p, onsets: o)
      preconditionFailure("expected invalid input")
    } catch MelodyPath.Problem.invalidFrames {}
  }
  static func main() async throws {
    checkPulse()
    let p = [Float](repeating: 0, count: 176)
    var bad = p
    let t = [0.0, 0.01]
    for value: Float in [.nan, .infinity, -Float.infinity, -0.1, 1.1] {
      bad[9] = value
      try reject(t, bad, p)
      try reject(t, p, bad)
    }
    for invalid: [Double] in [
      [0, 0], [0.01, 0], [-0.01, 0], [0, .nan], [.infinity, 1], [0, 1e-15], [0, 1.1],
    ] {
      try reject(invalid, p, p)
    }
    try reject([], p, p)
    try reject(t, p, [])
    try reject(t, [], p)
    let quiet = try MelodyPath.decode(times: [], notes: [], onsets: [])
    precondition(quiet.isEmpty)
    let n = 26000
    let t1 = (0..<n).map { Double($0) * 256 / 22050 }
    let p1 = [Float](repeating: 0, count: n * 88)
    let silence = try MelodyPath.decode(times: t1, notes: p1, onsets: p1)
    precondition(silence.isEmpty)
    let task = Task.detached { try MelodyPath.decode(times: t1, notes: p1, onsets: p1) }
    task.cancel()
    do {
      _ = try await task.value
      preconditionFailure("cancellation failed")
    } catch is CancellationError {}
    for dt: Double in [0.01, 256 / 22050, 0.020] {
      let t = Array(stride(from: 0.0, to: 5.0, by: dt))
      for k in [43, 48, 55, 59, 64, 70, 76, 83] {
        var p = [Float](repeating: 0, count: t.count * 88)
        var o = p
        for i in t.indices where (0.32..<1.7).contains(t[i]) || (2.7..<3.4).contains(t[i]) {
          p[i * 88 + k - 21] = 0.75
        }
        let expected = [0.31, 0.95, 2.7]
        for time in expected {
          let idx = t.firstIndex(where: { $0 >= time })!
          o[idx * 88 + k - 21] = 0.94
        }
        let result = try MelodyPath.decode(times: t, notes: p, onsets: o)
        precondition(result.count == expected.count)
        for (note, time) in zip(result, expected) {
          precondition(note.key == k && abs(note.start - time) < dt + 0.0001)
          precondition(note.start > 2.0 || note.start + note.length < 2.0)
        }
      }
    }
    print(
      "PASS 20 invalid inputs, empty, five-minute silence, task cancellation and 24 repeated-note fixtures"
    )
  }
}
