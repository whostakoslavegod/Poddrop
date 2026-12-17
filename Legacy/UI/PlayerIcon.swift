import AppKit

// Point geometry for the 40 × 52 sidebar slot, redrawn at the window's scale.
extension PlayerLook {
    var legacyIcon:NSImage {
        let icon = NSImage(size:NSSize(width:40,height:52),flipped:true) { _ in
            self.paintIcon()
            return true
        }
        icon.accessibilityDescription = [title,detail,finish?.name].compactMap { $0 }.joined(separator:", ")
        return icon
    }

    private func paintIcon() {
        let white:[Body] = [.original,.original3,.original4,.photo,.video,.nano1,.shuffle1]
        let tint = finish ?? (white.contains(body) ? .white : .silver)
        let dark = [Finish.black,.slate,.graphite,.spacegray].contains(tint)
        let metal = tint.iconTint
        let ink = NSColor(white:0.105,alpha:1)
        func shape(_ y:CGFloat,_ width:CGFloat,_ height:CGFloat,_ radius:CGFloat) -> NSBezierPath {
            let frame = NSRect(x:20-width/2,y:y,width:width,height:height)
            return NSBezierPath(roundedRect:frame,xRadius:radius,yRadius:radius)
        }
        func plate(_ p:NSBezierPath,_ color:NSColor) {
            color.setFill()
            p.fill()
            NSColor(white:0.45,alpha:0.54).setStroke()
            p.lineWidth = 0.6
            p.stroke()
        }
        func shell(_ w:CGFloat,_ h:CGFloat = 50,_ r:CGFloat = 3) {
            let p = shape(26-h/2,w,h,r)
            plate(p,metal)
            NSGradient(starting:.white.withAlphaComponent(0.27),ending:.black.withAlphaComponent(0.13))?
                .draw(in:p,angle:r < 3 ? 0 : 70)
        }
        func screen(_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ mono:Bool = false) {
            let glass = shape(y,w,h,1.5)
            let lcd = NSColor(srgbRed:0.74,green:0.8,blue:0.75,alpha:1)
            plate(glass,mono ? lcd : NSColor(srgbRed:0.055,green:0.10,blue:0.16,alpha:1))
            (mono ? ink : NSColor(srgbRed:0.13,green:0.68,blue:1,alpha:1)).setFill()
            let heights:[CGFloat] = [3,6,9,5,12,8,4,7,3]
            let step:CGFloat = w <= 20 ? 1.5 : 2
            for (i,v) in heights.enumerated() {
                let height = v * min(1,h/19)
                let rect = NSRect(x:19.5+CGFloat(i-4)*step,y:y+(h-height)/2,width:1,height:height)
                NSBezierPath(roundedRect:rect,xRadius:0.5,yRadius:0.5).fill()
            }
        }
        func wheel(_ y:CGFloat,_ d:CGFloat,_ shuffle:Bool = false) {
            let black = shuffle ? body == .shuffle4 : dark
            let ring:NSColor = tint == .u2 ? .systemRed : black ? ink : .white
            plate(shape(y-d/2,d,d,d/2),ring)
            let c = d * (shuffle ? 0.52 : 0.4)
            plate(shape(y-c/2,c,c,c/2),body == .shuffle4 ? ink : metal)
        }
        switch body {
        case .classic,.video:
            shell(30,50,body == .classic ? 4 : 2.5)
            screen(4,26,19.5); wheel(37,21)
        case .original,.original3,.original4,.photo:
            shell(31,50,4); screen(5,22,17,body != .photo)
            if body == .original3 {
                NSColor.systemOrange.setFill()
                for x in [9,15,21,27] { NSBezierPath(ovalIn:NSRect(x:x,y:24,width:3,height:3)).fill() }
                wheel(39,18)
            } else { wheel(36,body == .original ? 24 : 21) }
        case .mini: shell(28,50,1.5); screen(6,20,15,true); wheel(35,20)
        case .nano1,.nano2: shell(22,50,body == .nano1 ? 3 : 1); screen(6,18,14); wheel(35,17)
        case .nano3: shell(37); screen(4,31,23); wheel(38,18)
        case .nano4: shell(22,50,1.5); screen(4,18,26); wheel(40,15)
        case .nano5: shell(22,50,1.5); screen(3,18,30); wheel(42,14)
        case .nano6: shell(36,34,4); plate(shape(11,32,30,3),ink); screen(13,26,26)
        case .nano7,.touch:
            let touch = body == .touch
            shell(touch ? 25 : 27,50,4)
            plate(shape(2, touch ? 23 : 25,48,3),touch || dark ? ink : .white)
            screen(touch ? 6 : 5, touch ? 21 : 22,37)
            plate(shape(44,4.5,4.5,2.25),touch ? ink : metal)
        case .shuffle1: shell(13,50,1.5); wheel(10,10,true); NSColor.gray.setFill(); NSRect(x:14,y:40,width:12,height:0.6).fill()
        case .shuffle2: shell(38,26,2); wheel(26,22,true)
        case .shuffle3: shell(16,44,2); plate(shape(5,13,1.5,0.75),ink)
        case .shuffle4: shell(34,32,3); wheel(26,27,true)
        case .unknown: shell(28,36,5); screen(12,21,28)
        }
    }
}

private extension PlayerLook.Finish {
    var iconTint:NSColor {
        let colors:[Self:Int] = [.silver:0xD6D9E1,.black:0x17181E,.u2:0x17181E,.white:0xFAFBFF,
            .graphite:0x5E606A,.slate:0x363A46,.spacegray:0x838794,.stainless:0xABACB1,.blue:0x32ABE6,
            .green:0x92CE49,.purple:0x8B6DDC,.orange:0xFF8A29,.pink:0xF059A5,.red:0xD52039,
            .gold:0xE2BC83,.yellow:0xF5CD29]
        let rgb = colors[self] ?? 0xD6D9E1
        func channel(_ shift:Int) -> CGFloat { CGFloat((rgb >> shift) & 255) / 255 }
        return NSColor(srgbRed:channel(16),green:channel(8),blue:channel(0),alpha:1)
    }
}
