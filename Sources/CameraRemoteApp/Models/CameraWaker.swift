import CaptureCore
import CoreBluetooth
import Observation

/// Turns a sleeping camera on: connecting over Bluetooth LE is what wakes
/// it, nothing is written.  It has only worked once the camera is on USB.
@MainActor
@Observable
final class CameraWaker: NSObject {
    private(set) var isBusy = false
    private(set) var message: String?

    @ObservationIgnored private let isCameraOnUSB: () -> Bool
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var didConnect = false

    private static let service = CBUUID(string: "8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF")
    private static let state = CBUUID(string: "CC03")
    private static let knownKey = "camera-remote.bluetooth.camera.v1"
    /// Scanning, pairing and the camera's own start-up.
    private static let patience: Duration = .seconds(40)

    init(isCameraOnUSB: @escaping () -> Bool) {
        self.isCameraOnUSB = isCameraOnUSB
        super.init()
    }

    func turnOn() {
        guard !isBusy else { return }
        isBusy = true
        didConnect = false
        message = "Looking for the camera over Bluetooth…"
        deadline = Task {
            let end = ContinuousClock.now + Self.patience
            while ContinuousClock.now < end, !Task.isCancelled {
                if isCameraOnUSB() { return finish("The camera is on.") }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard !Task.isCancelled else { return }
            finish(
                didConnect
                    ? "The camera answered over Bluetooth but didn't appear on USB. Is its power switch on?"
                    : "The camera didn't answer over Bluetooth. Check that Cnct. while Power OFF is on.")
        }
        // Made on first use, so macOS only asks for Bluetooth then.
        if let central {
            begin(central)
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    private func begin(_ central: CBCentralManager) {
        guard isBusy, peripheral == nil else { return }
        switch central.state {
        case .poweredOn: break
        case .poweredOff: return finish("Bluetooth is off on this Mac.")
        case .unauthorized:
            return finish("Allow Bluetooth for A6700 Remote in System Settings › Privacy & Security.")
        case .unsupported: return finish("This Mac has no Bluetooth LE.")
        default: return
        }
        if let known = UserDefaults.standard.string(forKey: Self.knownKey).flatMap(UUID.init),
            let peripheral = central.retrievePeripherals(withIdentifiers: [known]).first
        {
            connect(peripheral, central)
        } else {
            central.scanForPeripherals(withServices: nil)
        }
    }

    private func connect(_ peripheral: CBPeripheral, _ central: CBCentralManager) {
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        message = "Waking the camera…"
        central.connect(peripheral)
    }

    private func finish(_ text: String) {
        Log.ptp.notice("wake: \(text, privacy: .public)")
        deadline?.cancel()
        deadline = nil
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        isBusy = false
        message = text
    }
}

extension CameraWaker: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) { begin(central) }

    func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard isBusy, self.peripheral == nil,
            let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
            SonyAdvertisement.isCamera(data)
        else { return }
        connect(peripheral, central)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        didConnect = true
        message = "Connected over Bluetooth. Waiting for the camera to start…"
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        guard isBusy else { return }
        // A forgotten camera: look for it afresh.
        UserDefaults.standard.removeObject(forKey: Self.knownKey)
        self.peripheral = nil
        central.scanForPeripherals(withServices: nil)
    }

    /// The camera drops the link on its own; the wait for USB goes on.
    func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        Log.ptp.notice("wake: Bluetooth disconnected \(String(describing: error), privacy: .public)")
    }
}

extension CameraWaker: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { return }
        peripheral.discoverCharacteristics([Self.state], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        // Reading it needs pairing, so this is also what makes macOS offer it.
        guard let state = service.characteristics?.first(where: { $0.uuid == Self.state }) else { return }
        peripheral.readValue(for: state)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard isBusy else { return }
        if let error {
            Log.ptp.error("wake: state unreadable \(String(describing: error), privacy: .public)")
            finish(
                "The camera isn't paired with this Mac. Start Bluetooth pairing on the camera, then press Turn On again.")
            return
        }
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.knownKey)
        if let value = characteristic.value, SonyAdvertisement.isSwitchOn(value) == false {
            message = "The camera's power switch seems to be OFF; waiting in case it starts…"
        }
    }
}
