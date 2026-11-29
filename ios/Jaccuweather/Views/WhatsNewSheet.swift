import SwiftUI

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
                                    SVGIconView(fileName: item.icon, folder: item.folder, pointSize: 32)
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
