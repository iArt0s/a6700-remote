import CoreGraphics

/// Following a click in the menu with the arrow keys, one press per look at
/// the screen.
public enum MenuPointer {
    public enum Step: Equatable, Sendable {
        case press(SonyCamera.RemoteKey)
        case arrived
    }

    /// The next press toward `click` from the highlighted `box`: the column
    /// first, then the row.
    public static func step(from box: CGRect, to click: CGPoint) -> Step {
        if click.x < box.minX { return .press(.left) }
        if click.x > box.maxX { return .press(.right) }
        if click.y < box.minY { return .press(.up) }
        if click.y > box.maxY { return .press(.down) }
        return .arrived
    }
}
