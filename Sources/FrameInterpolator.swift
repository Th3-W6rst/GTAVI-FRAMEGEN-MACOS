// Frame generation with VideoToolbox's low-latency frame interpolation, which needs no data from the game.

import VideoToolbox

/// Creates the frame halfway between two real frames.
final class FrameInterpolator {
    let width: Int
    let height: Int
    private let processor = VTFrameProcessor()
    private let bufferPool: CVPixelBufferPool
    private var clock: Int64 = 0

    init?(width: Int, height: Int) {
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported,
              let configuration = VTLowLatencyFrameInterpolationConfiguration(
                  frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
        else { return nil }
        do { try processor.startSession(configuration: configuration) } catch { return nil }
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, configuration.destinationPixelBufferAttributes as CFDictionary, &pool)
        guard let pool else { return nil }
        bufferPool = pool
        self.width = width
        self.height = height
    }

    deinit { processor.endSession() }

    func middleFrame(between previous: CVPixelBuffer, and current: CVPixelBuffer) -> CVPixelBuffer? {
        var destination: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, bufferPool, &destination)
        clock += 2
        guard let destination,
              let previousFrame = VTFrameProcessorFrame(buffer: previous, presentationTimeStamp: CMTime(value: clock, timescale: 60)),
              let middleFrame = VTFrameProcessorFrame(buffer: destination, presentationTimeStamp: CMTime(value: clock + 1, timescale: 60)),
              let currentFrame = VTFrameProcessorFrame(buffer: current, presentationTimeStamp: CMTime(value: clock + 2, timescale: 60)),
              let parameters = VTLowLatencyFrameInterpolationParameters(
                  sourceFrame: currentFrame, previousFrame: previousFrame, interpolationPhase: [0.5],
                  destinationFrames: [middleFrame])
        else { return nil }
        let done = DispatchSemaphore(value: 0)
        var succeeded = false
        processor.process(parameters: parameters) { _, error in
            succeeded = error == nil
            done.signal()
        }
        // If generation takes too long, it is better to show the real frame than to freeze the image.
        if done.wait(timeout: .now() + 0.05) == .timedOut { return nil }
        guard succeeded else { return nil }
        // Copies the real frame's color information, so the generated frame does not come out with another tint.
        if let color = CVBufferCopyAttachments(current, .shouldPropagate) {
            CVBufferSetAttachments(destination, color, .shouldPropagate)
        }
        return destination
    }
}
