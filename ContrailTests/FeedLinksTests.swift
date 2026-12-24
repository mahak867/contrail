import XCTest
@testable import Contrail

private let base = URL(string: "https://contrail.example.workers.dev")!
private let identity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!
private let client = FlightFeedClient(baseURL: base, identity: identity)

/// Linked devices: what may be typed as a code, the requests, the countdown, errors and the made-up feed. The server's
/// side is backend/test/links.test.ts.
final class FeedLinksTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    // MARK: Codes

    func testForgivesCaseSpacesAndDashes() {
        for raw in ["ABCD-2345", "abcd2345", " abcd 2345 ", "AB-CD-23-45", "abcd\u{2013}2345", "ＡＢＣＤ－２３４５"] {
            XCTAssertEqual(FeedLinkRules.cleanCode(raw), "ABCD2345", raw)
        }
    }

    func testRefusesWhatCannotBeACode() {
        // 0, O, 1, I and L are never in a code.
        for raw in ["", "ABCD-234", "ABCD-23456", "ABCD-234O", "ABCD-2340", "ABCD-2341", "ABCD-234I", "ABCD-234L", "ABCD_2345", "../v1/me"] {
            XCTAssertNil(FeedLinkRules.cleanCode(raw), raw)
        }
        XCTAssertEqual(FeedLinkRules.alphabet.count, 31)
    }

    func testVoiceOverSpellsTheCode() {
        XCTAssertEqual(FeedLinkRules.spoken("K7QM-3XVD"), "K, 7, Q, M, 3, X, V, D")
    }

    // MARK: Countdown

    func testCountsDownToTheServersTime() {
        let expires = (now.timeIntervalSince1970 + 290) * 1000
        let deadline = FeedLinkRules.deadline(expiresAt: expires, receivedAt: now)
        XCTAssertEqual(deadline.timeIntervalSince(now), 290, accuracy: 0.001)
        XCTAssertEqual(FeedLinkRules.secondsLeft(until: deadline, now: now.addingTimeInterval(0.5)), 290)
        XCTAssertEqual(FeedLinkRules.secondsLeft(until: deadline, now: now.addingTimeInterval(289.5)), 1)
        XCTAssertEqual(FeedLinkRules.secondsLeft(until: deadline, now: now.addingTimeInterval(400)), 0)
    }

    func testAWrongClockStillGivesFiveMinutes() {
        // This device's clock runs an hour ahead, then an hour behind.
        for off in [-3600.0, 3600.0] {
            let expires = (now.timeIntervalSince1970 + off + 300) * 1000
            let deadline = FeedLinkRules.deadline(expiresAt: expires, receivedAt: now)
            XCTAssertEqual(deadline.timeIntervalSince(now), 300, accuracy: 0.001)
        }
    }

    // MARK: Requests

    func testAsksForACodeAndTheDevices() {
        let make = client.linkCodeRequest()
        XCTAssertEqual(make.httpMethod, "POST")
        XCTAssertEqual(make.url?.absoluteString, "https://contrail.example.workers.dev/v1/social/links")
        XCTAssertEqual(make.value(forHTTPHeaderField: "Authorization"), "Bearer " + identity.authToken)
        XCTAssertNil(make.httpBody)
        let list = client.linkedDevicesRequest()
        XCTAssertEqual(list.httpMethod, "GET")
        XCTAssertEqual(list.url?.path, "/v1/social/links")
    }

    func testClaimsWithACleanCodeOnly() throws {
        let r = try XCTUnwrap(client.claimLinkRequest(code: " abcd 2345 ", name: "iPhone"))
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.path, "/v1/social/links/claim")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(String(data: try XCTUnwrap(r.httpBody), encoding: .utf8), #"{"code":"ABCD2345","name":"iPhone"}"#)
        XCTAssertFalse(r.url?.absoluteString.contains("ABCD2345") ?? true, "a code never goes into an address")
        XCTAssertNil(client.claimLinkRequest(code: "not a code", name: "iPhone"))

        let long = try XCTUnwrap(client.claimLinkRequest(code: "ABCD2345", name: String(repeating: "x", count: 100)))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(long.httpBody)) as? [String: String])
        XCTAssertEqual(body["name"]?.count, 40)
    }

    func testSignsOutOnlyIDsFromTheServer() {
        let r = client.signOutDeviceRequest(deviceID: "0123456789abcdef")
        XCTAssertEqual(r?.httpMethod, "DELETE")
        XCTAssertEqual(r?.url?.path, "/v1/social/links/0123456789abcdef")
        for bad in ["", "current", "../me", "0123456789abcde", "0123456789abcdeg", "0123456789abcdef0"] {
            XCTAssertNil(client.signOutDeviceRequest(deviceID: bad), bad)
        }
    }

    // MARK: Answers

    func testDecodesTheServersAnswers() throws {
        let code = try JSONDecoder().decode(FeedLinkCode.self, from: Data(#"{"code":"K7QM-3XVD","expiresAt":1900000300000}"#.utf8))
        XCTAssertEqual(code, FeedLinkCode(code: "K7QM-3XVD", expiresAt: 1_900_000_300_000))
        let json = """
        {"devices":[{"id":"0123456789abcdef","name":"First device","kind":"device","createdAt":1900000000000,"current":true},
        {"id":"fedcba9876543210","name":"Chrome on Windows","kind":"linked","createdAt":1900000100000,"current":false}]}
        """
        let list = try JSONDecoder().decode(FeedLinkedDevices.self, from: Data(json.utf8)).devices
        XCTAssertEqual(list.map(\.title), [String(localized: "First device"), "Chrome on Windows"])
        XCTAssertEqual(list.map(\.current), [true, false])
        XCTAssertEqual(list[0].added, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertTrue(list.allSatisfy { FeedLinkRules.isValidDeviceID($0.id) })
    }

    func testMapsErrorsToWhatThePersonCanDo() {
        func link(_ status: Int, _ code: String?) -> FeedLinkError? { FeedLinkError.from(status: status, code: code) as? FeedLinkError }
        XCTAssertEqual(link(404, "link_code_invalid"), .codeInvalid)
        XCTAssertEqual(link(409, "already_has_account"), .alreadyHasAccount)
        XCTAssertEqual(link(409, "too_many_devices"), .tooManyDevices)
        XCTAssertEqual(link(404, "device_not_found"), .deviceGone)
        XCTAssertEqual(link(404, "not_found"), .notOnServer)
        // The feed's own answers keep their meaning.
        XCTAssertEqual(FeedLinkError.from(status: 403, code: "no_account") as? FlightFeedError, .needsAccount)
        XCTAssertEqual(FeedLinkError.from(status: 403, code: "account_suspended") as? FlightFeedError, .suspended)
        XCTAssertEqual(FeedLinkError.from(status: 500, code: "server_error") as? BackendError, .http(500, "server_error"))
        // Every message says something.
        let all: [FeedLinkError] = [.codeInvalid, .alreadyHasAccount, .tooManyDevices, .deviceGone, .notOnServer, .itemsWaiting, .rateLimited(until: now)]
        XCTAssertTrue(all.allSatisfy { !($0.errorDescription ?? "").isEmpty })
    }

    func testAWaitComesFromTheServersRetryAfter() {
        let error = FeedLinkError.from(status: 429, code: "rate_limited", retryAfter: "540", now: now)
        XCTAssertEqual(error as? FeedLinkError, .rateLimited(until: now.addingTimeInterval(540)))
        XCTAssertEqual(FeedLinkError.failure(error), .rateLimited(until: now.addingTimeInterval(540)))
    }

    func testSortsFailuresForTheScreen() {
        XCTAssertEqual(FeedLinkError.failure(BackendError.unreachable), .offline)
        XCTAssertEqual(FeedLinkError.failure(BackendError.http(503, nil)), .serverDown)
        XCTAssertFalse(FeedLinkError.failure(FeedLinkError.codeInvalid).isRetryable)
    }

    // MARK: Made-up feed

    func testMadeUpFeedJoinsWithACodeAndNotWithAWrongOne() async throws {
        let sample = FlightFeedSamples.make(now: now)
        let feed = LocalFlightFeedService(account: nil, posts: sample.posts, comments: sample.comments)
        do {
            _ = try await feed.makeLinkCode()
            XCTFail("a code needs an account")
        } catch {
            XCTAssertEqual(error as? FlightFeedError, .needsAccount)
        }
        do {
            _ = try await feed.claimLinkCode("2222-2222", name: "iPhone")
            XCTFail("a wrong code should fail")
        } catch {
            XCTAssertEqual(error as? FeedLinkError, .codeInvalid)
        }
        let joined = try await feed.claimLinkCode("k7qm 3xvd", name: "iPhone")
        XCTAssertEqual(joined.id, FlightFeedSamples.meID)
        let made = try await feed.makeLinkCode()
        XCTAssertNotNil(FeedLinkRules.cleanCode(made.code))
        do {
            _ = try await feed.claimLinkCode("K7QM-3XVD", name: "iPhone")
            XCTFail("this device has an account already")
        } catch {
            XCTAssertEqual(error as? FeedLinkError, .alreadyHasAccount)
        }
        let devices = try await feed.linkedDevices()
        XCTAssertEqual(devices.filter(\.current).count, 1)
    }

    func testNewStringsAreTranslated() throws {
        let keys = ["Linked devices", "Link a browser or phone", "Sign out", "Use an account from another device",
                    "Never share this code with anyone. Whoever types it can use your feed account."]
        for lang in ["es", "fr", "de", "ja", "hi", "zh-Hans"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: lang, ofType: "lproj"), "\(lang).lproj missing")
            let b = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                XCTAssertNotEqual(b.localizedString(forKey: key, value: nil, table: nil), key, "\(lang): \(key)")
            }
        }
    }
}
