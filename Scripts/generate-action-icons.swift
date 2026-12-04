import AppKit
import Foundation

// Transparent template artwork for the six action extensions, generated from SF Symbols.
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("ActionExtension/Assets.xcassets")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
let info: [String: Any] = ["author": "xcode", "version": 1]
try JSONSerialization.data(withJSONObject: ["info": info], options: [.prettyPrinted, .sortedKeys])
    .write(to: root.appendingPathComponent("Contents.json"))
for (name, symbol) in [("ActionAllowList", "checkmark.shield"), ("ActionBlacklist", "hand.raised"),
                       ("ActionShow", "eye"), ("ActionHide", "eye.slash"),
                       ("ActionEnable", "power"), ("ActionDisable", "pause.circle")] {
    let folder = root.appendingPathComponent(name + ".appiconset")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 700, weight: .regular)) else {
        fatalError("Missing SF Symbol: " + symbol)
    }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor.clear.setFill(); NSRect(x: 0, y: 0, width: 1024, height: 1024).fill()
    let ratio = min(760 / image.size.width, 760 / image.size.height)
    let size = NSSize(width: image.size.width * ratio, height: image.size.height * ratio)
    image.draw(in: NSRect(x: (1024-size.width)/2, y: (1024-size.height)/2, width: size.width, height: size.height))
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("Icon.png"))
    let contents: [String: Any] = ["images": [["filename": "Icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]], "info": info]
    try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        .write(to: folder.appendingPathComponent("Contents.json"))
}
print("Generated six action-extension template icon sets.")
