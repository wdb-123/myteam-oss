import AppKit

// Draw in a 100-point, top-left coordinate system. Small Dock sizes omit fine detail.
let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let ink = 0x13121b, gold = 0xf3ce96
func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16)/255, green: CGFloat(hex >> 8 & 255)/255,
            blue: CGFloat(hex & 255)/255, alpha: 1)
}
func tile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h), xRadius:r, yRadius:r)
}
func paint(_ p: NSBezierPath, _ fill: Int?, _ width: CGFloat = 0, _ edge: Int = ink) {
    if let fill { color(fill).setFill(); p.fill() }
    if width > 0 {
        p.lineWidth = width
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        color(edge).setStroke()
        p.stroke()
    }
}
func draw(_ n: Int) {
    let detail = n >= 64
    let base = tile(9,9,82,82,19)
    if detail {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width:0,height:-CGFloat(n)*0.018)
        shadow.shadowBlurRadius = CGFloat(n)*0.026
        shadow.shadowColor = color(ink).withAlphaComponent(0.35)
        shadow.set()
        paint(base, ink)
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGradient(starting:color(0x67edcf),ending:color(0x11818b))!.draw(in:base,angle:90)
    if detail { paint(tile(10,10,80,80,18),nil,0.65,0x93f6d5) }
    let tilt = NSAffineTransform()
    tilt.translateX(by:50, yBy:52)
    tilt.rotate(byDegrees:-15)
    tilt.translateX(by:-50, yBy:-52)
    tilt.concat()
    func mirrored(_ drawSide: () -> Void) {
        drawSide()
        NSGraphicsContext.saveGraphicsState()
        let t = NSAffineTransform()
        t.translateX(by:100,yBy:0)
        t.scaleX(by:-1,yBy:1)
        t.concat()
        drawSide()
        NSGraphicsContext.restoreGraphicsState()
    }
    mirrored {
        let ear = NSBezierPath()
        ear.move(to:.init(x:20,y:48))
        ear.curve(to:.init(x:23,y:19),controlPoint1:.init(x:16,y:37),controlPoint2:.init(x:18,y:21))
        ear.curve(to:.init(x:43,y:33),controlPoint1:.init(x:27,y:17),controlPoint2:.init(x:36,y:25))
        paint(ear,0x22212b,2.4)
        let inner = NSBezierPath()
        inner.move(to:.init(x:24,y:41))
        inner.curve(to:.init(x:25,y:24),controlPoint1:.init(x:22,y:35),controlPoint2:.init(x:23,y:25))
        inner.curve(to:.init(x:37,y:34),controlPoint1:.init(x:28,y:24),controlPoint2:.init(x:34,y:30))
        paint(inner,0xe6bf94)
    }
    let head = tile(17,26,66,56,28)
    NSGradient(starting:color(0x353542),ending:color(0x12121a))!.draw(in:head,angle:90)
    paint(head,nil,2.5)
    mirrored {
        let cheek = NSBezierPath()
        cheek.move(to:.init(x:50,y:61))
        cheek.curve(to:.init(x:21,y:50),controlPoint1:.init(x:27,y:63),controlPoint2:.init(x:30,y:49))
        cheek.curve(to:.init(x:50.5,y:79),controlPoint1:.init(x:16,y:66),controlPoint2:.init(x:31,y:79))
        paint(cheek,gold)
        let brow = NSBezierPath()
        brow.move(to:.init(x:44,y:44))
        brow.curve(to:.init(x:33,y:37),controlPoint1:.init(x:45,y:36),controlPoint2:.init(x:36,y:33))
        brow.curve(to:.init(x:44,y:44),controlPoint1:.init(x:32,y:41),controlPoint2:.init(x:39,y:44))
        paint(brow,gold)
        paint(tile(31,45,11,11,5.5),0x080810,detail ? 1 : 0,0x514754)
        paint(tile(33,46.5,4,4,2),0xffffff)
        if detail { paint(tile(37,52,2,2,1),0xb28368) }
    }
    paint(tile(35,56,30,21,10),0xffedce)
    mirrored {
        let smile = NSBezierPath()
        smile.move(to:.init(x:50,y:65))
        smile.curve(to:.init(x:41,y:68),controlPoint1:.init(x:49,y:71),controlPoint2:.init(x:43,y:71))
        paint(smile,nil,2)
    }
    let nose = NSBezierPath()
    nose.move(to:.init(x:50,y:66))
    nose.curve(to:.init(x:43,y:59),controlPoint1:.init(x:47,y:66),controlPoint2:.init(x:43,y:62))
    nose.curve(to:.init(x:57,y:59),controlPoint1:.init(x:43,y:54),controlPoint2:.init(x:57,y:54))
    nose.curve(to:.init(x:50,y:66),controlPoint1:.init(x:57,y:62),controlPoint2:.init(x:53,y:66))
    paint(nose,ink)
    if detail { paint(tile(46,57.5,7,2,1),0x787581) }
}

for size in [16,32,128,256,512] {
    for scale in [1,2] {
        let n = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)!
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.translateBy(x:0,y:CGFloat(n))
        ctx.scaleBy(x:CGFloat(n)/100,y:-CGFloat(n)/100)
        draw(n)
        NSGraphicsContext.restoreGraphicsState()
        let filename = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(filename))
    }
}
