import Foundation
import SonyProtocol
import Testing

@testable import SonyRemote

/// A stand-in for the camera's menu: where the cursor is, and what shows.
@MainActor
private final class FakeMenu {
    enum Place { case closed, tabs, groups, list, page, dialog }
    static let tabs = ["My Menu", "Main", "Shooting", "Exposure/Color", "Focus"]
    static let groups = ["Image Quality/Rec", "Media", "File", "Shooting Mode"]
    static let memories = ["Shoot Mode", "Recall Camera Setting", "Camera Set. Memory"]
    var opened: String?
    static let list = ["File Format", "Movie Settings", "S&Q Settings", "Time-lapse Settings", "Log Shooting Setting"]
    var place = Place.closed
    var reopensAt = Place.list
    var tab = 2, group = 0, row = 0, option = 0
    var isOn: Bool
    var isDeaf = false
    var presses: [UInt32] = []
    var strangeTitle: String?
    /// Recording starts on the camera after this many presses.
    var recordsAfter: Int?

    init(isOn: Bool) { self.isOn = isOn }

    func press(_ key: UInt32) {
        presses.append(key)
        switch (place, key) {
        case (.closed, 6): place = reopensAt
        case (.dialog, 6), (.dialog, 3): place = .page
        case (.page, 6), (.page, 3): place = .list
        case (_, 6): place = .closed
        case (.tabs, 1): tab -= 1
        case (.tabs, 2): tab += 1
        case (.tabs, 4): place = .groups
        case (.groups, 3): place = .tabs
        case (.groups, 1): group -= 1
        case (.groups, 4): (place, row) = (.list, 0)
        case (.list, 3): place = .groups
        case (.list, 1): row -= 1
        case (.list, 2): row += 1
        case (.groups, 2): group += 1
        case (.list, 5) where group == 3: (place, opened) = (.page, Self.memories[row])
        case (.list, 5) where row == 4: place = .page
        case (.page, 5): (place, option) = (.dialog, isOn ? 1 : 0)
        case (.dialog, 1): option -= 1
        case (.dialog, 2): option += 1
        case (.dialog, 5):
            place = .page
            if !isDeaf { isOn = option == 1 }
        default: break
        }
    }

    var screen: MenuScreen {
        if let strangeTitle, place != .closed { return MenuScreen(title: strangeTitle, rows: ["Cancel"], selected: 0) }
        return switch place {
        case .closed: MenuScreen(title: "STBY", rows: ["Sel. Focus Point On/Off"], selected: nil)
        case .tabs: MenuScreen(title: Self.tabs[tab], rows: Self.groups, selected: nil)
        case .groups: MenuScreen(title: Self.tabs[tab], rows: Self.groups, selected: group)
        case .list:
            MenuScreen(
                title: "\(Self.tabs[tab]) > \(Self.groups[group])", 
                rows: (group == 3 ? Self.memories : Self.list).map { "• " + $0 }, selected: row)
        case .page:
            MenuScreen(
                title: "Shooting > Image Qua... > Log Shooting Setting",
                rows: ["Log Shooting", "Color Gamut", "Embed LUT File"], selected: 0)
        case .dialog: MenuScreen(title: "Log Shooting", rows: ["• Off", "o On (Flexible ISO)"], selected: option)
        }
    }
}

@MainActor
struct LogTests {
    private func connect(_ menu: FakeMenu, heat: UInt8 = 0, mode: UInt32 = 0x78053) async throws -> (
        SonyCamera, FakeTransport
    ) {
        let transport = try FakeTransport.a6700(priorityKey: 1)
        let answer = transport.respond
        var osd: UInt8 = 0
        transport.respond = { command, data in
            let (response, original) = try answer(command, data)
            var reply = original
            switch command.operation {
            case .getAllExtDevicePropInfo:
                let recording: UInt8 = menu.recordsAfter.map { menu.presses.count >= $0 ? 1 : 0 } ?? 0
                reply = try FakeTransport.dataset(reply, setting: 0xD21D, to: recording)
                reply = try FakeTransport.dataset(reply, setting: 0x500E, to: mode)
                reply = try FakeTransport.dataset(reply, setting: 0xD251, to: heat)
                reply = try FakeTransport.dataset(reply, setting: 0xD207, to: osd)
                reply = try FakeTransport.dataset(reply, setting: 0xD20C, to: UInt16(1))
                reply = try FakeTransport.dataset(reply, making: 0xD23F, available: menu.isOn ? 0 : 1)
                reply = try FakeTransport.dataset(reply, making: 0xD196, available: menu.isOn ? 1 : 0)
            case .setExtDevicePropValue where command.parameters.first == 0xD207: osd = data?.first ?? 0
            case .controlDevice where command.parameters.first == 0xD309:
                let value = data!.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
                if value & 0xFFFF == 1 { menu.press(value >> 16) }
            case .getOSDImage:
                #expect(osd == 1, "asked for the screen while its image mode was off")
                return (response, Data([8, 0, 0, 0, 1, 0, 0, 0, 0xAA]))
            default: break
            }
            return (response, reply)
        }
        let camera = SonyCamera(name: "A6700", transport: transport)
        try await camera.connect()
        return (camera, transport)
    }

    private func set(_ isOn: Bool, _ camera: SonyCamera, _ menu: FakeMenu) async throws {
        try await camera.setLogShooting(isOn, timeout: .milliseconds(50), pause: .zero) { png in
            #expect(png == Data([0xAA]))
            return menu.screen
        }
    }

    @Test(arguments: [true, false]) func switchesAndLeavesTheMenu(target: Bool) async throws {
        let menu = FakeMenu(isOn: !target)
        let (camera, transport) = try await connect(menu)
        defer { camera.disconnect() }
        #expect(camera.isLogShooting == !target)
        try await set(target, camera, menu)
        #expect(menu.isOn == target)
        #expect(menu.place == .closed)
        #expect(transport.sent(.setExtDevicePropValue).last?.data == Data([0]))
    }

    @Test(arguments: [0, 1, 3, 4]) func findsItsWayFromOtherTabs(tab: Int) async throws {
        let menu = FakeMenu(isOn: false)
        (menu.tab, menu.group) = (tab, 2)
        let (camera, _) = try await connect(menu)
        defer { camera.disconnect() }
        try await set(true, camera, menu)
        #expect(menu.isOn)
    }

    @Test func pressesNothingWhenAlreadyRight() async throws {
        let menu = FakeMenu(isOn: true)
        let (camera, transport) = try await connect(menu)
        defer { camera.disconnect() }
        try await set(true, camera, menu)
        #expect(transport.sent(.controlDevice).isEmpty)
    }

    @Test func stopsAtAnUnknownScreen() async throws {
        let menu = FakeMenu(isOn: false)
        menu.strangeTitle = "Format the card?"
        let (camera, _) = try await connect(menu)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.LogError.unexpectedScreen("format the card?")) {
            try await set(true, camera, menu)
        }
        #expect(menu.presses == [6])
    }

    @Test func neverConfirmsAnythingButTheRow() async throws {
        let menu = FakeMenu(isOn: false)
        let (camera, _) = try await connect(menu)
        defer { camera.disconnect() }
        try await set(true, camera, menu)
        #expect(menu.presses.filter { $0 == 5 }.count == 3)
    }

    @Test func reportsAMenuThatChangedNothing() async throws {
        let menu = FakeMenu(isOn: false)
        menu.isDeaf = true
        let (camera, _) = try await connect(menu)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.LogError.notConfirmed) { try await set(true, camera, menu) }
        #expect(menu.place == .closed)
    }

    @Test func stopsWhenRecordingStarts() async throws {
        let menu = FakeMenu(isOn: false)
        menu.recordsAfter = 2
        let (camera, _) = try await connect(menu)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.ScreenError.recording) { try await set(true, camera, menu) }
        #expect(menu.presses.count == 2)
        #expect(!menu.isOn)
    }

    @Test func refusesWhenHot() async throws {
        let menu = FakeMenu(isOn: false)
        let (camera, transport) = try await connect(menu, heat: 1)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.LogError.overheating) { try await set(true, camera, menu) }
        #expect(transport.sent(.controlDevice).isEmpty)
    }

    @Test func isUnknownOutsideMovies() async throws {
        let menu = FakeMenu(isOn: true)
        let (camera, _) = try await connect(menu, mode: 0x1)
        defer { camera.disconnect() }
        #expect(camera.isLogShooting == nil)
        await #expect(throws: SonyCamera.LogError.notInMovieMode) { try await set(false, camera, menu) }
    }

    // MARK: - The screen and buttons on their own

    @Test func showsTheScreenOnlyWhileItsModeIsOn() async throws {
        let (camera, transport) = try await connect(FakeMenu(isOn: false))
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.ScreenError.unavailable) { _ = try await camera.screenImage() }
        #expect(transport.sent(.getOSDImage).isEmpty)
        try await camera.beginScreen()
        #expect(try await camera.screenImage() == Data([0xAA]))
        await camera.endScreen()
        #expect(transport.sent(.setExtDevicePropValue).last?.data == Data([0]))
    }

    @Test(arguments: SonyCamera.RemoteKey.allCases) func pressesAndReleases(key: SonyCamera.RemoteKey) async throws {
        let (camera, transport) = try await connect(FakeMenu(isOn: false))
        defer { camera.disconnect() }
        try await camera.pressRemoteKey(key, pause: .zero)
        let code = UInt8(key.rawValue)
        #expect(transport.sent(.controlDevice).map(\.data) == [Data([2, 0, code, 0]), Data([1, 0, code, 0])])
    }

    @Test func neitherShowsNorPressesWhileRecording() async throws {
        let menu = FakeMenu(isOn: false)
        menu.recordsAfter = 0
        let (camera, transport) = try await connect(menu)
        defer { camera.disconnect() }
        #expect(!camera.canShowScreen)
        await #expect(throws: SonyCamera.ScreenError.recording) { try await camera.beginScreen() }
        await #expect(throws: SonyCamera.ScreenError.recording) { try await camera.pressRemoteKey(.menu) }
        #expect(transport.sent(.controlDevice).isEmpty)
    }

    @Test(arguments: [(true, Data([1, 0, 2, 0x40])), (false, Data([0xFF, 0xFF, 2, 0x40]))])
    func turnsADial(clockwise: Bool, expected: Data) async throws {
        let (camera, transport) = try await connect(FakeMenu(isOn: false))
        defer { camera.disconnect() }
        try await camera.turn(.front, clockwise: clockwise, pause: .zero)
        #expect(transport.sent(.controlDevice).map(\.data) == [expected])
        #expect(transport.sent(.controlDevice).first?.command.parameters == [0xD30B])
    }

    @Test func touchesOnlyWhileTheCameraTakesIt() async throws {
        let (camera, transport) = try await connect(FakeMenu(isOn: false))
        defer { camera.disconnect() }
        let answer = transport.respond
        var usable: UInt8 = 0
        transport.respond = { command, data in
            let (response, reply) = try answer(command, data)
            guard command.operation == .getAllExtDevicePropInfo else { return (response, reply) }
            return (response, try FakeTransport.dataset(reply, setting: 0xD284, to: usable))
        }
        await #expect(throws: SonyCamera.ScreenError.keyNotOffered) { try await camera.touch(x: 35, y: 306) }
        usable = 1
        try await camera.touch(x: 35, y: 306, pause: .zero)
        await #expect(throws: SonyCamera.ScreenError.keyNotOffered) { try await camera.touch(x: 640, y: 10) }
        #expect(transport.sent(.controlDevice).map(\.data) == [Data([0x32, 0x01, 35, 0])])
    }

    @Test func followsAClick() {
        let box = CGRect(x: 138, y: 254, width: 498, height: 52)
        #expect(MenuPointer.step(from: box, to: CGPoint(x: 300, y: 270)) == .arrived)
        #expect(MenuPointer.step(from: box, to: CGPoint(x: 300, y: 70)) == .press(.up))
        #expect(MenuPointer.step(from: box, to: CGPoint(x: 300, y: 380)) == .press(.down))
        #expect(MenuPointer.step(from: box, to: CGPoint(x: 80, y: 380)) == .press(.left))
        #expect(MenuPointer.step(from: CGRect(x: 97, y: 258, width: 268, height: 52), to: CGPoint(x: 500, y: 70)) == .press(.right))
    }

    @Test(arguments: ["Camera Set. Memory", "Recall Camera Setting"], [UInt32(0x78053), 0x1])
    func opensAMemoryPageAndPressesNothingThere(item: String, mode: UInt32) async throws {
        let menu = FakeMenu(isOn: false)
        let (camera, _) = try await connect(menu, mode: mode)
        defer { camera.disconnect() }
        try await camera.beginScreen()
        try await camera.openShootingPage(group: "Shooting Mode", item: item, pause: .zero) { _ in menu.screen }
        #expect(menu.opened == item)
        #expect(menu.presses.last == 5)
        #expect(menu.presses.filter { $0 == 5 }.count == 1)
    }

    @Test func stopsWhenThePageIsMissing() async throws {
        let menu = FakeMenu(isOn: false)
        let (camera, _) = try await connect(menu)
        defer { camera.disconnect() }
        try await camera.beginScreen()
        await #expect(throws: SonyCamera.LogError.self) {
            try await camera.openShootingPage(group: "Shooting Mode", item: "Nothing", pause: .zero) { _ in menu.screen }
        }
        #expect(!menu.presses.contains(5))
    }
}
