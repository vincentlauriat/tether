/// The host's Bonjour TXT record (`docs/protocol/tsp-v1.md` §1): `id=<host_id>`. It is how a client knows a
/// `_tether._tcp` service belongs to a host it is paired with *before* dialling it (AD-19); the SPKI pin in the TLS
/// handshake still decides. Unknown keys are ignored.
public enum HostServiceTXT {
    public static let hostIDKey = "id"

    public static func record(hostID: String) -> [String: String] {
        [hostIDKey: hostID]
    }

    /// The `host_id` a service advertises, when it is one of `paired`; `nil` otherwise (never dial it).
    public static func pairedHostID(in record: [String: String], paired: Set<String>) -> String? {
        guard let id = record[hostIDKey], paired.contains(id) else { return nil }
        return id
    }
}
