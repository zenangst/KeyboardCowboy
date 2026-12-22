import SwiftUI

@MainActor
final class CommandIconArtwork {
  static let shared = CommandIconArtwork()
  private let cache = NSCache<NSString, CGImage>()

  init() {
    cache.countLimit = 128
  }

  func image(for key: String, load: () -> NSImage) -> Image {
    if let image = cache.object(forKey: key as NSString) { return Image(decorative: image, scale: 1) }
    let icon = load()
    guard let image = fittedIcon(icon) else { return Image(nsImage: icon) }

    cache.setObject(image, forKey: key as NSString)
    return Image(decorative: image, scale: 1)
  }

  // Workspace icons include transparent margins that vary by app and file type.
  private func fittedIcon(_ icon: NSImage) -> CGImage? {
    let samples = 64
    let canvas = CGRect(x: 0, y: 0, width: samples, height: samples)
    var rect = canvas
    guard let source = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil),
          let mask = CGContext(
            data: nil, width: samples, height: samples, bitsPerComponent: 8, bytesPerRow: samples,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue,
          ), let data = mask.data else { return nil }

    mask.draw(source, in: canvas)
    let alpha = data.assumingMemoryBound(to: UInt8.self)
    var bounds = CGRect.null
    // Ignore faint drop shadows when measuring the artwork.
    let threshold = UInt8(0.3 * Double(UInt8.max))
    for index in 0 ..< (samples * samples) where alpha[index] > threshold {
      bounds = bounds.union(CGRect(x: index % samples, y: index / samples, width: 1, height: 1))
    }
    let scale = CGAffineTransform(
      scaleX: CGFloat(source.width) / canvas.width,
      y: CGFloat(source.height) / canvas.height,
    )
    return bounds.isNull ? nil : source.cropping(to: bounds.applying(scale))
  }
}
