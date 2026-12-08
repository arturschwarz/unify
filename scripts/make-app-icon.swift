#!/usr/bin/env swift
// Builds Unify's app icon from the Android launcher icon.
//
//   swift scripts/make-app-icon.swift path/to/ic_launcher_foreground.png
//
// The Android icon is adaptive: a 108 dp layer of which the launcher shows the inner 72 dp. That
// visible part is cropped, scaled into macOS's icon grid (an 824 pt rounded square on a 1024 pt
// canvas, with the standard drop shadow) and written at every size the asset catalog needs.
import AppKit
import CoreGraphics

guard let source = CommandLine.arguments.dropFirst().first else {
    fatalError("Usage: swift scripts/make-app-icon.swift path/to/ic_launcher_foreground.png")
}
let output = "Unify/Assets.xcassets/AppIcon.appiconset"

guard let provider = CGDataProvider(filename: source),
      let foreground = CGImage(pngDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
    fatalError("Cannot read \(source)")
}

// The visible part of the adaptive icon: the inner 72 of 108 dp.
let side = CGFloat(min(foreground.width, foreground.height))
let visible = (side * 72 / 108).rounded()
let origin = ((side - visible) / 2).rounded()
guard let artwork = foreground.cropping(to: CGRect(x: origin, y: origin, width: visible, height: visible)) else {
    fatalError("Cannot crop the icon")
}

/// The icon at [pixels] × [pixels]: the artwork clipped to the macOS rounded square, with its shadow.
func render(_ pixels: Int) -> Data {
    let scale = CGFloat(pixels) / 1024
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .high
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185.4, cornerHeight: 185.4, transform: nil)
    // Apple's template shadow: 28 pt blur, 12 pt down, black at 50 %.
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.5))
    context.addPath(shape)
    context.setFillColor(CGColor(srgbRed: 0x05 / 255, green: 0x06 / 255, blue: 0x0A / 255, alpha: 1))
    context.fillPath()
    context.restoreGState()
    context.addPath(shape)
    context.clip()
    context.draw(artwork, in: tile)
    let image = context.makeImage()!
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let sizes: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
var images = [[String: String]]()
for (points, scale) in sizes {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try render(points * scale).write(to: URL(fileURLWithPath: "\(output)/\(name)"))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: "\(output)/Contents.json"))
let catalog = "Unify/Assets.xcassets/Contents.json"
if !FileManager.default.fileExists(atPath: catalog) {
    try #"{"info":{"author":"xcode","version":1}}"#.write(toFile: catalog, atomically: true, encoding: .utf8)
}
print("Wrote \(sizes.count) icons to \(output) from \(source) (visible crop \(Int(visible)) px)")
