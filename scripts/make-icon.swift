// Draws the app icon: an open gauge whose outer arc is the wearer's normal range.
// Usage: swift scripts/make-icon.swift Pulse/Assets.xcassets/AppIcon.appiconset
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let side = 1024.0

func color(_ hex: UInt32, _ alpha: Double = 1) -> CGColor {
    CGColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: alpha)
}

func draw(_ name: String, background: UInt32?, value: UInt32, track: UInt32, range: UInt32, dot: UInt32) throws {
    let opaque = background != nil
    guard let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { return }
    if let background { context.setFillColor(color(background)); context.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
    let centre = CGPoint(x: side / 2, y: side / 2 - 88)
    let start = 215.0, sweep = 250.0
    func arc(_ from: Double, _ to: Double, _ radius: Double, _ width: Double, _ stroke: CGColor) {
        context.setLineCap(.round); context.setLineWidth(width); context.setStrokeColor(stroke)
        context.addArc(center: centre, radius: radius, startAngle: (start - sweep * from) * .pi / 180,
                       endAngle: (start - sweep * to) * .pi / 180, clockwise: true)
        context.strokePath()
    }
    arc(0, 1, 268, 96, color(track))
    arc(0, 0.72, 268, 96, color(value))
    arc(0.50, 0.80, 372, 22, color(range))
    let angle = (start - sweep * 0.72) * .pi / 180
    context.setFillColor(color(dot))
    context.fillEllipse(in: CGRect(x: centre.x + 268 * cos(angle) - 25, y: centre.y + 268 * sin(angle) - 25, width: 50, height: 50))
    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    try image.representation(using: .png, properties: [:])!.write(to: folder.appending(path: name))
}

try draw("icon.png", background: 0x0C1714, value: 0x56D9A4, track: 0x1D3029, range: 0xF4F6F8, dot: 0x0C1714)
try draw("icon-dark.png", background: nil, value: 0x56D9A4, track: 0x22352E, range: 0xF4F6F8, dot: 0x0C1714)
try draw("icon-tinted.png", background: nil, value: 0xF2F2F2, track: 0x4A4A4A, range: 0xBDBDBD, dot: 0x202020)
let json = """
{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"},
{"appearances":[{"appearance":"luminosity","value":"dark"}],"filename":"icon-dark.png","idiom":"universal","platform":"ios","size":"1024x1024"},
{"appearances":[{"appearance":"luminosity","value":"tinted"}],"filename":"icon-tinted.png","idiom":"universal","platform":"ios","size":"1024x1024"}],
"info":{"author":"xcode","version":1}}
"""
try json.write(to: folder.appending(path: "Contents.json"), atomically: true, encoding: .utf8)
