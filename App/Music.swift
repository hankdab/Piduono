import Foundation

let pitchNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
func nameOf(_ k: Int) -> String { pitchNames[(k + 120) % 12] + String(k / 12 - 1) }
func isBlack(_ k: Int) -> Bool { [1, 3, 6, 8, 10].contains((k + 120) % 12) }
let naturals = (12...120).filter { !isBlack($0) }
func keys(from start: Int, count: Int) -> [Int] {
  Array(naturals.dropFirst(max(0, min(naturals.count - count, start))).prefix(count))
}
func fitKeys(_ notes: [Int], _ count: Int) -> Int? {
  guard let lo = notes.min(), let hi = notes.max() else { return 28 }
  let opts = (0...naturals.count - count).filter {
    naturals[$0] <= lo && naturals[$0 + count - 1] >= hi
  }
  if opts.contains(28) { return 28 }
  return opts.min { abs(naturals[$0] - lo) < abs(naturals[$1] - lo) }
}
struct Note: Codable, Equatable {
  var key: Int
  var beat: Double
  var length: Double
  var uncertain = false
  var source: Double? = nil
}
struct Song: Codable, Identifiable {
  var id = UUID()
  var title: String
  var tonic: Int
  var bpm: Double
  var notes: [Note]
  var beatsPerBar = 4
  var shift = 0
  var bars: Int {
    max(1, Int(ceil((notes.last.map { $0.beat + $0.length } ?? 0) / Double(beatsPerBar) - 0.00001)))
  }
  func bar(_ n: Note) -> Int { Int(n.beat) / beatsPerBar }
  var label: String { "1 = " + pitchNames[tonic] }
  var base: Int {
    // Put unmarked do near the register of the melody.
    let median = notes.map(\.key).sorted().dropFirst(notes.count / 2).first ?? 64
    return Int((Double(median - 5 - tonic) / 12).rounded()) * 12 + tonic
  }
  func numeral(_ n: Note) -> (String, Int) {
    let d = n.key - base
    let i = (d % 12 + 12) % 12
    return (["1", "♯1", "2", "♯2", "3", "4", "♯4", "5", "♯5", "6", "♯6", "7"][i], (d - i) / 12)
  }
  func whiteVersion() -> Song {
    guard tonic != 0 else { return self }
    var copy = self
    copy.id = UUID()
    copy.shift = tonic > 6 ? 12 - tonic : -tonic
    copy.tonic = 0
    copy.title += " · 白键优先"
    for i in copy.notes.indices { copy.notes[i].key += copy.shift }
    return copy
  }
  static func melody(_ title: String, _ tonic: Int, _ bpm: Double, _ bars: [[Int]]) -> Song {
    var ns: [Note] = []
    for (bar, pitches) in bars.enumerated() {
      let step = 4.0 / Double(pitches.count)
      for (index, p) in pitches.enumerated() where p != 0 {
        ns.append(Note(key: p, beat: Double(bar * 4) + Double(index) * step, length: step))
      }
    }
    return Song(title: title, tonic: tonic, bpm: bpm, notes: ns)
  }
  static let library: [Song] = [
    .melody(
      "溪边的风", 0, 80,
      [
        [60, 62, 64, 67], [69, 67], [64, 62, 60, 62], [60], [65, 64, 62, 60], [62, 67],
        [64, 65, 62, 64], [60],
      ]),
    .melody(
      "小星星", 0, 88,
      [
        [60, 60, 67, 67], [69, 69, 67, 0], [65, 65, 64, 64], [62, 62, 60, 0], [67, 67, 65, 65],
        [64, 64, 62, 0], [67, 67, 65, 65], [64, 64, 62, 0], [60, 60, 67, 67], [69, 69, 67, 0],
        [65, 65, 64, 64], [62, 62, 60, 0],
      ]),
    .melody(
      "晴天练习 · D 调", 2, 92,
      [
        [62, 64, 66, 69], [71, 69], [66, 64, 62, 64], [62], [67, 66, 64, 62], [64, 69],
        [66, 67, 64, 66], [62],
      ]),
    .melody(
      "月光踏步", 0, 64,
      [[60, 62, 64, 65, 67, 65, 64, 62], [60, 67], [69, 67, 65, 64, 62, 64, 62, 60], [60]]),
  ]
}

struct Strike {
  var key: Int
  var beat: Double
  var length: Double
}
struct ResultCard: Codable, Identifiable {
  var id = UUID()
  var title: String
  var message: String
  var values: [String]
  var retry: Int?
  var score: Int?
}
enum Judge {
  static func evaluate(_ song: Song, hits: [Strike], secondsPerBeat: Double, whole: Bool)
    -> ResultCard
  {
    let list = song.notes
    var good = 0
    var matched = 0
    var onTime = 0
    var extra = 0
    var pos = 0
    var misses = 0
    var bad: [Int: Int] = [:]
    var block = Set<Int>()
    var early: Int?
    var missAt = 0
    let valid = Set(list.filter { !$0.uncertain }.map(song.bar))
    for (i, n) in list.enumerated() {
      let prev = i > 0 ? n.beat - list[i - 1].beat : 1
      let next = i + 1 < list.count ? list[i + 1].beat - n.beat : 1
      let left = n.beat - min(prev, 1) / 2
      let right = n.beat + min(next, 1) / 2
      let bar = song.bar(n)
      while pos < hits.count && hits[pos].beat < left {
        extra += 1
        pos += 1
      }
      let first = pos
      while pos < hits.count && hits[pos].beat < right { pos += 1 }
      if n.uncertain {
        misses = 0
        continue
      }
      if pos == first {
        if misses == 0 { missAt = bar }
        misses += 1
        if misses >= 2 || pos == hits.count || hits[pos].beat - n.beat >= 1 { block.insert(missAt) }
        bad[bar, default: 0] += 2
        continue
      }
      misses = 0
      let group = hits[first..<pos].prefix {
        ($0.beat - hits[first].beat) * secondsPerBeat <= 0.030
      }
      let h = group.first(where: { $0.key == n.key }) ?? hits[first]
      extra += pos - first - 1
      matched += 1
      if h.key == n.key {
        good += 1
        if n.length >= 1.5 && h.length < n.length * 0.7 && early == nil { early = bar }
      } else {
        bad[bar, default: 0] += 2
      }
      if abs(h.beat - n.beat) <= min(0.25, min(prev, next) / 3) + 1e-8 {
        onTime += 1
      } else {
        bad[bar, default: 0] += 1
      }
    }
    extra += hits.count - pos
    let count = list.filter { !$0.uncertain }.count
    let a = Double(good) / Double(max(1, count + extra))
    let b = Double(onTime) / Double(max(1, matched))
    let c = Double(valid.count - block.count) / Double(max(1, valid.count))
    let complete = whole && matched > 0 && valid.count > 0 && list.count == count
    let percent = { (f: Double) in String(format: "%.1f%%", f * 100) }
    let spot = block.min() ?? bad.keys.sorted().max(by: { bad[$0]! < bad[$1]! }) ?? early
    var advice = spot.map { "从第 \(max(1,$0)) 小节开始，放慢速度连练两遍。" } ?? "这遍很连贯，可以试试换个音色回听。"
    if let early { advice += " 第 \(early+1) 小节长音松手偏早。" }
    if matched == 0 { advice = "本段没有匹配到落键，可以先听示范。" }
    if count < list.count { advice = "存疑音不参与评分，请先校对。" + advice }
    let details = "错 \(matched-good) · 漏 \(count-matched) · 多按 \(extra) · 卡顿 \(block.count) 小节"
    return ResultCard(
      title: complete ? "本次跟拍" : "片段记录", message: details + "\n" + advice,
      values: [
        count > 0 ? percent(a) : "—", matched > 0 ? percent(b) : "—",
        valid.isEmpty ? "—" : percent(c),
      ],
      retry: spot, score: complete ? Int((50 * a + 30 * b + 20 * c).rounded()) : nil)
  }
}
