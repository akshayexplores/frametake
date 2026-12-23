import CoreGraphics
import Foundation
import ScreenCaptureKit

enum TeleprompterCapture {
    struct Selection {
        let filter: SCContentFilter
        let displayID: CGDirectDisplayID?
    }

    static func excludingReader(from source: SCContentFilter) async throws -> Selection {
        if source.style == .window {
            return Selection(filter: source, displayID: nil)
        }
        guard source.style == .display else {
            throw RecorderError.message("Select one display or window to record with the teleprompter.")
        }
        guard CGPreflightScreenCaptureAccess() else {
            throw RecorderError.message("To keep the teleprompter out of a full-display recording, open Teleprompter and allow Screen Recording. You can also record a single window.")
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let display: SCDisplay?
        if #available(macOS 15.2, *), source.includedDisplays.count == 1 {
            let id = source.includedDisplays[0].displayID
            display = content.displays.first { $0.displayID == id }
        } else {
            let matching = content.displays.filter { $0.frame.equalTo(source.contentRect) }
            display = matching.count == 1 ? matching[0] : nil
        }
        guard let display else {
            throw RecorderError.message("FrameTake couldn’t verify the selected display. Choose the source again or record a single window.")
        }
        return try excludingCurrentApp(on: display, content: content, includeMenuBar: source.includeMenuBar)
    }

    static func excludingCurrentApp(on display: SCDisplay, content: SCShareableContent,
                                    includeMenuBar: Bool) throws -> Selection {
        guard let app = content.applications.first(where: { $0.processID == ProcessInfo.processInfo.processIdentifier }) else {
            throw RecorderError.message("FrameTake couldn’t exclude its own windows from this display. Choose a single window.")
        }
        let filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
        filter.includeMenuBar = includeMenuBar
        return Selection(filter: filter, displayID: display.displayID)
    }
}
