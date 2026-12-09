import CoreImage
import CoreMedia
import UIKit
import VideoToolbox

/// Turns glasses video frames into images.
///
/// The glasses stream compressed HEVC (`.hvc1`): about a tenth of the Wi-Fi
/// bandwidth of raw frames, and — unlike raw — it keeps streaming while the app
/// is in the background (phone in your pocket). HEVC frames depend on earlier
/// frames, so every frame goes through one VideoToolbox session (hardware
/// decoding), and frames that can't be decoded yet (before the first keyframe)
/// are simply skipped. Raw frames, if any arrive, are converted directly.
/// Thread-safe: call from the SDK's frame callback.
final class GlassesFrameDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?
    private let ciContext = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])

    private final class Output: @unchecked Sendable { var buffer: CVImageBuffer? }

    func image(from sample: CMSampleBuffer) -> UIImage? {
        // Raw / already-decoded frame
        if let pixels = CMSampleBufferGetImageBuffer(sample) {
            return render(pixels)
        }
        guard CMSampleBufferGetDataBuffer(sample) != nil,
              let fmt = CMSampleBufferGetFormatDescription(sample) else { return nil }

        lock.lock()
        defer { lock.unlock() }

        if let current = format, !CMFormatDescriptionEqual(current, otherFormatDescription: fmt) {
            reset()
        }
        if session == nil {
            var newSession: VTDecompressionSession?
            let attributes = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
            let status = VTDecompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                formatDescription: fmt,
                decoderSpecification: nil,
                imageBufferAttributes: attributes,
                outputCallback: nil,
                decompressionSessionOut: &newSession
            )
            guard status == noErr, let newSession else { return nil }
            session = newSession
            format = fmt
        }
        guard let session else { return nil }

        // Synchronous decode: the handler runs before DecodeFrame returns.
        let output = Output()
        let status = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [],
            infoFlagsOut: nil
        ) { decodeStatus, _, imageBuffer, _, _ in
            if decodeStatus == noErr { output.buffer = imageBuffer }
        }
        if status == kVTInvalidSessionErr {
            reset()
            return nil
        }
        guard status == noErr, let pixels = output.buffer else { return nil }
        return render(pixels)
    }

    /// CPU only: with the phone locked iOS forbids GPU work, and a GPU-backed
    /// conversion there fails or gets the app killed.
    private func render(_ pixels: CVImageBuffer) -> UIImage? {
        var cg: CGImage?
        if VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &cg) == noErr, let cg {
            return UIImage(cgImage: cg)
        }
        // Formats VideoToolbox can't wrap directly (raw YUV frames).
        let image = CIImage(cvImageBuffer: pixels)
        guard let cg = ciContext.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func reset() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
    }

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }
}
