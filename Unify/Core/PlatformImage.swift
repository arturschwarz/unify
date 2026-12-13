import CoreGraphics

// A decoded picture, as each platform's views take it.
#if os(macOS)
import AppKit

typealias PlatformImage = NSImage

extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    var cgImageValue: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
}
#else
import UIKit

typealias PlatformImage = UIImage

extension UIImage {
    var cgImageValue: CGImage? { cgImage }
}
#endif
