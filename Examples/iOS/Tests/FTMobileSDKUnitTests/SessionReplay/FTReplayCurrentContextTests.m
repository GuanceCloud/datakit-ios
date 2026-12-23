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
#import "FTSDKAgent.h"
#import "FTDateUtil.h"
#import "FTFeatureScope.h"
#import "FTFeatureDataStore.h"
#import "FTResourcesWriter.h"
#import "FTDataStore.h"
#import "FTFileWriter.h"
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
#import "FTSRRecord.h"
#import "FTTLV.h"
#import "FTTLVReader.h"
#import "FTUploadProtocol.h"
#import <JavaScriptCore/JavaScriptCore.h>
#import "FTWKWebViewHandler.h"
#import "FTRUMManager.h"
#import "FTResourceContentModel.h"
#import "NSDate+FTUtil.h"
#import "FTRUMDependencies.h"
#import "FTRUMSessionHandler.h"
#import "FTRUMContext.h"
#import "FTModuleManager.h"
#import "FTGlobalRumManager+Private.h"
#import "FTSessionReplayFeature.h"
#import "FTRecordingCoordinator.h"
#import "FTSessionReplayConfig.h"
#import "FTScheduler.h"
#import "FTRecorder.h"
#import "FTViewAttributes.h"
#import "FTConstants.h"
#import "FTProcessSuddenTerminationControl.h"
#import "FTFeatureUpload.h"
#import "FTDataUploadDelay.h"
#import "FTPerformancePreset.h"
#import "FTSegmentRequest.h"
#import "FTUploadStatus.h"
#import "FTSegmentJSON.h"

#import "FTRumSessionReplay.h"
#import "FTRumSessionReplay+ExternalRecorder.h"
#import "FTSessionReplayTouches.h"
#import "FTTouchSnapshot.h"
#import "FTRUMDataWriteProtocol.h"
#import "FTMessageReceiver.h"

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
- (void)handleEvent:(UIEvent *)event;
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
@end

@implementation FTReplayTestTouchEvent
- (UIEventType)type { return UIEventTypeTouches; }
- (NSSet *)touchesForWindow:(UIWindow *)window {
    return self.finger.window == window ? [NSSet setWithObject:self.finger] : [NSSet set];
}
@end
#endif

@interface FTFeatureUpload (ReplayUploadTest)
@property (nonatomic, readonly) dispatch_queue_t queue;
@property (nonatomic, copy) dispatch_block_t readWork;
@property (nonatomic, strong) FTDataUploadDelay *delay;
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

@interface FTReplaySegmentUploaderTestDouble : FTFeatureUpload
@property (nonatomic, strong) NSMutableArray<NSArray *> *sentGroups;
@end

@implementation FTReplaySegmentUploaderTestDouble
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

@implementation FTReplayUploadGroupTests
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
@property (nonatomic, strong) FTRUMManager *rum;
@property (nonatomic, strong) FTSessionReplayFeature *feature;
@property (nonatomic, strong) FTRecordingCoordinator *coordinator;
@property (nonatomic, strong) FTReplayTestScheduler *scheduler;
@property (nonatomic, strong) FTReplayContextRecorder *recorder;
@end
@implementation FTReplayCurrentContextTests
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
        settle();

        NSCountedSet *sources = [NSCountedSet set];
        for (FTRUMWriteData *event in writer.events) {
            if ([event.source isEqualToString:FT_RUM_SOURCE_VIEW]) continue;
            [sources addObject:event.source];
            XCTAssertEqualObjects(event.tags[FT_RUM_KEY_SESSION_ID], sessionID);
            XCTAssertEqualObjects(event.tags[FT_KEY_VIEW_ID], viewID);
            XCTAssertEqualObjects(event.fields[FT_SESSION_HAS_REPLAY], @(recording), @"%@ %@", name, event.source);
        }
        XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_ACTION], 1u);
        XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_ERROR], 2u);
        XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_LONG_TASK], 1u);
        XCTAssertEqual([sources countForObject:FT_RUM_SOURCE_RESOURCE], 1u);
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

#if TARGET_OS_IOS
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
    [input handleEvent:(UIEvent *)event];
    XCTAssertEqual(buffer.count, 1u);
    [self.coordinator setExternalRecorderActive:YES forOwner:@"first"];
    XCTAssertFalse(input.collectionAllowed());
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    XCTAssertEqual(buffer.count, 0u);
    [input handleEvent:(UIEvent *)event];
    XCTAssertEqual(buffer.count, 0u);

    [self.coordinator setExternalRecorderActive:NO forOwner:@"first"];
    [self.scheduler.queue drain];
    [input handleEvent:(UIEvent *)event];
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

    [input handleEvent:(UIEvent *)event];
    [self.coordinator setSampleState:FTRecordingSampleStateNone];
    [self.coordinator evaluateRecordingConditions];
    [self.scheduler.queue drain];
    XCTAssertFalse(input.isMonitoringTouches);
    XCTAssertFalse(self.scheduler.running);
    XCTAssertEqual(buffer.count, 0u);
    [input handleEvent:(UIEvent *)event];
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

- (void)testManualPauseKeepsLocalTouchPrivacyWhenOnlyMoveOrUpIsObserved {
    [self.rum startViewWithName:@"touch-view"];
    [self drainRUM];
    [self makeReplay];
    [self.feature loadInitialRUMContext];
    [self drainRUM];
    [self.scheduler.queue drain];
    FTSessionReplayTouches *input = [self.coordinator valueForKey:@"touches"];
    FTReplayTestTouchEvent *event = [FTReplayTestTouchEvent new];
    event.keyWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 120, 120)];
    [input setValue:event forKey:@"windowObserver"];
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
            [input handleEvent:(UIEvent *)event];
            XCTAssertNil([input takeTouchSnapshotWithContext:context]);
            [self.coordinator startRecording];
            [self.scheduler.queue drain];
            XCTAssertTrue(input.isMonitoringTouches);
            if (move.boolValue) {
                event.finger.step = UITouchPhaseMoved;
                [input handleEvent:(UIEvent *)event];
            }
            event.finger.step = UITouchPhaseEnded;
            [input handleEvent:(UIEvent *)event];
            FTTouchSnapshot *snapshot = [input takeTouchSnapshotWithContext:context];
            XCTAssertEqual(snapshot.touches.count, hidden.boolValue ? 0u : (move.boolValue ? 2u : 1u));
            if (!hidden.boolValue) XCTAssertEqual(snapshot.touches.lastObject.phase, TouchUp);
        }
        [parent removeFromSuperview];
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

@class FTFeatureStores;
@interface FTRumSessionReplay (FTReplayStartupTestSeam)
- (FTFeatureStores *)registerFeature:(id<FTRemoteFeature>)feature;
@end

@interface FTReplayStartupTestRuntime : FTRumSessionReplay
@property (nonatomic, copy) dispatch_block_t beforeFirstFeatureRegistration;
@property (nonatomic, strong) id<FTSessionOnErrorDataHandler> errorHistory;
@end

@implementation FTReplayStartupTestRuntime
- (id<FTSessionOnErrorDataHandler>)previousProcessErrorHandler { return self.errorHistory; }
- (FTFeatureStores *)registerFeature:(id<FTRemoteFeature>)feature {
    dispatch_block_t checkpoint = self.beforeFirstFeatureRegistration;
    self.beforeFirstFeatureRegistration = nil;
    if (checkpoint) checkpoint();
    return [super registerFeature:feature];
}
@end

// Leave persisted markers untouched even if the restart is delayed by a regression.
@interface FTReplayOfflineTestRuntime : FTReplayStartupTestRuntime
@end

@implementation FTReplayOfflineTestRuntime
- (FTFeatureUpload *)makeUploadForFeature:(id<FTRemoteFeature>)feature storage:(FTFeatureStorage *)storage {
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

@interface FTReplayFailingIndex : FTFeatureDataStore
@end
@implementation FTReplayFailingIndex
- (BOOL)clearAllDataOnFileQueue { return NO; }
@end

@interface FTCountingReplayStorage : FTReplayStorage
@property (nonatomic, assign) BOOL failIndexRemoval;
@property (atomic, assign) NSUInteger storageCreations;
@property (atomic, assign) NSTimeInterval recoveryUptime;
@end

@implementation FTCountingReplayStorage
- (id<FTDataStore>)dataStoreForFeature:(NSString *)name {
    if (self.failIndexRemoval) return [FTReplayFailingIndex new];
    return [super dataStoreForFeature:name];
}
- (NSTimeInterval)previousErrorRecoveryUptime { return self.recoveryUptime; }
- (FTFeatureStorage *)storageForFeature:(NSString *)name performance:(FTPerformancePreset *)performance {
    self.storageCreations++;
    return [super storageForFeature:name performance:performance];
}
@end

// Record the concrete destination before delegating to the actual disk writer.
@interface FTReplayWriterProbe : FTFileWriter
@property (nonatomic, strong) FTFileWriter *target;
@property (nonatomic, copy) NSData *lastPayload;
@property (nonatomic, assign) NSUInteger selections;
@property (nonatomic, assign) NSUInteger appends;
@end

@implementation FTReplayWriterProbe
- (BOOL)appendData:(NSData *)data forceNewFile:(BOOL)force admission:(BOOL (^)(void))admission {
    self.lastPayload = data;
    self.selections++;
    BOOL appended = [self.target appendData:data forceNewFile:force admission:admission];
    if (appended) self.appends++;
    return appended;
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
    [self.replay setValue:core forKey:@"coreDirectory"];
    self.performance = [FTPerformancePreset new];
    [self installProcessStorage:core];
    [self drainFiles];
    self.records = [core featureDirectoriesForFeatureName:@"session-replay"];
    self.resources = [core featureDirectoriesForFeatureName:@"session-replay-resources"];
}

// A new process owns a fresh storage queue over the same directories.
- (void)installProcessStorage:(FTCoreDirectory *)core {
    self.sharedStorage = [[FTCountingReplayStorage alloc] initWithDirectory:core
                                                               performance:self.performance];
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

- (void)drainMainQueue {
    XCTestExpectation *drained = [[XCTestExpectation alloc] initWithDescription:@"Replay main queue drained"];
    dispatch_async(dispatch_get_main_queue(), ^{ [drained fulfill]; });
    XCTAssertEqual([XCTWaiter waitForExpectations:@[drained] timeout:2], XCTWaiterResultCompleted);
}

- (void)stagePayload:(NSData *)payload inDirectory:(FTDirectory *)directory epochMillis:(long long)timestamp {
    NSTimeInterval fileTime = [NSDate dateWithTimeIntervalSince1970:timestamp / 1000.0].timeIntervalSinceReferenceDate;
    NSString *name = [NSString stringWithFormat:@"%.0f-%@", fileTime * 1000, NSUUID.UUID.UUIDString];
    NSData *encoded = [[[FTTLV alloc] initWithType:1 value:payload] serialize:FT_MAX_DATA_LENGTH];
    dispatch_sync(self.files, ^{
        XCTAssertTrue([encoded writeToURL:[directory.url URLByAppendingPathComponent:name] atomically:YES]);
    });
}

- (void)testStartupRestoresPersistedAndDelayedFatalErrorsBeforeExpiringCache {
    long long start = [[FTDateUtil processStartTimestamp] ft_nanosecondTimeStamp] / NSEC_PER_MSEC;
    long long persisted = start - 180000;
    long long fatal = start - 90000;
    NSData *persistedPayload = [@"persisted RUM error" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *fatalPayload = [@"previous fatal error" dataUsingEncoding:NSUTF8StringEncoding];
    [self installProcessStorage:[[FTCoreDirectory alloc] initWithDirectory:self.root]];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        [self stagePayload:persistedPayload inDirectory:dirs.errorSampled epochMillis:persisted - 1000];
        [self stagePayload:fatalPayload inDirectory:dirs.errorSampled epochMillis:fatal - 1000];
        [self stagePayload:persistedPayload inDirectory:dirs.errorSampled epochMillis:fatal + 1000];
    }
    FTReplayTestErrorHistory *history = [FTReplayTestErrorHistory new];
    history.persistedError = persisted * NSEC_PER_MSEC;
    history.fatalError = -1;
    ((FTReplayStartupTestRuntime *)self.replay).errorHistory = history;
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay"];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self payloads:dirs.granted], @[persistedPayload]);
        XCTAssertEqual(dirs.errorSampled.files.count, 2u);
    }

    self.sharedStorage.recoveryUptime = 1;
    history.fatalError = fatal * NSEC_PER_MSEC;
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay"];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 2u);
    XCTAssertEqual(self.records.errorSampled.files.count, 0u);

    self.sharedStorage.recoveryUptime = 4;
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay"];
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay-resources"];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.pending.files.count + dirs.errorSampled.files.count, 0u);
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
    const long long timestamp = [FTDateUtil.processStartTimestamp ft_nanosecondTimeStamp] / NSEC_PER_MSEC + 2000;
    [self stagePayload:[@"startup record" dataUsingEncoding:NSUTF8StringEncoding]
           inDirectory:self.records.errorSampled epochMillis:timestamp - 1000];
    dispatch_semaphore_t delivered = dispatch_semaphore_create(0);
    NSString *timeoutException = @"FTReplayStartupBusTimeout";
    runtime.beforeFirstFeatureRegistration = ^{
        // Startup holds its lifecycle lock, and Replay has not selected a sample state yet.
        [modules postMessageWithKey:FTMessageKeyRumError message:@{@"error_date":@(timestamp * NSEC_PER_MSEC)}];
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
    [self writeErrorPair:@"A"];
    [coordinator setSampleState:atDispatch];
    long long timestamp = llround(NSDate.date.timeIntervalSince1970 * 1000) + 1000;
    dispatch_suspend(self.files);
    @try {
        [FTModuleManager.sharedInstance postMessageWithKey:FTMessageKeyRumError message:@{@"error_date":@(timestamp * NSEC_PER_MSEC)}];
        [FTModuleManager.sharedInstance syncProcess];
        [coordinator setSampleState:beforeFileWork];
    } @finally {
        dispatch_resume(self.files);
    }
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqualObjects([self markers:dirs.errorSampled], (promote ? @[] : @[@"A"]));
        XCTAssertEqualObjects([self markers:dirs.granted], (promote ? @[@"A"] : @[]));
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
    @try {
        [self stagePayload:[@"before first error" dataUsingEncoding:NSUTF8StringEncoding]
               inDirectory:self.records.errorSampled epochMillis:timestamp - 1000];
        [self stagePayload:[@"between errors" dataUsingEncoding:NSUTF8StringEncoding]
               inDirectory:self.records.errorSampled epochMillis:timestamp + 1000];
        dispatch_suspend(self.files);
        @try {
            [modules postMessageWithKey:FTMessageKeyRumError message:@{@"error_date":@(timestamp * NSEC_PER_MSEC)}];
            [modules syncProcess];
            [self.replay shutDown];
            [modules postMessageWithKey:FTMessageKeyRumError message:@{@"error_date":@((timestamp + 2000) * NSEC_PER_MSEC)}];
            [modules syncProcess];
        } @finally {
            dispatch_resume(self.files);
        }
        [self drainFiles];
        XCTAssertEqual(self.records.granted.files.count, 1u);
        XCTAssertEqual(self.records.errorSampled.files.count, 1u);

        [self startErrorSampledReplay];
        XCTAssertEqual(self.records.granted.files.count, 1u);
        XCTAssertEqual(self.records.errorSampled.files.count, 1u);
        [modules postMessageWithKey:FTMessageKeyRumError message:@{@"error_date":@((timestamp + 3000) * NSEC_PER_MSEC)}];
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

- (void)verifyGeneratedRecordsWithFirstAppendFailure:(BOOL)failFirst {
    FTReplayTestRUMWriter *output = [FTReplayTestRUMWriter new];
    FTRUMDependencies *deps = [FTRUMDependencies new];
    deps.writer = output;
    deps.appId = @"native-fixture";
    deps.sampleRate = 100;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:deps];
    FTModuleManager *bus = FTModuleManager.sharedInstance;
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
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
        XCTAssertEqual(probe.selections, 1u);
        XCTAssertEqual(probe.appends, !failFirst ? 1u : 0u);
        XCTAssertEqual([self payloads:self.records.granted].count, !failFirst ? 1u : 0u);
        XCTAssertEqual([self payloads:self.resources.granted].count, 1u);
        XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], @3);
        XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
        if (failFirst) {
            XCTAssertTrue(scope.storage.nativeBaselineMissing);
            probe.target = destination;
            [[processor valueForKey:@"recordWriter"] write:probe.lastPayload forceNewFile:YES];
            drain();
            XCTAssertEqual(probe.appends, 1u);
            XCTAssertFalse(scope.storage.nativeBaselineMissing);
            XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], @3);
        }
        {
            NSArray *rows = [self payloads:self.records.granted];
            XCTAssertEqual(rows.count, 1u);
            if (!rows.count) return;
            NSDictionary *segment = [NSJSONSerialization JSONObjectWithData:rows.firstObject options:0 error:nil];
            XCTAssertEqualObjects([segment[@"records"] valueForKey:@"type"], (@[@4, @6, @10]));
            XCTAssertEqualObjects(segment[@"applicationID"], deps.appId);
            XCTAssertEqualObjects(segment[@"sessionID"], identity.sessionID);
            XCTAssertEqualObjects(segment[@"viewID"], view);
        }
        if (failFirst) {
            [self clearRuntime:self.replay expecting:YES];
            drain();
            XCTAssertEqualObjects(coordinator.currentRUMContext[FT_KEY_VIEW_ID], view);
            XCTAssertTrue(scheduler.running);
            XCTAssertEqualObjects(deps.sessionHasReplay, @YES);
            XCTAssertEqualObjects(deps.sessionReplayStats[view][FT_RECORDS_COUNT], @3);
            FTTouchCircle *touch = [FTTouchCircle new];
            touch.phase = TouchMoved;
            touch.timestamp = 2000;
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

- (void)testNativeViewCountsGeneratedRecords {
    [self verifyGeneratedRecordsWithFirstAppendFailure:NO];
}
- (void)testViewCountSurvivesAppendFailureRetryAndClear {
    [self verifyGeneratedRecordsWithFirstAppendFailure:YES];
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
    render(1);
    [self drainFiles];
    XCTAssertEqual([self payloads:self.records.granted].count, 1u);
    [self.storage clearAllData];
    [self drainFiles];
    XCTAssertTrue(writer.nativeBaselineMissing);
    dispatch_suspend(self.files);
    @try {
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

- (FTReplayWriterProbe *)observe:(FTFeatureStorage *)store key:(NSString *)key {
    FTReplayWriterProbe *probe = [FTReplayWriterProbe new];
    probe.target = [store valueForKey:key];
    [store setValue:probe forKey:key];
    return probe;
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

- (NSURL *)temporarilyBlockOpeningDirectory:(FTDirectory *)directory {
    NSURL *saved = [self.root.url URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    NSFileManager *files = NSFileManager.defaultManager;
    XCTAssertTrue([files moveItemAtURL:directory.url toURL:saved error:NULL]);
    XCTAssertTrue([[NSData data] writeToURL:directory.url atomically:YES]);
    XCTAssertNil([self.root createSubdirectoryWithPath:directory.url.lastPathComponent]);
    return saved;
}

- (void)restoreDirectory:(FTDirectory *)directory from:(NSURL *)saved {
    NSFileManager *files = NSFileManager.defaultManager;
    XCTAssertTrue([files removeItemAtURL:directory.url error:NULL]);
    XCTAssertTrue([files moveItemAtURL:saved toURL:directory.url error:NULL]);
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
    return @{@"error_date":@(milliseconds * NSEC_PER_MSEC)};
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
- (void)testBrowserRUMErrorPublishesCachedReplayAtBridgeReceipt {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    dependencies.appId = @"app";
    dependencies.sampleRate = 100;
    FTRUMManager *rum = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    FTSessionReplayConfig *config = [FTSessionReplayConfig new];
    config.sessionReplaySamplingRate = 0;
    config.sessionReplayOnErrorSamplingRate = 100;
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
        [self stagePayload:[self segment:sessionID timestamps:@[@(origin + 102000)]]
               inDirectory:self.records.errorSampled epochMillis:origin + 102000];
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
        XCTAssertEqualObjects(writer.notices, (@[@{@"error_date":@(handler.receivedAt), @"error_crash":@NO}]));
        [modules removeMessageReceiver:writer];
        XCTAssertEqual(self.records.errorSampled.files.count, 0u);
        XCTAssertEqual(self.records.granted.files.count, 1u);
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
                   inDirectory:dirs.errorSampled epochMillis:origin + offset.longLongValue];
        }
    }
    dispatch_suspend(self.files);
    [self.sharedStorage enqueueError:[self errorAt:origin + 100000]];
    [self.sharedStorage enqueueError:[self errorAt:origin + 100000]];
    dispatch_resume(self.files);
    [self drainFiles];
    for (FTFeatureDirectories *dirs in streams) {
        for (FTDirectory *directory in @[dirs.granted, dirs.errorSampled]) {
            NSMutableArray *offsets = [NSMutableArray new];
            for (FTFile *file in directory.files) {
                [offsets addObject:@(llround(file.fileCreationDate.timeIntervalSince1970 * 1000) - origin)];
            }
            NSArray *expected = directory == dirs.granted ? @[@40000, @99999] : @[@100000, @101000];
            XCTAssertEqualObjects([offsets sortedArrayUsingSelector:@selector(compare:)], expected);
        }
    }
}

- (void)testErrorWindowKeepsMillisecondFileBoundariesAtNanosecondPrecision {
    const long long time = 1797575170011LL;
    NSData *lower = [@"lower" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *upper = [@"upper" dataUsingEncoding:NSUTF8StringEncoding];
    [self stagePayload:lower inDirectory:self.records.errorSampled epochMillis:time - 60000];
    [self stagePayload:upper inDirectory:self.records.errorSampled epochMillis:time];
    [self.sharedStorage enqueueError:[self errorAt:time]];
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], @[lower]);
    XCTAssertEqualObjects([self payloads:self.records.errorSampled], @[upper]);
    [self.sharedStorage enqueueError:@{@"error_date":@(time * NSEC_PER_MSEC + 1)}];
    [self drainFiles];
    XCTAssertEqual([self payloads:self.records.granted].count, 2u);
    XCTAssertEqual(self.records.errorSampled.files.count, 0u);
}

- (void)testErrorStartsNewBatchEvenWhenPreviousBatchRemainsReusable {
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateError];
    [writer write:[self segment:@"A" timestamps:@[@1000]]];
    [self drainFiles];
    FTFile *atError = self.records.errorSampled.files.firstObject;
    XCTAssertNotNil(atError);
    long long time = llround(atError.fileCreationDate.timeIntervalSince1970 * 1000);
    [self.sharedStorage enqueueError:[self errorAt:time]];
    [writer write:[self segment:@"A" timestamps:@[@1100]]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 0u);
    XCTAssertEqual(self.records.errorSampled.files.count, 2u);
    XCTAssertEqual([self payloads:self.records.errorSampled].count, 2u);
}

- (void)testOverlapBetweenPersistedFatalAndLiveErrorDoesNotPromotePriorFilesTwice {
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
    [self.sharedStorage restoreCachedDataWithErrorHandler:history];
    [self.sharedStorage enqueueError:[self errorAt:start + 1000]];
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], @[prior]);
    history.fatalError = history.persistedError;
    self.sharedStorage.recoveryUptime = 1;
    [self.sharedStorage enqueueMaintenanceForFeature:@"session-replay"];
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
    [self.sharedStorage restoreCachedDataWithErrorHandler:history];
    [self.sharedStorage enqueueError:[self errorAt:start + 1000]];
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.errorSampled.files.count + dirs.granted.files.count, 0u);
    }
}

- (void)testRestartReadsNewlyPersistedTimelineWithoutReplayingEveryNotice {
    long long time = [FTDateUtil.processStartTimestamp ft_nanosecondTimeStamp] / NSEC_PER_MSEC + 10000;
    FTReplayTestErrorHistory *history = [FTReplayTestErrorHistory new];
    [self.sharedStorage restoreCachedDataWithErrorHandler:history];
    [self drainFiles];
    NSData *payload = [self segment:@"A" timestamps:@[@(time - 5000)]];
    [self stagePayload:payload inDirectory:self.records.errorSampled epochMillis:time - 5000];
    history.persistedError = time * NSEC_PER_MSEC;
    [self.sharedStorage restoreCachedDataWithErrorHandler:history];
    [self drainFiles];
    XCTAssertEqualObjects([self payloads:self.records.granted], @[payload]);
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
    XCTAssertTrue([coordinator.currentSamplingContext[@"sampled"] boolValue]);
    XCTAssertTrue([coordinator.currentSamplingContext[FT_RUM_KEY_SAMPLED_FOR_ERROR_REPLAY] boolValue]);
    XCTAssertEqualObjects(self.replay.currentExternalRUMContext[FTSessionReplayRUMContextViewIDKey], @"view-A");
    NSData *bytes = [@"image" dataUsingEncoding:NSUTF8StringEncoding];
    [self.replay saveExternalImageResourceData:bytes mimeType:@"image/png"];
    dispatch_sync(processors, ^{});
    [self drainFiles];
    XCTAssertEqual(self.resources.errorSampled.files.count, 0u);
    NSArray *entries = [self payloads:self.resources.granted];
    XCTAssertEqual(entries.count, 1u);
    if (entries.count) XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:entries.firstObject].data, bytes);
}

- (void)testErrorSamplingPromotesResourcesIndependentlyOfSegments {
    long long now = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    [self stagePayload:[self encodedResourceForApp:@"expired"]
           inDirectory:self.resources.errorSampled epochMillis:now - 61000];
    [self stagePayload:[self encodedResourceForApp:@"in-window"]
           inDirectory:self.resources.errorSampled epochMillis:now - 1000];
    [self stagePayload:[self encodedResourceForApp:@"after-error"]
           inDirectory:self.resources.errorSampled epochMillis:now + 1000];
    [self.sharedStorage enqueueError:[self errorAt:now]];
    [self.sharedStorage enqueueError:[self errorAt:now]];
    [self drainFiles];

    XCTAssertEqual(self.records.granted.files.count, 0u);
    XCTAssertEqual(self.resources.errorSampled.files.count, 1u);
    XCTAssertEqual(self.resources.granted.files.count, 1u);
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:self.resources.granted.files.firstObject.stream];
    NSData *payload = reader.all.firstObject.value;
    XCTAssertNotNil(payload);
    if (payload) XCTAssertEqualObjects([[FTEnrichedResource alloc] initWithData:payload].appId, @"in-window");
}

- (void)testFeatureStorageClearOrdersDeletionWithWritesOnItsFileQueue {
    id<FTWriter> writer = [self.storage writerForSampleState:FTRecordingSampleStateNormal];
    [writer write:[@"before cleanup" dataUsingEncoding:NSUTF8StringEncoding]];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 1u);

    NSData *nextPayload = [@"after cleanup" dataUsingEncoding:NSUTF8StringEncoding];
    dispatch_suspend(self.files);
    @try {
        XCTestExpectation *returned = [[XCTestExpectation alloc] initWithDescription:@"Feature storage clear returned"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            [self.storage clearAllData];
            [returned fulfill];
        });
        XCTAssertEqual([XCTWaiter waitForExpectations:@[returned] timeout:2], XCTWaiterResultCompleted);
        XCTAssertEqual(self.records.granted.files.count, 1u);
        [writer write:nextPayload];
    } @finally {
        dispatch_resume(self.files);
    }

    [self drainFiles];
    NSArray<FTFile *> *files = self.records.granted.files;
    XCTAssertEqual(files.count, 1u);
    if (files.count != 1) return;
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:files.firstObject.stream];
    NSArray<FTTLV *> *entries = reader.all;
    XCTAssertEqual(entries.count, 1u);
    XCTAssertEqualObjects(entries.firstObject.value, nextPayload);
}

- (void)testActiveClearResetsScheduledImagesAndPreservesRecording {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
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
    FTFeatureStorage *registeredStorage = [recordStore valueForKey:@"storage"];
    id<FTWriter> activeWriter = [registeredStorage writerForSampleState:FTRecordingSampleStateNormal];
    NSData *oldPayload = [@"old" dataUsingEncoding:NSUTF8StringEncoding];
    [activeWriter write:oldPayload];
    [self drainFiles];
    XCTAssertEqual(self.records.granted.files.count, 1u);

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
    XCTAssertEqualObjects([registeredResourceStorage valueForKey:@"scheduledIdentifiers"], [NSSet set]);
    XCTAssertEqual(bufferedTouches.count, 1u);
    XCTAssertEqual(recorder.fullSnapshotRequests, 0u);
    XCTAssertTrue(scheduler.running);
    XCTAssertEqual(recorder.captures.count, 0u);

    XCTAssertEqual(self.records.granted.files.count, 1u);
    FTTLVReader *reader = [[FTTLVReader alloc] initWithStream:self.records.granted.files.firstObject.stream];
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
    XCTAssertEqual([[[FTTLVReader alloc] initWithStream:self.resources.granted.files.firstObject.stream] all].count, 1u);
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

- (void)testClearFailureAttemptsRemainingPathsAndAllowsAccountSwitchAfterRetry {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    [self writeErrorPair:@"A"];
    FTSessionReplayFeature *old = [self.replay valueForKey:@"sessionReplayFeature"];
    dispatch_queue_t processors = [old valueForKey:@"processorsQueue"];
    [self.sharedStorage.resourceAvailabilityStore recordCheckResults:@{@"confirmed":@YES}
        checkURL:[NSURL URLWithString:@"https://example.invalid/check"]];
    [self drainFiles];
    NSURL *snapshot = [self.root.url URLByAppendingPathComponent:@"ft-resource-availability.json"];
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:snapshot.path]);
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.pending];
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
        XCTAssertEqual(self.resources.errorSampled.files.count, 0u);
        XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:snapshot.path]);
        [self restoreDirectory:self.records.pending from:saved];
        [self clearRuntime:self.replay expecting:YES];
        [self clearRuntime:self.replay expecting:YES];
        [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    } @finally {
        dispatch_resume(processors);
    }
    dispatch_sync(processors, ^{});
    [self drainFiles];
    for (FTFeatureDirectories *dirs in @[self.records, self.resources]) {
        XCTAssertEqual(dirs.granted.files.count + dirs.pending.files.count, 0u);
        XCTAssertEqual(dirs.errorSampled.files.count, 0u);
    }
}

- (void)testFailedIndexDoesNotSkipConfirmationCleanupOrDisturbRUM {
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
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:index.path]);
    self.sharedStorage.failIndexRemoval = NO;
    [self clearRuntime:self.replay expecting:YES];
    long long time = [NSDate.date ft_nanosecondTimeStamp];
    [rum addErrorWithType:@"test" stateStr:@"run" message:@"After clear" stack:@"stack" property:nil time:time];
    [rum syncProcess];
    XCTAssertEqual(writer.lastError.time, time);
    XCTAssertEqualObjects(writer.lastError.tags[FT_KEY_VIEW_NAME], @"ordinary");
    [rum shutDown];
}

- (void)testClearContinuesWhenGrantedDirectoryCannotOpen {
    [self writeErrorPair:@"A"];
    NSURL *saved = [self temporarilyBlockOpeningDirectory:self.records.granted];
    [self clearRuntime:self.replay expecting:NO];
    XCTAssertEqual(self.records.errorSampled.files.count, 0u);
    XCTAssertEqual(self.resources.errorSampled.files.count, 0u);
    [self restoreDirectory:self.records.granted from:saved];
    [self clearRuntime:self.replay expecting:YES];
}

- (void)testClearAllowsOneFreshImageAppendForEachSelector {
    [self.replay startWithSessionReplayConfig:[FTSessionReplayConfig new]];
    FTFeatureStorage *storage = [[self.replay valueForKey:@"stores"][@"session-replay-resources"] valueForKey:@"storage"];
    FTFeatureScope *scope = [[FTFeatureScope alloc] initWithStorage:storage
        sampleStateProvider:^FTRecordingSampleState{ return FTRecordingSampleStateNormal; }];
    FTResourcesWriter *writer = [[FTResourcesWriter alloc] initWithFeatureScope:scope];
    FTEnrichedResource *image = [self resourceForApp:@"app"];
    [writer write:@[image]];
    [self drainFiles];
    XCTAssertEqual([self payloads:self.resources.granted].count, 1u);
    for (NSUInteger pass = 0; pass < 3; pass++) {
        if (pass == 0) [self.replay clearAllSessionReplayData];
        if (pass == 1) [self clearRuntime:self.replay expecting:YES];
        if (pass == 2) [self.replay clearAllSessionReplayDataWithCompletion:nil];
        [self drainFiles];
        XCTAssertEqual([self payloads:self.resources.granted].count, 0u);
        XCTAssertFalse([writer canSkipEncodingResource:image]);
        [writer write:@[image, image]];
        [self drainFiles];
        XCTAssertEqual([self payloads:self.resources.granted].count, 1u);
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
    for (FTDirectory *directory in @[records.pending, records.granted, records.errorSampled,
                                     resources.pending, resources.granted, resources.errorSampled]) {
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
    for (FTDirectory *directory in @[records.pending, records.granted, records.errorSampled,
                                     resources.pending, resources.granted, resources.errorSampled]) {
        XCTAssertEqual(directory.files.count, 0u);
    }
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:resourceIndex.path]);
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

- (void)checkShutdownAndRestartWithBusyContext:(BOOL)throughCore {
    FTSDKConfig *sdk = [[FTSDKConfig alloc] initWithDatakitUrl:@"http://127.0.0.1:9529"];
    sdk.autoSync = NO;
    sdk.enableDataFilter = NO;
    self.replay = [FTReplayOfflineTestRuntime new];
    [self.replay setValue:self.sharedStorage forKey:@"replayStorage"];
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
        [self drainFiles];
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
            XCTAssertEqual(dirs.pending.files.count + dirs.errorSampled.files.count, 0u);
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
