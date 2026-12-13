import SonyProtocol
import SonyRemote
import SwiftUI

/// The camera's screen with a pad for its buttons.
struct MenuView: View {
    let model: MenuModel
    let liveView: LiveViewModel
    let movie: MovieModel
    let controls: CameraControls

    @State private var spot: ScreenSpot?

    static let windowID = "camera-menu"
    /// macOS key codes: arrows, Return, keypad Enter, Escape, M, F.
    static let keys: [UInt16: SonyCamera.RemoteKey] = [
        126: .up, 125: .down, 123: .left, 124: .right, 36: .enter, 76: .enter, 53: .menu, 46: .menu, 3: .function,
    ]

    var body: some View {
        HStack(spacing: 0) {
            screen
            Divider()
            pad.frame(width: 190).padding(16)
        }
        .frame(minWidth: 760, minHeight: 700)
        .preferredColorScheme(.dark)
        .background(
            WindowWatcher {
                model.windowChanged($0)
                liveView.setWatched($0.isSeen, by: .cameraMenu)
            })
    }

    private var screen: some View {
        ZStack {
            Color.black
            if let image = model.image {
                // The menu covers the picture; the shooting screen lets it through.
                if let picture = liveView.image { fit(picture) }
                if model.showsIcons, let picture = liveView.image {
                    CameraFrames(frames: liveView.cameraFrames)
                        .aspectRatio(CGFloat(picture.width) / CGFloat(picture.height), contentMode: .fit)
                }
                fit(image)
                GeometryReader { space in
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { location in
                            // Over the picture, as in the main window: focus there.
                            if model.showsIcons, let camera = model.camera {
                                if let picture = liveView.image,
                                    let point = Self.point(
                                        at: location, in: space.size,
                                        picture: CGSize(width: picture.width, height: picture.height))
                                {
                                    controls.liveViewClicked(at: point, frames: liveView.cameraFrames, on: camera)
                                }
                                return
                            }
                            model.click(
                                CGPoint(
                                    x: location.x / space.size.width * CGFloat(image.width),
                                    y: location.y / space.size.height * CGFloat(image.height)))
                        }
                    if model.showsIcons, let camera = model.camera {
                        ForEach(ScreenSpot.spots(isMovie: camera.isMovieMode)) {
                            icon(for: $0, in: space.size, camera: camera)
                        }
                    }
                }
            } else {
                Text(model.blocked ?? model.problem ?? "Reading the camera's screen…").foregroundStyle(.secondary)
            }
        }
        .aspectRatio(4 / 3, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }

    private func icon(for item: ScreenSpot, in size: CGSize, camera: SonyCamera) -> some View {
        let (x, y) = (size.width / 640, size.height / 480)
        return Button {
            spot = item
        } label: {
            ZStack {
                Color.clear
                if let code = item.number, let value = controls.value(of: code, on: camera) {
                    Text((item == .iso ? "ISO " : "") + CameraSettingFormat.display(value, of: code))
                        .font(.system(size: 22 * y, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white)
                        .shadow(color: .black, radius: 2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: item.box.width * x, height: item.box.height * y)
        .popover(isPresented: Binding(get: { spot == item }, set: { if !$0, spot == item { spot = nil } })) {
            SpotPanel(spot: item, camera: camera, model: model, movie: movie, controls: controls)
        }
        .help(item.title)
        .accessibilityLabel(item.title)
        .position(x: item.box.midX * x, y: item.box.midY * y)
    }

    /// The place in the picture, which is fitted into `size`; nil beside it.
    private static func point(at location: CGPoint, in size: CGSize, picture: CGSize) -> LiveViewPoint? {
        guard picture.width > 0, picture.height > 0 else { return nil }
        let scale = min(size.width / picture.width, size.height / picture.height)
        let x = (location.x - size.width / 2) / (picture.width * scale) + 0.5
        let y = (location.y - size.height / 2) / (picture.height * scale) + 0.5
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        return LiveViewPoint(x: x, y: y)
    }

    private func fit(_ image: CGImage) -> some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
    }

    private var pad: some View {
        VStack(spacing: 14) {
            key(.menu, "Menu / Back", width: 160)
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    Color.clear.frame(width: 48, height: 48)
                    arrow(.up, "chevron.up", "Up (↑)")
                    Color.clear.frame(width: 48, height: 48)
                }
                GridRow {
                    arrow(.left, "chevron.left", "Left (←)")
                    arrow(.enter, "circle.inset.filled", "Enter (Return)")
                    arrow(.right, "chevron.right", "Right (→)")
                }
                GridRow {
                    Color.clear.frame(width: 48, height: 48)
                    arrow(.down, "chevron.down", "Down (↓)")
                    Color.clear.frame(width: 48, height: 48)
                }
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    key(.function, "Fn", width: 77)
                    key(.playback, "Playback", width: 77)
                }
                HStack(spacing: 6) {
                    key(.custom1, "C1", width: 49)
                    key(.custom2, "C2", width: 49)
                    key(.custom3, "C3", width: 49)
                }
                key(.afOn, "AF-On", width: 160)
            }
            VStack(spacing: 6) {
                Button("Save to Camera…") { model.open(.saveMemory) }
                    .help("Opens Camera Set. Memory: 1–3 for the current photo or video mode, M1–M4 on the card")
                Button("Recall M1–M4…") { model.open(.recallMemory) }
                    .help("Opens Recall Camera Setting. 1–3 are recalled with the camera's mode dial.")
            }
            .buttonStyle(PanelButtonStyle())
            .frame(width: 160)
            .disabled(model.isOpening || model.blocked != nil || model.image == nil)
            VStack(spacing: 6) {
                dial(.front, "Front dial")
                dial(.rear, "Rear dial")
                dial(.wheel, "Wheel")
                kelvin
            }
            Spacer()
            if let hint = model.hint { Text(hint).font(.caption).foregroundStyle(Theme.warning) }
            Text(model.showsIcons
                ? "Click the picture  focus there\n↑ ↓ ← →  move the AF point\nReturn  enter\nEsc or M  menu\nF  Fn"
                : "Click  move there; again  enter\n↑ ↓ ← →  move\nReturn  enter\nEsc or M  menu, back\nF  Fn")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Colour temperature: no dial of the camera's has it by default.
    private var kelvin: some View {
        let value = model.camera.flatMap { controls.value(of: .colorTemperature, on: $0) }
        let choices = model.camera.map { controls.choices(for: .colorTemperature, on: $0) } ?? []
        return HStack(spacing: 6) {
            Text(value.map { CameraSettingFormat.display($0, of: .colorTemperature) } ?? "Kelvin")
                .font(.caption.monospacedDigit()).frame(width: 64, alignment: .leading)
            Button("−") { stepKelvin(-1) }.accessibilityLabel("Colour temperature down")
            Button("+") { stepKelvin(1) }.accessibilityLabel("Colour temperature up")
        }
        .buttonStyle(PanelButtonStyle())
        .buttonRepeatBehavior(.enabled)
        .frame(width: 160)
        .disabled(model.blocked != nil || choices.count < 2)
        .help("Colour temperature, while white balance is in kelvin (click the white balance icon)")
    }

    private func stepKelvin(_ offset: Int) {
        guard let camera = model.camera else { return }
        controls.step(.colorTemperature, by: offset, on: camera)
    }

    private func dial(_ dial: SonyCamera.RemoteDial, _ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).frame(width: 64, alignment: .leading)
            Button("−") { model.turn(dial, clockwise: false) }.accessibilityLabel("\(title) left")
            Button("+") { model.turn(dial, clockwise: true) }.accessibilityLabel("\(title) right")
        }
        .buttonStyle(PanelButtonStyle())
        .frame(width: 160)
        .disabled(!model.canTurn(dial))
    }

    private func key(_ key: SonyCamera.RemoteKey, _ title: String, width: CGFloat) -> some View {
        Button(title) { model.press(key) }
            .buttonStyle(PanelButtonStyle())
            .frame(width: width)
            .disabled(!model.canPress(key))
    }

    private func arrow(_ key: SonyCamera.RemoteKey, _ symbol: String, _ help: String) -> some View {
        Button {
            model.press(key)
        } label: {
            PanelButtonLabel(isPressed: false, height: 48) { Image(systemName: symbol).font(.title2) }
        }
        .buttonStyle(.plain)
        .buttonRepeatBehavior(.enabled)
        .frame(width: 48)
        .disabled(!model.canPress(key))
        .help(help)
        .accessibilityLabel(help)
    }
}
