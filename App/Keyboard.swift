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
  func makeUIView(context: Context) -> TouchSurface { TouchSurface() }
  func updateUIView(_ v: TouchSurface, context: Context) {
    if v.keys != studio.keysVisible {
      v.keys = studio.keysVisible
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
        Surface(studio: s)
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
      let ns = s.passage
      let notes = ns.filter {
        s.song.bar($0) == Int(max(s.offset, s.beat) / Double(s.song.beatsPerBar))
      }
      let dense = notes.count > 7
      let lines = geo.size.height < 112 ? 1 : 2
      let cols = dense || geo.size.width < 330 ? 1 : 2
      let current = s.target.map(s.song.bar) ?? s.beginBar
      let base = max(s.beginBar, (current / (cols * lines)) * cols * lines)
      VStack(spacing: 4) {
        ForEach(0..<lines, id: \.self) { line in
          HStack(spacing: 0) {
            ForEach(0..<cols, id: \.self) { col in
              let bar = base + line * cols + col
              if bar <= s.lastBar {
                measure(bar, ns).frame(maxWidth: .infinity, maxHeight: .infinity)
              } else {
                Color.clear
              }
            }
          }
        }
      }
    }
  }
  func measure(_ bar: Int, _ ns: [Note]) -> some View {
    let song = s.song
    let indexes = ns.indices.filter { song.bar(ns[$0]) == bar }
    let beats = Double(song.beatsPerBar)
    return GeometryReader { g in
      let unit = (g.size.width - 18) / beats
      let h = g.size.height
      let sz = max(11, min(29, min(h * 0.40, unit * (indexes.count > 8 ? 0.31 : 0.57))))
      ZStack(alignment: .leading) {
        HStack {
          Rectangle().fill(Color.fog.opacity(0.38)).frame(width: 1.3)
          Spacer()
          Rectangle().fill(Color.fog.opacity(0.38)).frame(width: 1.3)
        }.frame(height: h * 0.51)
        ForEach(indexes, id: \.self) { i in
          let n = ns[i]
          let num = song.numeral(n)
          let b = n.beat - Double(bar) * beats
          let cx = 9 + (b + min(1, n.length) / 2) * unit
          let current = i == s.index
          let soon = i == s.index + 1
          let span = min(sz * 1.24, max(10, unit * n.length - 2))
          ZStack {
            if current { RoundedRectangle(cornerRadius: 6).fill(Color.jade) }
            if soon || n.uncertain {
              RoundedRectangle(cornerRadius: 5).stroke(
                soon ? Color.honey : .orange,
                style: StrokeStyle(lineWidth: 1.35, dash: n.uncertain ? [2, 2] : []))
            }
            Text(num.0).font(.system(size: sz, weight: .semibold, design: .rounded)).lineLimit(1)
              .minimumScaleFactor(0.42)
              .foregroundStyle(
                current ? Color.sea : soon ? Color.honey : i < s.index ? Color.fog : .white)
            if num.1 != 0 {
              ForEach(0..<min(2, abs(num.1)), id: \.self) { j in
                Circle().fill(.white).frame(width: 3, height: 3).offset(
                  y: num.1 > 0 ? -sz * 0.83 - 4 * CGFloat(j) : sz * 0.83 + 7 + 4 * CGFloat(j))
              }
            }
            if n.length < 0.99 {
              Rectangle().fill(.white).frame(width: span, height: 1.25).offset(y: sz * 0.76)
            }
            if n.length < 0.49 {
              Rectangle().fill(.white).frame(width: span, height: 1.25).offset(y: sz * 0.76 + 3)
            }
          }.frame(width: span, height: sz * 1.29).position(x: cx, y: h * 0.48)
          ForEach(1..<max(1, Int(n.length)), id: \.self) { j in
            if b + Double(j) < beats {
              Capsule().fill(Color.fog).frame(width: sz * 0.7, height: 1.8).position(
                x: cx + CGFloat(j) * unit, y: h * 0.48)
            }
          }
        }
        if indexes.isEmpty {
          Text("0  −  −  −").foregroundStyle(Color.fog).frame(maxWidth: .infinity)
        }
      }.frame(width: g.size.width, height: h)
    }
  }
}
