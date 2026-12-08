import Foundation

/// Maps fader positions (`0.0...1.0`) to linear gain.
/// Silence at `0`, `-60...-20 dB` over the first quarter and `-20...+12 dB` over the rest,
/// matching `android/core/.../FaderLaw.kt`.
public enum FaderLaw {
    public static let maxDB: Float = 12.0
    public static let minDB: Float = -60.0
    private static let kneeDB: Float = -20.0
    private static let kneePosition: Float = 0.25

    public static let maxGain: Float = dbToGain(maxDB)
    public static let unityPosition: Float = dbToPosition(0.0)

    public static func gainToDB(_ gain: Float) -> Float {
        gain <= 0 ? -.infinity : 20.0 * log10f(gain)
    }

    public static func dbToGain(_ db: Float) -> Float {
        db == -.infinity ? 0 : powf(10.0, db / 20.0)
    }

    public static func dbToPosition(_ db: Float) -> Float {
        let raw: Float
        if db == -.infinity {
            raw = 0
        } else if db < kneeDB {
            raw = kneePosition * (db - minDB) / (kneeDB - minDB)
        } else {
            raw = kneePosition + (1.0 - kneePosition) * (db - kneeDB) / (maxDB - kneeDB)
        }
        return min(max(raw, 0), 1)
    }

    public static func positionToDB(_ position: Float) -> Float {
        let p = min(max(position, 0), 1)
        if p <= 0 {
            return -.infinity
        } else if p < kneePosition {
            return minDB + p / kneePosition * (kneeDB - minDB)
        } else {
            return kneeDB + (p - kneePosition) / (1.0 - kneePosition) * (maxDB - kneeDB)
        }
    }

    public static func gainToPosition(_ gain: Float) -> Float {
        dbToPosition(gainToDB(gain))
    }

    public static func positionToGain(_ position: Float) -> Float {
        dbToGain(positionToDB(position))
    }

    /// Formats a dB value: `"-3.2"`, `"+6.0"`, `"0.0"`, `"-inf"`.
    public static func format(_ db: Float) -> String {
        if db == -.infinity || db < -150.0 {
            return "-inf"
        } else if db >= 0.05 {
            return String(format: "+%.1f", locale: Locale(identifier: "en_US_POSIX"), db)
        } else if db > -0.05 {
            return "0.0"
        } else {
            return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), db)
        }
    }
}
