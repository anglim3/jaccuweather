import SwiftUI

// Navy-glass skeleton placeholders. Cards stay the real WeatherCard /
// ForecastPanel glass. Only the bars and circles inside them shimmer, so
// there is never glass on glass.

private enum SkeletonStyle {
    static let fill = Color.white.opacity(0.12)
    static let sweepPeriod: Double = 2.2
    static let pulsePeriod: Double = 1.6
    static let fade = Animation.easeInOut(duration: 0.35)
}

// MARK: - Shimmer

private struct JWShimmerDateKey: EnvironmentKey {
    static let defaultValue: Date? = nil
}

private extension EnvironmentValues {
    var jwShimmerDate: Date? {
        get { self[JWShimmerDateKey.self] }
        set { self[JWShimmerDateKey.self] = newValue }
    }
}

private struct JWSkeletonShimmerRoot: ViewModifier {
    func body(content: Content) -> some View {
        TimelineView(.animation) { timeline in
            content.environment(\.jwShimmerDate, timeline.date)
        }
    }
}

/// Slow, low-contrast light sweep clipped to the placeholder. With Reduce
/// Motion on it becomes a gentle opacity pulse instead.
private struct JWShimmer: ViewModifier {
    var cornerRadius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.jwShimmerDate) private var sharedDate

    func body(content: Content) -> some View {
        if let sharedDate {
            shimmerBody(content: content, date: sharedDate)
        } else {
            TimelineView(.animation) { timeline in
                shimmerBody(content: content, date: timeline.date)
            }
        }
    }

    @ViewBuilder
    private func shimmerBody(content: Content, date: Date) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let t = date.timeIntervalSinceReferenceDate
        if reduceMotion {
            let wave = (sin(t * 2 * .pi / SkeletonStyle.pulsePeriod) + 1) / 2
            content.opacity(0.85 + 0.15 * wave)
        } else {
            let phase = t.truncatingRemainder(dividingBy: SkeletonStyle.sweepPeriod) / SkeletonStyle.sweepPeriod
            content.overlay {
                GeometryReader { geo in
                    let band = max(geo.size.width * 0.6, 24)
                    LinearGradient(
                        colors: [.clear, Color.white.opacity(0.13), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: band)
                    .offset(x: -band + (geo.size.width + band) * phase)
                }
                .clipShape(shape)
                .allowsHitTesting(false)
            }
        }
    }
}

extension View {
    func jwShimmer(cornerRadius: CGFloat = 8) -> some View {
        modifier(JWShimmer(cornerRadius: cornerRadius))
    }

    func jwSkeletonShimmerRoot() -> some View {
        modifier(JWSkeletonShimmerRoot())
    }

    /// Cross-fades between skeleton and content when `loading` flips.
    func jwSkeletonFade(_ loading: Bool) -> some View {
        animation(SkeletonStyle.fade, value: loading)
    }
}

// MARK: - Primitives

struct SkeletonBar: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12

    var body: some View {
        Capsule()
            .fill(SkeletonStyle.fill)
            .frame(width: width, height: height)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .jwShimmer(cornerRadius: height / 2)
            .accessibilityHidden(true)
    }
}

struct SkeletonCircle: View {
    var size: CGFloat = 28

    var body: some View {
        Circle()
            .fill(SkeletonStyle.fill)
            .frame(width: size, height: size)
            .jwShimmer(cornerRadius: size / 2)
            .accessibilityHidden(true)
    }
}

/// A flat rounded block (chart, map, arc). Static fill plus shimmer.
struct SkeletonBlock: View {
    var height: CGFloat
    var cornerRadius: CGFloat = JWMetrics.radiusSm

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.white.opacity(0.08))
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .jwShimmer(cornerRadius: cornerRadius)
            .accessibilityHidden(true)
    }
}

/// Same shape as `.jwMetricTile`: circle, then two or three bars.
struct SkeletonMetricTile: View {
    var lines: Int = 3
    var minHeight: CGFloat = 64

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            SkeletonCircle(size: 36)
            VStack(alignment: .leading, spacing: 5) {
                SkeletonBar(width: 48, height: 9)
                SkeletonBar(width: 72, height: 14)
                if lines > 2 { SkeletonBar(width: 56, height: 8) }
            }
            Spacer(minLength: 0)
        }
        .jwMetricTile(minHeight: minHeight)
        .accessibilityHidden(true)
    }
}

// MARK: - Now

enum SkeletonMetrics {
    /// Real 2x2 tiles carry three text lines, so they run taller than the
    /// two-line pressure and air quality rows.
    static let gridTileHeight: CGFloat = 74
    static let rowTileHeight: CGFloat = 64
}

struct NowHeroSkeleton: View {
    var body: some View {
        WeatherCard(title: "", prominence: .hero) {
            VStack(alignment: .leading, spacing: 2) {
                SkeletonBar(width: 200, height: 28)
                SkeletonBar(width: 220, height: 15)
            }

            HStack(alignment: .center, spacing: 12) {
                SkeletonCircle(size: 68)
                SkeletonBar(width: 140, height: 54)
                VStack(alignment: .leading, spacing: 6) {
                    SkeletonBar(width: 70, height: 12)
                    SkeletonBar(width: 48, height: 10)
                }
                Spacer(minLength: 0)
            }
            .frame(minHeight: 72, alignment: .center)

            // Same divider and 48pt arc row as the live SunArcView.
            VStack(spacing: 0) {
                Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
                SunArcSkeleton()
                    .padding(.top, 8)
                    .padding(.bottom, 10)
            }

            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    SkeletonMetricTile(minHeight: SkeletonMetrics.gridTileHeight)
                    SkeletonMetricTile(minHeight: SkeletonMetrics.gridTileHeight)
                }
                GridRow {
                    SkeletonMetricTile(minHeight: SkeletonMetrics.gridTileHeight)
                    SkeletonMetricTile(minHeight: SkeletonMetrics.gridTileHeight)
                }
                GridRow {
                    SkeletonMetricTile(lines: 2, minHeight: SkeletonMetrics.rowTileHeight)
                        .gridCellColumns(2)
                }
                GridRow {
                    SkeletonMetricTile(lines: 2, minHeight: SkeletonMetrics.rowTileHeight)
                        .gridCellColumns(2)
                }
            }
        }
        .jwSkeletonShimmerRoot()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading weather")
    }
}

struct MoonCardSkeleton: View {
    var body: some View {
        WeatherCard(title: "Moon") {
            HStack(alignment: .center, spacing: 12) {
                SkeletonCircle(size: 44)
                VStack(alignment: .leading, spacing: 8) {
                    SkeletonBar(width: 120, height: 14)
                    SkeletonBar(width: 90, height: 11)
                    SkeletonBar(width: 170, height: 11)
                    SkeletonBar(width: 150, height: 9)
                }
                Spacer(minLength: 0)
            }
        }
        .jwSkeletonShimmerRoot()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading moon")
    }
}


/// Sunrise and sunset caption stacks with the same half-ellipse the live
/// card uses, so this row keeps the hero's height and rhythm.
private struct SunArcSkeleton: View {
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                SkeletonBar(width: 56, height: 8)
                SkeletonBar(width: 52, height: 11)
            }
            .frame(maxWidth: 88, alignment: .leading)
            .frame(height: 48)
            SunArcStroke()
                .frame(maxWidth: .infinity)
                .frame(height: 48)
            VStack(alignment: .trailing, spacing: 2) {
                SkeletonBar(width: 56, height: 8)
                SkeletonBar(width: 52, height: 11)
            }
            .frame(maxWidth: 88, alignment: .trailing)
            .frame(height: 48)
        }
        .frame(height: 48)
        .accessibilityHidden(true)
    }
}

private struct SunArcStroke: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                path.move(to: CGPoint(x: 0, y: h))
                for step in 1...48 {
                    let t = CGFloat(step) / 48
                    let theta = Double.pi * (1 - Double(t))
                    let x = w * (0.5 + 0.5 * CGFloat(cos(theta)))
                    let y = h * (1 - CGFloat(sin(theta)))
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            .stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .frame(height: 48)
        .accessibilityHidden(true)
    }
}

// MARK: - Forecast

struct HourlyForecastSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: ForecastLayout.cardSpacing) {
            SkeletonBlock(height: ForecastLayout.chartHeight)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: ForecastLayout.rowSpacing) {
                    ForEach(0..<6, id: \.self) { _ in chip }
                }
                .padding(.vertical, ForecastLayout.spacingXXS)
            }
            .scrollDisabled(true)
        }
        .jwSkeletonShimmerRoot()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading forecast")
    }

    private var chip: some View {
        VStack(spacing: ForecastLayout.spacingTight) {
            SkeletonBar(width: 36, height: 11)
            SkeletonCircle(size: ForecastLayout.hourlyIconSize)
            SkeletonBar(width: 32, height: 14)
        }
        .padding(.vertical, ForecastLayout.tilePaddingV)
        .padding(.horizontal, ForecastLayout.hourChipPaddingH)
        .frame(width: ForecastLayout.hourChipWidth)
        .jwInsetTile()
    }
}

struct DailyForecastSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: ForecastLayout.cardSpacing) {
            SkeletonBlock(height: ForecastLayout.chartHeight)
            VStack(spacing: ForecastLayout.rowSpacing) {
                ForEach(0..<7, id: \.self) { _ in row }
            }
        }
        .jwSkeletonShimmerRoot()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading forecast")
    }

    private var row: some View {
        HStack(alignment: .center, spacing: ForecastLayout.dayColumnSpacing) {
            SkeletonCircle(size: ForecastLayout.dailyIconSize)
            VStack(alignment: .leading, spacing: 4) {
                SkeletonBar(width: 36, height: 12)
                SkeletonBar(width: 28, height: 9)
            }
            .frame(width: ForecastLayout.dayColumnWidth, alignment: .leading)
            SkeletonBar(width: 24, height: 10)
            SkeletonBar(height: ForecastLayout.rangeBarHeight + 2)
            SkeletonBar(width: 24, height: 10)
            Spacer().frame(width: ForecastLayout.chevronWidth)
        }
        .padding(.horizontal, ForecastLayout.tilePaddingH)
        .padding(.vertical, ForecastLayout.tilePaddingV)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jwInsetTile()
    }
}

/// Stands in for the series menu so the panel header keeps its height.
struct SeriesMenuSkeleton: View {
    var body: some View {
        SkeletonBar(width: 72, height: 12)
            .padding(.horizontal, ForecastLayout.pillPaddingH)
            .padding(.vertical, ForecastLayout.pillPaddingV)
            .jwInsetTile(emphasized: true)
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

// MARK: - Health

struct PollenRowsSkeleton: View {
    var rows: Int = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(0..<rows, id: \.self) { _ in
                HStack(spacing: 10) {
                    SkeletonCircle(size: 22)
                    SkeletonBar(width: 80, height: 12)
                    Spacer(minLength: 8)
                    SkeletonBar(width: 56, height: 12)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading pollen")
    }
}

struct HealthSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: JWMetrics.sectionGap) {
            WeatherCard(title: "Today", titleStyle: .section) {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(0..<4, id: \.self) { _ in
                        HStack(spacing: 12) {
                            SkeletonCircle(size: 28)
                            VStack(alignment: .leading, spacing: 5) {
                                SkeletonBar(width: 90, height: 13)
                                SkeletonBar(width: 150, height: 10)
                            }
                            Spacer(minLength: 8)
                            SkeletonBar(width: 48, height: 13)
                        }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Loading health")
            }
            WeatherCard(title: "Pollen", titleStyle: .section) {
                PollenRowsSkeleton()
            }
        }
        .jwSkeletonShimmerRoot()
    }
}

// MARK: - Radar

/// Shimmering block laid over the map while frames load.
struct RadarMapSkeleton: View {
    var body: some View {
        RoundedRectangle(cornerRadius: JWMetrics.radius, style: .continuous)
            .fill(Color.white.opacity(0.06))
            .jwShimmer(cornerRadius: JWMetrics.radius)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading radar")
    }
}

// MARK: - Search

struct SearchResultsSkeleton: View {
    var rows: Int = 3

    var body: some View {
        ForEach(0..<rows, id: \.self) { _ in
            VStack(alignment: .leading, spacing: 6) {
                SkeletonBar(width: 140, height: 13)
                SkeletonBar(width: 100, height: 9)
            }
            .padding(.vertical, 2)
            .accessibilityHidden(true)
        }
    }
}
