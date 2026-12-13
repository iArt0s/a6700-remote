import AppKit
import Observation
import SwiftUI

/// Whether the video-out window is open, for the toolbar's switch.
@MainActor
@Observable
final class VideoOut {
    static let windowID = "video-out"
    fileprivate(set) var isOpen = false
}

/// The live view alone, on black — no guides, frames, peaking or text —
/// for OBS to capture as a window and pass on through its Virtual Camera.
struct VideoOutView: View {
    let liveView: LiveViewModel
    let videoOut: VideoOut

    var body: some View {
        LayerImage(image: liveView.image, marks: nil)
            .ignoresSafeArea()
            .frame(minWidth: 320, minHeight: 180)
            .background(
                WindowWatcher {
                    videoOut.isOpen = $0.isOpen
                    // OBS captures it covered, too.
                    liveView.setWatched($0.isOpen, by: .videoOut)
                })
    }
}
