import Foundation

struct PollenService {
    func load(latitude: Double, longitude: Double) async -> JSONMap? {
        try? await fetchOpenMeteo(latitude: latitude, longitude: longitude)
    }

    private func fetchOpenMeteo(latitude: Double, longitude: Double) async throws -> JSONMap {
        let raw = try await HTTPClient.getJSONObject(APIEndpoints.openMeteoPollen(latitude: latitude, longitude: longitude))
        var dict = JSONMap(raw).raw
        dict["pollen_source"] = "open-meteo"
        return JSONMap(dict)
    }
}
