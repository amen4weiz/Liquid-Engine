import AppKit

func tint(_ hex: Int, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func p(_ x: Int, _ y: Int) -> NSPoint { .init(x: x, y: y) }
func plate(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    let x = rect.minX, y = rect.minY, w = rect.width, h = rect.height, r = radius
    let a = r * 0.67
    path.move(to:.init(x:x+r,y:y))
    path.line(to:.init(x:x+w-r,y:y))
    path.curve(to:.init(x:x+w,y:y+r),controlPoint1:.init(x:x+w-r+a,y:y),controlPoint2:.init(x:x+w,y:y+r-a))
    path.line(to:.init(x:x+w,y:y+h-r))
    path.curve(to:.init(x:x+w-r,y:y+h),controlPoint1:.init(x:x+w,y:y+h-r+a),controlPoint2:.init(x:x+w-r+a,y:y+h))
    path.line(to:.init(x:x+r,y:y+h))
    path.curve(to:.init(x:x,y:y+h-r),controlPoint1:.init(x:x+r-a,y:y+h),controlPoint2:.init(x:x,y:y+h-r+a))
    path.line(to:.init(x:x,y:y+r))
    path.curve(to:.init(x:x+r,y:y),controlPoint1:.init(x:x,y:y+r-a),controlPoint2:.init(x:x+r-a,y:y))
    path.close()
    return path
}

func fill(_ path: NSBezierPath, _ colors: [Int], _ angle: CGFloat = -90) {
    NSGradient(colors: colors.map { tint($0) })!.draw(in: path, angle: angle)
}

func art(_ context: CGContext, _ dark: Bool, _ n: Int) {
    let r = NSRect(x: 87, y: 87, width: 850, height: 850)
    let tile = plate(r, 258)
    let scale = Double(n)/1024
    func cast(_ path: NSBezierPath, _ opacity: Double, _ drop: Double, _ blur: Double) {
        context.saveGState()
        context.setShadow(offset: .init(width:0,height: -drop*scale),blur:blur*scale,color:tint(0x001333,opacity).cgColor)
        tint(0x263545,opacity).setFill()
        path.fill()
        context.restoreGState()
    }
    cast(tile,0.26,9,20)
    fill(tile, dark ? [0x36383c,0x242528,0x131417] : [0xffffff,0xf6f7fa,0xe5e8ee])
    context.saveGState()
    tile.addClip()
    tint(0xffffff,dark ? 0.16 : 0.93).setStroke()
    tile.lineWidth = 9
    tile.stroke()
    context.restoreGState()

    context.saveGState()
    context.translateBy(x:495,y:551)
    context.rotate(by: 0.16)
    context.translateBy(x:-495,y:-551)
    let back = plate(.init(x:212,y:349,width:561,height:422),90)
    cast(back,dark ? 0.40 : 0.18,13,23)
    fill(back,dark ? [0x8de8eb,0x1ca3be,0x05567c] : [0x4fe2df,0x13b7ce,0x0d8099],-55)
    tint(0xffffff,0.45).setStroke()
    back.lineWidth = 5
    back.stroke()
    context.restoreGState()

    let front = plate(.init(x:234,y:247,width:595,height:447),90)
    cast(front,dark ? 0.65 : 0.34,19,32)
    cast(front,0.14,3,7)
    context.saveGState()
    front.addClip()
    fill(front,dark ? [0x21347a,0x4470d2,0x91ceff] : [0x1278f7,0x50acff,0xd7f8ff])
    let sun = NSBezierPath(ovalIn: NSRect(x:322,y:506,width:107,height:107))
    fill(sun,dark ? [0xc9faff,0x8eeeff] : [0xffffff,0xf5fdff])
    let far = NSBezierPath()
    far.move(to:p(209,356))
    far.curve(to:p(613,497),controlPoint1:p(408,317),controlPoint2:p(501,441))
    far.curve(to:p(858,551),controlPoint1:p(708,551),controlPoint2:p(772,553))
    far.line(to:p(858,208)); far.line(to:p(209,208)); far.close()
    fill(far,dark ? [0x79f7ee,0x16a8cf,0x05508e] : [0x9ff8ef,0x34dce7,0x028cdd],-108)
    let near = NSBezierPath()
    near.move(to:p(203,478))
    near.curve(to:p(605,364),controlPoint1:p(426,492),controlPoint2:p(447,377))
    near.curve(to:p(882,423),controlPoint1:p(709,355),controlPoint2:p(787,403))
    near.line(to:p(882,181)); near.line(to:p(203,181)); near.close()
    fill(near,dark ? [0x46adff,0x1664f7,0x142daa] : [0x1e99ff,0x1465f5,0x1e35d1],-62)
    front.lineWidth=7
    tint(0xffffff,0.45).setStroke()
    front.stroke()
    context.restoreGState()
}

for dark in [false, true] {
    let name = dark ? "LiquidEngineDark" : "LiquidEngineLight"
    let dir = URL(fileURLWithPath: ".build/\(name).iconset", isDirectory:true)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    for edge in [16,32,128,256,512] {
        for dpi in [1,2] {
            let n = edge*dpi
            let image = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
            let context = NSGraphicsContext(bitmapImageRep:image)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
            art(context.cgContext, dark, n)
            NSGraphicsContext.restoreGraphicsState()
            let suffix = dpi == 2 ? "@2x" : ""
            let data = image.representation(using:.png,properties:[:])!
            try data.write(to:dir.appendingPathComponent("icon_\(edge)x\(edge)\(suffix).png"))
            if n == 256 { try data.write(to:URL(fileURLWithPath: "Icons/\(name).png")) }
        }
    }
}
