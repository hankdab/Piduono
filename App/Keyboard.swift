import SwiftUI
import UIKit

extension Color {
  static let sea = Color(red: 0.043, green: 0.109, blue: 0.122)
  static let jade = Color(red: 0.43, green: 0.92, blue: 0.75)
  static let honey = Color(red: 1, green: 0.79, blue: 0.42)
  static let fog = Color(red: 0.67, green: 0.77, blue: 0.74)
  static let panel = Color(red: 0.10, green: 0.184, blue: 0.196)
}

struct KeyGeometry {
  let whites: [Int]
  let size: CGSize
  var width: CGFloat { size.width / CGFloat(whites.count) }
  var blacks: [Int] { (whites.first!...whites.last!).filter(isBlack) }
  func rect(_ key: Int) -> CGRect {
    let black = isBlack(key)
    let i = CGFloat(whites.prefix { $0 < key }.count)
    let w = width * (black ? 0.56 : 1)
    return CGRect(
      x: i * width + (black ? -w / 2 : 1), y: 0, width: black ? w : w - 2,
      height: size.height * (black ? 0.57 : 1))
  }
  func pick(_ p: CGPoint) -> Int? {
    guard CGRect(origin: .zero, size: size).contains(p) else { return nil }
    for k in blacks where rect(k).insetBy(dx: 1, dy: 0).contains(p) { return k }
    return whites[min(whites.count - 1, Int(p.x / width))]
  }
}
private final class KeyTarget: UIAccessibilityElement {
  var play: (() -> Void)?
  override func accessibilityActivate() -> Bool {
    play?()
    return true
  }
}
private final class TouchSurface: UIView {
  var keys = [Int](), press: ((Int) -> Void)?, release: ((Int) -> Void)?
  var fingers = [ObjectIdentifier: Int]()
  override init(frame: CGRect) {
    super.init(frame: frame)
    isMultipleTouchEnabled = true
    backgroundColor = .clear
  }
  required init?(coder: NSCoder) { fatalError() }
  private var lastKeys = [Int]()
  private var lastSize = CGSize.zero
  override func layoutSubviews() {
    super.layoutSubviews()
    guard !keys.isEmpty, bounds.width > 0, lastKeys != keys || lastSize != bounds.size else {
      return
    }
    lastKeys = keys
    lastSize = bounds.size
    let geometry = KeyGeometry(whites: keys, size: bounds.size)
    accessibilityElements = (keys.first!...keys.last!).map { key -> KeyTarget in
      let a = KeyTarget(accessibilityContainer: self)
      a.accessibilityLabel = "琴键 " + nameOf(key)
      a.accessibilityTraits = .button
      var frame = geometry.rect(key)
      if !isBlack(key) {
        frame.origin.y = bounds.height * 0.60
        frame.size.height = bounds.height * 0.4
      }
      a.accessibilityFrameInContainerSpace = frame
      a.play = { [weak self] in
        self?.press?(key)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.release?(key) }
      }
      return a
    }
  }
  func lift(_ touch: UITouch) {
    if let k = fingers.removeValue(forKey: ObjectIdentifier(touch)), !fingers.values.contains(k) {
      release?(k)
    }
  }
  func update(_ touches: Set<UITouch>) {
    guard !keys.isEmpty else { return }
    let geometry = KeyGeometry(whites: keys, size: bounds.size)
    for finger in touches {
      let p = finger.location(in: self)
      let id = ObjectIdentifier(finger)
      if let k = fingers[id], geometry.rect(k).insetBy(dx: -3, dy: -4).contains(p) { continue }
      let new = geometry.pick(p)
      if new == fingers[id] { continue }
      lift(finger)
      if let key = new {
        let exists = fingers.values.contains(key)
        fingers[id] = key
        if !exists { press?(key) }
      }
    }
  }
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { update(touches) }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    touches.forEach(lift)
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    touches.forEach(lift)
  }
}
private struct Surface: UIViewRepresentable {
  let studio: Studio
  let visibleKeys: [Int]
  func makeUIView(context: Context) -> TouchSurface { TouchSurface() }
  func updateUIView(_ v: TouchSurface, context: Context) {
    if v.keys != visibleKeys {
      v.keys = visibleKeys
      v.setNeedsLayout()
    }
    v.press = studio.down
    v.release = studio.up
  }
}
struct PianoKeys: View {
  @ObservedObject var s: Studio
  @Environment(\.accessibilityReduceMotion) var reduced
  var body: some View {
    GeometryReader { g in
      let layout = KeyGeometry(whites: s.keysVisible, size: g.size)
      ZStack(alignment: .topLeading) {
        ForEach(layout.whites + layout.blacks, id: \.self) { k in
          let r = layout.rect(k)
          tile(k, r).frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
            .accessibilityHidden(true)
        }
        Surface(studio: s, visibleKeys: layout.whites)
      }
    }.accessibilityElement(children: .contain)
  }
  func tile(_ k: Int, _ r: CGRect) -> some View {
    let black = isBlack(k)
    let pressed = s.held.contains(k) || s.lit.contains(k)
    let guide = s.mode != .free
    let current = guide && s.target?.key == k
    let upcoming = guide && s.next?.key == k
    let base: Color = black ? Color(white: 0.12) : Color(red: 0.97, green: 0.96, blue: 0.92)
    let bg: Color =
      s.wrong == k
      ? .orange : pressed ? .jade : current ? (black ? Color.teal : Color.jade.opacity(0.96)) : base
    let ink: Color = black && !pressed ? .white : .sea
    let distance = (s.next?.beat ?? 1) - s.beat
    let pct = max(0, min(1, 1 - distance))
    let hold = max(
      0,
      min(
        1,
        ((s.target?.beat ?? 0) + (s.target?.length ?? 1) - s.beat) / max(0.1, s.target?.length ?? 1)
      ))
    return ZStack(alignment: .top) {
      RoundedRectangle(cornerRadius: 6).fill(black ? .black : bg.opacity(0.66))
      RoundedRectangle(cornerRadius: 5).fill(
        LinearGradient(colors: [bg.opacity(0.87), bg, bg], startPoint: .top, endPoint: .bottom)
      ).padding(.bottom, pressed ? 1 : 5)
      if upcoming && !current && s.mode == .beat && s.active && pct > 0 && !reduced {
        Capsule().fill(Color.honey).frame(
          width: max(4, r.width * 0.16), height: max(4, 0.18 * r.height)
        ).offset(y: CGFloat(pct) * r.height * 0.47)
      }
      if current && pressed {
        Capsule().fill(ink.opacity(0.75)).frame(
          width: 4, height: max(0, CGFloat(hold) * r.height * 0.5)
        ).offset(y: 0.1 * r.height)
      }
      VStack(spacing: 4) {
        Spacer()
        if s.wrong == k {
          Image(systemName: "xmark")
        } else if current {
          if pressed && hold < 0.14 {
            Image(systemName: "arrow.up")
          } else {
            Circle().fill(ink).frame(width: 9, height: 9)
          }
        } else if upcoming {
          Circle().stroke(
            black ? .honey : Color(red: 0.66, green: 0.38, blue: 0.03), lineWidth: 2.5
          ).frame(width: 11, height: 11)
        }
        if !black || current || upcoming {
          Text(nameOf(k)).font(.system(size: black ? 10 : 14, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.6)
        }
      }.padding(.bottom, r.height > 145 ? 18 : 9).foregroundStyle(ink)
    }.shadow(color: .black.opacity(black ? 0.38 : 0), radius: 2, y: 4)
  }
}

struct NumberedScore: View {
  @ObservedObject var s: Studio
  var body: some View {
    GeometryReader { geo in
      let song = s.song
      let lines = geo.size.height >= 122 ? 2 : 1
      let capacity = max(4, Int((geo.size.width - 32) / 26))
      let followingClock = s.demo || (s.mode == .beat && (s.active || s.paused))
      let target = s.target
      let requested = followingClock ? s.beat : (target?.beat ?? s.offset)
      // A slow-practice hold may cross a bar. Do not advance to the next
      // attack until the player actually lifts their finger.
      let heldBeat = min(s.beat, (target?.beat ?? 0) + (target?.length ?? 0) - 1e-6)
      let cursor = min(s.endBeat - 1e-6, max(s.offset, s.waitHeld ? heldBeat : requested))
      let rows = song.scoreRows(
        at: cursor, bars: s.beginBar...s.lastBar, capacity: capacity, lines: lines)
      let current = rows.first?.flatMap(\.cells).last { $0.beat <= cursor }
      let next = song.lowerBound(forBeat: cursor + 1e-7)
      ScoreStaff(rows: rows, current: current, next: next, lines: lines).equatable()
    }
  }
}

/// The display changes only at a note, rest or continuation boundary. Canvas
/// keeps the number of SwiftUI views independent of the length of the song.
private struct ScoreStaff: View, Equatable {
  let rows: [[ScoreMeasure]]
  let current: ScoreCell?
  let next: Int
  let lines: Int

  var body: some View {
    Canvas { context, size in
      let height = size.height / CGFloat(lines)
      guard height >= 12, size.width >= 48 else { return }
      for (i, row) in rows.enumerated() {
        let y = (CGFloat(i) + 0.5) * height
        let total = row.reduce(0) { $0 + $1.cells.count }
        let gutter = min(32, size.width * 0.1)
        let spacing = (size.width - gutter * CGFloat(row.count) - 4) / CGFloat(max(1, total))
        var x: CGFloat = 2
        for measure in row {
          let number = String(measure.bar + 1)
          let label = Text(number).font(.system(size: min(11, gutter / CGFloat(number.count))))
            .foregroundColor(.fog)
          context.draw(label, at: CGPoint(x: x + gutter / 2, y: y))
          x += gutter
          let rule = CGRect(x: x, y: y - height * 0.23, width: 1, height: height * 0.46)
          if !measure.fromPrevious { context.fill(Path(rule), with: .color(.fog.opacity(0.45))) }
          for cell in measure.cells {
            draw(cell, x: x + spacing / 2, y: y, width: spacing, height: height, in: &context)
            x += spacing
          }
          if !measure.toNext {
            context.fill(
              Path(rule.offsetBy(dx: x - rule.minX, dy: 0)), with: .color(.fog.opacity(0.45)))
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibleScore)
  }

  private var accessibleScore: String {
    rows.flatMap { $0 }.map { measure in
      let names = measure.cells.map { c in
        let text = c.index == nil ? "休止" : c.glyph == "−" ? "延音" : c.glyph
        let octave = c.octave == 0 ? "" : (c.octave > 0 ? "高" : "低") + String(abs(c.octave)) + "组"
        return (c == current ? "当前" : "") + (c.uncertain && c.glyph != "−" ? "存疑" : "") + octave + text
      }
      return "第 \(measure.bar + 1) 小节，" + names.joined(separator: "，")
    }.joined(separator: "。")
  }

  private func draw(
    _ cell: ScoreCell, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat,
    in ctx: inout GraphicsContext
  ) {
    let active = cell == current
    let upcoming = cell.index == next && cell.glyph != "−"
    let past = cell.beat < (current?.beat ?? 0)
    let ink: Color = active ? .sea : upcoming ? .honey : past || cell.index == nil ? .fog : .white
    let size = min(30, height * 0.36, width * (cell.glyph.count > 1 ? 0.59 : 0.76))
    let w = min(width - 3, size * 1.55)
    let box = CGRect(x: x - w / 2, y: y - size * 0.64, width: w, height: size * 1.28)
    let shape = Path(roundedRect: box, cornerRadius: min(6, size * 0.27))
    if active { ctx.fill(shape, with: .color(.jade)) }
    if upcoming { ctx.stroke(shape, with: .color(.honey), lineWidth: 1.5) }
    if cell.uncertain && cell.glyph != "−" {
      let mark = Text("?").font(.system(size: max(8, size * 0.48), weight: .bold))
        .foregroundColor(.orange)
      ctx.draw(mark, at: CGPoint(x: x + w * 0.35, y: y - size * 0.94))
    }
    let label = Text(cell.glyph).font(.system(size: size, weight: .semibold, design: .rounded))
      .foregroundColor(ink)
    ctx.draw(label, at: CGPoint(x: x, y: y))
    let strokes = cell.length < 0.49 ? 2 : cell.length < 0.99 ? 1 : 0
    for i in 0..<strokes {
      let line = CGRect(
        x: x - w * 0.38, y: y + size * (0.72 + 0.15 * CGFloat(i)),
        width: w * 0.76, height: 1.3)
      ctx.fill(Path(line), with: .color(.white))
    }
    let dot = max(1.8, size * 0.125)
    func point(_ cx: CGFloat, _ cy: CGFloat, _ color: Color) {
      let rect = CGRect(x: cx - dot / 2, y: cy - dot / 2, width: dot, height: dot)
      ctx.fill(Path(ellipseIn: rect), with: .color(color))
    }
    if abs(cell.length - 0.75) < 1e-6 { point(x + w * 0.39, y, ink) }
    for j in 0..<min(2, abs(cell.octave)) {
      let distance = size * (0.82 + 0.18 * CGFloat(j))
      point(
        x, cell.octave > 0 ? y - distance : y + distance + size * 0.15 * CGFloat(strokes), .white)
    }
  }
}
