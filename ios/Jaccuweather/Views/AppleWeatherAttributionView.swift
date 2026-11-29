import SwiftUI

/// Apple Weather mark and legal link. Renders nothing when attribution cannot be loaded.
struct AppleWeatherAttributionView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var attribution: WeatherKitAttribution?

    private var theme: JWPalette { JWPalette.forScheme(colorScheme) }

    var body: some View {
        Group {
            if let attribution {
                VStack(alignment: .leading, spacing: 6) {
                    AsyncImage(url: colorScheme == .dark ? attribution.combinedMarkDarkURL : attribution.combinedMarkLightURL) { image in
                        image
                            .resizable()
                            .scaledToFit()
                    } placeholder: {
                        Color.clear
                    }
                    .frame(height: 15)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Apple Weather")
                    Link(destination: attribution.legalPageURL) {
                        Text("Other data sources")
                            .font(.caption.weight(.semibold))
                            .underline()
                    }
                    .tint(theme.accent)
                }
                .accessibilityIdentifier("apple-weather-credit")
            }
        }
        .task {
            if attribution == nil {
                attribution = await WeatherKitClient.attribution()
            }
        }
    }
}
