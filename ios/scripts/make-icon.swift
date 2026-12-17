// Draws the app icon: `swift ios/scripts/make-icon.swift <out.png>`. iOS rounds the corners itself.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpaceCreateDeviceRGB()
// No alpha channel: app icons must be opaque.
let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [red, green, blue, alpha])!
}

// Background: deep blue to near black, top left to bottom right (CoreGraphics' origin is bottom left).
let gradient = CGGradient(colorsSpace: space, colors: [color(0.08, 0.18, 0.38), color(0.02, 0.03, 0.08)] as CFArray, locations: [0, 1])!
context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

context.setLineCap(.round)
context.setLineJoin(.round)

// Prompt chevron ">".
context.setStrokeColor(color(0.30, 0.95, 0.55))
context.setLineWidth(80)
context.move(to: CGPoint(x: 240, y: 660))
context.addLine(to: CGPoint(x: 450, y: 480))
context.addLine(to: CGPoint(x: 240, y: 300))
context.strokePath()

// Cursor "_".
context.setFillColor(color(1, 1, 1))
context.addPath(CGPath(roundedRect: CGRect(x: 520, y: 263, width: 270, height: 76), cornerWidth: 38, cornerHeight: 38, transform: nil))
context.fillPath()

// Signal arcs, top right: the session is somewhere else.
let center = CGPoint(x: 690, y: 640)
for (radius, alpha) in [(CGFloat(100), CGFloat(0.95)), (CGFloat(180), CGFloat(0.55))] {
    context.setStrokeColor(color(1, 1, 1, alpha))
    context.setLineWidth(46)
    context.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi / 2, clockwise: false)
    context.strokePath()
}
context.setFillColor(color(1, 1, 1))
context.fillEllipse(in: CGRect(x: center.x - 26, y: center.y - 26, width: 52, height: 52))

let url = URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL
let destination = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(destination, context.makeImage()!, nil)
guard CGImageDestinationFinalize(destination) else { fatalError("cannot write \(url)") }
