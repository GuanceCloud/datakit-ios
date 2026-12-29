#if os(macOS)
import XCTest
import GuanceSessionReplay
import GuanceSDK

final class ReplayLifecycleTests: XCTestCase {
    struct Runtime {
        let replay: FTRumSessionReplay
        let feature: NSObject
        let coordinator: NSObject
        let storage: NSObject
        let processors: DispatchQueue
        let writes: DispatchQueue
        let directory: URL

        func files(_ state: String, resources: Bool = false) throws -> [URL] {
            let name = resources ? "session-replay-resources" : "session-replay"
            let suffix = state == "granted" ? "" : ".\(state)"
            return try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent(name + suffix), includingPropertiesForKeys: nil)
        }
    }

    func runtime(config: FTSessionReplayConfig = FTSessionReplayConfig(),
                 beforeStart: ((FTRumSessionReplay, URL) throws -> Void)? = nil) throws -> Runtime {
        let replay = FTRumSessionReplay()
        let core = try XCTUnwrap(replay.value(forKey: "coreDirectory") as? NSObject)
        let parent = try XCTUnwrap(core.value(forKey: "directory") as? NSObject)
        let directory = try XCTUnwrap(parent.perform(NSSelectorFromString("createSubdirectoryWithPath:"), with: "test-\(UUID().uuidString)")?.takeUnretainedValue() as? NSObject)
        core.setValue(directory, forKey: "directory")
        let url = try XCTUnwrap(directory.value(forKey: "url") as? URL)
        config.externalRecorderMode = true
        try beforeStart?(replay, url)
        replay.start(with: config)
        let features = try XCTUnwrap(replay.value(forKey: "features") as? [String: NSObject])
        let feature = try XCTUnwrap(features["session-replay"])
        let coordinator = try XCTUnwrap(feature.value(forKey: "recordingCoordinator") as? NSObject)
        coordinator.setValue(0, forKey: "sampleState")
        coordinator.setValue(["app_id": "app", "session_id": "session", "view_id": "view"], forKey: "currentRUMContext")
        let scope = try XCTUnwrap(feature.value(forKey: "recordScope") as? NSObject)
        let storage = try XCTUnwrap(scope.value(forKey: "storage") as? NSObject)
        let processors = try XCTUnwrap(feature.value(forKey: "processorsQueue") as? DispatchQueue)
        let writes = try XCTUnwrap(storage.value(forKey: "queue") as? DispatchQueue)
        addTeardownBlock {
            replay.shutDown()
            processors.sync {}
            processors.sync {}
            writes.sync {}
            try FileManager.default.removeItem(at: url)
        }
        return Runtime(replay: replay, feature: feature, coordinator: coordinator, storage: storage, processors: processors, writes: writes, directory: url)
    }

    func testFailedStorageIsNeverPublishedAndRetriesWithoutShutdown() throws {
        let instance = try runtime { replay, root in
            let config = FTSessionReplayConfig()
            config.externalRecorderMode = true
            for path in ["session-replay", "session-replay-resources", "session-replay.cache", "session-replay-resources.cache"] {
                let url = root.appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                try Data("obstruction".utf8).write(to: url)
                for _ in 0..<2 {
                    replay.start(with: config)
                    XCTAssertNil(replay.value(forKey: "sessionReplayFeature"), path)
                    XCTAssertEqual((replay.value(forKey: "stores") as? NSDictionary)?.count, 0)
                    XCTAssertNil(replay.saveExternalImageResourceData(Data("image".utf8), mimeType: "image/png"))
                }
                try FileManager.default.removeItem(at: url)
            }
        }
        instance.replay.start(with: FTSessionReplayConfig())
        XCTAssertTrue(instance.replay.value(forKey: "sessionReplayFeature") as? NSObject === instance.feature)
        let identifier = try XCTUnwrap(instance.replay.saveExternalImageResourceData(Data("image".utf8), mimeType: "image/png"))
        XCTAssertEqual(identifier, "78805a221a988e79ef3f42d7c5bfd418")
        instance.replay.writeExternalSegment(identifier, viewID: "view")
        drain(instance)
        XCTAssertEqual(try storedPayloads(instance), [Data(identifier.utf8)])
        let images = try storedPayloads(instance, resources: true)
        XCTAssertEqual(images.count, 1)
        let allowed: [AnyClass] = [try XCTUnwrap(NSClassFromString("FTEnrichedResource")), NSString.self,
                                   NSData.self, NSDictionary.self, NSNumber.self]
        let image = try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClasses: allowed, from: XCTUnwrap(images.first)) as? NSObject)
        XCTAssertEqual(image.value(forKey: "identifier") as? String, identifier)
        XCTAssertEqual(image.value(forKey: "data") as? Data, Data("image".utf8))
    }

    func testDefaultExternalWritesAndCleanupAfterShutdown() throws {
        let instance = try runtime()
        instance.replay.writeExternalSegment("current", viewID: "view")
        drain(instance)
        XCTAssertEqual(try storedPayloads(instance), [Data("current".utf8)])
        XCTAssertEqual(try storedPayloads(instance, state: "pending"), [])
        instance.replay.shutDown()
        instance.replay.writeExternalSegment("late", viewID: "view")
        drain(instance)
        XCTAssertEqual(try storedPayloads(instance), [Data("current".utf8)])
        let cleared = expectation(description: "Retired Replay data cleared")
        cleared.assertForOverFulfill = true
        instance.replay.clearAllSessionReplayData { success in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(success)
            cleared.fulfill()
        }
        wait(for: [cleared], timeout: 3)
        XCTAssertEqual(try storedPayloads(instance), [])
    }

    func testConsentIsCopiedAtStartAndPendingIsDiscardedOnRestart() throws {
        let config = FTSessionReplayConfig()
        XCTAssertEqual(config.trackingConsent, .granted)
        config.trackingConsent = .pending
        let instance = try runtime(config: config)
        config.trackingConsent = .notGranted
        instance.replay.start(with: config)
        instance.replay.writeExternalSegment("waiting", viewID: "view")
        drain(instance)
        XCTAssertEqual(try storedPayloads(instance, state: "pending"), [Data("waiting".utf8)])
        XCTAssertEqual(try storedPayloads(instance), [])
        instance.replay.set(trackingConsent: .granted)
        drain(instance)
        XCTAssertEqual(config.trackingConsent, .notGranted)
        XCTAssertEqual(try storedPayloads(instance), [Data("waiting".utf8)])
        instance.replay.set(trackingConsent: .pending)
        instance.replay.writeExternalSegment("discard", viewID: "view")
        drain(instance)
        XCTAssertEqual(try storedPayloads(instance, state: "pending"), [Data("discard".utf8)])
        instance.replay.shutDown()
        instance.replay.start(with: FTSessionReplayConfig())
        instance.writes.sync {}
        XCTAssertEqual(try storedPayloads(instance, state: "pending"), [])
        XCTAssertEqual(try storedPayloads(instance), [Data("waiting".utf8)])
    }

    func testClearCompletionAndLegacySelector() throws {
        let instance = try runtime()
        let done = expectation(description: "Replay cleared")
        done.assertForOverFulfill = true
        instance.replay.clearAllSessionReplayData()
        instance.replay.clearAllSessionReplayData { success in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertTrue(success)
            done.fulfill()
        }
        wait(for: [done], timeout: 3)
    }

    func testMainSDKShutdownClosesReplayBeforeProcessorCleanup() throws {
        FTSDKAgent.shutDown()
        let config = FTSDKConfig(datakitUrl: "http://127.0.0.1:9529")
        config.autoSync = false
        FTSDKAgent.start(withConfigOptions: config)
        addTeardownBlock { FTSDKAgent.shutDown() }
        let runtime = try runtime()
        let stores = try XCTUnwrap(runtime.replay.value(forKey: "stores") as? [String: NSObject])
        let uploaders = try stores.values.map { try XCTUnwrap($0.value(forKey: "upload") as? NSObject) }
        XCTAssertEqual(uploaders.count, 2)
        runtime.processors.suspend()
        defer { runtime.processors.resume() }
        FTSDKAgent.shutDown()
        XCTAssertEqual((runtime.replay.value(forKey: "features") as? [String: NSObject])?.count, 0)
        XCTAssertEqual((runtime.replay.value(forKey: "stores") as? [String: NSObject])?.count, 0)
        XCTAssertEqual(runtime.coordinator.value(forKey: "recordingEnabled") as? Bool, false)
        XCTAssertEqual(runtime.coordinator.value(forKey: "invalidated") as? Bool, true)
        XCTAssertEqual(runtime.storage.value(forKey: "invalidated") as? Bool, true)
        for uploader in uploaders {
            XCTAssertEqual(uploader.value(forKey: "cancelled") as? Bool, true)
        }
        FTSDKAgent.shutDown()
        XCTAssertEqual((runtime.replay.value(forKey: "features") as? [String: NSObject])?.count, 0)
    }

    func drain(_ runtime: Runtime) {
        runtime.processors.sync {}
        runtime.processors.sync {}
        runtime.writes.sync {}
    }

    func testShutdownInvalidatesQueuedWorkAndOldContextAfterReinitialization() throws {
        let runtime = try runtime()
        runtime.processors.suspend()
        runtime.replay.writeExternalSegment("old-runtime", viewID: "view")
        runtime.replay.shutDown()
        runtime.replay.start(with: FTSessionReplayConfig())
        let features = try XCTUnwrap(runtime.replay.value(forKey: "features") as? [String: NSObject])
        XCTAssertFalse(features["session-replay"] === runtime.feature)
        runtime.processors.resume()
        drain(runtime)
        XCTAssertEqual(try runtime.files("granted").count, 0)
        XCTAssertEqual(runtime.coordinator.value(forKey: "recordingEnabled") as? Bool, false)
        XCTAssertEqual(runtime.storage.value(forKey: "invalidated") as? Bool, true)
    }

    func testShutdownKeepsPersistedRecordsAndRejectsQueuedAppends() throws {
        let runtime = try runtime()
        runtime.writes.sync {}
        runtime.replay.writeExternalSegment("saved", viewID: "view")
        drain(runtime)
        XCTAssertEqual(try storedPayloads(runtime), [Data("saved".utf8)])
        runtime.writes.suspend()
        runtime.replay.writeExternalSegment("queued-write", viewID: "view")
        runtime.processors.sync {}
        runtime.replay.shutDown()
        runtime.writes.resume()
        drain(runtime)
        XCTAssertEqual(try storedPayloads(runtime), [Data("saved".utf8)])
    }

    func sendWebRecord(_ runtime: Runtime, type: Int, timestamp: Int) {
        runtime.feature.perform(NSSelectorFromString("handleWebViewSRMessage:"), with: [
            "slotId": "slot", "view": ["id": "view"],
            "data": ["type": type, "timestamp": timestamp]
        ])
    }

    func storedPayloads(_ runtime: Runtime, state: String = "granted", resources: Bool = false) throws -> [Data] {
        var payloads: [Data] = []
        for file in try runtime.files(state, resources: resources).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let data = try Data(contentsOf: file)
            var offset = 0
            while offset < data.count {
                guard offset + 6 <= data.count else {
                    XCTFail("Incomplete TLV header")
                    return payloads
                }
                let type = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self) }
                let length = Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset + 2, as: UInt32.self) })
                XCTAssertEqual(type, 1)
                offset += 6
                guard length <= data.count - offset else {
                    XCTFail("Incomplete TLV payload")
                    return payloads
                }
                payloads.append(data.subdata(in: offset..<(offset + length)))
                offset += length
            }
        }
        return payloads
    }

    func webRecords(_ runtime: Runtime, state: String = "granted") throws -> [NSDictionary] {
        XCTAssertTrue(try runtime.files(state).allSatisfy { $0.lastPathComponent.hasPrefix("w_") })
        return try storedPayloads(runtime, state: state).flatMap { data in
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try XCTUnwrap(payload["records"] as? [NSDictionary])
        }
    }

    func testShutdownRejectsOldWebWritesAcrossReinitialization() throws {
        for delayPersistence in [false, true] {
            let runtime = try runtime()
            runtime.writes.sync {}
            sendWebRecord(runtime, type: 2, timestamp: 900)
            drain(runtime)
            let expected: [NSDictionary] = [["type": 2, "timestamp": 900, "slotId": "slot"] as NSDictionary]
            XCTAssertEqual(try webRecords(runtime), expected)
            let delayedQueue = delayPersistence ? runtime.writes : runtime.processors
            delayedQueue.suspend()
            sendWebRecord(runtime, type: 2, timestamp: 1000)
            if delayPersistence { runtime.processors.sync {} }
            runtime.replay.shutDown()
            runtime.replay.shutDown()
            let config = FTSessionReplayConfig()
            config.externalRecorderMode = true
            runtime.replay.start(with: config)
            let features = try XCTUnwrap(runtime.replay.value(forKey: "features") as? [String: NSObject])
            XCTAssertFalse(features["session-replay"] === runtime.feature)
            sendWebRecord(runtime, type: 3, timestamp: 1100)
            delayedQueue.resume()
            drain(runtime)
            XCTAssertEqual(try webRecords(runtime), expected)
        }
    }

    func testRetainedScopeSelectsNOPOnContextQueueAfterShutdown() throws {
        let runtime = try runtime()
        let scope = try XCTUnwrap(runtime.feature.value(forKey: "recordScope") as? NSObject)
        let contextQueue = try XCTUnwrap(runtime.storage.value(forKey: "contextQueue") as? DispatchQueue)
        let normalSampleState: @convention(block) () -> Int = { 0 }
        scope.setValue(normalSampleState, forKey: "sampleStateProvider")
        let queueKey = DispatchSpecificKey<Bool>()
        contextQueue.setSpecific(key: queueKey, value: true)
        runtime.replay.shutDown()
        var callbacks = 0
        let write: @convention(block) (NSObject, NSObject) -> Void = { context, writer in
            XCTAssertEqual(DispatchQueue.getSpecific(key: queueKey), true)
            XCTAssertEqual(context.value(forKey: "sampleState") as? Int, 0)
            XCTAssertEqual(context.value(forKey: "canWrite") as? Bool, false)
            XCTAssertEqual(NSStringFromClass(type(of: writer)), "FTNoOpWriter")
            writer.perform(NSSelectorFromString("write:"), with: Data("rejected".utf8))
            callbacks += 1
        }
        for selector in ["eventWriteContext:", "webViewEventWriteContext:"] {
            scope.perform(NSSelectorFromString(selector), with: write)
        }
        drain(runtime)
        XCTAssertEqual(callbacks, 2)
        XCTAssertEqual(try runtime.files("granted").count, 0)
    }

    func testShutdownRejectsQueuedImageAndDoesNotIndexIt() throws {
        let runtime = try runtime()
        let resourceScope = try XCTUnwrap(runtime.feature.value(forKey: "resourceScope") as? NSObject)
        let resources = try XCTUnwrap(resourceScope.value(forKey: "storage") as? NSObject)
        let replayStorage = try XCTUnwrap(runtime.replay.value(forKey: "replayStorage") as? NSObject)
        let dataStore = try XCTUnwrap(replayStorage.perform(NSSelectorFromString("dataStoreForFeature:"), with: "session-replay-resources")?.takeUnretainedValue() as? NSObject)
        drain(runtime)
        runtime.writes.suspend()
        let imageID = runtime.replay.saveExternalImageResourceData(Data("image".utf8), mimeType: "image/png")
        XCTAssertEqual(imageID, "78805a221a988e79ef3f42d7c5bfd418")
        runtime.processors.sync {}
        var callbacks = 0
        let readDeleted: @convention(block) (NSError?, NSData?, UInt16) -> Void = { error, data, version in
            XCTAssertNil(error)
            XCTAssertNil(data)
            XCTAssertEqual(version, UInt16.max)
            callbacks += 1
        }
        dataStore.perform(NSSelectorFromString("valueForKey:callback:"), with: "ft-known-resources", with: readDeleted)
        dataStore.perform(NSSelectorFromString("removeValueForKey:"), with: "ft-known-resources")
        dataStore.perform(NSSelectorFromString("valueForKey:callback:"), with: "ft-known-resources", with: readDeleted)
        runtime.replay.shutDown()
        runtime.writes.resume()
        withExtendedLifetime(dataStore) { drain(runtime) }
        XCTAssertEqual(callbacks, 2)
        XCTAssertEqual((resources.value(forKey: "scheduledIdentifiers") as? NSSet)?.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.directory.appendingPathComponent("ft-resource-availability.json").path))
        XCTAssertEqual(try runtime.files("granted", resources: true).count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.directory.appendingPathComponent("0/session-replay-resources/ft-known-resources").path))
    }

    func testRetainedReaderCanFinishFileAcknowledgementAfterShutdown() throws {
        let runtime = try runtime()
        runtime.replay.writeExternalSegment("uploaded", viewID: "view")
        drain(runtime)
        let reader = try XCTUnwrap(runtime.storage.perform(NSSelectorFromString("reader"))?.takeUnretainedValue() as? NSObject)
        let directory = try XCTUnwrap(runtime.storage.value(forKeyPath: "directories.granted") as? NSObject)
        let files = try XCTUnwrap(directory.value(forKey: "files") as? [NSObject])
        XCTAssertEqual(files.count, 1)
        let file = try XCTUnwrap(files.first)
        let batch = try XCTUnwrap(reader.perform(NSSelectorFromString("readBatch:"), with: file)?.takeUnretainedValue() as? NSObject)
        runtime.replay.shutDown()
        reader.perform(NSSelectorFromString("markBatchAsRead:"), with: batch)
        XCTAssertEqual(try runtime.files("granted").count, 0)
    }

}

#endif
