import Foundation

@main
struct LongScoreChecks {
  static func main() throws {
    let held = Song(title: "延音与留白", tonic: 0, bpm: 90, notes: [
      Note(key: 60, beat: 3.5, length: 5.25, uncertain: true),
      Note(key: 62, beat: 9.5, length: 0.25),
      Note(key: 64, beat: 16, length: 1),
    ])
    let start = held.scoreCells(in: 0)
    precondition(start.dropLast().allSatisfy { $0.glyph == "0" && $0.index == nil })
    precondition(start.last?.length == 0.5 && start.last?.glyph == "1")
    let carry = held.scoreCells(in: 1)
    precondition(carry.count == 4 && carry.allSatisfy {
      $0.glyph == "−" && $0.uncertain && $0.index == 0
    })
    let ending = held.scoreCells(in: 2)
    precondition(ending.map(\.glyph) == ["−", "0", "2", "0", "0", "0"])
    precondition(ending.map(\.length) == [0.75, 0.75, 0.25, 1, 1, 0.25])
    precondition(held.scoreCells(in: 3).allSatisfy { $0.index == nil })
    precondition(held.lowerBound(forBeat: 9.5) == 1 && held.lowerBound(forBeat: 9.6) == 2)
    precondition(held.lowerBound(forBeat: 17) == 3)

    // No derived register data may leak into or invalidate previously saved songs.
    let data = try JSONEncoder().encode(held)
    let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    precondition((json?["notes"] as? [[String: Any]])?.count == held.notes.count)
    var copy = try JSONDecoder().decode(Song.self, from: data)
    precondition(copy.notes == held.notes && copy.base == held.base)
    copy.notes = [Note(key: 84, beat: 0, length: 1)]
    precondition(copy.base == 84 && held.base == 60)
    copy.notes[0].key = 48
    precondition(copy.base == 48)

    let notes = (0..<16_000).map {
      Note(key: 60 + $0 % 12, beat: Double($0) / 4, length: 0.25, uncertain: $0 % 7 == 0)
    }
    let dense = Song(title: "密集小节", tonic: 0, bpm: 136, notes: notes)
    for capacity in [8, 10, 13, 16, 35] {
      for i in (991 * 16)..<notes.count {
        let beat = notes[i].beat
        let rows = dense.scoreRows(at: beat, bars: 991...999, capacity: capacity, lines: 2)
        precondition((1...2).contains(rows.count))
        let visible = rows[0].flatMap(\.cells)
        precondition(visible.count <= capacity)
        let current = visible.last { $0.beat <= beat }
        precondition(current?.index == i && current?.uncertain == notes[i].uncertain)
        precondition(rows.flatMap { $0 }.allSatisfy { (991...999).contains($0.bar) })
      }
    }
    print("PASS long-score indexing, carry, rests, uncertainty, dense row following and Codable")
  }
}
