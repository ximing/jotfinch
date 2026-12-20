import AppKit

// Draw the bird from vector geometry at each icon resolution, including Retina.
let target = URL(fileURLWithPath: CommandLine.arguments[1])
func pigment(_ rgb: UInt32) -> NSColor {
    NSColor(srgbRed:CGFloat((rgb>>16)&255)/255, green:CGFloat((rgb>>8)&255)/255,
            blue:CGFloat(rgb&255)/255, alpha:1)
}
func icon(_ side: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,bitsPerSample:8,
                                  samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                  colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let context = NSGraphicsContext(bitmapImageRep:bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(side)/1024
    context.cgContext.scaleBy(x:scale,y:scale)
    let panel = NSBezierPath(roundedRect:NSRect(x:96,y:96,width:832,height:832),xRadius:186,yRadius:186)
    NSGradient(starting: pigment(0xFFFDF3),ending:pigment(0xFFEFBE))!.draw(in:panel,angle:-90)
    let ink = pigment(0x353524)
    let bird = NSBezierPath()
    bird.move(to:NSPoint(x:180,y:636))
    bird.line(to:NSPoint(x:464,y:522))
    bird.curve(to:NSPoint(x:765,y:584),controlPoint1:NSPoint(x:496,y:774),controlPoint2:NSPoint(x:746,y:756))
    bird.curve(to:NSPoint(x:488,y:290),controlPoint1:NSPoint(x:785,y:431),controlPoint2:NSPoint(x:660,y:290))
    bird.curve(to:NSPoint(x:180,y:636),controlPoint1:NSPoint(x:390,y:297),controlPoint2:NSPoint(x:242,y:471))
    NSGradient(starting:pigment(0xFFCD35),ending:pigment(0xEE9122))!.draw(in:bird,angle:-90)
    let wing = NSBezierPath()
    wing.move(to:NSPoint(x:250,y:546))
    wing.line(to:NSPoint(x:446,y:438))
    wing.line(to:NSPoint(x:589,y:581))
    wing.line(to:NSPoint(x:446,y:363))
    wing.close()
    ink.setFill()
    wing.fill()
    NSBezierPath(ovalIn:NSRect(x:651,y:584,width:48,height:48)).fill()
    let beak = NSBezierPath()
    beak.move(to:NSPoint(x:749,y:590))
    beak.line(to:NSPoint(x:864,y:552))
    beak.line(to:NSPoint(x:752,y:513))
    beak.close()
    beak.fill()
    let line = NSBezierPath()
    line.move(to:NSPoint(x:272,y:247))
    line.line(to:NSPoint(x:744,y:247))
    line.lineWidth = 32
    line.lineCapStyle = .round
    ink.setStroke()
    line.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using:.png,properties:[:])!
}
for width in [16,32,128,256,512] {
    for factor in [1,2] {
        let name = "icon_\(width)x\(width)" + (factor == 1 ? "" : "@2x") + ".png"
        try icon(width * factor).write(to:target.appendingPathComponent(name))
    }
}
