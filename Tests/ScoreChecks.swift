// macOS command line: swiftc -O App/Music.swift Tests/ScoreChecks.swift -o /tmp/duo-score
// Run /tmp/duo-score. No audio devices, recordings or UI required.
import Foundation

@main
struct ScoreChecks {
  enum CheckError: Error { case failed(String) }
  static func expect(_ value: Bool, _ context: String) throws {
    guard value else { throw CheckError.failed(context) }
  }

  static func main() {
    do {
      try workedExample()
      try denseNotes()
      try nearSimultaneousTouches()
      try feedback()
      try transposition()
      try keyboard()
      print("PASS all scoring and keyboard checks")
    } catch {
      FileHandle.standardError.write(Data("Score check failed: \(error)\n".utf8))
      exit(1)
    }
  }

  static func evaluate(
    _ notes: [Note], _ hits: [Strike], full: Bool = true,
    seconds: Double = 0.75
  ) -> ResultCard {
    let song = Song(title: "测试", tonic: 0, bpm: 60 / seconds, notes: notes)
    return Judge.evaluate(song, hits: hits, secondsPerBeat: seconds, whole: full)
  }
  static func play(_ n: Note) -> Strike { Strike(key: n.key, beat: n.beat, length: n.length) }

  static func workedExample() throws {
    // 20 targets in 8 bars. 18 correct + 1 wrong + 1 missed. 1 extra.
    // Two of the 19 matched strikes are off the beat. Bar 6 has the gap.
    let beats: [Double] = [0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 16, 17, 20, 21, 24, 25, 28, 29]
    let notes = beats.enumerated().map { i, b in Note(key: 60 + i % 7, beat: b, length: 1) }
    var hits = notes.map(play)
    hits[1].beat += 0.35
    hits[7].beat -= 0.35
    hits[9].key += 1
    hits.remove(at: 14)
    hits.insert(Strike(key: 71, beat: 6.1, length: 0.1), at: 6)
    let result = evaluate(notes, hits)
    try expect(result.values == ["85.7%", "89.5%", "87.5%"], "three dimensions: \(result)")
    try expect(result.score == 87 && result.retry == 5, "weighted score and retry: \(result)")
    try expect(evaluate(notes, hits, full: false).score == nil, "excerpt must not earn a total")
    print("PASS 18/21, 17/19, 7/8 = 87 points; no total on excerpts")
  }

  static func denseNotes() throws {
    for step in [0.5, 0.25] {
      let notes = [60, 62, 64, 65].enumerated().map { i, key in
        Note(key: key, beat: Double(i) * step, length: step)
      }
      var hits = notes.map(play)
      hits.remove(at: 1)
      let r = evaluate(notes, hits)
      try expect(r.values == ["75.0%", "100.0%", "100.0%"], "gap shifted following notes: \(r)")
      hits[1].beat += step * 0.4
      let late = evaluate(notes, hits)
      try expect(
        late.values[0] == "75.0%" && late.values[1] == "66.7%",
        "tight timing window: \(late)")
    }
    let repeated = [Note(key: 60, beat: 0, length: 0.5), Note(key: 60, beat: 0.5, length: 0.5)]
    let held = [Strike(key: 60, beat: 0, length: 1)]
    try expect(evaluate(repeated, held).values[0] == "50.0%", "one hold is not a repeated note")
    print("PASS eighth- and sixteenth-note gaps, short timing windows, repeated key")
  }

  static func nearSimultaneousTouches() throws {
    let target = [Note(key: 64, beat: 1, length: 1)]
    for seconds in [0.5, 1.0] {
      let miss = Strike(key: 65, beat: 1, length: 0.1)
      let good = Strike(key: 64, beat: 1 + 0.020 / seconds, length: 0.8)
      let pair = evaluate(target, [miss, good], seconds: seconds)
      try expect(
        pair.values[0] == "50.0%" && pair.message.contains("多按 1"),
        "20 ms correct key should win, extra retained: \(pair)")
      let late = Strike(key: 64, beat: 1 + 0.040 / seconds, length: 0.8)
      try expect(
        evaluate(target, [miss, late], seconds: seconds).values[0] == "0.0%",
        "40 ms correction must not mask the initial wrong note")
    }
    print("PASS 20 ms vs 40 ms double strike, independent of tempo")
  }

  static func feedback() throws {
    let note = Note(key: 64, beat: 4, length: 2)
    let short = Strike(key: 64, beat: 4, length: 0.05)
    let report = evaluate([note], [short])
    try expect(
      report.score == 100 && report.message.contains("第 2 小节长音松手偏早"),
      "long-note feedback, no score penalty: \(report)")
    let later = Note(key: 62, beat: 12, length: 1)
    let rests = evaluate([note, later], [play(note), play(later)])
    try expect(rests.score == 100 && !rests.message.contains("松手偏早"), "rests counted as gaps")
    var unconfirmed = note
    unconfirmed.uncertain = true
    let pending = evaluate([unconfirmed, later], [short, play(later)])
    try expect(pending.score == nil && pending.values[0] == "100.0%", "unconfirmed notes counted")
    try expect(
      evaluate([note], []).score == nil && evaluate([], []).score == nil, "empty input scored")
    print("PASS early release hint, planned rests, uncertain notes and empty attempts")
  }

  static func transposition() throws {
    let source = Song.melody("D", 2, 80, [[62, 64, 66, 69]])
    let copy = source.whiteVersion()
    try expect(
      source.label == "1 = D" && source.numeral(source.notes[2]) == ("3", 0),
      "F sharp must equal 3 in D")
    try expect(
      source.notes.map(\.key) == [62, 64, 66, 69] && copy.notes.map(\.key) == [60, 62, 64, 67],
      "D to C without editing the original")
    try expect(copy.shift == -2 && source.id != copy.id && copy.tonic == 0, "wrong metadata")
    try expect(copy.notes.map(\.beat) == source.notes.map(\.beat), "shift changed timing")
    let g = Song.melody("G", 7, 120, [[67, 68, 69, 71]]).whiteVersion()
    try expect(
      g.shift == 5 && g.notes.map(\.key) == [72, 73, 74, 76],
      "nearest G to C must preserve accidentals")
    print("PASS original-key mapping, D down two, G up five and preserved chromatic notes")
  }

  static func keyboard() throws {
    try expect(keys(from: 28, count: 8) == [60, 62, 64, 65, 67, 69, 71, 72], "C4 to C5")
    let notes = [73, 78, 85]  // Starts and ends on black keys.
    try expect(fitKeys(notes, 8) == nil, "black edge cannot be left outside the visible span")
    guard let lower = fitKeys(notes, 10) else { throw CheckError.failed("ten-key fit") }
    let visible = keys(from: lower, count: 10)
    for k in notes {
      try expect(
        visible.contains(k - 1) && visible.contains(k + 1), "missing neighbour for \(nameOf(k))")
    }
    try expect(fitKeys([48, 84], 10) == nil, "too-wide phrase must be split")
    print("PASS 8- and 10-white-key ranges, black-key boundaries and too-wide phrase")
  }
}
