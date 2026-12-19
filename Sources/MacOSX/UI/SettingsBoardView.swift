import MacOSXCore
import AppKit

enum SettingsPresentation {
    static var usesNativeControls: Bool {
        if #available(macOS 11, *) { return false }
        return true
    }
}

@MainActor protocol SettingsShortcutHost: AnyObject {
    func installSettingsShortcut(_ control: NSView)
}

/// Native settings controls with bounded, shared artwork. Images explain the action;
/// the button state and saved values remain native and accessible.
@MainActor final class IllustratedSettingChoice: MinimalButton {
    private static var images: [String: NSImage] = [:]
    static func artwork(_ name: String) -> NSImage? {
        if images[name] == nil, let url=AppLanguage.resource(name,extension:"png") { images[name]=NSImage(contentsOf:url) }
        return images[name]
    }
    private let asset: String
    private let slice: CGRect
    var pinGlow: Bool?
    var promptList: Bool?
    var hasCompanionGuide = false
    var backdropOnly = false
    var checkOnly = false
    init(title: String, asset: String, slice: CGRect, target: AnyObject?, action: Selector?) {
        self.asset = asset; self.slice = slice
        super.init(frame: .zero)
        self.title=title; self.target=target; self.action=action; self.style = .quiet
        setButtonType(.radio); setAccessibilityLabel(title)
        _ = Self.artwork(asset)
    }
    // Illustration cards select on press across their entire rectangle, including
    // blank padding; they do not delegate tracking to a small native radio cell.
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { isEnabled }
    override func mouseDown(with event:NSEvent) {
        guard isEnabled, bounds.contains(convert(event.locationInWindow,from:nil)) else { return }
        window?.makeFirstResponder(self)
        guard state != .on else { return }
        state = .on; needsDisplay=true
        if let action { NSApp.sendAction(action,to:target,from:self) }
    }
    /// Compare the same picture on the same neutral surface; only the edge changes.
    private func drawOutlineChoice(_ glow:Bool) {
        let box=bounds.insetBy(dx:1,dy:1)
        SketchPalette.paper.setFill(); box.fill()
        let card=SketchPencil.outline(in:box.insetBy(dx:1,dy:1),radius:8)
        SketchPencil.stroke(card,color:state == .on ? SketchPalette.blue : SketchPalette.line,width:state == .on ? 1.7 : 0.7)
        let well=CGRect(x:7,y:8,width:bounds.width-14,height:bounds.height-35)
        NSColor(calibratedWhite:0.43,alpha:1).setFill()
        NSBezierPath(roundedRect:well,xRadius:6,yRadius:6).fill()
        let available=well.insetBy(dx:12,dy:10)
        let pictureHeight=min(available.height,available.width/1.5)
        let pictureWidth=pictureHeight*1.5
        let picture=CGRect(x:available.midX-pictureWidth/2,y:available.midY-pictureHeight/2,width:pictureWidth,height:pictureHeight)
        if glow {
            NSGraphicsContext.saveGraphicsState()
            let shadow=NSShadow(); shadow.shadowColor = .white; shadow.shadowBlurRadius=9; shadow.shadowOffset = .zero; shadow.set()
            NSColor.white.setFill(); NSBezierPath(roundedRect:picture.insetBy(dx:-4,dy:-4),xRadius:3,yRadius:3).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        if let image=Self.artwork("SettingsCaptureBoard") {
            // First landscape from the original 1774×887 board, in NSImage coordinates.
            image.draw(in:picture,from:CGRect(x:695,y:332,width:126,height:84),operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
        }
        let text=glow ? AppLanguage.text("白光边缘") : AppLanguage.text("无边缘")
        let attributes:[NSAttributedString.Key:Any]=[.font:SketchPalette.heading(12),.foregroundColor:SketchPalette.ink]
        let size=(text as NSString).size(withAttributes:attributes)
        (text as NSString).draw(at:CGPoint(x:(bounds.width-size.width)/2,y:bounds.height-22),withAttributes:attributes)
        if state == .on {
            let dot=CGRect(x:bounds.width-20,y:2,width:18,height:18)
            SketchPalette.blue.setFill(); NSBezierPath(ovalIn:dot).fill()
            let tick=NSBezierPath(); tick.move(to:CGPoint(x:dot.minX+4,y:dot.midY)); tick.line(to:CGPoint(x:dot.minX+7,y:dot.midY+3)); tick.line(to:CGPoint(x:dot.maxX-3,y:dot.minY+4))
            NSColor.white.setStroke(); tick.lineWidth=1.5; tick.stroke()
        }
        if window?.firstResponder === self { SketchPencil.stroke(card,color:SketchPalette.yellow,width:2) }
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize { NSSize(width: 190, height: 156) }
    var titleGeometry: CGRect {
        let size = (title as NSString).size(withAttributes: [.font: SketchPalette.heading(15)])
        return bounds.height < 70 ? CGRect(x:42,y:(bounds.height-size.height)/2,width:max(0,bounds.width-48),height:size.height)
            : CGRect(x:12,y:10,width:max(0,bounds.width-24),height:size.height)
    }
    var selectionMarkGeometry: CGRect {
        CGRect(x:bounds.width-25,y:bounds.height < 70 ? bounds.height-14 : 15,width:11,height:9)
    }
    override func draw(_ dirtyRect: NSRect) {
        if let glow=pinGlow { drawOutlineChoice(glow); return }
        if backdropOnly {
            if state == .on {
                if !checkOnly { SketchPencil.stroke(SketchPencil.outline(in:bounds.insetBy(dx:2,dy:2),radius:10),color:SketchPalette.yellow,width:1.8) }
                let dot=CGRect(x:bounds.width-18,y:2,width:16,height:16)
                (checkOnly ? SketchPalette.blue : SketchPalette.yellow).setFill(); NSBezierPath(ovalIn:dot).fill()
                let tick=NSBezierPath(); tick.move(to:CGPoint(x:dot.minX+4,y:dot.midY)); tick.line(to:CGPoint(x:dot.minX+7,y:dot.midY+3)); tick.line(to:CGPoint(x:dot.maxX-3,y:dot.minY+4))
                NSColor.white.setStroke(); tick.lineWidth=1.4; tick.stroke()
            }
            if window?.firstResponder === self { SketchPencil.stroke(SketchPencil.outline(in:bounds.insetBy(dx:1,dy:1),radius:8),color:SketchPalette.yellow,width:1.4) }
            return
        }
        let box = bounds.insetBy(dx: 3, dy: 3)
        SketchPalette.paper.setFill(); NSBezierPath(roundedRect: box, xRadius: 16, yRadius: 16).fill()
        let border = SketchPencil.outline(in:box,radius:16)
        (state == .on ? SketchPalette.yellow : SketchPalette.muted.withAlphaComponent(0.3)).setStroke()
        SketchPencil.stroke(border, color: state == .on ? SketchPalette.yellow : SketchPalette.muted.withAlphaComponent(0.3), width: state == .on ? 1.8 : 0.85)
        if let list=promptList {
            let center=NSPoint(x:22,y:bounds.height/2)
            SketchPalette.purple.withAlphaComponent(0.25).setFill()
            SketchPalette.ink.setStroke()
            if list {
                for row in -1...1 {
                    let rect=CGRect(x:9,y:center.y+CGFloat(row)*8-2,width:26,height:5)
                    let path=NSBezierPath(roundedRect:rect,xRadius:2,yRadius:2); path.fill(); path.lineWidth=0.7; path.stroke()
                }
            } else {
                for index in 0..<8 {
                    let angle=CGFloat(index)*CGFloat.pi/4
                    let rect=CGRect(x:center.x+cos(angle)*12-3,y:center.y+sin(angle)*12-3,width:6,height:6)
                    let path=NSBezierPath(roundedRect:rect,xRadius:2,yRadius:2); path.fill(); path.lineWidth=0.6; path.stroke()
                }
            }
        } else if let image = Self.images[asset] {
            let source = CGRect(x: slice.minX * image.size.width, y: slice.minY * image.size.height,
                                width: slice.width * image.size.width, height: slice.height * image.size.height)
            let box = bounds.height < 70 ? CGRect(x:6,y:8,width:32,height:bounds.height-16) : CGRect(x:12,y:36,width:bounds.width-24,height:bounds.height-48)
            let scale = min(max(0, box.width) / max(1, source.width), max(0, box.height) / max(1, source.height))
            let size = CGSize(width: source.width * scale, height: source.height * scale)
            let center = box.midX - (hasCompanionGuide ? 54 : 0)
            let picture = CGRect(x: center-size.width/2, y: box.midY-size.height/2, width: size.width, height: size.height)
            image.draw(in: picture,
                       from: source, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: SketchPalette.heading(15), .foregroundColor: SketchPalette.ink]
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = bounds.height < 70 ? .left : .center; paragraph.lineBreakMode = .byTruncatingTail
        var boundedAttributes = attributes; boundedAttributes[.paragraphStyle] = paragraph
        (title as NSString).draw(in:titleGeometry,withAttributes:boundedAttributes)
        if state == .on {
            let mark=selectionMarkGeometry
            let check = NSBezierPath(); check.move(to: NSPoint(x:mark.minX,y:mark.minY+5))
            check.line(to:NSPoint(x:mark.minX+4,y:mark.maxY)); check.line(to:NSPoint(x:mark.maxX,y:mark.minY))
            SketchPalette.ink.setStroke(); check.lineWidth = 1.8; check.stroke()
        }
        if window?.firstResponder === self { NSFocusRingPlacement.only.set(); border.stroke() }
    }
}

/// Keep shortcut names and their editable keycaps inside the corresponding
/// feature column. Spatial grouping is the association; no decorative arrows.
@MainActor final class ShortcutSettingsRow: NSView {
    let control: NSView
    override var isFlipped: Bool { true }
    init(_ control: NSView) {
        self.control = control
        super.init(frame: .zero)
        addSubview(control)
    }
    required init?(coder: NSCoder) { nil }
    override var intrinsicContentSize: NSSize {
        NSSize(width: max(220, control.fittingSize.width), height: max(42, control.fittingSize.height))
    }
    override func layout() {
        super.layout()
        control.frame = control is NSTextField ? CGRect(x:0,y:(bounds.height-24)/2,width:bounds.width,height:24) : bounds
    }
}

/// The wordless artwork is shared by the two localizations. These illustrations
/// describe actions in the editor and on a pin, not additional shortcut controls.
@MainActor final class CaptureActionGuide: NSView {
    enum Action: Int { case scroll, qr }
    let action: Action
    let caption: NSTextField
    private let sheet = IllustratedSettingChoice.artwork("GuideCaptureActions")
    override var isFlipped: Bool { true }

    init(_ action: Action) {
        self.action = action
        let title = action == .scroll ? AppLanguage.text("滚动长截图") : AppLanguage.text("右键识别二维码")
        let help = action == .scroll
            ? AppLanguage.text("框选后点工具栏的向下箭头，在选区内缓慢向下滚动。")
            : AppLanguage.text("右键点击贴图，选择“识别二维码”，再点复制。")
        caption = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        identifier = .init(action == .scroll ? "capture-scroll-guide" : "capture-qr-guide")
        caption.font = .systemFont(ofSize: 11)
        caption.alignment = .center
        caption.textColor = SketchPalette.ink
        caption.setAccessibilityElement(false)
        addSubview(caption)
        toolTip = help
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(title)
        setAccessibilityHelp(help)
    }
    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        caption.frame = CGRect(x: 0, y: bounds.height - 16, width: bounds.width, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let sheet else { return }
        let half = sheet.size.width / 2
        let source = CGRect(x: CGFloat(action.rawValue) * half, y: 0, width: half, height: sheet.size.height)
        let side = min(68, bounds.width, max(0, bounds.height - 15))
        let box = CGRect(x: bounds.midX - side / 2, y: bounds.height - 15 - side, width: side, height: side)
        sheet.draw(in: box, from: source, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high])
    }
}

/// Read-only keycaps and pencil diagrams, kept in the pin column rather than a second help page.
@MainActor final class CapturePinShortcutGuide: NSView {
    let context = NSTextField(labelWithString:AppLanguage.text("非编辑时"))
    let captions = [AppLanguage.text("左转 90°"),AppLanguage.text("右转 90°"),AppLanguage.text("左右镜像"),AppLanguage.text("上下镜像")].map { NSTextField(labelWithString:$0) }
    let keys = (1...4).map { NSTextField(labelWithString:String($0)) }
    var usesBackdrop = false
    override var isFlipped: Bool { true }
    init() {
        super.init(frame:.zero)
        identifier = .init("capture-pin-shortcut-guide")
        context.font = .systemFont(ofSize:11); context.textColor=SketchPalette.muted; context.alignment = .center
        addSubview(context)
        for label in captions+keys {
            label.font = .systemFont(ofSize:11); label.textColor=SketchPalette.ink; label.alignment = .center
            addSubview(label)
        }
        for key in keys { key.font = .monospacedDigitSystemFont(ofSize:12,weight:.medium) }
        setAccessibilityElement(true); setAccessibilityRole(.image)
        setAccessibilityLabel(AppLanguage.text("非编辑时：1 左转 90° · 2 右转 90° · 3 左右镜像 · 4 上下镜像"))
    }
    required init?(coder:NSCoder) { nil }
    var contentTop:CGFloat { max(0,(bounds.height-88)/2) }
    // Compress the gaps, keeping the diagrams, type and keycaps at their native size.
    private var spacingScale: CGFloat { min(1, max(0, (bounds.height - 15) / 73)) }
    func iconRect(_ index:Int)->CGRect {
        CGRect(x:CGFloat(index)*bounds.width/4+(bounds.width/4-40)/2,y:contentTop+floor(18 * spacingScale),width:40,height:30)
    }
    override func layout() {
        super.layout()
        context.frame=CGRect(x:0,y:contentTop,width:bounds.width,height:15)
        for index in 0..<4 {
            let center=(CGFloat(index)+0.5)*bounds.width/4
            keys[index].frame=CGRect(x:center-10,y:contentTop+floor(51 * spacingScale),width:20,height:18)
            captions[index].frame=CGRect(x:CGFloat(index)*bounds.width/4,y:contentTop+floor(73 * spacingScale),width:bounds.width/4,height:15)
        }
    }
    private func line(_ points:[CGPoint],color:NSColor? = nil,width:CGFloat = 1.3) {
        let path=NSBezierPath();guard let first=points.first else { return };path.move(to:first)
        for point in points.dropFirst() { path.line(to:point) }
        SketchPencil.stroke(path,color:color ?? SketchPalette.blue,width:width)
    }
    private func triangle(_ points:[CGPoint],color:NSColor) {
        let path=NSBezierPath();path.move(to:points[0]);for p in points.dropFirst() { path.line(to:p) };path.close()
        SketchPalette.fill(path,color:color.withAlphaComponent(0.48));SketchPencil.stroke(path,color:SketchPalette.line,width:0.8)
    }
    static func drawPaper(in rect:CGRect) {
        guard let image=IllustratedSettingChoice.artwork("SettingsCaptureBoard") else { SketchPalette.paper.setFill();rect.fill();return }
        image.draw(in:rect,from:CGRect(x:0,y:image.size.height-80,width:80,height:80),operation:.copy,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
    }
    override func draw(_ dirtyRect:NSRect) {
        // The old decorative sticky note is replaced in place with useful instructions.
        if usesBackdrop { Self.drawPaper(in:bounds) }
        else { SketchPalette.paper.setFill();bounds.fill() }
        for index in 0..<4 {
            let rect=iconRect(index)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.translateBy(x:rect.minX,y:rect.minY)
            if index < 2 {
                let photo=SketchPencil.outline(in:CGRect(x:10,y:9,width:20,height:14),radius:2)
                SketchPalette.fill(photo,color:SketchPalette.blue.withAlphaComponent(0.25));SketchPencil.stroke(photo,color:SketchPalette.line,width:0.9)
                triangle([CGPoint(x:12,y:21),CGPoint(x:18,y:13),CGPoint(x:27,y:21)],color:SketchPalette.green)
                let direction:CGFloat=index == 0 ? -1 : 1
                let start:CGFloat=index == 0 ? 0 : .pi
                let points=(0...18).map { step -> CGPoint in
                    let a=start+direction*CGFloat(step)/18 * .pi*0.9
                    return CGPoint(x:20+17*cos(a),y:15+13*sin(a))
                }
                line(points)
                let tip=points.last!,before=points[points.count-2]
                let angle=atan2(tip.y-before.y,tip.x-before.x)
                line([CGPoint(x:tip.x-5*cos(angle-0.6),y:tip.y-5*sin(angle-0.6)),tip,CGPoint(x:tip.x-5*cos(angle+0.6),y:tip.y-5*sin(angle+0.6))])
            } else if index == 2 {
                triangle([CGPoint(x:16,y:4),CGPoint(x:4,y:25),CGPoint(x:16,y:25)],color:SketchPalette.blue)
                triangle([CGPoint(x:24,y:4),CGPoint(x:36,y:25),CGPoint(x:24,y:25)],color:SketchPalette.purple)
                line([CGPoint(x:20,y:0),CGPoint(x:20,y:30)],color:SketchPalette.line,width:0.7)
            } else {
                triangle([CGPoint(x:7,y:3),CGPoint(x:33,y:3),CGPoint(x:33,y:12)],color:SketchPalette.blue)
                triangle([CGPoint(x:7,y:27),CGPoint(x:33,y:27),CGPoint(x:33,y:18)],color:SketchPalette.purple)
                line([CGPoint(x:2,y:15),CGPoint(x:38,y:15)],color:SketchPalette.line,width:0.7)
            }
            NSGraphicsContext.restoreGraphicsState()
            let cap=SketchPencil.outline(in:keys[index].frame.insetBy(dx:-1,dy:-1),radius:4)
            SketchPalette.fill(cap,color:SketchPalette.paper);SketchPencil.stroke(cap,color:SketchPalette.line,width:0.9)
        }
    }
}

/// A compact, static explanation paired with the real shared shortcut recorder.
/// The picture describes the top-of-screen shelf; it never collects a screenshot.
@MainActor final class CaptureShelfSettingsCard: NSView {
    let shortcut: ShortcutSettingsRow
    var keySize = CGSize(width: 64, height: 41) { didSet { needsLayout = true; needsDisplay = true } }
    private let title = NSTextField(labelWithString: AppLanguage.text("晾衣杆"))
    private let hint = NSTextField(labelWithString: AppLanguage.text("收纳图片 · 顶部悬停查看"))
    override var isFlipped: Bool { true }
    init(shortcut: ShortcutSettingsRow) {
        self.shortcut = shortcut
        super.init(frame: .zero)
        identifier = .init("capture-shelf-settings")
        title.font = SketchPalette.heading(18); title.textColor = SketchPalette.ink
        hint.font = .systemFont(ofSize: 12); hint.textColor = SketchPalette.muted
        toolTip = AppLanguage.text("收纳当前选区、选中的贴图或剪贴板图片；顶部悬停查看。左右键选择，⌘C 复制，⌘⌫ 删除，Esc 收起。")
        setAccessibilityLabel(AppLanguage.text("截图晾衣杆：将图片收纳到屏幕顶部"))
        shortcut.setAccessibilityLabel(AppLanguage.text("晾衣杆收纳快捷键"))
        for view in [title, hint, shortcut] { addSubview(view) }
    }
    required init?(coder: NSCoder) { nil }
    override func layout() {
        super.layout()
        if AppLanguage.current == .english {
            title.font = SketchPalette.heading(bounds.width < 250 ? 15 : 18)
        }
        title.frame = CGRect(x: 76, y: 9, width: max(0, bounds.width - keySize.width - 90), height: 25)
        shortcut.frame = CGRect(x: max(76, bounds.width - keySize.width - 8), y: 6, width: keySize.width, height: keySize.height)
        shortcut.layoutSubtreeIfNeeded()
        hint.frame = CGRect(x: 76, y: shortcut.frame.maxY + 4, width: max(0, bounds.width - 76), height: 17)
    }
    override func draw(_ dirtyRect: NSRect) {
        let artwork = IllustratedSettingChoice.artwork("SettingsCaptureBoard")
        let rope = NSBezierPath(); rope.move(to: CGPoint(x: 2, y: 8))
        rope.curve(to: CGPoint(x: 70, y: 8), controlPoint1: CGPoint(x: 24, y: 15), controlPoint2: CGPoint(x: 48, y: 15))
        SketchPencil.stroke(rope, color: SketchPalette.line, width: 1.7)
        for index in 0..<3 {
            let x = CGFloat(index) * 22 + 3, y: CGFloat = index == 1 ? 17 : 13
            let clip = NSBezierPath(); clip.move(to: CGPoint(x: x + 10, y: y - 4)); clip.line(to: CGPoint(x: x + 10, y: y + 1))
            SketchPencil.stroke(clip, color: index == 0 ? SketchPalette.blue : SketchPalette.line, width: 2)
            let rect = CGRect(x: x, y: y + 1, width: 21, height: 29)
            let photo = SketchPencil.outline(in: rect, radius: 1.5)
            SketchPalette.fill(photo, color: SketchPalette.paper)
            artwork?.draw(in: rect.insetBy(dx: 2, dy: 2), from: CGRect(x: 729.44, y: 332, width: 57.12, height: 84), operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            SketchPencil.stroke(photo, color: index == 0 ? SketchPalette.blue : SketchPalette.line, width: index == 0 ? 2 : 1.5)
        }
        if let artwork {
            // Reuse the actual F1 keycap artwork and its scale. The live shortcut
            // recorder supplies the text, including custom bindings and errors.
            let scale = keySize.width / (0.07 * artwork.size.width)
            let tile = CGRect(x: shortcut.frame.minX + (250 - 0.148 * artwork.size.width) * scale,
                              y: shortcut.frame.minY + (105 - 0.065 * artwork.size.width) * scale,
                              width: 154 * scale, height: 102 * scale)
            artwork.draw(in: tile, from: CGRect(x: 250, y: artwork.size.height - 207, width: 154, height: 102), operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        } else {
            SketchPencil.stroke(SketchPencil.outline(in: shortcut.frame, radius: 6), color: SketchPalette.line, width: 1.7)
        }
    }
}

@MainActor final class SettingsBoardView: NSView {
    private let kind: String
    private let settings: NSView
    private let settingsWidth: NSLayoutConstraint
    private let shortcuts: [NSView]
    private var art: [NSView] = []
    private var shelfCard: CaptureShelfSettingsCard?
    private var pinGuide: CapturePinShortcutGuide?
    private var actionGuides: [CaptureActionGuide] = []
    private var layoutArtwork: [NSImageView] = []
    private var layoutCaptions: [NSTextField] = []
    private var hostsShortcut: Bool { kind == "kaomoji" && settings is SettingsShortcutHost }
    private var layoutFooterY: CGFloat {
        let columns = compact ? 2 : 4
        let width = (bounds.width - CGFloat(columns - 1) * 16) / CGFloat(columns)
        return CGFloat(4 / columns) * (min(158, max(80, width * 0.76)) + 66) + 24
    }
    private var selectors: [IllustratedSettingChoice] = []
    private var sourceToggle: NSButton?
    private var sourceMode: NSPopUpButton?
    private var sourceAudio: [NSButton] = []
    private var audioChoices: [MinimalToggle] = []
    private let backdrop: NSImage?
    private let captureHints = [NSTextField(labelWithString:AppLanguage.text("⌘T 提取文字")),NSTextField(labelWithString:AppLanguage.text("框选后 Enter 开始录屏"))]
    private let shortcutIssue = NSTextField(wrappingLabelWithString: "")
    private var shortcutIssues: [Int:String] = [:]
    private var issueHeight: CGFloat {
        guard !shortcutIssue.isHidden else { return 0 }
        return ceil(shortcutIssue.attributedStringValue.boundingRect(with:CGSize(width:max(1,bounds.width-20),height:CGFloat.greatestFiniteMagnitude),options:[.usesLineFragmentOrigin,.usesFontLeading]).height)+20
    }
    var usesBackdrop: Bool { backdrop != nil && !compact }
    func slot(_ rect: CGRect) -> CGRect { CGRect(x:rect.minX*bounds.width,y:rect.minY*(usesBackdrop ? backdropHeight : bounds.height),width:rect.width*bounds.width,height:rect.height*(usesBackdrop ? backdropHeight : bounds.height)) }
    static let captureKeySlots = [CGRect(x:0.148,y:0.13,width:0.07,height:0.09),CGRect(x:0.465,y:0.13,width:0.07,height:0.09),CGRect(x:0.39,y:0.73,width:0.068,height:0.074),CGRect(x:0.783,y:0.13,width:0.09,height:0.09)]
    private var backdropHeight: CGFloat { bounds.width * (kind == "capture" ? 0.5 : 635.0/1774.0) }
    private var wasCompact=false
    private var lastLayoutWidth: CGFloat = 0
    private var lastSettingsHeight: CGFloat = 0
    private var compact: Bool { bounds.width < 740 }
    override var isFlipped: Bool { true }
    private var bodyHeight: CGFloat {
        if hostsShortcut { return max(0, settings.intrinsicContentSize.height) }
        if kind == "windowLayout" { return layoutFooterY + settings.fittingSize.height }
        if usesBackdrop { return kind == "capture" ? max(backdropHeight,backdropHeight*0.838+settings.fittingSize.height) : backdropHeight }
        return kind == "kaomoji" ? max(compact ? 848 : 490,50+settings.fittingSize.height) : (kind == "capture" ? max(compact ? 996 : 440,(compact ? (shelfCard == nil ? 796 : 936) : 352)+settings.fittingSize.height) : (compact ? 550 : 410))
    }
    override var intrinsicContentSize: NSSize { NSSize(width:840,height:bodyHeight+issueHeight) }
    init(kind: String, settings: NSView, shortcuts: [NSView]) {
        self.kind=kind; self.settings=settings; self.shortcuts=shortcuts.map(ShortcutSettingsRow.init)
        backdrop = kind == "capture" ? IllustratedSettingChoice.artwork("SettingsCaptureBoard") : (kind == "windowSwitcher" ? IllustratedSettingChoice.artwork("SettingsSwitcherBoard") : nil)
        if let existing=settings.constraints.first(where: { $0.identifier == "settings-board-width" }) { settingsWidth=existing }
        else { settingsWidth=settings.widthAnchor.constraint(equalToConstant:840); settingsWidth.identifier="settings-board-width" }
        super.init(frame: CGRect(x:0,y:0,width:840,height:410))
        settingsWidth.isActive=true
        addSubview(settings); for shortcut in self.shortcuts { addSubview(shortcut) }
        if kind == "capture" {
            let guide=CapturePinShortcutGuide();pinGuide=guide;addSubview(guide)
        }
        if kind == "capture", self.shortcuts.count > 4, let shortcut = self.shortcuts[4] as? ShortcutSettingsRow {
            let card = CaptureShelfSettingsCard(shortcut: shortcut)
            shelfCard = card; addSubview(card)
        }
        if let host = settings as? SettingsShortcutHost, kind == "kaomoji", let shortcut = self.shortcuts.first {
            host.installSettingsShortcut(shortcut)
        }
        shortcutIssue.font = .systemFont(ofSize:13); shortcutIssue.textColor=SketchPalette.ink
        shortcutIssue.isSelectable=true; shortcutIssue.maximumNumberOfLines=0; shortcutIssue.isHidden=true
        shortcutIssue.identifier = .init("shortcut-board-issue"); addSubview(shortcutIssue)
        for (index, control) in shortcuts.enumerated() {
            guard let picker=control as? ShortcutPicker else { continue }
            picker.presentsIssueExternally=true
            picker.onIssueChanged = { [weak self] issue in
                guard let self else { return }
                self.shortcutIssues[index]=issue
                self.refreshShortcutIssues()
            }
            shortcutIssues[index]=picker.issueMessage
        }
        refreshShortcutIssues()
        if kind == "windowLayout" {
            let sheet = IllustratedSettingChoice.artwork("SettingsLayoutBoard")
            for (index, title) in [AppLanguage.text("左半屏"), AppLanguage.text("右半屏"), AppLanguage.text("上半屏"), AppLanguage.text("下半屏")].enumerated() {
                let view = NSImageView(); view.imageScaling = .scaleProportionallyUpOrDown
                if let sheet {
                    let region = CGRect(x: CGFloat(index) * sheet.size.width / 4, y: sheet.size.height * 0.17,
                                        width: sheet.size.width / 4, height: sheet.size.height * 0.68)
                    view.image = NSImage(size: region.size, flipped: false) { _ in
                        sheet.draw(in: CGRect(origin: .zero, size: region.size), from: region, operation: .sourceOver, fraction: 1)
                        return true
                    }
                }
                view.setAccessibilityElement(false); layoutArtwork.append(view); addSubview(view)
                let caption = NSTextField(labelWithString: title)
                caption.font = SketchPalette.heading(18); caption.textColor = SketchPalette.ink; caption.alignment = .center
                layoutCaptions.append(caption); addSubview(caption)
            }
        }
        captureHints[0].identifier = .init("capture-recognition-shortcut")
        for hint in captureHints { hint.font = .systemFont(ofSize:13); hint.textColor=SketchPalette.ink; hint.alignment = .center; hint.isHidden=true; addSubview(hint) }
        if kind == "capture", let stack=settings as? NSStackView, stack.arrangedSubviews.count >= 4 {
            if let row = stack.arrangedSubviews.first(where: { $0.identifier?.rawValue == "capture-recording-audio" }) as? NSStackView {
                sourceAudio = row.arrangedSubviews.compactMap { $0 as? NSButton }; row.isHidden = true
                for (index, source) in sourceAudio.enumerated() {
                    let button = MinimalToggle(title: source.title, target: self, action: #selector(selectAudio(_:)))
                    button.tag = index; button.font = .systemFont(ofSize: 13)
                    button.toolTip = source.toolTip; button.identifier = source.identifier
                    button.setAccessibilityLabel(AppLanguage.text("录屏：保留{0}", String(describing: (source.title))))
                    audioChoices.append(button); addSubview(button)
                }
            }
            let toggle=stack.arrangedSubviews.first { $0.identifier?.rawValue == "capture-pin-outline" } as? NSButton
            sourceToggle=toggle
            // Keep cached source controls in their stack: reopening the page must
            // still find the same target/action and current persisted state.
            for view in stack.arrangedSubviews where ["capture-pin-outline","capture-pin-help"].contains(view.identifier?.rawValue ?? "") { view.isHidden=true }
            for (index,title) in [AppLanguage.text("截图 · 指向窗口吸附"), AppLanguage.text("贴图 · 白光边缘"), AppLanguage.text("录屏 · 框选后 Enter")].enumerated() {
                let image=IllustratedSettingChoice(title:title,asset:"GuideCapture",slice:CGRect(x:CGFloat(index)/3,y:0,width:1/3,height:1),target:nil,action:nil)
                image.isEnabled=false; image.setAccessibilityRole(.image); addSubview(image); art.append(image)
            }
            if #available(macOS 14, *) { actionGuides.append(CaptureActionGuide(.scroll)) }
            actionGuides.append(CaptureActionGuide(.qr))
            for guide in actionGuides {
                (art[guide.action.rawValue] as? IllustratedSettingChoice)?.hasCompanionGuide = true
                addSubview(guide)
            }
            for (index,title) in [AppLanguage.text("无边缘"), AppLanguage.text("白光边缘")].enumerated() {
                let button=IllustratedSettingChoice(title:title,asset:"GuideCapture",slice:CGRect(x:1/3,y:0,width:1/3,height:1),target:self,action:#selector(selectOutline(_:)))
                button.pinGlow=index == 1; button.tag=index; button.toolTip=index == 1 ? AppLanguage.text("贴图显示白光边缘") : AppLanguage.text("贴图不显示边缘"); button.setAccessibilityLabel(AppLanguage.text("贴图：{0}", String(describing: (title)))); selectors.append(button); addSubview(button)
            }
            refreshChoices()
        } else if kind == "windowSwitcher", let stack=settings as? NSStackView,
                  let row=stack.arrangedSubviews.first(where: { $0.identifier?.rawValue == "switcher-presentation-row" }) as? NSStackView,
                  let mode=row.arrangedSubviews.compactMap({ $0 as? NSPopUpButton }).first {
            sourceMode=mode; row.isHidden=true
            for (index,title) in [AppLanguage.text("两行 · 分页"), AppLanguage.text("全部 · 滚动")].enumerated() {
                let button=IllustratedSettingChoice(title:title,asset:"GuideSwitcher",slice:CGRect(x:CGFloat(index)/2,y:0,width:0.5,height:1),target:self,action:#selector(selectMode(_:)))
                button.tag=index; selectors.append(button); addSubview(button)
            }
            refreshChoices()
        }
    }
    required init?(coder: NSCoder) { nil }
    @objc private func selectAudio(_ sender: NSButton) {
        guard sourceAudio.indices.contains(sender.tag) else { return }
        let source = sourceAudio[sender.tag]; source.state = sender.state
        if let action = source.action { NSApp.sendAction(action, to: source.target, from: source) }
        refreshChoices()
    }
    @objc private func selectOutline(_ sender: NSButton) {
        guard let toggle=sourceToggle else { return }
        toggle.state=sender.tag == 1 ? .on : .off
        if let action=toggle.action { NSApp.sendAction(action,to:toggle.target,from:toggle) }
        refreshChoices()
    }
    @objc private func selectMode(_ sender: NSButton) {
        guard let mode=sourceMode else { return }
        mode.selectItem(at:sender.tag)
        if let action=mode.action { NSApp.sendAction(action,to:mode.target,from:mode) }
        refreshChoices()
    }
    private func refreshChoices() {
        for (index, choice) in audioChoices.enumerated() {
            choice.state = sourceAudio[index].state; choice.isEnabled = sourceAudio[index].isEnabled
            choice.needsDisplay = true
        }
        for button in selectors {
            let selected=kind == "capture" ? sourceToggle?.state == (button.tag == 1 ? .on : .off) : sourceMode?.indexOfSelectedItem == button.tag
            button.state=selected ? .on : .off; button.needsDisplay=true
        }
    }
    private func refreshShortcutIssues() {
        let names:[String]
        switch kind {
        case "capture": names=[AppLanguage.text("截图"),AppLanguage.text("贴图"),AppLanguage.text("显示／隐藏贴图"),AppLanguage.text("录屏"),AppLanguage.text("晾衣杆")]
        case "windowLayout": names=[AppLanguage.text("左半屏"),AppLanguage.text("右半屏"),AppLanguage.text("上半屏"),AppLanguage.text("下半屏")]
        case "windowSwitcher": names=[AppLanguage.text("窗口切换")]
        case "kaomoji": names=[AppLanguage.text("提示词")]
        default: names=[]
        }
        let text=shortcutIssues.keys.sorted().map { "\(names.indices.contains($0) ? names[$0] : AppLanguage.text("快捷键"))：\(shortcutIssues[$0]!)" }.joined(separator:"\n")
        let paragraph=NSMutableParagraphStyle(); paragraph.lineSpacing=3
        shortcutIssue.attributedStringValue=NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:13),.foregroundColor:SketchPalette.ink,.paragraphStyle:paragraph])
        shortcutIssue.isHidden=shortcutIssues.isEmpty
        invalidateIntrinsicContentSize(); needsLayout=true; needsDisplay=true
    }
    private func layoutShortcutIssue() {
        shortcutIssue.frame=CGRect(x:10,y:bodyHeight+8,width:max(1,bounds.width-20),height:max(0,issueHeight-16))
    }
    override func draw(_ dirtyRect: NSRect) {
        SketchPalette.paper.setFill(); dirtyRect.fill()
        if kind == "windowLayout" {
            for (index,shortcut) in shortcuts.enumerated() {
                let cap = SketchPencil.outline(in: shortcut.frame.insetBy(dx: 4, dy: 2), radius: 7)
                SketchPalette.fill(cap, color: SketchPalette.paper)
                SketchPencil.stroke(cap, color: shortcutIssues[index] == nil ? SketchPalette.line : SketchPalette.coral, width: 1)
            }
            return
        }
        guard usesBackdrop, let backdrop else { return }
        let source = kind == "capture" ? CGRect(origin:.zero,size:backdrop.size) : CGRect(x:0,y:67,width:1774,height:635)
        backdrop.draw(in:CGRect(x:0,y:0,width:bounds.width,height:backdropHeight),from:source,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
        if kind == "capture" {
            // Remove the old quote's lead-in arrow as well; the F3 key sits directly over its guide.
            CapturePinShortcutGuide.drawPaper(in:slot(CGRect(x:0.541,y:0.16,width:0.089,height:0.118)))
            CapturePinShortcutGuide.drawPaper(in:slot(CGRect(x:0.353,y:0.235,width:0.19,height:0.044)))
        }
        for (index,shortcut) in shortcuts.enumerated() where shortcutIssues[index] != nil {
            SketchPencil.stroke(SketchPencil.outline(in:convert(shortcut.bounds, from: shortcut).insetBy(dx:1,dy:1),radius:7),color:SketchPalette.coral,width:1.5)
        }
    }
    private func configureFooter(_ view:NSView) {
        if let footer=view as? RecordingSettingsFooter { footer.usesArtwork=usesBackdrop }
        if let footer=view as? SwitcherSettingsFooter { footer.usesArtwork=usesBackdrop }
        for child in view.subviews { configureFooter(child) }
    }
    // Entire illustration and caption are one target, in the source image coordinate space.
    static let captureOutlineSlots=[CGRect(x:660.0/1774.0,y:445.0/887.0,width:200.0/1774.0,height:180.0/887.0),
                                    CGRect(x:915.0/1774.0,y:445.0/887.0,width:200.0/1774.0,height:180.0/887.0)]
    private func layoutBackdrop() {
        for view in art { view.isHidden=true }
        for choice in selectors { choice.backdropOnly=true; choice.checkOnly=kind == "capture" }
        if kind == "capture" {
            // Align both captions with OCR, reserving room for all four pin shortcuts.
            let guideBottom = backdropHeight * 0.275
            let guideHeight = min(78, backdropHeight * 0.165)
            for guide in actionGuides {
                guide.isHidden = false
                let x: CGFloat = guide.action == .scroll ? 0.221 : 0.536
                guide.frame = CGRect(x: bounds.width * x, y: guideBottom - guideHeight,
                                     width: bounds.width * 0.11, height: guideHeight)
                guide.layoutSubtreeIfNeeded()
            }
            pinGuide?.usesBackdrop=true
            pinGuide?.frame=CGRect(x: bounds.width * 0.353, y: guideBottom, width: bounds.width * 0.287,
                                   height: backdropHeight * 0.498 - guideBottom)
            pinGuide?.layoutSubtreeIfNeeded();pinGuide?.needsDisplay=true
            for (i,view) in shortcuts.prefix(4).enumerated() { view.frame=slot(Self.captureKeySlots[i]) }
            shelfCard?.keySize = shortcuts[0].frame.size
            shelfCard?.frame = slot(CGRect(x: 0.028, y: 0.665, width: 0.31, height: 0.165))
            shelfCard?.layoutSubtreeIfNeeded()
            for (i,view) in selectors.enumerated() { view.frame=slot(Self.captureOutlineSlots[i]) }
            for hint in captureHints { hint.isHidden = false }
            captureHints[0].font = .systemFont(ofSize: 11)
            let ocrWidth = ceil(captureHints[0].intrinsicContentSize.width)
            let ocrX = min(shortcuts[0].frame.midX - ocrWidth / 2, bounds.width * 0.22 - ocrWidth)
            captureHints[0].frame = CGRect(x: ocrX, y: guideBottom - 16, width: ocrWidth, height: 16)
            captureHints[1].frame = slot(CGRect(x:0.68,y:0.68,width:0.29,height:0.06))
            let audioSlot = slot(CGRect(x: 0.695, y: 0.758, width: 0.275, height: 0.065))
            layoutAudio(in: audioSlot)
            settings.frame=slot(CGRect(x:0,y:0.838,width:1,height:0.162))
            settings.frame.size.height=max(settings.frame.height,settings.fittingSize.height)
        } else {
            selectors[0].frame=slot(CGRect(x:70.0/1774.0,y:42.0/635.0,width:450.0/1774.0,height:482.0/635.0))
            selectors[1].frame=slot(CGRect(x:550.0/1774.0,y:42.0/635.0,width:465.0/1774.0,height:482.0/635.0))
            shortcuts.first?.frame=slot(CGRect(x:0.659,y:24.0/635.0,width:0.107,height:94.0/635.0))
            settings.frame=slot(CGRect(x:0.70,y:0.69,width:0.27,height:0.31))
        }
        settingsWidth.constant=settings.frame.width
        settings.layoutSubtreeIfNeeded()
        updateSettingsHeight()
        for row in shortcuts { row.layoutSubtreeIfNeeded() }
    }
    private func layoutAudio(in rect: CGRect) {
        refreshChoices()
        let width = max(0, (rect.width - 8) / 2)
        for (i, button) in audioChoices.enumerated() {
            if AppLanguage.current == .english {
                button.font = .systemFont(ofSize: 12)
                let title = width < 118 ? (i == 0 ? AppLanguage.text("系统") : AppLanguage.text("话筒")) : sourceAudio[i].title
                if button.title != title { button.title = title }
            }
            button.frame = CGRect(x: rect.minX + CGFloat(i) * (width + 8), y: rect.minY,
                                  width: width, height: max(30, rect.height))
        }
    }
    private func updateSettingsHeight() {
        let measured=settings.fittingSize.height
        if abs(lastSettingsHeight-measured)>0.5 { lastSettingsHeight=measured; invalidateIntrinsicContentSize() }
    }
    override func layout() {
        super.layout()
        if hostsShortcut {
            settingsWidth.constant = bounds.width
            settings.frame.size.width = bounds.width
            settings.frame = CGRect(x: 0, y: 0, width: bounds.width, height: settings.intrinsicContentSize.height)
            settings.layoutSubtreeIfNeeded(); updateSettingsHeight(); layoutShortcutIssue(); return
        }
        if kind == "windowLayout" {
            let w=bounds.width
            let columns = compact ? 2 : 4
            let width = (w - CGFloat(columns - 1) * 16) / CGFloat(columns)
            let height = min(158, max(80, width * 0.76)), rowHeight = height + 66
            for (i, view) in layoutArtwork.enumerated() {
                let x = CGFloat(i % columns) * (width + 16), y = CGFloat(i / columns) * rowHeight
                view.frame = CGRect(x: x, y: y, width: width, height: height)
                layoutCaptions[i].frame = CGRect(x: x, y: y + height + 4, width: width, height: 26)
                if shortcuts.indices.contains(i) {
                    shortcuts[i].frame = CGRect(x: x + max(0, (width - 132) / 2), y: y + height + 28, width: min(132, width), height: 34)
                    shortcuts[i].layoutSubtreeIfNeeded()
                }
            }
            if abs(lastLayoutWidth-w)>0.5 { lastLayoutWidth=w; invalidateIntrinsicContentSize() }
            settings.frame=CGRect(x:0,y:layoutFooterY,width:w,height:settings.fittingSize.height); settingsWidth.constant=w
            settings.layoutSubtreeIfNeeded(); updateSettingsHeight(); layoutShortcutIssue(); return
        }
        let w=bounds.width
        if abs(lastLayoutWidth-w) > 0.5 { lastLayoutWidth=w; invalidateIntrinsicContentSize() }
        configureFooter(settings)
        if wasCompact != compact { wasCompact=compact; invalidateIntrinsicContentSize() }
        if usesBackdrop { layoutBackdrop(); layoutShortcutIssue(); needsDisplay=true; return }
        for view in art { view.isHidden=false }
        for choice in selectors { choice.backdropOnly=false }
        for hint in captureHints { hint.isHidden=true }
        captureHints[0].font = .systemFont(ofSize: 13)
        pinGuide?.usesBackdrop=false;pinGuide?.needsDisplay=true
        for guide in actionGuides {
            guide.isHidden = !compact
            if compact {
                let y: CGFloat = guide.action == .scroll ? 31 : 227
                guide.frame = CGRect(x: w / 2 + 4, y: y, width: 100, height: 80)
                guide.layoutSubtreeIfNeeded()
            }
        }
        if compact && kind == "capture" {
            pinGuide?.frame=CGRect(x:0,y:504,width:w,height:96)
            pinGuide?.layoutSubtreeIfNeeded()
            captureHints[0].isHidden=false; captureHints[0].frame=CGRect(x:0,y:166,width:w,height:26)
            let artY: [CGFloat] = [0, 196, 616]
            for (i, view) in art.enumerated() {
                view.frame = CGRect(x: 0, y: artY[i], width: w, height: 118)
            }
            let shortcutY: [CGFloat] = [120, 316, 362, 736]
            for (i, view) in shortcuts.prefix(4).enumerated() {
                view.frame = CGRect(x: 0, y: shortcutY[i], width: w, height: 46)
            }
            for (i, view) in selectors.enumerated() {
                view.frame = CGRect(x: CGFloat(i)*w/2, y: 410, width: w/2-4, height: 88)
            }
            layoutAudio(in: CGRect(x: 0, y: 786, width: w, height: 32))
            let footerY: CGFloat = audioChoices.isEmpty ? 796 : 832
            shelfCard?.keySize = CGSize(width: 64, height: 41)
            shelfCard?.frame = CGRect(x: 0, y: footerY, width: w, height: 80)
            shelfCard?.layoutSubtreeIfNeeded()
            settings.frame = CGRect(x: 0, y: footerY + (shelfCard == nil ? 0 : 92), width: w, height: settings.fittingSize.height)
        } else if compact && kind == "windowSwitcher" {
            for (i,view) in selectors.enumerated() { view.frame=CGRect(x:0,y:CGFloat(i)*164,width:w,height:156) }
            shortcuts.first?.frame=CGRect(x:0,y:332,width:w,height:50)
            settings.frame=CGRect(x:0,y:398,width:w,height:settings.fittingSize.height)
        } else if kind == "capture" {
            let col=(w-24)/3
            art[1].isHidden=true
            pinGuide?.frame=CGRect(x:col+12,y:30,width:col,height:110)
            pinGuide?.layoutSubtreeIfNeeded()
            captureHints[0].isHidden=false; captureHints[0].frame=CGRect(x:0,y:214,width:col,height:26)
            for (i,view) in art.enumerated() { view.frame=CGRect(x:CGFloat(i)*(col+12),y:0,width:col,height:150) }
            let xs=[CGFloat(0),col+12,col+12,2*(col+12)]
            let ys=[CGFloat(154),154,202,154]
            for (i,view) in shortcuts.prefix(4).enumerated() { view.frame=CGRect(x:xs[i],y:ys[i],width:col,height:48) }
            shelfCard?.keySize = CGSize(width: 64, height: 41)
            shelfCard?.frame = CGRect(x: 0, y: 274, width: col, height: 76)
            shelfCard?.layoutSubtreeIfNeeded()
            for (i,view) in selectors.enumerated() { view.frame=CGRect(x:col+12+CGFloat(i)*col/2,y:252,width:col/2-4,height:88) }
            layoutAudio(in: CGRect(x: 2 * (col + 12), y: 210, width: col, height: 32))
            settings.frame=CGRect(x:0,y:352,width:w,height:max(80,settings.fittingSize.height))
        } else if kind == "windowSwitcher" {
            for (i,view) in selectors.enumerated() { view.frame=CGRect(x:CGFloat(i)*(w*0.34+12),y:0,width:w*0.34,height:204) }
            shortcuts.first?.frame=CGRect(x:w*0.72,y:42,width:w*0.28,height:60)
            settings.frame=CGRect(x:0,y:230,width:w,height:settings.fittingSize.height)
        } else {
            shortcuts.first?.frame=CGRect(x:0,y:0,width:w,height:46)
            settings.frame=CGRect(x:0,y:50,width:w,height:settings.frame.height)
            let preferred=settings.intrinsicContentSize.height
            settings.frame.size.height=max(0,preferred >= 0 ? preferred : settings.fittingSize.height)
        }
        settingsWidth.constant=settings.frame.width
        settings.layoutSubtreeIfNeeded()
        updateSettingsHeight()
        layoutShortcutIssue()
    }
}

@MainActor final class SwitcherSettingsFooter: NSView {
    private let caption:NSView, toggle:NSView
    private let preview:MinimalButton, status:NSTextField
    var usesArtwork=false { didSet { if oldValue != usesArtwork { needsLayout=true; invalidateIntrinsicContentSize() } } }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width:280,height:usesArtwork ? 100 : 132) }
    init(thumbnail:NSStackView,preview:MinimalButton,status:NSTextField) {
        caption=thumbnail.arrangedSubviews[0]; toggle=thumbnail.arrangedSubviews[1]
        self.preview=preview; self.status=status
        super.init(frame:CGRect(x:0,y:0,width:280,height:132))
        for view in [caption,toggle,preview,status] {
            if let parent=view.superview as? NSStackView { parent.removeArrangedSubview(view) }
            view.removeFromSuperview(); view.translatesAutoresizingMaskIntoConstraints=true; addSubview(view)
        }
    }
    required init?(coder:NSCoder) { nil }
    override func layout() {
        super.layout()
        caption.isHidden=usesArtwork
        preview.style=usesArtwork ? .quiet : .standard
        preview.font=usesArtwork ? .systemFont(ofSize:14) : SketchPalette.heading(15)
        status.maximumNumberOfLines=2
        if usesArtwork {
            status.font = .systemFont(ofSize:12)
            status.frame=CGRect(x:0,y:0,width:bounds.width,height:32)
            toggle.frame=CGRect(x:AppLanguage.current == .english ? 60 : 0,y:42,width:34,height:24)
            preview.frame=CGRect(x:max(72,bounds.width-118),y:34,width:118,height:42)
        } else {
            status.font=SketchPalette.heading(16)
            caption.frame=CGRect(x:0,y:0,width:150,height:28)
            toggle.frame=CGRect(x:160,y:2,width:34,height:24)
            preview.frame=CGRect(x:0,y:36,width:180,height:30)
            status.frame=CGRect(x:0,y:74,width:bounds.width,height:48)
        }
    }
}
