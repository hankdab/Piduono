#if DEBUG
  import Foundation

  /// Explicit, offline diagnostics only. Existing recordings are never read or modified.
  enum DuoProbe {
    @MainActor static func exercise() -> String {
      let a = Studio(transient: true)
      a.choose(Song.library[0])
      let count = a.song.notes.count
      a.down(60)
      a.pause()
      for n in a.song.notes {
        a.down(n.key)
        a.up(n.key)
      }
      let waitOK =
        a.report?.values.first == "100%" && a.takes.count == 1
        && a.takes[0].events.count == (count + 1) * 2
      a.sheet = nil
      a.setMode(.free)
      a.setPedal(true)
      a.go()
      a.down(60)
      a.down(64)
      a.down(67)
      a.up(60)
      a.up(64)
      a.up(67)
      a.setPedal(false)
      a.background()
      a.go()
      a.down(62)
      a.up(62)
      a.finish()
      let freeOK =
        a.takes.count == 2 && a.takes[0].events.first?.key == -1 && a.takes[0].events.count == 10
      let sample = a.takes.first?.events ?? []
      a.replay(sample)
      a.tick()
      a.stopReplay()
      let check = waitOK && freeOK && !a.previewing
      return (check ? "PASS" : "FAIL")
        + " 慢练 \(count) 音 \(a.takes.last?.report?.values.first ?? "-") / 踏板和弦录制 \(sample.count) 事件 / 回放启停"
    }

    static func run() async -> String {
      await Task.detached(priority: .utility) { inspect() }.value
    }

    private static func inspect() -> String {
      let fm = FileManager.default
      let folder = fm.temporaryDirectory.appendingPathComponent("DuoProbe-" + UUID().uuidString)
      do { try fm.createDirectory(at: folder, withIntermediateDirectories: false) } catch {
        return "FAIL 临时目录 " + describe(error)
      }
      defer { try? fm.removeItem(at: folder) }
      let keys = [60, 62, 64, 65, 67, 69, 71, 72]
      var events = [PlayEvent]()
      for (index, key) in keys.enumerated() {
        let time = 0.20 + Double(index) * 0.50
        events.append(PlayEvent(time: time, key: key, down: true, tone: .grand))
        events.append(PlayEvent(time: time + 0.2, key: key, down: false, tone: .grand))
      }
      var lines = [String]()
      for ext in ["wav", "m4a", "mid"] {
        let name = ext == "mid" ? "MIDI" : ext.uppercased()
        let url = folder.appendingPathComponent("scale." + ext)
        do {
          try PianoAudio.export(events, format: ext, to: url)
          let data = try Data(contentsOf: url)
          guard !data.isEmpty else {
            lines.append("FAIL \(name) 导出为空")
            continue
          }
          if ext == "mid" {
            // MIDI channel 0, Note On. Skip the file + track headers.
            let body = Array(data.dropFirst(22))
            let played = body.indices.compactMap { i -> Int? in
              guard i + 2 < body.count, body[i] == 0x90,
                body[i + 1] < 128, (1...127).contains(body[i + 2])
              else { return nil }
              return Int(body[i + 1])
            }
            let valid =
              data.starts(with: "MThd".utf8)
              && data.dropFirst(14).starts(with: "MTrk".utf8) && played == keys
            lines.append(
              "\(valid ? "PASS" : "FAIL") MIDI \(played.count)/\(keys.count) 音 · \(data.count) B")
          } else {
            let result = checkAudio(url, start: 0, duration: 5, expected: keys)
            lines.append("\(name) 导出 \(data.count) B · \(result)")
          }
        } catch { lines.append("FAIL \(name) 导出 " + describe(error)) }
      }
      // Tests/PitchChecks.swift --make plus a 160 kbps MP3 encode. The scale is
      // repeated in reverse with 750 ms silence at each end.
      if let url = Bundle.main.url(forResource: "duoprobe", withExtension: "mp3") {
        let result = checkAudio(
          url, start: 0.75, duration: 8, expected: keys + Array(keys.reversed()))
        lines.append("MP3 选段 · " + result)
      } else {
        lines.append("SKIP MP3 · 包内没有 duoprobe.mp3")
      }
      return lines.joined(separator: "\n")
    }

    private static func checkAudio(
      _ file: URL, start: Double, duration: Double,
      expected: [Int]
    ) -> String {
      do {
        let draft = try Transcriber.analyze(url: file, start: start, duration: duration)
        let heard = draft.notes.map(\.key)
        let ok = heard == expected
        let changes = ok ? "" : " 实际\(heard) 预期\(expected)"
        return
          "\(ok ? "PASS" : "FAIL") \(heard.count)/\(expected.count) 音 · \(Int(draft.bpm)) BPM\(changes)"
      } catch { return "FAIL 分析（预期 \(expected.count) 音）" + describe(error) }
    }

    private static func describe(_ error: Error) -> String {
      let ns = error as NSError
      return "\(ns.localizedDescription) [\(ns.domain) \(ns.code)]"
    }
  }
#endif
