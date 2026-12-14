import XCTest
@testable import Contrail

/// Data saved by older versions must still load after an update: settings, saved flights and sync documents.
final class StoredDataMigrationTests: XCTestCase {

    /// Settings as saved before the first-run work (no What's new, alerts-ask or demo-trip fields), with a friend
    /// saved before alert levels existed and a routine missing its later steps.
    func testSettingsSavedByAnOlderVersionLoad() {
        let old = #"""
        {"useDemoData":false,"displayName":"Sam","usesMiles":true,"use24Hour":true,"crewMode":false,"citizenship":"IN",
         "homeAirport":"BLR","favoriteAirports":["BLR","DEL"],"alertDelays":true,"alertGates":false,"alertCheckIn":true,
         "alertBoarding":true,"alertTakeoffLanding":true,"alertBaggage":true,"alertInbound":true,"alertConnections":true,
         "alertAircraftSwap":true,"alertWhenToLeave":true,"alertAirportDisruptions":true,"alertFriends":true,
         "autoLiveActivities":true,"bufferDomestic":75,"bufferInternational":150,"leaveByTransit":false,"useOpenSky":true,
         "useFAA":true,"useWeather":true,"friends":[{"name":"Asha"}],"showMyFlightsWithFriends":true,
         "routine":{"parking":5,"security":30}}
        """#
        let s = AppSettings.decode(stored: Data(old.utf8))
        XCTAssertFalse(s.useDemoData)
        XCTAssertEqual(s.displayName, "Sam")
        XCTAssertEqual(s.favoriteAirports, ["BLR", "DEL"])
        XCTAssertFalse(s.alertGates)
        XCTAssertEqual(s.bufferDomestic, 75)
        // Fields the old version never wrote take their defaults.
        XCTAssertEqual(s.whatsNewSeen, 0)
        XCTAssertFalse(s.alertsAskDone)
        XCTAssertEqual(s.sampleTripIDs, [])
        XCTAssertEqual(s.calendarFeeds, [])
        XCTAssertTrue(s.alertMorningBrief)
        XCTAssertEqual(s.friends, [FriendProfile(name: "Asha", alertLevel: .basics)])
        XCTAssertEqual(s.routine.parking, 5)
        XCTAssertEqual(s.routine.security, 30)
        XCTAssertEqual(s.routine.bagDrop, AirportRoutine().bagDrop)
    }

    func testUnreadableSettingsFallBackToDefaults() {
        XCTAssertEqual(AppSettings.decode(stored: Data("not json".utf8)), AppSettings())
        XCTAssertEqual(AppSettings.decode(stored: Data("[]".utf8)), AppSettings())
    }

    func testCurrentSettingsRoundTrip() throws {
        var s = AppSettings()
        s.whatsNewSeen = 1
        s.sampleTripIDs = [UUID()]
        s.friends = [FriendProfile(name: "Kai", alertLevel: .justLanded)]
        XCTAssertEqual(AppSettings.decode(stored: try JSONEncoder().encode(s)), s)
    }

    /// A flight saved before "your plane's day" has an inbound leg with no `earlier` list.
    func testFlightSavedBeforeEarlierLegsLoads() throws {
        let sample = try XCTUnwrap(DemoProvider.sampleFlights().first)
        var f = sample
        let t = f.departure.scheduled
        f.inbound = InboundLeg(number: "XX 1", from: f.departure.airport,
                               departure: t.addingTimeInterval(-4 * 3600), departureScheduled: t.addingTimeInterval(-4 * 3600),
                               arrival: t.addingTimeInterval(-2 * 3600), arrivalScheduled: t.addingTimeInterval(-2 * 3600),
                               phase: .arrived, earlier: [])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: SharedStore.encoder.encode([f])) as? [[String: Any]])
        var inbound = try XCTUnwrap(json[0]["inbound"] as? [String: Any])
        inbound.removeValue(forKey: "earlier")
        json[0]["inbound"] = inbound
        let old = try JSONSerialization.data(withJSONObject: json)
        let back = try SharedStore.decoder.decode([Flight].self, from: old)
        XCTAssertEqual(back.first?.id, f.id)
        XCTAssertNotNil(back.first?.inbound)
        XCTAssertNil(back.first?.inbound?.earlier)
    }
}
