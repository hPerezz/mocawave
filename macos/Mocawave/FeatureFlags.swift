import Foundation

/// Mocawave is offline-first: everything it shows by default is computed on this Mac from the file.
/// Features that need a network (even the local one) are dev-only and off unless explicitly enabled.
enum FeatureFlags {
    /// Genre / energy / store labels from the local dj-stack track-info agent (127.0.0.1).
    /// On when built with `-D MOCA_TRACK_INFO` (the local dev build script) or run with the
    /// environment variable `MOCA_TRACK_INFO=1` (e.g. an Xcode scheme). Off in regular builds:
    /// no footer, no requests, no network entitlement needed.
    static let trackInfo: Bool = {
        #if MOCA_TRACK_INFO
        return true
        #else
        return ProcessInfo.processInfo.environment["MOCA_TRACK_INFO"] == "1"
        #endif
    }()

    /// The tab strip in the title bar. Off for now: listening through a library piled up one tab per song.
    /// Without it a song replaces the one before. `MOCA_TABS=1` brings the tabs back.
    static let tabs: Bool = ProcessInfo.processInfo.environment["MOCA_TABS"] == "1"

    /// Bar numbers under the stem lanes. Off until the bar grid is calibrated for live / non-electronic
    /// tracks (a constant-tempo grid drifts across bar lines there). `MOCA_BAR_RULER=1` turns it on to test.
    static let barRuler: Bool = ProcessInfo.processInfo.environment["MOCA_BAR_RULER"] == "1"

    /// Live spectrum + stereo field (Modules/FreqAnalyzer): a toggle on each stem lane and on the ALL row
    /// (mix), and the ANALYZER drawer (A) for the file itself. Offline and local (taps on the player), so on
    /// by default; `MOCA_FREQ_ANALYZER=0` hides it.
    static let freqAnalyzer: Bool = ProcessInfo.processInfo.environment["MOCA_FREQ_ANALYZER"] != "0"
}
