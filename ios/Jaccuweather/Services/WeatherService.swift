import Foundation

struct WeatherService {
    /// Required load: the single-model forecast. Shaped by the same normalizer as the ensemble.
    func forecast(latitude: Double, longitude: Double) async throws -> WeatherBundle {
        let raw = try await HTTPClient.getJSONObject(APIEndpoints.forecast(latitude: latitude, longitude: longitude))
        let normalized = LogicEngine.shared.normalizeEnsemble(raw, latitude: latitude, longitude: longitude)
        return WeatherBundle(root: normalized)
    }

    /// Optional load: the multi-model ensemble. Callers treat any failure as "unavailable".
    func ensemble(latitude: Double, longitude: Double) async throws -> WeatherBundle {
        let raw = try await HTTPClient.getJSONObject(APIEndpoints.ensemble(latitude: latitude, longitude: longitude))
        let normalized = LogicEngine.shared.normalizeEnsemble(raw, latitude: latitude, longitude: longitude)
        return WeatherBundle(root: normalized)
    }
}
