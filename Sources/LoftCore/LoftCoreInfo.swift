#if !arch(arm64)
#error("Loft supports Apple Silicon (arm64) only.")
#endif

/// Shared library metadata for LoftCore.
public enum LoftCoreInfo {
    public static let version = "0.3.0"

    public static func formattedBanner() -> String {
        "loft \(version)"
    }
}
