//
//  ExternalReplayStartupTests.swift
//  GuanceElectronNativeTests
//
//  Copyright 2026 Shanghai Guance Information Technology Co., Ltd.
//

#if os(macOS)
import XCTest
import GuanceSessionReplay

final class ExternalReplayStartupTests: XCTestCase {
    func testFractionalSamplingRatesStartExternalReplay() throws {
        // Rates are percentages: either 0.1% normal sampling or 0.2% error
        // sampling must initialize replay, even though legacy int getters return 0.
        for (normalRate, errorRate): (Float, Float) in [(0.1, 0), (0, 0.2)] {
            let replay = FTRumSessionReplay()
            defer { replay.shutDown() }
            let config = FTSessionReplayConfig()
            config.externalRecorderMode = true
            config.sessionReplaySamplingRate = normalRate
            config.sessionReplayOnErrorSamplingRate = errorRate

            replay.start(with: config)

            let features = try XCTUnwrap(replay.value(forKey: "features") as? [String: NSObject])
            XCTAssertEqual(Set(features.keys), ["session-replay", "session-replay-resources"])
            let feature = try XCTUnwrap(features["session-replay"])
            let activeConfig = try XCTUnwrap(feature.value(forKey: "config") as? FTSessionReplayConfig)
            XCTAssertEqual(activeConfig.sessionReplaySamplingRate, normalRate)
            XCTAssertEqual(activeConfig.sessionReplayOnErrorSamplingRate, errorRate)

            replay.start(with: config)
            let repeatedFeatures = try XCTUnwrap(replay.value(forKey: "features") as? [String: NSObject])
            XCTAssertTrue(repeatedFeatures["session-replay"] === feature)
        }
    }

    func testZeroSamplingRatesInitializeWithoutExternalRecording() throws {
        let replay = FTRumSessionReplay()
        defer { replay.shutDown() }
        let config = FTSessionReplayConfig()
        config.externalRecorderMode = true
        config.sessionReplaySamplingRate = 0
        config.sessionReplayOnErrorSamplingRate = 0

        replay.start(with: config)

        let features = try XCTUnwrap(replay.value(forKey: "features") as? [String: NSObject])
        XCTAssertEqual(Set(features.keys), ["session-replay", "session-replay-resources"])
        let coordinator = try XCTUnwrap(features["session-replay"]?.value(forKey: "recordingCoordinator") as? NSObject)
        coordinator.perform(NSSelectorFromString("handleRUMContextMessage:"), with: [
            "app_id": "app", "session_id": "session", "view_id": "view"
        ])
        XCTAssertNil(replay.currentExternalRUMContext())
    }

    func testMouseMonitorFollowsSampledNativeRecording() throws {
        let replay = FTRumSessionReplay()
        defer { replay.shutDown() }
        replay.start(with: FTSessionReplayConfig())
        let coordinator = try XCTUnwrap(replay.value(forKeyPath: "sessionReplayFeature.recordingCoordinator") as? NSObject)
        let touches = try XCTUnwrap(coordinator.value(forKey: "touches") as? NSObject)
        let ready = expectation(description: "Finish startup on main")
        DispatchQueue.main.async { ready.fulfill() }
        wait(for: [ready], timeout: 2)
        XCTAssertNil(touches.value(forKey: "eventMonitor"))
        coordinator.perform(NSSelectorFromString("handleRUMContextMessage:"), with: [
            "app_id": "app", "session_id": "session", "view_id": "view"
        ])
        XCTAssertNotNil(touches.value(forKey: "eventMonitor"))
        replay.stopRecording()
        XCTAssertNil(touches.value(forKey: "eventMonitor"))
        replay.startRecording()
        XCTAssertNotNil(touches.value(forKey: "eventMonitor"))
        coordinator.perform(NSSelectorFromString("handleRUMContextMessage:"), with: [:])
        XCTAssertNil(touches.value(forKey: "eventMonitor"))
    }
}
#endif
