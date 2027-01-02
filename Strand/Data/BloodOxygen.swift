import Foundation

/// NROOP shows no blood oxygen on the iPhone. A WHOOP strap gives no percentage over Bluetooth, so the only figures are
/// imported ones, and beside live measurements they passed for one. Nothing is deleted: an imported reading stays in
/// the store, in exports and in backups. The Mac app still shows it.
enum BloodOxygen {
    #if os(iOS)
    static let isShown = false
    #else
    static let isShown = true
    #endif

    /// Every key such a figure is kept under.
    private static let keys: Set<String> = ["spo2", "spo2raw", "spo2_candidate"]

    /// Whether a metric may be listed or drawn.
    static func allows(_ key: String) -> Bool { isShown || !keys.contains(key) }
}
