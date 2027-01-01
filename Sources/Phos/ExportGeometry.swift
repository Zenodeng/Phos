import CoreImage
import Foundation

/// Both passes use the same pixel rounding as the writer. Super-resolution
/// runs before the late crop, other exports may also downsample early.
enum ExportGeometry {
    static func photo(_ input: CIImage, aspect: String, edge: Int) -> CIImage {
        let cropped = aspect == "none" ? input : Engine.centerCropToAspect(input, cropAspect: aspect)
        return edge > 0 ? Engine.downscaleToMaxLongEdge(cropped, maxLongEdge: edge) : cropped
    }

    static func finished(_ input: CIImage, settings: ExportSettings) -> CIImage {
        guard settings.photoFrame.enabled, settings.photoFrame.limitFinishedSize else { return input }
        return Engine.downscaleToMaxLongEdge(input, maxLongEdge: settings.maxLongEdge)
    }

    /// Resolve the *real* export source for a batch preview. Camera RAW image
    /// bounds may differ from EXIF, an embedded thumbnail or a rotated preview.
    static func batchSource(_ url: URL, params: EditParams,
                            shouldCancel: @escaping @Sendable () -> Bool) -> CIImage? {
        let cameraSpace = params.rawDecoderMode == .libRaw && LibRawEngine.shared.isAvailable
            && (DCPProfileEngine.loadProfile(id: params.cameraProfileName)?.hasCameraMatrix == true)
        return Engine.decode(url, rawEmbeddedLensCorrection: params.rawEmbeddedLensCorrection,
                             rawDecoderMode: params.rawDecoderMode, libRawHighlightMode: params.libRawHighlightMode,
                             useCameraSpace: cameraSpace, sceneLinear: params.colorScience == .sceneOpenDRT,
                             neutralTone: params.lrCompatibleTone, shouldCancel: shouldCancel)
    }

    struct Size: Equatable, Sendable {
        let width: Int
        let height: Int
        var text: String { "\(width) × \(height) px" }
    }

    /// Capture once off the main thread when the first target changes. A
    /// numeric keystroke must not reload RAW, run Vision or read EXIF again.
    struct Source: Sendable {
        let extent: CGRect
        let metadata: PhotoFrameMetadata
        let doubles: Bool

        init?(image: CIImage, params: EditParams, metadata: PhotoFrameMetadata) {
            let e = Engine.geometry(image, params).extent
            guard !e.isEmpty, !e.isInfinite, !e.isNull, e.width.isFinite, e.height.isFinite else { return nil }
            self.extent = e
            self.metadata = metadata
            doubles = params.superResolution && e.width >= 2 && e.height >= 2
        }

        func size(for settings: ExportSettings) -> Size {
            // A solid CIImage computes extents only, without allocating pixel
            // buffers. Rendering and preview share crop, resample and frame math.
            var image = CIImage(color: .black).cropped(to: extent)
            if doubles {
                image = CIImage(color: .black).cropped(to: CGRect(
                    x: 0, y: 0, width: (extent.width * 2).rounded(), height: (extent.height * 2).rounded()))
            } else {
                image = ExportGeometry.photo(image, aspect: settings.cropAspect, edge: settings.maxLongEdge)
            }
            image = ExportGeometry.photo(image, aspect: settings.cropAspect, edge: settings.maxLongEdge)
            let frame = settings.photoFrame
            if frame.enabled, image.extent.width >= 2, image.extent.height >= 2 {
                let layout = PhotoFrameRenderer.layout(for: image.extent, settings: frame, metadata: metadata)
                image = CIImage(color: .black).cropped(to: CGRect(
                    x: 0, y: 0, width: layout.canvasWidth, height: layout.canvasHeight))
            }
            let bounds = ExportGeometry.finished(image, settings: settings).extent.integral
            return Size(width: Int(bounds.width), height: Int(bounds.height))
        }
    }
}
