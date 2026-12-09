// Capture card discovery and choice of video mode.

import AVFoundation

let targetFPS = 60.0
/// Full-resolution luma, chroma halved horizontally, 8-bit, uncompressed.
let preferredCaptureCodec = "yuvs"
/// CoreAudio's 'usb ' transport code.
let usbTransportType: Int32 = 0x7573_6220

/// A video mode offered by a capture card.
struct CaptureMode: CustomStringConvertible {
    let format: AVCaptureDevice.Format
    let width: Int
    let height: Int
    let fps: Double
    let frameRateRange: AVFrameRateRange
    let codec: String
    let isCompressed: Bool

    var isStandardSize: Bool { [[3840, 2160], [2560, 1440], [1920, 1080], [1280, 720]].contains([width, height]) }
    var description: String { "\(width)x\(height) at \(String(format: "%.0f", fps)) fps (\(codec))" }
}

func captureDevices() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .video, position: .unspecified)
        .devices.filter { !$0.isContinuityCamera }
}

func codecName(_ code: FourCharCode) -> String {
    let letters = [24, 16, 8, 0].map { Character(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
    return String(letters).trimmingCharacters(in: .whitespaces)
}

func captureModes(of device: AVCaptureDevice) -> [CaptureMode] {
    device.formats.compactMap { format in
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        // Keeps the highest rate that does not exceed the target; the Mac display shows no more than 60.
        let ranges = format.videoSupportedFrameRateRanges
        let withinTarget = ranges.filter { $0.maxFrameRate <= targetFPS + 0.5 }
        guard let range = (withinTarget.isEmpty ? ranges : withinTarget).max(by: { $0.maxFrameRate < $1.maxFrameRate })
        else { return nil }
        let codec = codecName(CMFormatDescriptionGetMediaSubType(format.formatDescription))
        let isCompressed = ["jpeg", "dmb1", "mjpg", "avc1", "hvc1"].contains(codec.lowercased())
        return CaptureMode(format: format, width: Int(size.width), height: Int(size.height),
                           fps: min(range.maxFrameRate, targetFPS), frameRateRange: range, codec: codec,
                           isCompressed: isCompressed)
    }
}

/// Order of preference: first smoothness (60 fps), then resolution, then uncompressed video and, among the
/// uncompressed modes, the one with the fullest color ("yuvs"). The card also offers the frame generator's own
/// format ("420v") directly, but with it the image flickers and generation is 50% slower (measured 2026-12-08).
func bestCaptureMode(of device: AVCaptureDevice, requested: (width: Int, height: Int)?) -> CaptureMode? {
    var modes = captureModes(of: device)
    if let requested {
        let matching = modes.filter { $0.width == requested.width && $0.height == requested.height }
        if !matching.isEmpty { modes = matching }
    }
    return modes.max { a, b in
        let fpsA = a.fps.rounded(), fpsB = b.fps.rounded()
        if fpsA != fpsB { return fpsA < fpsB }
        // Consoles send 16:9 video; modes with another aspect ratio (such as 1280x1024) stretch or crop it.
        if a.isStandardSize != b.isStandardSize { return !a.isStandardSize }
        let pixelsA = a.width * a.height, pixelsB = b.width * b.height
        if pixelsA != pixelsB { return pixelsA < pixelsB }
        if a.isCompressed != b.isCompressed { return a.isCompressed }
        return a.codec != preferredCaptureCodec && b.codec == preferredCaptureCodec
    }
}

/// The USB audio input that belongs to a capture card.
func audioDevice(matching video: AVCaptureDevice) -> AVCaptureDevice? {
    let usbInputs = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio,
                                                     position: .unspecified)
        .devices.filter { $0.transportType == usbTransportType && !$0.isContinuityCamera }
    let videoName = video.localizedName.lowercased()
    if let match = usbInputs.first(where: {
        let name = $0.localizedName.lowercased()
        return name.contains(videoName) || videoName.contains(name) || $0.modelID == video.modelID
    }) { return match }
    // Without a similar name, accept only a single USB input, so a headset is not picked by mistake.
    return usbInputs.count == 1 ? usbInputs[0] : nil
}
