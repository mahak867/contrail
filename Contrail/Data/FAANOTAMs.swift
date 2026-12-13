import Foundation

// MARK: - FAA NOTAM API (bring your own free client ID and secret: https://api.faa.gov)
// Only called when both credentials are in the Keychain; without them Contrail never asks for NOTAMs.

enum FAANOTAMs {
    /// Raw NOTAM texts for one airport, or nil on any failure (bad credentials, no network, unknown airport).
    static func texts(for a: AirportRef, clientID: String, clientSecret: String) async -> [String]? {
        let icao = a.icao.urlCode
        guard !icao.isEmpty, !clientID.isEmpty, !clientSecret.isEmpty,
              let url = URL(string: "https://external-api.faa.gov/notamapi/v1/notams?icaoLocation=\(icao)&pageSize=200"),
              let data = try? await HTTP.get(url, headers: ["client_id": clientID, "client_secret": clientSecret, "Accept": "application/json"], ttl: 300)
        else { return nil }
        return NOTAMDecoder.texts(fromFAA: data)
    }
}
