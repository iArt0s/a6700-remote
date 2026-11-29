/// Movie file format, `0xD241`.  Names and order from Sony's SDK reference.
public struct MovieFormat: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] = [
        (Self(rawValue: 0x8), "XAVC S 4K"), (Self(rawValue: 0x9), "XAVC S HD"), (Self(rawValue: 0xB), "XAVC HS 4K"),
        (Self(rawValue: 0xE), "XAVC S-I 4K"), (Self(rawValue: 0xF), "XAVC S-I HD"),
    ]
}

/// Movie frame rate, `0xD286`.
public struct MovieFrameRate: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] =
        ["120p", "100p", "60p", "50p", "30p", "25p", "24p"].enumerated()
        .map { (Self(rawValue: UInt64($0.offset + 1)), $0.element) }
}

/// Movie bit rate, chroma and depth, `0xD242`: consecutive values from 0x26.
public struct MovieQuality: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] = [
        "600M 4:2:2 10bit", "500M 4:2:2 10bit", "400M 4:2:0 10bit", "300M 4:2:2 10bit", "280M 4:2:2 10bit",
        "250M 4:2:2 10bit", "240M 4:2:2 10bit", "222M 4:2:2 10bit", "200M 4:2:2 10bit", "200M 4:2:0 10bit",
        "200M 4:2:0 8bit", "185M 4:2:2 10bit", "150M 4:2:0 10bit", "150M 4:2:0 8bit", "140M 4:2:2 10bit",
        "111M 4:2:2 10bit", "100M 4:2:2 10bit", "100M 4:2:0 10bit", "100M 4:2:0 8bit", "93M 4:2:2 10bit",
        "89M 4:2:2 10bit", "75M 4:2:0 10bit", "60M 4:2:0 8bit", "50M 4:2:2 10bit", "50M 4:2:0 10bit",
        "50M 4:2:0 8bit", "45M 4:2:0 10bit", "30M 4:2:0 10bit", "25M 4:2:0 8bit", "16M 4:2:0 8bit",
        "520M 4:2:2 10bit", "260M 4:2:2 10bit",
    ].enumerated().map { (Self(rawValue: UInt64(0x26 + $0.offset)), $0.element) }
}
