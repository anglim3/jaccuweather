import Foundation

enum Secrets {
    static let defaultNWSUserAgent = "Jaccuweather/1.0 (personal iOS; https://github.com/anglim3/jaccuweather)"

    static let openMeteoUserAgent = "Jaccuweather/1.0 (https://github.com/anglim3/jaccuweather)"

    static var nwsUserAgent: String {
        let bundled = bundleString("NWS_USER_AGENT")
        if bundled.isEmpty || bundled.contains("$(") || bundled.localizedCaseInsensitiveContains("edit-this-contact") {
            return defaultNWSUserAgent
        }
        return bundled
    }

    private static func bundleString(_ key: String) -> String {
        let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
