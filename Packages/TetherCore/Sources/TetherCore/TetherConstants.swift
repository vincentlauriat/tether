import Foundation

/// Identifiers and well-known values shared by every Tether module.
public enum TetherConstants {
    /// Reverse-DNS prefix of every bundle identifier (`<prefix>.mac`, `<prefix>.ios`, `<prefix>.daemon`).
    public static let bundlePrefix = "fr.lauriat.tether"

    /// `os.Logger` subsystem; the category is the module name.
    public static let logSubsystem = "fr.lauriat.tether"

    /// TCP port of the Tether session protocol listener.
    public static let tspPort: UInt16 = 7341

    /// Loopback TCP port of the agent hook endpoint.
    public static let hookPort: UInt16 = 7342

    /// Bonjour service type advertised by the host.
    public static let bonjourServiceType = "_tether._tcp"
}
