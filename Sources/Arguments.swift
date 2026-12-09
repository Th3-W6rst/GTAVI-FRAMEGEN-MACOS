// Command-line options.

/// - `--mode WIDTHxHEIGHT`: Prefers a capture mode with this resolution, if the card offers it.
/// - `--list`: Prints each capture card with its modes (marking the one that would be chosen) and its audio
///   input, then exits.
/// - `--diagnostics <file>`: Opens with the info panel visible and appends one line of measurements per second
///   to the file. In this mode the app also obeys the file `<file>.command`: each word in it is an app key
///   (for example `s`), `draw=N`, `sharpness=0.6` or `motion=7000`, and the file is deleted after it is read.
///   This allows comparing settings from outside, without anyone touching the keyboard.
struct Arguments {
    let requestedMode: (width: Int, height: Int)?
    let diagnosticsFile: String?
    let listDevices: Bool

    init(_ arguments: [String]) {
        func value(after flag: String) -> String? {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
            return arguments[i + 1]
        }
        let size = value(after: "--mode")?.lowercased().split(separator: "x").compactMap { Int($0) } ?? []
        requestedMode = size.count == 2 ? (size[0], size[1]) : nil
        diagnosticsFile = value(after: "--diagnostics")
        listDevices = arguments.contains("--list")
    }
}

let arguments = Arguments(CommandLine.arguments)
