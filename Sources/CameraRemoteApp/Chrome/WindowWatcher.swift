import AppKit
import SwiftUI

/// Where a window stands.
struct WindowState: Equatable {
    /// On screen, though maybe covered; `false` when closed or minimised.
    var isOpen = false
    /// Some of it can be seen: not closed, minimised, fully covered or on
    /// another Space.
    var isSeen = false
}

/// Tells how the window holding it stands, and each time that changes.
/// SwiftUI keeps a closed `Window` scene's view alive, so neither
/// `onDisappear` nor a second `onAppear` comes, and `.task` isn't cancelled:
/// ask the window.
struct WindowWatcher: NSViewRepresentable {
    let onChange: @MainActor (WindowState) -> Void

    func makeNSView(context: Context) -> WatcherView { WatcherView(onChange: onChange) }
    func updateNSView(_ view: WatcherView, context: Context) { view.onChange = onChange }

    final class WatcherView: NSView {
        var onChange: @MainActor (WindowState) -> Void
        private var observers: [NSObjectProtocol] = []
        private var last: WindowState?

        init(onChange: @escaping @MainActor (WindowState) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                report(closing: true)
                return
            }
            // Not during SwiftUI's update of this view.
            DispatchQueue.main.async { [weak self] in self?.report() }
            let changes: [(Notification.Name, Bool)] = [
                (NSWindow.didBecomeKeyNotification, false),
                // Also comes as a window closes, and when it is minimised.
                (NSWindow.didChangeOcclusionStateNotification, false),
                (NSWindow.willCloseNotification, true),
            ]
            observers = changes.map { name, closing in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                    [weak self] _ in
                    MainActor.assumeIsolated { self?.report(closing: closing) }
                }
            }
        }

        private func report(closing: Bool = false) {
            var state = WindowState()
            if !closing, let window, window.isVisible {
                state = WindowState(isOpen: true, isSeen: window.occlusionState.contains(.visible))
            }
            guard state != last else { return }
            last = state
            onChange(state)
        }
    }
}
