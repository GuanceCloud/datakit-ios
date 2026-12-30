//
//  FTReplayCurrentContextTests.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2026/9/14.
//  Copyright 2026 Shanghai Guance Information Technology Co., Ltd.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
//

#import <XCTest/XCTest.h>
#import <objc/runtime.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import "FTWKWebViewHandler.h"
#import "FTSDKAgent.h"
#import "FTRemoteConfigManager.h"
#import "FTRemoteConfigModel.h"
#import "FTWindowObserver.h"
#import "FTRUMManager.h"
#import "FTResourceContentModel.h"
#import "FTMessageReceiver.h"
#import "FTRUMDependencies.h"
#import "FTRUMDataWriteProtocol.h"
#import "FTRUMSessionHandler.h"
#import "FTRUMContext.h"
#import "FTModuleManager.h"
#import "FTGlobalRumManager+Private.h"
#import "FTRumSessionReplay.h"
#import "FTRumSessionReplay+ExternalRecorder.h"
#import "FTSessionReplayFeature.h"
#import "FTRecordingCoordinator.h"
#import "FTSessionReplayConfig+Private.h"
#import "FTSessionReplayTouches.h"
#import "FTTouchSnapshot.h"
#import "FTScheduler.h"
#import "FTRecorder.h"
#import "FTViewAttributes.h"
#import "FTConstants.h"
#import "FTDateUtil.h"
#import "FTModuleManager+Replay.h"
#import "FTFeatureScope.h"
#import "FTFeatureDataStore.h"
#import "FTProcessSuddenTerminationControl.h"
#import "FTResourcesWriter.h"
#import "FTDataStore.h"
#import "FTFileWriter.h"
#import "FTFilesOrchestrator.h"
#import "FTReader.h"
#import "FTRecordWriter.h"
#import "FTResourceProcessor.h"
#import "FTSnapshotProcessor.h"
#import "FTViewTreeSnapshot.h"
#import "FTSRWireframe.h"
#import "FTCoreDirectory.h"
#import "FTReplayStorage.h"
#import "FTDirectory.h"
#import "FTFeatureDirectories.h"
#import "FTFile.h"
#import "FTPerformancePreset.h"
#import "FTSRRecord.h"
#import "FTTLV.h"
#import "FTTLVReader.h"
#import "FTFeatureUpload.h"
#import "FTDataUploadDelay.h"
#import "FTNetworkInfoManager.h"
#import "FTResourceCheckRequest.h"
#import "FTSegmentRequest.h"
#import "FTSegmentJSON.h"
#import "FTUploadStatus.h"
#import "FTUploadProtocol.h"
#import "NSDate+FTUtil.h"

@interface FTWKWebViewHandler (ReplaySnapshotTests)
- (void)addWebView:(WKWebView *)webView bridge:(id)bridge;
@property (nonatomic, strong) NSSet<NSNumber *> *hiddenSlotIds;
- (void)takeSubsequentFullSnapshot;
@end

// Observe the weak map lookup without touching a real WebKit object off the main thread.
@interface FTReplayWebSnapshotProbe : NSObject
@property (nonatomic, assign) NSUInteger slot;
@property (atomic, assign) BOOL accessedOffMain;
@property (nonatomic, assign) NSUInteger scriptCount;
@property (nonatomic, copy) NSString *script;
@end

@implementation FTReplayWebSnapshotProbe
- (NSUInteger)hash {
    if (!NSThread.isMainThread) self.accessedOffMain = YES;
    return self.slot;
}
- (void)evaluateJavaScript:(NSString *)script completionHandler:(void (^)(id, NSError *))completion {
    if (!NSThread.isMainThread) self.accessedOffMain = YES;
    self.scriptCount++;
    self.script = script;
}
@end

@interface FTReplayWebSnapshotTests : XCTestCase
@end

@implementation FTReplayWebSnapshotTests
- (void)testBackgroundSnapshotChecksVisibilityAndInvokesJavaScriptOnMain {
    FTWKWebViewHandler *handler = [FTWKWebViewHandler new];
    FTReplayWebSnapshotProbe *visible = [FTReplayWebSnapshotProbe new];
    FTReplayWebSnapshotProbe *hidden = [FTReplayWebSnapshotProbe new];
    visible.slot = 1;
    hidden.slot = 2;
    [handler addWebView:(id)visible bridge:[NSObject new]];
    [handler addWebView:(id)hidden bridge:[NSObject new]];
    handler.hiddenSlotIds = [NSSet setWithObject:@(hidden.slot)];

    XCTestExpectation *drained = [self expectationWithDescription:@"Snapshot scripts dispatched"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [handler takeSubsequentFullSnapshot];
        // Drain the main-queue lookup and then all scripts enqueued by that lookup.
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_async(dispatch_get_main_queue(), ^{ [drained fulfill]; });
        });
    });
    [self waitForExpectations:@[drained] timeout:5];
    XCTAssertFalse(visible.accessedOffMain);
    XCTAssertFalse(hidden.accessedOffMain);
    XCTAssertEqual(visible.scriptCount, 1u);
    XCTAssertEqual(hidden.scriptCount, 0u);

    JSContext *page = [JSContext new];
    [page evaluateScript:@"var window = this; var calls = 0;"];
    [page evaluateScript:visible.script];
    XCTAssertNil(page.exception);
    page.exception = nil;
    [page evaluateScript:@"window.DATAFLUX_RUM = { takeSubsequentFullSnapshot: function() { calls++; } };"];
    [page evaluateScript:visible.script];
    XCTAssertNil(page.exception);
    XCTAssertEqual([page[@"calls"] toInt32], 1);
}
@end

#if TARGET_OS_IOS
#import "UIView+FTSRPrivacy.h"
#import "FTSessionReplayPrivacyOverrides.h"

@interface FTSessionReplayTouches (ReplayTests)
- (void)handleEvent:(UIEvent *)event dispatchToHost:(void (NS_NOESCAPE ^)(void))dispatchToHost;
@end

@interface FTReplayTestTouch : UITouch
@property (nonatomic, strong) UIView *target;
@property (nonatomic, assign) UITouchPhase step;
@end

@implementation FTReplayTestTouch
- (UIView *)view { return self.target; }
- (UIWindow *)window { return self.target.window; }
- (UITouchPhase)phase { return self.step; }
- (CGPoint)locationInView:(UIView *)view { return CGPointMake(30, 30); }
@end

@interface FTReplayTestTouchEvent : NSObject
@property (nonatomic, strong) UIWindow *keyWindow;
@property (nonatomic, strong) FTReplayTestTouch *finger;
@property (nonatomic, assign) NSTimeInterval timestamp;
@end

@implementation FTReplayTestTouchEvent
- (UIEventType)type { return UIEventTypeTouches; }
- (NSSet *)touchesForWindow:(UIWindow *)window {
    return self.finger.window == window ? [NSSet setWithObject:self.finger] : [NSSet set];
}
@end
#endif

@interface FTReplayTestTerminationControl : FTProcessSuddenTerminationControl
@property (atomic, assign) NSUInteger disableCount;
@property (atomic, assign) NSUInteger enableCount;
@end

@implementation FTReplayTestTerminationControl
- (void)disableSuddenTermination { self.disableCount++; }
- (void)enableSuddenTermination { self.enableCount++; }
@end

@interface FTReplaySuddenTerminationTests : XCTestCase
@end

@implementation FTReplaySuddenTerminationTests
- (void)testOverlappingQueuedOperationsHoldProtectionBeforeExecution {
    FTReplayTestTerminationControl *control = [FTReplayTestTerminationControl new];
    dispatch_queue_t queue = dispatch_queue_create("com.ft.test.replay.termination", DISPATCH_QUEUE_SERIAL);
    NSMutableArray<NSString *> *completed = [NSMutableArray array];

    dispatch_suspend(queue);
    @try {
        [control enqueueOnQueue:queue operation:^{
            [completed addObject:@"first"];
        }];
        [control enqueueOnQueue:queue operation:^{
            XCTAssertEqual(control.enableCount, TARGET_OS_OSX ? 1u : 0u);
            [completed addObject:@"second"];
        }];
        XCTAssertEqual(control.disableCount, TARGET_OS_OSX ? 2u : 0u);
        XCTAssertEqual(control.enableCount, 0u);
    } @finally {
        dispatch_resume(queue);
    }

    dispatch_sync(queue, ^{});
    XCTAssertEqualObjects(completed, (@[@"first", @"second"]));
    XCTAssertEqual(control.enableCount, TARGET_OS_OSX ? 2u : 0u);
}

- (void)testInlineOperationReleasesProtectionAfterException {
    FTReplayTestTerminationControl *control = [FTReplayTestTerminationControl new];
    XCTAssertThrowsSpecificNamed([control performProtectedOperation:^{
        XCTAssertEqual(control.disableCount, TARGET_OS_OSX ? 1u : 0u);
        XCTAssertEqual(control.enableCount, 0u);
        @throw [NSException exceptionWithName:@"FTReplayTestFailure" reason:nil userInfo:nil];
    }], NSException, @"FTReplayTestFailure");
    XCTAssertEqual(control.enableCount, TARGET_OS_OSX ? 1u : 0u);
}
@end

@interface FTModuleManager (ReplayTestDrain)
- (void)syncProcess;
@end
@interface FTRemoteConfigManager (ReplaySamplingTests)
- (void)setLastRemoteModel:(nullable FTRemoteConfigModel *)model;
@end

// Deliver a remote change between the startup cache read and receiver registration.
@interface FTReplayStartupRaceConfig : FTSessionReplayConfig
@end
@implementation FTReplayStartupRaceConfig
- (void)mergeWithRemoteConfigModel:(FTRemoteConfigModel *)model {
    [super mergeWithRemoteConfigModel:model];
    if (model.sessionReplayOnErrorSamplingRate) return;
    FTRemoteConfigModel *updated = [FTRemoteConfigModel new];
    updated.sessionReplaySamplingRate = @0;
    updated.sessionReplayOnErrorSamplingRate = @100;
    [FTRemoteConfigManager.sharedInstance setLastRemoteModel:updated];
    [FTModuleManager.sharedInstance postMessageWithKey:FTMessageKeySRSampleRateUpdate message:@{} sync:YES];
}
@end

@interface FTReplayFixtureWindowObserver : FTWindowObserver
@property (nonatomic, strong) FTSRPlatformView *rootView;
@end
@implementation FTReplayFixtureWindowObserver
- (NSArray *)rootViews { return @[self.rootView]; }
- (FTSRPlatformView *)referenceView { return self.rootView; }
@end
@interface FTRUMManager (ReplayTestLifecycle)
- (void)shutDown;
@end

// No timer or run-loop sleeps: tests explicitly drain each domain and trigger capture.
@interface FTReplayTestQueue : NSObject <FTQueue>
@property (nonatomic, strong) NSMutableArray *blocks;
- (void)drain;
@end
@implementation FTReplayTestQueue
- (instancetype)init { if ((self = [super init])) _blocks = [NSMutableArray new]; return self; }
- (void)run:(dispatch_block_t)block { @synchronized (self) { [self.blocks addObject:[block copy]]; } }
- (void)drain {
    while (YES) {
        dispatch_block_t block;
        @synchronized (self) {
            if (!self.blocks.count) break;
            block = self.blocks.firstObject;
            [self.blocks removeObjectAtIndex:0];
        }
        block();
    }
}
@end
@interface FTReplayTestScheduler : NSObject <FTScheduler>
@property (nonatomic, strong) FTReplayTestQueue *queue;
@property (nonatomic, copy) dispatch_block_t capture;
@property (nonatomic, assign) NSUInteger snapshotRequests;
@property (nonatomic, assign) BOOL running;
@end
@implementation FTReplayTestScheduler
- (instancetype)init { if ((self = [super init])) _queue = [FTReplayTestQueue new]; return self; }
- (void)scheduleWithOperation:(dispatch_block_t)operation {
    __weak typeof(self) weakSelf = self;
    self.capture = ^{ if (weakSelf.running) operation(); };
}
- (void)start { self.running = YES; }
- (void)stop { self.running = NO; }
- (void)requestSnapshot { self.snapshotRequests++; }
@end
@interface FTReplayContextRecorder : FTRecorder
@property (nonatomic, strong) NSMutableArray<FTSRContext *> *captures;
@property (nonatomic, assign) NSUInteger fullSnapshotRequests;
@end
@implementation FTReplayContextRecorder
- (instancetype)init { if ((self = [super init])) _captures = [NSMutableArray new]; return self; }
- (void)taskSnapShot:(FTSRContext *)context touchSnapshot:(FTTouchSnapshot *)touchSnapshot { [self.captures addObject:context]; }
- (void)forceFullSnapshot { self.fullSnapshotRequests++; }
@end

static FTRumSessionReplay *FTReplayControllerForFeature(FTSessionReplayFeature *feature) {
    FTRumSessionReplay *replay = [FTRumSessionReplay new];
    [replay setValue:[@{feature.name: feature} mutableCopy] forKey:@"features"];
    return replay;
}

@interface FTFeatureUpload (ReplayUploadTest)
@property (nonatomic, readonly) dispatch_queue_t queue;
@property (nonatomic, copy) dispatch_block_t readWork;
@property (nonatomic, strong) FTDataUploadDelay *delay;
- (void)uploadFile:(NSArray<id<FTReadableFile>> *)files parameters:(NSDictionary *)parameters;
- (void)scheduleNextCycle;
- (FTUploadStatus *)flushWithEvent:(id)event parameters:(NSDictionary *)parameters;
@end

@interface FTReplayTestUploadDelay : FTDataUploadDelay
@property (nonatomic, copy) dispatch_block_t onCurrent;
@end

@implementation FTReplayTestUploadDelay
- (NSTimeInterval)current {
    if (self.onCurrent) self.onCurrent();
    return 0;
}
@end

@interface FTReplayTestCycleUploader : FTFeatureUpload
@end

@implementation FTReplayTestCycleUploader
// The test installs a counted read block before starting the first cycle.
- (void)startReadWork {}
@end

@interface FTReplayUploadCycleTests : XCTestCase
@end

@implementation FTReplayUploadCycleTests
- (void)checkUploadCycleWithCancellationDuringDelay:(BOOL)cancel {
    FTFeatureUpload *upload = [[FTReplayTestCycleUploader alloc] initWithFeatureName:@"session-replay"
        fileReader:(id)[NSObject new] cacheWriter:(id)[NSObject new] requestBuilder:[FTSegmentRequest new]
        maxBatchesPerUpload:1 performance:[FTPerformancePreset new] context:@{}];
    dispatch_queue_t queue = upload.queue;
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    FTReplayTestUploadDelay *delay = [FTReplayTestUploadDelay new];
    delay.onCurrent = ^{
        dispatch_semaphore_signal(entered);
        XCTAssertEqual(dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0L);
    };
    upload.delay = delay;
    __block NSUInteger reads = 0;
    dispatch_block_t work = dispatch_block_create(0, ^{ reads++; });
    upload.readWork = work;
    dispatch_async(queue, ^{ [upload scheduleNextCycle]; });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0L);
    if (cancel) {
        [upload cancel];
        XCTAssertNil(upload.readWork);
        XCTAssertNotEqual(dispatch_block_testcancel(work), 0L);
    }
    dispatch_semaphore_signal(resume);
    // Drain the scheduler, then the zero-delay work it may have enqueued.
    dispatch_sync(queue, ^{});
    dispatch_sync(queue, ^{ XCTAssertEqual(reads, cancel ? 0u : 1u); });
    // GCD marks even a cancelled block as completed if it was submitted.
    XCTAssertEqual(dispatch_block_wait(work, DISPATCH_TIME_NOW) == 0, !cancel);
    if (!cancel) [upload cancel];
}

- (void)testUploadCancellationDuringDelayStopsNextCycle {
    [self checkUploadCycleWithCancellationDuringDelay:YES];
}

- (void)testActiveUploadSchedulesOneNextCycle {
    [self checkUploadCycleWithCancellationDuringDelay:NO];
}
@end

@interface FTReplaySegmentUploaderTestDouble : FTReplayTestCycleUploader
@property (nonatomic, strong) XCTestExpectation *cycleFinished;
@property (nonatomic, strong) NSMutableArray<NSArray *> *sentGroups;
@end

@implementation FTReplaySegmentUploaderTestDouble
- (void)scheduleNextCycle {
    [self.cycleFinished fulfill];
}
- (FTUploadStatus *)sendPreparedRequest {
    FTSegmentJSON *segment = [[self valueForKey:@"requestBuilder"] valueForKey:@"segment"];
    [self.sentGroups addObject:@[segment.appId, segment.sessionID, segment.viewID, @(segment.start), @(segment.end), @(segment.recordsCount)]];
    if (self.sentGroups.count == 2) {
        return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:nil];
    }
    return [FTUploadStatus successStatus];
}
@end

@interface FTReplayUploadGroupTests : XCTestCase
@end

static NSData *FTReplayUploadPayload(NSDictionary *overrides) {
    NSMutableDictionary *segment = [@{
        @"applicationID": @"app", @"sessionID": @"S", @"viewID": @"V",
        @"records": @[@{@"type": @10, @"timestamp": @2000}]
    } mutableCopy];
    [segment addEntriesFromDictionary:overrides];
    return [NSJSONSerialization dataWithJSONObject:segment options:0 error:nil];
}

@implementation FTReplayUploadGroupTests
- (void)testMalformedSegmentsDoNotPreventValidUploads {
    NSData *valid = FTReplayUploadPayload(@{@"records": @[@{@"type": @10, @"timestamp": @1000}]});
    NSData *nullSession = FTReplayUploadPayload(@{@"sessionID": NSNull.null});
    NSDictionary *cases = @{
        @"valid only": @[valid],
        @"bad last": @[valid, nullSession],
        @"bad first": @[nullSession, valid],
        @"other view": @[valid, FTReplayUploadPayload(@{@"sessionID": NSNull.null, @"viewID": @"W"})],
        @"bad JSON": @[valid, [@"{" dataUsingEncoding:NSUTF8StringEncoding]],
        @"array root": @[valid, [@"[]" dataUsingEncoding:NSUTF8StringEncoding]],
        @"application": @[valid, FTReplayUploadPayload(@{@"applicationID": @42})],
        @"view": @[valid, FTReplayUploadPayload(@{@"viewID": NSNull.null})],
        @"records": @[valid, FTReplayUploadPayload(@{@"records": @"invalid"})],
        @"record": @[valid, FTReplayUploadPayload(@{@"records": @[NSNull.null]})],
        @"type": @[valid, FTReplayUploadPayload(@{@"records": @[@{@"type": NSNull.null, @"timestamp": @2000}]})],
        @"timestamp": @[valid, FTReplayUploadPayload(@{@"records": @[@{@"type": @10, @"timestamp": @"invalid"}]})],
        @"missing timestamp": @[valid, FTReplayUploadPayload(@{@"records": @[@{@"type": @10}]})],
        @"binding": @[valid, FTReplayUploadPayload(@{FT_LINK_RUM_KEYS: NSNull.null})],
        @"source": @[valid, FTReplayUploadPayload(@{@"source": @[]})]
    };
    for (NSString *name in cases) {
        FTReplaySegmentUploaderTestDouble *uploader = [FTReplaySegmentUploaderTestDouble new];
        uploader.sentGroups = [NSMutableArray array];
        [uploader setValue:[FTSegmentRequest new] forKey:@"requestBuilder"];
        [uploader setValue:@"test-batch" forKey:@"uploadingFileKey"];
        FTUploadStatus *status = [uploader flushWithEvent:cases[name] parameters:@{}];
        XCTAssertTrue(status.success, @"%@", name);
        XCTAssertFalse(status.needsRetry, @"%@", name);
        XCTAssertEqualObjects(uploader.sentGroups, (@[@[@"app", @"S", @"V", @1000, @1000, @1]]), @"%@", name);
    }
}

- (void)testMalformedRecordCannotPartiallyUpdateMergedView {
    NSDictionary *first = @{@"type": @"11", @"timestamp": @"1500"};
    NSDictionary *last = @{@"type": @11, @"timestamp": @1000};
    NSArray *events = @[
        FTReplayUploadPayload(@{@"records": @[first], FT_LINK_RUM_KEYS: @{@"key": @"original"}}),
        FTReplayUploadPayload(@{@"records": @[@{@"type": @10, @"timestamp": @500}, @{@"type": @11, @"timestamp": NSNull.null}],
                                FT_LINK_RUM_KEYS: @{@"key": @"invalid"}}),
        FTReplayUploadPayload(@{@"records": @[last]})
    ];
    NSArray<FTSegmentJSON *> *groups = [[FTSegmentRequest new] mergedSegmentsFromEvents:events];
    XCTAssertEqual(groups.count, 1u);
    FTSegmentJSON *group = groups.firstObject;
    XCTAssertEqualObjects(group.records, (@[first, last]));
    XCTAssertEqual(group.recordsCount, 2);
    XCTAssertEqual(group.start, 1000);
    XCTAssertEqual(group.end, 1500);
    XCTAssertFalse(group.hasFullSnapshot);
    XCTAssertEqualObjects(group.bindInfo, (@{@"key": @"original"}));
}

- (void)testReplayUploadSeparatesViewsAndRetriesRemainingGroups {
    FTReplaySegmentUploaderTestDouble *uploader = [FTReplaySegmentUploaderTestDouble new];
    uploader.sentGroups = [NSMutableArray array];
    [uploader setValue:[FTSegmentRequest new] forKey:@"requestBuilder"];
    [uploader setValue:@"test-batch" forKey:@"uploadingFileKey"];
    NSData *(^event)(NSString *, NSNumber *) = ^NSData *(NSString *view, NSNumber *timestamp) {
        return [NSJSONSerialization dataWithJSONObject:@{
            @"applicationID": @"app", @"sessionID": @"S", @"viewID": view,
            @"records": @[@{@"type": @10, @"timestamp": timestamp}]
        } options:0 error:nil];
    };
    NSArray<NSData *> *events = @[
        event(@"A", @1000), event(@"B", @2000), event(@"A", @1500), event(@"C", @3000)
    ];
    NSArray *first = @[@"app", @"S", @"A", @1000, @1500, @2];
    NSArray *second = @[@"app", @"S", @"B", @2000, @2000, @1];
    NSArray *third = @[@"app", @"S", @"C", @3000, @3000, @1];

    XCTAssertFalse([uploader flushWithEvent:events parameters:@{}].success);
    XCTAssertEqualObjects(uploader.sentGroups, (@[first, second]));
    // Simulate eviction of transient caches between attempts.
    id progress = [uploader valueForKey:@"acceptedSegmentGroups"];
    if ([progress isKindOfClass:NSCache.class]) [progress removeAllObjects];
    XCTAssertTrue([uploader flushWithEvent:events parameters:@{}].success);
    XCTAssertEqualObjects(uploader.sentGroups, (@[first, second, second, third]));
}

- (void)testReplayGroupsByViewIDAndKeepsFirstSessionWhenViewIDIsReused {
    FTSegmentRequest *request = [FTSegmentRequest new];
    NSMutableArray *events = [NSMutableArray new];
    for (NSString *session in @[@"A", @"B"]) {
        [events addObject:[NSJSONSerialization dataWithJSONObject:@{
            @"applicationID": @"app", @"sessionID": session, @"viewID": @"view",
            @"records": @[@{@"type": @10, @"timestamp": @1000}]
        } options:0 error:nil]];
    }
    NSArray<FTSegmentJSON *> *groups = [request mergedSegmentsFromEvents:events];
    XCTAssertEqual(groups.count, 1u);
    XCTAssertEqualObjects(groups.firstObject.sessionID, @"A");
    XCTAssertEqual(groups.firstObject.recordsCount, 2u);
}
@end

@interface FTSessionReplayFeature (FTReplayStartupTestSeam)
- (void)loadInitialRUMContext;
@end

@interface FTReplayTestRUMWriter : NSObject <FTRUMDataWriteProtocol, FTMessageReceiver>
@property (nonatomic, strong) NSMutableArray<FTRUMWriteData *> *events;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *notices;
@property (nonatomic, strong) NSMutableDictionary<NSString *, FTRUMWriteData *> *views;
@property (nonatomic, strong) FTRUMWriteData *lastError;
@property (nonatomic, copy) NSDictionary *sample;
@end

@implementation FTReplayTestRUMWriter
- (instancetype)init {
    self = [super init];
    if (self) {
        _views = [NSMutableDictionary new];
        _notices = [NSMutableArray new];
    }
    return self;
}
- (void)receive:(NSString *)key message:(NSDictionary *)message {
    if ([key isEqualToString:FTMessageKeySessionHasReplay]) self.sample = message;
    if ([key isEqualToString:FTMessageKeyRumError]) [self.notices addObject:message];
}
- (BOOL)writeRUMData:(FTRUMWriteData *)data {
    [self.events addObject:data];
    if ([data.source isEqualToString:FT_RUM_SOURCE_VIEW]) {
        NSString *viewName = data.tags[FT_KEY_VIEW_NAME];
        if (viewName.length) self.views[viewName] = data;
    } else if ([data.source isEqualToString:FT_RUM_SOURCE_ERROR]) {
        self.lastError = data;
    }
    return YES;
}
@end

@interface FTReplayCurrentContextTests : XCTestCase
@property (nonatomic, strong) FTReplayStorage *contextStorage;
@property (nonatomic, strong) FTRUMManager *rum;
@property (nonatomic, strong) FTSessionReplayFeature *feature;
@property (nonatomic, strong) FTRecordingCoordinator *coordinator;
@property (nonatomic, strong) FTReplayTestScheduler *scheduler;
@property (nonatomic, strong) FTReplayContextRecorder *recorder;
@end
@implementation FTReplayCurrentContextTests
- (FTReplayStorage *)contextStorage {
    if (!_contextStorage) {
        _contextStorage = [[FTReplayStorage alloc] initWithDirectory:[FTCoreDirectory new]
                                                       performance:[FTPerformancePreset new]];
        self.feature.replayStorage = _contextStorage;
    }
    return _contextStorage;
}
- (void)setUp {
    [super setUp];
    self.rum = [self newRUM:@"app-A"];
    [self drainRUM];
}
- (FTRUMManager *)newRUM:(NSString *)appID {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    dependencies.appId = appID;
    dependencies.sampleRate = 100;
    return [[FTRUMManager alloc] initWithRumDependencies:dependencies];
}
- (void)tearDown {
    [self.feature shutDown];
    [self.scheduler.queue drain];
    if ([self.rum respondsToSelector:@selector(shutDown)]) [self.rum shutDown];
    self.feature = nil;
    self.coordinator = nil;
    self.rum = nil;
    [[FTModuleManager sharedInstance] syncProcess];
    [super tearDown];
}
- (void)drainRUM {
    // Requests enter rumQueue from the bus; their replies return to the bus.
    [[FTModuleManager sharedInstance] syncProcess];
    [self.rum syncProcess];
    [[FTModuleManager sharedInstance] syncProcess];
}
- (void)makeReplay {
    [self makeReplayWithConfig:[FTSessionReplayConfig new]];
}
- (void)makeReplayWithConfig:(FTSessionReplayConfig *)config {
    config.enableLinkRUMKeys = @[@"team"];
    self.feature = [[FTSessionReplayFeature alloc] initWithConfig:config];
    self.feature.replayStorage = _contextStorage;
    self.coordinator = [self.feature valueForKey:@"recordingCoordinator"];
    self.scheduler = [FTReplayTestScheduler new];
    self.coordinator.scheduler = self.scheduler;
    self.recorder = [FTReplayContextRecorder new];
    self.coordinator.recorder = self.recorder;
}
- (NSDictionary *)linkedContext {
    __block NSDictionary *context;
    [self.rum getLinkRUMDataWithCompletion:^(NSDictionary *value) { context = [value copy]; }];
    [self.rum syncProcess];
    return context;
}
- (NSDictionary *)contextFromModule:(FTModuleManager *)modules {
    __block NSDictionary *context;
    [modules rumContextWithCompletion:^(NSDictionary *value) { context = value; }];
    [modules syncProcess];
    return context;
}
- (NSDictionary *)coreContext {
    return [self contextFromModule:[FTModuleManager sharedInstance]];
}

- (void)testPublicRecordingControlsRespectSamplingAndExternalOwnership {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    FTRumSessionReplay *replay = FTReplayControllerForFeature(self.feature);
    XCTAssertTrue(self.scheduler.running);
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1u);

    FTSessionReplayTouches *touches = [self.coordinator valueForKey:@"touches"];
    [replay stopRecording];
    [replay stopRecording];
    [self.coordinator requestSnapshot];
    [self.scheduler.queue drain];
    XCTAssertFalse(self.scheduler.running);
    XCTAssertFalse(touches.collectionAllowed());
    XCTAssertEqual(self.recorder.captures.count, 1u);
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNormal);

    [self.coordinator setExternalRecorderActive:YES forOwner:@"engine"];
    [replay startRecording];
    [self.scheduler.queue drain];
    XCTAssertFalse(self.scheduler.running);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 0u);
    [self.coordinator setExternalRecorderActive:NO forOwner:@"engine"];
    [self.scheduler.queue drain];
    XCTAssertTrue(self.scheduler.running);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 1u);

    [replay stopRecording];
    [self.scheduler.queue drain];
    [self.coordinator setSampleState:FTRecordingSampleStateNone];
    [replay startRecording];
    [self.scheduler.queue drain];
    XCTAssertFalse(self.scheduler.running);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 1u);

    [self.coordinator setSampleState:FTRecordingSampleStateNormal];
    [self.coordinator evaluateRecordingConditions];
    [self.scheduler.queue drain];
    [replay stopRecording];
    [self.scheduler.queue drain];
    [replay startRecording];
    [replay startRecording];
    [self.scheduler.queue drain];
    XCTAssertTrue(self.scheduler.running);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 2u);
    XCTAssertEqual(self.recorder.captures.count, 1u);
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 2u);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewID, self.recorder.captures.lastObject.viewID);
}

- (void)testDeferredNativeStartPreservesRUMContext {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    NSDictionary *context = [self linkedContext];
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    XCTAssertTrue(config.startRecordingImmediately);
    config.startRecordingImmediately = NO;
    FTSessionReplayConfig *copiedConfig = [config copy];
    XCTAssertFalse(copiedConfig.startRecordingImmediately);
    [self makeReplayWithConfig:copiedConfig];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.coordinator requestSnapshot];
    [self.scheduler.queue drain];
    XCTAssertFalse(self.scheduler.running);
    XCTAssertEqual(self.recorder.captures.count, 0u);
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID], context[FT_KEY_VIEW_ID]);
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNormal);
    XCTAssertEqualObjects([self.coordinator currentSamplingContext][@"sampled"], @YES);

    [FTReplayControllerForFeature(self.feature) startRecording];
    [self.scheduler.queue drain];
    XCTAssertTrue(self.scheduler.running);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 1u);
    XCTAssertEqual(self.recorder.captures.count, 0u);
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1u);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewID, context[FT_KEY_VIEW_ID]);
}

- (void)testReplayAuthorizationAndCleanupAvailability {
    Class replayClass = FTRumSessionReplay.class;
    XCTAssertTrue([replayClass instancesRespondToSelector:NSSelectorFromString(@"setTrackingConsent:")]);
    XCTAssertTrue([replayClass instancesRespondToSelector:NSSelectorFromString(@"clearAllSessionReplayData")]);
}

- (void)testLateExternalActivityCannotOverridePausedNativeRecording {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    [self makeReplay];
    [FTModuleManager.sharedInstance addMessageReceiver:writer];
    @try {
        [self.rum startViewWithName:@"handoff"];
        [self drainRUM];
        [self.scheduler.queue drain];
        [self.feature setExternalHasReplay:NO];
        [self drainRUM];
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @YES);

        [self.feature setExternalRecorderActive:YES];
        [self.feature stopRecording];
        [self.scheduler.queue drain];
        [self.feature setExternalHasReplay:YES];
        [self drainRUM];
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @YES);

        [self.feature setExternalRecorderActive:NO];
        [self.scheduler.queue drain];
        [self drainRUM];
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);

        // An external update for the same View arrives after ownership returned to Native.
        [self.feature setExternalHasReplay:YES];
        [self drainRUM];
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);
    } @finally {
        [FTModuleManager.sharedInstance removeMessageReceiver:writer];
    }
}

- (void)testRecordingActivityKeepsBridgeSamplingIndependentOfNativeIntent {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    deps.writer = writer;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    [self makeReplayWithConfig:config];
    [FTModuleManager.sharedInstance addMessageReceiver:writer];
    void (^settle)(void) = ^{
        [self drainRUM];
        [self.scheduler.queue drain];
        [self drainRUM];
    };
    @try {
        [self.rum startViewWithName:@"deferred"];
        settle();
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);
        XCTAssertEqualObjects(deps.sessionHasReplay, @NO);
        [self.rum stopView];
        settle();
        XCTAssertEqualObjects(writer.views[@"deferred"].fields[FT_SESSION_HAS_REPLAY], @NO);
        [self.rum startViewWithName:@"active"];
        settle();
        [self.feature startRecording];
        settle();
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @YES);
        XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
        [self.feature stopRecording];
        settle();
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);
        XCTAssertEqualObjects(deps.sessionHasReplay, @NO);
        [self.rum startViewWithName:@"paused"];
        settle();
        // Recording started and stopped between View updates, so this View never observed it.
        XCTAssertEqualObjects(writer.views[@"active"].fields[FT_SESSION_HAS_REPLAY], @NO);
        [self.rum stopView];
        settle();
        XCTAssertEqualObjects(writer.views[@"paused"].fields[FT_KEY_IS_ACTIVE], @NO);
        XCTAssertEqualObjects(writer.views[@"paused"].fields[FT_SESSION_HAS_REPLAY], @NO);
        [self.feature setExternalRecorderActive:YES];
        [self.rum startViewWithName:@"external"];
        settle();
        XCTAssertEqualObjects(deps.sessionHasReplay, @NO);
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);
        [self.feature startRecording];
        settle();
        XCTAssertFalse(self.scheduler.running);
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);
        [self.feature setExternalHasReplay:YES];
        settle();
        XCTAssertFalse(self.scheduler.running);
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @YES);
        XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
        [self.feature stopRecording];
        settle();
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @YES);
        XCTAssertNil(deps.sessionReplaySampledFields[@"sampled"]);
        [self.rum stopView];
        settle();
        XCTAssertNil(writer.views[@"external"].fields[@"sampled"]);
        XCTAssertEqualObjects(writer.views[@"external"].fields[FT_SESSION_HAS_REPLAY], @YES);
    } @finally {
        [FTModuleManager.sharedInstance removeMessageReceiver:writer];
    }
}

- (void)testLateResourceUpdatesClosedViewWithCurrentReplayActivity {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    deps.writer = writer;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    config.sessionReplaySamplingRate = 100;
    config.sessionReplayOnErrorSamplingRate = 0;
    [self makeReplayWithConfig:config];
    void (^settle)(void) = ^{
        [self drainRUM];
        [self.scheduler.queue drain];
        [self drainRUM];
    };
    [self.rum startViewWithName:@"A"];
    settle();
    NSString *original = self.coordinator.currentRUMContext[FT_KEY_VIEW_ID];
    [self.rum startResourceWithKey:@"pending"];
    [self.rum startViewWithName:@"B"];
    settle();
    FTRUMWriteData *closed = writer.views[@"A"];
    XCTAssertEqualObjects(closed.tags[FT_KEY_VIEW_ID], original);
    XCTAssertEqualObjects(closed.fields[FT_SESSION_HAS_REPLAY], @NO);

    [self.feature startRecording];
    settle();
    XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
    XCTAssertNotEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID], original);
    XCTAssertEqual(writer.views[@"A"], closed);

    NSURL *url = [NSURL URLWithString:@"https://example.invalid/late"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    FTResourceContentModel *content = [[FTResourceContentModel alloc] initWithRequest:[NSURLRequest requestWithURL:url]
                                                                            response:response data:nil error:nil];
    [self.rum stopResourceWithKey:@"pending"];
    [self.rum addResourceWithKey:@"pending" metrics:nil content:content];
    settle();
    FTRUMWriteData *updated = writer.views[@"A"];
    XCTAssertNotEqual(updated, closed);
    XCTAssertEqualObjects(updated.tags[FT_KEY_VIEW_ID], original);
    XCTAssertEqualObjects(updated.fields[FT_KEY_IS_ACTIVE], @NO);
    XCTAssertEqualObjects(updated.fields[FT_SESSION_HAS_REPLAY], @YES);
    XCTAssertNil(updated.fields[FT_SESSION_REPLAY_STATS]);
}

- (void)checkCurrentReplayEvents:(FTReplayTestRUMWriter *)writer
                       sessionID:(NSString *)sessionID
                          viewID:(NSString *)viewID
                       recording:(BOOL)recording {
    writer.events = [NSMutableArray new];
    [self.rum addAction:@"tap" actionType:@"tap" property:nil];
    [self.rum addErrorWithType:@"test" message:@"synthetic" stack:@"stack"];
    [self.rum addLongTaskWithStack:@"stack" duration:@(NSEC_PER_MSEC * 100) startTime:[NSDate.date ft_nanosecondTimeStamp]];
    NSURL *url = [NSURL URLWithString:@"https://example.invalid/replay"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:503 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    FTResourceContentModel *content = [[FTResourceContentModel alloc] initWithRequest:[NSURLRequest requestWithURL:url]
                                                                            response:response data:nil error:nil];
    [self.rum startResourceWithKey:@"resource"];
    [self.rum stopResourceWithKey:@"resource"];
    [self.rum addResourceWithKey:@"resource" metrics:nil content:content];
    [self drainRUM];

    NSCountedSet *sources = [NSCountedSet set];
    for (FTRUMWriteData *event in writer.events) {
        if ([event.source isEqualToString:FT_RUM_SOURCE_VIEW]) continue;
        [sources addObject:event.source];
        XCTAssertEqualObjects(event.tags[FT_RUM_KEY_SESSION_ID], sessionID);
        XCTAssertEqualObjects(event.tags[FT_KEY_VIEW_ID], viewID);
        XCTAssertEqualObjects(event.fields[FT_SESSION_HAS_REPLAY], @(recording), @"%@ %@", viewID, event.source);
    }
    XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_ACTION], 1u);
    XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_ERROR], 2u);
    XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_LONG_TASK], 1u);
    XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_RESOURCE], 1u);
}

- (void)testNormalReplayUsesCurrentActivityForEventsAndHistoryForEachView {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    deps.writer = writer;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 100;
    config.sessionReplayOnErrorSamplingRate = 0;
    [self makeReplayWithConfig:config];
    FTRumSessionReplay *replay = FTReplayControllerForFeature(self.feature);
    void (^settle)(void) = ^{
        [self drainRUM];
        [self.scheduler.queue drain];
        [self drainRUM];
    };
    [self.rum startViewWithName:@"A"];
    settle();
    NSString *sessionID = self.coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID];
    XCTAssertNotNil(sessionID);
    void (^check)(NSString *, BOOL, BOOL) = ^(NSString *name, BOOL recording, BOOL viewHasReplay) {
        NSString *viewID = self.coordinator.currentRUMContext[FT_KEY_VIEW_ID];
        XCTAssertEqual(self.scheduler.running, recording);
        XCTAssertEqualObjects(deps.sessionHasReplay, @(recording));
        [self checkCurrentReplayEvents:writer sessionID:sessionID viewID:viewID recording:recording];
        XCTAssertEqualObjects(writer.views[name].tags[FT_KEY_VIEW_ID], viewID);
        XCTAssertEqualObjects(writer.views[name].fields[FT_SESSION_HAS_REPLAY], @(viewHasReplay));
    };
    check(@"A", YES, YES);
    [replay stopRecording];
    settle();
    check(@"A", NO, YES);
    [self.rum startViewWithName:@"B"];
    settle();
    XCTAssertEqualObjects(writer.views[@"A"].fields[FT_SESSION_HAS_REPLAY], @YES);
    check(@"B", NO, NO);
    [replay startRecording];
    settle();
    check(@"B", YES, YES);
}

- (FTReplayTestRUMWriter *)startReplayOnViewAWithExternalRecorder:(BOOL)external {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    deps.writer = writer;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 100;
    config.sessionReplayOnErrorSamplingRate = 0;
    config.externalRecorderMode = external;
    [self makeReplayWithConfig:config];
    [self.rum startViewWithName:@"A"];
    [self drainRUM];
    [self.scheduler.queue drain];
    [self drainRUM];
    return writer;
}

- (void)whileMessageBusIsBusy:(dispatch_block_t)operation {
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [FTModuleManager.sharedInstance postMessageWithKey:@"test-only" messageBlock:^NSDictionary *{
        long result = dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
        XCTAssertEqual(result, 0L, @"Recording controls must not wait for the message bus");
        return nil;
    }];
    @try {
        operation();
    } @finally {
        dispatch_semaphore_signal(gate);
    }
}

- (void)testRecordingChangesPrecedeRUMCommandsWhileMessageBusIsBusy {
    FTReplayTestRUMWriter *writer = [self startReplayOnViewAWithExternalRecorder:NO];
    FTRumSessionReplay *replay = FTReplayControllerForFeature(self.feature);
    [self.rum addErrorWithType:@"test" message:@"recording" stack:@"stack"];
    [self drainRUM];
    XCTAssertEqualObjects(writer.views[@"A"].fields[FT_SESSION_HAS_REPLAY], @YES);
    [self whileMessageBusIsBusy:^{
        [replay stopRecording];
        [self.scheduler.queue drain];
        [self.rum startViewWithName:@"B"];
        [self.rum addErrorWithType:@"test" message:@"paused" stack:@"stack"];
        [self.rum syncProcess];
        XCTAssertEqualObjects(writer.views[@"A"].fields[FT_SESSION_HAS_REPLAY], @YES);
        XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @NO);
        XCTAssertEqualObjects(writer.lastError.fields[FT_SESSION_HAS_REPLAY], @NO);

        // The recorder still knows A. Native recording resumes for the whole session.
        [replay startRecording];
        [self.scheduler.queue drain];
        [self.rum startViewWithName:@"C"];
        [self.rum syncProcess];
        XCTAssertEqualObjects(writer.views[@"C"].fields[FT_SESSION_HAS_REPLAY], @YES);
        [replay shutDown];
        [self.rum startViewWithName:@"D"];
        [self.rum syncProcess];
        XCTAssertEqualObjects(writer.views[@"D"].fields[FT_SESSION_HAS_REPLAY], @NO);
    }];
    [self drainRUM];
    [self.scheduler.queue drain];
    [self.rum stopView];
    [self drainRUM];
    XCTAssertEqualObjects(writer.views[@"D"].fields[FT_SESSION_HAS_REPLAY], @NO);
}

- (void)testExternalActivityEndsAtViewBoundaryBeforeRecorderReceivesNextContext {
    FTReplayTestRUMWriter *writer = [self startReplayOnViewAWithExternalRecorder:YES];
    [self.feature setExternalHasReplay:YES];
    [self drainRUM];
    [self.rum startViewWithName:@"B"];
    [self drainRUM];
    [self checkCurrentReplayEvents:writer sessionID:self.coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID]
                           viewID:writer.views[@"B"].tags[FT_KEY_VIEW_ID] recording:NO];
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_NAME], @"A");
    XCTAssertEqualObjects(writer.views[@"A"].fields[FT_SESSION_HAS_REPLAY], @YES);
    XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @NO);
    XCTAssertEqualObjects(writer.lastError.fields[FT_SESSION_HAS_REPLAY], @NO);
    [self.scheduler.queue drain];
    [self drainRUM];
    [self.rum stopView];
    [self drainRUM];
    XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @NO);
}

- (void)testNativeActivityDoesNotCarryIntoAnUnsampledReplaySession {
    FTReplayTestRUMWriter *writer = [self startReplayOnViewAWithExternalRecorder:NO];
    NSString *firstSession = self.coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID];
    FTSessionReplayConfig *config = [self.coordinator valueForKey:@"config"];
    config.sessionReplaySamplingRate = 0;
    FTRUMSessionHandler *session = [self.rum valueForKey:@"sessionHandler"];
    [session setValue:[NSDate dateWithTimeIntervalSinceNow:-3600] forKey:@"lastInteractionTime"];
    [self.rum startViewWithName:@"B"];
    [self drainRUM];
    XCTAssertNotEqualObjects(writer.views[@"B"].tags[FT_RUM_KEY_SESSION_ID], firstSession);
    // Replay has not sampled the new session yet.
    XCTAssertNil(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY]);
    [self.scheduler.queue drain];
    [self drainRUM];
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNone);
    [self.rum stopView];
    [self drainRUM];
    XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @NO);
}

- (void)testExternalHandoffStopsNativeActivityWhileRecorderStillKnowsPreviousView {
    FTReplayTestRUMWriter *writer = [self startReplayOnViewAWithExternalRecorder:NO];
    [self whileMessageBusIsBusy:^{
        [self.rum startViewWithName:@"B"];
        [self.rum syncProcess];
        XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @YES);
        [self.feature setExternalRecorderActive:YES];
        [self.scheduler.queue drain];
        [self.rum addErrorWithType:@"test" message:@"handoff" stack:@"stack"];
        XCTAssertEqualObjects(writer.lastError.fields[FT_SESSION_HAS_REPLAY], @NO);
        XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @YES);
    }];
}

- (void)testShutdownClearsReplayActivityWhileNextViewIsWaitingForTheRecorder {
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    deps.writer = writer;
    [self makeReplay];
    [self.rum startViewWithName:@"A"];
    [self drainRUM];
    [self.scheduler.queue drain];
    [self drainRUM];
    XCTAssertEqualObjects(deps.sessionHasReplay, @YES);

    [self.rum startViewWithName:@"B"];
    [self drainRUM];
    XCTAssertEqualObjects([self coreContext][FT_KEY_VIEW_NAME], @"B");
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_NAME], @"A");
    [FTReplayControllerForFeature(self.feature) shutDown];
    [self.scheduler.queue drain];
    [self drainRUM];
    XCTAssertEqualObjects(deps.sessionHasReplay, @NO);
    [self.rum addErrorWithType:@"test" message:@"after shutdown" stack:@"stack"];
    [self drainRUM];
    XCTAssertEqualObjects(writer.lastError.fields[FT_SESSION_HAS_REPLAY], @NO);
}

- (void)testShutdownEndsErrorReplaySamplingBeforeAnErrorInANewView {
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    deps.writer = writer;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
    [self makeReplayWithConfig:config];
    [self.rum startViewWithName:@"sampled"];
    [self drainRUM];
    [self.scheduler.queue drain];
    [self drainRUM];
    XCTAssertTrue(deps.sampledForErrorReplay);

    [FTReplayControllerForFeature(self.feature) shutDown];
    [self.scheduler.queue drain];
    [self drainRUM];
    XCTAssertFalse(deps.sampledForErrorReplay);
    [self.rum startViewWithName:@"after"];
    [self.rum addErrorWithType:@"test" message:@"after shutdown" stack:@"stack"];
    [self drainRUM];
    XCTAssertEqualObjects(writer.lastError.fields[FT_SESSION_HAS_REPLAY], @NO);
    XCTAssertEqualObjects(writer.views[@"after"].fields[FT_SESSION_HAS_REPLAY], @NO);
}

- (void)testReplaySamplingMessageDistinguishesErrorSamplingFromNoSampling {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
    [self makeReplayWithConfig:config];
    [FTModuleManager.sharedInstance addMessageReceiver:writer];
    @try {
        [self.rum startViewWithName:@"error-only"];
        [self drainRUM];
        [self.scheduler.queue drain];
        [self drainRUM];
        XCTAssertEqualObjects(writer.sample[@"sampled"], @YES);
        XCTAssertEqualObjects(writer.sample[FT_RUM_KEY_SAMPLED_FOR_ERROR_REPLAY], @YES);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);

        [self.coordinator setSampleState:FTRecordingSampleStateNone];
        [self.feature startRecording];
        [self.scheduler.queue drain];
        [self drainRUM];
        XCTAssertEqualObjects(writer.sample[@"sampled"], @NO);
        XCTAssertEqualObjects(writer.sample[FT_RUM_KEY_SAMPLED_FOR_ERROR_REPLAY], @NO);
        XCTAssertEqualObjects(writer.sample[FT_SESSION_HAS_REPLAY], @NO);
        XCTAssertFalse(self.scheduler.running);
    } @finally {
        [FTModuleManager.sharedInstance removeMessageReceiver:writer];
    }
}

- (void)testDeferredRUMViewsRemainInactiveAcrossConsent {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *dependencies = [self.rum valueForKey:@"rumDependencies"];
    dependencies.writer = writer;
    [self.rum startViewWithName:@"initial-view"];
    [self drainRUM];

    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    [self makeReplayWithConfig:config];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNormal);

    FTReplayAuthorizationState *state = self.contextStorage.authorizationState;
    FTReplayAuthorization original = state.authorization;
    NSArray<NSDictionary *> *cases = @[
        @{@"consent": @(FTReplayAuthorizationGranted), @"view": @"granted-view", @"hasReplay": @NO},
        @{@"consent": @(FTReplayAuthorizationNotGranted), @"view": @"denied-view", @"hasReplay": @NO},
        @{@"consent": @(FTReplayAuthorizationGranted), @"view": @"regranted-view", @"hasReplay": @NO}
    ];
    @try {
        for (NSDictionary *testCase in cases) {
            [state setAuthorization:[testCase[@"consent"] integerValue]];
            [self drainRUM];

            NSString *view = testCase[@"view"];
            [self.rum startViewWithName:view];
            [self drainRUM];
            FTRUMWriteData *data = writer.views[view];
            XCTAssertEqualObjects(data.fields[FT_SESSION_HAS_REPLAY], testCase[@"hasReplay"], @"%@", view);
            XCTAssertFalse(self.scheduler.running);
        }
    } @finally {
        [state setAuthorization:original];
    }
}

#if TARGET_OS_IOS
- (void)testNativeRUMErrorPublishesOriginalNoticeRegardlessOfReplayConsent {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *dependencies = [self.rum valueForKey:@"rumDependencies"];
    dependencies.writer = writer;
    [self.rum startViewWithName:@"error-view"];
    [self drainRUM];
    NSDictionary *context = [self linkedContext];

    FTModuleManager *modules = FTModuleManager.sharedInstance;
    FTReplayAuthorizationState *state = self.contextStorage.authorizationState;
    FTReplayAuthorization original = state.authorization;
    long long timestamp = [NSDate.date ft_nanosecondTimeStamp];
    [modules addMessageReceiver:writer];
    @try {
        [state setAuthorization:FTReplayAuthorizationGranted];
        [self.rum addErrorWithType:@"test" stateStr:@"run" message:@"Allowed error" stack:@"stack"
                         property:nil time:timestamp];
        [self drainRUM];
        XCTAssertNotNil(writer.lastError);
        XCTAssertEqual(writer.lastError.time, timestamp);
        XCTAssertEqualObjects(writer.lastError.tags[FT_KEY_VIEW_ID], context[FT_KEY_VIEW_ID]);
        NSDictionary *notice = writer.notices.lastObject;
        XCTAssertEqualObjects(notice, (@{@"error_date": @(timestamp), @"error_crash": @NO}));
        XCTAssertEqualObjects(writer.lastError.tags[FT_RUM_KEY_SESSION_ID], context[FT_RUM_KEY_SESSION_ID]);

        [state setAuthorization:FTReplayAuthorizationNotGranted];
        [self.rum addErrorWithType:@"test" stateStr:@"run" message:@"Denied Replay error" stack:@"stack"
                         property:nil time:timestamp + 1];
        [self drainRUM];
        XCTAssertEqual(writer.lastError.time, timestamp + 1);
        XCTAssertEqualObjects(writer.lastError.tags[FT_KEY_VIEW_ID], context[FT_KEY_VIEW_ID]);
        XCTAssertEqualObjects(writer.notices, (@[@{@"error_date": @(timestamp), @"error_crash": @NO},
                                                 @{@"error_date": @(timestamp + 1), @"error_crash": @NO}]));
    } @finally {
        [modules removeMessageReceiver:writer];
        [state setAuthorization:original];
    }
}

- (void)testNativeTouchMonitoringTracksSamplingAndOwnerHandoffs {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    [self makeReplay];
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.coordinator setExternalRecorderActive:YES forOwner:@"first"];
    [self.scheduler.queue drain];
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNormal);
    XCTAssertFalse(input.isMonitoringTouches);
    XCTAssertFalse(self.scheduler.running);

    [self.coordinator setExternalRecorderActive:YES forOwner:@"second"];
    [self.coordinator setExternalRecorderActive:NO forOwner:@"first"];
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    [self.coordinator setExternalRecorderActive:NO forOwner:@"second"];
    [self.scheduler.queue drain];
    XCTAssertTrue(input.isMonitoringTouches);
    XCTAssertTrue(self.scheduler.running);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 1u);

    FTReplayTestTouchEvent *event = [FTReplayTestTouchEvent new];
    event.keyWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 120, 120)];
    [input setValue:event forKey:@"windowObserver"];
    event.finger = [FTReplayTestTouch new];
    event.finger.target = [[UIView alloc] initWithFrame:event.keyWindow.bounds];
    [event.keyWindow addSubview:event.finger.target];
    event.finger.step = UITouchPhaseBegan;
    NSMutableArray *buffer = [input valueForKey:@"touches"];
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual(buffer.count, 1u);
    [self.coordinator setExternalRecorderActive:YES forOwner:@"first"];
    XCTAssertFalse(input.collectionAllowed());
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    XCTAssertEqual(buffer.count, 0u);
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual(buffer.count, 0u);

    [self.coordinator setExternalRecorderActive:NO forOwner:@"first"];
    [self.scheduler.queue drain];
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual(buffer.count, 1u);
    // A short claim can begin and end before the main queue catches up.
    [self.coordinator setExternalRecorderActive:YES forOwner:@"brief"];
    [self.coordinator setExternalRecorderActive:NO forOwner:@"brief"];
    XCTAssertFalse(input.collectionAllowed());
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 0u);
    [self.scheduler.queue drain];
    XCTAssertTrue(input.isMonitoringTouches);
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 3u);
    XCTAssertEqual(buffer.count, 0u);

    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    [self.coordinator setSampleState:FTRecordingSampleStateNone];
    [self.coordinator evaluateRecordingConditions];
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    XCTAssertFalse(self.scheduler.running);
    XCTAssertEqual(buffer.count, 0u);
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual(buffer.count, 0u);
    [self.coordinator setSampleState:FTRecordingSampleStateError];
    [self.coordinator evaluateRecordingConditions];
    [self.scheduler.queue drain];
    XCTAssertTrue(input.isMonitoringTouches);
    XCTAssertTrue(self.scheduler.running);
    [self.feature shutDown];
    XCTAssertFalse(input.collectionAllowed());
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    XCTAssertFalse(self.scheduler.running);
}

- (void)testDelayedShutdownCannotDetachTheNewTouchReceiver {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    FTRecordingCoordinator *old = self.coordinator;
    FTReplayTestScheduler *oldScheduler = self.scheduler;
    FTSessionReplayTouches *oldInput = [old valueForKey:@"touches"];
    XCTAssertTrue(oldInput.isMonitoringTouches);
    [old setExternalRecorderActive:YES forOwner:@"old"];
    [self.feature shutDown];
    XCTAssertTrue(old.invalidated);
    XCTAssertFalse(oldInput.collectionAllowed());

    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    FTSessionReplayTouches *current = [self.coordinator valueForKey:@"touches"];
    XCTAssertTrue(current.isMonitoringTouches);
    [old setExternalRecorderActive:NO forOwner:@"old"];
    [old startRecording];
    [oldScheduler.queue drain];
    XCTAssertFalse(oldScheduler.running);
    XCTAssertFalse(oldInput.isMonitoringTouches);
    XCTAssertTrue(current.isMonitoringTouches);
    XCTAssertTrue(self.scheduler.running);
}

- (FTSessionReplayTouches *)startTouchMonitoringWithEvent:(FTReplayTestTouchEvent *)event {
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    [input setValue:event forKey:@"windowObserver"];
    XCTAssertTrue(input.isMonitoringTouches);
    return input;
}

- (FTReplayTestTouchEvent *)beginVisibleTouchWithContext:(FTSRContext *)context {
    [self.rum startViewWithName:@"touch-view"];
    [self drainRUM];
    FTReplayTestTouchEvent *event = [FTReplayTestTouchEvent new];
    event.keyWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 120, 120)];
    event.finger = [FTReplayTestTouch new];
    event.finger.target = [[UIView alloc] initWithFrame:event.keyWindow.bounds];
    [event.keyWindow addSubview:event.finger.target];
    event.finger.target.sessionReplayPrivacyOverrides.touchPrivacy = FTTouchPrivacyLevelOverrideShow;
    FTSessionReplayTouches *input = [self startTouchMonitoringWithEvent:event];
    event.finger.step = UITouchPhaseBegan;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual([input takeTouchSnapshotWithContext:context].touches.count, 1u);
    return event;
}

- (void)pauseAndResumeTouch:(FTReplayTestTouch *)finger withPrivacy:(FTTouchPrivacyLevelOverride)privacy {
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    [self.feature stopRecording];
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    finger.target.sessionReplayPrivacyOverrides.touchPrivacy = privacy;
    [self.feature startRecording];
    [self.scheduler.queue drain];
    XCTAssertTrue(input.isMonitoringTouches);
}

- (void)testResumedTouchUsesCurrentPrivacyForMoveAndUp {
    FTSRContext *context = [FTSRContext new];
    context.touchPrivacy = FTTouchPrivacyLevelHide;
    FTReplayTestTouchEvent *event = [self beginVisibleTouchWithContext:context];
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    [self pauseAndResumeTouch:event.finger withPrivacy:FTTouchPrivacyLevelOverrideHide];
    event.finger.step = UITouchPhaseMoved;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    event.finger.step = UITouchPhaseEnded;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual([input takeTouchSnapshotWithContext:context].touches.count, 0u);
}

- (void)testVisibleTouchKeepsItsIdentifierAcrossPrivacyChangesOnResume {
    FTSRContext *context = [FTSRContext new];
    context.touchPrivacy = FTTouchPrivacyLevelHide;
    FTReplayTestTouchEvent *event = [self beginVisibleTouchWithContext:context];
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    event.finger.step = UITouchPhaseMoved;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    FTTouchCircle *before = [input takeTouchSnapshotWithContext:context].touches.firstObject;
    XCTAssertNotNil(before);

    [self pauseAndResumeTouch:event.finger withPrivacy:FTTouchPrivacyLevelOverrideHide];
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertNil([input takeTouchSnapshotWithContext:context]);

    [self pauseAndResumeTouch:event.finger withPrivacy:FTTouchPrivacyLevelOverrideShow];
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    event.finger.step = UITouchPhaseEnded;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    FTTouchSnapshot *after = [input takeTouchSnapshotWithContext:context];
    XCTAssertEqual(after.touches.count, 2u);
    XCTAssertEqual(after.touches.firstObject.phase, TouchMoved);
    XCTAssertEqual(after.touches.lastObject.phase, TouchUp);
    XCTAssertEqual(after.touches.firstObject.identifier, before.identifier);
    XCTAssertEqual(after.touches.lastObject.identifier, before.identifier);
}

- (void)testTouchEndingAfterExternalHandoffFallsBackToGlobalPrivacy {
    FTSRContext *context = [FTSRContext new];
    context.touchPrivacy = FTTouchPrivacyLevelHide;
    FTReplayTestTouchEvent *event = [self beginVisibleTouchWithContext:context];
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    [self.coordinator setExternalRecorderActive:YES forOwner:@"engine"];
    event.finger.target.sessionReplayPrivacyOverrides.touchPrivacy = FTTouchPrivacyLevelOverrideNone;
    [self.coordinator setExternalRecorderActive:NO forOwner:@"engine"];
    [self.scheduler.queue drain];
    XCTAssertTrue(input.isMonitoringTouches);
    event.finger.step = UITouchPhaseEnded;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual([input takeTouchSnapshotWithContext:context].touches.count, 0u);
}

- (void)testNewRecorderResolvesPrivacyForAnExistingTouch {
    FTSRContext *context = [FTSRContext new];
    context.touchPrivacy = FTTouchPrivacyLevelShow;
    FTReplayTestTouchEvent *event = [self beginVisibleTouchWithContext:context];
    [self.feature shutDown];
    [self.scheduler.queue drain];
    event.finger.target.sessionReplayPrivacyOverrides.touchPrivacy = FTTouchPrivacyLevelOverrideHide;
    FTSessionReplayTouches *input = [self startTouchMonitoringWithEvent:event];
    event.finger.step = UITouchPhaseCancelled;
    [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
    XCTAssertEqual([input takeTouchSnapshotWithContext:context].touches.count, 0u);
}

- (void)testManualPauseKeepsLocalTouchPrivacyWhenOnlyMoveOrUpIsObserved {
    [self.rum startViewWithName:@"touch-view"];
    [self drainRUM];
    FTReplayTestTouchEvent *event = [FTReplayTestTouchEvent new];
    event.keyWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 120, 120)];
    FTSessionReplayTouches *input = [self startTouchMonitoringWithEvent:event];
    FTSRContext *context = [FTSRContext new];
    context.touchPrivacy = FTTouchPrivacyLevelShow;
    for (NSNumber *hidden in @[@YES, @NO]) {
        UIView *parent = [[UIView alloc] initWithFrame:event.keyWindow.bounds];
        if (hidden.boolValue) parent.sessionReplayPrivacyOverrides.touchPrivacy = FTTouchPrivacyLevelOverrideHide;
        [event.keyWindow addSubview:parent];
        UIView *child = [[UIView alloc] initWithFrame:parent.bounds];
        [parent addSubview:child];
        for (NSNumber *move in @[@NO, @YES]) {
            event.finger = [FTReplayTestTouch new];
            event.finger.target = child;
            [self.coordinator stopRecording];
            [self.scheduler.queue drain];
            XCTAssertFalse(input.isMonitoringTouches);
            event.finger.step = UITouchPhaseBegan;
            [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
            XCTAssertNil([input takeTouchSnapshotWithContext:context]);
            [self.coordinator startRecording];
            [self.scheduler.queue drain];
            XCTAssertTrue(input.isMonitoringTouches);
            if (move.boolValue) {
                event.finger.step = UITouchPhaseMoved;
                [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
            }
            event.finger.step = UITouchPhaseEnded;
            [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
            FTTouchSnapshot *snapshot = [input takeTouchSnapshotWithContext:context];
            XCTAssertEqual(snapshot.touches.count, hidden.boolValue ? 0u : (move.boolValue ? 2u : 1u));
            if (!hidden.boolValue) XCTAssertEqual(snapshot.touches.lastObject.phase, TouchUp);
        }
        [parent removeFromSuperview];
    }
}

- (void)testReplayDenialKeepsRUMAndNativeCaptureActive {
    [self.rum startViewWithName:@"first"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    FTReplayAuthorizationState *consent = self.contextStorage.authorizationState;
    @try {
        [consent setAuthorization:FTReplayAuthorizationNotGranted];
        [FTReplayControllerForFeature(self.feature) startRecording];
        [self.rum startViewWithName:@"while-denied"];
        [self drainRUM];
        [self.coordinator requestSnapshot];
        [self.scheduler.queue drain];
        XCTAssertTrue(self.scheduler.running);
        XCTAssertEqual(self.recorder.captures.count, 1u);
        XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNormal);
        XCTAssertEqual(consent.authorization, FTReplayAuthorizationNotGranted);
        NSDictionary *linked = [self linkedContext];
        XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_NAME], @"while-denied");
        XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID], linked[FT_KEY_VIEW_ID]);
        [consent setAuthorization:FTReplayAuthorizationGranted];
        [self.scheduler.queue drain];
        XCTAssertEqual(self.recorder.captures.count, 1u);
        XCTAssertEqual(self.recorder.fullSnapshotRequests, 0u);
        XCTAssertTrue(self.scheduler.running);
        XCTAssertEqualObjects(self.recorder.captures.lastObject.viewID, linked[FT_KEY_VIEW_ID]);
    } @finally {
        [consent setAuthorization:FTReplayAuthorizationGranted];
    }
}
#endif

- (void)testPublicReplayShutdownPreservesRUMAndAllowsRestart {
    FTRumSessionReplay *replay = [FTRumSessionReplay new];
    [replay shutDown];
    [self.rum startViewWithName:@"before"];
    [self drainRUM];
    NSDictionary *before = [self coreContext];
    XCTAssertEqualObjects(before[FT_APP_ID], @"app-A");
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    [replay startWithSessionReplayConfig:config];
    FTSessionReplayFeature *first = [replay valueForKey:@"features"][@"session-replay"];
    FTRecordingCoordinator *original = [first valueForKey:@"recordingCoordinator"];
    XCTAssertNotNil(original);
    [replay shutDown];
    [replay shutDown];
    XCTAssertTrue(original.invalidated);
    XCTAssertEqual([[replay valueForKey:@"features"] count], 0u);
    XCTAssertEqual([[replay valueForKey:@"stores"] count], 0u);
    [self.rum startViewWithName:@"after"];
    [self drainRUM];
    NSDictionary *after = [self coreContext];
    XCTAssertEqualObjects(after[FT_APP_ID], @"app-A");
    XCTAssertEqualObjects(after[FT_RUM_KEY_SESSION_ID], before[FT_RUM_KEY_SESSION_ID]);
    XCTAssertEqualObjects(after[FT_KEY_VIEW_NAME], @"after");
    [replay startWithSessionReplayConfig:config];
    FTSessionReplayFeature *second = [replay valueForKey:@"features"][@"session-replay"];
    FTRecordingCoordinator *current = [second valueForKey:@"recordingCoordinator"];
    XCTAssertNotNil(current);
    XCTAssertNotEqual(current, original);
    XCTAssertFalse(current.invalidated);
    XCTAssertEqual([[replay valueForKey:@"stores"] count], 2u);
    [replay shutDown];
    XCTAssertTrue(current.invalidated);
}

- (void)testDelayedReplayCapturesExistingViewWithoutAnotherRUMEvent {
    [self.rum startViewWithName:@"existing" property:@{@"team":@"ios"}];
    [self drainRUM]; // No receiver exists when the original View notification is delivered.
    NSDictionary *expected = [self linkedContext];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    FTSRContext *capture = self.recorder.captures.firstObject;
    XCTAssertEqualObjects(capture.applicationID, @"app-A");
    XCTAssertEqualObjects(capture.sessionID, expected[FT_RUM_KEY_SESSION_ID]);
    XCTAssertEqualObjects(capture.viewID, expected[FT_KEY_VIEW_ID]);
    XCTAssertEqualObjects(capture.viewPath, @"existing");
    XCTAssertEqualObjects(capture.bindInfo[@"team"], @"ios");
}
- (void)testStoppedViewWithPendingResourceCannotBeRecordedAndNewViewResumes {
    [self.rum startViewWithName:@"old"];
    [self.rum startResourceWithKey:@"pending"];
    [self.rum stopView];
    [self drainRUM];
    FTRUMSessionHandler *session = [self.rum valueForKey:@"sessionHandler"];
    NSArray *retainedViews = [session valueForKey:@"viewHandlers"];
    XCTAssertEqual(retainedViews.count, 1); // Pending Resource keeps the stopped handler alive.
    XCTAssertFalse([[retainedViews.lastObject valueForKey:@"isActiveView"] boolValue]);
    XCTAssertEqualObjects([self linkedContext], [session.context getGlobalSessionTags]);
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 0);
    XCTAssertNil(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID]);
    [self.rum startViewWithName:@"new"];
    [self drainRUM];
    NSDictionary *expected = [self linkedContext];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewID, expected[FT_KEY_VIEW_ID]);
}

- (void)testNoViewHasSessionOnlyAndBeginsOnFirstRealView {
    NSDictionary *session = [self linkedContext];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_APP_ID], @"app-A");
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID], session[FT_RUM_KEY_SESSION_ID]);
    XCTAssertNil(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID]);
    XCTAssertEqual(self.recorder.captures.count, 0);
    [self.rum startViewWithName:@"first"];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewPath, @"first");
}
- (void)testRepeatedNativeStartDoesNotReloadContextOrResampleSession {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    NSDictionary *expected = [self linkedContext];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];

    FTRumSessionReplay *replay = FTReplayControllerForFeature(self.feature);
    [replay stopRecording];
    [self.scheduler.queue drain];
    [self.coordinator setSampleState:FTRecordingSampleStateError];
    // A new read from Core would replace this otherwise unchanged context.
    NSMutableDictionary *localContext = [self.coordinator.currentRUMContext mutableCopy];
    localContext[FT_KEY_VIEW_NAME] = @"local-context";
    [self.coordinator setValue:[localContext copy] forKey:@"currentRUMContext"];
    [replay startRecording];
    [replay startRecording];
    [self drainRUM];
    [self.scheduler.queue drain];

    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateError);
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID], expected[FT_KEY_VIEW_ID]);
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_NAME], @"local-context");
    XCTAssertEqual(self.recorder.fullSnapshotRequests, 1u);
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1u);
}
- (void)testMissingBindingsAndStoppedViewClearPreviouslyLinkedFields {
    [self.rum startViewWithName:@"first" property:@{@"team":@"ios"}];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqualObjects(self.recorder.captures.lastObject.bindInfo[@"team"], @"ios");
    [self.rum startViewWithName:@"second"];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertNil(self.recorder.captures.lastObject.bindInfo[@"team"]);
    [self.rum startResourceWithKey:@"keep-second-alive"];
    [self.rum stopView];
    [self drainRUM];
    [self.scheduler.queue drain];
    XCTAssertNil(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID]);
    XCTAssertNil(self.coordinator.currentRUMContext[FT_KEY_VIEW_NAME]);
    XCTAssertNil(self.coordinator.currentRUMContext[FT_KEY_ACTION_ID]);
    XCTAssertNil(self.coordinator.currentRUMContext[FT_LINK_RUM_KEYS]);
    XCTAssertNil([self.coordinator valueForKey:@"bindInfo"]);
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 2);
}
- (void)testDelayedRequestAndSchedulerPreserveNewerViewOrdering {
    [self.rum startViewWithName:@"A"];
    [self drainRUM];
    [self makeReplay];
    dispatch_queue_t rumQueue = [self.rum valueForKey:@"rumQueue"];
    dispatch_suspend(rumQueue);
    [self.feature loadInitialRUMContext];
    [[FTModuleManager sharedInstance] syncProcess]; // Core read sees A before the queued View B is processed.
    [self.rum startViewWithName:@"B"];
    dispatch_resume(rumQueue);
    [self drainRUM];
    NSDictionary *expected = [self linkedContext];
    // Both A's cached context and B's live update are pending on the scheduler.
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewPath, @"B");
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewID, expected[FT_KEY_VIEW_ID]);
}
- (void)testShutdownBeforeDelayedCoreReadCannotReviveReplay {
    [self.rum startViewWithName:@"old"];
    [self drainRUM];
    [self makeReplay];
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [[FTModuleManager sharedInstance] postMessageWithKey:@"test-only" messageBlock:^NSDictionary *{
        dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
        return nil;
    }];
    [self.feature loadInitialRUMContext];
    [self.feature shutDown];
    dispatch_semaphore_signal(gate);
    [[FTModuleManager sharedInstance] syncProcess];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertTrue(self.coordinator.invalidated);
    XCTAssertNil(self.coordinator.currentRUMContext);
    XCTAssertEqual(self.recorder.captures.count, 0);
}
- (void)testShutdownBeforeDelayedSchedulerDeliveryCannotReviveReplay {
    [self.rum startViewWithName:@"old"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM]; // Context already handed to scheduler, shutdown must still reject it.
    [self.feature shutDown];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertNil(self.coordinator.currentRUMContext);
    XCTAssertEqual(self.recorder.captures.count, 0);
}
- (void)testMissingSourceClearsContextWhileNativeRecordingIsStopped {
    [self.rum startViewWithName:@"old"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    XCTAssertNotNil(self.coordinator.currentRUMContext[FT_KEY_VIEW_ID]);
    [FTReplayControllerForFeature(self.feature) stopRecording];
    [self.rum shutDown];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqualObjects(self.coordinator.currentRUMContext, @{});
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNone);
    XCTAssertEqual(self.recorder.captures.count, 0);
}
- (void)testRebuildWithRetainedOldRUMAndDelayedCallbacksUsesNewApplicationAndSession {
    [self.rum startViewWithName:@"old"];
    [self drainRUM];
    FTRUMManager *oldRUM = self.rum;
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM]; // Old context is pending in old scheduler.
    FTRecordingCoordinator *oldCoordinator = self.coordinator;
    FTReplayTestScheduler *oldScheduler = self.scheduler;
    [self.feature shutDown];
    [oldRUM shutDown];
    self.rum = [self newRUM:@"app-B"];
    [self drainRUM];
    NSDictionary *newSession = [self linkedContext];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    // A stale caller still retaining old RUM must not publish after replacement.
    [oldRUM startViewWithName:@"late-old"];
    [oldRUM syncProcess];
    [oldRUM shutDown]; // Must not unregister the new instance.
    [self drainRUM];
    [oldScheduler.queue drain];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertNil(oldCoordinator.currentRUMContext);
    XCTAssertEqual(self.recorder.captures.count, 0);
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_APP_ID], @"app-B");
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID], newSession[FT_RUM_KEY_SESSION_ID]);
    [self.rum startViewWithName:@"fresh"];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.applicationID, @"app-B");
    XCTAssertEqualObjects(self.recorder.captures.firstObject.sessionID, newSession[FT_RUM_KEY_SESSION_ID]);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.viewPath, @"fresh");
}
- (void)testReplacedSourceDropsSnapshotAlreadyQueuedOnMessageBus {
    [self.rum startViewWithName:@"old"];
    [self drainRUM];
    FTRUMManager *oldRUM = self.rum;
    self.rum = [self newRUM:@"app-B"];
    [self drainRUM];
    NSDictionary *expected = [self coreContext];
    [self makeReplay];
    FTModuleManager *modules = [FTModuleManager sharedInstance];
    [modules syncProcess];
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [modules postMessageWithKey:@"test-only" messageBlock:^NSDictionary *{
        dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
        return nil;
    }];
    [oldRUM startViewWithName:@"late-old"];
    [oldRUM syncProcess]; // A stale source publication is now queued behind the gate.
    dispatch_semaphore_signal(gate);
    [modules syncProcess];
    [self.scheduler.queue drain];
    XCTAssertNil(self.coordinator.currentRUMContext);
    [oldRUM shutDown];
    XCTAssertEqualObjects([self coreContext], expected);
    XCTAssertEqualObjects(expected[FT_APP_ID], @"app-B");
}
- (void)testGlobalRUMShutdownClearsCoreContextEvenWithRetainedManager {
    [self.rum startViewWithName:@"old"];
    [self drainRUM];
    XCTAssertEqualObjects([self coreContext][FT_KEY_VIEW_NAME], @"old");
    FTGlobalRumManager *global = [FTGlobalRumManager sharedInstance];
    global.rumManager = self.rum;
    [global shutDown];
    XCTAssertEqualObjects([self coreContext], @{});
}
- (void)testSamplingAndExternalOwnershipStillGateCaptures {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    [self.coordinator setSampleState:FTRecordingSampleStateNone];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 0);
    [self.coordinator setSampleState:FTRecordingSampleStateNormal];
    [self.coordinator setExternalRecorderActive:YES forOwner:@"test-engine"];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 0);
    [self.coordinator setExternalRecorderActive:NO forOwner:@"test-engine"];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
}

- (void)testStartupIncludesErrorSamplingStateFromCurrentSession {
    [self.rum startViewWithName:@"error-session"];
    [self drainRUM];
    dispatch_sync([self.rum valueForKey:@"rumQueue"], ^{
        FTRUMSessionHandler *session = [self.rum valueForKey:@"sessionHandler"];
        session.context.sessionState.sampled_for_error_session = YES;
    });
    [self.rum startAction:@"context-update" actionType:@"custom" property:nil];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_RUM_KEY_SAMPLED_FOR_ERROR_SESSION], @YES);
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateError);
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
}

- (void)testLateResourceKeepsOriginalViewsReplayActivityAndCount {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    deps.writer = writer;
    [self makeReplay];
    void (^settle)(void) = ^{
        [self drainRUM];
        [self.scheduler.queue drain];
        [self drainRUM];
    };
    [self.rum startViewWithName:@"original"];
    settle();
    NSString *original = self.coordinator.currentRUMContext[FT_KEY_VIEW_ID];
    [self.feature setExternalRecordCountForViewID:original count:3];
    [self.rum startResourceWithKey:@"pending"];
    settle();
    [self.rum startViewWithName:@"replacement"];
    settle();
    NSString *replacement = self.coordinator.currentRUMContext[FT_KEY_VIEW_ID];
    XCTAssertNotEqualObjects(original, replacement);
    [self.feature setExternalRecordCountForViewID:replacement count:7];
    settle();
    FTRUMWriteData *closed = writer.views[@"original"];
    XCTAssertEqualObjects(closed.fields[FT_SESSION_REPLAY_STATS][FT_RECORDS_COUNT], @3);
    NSURL *url = [NSURL URLWithString:@"https://example.invalid/late"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:nil];
    FTResourceContentModel *content = [[FTResourceContentModel alloc] initWithRequest:[NSURLRequest requestWithURL:url]
                                                                            response:response data:nil error:nil];
    [self.rum stopResourceWithKey:@"pending"];
    [self.rum addResourceWithKey:@"pending" metrics:nil content:content];
    settle();
    FTRUMWriteData *updated = writer.views[@"original"];
    XCTAssertNotEqual(updated, closed);
    XCTAssertEqualObjects(updated.tags[FT_KEY_VIEW_ID], original);
    XCTAssertEqualObjects(updated.fields[FT_KEY_IS_ACTIVE], @NO);
    XCTAssertEqualObjects(updated.fields[FT_SESSION_HAS_REPLAY], @YES);
    XCTAssertEqualObjects(updated.fields[FT_SESSION_REPLAY_STATS][FT_RECORDS_COUNT], @3);
    [self.rum stopView];
    settle();
    XCTAssertEqualObjects(writer.views[@"replacement"].fields[FT_SESSION_REPLAY_STATS][FT_RECORDS_COUNT], @7);
}

- (void)testGrantOnUnsampledViewCannotPublishRecordingActivity {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [self.rum valueForKey:@"rumDependencies"];
    deps.writer = writer;
    FTReplayAuthorizationState *state = self.contextStorage.authorizationState;
    FTReplayAuthorization original = state.authorization;
    @try {
        [state setAuthorization:FTReplayAuthorizationNotGranted];
        FTSessionReplayConfig *config = [FTSessionReplayConfig new];
        config.sessionReplaySamplingRate = 0;
        config.sessionReplayOnErrorSamplingRate = 0;
        [self makeReplayWithConfig:config];
        [self.rum startViewWithName:@"unsampled"];
        [self drainRUM];
        [self.scheduler.queue drain];
        [state setAuthorization:FTReplayAuthorizationGranted];
        [self drainRUM];
        [self.scheduler.queue drain];
        self.scheduler.capture();
        XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNone);
        XCTAssertEqual(self.recorder.captures.count, 0u);
        XCTAssertFalse(deps.sessionHasReplay.boolValue);
        [self.rum stopView];
        [self drainRUM];
        FTRUMWriteData *final = writer.views[@"unsampled"];
        XCTAssertEqualObjects(final.fields[FT_KEY_IS_ACTIVE], @NO);
        XCTAssertFalse([final.fields[FT_SESSION_HAS_REPLAY] boolValue]);
        XCTAssertNil(final.fields[FT_SESSION_REPLAY_STATS]);
    } @finally {
        [state setAuthorization:original];
    }
}

- (void)testStartupWithZeroSamplingCannotCaptureExistingView {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 0;
    [self makeReplayWithConfig:config];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    XCTAssertEqual(self.coordinator.sampleState, FTRecordingSampleStateNone);
    XCTAssertEqualObjects(self.coordinator.currentRUMContext[FT_KEY_VIEW_NAME], @"existing");
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 0);
}
- (void)testBindingsAreOwnedBeforeCrossingQueues {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    NSMutableArray *values = [NSMutableArray arrayWithObject:@"before"];
    NSMutableDictionary *binding = [@{@"team":values} mutableCopy];
    NSMutableDictionary *published = [[self coreContext] mutableCopy];
    published[FT_LINK_RUM_KEYS] = binding;
    [[FTModuleManager sharedInstance] postRUMContext:published source:self.rum];
    [[FTModuleManager sharedInstance] syncProcess];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [values addObject:@"after"];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    XCTAssertEqualObjects(self.recorder.captures.firstObject.bindInfo[@"team"], @[@"before"]);
}

- (void)testBindingSnapshotPreservesNumericTypes {
    [self.rum startViewWithName:@"existing"];
    [self drainRUM];
    NSMutableDictionary *published = [[self coreContext] mutableCopy];
    published[FT_LINK_RUM_KEYS] = @{@"team":@1.25};
    [[FTModuleManager sharedInstance] postRUMContext:published source:self.rum];
    [[FTModuleManager sharedInstance] syncProcess];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    self.scheduler.capture();
    XCTAssertEqual(self.recorder.captures.count, 1);
    id value = self.recorder.captures.firstObject.bindInfo[@"team"];
    XCTAssertTrue([value isKindOfClass:NSNumber.class]);
    XCTAssertEqualObjects(value, @1.25);
}

- (void)testStartRecordingReadsCoreMemoryWhileRUMQueueIsBlocked {
    [self.rum startViewWithName:@"already-published"];
    [self drainRUM];
    NSDictionary *expected = [self linkedContext];
    [self makeReplay];
    dispatch_queue_t rumQueue = [self.rum valueForKey:@"rumQueue"];
    dispatch_suspend(rumQueue);
    @try {
        [self.feature loadInitialRUMContext];
        [[FTModuleManager sharedInstance] syncProcess];
        [self.scheduler.queue drain];
        self.scheduler.capture();
        XCTAssertEqual(self.recorder.captures.count, 1);
        XCTAssertEqualObjects(self.recorder.captures.firstObject.applicationID, @"app-A");
        XCTAssertEqualObjects(self.recorder.captures.firstObject.sessionID, expected[FT_RUM_KEY_SESSION_ID]);
        XCTAssertEqualObjects(self.recorder.captures.firstObject.viewID, expected[FT_KEY_VIEW_ID]);
    } @finally {
        dispatch_resume(rumQueue);
    }
}

- (void)testCoreContextCallbackIsAsynchronousWithoutRUMProvider {
    FTModuleManager *modules = [FTModuleManager new];
    [modules registerRUMContextSource:self]; // Plain identity object, not a RUM provider.
    NSDictionary *expected = @{FT_APP_ID:@"app-unit", FT_RUM_KEY_SESSION_ID:@"session-unit", FT_KEY_VIEW_ID:@"view-unit"};
    [modules postRUMContext:expected source:self];
    XCTestExpectation *read = [self expectationWithDescription:@"Core context callback"];
    [modules postMessageWithKey:@"test-only" messageBlock:^NSDictionary *{
        __block BOOL callerReturned = NO;
        [modules rumContextWithCompletion:^(NSDictionary *context) {
            XCTAssertTrue(callerReturned);
            XCTAssertEqualObjects(context, expected);
            [read fulfill];
        }];
        callerReturned = YES;
        return nil;
    }];
    [self waitForExpectations:@[read] timeout:2];
}
- (void)testCoreMemoryReadsAndUpdatesRemainFIFO {
    FTModuleManager *modules = [FTModuleManager new];
    [modules registerRUMContextSource:self];
    NSDictionary *first = @{FT_APP_ID:@"app-unit", FT_KEY_VIEW_ID:@"A"};
    NSDictionary *second = @{FT_APP_ID:@"app-unit", FT_KEY_VIEW_ID:@"B"};
    NSMutableArray *reads = [NSMutableArray new];
    [modules postRUMContext:first source:self];
    [modules rumContextWithCompletion:^(NSDictionary *context) { [reads addObject:context]; }];
    [modules postRUMContext:second source:self];
    [modules rumContextWithCompletion:^(NSDictionary *context) { [reads addObject:context]; }];
    [modules syncProcess];
    XCTAssertEqualObjects(reads, (@[first, second]));
}
- (void)testCoreSnapshotOwnsNestedValuesBeforeBusDelivery {
    FTModuleManager *modules = [FTModuleManager new];
    [modules registerRUMContextSource:self];
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [modules postMessageWithKey:@"test-only" messageBlock:^NSDictionary *{
        dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER);
        return nil;
    }];
    NSMutableString *name = [@"before" mutableCopy];
    NSMutableArray *values = [NSMutableArray arrayWithArray:@[@1.25, @YES, NSNull.null]];
    NSMutableDictionary *bindings = [@{@"name":name, @"values":values} mutableCopy];
    NSMutableDictionary *context = [@{FT_APP_ID:@"app-unit", FT_LINK_RUM_KEYS:bindings} mutableCopy];
    [modules postRUMContext:context source:self];
    [name setString:@"after"];
    [values addObject:@"after"];
    context[FT_APP_ID] = @"changed";
    dispatch_semaphore_signal(gate);
    NSDictionary *expected = @{FT_APP_ID:@"app-unit", FT_LINK_RUM_KEYS:@{@"name":@"before", @"values":@[@1.25, @YES, NSNull.null]}};
    XCTAssertEqualObjects([self contextFromModule:modules], expected);
}
- (void)testNewCoreSourceStartsEmptyAndRejectsOldPublications {
    FTModuleManager *modules = [FTModuleManager new];
    NSObject *replacement = [NSObject new];
    NSDictionary *first = @{FT_APP_ID:@"app-A", FT_KEY_VIEW_ID:@"old-view"};
    NSDictionary *second = @{FT_APP_ID:@"app-B", FT_KEY_VIEW_ID:@"new-view"};
    [modules registerRUMContextSource:self];
    [modules postRUMContext:first source:self];
    XCTAssertEqualObjects([self contextFromModule:modules], first);
    [modules registerRUMContextSource:replacement];
    XCTAssertEqualObjects([self contextFromModule:modules], @{});
    [modules postRUMContext:first source:self];
    XCTAssertEqualObjects([self contextFromModule:modules], @{});
    [modules postRUMContext:second source:replacement];
    [modules unregisterRUMContextSource:self]; // Late old shutdown cannot clear the new source.
    XCTAssertEqualObjects([self contextFromModule:modules], second);
    [modules unregisterRUMContextSource:replacement];
    XCTAssertEqualObjects([self contextFromModule:modules], @{});
}
@end

#import "FTWKWebViewHandler+Private.h"
#import "FTWKWebViewJavascriptBridge.h"

@interface FTReplayWebHandler : FTWKWebViewHandler
@property (nonatomic, strong) FTRUMManager *rum;
@property (nonatomic, assign) long long receivedAt;
@property (nonatomic, assign) long long webTime;
@end
@implementation FTReplayWebHandler
- (long long)replayErrorTimestamp { return self.receivedAt; }
- (void)dealRUMWebViewData:(NSString *)measurement tags:(NSDictionary *)tags fields:(NSDictionary *)fields tm:(long long)tm {
    self.webTime = tm;
    [self.rum addWebViewData:measurement tags:tags fields:fields tm:tm];
}
@end

@interface FTRumSessionReplay (FTReplayStartupTestSeam)
- (void)applyReplayAuthorization:(FTReplayAuthorization)authorization;
- (FTFeatureUpload *)makeUploadForFeature:(id<FTRemoteFeature>)feature storage:(FTFeatureStorage *)storage;
@end

@interface FTReplayStartupTestRuntime : FTRumSessionReplay
@property (nonatomic, assign) NSUInteger uploadCreations;
@property (nonatomic, copy) dispatch_block_t beforeActivation;
@property (nonatomic, copy) dispatch_block_t beforeFirstUpload;
@property (nonatomic, strong) id<FTSessionOnErrorDataHandler> errorHistory;
@end

@implementation FTReplayStartupTestRuntime
- (void)runFirstUploadCheckpoint {
    dispatch_block_t checkpoint = self.beforeFirstUpload;
    self.beforeFirstUpload = nil;
    if (checkpoint) checkpoint();
}
- (FTFeatureUpload *)makeUploadForFeature:(id<FTRemoteFeature>)feature storage:(FTFeatureStorage *)storage {
    [self runFirstUploadCheckpoint];
    self.uploadCreations++;
    return [super makeUploadForFeature:feature storage:storage];
}
- (id<FTSessionOnErrorDataHandler>)previousProcessErrorHandler {
    dispatch_block_t checkpoint = self.beforeActivation;
    self.beforeActivation = nil;
    if (checkpoint) checkpoint();
    return self.errorHistory;
}
@end

// Leave persisted markers untouched even if the restart is delayed by a regression.
@interface FTReplayOfflineTestRuntime : FTReplayStartupTestRuntime
@end

@implementation FTReplayOfflineTestRuntime
- (FTFeatureUpload *)makeUploadForFeature:(id<FTRemoteFeature>)feature storage:(FTFeatureStorage *)storage {
    [self runFirstUploadCheckpoint];
    return [[FTReplayTestCycleUploader alloc] initWithFeatureName:feature.name fileReader:storage.reader
        cacheWriter:storage.cacheWriter requestBuilder:feature.requestBuilder maxBatchesPerUpload:1
        performance:[FTPerformancePreset new] context:@{}];
}
@end

@interface FTReplayTestErrorHistory : NSObject<FTSessionOnErrorDataHandler>
@property (atomic, assign) long long persistedError;
@property (atomic, assign) long long fatalError;
@end

@implementation FTReplayTestErrorHistory
- (void)checkRUMSessionOnErrorDatasExpired {}
- (long long)getErrorTimeLineFromFileCache { return self.persistedError; }
- (long long)getLastProcessFatalErrorTime { return self.fatalError; }
@end

@interface FTReplayStorage (FTReplayStorageTestSeam)
- (FTFeatureStorage *)storageForFeature:(NSString *)name directories:(FTFeatureDirectories *)directories
                           performance:(FTPerformancePreset *)performance;
- (void)scheduleRevocationRetry:(dispatch_block_t)retry;
@end

@interface FTReplayFailingIndex : FTFeatureDataStore
@end
@implementation FTReplayFailingIndex
- (BOOL)clearAllDataOnFileQueue { return NO; }
@end

@interface FTCountingReplayStorage : FTReplayStorage
@property (nonatomic, assign) BOOL failIndexRemoval;
@property (nonatomic, assign) BOOL failResourceCreation;
@property (nonatomic, strong) FTFeatureStorage *preparedRecord;
@property (atomic, assign) NSUInteger storageCreations;
@property (atomic, assign) NSTimeInterval recoveryUptime;
@property (atomic, assign) NSUInteger revocationRetryCount;
@property (atomic, copy) dispatch_block_t revocationRetry;
@end

@implementation FTCountingReplayStorage
- (id<FTDataStore>)dataStoreForFeature:(NSString *)name {
    if (self.failIndexRemoval) return [FTReplayFailingIndex new];
    return [super dataStoreForFeature:name];
}
- (NSTimeInterval)previousErrorRecoveryUptime { return self.recoveryUptime; }
- (FTFeatureStorage *)storageForFeature:(NSString *)name directories:(FTFeatureDirectories *)directories
                           performance:(FTPerformancePreset *)performance {
    self.storageCreations++;
    if (self.failResourceCreation && [name isEqualToString:@"session-replay-resources"]) return nil;
    FTFeatureStorage *store = [super storageForFeature:name directories:directories performance:performance];
    if (self.failResourceCreation) self.preparedRecord = store;
    return store;
}
- (void)scheduleRevocationRetry:(dispatch_block_t)retry {
    self.revocationRetryCount++;
    self.revocationRetry = retry;
}
@end

// Record the concrete destination before delegating to the actual disk writer.
@interface FTReplayWriterProbe : FTFileWriter
@property (nonatomic, strong) FTFileWriter *target;
@property (nonatomic, copy) dispatch_block_t beforeAppend;
@property (nonatomic, copy) NSData *lastPayload;
@property (nonatomic, assign) NSUInteger selections;
@property (nonatomic, assign) NSUInteger appends;
@end

@implementation FTReplayWriterProbe
- (BOOL)appendData:(NSData *)data forceNewFile:(BOOL)force admission:(BOOL (^)(void))admission {
    self.lastPayload = data;
    self.selections++;
    if (self.beforeAppend) self.beforeAppend();
    BOOL appended = [self.target appendData:data forceNewFile:force admission:admission];
    if (appended) self.appends++;
    return appended;
}
@end

// Observe the real processor -> context -> writer path. The callback returns
// after the queued writer has submitted to the serial file queue.
@interface FTReplayObservedScope : FTFeatureScope
@property (nonatomic, copy) dispatch_block_t onProcessor;
@property (nonatomic, copy) dispatch_block_t onSelection;
@property (nonatomic, assign) NSUInteger processed;
@property (nonatomic, assign) NSUInteger selected;
@property (nonatomic, assign) NSUInteger submitted;
@end

@implementation FTReplayObservedScope
- (void)eventWriteContext:(FTFeatureWriteContext)block {
    self.processed++;
    if (self.onProcessor) self.onProcessor();
    [super eventWriteContext:^(FTFeatureContext *context, id<FTWriter> writer) {
        if (context.canWrite) {
            self.selected++;
            if (self.onSelection) self.onSelection();
        }
        block(context, writer);
        if (context.canWrite) self.submitted++;
    }];
}
@end

// The external bridge supplies encoded bytes. This gate precedes Native archive
// encoding and writer selection on the processor queue.
@interface FTReplayObservedImages : FTResourcesWriter
@property (nonatomic, copy) dispatch_block_t beforeEncoding;
@end

@implementation FTReplayObservedImages
- (void)writeAdmittedResource:(FTEnrichedResource *)resource admission:(BOOL (^)(void))admission
                  completion:(void (^)(BOOL))completion {
    self.beforeEncoding();
    [super writeAdmittedResource:resource admission:admission completion:completion];
}
@end

@interface FTReplayObservedFile : FTFile
@property (nonatomic, copy) dispatch_block_t insideAppend;
@end

@implementation FTReplayObservedFile
- (BOOL)appendWithResult:(NSData *)data {
    self.insideAppend();
    return [super appendWithResult:data];
}
@end

@interface FTReplayObservedOrchestrator : FTFilesOrchestrator
@property (nonatomic, strong) id<FTFilesOrchestratorType> target;
@property (nonatomic, copy) dispatch_block_t insideAppend;
@end

@implementation FTReplayObservedOrchestrator
- (id<FTWritableFile>)getWritableFile:(long long)size forceNewFile:(BOOL)force {
    FTFile *file = (FTFile *)[self.target getWritableFile:size forceNewFile:force];
    if (!file) return nil;
    FTReplayObservedFile *observed = [[FTReplayObservedFile alloc] initWithUrl:file.url];
    observed.insideAppend = self.insideAppend;
    return observed;
}
@end

@interface FTReplayDelayedDirectory : FTCoreDirectory
@property (nonatomic, copy) dispatch_block_t onPrepare;
@end

@implementation FTReplayDelayedDirectory
- (FTFeatureDirectories *)writableDirectoriesForFeatureName:(NSString *)name {
    if (self.onPrepare) self.onPrepare();
    return [super writableDirectoriesForFeatureName:name];
}
@end

@interface FTReplayStorageTests : XCTestCase
@property (nonatomic, strong) FTRumSessionReplay *replay;
@property (nonatomic, strong) FTDirectory *root;
@property (nonatomic, strong) FTFeatureDirectories *records;
@property (nonatomic, strong) FTFeatureDirectories *resources;
@property (nonatomic, strong) FTPerformancePreset *performance;
@property (nonatomic, strong) FTCountingReplayStorage *sharedStorage;
@property (nonatomic, strong) FTFeatureStorage *storage;
@property (nonatomic, strong) FTFeatureStorage *resourceStorage;
@property (nonatomic, strong) dispatch_queue_t files;
@end

@implementation FTReplayStorageTests
- (void)setUp {
    [super setUp];
    self.replay = [FTReplayStartupTestRuntime new];
    self.root = [[FTDirectory alloc] initWithSubdirectoryPath:NSUUID.UUID.UUIDString];
    FTCoreDirectory *core = [[FTCoreDirectory alloc] initWithDirectory:self.root];
    self.performance = [FTPerformancePreset new];
    [self installProcessStorage:core];
    [self setStorageAuthorization:FTReplayAuthorizationPending];
    [self drainFiles];
    self.records = [core featureDirectoriesForFeatureName:@"session-replay"];
    self.resources = [core featureDirectoriesForFeatureName:@"session-replay-resources"];
}

// A new process owns a fresh storage queue over the same directories.
- (void)installProcessStorage:(FTCoreDirectory *)core {
    [self.replay setValue:core forKey:@"coreDirectory"];
    self.sharedStorage = [[FTCountingReplayStorage alloc] initWithDirectory:core performance:self.performance];
    [self.replay setValue:self.sharedStorage forKey:@"replayStorage"];
    self.files = [self.sharedStorage valueForKey:@"filesQueue"];
    self.storage = [self.sharedStorage storageForFeature:@"session-replay" performance:self.performance];
    self.resourceStorage = [self.sharedStorage storageForFeature:@"session-replay-resources" performance:self.performance];
}
- (void)tearDown {
    [self.replay shutDown];
    [self.replay clearAllSessionReplayData];
    [self drainFiles];
    [self drainMainQueue];
    [NSFileManager.defaultManager removeItemAtURL:self.root.url error:nil];
    [super tearDown];
}
- (void)drainFiles { dispatch_sync(self.files, ^{}); }

// Storage-only tests drive the file queue without creating a public Replay instance.
- (void)setStorageAuthorization:(FTReplayAuthorization)authorization {
    [self.sharedStorage applyAuthorization:authorization registeredStorages:@{}];
}

- (void)startWithConsent:(FTReplayAuthorization)consent {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.initialAuthorization = consent;
    [self.replay startWithSessionReplayConfig:config];
}

- (void)runRevocationRetry {
    dispatch_sync(self.files, ^{
        dispatch_block_t retry = self.sharedStorage.revocationRetry;
        self.sharedStorage.revocationRetry = nil;
        XCTAssertNotNil(retry);
        if (retry) retry();
    });
}

- (void)drainMainQueue {
    XCTestExpectation *drained = [[XCTestExpectation alloc] initWithDescription:@"Replay main queue drained"];
    dispatch_async(dispatch_get_main_queue(), ^{ [drained fulfill]; });
    XCTAssertEqual([XCTWaiter waitForExpectations:@[drained] timeout:2], XCTWaiterResultCompleted);
}

- (void)testWebViewReplayWritesFollowFileQueueConsentOrder {
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    NSObject *rumSource = [NSObject new];
    [modules registerRUMContextSource:rumSource];
    @try {
        [modules postRUMContext:@{FT_APP_ID: @"web-app", FT_RUM_KEY_SESSION_ID: @"web-session",
                                  FT_KEY_VIEW_ID: @"native-view"} source:rumSource];
        FTSessionReplayConfig *config = [FTSessionReplayConfig new];
        config.startRecordingImmediately = NO;
        [self.replay startWithSessionReplayConfig:config];
        NSDictionary *stores = [self.replay valueForKey:@"stores"];
        FTFeatureUpload *upload = [stores[@"session-replay"] valueForKey:@"upload"];
        [upload cancel];
        FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
        XCTAssertNotNil(feature);
        if (!feature) return;
        dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
        [modules syncProcess];
        [self drainFiles];
        [self drainMainQueue];

        FTWKWebViewHandler *handler = [FTWKWebViewHandler new];
        [handler startWithEnableTraceWebView:YES rumDelegate:(id)self];
        FTBindInfo *info = [FTBindInfo new];
        void (^enqueueWebRecord)(NSString *, id) = ^(NSString *viewID, id timestamp) {
            [handler processWebViewBridgeEvent:@{
                @"name": @"session_replay", @"view": @{@"id": viewID},
                @"data": @{@"type": @2, @"timestamp": timestamp}
            } slotId:17 bindInfo:info];
            [modules syncProcess];
            dispatch_sync(processors, ^{});
        };

        dispatch_suspend(self.files);
        @try {
            enqueueWebRecord(@"denied-view", @1000);
            [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
            XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationNotGranted);
            enqueueWebRecord(@"granted-view", @1250);
        } @finally {
            dispatch_resume(self.files);
        }
        [self drainFiles];

        NSArray<FTFile *> *granted = self.records.granted.files;
        XCTAssertEqual(self.records.pending.files.count, 0u);
        XCTAssertEqual(self.records.errorSampled.files.count, 0u);
        XCTAssertEqual(granted.count, 1u);
        if (granted.count != 1) return;
        FTFile *file = granted.firstObject;
        XCTAssertTrue([file.url.lastPathComponent hasPrefix:@"w_"]);
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
        NSArray<FTTLV *> *entries = reader.all;
        XCTAssertEqual(entries.count, 1u);
        NSData *payload = entries.firstObject.value;
        XCTAssertNotNil(payload);
        if (!payload) return;
        NSDictionary *record = [NSJSONSerialization JSONObjectWithData:payload options:0 error:nil];
        XCTAssertEqualObjects(record[@"viewID"], @"granted-view");
        XCTAssertEqualObjects(record[@"applicationID"], @"web-app");
        XCTAssertEqualObjects(record[@"sessionID"], @"web-session");
        XCTAssertEqualObjects(record[@"records"], (@[@{@"type": @2, @"timestamp": @1250, @"slotId": @"17"}]));

        // Browser timestamps use Unix milliseconds. Keep an old event in the producer
        // until after both file deletion and the native clear completion.
        NSNumber *oldTimestamp = @([NSDate ft_currentMillisecondTimeStamp] - 1000);
        // The Core received this event before deletion, but the Replay processor is held.
        dispatch_suspend(processors);
        @try {
            [handler processWebViewBridgeEvent:@{@"name":@"session_replay", @"view":@{@"id":@"old-view"},
                @"data":@{@"type":@2, @"timestamp":@1500}} slotId:17 bindInfo:info];
            [modules syncProcess];
            [self clearRuntime:self.replay expecting:YES];
        } @finally {
            dispatch_resume(processors);
        }
        dispatch_sync(processors, ^{});
        [self drainFiles];
        XCTAssertEqual([self payloads:self.records.granted].count, 0u);
        enqueueWebRecord(@"late-browser-view", oldTimestamp);
        enqueueWebRecord(@"undated-browser-view", NSNull.null);
        [self drainFiles];
        XCTAssertEqual([self payloads:self.records.granted].count, 0u);

        NSNumber *freshTimestamp = @([NSDate ft_currentMillisecondTimeStamp]);
        enqueueWebRecord(@"fresh-view", freshTimestamp);
        [self drainFiles];
        NSArray<NSData *> *fresh = [self payloads:self.records.granted];
        XCTAssertEqual(fresh.count, 1u);
        if (fresh.count == 1) {
            NSDictionary *saved = [NSJSONSerialization JSONObjectWithData:fresh.firstObject options:0 error:nil];
            XCTAssertEqualObjects(saved[@"viewID"], @"fresh-view");
            XCTAssertEqualObjects(saved[@"records"][0][@"timestamp"], freshTimestamp);
        }
    } @finally {
        [modules unregisterRUMContextSource:rumSource];
    }
}

- (void)stagePayload:(NSData *)payload inDirectory:(FTDirectory *)directory epochMillis:(long long)timestamp {
    NSTimeInterval fileTime = [NSDate dateWithTimeIntervalSince1970:timestamp / 1000.0].timeIntervalSinceReferenceDate;
    NSString *name = [NSString stringWithFormat:@"%.0f-%@", fileTime * 1000, NSUUID.UUID.UUIDString];
    NSData *encoded = [[[FTTLV alloc] initWithType:1 value:payload] serialize:FT_MAX_DATA_LENGTH];
    dispatch_sync(self.files, ^{
        XCTAssertTrue([encoded writeToURL:[directory.url URLByAppendingPathComponent:name] atomically:YES]);
    });
}

- (void)testEmptySegmentGroupDoesNotBlockNextFileInSameUploadCycle {
    [self verifyNextFileUploadsAfterPayload:[self segment:@"S" timestamps:@[]]];
}

- (void)testMalformedSegmentFileDoesNotBlockNextFileInSameUploadCycle {
    [self verifyNextFileUploadsAfterPayload:FTReplayUploadPayload(@{@"sessionID": NSNull.null})];
}

- (void)verifyNextFileUploadsAfterPayload:(NSData *)payload {
    long long now = [NSDate.date ft_nanosecondTimeStamp] / NSEC_PER_MSEC;
    [self stagePayload:payload inDirectory:self.records.granted epochMillis:now - 120000];
    NSString *firstFile = self.records.granted.files.firstObject.name;
    [self stagePayload:[self segment:@"S" timestamps:@[@1000]] inDirectory:self.records.granted epochMillis:now - 60000];

    id<FTReader> reader = self.storage.reader;
    NSArray<id<FTReadableFile>> *files = [reader readFiles:10];
    XCTAssertEqual(files.count, 2u);
    XCTAssertEqualObjects(files.firstObject.name, firstFile);
    FTReplaySegmentUploaderTestDouble *uploader = [[FTReplaySegmentUploaderTestDouble alloc]
        initWithFeatureName:@"session-replay" fileReader:reader cacheWriter:self.storage.cacheWriter
        requestBuilder:[FTSegmentRequest new] maxBatchesPerUpload:10 performance:self.performance context:@{}];
    uploader.sentGroups = [NSMutableArray array];
    uploader.cycleFinished = [self expectationWithDescription:@"First upload cycle finished"];
    [uploader uploadFile:files parameters:@{}];
    [self waitForExpectationsWithTimeout:2 handler:nil];

    XCTAssertEqualObjects(uploader.sentGroups, (@[@[@"app", @"S", @"view-A", @1000, @1000, @1]]));
    XCTAssertEqual(self.records.granted.files.count, 0u);
    [uploader cancel];
}

- (void)testStartupRestoresPersistedAndDelayedFatalErrorsBeforeExpiringCache {
    [self verifyStartupErrorRecoveryWithConsent:FTReplayAuthorizationPending];
}

- (void)testDeniedStartupPreservesAuthorizedPersistedAndDelayedFatalMatches {
    [self verifyStartupErrorRecoveryWithConsent:FTReplayAuthorizationNotGranted];
}

- (void)verifyStartupErrorRecoveryWithConsent:(FTReplayAuthorization)consent {
    long long start = [[FTDateUtil processStartTimestamp] ft_nanosecondTimeStamp] / NSEC_PER_MSEC;
    long long persisted = start - 180000;
    long long fatal = start - 90000;
    NSData *persistedPayload = [@"persisted RUM error" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *fatalPayload = [@"previous fatal error" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *unapproved = [@"unapproved history" dataUsingEncoding:NSUTF8StringEncoding];
    [self installProcessStorage:[[FTCoreDirectory alloc] initWithDirectory:self.root]];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        [self stagePayload:persistedPayload inDirectory:dirs.errorSampled epochMillis:persisted - 1000];
        [self stagePayload:fatalPayload inDirectory:dirs.errorSampled epochMillis:fatal - 1000];
        [self stagePayload:persistedPayload inDirectory:dirs.errorSampled epochMillis:fatal + 1000];
        [self stagePayload:unapproved inDirectory:dirs.pendingErrorSampled epochMillis:persisted - 1000];
        [self stagePayload:unapproved inDirectory:dirs.pendingErrorSampled epochMillis:fatal - 1000];
        [self stagePayload:unapproved inDirectory:dirs.pendingErrorSampled epochMillis:fatal + 1000];
    }
    FTReplayTestErrorHistory *history = [FTReplayTestErrorHistory new];
    history.persistedError = persisted * NSEC_PER_MSEC;
    history.fatalError = -1;
    ((FTReplayStartupTestRuntime *)self.replay).errorHistory = history;
    [self startWithConsent:consent];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay" storage:self.storage];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self payloads:dirs.granted], @[persistedPayload]);
        XCTAssertEqual(dirs.errorSampled.files.count, 2u);
        XCTAssertEqual(dirs.pending.files.count + dirs.pendingErrorSampled.files.count, 0u);
    }

    self.sharedStorage.recoveryUptime = 1;
    history.fatalError = fatal * NSEC_PER_MSEC;
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay" storage:self.storage];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 2u);
    XCTAssertEqual(self.records.errorSampled.files.count, 0u);

    self.sharedStorage.recoveryUptime = 4;
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay" storage:self.storage];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay-resources" storage:self.resourceStorage];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.pending.files.count + dirs.errorSampled.files.count, 0u);
        XCTAssertEqual(dirs.pendingErrorSampled.files.count, 0u);
        NSMutableArray<NSData *> *promoted = [NSMutableArray new];
        for (FTFile *file in dirs.granted.files) {
            FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
            NSData *payload = reader.all.firstObject.value;
            if (payload) [promoted addObject:payload];
        }
        XCTAssertEqual(promoted.count, 2u);
        XCTAssertEqualObjects([NSSet setWithArray:promoted], ([NSSet setWithArray:@[persistedPayload, fatalPayload]]));
    }
}

- (void)testStartupDeliversErrorWithoutPromotingBeforeSampling {
    FTReplayStartupTestRuntime *runtime = (FTReplayStartupTestRuntime *)self.replay;
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    // Keep the fixture within the error window even in a long-running test process.
    const long long timestamp = [NSDate.date ft_millisecondTimeStamp] + 1000;
    XCTAssertTrue(self.sharedStorage.authorizationState.collectionAllowed);
    [self stagePayload:[@"startup record" dataUsingEncoding:NSUTF8StringEncoding]
           inDirectory:self.records.errorSampled epochMillis:timestamp - 1000];
    dispatch_semaphore_t delivered = dispatch_semaphore_create(0);
    NSString *timeoutException = @"FTReplayStartupBusTimeout";
    runtime.beforeFirstUpload = ^{
        // Startup holds its lifecycle lock, and Replay has not selected a sample state yet.
        [modules postMessageWithKey:FTMessageKeyRumError message:[self errorAt:timestamp]];
        [modules rumContextWithCompletion:^(NSDictionary *context) {
            dispatch_semaphore_signal(delivered);
        }];
        if (dispatch_semaphore_wait(delivered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC))) {
            // Unwind startup on failure so the bus can resume and other tests can run.
            @throw [NSException exceptionWithName:timeoutException reason:nil userInfo:nil];
        }
    };

    @try {
        [runtime startWithSessionReplayConfig:[FTSessionReplayConfig new]];
        XCTAssertNotNil([runtime valueForKey:@"sessionReplayFeature"]);
        [self drainFiles];
        XCTAssertEqual(self.records.errorSampled.files.count, 1u);
        XCTAssertEqual(self.records.pending.files.count, 0u);
        XCTAssertEqual(self.records.granted.files.count, 0u);
    } @catch (NSException *exception) {
        if (![exception.name isEqualToString:timeoutException]) @throw;
        XCTFail(@"The RUM error blocked Core's message queue while Replay was starting.");
    } @finally {
        [modules syncProcess];
        [runtime shutDown];
    }
}

- (FTRecordingCoordinator *)startErrorSampledReplay {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
    [self.replay startWithSessionReplayConfig:config];
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    FTRecordingCoordinator *coordinator = [self.replay valueForKeyPath:@"sessionReplayFeature.recordingCoordinator"];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"B", FT_KEY_VIEW_ID:@"view-B"}];
    [self drainMainQueue];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateError);
    [self drainFiles];
    return coordinator;
}

- (void)verifyLiveErrorAtDispatch:(FTRecordingSampleState)atDispatch
                  beforeFileWork:(FTRecordingSampleState)beforeFileWork
                   shouldPromote:(BOOL)promote {
    FTRecordingCoordinator *coordinator = [self startErrorSampledReplay];
    [self seedBothErrorCaches];
    [coordinator setSampleState:atDispatch];
    long long timestamp = llround(NSDate.date.timeIntervalSince1970 * 1000) + 1000;
    dispatch_suspend(self.files);
    @try {
        [FTModuleManager.sharedInstance postMessageWithKey:FTMessageKeyRumError message:[self errorAt:timestamp]];
        [FTModuleManager.sharedInstance syncProcess];
        [coordinator setSampleState:beforeFileWork];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.errorSampled], (promote ? @[] : @[@"A"]));
        XCTAssertEqualObjects([self markers:dirs.granted], (promote ? @[@"A"] : @[]));
        XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], (promote ? @[] : @[@"B"]));
        XCTAssertEqualObjects([self markers:dirs.pending], (promote ? @[@"B"] : @[]));
    }
}

- (void)testNormalSampleAtDispatchIgnoresErrorEvenWhenRearmed {
    [self verifyLiveErrorAtDispatch:FTRecordingSampleStateNormal beforeFileWork:FTRecordingSampleStateError shouldPromote:NO];
}

- (void)testNoSampleAtDispatchIgnoresErrorEvenWhenRearmed {
    [self verifyLiveErrorAtDispatch:FTRecordingSampleStateNone beforeFileWork:FTRecordingSampleStateError shouldPromote:NO];
}

- (void)testErrorSampleAtDispatchSurvivesSwitchToNormal {
    [self verifyLiveErrorAtDispatch:FTRecordingSampleStateError beforeFileWork:FTRecordingSampleStateNormal shouldPromote:YES];
}

- (void)testQueuedErrorFinishesAfterShutdownButStoppedNotificationIsNotReplayed {
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    long long timestamp = (long long)(NSDate.date.timeIntervalSince1970 * 1000) - 5000;
    [self startErrorSampledReplay];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
    @try {
        // The authorized controls survive the restart and expose a replayed notification.
        [self stagePayload:[@"first authorized" dataUsingEncoding:NSUTF8StringEncoding]
               inDirectory:self.records.errorSampled epochMillis:timestamp - 1000];
        [self stagePayload:[@"second authorized" dataUsingEncoding:NSUTF8StringEncoding]
               inDirectory:self.records.errorSampled epochMillis:timestamp + 1000];
        [self stagePayload:[@"before first error" dataUsingEncoding:NSUTF8StringEncoding]
               inDirectory:self.records.pendingErrorSampled epochMillis:timestamp - 1000];
        [self stagePayload:[@"between errors" dataUsingEncoding:NSUTF8StringEncoding]
               inDirectory:self.records.pendingErrorSampled epochMillis:timestamp + 1000];
        dispatch_suspend(self.files);
        @try {
            [modules postMessageWithKey:FTMessageKeyRumError message:[self errorAt:timestamp]];
            [modules syncProcess];
            [self.replay shutDown];
            [modules postMessageWithKey:FTMessageKeyRumError message:[self errorAt:(timestamp + 2000)]];
            [modules syncProcess];
        } @finally {
            dispatch_resume(self.files);
        }
        [self drainFiles];
        XCTAssertEqual(self.records.pending.files.count, 1u);
        XCTAssertEqual(self.records.pendingErrorSampled.files.count, 1u);

        XCTAssertEqual(self.records.granted.files.count, 1u);
        XCTAssertEqual(self.records.errorSampled.files.count, 1u);
        [self startErrorSampledReplay];
        XCTAssertEqual(self.records.pending.files.count + self.records.pendingErrorSampled.files.count, 0u);
        XCTAssertEqual(self.records.granted.files.count, 1u);
        XCTAssertEqual(self.records.errorSampled.files.count, 1u);
        [modules postMessageWithKey:FTMessageKeyRumError message:[self errorAt:(timestamp + 3000)]];
        [modules syncProcess];
        [self drainFiles];
        XCTAssertEqual(self.records.granted.files.count, 2u);
        XCTAssertEqual(self.records.errorSampled.files.count, 0u);
    } @finally {
        [self.replay shutDown];
        [modules syncProcess];
    }
}

- (NSArray<NSData *> *)payloads:(FTDirectory *)directory {
    NSMutableArray *result = [NSMutableArray new];
    for (FTFile *file in directory.files) {
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
        for (FTTLV *entry in reader.all) [result addObject:entry.value];
    }
    return result;
}

- (void)verifyGeneratedRecordsWithConsent:(FTReplayAuthorization)consent failFirst:(BOOL)failFirst {
    FTReplayTestRUMWriter *output = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [FTRUMDependencies new];
    deps.writer = output;
    deps.appId = @"native-fixture";
    deps.sampleRate = 100;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:deps];
    FTModuleManager *bus = FTModuleManager.sharedInstance;
    [self startWithConsent:consent];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    // Finish the initial context on its original scheduler before installing the controlled queue.
    [bus syncProcess];
    [self drainMainQueue];
    FTReplayTestScheduler *scheduler = [FTReplayTestScheduler new];
    [coordinator.scheduler stop];
    coordinator.scheduler = scheduler;
    NSDictionary *stores = [self.replay valueForKey:@"stores"];
    for (id store in stores.allValues) [[store valueForKey:@"upload"] cancel];
    dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
    void (^drain)(void) = ^{
        [rum syncProcess];
        [bus syncProcess];
        [scheduler.queue drain];
        dispatch_sync(processors, ^{});
        [self drainFiles];
        [bus syncProcess];
        [rum syncProcess];
    };
    @try {
        [rum startViewWithName:@"first"];
        drain();
        NSDictionary *context = coordinator.currentRUMContext;
        NSString *view = context[FT_KEY_VIEW_ID];
        XCTAssertTrue(scheduler.running);
        XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
        XCTAssertNotNil(view);
        if (!view) return;
        FTFeatureScope *scope = [feature valueForKey:@"recordScope"];
        FTReplayWriterProbe *probe = [self observe:scope.storage key:@"authorizedWriter"];
        FTFileWriter *destination = probe.target;
        if (failFirst) probe.target = nil;
        FTViewTreeSnapshot *frame = [FTViewTreeSnapshot new];
        FTSRContext *identity = [FTSRContext new];
        identity.applicationID = deps.appId;
        identity.sessionID = context[FT_RUM_KEY_SESSION_ID];
        identity.viewID = view;
        identity.date = [NSDate dateWithTimeIntervalSince1970:1];
        frame.context = identity;
        frame.date = identity.date;
        frame.viewportSize = CGSizeMake(300, 600);
        frame.nodes = @[];
        FTSnapshotProcessor *processor = coordinator.recorder.snapshotProcessor;
        [processor process:frame touchSnapshot:nil];
        FTResourcesWriter *images = [[FTResourcesWriter alloc] initWithFeatureScope:[feature valueForKey:@"resourceScope"]];
        [images write:@[[self resourceForApp:deps.appId]]];
        drain();
        BOOL granted = consent == FTReplayAuthorizationGranted;
        BOOL pending = consent == FTReplayAuthorizationPending;
        XCTAssertEqual(probe.selections, granted ? 1u : 0u);
        XCTAssertEqual(probe.appends, granted && !failFirst ? 1u : 0u);
        XCTAssertEqual([self payloads:self.records.granted].count, granted && !failFirst ? 1u : 0u);
        XCTAssertEqual([self payloads:self.resources.granted].count, granted ? 1u : 0u);
        XCTAssertEqual([self payloads:self.records.pending].count, pending ? 1u : 0u);
        XCTAssertEqual([self payloads:self.resources.pending].count, pending ? 1u : 0u);
        XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], @3);
        XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
        if (!granted) {
            XCTAssertEqual([self.storage.reader readFiles:10].count, 0u);
            XCTAssertEqual([self.resourceStorage.reader readFiles:10].count, 0u);
        }
        if (failFirst) {
            XCTAssertTrue(scope.storage.nativeBaselineMissing);
            probe.target = destination;
            [[processor valueForKey:@"recordWriter"] write:probe.lastPayload forceNewFile:YES];
            drain();
            XCTAssertEqual(probe.appends, 1u);
            XCTAssertFalse(scope.storage.nativeBaselineMissing);
            XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], @3);
        }
        if (granted || pending) {
            NSArray *rows = [self payloads:pending ? self.records.pending : self.records.granted];
            XCTAssertEqual(rows.count, 1u);
            if (!rows.count) return;
            NSDictionary *segment = [NSJSONSerialization JSONObjectWithData:rows.firstObject options:0 error:nil];
            XCTAssertEqualObjects([segment[@"records"] valueForKey:@"type"], (@[@4, @6, @10]));
            XCTAssertEqualObjects(segment[@"applicationID"], deps.appId);
            XCTAssertEqualObjects(segment[@"sessionID"], identity.sessionID);
            XCTAssertEqualObjects(segment[@"viewID"], view);
        }
        if (failFirst) {
            [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
            [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
            [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
            [self clearRuntime:self.replay expecting:YES];
            drain();
            XCTAssertEqualObjects(coordinator.currentRUMContext[FT_KEY_VIEW_ID], view);
            XCTAssertTrue(scheduler.running);
            XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
            XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], @3);
            FTTouchCircle *touch = [FTTouchCircle new];
            touch.phase = TouchMoved;
            touch.timestamp = 2000;
            touch.captureTime = FTDateUtil.systemUptime;
            frame.captureTime = touch.captureTime;
            [processor process:frame touchSnapshot:[[FTTouchSnapshot alloc] initWithTouches:@[touch]]];
            drain();
            NSArray *rows = [self payloads:self.records.granted];
            NSArray<FTSegmentJSON *> *groups = [[FTSegmentRequest new] mergedSegmentsFromEvents:rows];
            XCTAssertEqual(groups.firstObject.recordsCount, 4u);
        }
        NSNumber *expected = failFirst ? @4 : @3;
        XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], expected);
        [rum stopView];
        drain();
        FTRUMWriteData *final = output.views[@"first"];
        XCTAssertEqualObjects(final.tags[FT_APP_ID], deps.appId);
        XCTAssertEqualObjects(final.tags[FT_RUM_KEY_SESSION_ID], identity.sessionID);
        XCTAssertEqualObjects(final.tags[FT_KEY_VIEW_ID], view);
        XCTAssertEqualObjects(final.fields[FT_KEY_IS_ACTIVE], @NO);
        XCTAssertEqualObjects(final.fields[FT_SESSION_HAS_REPLAY], @YES);
        XCTAssertEqualObjects(final.fields[FT_SESSION_REPLAY_STATS][FT_RECORDS_COUNT], expected);
        [rum startViewWithName:@"next"];
        drain();
        NSString *next = coordinator.currentRUMContext[FT_KEY_VIEW_ID];
        XCTAssertNotEqualObjects(next, view);
        XCTAssertNil(deps.sessionReplayStats[next]);
    } @finally {
        [self.replay shutDown];
        [scheduler.queue drain];
        [rum shutDown];
        [bus syncProcess];
    }
}

- (void)testNativeGrantedViewCountsGeneratedRecords {
    [self verifyGeneratedRecordsWithConsent:FTReplayAuthorizationGranted failFirst:NO];
}
- (void)testNativePendingViewCountsGeneratedRecords {
    [self verifyGeneratedRecordsWithConsent:FTReplayAuthorizationPending failFirst:NO];
}
- (void)testNativeDeniedViewCountsGeneratedRecords {
    [self verifyGeneratedRecordsWithConsent:FTReplayAuthorizationNotGranted failFirst:NO];
}
- (void)testViewCountSurvivesAppendFailureRetryAndClear {
    [self verifyGeneratedRecordsWithConsent:FTReplayAuthorizationGranted failFirst:YES];
}
- (void)testConsentChangesCannotResumeIneligibleNativeCapture {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    [coordinator.scheduler stop];
    FTReplayTestScheduler *scheduler = [FTReplayTestScheduler new];
    coordinator.scheduler = scheduler;
    FTReplayContextRecorder *recorder = [FTReplayContextRecorder new];
    coordinator.recorder = recorder;
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-A"}];
    [scheduler.queue drain];
    XCTAssertTrue(scheduler.running);
    void (^verifyStopped)(void) = ^{
        [scheduler.queue drain];
        NSUInteger fullRequests = recorder.fullSnapshotRequests;
        for (NSNumber *choice in @[@(FTReplayAuthorizationNotGranted),
                                    @(FTReplayAuthorizationPending), @(FTReplayAuthorizationGranted)]) {
            [self.replay applyReplayAuthorization:choice.integerValue];
            [self drainFiles];
            [self drainMainQueue];
            [scheduler.queue drain];
            scheduler.capture();
            XCTAssertFalse(scheduler.running);
            XCTAssertEqual(recorder.captures.count, 0u);
            XCTAssertEqual(recorder.fullSnapshotRequests, fullRequests);
        }
    };
    [self.replay stopRecording];
    verifyStopped();
    [coordinator setExternalRecorderActive:YES forOwner:@"engine"];
    [self.replay startRecording];
    verifyStopped();
    [coordinator setExternalRecorderActive:NO forOwner:@"engine"];
    [scheduler.queue drain];
    [coordinator setSampleState:FTRecordingSampleStateNone];
    [coordinator evaluateRecordingConditions];
    verifyStopped();
    [coordinator handleRUMContextMessage:@{}];
    verifyStopped();
    [self.replay shutDown];
    verifyStopped();
}

- (void)testStartupAndReuseKeepCapturingAcrossQueuedAndEffectiveDenial {
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    NSObject *source = [NSObject new];
    [modules registerRUMContextSource:source];
    [modules postRUMContext:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-A"} source:source];
    [self drainFiles];
    [modules syncProcess];
    [self drainMainQueue];
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    FTReplayContextRecorder *recorder = [FTReplayContextRecorder new];
    FTSessionReplayFeature *first = nil;
    for (NSUInteger pass = 0; pass < 2; pass++) {
        [recorder.captures removeAllObjects];
        dispatch_suspend(self.files);
        @try {
            if (pass) [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
            config.initialAuthorization = pass ? FTReplayAuthorizationGranted : FTReplayAuthorizationNotGranted;
            [self.replay startWithSessionReplayConfig:config];
            FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
            if (!pass) first = feature;
            XCTAssertEqual(feature, first);
            FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
            if (!pass) {
                [coordinator.scheduler stop];
                coordinator.scheduler = [FTReplayTestScheduler new];
                coordinator.recorder = recorder;
            }
            FTReplayTestScheduler *scheduler = (FTReplayTestScheduler *)coordinator.scheduler;
            [modules syncProcess];
            [self drainMainQueue];
            [scheduler.queue drain];
            XCTAssertEqualObjects(coordinator.currentRUMContext[FT_KEY_VIEW_ID], @"view-A");
            XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
            XCTAssertEqual(self.sharedStorage.authorizationState.authorization, pass ? FTReplayAuthorizationGranted : FTReplayAuthorizationPending);
            XCTAssertTrue(scheduler.running);
            XCTAssertTrue([coordinator.currentSamplingContext[@"sampled"] boolValue]);
            XCTAssertEqualObjects(self.replay.currentExternalRUMContext[FTSessionReplayRUMContextViewIDKey], @"view-A");
            scheduler.capture();
            XCTAssertEqual(recorder.captures.count, 1u);
        } @finally {
            dispatch_resume(self.files);
        }
        FTRecordingCoordinator *coordinator = [first valueForKey:@"recordingCoordinator"];
        FTReplayTestScheduler *scheduler = (FTReplayTestScheduler *)coordinator.scheduler;
        FTSessionReplayTouches *input = [coordinator valueForKey:@"touches"];
        for (NSNumber *choice in @[@(FTReplayAuthorizationNotGranted),
                                    @(FTReplayAuthorizationPending), @(FTReplayAuthorizationGranted)]) {
            if (choice.integerValue != FTReplayAuthorizationNotGranted) {
                [self.replay applyReplayAuthorization:choice.integerValue];
            }
            [self drainFiles];
            [self drainMainQueue];
            [scheduler.queue drain];
            XCTAssertEqual(self.sharedStorage.authorizationState.authorization, choice.integerValue);
            XCTAssertTrue(scheduler.running);
            XCTAssertTrue(input.collectionAllowed());
            XCTAssertTrue([coordinator.currentSamplingContext[@"sampled"] boolValue]);
            XCTAssertEqualObjects(self.replay.currentExternalRUMContext[FTSessionReplayRUMContextViewIDKey], @"view-A");
            XCTAssertEqual(recorder.fullSnapshotRequests, 0u);
            scheduler.capture();
        }
        XCTAssertEqual(recorder.captures.count, 4u);
        XCTAssertEqualObjects(recorder.captures.lastObject.viewID, @"view-A");
    }
    [modules unregisterRUMContextSource:source];
}

- (void)checkNativeBaselineAfterLosingFirstFrame:(FTReplayAuthorization)initial queued:(BOOL)queued {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.initialAuthorization = initial;
    config.startRecordingImmediately = NO;
    [self.replay startWithSessionReplayConfig:config];
    id store = [self.replay valueForKey:@"stores"][@"session-replay"];
    [[store valueForKey:@"upload"] cancel];
    [self drainFiles];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:[store valueForKey:@"storage"]
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    dispatch_queue_t processors = dispatch_queue_create("replay.test.frames", DISPATCH_QUEUE_SERIAL);
    FTRecordWriter *writer = [[FTRecordWriter alloc] initWithFeatureScope:scope];
    FTSnapshotProcessor *processor = [[FTSnapshotProcessor alloc] initWithQueue:processors recordWriter:writer
        resourceProcessor:[[FTResourceProcessor alloc] initWithQueue:processors
            resourceWriter:[[FTResourcesWriter alloc] initWithFeatureScope:scope]]];
    void (^capture)(NSInteger) = ^(NSInteger second) {
        FTSRContext *context = [FTSRContext new];
        context.applicationID = @"app";
        context.sessionID = @"A";
        context.viewID = @"view-A";
        context.date = [NSDate dateWithTimeIntervalSince1970:second];
        FTViewTreeSnapshot *frame = [FTViewTreeSnapshot new];
        frame.context = context;
        frame.date = context.date;
        frame.viewportSize = CGSizeMake(300, 600);
        frame.nodes = @[];
        FTTouchCircle *touch = [FTTouchCircle new];
        touch.phase = TouchMoved;
        touch.position = CGPointMake(second, 22);
        touch.timestamp = second * 1000;
        [processor process:frame touchSnapshot:[[FTTouchSnapshot alloc] initWithTouches:@[touch]]];
        dispatch_sync(processors, ^{});
    };
    if (queued) dispatch_suspend(self.files);
    @try {
        capture(1);
        if (!queued) {
            [self drainFiles];
            XCTAssertEqual([self payloads:self.records.pending].count, initial == FTReplayAuthorizationPending ? 1u : 0u);
            XCTAssertEqual([self payloads:self.records.granted].count, 0u);
        }
        if (initial == FTReplayAuthorizationPending) {
            [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
        }
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        if (!queued) {
            [self drainFiles];
            XCTAssertEqual([self payloads:self.records.granted].count + [self payloads:self.records.pending].count, 0u);
        }
        capture(2);
        capture(3);
    } @finally {
        if (queued) dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqual([self payloads:self.records.pending].count, 0u);
    NSArray *payloads = [self payloads:self.records.granted];
    XCTAssertEqual(payloads.count, 2u);
    if (payloads.count != 2) return;
    NSArray *first = [NSJSONSerialization JSONObjectWithData:payloads[0] options:0 error:nil][@"records"];
    NSArray *next = [NSJSONSerialization JSONObjectWithData:payloads[1] options:0 error:nil][@"records"];
    XCTAssertEqualObjects([first valueForKey:@"type"], (@[@4, @6, @10, @11]));
    XCTAssertEqualObjects([first valueForKey:@"timestamp"], (@[@2000, @2000, @2000, @2000]));
    XCTAssertEqualObjects(first.lastObject[@"data"][@"x"], @2);
    XCTAssertEqualObjects([next valueForKey:@"type"], (@[@11]));
    XCTAssertEqualObjects(next.lastObject[@"data"][@"x"], @3);
}

- (void)testStationaryFrameCanRestoreMissingBaselineOnlyOnce {
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.storage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    FTRecordWriter *writer = [[FTRecordWriter alloc] initWithFeatureScope:scope];
    dispatch_queue_t queue = dispatch_queue_create("replay.test.stationary", DISPATCH_QUEUE_SERIAL);
    FTSnapshotProcessor *processor = [[FTSnapshotProcessor alloc] initWithQueue:queue recordWriter:writer
        resourceProcessor:[[FTResourceProcessor alloc] initWithQueue:queue
            resourceWriter:[[FTResourcesWriter alloc] initWithFeatureScope:scope]]];
    void (^render)(NSInteger) = ^(NSInteger second) {
        FTSRContext *context = [FTSRContext new];
        context.applicationID = @"app";
        context.sessionID = @"A";
        context.viewID = @"view-A";
        context.date = [NSDate dateWithTimeIntervalSince1970:second];
        FTViewTreeSnapshot *frame = [FTViewTreeSnapshot new];
        frame.context = context;
        frame.date = context.date;
        frame.viewportSize = CGSizeMake(300, 600);
        frame.nodes = @[];
        [processor process:frame touchSnapshot:nil];
        dispatch_sync(queue, ^{});
    };
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    render(1);
    [self drainFiles];
    XCTAssertTrue(writer.nativeBaselineMissing);
    dispatch_suspend(self.files);
    @try {
        [self setStorageAuthorization:FTReplayAuthorizationGranted];
        render(2);
        render(3);
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertFalse(writer.nativeBaselineMissing);
    NSArray *payloads = [self payloads:self.records.granted];
    XCTAssertEqual(payloads.count, 1u);
    if (!payloads.count) return;
    NSArray *records = [NSJSONSerialization JSONObjectWithData:payloads.firstObject options:0 error:nil][@"records"];
    XCTAssertEqualObjects([records valueForKey:@"type"], (@[@4, @6, @10]));
    XCTAssertEqualObjects([records valueForKey:@"timestamp"], (@[@2000, @2000, @2000]));
}

- (void)testNativeBaselineAfterRejectedFrame {
    [self checkNativeBaselineAfterLosingFirstFrame:FTReplayAuthorizationNotGranted queued:NO];
}

- (void)testNativeBaselineAfterPendingDeletion {
    [self checkNativeBaselineAfterLosingFirstFrame:FTReplayAuthorizationPending queued:NO];
}

- (void)testNativeBaselineWithFramesQueuedAcrossRejection {
    [self checkNativeBaselineAfterLosingFirstFrame:FTReplayAuthorizationNotGranted queued:YES];
}

- (void)testNativeBaselineWithFramesQueuedAcrossPendingDeletion {
    [self checkNativeBaselineAfterLosingFirstFrame:FTReplayAuthorizationPending queued:YES];
}

- (FTReplayWriterProbe *)observe:(FTFeatureStorage *)store key:(NSString *)key {
    FTReplayWriterProbe *probe = [FTReplayWriterProbe new];
    probe.target = [store valueForKey:key];
    [store setValue:probe forKey:key];
    return probe;
}

- (void)verifyRecord:(BOOL)record image:(BOOL)image pending:(BOOL)pending retire:(BOOL)retire {
    [self verifyRecord:record image:image pending:pending retire:retire capturedDenied:NO];
}

- (void)verifyRecord:(BOOL)record image:(BOOL)image pending:(BOOL)pending retire:(BOOL)retire capturedDenied:(BOOL)denied {
    [self startWithConsent:denied ? FTReplayAuthorizationNotGranted : FTReplayAuthorizationGranted];
    [self drainFiles];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.storage
        sampleStateProvider:^FTRecordingSampleState{ return FTRecordingSampleStateNormal; }];
    FTFeatureScope *assets = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^FTRecordingSampleState{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *images = [[FTResourcesWriter alloc] initWithFeatureScope:assets];
    NSData *segment = [self segment:@"A" timestamps:@[@1000]];
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    __block id<FTWriter> proxy;
    [scope eventWriteContext:^(FTFeatureContext *context, id<FTWriter> writer) { proxy = writer; }];
    XCTAssertNotNil(proxy);
    XCTAssertFalse([proxy isKindOfClass:FTFileWriter.class]);
    FTReplayWriterProbe *grantedRecord = [self observe:self.storage key:@"authorizedWriter"];
    FTReplayWriterProbe *grantedImage = [self observe:self.resourceStorage key:@"authorizedWriter"];
    FTReplayWriterProbe *pendingRecord = [self observe:self.storage key:@"pendingWriter"];
    FTReplayWriterProbe *pendingImage = [self observe:self.resourceStorage key:@"pendingWriter"];
    dispatch_suspend(self.files);
    @try {
        if (!denied) [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
        if (!record && !retire) [proxy write:segment];
        if (!image && !retire) [images write:@[asset]];
        if (retire) {
            [self.storage invalidate];
            [self.resourceStorage invalidate];
            [self.replay shutDown];
            [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
        }
        [self.replay applyReplayAuthorization:pending ? FTReplayAuthorizationPending : FTReplayAuthorizationGranted];
        if (record || retire) [proxy write:segment];
        if (image || retire) [images write:@[asset]];
        XCTAssertEqual(grantedRecord.selections + grantedImage.selections + pendingRecord.selections + pendingImage.selections, 0u);
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    NSArray *probes = @[grantedRecord, grantedImage, pendingRecord, pendingImage];
    NSArray *counts = @[@(record && !pending), @(image && !pending), @(record && pending), @(image && pending)];
    [probes enumerateObjectsUsingBlock:^(FTReplayWriterProbe *probe, NSUInteger i, BOOL *stop) {
        XCTAssertEqualObjects(@(probe.selections), counts[i]);
        XCTAssertEqualObjects(@(probe.appends), counts[i]);
    }];
    XCTAssertEqualObjects([self payloads:self.records.pending], (pending && record ? @[segment] : @[]));
    XCTAssertEqualObjects([self payloads:self.records.granted], (!pending && record ? @[segment] : @[]));
    for (FTDirectory *directory in @[self.resources.pending, self.resources.granted]) {
        NSArray *entries = [self payloads:directory];
        XCTAssertEqual(entries.count, (NSUInteger)(image && (pending == (directory == self.resources.pending))));
        if (entries.count) {
            FTEnrichedResource *value = [[FTEnrichedResource alloc] initWithData:entries.firstObject];
            XCTAssertEqualObjects(value.identifier, asset.identifier);
            XCTAssertEqualObjects(value.data, asset.data);
        }
    }
    if (pending) {
        for (FTFeatureStorage *store in @[self.storage, self.resourceStorage]) {
            [store setIgnoreFilesAgeWhenReading:YES];
            XCTAssertEqual([store.reader readFiles:10].count, 0u);
        }
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        [self drainFiles];
        XCTAssertEqual([self.storage.reader readFiles:10].count, 1u);
        XCTAssertEqual([self.resourceStorage.reader readFiles:10].count, 1u);
    }
}
- (void)testCapturedDuringDenialRejected { [self verifyRecord:NO image:NO pending:NO retire:NO capturedDenied:YES]; }
- (void)testCapturedDuringDenialPending { [self verifyRecord:YES image:YES pending:YES retire:NO capturedDenied:YES]; }
- (void)testCapturedDuringDenialGranted { [self verifyRecord:YES image:YES pending:NO retire:NO capturedDenied:YES]; }
- (void)testCapturedDuringDenialOnlyRecord { [self verifyRecord:YES image:NO pending:NO retire:NO capturedDenied:YES]; }
- (void)testCapturedDuringDenialOnlyImage { [self verifyRecord:NO image:YES pending:NO retire:NO capturedDenied:YES]; }
- (void)testCapturedDuringDenialRetired { [self verifyRecord:NO image:NO pending:NO retire:YES capturedDenied:YES]; }
- (void)testDeniedPair { [self verifyRecord:NO image:NO pending:NO retire:NO]; }
- (void)testPendingPair { [self verifyRecord:YES image:YES pending:YES retire:NO]; }
- (void)testRegrantedPair { [self verifyRecord:YES image:YES pending:NO retire:NO]; }
- (void)testOnlyRecordRegranted { [self verifyRecord:YES image:NO pending:NO retire:NO]; }
- (void)testOnlyImageRegranted { [self verifyRecord:NO image:YES pending:NO retire:NO]; }
- (void)testRetiredPair { [self verifyRecord:NO image:NO pending:NO retire:YES]; }

- (FTDirectory *)pendingCache:(FTFeatureDirectories *)dirs {
    return [[FTDirectory alloc] initWithUrl:[dirs.granted.url URLByAppendingPathExtension:@"pending.cache"]];
}

- (void)writeErrorPair:(NSString *)marker {
    [[self.storage writerForSampleState:FTRecordingSampleStateError] write:[self segment:marker timestamps:@[@1234]]];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^FTRecordingSampleState{ return FTRecordingSampleStateError; }];
    FTEnrichedResource *image = [self resourceForApp:@"app"];
    image.identifier = marker;
    image.data = [marker dataUsingEncoding:NSUTF8StringEncoding];
    [[[FTResourcesWriter alloc] initWithFeatureScope:scope] write:@[image]];
    [self drainFiles];
}

- (NSArray<NSString *> *)markers:(FTDirectory *)directory {
    NSMutableArray *markers = [NSMutableArray new];
    for (NSData *payload in [self payloads:directory]) {
        if ([directory.url.lastPathComponent containsString:@"resources"]) {
            FTEnrichedResource *asset = [[FTEnrichedResource alloc] initWithData:payload];
            XCTAssertEqualObjects(asset.data, [asset.identifier dataUsingEncoding:NSUTF8StringEncoding]);
            [markers addObject:asset.identifier];
        } else {
            NSDictionary *segment = [NSJSONSerialization JSONObjectWithData:payload options:0 error:nil];
            XCTAssertEqualObjects(segment[@"viewID"], @"view-A");
            XCTAssertEqualObjects(segment[@"records"][0][@"timestamp"], @1234);
            [markers addObject:segment[@"sessionID"]];
        }
    }
    return [markers sortedArrayUsingSelector:@selector(compare:)];
}

- (void)seedBothErrorCaches {
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self writeErrorPair:@"A"];
    [self setStorageAuthorization:FTReplayAuthorizationPending];
    [self writeErrorPair:@"B"];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.errorSampled], (@[@"A"]));
        XCTAssertEqualObjects([self markers:[self pendingCache:dirs]], (@[@"B"]));
        XCTAssertEqual(dirs.granted.files.count + dirs.pending.files.count, 0u);
    }
}

- (void)testDenialQueuedBeforeErrorKeepsAuthorizedMatchAndRejectsNewWrites {
    [self startErrorSampledReplay];
    [self seedBothErrorCaches];
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    NSDictionary *error = [self errorAt:llround(NSDate.date.timeIntervalSince1970 * 1000) + 1000];
    dispatch_suspend(self.files);
    @try {
        [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
        [modules postMessageWithKey:FTMessageKeyRumError message:error];
        [modules syncProcess];
        XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationPending);
    } @finally {
        dispatch_resume(self.files);
    }
    [self writeErrorPair:@"C"];
    XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationNotGranted);
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.granted], @[@"A"]);
        XCTAssertEqual(dirs.errorSampled.files.count, 0u);
        XCTAssertEqual(dirs.pending.files.count + dirs.pendingErrorSampled.files.count, 0u);
    }
}

- (void)testDeniedMaintenanceStillExpiresAuthorizedErrorFiles {
    long long now = llround(NSDate.date.timeIntervalSince1970 * 1000);
    NSData *fresh = [@"fresh" dataUsingEncoding:NSUTF8StringEncoding];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        [self stagePayload:[@"expired" dataUsingEncoding:NSUTF8StringEncoding] inDirectory:dirs.errorSampled epochMillis:now - 120000];
        [self stagePayload:fresh inDirectory:dirs.errorSampled epochMillis:now - 1000];
    }
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay" storage:self.storage];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay-resources" storage:self.resourceStorage];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self payloads:dirs.errorSampled], @[fresh]);
        XCTAssertEqual(dirs.granted.files.count, 0u);
    }
}

- (void)testDenialPreservesOnlyAuthorizedErrorBatches {
    [self seedBothErrorCaches];
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self.sharedStorage enqueueError:[self errorAt:llround(NSDate.date.timeIntervalSince1970 * 1000) + 1000]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.granted], (@[@"A"]));
        XCTAssertEqual([self pendingCache:dirs].files.count + dirs.errorSampled.files.count, 0u);
    }
}

- (void)verifyPendingErrorWithGrantFirst:(BOOL)grantFirst {
    [self writeErrorPair:@"B"];
    NSDictionary *error = [self errorAt:llround(NSDate.date.timeIntervalSince1970 * 1000) + 1000];
    NSArray *streams = @[self.records, self.resources];
    NSMutableArray *dates = [NSMutableArray new];
    for (FTFeatureDirectories *dirs in streams) {
        FTDirectory *cache = [self pendingCache:dirs];
        XCTAssertEqualObjects([self markers:cache], (@[@"B"]));
        [dates addObject:cache.files.firstObject.fileCreationDate ?: NSNull.null];
    }
    if (grantFirst) [self setStorageAuthorization:FTReplayAuthorizationGranted];
    else [self.sharedStorage enqueueError:error];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in streams) {
        XCTAssertEqual(dirs.granted.files.count, 0u);
        FTDirectory *waiting = grantFirst ? dirs.errorSampled : dirs.pending;
        XCTAssertEqualObjects([self markers:waiting], (@[@"B"]));
        XCTAssertEqualObjects(waiting.files.firstObject.fileCreationDate, dates[[streams indexOfObject:dirs]]);
    }
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self.sharedStorage enqueueError:error];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in streams) {
        XCTAssertEqualObjects([self markers:dirs.granted], (@[@"B"]));
        XCTAssertEqual(dirs.pending.files.count + dirs.errorSampled.files.count + [self pendingCache:dirs].files.count, 0u);
    }
}
- (void)testGrantBeforeError { [self verifyPendingErrorWithGrantFirst:YES]; }
- (void)testErrorBeforeGrant { [self verifyPendingErrorWithGrantFirst:NO]; }

- (void)testNewProcessDiscardsOnlyPreviousPendingBeforeRegistration {
    long long now = llround(NSDate.date.timeIntervalSince1970 * 1000);
    NSData *approved = [@"approved" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *pending = [@"unapproved" dataUsingEncoding:NSUTF8StringEncoding];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        [self stagePayload:approved inDirectory:dirs.granted epochMillis:now];
        [self stagePayload:pending inDirectory:dirs.pending epochMillis:now];
        [self stagePayload:pending inDirectory:dirs.pendingErrorSampled epochMillis:now];
    }
    [self installProcessStorage:[[FTCoreDirectory alloc] initWithDirectory:self.root]];
    dispatch_suspend(self.files);
    @try {
        [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    } @finally {
        dispatch_resume(self.files);
    }
    [self.sharedStorage enqueueError:[self errorAt:now + 1000]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self payloads:dirs.granted], @[approved]);
        XCTAssertEqual(dirs.pending.files.count + dirs.pendingErrorSampled.files.count + dirs.errorSampled.files.count, 0u);
    }
}

- (void)testNewProcessIsolatesPendingUntilStartupDeletionSucceeds {
    long long now = llround(NSDate.date.timeIntervalSince1970 * 1000);
    NSData *old = [@"old" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *approved = [@"approved" dataUsingEncoding:NSUTF8StringEncoding];
    [self stagePayload:old inDirectory:self.records.pending epochMillis:now];
    [self stagePayload:old inDirectory:self.resources.pendingErrorSampled epochMillis:now];
    [self stagePayload:approved inDirectory:self.resources.errorSampled epochMillis:now];
    [self installProcessStorage:[[FTCoreDirectory alloc] initWithDirectory:self.root]];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pending];
    [self startWithConsent:FTReplayAuthorizationPending];
    [self drainFiles];
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 1u);
    XCTAssertEqual(self.resources.pendingErrorSampled.files.count, 0u);
    [self runRevocationRetry];
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 2u);
    [self restoreDirectory:self.records.pending from:saved];
    [self writeErrorPair:@"fresh"];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.pendingErrorSampled.files.count, 0u);
    }
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay" storage:self.storage];
    [self.sharedStorage enqueueError:[self errorAt:now + 1000]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 0u);
    XCTAssertEqualObjects([self payloads:self.resources.granted], @[approved]);
    [self runRevocationRetry];
    XCTAssertEqual(self.records.pending.files.count + self.records.granted.files.count, 0u);
    XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationGranted);
    [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
    [self writeErrorPair:@"fresh"];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.errorSampled], @[@"fresh"]);
    }
}

- (void)testLateStartupRetryCannotDeletePendingFilesAfterClear {
    [self installProcessStorage:[[FTCoreDirectory alloc] initWithDirectory:self.root]];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.resources.pendingErrorSampled];
    [self startWithConsent:FTReplayAuthorizationPending];
    [self drainFiles];
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 1u);
    [self restoreDirectory:self.resources.pendingErrorSampled from:saved];
    [self.replay clearAllSessionReplayData];
    [self writeErrorPair:@"after-clear"];
    [self runRevocationRetry];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], @[@"after-clear"]);
    }
}

- (void)testRestartDiscardsPendingAndKeepsAuthorizedErrorHistory {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self seedBothErrorCaches];
    long long now = llround(NSDate.date.timeIntervalSince1970 * 1000);
    FTEnrichedResource *image = [self resourceForApp:@"app"];
    image.identifier = @"pending";
    image.data = [@"pending" dataUsingEncoding:NSUTF8StringEncoding];
    [[self.storage writerForSampleState:FTRecordingSampleStateNormal] write:[self segment:@"pending" timestamps:@[@1234]]];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    [[[FTResourcesWriter alloc] initWithFeatureScope:scope] write:@[image]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.pending], (@[@"pending"]));
    }
    [self.replay shutDown];
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.errorSampled], (@[@"A"]));
        XCTAssertEqual(dirs.pending.files.count + dirs.pendingErrorSampled.files.count, 0u);
        XCTAssertEqual(dirs.granted.files.count, 0u);
    }
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self.sharedStorage enqueueError:[self errorAt:now + 1000]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.granted], (@[@"A"]));
        XCTAssertEqual(dirs.errorSampled.files.count, 0u);
    }
}

- (FTRecordingCoordinator *)startZeroRateReplayWithConfig:(FTSessionReplayConfig *)config
                                             cachedModel:(FTRemoteConfigModel *)model
                                      sessionDuringStart:(BOOL)sessionDuringStart {
    FTRemoteConfigManager *remote = FTRemoteConfigManager.sharedInstance;
    FTRemoteConfigModel *previous = remote.lastRemoteModel;
    [remote setLastRemoteModel:model];
    FTModuleManager *bus = FTModuleManager.sharedInstance;
    [bus registerRUMContextSource:self];
    __weak typeof(self) source = self;
    [self addTeardownBlock:^{
        [remote setLastRemoteModel:previous];
        [bus unregisterRUMContextSource:source];
    }];
    FTReplayOfflineTestRuntime *offline = [FTReplayOfflineTestRuntime new];
    if (sessionDuringStart) {
        offline.beforeFirstUpload = ^{
            [source publishReplaySession];
            [source drainMainQueue];
        };
    }
    self.replay = offline;
    [self.replay setValue:self.sharedStorage forKey:@"replayStorage"];
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 0;
    [self.replay startWithSessionReplayConfig:config];
    [bus syncProcess];
    [self drainMainQueue];
    FTRecordingCoordinator *coordinator = [self.replay valueForKeyPath:@"sessionReplayFeature.recordingCoordinator"];
    XCTAssertNotNil(coordinator);
    if (!coordinator) return nil;
    [coordinator.scheduler stop];
    FTReplayTestScheduler *scheduler = [FTReplayTestScheduler new];
    coordinator.scheduler = scheduler;
    FTRumSessionReplay *runtime = self.replay;
    [self addTeardownBlock:^{
        [runtime shutDown];
        [scheduler.queue drain];
    }];
    FTReplayFixtureWindowObserver *observer = [FTReplayFixtureWindowObserver new];
    CGRect frame = CGRectMake(0, 0, 320, 640);
#if TARGET_OS_IOS
    observer.rootView = [[UIWindow alloc] initWithFrame:frame];
    observer.rootView.backgroundColor = UIColor.blueColor;
#elif TARGET_OS_OSX
    observer.rootView = [[NSView alloc] initWithFrame:frame];
    observer.rootView.wantsLayer = YES;
    observer.rootView.layer.backgroundColor = NSColor.blueColor.CGColor;
#endif
    [coordinator.recorder setValue:observer forKey:@"windowObserver"];
    return coordinator;
}

- (void)publishReplayRates:(NSNumber *)normal error:(NSNumber *)error {
    FTRemoteConfigModel *model = [FTRemoteConfigModel new];
    model.sessionReplaySamplingRate = normal;
    model.sessionReplayOnErrorSamplingRate = error;
    [FTRemoteConfigManager.sharedInstance setLastRemoteModel:model];
    [FTModuleManager.sharedInstance postMessageWithKey:FTMessageKeySRSampleRateUpdate message:@{} sync:YES];
}

- (void)publishReplaySession {
    [FTModuleManager.sharedInstance postRUMContext:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"session",
                                                   FT_KEY_VIEW_ID:@"view"} source:self];
    [FTModuleManager.sharedInstance syncProcess];
}

- (void)verifyZeroRateReplayRecoveryForError:(BOOL)error {
    FTRecordingCoordinator *coordinator = [self startZeroRateReplayWithConfig:[FTSessionReplayConfig new]
                                                                    cachedModel:nil
                                                             sessionDuringStart:NO];
    if (!coordinator) return;
    FTReplayTestScheduler *scheduler = (id)coordinator.scheduler;
    FTSessionReplayTouches *touches = [coordinator valueForKey:@"touches"];
    dispatch_queue_t processors = [self.replay valueForKeyPath:@"sessionReplayFeature.processorsQueue"];
    [self publishReplaySession];
    [scheduler.queue drain];
    XCTAssertEqualObjects(coordinator.currentRUMContext[FT_KEY_VIEW_ID], @"view");
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNone);
    XCTAssertFalse(scheduler.running);
    XCTAssertFalse(touches.collectionAllowed());
    XCTAssertNil(self.replay.currentExternalRUMContext);
    [coordinator requestSnapshot];
    [scheduler.queue drain];
    dispatch_sync(processors, ^{});
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count + self.records.errorSampled.files.count, 0u);

    [self publishReplayRates:error ? @0 : @100 error:error ? @100 : @0];
    XCTAssertFalse(scheduler.running);
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, error ? FTRecordingSampleStateError : FTRecordingSampleStateNormal);
    XCTAssertTrue(scheduler.running);
    XCTAssertTrue(touches.collectionAllowed());
    XCTAssertEqualObjects(self.replay.currentExternalRUMContext[FTSessionReplayRUMContextViewIDKey], @"view");
    scheduler.capture();
    dispatch_sync(processors, ^{});
    [self drainFiles];
    NSArray *frames = [self payloads:error ? self.records.errorSampled : self.records.granted];
    XCTAssertEqual(frames.count, 1u);
    XCTAssertEqual([self payloads:error ? self.records.granted : self.records.errorSampled].count, 0u);
    if (frames.count) {
        NSDictionary *frame = [NSJSONSerialization JSONObjectWithData:frames.firstObject options:0 error:nil];
        XCTAssertEqualObjects(frame[@"applicationID"], @"app");
        XCTAssertEqualObjects(frame[@"sessionID"], @"session");
        XCTAssertEqualObjects(frame[@"viewID"], @"view");
        XCTAssertEqualObjects([frame[@"records"] valueForKey:@"type"], (@[@4, @6, @10]));
    }
    [self publishReplayRates:@0 error:@0];
    [scheduler.queue drain];
    XCTAssertFalse(scheduler.running);
    XCTAssertFalse(touches.collectionAllowed());
}

- (void)testZeroRatesRecoverNormalRecording { [self verifyZeroRateReplayRecoveryForError:NO]; }
- (void)testZeroRatesRecoverErrorRecording { [self verifyZeroRateReplayRecoveryForError:YES]; }

- (void)testZeroRatesUseCachedRemoteSampling {
    FTRemoteConfigModel *model = [FTRemoteConfigModel new];
    model.sessionReplaySamplingRate = @100;
    FTRecordingCoordinator *coordinator = [self startZeroRateReplayWithConfig:[FTSessionReplayConfig new]
                                                                    cachedModel:model
                                                             sessionDuringStart:NO];
    FTReplayTestScheduler *scheduler = (id)coordinator.scheduler;
    [self publishReplaySession];
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
    XCTAssertTrue(scheduler.running);
}

- (void)testZeroRatesRecoverUpdateDuringRegistration {
    FTRecordingCoordinator *coordinator = [self startZeroRateReplayWithConfig:[FTReplayStartupRaceConfig new]
                                                                    cachedModel:nil
                                                             sessionDuringStart:NO];
    FTReplayTestScheduler *scheduler = (id)coordinator.scheduler;
    [self publishReplaySession];
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateError);
    XCTAssertTrue(scheduler.running);
}

- (void)testFirstLiveSessionUsesRemoteRatesBeforeStorageIsReady {
    FTRemoteConfigModel *cached = [FTRemoteConfigModel new];
    cached.sessionReplaySamplingRate = @100;
    FTRecordingCoordinator *coordinator = [self startZeroRateReplayWithConfig:[FTReplayStartupRaceConfig new]
                                                                    cachedModel:cached
                                                             sessionDuringStart:YES];
    XCTAssertEqualObjects(coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID], @"session");
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateError);
}

- (void)testZeroRatesWaitForSessionAndRespectManualPause {
    FTRecordingCoordinator *coordinator = [self startZeroRateReplayWithConfig:[FTSessionReplayConfig new]
                                                                    cachedModel:nil
                                                             sessionDuringStart:NO];
    FTReplayTestScheduler *scheduler = (id)coordinator.scheduler;
    [self publishReplayRates:@100 error:@0];
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNone);
    XCTAssertFalse(scheduler.running);
    [self.replay stopRecording];
    [self publishReplaySession];
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
    XCTAssertFalse(scheduler.running);
    [self publishReplayRates:@0 error:@0];
    [scheduler.queue drain];
    [self publishReplayRates:@50 error:@0];
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNone);
    [self publishReplayRates:@100 error:@0];
    [scheduler.queue drain];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
    XCTAssertFalse(scheduler.running);
    [self.replay startRecording];
    [scheduler.queue drain];
    XCTAssertTrue(scheduler.running);
}

- (void)testConsentOutsideInstanceDoesNotCreateStorageOrChangeNextStartup {
    FTRumSessionReplay *runtime = [FTReplayOfflineTestRuntime new];
    [runtime setValue:[[FTCoreDirectory alloc] initWithDirectory:self.root] forKey:@"coreDirectory"];
    [runtime applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    XCTAssertNil([runtime valueForKey:@"replayStorage"]);
    [runtime applyReplayAuthorization:FTReplayAuthorizationPending];
    XCTAssertNil([runtime valueForKey:@"replayStorage"]);
    [runtime startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [runtime shutDown];
    [runtime applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    [runtime startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    FTSessionReplayFeature *feature = [runtime valueForKey:@"sessionReplayFeature"];
    FTFeatureStorage *store = [feature valueForKeyPath:@"recordScope.storage"];
    [[store writerForSampleState:FTRecordingSampleStateNormal] write:[self segment:@"fresh" timestamps:@[@1234]]];
    dispatch_sync([[runtime valueForKey:@"replayStorage"] valueForKey:@"filesQueue"], ^{});
    XCTAssertEqualObjects([self markers:self.records.granted], (@[@"fresh"]));
    [runtime shutDown];
}

- (void)testDefaultStartPreservesActiveWriterStateUntilRetirement {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    XCTAssertEqual(config.initialAuthorization, FTReplayAuthorizationGranted);
    config.externalRecorderMode = YES;
    [self startWithConsent:FTReplayAuthorizationPending];
    [self.replay startWithSessionReplayConfig:config];
    [self writeErrorPair:@"old"];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], (@[@"old"]));
        XCTAssertEqual(dirs.errorSampled.files.count, 0u);
    }
    [self.replay shutDown];
    [self.replay startWithSessionReplayConfig:config];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    self.storage = [feature valueForKeyPath:@"recordScope.storage"];
    self.resourceStorage = [feature valueForKeyPath:@"resourceScope.storage"];
    [self writeErrorPair:@"new"];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.pendingErrorSampled.files.count, 0u);
        XCTAssertEqualObjects([self markers:dirs.errorSampled], (@[@"new"]));
    }
}

// Keep the published alpha selectors and wire values usable during migration.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (void)testInitialConsentIsCopiedOnceAndReuseDoesNotClearPendingData {
    XCTAssertNotEqual(class_getProperty(FTSessionReplayConfig.class, "trackingConsent"), NULL);
    XCTAssertEqual(FTSessionReplayTrackingConsentGranted, 0);
    XCTAssertEqual(FTSessionReplayTrackingConsentPending, 1);
    XCTAssertEqual(FTSessionReplayTrackingConsentNotGranted, 2);
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    XCTAssertEqual(config.trackingConsent, FTSessionReplayTrackingConsentGranted);
    config.trackingConsent = FTSessionReplayTrackingConsentPending;
    FTSessionReplayConfig *copy = [config copy];
    XCTAssertEqual(copy.trackingConsent, FTSessionReplayTrackingConsentPending);
    dispatch_suspend(self.files);
    @try {
        [self.replay startWithSessionReplayConfig:config];
        config.trackingConsent = FTSessionReplayTrackingConsentNotGranted;
    } @finally {
        dispatch_resume(self.files);
    }
    [self writeErrorPair:@"keep"];
    [self.replay stopRecording];
    [self.replay startWithSessionReplayConfig:config];
    [self.replay startRecording];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], (@[@"keep"]));
        XCTAssertEqual(dirs.errorSampled.files.count, 0u);
    }
    [self.replay setTrackingConsent:FTSessionReplayTrackingConsentGranted];
    [self drainFiles];
    XCTAssertEqual(config.trackingConsent, FTSessionReplayTrackingConsentNotGranted);
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.errorSampled], (@[@"keep"]));
        XCTAssertEqual(dirs.pendingErrorSampled.files.count, 0u);
    }
}

#pragma clang diagnostic pop

// Rebind both writers on each restart so image reservations belong to the current feature.
- (void)startWithRegisteredWritersAndConsent:(FTReplayAuthorization)consent {
    [self startWithConsent:consent];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    self.storage = [feature valueForKeyPath:@"recordScope.storage"];
    self.resourceStorage = [feature valueForKeyPath:@"resourceScope.storage"];
}

- (void)testOldRevocationRetryCannotDeleteNewInstancePendingData {
    [self startWithRegisteredWritersAndConsent:FTReplayAuthorizationPending];
    [self writeErrorPair:@"old"];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pendingErrorSampled];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 1u);
    [self.replay shutDown];
    [self restoreDirectory:self.records.pendingErrorSampled from:saved];
    [self startWithRegisteredWritersAndConsent:FTReplayAuthorizationPending];
    [self writeErrorPair:@"new"];
    [self runRevocationRetry];
    XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationPending);
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], (@[@"new"]));
        XCTAssertEqual(dirs.errorSampled.files.count + dirs.granted.files.count, 0u);
    }
}

- (void)testRestartWithEveryInitialConsentDiscardsEarlierPendingData {
    for (NSNumber *choice in @[@(FTReplayAuthorizationGranted), @(FTReplayAuthorizationPending),
                               @(FTReplayAuthorizationNotGranted)]) {
        [self startWithRegisteredWritersAndConsent:FTReplayAuthorizationPending];
        [self writeErrorPair:@"previous"];
        for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
            XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], (@[@"previous"]));
        }
        [self.replay shutDown];
        [self startWithRegisteredWritersAndConsent:choice.integerValue];
        [self writeErrorPair:@"current"];
        for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
            NSArray *pending = choice.integerValue == FTReplayAuthorizationPending ? @[@"current"] : @[];
            NSArray *granted = choice.integerValue == FTReplayAuthorizationGranted ? @[@"current"] : @[];
            XCTAssertEqualObjects([self markers:dirs.pendingErrorSampled], pending, @"%@ / %@", choice, dirs.pendingErrorSampled.url.lastPathComponent);
            XCTAssertEqualObjects([self markers:dirs.errorSampled], granted, @"%@ / %@", choice, dirs.errorSampled.url.lastPathComponent);
        }
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        [self drainFiles];
        NSArray *expected = choice.integerValue == FTReplayAuthorizationNotGranted ? @[] : @[@"current"];
        for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
            XCTAssertEqualObjects([self markers:dirs.errorSampled], expected);
            XCTAssertEqual(dirs.pendingErrorSampled.files.count + dirs.pending.files.count + dirs.granted.files.count, 0u);
        }
        [self.replay shutDown];
        [self clearRuntime:self.replay expecting:YES];
    }
}

- (void)testClearBothErrorCaches {
    [self seedBothErrorCaches];
    [self.replay clearAllSessionReplayData];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.errorSampled.files.count + [self pendingCache:dirs].files.count, 0u);
    }
}

- (void)testPendingWritesJoinGrantedQueueWithoutResubmission {
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    [writer write:[@"pending" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 1u);
    XCTAssertEqual(self.records.granted.files.count, 0u);

    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 1u);

    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    NSData *payload = [@"cached" dataUsingEncoding:NSUTF8StringEncoding];
    [self stagePayload:payload inDirectory:self.records.errorSampled epochMillis:now];
    [self stagePayload:payload inDirectory:self.resources.pending epochMillis:now];
    [self stagePayload:payload inDirectory:self.resources.errorSampled epochMillis:now];
    [self stagePayload:payload inDirectory:self.resources.granted epochMillis:now];
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self drainFiles];
    XCTAssertEqual(self.records.errorSampled.files.count, 1u);
    XCTAssertEqual(self.resources.pending.files.count, 0u);
    XCTAssertEqual(self.resources.errorSampled.files.count, 1u);
    XCTAssertEqual(self.records.granted.files.count, 1u);
    XCTAssertEqual(self.resources.granted.files.count, 1u);
    XCTAssertFalse(self.sharedStorage.authorizationState.collectionAllowed);
}

- (NSURL *)temporarilyBlockOpeningDirectory:(FTDirectory *)directory {
    NSURL *saved = [self.root.url URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    // Upload maintenance can recreate a missing directory between the move and the write.
    dispatch_sync(self.files, ^{
        NSFileManager *files = NSFileManager.defaultManager;
        XCTAssertTrue([files moveItemAtURL:directory.url toURL:saved error:NULL]);
        XCTAssertTrue([[NSData data] writeToURL:directory.url atomically:YES]);
        XCTAssertNil([self.root createSubdirectoryWithPath:directory.url.lastPathComponent]);
    });
    return saved;
}

- (void)restoreDirectory:(FTDirectory *)directory from:(NSURL *)saved {
    dispatch_sync(self.files, ^{
        NSFileManager *files = NSFileManager.defaultManager;
        XCTAssertTrue([files removeItemAtURL:directory.url error:NULL]);
        XCTAssertTrue([files moveItemAtURL:saved toURL:directory.url error:NULL]);
    });
}

- (void)testRevocationRetriesMissingErrorCacheBeforeImmediateRegrant {
    const long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self stagePayload:[@"old cache" dataUsingEncoding:NSUTF8StringEncoding]
           inDirectory:self.records.pendingErrorSampled epochMillis:now - 2000];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pendingErrorSampled];
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self drainFiles];
    id recordsStore = [self.replay valueForKey:@"stores"][@"session-replay"];
    XCTAssertNotNil(recordsStore);
    XCTAssertNil([recordsStore valueForKeyPath:@"storage.directories.pendingErrorSampled"]);

    [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    FTReplayAuthorizationState *state = self.sharedStorage.authorizationState;
    XCTAssertEqual(state.authorization, FTReplayAuthorizationNotGranted);
    XCTAssertFalse(state.collectionAllowed);
    // Startup and the subsequent revocation each encountered the blocked directory.
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 2u);

    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    [writer write:[@"during cleanup" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 0u);

    [self restoreDirectory:self.records.pendingErrorSampled from:saved];
    [self runRevocationRetry];
    XCTAssertEqual(state.authorization, FTReplayAuthorizationGranted);
    XCTAssertTrue(state.collectionAllowed);
    XCTAssertEqual(self.records.pendingErrorSampled.files.count, 0u);

    [modules postMessageWithKey:FTMessageKeyRumError message:[self errorAt:now]];
    [modules syncProcess];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 0u);
    XCTAssertEqualObjects([self.replay valueForKey:@"stores"][@"session-replay"], recordsStore);

    [writer write:[@"after cleanup" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 1u);
}

- (void)testStartupIgnoresPreRegistrationConsentAndRetriesPendingCleanup {
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pending];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self drainFiles];
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    FTRecordingCoordinator *coordinator = [[self.replay valueForKey:@"sessionReplayFeature"] valueForKey:@"recordingCoordinator"];
    FTReplayContextRecorder *recorder = [FTReplayContextRecorder new];
    coordinator.recorder = recorder;
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-A"}];
    XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationGranted);
    [coordinator requestSnapshot];
    XCTAssertEqualObjects(recorder.captures.lastObject.viewID, @"view-A");
    [self restoreDirectory:self.records.pending from:saved];
    [self runRevocationRetry];
    [self drainMainQueue];
    XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationGranted);
    XCTAssertEqual(recorder.fullSnapshotRequests, 0u);
    XCTAssertEqual(recorder.captures.count, 1u);
}

- (void)testRevocationDuringCleanupCancelsDeferredGrant {
    const long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self stagePayload:[@"old pending" dataUsingEncoding:NSUTF8StringEncoding]
           inDirectory:self.records.pending epochMillis:now - 2000];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pending];
    FTReplayAuthorizationState *state = self.sharedStorage.authorizationState;

    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self drainFiles];
    XCTAssertEqual(state.authorization, FTReplayAuthorizationNotGranted);
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 1u);

    [self runRevocationRetry];
    XCTAssertEqual(self.sharedStorage.revocationRetryCount, 2u);
    XCTAssertEqual(state.authorization, FTReplayAuthorizationNotGranted);

    [self restoreDirectory:self.records.pending from:saved];
    [self runRevocationRetry];
    XCTAssertNil(self.sharedStorage.revocationRetry);
    XCTAssertEqual(state.authorization, FTReplayAuthorizationNotGranted);
    XCTAssertFalse(state.collectionAllowed);
    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 0u);

    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    XCTAssertEqual(state.authorization, FTReplayAuthorizationGranted);
}

- (void)testRevocationResolvesMissingPendingBeforeRestart {
    const long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self stagePayload:[@"old pending" dataUsingEncoding:NSUTF8StringEncoding]
           inDirectory:self.records.pending epochMillis:now - 2000];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pending];
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    [self.replay startWithSessionReplayConfig:config];
    [self drainFiles];
    id recordsStore = [self.replay valueForKey:@"stores"][@"session-replay"];
    XCTAssertNotNil(recordsStore);
    XCTAssertNil([recordsStore valueForKeyPath:@"storage.directories.pending"]);
    [self restoreDirectory:self.records.pending from:saved];

    [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 0u);
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    XCTAssertTrue(self.sharedStorage.authorizationState.collectionAllowed);

    [self.replay shutDown];
    [self.replay startWithSessionReplayConfig:config];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 0u);
}

- (void)testRevocationTakesEffectBetweenQueuedWrites {
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    [writer write:[@"already pending" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 1u);
    FTReplayAuthorizationState *state = self.sharedStorage.authorizationState;
    XCTAssertTrue(state.collectionAllowed);
    NSMutableArray<NSNumber *> *receipts = [NSMutableArray new];
    void (^write)(NSString *) = ^(NSString *payload) {
        FTWriteWithAdmission(writer, [payload dataUsingEncoding:NSUTF8StringEncoding], NO,
            ^BOOL{ return YES; }, ^(BOOL stored) { [receipts addObject:@(stored)]; });
    };
    dispatch_suspend(self.files);
    @try {
        write(@"before revocation");
        [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
        write(@"after revocation");
        [self setStorageAuthorization:FTReplayAuthorizationGranted];
        write(@"captured data after regrant");
        XCTAssertTrue(state.collectionAllowed);
        XCTAssertEqual(state.authorization, FTReplayAuthorizationPending);
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqualObjects(receipts, (@[@YES, @NO, @YES]));
    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 1u);
    FTFile *file = self.records.granted.files.firstObject;
    if (file) {
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
        NSArray<FTTLV *> *records = reader.all;
        XCTAssertEqual(records.count, 1u);
        XCTAssertEqualObjects(records.firstObject.value, [@"captured data after regrant" dataUsingEncoding:NSUTF8StringEncoding]);
    }
    XCTAssertTrue(state.collectionAllowed);
}

- (void)testQueuedGrantPromotesFilesBeforeLaterPendingTransition {
    [self startWithConsent:FTReplayAuthorizationPending];
    [self drainFiles];
    NSUInteger storageCreations = self.sharedStorage.storageCreations;
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    long long expired = now - 19LL * 60 * 60 * 1000;
    NSData *expiredPayload = [@"expired" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *currentPayload = [@"current" dataUsingEncoding:NSUTF8StringEncoding];
    for (FTFeatureDirectories *directories in @[self.records, self.resources]) {
        [self stagePayload:expiredPayload inDirectory:directories.pending epochMillis:expired];
        [self stagePayload:currentPayload inDirectory:directories.pending epochMillis:now];
    }

    dispatch_suspend(self.files);
    @try {
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqual(self.sharedStorage.authorizationState.authorization, FTReplayAuthorizationPending);
    XCTAssertEqual(self.sharedStorage.storageCreations, storageCreations);
    for (FTFeatureDirectories *directories in @[self.records, self.resources]) {
        XCTAssertEqual(directories.pending.files.count, 0u);
        NSArray<FTFile *> *granted = directories.granted.files;
        XCTAssertEqual(granted.count, 1u);
        if (granted.count != 1) continue;
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:granted.firstObject.stream];
        XCTAssertEqualObjects(reader.all.firstObject.value, currentPayload);
    }
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    NSData *nextPayload = [@"captured after transition to pending" dataUsingEncoding:NSUTF8StringEncoding];
    [writer write:nextPayload];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 1u);
    XCTAssertEqual(self.records.granted.files.count, 1u);
    FTFile *pending = self.records.pending.files.firstObject;
    if (pending) {
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:pending.stream];
        XCTAssertEqualObjects(reader.all.firstObject.value, nextPayload);
    }
}

- (void)testResourceDedupSurvivesPendingGrantAndCacheFileRemoval {
    __block FTRecordingSampleState sample = FTRecordingSampleStateNormal;
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^{ return sample; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    __block FTEnrichedResource *asset = [self resourceForApp:@"app"];
    dispatch_block_t write = ^{
        [writer write:@[asset]];
        [self drainFiles];
    };
    write();
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    write();
    XCTAssertEqual(self.resources.granted.files.count, 1u);
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:self.resources.granted.files.firstObject.stream];
    XCTAssertEqual(reader.all.count, 1u);

    sample = FTRecordingSampleStateError;
    [scope updateSampleState];
    write();
    XCTAssertEqual(self.resources.errorSampled.files.count, 0u);
    asset = [self resourceForApp:@"different-app"];
    write();
    XCTAssertEqual(self.resources.errorSampled.files.count, 1u);
    [self.resources.errorSampled.files.firstObject deleteFile];
    write();
    XCTAssertEqual(self.resources.errorSampled.files.count, 0u);
    sample = FTRecordingSampleStateNormal;
    [scope updateSampleState];
    write();
    NSUInteger count = 0;
    for (FTFile *file in self.resources.granted.files) {
        count += [[FTTLVReader alloc] initWithStream:file.stream].all.count;
    }
    XCTAssertEqual(count, 2u);
}

- (void)testDenialOnlyInvalidatesImagesBackedByPendingWrites {
    [self startWithConsent:FTReplayAuthorizationPending];
    id store = [self.replay valueForKey:@"stores"][@"session-replay-resources"];
    [[store valueForKey:@"upload"] cancel];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:[store valueForKey:@"storage"]
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *promoted = [self resourceForApp:@"app"];
    FTEnrichedResource *granted = [self resourceForApp:@"app"];
    granted.identifier = @"granted";
    FTEnrichedResource *pending = [self resourceForApp:@"app"];
    pending.identifier = @"pending";
    dispatch_suspend(self.files);
    @try {
        [writer write:@[promoted]];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        [writer write:@[granted]];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
        [writer write:@[promoted, granted, pending]];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertTrue([writer canSkipEncodingResource:promoted]);
    XCTAssertTrue([writer canSkipEncodingResource:granted]);
    XCTAssertFalse([writer canSkipEncodingResource:pending]);
    XCTAssertEqual([self payloads:self.resources.pending].count, 0u);
    XCTAssertEqual([self payloads:self.resources.granted].count, 2u);
    [writer write:@[promoted, granted, pending, pending]];
    [self drainFiles];
    NSCountedSet *ids = [NSCountedSet new];
    for (NSData *data in [self payloads:self.resources.granted]) {
        [ids addObject:[[FTEnrichedResource alloc] initWithData:data].identifier];
    }
    XCTAssertEqual(ids.count, 3u);
    for (FTEnrichedResource *asset in @[promoted, granted, pending]) {
        XCTAssertEqual([ids countForObject:asset.identifier], 1u);
    }
}

- (void)testRegrantWritesAnImageWhoseEarlierPendingCopyWasDiscarded {
    [self startWithConsent:FTReplayAuthorizationPending];
    self.resourceStorage = [[[self.replay valueForKey:@"stores"] objectForKey:@"session-replay-resources"] valueForKey:@"storage"];
    XCTAssertNotNil(self.resourceStorage);
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^FTRecordingSampleState{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    NSMutableArray<NSNumber *> *receipts = [NSMutableArray new];
    dispatch_block_t submit = ^{
        [writer writeAdmittedResource:asset admission:^BOOL{ return YES; }
            completion:^(BOOL persisted) { [receipts addObject:@(persisted)]; }];
    };

    dispatch_suspend(self.files);
    @try {
        submit();
        [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
        submit();
        [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        submit();
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    [self.resourceStorage performContextOperation:^{}];
    XCTAssertEqualObjects(receipts, (@[@YES, @NO, @YES]));
    [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    submit();
    [self drainFiles];
    [self.resourceStorage performContextOperation:^{}];
    XCTAssertEqualObjects(receipts, (@[@YES, @NO, @YES, @YES]));
    XCTAssertEqual(self.resources.pending.files.count, 0u);
    NSArray<FTFile *> *files = self.resources.granted.files;
    XCTAssertEqual(files.count, 1u);
    if (files.count == 1) {
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:files.firstObject.stream];
        NSArray<FTTLV *> *records = reader.all;
        XCTAssertEqual(records.count, 1u);
        FTEnrichedResource *stored = [[FTEnrichedResource alloc] initWithData:records.firstObject.value];
        XCTAssertEqualObjects(stored.identifier, asset.identifier);
        XCTAssertEqualObjects(stored.data, asset.data);
    }
}

- (void)testGrantPreservesLegacyFilesWithCollidingNames {
    NSString *name = [NSString stringWithFormat:@"w_%.0f", NSDate.date.timeIntervalSinceReferenceDate * 1000];
    NSData *earlier = [@"already granted" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *pending = [@"previously pending" dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_sync(self.files, ^{
        XCTAssertTrue([earlier writeToURL:[self.records.granted.url URLByAppendingPathComponent:name] atomically:YES]);
        XCTAssertTrue([pending writeToURL:[self.records.pending.url URLByAppendingPathComponent:name] atomically:YES]);
    });
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 2u);
    NSMutableSet *payloads = [NSMutableSet new];
    for (FTFile *file in self.records.granted.files) {
        XCTAssertTrue([file.url.lastPathComponent hasPrefix:@"w_"]);
        NSData *data = [NSData dataWithContentsOfURL:file.url];
        if (data) [payloads addObject:data];
    }
    XCTAssertEqualObjects(payloads, ([NSSet setWithArray:@[earlier, pending]]));
}

- (NSData *)segment:(NSString *)session timestamps:(NSArray<NSNumber *> *)timestamps {
    NSMutableArray *records = [NSMutableArray new];
    for (NSNumber *time in timestamps) {
        [records addObject:@{@"type":@10, @"timestamp":time, @"slotId":@"flutter",
            @"data":@{@"wireframes":@[@{@"type":@"image", @"resourceId":@"image-content-id"}]}}];
    }
    return [NSJSONSerialization dataWithJSONObject:@{@"applicationID":@"app", @"sessionID":session,
        @"viewID":@"view-A", @"records":records} options:0 error:nil];
}
- (NSDictionary *)errorAt:(long long)milliseconds {
    return @{@"error_date":@(milliseconds * NSEC_PER_MSEC), @"error_crash": @NO};
}
- (FTEnrichedResource *)resourceForApp:(NSString *)app {
    FTEnrichedResource *asset = [FTEnrichedResource new];
    asset.identifier = @"image-content-id";
    asset.appId = app;
    asset.mimeType = @"image/png";
    asset.data = [@"image data" dataUsingEncoding:NSUTF8StringEncoding];
    return asset;
}
- (NSData *)encodedResourceForApp:(NSString *)app {
    return [[self resourceForApp:app] toJSONData];
}
- (void)testResourceAvailabilityIsEvaluatedOnTheFileQueueAfterAuthorization {
    FTNetworkInfoManager *network = FTNetworkInfoManager.sharedInstance;
    NSString *datakitURL = network.datakitUrl;
    NSString *datawayURL = network.datawayUrl;
    NSString *clientToken = network.clientToken;
    network.setUploadURL(@"https://replay-availability.invalid", nil, nil);
    @try {
        NSURL *checkURL = [FTResourceCheckRequest new].absoluteURL;
        XCTAssertNotNil(checkURL);
        FTResourceAvailabilityStore *availability = self.sharedStorage.resourceAvailabilityStore;
        XCTAssertEqual(self.resourceStorage.resourceAvailabilityStore, availability);
        XCTAssertNil(self.storage.resourceAvailabilityStore);
        __block FTRecordingSampleState sampleState = FTRecordingSampleStateNormal;
        FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
            sampleStateProvider:^FTRecordingSampleState{ return sampleState; }];
        FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
        FTEnrichedResource *asset = [self resourceForApp:@"app"];
        NSString *identifier = asset.availabilityIdentifier;
        NSMutableArray<NSNumber *> *receipts = [NSMutableArray new];
        void (^enqueueImage)(void) = ^{
            [writer writeAdmittedResource:asset admission:^BOOL{ return YES; }
                completion:^(BOOL persisted) { [receipts addObject:@(persisted)]; }];
        };
        void (^drain)(void) = ^{
            [self drainFiles];
            [self.resourceStorage performContextOperation:^{}];
        };

        dispatch_suspend(self.files);
        @try {
            enqueueImage();
            [availability recordCheckResults:@{identifier: @YES} checkURL:checkURL];
        } @finally {
            dispatch_resume(self.files);
        }
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES]));
        XCTAssertEqual(self.resources.pending.files.count, 0u);

        sampleState = FTRecordingSampleStateError;
        [scope updateSampleState];
        enqueueImage();
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES, @YES]));
        XCTAssertEqual(self.resources.errorSampled.files.count, 0u);

        [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
        drain();
        enqueueImage();
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO]));

        [self setStorageAuthorization:FTReplayAuthorizationGranted];
        drain();
        sampleState = FTRecordingSampleStateNormal;
        [scope updateSampleState];
        enqueueImage();
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO, @YES]));
        XCTAssertEqual(self.resources.granted.files.count, 0u);

        [availability recordCheckResults:@{identifier: @NO} checkURL:checkURL];
        enqueueImage();
        enqueueImage();
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO, @YES, @YES, @YES]));
        XCTAssertEqual(self.resources.granted.files.count, 1u);
        XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.granted.files.firstObject.stream] all].count, 1u);

        sampleState = FTRecordingSampleStateError;
        [scope updateSampleState];
        enqueueImage();
        enqueueImage();
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO, @YES, @YES, @YES, @YES, @YES]));
        XCTAssertEqual(self.resources.errorSampled.files.count, 0u);

        [self setStorageAuthorization:FTReplayAuthorizationPending];
        drain();
        sampleState = FTRecordingSampleStateNormal;
        [scope updateSampleState];
        enqueueImage();
        enqueueImage();
        drain();
        XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO, @YES, @YES, @YES, @YES, @YES, @YES, @YES]));
        XCTAssertEqual(self.resources.pending.files.count, 1u);
        XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.pending.files.firstObject.stream] all].count, 1u);

        XCTAssertTrue([writer canSkipEncodingResource:asset]);
        network.setUploadURL(@"https://replay-other.invalid", nil, nil);
        XCTAssertFalse([writer canSkipEncodingResource:asset]);
        enqueueImage();
        drain();
        XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.pending.files.firstObject.stream] all].count, 2u);
        network.setUploadURL(@"https://replay-availability.invalid", nil, nil);
        [availability recordCheckResults:@{identifier: @YES} checkURL:checkURL];
        drain();
        NSURL *snapshotURL = [self.root.url URLByAppendingPathComponent:@"ft-resource-availability.json"];
        XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:snapshotURL.path]);
        XCTAssertTrue([availability containsResource:identifier]);

        FTResourceAvailabilityStore *reopened = [[FTResourceAvailabilityStore alloc] initWithSnapshotURL:snapshotURL queue:self.files];
        drain();
        XCTAssertTrue([reopened containsResource:identifier]);
        NSData *snapshot = [NSData dataWithContentsOfURL:snapshotURL];
        XCTAssertGreaterThan(snapshot.length, 0u);
        [self.replay clearAllSessionReplayData];
        drain();
        XCTAssertEqualObjects([NSData dataWithContentsOfURL:snapshotURL], snapshot);
        XCTAssertTrue([availability containsResource:identifier]);
        FTResourceAvailabilityStore *afterClear = [[FTResourceAvailabilityStore alloc] initWithSnapshotURL:snapshotURL queue:self.files];
        drain();
        XCTAssertTrue([afterClear containsResource:identifier]);
    } @finally {
        network.setUploadURL(datakitURL, datawayURL, clientToken);
        (void)network.configState;
    }
}

- (void)testSampledImageWritesRespectAuthorizationAndReturnReceipts {
    __block FTRecordingSampleState sampleState = FTRecordingSampleStateError;
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^FTRecordingSampleState{ return sampleState; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    NSMutableArray<NSNumber *> *receipts = [NSMutableArray new];
    void (^writeImage)(void) = ^{
        [writer writeAdmittedResource:asset admission:^BOOL{ return YES; }
            completion:^(BOOL persisted) { [receipts addObject:@(persisted)]; }];
    };
    void (^drain)(void) = ^{
        [self drainFiles];
        [self.resourceStorage performContextOperation:^{}];
    };

    dispatch_suspend(self.files);
    @try {
        writeImage();
        writeImage();
    } @finally {
        dispatch_resume(self.files);
    }
    drain();
    XCTAssertEqualObjects(receipts, (@[@YES, @YES]));
    XCTAssertEqual(self.resources.pendingErrorSampled.files.count, 1u);
    XCTAssertEqual(self.resources.pending.files.count, 0u);
    XCTAssertEqual(self.resources.granted.files.count, 0u);

    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self.sharedStorage enqueueError:[self errorAt:now + 1000]];
    drain();
    XCTAssertEqual(self.resources.pending.files.count, 1u);
    XCTAssertEqual(self.resources.granted.files.count, 0u);

    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    drain();
    XCTAssertEqual(self.resources.pending.files.count, 0u);
    XCTAssertEqual(self.resources.granted.files.count, 1u);

    sampleState = FTRecordingSampleStateNormal;
    dispatch_suspend(self.files);
    @try {
        [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
        writeImage();
        [self setStorageAuthorization:FTReplayAuthorizationGranted];
    } @finally {
        dispatch_resume(self.files);
    }
    drain();
    XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO]));
    XCTAssertEqual(self.resources.granted.files.count, 1u);

    writeImage();
    drain();
    writeImage();
    drain();
    XCTAssertEqualObjects(receipts, (@[@YES, @YES, @NO, @YES, @YES]));
    NSMutableArray<NSData *> *payloads = [NSMutableArray new];
    for (FTFile *file in self.resources.granted.files) {
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
        for (FTTLV *tlv in reader.all) {
            [payloads addObject:tlv.value];
        }
    }
    // Returning to normal sampling clears the scheduled IDs. The two normal
    // submissions share one append and both receive a successful receipt.
    XCTAssertEqual(payloads.count, 2u);
    for (NSData *payload in payloads) {
        FTEnrichedResource *stored = [[FTEnrichedResource alloc] initWithData:payload];
        XCTAssertEqualObjects(stored.identifier, asset.identifier);
        XCTAssertEqualObjects(stored.appId, asset.appId);
    }
}
- (void)verifyRUMErrorSamplingForNetwork:(BOOL)network {
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [FTRUMDependencies new];
    deps.writer = writer;
    deps.appId = @"app";
    deps.sampleRate = 100;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:deps];
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
    [self.replay startWithSessionReplayConfig:config];
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    [modules addMessageReceiver:writer];
    @try {
        [rum startViewWithName:@"B"];
        [rum syncProcess];
        [modules syncProcess];
        [self drainFiles];
        [self drainMainQueue];
        FTRecordingCoordinator *coordinator = [[self.replay valueForKey:@"sessionReplayFeature"] valueForKey:@"recordingCoordinator"];
        XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateError);
        NSArray *choices = @[@(FTReplayAuthorizationGranted), @(FTReplayAuthorizationPending),
                             @(FTReplayAuthorizationNotGranted)];
        for (NSNumber *choice in choices) {
            BOOL pending = choice.integerValue == FTReplayAuthorizationPending;
            [self.replay applyReplayAuthorization:pending ? FTReplayAuthorizationPending : FTReplayAuthorizationGranted];
            [self drainFiles];
            long long time = llround(NSDate.date.timeIntervalSince1970 * 1000);
            NSData *record = [self segment:@"A" timestamps:@[@(time - 5000)]];
            NSData *image = [self encodedResourceForApp:@"app"];
            [self stagePayload:record inDirectory:pending ? self.records.pendingErrorSampled : self.records.errorSampled epochMillis:time - 5000];
            [self stagePayload:image inDirectory:pending ? self.resources.pendingErrorSampled : self.resources.errorSampled epochMillis:time - 5000];
            if (choice.integerValue == FTReplayAuthorizationNotGranted) {
                // The files were authorized before revocation. The error occurs afterwards.
                [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
                [self drainFiles];
            }
            [writer.notices removeAllObjects];
            writer.lastError = nil;
            if (network) {
                NSURL *url = [NSURL URLWithString:@"https://example.invalid/test"];
                NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:503 HTTPVersion:@"HTTP/1.1" headerFields:nil];
                FTResourceContentModel *content = [[FTResourceContentModel alloc] initWithRequest:[NSURLRequest requestWithURL:url]
                                                                                        response:response data:nil error:nil];
                [rum startResourceWithKey:@"resource"];
                [rum stopResourceWithKey:@"resource"];
                [rum addResourceWithKey:@"resource" metrics:nil content:content];
            } else {
                [rum addErrorWithType:@"test" stateStr:@"run" message:@"Synthetic error" stack:@"stack" property:nil time:time * NSEC_PER_MSEC];
            }
            [rum syncProcess];
            [modules syncProcess];
            [self drainFiles];
            XCTAssertNotNil(writer.lastError);
            XCTAssertNotEqualObjects(writer.lastError.tags[FT_RUM_KEY_SESSION_ID], @"A");
            XCTAssertEqualObjects(writer.notices, (@[@{@"error_date": @(writer.lastError.time), @"error_crash": @NO}]));
            XCTAssertEqual(self.records.errorSampled.files.count + self.resources.errorSampled.files.count, 0u);
            if (pending) {
                XCTAssertEqual(self.records.granted.files.count + self.resources.granted.files.count, 0u);
                XCTAssertEqualObjects([self payloads:self.records.pending], @[record]);
                XCTAssertEqualObjects([self payloads:self.resources.pending], @[image]);
                [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
                [self drainFiles];
            }
            XCTAssertEqualObjects([self payloads:self.records.granted], @[record]);
            XCTAssertEqualObjects([self payloads:self.resources.granted], @[image]);
            [self clearRuntime:self.replay expecting:YES];
        }
    } @finally {
        [modules removeMessageReceiver:writer];
        [rum shutDown];
        [modules syncProcess];
    }
}
- (void)testApplicationErrorSamplingAcrossConsentStates { [self verifyRUMErrorSamplingForNetwork:NO]; }
- (void)testNetworkErrorSamplingAcrossConsentStates { [self verifyRUMErrorSamplingForNetwork:YES]; }

- (FTSessionReplayFeature *)featureForRecordFiles {
    self.performance.maxFileAgeForWrite = 60;
    FTSessionReplayFeature *feature = [[FTSessionReplayFeature alloc] initWithConfig:[FTSessionReplayConfig new]];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.storage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    [feature setValue:scope forKey:@"recordScope"];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    return feature;
}

- (void)submitExternal:(FTSessionReplayFeature *)feature session:(NSString *)session view:(NSString *)view slot:(NSString *)slot {
    NSDictionary *segment = @{@"applicationID":@"app", @"sessionID":session, @"viewID":view,
                              @"records":@[@{@"type":@10, @"timestamp":@1000, @"slotId":slot}]};
    NSData *data = [NSJSONSerialization dataWithJSONObject:segment options:0 error:nil];
    [feature writeExternalSegment:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] viewID:view];
    dispatch_sync([feature valueForKey:@"processorsQueue"], ^{});
}

- (void)testExternalSegmentAloneSignalsOnlyItsOriginalView {
    FTRUMDependencies *deps = [FTRUMDependencies new];
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    deps.appId = @"app";
    deps.sampleRate = 100;
    deps.writer = writer;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:deps];
    FTSessionReplayFeature *feature = [self featureForRecordFiles];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    FTReplayTestScheduler *scheduler = [FTReplayTestScheduler new];
    coordinator.scheduler = scheduler;
    @try {
        [feature setExternalRecorderActive:YES];
        [rum startViewWithName:@"A"];
        [rum syncProcess];
        [FTModuleManager.sharedInstance syncProcess];
        [scheduler.queue drain];
        NSString *session = coordinator.currentRUMContext[FT_RUM_KEY_SESSION_ID];
        NSString *view = coordinator.currentRUMContext[FT_KEY_VIEW_ID];
        XCTAssertNotNil(view);
        [self submitExternal:feature session:session view:view slot:@"slot"];
        [rum startViewWithName:@"B"];
        [rum syncProcess];
        XCTAssertEqualObjects(writer.views[@"A"].fields[FT_SESSION_HAS_REPLAY], @YES);
        XCTAssertEqualObjects(writer.views[@"B"].fields[FT_SESSION_HAS_REPLAY], @NO);
        // A late segment can still be stored for A while B is already active.
        [self submitExternal:feature session:session view:view slot:@"late"];
        [rum addErrorWithType:@"test" message:@"after late segment" stack:@"stack"];
        XCTAssertEqualObjects(writer.lastError.fields[FT_SESSION_HAS_REPLAY], @NO);
    } @finally {
        [feature shutDown];
        [scheduler.queue drain];
        [rum shutDown];
    }
}

// Group each physical batch independently, then total the records across files.
- (NSDictionary<NSString *, NSNumber *> *)recordCountsByViewIn:(FTDirectory *)directory {
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary new];
    FTSegmentRequest *request = [FTSegmentRequest new];
    for (FTFile *file in directory.files) {
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
        NSArray *entries = [reader.all valueForKey:@"value"];
        for (FTSegmentJSON *group in [request mergedSegmentsFromEvents:entries]) {
            XCTAssertEqualObjects(group.appId, @"app");
            XCTAssertEqualObjects(group.sessionID, @"S");
            counts[group.viewID] = @([counts[group.viewID] unsignedIntegerValue] + group.recordsCount);
        }
    }
    return counts;
}

- (void)testNativeAndExternalRecordsAreGroupedByViewAfterInterleavedWrites {
    FTSessionReplayFeature *feature = [self featureForRecordFiles];
    FTFeatureScope *scope = [feature valueForKey:@"recordScope"];
    dispatch_queue_t queue = [feature valueForKey:@"processorsQueue"];
    FTSnapshotProcessor *processor = [[FTSnapshotProcessor alloc] initWithQueue:queue
        recordWriter:[[FTRecordWriter alloc] initWithFeatureScope:scope]
        resourceProcessor:[[FTResourceProcessor alloc] initWithQueue:queue
            resourceWriter:[[FTResourcesWriter alloc] initWithFeatureScope:scope]]];
    void (^native)(NSInteger) = ^(NSInteger second) {
        FTSRContext *context = [FTSRContext new];
        context.applicationID = @"app";
        context.sessionID = @"S";
        context.viewID = @"A";
        context.date = [NSDate dateWithTimeIntervalSince1970:second];
        FTViewTreeSnapshot *frame = [FTViewTreeSnapshot new];
        frame.context = context;
        frame.date = context.date;
        frame.viewportSize = CGSizeMake(300, 600);
        frame.nodes = @[];
        FTTouchCircle *touch = [FTTouchCircle new];
        touch.phase = TouchMoved;
        touch.position = CGPointMake(second, 22);
        touch.timestamp = second * 1000;
        [processor process:frame touchSnapshot:[[FTTouchSnapshot alloc] initWithTouches:@[touch]]];
        dispatch_sync(queue, ^{});
    };
    dispatch_suspend(self.files);
    @try {
        native(1);
        [self submitExternal:feature session:@"S" view:@"B" slot:@"1"];
        native(2);
        [self submitExternal:feature session:@"S" view:@"A" slot:@"2"];
        [self submitExternal:feature session:@"S" view:@"A" slot:@"3"];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    // A has a native baseline (3), two touches and two external records.
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.granted], (@{@"A":@7, @"B":@1}));
    [feature shutDown];
}

- (void)testViewGroupsExcludeDeniedWrites {
    FTSessionReplayFeature *feature = [self featureForRecordFiles];
    dispatch_suspend(self.files);
    @try {
        [self submitExternal:feature session:@"S" view:@"A" slot:@"1"];
        [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
        [self submitExternal:feature session:@"S" view:@"B" slot:@"1"];
        [self setStorageAuthorization:FTReplayAuthorizationGranted];
        [self submitExternal:feature session:@"S" view:@"B" slot:@"1"];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.granted], (@{@"A":@1, @"B":@1}));
    [feature shutDown];
}

- (void)testExternalSegmentsReuseFileForSameViewID {
    FTSessionReplayFeature *feature = [self featureForRecordFiles];
    [self submitExternal:feature session:@"S" view:@"A" slot:@"1"];
    [self submitExternal:feature session:@"T" view:@"A" slot:@"1"];
    [self submitExternal:feature session:@"T" view:@"A" slot:@"2"];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 1u);
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.granted], (@{@"A":@3}));
    [feature shutDown];
}

- (void)testViewGroupsExcludeFailedAppends {
    FTSessionReplayFeature *feature = [self featureForRecordFiles];
    FTReplayWriterProbe *probe = [self observe:self.storage key:@"authorizedWriter"];
    [self submitExternal:feature session:@"S" view:@"A" slot:@"1"];
    [self drainFiles];
    long long limit = self.performance.maxObjectSize;
    self.performance.maxObjectSize = 1;
    [self submitExternal:feature session:@"S" view:@"B" slot:@"1"];
    [self drainFiles];
    self.performance.maxObjectSize = limit;
    XCTAssertEqual(probe.selections, 2u);
    XCTAssertEqual(probe.appends, 1u);
    [self submitExternal:feature session:@"S" view:@"B" slot:@"1"];
    [self drainFiles];
    XCTAssertEqual(probe.appends, 2u);
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.granted], (@{@"A":@1, @"B":@1}));
    [feature shutDown];
}

- (void)testViewGroupsRespectConsentAndSamplingDestinations {
    FTSessionReplayFeature *feature = [self featureForRecordFiles];
    __block FTRecordingSampleState sample = FTRecordingSampleStateNormal;
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.storage sampleStateProvider:^{ return sample; }];
    [feature setValue:scope forKey:@"recordScope"];
    dispatch_suspend(self.files);
    @try {
        [self submitExternal:feature session:@"S" view:@"A" slot:@"1"];
        sample = FTRecordingSampleStateError;
        [self submitExternal:feature session:@"S" view:@"B" slot:@"1"];
        sample = FTRecordingSampleStateNormal;
        [self submitExternal:feature session:@"S" view:@"A" slot:@"1"];
        [self setStorageAuthorization:FTReplayAuthorizationPending];
        [self submitExternal:feature session:@"S" view:@"C" slot:@"1"];
        sample = FTRecordingSampleStateError;
        [self submitExternal:feature session:@"S" view:@"D" slot:@"1"];
        sample = FTRecordingSampleStateNormal;
        [self submitExternal:feature session:@"S" view:@"C" slot:@"1"];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.granted], (@{@"A":@2}));
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.errorSampled], (@{@"B":@1}));
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.pending], (@{@"C":@2}));
    XCTAssertEqualObjects([self recordCountsByViewIn:self.records.pendingErrorSampled], (@{@"D":@1}));
    [feature shutDown];
}

- (void)testNativeWebNativeFileAndRequestIdentity {
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    id<FTWriter> native = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    id<FTWriter> web = [self.storage webViewWriterForSampleState:FTRecordingSampleStateNormal];
    [native write:[self segment:@"A" timestamps:@[@1000]]];
    NSData *webData = [NSJSONSerialization dataWithJSONObject:@{@"applicationID":@"app", @"sessionID":@"A",
        @"viewID":@"W", @"records":@[@{@"type":@2, @"timestamp":@1100, @"slotId":@"17"}]} options:0 error:nil];
    [web write:webData];
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [web write:webData];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [native write:[self segment:@"A" timestamps:@[@1200]]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 2u);
    for (FTFile *file in self.records.granted.files) {
        BOOL isWeb = [file.url.lastPathComponent hasPrefix:@"w_"];
        FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:file.stream];
        NSArray *entries = [reader.all valueForKey:@"value"];
        NSArray<FTSegmentJSON *> *groups = [[FTSegmentRequest new] mergedSegmentsFromEvents:entries];
        XCTAssertEqual(groups.count, 1u);
        XCTAssertEqualObjects(groups.firstObject.sessionID, @"A");
        XCTAssertEqualObjects(groups.firstObject.viewID, isWeb ? @"W" : @"view-A");
        XCTAssertEqual(groups.firstObject.recordsCount, isWeb ? 1u : 2u);
        XCTAssertEqual(groups.firstObject.start, isWeb ? 1100 : 1000);
        XCTAssertEqual(groups.firstObject.end, isWeb ? 1100 : 1200);
    }
}

- (void)testBrowserRUMErrorKeepsPendingMatchLocalUntilGrant {
    [self verifyBrowserErrorAfterRevocation:NO];
}

- (void)testBrowserRUMErrorMatchesAuthorizedCacheAfterRevocation {
    [self verifyBrowserErrorAfterRevocation:YES];
}

- (void)verifyBrowserErrorAfterRevocation:(BOOL)revoke {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    dependencies.appId = @"app";
    dependencies.sampleRate = 100;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
    config.initialAuthorization = FTReplayAuthorizationPending;
    [self.replay startWithSessionReplayConfig:config];
    @try {
        [rum startViewWithName:@"parent view"];
        __block NSString *sessionID;
        [rum getLinkRUMDataWithCompletion:^(NSDictionary *context) {
            sessionID = context[FT_RUM_KEY_SESSION_ID];
        }];
        [rum syncProcess];
        XCTAssertGreaterThan(sessionID.length, 0u);
        if (!sessionID.length) return;
        [modules syncProcess];
        [self drainMainQueue];
        FTRecordingCoordinator *coordinator = [self.replay valueForKeyPath:@"sessionReplayFeature.recordingCoordinator"];
        XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateError);

        long long origin = llround(NSDate.date.timeIntervalSince1970 * 1000) - 104000;
        if (revoke) [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
        NSData *record = [self segment:sessionID timestamps:@[@(origin + 102000)]];
        [self stagePayload:record inDirectory:revoke ? self.records.errorSampled : self.records.pendingErrorSampled
               epochMillis:origin + 102000];
        if (revoke) {
            [self.replay applyReplayAuthorization:FTReplayAuthorizationNotGranted];
            [self drainFiles];
        }
        FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
        [modules addMessageReceiver:writer];
        FTReplayWebHandler *handler = [FTReplayWebHandler new];
        handler.rum = rum;
        handler.receivedAt = (origin + 104000) * NSEC_PER_MSEC;
        [handler startWithEnableTraceWebView:YES rumDelegate:(id)handler];
        [handler processWebViewBridgeEvent:@{@"name":@"rum", @"data":@{
            FT_MEASUREMENT:FT_RUM_SOURCE_ERROR, FT_TAGS:@{FT_KEY_VIEW_ID:@"web"},
            FT_FIELDS:@{FT_KEY_ERROR_MESSAGE:@"Synthetic Browser error"}, @"time":@(origin + 100000)
        }} slotId:17 bindInfo:[FTBindInfo new]];
        [rum syncProcess];
        [modules syncProcess];
        [self drainFiles];
        XCTAssertEqual(handler.webTime, (origin + 100000) * NSEC_PER_MSEC);
        XCTAssertEqualObjects(writer.notices, (@[@{@"error_date": @(handler.receivedAt), @"error_crash": @NO}]));
        [modules removeMessageReceiver:writer];
        XCTAssertEqual(self.records.pendingErrorSampled.files.count + self.records.errorSampled.files.count, 0u);
        if (!revoke) {
            XCTAssertEqualObjects([self payloads:self.records.pending], @[record]);
            XCTAssertEqual(self.records.granted.files.count, 0u);
            [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
            [self drainFiles];
        }
        XCTAssertEqual(self.records.pending.files.count, 0u);
        XCTAssertEqualObjects([self payloads:self.records.granted], @[record]);
    } @finally {
        [self.replay shutDown];
        [rum shutDown];
        [modules syncProcess];
    }
}

- (void)testErrorUsesHalfOpenCreationWindowForBothStreams {
    const long long origin = 1700000000000LL;
    NSArray *streams = @[self.records, self.resources];
    for (FTFeatureDirectories *dirs in streams) {
        for (NSNumber *offset in @[@39000, @40000, @99999, @100000, @101000]) {
            [self stagePayload:[offset.stringValue dataUsingEncoding:NSUTF8StringEncoding]
                   inDirectory:dirs.pendingErrorSampled epochMillis:origin + offset.longLongValue];
        }
    }
    dispatch_suspend(self.files);
    [self.sharedStorage enqueueError:[self errorAt:origin + 100000]];
    [self.sharedStorage enqueueError:[self errorAt:origin + 100000]];
    dispatch_resume(self.files);
    [self drainFiles];
    for (FTFeatureDirectories *dirs in streams) {
        XCTAssertEqual(dirs.granted.files.count, 0u);
        for (FTDirectory *directory in @[dirs.pending, dirs.pendingErrorSampled]) {
            NSMutableArray *offsets = [NSMutableArray new];
            for (FTFile *file in directory.files) {
                [offsets addObject:@(llround(file.fileCreationDate.timeIntervalSince1970 * 1000) - origin)];
            }
            NSArray *expected = directory == dirs.pending ? @[@40000, @99999] : @[@100000, @101000];
            XCTAssertEqualObjects([offsets sortedArrayUsingSelector:@selector(compare:)], expected);
        }
    }
}

- (void)testErrorWindowKeepsMillisecondFileBoundariesAtNanosecondPrecision {
    const long long time = 1797575170011LL;
    NSData *lower = [@"lower" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *upper = [@"upper" dataUsingEncoding:NSUTF8StringEncoding];
    [self stagePayload:lower inDirectory:self.records.pendingErrorSampled epochMillis:time - 60000];
    [self stagePayload:upper inDirectory:self.records.pendingErrorSampled epochMillis:time];
    [self.sharedStorage enqueueError:[self errorAt:time]];
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.pending], @[lower]);
    XCTAssertEqualObjects([self payloads:self.records.pendingErrorSampled], @[upper]);
    [self.sharedStorage enqueueError:@{@"error_date":@(time * NSEC_PER_MSEC + 1)}];
    [self drainFiles];
    XCTAssertEqual([self payloads:self.records.pending].count, 2u);
    XCTAssertEqual(self.records.pendingErrorSampled.files.count, 0u);
}

- (void)testErrorStartsNewBatchEvenWhenPreviousBatchRemainsReusable {
    [self verifyErrorRotatesReusableBatchDuringDenial:NO];
}

- (void)testErrorDuringDenialRotatesReusableBatchAfterRegrant {
    [self verifyErrorRotatesReusableBatchDuringDenial:YES];
}

- (void)verifyErrorRotatesReusableBatchDuringDenial:(BOOL)denied {
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateError];
    [writer write:[self segment:@"A" timestamps:@[@1000]]];
    [self drainFiles];
    FTFile *atError = self.records.errorSampled.files.firstObject;
    XCTAssertNotNil(atError);
    long long time = llround(atError.fileCreationDate.timeIntervalSince1970 * 1000);
    if (denied) [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self.sharedStorage enqueueError:[self errorAt:time]];
    if (denied) [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [writer write:[self segment:@"A" timestamps:@[@1100]]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 0u);
    XCTAssertEqual(self.records.errorSampled.files.count, 2u);
    XCTAssertEqual([self payloads:self.records.errorSampled].count, 2u);
}

- (void)testOverlapBetweenPersistedFatalAndLiveErrorDoesNotPromotePriorFilesTwice {
    [self verifyErrorDuringFatalRecoveryWithRevocation:NO];
}

- (void)testRevocationPreservesLiveErrorWaitingForFatalRecovery {
    [self verifyErrorDuringFatalRecoveryWithRevocation:YES];
}

- (void)verifyErrorDuringFatalRecoveryWithRevocation:(BOOL)revoke {
    long long start = [FTDateUtil.processStartTimestamp ft_nanosecondTimeStamp] / NSEC_PER_MSEC;
    FTReplayTestErrorHistory *history = [FTReplayTestErrorHistory new];
    history.persistedError = (start - 1000) * NSEC_PER_MSEC;
    history.fatalError = -1;
    NSData *prior = [@"prior" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *expired = [@"expired" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *fresh = [@"current" dataUsingEncoding:NSUTF8StringEncoding];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        [self stagePayload:prior inDirectory:dirs.errorSampled epochMillis:start - 5000];
        [self stagePayload:expired inDirectory:dirs.errorSampled epochMillis:start - 500];
        [self stagePayload:fresh inDirectory:dirs.errorSampled epochMillis:start + 500];
    }
    [self.sharedStorage startWithAuthorization:FTReplayAuthorizationGranted errorHandler:history];
    [self.sharedStorage enqueueError:[self errorAt:start + 1000]];
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], @[prior]);
    if (revoke) {
        [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
        [self drainFiles];
    }
    history.fatalError = history.persistedError;
    self.sharedStorage.recoveryUptime = 1;
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay" storage:self.storage];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        NSArray *payloads = [self payloads:dirs.granted];
        XCTAssertEqual(payloads.count, 2u);
        XCTAssertEqualObjects([NSSet setWithArray:payloads], ([NSSet setWithObjects:prior, fresh, nil]));
        XCTAssertEqual(dirs.errorSampled.files.count, 0u);
    }
}

- (void)testRecoveryExpiresPriorFilesBeforeANewProcessError {
    long long start = [FTDateUtil.processStartTimestamp ft_nanosecondTimeStamp] / NSEC_PER_MSEC;
    FTReplayTestErrorHistory *history = [FTReplayTestErrorHistory new];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        [self stagePayload:[@"old" dataUsingEncoding:NSUTF8StringEncoding] inDirectory:dirs.errorSampled epochMillis:start - 5000];
    }
    [self.sharedStorage startWithAuthorization:FTReplayAuthorizationGranted errorHandler:history];
    [self.sharedStorage enqueueError:[self errorAt:start + 1000]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.errorSampled.files.count + dirs.granted.files.count, 0u);
    }
}

- (void)testRestartReadsNewlyPersistedTimelineWithoutReplayingEveryNotice {
    long long time = [FTDateUtil.processStartTimestamp ft_nanosecondTimeStamp] / NSEC_PER_MSEC + 10000;
    FTReplayTestErrorHistory *history = [FTReplayTestErrorHistory new];
    [self.sharedStorage startWithAuthorization:FTReplayAuthorizationGranted errorHandler:history];
    [self drainFiles];
    NSData *payload = [self segment:@"A" timestamps:@[@(time - 5000)]];
    [self stagePayload:payload inDirectory:self.records.errorSampled epochMillis:time - 5000];
    history.persistedError = time * NSEC_PER_MSEC;
    [self.sharedStorage startWithAuthorization:FTReplayAuthorizationGranted errorHandler:history];
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], @[payload]);
}

- (void)testQueuedExternalImageSurvivesSwitchToErrorSampling {
    [self verifyQueuedImagesAcrossSessionsWithErrorSampling:YES];
}

- (void)testQueuedImagesSurviveSwitchBetweenNormallySampledSessions {
    [self verifyQueuedImagesAcrossSessionsWithErrorSampling:NO];
}

- (void)verifyQueuedImagesAcrossSessionsWithErrorSampling:(BOOL)errorSampled {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    config.initialAuthorization = FTReplayAuthorizationGranted;
    config.sessionReplaySamplingRate = 100;
    config.sessionReplayOnErrorSamplingRate = 0;
    [self.replay startWithSessionReplayConfig:config];
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-A"}];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
    [self drainFiles];

    FTResourcesWriter *native = [[FTResourcesWriter alloc] initWithFeatureScope:[feature valueForKey:@"resourceScope"]];
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    NSData *bytes = [@"external image" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *identifier;
    NSData *segment;
    dispatch_suspend(self.files);
    @try {
        identifier = [self.replay saveExternalImageResourceData:bytes mimeType:@"image/png"];
        XCTAssertNotNil(identifier);
        if (!identifier) return;
        NSDictionary *image = @{@"type":@"image", @"resourceId":identifier};
        NSDictionary *record = @{@"type":@10, @"timestamp":@1000, @"data":@{@"wireframes":@[image]}};
        NSDictionary *payload = @{@"applicationID":@"app", @"sessionID":@"A", @"viewID":@"view-A", @"records":@[record]};
        segment = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
        [self.replay writeExternalSegment:[[NSString alloc] initWithData:segment encoding:NSUTF8StringEncoding] viewID:@"view-A"];
        [native write:@[asset]];
        // Both writers have captured session A before the file queue sees session B.
        dispatch_sync([feature valueForKey:@"processorsQueue"], ^{});
        [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"B", FT_KEY_VIEW_ID:@"view-B",
                                                FT_RUM_KEY_SAMPLED_FOR_ERROR_SESSION:@(errorSampled)}];
        XCTAssertEqual(coordinator.sampleState, errorSampled ? FTRecordingSampleStateError : FTRecordingSampleStateNormal);
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], @[segment]);
    XCTAssertEqual(self.resources.errorSampled.files.count, 0u);
    NSArray *images = [self payloads:self.resources.granted];
    XCTAssertEqual(images.count, errorSampled ? 1u : 2u);
    NSMutableDictionary *stored = [NSMutableDictionary new];
    for (NSData *payload in images) {
        FTEnrichedResource *image = [[FTEnrichedResource alloc] initWithData:payload];
        XCTAssertEqualObjects(image.appId, @"app");
        stored[image.identifier] = image.data;
    }
    XCTAssertEqualObjects(stored[identifier], bytes);
    XCTAssertEqualObjects(stored[asset.identifier], errorSampled ? nil : asset.data);
}

- (void)testExternalImageUsesOrdinaryDirectoryDuringErrorSampling {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
    config.startRecordingImmediately = NO;
    [self.replay startWithSessionReplayConfig:config];
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-A"}];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateError);
    dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
    for (NSNumber *choice in @[@(FTReplayAuthorizationNotGranted), @(FTReplayAuthorizationGranted), @(FTReplayAuthorizationPending)]) {
        [self.replay applyReplayAuthorization:choice.integerValue];
        XCTAssertTrue([coordinator.currentSamplingContext[@"sampled"] boolValue]);
        XCTAssertTrue([coordinator.currentSamplingContext[FT_RUM_KEY_SAMPLED_FOR_ERROR_REPLAY] boolValue]);
        XCTAssertEqualObjects(self.replay.currentExternalRUMContext[FTSessionReplayRUMContextViewIDKey], @"view-A");
        NSData *bytes = [choice.stringValue dataUsingEncoding:NSUTF8StringEncoding];
        [self.replay saveExternalImageResourceData:bytes mimeType:@"image/png"];
        dispatch_sync(processors, ^{});
        [self drainFiles];
        XCTAssertEqual(self.resources.errorSampled.files.count + self.resources.pendingErrorSampled.files.count, 0u);
        if (choice.integerValue == FTReplayAuthorizationNotGranted) {
            XCTAssertEqual(self.resources.granted.files.count + self.resources.pending.files.count, 0u);
        } else {
            FTDirectory *directory = choice.integerValue == FTReplayAuthorizationGranted ? self.resources.granted : self.resources.pending;
            NSArray *entries = [self payloads:directory];
            XCTAssertEqual(entries.count, 1u);
            if (entries.count) XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:entries.firstObject].data, bytes);
        }
    }
}

- (void)testErrorSamplingPromotesResourcesIndependentlyOfSegments {
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self stagePayload:[self encodedResourceForApp:@"expired"]
           inDirectory:self.resources.pendingErrorSampled epochMillis:now - 61000];
    [self stagePayload:[self encodedResourceForApp:@"in-window"]
           inDirectory:self.resources.pendingErrorSampled epochMillis:now - 1000];
    [self stagePayload:[self encodedResourceForApp:@"after-error"]
           inDirectory:self.resources.pendingErrorSampled epochMillis:now + 1000];
    [self.sharedStorage enqueueError:[self errorAt:now]];
    [self.sharedStorage enqueueError:[self errorAt:now]];
    [self drainFiles];

    XCTAssertEqual(self.records.pending.files.count, 0u);
    XCTAssertEqual(self.resources.pendingErrorSampled.files.count, 1u);
    XCTAssertEqual(self.resources.pending.files.count, 1u);
    XCTAssertEqual(self.resources.granted.files.count, 0u);
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:self.resources.pending.files.firstObject.stream];
    NSData *payload = reader.all.firstObject.value;
    XCTAssertNotNil(payload);
    if (payload) XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:payload].appId, @"in-window");

    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    XCTAssertEqual(self.resources.pending.files.count, 0u);
    XCTAssertEqual(self.resources.granted.files.count, 1u);
}

- (void)testFeatureStorageClearOrdersDeletionWithWritesOnItsFileQueue {
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    [writer write:[@"before cleanup" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 1u);

    NSData *nextPayload = [@"after cleanup" dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_suspend(self.files);
    @try {
        XCTestExpectation *returned = [[XCTestExpectation alloc] initWithDescription:@"Feature storage clear returned"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            [self.storage clearAllData];
            [returned fulfill];
        });
        XCTAssertEqual([XCTWaiter waitForExpectations:@[returned] timeout:2], XCTWaiterResultCompleted);
        XCTAssertEqual(self.records.pending.files.count, 1u);
        [writer write:nextPayload];
    } @finally {
        dispatch_resume(self.files);
    }

    [self drainFiles];
    NSArray<FTFile *> *files = self.records.pending.files;
    XCTAssertEqual(files.count, 1u);
    if (files.count != 1) return;
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:files.firstObject.stream];
    NSArray<FTTLV *> *entries = reader.all;
    XCTAssertEqual(entries.count, 1u);
    XCTAssertEqualObjects(entries.firstObject.value, nextPayload);
}

- (void)testClearDiscardsExternalRecordsAndImagesWaitingOnProcessorQueue {
    [self startWithConsent:FTReplayAuthorizationGranted];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    for (id store in [[self.replay valueForKey:@"stores"] allValues]) {
        [[store valueForKey:@"upload"] cancel];
    }
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"session", FT_KEY_VIEW_ID:@"view-A"}];
    [self drainMainQueue];
    dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
    NSData *image = [@"uncached image" dataUsingEncoding:NSUTF8StringEncoding];
    __block NSString *imageID;
    dispatch_suspend(processors);
    @try {
        [self.replay writeExternalSegment:@"old record" viewID:@"view-A"];
        imageID = [self.replay saveExternalImageResourceData:image mimeType:@"image/png"];
        XCTAssertNotNil(imageID);
        [self clearRuntime:self.replay expecting:YES];
    } @finally {
        dispatch_resume(processors);
    }
    dispatch_sync(processors, ^{});
    [self drainFiles];
    XCTAssertEqual([self payloads:self.records.granted].count, 0u);
    XCTAssertEqual([self payloads:self.resources.granted].count, 0u);

    [self.replay writeExternalSegment:@"fresh record" viewID:@"view-A"];
    XCTAssertEqualObjects([self.replay saveExternalImageResourceData:image mimeType:@"image/png"], imageID);
    dispatch_sync(processors, ^{});
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], (@[[@"fresh record" dataUsingEncoding:NSUTF8StringEncoding]]));
    NSArray *images = [self payloads:self.resources.granted];
    XCTAssertEqual(images.count, 1u);
    XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:images.firstObject].identifier, imageID);
}

#if TARGET_OS_IOS
- (void)testDelayedTouchKeepsItsEventTimeAcrossClear {
    FTReplayTestTouchEvent *event = [FTReplayTestTouchEvent new];
    event.keyWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 120, 120)];
    event.finger = [FTReplayTestTouch new];
    event.finger.target = [UIView new];
    [event.keyWindow addSubview:event.finger.target];
    FTSessionReplayTouches *input = [[FTSessionReplayTouches alloc] initWithWindowObserver:(id)event];
    [input startMonitoringTouches];
    @try {
        NSTimeInterval originalTime = FTDateUtil.systemUptime - 1;
        event.timestamp = originalTime;
        [input handleEvent:(UIEvent *)event dispatchToHost:^{
            [self.replay clearAllSessionReplayData];
            event.timestamp = self.storage.latestClearTime;
        }];
        [self drainFiles];
        NSTimeInterval cutoff = self.storage.latestClearTime;
        FTSRContext *context = [FTSRContext new];
        context.touchPrivacy = FTTouchPrivacyLevelShow;
        FTTouchSnapshot *snapshot = [input takeTouchSnapshotWithContext:context];
        XCTAssertEqual(snapshot.touches.count, 1u);
        XCTAssertEqual(snapshot.touches.firstObject.captureTime, originalTime);
        XCTAssertLessThan(snapshot.touches.firstObject.captureTime, cutoff);

        // An outer dispatch must not collect a second copy after a reentrant restart.
        [input handleEvent:(UIEvent *)event dispatchToHost:^{
            [input stopMonitoringTouches];
            [input startMonitoringTouches];
            [input handleEvent:(UIEvent *)event dispatchToHost:^{}];
        }];
        snapshot = [input takeTouchSnapshotWithContext:context];
        XCTAssertEqual(snapshot.touches.count, 1u);
        XCTAssertEqual(snapshot.touches.firstObject.captureTime, cutoff);
    } @finally {
        [input shutDown];
    }
}
#endif

- (void)testClearRejectsAnOlderNativeFrameAndKeepsOnlyFreshTouches {
    [self startWithConsent:FTReplayAuthorizationGranted];
    id store = [self.replay valueForKey:@"stores"][@"session-replay"];
    [[store valueForKey:@"upload"] cancel];
    FTFeatureStorage *storage = [store valueForKey:@"storage"];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:storage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    dispatch_queue_t processors = dispatch_queue_create("replay.test.clear.frames", DISPATCH_QUEUE_SERIAL);
    FTRecordWriter *writer = [[FTRecordWriter alloc] initWithFeatureScope:scope];
    FTSnapshotProcessor *processor = [[FTSnapshotProcessor alloc] initWithQueue:processors recordWriter:writer
        resourceProcessor:[[FTResourceProcessor alloc] initWithQueue:processors
            resourceWriter:[[FTResourcesWriter alloc] initWithFeatureScope:scope]]];

    FTTouchCircle *(^makeTouch)(NSTimeInterval, long long, CGFloat) =
        ^FTTouchCircle *(NSTimeInterval uptime, long long timestamp, CGFloat x) {
        FTTouchCircle *touch = [FTTouchCircle new];
        touch.captureTime = uptime;
        touch.timestamp = timestamp;
        touch.phase = TouchMoved;
        touch.position = CGPointMake(x, 22);
        return touch;
    };
    void (^capture)(NSTimeInterval, NSInteger, NSArray<FTTouchCircle *> *) =
        ^(NSTimeInterval uptime, NSInteger second, NSArray<FTTouchCircle *> *touches) {
        FTSRContext *context = [FTSRContext new];
        context.applicationID = @"app";
        context.sessionID = @"session";
        context.viewID = @"view-A";
        context.date = [NSDate dateWithTimeIntervalSince1970:second];
        FTViewTreeSnapshot *frame = [FTViewTreeSnapshot new];
        frame.context = context;
        frame.date = context.date;
        frame.captureTime = uptime;
        frame.viewportSize = CGSizeMake(300, 600);
        frame.nodes = @[];
        [processor process:frame touchSnapshot:[[FTTouchSnapshot alloc] initWithTouches:touches]];
    };

    NSTimeInterval oldTime = FTDateUtil.systemUptime - 1;
    FTTouchCircle *oldTouch = makeTouch(oldTime, 1000, 10);
    dispatch_suspend(processors);
    @try {
        capture(oldTime, 1, @[oldTouch]);
        [self clearRuntime:self.replay expecting:YES];
    } @finally {
        dispatch_resume(processors);
    }
    dispatch_sync(processors, ^{});
    [self drainFiles];
    XCTAssertEqual([self payloads:self.records.granted].count, 0u);

    NSTimeInterval cutoff = storage.latestClearTime;
    XCTAssertTrue(cutoff > oldTime);
    capture(cutoff, 2, @[oldTouch, makeTouch(cutoff, 2000, 20)]);
    dispatch_sync(processors, ^{});
    [self drainFiles];
    NSArray<NSData *> *stored = [self payloads:self.records.granted];
    XCTAssertEqual(stored.count, 1u);
    if (!stored.count) return;
    NSArray *records = [NSJSONSerialization JSONObjectWithData:stored.firstObject options:0 error:nil][@"records"];
    XCTAssertEqualObjects([records valueForKey:@"type"], (@[@4, @6, @10, @11]));
    XCTAssertEqualObjects([records valueForKey:@"timestamp"], (@[@2000, @2000, @2000, @2000]));
    XCTAssertEqualObjects(records.lastObject[@"data"][@"x"], @20);
}

- (void)testClearRejectsAnOlderImageBeforeReservingItsIdentifier {
    [self startWithConsent:FTReplayAuthorizationGranted];
    id store = [self.replay valueForKey:@"stores"][@"session-replay-resources"];
    [[store valueForKey:@"upload"] cancel];
    FTFeatureStorage *storage = [store valueForKey:@"storage"];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:storage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *image = [self resourceForApp:@"app"];
    image.captureTime = FTDateUtil.systemUptime - 1;
    [writer write:@[image]];
    [self drainFiles];
    XCTAssertEqual([self payloads:self.resources.granted].count, 1u);

    dispatch_suspend(self.files);
    @try {
        [self.replay clearAllSessionReplayData];
        XCTAssertFalse([writer canSkipEncodingResource:image]);
        [writer write:@[image]];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    XCTAssertEqual([self payloads:self.resources.granted].count, 0u);
    XCTAssertFalse([writer canSkipEncodingResource:image]);
    image.captureTime = storage.latestClearTime;
    XCTAssertNil([image toDictionary][@"captureTime"]);
    [writer write:@[image, image]];
    [self drainFiles];
    XCTAssertEqual([self payloads:self.resources.granted].count, 1u);
}

- (void)testActiveClearResetsScheduledImagesAndPreservesRecording {
    [self startWithConsent:FTReplayAuthorizationPending];
    [self drainFiles];
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];

    NSDictionary *features = [self.replay valueForKey:@"features"];
    FTSessionReplayFeature *feature = features[@"session-replay"];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    FTReplayTestScheduler *scheduler = [FTReplayTestScheduler new];
    FTReplayContextRecorder *recorder = [FTReplayContextRecorder new];
    [coordinator.scheduler stop];
    coordinator.scheduler = scheduler;
    coordinator.recorder = recorder;
    [coordinator handleRUMContextMessage:@{
        FT_APP_ID: @"app", FT_RUM_KEY_SESSION_ID: @"session", FT_KEY_VIEW_ID: @"view"
    }];
    [scheduler.queue drain];
    XCTAssertTrue(scheduler.running);

    NSDictionary *stores = [self.replay valueForKey:@"stores"];
    id recordStore = stores[@"session-replay"];
    id resourceStore = stores[@"session-replay-resources"];
    FTFeatureUpload *recordsUploader = [recordStore valueForKey:@"upload"];
    FTFeatureUpload *resourcesUploader = [resourceStore valueForKey:@"upload"];
    XCTAssertNotNil(recordsUploader);
    XCTAssertNotNil(resourcesUploader);
    FTFeatureStorage *registeredResourceStorage = [resourceStore valueForKey:@"storage"];
    XCTAssertEqual(registeredResourceStorage.resourceAvailabilityStore, self.sharedStorage.resourceAvailabilityStore);
    XCTAssertEqual([resourcesUploader valueForKey:@"resourceAvailabilityStore"], self.sharedStorage.resourceAvailabilityStore);

    FTSessionReplayTouches *touches = [coordinator valueForKey:@"touches"];
    NSMutableArray *bufferedTouches = [touches valueForKey:@"touches"];
    [bufferedTouches addObject:[FTTouchCircle new]];
    dispatch_sync(self.files, ^{
        [[registeredResourceStorage valueForKey:@"scheduledIdentifiers"] addObject:@"old-resource"];
    });
    FTReplayAuthorizationState *state = self.sharedStorage.authorizationState;
    BOOL wasCollectionAllowed = state.collectionAllowed;
    FTFeatureStorage *registeredStorage = [recordStore valueForKey:@"storage"];
    id<FTWriter> activeWriter = [registeredStorage writerForSampleState:FTRecordingSampleStateNormal];
    NSData *oldPayload = [@"old" dataUsingEncoding:NSUTF8StringEncoding];
    [activeWriter write:oldPayload];
    [self drainFiles];
    XCTAssertEqual(self.records.pending.files.count, 1u);

    NSUInteger storageCreations = self.sharedStorage.storageCreations;
    NSData *newPayload = [@"written after cleanup" dataUsingEncoding:NSUTF8StringEncoding];
    [self.replay clearAllSessionReplayData];
    [activeWriter write:newPayload];
    [self drainFiles];
    XCTAssertEqual(self.sharedStorage.storageCreations, storageCreations);
    XCTAssertEqual([recordStore valueForKey:@"upload"], recordsUploader);
    XCTAssertEqual([resourceStore valueForKey:@"upload"], resourcesUploader);
    [self drainMainQueue];
    [scheduler.queue drain];

    XCTAssertEqual([recordStore valueForKey:@"upload"], recordsUploader);
    XCTAssertEqual([resourceStore valueForKey:@"upload"], resourcesUploader);
    XCTAssertEqualObjects([recordsUploader valueForKey:@"cancelled"], @NO);
    XCTAssertEqualObjects([resourcesUploader valueForKey:@"cancelled"], @NO);
    XCTAssertEqual(state.collectionAllowed, wasCollectionAllowed);
    XCTAssertEqualObjects([registeredResourceStorage valueForKey:@"scheduledIdentifiers"], [NSSet set]);
    XCTAssertEqual(bufferedTouches.count, 1u);
    XCTAssertEqual(recorder.fullSnapshotRequests, 0u);
    XCTAssertTrue(scheduler.running);
    XCTAssertEqual(recorder.captures.count, 0u);

    XCTAssertEqual(self.records.pending.files.count, 1u);
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:self.records.pending.files.firstObject.stream];
    NSArray<FTTLV *> *entries = reader.all;
    XCTAssertEqual(entries.count, 1u);
    XCTAssertEqualObjects(entries.firstObject.value, newPayload);

    scheduler.capture();
    XCTAssertEqual(recorder.captures.count, 1u);
    [self.replay shutDown];
    [scheduler.queue drain];
}

- (void)testLocalImageWritesAreNotRestoredAsServerConfirmations {
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    dispatch_apply(10, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(size_t index) {
        [writer write:@[asset]];
    });
    [self drainFiles];
    XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.granted.files.firstObject.stream] all].count, 1u);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:
        [self.root.url URLByAppendingPathComponent:@"ft-resource-availability.json"].path]);
    NSString *legacy = [NSString stringWithFormat:@"%d/session-replay-resources/ft-known-resources", DataStoreDefaultKeyVersion];
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:[self.root.url URLByAppendingPathComponent:legacy].path]);
    [self setStorageAuthorization:FTReplayAuthorizationNotGranted];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [writer write:@[asset]];
    [self drainFiles];
    XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.granted.files.firstObject.stream] all].count, 1u);

    FTFeatureStorage *fresh = [self.sharedStorage storageForFeature:@"session-replay-resources" performance:self.performance];
    FTFeatureScope *nextScope = [[FTFeatureScope alloc] initWithStorage:fresh
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *restarted = [[FTResourcesWriter alloc] initWithFeatureScope:nextScope];
    [restarted write:@[asset]];
    [self drainFiles];
    NSUInteger total = 0;
    for (FTFile *file in self.resources.granted.files) {
        total += [[FTTLVReader alloc] initWithStream:file.stream].all.count;
    }
    XCTAssertEqual(total, 2u);
}

- (void)testFailedResourceAppendCanRetryWithoutWaitingForReceipt {
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:self.resourceStorage
        sampleStateProvider:^{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    NSMutableArray *receipts = [NSMutableArray new];
    void (^submit)(void) = ^{
        [writer writeAdmittedResource:asset admission:^BOOL{ return YES; }
            completion:^(BOOL ok) { [receipts addObject:@(ok)]; }];
    };
    // Hold receipts until both the failure and the new registration have completed.
    [self.resourceStorage performContextOperation:^{
        asset.data = [NSMutableData dataWithLength:FT_MAX_DATA_LENGTH + 1];
        submit();
        [self.resourceStorage updateSampleState:FTRecordingSampleStateError];
        [self.resourceStorage updateSampleState:FTRecordingSampleStateNormal];
        asset.data = [@"retry" dataUsingEncoding:NSUTF8StringEncoding];
        submit();
        [self drainFiles];
        XCTAssertEqual(receipts.count, 0u);
    }];
    [self.resourceStorage performContextOperation:^{}];
    submit();
    [self drainFiles];
    [self.resourceStorage performContextOperation:^{}];
    XCTAssertEqualObjects(receipts, (@[@NO, @YES, @YES]));
    XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.pending.files.firstObject.stream] all].count, 1u);
}

- (void)clearRuntime:(FTRumSessionReplay *)runtime expecting:(BOOL)expected {
    if (![runtime respondsToSelector:@selector(clearAllSessionReplayDataWithCompletion:)]) {
        XCTFail(@"Missing clear completion");
        return;
    }
    XCTestExpectation *finished = [self expectationWithDescription:@"Ordered deletion"];
    finished.assertForOverFulfill = YES;
    __block NSUInteger callbacks = 0;
    [runtime clearAllSessionReplayDataWithCompletion:^(BOOL success) {
        XCTAssertTrue(NSThread.isMainThread);
        XCTAssertEqual(success, expected);
        callbacks++;
        [finished fulfill];
    }];
    XCTAssertEqual(callbacks, 0u);
    [self waitForExpectations:@[finished] timeout:3];
    [self drainMainQueue];
    XCTAssertEqual(callbacks, 1u);
}

- (void)testRequiredStorageFailureLeavesNoRuntimeAndOneRetryPersistsBothPayloads {
    FTReplayStartupTestRuntime *runtime = (FTReplayStartupTestRuntime *)self.replay;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    config.sessionReplaySamplingRate = 100;
    config.sessionReplayOnErrorSamplingRate = 100;
    NSArray *cases = @[@[self.records.granted], @[self.resources.granted],
                       @[self.records.granted, self.resources.granted],
                       @[self.records.errorSampled], @[self.resources.errorSampled]];
    id lifecycle = [FTModuleManager.sharedInstance getRegisterService:@protocol(FTSessionReplayLifecycle)];
    id web = [FTModuleManager.sharedInstance getRegisterService:NSProtocolFromString(@"FTSRWebTrackingProtocol")];
    for (NSArray<FTDirectory *> *directories in cases) {
        NSMutableArray *saved = [NSMutableArray new];
        for (FTDirectory *directory in directories) [saved addObject:[self temporarilyBlockOpeningDirectory:directory]];
        for (NSUInteger attempt = 0; attempt < 2; attempt++) {
            [runtime startWithSessionReplayConfig:config];
            [runtime startRecording];
            [self drainFiles];
            XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
            XCTAssertEqual([[runtime valueForKey:@"stores"] count], 0u);
            XCTAssertEqual([[runtime valueForKey:@"features"] count], 0u);
            XCTAssertEqual(runtime.uploadCreations, 0u);
            XCTAssertEqualObjects([self.sharedStorage valueForKey:@"processStartNanoseconds"], @0);
            XCTAssertEqual([FTModuleManager.sharedInstance getRegisterService:@protocol(FTSessionReplayLifecycle)], lifecycle);
            XCTAssertEqual([FTModuleManager.sharedInstance getRegisterService:NSProtocolFromString(@"FTSRWebTrackingProtocol")], web);
            XCTAssertNil([runtime saveExternalImageResourceData:[NSData dataWithBytes:"a" length:1] mimeType:@"image/png"]);
        }
        [self clearRuntime:runtime expecting:NO];
        [directories enumerateObjectsUsingBlock:^(FTDirectory *directory, NSUInteger i, BOOL *stop) {
            [self restoreDirectory:directory from:saved[i]];
        }];
        if (directories != cases.lastObject) {
            [runtime shutDown];
            [runtime shutDown];
            [self clearRuntime:runtime expecting:YES];
        }
    }
    [self verifyRecoveredRuntime:runtime config:config];
}

- (void)verifyRecoveredRuntime:(FTReplayStartupTestRuntime *)runtime config:(FTSessionReplayConfig *)config {
    [runtime startWithSessionReplayConfig:config];
    FTSessionReplayFeature *feature = [runtime valueForKey:@"sessionReplayFeature"];
    XCTAssertNotNil(feature);
    if (!feature) return;
    [runtime startWithSessionReplayConfig:config];
    XCTAssertEqual(feature, [runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqual(runtime.uploadCreations, 2u);
    for (id store in [[runtime valueForKey:@"stores"] allValues]) [[store valueForKey:@"upload"] cancel];
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"session", FT_KEY_VIEW_ID:@"view-A"}];
    [self drainMainQueue];
    NSData *image = [@"image" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *identifier = [runtime saveExternalImageResourceData:image mimeType:@"image/png"];
    XCTAssertEqualObjects(identifier, @"78805a221a988e79ef3f42d7c5bfd418");
    NSString *template = [[NSString alloc] initWithData:[self segment:@"session" timestamps:@[@1000]] encoding:NSUTF8StringEncoding];
    NSString *segment = [template stringByReplacingOccurrencesOfString:@"image-content-id" withString:@"78805a221a988e79ef3f42d7c5bfd418"];
    [runtime writeExternalSegment:segment viewID:@"view-A"];
    dispatch_sync([feature valueForKey:@"processorsQueue"], ^{});
    dispatch_sync([runtime valueForKeyPath:@"replayStorage.contextQueue"], ^{});
    dispatch_sync([runtime valueForKeyPath:@"replayStorage.filesQueue"], ^{});
    FTCoreDirectory *core = [runtime valueForKey:@"coreDirectory"];
    NSArray *segments = [self payloads:[core featureDirectoriesForFeatureName:@"session-replay"].granted];
    NSArray *images = [self payloads:[core featureDirectoriesForFeatureName:@"session-replay-resources"].granted];
    XCTAssertEqualObjects(segments, (@[[segment dataUsingEncoding:NSUTF8StringEncoding]]));
    XCTAssertEqual(images.count, 1u);
    if (images.count) {
        FTEnrichedResource *stored = [[FTEnrichedResource alloc] initWithData:images.firstObject];
        XCTAssertEqualObjects(stored.identifier, identifier);
        XCTAssertEqualObjects(stored.data, image);
    }
    [runtime shutDown];
}

- (void)testResourceConstructionFailureInvalidatesPreparedRecordAndRetries {
    self.sharedStorage.failResourceCreation = YES;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    [self.replay startWithSessionReplayConfig:config];
    [self drainFiles];
    XCTAssertTrue(self.sharedStorage.preparedRecord.invalidated);
    XCTAssertNil([self.replay valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqualObjects([self.sharedStorage valueForKey:@"processStartNanoseconds"], @0);
    XCTAssertEqual(((FTReplayStartupTestRuntime *)self.replay).uploadCreations, 0u);
    self.sharedStorage.failResourceCreation = NO;
    [self verifyRecoveredRuntime:(FTReplayStartupTestRuntime *)self.replay config:config];
}

- (void)testStartupBuildsEachStoreOnTheCallerBeforePublishingReplay {
    FTReplayDelayedDirectory *directory = [[FTReplayDelayedDirectory alloc] initWithDirectory:self.root];
    [self installProcessStorage:directory];
    FTReplayStartupTestRuntime *runtime = (FTReplayStartupTestRuntime *)self.replay;
    FTCountingReplayStorage *storage = self.sharedStorage;
    NSUInteger initialCount = storage.storageCreations;
    __block NSUInteger calls = 0;
    NSThread *caller = NSThread.currentThread;
    directory.onPrepare = ^{
        XCTAssertEqual(NSThread.currentThread, caller);
        XCTAssertEqual(storage.storageCreations, initialCount + calls);
        calls++;
    };
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    __weak FTReplayStartupTestRuntime *weakRuntime = runtime;
    runtime.beforeActivation = ^{
        XCTAssertEqual(storage.storageCreations, initialCount + 2);
        XCTAssertNotEqual([modules getRegisterService:@protocol(FTSessionReplayLifecycle)], weakRuntime);
    };
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    XCTAssertTrue(NSThread.isMainThread);
    [runtime startWithSessionReplayConfig:config];
    FTSessionReplayFeature *feature = [runtime valueForKey:@"sessionReplayFeature"];
    XCTAssertNotNil(feature);
    XCTAssertEqual([modules getRegisterService:@protocol(FTSessionReplayLifecycle)], runtime);
    [runtime startWithSessionReplayConfig:config];
    XCTAssertEqual(feature, [runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqual(calls, 2u);
    XCTAssertEqual(runtime.uploadCreations, 2u);
    directory.onPrepare = nil;
}

- (void)testCoreRestartBeforeLifecycleRegistrationRetiresTheActivatingFeature {
    [self verifyShutdownBeforeActivationThroughCore:YES];
}

- (void)testReplayShutdownBeforeLifecycleRegistrationRetiresTheActivatingFeature {
    [self verifyShutdownBeforeActivationThroughCore:NO];
}

- (void)verifyShutdownBeforeActivationThroughCore:(BOOL)throughCore {
    FTSDKConfig *sdk = [[FTSDKConfig alloc] initWithDatakitUrl:@"http://127.0.0.1:1"];
    sdk.autoSync = NO;
    sdk.enableDataFilter = NO;
    [FTSDKAgent startWithConfigOptions:sdk];
    [self addTeardownBlock:^{ [FTSDKAgent shutDown]; }];
    FTReplayStartupTestRuntime *runtime = (FTReplayStartupTestRuntime *)self.replay;
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    id lifecycle = [modules getRegisterService:@protocol(FTSessionReplayLifecycle)];
    id web = [modules getRegisterService:NSProtocolFromString(@"FTSRWebTrackingProtocol")];
    __weak FTReplayStartupTestRuntime *weakRuntime = runtime;
    runtime.beforeActivation = ^{
        if (throughCore) {
            [FTSDKAgent shutDown];
            [FTSDKAgent startWithConfigOptions:sdk];
        } else {
            [weakRuntime shutDown];
        }
    };
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    [runtime startWithSessionReplayConfig:config];
    [self drainFiles];
    XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqual([[runtime valueForKey:@"stores"] count], 0u);
    XCTAssertEqual(runtime.uploadCreations, 0u);
    XCTAssertEqualObjects([self.sharedStorage valueForKey:@"processStartNanoseconds"], @0);
    XCTAssertEqual([modules getRegisterService:@protocol(FTSessionReplayLifecycle)], lifecycle);
    XCTAssertEqual([modules getRegisterService:NSProtocolFromString(@"FTSRWebTrackingProtocol")], web);
    [runtime startWithSessionReplayConfig:config];
    XCTAssertNotNil([runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqual([[runtime valueForKey:@"stores"] count], 2u);
    XCTAssertEqual([modules getRegisterService:@protocol(FTSessionReplayLifecycle)], runtime);
    [FTSDKAgent shutDown];
    XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
}

- (void)testCoreShutdownDuringFirstUploadCreationCannotReviveReplay {
    FTSDKConfig *sdk = [[FTSDKConfig alloc] initWithDatakitUrl:@"http://127.0.0.1:1"];
    sdk.autoSync = NO;
    sdk.enableDataFilter = NO;
    [FTSDKAgent startWithConfigOptions:sdk];
    [self addTeardownBlock:^{ [FTSDKAgent shutDown]; }];
    FTReplayStartupTestRuntime *runtime = (FTReplayStartupTestRuntime *)self.replay;
    __weak FTReplayStartupTestRuntime *weakRuntime = runtime;
    __block NSDictionary *retired;
    runtime.beforeFirstUpload = ^{
        retired = [weakRuntime valueForKey:@"stores"];
        [FTSDKAgent shutDown];
        [FTSDKAgent startWithConfigOptions:sdk];
    };
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    [runtime startWithSessionReplayConfig:config];
    XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqual([[runtime valueForKey:@"stores"] count], 0u);
    XCTAssertEqual(runtime.uploadCreations, 1u);
    XCTAssertEqual(retired.count, 2u);
    for (id store in retired.allValues) XCTAssertTrue([[store valueForKey:@"storage"] invalidated]);
    XCTAssertEqualObjects([retired[@"session-replay"] valueForKeyPath:@"upload.cancelled"], @YES);
    XCTAssertNil([retired[@"session-replay-resources"] valueForKey:@"upload"]);
    [runtime startWithSessionReplayConfig:config];
    XCTAssertNotNil([runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertEqual(runtime.uploadCreations, 3u);
    [FTSDKAgent shutDown];
    XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
}

- (void)testShutdownDuringDirectoryPreparationRetiresOnlyThatStart {
    [self verifyRetiredStartupThroughCore:NO];
}

- (void)testCoreRestartDuringFirstDirectoryPreparationCannotPublishOldRuntime {
    [self verifyRetiredStartupThroughCore:YES];
}

- (void)verifyRetiredStartupThroughCore:(BOOL)throughCore {
    FTSDKConfig *sdk = [[FTSDKConfig alloc] initWithDatakitUrl:@"http://127.0.0.1:9529"];
    sdk.autoSync = NO;
    sdk.enableDataFilter = NO;
    if (throughCore) {
        [FTSDKAgent startWithConfigOptions:sdk];
        [self addTeardownBlock:^{ [FTSDKAgent shutDown]; }];
    }
    FTReplayDelayedDirectory *directory = [[FTReplayDelayedDirectory alloc] initWithDirectory:self.root];
    [self installProcessStorage:directory];
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    XCTestExpectation *returned = [self expectationWithDescription:@"Old startup returned"];
    directory.onPrepare = ^{
        XCTAssertFalse(NSThread.isMainThread);
        dispatch_semaphore_signal(entered);
        XCTAssertEqual(dispatch_semaphore_wait(release, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0L);
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
        [returned fulfill];
    });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)), 0L);
    if (throughCore) {
        [FTSDKAgent shutDown];
        [FTSDKAgent startWithConfigOptions:sdk];
    } else {
        [self.replay shutDown];
    }
    directory.onPrepare = nil;
    dispatch_semaphore_signal(release);
    [self waitForExpectations:@[returned] timeout:3];
    XCTAssertNil([self.replay valueForKey:@"sessionReplayFeature"]);
    [self drainFiles];
    XCTAssertEqualObjects([self.sharedStorage valueForKey:@"processStartNanoseconds"], @0);
    [self verifyRecoveredRuntime:(FTReplayStartupTestRuntime *)self.replay config:[FTSessionReplayConfig new]];
}

- (void)testInaccessibleChildWithHistoryMustNotReportSuccessfulClear {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *url = self.records.granted.url;
    NSURL *marker = [url URLByAppendingPathComponent:@"preserved"];
    XCTAssertTrue([NSData.data writeToURL:marker atomically:YES]);
    XCTAssertTrue([fm setAttributes:@{NSFilePosixPermissions:@0000} ofItemAtPath:url.path error:nil]);
    @try {
        [self clearRuntime:self.replay expecting:NO];
    } @finally {
        XCTAssertTrue([fm setAttributes:@{NSFilePosixPermissions:@0700} ofItemAtPath:url.path error:nil]);
    }
    XCTAssertTrue([fm fileExistsAtPath:marker.path]);
    [self clearRuntime:self.replay expecting:YES];
    XCTAssertFalse([fm fileExistsAtPath:marker.path]);
}

- (void)testSymlinkRootIsNeverUsedForRecordingOrDeletion {
    NSURL *link = [self.root.url URLByAppendingPathComponent:@"link"];
    FTDirectory *target = [self.root createSubdirectoryWithPath:@"outside"];
    XCTAssertTrue([NSFileManager.defaultManager createSymbolicLinkAtURL:link withDestinationURL:target.url error:nil]);
    FTRumSessionReplay *runtime = [FTReplayStartupTestRuntime new];
    FTDirectory *root = [[FTDirectory alloc] initWithUrl:link];
    [runtime setValue:[[FTCoreDirectory alloc] initWithDirectory:root] forKey:@"coreDirectory"];
    [runtime startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
    [runtime shutDown];
    [self clearRuntime:runtime expecting:NO];
    XCTAssertEqual(target.files.count, 0u);
}

- (void)testColdRootFailureRetriesOnSameRuntimeWithoutCore {
    NSString *path = [self.root.url.lastPathComponent stringByAppendingPathComponent:@"com.ft"];
    NSURL *url = [self.root.url URLByAppendingPathComponent:@"com.ft"];
    NSFileManager *fm = NSFileManager.defaultManager;
    XCTAssertTrue([NSData.data writeToURL:url atomically:YES]);
    FTReplayStartupTestRuntime *runtime = [FTReplayStartupTestRuntime new];
    [runtime setValue:[[FTCoreDirectory alloc] initWithSubdirectoryPath:path] forKey:@"coreDirectory"];
    [self clearRuntime:runtime expecting:NO];
    FTReplayStorage *storage = [runtime valueForKey:@"replayStorage"];
    [self clearRuntime:runtime expecting:NO];
    [runtime shutDown];
    [self clearRuntime:runtime expecting:NO];
    XCTAssertTrue([fm removeItemAtURL:url error:nil]);
    [self clearRuntime:runtime expecting:YES];
    NSURL *records = [url URLByAppendingPathComponent:@"session-replay"];
    NSURL *history = [records URLByAppendingPathComponent:@"history"];
    XCTAssertTrue([fm createDirectoryAtURL:records withIntermediateDirectories:YES attributes:nil error:nil]);
    XCTAssertTrue([NSData.data writeToURL:history atomically:YES]);
    XCTAssertTrue([fm setAttributes:@{NSFilePosixPermissions:@0000} ofItemAtPath:url.path error:nil]);
    @try {
        [self clearRuntime:runtime expecting:NO];
    } @finally {
        XCTAssertTrue([fm setAttributes:@{NSFilePosixPermissions:@0700} ofItemAtPath:url.path error:nil]);
    }
    XCTAssertTrue([fm fileExistsAtPath:history.path]);
    [self clearRuntime:runtime expecting:YES];
    XCTAssertFalse([fm fileExistsAtPath:history.path]);
    [self clearRuntime:runtime expecting:YES];
    XCTAssertTrue([fm removeItemAtURL:url error:nil]);
    XCTAssertTrue([NSData.data writeToURL:url atomically:YES]);
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.startRecordingImmediately = NO;
    [runtime startWithSessionReplayConfig:config];
    XCTAssertNil([runtime valueForKey:@"sessionReplayFeature"]);
    XCTAssertTrue([fm removeItemAtURL:url error:nil]);
    [self verifyRecoveredRuntime:runtime config:config];
    XCTAssertEqual([runtime valueForKey:@"replayStorage"], storage);
}

- (void)testClearFailureAttemptsRemainingPathsAndAllowsAccountSwitchAfterRetry {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self seedBothErrorCaches];
    FTSessionReplayFeature *old = [self.replay valueForKey:@"sessionReplayFeature"];
    dispatch_queue_t processors = [old valueForKey:@"processorsQueue"];
    [self.sharedStorage.resourceAvailabilityStore recordCheckResults:@{@"confirmed":@YES}
        checkURL:[NSURL URLWithString:@"https://example.invalid/check"]];
    [self drainFiles];
    NSURL *snapshot = [self.root.url URLByAppendingPathComponent:@"ft-resource-availability.json"];
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:snapshot.path]);
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pendingErrorSampled];
    dispatch_suspend(processors);
    @try {
        FTRecordingCoordinator *coordinator = [old valueForKey:@"recordingCoordinator"];
        [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-A"}];
        [old writeExternalSegment:@"retired" viewID:@"view-A"];
        NSString *identifier = [old saveExternalImageResourceData:[@"image" dataUsingEncoding:NSUTF8StringEncoding] mimeType:@"image/png"];
        XCTAssertEqualObjects(identifier, @"78805a221a988e79ef3f42d7c5bfd418");
        [self.replay shutDown];
        [self clearRuntime:self.replay expecting:NO];
        XCTAssertNil([self.replay valueForKey:@"sessionReplayFeature"]);
        XCTAssertEqual(self.records.errorSampled.files.count, 0u);
        XCTAssertEqual(self.resources.pendingErrorSampled.files.count + self.resources.errorSampled.files.count, 0u);
        XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:snapshot.path]);
        [self restoreDirectory:self.records.pendingErrorSampled from:saved];
        [self clearRuntime:self.replay expecting:YES];
        [self clearRuntime:self.replay expecting:YES];
        XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:snapshot.path]);
        [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    } @finally {
        dispatch_resume(processors);
    }
    dispatch_sync(processors, ^{});
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.granted.files.count + dirs.pending.files.count, 0u);
        XCTAssertEqual(dirs.pendingErrorSampled.files.count + dirs.errorSampled.files.count, 0u);
    }
}

- (void)testFailedIndexPreservesConfirmationsAndDoesNotDisturbRUM {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    dependencies.appId = @"app";
    dependencies.sampleRate = 100;
    FTReplayTestRUMWriter *writer = [FTReplayTestRUMWriter new];
    dependencies.writer = writer;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
    [rum startViewWithName:@"ordinary"];
    [rum syncProcess];
    [self.sharedStorage.resourceAvailabilityStore recordCheckResults:@{@"asset":@YES}
        checkURL:[NSURL URLWithString:@"https://example.invalid/check"]];
    [self drainFiles];
    NSURL *index = [self.root.url URLByAppendingPathComponent:@"ft-resource-availability.json"];
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:index.path]);
    self.sharedStorage.failIndexRemoval = YES;
    [self clearRuntime:self.replay expecting:NO];
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:index.path]);
    self.sharedStorage.failIndexRemoval = NO;
    [self clearRuntime:self.replay expecting:YES];
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:index.path]);
    long long time = [NSDate.date ft_nanosecondTimeStamp];
    [rum addErrorWithType:@"test" stateStr:@"run" message:@"After clear" stack:@"stack" property:nil time:time];
    [rum syncProcess];
    XCTAssertEqual(writer.lastError.time, time);
    XCTAssertEqualObjects(writer.lastError.tags[FT_KEY_VIEW_NAME], @"ordinary");
    [rum shutDown];
}

- (void)testClearContinuesWhenGrantedDirectoryCannotOpen {
    [self seedBothErrorCaches];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.granted];
    [self clearRuntime:self.replay expecting:NO];
    XCTAssertEqual(self.records.errorSampled.files.count + self.records.pendingErrorSampled.files.count, 0u);
    XCTAssertEqual(self.resources.errorSampled.files.count + self.resources.pendingErrorSampled.files.count, 0u);
    [self restoreDirectory:self.records.granted from:saved];
    [self clearRuntime:self.replay expecting:YES];
}

- (void)testClearAllowsOneFreshImageAppendForEachSelector {
    [self startWithConsent:FTReplayAuthorizationPending];
    FTFeatureStorage *storage = [[self.replay valueForKey:@"stores"][@"session-replay-resources"] valueForKey:@"storage"];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:storage
        sampleStateProvider:^FTRecordingSampleState{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *image = [self resourceForApp:@"app"];
    [writer write:@[image]];
    [self drainFiles];
    XCTAssertEqual([self payloads:self.resources.pending].count, 1u);
    for (NSUInteger pass = 0; pass < 3; pass++) {
        if (pass == 0) [self.replay clearAllSessionReplayData];
        if (pass == 1) [self clearRuntime:self.replay expecting:YES];
        if (pass == 2) [self.replay clearAllSessionReplayDataWithCompletion:nil];
        [self drainFiles];
        XCTAssertEqual([self payloads:self.resources.pending].count, 0u);
        XCTAssertFalse([writer canSkipEncodingResource:image]);
        [writer write:@[image, image]];
        [self drainFiles];
        XCTAssertEqual([self payloads:self.resources.pending].count, 1u);
    }
}

- (void)testClearWorksBeforeInitializingReplay {
    FTDirectory *coldRoot = [self.root createSubdirectoryWithPath:@"cold"];
    FTCoreDirectory *core = [[FTCoreDirectory alloc] initWithDirectory:coldRoot];
    FTFeatureDirectories *records = [core featureDirectoriesForFeatureName:@"session-replay"];
    FTFeatureDirectories *resources = [core featureDirectoriesForFeatureName:@"session-replay-resources"];
    FTDirectory *resourceIndexParent = [coldRoot createSubdirectoryWithPath:[NSString stringWithFormat:@"%d", DataStoreDefaultKeyVersion]];
    NSURL *resourceIndex = [resourceIndexParent.url URLByAppendingPathComponent:@"session-replay-resources"];
    NSData *payload = [@"cached" dataUsingEncoding:NSUTF8StringEncoding];
    for (FTDirectory *directory in @[records.pending, records.granted, records.errorSampled, records.pendingErrorSampled,
                                     resources.pending, resources.granted, resources.errorSampled, resources.pendingErrorSampled]) {
        XCTAssertTrue([payload writeToURL:[directory.url URLByAppendingPathComponent:@"cached"] atomically:YES]);
        XCTAssertEqual(directory.files.count, 1u);
    }
    XCTAssertTrue([payload writeToURL:resourceIndex atomically:YES]);

    FTRumSessionReplay *runtime = [FTReplayStartupTestRuntime new];
    [runtime setValue:core forKey:@"coreDirectory"];
    XCTAssertNil([runtime valueForKey:@"replayStorage"]);
    [self clearRuntime:runtime expecting:YES];
    FTReplayStorage *storage = [runtime valueForKey:@"replayStorage"];
    dispatch_queue_t files = [storage valueForKey:@"filesQueue"];
    XCTAssertNotNil(files);
    if (!files) return;
    dispatch_sync(files, ^{});
    [self drainMainQueue];
    for (FTDirectory *directory in @[records.pending, records.granted, records.errorSampled, records.pendingErrorSampled,
                                     resources.pending, resources.granted, resources.errorSampled, resources.pendingErrorSampled]) {
        XCTAssertEqual(directory.files.count, 0u);
    }
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:resourceIndex.path]);
    XCTAssertTrue(self.sharedStorage.authorizationState.collectionAllowed);
}

// Keep the context queue occupied until the lifecycle call returns. The timeout
// releases a regressed synchronous caller so both shutdown and restart are tested.
- (void)checkBusyContextDuring:(NSString *)phase action:(dispatch_block_t)action beforeRelease:(dispatch_block_t)beforeRelease {
    dispatch_queue_t context = [self.sharedStorage valueForKey:@"contextQueue"];
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t returned = dispatch_semaphore_create(0);
    __block BOOL completedWhileBusy = NO;
    dispatch_async(context, ^{
        dispatch_semaphore_signal(entered);
        completedWhileBusy = dispatch_semaphore_wait(returned, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0;
        if (beforeRelease) beforeRelease();
    });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0L);
    action();
    dispatch_semaphore_signal(returned);
    dispatch_sync(context, ^{});
    XCTAssertTrue(completedWhileBusy, @"%@ waited for the Replay context queue", phase);
}

- (void)writePair:(NSString *)marker feature:(FTSessionReplayFeature *)feature {
    FTRecordWriter *records = [[FTRecordWriter alloc] initWithFeatureScope:[feature valueForKey:@"recordScope"]];
    FTResourcesWriter *images = [[FTResourcesWriter alloc] initWithFeatureScope:[feature valueForKey:@"resourceScope"]];
    FTEnrichedResource *asset = [self resourceForApp:@"app"];
    asset.identifier = marker;
    asset.data = [marker dataUsingEncoding:NSUTF8StringEncoding];
    [records write:[self segment:marker timestamps:@[@1234]] forceNewFile:YES];
    [images write:@[asset]];
}

- (FTSessionReplayFeature *)startOfflineExternalSession:(NSString *)session {
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.externalRecorderMode = YES;
    config.sessionReplaySamplingRate = 100;
    [self.replay startWithSessionReplayConfig:config];
    FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
    XCTAssertNotNil(feature);
    [FTModuleManager.sharedInstance syncProcess];
    [self drainMainQueue];
    [self.replay setExternalRecorderActive:YES];
    FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
    [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:session, FT_KEY_VIEW_ID:@"view-A"}];
    XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
    return feature;
}

- (FTReplayObservedScope *)traceExternalRecords:(FTSessionReplayFeature *)feature {
    FTFeatureScope *original = [feature valueForKey:@"recordScope"];
    FTReplayObservedScope *scope = [[FTReplayObservedScope alloc] initWithStorage:original.storage
        sampleStateProvider:[original valueForKey:@"sampleStateProvider"]];
    [feature setValue:scope forKey:@"recordScope"];
    return scope;
}

- (void)useOfflineUploads {
    self.replay = [FTReplayOfflineTestRuntime new];
    [self.replay setValue:self.sharedStorage forKey:@"replayStorage"];
}

- (void)testResumeBatchCanBeDelayedOrRetiredAfterFileSubmission {
    [self useOfflineUploads];
    for (NSNumber *retire in @[@NO, @YES]) {
        FTSessionReplayFeature *feature = [self startOfflineExternalSession:@"A"];
        if (!feature) return;
        FTReplayObservedScope *trace = [self traceExternalRecords:feature];
        FTReplayWriterProbe *writer = [self observe:trace.storage key:@"authorizedWriter"];
        dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
        NSMutableArray *expected = [NSMutableArray new];
        for (NSUInteger i = 0; i < 23; i++) {
            NSData *batch = [self segment:@"A" timestamps:@[@(1000 + i)]];
            [expected addObject:batch];
            [self.replay writeExternalSegment:[[NSString alloc] initWithData:batch encoding:NSUTF8StringEncoding] viewID:@"view-A"];
        }
        dispatch_sync(processors, ^{});
        [self drainFiles];
        XCTAssertEqual(writer.appends, 23u);
        [self.replay stopRecording];
        [self.replay startRecording];
        NSData *resume = [self segment:@"A" timestamps:@[@1023]];
        dispatch_suspend(self.files);
        @try {
            [self.replay writeExternalSegment:[[NSString alloc] initWithData:resume encoding:NSUTF8StringEncoding] viewID:@"view-A"];
            dispatch_sync(processors, ^{});
            XCTAssertEqual(trace.processed, 24u);
            XCTAssertEqual(trace.selected, 24u);
            XCTAssertEqual(trace.submitted, 24u);
            XCTAssertEqual(writer.appends, 23u);
            XCTAssertEqualObjects([NSCountedSet setWithArray:[self payloads:self.records.granted]], [NSCountedSet setWithArray:expected]);
            if (retire.boolValue) [self.replay shutDown];
            else [expected addObject:resume];
        } @finally {
            dispatch_resume(self.files);
        }
        [self drainFiles];
        XCTAssertEqual(writer.appends, expected.count);
        [self.replay shutDown];
        [self drainFiles];
        NSArray *persisted = [self payloads:self.records.granted];
        XCTAssertEqual(persisted.count, expected.count);
        XCTAssertEqualObjects([NSSet setWithArray:persisted], [NSSet setWithArray:expected]);
        [self clearRuntime:self.replay expecting:YES];
        XCTAssertEqual([self payloads:self.records.granted].count, 0u);
    }
}

- (void)testSamplingLossBeforeSelectionAndFailedRecordAppendHaveDistinctOutcomes {
    [self useOfflineUploads];
    for (NSNumber *loseSampling in @[@YES, @NO]) {
        FTSessionReplayFeature *feature = [self startOfflineExternalSession:@"A"];
        if (!feature) return;
        FTReplayObservedScope *trace = [self traceExternalRecords:feature];
        FTReplayWriterProbe *writer = [self observe:trace.storage key:@"authorizedWriter"];
        dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
        [self drainFiles];
        NSURL *saved = loseSampling.boolValue ? nil : [self temporarilyBlockOpeningDirectory:self.records.granted];
        dispatch_suspend(processors);
        @try {
            NSString *imageID = [self.replay saveExternalImageResourceData:[@"image" dataUsingEncoding:NSUTF8StringEncoding] mimeType:@"image/png"];
            XCTAssertEqualObjects(imageID, @"78805a221a988e79ef3f42d7c5bfd418");
            [self.replay writeExternalSegment:[self externalBatchForSession:@"A"] viewID:@"view-A"];
            if (loseSampling.boolValue) {
                FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
                [coordinator handleRUMContextMessage:@{}];
                XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNone);
            }
        } @finally {
            dispatch_resume(processors);
        }
        dispatch_sync(processors, ^{});
        [self drainFiles];
        if (saved) [self restoreDirectory:self.records.granted from:saved];
        XCTAssertEqual(trace.processed, 1u);
        XCTAssertEqual(trace.selected, loseSampling.boolValue ? 0u : 1u);
        XCTAssertEqual(writer.selections, loseSampling.boolValue ? 0u : 1u);
        XCTAssertEqual(writer.appends, 0u);
        XCTAssertEqual([self payloads:self.records.granted].count, 0u);
        XCTAssertEqual([self payloads:self.resources.granted].count, loseSampling.boolValue ? 0u : 1u);
        [self.replay shutDown];
        [self clearRuntime:self.replay expecting:YES];
    }
}

- (NSString *)externalBatchForSession:(NSString *)session {
    NSData *payload = [self segment:session timestamps:@[@1000]];
    NSString *batch = [[NSString alloc] initWithData:payload encoding:NSUTF8StringEncoding];
    return [batch stringByReplacingOccurrencesOfString:@"image-content-id" withString:@"78805a221a988e79ef3f42d7c5bfd418"];
}

- (void)testExternalWriteCheckpoints {
    [self useOfflineUploads];
    for (NSString *stage in @[@"processor", @"encoding", @"context", @"writer", @"files", @"beforeAppend", @"insideAppend", @"completed"]) {
        for (NSString *action in @[@"continue", @"pause", @"view", @"shutdown", @"core", @"restart", @"clear", @"switch"]) {
            @autoreleasepool {
                [self verifyStage:stage action:action];
            }
        }
    }
}

- (void)verifyStage:(NSString *)stage action:(NSString *)action {
    NSString *scenario = [NSString stringWithFormat:@"%@ / %@", stage, action];
    BOOL core = [action isEqual:@"core"];
    BOOL restart = [action isEqual:@"restart"];
    BOOL switchAccount = [action isEqual:@"switch"];
    BOOL clear = [action isEqual:@"clear"] || switchAccount;
    BOOL close = core || restart || switchAccount || [action isEqual:@"shutdown"];
    if (core) {
        FTSDKConfig *sdk = [[FTSDKConfig alloc] initWithDatakitUrl:@"http://127.0.0.1:9529"];
        sdk.autoSync = NO;
        sdk.enableDataFilter = NO;
        [FTSDKAgent startWithConfigOptions:sdk];
    }
    FTSessionReplayFeature *feature = [self startOfflineExternalSession:@"A"];
    if (!feature) return;
    FTReplayObservedScope *trace = [self traceExternalRecords:feature];
    FTReplayWriterProbe *writer = [self observe:trace.storage key:@"authorizedWriter"];
    FTReplayWriterProbe *imageWriter = [self observe:[feature valueForKeyPath:@"resourceScope.storage"] key:@"authorizedWriter"];
    dispatch_queue_t processors = [feature valueForKey:@"processorsQueue"];
    dispatch_queue_t context = [self.sharedStorage valueForKey:@"contextQueue"];
    XCTestExpectation *entered = [[XCTestExpectation alloc] initWithDescription:scenario];
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    dispatch_block_t gate = ^{
        [entered fulfill];
        XCTAssertEqual(dispatch_semaphore_wait(release, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)), 0L, @"%@", scenario);
    };
    BOOL processor = [stage isEqual:@"processor"];
    BOOL encoding = [stage isEqual:@"encoding"];
    BOOL waitingContext = [stage isEqual:@"context"];
    BOOL waitingWriter = [stage isEqual:@"writer"];
    BOOL files = [stage isEqual:@"files"];
    BOOL inside = [stage isEqual:@"insideAppend"];
    BOOL completed = [stage isEqual:@"completed"];
    if (processor) dispatch_async(processors, gate);
    if (encoding) {
        FTReplayObservedImages *images = [[FTReplayObservedImages alloc] initForExternalImagesWithFeatureScope:[feature valueForKey:@"resourceScope"]];
        images.beforeEncoding = gate;
        [feature setValue:images forKey:@"externalResourceWriter"];
    }
    if (waitingContext) {
        // Enqueue the gate after image selection but before record selection.
        trace.onProcessor = ^{ dispatch_async(context, gate); };
    }
    if (waitingWriter) trace.onSelection = gate;
    if (files) dispatch_async(self.files, gate);
    if ([stage isEqual:@"beforeAppend"]) writer.beforeAppend = gate;
    if (inside) {
        FTReplayObservedOrchestrator *orchestrator = [FTReplayObservedOrchestrator new];
        orchestrator.target = [writer.target valueForKey:@"orchestrator"];
        orchestrator.insideAppend = gate;
        [writer.target setValue:orchestrator forKey:@"orchestrator"];
    }
    NSData *bytes = [@"image" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *imageID = [self.replay saveExternalImageResourceData:bytes mimeType:@"image/png"];
    XCTAssertEqualObjects(imageID, @"78805a221a988e79ef3f42d7c5bfd418", @"%@", scenario);
    NSString *segment = [self externalBatchForSession:@"A"];
    [self.replay writeExternalSegment:segment viewID:@"view-A"];
    if (!completed) [self waitForExpectations:@[entered] timeout:5];
    if (completed || files || inside || [stage isEqual:@"beforeAppend"]) dispatch_sync(processors, ^{});
    if (completed || waitingContext || waitingWriter) [self drainFiles];
    XCTestExpectation *cleared = clear ? [self expectationWithDescription:scenario] : nil;
    @try {
        if ([action isEqual:@"pause"]) {
            [self.replay stopRecording];
            [self.replay startRecording];
        } else if ([action isEqual:@"view"]) {
            FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
            [coordinator handleRUMContextMessage:@{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"A", FT_KEY_VIEW_ID:@"view-B"}];
        } else if (core) [FTSDKAgent shutDown];
        else if (close) [self.replay shutDown];
        if (close) XCTAssertTrue(trace.storage.invalidated, @"%@", scenario);
        if (restart) [self startOfflineExternalSession:@"B"];
        if (clear) {
            [self.replay clearAllSessionReplayDataWithCompletion:^(BOOL ok) {
                XCTAssertTrue(ok, @"%@", scenario);
                XCTAssertTrue(NSThread.isMainThread);
                [cleared fulfill];
            }];
        }
    } @finally {
        dispatch_semaphore_signal(release);
    }
    if (clear) [self waitForExpectations:@[cleared] timeout:5];
    if (switchAccount) [self startOfflineExternalSession:@"B"];
    dispatch_sync(processors, ^{});
    dispatch_sync(context, ^{});
    [self drainFiles];
    BOOL committedRecord = !close || inside || completed;
    BOOL committedImage = !close || !(processor || encoding || files);
    if (!clear) {
        XCTAssertEqual(writer.appends, committedRecord ? 1u : 0u, @"%@", scenario);
        XCTAssertEqual(imageWriter.appends, committedImage ? 1u : 0u, @"%@", scenario);
    }
    XCTAssertEqual(trace.processed, 1u, @"%@", scenario);
    BOOL selected = !(close && (processor || encoding || waitingContext));
    XCTAssertEqual(trace.selected, selected ? 1u : 0u, @"%@", scenario);
    XCTAssertEqual(trace.submitted, trace.selected, @"%@", scenario);
    NSArray *records = [self payloads:self.records.granted];
    NSArray *images = [self payloads:self.resources.granted];
    XCTAssertEqualObjects(records, !clear && committedRecord ? @[[segment dataUsingEncoding:NSUTF8StringEncoding]] : @[], @"%@", scenario);
    XCTAssertEqual(images.count, !clear && committedImage ? 1u : 0u, @"%@", scenario);
    if (images.count) XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:images.firstObject].identifier, imageID);
    if (switchAccount) {
        NSString *fresh = [self externalBatchForSession:@"B"];
        XCTAssertEqualObjects([self.replay saveExternalImageResourceData:bytes mimeType:@"image/png"], imageID);
        [self.replay writeExternalSegment:fresh viewID:@"view-A"];
        dispatch_sync([self.replay valueForKeyPath:@"sessionReplayFeature.processorsQueue"], ^{});
        [self drainFiles];
        XCTAssertEqualObjects([self payloads:self.records.granted], @[[fresh dataUsingEncoding:NSUTF8StringEncoding]]);
        NSArray *assets = [self payloads:self.resources.granted];
        XCTAssertEqual(assets.count, 1u);
        if (assets.count) XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:assets.firstObject].identifier, imageID);
    }
    [self.replay shutDown];
    // Drain teardown separately so no queued deletion crosses into the next case.
    __block NSUInteger callbacks = 0;
    [self.replay clearAllSessionReplayDataWithCompletion:^(BOOL success) {
        XCTAssertTrue(NSThread.isMainThread);
        XCTAssertTrue(success, @"%@", scenario);
        callbacks++;
    }];
    [self drainFiles];
    [self drainMainQueue];
    XCTAssertEqual(callbacks, 1u, @"%@", scenario);
}

- (void)checkShutdownAndRestartWithBusyContext:(BOOL)throughCore {
    FTSDKConfig *sdk = [[FTSDKConfig alloc] initWithDatakitUrl:@"http://127.0.0.1:9529"];
    sdk.autoSync = NO;
    sdk.enableDataFilter = NO;
    [self useOfflineUploads];
    if (throughCore) [FTSDKAgent startWithConfigOptions:sdk];
    @try {
        FTSessionReplayConfig *config = [FTSessionReplayConfig new];
        config.startRecordingImmediately = NO;
        config.sessionReplaySamplingRate = 100;
        NSDictionary *view = @{FT_APP_ID:@"app", FT_RUM_KEY_SESSION_ID:@"session", FT_KEY_VIEW_ID:@"view-A"};
        FTSessionReplayFeature *(^start)(void) = ^{
            [self.replay startWithSessionReplayConfig:config];
            FTSessionReplayFeature *feature = [self.replay valueForKey:@"sessionReplayFeature"];
            FTRecordingCoordinator *coordinator = [feature valueForKey:@"recordingCoordinator"];
            [coordinator handleRUMContextMessage:view];
            XCTAssertEqual(coordinator.sampleState, FTRecordingSampleStateNormal);
            return feature;
        };
        FTSessionReplayFeature *old = start();
        FTFeatureStorage *records = [old valueForKeyPath:@"recordScope.storage"];
        FTFeatureStorage *images = [old valueForKeyPath:@"resourceScope.storage"];
        id<FTWriter> recordProxy = [records writerForSampleState:FTRecordingSampleStateNormal];
        id<FTWriter> imageProxy = [images writerForSampleState:FTRecordingSampleStateNormal];
        [self writePair:@"before" feature:old];
        [self.replay applyReplayAuthorization:FTReplayAuthorizationPending];
        [self writePair:@"prior-pending" feature:old];
        [self drainFiles];
        for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
            XCTAssertEqualObjects([self markers:dirs.pending], (@[@"prior-pending"]));
        }
        dispatch_semaphore_t releaseFiles = dispatch_semaphore_create(0);
        dispatch_async(self.files, ^{
            XCTAssertEqual(dispatch_semaphore_wait(releaseFiles, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)), 0L);
        });
        [self writePair:@"queued" feature:old];
        [self checkBusyContextDuring:@"Shutdown" action:^{
            if (throughCore) [FTSDKAgent shutDown];
            else [self.replay shutDown];
        } beforeRelease:^{
            // Let already submitted work reach real writers before the context queue can drain.
            dispatch_semaphore_signal(releaseFiles);
            [self drainFiles];
        }];
        XCTAssertNil([self.replay valueForKey:@"sessionReplayFeature"]);
        XCTAssertTrue(records.invalidated);
        XCTAssertTrue(images.invalidated);
        XCTAssertEqualObjects([self markers:self.records.granted], (@[@"before"]));
        XCTAssertEqualObjects([self markers:self.resources.granted], (@[@"before"]));

        __block FTSessionReplayFeature *fresh;
        [self checkBusyContextDuring:@"Restart" action:^{
            if (throughCore) [FTSDKAgent startWithConfigOptions:sdk];
            fresh = start();
        } beforeRelease:nil];
        XCTAssertNotEqual(old, fresh);
        [self writePair:@"late" feature:old];
        [recordProxy write:[self segment:@"retired" timestamps:@[@1234]]];
        [imageProxy write:[self encodedResourceForApp:@"app"]];
        [self writePair:@"fresh" feature:fresh];
        [self drainFiles];
        for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
            XCTAssertEqualObjects([self markers:dirs.granted], (@[@"before", @"fresh"]));
            XCTAssertEqual(dirs.pending.files.count + dirs.errorSampled.files.count + dirs.pendingErrorSampled.files.count, 0u);
        }
    } @finally {
        if (throughCore) [FTSDKAgent shutDown];
    }
}

- (void)testReplayShutdownAndRestartWithBusyContext {
    [self checkShutdownAndRestartWithBusyContext:NO];
}

- (void)testCoreShutdownAndRestartWithBusyContext {
    [self checkShutdownAndRestartWithBusyContext:YES];
}

- (void)testClearWorksAfterShutdown {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self.replay applyReplayAuthorization:FTReplayAuthorizationGranted];
    [self drainFiles];
    NSDictionary *stores = [self.replay valueForKey:@"stores"];
    FTFeatureStorage *registeredStorage = [stores[@"session-replay"] valueForKey:@"storage"];
    id<FTWriter> writer = [registeredStorage writerForSampleState:FTRecordingSampleStateNormal];
    NSData *data = [@"old" dataUsingEncoding:NSUTF8StringEncoding];
    [writer write:data];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 1u);
    [(id<FTSessionReplayLifecycle>)self.replay shutDown];
    [self clearRuntime:self.replay expecting:YES];
    [self drainFiles];
    [self drainMainQueue];
    [writer write:data];
    [self drainFiles];
    XCTAssertTrue(registeredStorage.invalidated);
    XCTAssertEqual(self.records.granted.files.count, 0u);
    XCTAssertEqual(self.records.pending.files.count, 0u);
    id<FTWriter> newWriter = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    [newWriter write:[@"new" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 1u);
}

- (void)testErrorSamplingRetainsFileWhenMoveFails {
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    NSData *segment = [self segment:@"A" timestamps:@[@(now-1000)]];
    [self setStorageAuthorization:FTReplayAuthorizationGranted];
    [self stagePayload:segment inDirectory:self.records.errorSampled epochMillis:now - 1000];
    NSURL *destination = [NSURL fileURLWithPath:self.records.granted.url.path];
    NSFileManager *manager = NSFileManager.defaultManager;
    XCTAssertTrue([manager removeItemAtURL:destination error:nil]);
    XCTAssertTrue([[NSData data] writeToURL:destination atomically:YES]);
    [self.sharedStorage enqueueError:[self errorAt:now]];
    [self drainFiles];
    XCTAssertEqual(self.records.errorSampled.files.count, 1u);

    XCTAssertTrue([manager removeItemAtURL:destination error:nil]);
    XCTAssertTrue([manager createDirectoryAtURL:destination withIntermediateDirectories:NO attributes:nil error:nil]);
    [self.sharedStorage enqueueError:[self errorAt:now]];
    [self drainFiles];
    XCTAssertEqual(self.records.errorSampled.files.count, 0u);
    XCTAssertEqual(self.records.granted.files.count, 1u);
}
@end
