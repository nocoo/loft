/// Shared library metadata for LoftCore.
public enum LoftCoreInfo {
    public static let version = "0.2.0"
    public static let bundleIdentifier = "com.nocoo.loft"
    public static let cliBundleIdentifier = "com.nocoo.loft.cli"

    public static func formattedBanner() -> String {
        "loft \(version)"
    }
}
