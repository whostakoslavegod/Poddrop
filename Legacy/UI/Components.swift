import AppKit

func textLabel(_ size: CGFloat, _ weight: NSFont.Weight = .regular, secondary: Bool = false) -> NSTextField {
    let v = NSTextField(labelWithString: "")
    v.font = .systemFont(ofSize: size, weight: weight)
    v.textColor = secondary ? .secondaryLabelColor : .labelColor
    v.lineBreakMode = .byTruncatingTail
    v.maximumNumberOfLines = 1
    return v
}

func control(_ title: String) -> NSButton {
    let b = NSButton(title:title,target:nil,action:nil)
    b.bezelStyle = .rounded
    return b
}

class Flipped: NSView {
    override var isFlipped: Bool { true }
}

final class MusicTable: NSTableView {
    var receive: (([URL]) -> Bool)?
    var removeSelected: (() -> Void)?
    var goBack: (() -> Void)?
    var canDrop = false
    var accepting = false { didSet { enclosingScrollView?.contentView.needsDisplay = true; needsDisplay = true } }
    private func paths(_ sender:NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey:Any] = [.urlReadingFileURLsOnly:true]
        return sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:options) as? [URL] ?? []
    }
    override func draggingEntered(_ sender:NSDraggingInfo) -> NSDragOperation {
        accepting = canDrop && sender.draggingSourceOperationMask.contains(.copy) && !paths(sender).isEmpty
        return accepting ? .copy : []
    }
    override func draggingUpdated(_ sender:NSDraggingInfo) -> NSDragOperation { accepting && canDrop ? .copy : [] }
    override func draggingExited(_ sender:NSDraggingInfo?) { accepting = false }
    override func prepareForDragOperation(_ sender:NSDraggingInfo) -> Bool { accepting && canDrop }
    override func performDragOperation(_ sender:NSDraggingInfo) -> Bool {
        defer { accepting = false }
        let urls = paths(sender)
        return canDrop && !urls.isEmpty && receive?(urls) == true
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if accepting {
            NSColor.controlAccentColor.setStroke()
            let line = NSBezierPath(roundedRect:visibleRect.insetBy(dx:2,dy:2),xRadius:6,yRadius:6)
            line.lineWidth = 3
            line.stroke()
        }
    }
    override func keyDown(with event:NSEvent) {
        switch event.keyCode {
        case 36, 76, 124:
            if let doubleAction { NSApp.sendAction(doubleAction,to:target,from:self) }
        case 123: goBack?()
        case 51,117: if !event.isARepeat { removeSelected?() }
        default: super.keyDown(with:event)
        }
    }
}

final class LegacyCell: NSTableCellView {
    let name = textLabel(14,.medium)
    let detail = textLabel(12,secondary:true)
    let amount = textLabel(12,secondary:true)
    let picture = NSImageView()
    private var hasImage = true
    var token = UUID()
    override var isFlipped:Bool { true }
    override var backgroundStyle:NSView.BackgroundStyle {
        didSet {
            let selected = backgroundStyle == .emphasized
            name.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
            detail.textColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.9) : .secondaryLabelColor
            amount.textColor = detail.textColor
        }
    }
    override init(frame:NSRect) {
        super.init(frame:frame)
        amount.alignment = .right
        picture.imageScaling = .scaleProportionallyUpOrDown
        picture.wantsLayer = true
        picture.layer?.cornerRadius = 5
        picture.layer?.masksToBounds = true
        for v in [picture,name,detail,amount] { addSubview(v) }
        textField = name
        imageView = picture
    }
    required init?(coder:NSCoder) { nil }
    func configure(_ title:String,_ subtitle:String,_ value:String, icon:NSImage?) {
        token = UUID()
        name.stringValue = title
        detail.stringValue = subtitle
        amount.stringValue = value
        picture.image = icon
        hasImage = icon != nil
        picture.isHidden = !hasImage
        toolTip = [title,subtitle,value].joined(separator:"\n")
        needsLayout = true
    }
    override func layout() {
        super.layout()
        let x:CGFloat = hasImage ? 68 : 21
        let mid = bounds.midY.rounded()
        let amountWidth = min(214,ceil(amount.intrinsicContentSize.width)+8)
        let right = bounds.width-21-amountWidth
        let w = max(40,right-x-16)
        picture.frame = NSRect(x:20,y:mid-19,width:38,height:38)
        name.frame = NSRect(x:x,y:mid-(detail.stringValue.isEmpty ? 10 : 19),width:w,height:20)
        detail.frame = NSRect(x:x,y:mid+1,width:w,height:18)
        amount.frame = NSRect(x:right,y:mid-9,width:amountWidth,height:18)
    }
}

/// Small line icons drawn in points. SF Symbols is unavailable on Mojave.
final class SectionButton:NSButton {
    enum Icon: Equatable { case section(Section), backups, open, demo, eject, close, exitDemo, settings }
    var icon: Icon { didSet { if oldValue != icon { needsDisplay = true } } }
    private var iconOnly: Bool {
        if case .section = icon { return false }
        return true
    }
    // Keep the localized title for the menus and for the current close action.
    override var title: String {
        didSet {
            if iconOnly {
                toolTip = title
                setAccessibilityLabel(title)
            }
        }
    }
    var current = false {
        didSet {
            setAccessibilitySelected(current)
            needsDisplay = true
        }
    }
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var isFlipped:Bool { true }
    init(_ icon:Icon) {
        self.icon = icon
        super.init(frame:.zero)
        if case let .section(section) = icon {
            tag = section.rawValue
            title = section.name
        }
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .exterior
    }
    required init?(coder:NSCoder) { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect],
                                  owner:self,userInfo:nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event:NSEvent) { hovered = true }
    override func mouseExited(with event:NSEvent) { hovered = false }
    override func draw(_ dirtyRect:NSRect) {
        let accent = NSColor.controlAccentColor
        if current || (isEnabled && (hovered || isHighlighted)) {
            let opacity:CGFloat = current ? (isHighlighted ? 0.25 : hovered ? 0.20 : 0.15)
                                         : (isHighlighted ? 0.12 : 0.065)
            (current ? accent : NSColor.labelColor).withAlphaComponent(opacity).setFill()
            let rect = iconOnly ? bounds : bounds.insetBy(dx:1,dy:2)
            let pill = NSBezierPath(roundedRect:rect,xRadius:rect.height/2,yRadius:rect.height/2)
            pill.fill()
            if current && NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                NSColor.labelColor.setStroke()
                pill.stroke()
            }
        }
        let fg:NSColor = isEnabled ? .labelColor : .disabledControlTextColor
        let stroke:NSColor = isEnabled ? (current ? accent : iconOnly && hovered ? .labelColor : .secondaryLabelColor) : .disabledControlTextColor
        let p = NSBezierPath()
        p.lineWidth = iconOnly ? 1.4 : 1.55
        p.lineJoinStyle = .round
        p.lineCapStyle = .round
        func box(_ x:Int,_ y:Int,_ w:Int,_ h:Int) {
            p.appendRoundedRect(NSRect(x:x,y:y,width:w,height:h),xRadius:2,yRadius:2)
        }
        func line(_ x:Int,_ y:Int,_ u:Int,_ v:Int) {
            p.move(to:NSPoint(x:x,y:y));p.line(to:NSPoint(x:u,y:v))
        }
        func circle(_ x:Int,_ y:Int,_ d:Int) { p.appendOval(in:NSRect(x:x,y:y,width:d,height:d)) }
        switch icon {
        case .section(.folders):
            box(13,13,17,12); line(13,14,13,10); line(13,10,19,10); line(19,10,22,13)
        case .section(.artists):
            circle(18,9,7)
            p.move(to:NSPoint(x:14,y:25))
            p.curve(to:NSPoint(x:29,y:25),controlPoint1:NSPoint(x:14,y:16),controlPoint2:NSPoint(x:29,y:16))
            line(14,25,29,25)
        case .section(.albums):
            box(14,13,15,13); line(16,10,27,10); line(19,7,24,7)
        case .section(.songs):
            line(18,23,18,12); line(18,12,29,9); line(29,9,29,20)
            line(18,15,29,12); circle(13,20,5);circle(24,17,5)
        case .section(.artwork):
            box(13,10,17,15); circle(16,13,3); line(14,23,19,18);line(19,18,22,21);line(22,21,26,17);line(26,17,30,21)
        case .section(.layout):
            box(17,10,10,16); line(13,12,13,24);line(31,12,31,24)
        case .section(.groups):
            box(13,10,12,12);box(18,15,12,12)
        case .section(.lastFM):
            p.lineWidth = 2
            line(13,16,13,20); line(17,12,17,24); line(21,9,21,27)
            line(25,14,25,22); line(29,16,29,20)
        case .backups:
            box(12,11,18,4)
            line(14,15,14,25); line(14,25,28,25); line(28,25,28,15)
            line(19,18,23,18)
        case .open:
            box(13,18,16,6)
            line(13,19,16,12); line(16,12,26,12); line(26,12,29,19)
            line(25,21,26,21)
        case .demo:
            circle(13,10,16)
            line(19,14,19,22); line(19,22,25,18); line(25,18,19,14)
        case .eject:
            line(13,20,21,11); line(21,11,29,20); line(29,20,13,20)
            line(13,24,29,24)
        case .close:
            circle(13,10,16)
            line(18,15,24,21); line(18,21,24,15)
        case .exitDemo:
            circle(13,10,16)
            box(18,15,6,6)
        case .settings:
            line(13,13,16,13); circle(16,11,4); line(20,13,29,13)
            line(13,22,22,22); circle(22,20,4); line(26,22,29,22)
        }
        if iconOnly {
            let rect = p.bounds
            p.transform(using: AffineTransform(translationByX:bounds.midX-rect.midX,byY:bounds.midY-rect.midY))
        }
        stroke.setStroke()
        p.stroke()
        guard !iconOnly else { return }
        let attrs:[NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:14,weight:current ? .medium:.regular),.foregroundColor:fg]
        (title as NSString).draw(in:NSRect(x:40,y:9,width:bounds.width-45,height:19),withAttributes:attrs)
    }
}
