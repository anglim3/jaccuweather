import Foundation

@main
struct WeatherKitMappingCheck {
    static func main() {
        run()
        print("ok")
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

func near(_ a: Double?, _ b: Double, _ tolerance: Double = 0.01) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance
}

func number(_ value: Any?) -> Double? {
    if let d = value as? Double { return d }
    if let i = value as? Int { return Double(i) }
    return nil
}

func reading(gust: Double? = 30, cloud: Double? = 0.4, direction: Double? = 270) -> WeatherKitCurrentReading {
    WeatherKitCurrentReading(
        temperatureC: 10,
        apparentTemperatureC: 5,
        dewPointC: 0,
        humidityFraction: 0.43,
        windSpeedKph: 16.0934,
        windGustKph: gust,
        windDirectionDegrees: direction,
        pressureHPa: 1013.25,
        pressureTrend: "rising",
        uvIndex: 4,
        isDaylight: false,
        conditionRaw: "rain",
        cloudCoverFraction: cloud,
        asOf: Date(timeIntervalSince1970: 0)
    )
}

func run() {
    // One JSON line per condition, read by the node test.
    for raw in WeatherKitMapping.allConditionRaws {
        print("{\"condition\":\"\(raw)\",\"wmo\":\(WeatherKitMapping.wmoCode(conditionRaw: raw))}")
    }
    check(Set(WeatherKitMapping.allConditionRaws).count == WeatherKitMapping.allConditionRaws.count, "condition list has no duplicates")
    check(WeatherKitMapping.allConditionRaws.count == 34, "all 34 conditions are listed")
    check(WeatherKitMapping.wmoCode(conditionRaw: "clear") == 0, "clear")
    check(WeatherKitMapping.wmoCode(conditionRaw: "mostlyClear") == 1, "mostly clear")
    check(WeatherKitMapping.wmoCode(conditionRaw: "partlyCloudy") == 2, "partly cloudy")
    check(WeatherKitMapping.wmoCode(conditionRaw: "cloudy") == 3, "cloudy")
    check(WeatherKitMapping.wmoCode(conditionRaw: "smoky") == 45, "smoky is fog family")
    check(WeatherKitMapping.wmoCode(conditionRaw: "sunShowers") == 61, "sun showers")
    check(WeatherKitMapping.wmoCode(conditionRaw: "wintryMix") == 66, "wintry mix")
    check(WeatherKitMapping.wmoCode(conditionRaw: "blizzard") == 75, "blizzard")
    check(WeatherKitMapping.wmoCode(conditionRaw: "hurricane") == 95, "hurricane")
    check(WeatherKitMapping.wmoCode(conditionRaw: "hail") == 96, "hail")
    check(WeatherKitMapping.wmoCode(conditionRaw: "windy") == 1, "windy")
    check(WeatherKitMapping.wmoCode(conditionRaw: "somethingNew") == 3, "unknown falls back to overcast")

    check(near(WeatherKitMapping.fahrenheit(fromCelsius: 10), 50), "10C is 50F")
    check(near(WeatherKitMapping.mph(fromKph: 16.0934), 10), "16.0934 km/h is 10 mph")
    check(WeatherKitMapping.percent(fromFraction: 0.43) == 43, "0.43 is 43 percent")
    check(WeatherKitMapping.percent(fromFraction: 1.4) == 100, "percent is clamped")
    check(near(WeatherKitMapping.inHg(fromHPa: 1013.25), 29.92, 0.01), "1013.25 hPa is about 29.92 inHg")

    let base: [String: Any] = [
        "time": "2025-03-01T16:00",
        "temperature_2m": 99.0,
        "wind_gusts_10m": 11.0,
        "wind_direction_10m": 10.0,
        "precipitation": 0.02,
        "interval": 900,
        "cloud_cover": 90
    ]
    let out = WeatherKitMapping.overlay(current: base, with: reading())
    check(near(number(out["temperature_2m"]), 50), "overlay temperature in F")
    check(near(number(out["apparent_temperature"]), 41), "overlay feels-like in F")
    check(out["relative_humidity_2m"] as? Int == 43, "overlay humidity is an Int percent")
    check(near(number(out["dewpoint_2m"]), 32), "overlay dewpoint_2m")
    check(near(number(out["dew_point_2m"]), 32), "overlay dew_point_2m")
    check(near(number(out["wind_speed_10m"]), 10), "overlay wind in mph")
    check(near(number(out["wind_gusts_10m"]), 30 / 1.609344), "overlay gust in mph")
    check(near(number(out["wind_direction_10m"]), 270), "overlay wind direction")
    check(near(number(out["surface_pressure"]), 1013.25), "surface pressure stays in hPa")
    check(near(WeatherKitMapping.inHg(fromHPa: number(out["surface_pressure"]) ?? 0), 29.92, 0.01), "one conversion gives inHg")
    check(out["uv_index"] as? Int == 4, "overlay uv")
    check(out["is_day"] as? Int == 0, "overlay night flag")
    check(out["weather_code"] as? Int == 61, "overlay weather code")
    check(out["cloud_cover"] as? Int == 40, "overlay cloud cover")
    check(out["time"] as? String == "2025-03-01T16:00", "unrelated string key kept")
    check(out["interval"] as? Int == 900, "unrelated number key kept")
    check(near(number(out["precipitation"]), 0.02), "precipitation kept")

    let noGust = WeatherKitMapping.overlay(current: base, with: reading(gust: nil, cloud: nil, direction: nil))
    check(near(number(noGust["wind_gusts_10m"]), 11), "open-meteo gust kept when none from the source")
    check(near(number(noGust["wind_direction_10m"]), 10), "open-meteo direction kept when none from the source")
    check(near(number(noGust["cloud_cover"]), 90), "open-meteo cloud cover kept when none from the source")

    var day = reading()
    day.isDaylight = true
    check(WeatherKitMapping.overlay(current: [:], with: day)["is_day"] as? Int == 1, "daylight flag is 1")

    check(WeatherKitMapping.pressureTrendLabel("rising") == "Rising", "rising label")
    check(WeatherKitMapping.pressureTrendLabel("falling") == "Falling", "falling label")
    check(WeatherKitMapping.pressureTrendLabel("steady") == "Steady", "steady label")
    check(WeatherKitMapping.pressureTrendLabel("sideways") == nil, "unknown trend has no label")
}
