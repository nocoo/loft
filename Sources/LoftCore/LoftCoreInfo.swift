#if !arch(arm64)
#error("Loft supports Apple Silicon (arm64) only.")
#endif

/// Shared library metadata for LoftCore.
public enum LoftCoreInfo {
    public static let version = "0.2.1"

    public static func formattedBanner() -> String {
        "loft \(version)"
    }
}
