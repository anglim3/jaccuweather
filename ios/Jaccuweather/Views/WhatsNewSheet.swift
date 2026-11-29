import SwiftUI

/// Tight square viewBoxes (128-unit Meteocon canvas) so each glyph fills a fixed frame.
enum WhatsNewIconLayout {
    static let size: CGFloat = 32
    static let settingsSize: CGFloat = 36
    static let settingsIcon = WhatsNewItem(icon: "clear-day", folder: "weather", text: "What's New")

    /// Measured ink bounds, padded 12% and squared so thin icons don't look like dots.
    static func contentViewBox(folder: String, icon: String) -> String? {
        let boxes: [String: String] = [
            "weather/clear-day": "10.24 10.24 107.52 107.52",
            "cards/sunrise": "10.24 10.24 107.52 107.52",
            "cards/barometer": "19.2 19.2 89.6 89.6",
            "cards/smoke": "19.2 29.7 89.6 89.6",
            "weather/clear-night": "28.13 28.13 72.24 72.24",
            "cards/wind": "16.9 16.4 95.2 95.2",
            "cards/starry-night": "39.15 36.4 53.2 53.2"
        ]
        return boxes["\(folder)/\(icon)"]
    }
}

struct WhatsNewGlyph: View {
    let icon: String
    let folder: String
    var size: CGFloat = WhatsNewIconLayout.size

    var body: some View {
        SVGIconView(
            fileName: icon,
            folder: folder,
            pointSize: size,
            contentViewBox: WhatsNewIconLayout.contentViewBox(folder: folder, icon: icon)
        )
        .frame(width: size, height: size)
    }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss

    let store: WhatsNewStore

    private var theme: JWPalette { JWPalette.dark }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: JWMetrics.sectionGap) {
                    WeatherCard(title: "Version \(store.currentVersion)", titleStyle: .section) {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(store.notes.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .center, spacing: 14) {
                                    WhatsNewGlyph(icon: item.icon, folder: item.folder)
                                    Text(item.text)
                                        .font(.body)
                                        .foregroundStyle(theme.text)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Button { finish() } label: {
                        Text("Continue")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.accent)
                    .jwGlass(.panel)
                    .accessibilityIdentifier("whats-new-continue")
                }
                .padding(16)
                .padding(.bottom, 12)
            }
            .jwScreenChrome()
            .navigationTitle("What's New")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { finish() }
                }
            }
        }
        .accessibilityIdentifier("whats-new-sheet")
        // Swipe-to-dismiss also lands here, so the version is always recorded.
        .onDisappear { store.recordCurrentVersion() }
    }

    private func finish() {
        store.recordCurrentVersion()
        dismiss()
    }
}
