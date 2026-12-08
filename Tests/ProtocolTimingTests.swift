import Foundation
import XCTest
@testable import GodoxTimingCore

final class ProtocolTimingTests: XCTestCase {
    func testPacketsMatchAndroidReference() {
        let now: Int64 = 1_700_001_234_000
        XCTAssertEqual(GodoxProtocol.challenge(pin: "123456", now: now, nonce: 42), Data("578766,Psub,123456".utf8))
        XCTAssertEqual(GodoxProtocol.sync(now: 1_483_228_923_456), Data("123456,Sync".utf8))
        XCTAssertEqual(GodoxProtocol.fire(now: 1_483_228_923_456), Data("123456,Test".utf8))
        XCTAssertTrue(GodoxProtocol.accepts(Data("PWOK,;>=<<\r\n".utf8), now: now))
        XCTAssertTrue(GodoxProtocol.accepts(Data("PWOK,I?ZYXX".utf8), now: now))
        XCTAssertFalse(GodoxProtocol.accepts(Data("PWOK,;>=<<".utf8), now: now + 60_000))
        XCTAssertNil(GodoxProtocol.challenge(pin: "12345", now: now, nonce: 42))
    }

    func testTimingPersistsAndReusesNearbyShutters() throws {
        var model = FlashTiming()
        XCTAssertNil(model.estimate(exposure: 1.0 / 15.0))
        XCTAssertTrue(model.record(exposure: 1.0 / 15.0, captureDelay: 0.045))
        XCTAssertFalse(model.record(exposure: 1.0 / 15.0, captureDelay: -0.020))
        XCTAssertEqual(FlashTiming(restoring: model.serialized()).estimate(exposure: 1.0 / 30.0), 0.045)
        XCTAssertNil(model.estimate(exposure: 1.0 / 125.0))
        let plan = try XCTUnwrap(model.plan(exposure: 1.0 / 30.0, radioMilliseconds: 15, trimMilliseconds: -2))
        XCTAssertEqual(plan.dispatchAfter, 0.048, accuracy: 0.000_001)
        XCTAssertLessThan(plan.dispatchAfter, plan.latestDispatch)
        XCTAssertNil(model.plan(exposure: 1.0 / 30.0, radioMilliseconds: 120, trimMilliseconds: 0))
    }
}
