import AppKit

let target = URL(fileURLWithPath: CommandLine.arguments[1])
// Render the same transparent finch layer as the HarmonyOS launcher.
let media = URL(fileURLWithPath: "../harmony/AppScope/resources/base/media")
let paper = NSImage(contentsOf: media.appendingPathComponent("finch_background.png"))!
let bird = NSImage(contentsOf: media.appendingPathComponent("finch_foreground.png"))!

func icon(_ side: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:side,pixelsHigh:side,bitsPerSample:8,
                                  samplesPerPixel:4,hasAlpha:true,isPlanar:false,
                                  colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let context = NSGraphicsContext(bitmapImageRep:bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    let scale = CGFloat(side)/1024
    context.cgContext.scaleBy(x:scale,y:scale)
    let panel = NSRect(x:96, y:96, width:832, height:832)
    NSBezierPath(roundedRect:panel, xRadius:186, yRadius:186).addClip()
    context.imageInterpolation = .high
    for layer in [paper, bird] {
        layer.draw(in:panel, from:.zero, operation:.sourceOver, fraction:1)
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using:.png,properties:[:])!
}
for width in [16,32,128,256,512] {
    for factor in [1,2] {
        let name = "icon_\(width)x\(width)" + (factor == 1 ? "" : "@2x") + ".png"
        try icon(width * factor).write(to:target.appendingPathComponent(name))
    }
}
