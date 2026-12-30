import AppKit

enum MenuAgentState: Equatable {
  case idle, working, waiting, answered
}

// The live indicator during active text chat or voice calls. It is deliberately
// not a template image; only the idle emblem follows macOS menu-bar ink.
struct CallInk: Equatable {
  static let width: CGFloat = 40
  private static let violet = NSColor(srgbRed: 0.422, green: 0.335, blue: 0.948, alpha: 1)
  private static let light = NSGradient(
    starting: NSColor(srgbRed: 0.536, green: 0.412, blue: 1, alpha: 1), ending: violet)!
  var text = false
  var connected = false
  var muted = false
  var quiet = false
  var waiting = false
  var reading = false
  var input = 0
  var output = 0

  var hint: String {
    if text { return waiting ? "对话 · 等你确认" : "对话 · 正在处理" }
    guard connected else { return "同频 · 正在连接" }
    var parts = ["同频", muted ? "麦克风已静音" : "通话中"]
    if quiet { parts.append("只看字幕") }
    if waiting {
      parts.append("等你确认")
    } else if reading {
      parts.append("Agent 处理中")
    }
    return parts.joined(separator: " · ")
  }

  func draw(phase: CGFloat?) -> NSImage {
    NSImage(size: .init(width: Self.width, height: 23), flipped: true) { rect in
      let tile = NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5)
      Self.light.draw(in: tile, angle: 66)
      NSColor.white.withAlphaComponent(0.17).setStroke()
      let edge = NSBezierPath(
        roundedRect: rect.insetBy(dx: 0.4, dy: 0.4), xRadius: 5.1, yRadius: 5.1)
      edge.lineWidth = 0.8
      edge.stroke()
      let y = rect.midY
      let t = (phase ?? 0) * 2 * CGFloat.pi
      NSColor.white.set()
      if text {
        let bubble = NSBezierPath()
        bubble.lineWidth = 1.55
        bubble.lineJoinStyle = .round
        bubble.move(to: .init(x: 14, y: 19))
        bubble.line(to: .init(x: 14, y: 15.5))
        bubble.curve(
          to: .init(x: 14.8, y: 4.8), controlPoint1: .init(x: 9.1, y: 14.6),
          controlPoint2: .init(x: 9.2, y: 4.8))
        bubble.line(to: .init(x: 24.2, y: 4.8))
        bubble.curve(
          to: .init(x: 24.2, y: 16), controlPoint1: .init(x: 30.7, y: 4.8),
          controlPoint2: .init(x: 30.7, y: 16))
        bubble.line(to: .init(x: 18.7, y: 16))
        bubble.close()
        bubble.stroke()
        for i in 0...2 {
          let lift: CGFloat =
            phase == nil || waiting ? 0 : 1.8 * pow(max(0, cos(t * 2 - CGFloat(i) * 1.22)), 3)
          NSBezierPath(
            ovalIn: .init(x: 14.75 + CGFloat(i) * 4.15, y: 9.6 - lift, width: 2.1, height: 2.1)
          ).fill()
        }
        if waiting { Self.alert(at: 33.5, y: y) }
        return true
      }
      let center = waiting ? 16 : rect.midX
      if waiting {
        Self.alert(at: 33.5, y: y)
      }
      let wave = NSBezierPath()
      wave.lineWidth = 1.86
      wave.lineCapStyle = .round
      let left = phase == nil || muted ? 0 : CGFloat(input) / 10
      let right = phase == nil ? 0 : CGFloat(output) / 10
      for n in 0..<7 {
        let x = center + 3.08 * CGFloat(n - 3)
        let h: CGFloat
        if !connected {
          h = phase == nil ? 1 : 0.2 + 2.9 * pow(max(0, cos(t - CGFloat(n) * 0.86)), 2)
        } else {
          let power = n < 3 ? left : n > 3 ? right : max(left, right)
          let shoulder = n == 2 || n == 4
          let floor: CGFloat = n == 3 ? 2.35 : shoulder ? 4.95 : n == 0 || n == 6 ? 0.5 : 2.17
          let breathe = phase == nil || muted ? 0 : 0.64 * sin(t - CGFloat(n) * 0.95)
          let pulse = 0.76 + 0.24 * cos(t * 3 + CGFloat(n) * 1.92)
          h = min(7.55, max(0.14, floor + breathe + power * pulse * (shoulder ? 4.3 : 5.8)))
        }
        wave.move(to: NSPoint(x: x, y: y - h))
        wave.line(to: NSPoint(x: x, y: y + h))
      }
      wave.stroke()
      if muted {
        let slash = NSBezierPath()
        slash.lineCapStyle = .round
        slash.move(to: NSPoint(x: center - 8, y: y - 7.15))
        slash.line(to: NSPoint(x: center + 8, y: y + 7.15))
        Self.violet.setStroke()
        slash.lineWidth = 4.55
        slash.stroke()
        NSColor.white.setStroke()
        slash.lineWidth = 1.65
        slash.stroke()
      }
      if reading && !waiting {
        let dot = phase == nil ? center : center + 7.25 * sin(t)
        NSBezierPath(ovalIn: .init(x: dot - 1.15, y: y - 9.3, width: 2.3, height: 2.3)).fill()
      }
      return true
    }
  }

  private static func alert(at x: CGFloat, y: CGFloat) {
    NSBezierPath(
      roundedRect: .init(x: x - 1, y: y - 6.6, width: 2, height: 8.2), xRadius: 1, yRadius: 1
    ).fill()
    NSBezierPath(ovalIn: .init(x: x - 1.2, y: y + 3.6, width: 2.4, height: 2.4)).fill()
  }
}

struct MenuMark: Equatable {
  static let idleWidth: CGFloat = 23
  let ready: Bool
  let unread: Bool
  let updateReady: Bool

  func image() -> NSImage {
    let icon = NSImage(size: NSSize(width: Self.idleWidth, height: 18), flipped: true) { rect in
      guard let context = NSGraphicsContext.current?.cgContext else { return false }
      context.saveGState()
      context.translateBy(x: rect.midX, y: updateReady ? 10 : 9)
      context.rotate(by: ready ? -0.095 : 0)

      // A domed crown and two short, swept feathers on each cheek.
      let face = NSBezierPath()
      face.move(to: .init(x: -9, y: 0))
      face.curve(
        to: .init(x: 0, y: -7.45), controlPoint1: .init(x: -8.92, y: -4.64),
        controlPoint2: .init(x: -5.02, y: -7.45))
      face.curve(
        to: .init(x: 9, y: 0), controlPoint1: .init(x: 5.02, y: -7.45),
        controlPoint2: .init(x: 8.92, y: -4.64))
      face.line(to: .init(x: 10.56, y: 2.25))
      face.line(to: .init(x: 8.64, y: 2))
      face.line(to: .init(x: 9.78, y: 4.62))
      face.line(to: .init(x: 7.47, y: 4.02))
      face.curve(
        to: .init(x: -7.47, y: 4.02), controlPoint1: .init(x: 4.5, y: 8.58),
        controlPoint2: .init(x: -4.5, y: 8.58))
      face.line(to: .init(x: -9.78, y: 4.62))
      face.line(to: .init(x: -8.64, y: 2))
      face.line(to: .init(x: -10.56, y: 2.25))
      face.close()

      // Negative space keeps the eyes and bill legible in either menu-bar tint.
      face.windingRule = .evenOdd
      for x: CGFloat in [-4, 4] {
        if ready {
          face.appendOval(in: .init(x: x - 3.28, y: -3.52, width: 6.56, height: 6.56))
          face.appendOval(in: .init(x: x * 0.96 - 1.72, y: -2.08, width: 3.44, height: 3.44))
        } else {
          face.move(to: .init(x: x - 2.85, y: -1.27))
          face.curve(
            to: .init(x: x + 2.85, y: -1.27), controlPoint1: .init(x: x - 1.45, y: 0.32),
            controlPoint2: .init(x: x + 1.45, y: 0.32))
          face.curve(
            to: .init(x: x - 2.85, y: -1.27), controlPoint1: .init(x: x + 2.63, y: 2.85),
            controlPoint2: .init(x: x - 2.63, y: 2.85))
          face.close()
        }
      }
      face.move(to: .init(x: 0, y: 5.26))
      face.curve(
        to: .init(x: 0, y: 2.06), controlPoint1: .init(x: -0.9, y: 4.14),
        controlPoint2: .init(x: -2.21, y: 2.06))
      face.curve(
        to: .init(x: 0, y: 5.26), controlPoint1: .init(x: 2.21, y: 2.06),
        controlPoint2: .init(x: 0.9, y: 4.14))
      face.close()
      NSColor.black.withAlphaComponent(ready ? 1 : 0.64).setFill()
      face.fill()
      context.restoreGState()

      NSColor.black.setFill()
      if updateReady {
        let star = NSBezierPath()
        star.move(to: .init(x: 11.5, y: 0))
        for (x, y) in [
          (12.55, 2.0), (15.0, 2.9), (12.55, 3.8), (11.5, 6.02),
          (10.45, 3.8), (8.0, 2.9), (10.45, 2.0),
        ] {
          star.line(to: .init(x: x, y: y))
        }
        star.close()
        context.saveGState()
        context.setBlendMode(.clear)
        star.lineJoinStyle = .round
        star.lineWidth = 1.8
        star.stroke()
        context.restoreGState()
        star.fill()
      }
      if unread {
        NSBezierPath(ovalIn: .init(x: 19.02, y: 0.27, width: 3.72, height: 3.72)).fill()
      }
      return true
    }
    icon.isTemplate = true
    return icon
  }
}
