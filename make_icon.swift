import AppKit
// Uso: swift make_icon.swift <logo.svg> <salida.iconset>
let logo = NSImage(contentsOfFile: CommandLine.arguments[1])!
let out = CommandLine.arguments[2]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()
    let rect = NSRect(x: s*0.06, y: s*0.06, width: s*0.88, height: s*0.88)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s*0.2, yRadius: s*0.2)
    NSGradient(colors: [NSColor(red: 0.08, green: 0.07, blue: 0.13, alpha: 1), NSColor(red: 0.03, green: 0.03, blue: 0.05, alpha: 1)])!.draw(in: bg, angle: -90)
    let grad = NSGradient(colors: [NSColor(red: 0.55, green: 0.36, blue: 0.97, alpha: 1), NSColor(red: 1, green: 0.24, blue: 0.51, alpha: 1), NSColor(red: 1, green: 0.55, blue: 0.2, alpha: 1)])!
    // Logo con degradado: se pinta el degradado y se recorta con el alfa del SVG.
    let lh = s * 0.52, lw = lh * logo.size.width / logo.size.height
    let lr = NSRect(x: (s - lw) / 2, y: (s - lh) / 2, width: lw, height: lh)
    let pad = ceil(s * 0.02)
    let big = NSRect(x: lr.minX - pad, y: lr.minY - pad, width: lr.width + 2*pad, height: lr.height + 2*pad)
    let tinted = NSImage(size: big.size)
    tinted.lockFocus()
    logo.draw(in: NSRect(x: pad, y: pad, width: lr.width, height: lr.height))
    NSGraphicsContext.current?.compositingOperation = .sourceIn
    grad.draw(in: NSRect(origin: .zero, size: big.size), angle: 0)
    NSGraphicsContext.current?.compositingOperation = .sourceOver
    tinted.unlockFocus()
    tinted.draw(in: big)
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    return rep.representation(using: .png, properties: [:])!
}
for (name, px) in [("16",16),("16@2x",32),("32",32),("32@2x",64),("128",128),("128@2x",256),("256",256),("256@2x",512),("512",512),("512@2x",1024)] {
    let n = name.replacingOccurrences(of: "@2x", with: "")
    let file = name.contains("@2x") ? "icon_\(n)x\(n)@2x.png" : "icon_\(n)x\(n).png"
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/\(file)"))
}
