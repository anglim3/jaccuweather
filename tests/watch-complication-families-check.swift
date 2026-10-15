import Foundation

@main
struct WatchComplicationFamiliesCheck {
    static func main() {
        run()
    }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL \(message)\n", stderr)
        exit(1)
    }
}

func run() {
    check(
        WatchComplicationCopy.families == [
            "accessoryCircular",
            "accessoryRectangular",
            "accessoryInline",
            "accessoryCorner"
        ],
        "circular and rectangular stay, with inline and corner"
    )

    check(WatchComplicationCopy.degrees(temperatureF: 41.4) == "41°", "rounds down")
    check(WatchComplicationCopy.degrees(temperatureF: 41.5) == "42°", "rounds half up")
    check(WatchComplicationCopy.degrees(temperatureF: nil) == "—", "missing temperature")
    check(WatchComplicationCopy.degrees(temperatureF: .nan) == "—", "non-finite temperature")

    let line = WatchComplicationCopy.inlineLine(
        temperatureF: 41.4,
        conditionText: "Light rain",
        feelsLikeF: 39
    )
    check(line == "41° Light rain", "inline leads with temperature")
    check(line.hasPrefix("41°"), "temperature is first")
    check(!line.contains(":"), "inline has no clock")
    check(!line.localizedCaseInsensitiveContains("uv"), "inline skips uv")
    check(!line.localizedCaseInsensitiveContains("wind"), "inline skips wind")
    check(!line.localizedCaseInsensitiveContains("sunrise"), "inline skips sunrise")
    check(!line.localizedCaseInsensitiveContains("sunset"), "inline skips sunset")

    let condition = WatchComplicationCopy.condition(conditionText: "Light rain", feelsLikeF: 39)
    check(condition == "Light rain", "corner label is the condition")
    check(WatchComplicationCopy.symbol(named: "cloud.rain.fill") == "cloud.rain.fill", "keeps the condition symbol")
    check(WatchComplicationCopy.symbol(named: "") == "cloud.fill", "empty symbol falls back")

    let feels = WatchComplicationCopy.inlineLine(temperatureF: 40, conditionText: "", feelsLikeF: 38.2)
    check(feels == "40° Feels 38°", "empty condition uses feels-like")
    check(!feels.contains(":"), "feels-like line has no clock")

    let quiet = WatchComplicationCopy.condition(conditionText: "", feelsLikeF: nil)
    check(quiet == "Conditions", "missing condition has a short fallback")

    let metrics = WatchAtmosphere.metrics(
        uvIndex: 4,
        windSpeedMph: 12.4,
        windDirectionDegrees: 315,
        windGustMph: 20.2,
        humidityPercent: 62.4
    )
    let detail = WatchComplicationCopy.rectangularDetail(metrics)
    check(detail == WatchAtmosphere.detailLine(metrics), "rectangular reuses the atmosphere line")
    check(detail == "UV 4 · 12 mph NW · G20", "rectangular joins uv and wind")
    check(detail?.contains("%") == false, "rectangular skips the humidity percent")
    check(detail?.localizedCaseInsensitiveContains("humidity") != true, "rectangular skips the word humidity")

    let humidOnly = WatchAtmosphere.metrics(
        uvIndex: nil,
        windSpeedMph: nil,
        windDirectionDegrees: nil,
        windGustMph: nil,
        humidityPercent: 80
    )
    check(WatchComplicationCopy.rectangularDetail(humidOnly) == nil, "humidity alone stays off the complication")
    check(WatchComplicationCopy.rectangularDetail(.empty) == nil, "missing uv and wind keeps the condition line")

    let uvOnly = WatchAtmosphere.metrics(uvIndex: 9.2, windSpeedMph: nil, windDirectionDegrees: nil, windGustMph: nil)
    check(WatchComplicationCopy.rectangularDetail(uvOnly) == "UV 9", "uv alone is the rectangular line")

    check(WatchComplicationCopy.precipText(chance: 9, weatherCode: 2) == nil, "nine percent with no rain stays off")
    check(WatchComplicationCopy.precipText(chance: 10, weatherCode: 2) == "10%", "ten percent is the cutoff")
    check(WatchComplicationCopy.precipText(chance: 40, weatherCode: 0) == "40%", "a clear sky can still carry a chance")
    check(WatchComplicationCopy.precipText(chance: 9, weatherCode: 61) == "9%", "rain keeps a smaller chance")
    check(WatchComplicationCopy.precipText(chance: 0, weatherCode: 71) == "0%", "snow keeps a zero chance")
    check(WatchComplicationCopy.precipText(chance: nil, weatherCode: 61) == nil, "rain without a chance keeps the condition")
    check(WatchComplicationCopy.precipText(chance: nil, weatherCode: nil) == nil, "missing chance stays off")
    check(WatchComplicationCopy.precipText(chance: 140, weatherCode: 2) == "100%", "chance clamps at 100")
    check(WatchComplicationCopy.precipText(chance: -4, weatherCode: 2) == nil, "a negative chance with no cue stays off")
    check(WatchComplicationCopy.precipSymbol(weatherCode: 73) == "snowflake", "snow uses a snowflake")
    check(WatchComplicationCopy.precipSymbol(weatherCode: 61) == "drop.fill", "rain uses a drop")
    check(WatchComplicationCopy.precipSymbol(weatherCode: 2) == "drop.fill", "a chance that has not started uses a drop")
    check(
        WatchComplicationCopy.precipSpoken(chance: 40, weatherCode: 61) == "40 percent chance of precipitation",
        "voiceover names the chance"
    )
    check(WatchComplicationCopy.precipSpoken(chance: 4, weatherCode: 1) == nil, "a low chance is not spoken")

    let rainyCorner = WatchComplicationCopy.cornerLabel(
        conditionText: "Light rain",
        feelsLikeF: 39,
        precipChance: 40,
        weatherCode: 61
    )
    check(rainyCorner == "Light rain 40%", "corner label keeps the condition and the chance")
    check(rainyCorner.contains("40%"), "corner chance is visible")

    let longCorner = WatchComplicationCopy.cornerLabel(
        conditionText: "Freezing drizzle",
        feelsLikeF: nil,
        precipChance: 100,
        weatherCode: 56
    )
    check(longCorner == "100% chance", "a long corner label keeps the chance")
    check(longCorner.count <= WatchComplicationCopy.cornerLabelBudget, "short corner fallback stays within the budget")

    let dryCorner = WatchComplicationCopy.cornerLabel(
        conditionText: "Partly cloudy",
        feelsLikeF: 60,
        precipChance: 5,
        weatherCode: 2
    )
    check(dryCorner == "Partly cloudy", "a low chance leaves the corner condition")

    let longer = WatchComplicationCopy.inlinePrimary(
        temperatureF: 52,
        conditionText: "Rain",
        feelsLikeF: 50,
        precipChance: 40,
        weatherCode: 61
    )
    check(longer == "52° Rain 40%", "longer inline line adds the chance")
    check(longer.hasPrefix("52°"), "chance line still leads with temperature")
    check(!longer.localizedCaseInsensitiveContains("uv"), "chance line skips uv")
    check(!longer.localizedCaseInsensitiveContains("wind"), "chance line skips wind")

    let compact = WatchComplicationCopy.inlineCompact(temperatureF: 52, precipChance: 40, weatherCode: 61)
    check(compact == "52° · 40%", "compact inline line is temperature and chance")

    let dry = WatchComplicationCopy.inlinePrimary(
        temperatureF: 52,
        conditionText: "Partly cloudy",
        feelsLikeF: 50,
        precipChance: 4,
        weatherCode: 2
    )
    check(dry == "52° Partly cloudy", "a chance under 10 percent stays off the longer line")
    check(
        WatchComplicationCopy.inlineCompact(temperatureF: 52, precipChance: 4, weatherCode: 2) == "52°",
        "a low chance falls back to temperature"
    )
    check(
        WatchComplicationCopy.inlinePrimary(
            temperatureF: 52,
            conditionText: "Rain",
            feelsLikeF: 50,
            precipChance: nil,
            weatherCode: 61
        ) == "52° Rain",
        "a missing chance stays off the longer line"
    )
    check(
        WatchComplicationCopy.inlineCompact(temperatureF: 52, precipChance: nil, weatherCode: 61) == "52°",
        "a missing chance falls back to temperature"
    )

    check(WatchComplicationCopy.inlinePrecipPercent(chance: 9, weatherCode: 2) == nil, "nine percent with no rain stays off")
    check(WatchComplicationCopy.inlinePrecipPercent(chance: 10, weatherCode: 2) == 10, "ten percent is the cutoff")
    check(WatchComplicationCopy.inlinePrecipPercent(chance: 9, weatherCode: 61) == 9, "rain keeps a smaller chance")
    check(WatchComplicationCopy.inlinePrecipPercent(chance: nil, weatherCode: 61) == nil, "rain without a chance stays off")
    check(WatchComplicationCopy.inlinePrecipPercent(chance: 140, weatherCode: 0) == 100, "chance clamps at 100")
    check(WatchComplicationCopy.inlinePrecipPercent(chance: -4, weatherCode: 2) == nil, "a negative chance with no cue stays off")

    let spoken = WatchComplicationCopy.inlineSpoken(
        place: "Juneau",
        temperatureF: 52,
        conditionText: "Rain",
        feelsLikeF: 50,
        precipChance: 40,
        weatherCode: 61
    )
    check(spoken == "Juneau, 52°, Rain, 40 percent chance of precipitation", "inline voiceover speaks the percent")

    let quietSpoken = WatchComplicationCopy.inlineSpoken(
        place: "Juneau",
        temperatureF: 52,
        conditionText: "Partly cloudy",
        feelsLikeF: 50,
        precipChance: 4,
        weatherCode: 2
    )
    check(quietSpoken == "Juneau, 52°, Partly cloudy", "inline voiceover skips a chance under 10 percent")
    check(
        WatchComplicationCopy.inlineSpoken(
            place: "",
            temperatureF: 52,
            conditionText: "Rain",
            feelsLikeF: nil,
            precipChance: nil,
            weatherCode: nil
        ) == "Jaccuweather, 52°, Rain",
        "a missing chance keeps the temperature and condition"
    )

    print("ok")
}
