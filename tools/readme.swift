// Run swift tools/readme.swift from the repository root. Offscreen only.
import AppKit
import CoreText

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
CTFontManagerRegisterFontsForURL(
  root.appendingPathComponent("Resources/SketchFont.ttf") as CFURL, .process, nil)
let ink = NSColor(calibratedWhite: 0.23, alpha: 1)
let blue = NSColor(red: 0.23, green: 0.57, blue: 0.92, alpha: 1)
let paper = NSColor(red: 1, green: 0.989, blue: 0.968, alpha: 1)
let rule = ink.withAlphaComponent(0.23)

func label(
  _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ limit: CGFloat,
  sketch: Bool = false, color: NSColor = ink
) {
  let font =
    sketch
    ? NSFont(name: "ZCOOLKuaiLe-Regular", size: size)!
    : NSFont.systemFont(ofSize: size, weight: .medium)
  let run = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
  let bounds = run.size()
  precondition(bounds.width <= limit, "\(text) too wide: \(bounds.width)")
  run.draw(at: CGPoint(x: x - bounds.width / 2, y: y - bounds.height / 2))
}

func stroke(_ points: [(CGFloat, CGFloat)], _ color: NSColor = rule, _ width: CGFloat = 1) {
  let path = NSBezierPath()
  for (i, p) in points.enumerated() {
    let pt = CGPoint(x: p.0, y: p.1)
    if i == 0 { path.move(to: pt) } else { path.line(to: pt) }
  }
  path.lineWidth = width
  path.lineCapStyle = .round
  color.setStroke()
  path.stroke()
}

func illustration(_ i: Int, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat) {
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  let context = NSGraphicsContext.current!.cgContext
  context.translateBy(x: x, y: y)
  context.scaleBy(x: width / 200, y: width / 200)
  if i == 5 {
    let bar = NSBezierPath(
      roundedRect: NSRect(x: -98, y: -22, width: 196, height: 44), xRadius: 11, yRadius: 11)
    ink.withAlphaComponent(0.6).setStroke()
    bar.lineWidth = 1.6
    bar.stroke()
    for (j, name) in ["headphones", "message", "apple.logo", "wifi", "battery.75"].enumerated() {
      let icon = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
      let w = 19 * icon.size.width / icon.size.height
      icon.draw(in: NSRect(x: CGFloat(j - 2) * 37 - w / 2, y: -9, width: w, height: 19))
    }
    stroke([(36, 34), (20, 44), (-3, 48), (-26, 46), (-45, 36)], blue, 3)
    stroke([(-42, 47), (-45, 36), (-33, 35)], blue, 3)
    label("⌘", 0, -47, 25, 50)
    return
  }
  let name = [
    "Artwork", "Artwork", "Artwork", "WindowLayout", "SystemStatus", "", "NearbyTransferV2",
    "FileActionsV3",
  ][i]
  let image = NSBitmapImageRep(
    data: try! Data(contentsOf: root.appendingPathComponent("Resources/Card\(name).png")))!.cgImage!
  // Match the three atlas regions used by SketchIcons.
  let rect =
    i < 3
    ? CGRect(x: [70, 560, 1063][i], y: 137, width: 420, height: 386)
    : CGRect(x: 0, y: 0, width: image.width, height: image.height)
  let art = NSImage(cgImage: image.cropping(to: rect)!, size: rect.size)
  let w: CGFloat = i < 3 || i == 6 ? 163 : 196
  let h = w * rect.height / rect.width
  context.setBlendMode(.multiply)
  NSBezierPath(
    roundedRect: NSRect(x: -w / 2, y: -78, width: w, height: 156), xRadius: 12, yRadius: 12
  ).addClip()
  art.draw(in: NSRect(x: -w / 2, y: -h / 2, width: w, height: h))
}

func page(_ file: String, height: Int, width: Int = 1000, draw: (CGFloat) -> Void) throws {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  let ctx = NSGraphicsContext(bitmapImageRep: bitmap)!
  NSGraphicsContext.current = ctx
  ctx.imageInterpolation = .high
  ctx.cgContext.scaleBy(x: 2, y: 2)
  paper.setFill()
  NSRect(x: 0, y: 0, width: width, height: height).fill()
  draw(CGFloat(height))
  try bitmap.representation(using: .png, properties: [:])!.write(
    to: root.appendingPathComponent("assets/readme/\(file).png"))
}

// Replace wechat-group.jpg, then run swift tools/readme.swift --community.
// Keep the WeChat pixels at 1:1. Check the crop if the export layout changes.
func community() throws {
  let folder = root.appendingPathComponent("assets/readme")
  let source = try Data(contentsOf: folder.appendingPathComponent("wechat-group.jpg"))
  let original = NSBitmapImageRep(data: source)!.cgImage!
  let crop = CGRect(x: 40, y: 218, width: 280, height: 280)
  let code = original.cropping(to: crop)!
  let art = NSImage(contentsOf: folder.appendingPathComponent("community-art.png"))!
  let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])!
  func read(_ image: CGImage) -> String? {
    (detector.features(in: CIImage(cgImage: image)).first as? CIQRCodeFeature)?.messageString
  }
  guard let invite = read(original), read(code) == invite else { fatalError("Check QR crop") }
  for en in [false, true] {
    let name = en ? "community.en" : "community"
    try page(name, height: 170, width: 500) { _ in
      art.draw(in: NSRect(x: 13, y: 17, width: 136, height: 136),
               from: .zero, operation: .multiply, fraction: 1)
      label(en ? "Join the group" : "安静的产品交流群", 240, 105, 19, 182, sketch: true)
      stroke([(187, 90), (222, 92), (287, 90)], blue, 1.3)
      label(en ? "Scan with WeChat" : "微信扫码，来聊聊", 240, 72, 12, 180)
      let arrow = NSBezierPath()
      arrow.move(to: NSPoint(x: 274, y: 50))
      arrow.curve(to: NSPoint(x: 338, y: 72), controlPoint1: NSPoint(x: 293, y: 43),
                  controlPoint2: NSPoint(x: 324, y: 46))
      blue.setStroke()
      arrow.lineWidth = 1.6
      arrow.stroke()
      stroke([(325, 68), (338, 73), (338, 60)], blue, 1.6)
      let frame = NSBezierPath(roundedRect: NSRect(x: 344, y: 15, width: 140, height: 140),
                               xRadius: 7, yRadius: 7)
      frame.addClip()
      NSGraphicsContext.current!.imageInterpolation = .none
      NSGraphicsContext.current!.cgContext.draw(code, in: frame.bounds)
    }
    let data = try Data(contentsOf: folder.appendingPathComponent(name + ".png"))
    let card = NSBitmapImageRep(data: data)!.cgImage!
    precondition(read(card) == invite, "QR changed")
  }
}
if CommandLine.arguments.contains("--community") {
  try community()
  exit(0)
}


// Each half-row is its own link in GitHub Markdown.
func downloadTile(apple: Bool, preview: Bool, en: Bool) throws {
  let chip = apple ? "arm64" : "intel"
  let file = "download-" + chip + (preview ? "-preview" : "") + (en ? ".en" : "")
  let tint = apple ? blue : NSColor(red: 0.33, green: 0.68, blue: 0.44, alpha: 1)
  try page(file, height: 110, width: 490) { _ in
    let outline = ink.withAlphaComponent(0.77)
    // Pencil contacts and crosshatching on the two chip families.
    for i in 0..<4 {
      let x = CGFloat(42 + 12 * i)
      stroke([(x, 25), (x + 0.5, 18)], outline, 2)
      stroke([(x, 85), (x - 0.6, 92)], outline, 2)
      stroke([(30, x - 5), (23, x - 5.4)], outline, 2)
      stroke([(90, x - 5), (97, x - 4.4)], outline, 2)
    }
    let chipPath = NSBezierPath(roundedRect: NSRect(x: 30, y: 25, width: 60, height: 60), xRadius: 10, yRadius: 10)
    tint.withAlphaComponent(0.14).setFill()
    chipPath.fill()
    NSGraphicsContext.saveGraphicsState()
    chipPath.addClip()
    for i in 0..<51 {
      let x = CGFloat(i) * 2.3 - 22
      stroke([(x, 24), (x + 50 + sin(x) * 3, 85)], tint.withAlphaComponent(0.22), 1.1)
    }
    NSGraphicsContext.restoreGraphicsState()
    outline.setStroke()
    chipPath.lineWidth = 1.8
    chipPath.stroke()
    label(apple ? "M" : "intel", 60, 55, apple ? 34 : 19, 56, sketch: true)
    let title = apple ? (en ? "Apple silicon" : "Apple 芯片") : "Intel"
    let systems = preview ? (apple ? "11–13" : "10.15–13") : "14+"
    let edition = preview ? (en ? "Preview" : "兼容预览版") : (en ? "Stable" : "正式版")
    label(title, 244, 71, 29, 266, sketch: true)
    label("macOS " + systems + "  ·  " + edition, 244, 37, 20, 277)
    stroke([(425, 76), (426, 62), (425, 44)], blue, 3)
    stroke([(412, 56), (425, 43), (438, 57)], blue, 3)
    stroke([(405, 42), (406, 33), (425, 32), (445, 33), (446, 42)], outline, 2.2)
  }
}

for en in [false, true] {
  for apple in [true, false] {
    for preview in [false, true] { try downloadTile(apple: apple, preview: preview, en: en) }
  }
  let suffix = en ? ".en" : ""
  let names =
    en
    ? [
      "Capture & Record", "Window Switcher", "Prompt Library", "Window Layout",
      "Computer Status", "Menu Bar Organizer", "Nearby Transfer", "File Actions",
    ] : ["截图录屏", "窗口切换", "提示词库", "窗口布局", "电脑状态", "菜单栏收纳", "附近互传", "文件操作"]
  try page("01-cover" + suffix, height: 672) { h in
    label("macos-x", 500, h - 54, 76, 600, sketch: true)
    stroke(
      [(338, h - 95), (455, h - 90), (571, h - 91), (662, h - 96)], blue.withAlphaComponent(0.55), 3
    )
    label(
      en ? "Make everyday Mac tasks easier." : "让 Mac 上的常用操作，顺手一点。", 500, h - 121, 26, 850,
      sketch: true)
    for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
      c.withAlphaComponent(0.65).setFill()
      NSBezierPath(ovalIn: NSRect(x: 30 + i * 22, y: 546, width: 14, height: 14)).fill()
    }
    stroke([(28, 525), (972, 525)])
    for i in names.indices {
      let x = CGFloat(i % 4) * 241 + 138
      let y = CGFloat(419 - i / 4 * 218)
      illustration(i, x, y, 206)
      label(names[i], x, y - 105, en ? 21 : 25, 236, sketch: true)
    }
    stroke([(28, 53), (972, 53)])
    label(
      en
        ? "Download ↓     Check your macOS version and chip in  → About This Mac"
        : "下载 ↓     在  → 关于本机 查看系统版本和芯片", 500, 27, 18, 900)
  }
  let hints =
    en
    ? [
      [
        "F1  Capture   ·   ⌘T  Extract text", "F3  Pin   ·   ⇧F3  Hide or show",
        "F4  Shelf   ·   ⌃⇧T  Record / stop",
      ],
      ["Hold ⌘ and tap Tab", "Choose a window", "Release ⌘ to switch"],
      ["Double-tap Right Option", "Search your prompts", "Press Return to copy"],
      ["Drag a window to an edge", "or press ⌥⌘ + an arrow key", "to fill half the screen"],
      ["CPU, memory and network", "Disk space and temperatures", "Readings vary by Mac"],
      [
        "⌘-drag icons left of the apple", "Hover over the apple to reveal",
        "Keep icons on the right visible",
      ],
      ["Click the apple, pick a Mac", "Once approved, drop a file", "or press ⌘V to send"],
      ["Select a file in Finder", "Double-tap Left Command", "Convert or compress a copy"],
    ]
    : [
      ["F1 截图   ·   ⌘T 提取文字", "F3 贴图   ·   ⇧F3 显隐", "F4 晾衣杆   ·   ⌃⇧T 录屏 / 停止"],
      ["按住 ⌘，轻按 Tab", "选中窗口", "松开 ⌘ 切换"],
      ["双击右侧 Option", "搜索提示词", "按回车复制"],
      ["拖动窗口到屏幕边缘", "或按 ⌥⌘ + 方向键", "让窗口占据半屏"],
      ["查看 CPU、内存和网速", "硬盘空间与部件温度", "温度项因机型而异"],
      ["按住 ⌘ 拖到苹果左侧收纳", "悬停苹果展开", "右侧图标常驻"],
      ["单击本应用的苹果图标", "选好 Mac，对方同意后拖入文件", "或按 ⌘V 发送"],
      ["在 Finder 选中一个文件", "双击左侧 Command", "转换或压缩，原目录生成副本"],
    ]
  try page("02-features" + suffix, height: 986) { h in
    label(en ? "Quick start" : "快速上手", 500, h - 46, 38, 600, sketch: true)
    stroke([(416, h - 74), (484, h - 70), (582, h - 73)], blue, 2)
    stroke([(500, 70), (500, h - 110)])
    for i in names.indices {
      let x = CGFloat(i % 2) * 496 + 104
      let y = h - 192 - CGFloat(i / 2) * 212
      if i % 2 == 0 && i > 0 { stroke([(28, y + 106), (972, y + 106)]) }
      illustration(i, x, y, 165)
      label(names[i], x + 217, y + 53, 27, 304, sketch: true)
      for (j, line) in hints[i].enumerated() {
        label(line, x + 217, y + 12 - CGFloat(j) * 30, 19, 316)
      }
    }
    label(
      en ? "Default shortcuts   ·   Enable each feature independently" : "图示为默认快捷键   ·   各功能可独立开关",
      500, 34, 17, 930)
  }
}
