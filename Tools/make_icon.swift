// 画应用图标：swift make_icon.swift <输出.png>（1024×1024）
import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024

guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
    fatalError("无法创建画布")
}
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// 底板：圆角方块 + 蓝色渐变
let card = NSRect(x: 100, y: 100, width: 824, height: 824)
let cardPath = NSBezierPath(roundedRect: card, xRadius: 185, yRadius: 185)
let top = NSColor(srgbRed: 0.36, green: 0.66, blue: 1.00, alpha: 1)
let bottom = NSColor(srgbRed: 0.16, green: 0.38, blue: 0.93, alpha: 1)
NSGradient(starting: bottom, ending: top)!.draw(in: cardPath, angle: 90)

// 三行清单：前两行已勾选，第三行未勾选
let rows: [(y: CGFloat, width: CGFloat, checked: Bool)] = [
    (690, 370, true),
    (512, 290, true),
    (334, 330, false),
]
let centerX: CGFloat = 292
let radius: CGFloat = 60

for row in rows {
    let circleRect = NSRect(x: centerX - radius, y: row.y - radius, width: radius * 2, height: radius * 2)
    if row.checked {
        NSColor.white.setFill()
        NSBezierPath(ovalIn: circleRect).fill()
        let check = NSBezierPath()
        check.lineWidth = 22
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        check.move(to: NSPoint(x: centerX - 27, y: row.y + 1))
        check.line(to: NSPoint(x: centerX - 8, y: row.y - 19))
        check.line(to: NSPoint(x: centerX + 28, y: row.y + 22))
        bottom.setStroke()
        check.stroke()
    } else {
        let ring = NSBezierPath(ovalIn: circleRect.insetBy(dx: 10, dy: 10))
        ring.lineWidth = 20
        NSColor.white.setStroke()
        ring.stroke()
    }
    let bar = NSRect(x: 400, y: row.y - 23, width: row.width, height: 46)
    NSColor.white.withAlphaComponent(row.checked ? 0.55 : 1).setFill()
    NSBezierPath(roundedRect: bar, xRadius: 23, yRadius: 23).fill()
}

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else { fatalError("无法导出 PNG") }
try data.write(to: URL(fileURLWithPath: output))
print("icon -> \(output)")
