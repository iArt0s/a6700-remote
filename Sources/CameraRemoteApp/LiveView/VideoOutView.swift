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
            // SwiftUI keeps a closed `Window` scene's view alive, so neither
            // `onDisappear` nor a second `onAppear` comes: ask the window.
            .background(WindowWatcher { videoOut.isOpen = $0 })
    }
}

/// Tells whether the window holding it is on screen: `true` when it is
/// shown or comes forward, `false` when it closes, however it is closed.
private struct WindowWatcher: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> WatcherView { WatcherView(onChange: onChange) }
    func updateNSView(_ view: WatcherView, context: Context) { view.onChange = onChange }

    final class WatcherView: NSView {
        var onChange: @MainActor (Bool) -> Void
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            // Not during SwiftUI's update of this view.
            DispatchQueue.main.async { [weak self] in self?.onChange(window.isVisible) }
            let changes: [(Notification.Name, Bool)] = [
                (NSWindow.didBecomeKeyNotification, true),
                (NSWindow.didChangeOcclusionStateNotification, true),
                (NSWindow.willCloseNotification, false),
            ]
            observers = changes.map { name, isOpen in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated {
                        // Occlusion changes also come as a window closes.
                        self?.onChange(isOpen && self?.window?.isVisible == true)
                    }
                }
            }
        }
    }
}
