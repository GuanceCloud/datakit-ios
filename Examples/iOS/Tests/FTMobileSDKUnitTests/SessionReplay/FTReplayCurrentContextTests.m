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
