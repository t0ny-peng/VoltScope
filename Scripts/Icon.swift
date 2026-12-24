import AppKit

for (size, suffix) in [(16,"16x16"), (32,"16x16@2x"), (32,"32x32"), (64,"32x32@2x"),
                       (128,"128x128"), (256,"128x128@2x"), (256,"256x256"), (512,"256x256@2x"),
                       (512,"512x512"), (1024,"512x512@2x")] {
    let b = NSBitmapImageRep(bitmapDataPlanes: nil,pixelsWide:size,pixelsHigh:size,bitsPerSample:8,
        samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:b)
    let scale = CGFloat(size)/1024
    let tx = NSAffineTransform()
    tx.scale(by:scale)
    tx.concat()
    let bg = NSBezierPath(roundedRect:NSRect(x:90,y:90,width:844,height:844),xRadius:195,yRadius:195)
    NSGradient(starting:NSColor(red:0.07,green:0.12,blue:0.2,alpha:1),
        ending:NSColor(red:0.10,green:0.26,blue:0.31,alpha:1))!.draw(in:bg, angle:70)
    NSColor.white.withAlphaComponent(0.2).setStroke()
    bg.lineWidth = 9
    bg.stroke()
    let path = NSBezierPath()
    path.lineWidth = 60
    path.lineCapStyle = .round
    path.lineJoinStyle = .round
    path.move(to:NSPoint(x:200,y:510))
    for (x,y) in [(330,510),(430,740),(570,285),(685,510),(820,510)] {
        path.line(to:NSPoint(x:x,y:y))
    }
    NSColor(red:0.26,green:0.97,blue:0.83,alpha:1).setStroke()
    path.stroke()
    NSColor.systemOrange.setFill()
    NSBezierPath(ovalIn:NSRect(x:716,y:680,width:97,height:97)).fill()
    NSGraphicsContext.restoreGraphicsState()
    try b.representation(using:.png,properties:[:])!.write(to:
        URL(fileURLWithPath:".build/VoltScope.iconset/icon_\(suffix).png"))
}
