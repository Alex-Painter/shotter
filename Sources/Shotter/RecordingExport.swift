import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import ShotterCore

/// Work on a finished recording: GIF conversion, mixing audio tracks, trimming.
enum RecordingExport {
    /// Convert a video to a looping GIF at most `maxWidth` pixels wide (0 keeps the size).
    static func gif(from source: URL, to destination: URL, fps: Int, maxWidth: Int) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecordingError.unreadable }
        let duration = try await asset.load(.duration).seconds
        let size = try await track.load(.naturalSize)
        try await background {
            // Pass one: frame times only, without decoding. ImageIO needs the
            // number of GIF frames up front.
            var times: [Double] = []
            try read(asset, track, settings: nil) { buffer in
                if buffer.numSamples > 0 { times.append(buffer.presentationTimeStamp.seconds) }
            }
            times.sort()
            let plan = GIFPlan.frames(times: times, duration: duration, fps: fps)
            guard !plan.isEmpty,
                  let out = CGImageDestinationCreateWithURL(destination as CFURL, UTType.gif.identifier as CFString, plan.count, nil)
            else { throw RecordingError.unreadable }
            CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)

            let k = maxWidth > 0 ? min(1, CGFloat(maxWidth) / max(1, size.width)) : 1
            let bounds = CGRect(x: 0, y: 0, width: (size.width * k).rounded(.down), height: (size.height * k).rounded(.down))
            let context = CIContext(options: [.cacheIntermediates: false])
            let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
            var index = 0, next = 0
            try read(asset, track, settings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]) { buffer in
                guard let pixels = buffer.imageBuffer else { return }
                defer { index += 1 }
                guard next < plan.count, plan[next].index == index else { return }
                let image = CIImage(cvPixelBuffer: pixels)
                    .transformed(by: CGAffineTransform(scaleX: k, y: k), highQualityDownsample: true)
                guard let cg = context.createCGImage(image, from: bounds, format: .RGBA8, colorSpace: sRGB) else { throw RecordingError.unreadable }
                let delay = Double(plan[next].delay) / 100
                CGImageDestinationAddImage(out, cg, [kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay,
                ]] as CFDictionary)
                next += 1
            }
            guard next == plan.count, CGImageDestinationFinalize(out) else { throw RecordingError.unreadable }
        }
    }

    /// Mix computer audio and microphone into one track. Browsers and chat
    /// apps only play the first audio track of a file. The video is copied as is.
    static func mixAudio(from source: URL, to destination: URL) async throws {
        let asset = AVURLAsset(url: source)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first, !audioTracks.isEmpty else { throw RecordingError.unreadable }
        let videoFormat = try await videoTrack.load(.formatDescriptions).first

        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        let audioOut = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(videoOut)
        reader.add(audioOut)

        let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: videoFormat)
        let audioIn = AVAssetWriterInput(mediaType: .audio, outputSettings: ScreenRecorder.audioSettings(channels: 2))
        writer.add(videoIn)
        writer.add(audioIn)
        guard reader.startReading() else { throw reader.error ?? RecordingError.unreadable }
        guard writer.startWriting() else { throw writer.error ?? RecordingError.unreadable }
        writer.startSession(atSourceTime: .zero)

        async let videoDone: Void = copy(videoOut, to: videoIn, label: "video")
        async let audioDone: Void = copy(audioOut, to: audioIn, label: "audio")
        _ = await (videoDone, audioDone)
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw reader.error ?? writer.error ?? RecordingError.unreadable
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecordingError.unreadable }
    }

    /// Save the part of a video between two times as a new file.
    static func trim(_ source: URL, to destination: URL, from start: CMTime, until end: CMTime) async throws {
        // Re-encoded: copying the samples could only cut at a key frame.
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetHighestQuality) else {
            throw RecordingError.unreadable
        }
        session.outputURL = destination
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        session.timeRange = CMTimeRange(start: start, end: end)
        await session.export()
        guard session.status == .completed else { throw session.error ?? RecordingError.unreadable }
    }

    static func poster(of video: URL) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        return try await generator.image(at: .zero).image
    }

    // MARK: Helpers

    private static func background(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(with: Result(catching: work)) }
        }
    }

    private static func read(_ asset: AVAsset, _ track: AVAssetTrack, settings: [String: Any]?,
                             each: (CMSampleBuffer) throws -> Void) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecordingError.unreadable }
        var more = true
        while more {
            try autoreleasepool {
                if let buffer = output.copyNextSampleBuffer() { try each(buffer) } else { more = false }
            }
        }
        guard reader.status == .completed else { throw reader.error ?? RecordingError.unreadable }
    }

    private static func copy(_ output: AVAssetReaderOutput, to input: AVAssetWriterInput, label: String) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var finished = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "shotter.mix.\(label)")) {
                while !finished, input.isReadyForMoreMediaData {
                    if let buffer = output.copyNextSampleBuffer() {
                        if buffer.numSamples == 0 || input.append(buffer) { continue }
                    }
                    finished = true
                    input.markAsFinished()
                    cont.resume()
                }
            }
        }
    }
}
