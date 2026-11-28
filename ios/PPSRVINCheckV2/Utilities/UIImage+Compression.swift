import UIKit

extension UIImage {
    /// Re-encodes the image as JPEG to cut its in-memory footprint.
    ///
    /// Only the single result screenshot used to be compressed. Every failure
    /// capture was retained at full size, and these are full-page images of a tall
    /// page — with capture now on by default and eight sessions running at once,
    /// that is the fastest way to be killed for memory. Compression is applied to
    /// every capture instead.
    ///
    /// - Parameter quality: JPEG quality, 0...1.
    /// - Returns: The compressed image, or `self` if re-encoding fails.
    func compressedForStorage(quality: CGFloat = 0.4) -> UIImage {
        guard let data = jpegData(compressionQuality: quality),
              let image = UIImage(data: data) else {
            return self
        }
        return image
    }

    /// Draws a smaller copy for use in a list row or a small preview.
    ///
    /// Handing a full capture to a 96-point cell does not make it cheap: the view
    /// still decodes the whole bitmap and holds it. Drawing a copy at the size it
    /// will actually be shown at, once, costs a fraction of that and can be kept
    /// instead of the original.
    ///
    /// - Parameter width: Target width in points. An image already narrower than
    ///   this is returned unchanged rather than blown up.
    func downsampled(toWidth width: CGFloat) -> UIImage {
        guard size.width > width, size.width > 0, width > 0 else { return self }

        let scaledHeight = (size.height * width / size.width).rounded()
        let target = CGSize(width: width.rounded(), height: max(1, scaledHeight))

        let format = UIGraphicsImageRendererFormat.default()
        // 1.00x on purpose. The point is to stop carrying a bitmap several times
        // wider than anything on screen needs.
        format.scale = 1
        format.opaque = true

        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
