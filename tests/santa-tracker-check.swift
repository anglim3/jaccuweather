import Foundation

@main
enum SantaTrackerCheck {
    static func utc(_ text: String) -> Date { SantaFeed.date(text)! }

    static func close(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }

    static func throwsError(_ work: () throws -> Void) -> Bool {
        do { try work(); return false } catch { return true }
    }

    static func main() throws {
        let eastern = TimeZone(identifier: "America/New_York")!
        func shown(_ text: String, _ zone: TimeZone = eastern) -> Bool {
            SantaSeason.isActive(at: utc(text), timeZone: zone)
        }
        precondition(!shown("2026-12-24T04:59:59Z"))
        precondition(shown("2026-12-24T05:00:00Z"))
        precondition(shown("2026-12-26T04:59:59Z"))
        precondition(!shown("2026-12-26T05:00:00Z"))
        precondition(shown("2027-12-24T15:00:00Z"))
        precondition(shown("2026-12-23T12:00:00Z", TimeZone(identifier: "Pacific/Auckland")!))
        for month in 1...11 {
            precondition(!shown(String(format: "2026-%02d-24T17:00:00Z", month)))
        }

        precondition(utc("1970-01-01T00:00:00Z").timeIntervalSince1970 == 0)
        precondition(utc("2024-02-29T00:00:00Z").timeIntervalSince1970 == 1_709_164_800)
        precondition(utc("0000-01-01T00:00:00Z") < utc("2026-12-24T00:00:00Z"))
        precondition(utc("9999-12-31T24:00:00Z") > utc("2026-12-24T00:00:00Z"))
        precondition(close(utc("2026-12-25T10:14:14.9107509353198Z").timeIntervalSince(utc("2026-12-25T10:14:14Z")), 0.91075, 0.001))
        precondition(SantaFeed.date("tomorrow") == nil)

        let manifest = """
        addRootCZMLData([{"id":"document","version":"1.0"},{"id":"document","document":[\r
        {"interval":"0000-01-01T00:00:00Z/2026-12-24T11:00:00Z","string":"aa1.js"},
        {"interval":"2026-12-24T11:00:00Z/9999-12-31T24:00:00Z","string":"bb2.js"},
        {"interval":"2026-12-24T11:00:00Z/9999-12-31T24:00:00Z","string":"../other/x.js"}]}]);
        """
        let files = try SantaFeed.manifest(Data(manifest.utf8))
        precondition(files.map(\.name) == ["aa1.js", "bb2.js"])

        // Two samples 100 seconds apart along the equator, from 0 to 90 degrees east.
        let segment = """
        addCZMLData([{"id":"document","version":"1.0"},
        {"id":"Santa","availability":"2026-12-24T11:00:00Z/2026-12-24T12:00:00Z","position":{"epoch":"2026-12-24T11:10:00.5Z",
        "cartesianVelocity":[0,6378137,0,0,0,63781.37,0,100,0,6378137,0,-63781.37,0,0]}},
        {"id":"0","name":"North Pole, Arctic","billboard":{"show":[{"interval":"2026-12-24T11:00:00Z/9999-12-31T24:00:00Z","boolean":true}]},
        "position":{"cartesian":[0,0,6356752.314245]}},
        {"id":"2","name":"East, Test","billboard":{"show":[{"interval":"0000-01-01T00:00:00Z/2026-12-24T11:30:00Z","boolean":false},
        {"interval":"2026-12-24T11:30:00Z/9999-12-31T24:00:00Z","boolean":true}]},"position":{"cartesian":[0,6378137,0]}},
        {"id":"1","name":"Origin, Test","billboard":{"show":[{"interval":"2026-12-24T11:05:00Z/9999-12-31T24:00:00Z","boolean":true}]},
        "position":{"cartesian":[6378137,0,0]}},
        {"id":"route","presents":[{"interval":"2026-12-24T11:00:00Z/2026-12-24T12:00:00Z","epoch":"2026-12-24T11:00:00Z","number":[0,0,3600,1000]},
        {"interval":"2026-12-24T12:00:00Z/9999-12-31T24:00:00Z","number":1000}]}]);
        """
        let data = Data(segment.utf8)
        let route = try SantaFeed.route(data)
        precondition(route.stops.map(\.shortName) == ["North Pole", "Origin", "East", "North Pole"])
        precondition(route.totalGifts == 1000)

        let flight = SantaFlight(route: route, samples: try SantaFeed.samples(data), refreshAfter: route.landing)
        let mid = utc("2026-12-24T11:10:50.5Z")
        precondition(flight.phase(at: utc("2026-12-24T10:59:59Z")) == .waiting)
        precondition(flight.phase(at: mid) == .flying)
        precondition(flight.phase(at: utc("2026-12-24T12:00:00Z")) == .home)
        precondition(flight.lastStop(at: mid)?.shortName == "Origin")
        precondition(flight.nextStop(at: mid)?.shortName == "East")
        precondition(flight.nextStop(at: utc("2026-12-24T11:45:00Z"))?.shortName == "North Pole")
        precondition(flight.nextStop(at: route.landing) == nil)
        precondition(flight.giftsDelivered(at: utc("2026-12-24T11:30:00Z")) == 500)
        precondition(flight.giftsDelivered(at: utc("2026-12-25T11:30:00Z")) == 1000)

        let halfway = flight.position(at: mid)!
        precondition(close(halfway.longitude, 45, 0.001) && close(halfway.latitude, 0, 0.001))
        precondition(flight.position(at: utc("2026-12-24T10:00:00Z")) == SantaFlight.northPole)
        precondition(flight.position(at: utc("2026-12-24T11:50:00Z")) == nil)
        precondition(flight.position(at: utc("2026-12-24T11:01:00Z")) == nil)
        precondition(flight.closestStop(to: GeoCoordinate(latitude: 80, longitude: 88))?.shortName == "East")

        precondition(flight.visitedPath(at: mid).count == 2)
        let leg = flight.currentLeg(at: mid)
        precondition(close(leg.first!.longitude, 0, 0.001) && close(leg.last!.longitude, 90, 0.001))
        precondition(flight.currentLeg(at: route.landing).isEmpty)

        let tower = SantaFeed.geodetic([4_200_952.5, 168_363.6, 4_780_223.0])
        precondition(close(tower.latitude, 48.858, 0.05) && close(tower.longitude, 2.295, 0.05))

        let pieces = SantaFlight.splitAtDateLine([
            GeoCoordinate(latitude: 10, longitude: 170),
            GeoCoordinate(latitude: 20, longitude: -170)
        ])
        precondition(pieces.count == 2)
        precondition(pieces[0].last == GeoCoordinate(latitude: 15, longitude: 180))
        precondition(pieces[1].first == GeoCoordinate(latitude: 15, longitude: -180))
        precondition(SantaFlight.splitAtDateLine([]).isEmpty)

        precondition(throwsError { _ = try SantaFeed.manifest(Data("<html>(offline)</html>".utf8)) })
        precondition(throwsError { _ = try SantaFeed.samples(Data("addCZMLData([]);".utf8)) })
        precondition(throwsError { _ = try SantaFeed.route(Data()) })

        if CommandLine.arguments.count == 4 {
            try checkRecorded(CommandLine.arguments[1], CommandLine.arguments[2], CommandLine.arguments[3])
        }
        print("ok")
    }

    /// Optional check against downloaded files: manifest, current segment, final segment.
    static func checkRecorded(_ manifest: String, _ current: String, _ final: String) throws {
        func read(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
        let files = try SantaFeed.manifest(read(manifest))
        let flight = SantaFlight(
            route: try SantaFeed.route(read(final)),
            samples: try SantaFeed.samples(read(current)),
            refreshAfter: .distantFuture
        )
        let time = flight.samples[flight.samples.count / 2].time
        print(files.count, "files,", flight.route.stops.count, "stops at", time)
        print("last", flight.lastStop(at: time)!.name, "next", flight.nextStop(at: time)!.name)
        print("position", flight.position(at: time)!)
        for stop in flight.route.stops where flight.samples.first!.time < stop.arrival && stop.arrival < flight.samples.last!.time {
            let gap = RadarGeoMath.distanceKilometers(from: flight.position(at: stop.arrival)!, to: stop.coordinate)
            print(stop.name, "sleigh is", Int(gap), "km away at arrival")
        }
    }
}
