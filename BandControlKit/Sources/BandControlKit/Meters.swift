import Foundation

/// One byte peak levels used by `Meters`: 0 is silence (below -60 dBFS), otherwise half dB steps from -60 dBFS.
/// Matches `crates/bandcontrol-proto/src/meters.rs`.
public enum MeterLevel {
    public static let floorDB: Float = -60.0

    /// Encodes a linear peak amplitude (`1.0 == 0 dBFS`).
    public static func encode(_ peak: Float) -> UInt8 {
        let db = 20.0 * log10f(peak)
        if db.isNaN || db < floorDB {
            return 0
        }
        let steps = ((db - floorDB) * 2.0).rounded() + 1.0
        let clamped = min(max(steps, 1.0), 255.0)
        return UInt8(clamped)
    }

    /// dBFS of an encoded peak, `nil` for silence.
    public static func decode(_ byte: UInt8) -> Float? {
        guard byte != 0 else { return nil }
        return Float(byte - 1) / 2.0 + floorDB
    }
}
