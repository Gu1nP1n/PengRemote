import AppKit

// Draws the disk image window background, 640 × 500 points, at 1x and 2x.
let output = URL(fileURLWithPath:CommandLine.arguments[1])
let size = NSSize(width:640,height:500)
for scale in [1,2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:640*scale,pixelsHigh:500*scale,bitsPerSample:8,samplesPerPixel:4,
                                  hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
    // Finder draws labels black or white depending on the system appearance. A mid tone suits both.
    NSGradient(starting:NSColor(srgbRed:0.50,green:0.57,blue:0.67,alpha:1),
               ending:NSColor(srgbRed:0.33,green:0.39,blue:0.49,alpha:1))!.draw(in:NSRect(origin:.zero,size:size),angle:-90)
    let gold = NSColor(srgbRed:1,green:0.75,blue:0.35,alpha:1)
    for x in [170.0,470.0] {
        NSColor.white.withAlphaComponent(0.10).setFill()
        NSBezierPath(roundedRect:NSRect(x:x-85,y:195,width:170,height:180),xRadius:26,yRadius:26).fill()
    }
    let arrow = NSBezierPath()
    arrow.move(to:NSPoint(x:287,y:292)); arrow.line(to:NSPoint(x:349,y:292))
    arrow.move(to:NSPoint(x:330,y:312)); arrow.line(to:NSPoint(x:351,y:292)); arrow.line(to:NSPoint(x:330,y:272))
    arrow.lineWidth = 7; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    gold.setStroke(); arrow.stroke()
    let center = NSMutableParagraphStyle(); center.alignment = .center
    func text(_ value: String, _ y: Double, _ font: NSFont, _ alpha: Double) {
        value.draw(in:NSRect(x:0,y:y,width:640,height:32),withAttributes:[.font:font,.paragraphStyle:center,
            .foregroundColor:NSColor.white.withAlphaComponent(alpha)])
    }
    text("Перетащите PengRemote в «Программы»",432,.systemFont(ofSize:21,weight:.semibold),1)
    text("Drag PengRemote to Applications",406,.systemFont(ofSize:14,weight:.medium),0.85)
    text("macOS не открывает приложение? Нажмите «Готово», затем откройте",136,.systemFont(ofSize:13,weight:.medium),1)
    text("Системные настройки → Конфиденциальность и безопасность → «Всё равно открыть»",116,.systemFont(ofSize:13,weight:.semibold),1)
    text("If macOS blocks the app, click Done, then open",80,.systemFont(ofSize:12,weight:.regular),0.88)
    text("System Settings → Privacy & Security → Open Anyway",62,.systemFont(ofSize:12,weight:.medium),0.88)
    text("Продолжайте, только если доверяете источнику · Continue only if you trust the source",26,.systemFont(ofSize:11,weight:.regular),0.8)
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using:.png,properties:[:])!.write(to:output.appendingPathComponent(scale == 1 ? "background.png" : "background@2x.png"))
}
