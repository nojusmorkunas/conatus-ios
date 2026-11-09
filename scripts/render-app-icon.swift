// Renders the Conatus stairs mark (brand/conatus-symbol.svg) as full-bleed 1024px iOS app icons.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor {
  CGColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: a)
}

func mark() -> CGPath {
  let p = CGMutablePath()
  // In the symbol's 256-unit space, y down.
  p.addRoundedRect(in: CGRect(x: 88, y: 102, width: 136, height: 52), cornerWidth: 14, cornerHeight: 14)
  p.addRoundedRect(in: CGRect(x: 32, y: 168, width: 192, height: 52), cornerWidth: 14, cornerHeight: 14)
  p.addRoundedRect(in: CGRect(x: 144, y: 36, width: 80, height: 52), cornerWidth: 14, cornerHeight: 14)
  p.addRoundedRect(in: CGRect(x: 158, y: 50, width: 52, height: 24), cornerWidth: 3, cornerHeight: 3)
  return p
}

func render(_ name: String, background: CGColor?, ink: CGColor) {
  let size = 1024
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let info = background == nil ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
  let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)!
  if let background { ctx.setFillColor(background); ctx.fill(CGRect(x: 0, y: 0, width: size, height: size)) }
  // Flip to y-down, then the app-icon placement from brand/symbol/conatus-symbol-app-icon.svg.
  ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 4, y: -4)
  ctx.translateBy(x: 22.14, y: 22.14); ctx.scaleBy(x: 0.827, y: 0.827)
  ctx.addPath(mark()); ctx.setFillColor(ink); ctx.fillPath(using: .evenOdd)
  let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(name)
  let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
}

render("AppIcon.png", background: hex(0xF8EEE2), ink: hex(0x171717))
render("AppIcon-Dark.png", background: nil, ink: hex(0xFAFAFA))
render("AppIcon-Tinted.png", background: nil, ink: hex(0xFFFFFF))
