import ChiakiLib

public enum Versions {
    /// Phiên bản giao thức Remote Play PS5 mà chiaki lib nói được.
    public static var chiakiPS5: String {
        String(cString: chiaki_rp_version_string(CHIAKI_TARGET_PS5_1))
    }

    /// Phiên bản vietsub-core (Rust).
    public static var core: String { coreVersion() }
}
