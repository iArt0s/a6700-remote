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

/// Picture profile, `0xD23F`.  The A6700 offers these 13 in movies, the same
/// set as in its menu; the names are matched by order (2026-11-30).
public struct PictureProfile: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] =
        [(Self(rawValue: 0), "Off")]
        + [1, 2, 3, 4, 5, 6, 10, 11].map { (Self(rawValue: $0), "PP\($0)") }
        + (1...4).map { (Self(rawValue: 0x40 + $0), "PPLUT\($0)") }
}

/// Creative look, `0xD0FA`: the A6700's ten looks and six custom ones, the
/// names matched by order (2026-11-30).
public struct CreativeLook: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] =
        ["ST", "PT", "NT", "VV", "VV2", "FL", "IN", "SH", "BW", "SE"].enumerated()
        .map { (Self(rawValue: UInt64($0.offset + 1)), $0.element) }
        + (1...6).map { (Self(rawValue: 0x100 + $0), "Custom \($0)") }
}

// The names below are in the order of Sony's SDK reference. The values the
// A6700 reported matched the icons on its screen, 2026-11-30.

/// What the camera recognises, `0xD158`.
public struct RecognitionTarget: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] =
        ["Person", "Animal + Bird", "Animal", "Bird", "Insect", "Car/Train", "Plane", "Auto"].enumerated()
        .map { (Self(rawValue: UInt64($0.offset + 1)), $0.element) }
}

/// Soft Skin Effect, `0xD178`.
public struct SoftSkinEffect: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] =
        ["Off", "Low", "Mid", "High"].enumerated().map { (Self(rawValue: UInt64($0.offset + 1)), $0.element) }
}

/// What a touch on the screen does, `0xD283`.
public struct TouchFunction: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] = [
        "Off", "Touch Shutter", "Touch Focus", "Touch Tracking", "Touch AE", "Shutter + AE on", "Shutter + AE off",
        "Focus + AE on", "Focus + AE off", "Tracking + AE on", "Tracking + AE off",
    ].enumerated().map { (Self(rawValue: UInt64($0.offset + 1)), $0.element) }
}

/// Off is 1, on is 2: subject recognition, `0xD157`.
public struct OffOnFromOne: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] = [
        (Self(rawValue: 1), "Off"), (Self(rawValue: 2), "On"),
    ]
}

/// Off is 0, on is 1: the movie self-timer, `0xD29C` and `0xD29F`.
public struct OffOnFromZero: CameraValueSet {
    public let rawValue: UInt64
    public init(rawValue: UInt64) { self.rawValue = rawValue }
    public static let labels: [(value: Self, label: String)] = [
        (Self(rawValue: 0), "Off"), (Self(rawValue: 1), "On"),
    ]
}
