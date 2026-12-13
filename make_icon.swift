import AppKit
// Uso: swift make_icon.swift <salida.iconset>
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()
    let rect = NSRect(x: s*0.06, y: s*0.06, width: s*0.88, height: s*0.88)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s*0.2, yRadius: s*0.2)
    NSGradient(colors: [NSColor(red: 0.08, green: 0.07, blue: 0.13, alpha: 1), NSColor(red: 0.03, green: 0.03, blue: 0.05, alpha: 1)])!.draw(in: bg, angle: -90)
    let grad = NSGradient(colors: [NSColor(red: 0.55, green: 0.36, blue: 0.97, alpha: 1), NSColor(red: 1, green: 0.24, blue: 0.51, alpha: 1), NSColor(red: 1, green: 0.55, blue: 0.2, alpha: 1)])!
    let heights: [CGFloat] = [0.18, 0.34, 0.54, 0.7, 0.46, 0.3, 0.16]
    let bw = s*0.07, gap = s*0.035
    let total = CGFloat(heights.count) * bw + CGFloat(heights.count - 1) * gap
    var x = (s - total) / 2
    for h in heights {
        let bh = s * h * 0.8
        let r = NSBezierPath(roundedRect: NSRect(x: x, y: (s - bh)/2, width: bw, height: bh), xRadius: bw/2, yRadius: bw/2)
        grad.draw(in: r, angle: 0)
        x += bw + gap
    }
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16",16),("16@2x",32),("32",32),("32@2x",64),("128",128),("128@2x",256),("256",256),("256@2x",512),("512",512),("512@2x",1024)] {
    let n = name.replacingOccurrences(of: "@2x", with: "")
    let file = name.contains("@2x") ? "icon_\(n)x\(n)@2x.png" : "icon_\(n)x\(n).png"
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/\(file)"))
}
