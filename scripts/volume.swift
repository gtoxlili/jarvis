import AppKit

// Finder measures icon positions from the content origin; its title bar
// takes up part of the window height. Keep the bottom 32 pt clear.
// Keep these centres and the 576 × 336 canvas in sync with volume.py.
let size = NSSize(width: 576, height: 336)
let silver = NSColor(srgbRed: 0.73, green: 0.87, blue: 1, alpha: 1)
let white = NSColor(srgbRed: 0.95, green: 0.982, blue: 1, alpha: 1)
let space = NSColor(srgbRed: 0.035, green: 0.081, blue: 0.139, alpha: 1)
let ice = NSColor(srgbRed: 0.48, green: 0.86, blue: 1, alpha: 1)
let violet = NSColor(srgbRed: 0.72, green: 0.69, blue: 1, alpha: 1)
let amber = NSColor(srgbRed: 1, green: 0.76, blue: 0.42, alpha: 1)
let artwork = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  .deletingLastPathComponent().appendingPathComponent("art/Jarvis.icon/Assets")
let portrait = try ["Plumage", "Gaze"].map { name in
  let data = try Data(contentsOf: artwork.appendingPathComponent("\(name).png"))
  guard let image = NSImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
  return image
}

func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { .init(x: x, y: size.height - y) }
func line(
  _ a: CGPoint, _ b: CGPoint, _ alpha: CGFloat, _ width: CGFloat = 0.67, _ color: NSColor = silver
) {
  let l = NSBezierPath()
  l.move(to: a)
  l.line(to: b)
  stroke(l, alpha, width, color)
}
func stroke(_ path: NSBezierPath, _ alpha: CGFloat, _ width: CGFloat, _ color: NSColor = silver) {
  color.withAlphaComponent(alpha).setStroke()
  path.lineWidth = width
  path.lineCapStyle = .round
  path.lineJoinStyle = .round
  path.stroke()
}
func dot(_ a: CGPoint, _ r: CGFloat, _ alpha: CGFloat, _ color: NSColor = white) {
  color.withAlphaComponent(alpha).setFill()
  NSBezierPath(ovalIn: .init(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r)).fill()
}
func glow(_ a: CGPoint, _ r: CGFloat, _ alpha: CGFloat, _ color: NSColor = silver) {
  NSGradient(starting: color.withAlphaComponent(alpha), ending: color.withAlphaComponent(0))!.draw(
    fromCenter: a, radius: 0, toCenter: a, radius: r, options: [])
}
func spark(_ a: CGPoint, _ r: CGFloat) {
  glow(a, r * 3.4, 0.16)
  glow(a, r * 1.6, 0.54)
  let star = NSBezierPath()
  for i in 0..<64 {
    let t = CGFloat(i) * CGFloat.pi / 32
    let x = cos(t)
    let y = sin(t)
    let point = CGPoint(x: a.x + r * x * x * x, y: a.y + r * y * y * y)
    if i == 0 { star.move(to: point) } else { star.line(to: point) }
  }
  white.setFill()
  star.fill()
  dot(a, 0.96, 0.94)
}
func label(
  _ s: String, _ x: CGFloat, _ y: CGFloat, _ pt: CGFloat, _ a: CGFloat = 1,
  weight: NSFont.Weight = .medium
) {
  let text = NSAttributedString(
    string: s,
    attributes: [
      .font: NSFont.systemFont(ofSize: pt, weight: weight),
      .foregroundColor: white.withAlphaComponent(a), .kern: 0.68,
    ])
  text.draw(at: p(x - text.size().width / 2, y + text.size().height / 2))
}

func port(_ x: CGFloat, _ tint: NSColor) {
  func polar(_ r: CGFloat, _ t: CGFloat) -> CGPoint { p(x + r * cos(t), 150 + r * sin(t)) }
  glow(p(x, 150), 99, 0.14, tint)
  for i in 0..<180 {
    let t = CGFloat(i) * CGFloat.pi / 90
    if sin(t) > 0.63 || (abs(sin(t)) < 0.29 && (x - 288) * cos(t) < 0) { continue }
    let length: CGFloat = i % 9 == 0 ? 6 : i % 3 == 0 ? 2.2 : 0.72
    line(polar(70, t), polar(70 + length, t), i % 3 == 0 ? 0.56 : 0.32, 0.67)
    line(polar(67, t), polar(67, t + 0.036), 0.7, 0.72, tint)
    if i % 2 == 0 { dot(polar(80, t), 0.5, 0.48) }
  }
  spark(polar(67, x < 288 ? -2.38 : -0.73), 4.4)

  // A quiet, middle-value strip behind the Finder filename.
  let glass = NSColor(srgbRed: 0.34, green: 0.438, blue: 0.533, alpha: 1)
  let rim = NSBezierPath()
  rim.move(to: p(x - 83, 224))
  for side: CGFloat in [1, -1] {
    rim.curve(
      to: p(x + side * 83, 224), controlPoint1: p(x - side * 54, 224 - side * 17),
      controlPoint2: p(x + side * 54, 224 - side * 17))
  }
  let fade = glass.withAlphaComponent(0)
  NSGradient(colors: [fade, glass, glass, glass, fade])!.draw(in: rim, angle: 0)
  NSGradient(starting: silver.withAlphaComponent(0.19), ending: white.withAlphaComponent(0))!
    .draw(in: rim, angle: -90)
  stroke(rim, 0.44, 0.6)
  for side: CGFloat in [-1, 1] {
    line(p(x + side * 54, 224), p(x + side * 69, 224), 0.37)
    spark(p(x + side * 65, 224), 2.48)
  }
}

// Both voices meet at the perch and taper into the ends of the arrow.
func waveArrow() {
  for side: CGFloat in [-1, 1] {
    let tint = side < 0 ? ice : violet
    for lane in 0...29 {
      let path = NSBezierPath()
      let phase = CGFloat(lane) * .pi / 29
      path.move(to: p(288, 150))
      for i in 1...124 {
        let t = CGFloat(i) / 124
        let pulse = sin(t * .pi) * sin(phase + 6.4 * t)
        let y = 150 + 11 * pulse + 3.5 * sin(phase * 2 + t * 12) * sin(t * .pi)
        path.line(to: p(288 + side * 72 * t, y))
      }
      stroke(path, lane % 9 == 0 ? 0.56 : 0.21, 0.5, tint)
    }
  }
  line(p(215, 150), p(361, 150), 0.14, 4, ice)
  line(p(215, 150), p(361, 150), 0.99, 1.42, white)
  let arrow = NSBezierPath()
  arrow.move(to: p(348.5, 140.5))
  arrow.line(to: p(362, 150))
  arrow.line(to: p(348.5, 159.5))
  stroke(arrow, 1, 2, white)
  spark(p(215, 150), 4)
  glow(p(361, 150), 15, 0.68, amber)
  spark(p(361, 150), 5)
}

// A feather tapers at the tip. Offset the two middle control points to
// send individual barbs out from a common shaft and back again.
func feather(
  _ root: CGPoint, _ a: CGPoint, _ b: CGPoint, _ tip: CGPoint,
  _ spread: CGPoint, _ tint: NSColor = silver
) {
  for k in -9...9 {
    let t = CGFloat(k) / 9
    let vane = NSBezierPath()
    vane.move(to: root)
    vane.curve(
      to: tip,
      controlPoint1: .init(x: a.x + spread.x * t, y: a.y + spread.y * t),
      controlPoint2: .init(x: b.x + spread.x * t, y: b.y + spread.y * t))
    let edge = abs(k) == 9
    stroke(vane, edge ? 0.76 : k == 0 ? 0.64 : 0.145, edge ? 0.68 : 0.45, tint)
  }
}

func guide() {
  glow(p(288, 114), 69, 0.11)
  for side: CGFloat in [-1, 1] {
    func wing(_ x: CGFloat, _ y: CGFloat) -> CGPoint { p(288 + side * x, y) }
    let tint = side < 0 ? ice : violet
    let primaries: [(CGFloat, CGFloat)] = [
      (62, 131), (68, 123), (73, 112), (75, 100), (74, 89), (70, 78), (64, 70),
    ]
    for (i, tip) in primaries.enumerated() {
      let u = CGFloat(i)
      feather(
        wing(11, 133 - u * 2.7), wing(27, 118 - 4.4 * u), wing(tip.0 - 12, 146 - 8 * u),
        wing(tip.0, tip.1), .init(x: side * 2.2, y: 4.7), tint)
    }
    for i in 0...4 {
      let u = CGFloat(i)
      feather(
        wing(16, 130 - 3 * u), wing(29, 123 - 6 * u), wing(38, 131 - 6 * u),
        wing(49 - u, 118 - 5.3 * u), .init(x: side * 2, y: 3.2))
    }
    spark(wing(64, 70), 3.1)
    for k in 0...2 {
      let x = CGFloat(k) * 6
      feather(
        wing(5, 140), wing(2 + x, 157), wing(3 + x, 172 - x),
        wing(3 + x, 182 - x * 0.78), .init(x: 3.4, y: 0))
    }
  }
  waveArrow()

  let chest = NSBezierPath(ovalIn: .init(x: 270, y: size.height - 149, width: 36, height: 42))
  NSGradient(starting: space, ending: NSColor(srgbRed: 0.25, green: 0.36, blue: 0.5, alpha: 1))!
    .draw(in: chest, angle: 38)
  stroke(chest, 0.85, 0.89)
  for row in 0..<3 {
    let n = 3 - row
    for k in -n...n {
      let x = 288 + CGFloat(k) * 4.5
      let y = 128 + CGFloat(row) * 5.3 - abs(CGFloat(k)) * 0.8
      feather(p(x - 3, y), p(x - 3, y + 3), p(x + 3, y + 7), p(x + 3, y), .init(x: 0, y: 1.68))
    }
  }
  for x: CGFloat in [278, 281, 284, 292, 295, 298] {
    line(p(x, 147.5), p(x - 0.5, 152.3), 1, 2.9, space)
    line(p(x, 147.5), p(x - 0.5, 152.3), 1, 1.65, amber)
  }
  // The same tilt, irises and reflected light as the app icon.
  let head = NSRect(x: 253, y: size.height - 145, width: 70, height: 70)
  for image in portrait {
    image.draw(in: head, from: .zero, operation: .sourceOver, fraction: 1)
  }
  spark(p(288, 79), 5.7)
}

func plate(_ scale: Int) -> NSBitmapImageRep {
  let b = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
    pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  let g = NSGraphicsContext(bitmapImageRep: b)!
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = g
  g.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  let field = NSRect(origin: .zero, size: size)
  NSGradient(colors: [space, NSColor(srgbRed: 0.057, green: 0.124, blue: 0.223, alpha: 1), space])!
    .draw(in: field, angle: 64)
  glow(p(36, 32), 259, 0.18, NSColor(srgbRed: 0.51, green: 0.72, blue: 1, alpha: 1))
  glow(p(537, 202), 227, 0.11, NSColor(srgbRed: 0.55, green: 0.66, blue: 1, alpha: 1))
  for i in 0..<449 {
    let x = 288 + 287.7 * sin(CGFloat(i) * 2.763)
    let y = 168 + 167.7 * cos(CGFloat(i) * 7.325)
    if (abs(x - 288) < 140 && (y < 64 || y > 260))
      || (abs(abs(x - 288) - 146) < 76 && y > 193 && y < 249)
    {
      continue
    }
    dot(p(x, y), i % 17 == 0 ? 0.99 : 0.48, i % 17 == 0 ? 0.75 : 0.32)
  }
  for i in 0..<29 {
    let phase = CGFloat(i) / 28
    let path = NSBezierPath()
    path.move(to: p(-3, 228 - 146 * phase))
    path.curve(
      to: p(579, 187 - 92 * phase), controlPoint1: p(149, 304 + 21 * phase),
      controlPoint2: p(359, 4 - 78 * phase))
    stroke(path, 0.048, 0.5)
  }
  port(142, ice)
  port(434, violet)
  guide()
  label("将 Jarvis 拖到「应用程序」", 288, 41, 16.8)
  let shortcutY: CGFloat = 267.5
  for (i, s) in ["⌃", "⌥", "J"].enumerated() {
    let x = CGFloat(i) * 29 + 190
    let key = NSBezierPath(
      roundedRect: .init(x: x - 12, y: size.height - shortcutY - 11.5, width: 24, height: 23),
      xRadius: 6, yRadius: 6)
    stroke(key, 0.46, 0.7)
    label(s, x, shortcutY, 13, 0.91)
  }
  label("随时呼出 Jarvis", 336, shortcutY, 13.2, 0.9, weight: .regular)
  for x: CGFloat in [105, 471] {
    line(p(x - 45, shortcutY), p(x + 45, shortcutY), 0.29)
    spark(p(x, shortcutY), 3.51)
  }
  g.flushGraphics()
  b.size = size
  return b
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let bytes = NSBitmapImageRep.representationOfImageReps(
  in: [plate(1), plate(2)], using: .tiff, properties: [:])!
try bytes.write(to: output)
