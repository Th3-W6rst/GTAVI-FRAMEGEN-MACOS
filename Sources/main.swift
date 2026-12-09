// FrameGen: shows a capture card's video full screen and generates in-between frames, so a game that runs at
// 30 fps on the console appears at 60 fps on the Mac.

import AppKit

if arguments.listDevices {
    let devices = captureDevices()
    if devices.isEmpty { print("No capture card found.") }
    for device in devices {
        print("Capture card: \(device.localizedName)")
        let chosen = bestCaptureMode(of: device, requested: arguments.requestedMode)
        for mode in captureModes(of: device) {
            let marker = mode.format == chosen?.format ? "  <- Selected" : ""
            print("  \(mode)\(marker)")
        }
        print("  Audio: \(audioDevice(matching: device)?.localizedName ?? "Not found")")
    }
    exit(0)
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.regular)
app.run()
