import Foundation

enum PracticeDensity: String, CaseIterable {
  case sparse = "极简"
  case easy = "入门"
  case regular = "标准"
  case detail = "详细"

  var forBeginners: Bool { self == .sparse || self == .easy }

  var hint: String {
    switch self {
    case .sparse: return "只练轮廓，每两拍最多按一次，会省略旋律细节。"
    case .easy: return "保留原音区和切分节奏。相邻按键至少隔半拍，换区时可等你弹。"
    case .regular: return "保留快速乐句与反拍，只过滤短促的存疑音。"
    case .detail: return "保留识别细节，按十六分音符整理，方便逐音校对。"
    }
  }
}

extension Song {
  /// Choose a subset of the original attacks. In particular, do not move a
  /// syncopation to beat one, change octaves to fit a keyboard, or fill rests.
  func practiceVersion(_ level: PracticeDensity) -> Song {
    guard level != .detail, !notes.isEmpty else { return self }
    let spacing: Double
    switch level {
    case .sparse: spacing = beatsPerBar == 3 ? 3 : 2
    case .easy: spacing = 0.5
    case .regular: spacing = 0.25
    case .detail: return self
    }
    // Weighted interval scheduling avoids a greedy choice of one short
    // grace note that would displace both neighbouring melody notes.
    var best = [Double](repeating: 0, count: notes.count + 1)
    var parent = [Int](repeating: -1, count: notes.count)
    var available = 0
    for (i, n) in notes.enumerated() {
      while available < i && notes[available].beat + spacing <= n.beat + 1e-7 {
        available += 1
      }
      best[i + 1] = best[i]
      guard n.beat.isFinite, n.length.isFinite, n.length > 0 else { continue }
      let nearLeft = i > 0 && n.beat - notes[i - 1].beat <= 0.5
      let nearRight = i + 1 < notes.count && notes[i + 1].beat - n.beat <= 0.5
      // Short, unconfirmed chromatic slides can survive quantization. Leave
      // isolated attacks and repeated syllables at their actual timestamps.
      if n.uncertain && n.length <= 0.25 && nearLeft && nearRight {
        let previous = notes[i - 1], next = notes[i + 1]
        if previous.key == next.key && n.key != previous.key
          || (abs(n.key - previous.key) == 1 && abs(n.key - next.key) == 1)
        { continue }
      }
      if level.forBeginners, n.uncertain {
        let left = i > 0 && n.beat - notes[i - 1].beat - notes[i - 1].length <= 0.5
          ? notes[i - 1] : nil
        let right = i + 1 < notes.count && notes[i + 1].beat - n.beat - n.length <= 0.5
          ? notes[i + 1] : nil
        // Keep repeated syllables. Skip brief, weak attacks competing with
        // a clear neighbour, and isolated bass jumps inside a close phrase.
        if left?.key != n.key && right?.key != n.key {
          if n.length <= 0.5 && (left?.uncertain == false || right?.uncertain == false) {
            continue
          }
          if let left, let right, n.length <= 1, abs(left.key - right.key) <= 4,
            min(abs(n.key - left.key), abs(n.key - right.key)) >= 8 {
            continue
          }
        }
      }
      var value = 0.48 + min(n.length, 2) * 0.75
      if n.uncertain { value *= 0.62 }
      if n.beat == n.beat.rounded() { value += 0.08 }
      if i > 0 && i + 1 < notes.count {
        let a = n.key - notes[i - 1].key, b = n.key - notes[i + 1].key
        if (a > 0 && b > 0 || a < 0 && b < 0) && max(abs(a), abs(b)) <= 7 { value += 0.13 }
      }
      let total = best[available] + value
      if total > best[i + 1] + 1e-9 {
        best[i + 1] = total
        parent[i] = available
      }
    }
    var result = [Note]()
    var j = notes.count
    while j > 0 {
      j -= 1
      guard parent[j] >= 0 else { continue }
      result.append(notes[j])
      j = parent[j]
    }
    var copy = self
    copy.id = UUID()
    copy.beginnerArrangement = level.forBeginners
    copy.title += " · " + level.rawValue
    copy.notes = result.reversed()
    return copy
  }
}
