import Foundation

/// What Sony cameras say over Bluetooth LE.
public enum SonyAdvertisement {
    /// Manufacturer data: Sony's company ID, then the camera device type.
    /// The name isn't used: its owner can change it.
    public static func isCamera(_ manufacturerData: Data) -> Bool {
        Array(manufacturerData.prefix(4)) == [0x2D, 0x01, 0x03, 0x00]
    }

    /// The power switch, from characteristic CC03 (as AlphaLink reads it).
    public static func isSwitchOn(_ cc03: Data) -> Bool? {
        cc03.count >= 4 ? Array(cc03)[3] != 0 : nil
    }
}
