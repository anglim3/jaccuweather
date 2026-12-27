import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func makeBundle(
    utcOffset: Int = -18000,
    current: [String: Any] = [:],
    hourly: [String: Any] = [:],
    daily: [String: Any] = [:]
) -> WeatherBundle {
    let root: [String: Any] = [
        "utc_offset_seconds": utcOffset,
        "current": current,
        "hourly": hourly,
        "daily": daily
    ]
    return WeatherBundle(root: JSONMap(root))
}

func todayUTC(offsetSeconds: Int) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
    let p = cal.dateComponents([.year, .month, .day], from: Date())
    return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
}

func dateOffset(_ days: Int, offsetSeconds: Int) -> String {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: offsetSeconds) ?? .gmt
    let base = cal.date(byAdding: .day, value: days, to: Date()) ?? Date()
    let p = cal.dateComponents([.year, .month, .day], from: base)
    return String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0)
}

@main
struct HealthAdditionsCheck {
    static func main() {
        let offset = -18000
        let today = todayUTC(offsetSeconds: offset)
        let d1 = dateOffset(1, offsetSeconds: offset)
        let d2 = dateOffset(2, offsetSeconds: offset)
        let d3 = dateOffset(3, offsetSeconds: offset)
        let d4 = dateOffset(4, offsetSeconds: offset)
        let d5 = dateOffset(5, offsetSeconds: offset)
        let dm1 = dateOffset(-1, offsetSeconds: offset)
        let dm2 = dateOffset(-2, offsetSeconds: offset)

        // 1. Air Quality breakdown + pollutants + 5-day hourly max + strippingUsAqi
        let pollenRaw: [String: Any] = [
            "current": [
                "us_aqi": 42.4,
                "pm2_5": 5.3,
                "pm10": 11.7,
                "ozone": 64.0,
                "nitrogen_dioxide": NSNull(),
                "sulphur_dioxide": Double.nan,
                "carbon_monoxide": 210.2,
                "dust": 0.0
            ] as [String: Any],
            "hourly": [
                "time": [
                    "\(today)T00:00", "\(today)T12:00",
                    "\(d1)T06:00", "\(d1)T15:00",
                    "\(d2)T12:00",
                    "\(d3)T12:00",
                    "\(d4)T12:00",
                    "\(d5)T12:00"
                ],
                "us_aqi": [35, 71.2, 48, 52, Double.nan, 110, 160, 210] as [Any]
            ] as [String: Any]
        ]
        let aq = AirQualityBreakdown.from(pollen: JSONMap(pollenRaw))
        check(aq.current?.value == 42 && aq.current?.category == "Good", "current AQI 42.4 is 42 Good")
        check(aq.rowDetail == "Good · PM2.5 5.3 µg/m³", "rowDetail got \(aq.rowDetail)")
        check(aq.pollutants.map(\.label) == ["PM2.5", "PM10", "Ozone", "CO"], "omits nil/NaN/zero dust, got \(aq.pollutants.map(\.label))")
        check(aq.daily.count == 5, "daily AQI skips NaN-only day and caps at 5, got \(aq.daily.count)")
        check(aq.daily[0].date == today && aq.daily[0].value == 71 && aq.daily[0].category == "Moderate", "day 0 max AQI is 71 Moderate")
        check(aq.daily[1].date == d1 && aq.daily[1].value == 52 && aq.daily[1].category == "Moderate", "day 1 max AQI is 52 Moderate")
        check(aq.daily[2].date == d3 && aq.daily[2].value == 110, "day 2 skips NaN-only d2")
        check(aq.daily[4].date == d5 && aq.daily[4].value == 210 && aq.daily[4].colorToken == "purple", "day 4 AQI 210 is purple")

        let stripped = PollenUsAqi.stripping(JSONMap(pollenRaw))
        check(stripped.map("current").number("us_aqi") == nil, "stripping removes current us_aqi")
        check(stripped.map("hourly").numbers("us_aqi").isEmpty, "stripping removes hourly us_aqi")
        check(stripped.map("current").number("pm2_5") == 5.3, "stripping preserves pm2_5")

        // 2. UV bands, 12-hour window, 5-day peak UV
        check(UVHealthSummary.band(for: 0).label == "Low", "UV 0 is Low")
        check(UVHealthSummary.band(for: 2.9).label == "Low", "UV 2.9 is Low")
        check(UVHealthSummary.band(for: 3).label == "Moderate", "UV 3 is Moderate")
        check(UVHealthSummary.band(for: 5.9).label == "Moderate", "UV 5.9 is Moderate")
        check(UVHealthSummary.band(for: 6).label == "High", "UV 6 is High")
        check(UVHealthSummary.band(for: 7.9).label == "High", "UV 7.9 is High")
        check(UVHealthSummary.band(for: 8).label == "Very High", "UV 8 is Very High")
        check(UVHealthSummary.band(for: 10.9).label == "Very High", "UV 10.9 is Very High")
        check(UVHealthSummary.band(for: 11).label == "Extreme", "UV 11 is Extreme")

        let uvBundle = makeBundle(
            utcOffset: offset,
            hourly: [
                "time": ["\(today)T10:00", "\(today)T11:00", "\(today)T12:00", "\(today)T13:00", "\(today)T14:00", "\(today)T15:00", "\(d2)T12:00"],
                "uv_index": [2.2, 3.4, 5.8, 6.1, 3.1, 2.0, 7.2]
            ],
            daily: [
                "time": [dm2, dm1, today, d1, d2, d3, d4],
                "uv_index_max": [2.0, 2.5, 6.1, 4.0, NSNull(), 8.4, 11.2] as [Any]
            ]
        )
        let uv = UVHealthSummary.from(weather: uvBundle)
        check(uv.label == "High" && uv.peakRounded == 6, "UV peak 6.1 is High")
        check(uv.windowText == "11 AM–2 PM", "multi-hour window got \(uv.windowText ?? "nil")")
        check(uv.detail == "Peak 6 · 11 AM–2 PM", "UV detail got \(uv.detail)")
        check(uv.daily.count == 5, "5-day UV count is 5")
        check(uv.daily[2].peakRounded == 7 && uv.daily[2].label == "High", "hourly fallback fills missing daily UV")
        check(uv.daily[4].label == "Extreme", "day 4 UV 11.2 is Extreme")

        let singleUV = UVHealthSummary.uvWindow(
            times: ["\(today)T11:00", "\(today)T12:00", "\(today)T13:00"],
            values: [2.5, 3.2, 2.9],
            datePrefix: today
        )
        check(singleUV == "12 PM", "single hour UV window is 12 PM, got \(singleUV ?? "nil")")

        let lowUVBundle = makeBundle(
            utcOffset: offset,
            hourly: [
                "time": ["\(today)T12:00"],
                "uv_index": [1.8]
            ],
            daily: [
                "time": [today],
                "uv_index_max": [2.1]
            ]
        )
        let lowUV = UVHealthSummary.from(weather: lowUVBundle)
        check(lowUV.detail == "Peak 2 · Low all day", "low UV detail got \(lowUV.detail)")

        // 3. Air Comfort thresholds + dewpoint_2m / dew_point_2m fallback + NaN safety
        check(AirComfortSummary.classify(feelsLike: -2, dewPoint: -5).label == "Extreme Cold", "<=0 Extreme Cold")
        check(AirComfortSummary.classify(feelsLike: 0, dewPoint: -5).label == "Extreme Cold", "0 Extreme Cold")
        check(AirComfortSummary.classify(feelsLike: 15, dewPoint: 10).label == "Very Cold", "<=20 Very Cold")
        check(AirComfortSummary.classify(feelsLike: 30, dewPoint: 20).label == "Freezing", "<=32 Freezing")
        check(AirComfortSummary.classify(feelsLike: 42, dewPoint: 30).label == "Chilly", "<=45 Chilly")
        check(AirComfortSummary.classify(feelsLike: 92, dewPoint: 72).label == "Heat Stress", ">=90 Heat Stress")
        check(AirComfortSummary.classify(feelsLike: 103, dewPoint: 75).label == "Dangerous Heat", ">=100 Dangerous Heat")
        check(AirComfortSummary.classify(feelsLike: 68, dewPoint: 25).label == "Dry", "<30 Dry")
        check(AirComfortSummary.classify(feelsLike: 70, dewPoint: 48).label == "Comfortable", "<55 Comfortable")
        check(AirComfortSummary.classify(feelsLike: 74, dewPoint: 60).label == "Humid", "<65 Humid")
        check(AirComfortSummary.classify(feelsLike: 78, dewPoint: 67).label == "Muggy", "<70 Muggy")
        check(AirComfortSummary.classify(feelsLike: 82, dewPoint: 73).label == "Oppressive", ">=70 Oppressive")
        check(AirComfortSummary.classify(feelsLike: Double.nan, dewPoint: Double.infinity).label == "No data", "non-finite is No data")

        let dewRawBundle = makeBundle(
            utcOffset: offset,
            current: ["apparent_temperature": 72.0, "dew_point_2m": 58.0, "relative_humidity_2m": 62.0]
        )
        let dewRawComfort = AirComfortSummary.from(weather: dewRawBundle)
        check(dewRawComfort.label == "Humid" && dewRawComfort.dewPoint == 58.0, "reads dew_point_2m fallback")
        check(dewRawComfort.detail == "Feels 72° · Dew 58°", "comfort detail got \(dewRawComfort.detail)")

        let dewNormBundle = makeBundle(
            utcOffset: offset,
            current: ["apparent_temperature": 28.0, "dewpoint_2m": 19.0, "dew_point_2m": 50.0]
        )
        let dewNormComfort = AirComfortSummary.from(weather: dewNormBundle)
        check(dewNormComfort.label == "Freezing" && dewNormComfort.dewPoint == 19.0 && dewNormComfort.icon == "thermometer", "prefers dewpoint_2m over dew_point_2m")

        // 4. Mosquito scoring
        let winter = MosquitoSummary.evaluate(highTemp: 41, currentTemp: 32, avgHumidity: 65, dewPoint: 28, maxWind: 6, rain48h: 0.4)
        check(winter.label == "None" && winter.score == 0, "winter <50 is None, got \(winter.label)")

        let dryWindy = MosquitoSummary.evaluate(highTemp: 64, currentTemp: 60, avgHumidity: 40, dewPoint: 38, maxWind: 20, rain48h: 0.0)
        check(dryWindy.label == "Low", "dry windy summer is Low, got \(dryWindy.label)")

        let peakSummer = MosquitoSummary.evaluate(highTemp: 82, currentTemp: 76, avgHumidity: 78, dewPoint: 68, maxWind: 5, rain48h: 0.6)
        check(peakSummer.label == "Very High" && peakSummer.score == 7, "warm+humid+calm+rain is Very High (7), got \(peakSummer.label) (\(peakSummer.score ?? -1))")
        check(peakSummer.drivers.count == 2 && peakSummer.detail == "Warm · Humid", "top 2 drivers got \(peakSummer.detail)")

        let moderateSummer = MosquitoSummary.evaluate(highTemp: 72, currentTemp: 68, avgHumidity: 50, dewPoint: 45, maxWind: 8, rain48h: 0.0)
        check(moderateSummer.label == "Moderate" && moderateSummer.score == 3, "warm+calm is Moderate (3), got \(moderateSummer.label)")

        let highSummer = MosquitoSummary.evaluate(highTemp: 75, currentTemp: 70, avgHumidity: 62, dewPoint: 54, maxWind: 8, rain48h: 0.1)
        check(highSummer.label == "High" && highSummer.score == 5, "warm+moderate moisture+damp+calm is High (5), got \(highSummer.label)")

        let noTemp = MosquitoSummary.evaluate(highTemp: nil, currentTemp: Double.nan, avgHumidity: 60, dewPoint: 50, maxWind: 5, rain48h: 0)
        check(noTemp.label == "No data" && noTemp.score == nil, "missing temp is No data")

        let rainBundle = makeBundle(
            utcOffset: offset,
            current: ["temperature_2m": 74.0, "dewpoint_2m": 58.0, "relative_humidity_2m": 62.0, "wind_speed_10m": 6.0],
            daily: [
                "time": ["2020-01-01", "2020-01-02", today],
                "temperature_2m_max": [70.0, 72.0, 76.0],
                "precipitation_sum": [1.5, 0.15, 0.10],
                "wind_speed_10m_max": [8.0, 8.0, 8.0]
            ]
        )
        let rainMosquito = MosquitoSummary.from(weather: rainBundle)
        check(abs(rainMosquito.rain48h - 0.25) < 0.0001, "48h rain sums yesterday and today only, got \(rainMosquito.rain48h)")

        print("ok")
    }
}
