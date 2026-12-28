import PocketXRCore
import QuartzCore
import UIKit

/// Host render's record (HostRender): the pose a frame was drawn from, as a pixel code over the top two rows of the
/// glasses' picture, set in the same Core Animation transaction as the windows it describes, so both reach the same
/// frame. Exact pixels: one image pixel per screen pixel, no smoothing, over everything else.
final class HostRenderRecord: CALayer {
    private var frameNumber: UInt64 = 0
    private var lastWidth = 0
    private var tooLongSaid = false

    override init() {
        super.init()
        magnificationFilter = .nearest
        minificationFilter = .nearest
        isOpaque = true
        anchorPoint = .zero
        zPosition = 100_000
        isHidden = true
        actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Writes the record for a frame drawn from head pose [head] over a picture whose half angle tangents are [tanX]
    /// by [tanY]; [named]: the poses reach the glasses, so they warp with them, else the record says no turn and the
    /// frame is shown as drawn. [origin]: the screen's top left corner in the superlayer's points; [widthPt] the
    /// screen's width; [scale] its pixels per point.
    func show(head: Quat, tanX: Double, tanY: Double, named: Bool, origin: CGPoint, widthPt: CGFloat, scale: CGFloat) {
        let width = Int((widthPt * scale).rounded())
        frameNumber += 1
        let payload = HostRender.record(named ? head : .identity, tanX: Float(tanX), tanY: Float(tanY),
                                        poseNs: named ? HostRenderLink.shared.newestDeviceNs : 0,
                                        frame: frameNumber, named: named)
        guard let row = HostRender.row(payload, width: width), let image = Self.image(row, width: width) else {
            if !tooLongSaid {
                tooLongSaid = true
                AppLog.line("host render: a \(payload.count) byte record doesn't fit a \(width) pixel row")
            }
            isHidden = true
            return
        }
        if width != lastWidth {
            lastWidth = width
            AppLog.line("host render: the record over the top \(HostRender.recordRows) rows of a \(width) pixel wide picture")
        }
        contentsScale = scale
        frame = CGRect(x: origin.x, y: origin.y, width: widthPt, height: CGFloat(HostRender.recordRows) / scale)
        contents = image
        isHidden = false
    }

    func hide() {
        if !isHidden { isHidden = true }
    }

    /// One row of RGBA pixels as an image one pixel tall; the layer stretches it over both rows.
    private static func image(_ rgba: [UInt8], width: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: width, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
