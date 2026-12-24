import XCTest
@testable import Contrail

private let identity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!
private let client = PlanClient(baseURL: URL(string: "https://contrail.example.workers.dev/api")!, identity: identity)

private func body(_ r: URLRequest) -> String? { r.httpBody.map { String(decoding: $0, as: UTF8.self) } }

final class PlanServiceTests: XCTestCase {
    func testEveryRequestGoesToThePlansRoutesWithTheFeedToken() {
        let all: [(URLRequest, String, String)] = [
            (client.planRequest(), "GET", "/api/v1/plan"),
            (client.accountRequest(), "POST", "/api/v1/plan/account"),
            (client.appleRequest(transaction: "a.b.c"), "POST", "/api/v1/plan/apple"),
            (client.badgeRequest(show: false), "PUT", "/api/v1/plan/badge"),
            (client.manageRequest(), "POST", "/api/v1/plan/manage"),
            (client.deleteAccountRequest(), "DELETE", "/api/v1/social/me"),
        ]
        for (r, method, path) in all {
            XCTAssertEqual(r.httpMethod, method, path)
            XCTAssertEqual(r.url?.path, path)
            XCTAssertNil(r.url?.query)
            XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer \(identity.authToken)")
            XCTAssertEqual(r.cachePolicy, .reloadIgnoringLocalCacheData)
        }
    }

    func testBodies() {
        XCTAssertNil(body(client.planRequest()))
        XCTAssertNil(body(client.accountRequest()))
        XCTAssertEqual(body(client.appleRequest(transaction: "a.b.c")), #"{"transaction":"a.b.c"}"#)
        XCTAssertEqual(body(client.appleRequest(transaction: "a.b.c", restore: true)), #"{"restore":true,"transaction":"a.b.c"}"#)
        XCTAssertEqual(body(client.badgeRequest(show: false)), #"{"show":false}"#)
        XCTAssertEqual(client.badgeRequest(show: true).value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testDecodesTheAccountAndManageAnswers() throws {
        let ids = try JSONDecoder().decode(PlanAccountIDs.self, from: Data(
            #"{"appleAccountToken":"7f0c0e5a-9a55-4c0e-9b63-0a0b0c0d0e0f","googleAccountId":"fwyT"}"#.utf8))
        XCTAssertEqual(ids.appleAccountToken.uuidString, "7F0C0E5A-9A55-4C0E-9B63-0A0B0C0D0E0F")
        let manage = try JSONDecoder().decode(PlanManageAnswer.self, from: Data(#"{"url":null,"canCancel":true}"#.utf8))
        XCTAssertEqual(manage, PlanManageAnswer(url: nil, canCancel: true))
    }

    func testErrorsAreMappedByTheServersCode() {
        XCTAssertEqual(PlanError.from(status: 501, code: "plans_off"), .plansOff)
        XCTAssertEqual(PlanError.from(status: 501, code: "provider_off"), .providerOff)
        XCTAssertEqual(PlanError.from(status: 400, code: "bad_transaction"), .badTransaction)
        XCTAssertEqual(PlanError.from(status: 403, code: "test_purchase"), .testPurchase)
        XCTAssertEqual(PlanError.from(status: 409, code: "on_another_account"), .onAnotherAccount)
        XCTAssertEqual(PlanError.from(status: 409, code: "already_premium"), .alreadyPremium)
        XCTAssertEqual(PlanError.from(status: 409, code: "managed_by_store"), .managedByStore)
        XCTAssertEqual(PlanError.from(status: 409, code: "no_plan"), .noPlan)
        XCTAssertEqual(PlanError.from(status: 502, code: "provider_unavailable"), .providerUnavailable)
        XCTAssertEqual(PlanError.from(status: 429, code: "rate_limited", retryAfter: 30), .rateLimited(retryAfter: 30))
        XCTAssertEqual(PlanError.from(status: 500, code: nil), .unexpected)
        XCTAssertEqual(PlanError.from(status: 404, code: "not_found"), .unexpected)
    }

    func testOnlyADecisionAboutTheTransactionStopsItBeingSentAgain() {
        for e in [PlanError.badTransaction, .testPurchase, .onAnotherAccount] { XCTAssertTrue(e.refusesTransaction) }
        for e in [PlanError.unreachable, .unexpected, .plansOff, .providerOff, .providerUnavailable, .rateLimited(retryAfter: nil)] {
            XCTAssertFalse(e.refusesTransaction)
        }
    }

    func testTheServersInfoSaysWhichPaymentsItTakes() throws {
        func info(_ extra: String) throws -> BackendInfo {
            try JSONDecoder().decode(BackendInfo.self, from: Data("""
            {"api":1,"features":{"sync":true,"watch":true,"watchNeedsKey":false,"email":false\(extra)}}
            """.utf8))
        }
        XCTAssertEqual(try info(#","plans":"live","payments":["apple","razorpay"]"#).features.payments, ["apple", "razorpay"])
        XCTAssertNil(try info("").features.payments)
        XCTAssertEqual(PlanServerInfo(try info(#","plans":"live","payments":["apple"]"#).features), PlanServerInfo(plansOn: true, takesApple: true))
        XCTAssertEqual(PlanServerInfo(try info(#","plans":"test","payments":["stripe"]"#).features), PlanServerInfo(plansOn: true, takesApple: false))
        XCTAssertEqual(PlanServerInfo(try info(#","plans":"off","payments":[]"#).features), PlanServerInfo(plansOn: false, takesApple: false))
        // A server from before Premium.
        XCTAssertEqual(PlanServerInfo(try info("").features), PlanServerInfo(plansOn: false, takesApple: false))
    }

    func testReadsTheServersClockFromTheDateHeader() {
        XCTAssertEqual(PlanClient.serverTime("Fri, 15 Jan 2027 08:00:00 GMT"), Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(PlanClient.serverTime("yesterday"))
        XCTAssertNil(PlanClient.serverTime(nil))
    }
}
