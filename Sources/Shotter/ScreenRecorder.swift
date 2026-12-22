import AVFoundation
import ScreenCaptureKit
import ShotterCore

enum RecordingTarget {
    /// A rectangle in global top-left points on one display.
    case area(displayID: CGDirectDisplayID, rect: CGRect)
    /// One window on its own: it can move, and other windows don't cover it.
    case window(WindowInfo)
    case display(CGDirectDisplayID)
}

struct RecordingOptions {
    var fps = 30
    var retina = true
    var showsCursor = true
    var showsClicks = false
    var systemAudio = false
    var microphone = false
}

enum RecordingError: LocalizedError {
    case empty, noMicrophone, microphoneDenied, unreadable
    var errorDescription: String? {
        switch self {
        case .empty: return "Nothing was recorded."
        case .noMicrophone: return "No microphone found."
        case .microphoneDenied: return "Shotter needs Microphone permission."
        case .unreadable: return "Couldn't read the recording."
        }
    }
}

/// Writes one recording to an MP4: frames and computer audio from
/// ScreenCaptureKit, the microphone from AVCaptureSession (ScreenCaptureKit
/// only has its own microphone capture from macOS 15).
///
/// Every sample arrives on `queue`, and all mutable state is only touched there.
final class ScreenRecorder: NSObject, @unchecked Sendable {
    let url: URL
    let pixelWidth: Int
    let pixelHeight: Int
    /// The capture ended by itself: the display went away, the user pressed
    /// macOS's own Stop Sharing, or the file couldn't be written. Main thread.
    var onInterrupted: ((Error?) -> Void)?

    private let queue = DispatchQueue(label: "shotter.recorder", qos: .userInitiated)
    private let stream: SCStream
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let frames: AVAssetWriterInputPixelBufferAdaptor
    private var systemAudio: AVAssetWriterInput?
    private var microphone: AVAssetWriterInput?
    private var micSession: AVCaptureSession?

    private var timeline = RecordingTimeline()
    /// The newest picture, kept up to date during a pause as well. The stream
    /// only sends frames when the screen changes, so resuming and stopping
    /// both have to write this one again.
    private var latestImage: CVPixelBuffer?
    private var lastFrameTime = CMTime.invalid
    private var stopped = false
    private var interrupted = false

    private static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    static func make(target: RecordingTarget, options: RecordingOptions, url: URL) async throws -> ScreenRecorder {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCapturer.hasPermission ? error : CaptureError.noPermission
        }
        let config = SCStreamConfiguration()
        let filter: SCContentFilter
        let size: (width: Int, height: Int, scale: Double)
        switch target {
        case .window(let info):
            guard let window = content.windows.first(where: { $0.windowID == info.windowID }) else { throw CaptureError.windowNotFound }
            filter = SCContentFilter(desktopIndependentWindow: window)
            size = RecordingMath.outputSize(width: Double(filter.contentRect.width), height: Double(filter.contentRect.height),
                                            scale: options.retina ? Double(filter.pointPixelScale) : 1)
            // A window resized while recording is scaled into the same picture.
            config.scalesToFit = true
            config.ignoreShadowsSingleWindow = true
        case .area(let id, _), .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.noDisplays }
            // Shotter's own windows (the control bar, thumbnails, pins) stay
            // out, except the cover that hides desktop icons.
            let pid = ProcessInfo.processInfo.processIdentifier
            let own = content.applications.filter { $0.processID == pid }
            let (cover, screenScale) = await MainActor.run {
                (DesktopIconHider.shared.windowIDs, ScreenCapturer.screen(for: id)?.backingScaleFactor ?? 2)
            }
            filter = SCContentFilter(display: display, excludingApplications: own,
                                     exceptingWindows: content.windows.filter { cover.contains($0.windowID) })
            let bounds = CGDisplayBounds(id)
            var region = CGRect(origin: .zero, size: bounds.size)
            if case .area(_, let rect) = target {
                region = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY).intersection(region)
            }
            guard region.width >= 2, region.height >= 2 else { throw RecordingError.empty }
            size = RecordingMath.outputSize(width: Double(region.width), height: Double(region.height),
                                            scale: options.retina ? Double(screenScale) : 1)
            // Exactly the pixels we write, so nothing is stretched by a rounded edge.
            config.sourceRect = CGRect(x: region.minX, y: region.minY,
                                       width: CGFloat(Double(size.width) / size.scale), height: CGFloat(Double(size.height) / size.scale))
        }
        config.width = size.width
        config.height = size.height
        config.captureResolution = .best
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        config.queueDepth = 6
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.sRGB   // `receiveFrame` relies on it
        config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        config.showsCursor = options.showsCursor
        if #available(macOS 15.0, *), options.showsClicks, options.showsCursor {
            config.showMouseClicks = true
            // ScreenCaptureKit only draws the click circles in BGRA.
            config.pixelFormat = kCVPixelFormatType_32BGRA
        }
        config.capturesAudio = options.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        return try ScreenRecorder(filter: filter, config: config, options: options, url: url)
    }

    private init(filter: SCContentFilter, config: SCStreamConfiguration, options: RecordingOptions, url: URL) throws {
        self.url = url
        pixelWidth = config.width
        pixelHeight = config.height
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        // sRGB keeps the pixels as they are. Before macOS 15 a file can't say
        // so, and the writer converts them to Rec. 709.
        let transfer: String
        if #available(macOS 15.0, *) { transfer = AVVideoTransferFunction_IEC_sRGB } else { transfer = AVVideoTransferFunction_ITU_R_709_2 }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: config.width,
            AVVideoHeightKey: config.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: transfer,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: RecordingMath.bitRate(width: config.width, height: config.height, fps: options.fps),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: options.fps,
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoAllowFrameReorderingKey: false,
            ] as [String: Any],
        ])
        video.expectsMediaDataInRealTime = true
        frames = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        writer.add(video)
        if options.systemAudio { systemAudio = ScreenRecorder.addAudio(to: writer, channels: 2) }
        if options.microphone { microphone = ScreenRecorder.addAudio(to: writer, channels: 1) }
        // The delegate has to be passed in here, before super.init can run.
        let relay = StreamRelay()
        stream = SCStream(filter: filter, configuration: config, delegate: relay)
        self.relay = relay
        super.init()
        relay.recorder = self
    }

    private let relay: StreamRelay

    private static func addAudio(to writer: AVAssetWriter, channels: Int) -> AVAssetWriterInput {
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings(channels: channels))
        input.expectsMediaDataInRealTime = true
        writer.add(input)
        return input
    }

    static func audioSettings(channels: Int) -> [String: Any] {
        [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels,
         AVEncoderBitRateKey: channels == 1 ? 96_000 : 160_000]
    }

    // MARK: Control

    func start() async throws {
        do {
            guard writer.startWriting() else { throw writer.error ?? RecordingError.empty }
            writer.startSession(atSourceTime: .zero)
            try stream.addStreamOutput(relay, type: .screen, sampleHandlerQueue: queue)
            if systemAudio != nil { try stream.addStreamOutput(relay, type: .audio, sampleHandlerQueue: queue) }
            if microphone != nil { try startMicrophone() }
            try await stream.startCapture()
        } catch {
            await cancel()
            throw error
        }
    }

    func pause() {
        let t = ScreenRecorder.now
        queue.async { self.timeline.close(at: t) }
    }

    func resume() {
        let t = ScreenRecorder.now
        queue.async {
            guard self.timeline.hasStarted, !self.stopped else { return }
            self.timeline.open(at: t)
            // The screen may have changed during the pause and be still now.
            if let image = self.latestImage { self.append(image, at: self.timeline.duration(at: t)) }
        }
    }

    /// Seconds recorded so far, without pauses.
    var elapsed: Double { queue.sync { timeline.duration(at: ScreenRecorder.now) } }

    /// Finish the file. Returns its length in seconds.
    func stop() async throws -> Double {
        let t = ScreenRecorder.now
        queue.async { self.timeline.close(at: t) }
        await stopCapturing()
        return try await withCheckedThrowingContinuation { cont in
            queue.async { self.finish(cont) }
        }
    }

    /// Stop and delete the file.
    func cancel() async {
        await stopCapturing()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async {
                self.stopped = true
                if self.writer.status == .writing { self.writer.cancelWriting() }
                try? FileManager.default.removeItem(at: self.url)
                cont.resume()
            }
        }
    }

    private func stopCapturing() async {
        // Fails when the stream already ended by itself, which is fine here.
        try? await stream.stopCapture()
        micSession?.stopRunning()
    }

    private func finish(_ cont: CheckedContinuation<Double, Error>) {
        stopped = true
        let length = timeline.duration(at: ScreenRecorder.now)
        guard writer.status == .writing, let image = latestImage, length > 0 else {
            let error = writer.error ?? RecordingError.empty
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: url)
            cont.resume(throwing: error)
            return
        }
        // Close with the last picture, or a still ending would be cut off at
        // the last change on screen.
        for _ in 0..<50 where !video.isReadyForMoreMediaData { usleep(10_000) }
        append(image, at: length)
        writer.endSession(atSourceTime: ScreenRecorder.time(length))
        for input in [video, systemAudio, microphone].compactMap({ $0 }) { input.markAsFinished() }
        writer.finishWriting {
            if self.writer.status == .completed { cont.resume(returning: length) }
            else { cont.resume(throwing: self.writer.error ?? RecordingError.empty) }
        }
    }

    // MARK: Samples (on `queue`)

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 1_000_000) }

    fileprivate func receive(_ buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: receiveFrame(buffer)
        case .audio: append(buffer, to: systemAudio, at: buffer.presentationTimeStamp)
        default: break
        }
    }

    private func receiveFrame(_ buffer: CMSampleBuffer) {
        guard !stopped, buffer.isValid, let image = buffer.imageBuffer,
              let info = (CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw),
              status == .complete || status == .started else { return }
        // The pixels have the sRGB curve we asked for, but ScreenCaptureKit
        // labels them Rec. 709. The writer would believe that and brighten
        // the midtones (gray 128 became 145).
        CVBufferSetAttachment(image, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        latestImage = image
        if !timeline.hasStarted {
            // The clock starts with the first picture, not with the request.
            timeline.open(at: ScreenRecorder.now)
            append(image, at: 0)
            return
        }
        let t = buffer.presentationTimeStamp.seconds
        guard let offset = timeline.offset(forSampleAt: t) else { return }
        append(image, at: t - offset)
    }

    private func append(_ image: CVPixelBuffer, at seconds: Double) {
        let t = ScreenRecorder.time(seconds)
        guard video.isReadyForMoreMediaData, !lastFrameTime.isValid || t > lastFrameTime else { return }
        if frames.append(image, withPresentationTime: t) { lastFrameTime = t } else { checkWriter() }
    }

    private func append(_ buffer: CMSampleBuffer, to input: AVAssetWriterInput?, at time: CMTime) {
        guard !stopped, let input, buffer.isValid, input.isReadyForMoreMediaData,
              let offset = timeline.offset(forSampleAt: time.seconds, lasting: buffer.duration.seconds),
              var timing = try? buffer.sampleTimingInfos(), !timing.isEmpty else { return }
        let shift = CMTimeSubtract(CMTimeSubtract(time, CMTime(seconds: offset, preferredTimescale: 1_000_000_000)), buffer.presentationTimeStamp)
        for i in timing.indices { timing[i].presentationTimeStamp = CMTimeAdd(timing[i].presentationTimeStamp, shift) }
        guard let moved = try? CMSampleBuffer(copying: buffer, withNewTiming: timing) else { return }
        if !input.append(moved) { checkWriter() }
    }

    /// A failed append (disk full, usually) ends the recording.
    private func checkWriter() {
        if writer.status == .failed { interrupt(writer.error) }
    }

    fileprivate func streamStopped(_ error: Error) { queue.async { self.interrupt(error) } }

    private func interrupt(_ error: Error?) {
        guard !stopped, !interrupted else { return }
        interrupted = true
        NSLog("shotter: recording interrupted: \(String(describing: error))")
        DispatchQueue.main.async { self.onInterrupted?(error) }
    }

    // MARK: Microphone

    private func startMicrophone() throws {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw RecordingError.microphoneDenied }
        guard let device = AVCaptureDevice.default(for: .audio) else { throw RecordingError.noMicrophone }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: device)
        let output = AVCaptureAudioDataOutput()
        // One known format, whatever the microphone or interface delivers.
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        guard session.canAddInput(input), session.canAddOutput(output) else { throw RecordingError.noMicrophone }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(relay, queue: queue)
        session.startRunning()
        micSession = session
    }

    fileprivate func receiveMicrophone(_ buffer: CMSampleBuffer) {
        // The session may run on the microphone's own clock.
        let host = CMClockGetHostTimeClock()
        let time = CMSyncConvertTime(buffer.presentationTimeStamp, from: micSession?.synchronizationClock ?? host, to: host)
        append(buffer, to: microphone, at: time)
    }
}

/// Receives stream and microphone callbacks for a recorder.
private final class StreamRelay: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    weak var recorder: ScreenRecorder?

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        recorder?.receive(sampleBuffer, of: type)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { recorder?.streamStopped(error) }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        recorder?.receiveMicrophone(sampleBuffer)
    }
}
