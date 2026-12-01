import Foundation

@main
struct WidgetMeteoconCheck {
    static func main() {
        // One line per code and day/night: {"code":61,"isDay":true,"file":"partly-cloudy-day-rain"}
        let codes: [Int?] = [nil, 0, 1, 2, 3, 45, 48, 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 71, 73, 75, 77, 80, 81, 82, 85, 86, 95, 96, 99, 4, 100]
        for code in codes {
            for isDay in [true, false] {
                let file = WidgetMeteocon.fileName(code: code, isDay: isDay)
                let codeText = code.map(String.init) ?? "null"
                print("{\"code\":\(codeText),\"isDay\":\(isDay),\"file\":\"\(file)\"}")
            }
        }
        print("ok")
    }
}
