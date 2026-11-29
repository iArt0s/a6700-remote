import Foundation
import SonyProtocol
import Testing

@testable import SonyRemote

@MainActor
struct MovieTests {
    /// A camera whose movie button toggles the recording state, unless `isDeaf`.
    private func connect(recording: UInt8 = 0, isDeaf: Bool = false, mode: UInt32 = 0x78053) async throws -> (
        SonyCamera, FakeTransport
    ) {
        let transport = try FakeTransport.a6700(priorityKey: 1)
        let answer = transport.respond
        var state = recording
        transport.respond = { command, data in
            let (response, original) = try answer(command, data)
            var reply = original
            if command.operation == .getAllExtDevicePropInfo {
                reply = try FakeTransport.dataset(reply, setting: 0xD21D, to: state)
                reply = try FakeTransport.dataset(reply, setting: 0x500E, to: mode)
            }
            let isRelease = data == Data([1, 0])
            if command.operation == .controlDevice, command.parameters.first == 0xD2C8, isRelease, !isDeaf {
                state = state == 0 ? 1 : 0
            }
            return (response, reply)
        }
        let camera = SonyCamera(name: "A6700", transport: transport)
        try await camera.connect()
        return (camera, transport)
    }

    @Test func startsRecordingAndWaitsForTheCamera() async throws {
        let (camera, transport) = try await connect()
        defer { camera.disconnect() }
        #expect(!camera.isRecording)
        try await camera.setRecording(true)
        #expect(camera.isRecording)
        #expect(transport.sent(.controlDevice).map(\.data) == [Data([2, 0]), Data([1, 0])])
    }

    @Test func stopsRecording() async throws {
        let (camera, _) = try await connect(recording: 1)
        defer { camera.disconnect() }
        try await camera.setRecording(false)
        #expect(!camera.isRecording)
    }

    /// The button toggles: pressing it when already right would undo it.
    @Test(arguments: [UInt8(0), 1]) func sendsNothingWhenAlreadyRight(state: UInt8) async throws {
        let (camera, transport) = try await connect(recording: state)
        defer { camera.disconnect() }
        try await camera.setRecording(state == 1)
        #expect(transport.sent(.controlDevice).isEmpty)
    }

    @Test func reportsACameraThatDoesNotStart() async throws {
        let (camera, transport) = try await connect(isDeaf: true)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.MovieError.notConfirmed) {
            try await camera.setRecording(true, timeout: .milliseconds(50))
        }
        #expect(transport.sent(.controlDevice).count == 2)
    }

    @Test(arguments: [(UInt32(0x78053), true), (0x9805C, true), (0xC8093, true), (0x1, false), (0x58014, false)])
    func knowsMovieModes(mode: UInt32, expected: Bool) async throws {
        let (camera, _) = try await connect(mode: mode)
        defer { camera.disconnect() }
        #expect(camera.isMovieMode == expected)
    }
}
