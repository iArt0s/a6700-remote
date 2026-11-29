import Foundation
import SonyProtocol
import Testing

@testable import SonyRemote

@MainActor
struct PowerTests {
    private func connect(recording: UInt8 = 0, priority: UInt8 = 0) async throws -> (SonyCamera, FakeTransport) {
        let transport = try FakeTransport.a6700(priorityKey: priority)
        let answer = transport.respond
        transport.respond = { command, data in
            let (response, reply) = try answer(command, data)
            // The camera is gone by the time the button is released.
            if command.operation == .controlDevice, data == Data([1, 0]) { throw PTPSessionError.deviceRemoved }
            guard command.operation == .getAllExtDevicePropInfo else { return (response, reply) }
            return (response, try FakeTransport.dataset(reply, setting: 0xD21D, to: recording))
        }
        let camera = SonyCamera(name: "A6700", transport: transport)
        camera.prefersPCPriority = priority == 1
        try await camera.connect()
        return (camera, transport)
    }

    @Test func pressesPowerOffAndAcceptsTheCameraLeaving() async throws {
        let (camera, transport) = try await connect()
        defer { camera.disconnect() }
        try await camera.powerOff()
        let sent = transport.sent(.controlDevice)
        #expect(sent.map(\.command.parameters) == [[0xD301], [0xD301]])
        #expect(sent.map(\.data) == [Data([2, 0]), Data([1, 0])])
    }

    @Test func givesTheDialsBackFirst() async throws {
        let (camera, transport) = try await connect(priority: 1)
        defer { camera.disconnect() }
        try await camera.powerOff()
        #expect(transport.sent(.setExtDevicePropValue).last?.data == Data([0]))
        #expect(camera.prefersPCPriority)
    }

    @Test func refusesWhileRecording() async throws {
        let (camera, transport) = try await connect(recording: 1)
        defer { camera.disconnect() }
        await #expect(throws: SonyCamera.PowerError.recording) { try await camera.powerOff() }
        #expect(transport.sent(.controlDevice).isEmpty)
    }
}
