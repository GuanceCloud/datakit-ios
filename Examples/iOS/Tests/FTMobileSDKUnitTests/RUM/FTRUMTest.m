//
//  FTRUMTest.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2021/12/14.
//  Copyright 2021 Shanghai Guance Information Technology Co., Ltd.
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
#import "XCTestCase+Utils.h"
#import "FTTrackerEventDBTool.h"
#import "FTMobileAgent.h"
#import "FTBaseInfoHandler.h"
#import "FTConstants.h"
#import "FTMobileSDK.h"
#import "FTMobileAgent+Private.h"
#import "NSDate+FTUtil.h"
#import "FTDateUtil.h"
#import "NSString+FTAdd.h"
#import "FTRecordModel.h"
#import "FTJSONUtil.h"
#import "FTRUMManager.h"
#import "FTVisitorIDManager.h"
#import "FTRUMAppStateHistory.h"
#import "FTRUMDependencies.h"
#import "FTRUMSessionHandler.h"
#import "FTGlobalRumManager+Private.h"
#import "UIView+FTAutoTrack.h"
#import "FTExternalDataManager+FrameworkIntegration.h"
#import "FTResourceContentModel.h"
#import "FTResourceMetricsModel.h"
#import "FTURLSessionInterceptor.h"
#import "FTModelHelper.h"
#import "FTURLSessionInstrumentation.h"
#import "FTRUMViewHandler.h"
#import "FTRUMActionHandler.h"
#import "FTRequestBody.h"
#import "FTRUMDataModel.h"
#import "FTTrackDataManager.h"
#import "FTLoggerConfig+Private.h"
#import "FTRumConfig+Private.h"
#import "FTAutoTrackHandler.h"
#import "UIViewController+FTAutoTrack.h"
#import "FTRUMContext.h"
#import "FTRUMViewHandler.h"
#import "FTCrashReportWrapper.h"
#import "FTCrashReport.h"
#import "FTCrashReportFields.h"
#import "FTFatalErrorContext.h"
#import "FTNetworkConnectivity.h"
#import "FTAppLifeCycle.h"
#import "FTHeatmap.h"
#import "FTCrash.h"
#import "FTLongTaskANRData.h"
#import "FTModuleManager.h"
#import "FTReadWriteHelper.h"
#import "FTPresetProperty.h"
#import "FTDataWriterWorker.h"
#import <objc/runtime.h>

// A shared UIKit fixture for iOS and tvOS lifecycle tests.
@interface FTRUMLifecycleTestViewController : UIViewController
@end
@implementation FTRUMLifecycleTestViewController
@end

@interface FTModuleManager (RUMDeallocationTest)
- (void)syncProcess;
@end

@interface FTTestCrashReportWrapper : FTCrashReportWrapper
@end

@implementation FTTestCrashReportWrapper

- (NSString *)toAppleFormat:(NSDictionary *)report{
    return @"mock crash stack";
}

- (NSString *)crashedThreadCPUStateStringForReport:(NSDictionary *)report cpuArch:(NSString *)cpuArch{
    return @"mock registers";
}

@end

@interface FTNilLaunchActionTrackingHandler : NSObject<FTUITouchRUMActionsHandler>
@end

@implementation FTNilLaunchActionTrackingHandler

- (nullable FTRUMAction *)rumActionWithTargetView:(UIView *)targetView {
    return nil;
}

- (nullable FTRUMAction *)rumLaunchActionWithLaunchType:(FTLaunchType)type {
    return nil;
}

@end

@interface FTTestAutoViewLifecycle : NSObject <FTAppLifeCycleDelegate>
@property (nonatomic, assign) NSUInteger stopCount;
@property (nonatomic, copy, nullable) dispatch_block_t foregroundCallback;
@end

@implementation FTTestAutoViewLifecycle
- (void)applicationDidEnterBackground {
    self.stopCount += 1;
}
- (void)applicationWillEnterForeground {
    if (self.foregroundCallback) self.foregroundCallback();
}
@end

@interface FTTestAppStateHistory : FTRUMAppStateHistory
@property (nonatomic, strong) NSDate *now;
@end
@implementation FTTestAppStateHistory
- (NSDate *)lifecycleDate {
    return self.now;
}
@end

@interface FTTestAppStateHistoryDelegate : NSObject <FTRUMAppStateHistoryDelegate>
@property (nonatomic, assign) NSUInteger changeCount;
@property (nonatomic, strong) NSDate *eventTime;
@property (nonatomic, assign) FTRUMAppState state;
@property (nonatomic, copy) NSString *recordedState;
@end
@implementation FTTestAppStateHistoryDelegate
- (void)appStateHistory:(FTRUMAppStateHistory *)history didChangeState:(FTRUMAppState)state time:(NSDate *)time {
    self.changeCount += 1;
    self.eventTime = time;
    self.state = state;
    self.recordedState = [history stateAt:[time ft_nanosecondTimeStamp]];
}
@end

@interface FTRUMManager (RUMProcessingTest)
- (BOOL)process:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context;
@end

@interface FTTestColdStartRUMManager : FTRUMManager
@end
@implementation FTTestColdStartRUMManager
- (FTAppState)initialAppState {
    return FTAppStateStartUp;
}
@end

@interface FTTestRUMProcessingManager : FTRUMManager
@property (nonatomic, assign) NSUInteger processedModelCount;
@end
@implementation FTTestRUMProcessingManager
- (BOOL)process:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context {
    self.processedModelCount += 1;
    return [super process:model context:context];
}
@end

// Capture the manager's queue output before session processing changes the models.
@interface FTLoadingHandoffTestManager : FTRUMManager
@property (nonatomic, strong) NSMutableArray<FTRUMViewModel *> *startedViews;
@end
@implementation FTLoadingHandoffTestManager
- (BOOL)process:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context {
    if (model.type == FTRUMDataViewStart) {
        if (!self.startedViews) self.startedViews = [NSMutableArray array];
        [self.startedViews addObject:(FTRUMViewModel *)model];
    }
    return YES;
}
@end

#import <limits.h>
#import <math.h>

// Model a successful HTTPS task at the URLSession interceptor boundary.
@interface FTRUMResourceTask : NSObject <NSCopying>
@property (nonatomic, strong) NSURLRequest *currentRequest;
@property (nonatomic, strong) NSHTTPURLResponse *response;
@end

@implementation FTRUMResourceTask
- (id)copyWithZone:(NSZone *)zone { return self; }
- (BOOL)ft_isWebSocketTask { return NO; }
- (BOOL)ft_hasCompletion { return YES; }
- (id)ft_visitorIDSnapshot { return nil; }
- (NSError *)error { return nil; }
- (NSURLSessionTaskState)state { return NSURLSessionTaskStateCompleted; }
@end

static NSDate *FTRUMResourceDate(NSTimeInterval offset) {
    return [NSDate dateWithTimeIntervalSince1970:1700000000 + offset];
}

// Foundation does not support constructing task or transaction metrics directly.
@interface FTRUMTransactionMetrics : NSObject
@end

@implementation FTRUMTransactionMetrics
- (NSURLSessionTaskMetricsResourceFetchType)resourceFetchType { return NSURLSessionTaskMetricsResourceFetchTypeNetworkLoad; }
- (NSDate *)domainLookupStartDate { return FTRUMResourceDate(0); }
- (NSDate *)domainLookupEndDate { return FTRUMResourceDate(0.5); }
- (NSDate *)connectStartDate { return FTRUMResourceDate(0.5); }
- (NSDate *)secureConnectionStartDate { return FTRUMResourceDate(1); }
- (NSDate *)secureConnectionEndDate { return FTRUMResourceDate(2); }
- (NSDate *)connectEndDate { return FTRUMResourceDate(2); }
- (NSDate *)requestStartDate { return FTRUMResourceDate(2); }
- (NSDate *)requestEndDate { return FTRUMResourceDate(2.5); }
- (NSDate *)responseStartDate { return FTRUMResourceDate(4); }
- (NSDate *)responseEndDate { return FTRUMResourceDate(6.5); }
- (int64_t)countOfRequestHeaderBytesSent { return 128; }
- (int64_t)countOfRequestBodyBytesSent { return 0; }
- (int64_t)countOfResponseHeaderBytesReceived { return 256; }
- (int64_t)countOfResponseBodyBytesReceived { return 1024; }
- (NSString *)remoteAddress { return @"192.0.2.1"; }
- (NSString *)networkProtocolName { return @"h2"; }
- (BOOL)isReusedConnection { return NO; }
@end

@interface FTRUMTaskMetrics : NSObject
@end

@implementation FTRUMTaskMetrics
- (NSDateInterval *)taskInterval {
    return [[NSDateInterval alloc] initWithStartDate:FTRUMResourceDate(0) endDate:FTRUMResourceDate(7)];
}
- (NSArray *)transactionMetrics { return @[[FTRUMTransactionMetrics new]]; }
@end

@interface FTURLSessionInterceptor (FTRUMResourceTesting)
@property (nonatomic, readonly) dispatch_queue_t queue;
@end

@interface FTRUMTest : XCTestCase
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *appid;
@property (nonatomic, copy) NSString *track_id;
@end
@implementation FTRUMTest

-(void)setUp{
    NSProcessInfo *processInfo = [NSProcessInfo processInfo];
    self.url = [processInfo environment][@"ACCESS_SERVER_URL"];
    self.appid = [processInfo environment][@"APP_ID"];
    self.track_id = [processInfo environment][@"TRACK_ID"];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
}
-(void)tearDown{
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [FTMobileAgent shutDown];
}
- (id<FTAppLifeCycleDelegate>)lifecycleForManager:(FTRUMManager *)manager {
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    return (id<FTAppLifeCycleDelegate>)dependencies.appStateHistory;
}
- (void)testInitialAppStateUpdatesFatalErrorContext{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc]init];
    FTFatalErrorContext *fatalErrorContext = [[FTFatalErrorContext alloc]initWithErrorInfoProvider:nil];
    dependencies.fatalErrorContext = fatalErrorContext;
    FTRUMManager *manager = [[FTRUMManager alloc]initWithRumDependencies:dependencies];

    FTFatalErrorContextModel *contextModel = [fatalErrorContext currentContextModel];
    XCTAssertEqualObjects(contextModel.appState, FTStringFromAppState(manager.appState));

    [manager syncProcess];
}
- (void)testAppStateConversionFunction{
    XCTAssertEqualObjects(FTStringFromAppState(FTAppStateUnknown), @"unknown");
    XCTAssertEqualObjects(FTStringFromAppState(FTAppStateStartUp), @"startup");
    XCTAssertEqualObjects(FTStringFromAppState(FTAppStateRun), @"run");
    XCTAssertEqualObjects(FTStringFromAppState(FTAppStateBackground), @"background");
    XCTAssertEqualObjects(FTStringFromAppState((FTAppState)-1), @"unknown");
    XCTAssertEqualObjects(FTStringFromAppState((FTAppState)(FTAppStateBackground + 1)), @"unknown");
    XCTAssertEqualObjects(FTStringFromAppState((FTAppState)NSUIntegerMax), @"unknown");
}

- (void)testStopViewKeepsExistingSelectorWithoutTimestampOverride {
    XCTAssertTrue([FTRUMManager instancesRespondToSelector:@selector(stopViewWithViewID:property:)]);
    XCTAssertFalse([FTRUMManager instancesRespondToSelector:NSSelectorFromString(@"stopViewWithViewID:property:time:")]);
}

- (void)testLongTaskANRDataRoundTripPreservesTimingAndStack {
    NSDictionary *data = @{
        @"startDate": @(100000000000LL),
        @"duration": @(2000000000LL),
        @"mainThreadBacktrace": @"stack"
    };
    FTLongTaskANRData *restored = [[FTLongTaskANRData alloc] initWithDictionary:data];
    XCTAssertNotNil(restored);
    XCTAssertEqual(restored.startTimeNs, 100000000000LL);
    XCTAssertEqual(restored.durationNs, 2000000000LL);
    XCTAssertEqualObjects(restored.mainThreadBacktrace, @"stack");
    NSDictionary *serialized = restored.convertToDictionary;
    XCTAssertEqualObjects(serialized, (@{
        @"startDate": @(100000000000LL),
        @"duration": @(2000000000LL),
        @"mainThreadBacktrace": @"stack",
        @"isANR": @NO
    }));
    FTLongTaskANRData *roundTrip = [[FTLongTaskANRData alloc] initWithDictionary:serialized];
    XCTAssertEqual(roundTrip.startTimeNs, 100000000000LL);
    XCTAssertEqual(roundTrip.durationNs, 2000000000LL);
    XCTAssertEqualObjects(roundTrip.mainThreadBacktrace, @"stack");
}

- (void)testAppStateHistoryUsesMetricInterval {
    FTRUMAppStateHistory *timeline = [[FTRUMAppStateHistory alloc] initWithState:@"foreground" timeNs:100];
    [timeline recordState:@"background" timeNs:200];
    [timeline recordState:@"foreground" timeNs:300];

    XCTAssertEqualObjects([timeline stateFrom:150 to:180], @"foreground");
    XCTAssertEqualObjects([timeline stateFrom:150 to:200], @"foreground");
    XCTAssertEqualObjects([timeline stateAt:200], @"background");
    XCTAssertEqualObjects([timeline stateFrom:200 to:200], @"unknown");
    XCTAssertEqualObjects([timeline stateFrom:150 duration:100], @"foreground_and_background");
    XCTAssertEqualObjects([timeline stateFrom:150 to:250], @"foreground_and_background");
    XCTAssertEqualObjects([timeline stateFrom:210 to:280], @"background");
    XCTAssertEqualObjects([timeline stateFrom:50 to:180], @"unknown");

    [timeline recordState:@"unknown" timeNs:400];
    XCTAssertEqualObjects([timeline stateFrom:350 to:450], @"foreground");
    XCTAssertEqualObjects([timeline stateAt:400], @"unknown");
    [timeline recordState:@"background" timeNs:500];
    XCTAssertEqualObjects([timeline stateFrom:350 to:550], @"foreground_and_background");
}

- (void)testAppStateHistoryIgnoresUnknownSegmentsWhenKnownStatesExist {
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"unknown" timeNs:100];
    [history recordState:@"foreground" timeNs:200];
    [history recordState:@"unknown" timeNs:300];
    [history recordState:@"background" timeNs:400];
    [history recordState:@"unknown" timeNs:500];

    NSArray<NSDictionary *> *cases = @[
        @{@"start": @100, @"end": @200, @"state": @"unknown"},
        @{@"start": @100, @"end": @250, @"state": @"foreground"},
        @{@"start": @200, @"end": @350, @"state": @"foreground"},
        @{@"start": @300, @"end": @450, @"state": @"background"},
        @{@"start": @400, @"end": @550, @"state": @"background"},
        @{@"start": @100, @"end": @400, @"state": @"foreground"},
        @{@"start": @100, @"end": @550, @"state": @"foreground_and_background"},
        @{@"start": @500, @"end": @550, @"state": @"unknown"},
        @{@"start": @50, @"end": @550, @"state": @"unknown"}
    ];
    for (NSDictionary *testCase in cases) {
        long long start = [testCase[@"start"] longLongValue];
        long long end = [testCase[@"end"] longLongValue];
        XCTAssertEqualObjects([history stateFrom:start to:end], testCase[@"state"]);
        XCTAssertEqualObjects([history stateFrom:start duration:end - start], testCase[@"state"]);
    }
    XCTAssertEqualObjects([history stateAt:150], @"unknown");
    XCTAssertEqualObjects([history stateAt:350], @"unknown");
}

- (void)testColdStartLongTaskBeforeFirstViewUsesKnownForegroundInterval {
    [self setRumConfig];
    FTRUMManager *originalManager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [[originalManager valueForKey:@"rumDependencies"] copy];
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    FTTestColdStartRUMManager *manager = [[FTTestColdStartRUMManager alloc] initWithRumDependencies:dependencies];
    [manager syncProcess];
    NSString *initialState = [dependencies.appStateHistory stateAt:[NSDate ft_currentNanosecondTimeStamp]];
    XCTAssertEqual(manager.appState, FTAppStateStartUp);
    XCTAssertEqualObjects(initialState, @"unknown");
    [dependencies.appStateHistory stopMonitoring];
    FTTestAppStateHistory *history = [[FTTestAppStateHistory alloc] initWithState:initialState timeNs:1791541735965618176LL];
    history.delegate = (id<FTRUMAppStateHistoryDelegate>)manager;
    dependencies.appStateHistory = history;
    [history startMonitoring];
    history.now = [NSDate dateWithTimeIntervalSince1970:1791541736901592064LL / 1e9];
    [(id<FTAppLifeCycleDelegate>)history applicationWillEnterForeground];
    XCTAssertEqual(manager.appState, FTAppStateRun);

    dispatch_queue_t rumQueue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(rumQueue);
    @try {
        [manager addLongTaskWithStack:@"cold-start-before-first-view"
                            duration:@(1132723712LL)
                           startTime:1791541736002983168LL];
        // A later transition must not enter the original LongTask interval.
        [history recordState:@"background" timeNs:1791541737135706880LL];
    } @finally {
        dispatch_resume(rumQueue);
    }
    [manager syncProcess];
    __block NSUInteger count = 0;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] timeCallBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, long long time, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK] && [fields[FT_KEY_LONG_TASK_STACK] isEqualToString:@"cold-start-before-first-view"]) {
            XCTAssertEqual(time, 1791541736002983168LL);
            XCTAssertEqualObjects(fields[FT_DURATION], @(1132723712LL));
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_NAME], @"RootView");
            count += 1;
        }
    }];
    XCTAssertEqual(count, 1U);
    [history stopMonitoring];
}

- (void)testAppStateHistoryRejectsInvalidIntervalsAndLateTransitions {
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground" timeNs:100];
    [history recordState:@"background" timeNs:200];

    XCTAssertEqualObjects([history stateFrom:150 duration:0], @"unknown");
    XCTAssertEqualObjects([history stateFrom:LLONG_MAX - 1 duration:2], @"unknown");
    XCTAssertTrue([history recordState:@"foreground" timeNs:150]);
    XCTAssertEqualObjects([history stateAt:200], @"unknown");
    XCTAssertEqualObjects([history stateFrom:110 to:160], @"unknown");
    XCTAssertEqualObjects([history stateFrom:210 to:220], @"unknown");
}

- (void)testClockRegressionDoesNotSuppressAutoViewLifecycle {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
    FTTestAutoViewLifecycle *autoView = [FTTestAutoViewLifecycle new];
    [dependencies.appStateHistory recordState:@"foreground"
                                      timeNs:[NSDate ft_currentNanosecondTimeStamp] + 1000000000LL];
    [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:autoView];
    @try {
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
        XCTAssertEqual(autoView.stopCount, 1U);
        XCTAssertEqual(manager.appState, FTAppStateBackground);
    } @finally {
        [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:autoView];
    }
    [manager syncProcess];
}

- (void)testAppStateHistoryDropsExpiredCoverage {
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground" timeNs:100];
    for (long long time = 101; time <= 230; time++) {
        NSString *state = time % 2 == 0 ? @"foreground" : @"background";
        [history recordState:state timeNs:time];
    }
    XCTAssertEqualObjects([history stateFrom:100 to:101], @"unknown");
    XCTAssertEqualObjects([history stateFrom:220 to:222], @"foreground_and_background");
}

- (void)testHistoryMonitoringRecordsBeforeCallbackAndStopsCleanly {
    FTTestAppStateHistory *history = [[FTTestAppStateHistory alloc] initWithState:@"background" timeNs:100000000000LL];
    FTTestAppStateHistoryDelegate *delegate = [FTTestAppStateHistoryDelegate new];
    history.delegate = delegate;
    history.now = [NSDate dateWithTimeIntervalSince1970:101];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
    XCTAssertEqual(delegate.changeCount, 0U);
    [history startMonitoring];
    [history startMonitoring];
    @try {
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
        XCTAssertEqual(delegate.changeCount, 1U);
        XCTAssertEqual(delegate.state, FTRUMAppStateForegroundOnly);
        XCTAssertEqual([delegate.eventTime ft_nanosecondTimeStamp], 101000000000LL);
        XCTAssertEqualObjects(delegate.recordedState, @"foreground");
        XCTAssertEqualObjects([history stateFrom:100000000000LL duration:2000000000LL], @"foreground_and_background");
        history.now = [NSDate dateWithTimeIntervalSince1970:102];
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
        XCTAssertEqual(delegate.changeCount, 1U);
    } @finally {
        [history stopMonitoring];
    }
    history.now = [NSDate dateWithTimeIntervalSince1970:103];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    XCTAssertEqual(delegate.changeCount, 1U);
}

- (void)testHistorySubscriptionDoesNotRetainHistory {
    __weak FTRUMAppStateHistory *weakHistory;
    @autoreleasepool {
        FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground" timeNs:100];
        weakHistory = history;
        [history startMonitoring];
    }
    XCTAssertNil(weakHistory);
}

- (void)testHistoryUpdatesRUMBeforeAnEarlierRegisteredForegroundDelegate {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    FTTestAutoViewLifecycle *autoView = [FTTestAutoViewLifecycle new];
    [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:autoView];
    FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
    [[self lifecycleForManager:manager] applicationDidEnterBackground];
    __block NSUInteger callbacks = 0;
    autoView.foregroundCallback = ^{
        callbacks += 1;
        XCTAssertEqual(manager.appState, FTAppStateRun);
        XCTAssertEqualObjects(dependencies.fatalErrorContext.currentContextModel.appState, @"run");
        XCTAssertEqualObjects([dependencies.appStateHistory stateAt:[NSDate ft_currentNanosecondTimeStamp]], @"foreground");
    };
    @try {
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
        XCTAssertEqual(callbacks, 1U);
    } @finally {
        autoView.foregroundCallback = nil;
        [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:autoView];
    }
    [manager syncProcess];
}

- (void)testHistoryUpdatesImmediatelyWithoutEnqueuingRUMData {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    FTTestRUMProcessingManager *manager = [[FTTestRUMProcessingManager alloc] initWithRumDependencies:dependencies];
    [manager syncProcess];
    NSUInteger processedBeforeLifecycle = manager.processedModelCount;
    [dependencies.appStateHistory stopMonitoring];
    FTTestAppStateHistory *history = [[FTTestAppStateHistory alloc] initWithState:@"background" timeNs:100000000000LL];
    history.delegate = (id<FTRUMAppStateHistoryDelegate>)manager;
    dependencies.appStateHistory = history;
    history.now = [NSDate dateWithTimeIntervalSince1970:101];
    [history startMonitoring];
    FTTestAutoViewLifecycle *autoView = [FTTestAutoViewLifecycle new];
    autoView.foregroundCallback = ^{
        // Advance the controlled clock as if a downstream delegate were slow.
        history.now = [NSDate dateWithTimeIntervalSince1970:111];
    };
    [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:autoView];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(queue);
    @try {
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
        XCTAssertEqual(manager.appState, FTAppStateRun);
        XCTAssertEqual(manager.processedModelCount, processedBeforeLifecycle);
        XCTAssertEqualObjects([history stateAt:101000000000LL], @"foreground");
        XCTAssertEqualObjects([history stateFrom:100000000000LL to:101000000000LL], @"background");
    } @finally {
        [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:autoView];
        autoView.foregroundCallback = nil;
        dispatch_resume(queue);
    }
    [manager syncProcess];
    XCTAssertEqual(manager.processedModelCount, processedBeforeLifecycle);
    XCTAssertEqualObjects([history stateAt:101000000000LL], @"foreground");
}

- (void)testManagerDeallocationStopsRetainedHistorySubscription {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    __weak FTRUMManager *weakManager;
    @autoreleasepool {
        FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
        weakManager = manager;
        [manager syncProcess];
        // Drain pending message-bus work before checking the manager's lifetime.
        [[FTModuleManager sharedInstance] syncProcess];
    }
    XCTAssertNil(weakManager);
    XCTAssertNil(dependencies.appStateHistory.delegate);
    XCTAssertFalse([[dependencies.appStateHistory valueForKey:@"monitoring"] boolValue]);
}

- (void)testManagerDeallocationAfterDelayedMessageReceiverRegistrationStopsHistory {
    FTRUMDependencies *dependencies = [FTRUMDependencies new];
    FTModuleManager *messageBus = [FTModuleManager sharedInstance];
    dispatch_queue_t messageQueue = [messageBus valueForKey:@"queue"];
    __weak FTRUMManager *weakManager;
    @autoreleasepool {
        // Context-source registration is synchronous. Finish initialization before
        // suspending the bus, then delay the asynchronous receiver registration.
        FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
        weakManager = manager;
        [manager syncProcess];
        dispatch_suspend(messageQueue);
        @try {
            [messageBus addMessageReceiver:manager];
            manager = nil;
            @autoreleasepool {
                // A pending registration legitimately retains the manager until it runs.
                XCTAssertNotNil(weakManager);
            }
            XCTAssertTrue([[dependencies.appStateHistory valueForKey:@"monitoring"] boolValue]);
        } @finally {
            dispatch_resume(messageQueue);
        }
    }
    [messageBus syncProcess];
    XCTAssertNil(weakManager);
    XCTAssertNil(dependencies.appStateHistory.delegate);
    XCTAssertFalse([[dependencies.appStateHistory valueForKey:@"monitoring"] boolValue]);
}

- (void)testViewAndResourceTrackBackgroundUntilResourceStops {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    id<FTAppLifeCycleDelegate> lifecycle = [self lifecycleForManager:manager];
    [lifecycle applicationDidBecomeActive];
    NSString *key = [FTBaseInfoHandler randomUUID];
    [manager startViewWithName:@"tracker-pending-resource"];
    [manager startResourceWithKey:key];
    [manager stopView];
    [manager syncProcess];

    __block BOOL initiallyForeground = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"tracker-pending-resource"]) {
            initiallyForeground = [fields[@"app_state"] isEqualToString:@"foreground"];
        }
    }];
    XCTAssertTrue(initiallyForeground);

    [lifecycle applicationDidEnterBackground];
    [manager stopResourceWithKey:key];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://example.com/tracker"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:key metrics:nil content:content];
    [manager syncProcess];

    __block BOOL viewMixed = NO;
    __block BOOL resourceMixed = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"tracker-pending-resource"]) {
            viewMixed |= [fields[@"app_state"] isEqualToString:@"foreground_and_background"];
        }
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_ID] isEqualToString:key]) {
            resourceMixed = [fields[@"app_state"] isEqualToString:@"foreground_and_background"];
        }
    }];
    XCTAssertTrue(viewMixed);
    XCTAssertTrue(resourceMixed);
}

- (void)testManualViewBackgroundStopUsesLifecycleTimeline {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    id<FTAppLifeCycleDelegate> lifecycle = [self lifecycleForManager:manager];
    [lifecycle applicationDidBecomeActive];
    [manager startViewWithName:@"tracker-background-stop"];
    [lifecycle applicationDidEnterBackground];
    [manager stopView];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] &&
            [tags[FT_KEY_VIEW_NAME] isEqualToString:@"tracker-background-stop"] &&
            ![fields[FT_KEY_IS_ACTIVE] boolValue]) {
            found = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground_and_background");
        }
    }];
    XCTAssertTrue(found);
}

- (void)testAutomaticViewStopsAfterHistoryRecordsBackgroundWithPendingResource {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[self lifecycleForManager:manager] applicationDidBecomeActive];

    FTRUMLifecycleTestViewController *controller = [FTRUMLifecycleTestViewController new];
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:controller animated:NO];
    [manager syncProcess];
    NSString *viewID = [[manager valueForKey:@"sessionHandler"] getCurrentViewID];
    XCTAssertNotNil(viewID);

    NSString *resourceKey = [FTBaseInfoHandler randomUUID];
    [manager startResourceWithKey:resourceKey];
    [manager syncProcess];
    dispatch_queue_t rumQueue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(rumQueue);
    @try {
        [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    } @finally {
        dispatch_resume(rumQueue);
    }
    [manager syncProcess];
    XCTAssertEqual(manager.appState, FTAppStateBackground);
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    XCTAssertEqualObjects(dependencies.fatalErrorContext.currentContextModel.appState, @"background");

    __block BOOL stoppedViewFound = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_ID] isEqualToString:viewID] && ![fields[FT_KEY_IS_ACTIVE] boolValue]) {
            stoppedViewFound = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
        }
    }];
    XCTAssertTrue(stoppedViewFound);

    [manager stopResourceWithKey:resourceKey];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://example.com/background-resource"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:resourceKey metrics:nil content:content];
    [manager syncProcess];

    __block BOOL mixedResourceFound = NO;
    __block BOOL mixedViewFound = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_ID] isEqualToString:resourceKey]) {
            mixedResourceFound = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground_and_background");
        } else if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_ID] isEqualToString:viewID] && ![fields[FT_KEY_IS_ACTIVE] boolValue]) {
            mixedViewFound |= [fields[@"app_state"] isEqualToString:@"foreground_and_background"];
        }
    }];
    XCTAssertTrue(mixedResourceFound);
    XCTAssertTrue(mixedViewFound);
}

- (void)testManualViewCrossingBackgroundUsesLifecycleTimeline {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[FTAutoTrackHandler sharedInstance] shutDown];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [manager startViewWithName:@"manual-background-view"];
    [manager syncProcess];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [manager stopView];
    [manager syncProcess];

    __block BOOL foundMixedView = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"manual-background-view"]) {
            foundMixedView |= [fields[@"app_state"] isEqualToString:@"foreground_and_background"];
        }
    }];
    XCTAssertTrue(foundMixedView);
}

- (void)testAutomaticViewRestartsAfterHistoryRecordsForeground {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[self lifecycleForManager:manager] applicationDidBecomeActive];

    FTRUMLifecycleTestViewController *controller = [FTRUMLifecycleTestViewController new];
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:controller animated:NO];
    [manager syncProcess];
    NSString *previousViewID = [[manager valueForKey:@"sessionHandler"] getCurrentViewID];

    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
    [manager syncProcess];

    NSString *currentViewID = [[manager valueForKey:@"sessionHandler"] getCurrentViewID];
    XCTAssertNotNil(currentViewID);
    XCTAssertNotEqualObjects(currentViewID, previousViewID);
    __block BOOL restartedViewFound = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_ID] isEqualToString:currentViewID]) {
            restartedViewFound = YES;
            XCTAssertTrue([fields[FT_KEY_IS_ACTIVE] boolValue]);
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
        }
    }];
    XCTAssertTrue(restartedViewFound);
}

- (void)testResourceStateStopsAtStopResourceRatherThanAddResource {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    id<FTAppLifeCycleDelegate> lifecycle = [self lifecycleForManager:manager];
    [lifecycle applicationDidBecomeActive];
    [manager startViewWithName:@"tracker-stopped-resource"];
    NSString *key = [FTBaseInfoHandler randomUUID];
    [manager startResourceWithKey:key];
    [manager stopResourceWithKey:key];
    [lifecycle applicationDidEnterBackground];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://example.com/stopped"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:key metrics:nil content:content];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_ID] isEqualToString:key]) {
            found = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
        }
    }];
    XCTAssertTrue(found);
}

- (void)testLifecycleChangesKeepManualActionUntilViewStops {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    id<FTAppLifeCycleDelegate> lifecycle = [self lifecycleForManager:manager];
    [lifecycle applicationDidBecomeActive];
    [manager startViewWithName:@"tracker-action-view"];
    [manager startAction:@"tracker-action" actionType:@"click" property:nil];
    NSString *key = [FTBaseInfoHandler randomUUID];
    [manager startResourceWithKey:key];
    [manager syncProcess];
    FTRUMSessionHandler *session = [manager valueForKey:@"sessionHandler"];
    FTRUMViewHandler *view = [[session valueForKey:@"viewHandlers"] lastObject];
    FTRUMActionHandler *action = [view valueForKey:@"actionHandler"];
    XCTAssertNotNil(action);

    [lifecycle applicationDidEnterBackground];
    [manager syncProcess];
    XCTAssertEqual([manager valueForKey:@"sessionHandler"], session);
    XCTAssertEqual([view valueForKey:@"actionHandler"], action);
    [lifecycle applicationWillEnterForeground];
    [manager syncProcess];
    XCTAssertEqual([view valueForKey:@"actionHandler"], action);
    [manager stopView];
    [manager syncProcess];
    XCTAssertNil([view valueForKey:@"actionHandler"]);
    [manager stopResourceWithKey:key];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://example.com/action"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:key metrics:nil content:content];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:@"tracker-action"]) {
            found = YES;
            XCTAssertNil(fields[@"app_state"]);
            XCTAssertEqualObjects(fields[FT_KEY_ACTION_RESOURCE_COUNT], @0);
        }
    }];
    XCTAssertTrue(found);
}

- (void)testLongTaskUsesOriginalIntervalAfterQueueDelay {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    long long start = [NSDate ft_currentNanosecondTimeStamp] - 10000000000LL;
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground" timeNs:start];
    [history recordState:@"background" timeNs:start + 1000000000LL];
    [history recordState:@"foreground" timeNs:start + 3000000000LL];
    dependencies.appStateHistory = history;
    [manager startViewWithName:@"tracker-long-task"];
    [manager syncProcess];

    NSArray<NSDictionary *> *cases = @[
        @{@"stack": @"foreground", @"start": @(start), @"duration": @(1000000000LL), @"state": @"foreground"},
        @{@"stack": @"mixed", @"start": @(start), @"duration": @(2000000000LL), @"state": @"foreground_and_background"},
        @{@"stack": @"background", @"start": @(start + 1000000000LL), @"duration": @(1000000000LL), @"state": @"background"},
        @{@"stack": @"restored-foreground", @"start": @(start + 3000000000LL), @"duration": @(1000000000LL), @"state": @"foreground"},
        @{@"stack": @"missing-coverage", @"start": @(start - 1000000000LL), @"duration": @(1000000000LL), @"state": @"unknown"},
        @{@"stack": @"zero-duration", @"start": @(start), @"duration": @0, @"state": @"unknown"}
    ];
    NSMutableDictionary<NSString *, NSDictionary *> *expectedByStack = [NSMutableDictionary dictionary];
    dispatch_queue_t rumQueue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(rumQueue);
    @try {
        for (NSDictionary *testCase in cases) {
            expectedByStack[testCase[@"stack"]] = testCase;
            [manager addLongTaskWithStack:testCase[@"stack"]
                                duration:testCase[@"duration"]
                               startTime:[testCase[@"start"] longLongValue]
                                property:@{@"test_context": @"kept"}];
        }
        // A transition after every measured interval must not affect its result.
        [history recordState:@"background" timeNs:start + 5000000000LL];
    } @finally {
        dispatch_resume(rumQueue);
    }
    [manager syncProcess];

    __block NSUInteger foundCount = 0;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] timeCallBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, long long time, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            NSDictionary *expected = expectedByStack[fields[FT_KEY_LONG_TASK_STACK]];
            XCTAssertNotNil(expected);
            XCTAssertEqual(time, [expected[@"start"] longLongValue]);
            XCTAssertEqualObjects(fields[FT_DURATION], expected[@"duration"]);
            XCTAssertEqualObjects(fields[@"app_state"], expected[@"state"]);
            XCTAssertEqualObjects(fields[@"test_context"], @"kept");
            foundCount += 1;
        }
    }];
    XCTAssertEqual(foundCount, cases.count);
}

- (void)testViewLoadingCacheWritesFollowRUMQueueOrder {
    FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:[FTRUMDependencies new]];
    [manager syncProcess];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    __block NSDictionary *beforeCreate;
    __block NSDictionary *afterCreate;
    // Read both representations so this regression also runs against the old
    // helper: its separate queue incorrectly makes the write visible early.
    NSDictionary *(^snapshot)(void) = ^NSDictionary *{
        id cache = [manager valueForKey:@"preViewDuration"];
        return [cache isKindOfClass:FTReadWriteHelper.class] ? [cache currentValue] : [cache copy];
    };
    dispatch_suspend(queue);
    @try {
        dispatch_async(queue, ^{ beforeCreate = snapshot(); });
        [manager onCreateView:@"ordered" loadTime:@60000000];
        dispatch_async(queue, ^{ afterCreate = snapshot(); });
    } @finally {
        dispatch_resume(queue);
    }
    [manager syncProcess];
    XCTAssertEqual(beforeCreate.count, 0u);
    XCTAssertEqualObjects(afterCreate[@"ordered"][@"duration"], @60000000);
}

- (void)testViewLoadingHandoffConsumesInSubmissionOrder {
    FTLoadingHandoffTestManager *manager = [[FTLoadingHandoffTestManager alloc] initWithRumDependencies:[FTRUMDependencies new]];
    [manager syncProcess];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(queue);
    @try {
        [manager onCreateView:@"same" loadTime:@60000000 loadStartEpochNs:@1000000000];
        [manager startViewWithName:@"same"];
        [manager startViewWithName:@"same"];
        // A late creation is available only to a subsequent start.
        [manager onCreateView:@"same" loadTime:@(-1)];
        [manager startViewWithName:@"same"];
        [manager onCreateView:@"same" loadTime:@10];
        [manager onCreateView:@"same" loadTime:@20];
        [manager startViewWithName:@"same"];
        // The legacy overload clears on nil; the precise overload ignores nil.
        NSNumber *missingDuration = nil;
        [manager onCreateView:@"same" loadTime:@30];
        [manager onCreateView:@"same" loadTime:missingDuration];
        [manager startViewWithName:@"same"];
        [manager onCreateView:@"same" loadTime:@40];
        [manager onCreateView:@"same" loadTime:missingDuration loadStartEpochNs:nil];
        [manager startViewWithName:@"same"];
        [manager onCreateView:@"other" loadTime:@50];
        [manager startViewWithName:@"missing"];
        [manager startViewWithName:@"other"];
        NSMutableString *name = [@"snapshot" mutableCopy];
        [manager onCreateView:name loadTime:@70];
        [name setString:@"changed-after-create"];
        NSMutableString *startName = [@"snapshot" mutableCopy];
        // Rejected starts must not consume a pending duration.
        [manager startViewWithViewID:@"" viewName:startName property:nil];
        [manager startViewWithName:startName];
        [startName setString:@"changed-after-start"];
    } @finally {
        dispatch_resume(queue);
    }
    [manager syncProcess];
    NSArray *expected = @[@60000000, @0, @(-1), @20, @0, @40, @0, @50, @70];
    XCTAssertEqual(manager.startedViews.count, expected.count);
    [manager.startedViews enumerateObjectsUsingBlock:^(FTRUMViewModel *view, NSUInteger idx, BOOL *stop) {
        XCTAssertEqualObjects(view.loading_time, expected[idx]);
        XCTAssertEqualObjects(view.loading_start_epoch_ns, idx == 0 ? @1000000000 : nil);
    }];
    XCTAssertEqualObjects(manager.startedViews.lastObject.view_name, @"snapshot");
}

- (void)testViewLoadingHandoffPreservesEventTimeDuringQueueDelay {
    FTLoadingHandoffTestManager *manager = [[FTLoadingHandoffTestManager alloc] initWithRumDependencies:[FTRUMDependencies new]];
    [manager syncProcess];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    NSDate *eventTime = [NSDate dateWithTimeIntervalSince1970:1700000000];
    Method method = class_getClassMethod(NSDate.class, @selector(date));
    IMP original = method_getImplementation(method);
    NSThread *testThread = NSThread.currentThread;
    IMP replacement = imp_implementationWithBlock(^NSDate *(id receiver) {
        if (NSThread.currentThread == testThread) return eventTime;
        return ((NSDate *(*)(id, SEL))original)(receiver, @selector(date));
    });
    dispatch_suspend(queue);
    method_setImplementation(method, replacement);
    @try {

        [manager onCreateView:@"delayed" loadTime:@60000000 loadStartEpochNs:@1699999999000000000LL];
        [manager startViewWithName:@"delayed"];

    } @finally {
        // The real clock is restored before processing can start.
        method_setImplementation(method, original);
        imp_removeBlock(replacement);
        dispatch_resume(queue);
    }
    [manager syncProcess];
    XCTAssertEqual(manager.startedViews.count, 1u);
    FTRUMViewModel *view = manager.startedViews.firstObject;
    XCTAssertEqualObjects(view.time, eventTime);
    XCTAssertEqualObjects(view.loading_time, @60000000);
    XCTAssertEqualObjects(view.loading_start_epoch_ns, @1699999999000000000LL);
}

- (void)testManualViewLoadingDoesNotInferStateFromDuration {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    long long now = [NSDate ft_currentNanosecondTimeStamp];
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground"
                                                                        timeNs:now - 10000000000LL];
    [history recordState:@"background" timeNs:now - 2000000000LL];
    [history recordState:@"foreground" timeNs:now - 1000000000LL];
    dependencies.appStateHistory = history;

    [manager onCreateView:@"manual-loading-state" loadTime:@(3000000000LL)];
    [manager startViewWithName:@"manual-loading-state"];
    [manager stopView];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"manual-loading-state"]) {
            found = YES;
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(3000000000LL));
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
            XCTAssertNil(fields[@"loading_time_app_state"]);
        }
    }];
    XCTAssertTrue(found);
}

- (void)testAutomaticViewAppStateIncludesBackgroundBeforeViewStart {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    long long now = [NSDate ft_currentNanosecondTimeStamp];
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground"
                                                                        timeNs:now - 10000000000LL];
    [history recordState:@"background" timeNs:now - 2500000000LL];
    [history recordState:@"foreground" timeNs:now - 1500000000LL];
    dependencies.appStateHistory = history;

    NSNumber *loadStartEpochNs = @(now - 3000000000LL);
    [manager onCreateView:@"auto-loading-gap" loadTime:@(2000000000LL) loadStartEpochNs:loadStartEpochNs];
    [manager startViewWithName:@"auto-loading-gap"];
    [manager stopView];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"auto-loading-gap"]) {
            found = YES;
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(2000000000LL));
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground_and_background");
            XCTAssertNil(fields[@"loading_time_app_state"]);
        }
    }];
    XCTAssertTrue(found);
}

- (void)testAutomaticViewStartUsesCapturedLoadStartAndPreservesIdentity {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    long long now = [NSDate ft_currentNanosecondTimeStamp];
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground"
                                                                        timeNs:now - 10000000000LL];
    [history recordState:@"background" timeNs:now - 2000000000LL];
    [history recordState:@"foreground" timeNs:now - 1000000000LL];
    dependencies.appStateHistory = history;

    NSNumber *loadStartEpochNs = @(now - 3000000000LL);
    [manager onCreateView:@"custom-native-auto-view" loadTime:@(1000000000LL) loadStartEpochNs:loadStartEpochNs];
    [manager startViewWithViewID:@"native-auto-view-id" viewName:@"custom-native-auto-view" property:@{@"custom": @"value"}];
    [manager stopViewWithViewID:@"native-auto-view-id" property:nil];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_ID] isEqualToString:@"native-auto-view-id"]) {
            found = YES;
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_NAME], @"custom-native-auto-view");
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(1000000000LL));
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground_and_background");
            XCTAssertEqualObjects(fields[@"custom"], @"value");
            XCTAssertNil(fields[@"loading_time_app_state"]);
        }
    }];
    XCTAssertTrue(found);
}

- (void)testViewLoadingUpdateWithoutStartUsesViewState {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    dependencies.appStateHistory = [[FTRUMAppStateHistory alloc]
        initWithState:@"foreground" timeNs:[NSDate ft_currentNanosecondTimeStamp] - 1000000000LL];
    [manager startViewWithName:@"updated-loading-state"];
    [[FTExternalDataManager sharedManager] updateViewLoadingTime:@(1234567)];
    [manager stopView];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] &&
            [tags[FT_KEY_VIEW_NAME] isEqualToString:@"updated-loading-state"] &&
            [fields[FT_KEY_LOADING_TIME] isEqual:@(1234567)]) {
            found = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
            XCTAssertNil(fields[@"loading_time_app_state"]);
        }
    }];
    XCTAssertTrue(found);
}

- (void)testExternalLoadingStartPreservesIntegerNanoseconds {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    // Foreground lasts exactly one ns before background. Rounding the loading
    // start through NSDate would change which states this interval includes.
    long long startNs = 1700000000000000123LL;
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc] initWithState:@"foreground" timeNs:startNs];
    [history recordState:@"background" timeNs:startNs + 1];
    dependencies.appStateHistory = history;
    [[FTExternalDataManager sharedManager] onCreateView:@"precise-loading"
                                              loadTime:@1234567
                                      loadStartEpochNs:@(startNs)];
    [manager startViewWithName:@"precise-loading"];
    [manager syncProcess];
    NSObject *session = [manager valueForKey:@"sessionHandler"];
    NSObject *view = [[session valueForKey:@"viewHandlers"] lastObject];
    XCTAssertEqual([[view valueForKey:@"loadingStartEpochNs"] longLongValue], startNs);
    [manager stopView];
    [manager syncProcess];
    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"precise-loading"]) {
            found = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground_and_background");
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @1234567);
        }
    }];
    XCTAssertTrue(found);
}

- (void)testInvalidLoadingStartFallsBackToViewStart {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    NSArray *inputs = @[[NSNull null], @0, @(-1), @(NAN), @(INFINITY), @(ULLONG_MAX), @(LLONG_MAX)];
    for (id input in inputs) {
        NSNumber *start = input == NSNull.null ? nil : input;
        [[FTExternalDataManager sharedManager] onCreateView:@"invalid-loading" loadTime:@123 loadStartEpochNs:start];
        [manager startViewWithName:@"invalid-loading"];
        [manager syncProcess];
        NSObject *session = [manager valueForKey:@"sessionHandler"];
        NSObject *view = [[session valueForKey:@"viewHandlers"] lastObject];
        NSDate *viewStart = [view valueForKey:@"viewStartTime"];
        XCTAssertEqual([[view valueForKey:@"loadingStartEpochNs"] longLongValue], [viewStart ft_nanosecondTimeStamp], @"input: %@", input);
        [manager stopView];
        [manager syncProcess];
    }
}

- (void)testExternalAutomaticViewUsesEpochNanosecondLoadingStart {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    long long now = [NSDate ft_currentNanosecondTimeStamp];
    FTRUMAppStateHistory *history = [[FTRUMAppStateHistory alloc]
        initWithState:@"foreground" timeNs:now - 10000000000LL];
    [history recordState:@"background" timeNs:now - 2000000000LL];
    [history recordState:@"foreground" timeNs:now - 1000000000LL];
    dependencies.appStateHistory = history;

    NSNumber *loadStartEpochNs = @(now - 3000000000LL);
    [[FTExternalDataManager sharedManager] onCreateView:@"external-auto-loading"
                                              loadTime:@(1000000000LL)
                                      loadStartEpochNs:loadStartEpochNs];
    [manager startViewWithName:@"external-auto-loading"];
    [manager stopView];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"external-auto-loading"]) {
            found = YES;
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(1000000000LL));
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground_and_background");
        }
    }];
    XCTAssertTrue(found);
}

- (void)testAutomaticViewLoadingOverThirtySecondsIsPreserved {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager onCreateView:@"auto-over-max" loadTime:@(30000000001LL) loadStartEpochNs:nil];
    [manager startViewWithName:@"auto-over-max"];
    [manager stopView];
    [manager syncProcess];

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"auto-over-max"]) {
            found = YES;
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(30000000001LL));
            XCTAssertNil(fields[@"noise_reduction"]);
            *stop = YES;
        }
    }];
    XCTAssertTrue(found);
}

- (void)testAutomaticViewLoadingAtThirtySecondsIsPreserved {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager onCreateView:@"auto-at-max" loadTime:@(30000000000LL) loadStartEpochNs:nil];
    [manager startViewWithName:@"auto-at-max"];
    [manager stopView];
    [manager syncProcess];

    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"auto-at-max"]) {
            found = YES;
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(30000000000LL));
            XCTAssertNil(fields[@"noise_reduction"]);
            *stop = YES;
        }
    }];
    XCTAssertTrue(found);
}

- (void)testManualViewLoadingOverThirtySecondsIsPreserved {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager onCreateView:@"manual-over-max" loadTime:@(45000000000LL)];
    [manager startViewWithName:@"manual-over-max"];
    [manager stopView];
    [manager syncProcess];

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"manual-over-max"]) {
            found = YES;
            XCTAssertEqualObjects(fields[FT_KEY_LOADING_TIME], @(45000000000LL));
            XCTAssertNil(fields[@"noise_reduction"]);
            *stop = YES;
        }
    }];
    XCTAssertTrue(found);
}
#if FT_HAS_UIKIT
- (void)testInactiveInterruptionDoesNotMarkMetricAsMixed {
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc] init];
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:dependencies];
    id<FTAppLifeCycleDelegate> delegate = [self lifecycleForManager:manager];

    [delegate applicationDidBecomeActive];
    long long start = [NSDate ft_currentNanosecondTimeStamp];
    [delegate applicationWillResignActive];
    [delegate applicationDidBecomeActive];
    // Synchronous no-op callbacks can finish within NSDate's timestamp resolution.
    long long end = MAX(start + 1, [NSDate ft_currentNanosecondTimeStamp]);
    XCTAssertEqualObjects([dependencies.appStateHistory stateFrom:start to:end], @"foreground");

    [delegate applicationDidEnterBackground];
    long long backgroundTime = [NSDate ft_currentNanosecondTimeStamp];
    XCTAssertEqualObjects([dependencies.appStateHistory stateAt:backgroundTime], @"background");
    if ([delegate respondsToSelector:@selector(applicationWillEnterForeground)]) {
        [delegate applicationWillEnterForeground];
    }
    long long beforeActive = [NSDate ft_currentNanosecondTimeStamp];
    XCTAssertEqualObjects([dependencies.appStateHistory stateAt:beforeActive], @"foreground");
    [delegate applicationDidBecomeActive];
    end = [NSDate ft_currentNanosecondTimeStamp];
    XCTAssertEqualObjects([dependencies.appStateHistory stateFrom:start to:end], @"foreground_and_background");
    [manager syncProcess];
}

- (void)testWillEnterForegroundUpdatesAppState{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc]init];
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc]initWithErrorInfoProvider:nil];
    FTRUMManager *manager = [[FTRUMManager alloc]initWithRumDependencies:dependencies];
    id<FTAppLifeCycleDelegate> delegate = [self lifecycleForManager:manager];
    [delegate applicationDidEnterBackground];
    if ([delegate respondsToSelector:@selector(applicationWillEnterForeground)]) {
        [delegate applicationWillEnterForeground];
    }

    XCTAssertEqual(manager.appState, FTAppStateRun);
    long long beforeActive = [NSDate ft_currentNanosecondTimeStamp];
    XCTAssertEqualObjects([dependencies.appStateHistory stateAt:beforeActive], @"foreground");

    [delegate applicationDidBecomeActive];
    long long afterActive = [NSDate ft_currentNanosecondTimeStamp];
    XCTAssertEqual(manager.appState, FTAppStateRun);
    XCTAssertEqualObjects([dependencies.appStateHistory stateAt:afterActive], @"foreground");
    [manager syncProcess];
}
#endif
#pragma mark ========== Session ==========

- (FTRUMSessionHandler *)sessionStartingAtForEventTimeTest:(NSDate *)startTime{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc] init];
    dependencies.sampleRate = 0;
    dependencies.sessionOnErrorSampleRate = 0;
    dependencies.appId = @"session-event-time-test";
    FTRUMDataModel *initialModel = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder time:startTime];
    return [[FTRUMSessionHandler alloc] initWithModel:initialModel dependencies:dependencies];
}

- (BOOL)processModel:(FTRUMDataModel *)model inTestSession:(FTRUMSessionHandler *)session{
    return [session.assistant process:model context:[[FTRUMPropertySnapshot alloc] initWithTags:nil customKeys:nil]];
}

- (void)testRUMDataModelUserInteractionClassification{
    NSSet<NSNumber *> *userInteractionTypes = [NSSet setWithArray:@[
        @(FTRUMDataViewStart),
        @(FTRUMDataStartAction),
        @(FTRUMDataAddAction),
    ]];

    for (FTRUMDataType type = FTRUMViewPlaceholder; type <= FTRUMSampleRateUpdate; type++) {
        FTRUMDataModel *model = [[FTRUMDataModel alloc] initWithType:type time:[NSDate date]];
        XCTAssertEqual(model.isUserInteraction, [userInteractionTypes containsObject:@(type)], @"Unexpected interaction classification for type: %lu", (unsigned long)type);
    }
}

- (void)testSessionInitializesInteractionTimeFromSessionStart{
    NSDate *startTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];

    XCTAssertEqualObjects([session valueForKey:@"sessionStartTime"], startTime);
    XCTAssertEqualObjects([session valueForKey:@"lastInteractionTime"], startTime);
    XCTAssertEqualObjects(session.context.sessionState.sessionFields[FT_RUM_KEY_SESSION_START_REASON], @"sdk_init");

    NSDate *rolloverTime = [startTime dateByAddingTimeInterval:60];
    FTRUMSessionHandler *newSession = [[FTRUMSessionHandler alloc] initWithExpiredSession:session time:rolloverTime];
    XCTAssertEqualObjects([newSession valueForKey:@"sessionStartTime"], rolloverTime);
    XCTAssertEqualObjects([newSession valueForKey:@"lastInteractionTime"], rolloverTime);
    XCTAssertEqualObjects(newSession.context.sessionState.sessionFields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_UNKNOWN);
}

- (void)testProcessStartTimeIsOmittedAcrossSessions{
    NSDate *eventTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:eventTime];
    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc] initWithExpiredSession:session
                                                                                         time:[eventTime dateByAddingTimeInterval:15 * 60]];
    XCTAssertNil(session.context.sessionState.sessionFields[@"process_start_time_ns"]);
    XCTAssertNil(renewedSession.context.sessionState.sessionFields[@"process_start_time_ns"]);
}

- (void)testSessionStartReasonSurvivesStateCopyAndSerialization{
    FTRUMSessionState *state = [self sessionStartingAtForEventTimeTest:[NSDate date]].context.sessionState;
    FTRUMSessionState *copiedState = [state copy];
    FTRUMSessionState *restoredState = [[FTRUMSessionState alloc] initWithDict:[state toDictionary]];

    XCTAssertEqualObjects(copiedState.session_start_reason, FT_RUM_SESSION_START_REASON_SDK_INIT);
    XCTAssertEqualObjects(restoredState.session_start_reason, FT_RUM_SESSION_START_REASON_SDK_INIT);
    XCTAssertEqualObjects(copiedState, state);
    XCTAssertEqualObjects(restoredState, state);

    NSMutableDictionary *legacyDictionary = [[state toDictionary] mutableCopy];
    [legacyDictionary removeObjectForKey:FT_RUM_KEY_SESSION_START_REASON];
    FTRUMSessionState *legacyState = [[FTRUMSessionState alloc] initWithDict:legacyDictionary];
    XCTAssertNil(legacyState.session_start_reason);
    XCTAssertNil(legacyState.sessionFields[FT_RUM_KEY_SESSION_START_REASON]);
    XCTAssertNil(legacyState.sessionFields[@"process_start_time_ns"]);

    legacyDictionary[@"process_start_time_ns"] = @1800000000000000000LL;
    FTRUMSessionState *restoredLegacyState = [[FTRUMSessionState alloc] initWithDict:legacyDictionary];
    XCTAssertNil(restoredLegacyState.sessionFields[@"process_start_time_ns"]);
    XCTAssertNil([restoredLegacyState toDictionary][@"process_start_time_ns"]);
}

- (void)testSessionStartReasonAtInactivityBoundary{
    NSDate *startTime = [NSDate dateWithTimeIntervalSince1970:1000000];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    FTRUMDataModel *beforeBoundary = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder
                                                                     time:[startTime dateByAddingTimeInterval:15 * 60 - 1]];
    FTRUMDataModel *atBoundary = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder
                                                                 time:[startTime dateByAddingTimeInterval:15 * 60]];

    XCTAssertTrue([self processModel:beforeBoundary inTestSession:session]);
    XCTAssertFalse([self processModel:atBoundary inTestSession:session]);
    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc] initWithExpiredSession:session time:atBoundary.time];
    XCTAssertEqualObjects(renewedSession.context.sessionState.sessionFields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_INACTIVITY_TIMEOUT);
    XCTAssertEqualObjects(session.context.sessionState.sessionFields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_SDK_INIT);
}

- (void)testSessionStartReasonAtMaximumDurationWithRecentInteractions{
    NSDate *startTime = [NSDate dateWithTimeIntervalSince1970:1000000];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    for (NSUInteger minute = 10; minute < 240; minute += 10) {
        FTRUMDataModel *interaction = [[FTRUMDataModel alloc] initWithType:FTRUMDataAddAction
                                                                      time:[startTime dateByAddingTimeInterval:minute * 60]];
        XCTAssertTrue([self processModel:interaction inTestSession:session]);
    }
    FTRUMDataModel *atMaximum = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder
                                                                 time:[startTime dateByAddingTimeInterval:4 * 60 * 60]];
    XCTAssertFalse([self processModel:atMaximum inTestSession:session]);
    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc] initWithExpiredSession:session time:atMaximum.time];
    XCTAssertEqualObjects(renewedSession.context.sessionState.sessionFields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_MAX_DURATION);
}

- (void)testSessionStartReasonWhenSamplingRateChangeRenewsSession{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc] init];
    dependencies.sampleRate = 100;
    dependencies.sessionOnErrorSampleRate = 0;
    dependencies.appId = @"sampling-change-test";
    NSDate *startTime = [NSDate dateWithTimeIntervalSince1970:1000000];
    FTRUMDataModel *initialModel = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder time:startTime];
    FTRUMSessionHandler *session = [[FTRUMSessionHandler alloc] initWithModel:initialModel dependencies:dependencies];
    dependencies.sampleRate = 0;
    FTRUMDataModel *updateModel = [[FTRUMDataModel alloc] initWithType:FTRUMSampleRateUpdate
                                                                  time:[startTime dateByAddingTimeInterval:60]];

    XCTAssertFalse([self processModel:updateModel inTestSession:session]);
    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc] initWithExpiredSession:session time:updateModel.time];
    XCTAssertEqualObjects(renewedSession.context.sessionState.sessionFields[FT_RUM_KEY_SESSION_START_REASON], @"sampling_changed");
}

- (void)testSampledSessionRenewalPublishesRenewedSessionStateToFatalErrorContext{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc] init];
    dependencies.sampleRate = 100;
    dependencies.sessionOnErrorSampleRate = 0;
    dependencies.appId = @"sampled-session-renewal-test";
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    NSDate *startTime = [NSDate date];
    FTRUMDataModel *initialModel = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder time:startTime];
    FTRUMSessionHandler *session = [[FTRUMSessionHandler alloc] initWithModel:initialModel dependencies:dependencies];

    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc]
        initWithExpiredSession:session
        time:[startTime dateByAddingTimeInterval:16 * 60]];
    FTRUMSessionState *publishedState = dependencies.fatalErrorContext.currentContextModel.lastSessionState;

    XCTAssertNotNil(publishedState);
    XCTAssertNotEqualObjects(renewedSession.context.sessionState.session_id, session.context.sessionState.session_id);
    XCTAssertEqualObjects(publishedState, renewedSession.context.sessionState);
    XCTAssertEqual(publishedState.sampleRate, 100);
    XCTAssertFalse(publishedState.sampled_for_error_session);
}

- (void)testErrorSampledSessionRenewalPublishesRenewedSessionStateToFatalErrorContext{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc] init];
    dependencies.sampleRate = 0;
    dependencies.sessionOnErrorSampleRate = 100;
    dependencies.appId = @"error-sampled-session-renewal-test";
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    NSDate *startTime = [NSDate date];
    FTRUMDataModel *initialModel = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder time:startTime];
    FTRUMSessionHandler *session = [[FTRUMSessionHandler alloc] initWithModel:initialModel dependencies:dependencies];

    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc]
        initWithExpiredSession:session
        time:[startTime dateByAddingTimeInterval:16 * 60]];
    FTRUMSessionState *publishedState = dependencies.fatalErrorContext.currentContextModel.lastSessionState;

    XCTAssertNotNil(publishedState);
    XCTAssertNotEqualObjects(renewedSession.context.sessionState.session_id, session.context.sessionState.session_id);
    XCTAssertEqualObjects(publishedState, renewedSession.context.sessionState);
    XCTAssertEqual(publishedState.sessionOnErrorSampleRate, 100);
    XCTAssertTrue(publishedState.sampled_for_error_session);
}

- (void)testUnsampledSessionRenewalKeepsFatalErrorSessionStateNil{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc] init];
    dependencies.sampleRate = 0;
    dependencies.sessionOnErrorSampleRate = 0;
    dependencies.appId = @"unsampled-session-renewal-test";
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    NSDate *startTime = [NSDate date];
    FTRUMDataModel *initialModel = [[FTRUMDataModel alloc] initWithType:FTRUMViewPlaceholder time:startTime];
    FTRUMSessionHandler *session = [[FTRUMSessionHandler alloc] initWithModel:initialModel dependencies:dependencies];

    FTRUMSessionHandler *renewedSession = [[FTRUMSessionHandler alloc]
        initWithExpiredSession:session
        time:[startTime dateByAddingTimeInterval:16 * 60]];

    XCTAssertNotNil(renewedSession.context.sessionState);
    XCTAssertNil(dependencies.fatalErrorContext.currentContextModel.lastSessionState);
}

- (void)testUserInteractionsAdvanceLastInteractionUsingModelTime{
    NSDate *startTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    NSArray<NSNumber *> *types = @[
        @(FTRUMDataViewStart),
        @(FTRUMDataStartAction),
        @(FTRUMDataAddAction),
    ];

    [types enumerateObjectsUsingBlock:^(NSNumber *type, NSUInteger index, BOOL *stop) {
        NSDate *eventTime = [startTime dateByAddingTimeInterval:index + 1];
        FTRUMDataModel *model = type.unsignedIntegerValue == FTRUMDataViewStart
            ? [[FTRUMViewModel alloc] initWithViewID:@"view" viewName:@"Home" viewReferrer:@""]
            : [[FTRUMActionModel alloc] initWithActionName:@"Tap" actionType:@"click"];
        model.type = type.unsignedIntegerValue;
        model.time = eventTime;
        XCTAssertTrue([self processModel:model inTestSession:session]);
        XCTAssertEqualObjects([session valueForKey:@"lastInteractionTime"], eventTime);
    }];
}

- (void)testNonInteractionModelsDoNotAdvanceLastInteractionTime{
    NSDate *startTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    NSArray<NSNumber *> *types = @[
        @(FTRUMDataStopAction),
        @(FTRUMDataLaunch),
        @(FTRUMDataResourceStart),
        @(FTRUMDataError),
        @(FTRUMDataLongTask),
    ];

    [types enumerateObjectsUsingBlock:^(NSNumber *type, NSUInteger index, BOOL *stop) {
        NSDate *eventTime = [startTime dateByAddingTimeInterval:index + 1];
        FTRUMDataModel *model = [[FTRUMDataModel alloc] initWithType:type.unsignedIntegerValue time:eventTime];
        XCTAssertTrue([self processModel:model inTestSession:session]);
        XCTAssertEqualObjects([session valueForKey:@"lastInteractionTime"], startTime);
    }];
}

- (void)testOutOfOrderInteractionDoesNotMoveLastInteractionBackward{
    NSDate *startTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    NSDate *lastInteractionTime = [startTime dateByAddingTimeInterval:10];
    [session setValue:lastInteractionTime forKey:@"lastInteractionTime"];
    FTRUMDataModel *olderInteraction = [[FTRUMDataModel alloc] initWithType:FTRUMDataAddAction
                                                                       time:[startTime dateByAddingTimeInterval:5]];

    XCTAssertTrue([self processModel:olderInteraction inTestSession:session]);
    XCTAssertEqualObjects([session valueForKey:@"lastInteractionTime"], lastInteractionTime);
}

- (void)testSessionTimesOutAtEventTimeBoundary{
    NSDate *startTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    FTRUMDataModel *boundaryEvent = [[FTRUMDataModel alloc] initWithType:FTRUMDataError
                                                                    time:[startTime dateByAddingTimeInterval:15 * 60]];

    XCTAssertFalse([self processModel:boundaryEvent inTestSession:session]);
}

- (void)testSessionExpiresAtMaximumDurationUsingEventTime{
    NSDate *startTime = [NSDate date];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    [session setValue:[startTime dateByAddingTimeInterval:4 * 60 * 60 - 60] forKey:@"lastInteractionTime"];
    FTRUMDataModel *boundaryEvent = [[FTRUMDataModel alloc] initWithType:FTRUMDataError
                                                                    time:[startTime dateByAddingTimeInterval:4 * 60 * 60]];

    XCTAssertFalse([self processModel:boundaryEvent inTestSession:session]);
}

- (void)testDelayedBackgroundLaunchStaysInCurrentSessionWithoutRenewingIt{
    NSDate *startTime = [NSDate dateWithTimeIntervalSinceNow:-(20 * 60)];
    FTRUMSessionHandler *session = [self sessionStartingAtForEventTimeTest:startTime];
    NSDate *lastInteractionTime = [NSDate date];
    [session setValue:lastInteractionTime forKey:@"lastInteractionTime"];
    FTRUMLaunchDataModel *launch = [[FTRUMLaunchDataModel alloc] initWithDuration:@(20 * 60 * NSEC_PER_SEC)];
    launch.time = startTime;

    XCTAssertTrue([self processModel:launch inTestSession:session]);
    XCTAssertEqualObjects([session valueForKey:@"lastInteractionTime"], lastInteractionTime);
}

- (void)testSessionIdChecks{
    [self setRumConfig];
    [self addErrorData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRecordModel *model = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:1 withType:FT_DATA_TYPE_RUM] firstObject];
    NSDictionary *dict = [FTJSONUtil dictionaryWithJsonString:model.data];
    NSString *op = dict[@"op"];
    XCTAssertTrue([op isEqualToString:@"RUM"]);
    NSDictionary *opdata = dict[FT_OPDATA];
    NSDictionary *tags = opdata[FT_TAGS];
    XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_ID]);
}
/**
 * Verify: session lasts 15m without new data, session update
 */
- (void)testSessionTimeElapse{
    [self setRumConfig];
    [self addErrorData:nil];
    [FTModelHelper startViewWithName:@"FirstView"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    
    FTRecordModel *oldModel = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:1 withType:FT_DATA_TYPE_RUM] firstObject];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    NSMutableArray<FTRUMHandler*> *viewHandlers = [session valueForKey:@"viewHandlers"];
    //Change the last recorded data of the session to 15 minutes ago to simulate session expiration
    NSTimeInterval aTimeInterval = [[NSDate date] timeIntervalSinceReferenceDate] + 60 * 15;
    NSDate *newDate = [NSDate dateWithTimeIntervalSinceReferenceDate:-aTimeInterval];
    [session setValue:newDate forKey:@"lastInteractionTime"];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMSessionHandler *newSession = [rum valueForKey:@"sessionHandler"];
    NSMutableArray *newViewHandlers = [newSession valueForKey:@"viewHandlers"];
    XCTAssertTrue(viewHandlers.count == newViewHandlers.count == 1);
    FTRUMViewHandler *viewHandler = (FTRUMViewHandler *)[viewHandlers lastObject];
    FTRUMViewHandler *newViewHandler = (FTRUMViewHandler *)[newViewHandlers lastObject];
    XCTAssertTrue([viewHandler.view_name isEqualToString:newViewHandler.view_name]);
    XCTAssertFalse([viewHandler.view_id isEqualToString:newViewHandler.view_id]);
    FTRecordModel *newModel = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM] lastObject];
    NSDictionary *dict = [FTJSONUtil dictionaryWithJsonString:oldModel.data];
    NSDictionary *opdata = dict[FT_OPDATA];
    NSDictionary *tags = opdata[FT_TAGS];
    NSString *oldSessionId =tags[FT_RUM_KEY_SESSION_ID];
    NSDictionary *newDict = [FTJSONUtil dictionaryWithJsonString:newModel.data];
    NSDictionary *newOpdata = newDict[FT_OPDATA];
    NSDictionary *newTags = newOpdata[FT_TAGS];
    NSString *newSessionId =newTags[FT_RUM_KEY_SESSION_ID];
    XCTAssertTrue(oldSessionId);
    XCTAssertTrue(newSessionId);
    XCTAssertFalse([oldSessionId isEqualToString:newSessionId]);
}
/**
 * Verify: session lasts 4 hours, session update
 */
- (void)testSessionTimeOut{
    [self setRumConfig];
    [self addErrorData:nil];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRecordModel *oldModel = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM] firstObject];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    //Change the start time of the session to 4 hours ago to simulate session expiration
    NSTimeInterval aTimeInterval = [[NSDate date] timeIntervalSinceReferenceDate] + 3600 * 4;
    NSDate *newDate = [NSDate dateWithTimeIntervalSinceReferenceDate:-aTimeInterval];
    [session setValue:newDate forKey:@"sessionStartTime"];
    
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRecordModel *newModel = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM] lastObject];
    NSDictionary *dict = [FTJSONUtil dictionaryWithJsonString:oldModel.data];
    NSDictionary *opdata = dict[FT_OPDATA];
    NSDictionary *tags = opdata[FT_TAGS];
    NSString *oldSessionId =tags[FT_RUM_KEY_SESSION_ID];
    NSDictionary *newDict = [FTJSONUtil dictionaryWithJsonString:newModel.data];
    NSDictionary *newOpdata = newDict[FT_OPDATA];
    NSDictionary *newTags = newOpdata[FT_TAGS];
    NSString *newSessionId =newTags[FT_RUM_KEY_SESSION_ID];
    XCTAssertTrue(oldSessionId);
    XCTAssertTrue(newSessionId);
    XCTAssertFalse([oldSessionId isEqualToString:newSessionId]);
}
- (void)testSessionTimeOutViewUpdate{
    NSString *key = [FTBaseInfoHandler randomUUID];
    [self setRumConfig];
    [FTModelHelper startViewWithName:@"FirstView"];
    [FTModelHelper startAction];
    [FTModelHelper startResource:key];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    NSMutableArray *viewHandlers = [session valueForKey:@"viewHandlers"];

    //Change the start time of the session to 4 hours ago to simulate session expiration
    NSTimeInterval aTimeInterval = [[NSDate date] timeIntervalSinceReferenceDate] + 3600 * 4;
    NSDate *newDate = [NSDate dateWithTimeIntervalSinceReferenceDate:-aTimeInterval];
    [session setValue:newDate forKey:@"sessionStartTime"];
    
    [self addLongTaskData:nil];
    [FTModelHelper stopErrorResource:key];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMSessionHandler *newSession = [rum valueForKey:@"sessionHandler"];
    NSMutableArray *newViewHandlers = [newSession valueForKey:@"viewHandlers"];
    XCTAssertTrue(viewHandlers.count == newViewHandlers.count == 1);
    FTRUMViewHandler *viewHandler = (FTRUMViewHandler *)[viewHandlers lastObject];
    FTRUMViewHandler *newViewHandler = (FTRUMViewHandler *)[newViewHandlers lastObject];
    NSInteger viewResourceCount = [[viewHandler valueForKey:@"viewResourceCount"] integerValue];
    NSInteger viewErrorCount = [[viewHandler valueForKey:@"viewErrorCount"] integerValue];
    NSInteger viewActionCount = [[viewHandler valueForKey:@"viewActionCount"] integerValue];
    NSInteger viewLongTaskCount = [[viewHandler valueForKey:@"viewLongTaskCount"] integerValue];

    NSInteger nViewResourceCount = [[newViewHandler valueForKey:@"viewResourceCount"] integerValue];
    NSInteger nViewErrorCount = [[newViewHandler valueForKey:@"viewErrorCount"] integerValue];
    NSInteger nViewActionCount = [[newViewHandler valueForKey:@"viewActionCount"] integerValue];
    NSInteger nViewLongTaskCount = [[newViewHandler valueForKey:@"viewLongTaskCount"] integerValue];
    XCTAssertTrue(viewResourceCount == 0 );
    XCTAssertTrue(viewErrorCount == 0 );
    XCTAssertTrue(viewActionCount == 0 );
    XCTAssertTrue(viewLongTaskCount == 0 );
    
    XCTAssertTrue(nViewResourceCount == nViewErrorCount == nViewActionCount == 0 );
    XCTAssertTrue(nViewLongTaskCount == 1);
    XCTAssertTrue([viewHandler.view_name isEqualToString:newViewHandler.view_name]);
    XCTAssertFalse([viewHandler.view_id isEqualToString:newViewHandler.view_id]);
}
#pragma mark ========== View ==========

/**
 * Verify the format of source:view data
 */
- (void)testAddViewDataAndFormatChecks{
    [self setRumConfig];
    [FTModelHelper startView];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasView = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            [self rumTags:tags];
            XCTAssertTrue([fields.allKeys containsObject:FT_KEY_VIEW_RESOURCE_COUNT]&&[fields.allKeys containsObject:FT_KEY_VIEW_ACTION_COUNT]&&[fields.allKeys containsObject:FT_KEY_VIEW_LONG_TASK_COUNT]&&[fields.allKeys containsObject:FT_KEY_VIEW_ERROR_COUNT]&&[fields.allKeys containsObject:FT_KEY_IS_ACTIVE]&&[fields.allKeys containsObject:FT_KEY_VIEW_UPDATE_TIME]&&[fields.allKeys containsObject:FT_KEY_TIME_SPENT]&&[fields.allKeys containsObject:FT_KEY_VIEW_LONG_TASK_RATE]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_ID]&&[tags.allKeys containsObject:FT_KEY_VIEW_NAME]);
            hasView = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasView);
}
- (void)testWrongFormatViewName{
    [self setRumConfig];
    [[FTExternalDataManager sharedManager] onCreateView:@"view1" loadTime:@1000000000];
    [[FTExternalDataManager sharedManager] startViewWithName:@""];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [FTModelHelper stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasEmptyViewName = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] length] == 0) {
            hasEmptyViewName = YES;
            *stop = YES;
        }
    }];
    XCTAssertFalse(hasEmptyViewName);
}
/**
 * Verify whether resource, action, error, long_task data is synchronized to view
 */
- (void)testViewUpdate{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startView];
    [self addLongTaskData:nil];
    [self addResource];
    [self addErrorData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasViewData = NO;
    __block NSInteger actionCount,trueActionCount=0;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && hasViewData == NO) {
            actionCount = [fields[FT_KEY_VIEW_ACTION_COUNT] integerValue];
            NSInteger errorCount = [fields[FT_KEY_VIEW_ERROR_COUNT] integerValue];
            NSInteger resourceCount = [fields[FT_KEY_VIEW_RESOURCE_COUNT] integerValue];
            NSInteger longTaskCount = [fields[FT_KEY_VIEW_LONG_TASK_COUNT] integerValue];
            hasViewData = YES;
            NSInteger updateTime = [fields[FT_KEY_VIEW_UPDATE_TIME] integerValue];
            XCTAssertTrue(errorCount == 1);
            XCTAssertTrue(longTaskCount == 1);
            XCTAssertTrue(resourceCount == 1);
            XCTAssertTrue(updateTime == 4);
        }else if([source isEqualToString:FT_RUM_SOURCE_ACTION]&&[tags[FT_KEY_ACTION_TYPE] isEqualToString:@"click"]){
            trueActionCount ++;
        }
    }];
    XCTAssertTrue(hasViewData);
    XCTAssertTrue(actionCount == trueActionCount);
    [FTModelHelper stopView];
}
- (void)testViewLongTaskRate{
    [self setRumConfig];
    [FTModelHelper startView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    FTRUMViewHandler *view = [[session valueForKey:@"viewHandlers"] lastObject];
    [view setValue:[NSDate dateWithTimeIntervalSinceNow:-10] forKey:@"viewStartTime"];

    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasViewData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [fields[FT_KEY_VIEW_LONG_TASK_COUNT] integerValue] == 1) {
            double viewLongTaskRate = [fields[FT_KEY_VIEW_LONG_TASK_RATE] doubleValue];
            long long timeSpent = [fields[FT_KEY_TIME_SPENT] longLongValue];

            XCTAssertTrue(timeSpent >= 10000000000);
            XCTAssertTrue(viewLongTaskRate > 0.49 && viewLongTaskRate < 0.51);
            hasViewData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
    [FTModelHelper stopView];
}
/// Verify: enableTraceUserView, application enters background and foreground, view will be automatically updated
- (void)testEnableTraceUserView_whenAppWillEnterForeground{
    [self setRumConfig];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = UIColor.whiteColor;
    [vc viewDidAppear:YES];
    
    [self addLongTaskData:nil];
    [self addResource];
    [self addErrorData:nil];
    __block NSDictionary *dict0;
    [[FTGlobalRumManager sharedInstance].rumManager getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        dict0 = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSString *view_id = dict0[FT_KEY_VIEW_ID];
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
   
    [[FTGlobalRumManager sharedInstance].rumManager getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        XCTAssertFalse([rumContext.allKeys containsObject:FT_KEY_VIEW_ID]);
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
   
    __block NSDictionary *dict2;
    [[FTGlobalRumManager sharedInstance].rumManager getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        dict2 = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];


    NSString *view_id2 = dict2[FT_KEY_VIEW_ID];
    XCTAssertTrue(view_id2);
    XCTAssertFalse([view_id2 isEqualToString:view_id]);
    XCTAssertTrue([dict0[FT_KEY_VIEW_NAME] isEqualToString:dict2[FT_KEY_VIEW_NAME]]);
}
- (void)testDisableTraceUserView_whenAppWillEnterForeground{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.enableTraceUserResource = YES;
    rumConfig.errorMonitorType = FTErrorMonitorAll;
    [FTMobileAgent startWithConfigOptions:config];
    
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [FTModelHelper startView];
    [FTModelHelper startView];
    [self addLongTaskData:nil];
    [self addResource];
    [self addErrorData:nil];
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    __block NSDictionary *dict ;
    [[FTGlobalRumManager sharedInstance].rumManager getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        dict = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSString *view_id = dict[FT_KEY_VIEW_ID];
    XCTAssertTrue(view_id);
    
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
    __block NSDictionary *dict2 ;
    [[FTGlobalRumManager sharedInstance].rumManager getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        dict2 = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    XCTAssertTrue([view_id isEqualToString:dict2[FT_KEY_VIEW_ID]]);
}

- (void)testUpdateViewLoadingTime{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    
    [FTModelHelper startViewWithName:@"first_view"];
    
    [FTModelHelper startViewWithName:@"second_view"];
    
    [[FTExternalDataManager sharedManager] updateViewLoadingTime:@(1234567)];
    
    [[FTExternalDataManager sharedManager] stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasView = NO;
    [FTModelHelper resolveModelArray:array idxCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop, NSUInteger idx) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            if ([tags[FT_KEY_VIEW_NAME] isEqualToString:@"second_view"]) {
                if ([fields[FT_KEY_VIEW_UPDATE_TIME] isEqual:@2]) {
                    XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@(1234567)]);
                }else{
                    XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@1000000000]);
                }
                hasView = YES;
            }else{
                XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@1000000000]);
            }
        }
    }];
    XCTAssertTrue(hasView);
    
}

- (void)testUpdateViewLoadingTime_whenViewInactive{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    
    [FTModelHelper startViewWithName:@"first_view"];
    
    [FTModelHelper startResource:@"resource_1"];
    
    [[FTExternalDataManager sharedManager] stopView];

    [[FTExternalDataManager sharedManager] updateViewLoadingTime:@(1234567)];
    
    [FTModelHelper stopErrorResource:@"resource_1"];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasView = NO;
    [FTModelHelper resolveModelArray:array idxCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop, NSUInteger idx) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            if ([tags[FT_KEY_VIEW_NAME] isEqualToString:@"first_view"]) {
                if ([fields[FT_KEY_VIEW_UPDATE_TIME] isEqual:@3]) {
                    hasView = YES;
                }
                XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@1000000000]);
            }
        }
    }];
    XCTAssertTrue(hasView);
}
#pragma mark ========== Resource ==========
   
-(void)testErrorResourceBindView{
    [self setRumConfig];
    [FTModelHelper startViewWithName:@"FirstView"];
    [FTModelHelper startAction];
    NSString *key = [FTBaseInfoHandler randomUUID];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key];
    [FTModelHelper stopView];
    [FTModelHelper startView];
    [FTModelHelper stopView];
    [FTModelHelper startView];
    FTResourceContentModel *model = [FTResourceContentModel new];
    model.url = [NSURL URLWithString:@"https://www.baidu.com/more/"];
    model.httpStatusCode = 404;
    model.httpMethod = @"GET";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:key];
    [[FTExternalDataManager sharedManager] addResourceWithKey:key metrics:nil content:model];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasResource = NO;
    [FTModelHelper resolveModelArray:array idxCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop, NSUInteger idx) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            XCTAssertTrue([tags[FT_KEY_ERROR_TYPE] isEqualToString:FT_NETWORK_ERROR]);
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"FirstView"]);
            hasResource = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResource);
}
- (void)testInactiveViewUpdateDoesNotOverrideCurrentRUMContext{
    [self setRumConfig];
    NSString *resourceKey = [FTBaseInfoHandler randomUUID];
    NSDictionary *firstProperty = @{@"view_context":@"first"};
    NSDictionary *secondProperty = @{@"view_context":@"second"};

    [[FTExternalDataManager sharedManager] startViewWithName:@"first_view" property:firstProperty];
    [[FTExternalDataManager sharedManager] startResourceWithKey:resourceKey];
    [[FTExternalDataManager sharedManager] startViewWithName:@"second_view" property:secondProperty];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    FTResourceContentModel *resource = [FTResourceContentModel new];
    resource.url = [NSURL URLWithString:@"https://example.com/resource"];
    resource.httpStatusCode = 200;
    resource.httpMethod = @"GET";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:resourceKey];
    [[FTExternalDataManager sharedManager] addResourceWithKey:resourceKey metrics:nil content:resource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [rum valueForKey:@"rumDependencies"];
    FTFatalErrorContextModel *contextModel = [dependencies.fatalErrorContext currentContextModel];
    NSDictionary *lastViewTags = contextModel.lastViewContext[@"tags"];
    NSDictionary *lastViewFields = contextModel.lastViewContext[@"fields"];

    XCTAssertEqualObjects(lastViewTags[FT_KEY_VIEW_NAME], @"second_view");
    XCTAssertTrue([lastViewFields[FT_KEY_IS_ACTIVE] boolValue]);

    __block NSDictionary *rumContext;
    [rum getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable context) {
        rumContext = context;
    }];
    [rum syncProcess];

    NSDictionary *activeViewContext = dependencies.lastViewUserCustomDatas;
    XCTAssertEqualObjects(rumContext[FT_KEY_VIEW_NAME], @"second_view");
    XCTAssertEqualObjects(activeViewContext[@"view_context"], @"second");
}
- (void)testStopViewClearsCrashViewContext{
    [self setRumConfig];
    NSDictionary *viewProperty = @{@"view_context":@"crash_context"};

    [[FTExternalDataManager sharedManager] startViewWithName:@"crash_view" property:viewProperty];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [rum valueForKey:@"rumDependencies"];
    FTFatalErrorContextModel *activeContextModel = [dependencies.fatalErrorContext currentContextModel];
    NSDictionary *activeViewTags = activeContextModel.lastViewContext[@"tags"];
    NSDictionary *activeViewFields = activeContextModel.lastViewContext[@"fields"];

    XCTAssertEqualObjects(activeViewTags[FT_KEY_VIEW_NAME], @"crash_view");
    XCTAssertTrue([activeViewFields[FT_KEY_IS_ACTIVE] boolValue]);
    XCTAssertEqualObjects(activeViewFields[@"view_context"], @"crash_context");

    [[FTExternalDataManager sharedManager] stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    FTFatalErrorContextModel *stoppedContextModel = [dependencies.fatalErrorContext currentContextModel];
    XCTAssertNil(stoppedContextModel.lastViewContext);
}
/**
 * Verify the format of source:resource data
 */
- (void)testAddResourceDataAndFormatChecks{
    NSArray *resourceTag = @[FT_KEY_RESOURCE_ID,
                             FT_KEY_RESOURCE_URL,
                             FT_KEY_RESOURCE_URL_HOST,
                             FT_KEY_RESOURCE_URL_PATH,
                             FT_KEY_RESOURCE_URL_PATH_GROUP,
                             FT_KEY_RESOURCE_TYPE,
                             FT_KEY_RESOURCE_METHOD,
                             FT_KEY_RESOURCE_STATUS,
                             FT_KEY_RESOURCE_STATUS_GROUP,
                             FT_KEY_RESPONSE_CONTENT_ENCODING,
                             FT_KEY_RESOURCE_TYPE,
                             FT_KEY_RESPONSE_CONTENT_ENCODING,
                             FT_KEY_RESPONSE_CONNECTION
                             
    ];
    NSArray *resourceField = @[FT_DURATION,
                               FT_KEY_RESOURCE_SIZE,
                               FT_KEY_RESOURCE_DNS,
                               FT_KEY_RESOURCE_TCP,
                               FT_KEY_RESOURCE_SSL,
                               FT_KEY_RESOURCE_TTFB,
                               FT_KEY_RESOURCE_TRANS,
                               FT_KEY_RESOURCE_FIRST_BYTE,
    ];
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addResource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasResource = NO;
    __block FTRecordModel *resourceModel;
    __block NSDictionary *fieldDict;
    [FTModelHelper resolveModelArray:array idxCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop, NSUInteger idx) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            [self rumTags:tags];
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_NAME]);
            [resourceTag enumerateObjectsUsingBlock:^(NSString   *obj, NSUInteger idx, BOOL * _Nonnull stop) {
                XCTAssertTrue([tags.allKeys containsObject:obj]);
            }];
            [resourceField enumerateObjectsUsingBlock:^(NSString   *obj, NSUInteger idx, BOOL * _Nonnull stop) {
                XCTAssertTrue([fields.allKeys containsObject:obj]);
            }];
            resourceModel = array[idx];
            fieldDict = fields;
            hasResource = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResource);
    FTRequestLineBody *lineBody = [[FTRequestLineBody alloc]init];
    lineBody.events = @[resourceModel];
    NSString *lineStr = [lineBody getRequestBodyWithEventArray:@[resourceModel] packageId:@"1.1.1" enableIntegerCompatible:NO];
    NSArray *nameAry = @[FT_KEY_RESOURCE_SIZE,FT_KEY_RESOURCE_DNS,FT_KEY_RESOURCE_TTFB,FT_KEY_RESOURCE_SSL,FT_KEY_RESOURCE_TCP,FT_KEY_RESOURCE_DNS,FT_KEY_RESOURCE_FIRST_BYTE,FT_DURATION,FT_KEY_RESOURCE_TRANS];
    for (NSString *name in nameAry) {
        NSString *line = [NSString stringWithFormat:@"%@=%@i",name,fieldDict[name]];
        XCTAssertTrue([lineStr containsString:line]);
    }
    
    [FTModelHelper stopView];
}

- (void)testAddErrorResource{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addErrorResource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            [self rumTags:tags];
            NSInteger errorCount = [fields[FT_KEY_VIEW_ERROR_COUNT] integerValue];
            NSInteger resourceCount = [fields[FT_KEY_VIEW_RESOURCE_COUNT] integerValue];
            XCTAssertTrue(errorCount == 1);
            XCTAssertTrue(resourceCount == 1);
            *stop = YES;
        }
    }];
}
- (void)testStopResourceInBackground{
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    NSString *viewID = [FTBaseInfoHandler randomUUID];
    // Exercise RUM background handling without relying on synthetic UIKit callbacks.
    [manager startViewWithViewID:viewID viewName:@"background-resource-page" property:nil];
    [manager syncProcess];
    FTRUMSessionHandler *sessionHandler = [manager valueForKey:@"sessionHandler"];
    NSArray<FTRUMViewHandler *> *initialViews = [sessionHandler valueForKey:@"viewHandlers"];
    NSPredicate *ownsView = [NSPredicate predicateWithBlock:^BOOL(FTRUMViewHandler *view, NSDictionary *bindings) {
        return [view.view_id isEqualToString:viewID];
    }];
    NSArray<FTRUMViewHandler *> *trackedViews = [initialViews filteredArrayUsingPredicate:ownsView];
    XCTAssertEqual(trackedViews.count, 1u);
    XCTAssertTrue(trackedViews.firstObject.isActiveView);
    XCTAssertEqual(trackedViews.firstObject.trackingType, FTRUMViewTrackingTypeAutomatic);

    NSString *key = [FTBaseInfoHandler randomUUID];
    NSURL *url = [NSURL URLWithString:@"https://www.baidu.com/more/"];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key];
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [manager syncProcess];
    NSArray<FTRUMViewHandler *> *viewHandlers = [[sessionHandler valueForKey:@"viewHandlers"] filteredArrayUsingPredicate:ownsView];
    XCTAssertEqual(viewHandlers.count, 1u);
    XCTAssertFalse(viewHandlers.firstObject.isActiveView);

    FTResourceContentModel *model = [FTResourceContentModel new];
    model.url = url;
    model.httpStatusCode = 404;
    model.httpMethod = @"GET";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:key];
    [[FTExternalDataManager sharedManager] addResourceWithKey:key metrics:nil content:model];
    [manager syncProcess];
    NSArray *newViewHandlers = [[sessionHandler valueForKey:@"viewHandlers"] filteredArrayUsingPredicate:ownsView];
    XCTAssertEqual(newViewHandlers.count, 0u);
    __block NSUInteger resourceCount = 0;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_ID] isEqualToString:key]) {
            resourceCount++;
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_ID], viewID);
        }
    }];
    XCTAssertEqual(resourceCount, 1u);
}
// When the next View Start, the duration of the current View is no longer updated (no new View data until the resource ends)
- (void)testGivenViewUnfinishedResource{
    [self setRumConfig];
    [FTModelHelper startViewWithName:@"TestDuration"];
    NSString *key = [FTBaseInfoHandler randomUUID];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key];
    [FTModelHelper stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block NSString *modelId,*viewId;
    [FTModelHelper resolveModelArray:array modelIdCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop, NSString *modelID) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            if([tags[FT_KEY_VIEW_NAME] isEqualToString:@"TestDuration"]){
                modelId = modelID;
                viewId = tags[FT_KEY_VIEW_ID];
                *stop = YES;
            }
        }
    }];
    [FTModelHelper startViewWithName:@"NextView"];
    [FTModelHelper stopView];
    [FTModelHelper startViewWithName:@"NextView"];
    [FTModelHelper stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    XCTAssertTrue(newArray.count>array.count);
    [FTModelHelper resolveModelArray:newArray modelIdCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop, NSString *modelID) {
        if ([tags[FT_KEY_VIEW_ID] isEqualToString:viewId]) {
            XCTAssertTrue([modelID isEqualToString:modelId]);
            *stop = YES;
        }
    }];
}
- (void)testErrorDurationResource{
    [self setRumConfig];
    [FTModelHelper startView];
    NSString *key = [FTBaseInfoHandler randomUUID];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key];
    FTResourceContentModel *model = [FTResourceContentModel new];
    model.url = [NSURL URLWithString:@"https://www.baidu.com/more/"];
    model.httpStatusCode = 404;
    model.httpMethod = @"GET";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:key];
    [[FTExternalDataManager sharedManager] addResourceWithKey:key metrics:nil content:model];
    NSString *key2 = [FTBaseInfoHandler randomUUID];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key2];
    XCTestExpectation *expectation = [[XCTestExpectation alloc]initWithDescription:@"expectation"];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [[FTExternalDataManager sharedManager] stopResourceWithKey:key2];
        [[FTExternalDataManager sharedManager] addResourceWithKey:key2 metrics:nil content:model];
        [expectation fulfill];
    });
    [self waitForExpectations:@[expectation]];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            NSNumber *duration = [fields valueForKey:FT_DURATION];
            XCTAssertTrue(duration.integerValue>0);
        }
    }];
}
- (void)testEnableResourceHostIP {
    [self setRumConfigEnableResourceHostIP:YES];
    [self verifyResource:^(NSDictionary *tags, NSDictionary *fields) {
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_HOST_IP], @"192.0.2.1");
    }];
}

- (void)testDisableResourceHostIP {
    [self setRumConfigEnableResourceHostIP:NO];
    [self verifyResource:^(NSDictionary *tags, NSDictionary *fields) {
        XCTAssertNil(tags[FT_KEY_RESOURCE_HOST_IP]);
    }];
}

- (void)testResourceTagsAndFields {
    [self setRumConfigEnableResourceHostIP:YES];
    [self verifyResource:^(NSDictionary *tags, NSDictionary *fields) {
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_SIZE], @1280);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_REQUEST_SIZE], @128);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_CONNECTION_REUSE], @NO);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_HTTP_PROTOCOL], @"h2");
        XCTAssertEqualObjects(fields[FT_DURATION], @7000000000);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_TCP], @1500000000);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_DNS], @500000000);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_SSL], @1000000000);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_TTFB], @2000000000);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_TRANS], @2500000000);
        XCTAssertEqualObjects(fields[FT_KEY_RESOURCE_FIRST_BYTE], @2000000000);

        XCTAssertNotNil(tags[FT_KEY_RESOURCE_ID]);
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_URL_HOST], @"example.com");
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_URL_PATH], @"/items/42");
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_URL_PATH_GROUP], @"/items/?");
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_TYPE], @"native");
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_METHOD], @"GET");
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_STATUS], @200);
        XCTAssertEqualObjects(tags[FT_KEY_RESOURCE_STATUS_GROUP], @"2xx");
    }];
}

- (void)verifyResource:(void (^)(NSDictionary *tags, NSDictionary *fields))callback {
    [FTModelHelper startView];
    NSURL *url = [NSURL URLWithString:@"https://example.com/items/42"];
    FTRUMResourceTask *snapshot = [FTRUMResourceTask new];
    snapshot.currentRequest = [NSURLRequest requestWithURL:url];
    snapshot.response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:@"HTTP/2" headerFields:nil];
    NSURLSessionTask *task = (id)snapshot;
    FTURLSessionInstrumentation *instrumentation = [FTURLSessionInstrumentation sharedInstance];
    XCTAssertTrue(instrumentation.shouldRUMInterceptor);
    id<FTURLSessionInterceptorProtocol> interceptor = instrumentation.interceptor;
    XCTAssertNotNil(interceptor);
    if (!interceptor) return;
    [interceptor interceptTask:task];
    [interceptor taskMetricsCollected:task metrics:(id)[FTRUMTaskMetrics new] custom:NO];
    [interceptor taskCompleted:task error:nil];
    dispatch_sync([(FTURLSessionInterceptor *)interceptor queue], ^{});
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSUInteger matches = 0;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_URL] isEqualToString:url.absoluteString]) {
            matches++;
            callback(tags, fields);
        }
    }];
    XCTAssertEqual(matches, 1u);
}

- (void)testNoRUMView_resource{
    [self setRumConfig];
    [self addResource:nil endContext:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            hasResourceData = YES;
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_TYPE]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_NAME]);
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
    [FTModelHelper startViewWithName:@"testNoRUMView_resource"];
    [self addResource:nil endContext:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    __block NSInteger hasViewData = NO;
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            hasViewData = YES;
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"testNoRUMView_resource"]);
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
}
#pragma mark ========== Action ==========

/**
 * Verify the format of source:action data
 */
- (void)testAddActionAndActionDataFormatChecks{
    [self setRumConfig];
    
    NSArray *oldArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper startView];
    [FTModelHelper startActionWithType:@"longTap"];
    [FTModelHelper startView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count>oldArray.count);
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            if([tags[FT_KEY_ACTION_TYPE] isEqualToString:@"longTap"]){
                [self rumTags:tags];
                XCTAssertTrue([fields.allKeys containsObject:FT_KEY_ACTION_LONG_TASK_COUNT]&&[fields.allKeys containsObject:FT_KEY_ACTION_RESOURCE_COUNT]&&[fields.allKeys containsObject:FT_KEY_ACTION_ERROR_COUNT]);
                XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_ID]&&[tags.allKeys containsObject:FT_KEY_ACTION_NAME]&&[tags.allKeys containsObject:FT_KEY_ACTION_TYPE]);
                XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_ID]);
                //            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_REFERRER]);
                XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_NAME]);
                XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_ID]);
                *stop = YES;
            }
        }
    }];
}
- (void)testStartActionHeatmapPayloadWritesDDPositionAndTarget {
    [self setRumConfig];
    [FTModelHelper startViewWithName:@"heatmap_view"];
    FTHeatmapIdentifier *identifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"096f3eb388a38ad189fd0aaee84e98a3"];
    FTHeatmapAttributes *attributes = [[FTHeatmapAttributes alloc]initWithIdentifier:identifier size:CGSizeMake(78, 18) location:CGPointMake(23, 7)];
    id<FTRumDatasProtocol> rum = [FTGlobalRumManager sharedInstance].rumManager;
    if ([rum respondsToSelector:@selector(startAction:actionType:property:heatmapAttributes:)]) {
        [rum startAction:@"heatmap_action" actionType:FT_KEY_ACTION_TYPE_CLICK property:nil heatmapAttributes:attributes];
    }
    [self waitForTimeInterval:0.2];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasHeatmapAction = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:@"heatmap_action"]) {
            XCTAssertEqualObjects(fields[@"action_position"][@"x"], @23);
            XCTAssertEqualObjects(fields[@"action_position"][@"y"], @7);
            XCTAssertEqualObjects(fields[@"action_target"][@"width"], @78);
            XCTAssertEqualObjects(fields[@"action_target"][@"height"], @18);
            XCTAssertEqualObjects(fields[@"action_target"][@"permanent_id"], @"096f3eb388a38ad189fd0aaee84e98a3");
            hasHeatmapAction = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasHeatmapAction);
}
- (void)testWrongFormatActionName{
    [self setRumConfig];
    [[FTExternalDataManager sharedManager] onCreateView:@"view1" loadTime:@1000000000];
    [[FTExternalDataManager sharedManager] startViewWithName:@"view1"];
    
    [[FTExternalDataManager sharedManager] startAction:@"" actionType:@"click" property:nil];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [[FTExternalDataManager sharedManager] stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasDatas = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            if(![tags[FT_KEY_ACTION_NAME] isEqualToString:@"app_cold_start"])
            {   hasDatas = YES;
                [tags[FT_KEY_ACTION_NAME] isEqualToString:@""];
                *stop = YES;
            }
        }
    }];
    XCTAssertTrue(hasDatas);
}
- (void)testActionWrongFormat{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startActionWithType:@""];
    [self waitForTimeInterval:0.1];
    [FTModelHelper startActionWithType:@"AA"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [self addErrorData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasClickAction = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            if(![tags[FT_KEY_ACTION_NAME] isEqualToString:@"app_cold_start"]){
                hasClickAction = YES;
                XCTAssertTrue([tags[FT_KEY_ACTION_TYPE] isEqualToString:@""]);
            }
        }
    }];
    XCTAssertTrue(hasClickAction);
    [FTModelHelper stopView];
}
- (void)testAddAction_NOView{
    [self setRumConfig];
    [FTMobileAgent clearAllData];
    NSDictionary *property = @{@"action_property":@"testAddAction_NOView"};
    [FTModelHelper addActionWithContext:property];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count >= 1);
    __block BOOL hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            XCTAssertTrue([fields[@"action_property"] isEqualToString:@"testAddAction_NOView"]);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
}
- (void)testAddAction_HasView{
    [self setRumConfig];
    [FTMobileAgent clearAllData];
    [FTModelHelper startView];
    NSDictionary *property = @{@"action_property":@"testAddAction_HasView"};
    [FTModelHelper addActionWithContext:property];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count >= 2);
    __block BOOL hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            XCTAssertTrue([fields[@"action_property"] isEqualToString:@"testAddAction_HasView"]);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
}
// addAction added Action does not affect StartA
- (void)testAddAction_HasStartAction{
    [self setRumConfig];
    [FTMobileAgent clearAllData];
    [FTModelHelper startView];
    NSDictionary *property = @{@"action_property":@"addAction"};
    [[FTExternalDataManager sharedManager] startAction:@"testAddAction_HasStartAction" actionType:@"click" property:nil];
    [FTModelHelper addActionWithContext:property];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    FTRUMViewHandler *view = [[session valueForKey:@"viewHandlers"] lastObject];
    FTRUMActionHandler *action = [view valueForKey:@"actionHandler"];
    NSString *actionName = [action valueForKey:@"action_name"];
    NSNumber *actionLongTaskCount = [action valueForKey:@"actionLongTaskCount"];
    
    XCTAssertTrue([actionName isEqualToString:@"testAddAction_HasStartAction"]);
    XCTAssertTrue([actionLongTaskCount isEqual:@1]);

    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count > 0);
    __block BOOL hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            XCTAssertTrue([fields[@"action_property"] isEqualToString:@"addAction"]);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
}
// Verify: action lasts 5s
- (void)testStartAddAction_AppendingResource_maxDuration{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [FTModelHelper startResource:@"aaa"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    FTRUMViewHandler *view = [[session valueForKey:@"viewHandlers"] lastObject];
    FTRUMActionHandler *action = [view valueForKey:@"actionHandler"];
    
    NSDate *newDate = [NSDate dateWithTimeIntervalSinceReferenceDate:-6];
    [action setValue:newDate forKey:@"actionStartTime"];
    
    //Change the last recorded data of the action to 6 seconds ago to simulate action expiration
    
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasClickAction = NO;
    __block BOOL hasLongTask = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            if([tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK]){
                XCTAssertTrue([fields[FT_KEY_ACTION_LONG_TASK_COUNT] isEqual:@0]);
                XCTAssertTrue([fields[FT_DURATION] isEqual:@5000000000]);
                hasClickAction = YES;
            }
        }else if([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]){
            XCTAssertFalse([tags.allKeys containsObject:FT_KEY_ACTION_ID]);
            hasLongTask  = YES;
        }
    }];
    XCTAssertTrue(hasClickAction);
    XCTAssertTrue(hasLongTask);
    [FTModelHelper stopView];
}
- (void)testStartAction_0_1s_ActionAbandon{
    [self setRumConfig];
    [FTModelHelper startView];
    [[FTExternalDataManager sharedManager] startAction:@"action1" actionType:@"click" property:nil];
    [[FTExternalDataManager sharedManager] startAction:@"action2" actionType:@"click" property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    FTRUMViewHandler *view = [[session valueForKey:@"viewHandlers"] lastObject];
    FTRUMActionHandler *action = [view valueForKey:@"actionHandler"];
    NSString *actionName = [action valueForKey:@"action_name"];
    XCTAssertTrue([actionName isEqualToString:@"action1"]);
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasClickAction = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            if([tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK]){
                hasClickAction = YES;
            }
        }
    }];
    XCTAssertFalse(hasClickAction);
    [FTModelHelper stopView];
}
// After 0.1s, a new event enters, the data will not be bound to the action, and the action will be closed
- (void)testStartAction_0_1s_NoDataBind{
    [self setRumConfig];
    [FTModelHelper startView];
    [[FTExternalDataManager sharedManager] startAction:@"testStartAction_0_1s_NoDataBind" actionType:@"click" property:nil];
    [self waitForTimeInterval:0.2];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    FTRUMViewHandler *view = [[session valueForKey:@"viewHandlers"] lastObject];
    FTRUMActionHandler *action = [view valueForKey:@"actionHandler"];
    NSLog(@"action_name: %@",action.context.action_name);
    XCTAssertNil(action);

    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasClickAction = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            if([tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK]){
                hasClickAction = YES;
                NSInteger longTaskCount = [fields[FT_KEY_VIEW_LONG_TASK_COUNT] integerValue];
                XCTAssertTrue(longTaskCount == 0);
            }
        }
    }];
    XCTAssertTrue(hasClickAction);
    [FTModelHelper stopView];
}
/**
 * Verify whether resource, error, long_task data is synchronized to action
 */
- (void)testStartAction_0_1s_DataBind{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addResource];
    [self addLongTaskData:nil];
    [self addErrorData:nil];
    [FTModelHelper stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            NSInteger errorCount = [fields[FT_KEY_ACTION_ERROR_COUNT] integerValue];
            NSInteger resourceCount = [fields[FT_KEY_ACTION_RESOURCE_COUNT] integerValue];
            NSInteger longTaskCount = [fields[FT_KEY_ACTION_LONG_TASK_COUNT] integerValue];
            XCTAssertTrue(errorCount == 1);
            XCTAssertTrue(longTaskCount == 1);
            XCTAssertTrue(resourceCount == 1);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
    [FTModelHelper stopView];
}
- (void)testStartAction_noView{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateRun;
    NSArray *oldArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper addActionWithContext:@{@"test":@"noView"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count>oldArray.count);
    __block NSInteger hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_TYPE]);
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
    [FTModelHelper startViewWithName:@"testNoRUMView_action"];
    [self addResource:nil endContext:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    __block NSInteger hasViewData = NO;
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"testNoRUMView_action"]) {
            hasViewData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
}
- (void)testRumInitDoesNotCreateApplicationLaunchWhenAutoActionEnabled{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.actionTrackingHandler = [FTNilLaunchActionTrackingHandler new];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasApplicationLaunchView = NO;
    __block BOOL hasLaunchAction = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            hasApplicationLaunchView = YES;
        } else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            hasLaunchAction = YES;
        }
    }];
    XCTAssertFalse(hasApplicationLaunchView);
    XCTAssertFalse(hasLaunchAction);
}
- (void)testRumInitDoesNotCreateApplicationLaunchWhenAutoActionDisabled{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasApplicationLaunchView = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            hasApplicationLaunchView = YES;
            *stop = YES;
        }
    }];
    XCTAssertFalse(hasApplicationLaunchView);
}
- (void)testSessionRefreshStopsFallbackViewWithoutCopyingIt{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.actionTrackingHandler = [FTNilLaunchActionTrackingHandler new];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    FTRUMManager *rumManager = [FTGlobalRumManager sharedInstance].rumManager;
    [rumManager syncProcess];
    rumManager.appState = FTAppStateStartUp;
    [self addErrorData:nil];
    [rumManager syncProcess];
    FTRUMSessionHandler *session = [rumManager valueForKey:@"sessionHandler"];
    __block NSString *previousSessionID = nil;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            previousSessionID = tags[FT_RUM_KEY_SESSION_ID];
            XCTAssertTrue([fields[FT_KEY_IS_ACTIVE] boolValue]);
            XCTAssertEqualObjects(fields[FT_RUM_KEY_SESSION_START_REASON], @"sdk_init");
            XCTAssertNil(fields[@"process_start_time_ns"]);
            *stop = YES;
        }
    }];
    XCTAssertTrue(previousSessionID.length > 0);

    [session setValue:[NSDate dateWithTimeIntervalSinceNow:-(15 * 60)] forKey:@"lastInteractionTime"];
    session.appState = FTAppStateRun;
    rumManager.appState = FTAppStateRun;
    [self addErrorData:nil];
    [rumManager syncProcess];

    FTRUMSessionHandler *newSession = [rumManager valueForKey:@"sessionHandler"];
    __block BOOL hasCopiedApplicationLaunch = NO;
    [[newSession valueForKey:@"viewHandlers"] enumerateObjectsUsingBlock:^(FTRUMViewHandler * _Nonnull viewHandler, NSUInteger idx, BOOL * _Nonnull stop) {
        if (viewHandler.fallbackView && [viewHandler.view_name isEqualToString:@"ApplicationLaunch"]) {
            hasCopiedApplicationLaunch = YES;
        }
    }];
    XCTAssertFalse(hasCopiedApplicationLaunch);

    NSString *newSessionID = newSession.context.sessionState.session_id;
    XCTAssertNotEqual(newSession, session);
    XCTAssertFalse([previousSessionID isEqualToString:newSessionID]);

    __block BOOL stoppedPreviousApplicationLaunch = NO;
    __block BOOL hasNewSessionApplicationLaunch = NO;
    __block BOOL hasNewSessionRootError = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:30 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        NSString *sessionID = tags[FT_RUM_KEY_SESSION_ID];
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR] && [sessionID isEqualToString:newSessionID]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            XCTAssertEqualObjects(fields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_INACTIVITY_TIMEOUT);
            XCTAssertNil(fields[@"process_start_time_ns"]);
            hasNewSessionRootError = YES;
        } else if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            if ([sessionID isEqualToString:previousSessionID] && ![fields[FT_KEY_IS_ACTIVE] boolValue]) {
                XCTAssertTrue([fields[FT_KEY_TIME_SPENT] longLongValue] > 0);
                XCTAssertEqualObjects(fields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_SDK_INIT);
                XCTAssertNil(fields[@"process_start_time_ns"]);
                stoppedPreviousApplicationLaunch = YES;
            }
            if ([sessionID isEqualToString:newSessionID]) {
                hasNewSessionApplicationLaunch = YES;
            }
        }
    }];
    XCTAssertTrue(hasNewSessionRootError);
    XCTAssertTrue(stoppedPreviousApplicationLaunch);
    XCTAssertFalse(hasNewSessionApplicationLaunch);
}
- (void)testNoActiveView_startupFallbackView{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateStartUp;
    [FTModelHelper addActionWithContext:@{@"test":@"startup"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasApplicationLaunchView = NO;
    __block BOOL hasApplicationLaunchAction = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            XCTAssertEqualObjects(fields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_SDK_INIT);
            XCTAssertNil(fields[@"process_start_time_ns"]);
            if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
                XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@(-1)]);
                hasApplicationLaunchView = YES;
            } else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
                hasApplicationLaunchAction = YES;
            }
        }
    }];
    XCTAssertTrue(hasApplicationLaunchView);
    XCTAssertTrue(hasApplicationLaunchAction);
}
- (void)testRealViewReferrerDoesNotUseFallbackView{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateStartUp;
    NSString *viewName = @"real_after_fallback";
    [FTModelHelper addActionWithContext:@{@"test":@"startup"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [FTModelHelper startViewWithName:viewName];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:20 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasApplicationLaunchView = NO;
    __block BOOL hasClosedApplicationLaunchView = NO;
    __block BOOL hasRealView = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            hasApplicationLaunchView = YES;
            if (![fields[FT_KEY_IS_ACTIVE] boolValue]) {
                hasClosedApplicationLaunchView = YES;
            }
        }else if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:viewName]){
            XCTAssertNil(tags[FT_KEY_VIEW_REFERRER]);
            hasRealView = YES;
        }
    }];
    XCTAssertTrue(hasApplicationLaunchView);
    XCTAssertTrue(hasClosedApplicationLaunchView);
    XCTAssertTrue(hasRealView);
}
- (void)testNoActiveView_launchActionUsesFallbackView{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateStartUp;
    NSString *actionName = @"manual_cold_start";
    NSNumber *duration = @200000000;
    [[FTGlobalRumManager sharedInstance].rumManager addLaunch:actionName
                                                         type:FT_LAUNCH_COLD
                                                   launchTime:[NSDate date]
                                                     duration:duration
                                                     property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:20 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasLaunchAction = NO;
    __block BOOL hasApplicationLaunchView = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:actionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            hasLaunchAction = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            XCTAssertEqual([fields[FT_KEY_VIEW_ACTION_COUNT] integerValue], 1);
            long long timeSpent = [fields[FT_KEY_TIME_SPENT] longLongValue];
            long long delta = timeSpent > duration.longLongValue
                ? timeSpent - duration.longLongValue
                : duration.longLongValue - timeSpent;
            XCTAssertTrue(delta < 1000000);
            hasApplicationLaunchView = YES;
        }
    }];
    XCTAssertTrue(hasLaunchAction);
    XCTAssertTrue(hasApplicationLaunchView);
}
- (void)testInitialLaunchActionReusesStartupFallbackAndUpdatesStartTime{
    [self setRumConfig];
    FTRUMManager *rumManager = [FTGlobalRumManager sharedInstance].rumManager;
    rumManager.appState = FTAppStateStartUp;
    [self addErrorData:nil];
    [rumManager syncProcess];

    FTRUMSessionHandler *session = [rumManager valueForKey:@"sessionHandler"];
    __block FTRUMViewHandler *applicationLaunch = nil;
    [[session valueForKey:@"viewHandlers"] enumerateObjectsUsingBlock:^(FTRUMViewHandler * _Nonnull viewHandler, NSUInteger idx, BOOL * _Nonnull stop) {
        if (viewHandler.isApplicationLaunchView) {
            applicationLaunch = viewHandler;
            *stop = YES;
        }
    }];
    XCTAssertNotNil(applicationLaunch);
    NSString *viewID = applicationLaunch.view_id;
    NSDate *launchTime = [applicationLaunch.viewStartTime dateByAddingTimeInterval:-10];

    NSString *actionName = @"cold_launch_after_startup_fallback";
    [rumManager addLaunch:actionName
                     type:FT_LAUNCH_COLD
               launchTime:launchTime
                 duration:@100
                 property:nil];
    [rumManager syncProcess];

    __block FTRUMViewHandler *reusedApplicationLaunch = nil;
    [[session valueForKey:@"viewHandlers"] enumerateObjectsUsingBlock:^(FTRUMViewHandler * _Nonnull viewHandler, NSUInteger idx, BOOL * _Nonnull stop) {
        if (viewHandler.isApplicationLaunchView) {
            reusedApplicationLaunch = viewHandler;
            *stop = YES;
        }
    }];
    XCTAssertEqualObjects(reusedApplicationLaunch.view_id, viewID);
    XCTAssertEqualWithAccuracy([reusedApplicationLaunch.viewStartTime timeIntervalSinceDate:launchTime], 0, 0.001);

    __block BOOL hasLaunchAction = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:20 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:actionName]) {
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_ID], viewID);
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_NAME], @"ApplicationLaunch");
            hasLaunchAction = YES;
        }
    }];
    XCTAssertTrue(hasLaunchAction);
}
- (void)testInitialLaunchActionsUseApplicationLaunchAndHotLaunchUsesRootFallback{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateRun;
    NSString *hotActionName = @"manual_hot_start";
    NSString *coldActionName = @"manual_cold_start";
    NSString *warmActionName = @"manual_warm_start";
    [[FTGlobalRumManager sharedInstance].rumManager addLaunch:hotActionName
                                                         type:FT_LAUNCH_HOT
                                                   launchTime:[NSDate date]
                                                     duration:@100
                                                     property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSDate *coldLaunchTime = [NSDate date];
    [[FTGlobalRumManager sharedInstance].rumManager addLaunch:coldActionName
                                                         type:FT_LAUNCH_COLD
                                                   launchTime:coldLaunchTime
                                                     duration:@100
                                                     property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSDate *warmLaunchTime = [coldLaunchTime dateByAddingTimeInterval:1];

    [[FTGlobalRumManager sharedInstance].rumManager addLaunch:warmActionName
                                                         type:FT_LAUNCH_WARM
                                                   launchTime:warmLaunchTime
                                                         duration:@100
                                                     property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMSessionHandler *session = [[FTGlobalRumManager sharedInstance].rumManager valueForKey:@"sessionHandler"];
    NSMutableArray<FTRUMHandler*> *viewHandlers = [session valueForKey:@"viewHandlers"];
    __block BOOL hasActiveRootView = NO;
    __block BOOL hasActiveApplicationLaunch = NO;
    [viewHandlers enumerateObjectsUsingBlock:^(FTRUMHandler * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        FTRUMViewHandler *viewHandler = (FTRUMViewHandler *)obj;
        if (viewHandler.isActiveView && [viewHandler.view_name isEqualToString:@"RootView"]) {
            hasActiveRootView = YES;
        } else if (viewHandler.isActiveView && [viewHandler.view_name isEqualToString:@"ApplicationLaunch"]) {
            hasActiveApplicationLaunch = YES;
        }
    }];
    XCTAssertTrue(hasActiveRootView);
    XCTAssertFalse(hasActiveApplicationLaunch);

    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:20 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasHotLaunchAction = NO;
    __block BOOL hasColdLaunchAction = NO;
    __block BOOL hasWarmLaunchAction = NO;
    __block NSString *coldApplicationLaunchViewID = nil;
    __block NSString *warmApplicationLaunchViewID = nil;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if (![source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            return;
        }
        if ([tags[FT_KEY_ACTION_NAME] isEqualToString:hotActionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            hasHotLaunchAction = YES;
        } else if ([tags[FT_KEY_ACTION_NAME] isEqualToString:coldActionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            coldApplicationLaunchViewID = tags[FT_KEY_VIEW_ID];
            hasColdLaunchAction = YES;
        } else if ([tags[FT_KEY_ACTION_NAME] isEqualToString:warmActionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            warmApplicationLaunchViewID = tags[FT_KEY_VIEW_ID];
            hasWarmLaunchAction = YES;
        }
    }];
    XCTAssertTrue(hasHotLaunchAction);
    XCTAssertTrue(hasColdLaunchAction);
    XCTAssertTrue(hasWarmLaunchAction);
    XCTAssertFalse([coldApplicationLaunchViewID isEqualToString:warmApplicationLaunchViewID]);

    __block BOOL hasClosedColdApplicationLaunch = NO;
    __block BOOL hasClosedWarmApplicationLaunch = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if (![source isEqualToString:FT_RUM_SOURCE_VIEW] || ![tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"] || [fields[FT_KEY_IS_ACTIVE] boolValue]) {
            return;
        }
        XCTAssertEqual([fields[FT_KEY_VIEW_ACTION_COUNT] integerValue], 1);
        if ([tags[FT_KEY_VIEW_ID] isEqualToString:coldApplicationLaunchViewID]) {
            hasClosedColdApplicationLaunch = YES;
        } else if ([tags[FT_KEY_VIEW_ID] isEqualToString:warmApplicationLaunchViewID]) {
            hasClosedWarmApplicationLaunch = YES;
        }
    }];
    XCTAssertTrue(hasClosedColdApplicationLaunch);
    XCTAssertTrue(hasClosedWarmApplicationLaunch);
}

- (void)testLaunchDurationPreservesRawValuesForAllLaunchTypes {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    NSArray<NSDictionary *> *cases = @[
        @{@"name": @"cold-at-max", @"type": FT_LAUNCH_COLD, @"duration": @(60000000000LL), @"role": FT_APP_LAUNCH_TYPE_FOREGROUND},
        @{@"name": @"cold-over-max", @"type": FT_LAUNCH_COLD, @"duration": @(60000000001LL), @"role": FT_APP_LAUNCH_TYPE_FOREGROUND},
        @{@"name": @"cold-background-short", @"type": FT_LAUNCH_COLD, @"duration": @(1000000000LL), @"role": FT_APP_LAUNCH_TYPE_BACKGROUND},
        @{@"name": @"cold-background-over", @"type": FT_LAUNCH_COLD, @"duration": @(61000000000LL), @"role": FT_APP_LAUNCH_TYPE_BACKGROUND},
        @{@"name": @"cold-unknown-over", @"type": FT_LAUNCH_COLD, @"duration": @(61000000000LL)},
        @{@"name": @"warm-over", @"type": FT_LAUNCH_WARM, @"duration": @(61000000000LL)},
        @{@"name": @"hot-over", @"type": FT_LAUNCH_HOT, @"duration": @(61000000000LL)},
        @{@"name": @"warm-at-max", @"type": FT_LAUNCH_WARM, @"duration": @(60000000000LL)},
        @{@"name": @"hot-at-max", @"type": FT_LAUNCH_HOT, @"duration": @(60000000000LL)},
    ];
    for (NSDictionary *testCase in cases) {
        NSString *role = testCase[@"role"];
        [manager addLaunch:testCase[@"name"]
                      type:testCase[@"type"]
                launchTime:[NSDate date]
                  duration:testCase[@"duration"]
                  property:role ? @{FT_KEY_APP_LAUNCH_TYPE: role} : nil];
    }
    [manager syncProcess];

    NSMutableDictionary<NSString *, NSDictionary *> *fieldsByName = [NSMutableDictionary dictionary];
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        NSString *name = tags[FT_KEY_ACTION_NAME];
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && name) {
            fieldsByName[name] = fields;
        }
    }];
    for (NSDictionary *testCase in cases) {
        NSDictionary *fields = fieldsByName[testCase[@"name"]];
        XCTAssertEqualObjects(fields[FT_DURATION], testCase[@"duration"], @"%@", testCase[@"name"]);
        XCTAssertEqualObjects(fields[FT_KEY_APP_LAUNCH_TYPE], testCase[@"role"]);
        XCTAssertNil(fields[@"app_state"]);
        XCTAssertNil(fields[@"noise_reduction"]);
    }
}
- (void)testLaunchActionUsesApplicationLaunchAndClosesWithActiveView{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateRun;
    NSString *viewName = @"launch_active_view";
    NSString *actionName = @"active_view_cold_start";
    NSNumber *duration = @200000000;
    [FTModelHelper startViewWithName:viewName];
    [[FTGlobalRumManager sharedInstance].rumManager addLaunch:actionName
                                                         type:FT_LAUNCH_COLD
                                                   launchTime:[NSDate date]
                                                     duration:duration
                                                     property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block NSString *applicationLaunchViewId = nil;
    __block BOOL hasLaunchAction = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:actionName]) {
            applicationLaunchViewId = tags[FT_KEY_VIEW_ID];
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            hasLaunchAction = YES;
        }
    }];
    XCTAssertTrue(hasLaunchAction);
    XCTAssertTrue(applicationLaunchViewId.length > 0);
    __block BOOL hasClosedApplicationLaunchView = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]
            && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]
            && [tags[FT_KEY_VIEW_ID] isEqualToString:applicationLaunchViewId]
            && [fields[FT_KEY_IS_ACTIVE] isEqual:@(NO)]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@(-1)]);
            XCTAssertEqual([fields[FT_KEY_VIEW_ACTION_COUNT] integerValue], 1);
            long long timeSpent = [fields[FT_KEY_TIME_SPENT] longLongValue];
            long long expected = [duration longLongValue];
            long long delta = timeSpent > expected ? timeSpent - expected : expected - timeSpent;
            XCTAssertTrue(delta < 1000000);
            hasClosedApplicationLaunchView = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasClosedApplicationLaunchView);
    FTRUMSessionHandler *session = [[FTGlobalRumManager sharedInstance].rumManager valueForKey:@"sessionHandler"];
    NSMutableArray<FTRUMHandler*> *viewHandlers = [session valueForKey:@"viewHandlers"];
    __block BOOL hasActiveRealView = NO;
    __block BOOL hasActiveApplicationLaunch = NO;
    [viewHandlers enumerateObjectsUsingBlock:^(FTRUMHandler * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        FTRUMViewHandler *viewHandler = (FTRUMViewHandler *)obj;
        if (viewHandler.isActiveView && [viewHandler.view_name isEqualToString:viewName]) {
            hasActiveRealView = YES;
        }
        if (viewHandler.isActiveView && [viewHandler.view_name isEqualToString:@"ApplicationLaunch"]) {
            hasActiveApplicationLaunch = YES;
        }
    }];
    XCTAssertTrue(hasActiveRealView);
    XCTAssertFalse(hasActiveApplicationLaunch);

    NSString *followUpActionName = @"active_view_action_after_launch";
    [[FTExternalDataManager sharedManager] addAction:followUpActionName actionType:FT_KEY_ACTION_TYPE_CLICK property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    __block BOOL followUpActionUsesRealView = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:followUpActionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:viewName]);
            followUpActionUsesRealView = YES;
        }
    }];
    XCTAssertTrue(followUpActionUsesRealView);
}
- (void)testInitialLaunchActionDoesNotCloseActiveRootFallbackView{
    [self setRumConfig];
    FTRUMManager *rumManager = [FTGlobalRumManager sharedInstance].rumManager;
    rumManager.appState = FTAppStateRun;
    NSString *beforeActionName = @"root_action_before_launch";
    NSString *launchActionName = @"cold_launch_after_root_fallback";
    NSString *afterActionName = @"root_action_after_launch";
    NSNumber *duration = @200000000;

    [[FTExternalDataManager sharedManager] addAction:beforeActionName actionType:FT_KEY_ACTION_TYPE_CLICK property:nil];
    [rumManager syncProcess];
    FTRUMSessionHandler *session = [rumManager valueForKey:@"sessionHandler"];
    NSArray<FTRUMViewHandler *> *viewHandlers = [session valueForKey:@"viewHandlers"];
    FTRUMViewHandler *rootView = viewHandlers.lastObject;
    XCTAssertTrue([rootView.view_name isEqualToString:@"RootView"]);
    NSString *rootViewID = rootView.view_id;
    NSDate *launchTime = [rootView.viewStartTime dateByAddingTimeInterval:-10];

    [rumManager addLaunch:launchActionName type:FT_LAUNCH_COLD launchTime:launchTime duration:duration property:nil];
    [rumManager syncProcess];
    XCTAssertTrue(rootView.isActiveView);
    XCTAssertEqualObjects(rootView.view_id, rootViewID);

    [[FTExternalDataManager sharedManager] addAction:afterActionName actionType:FT_KEY_ACTION_TYPE_CLICK property:nil];
    [rumManager syncProcess];

    __block BOOL hasClosedApplicationLaunch = NO;
    __block BOOL launchActionUsesApplicationLaunch = NO;
    __block BOOL afterActionUsesOriginalRootView = NO;
    __block NSString *applicationLaunchViewID = nil;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:launchActionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            applicationLaunchViewID = tags[FT_KEY_VIEW_ID];
            launchActionUsesApplicationLaunch = YES;
        } else if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:afterActionName]) {
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_ID], rootViewID);
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            afterActionUsesOriginalRootView = YES;
        }
    }];
    XCTAssertTrue(launchActionUsesApplicationLaunch);
    XCTAssertTrue(afterActionUsesOriginalRootView);
    XCTAssertTrue(applicationLaunchViewID.length > 0);
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]
            && [tags[FT_KEY_VIEW_ID] isEqualToString:applicationLaunchViewID]
            && ![fields[FT_KEY_IS_ACTIVE] boolValue]) {
            XCTAssertEqual([fields[FT_KEY_VIEW_ACTION_COUNT] integerValue], 1);
            long long timeSpent = [fields[FT_KEY_TIME_SPENT] longLongValue];
            long long delta = timeSpent > duration.longLongValue ? timeSpent - duration.longLongValue : duration.longLongValue - timeSpent;
            XCTAssertTrue(delta < 1000000);
            hasClosedApplicationLaunch = YES;
        }
    }];
    XCTAssertTrue(hasClosedApplicationLaunch);
}
- (void)testInitialLaunchActionDoesNotCloseActiveBackgroundFallbackView{
    [self setRumConfig];
    FTRUMManager *rumManager = [FTGlobalRumManager sharedInstance].rumManager;
    rumManager.appState = FTAppStateBackground;
    NSString *beforeActionName = @"background_action_before_launch";
    NSString *launchActionName = @"warm_launch_after_background_fallback";
    NSString *afterActionName = @"background_action_after_launch";
    NSNumber *duration = @200000000;

    [[FTExternalDataManager sharedManager] addAction:beforeActionName actionType:FT_KEY_ACTION_TYPE_CLICK property:nil];
    [rumManager syncProcess];
    FTRUMSessionHandler *session = [rumManager valueForKey:@"sessionHandler"];
    NSArray<FTRUMViewHandler *> *viewHandlers = [session valueForKey:@"viewHandlers"];
    FTRUMViewHandler *backgroundView = viewHandlers.lastObject;
    XCTAssertTrue([backgroundView.view_name isEqualToString:@"BackgroundView"]);
    NSString *backgroundViewID = backgroundView.view_id;
    NSDate *launchTime = [backgroundView.viewStartTime dateByAddingTimeInterval:-10];

    [rumManager addLaunch:launchActionName type:FT_LAUNCH_WARM launchTime:launchTime duration:duration property:nil];
    [rumManager syncProcess];
    XCTAssertTrue(backgroundView.isActiveView);
    XCTAssertEqualObjects(backgroundView.view_id, backgroundViewID);

    [[FTExternalDataManager sharedManager] addAction:afterActionName actionType:FT_KEY_ACTION_TYPE_CLICK property:nil];
    [rumManager syncProcess];

    __block BOOL hasClosedApplicationLaunch = NO;
    __block BOOL launchActionUsesApplicationLaunch = NO;
    __block BOOL afterActionUsesOriginalBackgroundView = NO;
    __block NSString *applicationLaunchViewID = nil;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:launchActionName]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            applicationLaunchViewID = tags[FT_KEY_VIEW_ID];
            launchActionUsesApplicationLaunch = YES;
        } else if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:afterActionName]) {
            XCTAssertEqualObjects(tags[FT_KEY_VIEW_ID], backgroundViewID);
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"BackgroundView"]);
            afterActionUsesOriginalBackgroundView = YES;
        }
    }];
    XCTAssertTrue(launchActionUsesApplicationLaunch);
    XCTAssertTrue(afterActionUsesOriginalBackgroundView);
    XCTAssertTrue(applicationLaunchViewID.length > 0);
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM] callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]
            && [tags[FT_KEY_VIEW_ID] isEqualToString:applicationLaunchViewID]
            && ![fields[FT_KEY_IS_ACTIVE] boolValue]) {
            XCTAssertEqual([fields[FT_KEY_VIEW_ACTION_COUNT] integerValue], 1);
            long long timeSpent = [fields[FT_KEY_TIME_SPENT] longLongValue];
            long long delta = timeSpent > duration.longLongValue ? timeSpent - duration.longLongValue : duration.longLongValue - timeSpent;
            XCTAssertTrue(delta < 1000000);
            hasClosedApplicationLaunch = YES;
        }
    }];
    XCTAssertTrue(hasClosedApplicationLaunch);
}
- (void)testNoActiveView_backgroundFallbackView{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateBackground;
    [FTModelHelper addActionWithContext:@{@"test":@"background"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasBackgroundView = NO;
    __block BOOL hasBackgroundAction = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([tags[FT_KEY_VIEW_NAME] isEqualToString:@"BackgroundView"]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
                XCTAssertTrue([fields[FT_KEY_LOADING_TIME] isEqual:@(-1)]);
                hasBackgroundView = YES;
            } else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
                hasBackgroundAction = YES;
            }
        }
    }];
    XCTAssertTrue(hasBackgroundView);
    XCTAssertTrue(hasBackgroundAction);
}
- (void)testRunningFallbackClosesApplicationLaunchBeforeLaunchAction{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateStartUp;
    [FTModelHelper addActionWithContext:@{@"test":@"startup"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateRun;
    [FTModelHelper addActionWithContext:@{@"test":@"run"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:20 withType:FT_DATA_TYPE_RUM];
    __block NSString *applicationLaunchViewId = nil;
    __block NSString *rootViewId = nil;
    __block BOOL hasClosedApplicationLaunchView = NO;
    __block BOOL hasActiveRootView = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [fields[@"test"] isEqualToString:@"startup"]) {
            applicationLaunchViewId = tags[FT_KEY_VIEW_ID];
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [fields[@"test"] isEqualToString:@"run"]) {
            rootViewId = tags[FT_KEY_VIEW_ID];
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
        } else if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]) {
            hasClosedApplicationLaunchView = hasClosedApplicationLaunchView || ![fields[FT_KEY_IS_ACTIVE] boolValue];
        } else if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]) {
            hasActiveRootView = hasActiveRootView || [fields[FT_KEY_IS_ACTIVE] boolValue];
        }
    }];
    XCTAssertTrue(applicationLaunchViewId.length > 0);
    XCTAssertTrue(rootViewId.length > 0);
    XCTAssertFalse([applicationLaunchViewId isEqualToString:rootViewId]);
    XCTAssertTrue(hasClosedApplicationLaunchView);
    XCTAssertTrue(hasActiveRootView);
}
- (void)testNoActiveView_runFallbackAssignsEventsToRootView{
    [self setRumConfig];
    [FTGlobalRumManager sharedInstance].rumManager.appState = FTAppStateRun;
    NSString *actionName = @"no_active_view_action";
    NSString *launchActionName = @"no_active_view_launch";
    [self addErrorData:nil];
    [self addLongTaskData:nil];
    [[FTExternalDataManager sharedManager] addAction:actionName actionType:FT_KEY_ACTION_TYPE_CLICK property:nil];
    [self addResource];
    [[FTGlobalRumManager sharedInstance].rumManager addLaunch:launchActionName
                                                         type:FT_LAUNCH_COLD
                                                   launchTime:[NSDate date]
                                                     duration:@100
                                                     property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasError = NO, hasAction = NO, hasResource = NO, hasLongTask = NO, hasLaunch = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]
            || ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:actionName])
            || [source isEqualToString:FT_RUM_SOURCE_RESOURCE]
            || [source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
        }
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            hasError = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:actionName]){
            hasAction = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]){
            hasResource = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]){
            hasLongTask = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_NAME] isEqualToString:launchActionName]){
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"ApplicationLaunch"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
            XCTAssertTrue([fields[FT_DURATION] isEqual:@100]);
            hasLaunch = YES;
        }
    }];
    XCTAssertTrue(hasError);
    XCTAssertTrue(hasAction);
    XCTAssertTrue(hasResource);
    XCTAssertTrue(hasLongTask);
    XCTAssertTrue(hasLaunch);
}
- (void)testStartAction_stopBy_stopViewORStartNewView{
    [self setRumConfig];
    [FTModelHelper startAction];
    [FTModelHelper startView];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count>=3);
    __block NSInteger hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            NSInteger longTaskCount = [fields[FT_KEY_VIEW_LONG_TASK_COUNT] integerValue];
            XCTAssertTrue(longTaskCount == 0);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
    [FTMobileAgent clearAllData];
    [FTModelHelper startAction];
    [FTModelHelper startResource:@"aaa"];
    [self waitForTimeInterval:0.2];
    [FTModelHelper stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    hasActionData = NO;
    [FTModelHelper resolveModelArray:array callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            NSInteger resourceCount = [fields[FT_KEY_VIEW_RESOURCE_COUNT] integerValue];
            XCTAssertTrue(resourceCount == 0);
            int duration = [fields[FT_DURATION] intValue];
            XCTAssertTrue(duration>200000000);
            hasActionData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasActionData);
}

#pragma mark ========== Error ==========

- (void)testAddErrorData{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addErrorData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_NAME]);
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_TYPE]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_NAME]);
            hasErrorData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasErrorData);
}

- (void)testAddErrorSituation{
    [self setRumConfig];
    [FTModelHelper startView];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"test" state:FTAppStateUnknown message:@"message" stack:@"stack" property:nil];
    [FTModelHelper addActionWithContext:@{@"test":@"error"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO,hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            XCTAssertTrue([tags[FT_KEY_ERROR_SITUATION] isEqualToString:@"unknown"]);
            hasErrorData = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]){
            if ([fields.allKeys containsObject:@"test"]) {
                XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_ID]);
                hasActionData = YES;
            }
        }
    }];
    XCTAssertTrue(hasErrorData);
    XCTAssertTrue(hasActionData);

}
- (void)testAddErrorInvalidSituationFallsBackToUnknown{
    [self setRumConfig];
    [FTModelHelper startView];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"test"
                                                     state:(FTAppState)NSUIntegerMax
                                                   message:@"invalid state"
                                                     stack:@"stack"
                                                  property:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR] && [fields[FT_KEY_ERROR_MESSAGE] isEqualToString:@"invalid state"]) {
            XCTAssertEqualObjects(tags[FT_KEY_ERROR_SITUATION], @"unknown");
            hasErrorData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasErrorData);
}
- (void)testWrongFormatErrorData{
    [self setRumConfig];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"" message:@"testWrongError" stack:@"error testWrongError"];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"ios_crash" message:@"" stack:@"error testWrongError"];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"ios_crash" message:@"testWrongError" stack:@""];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block int hasDatasCount = 0;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            hasDatasCount ++;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasDatasCount == 1);
}
- (void)testErrorSituation{
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    [dependencies.appStateHistory stopMonitoring];
    // Model an inactive startup consistently in both manager and lifecycle history.
    dependencies.appStateHistory = [[FTRUMAppStateHistory alloc]
        initWithState:@"unknown" timeNs:[NSDate ft_currentNanosecondTimeStamp]];
    dependencies.appStateHistory.delegate = (id<FTRUMAppStateHistoryDelegate>)manager;
    [dependencies.appStateHistory startMonitoring];
    manager.appState = FTAppStateStartUp;
    [[FTExternalDataManager sharedManager] addErrorWithType:@"ios_crash" message:@"testSituation_startup" stack:@"error stack"];
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"ios_crash" message:@"testSituation_run" stack:@"error stack"];
    [[NSNotificationCenter defaultCenter]
     postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    [[FTExternalDataManager sharedManager] addErrorWithType:@"ios_crash" message:@"testSituation_background" stack:@"error stack"];

    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block int hasDatasCount = 0;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            hasDatasCount ++;
            NSString *errorMessage = fields[FT_KEY_ERROR_MESSAGE];
            NSString *errorSituation = tags[FT_KEY_ERROR_SITUATION];
            NSString *situation = [errorMessage substringFromIndex:14];
            XCTAssertEqualObjects(errorSituation, situation);
        }
    }];
    XCTAssertEqual(hasDatasCount, 3);
    
}
#pragma mark ========== Long Task ==========

- (void)testAddLongTaskData{
    [self setRumConfig];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasDatas = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_ACTION_NAME]);
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_RUM_KEY_SESSION_TYPE]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_ID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_VIEW_NAME]);
            hasDatas = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasDatas);
}
- (void)testWrongFormatLongTaskData{
    [self setRumConfig];
    [[FTExternalDataManager sharedManager] onCreateView:@"LongTask" loadTime:@1000000000];
    [[FTExternalDataManager sharedManager] startViewWithName:@"LongTask"];
    
    [[FTExternalDataManager sharedManager] addLongTaskWithStack:@"" duration:@1200000000];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasDatas = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            hasDatas = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasDatas);
}
#pragma mark ========== RUM Config ==========
- (void)testSampleRate0{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.samplerate = 0;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    
    NSArray *oldArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addErrorData:nil];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count == oldArray.count);
    [FTModelHelper stopView];
}
- (void)testSampleRate100{
    [self setRumConfig];
    
    NSArray *oldArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    
    [FTModelHelper startView];
    [FTModelHelper startAction];
    [self addErrorData:nil];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count > oldArray.count);
}
/**
 * Verify FTTraceConfig enableLinkRumData
 * Need to set networkTraceType = FTNetworkTraceTypeDDtrace
 */
- (void)testTraceLinkRumData{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.enableTraceUserView = YES;
    rumConfig.enableTraceUserResource = YES;
    FTTraceConfig *traceConfig = [[FTTraceConfig alloc]init];
    traceConfig.networkTraceType = FTNetworkTraceTypeDDtrace;
    traceConfig.enableLinkRumData = YES;
    traceConfig.enableAutoTrace = YES;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTMobileAgent sharedInstance] startTraceWithConfigOptions:traceConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [FTModelHelper startView];
    [self addErrorData:nil];
    [self addResource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasResourceData;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_SPANID]);
            XCTAssertTrue([tags.allKeys containsObject:FT_KEY_TRACEID]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData == YES);
}
- (void)testNotTraceLinkRumData{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.enableTraceUserView = YES;
    rumConfig.enableTraceUserResource = YES;
    FTTraceConfig *traceConfig = [[FTTraceConfig alloc]init];
    traceConfig.networkTraceType = FTNetworkTraceTypeDDtrace;
    traceConfig.enableLinkRumData = NO;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTMobileAgent sharedInstance] startTraceWithConfigOptions:traceConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [FTModelHelper startView];
    [self addErrorData:nil];
    [self addResource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasResourceData;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertFalse([tags.allKeys containsObject:FT_KEY_SPANID]);
            XCTAssertFalse([tags.allKeys containsObject:FT_KEY_TRACEID]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData == YES);
}
- (void)testRUMGlobalContext{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"track_id":@"testGlobalTrack"};
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    
    [FTModelHelper startView];
    [self addErrorData:nil];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    FTRecordModel *model = [newArray firstObject];
    NSDictionary *dict =  [FTJSONUtil dictionaryWithJsonString:model.data];
    NSString *op = dict[@"op"];
    XCTAssertTrue([op isEqualToString:@"RUM"]);
    NSDictionary *opdata = dict[@"opdata"];
    NSDictionary *tags = opdata[FT_TAGS];
    XCTAssertTrue([[tags valueForKey:@"track_id"] isEqualToString:@"testGlobalTrack"]);
}
- (void)testRUMGlobalContext_mutable{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    [FTMobileAgent startWithConfigOptions:config];

    NSMutableDictionary *context = @{@"testRUMGlobalContext_mutable":@"testRUMGlobalContext_mutable"}.mutableCopy;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.globalContext = context;
    [context setValue:@"testRUMGlobalContext" forKey:@"testRUMGlobalContext_mutable"];
    XCTAssertTrue([rumConfig.globalContext[@"testRUMGlobalContext_mutable"] isEqualToString:@"testRUMGlobalContext_mutable"]);
    XCTAssertTrue([context[@"testRUMGlobalContext_mutable"] isEqualToString:@"testRUMGlobalContext"]);
}
- (void)testAppendRUMGlobalContext{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"track_id":@"testGlobalTrack"};
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    
    [FTModelHelper startView];
    [self addErrorData:nil];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *array = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    FTRecordModel *model = [array lastObject];
    NSDictionary *dict =  [FTJSONUtil dictionaryWithJsonString:model.data];
    NSString *op = dict[@"op"];
    XCTAssertTrue([op isEqualToString:@"RUM"]);
    NSDictionary *opdata = dict[@"opdata"];
    NSDictionary *tags = opdata[FT_TAGS];
    XCTAssertTrue([[tags valueForKey:@"track_id"] isEqualToString:@"testGlobalTrack"]);
    NSString *custom_keys = tags[FT_RUM_CUSTOM_KEYS];
    NSArray *keys = [NSJSONSerialization JSONObjectWithData:[custom_keys dataUsingEncoding:kCFStringEncodingUTF8] options:0 error:nil];
    XCTAssertTrue(keys.count == 1);
    XCTAssertTrue([keys containsObject:@"track_id"]);
    
    [FTMobileAgent appendRUMGlobalContext:@{@"append_global":@"testAppendRUMGlobalContext"}];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];

    [self addErrorData:nil];

    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    FTRecordModel *newModel = [newArray lastObject];
    NSDictionary *newDict =  [FTJSONUtil dictionaryWithJsonString:newModel.data];
    NSDictionary *nopdata = newDict[@"opdata"];
    NSDictionary *newTags = nopdata[FT_TAGS];
    XCTAssertTrue([[newTags valueForKey:@"track_id"] isEqualToString:@"testGlobalTrack"]);
    NSString *ncustom_keys = newTags[FT_RUM_CUSTOM_KEYS];
    NSArray *newKeys = [NSJSONSerialization JSONObjectWithData:[ncustom_keys dataUsingEncoding:kCFStringEncodingUTF8] options:0 error:nil];
    XCTAssertTrue(newKeys.count == 2);
    XCTAssertTrue([newKeys containsObject:@"track_id"]);
    XCTAssertTrue([newKeys containsObject:@"append_global"]);

}
#pragma mark ========== Property ==========
- (void)testAddActionProperty{
    [self actionProperty:YES];
}
- (void)testAddActionProperty_mutable{
    [self ActionPropertyMutable:YES];
}
- (void)testStartActionProperty{
    [self actionProperty:NO];
}
- (void)testStartActionProperty_mutable{
    [self ActionPropertyMutable:NO];
}
- (void)actionProperty:(BOOL)isAdd{
    [self setRumConfig];
    [FTMobileAgent clearAllData];
    if(isAdd){
        [FTModelHelper addActionWithContext:@{@"action_property":@"testActionProperty1"}];
    }else{
        [[FTExternalDataManager sharedManager] startAction:@"action" actionType:@"click" property:@{@"action_property":@"testActionProperty1"}];
        [self waitForTimeInterval:0.1];
        [self addErrorData:nil];
    }
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasAction = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK]) {
            XCTAssertTrue([fields[@"action_property"] isEqualToString:@"testActionProperty1"]);
            hasAction = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasAction == YES);
}
- (void)ActionPropertyMutable:(BOOL)isAdd{
    [self setRumConfig];
    [FTMobileAgent clearAllData];
    NSDictionary *property = @{@"action_property":@"testActionProperty1"}.mutableCopy;
    if(isAdd){
        [FTModelHelper addActionWithContext:property];
    }else{
        [[FTExternalDataManager sharedManager] startAction:@"action" actionType:@"click" property:property];
    }
    [property setValue:@"add" forKey:@"add"];
    if(!isAdd){
        [self waitForTimeInterval:0.1];
        [self addErrorData:nil];
    }
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasAction = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            XCTAssertTrue([fields[@"action_property"] isEqualToString:@"testActionProperty1"]);
            XCTAssertFalse([fields.allKeys containsObject:@"add"]);
            XCTAssertTrue([property[@"add"] isEqualToString:@"add"]);
            hasAction = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasAction == YES);
}
- (void)testStartViewProperty{
    [self setRumConfig];
    [FTModelHelper startView:@{@"view_context":@"testStartViewProperty"}];
    [self addErrorData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasViewData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && hasViewData == NO) {
            XCTAssertTrue([fields[@"view_context"] isEqualToString:@"testStartViewProperty"]);
            hasViewData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
    [FTModelHelper stopView];
}
- (void)testStopViewProperty{
    [self setRumConfig];
    [FTModelHelper startView];
    [self addErrorData:nil];
    [FTModelHelper stopView:@{@"view_stop_context":@"testStopViewProperty"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasViewData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && hasViewData == NO) {
            XCTAssertTrue([fields[@"view_stop_context"] isEqualToString:@"testStopViewProperty"]);
            hasViewData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
}
- (void)testViewProperty{
    [self setRumConfig];
    [FTModelHelper startView:@{@"view_start_context":@"testViewProperty"}];
    [self addErrorData:nil];
    [FTModelHelper stopView:@{@"view_stop_context":@"testViewProperty"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasViewData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && hasViewData == NO) {
            XCTAssertTrue([fields[@"view_stop_context"] isEqualToString:@"testViewProperty"]);
            XCTAssertTrue([fields[@"view_start_context"] isEqualToString:@"testViewProperty"]);
            hasViewData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
}
- (void)testViewProperty_mutable{
    [self setRumConfig];
    NSDictionary *property = @{@"view_start_context":@"testViewProperty"}.mutableCopy;
    [FTModelHelper startView:property];
    [property setValue:@"add" forKey:@"add"];
    [self addErrorData:nil];
    NSDictionary *stopProperty = @{@"view_stop_context":@"testViewProperty"}.mutableCopy;
    [FTModelHelper stopView:stopProperty];
    [stopProperty setValue:@"add" forKey:@"view_stop_add"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasViewData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW] && hasViewData == NO) {
            XCTAssertTrue([fields[@"view_stop_context"] isEqualToString:@"testViewProperty"]);
            XCTAssertTrue([fields[@"view_start_context"] isEqualToString:@"testViewProperty"]);
            XCTAssertFalse([fields.allKeys containsObject:@"add"]);
            XCTAssertFalse([fields.allKeys containsObject:@"view_stop_add"]);
            XCTAssertTrue([stopProperty[@"view_stop_add"] isEqualToString:@"add"]);
            XCTAssertTrue([property[@"add"] isEqualToString:@"add"]);
            hasViewData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasViewData);
}
- (void)testErrorProperty{
    [self setRumConfig];
    [FTModelHelper startView];
    [self addErrorData:@{@"error_context":@"testErrorProperty"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            XCTAssertTrue([fields[@"error_context"] isEqualToString:@"testErrorProperty"]);
            hasErrorData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasErrorData);
}
- (void)testErrorProperty_mutable{
    [self setRumConfig];
    [FTModelHelper startView];
    NSDictionary *property = @{@"error_context":@"error_context"}.mutableCopy;
    [self addErrorData:property];
    [property setValue:@"add" forKey:@"add"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            XCTAssertTrue([fields[@"error_context"] isEqualToString:@"error_context"]);
            XCTAssertFalse([fields.allKeys containsObject:@"add"]);
            XCTAssertTrue([property[@"add"] isEqualToString:@"add"]);
            hasErrorData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasErrorData);
}
- (void)testLongTaskProperty{
    [self setRumConfig];
    [FTModelHelper startView];
    [self addLongTaskData:@{@"longtask_context":@"testLongTaskContext"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            XCTAssertTrue([fields[@"longtask_context"] isEqualToString:@"testLongTaskContext"]);
            hasErrorData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasErrorData);
}
- (void)testLongTaskProperty_mutable{
    [self setRumConfig];
    [FTModelHelper startView];
    NSDictionary *property = @{@"longtask_context":@"testLongTaskContext"}.mutableCopy;
    [self addLongTaskData:property];
    [property setValue:@"add" forKey:@"add"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasErrorData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            XCTAssertTrue([fields[@"longtask_context"] isEqualToString:@"testLongTaskContext"]);
            XCTAssertFalse([fields.allKeys containsObject:@"add"]);
            XCTAssertTrue([property[@"add"] isEqualToString:@"add"]);
            hasErrorData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasErrorData);
}
- (void)testStartResourceProperty{
    [self setRumConfig];
    [self waitForNetworkResourceFields];
    [FTModelHelper startView];
    [self addResource:@{@"resource_start_context":@"testStartResourceContext"} endContext:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertTrue([fields[@"resource_start_context"] isEqualToString:@"testStartResourceContext"]);
            XCTAssertTrue([fields[FT_KEY_NETWORK_AVAILABLE] isKindOfClass:NSNumber.class]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
}
- (void)testStartResourceSignalStrengthOverridesCustomPropertyOrRemainsAbsent {
    [self setRumConfig];
    [self waitForNetworkResourceFields];
    NSNumber *expected = [[FTNetworkConnectivity sharedInstance] networkSignalStrength];
    [FTModelHelper startView];
    [self addResource:@{FT_KEY_NETWORK_SIGNAL_STRENGTH:@99} endContext:@{FT_KEY_NETWORK_SIGNAL_STRENGTH:@98}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL found = NO;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertEqualObjects(fields[FT_KEY_NETWORK_SIGNAL_STRENGTH], expected);
            found = YES;
        }
    }];
    XCTAssertTrue(found);
}
- (void)testStartResourceNetworkAvailableOverridesCustomProperty{
    [self setRumConfig];
    [self waitForNetworkResourceFields];
    NSNumber *expected = [[FTNetworkConnectivity sharedInstance] networkResourceFields][FT_KEY_NETWORK_AVAILABLE];
    [FTModelHelper startView];
    [self addResource:@{FT_KEY_NETWORK_AVAILABLE:@"custom"} endContext:@{FT_KEY_NETWORK_AVAILABLE:@"stop_custom"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertEqualObjects(fields[FT_KEY_NETWORK_AVAILABLE], expected);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
}
- (void)testStartResourceProperty_mutable{
    [self setRumConfig];
    NSMutableArray *array = @[@1,@2].mutableCopy;
    NSMutableDictionary *property = @{@"resource_start_context":array}.mutableCopy;
    [FTModelHelper startView];
    [self addResource:property endContext:nil];
    [array addObject:@3];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertTrue([fields[@"resource_start_context"] isKindOfClass:NSArray.class]);
            NSArray *context = fields[@"resource_start_context"];
            NSArray *equalArray = @[@1,@2];
            XCTAssertTrue([context isEqualToArray:equalArray]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
}
- (void)testStopResourceProperty{
    [self setRumConfig];
    [FTModelHelper startView];
    [self addResource:nil endContext:@{@"resource_stop_context":@"testStopResourceContext"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertTrue([fields[@"resource_stop_context"] isEqualToString:@"testStopResourceContext"]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
}
- (void)testStopResourceProperty_mutable{
    [self setRumConfig];
    [FTModelHelper startView];
    NSDictionary *endProperty = @{@"resource_stop_context":@"testResourceContext"}.mutableCopy;
    [self addResource:nil endContext:endProperty];
    [endProperty setValue:@"add" forKey:@"add"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertTrue([fields[@"resource_stop_context"] isEqualToString:@"testResourceContext"]);
            XCTAssertFalse([fields.allKeys containsObject:@"add"]);
            XCTAssertTrue([endProperty[@"add"] isEqualToString:@"add"]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
}
- (void)testResourceProperty{
    [self setRumConfig];
    [FTModelHelper startView];
    [self addResource:@{@"resource_start_context":@"testResourceContext"} endContext:@{@"resource_stop_context":@"testResourceContext"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSInteger hasResourceData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]) {
            XCTAssertTrue([fields[@"resource_start_context"] isEqualToString:@"testResourceContext"]);
            XCTAssertTrue([fields[@"resource_stop_context"] isEqualToString:@"testResourceContext"]);
            hasResourceData = YES;
            *stop = YES;
        }
    }];
    XCTAssertTrue(hasResourceData);
}
/**
 * verify: No crashes occur when adding views and actions during SDK shutdown.
 */
- (void)testSDKShutdown{
    [self setRumConfig];
    XCTestExpectation *exception = [[XCTestExpectation alloc]init];
    dispatch_group_t group = dispatch_group_create();
    NSInteger count = 0;
    __block BOOL isSDKClose = NO;
    for (int i = 0; i<1000; i++) {
        dispatch_group_enter(group);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *vc = [[UIViewController alloc]init];
            [[FTAutoTrackHandler sharedInstance].addRumDatasDelegate addAction:@"test" actionType:@"click" property:nil];
            [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];
            dispatch_group_leave(group);
        });
        dispatch_async(dispatch_queue_create(0, 0), ^{
            if (!isSDKClose) {
                isSDKClose = YES;
                [FTMobileAgent shutDown];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self setRumConfig];
                isSDKClose = NO;
            });
        });
        count ++;
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        [exception fulfill];
    });
    [self waitForExpectations:@[exception]];
    XCTAssertTrue(count == 1000);
}
#pragma mark ========== Fallback View ==========
- (void)testFallback_sdkInit{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    __block NSDictionary *context ;
    [[[FTGlobalRumManager sharedInstance] rumManager] getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        context = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    XCTAssertTrue(context[FT_KEY_VIEW_ID] == nil);
    XCTAssertTrue(context[FT_KEY_VIEW_REFERRER] == nil);
    XCTAssertTrue(context[FT_RUM_KEY_SESSION_ID]);
    XCTAssertTrue(context[FT_RUM_KEY_SESSION_TYPE]);
    [self addErrorData:nil];
    [self addLongTaskData:nil];
    [[FTExternalDataManager sharedManager] startAction:@"action_start" actionType:@"click" property:nil];
    [[FTExternalDataManager sharedManager] addAction:@"action_add" actionType:@"click" property:nil];
    [self waitForTimeInterval:0.1];
    [self addResource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasError = NO, hasAction = NO, hasResource = NO, hasLongTask = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            hasError = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]){
            hasAction = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]){
            hasLongTask = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]){
            hasResource = YES;
        }
        if (![source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
        }
    }];
    XCTAssertTrue(hasError);
    XCTAssertTrue(hasAction);
    XCTAssertTrue(hasLongTask);
    XCTAssertTrue(hasResource);
}
- (void)testFallback_viewStop{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [FTModelHelper startView];
    [FTModelHelper stopView];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    __block NSDictionary *context;
    [[[FTGlobalRumManager sharedInstance] rumManager] getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        context = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    XCTAssertTrue(context[FT_KEY_VIEW_ID] == nil);
    XCTAssertTrue(context[FT_KEY_VIEW_REFERRER] == nil);
    XCTAssertTrue(context[FT_RUM_KEY_SESSION_ID]);
    XCTAssertTrue(context[FT_RUM_KEY_SESSION_TYPE]);
    [self addErrorData:nil];
    [self addLongTaskData:nil];
    [[FTExternalDataManager sharedManager] startAction:@"action_start" actionType:@"click" property:nil];
    [[FTExternalDataManager sharedManager] addAction:@"action_add" actionType:@"click" property:nil];
    [self waitForTimeInterval:0.1];
    [self addResource];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasError = NO, hasAction = NO, hasResource = NO, hasLongTask = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            hasError = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]){
            hasAction = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]){
            hasLongTask = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]){
            hasResource = YES;
        }
        if (![source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
            XCTAssertTrue([tags[FT_KEY_VIEW_ID] length] > 0);
        }
    }];
    XCTAssertTrue(hasError);
    XCTAssertTrue(hasAction);
    XCTAssertTrue(hasLongTask);
    XCTAssertTrue(hasResource);
}

- (void)testFallback_viewStop_addDatathenStartView{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [FTModelHelper startView];
    [FTModelHelper stopView];
    [self addErrorData:nil];
    __block NSDictionary *context;
    [[[FTGlobalRumManager sharedInstance] rumManager] getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        context = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    XCTAssertTrue([context[FT_KEY_VIEW_NAME] isEqualToString:@"RootView"]);
    XCTAssertTrue(context[FT_KEY_VIEW_ID]);
    XCTAssertTrue([context[FT_KEY_VIEW_REFERRER] isEqualToString:@"root"]);
    XCTAssertTrue(context[FT_RUM_KEY_SESSION_ID]);
    XCTAssertTrue(context[FT_RUM_KEY_SESSION_TYPE]);
    [FTModelHelper startView];
    [self addLongTaskData:nil];
    [[FTExternalDataManager sharedManager] startAction:@"action_start" actionType:@"click" property:nil];
    [[FTExternalDataManager sharedManager] addAction:@"action_add" actionType:@"click" property:nil];
    [self waitForTimeInterval:0.1];
    [self addResource];
    __block NSDictionary *context2;
    [[[FTGlobalRumManager sharedInstance] rumManager] getLinkRUMDataWithCompletion:^(NSDictionary * _Nullable rumContext) {
        context2 = rumContext;
    }];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    XCTAssertTrue(context2[FT_KEY_VIEW_ID]);
    XCTAssertTrue(context2[FT_KEY_VIEW_REFERRER]);
    XCTAssertTrue(context2[FT_RUM_KEY_SESSION_ID]);
    XCTAssertTrue(context2[FT_RUM_KEY_SESSION_TYPE]);
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasError = NO, hasAction = NO, hasResource = NO, hasLongTask = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            hasError = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_ACTION]){
            hasAction = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]){
            hasLongTask = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE]){
            hasResource = YES;
        }
    }];
    XCTAssertTrue(hasError);
    XCTAssertTrue(hasAction);
    XCTAssertTrue(hasLongTask);
    XCTAssertTrue(hasResource);
}
- (void)testFallback_sessionTimeOut{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTRUMSessionHandler *session = [rum valueForKey:@"sessionHandler"];
    NSMutableArray<FTRUMHandler*> *viewHandlers = [session valueForKey:@"viewHandlers"];

    FTRUMViewHandler *viewHandler = (FTRUMViewHandler *)[viewHandlers firstObject];
    XCTAssertTrue([viewHandler.view_name isEqualToString:@"RootView"]);
    NSString *oldViewId = viewHandler.view_id;
    //Change the last recorded data of the session to 15 minutes ago to simulate session expiration
    NSTimeInterval aTimeInterval = [[NSDate date] timeIntervalSinceReferenceDate] + 60 * 15;
    NSDate *newDate = [NSDate dateWithTimeIntervalSinceReferenceDate:-aTimeInterval];
    [session setValue:newDate forKey:@"lastInteractionTime"];
    [self addLongTaskData:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTRUMSessionHandler *newSession = [rum valueForKey:@"sessionHandler"];
    NSMutableArray *newViewHandlers = [newSession valueForKey:@"viewHandlers"];
    XCTAssertTrue(viewHandlers.count == newViewHandlers.count == 1);
    FTRUMViewHandler *newViewHandler = (FTRUMViewHandler *)[newViewHandlers firstObject];
    XCTAssertTrue([newViewHandler.view_name isEqualToString:@"RootView"]);
    XCTAssertFalse([newViewHandler.view_id isEqualToString:oldViewId]);
}

- (void)testCrashErrorAddsCrashFreeDurationFields{
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    NSDictionary *report = [self mockCrashReportWithAppStats:@{
        FTCrashField_ActiveTimeSinceCrash: @12.3,
        FTCrashField_BGTimeSinceCrash: @45.6,
    }];
    __block NSArray<id<FTCrashReport>> *filteredReports = nil;

    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:report]]
              onCompletion:^(NSArray<id<FTCrashReport>> *reports, NSError *error) {
        XCTAssertNil(error);
        filteredReports = reports;
    }];

    XCTAssertEqual(filteredReports.count, 1);
    FTCrashReportRUMModel *rumReport = (FTCrashReportRUMModel *)filteredReports.firstObject;
    XCTAssertTrue([rumReport isKindOfClass:FTCrashReportRUMModel.class]);
    RUMModel *model = rumReport.value;
    XCTAssertEqualObjects(model.source, FT_RUM_SOURCE_ERROR);
    XCTAssertEqualObjects(model.fields[FT_KEY_FOREGROUND_CRASH_FREE_DURATION], @12300000000LL);
    XCTAssertEqualObjects(model.fields[FT_KEY_BACKGROUND_CRASH_FREE_DURATION], @45600000000LL);
}

- (void)testMetricsUnsampledCrashInvokesProviderWithoutDetails {
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    [wrapper setValue:@1797811260000000123LL forKey:@"crashDate"];
    NSMutableDictionary *report = [[self mockCrashReportWithAppStats:nil] mutableCopy];
    report[FTCrashField_User] = @{@"appState": @"startup", @"metricTags":@{@"app_id":@"original"}};
    __block NSUInteger recoveries = 0;
    wrapper.onCrashRecovered = ^(FTFatalErrorContextModel *context, int64_t time) {
        recoveries++;
        XCTAssertEqualObjects(context.metricTags, (@{@"app_id":@"original"}));
        XCTAssertEqual(time, 1797811260000000123LL);
    };
    __block NSUInteger calls = 0;
    [wrapper setIssueDataProvider:^NSDictionary *(FTIssueInfo *issue) {
        calls++;
        XCTAssertEqual(issue.category, FTIssueCategoryCrash);
        XCTAssertTrue(issue.isHistorical);
        XCTAssertEqualObjects(issue.appState, @"startup");
        XCTAssertEqual(issue.occurredAtNanoseconds, 1797811260000000123LL);
        return nil;
    }];
    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:report]]
              onCompletion:^(NSArray *reports, NSError *error) {
        XCTAssertEqual(reports.count, 0u);
    }];
    XCTAssertEqual(calls, 1u);
    XCTAssertEqual(recoveries, 1u);
}

- (void)testCrashIssueDataProviderUsesHistoricalFactsAndProtectsReservedFields{
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    NSMutableString *mutableValue = [NSMutableString stringWithString:@"captured"];
    NSMutableDictionary *returnedFields = [@{
        @"business_scene": mutableValue,
        FT_KEY_ERROR_MESSAGE: @"replacement",
        FT_KEY_FOREGROUND_CRASH_FREE_DURATION: @1,
        FT_RUM_KEY_SESSION_ID: @"replacement",
    } mutableCopy];
    __block NSInteger providerCallCount = 0;
    __block FTIssueInfo *receivedIssue = nil;
    [wrapper setIssueDataProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        providerCallCount += 1;
        receivedIssue = issue;
        return returnedFields;
    }];
    NSDictionary *report = [self mockCrashReportWithAppStats:@{
        FTCrashField_ActiveTimeSinceCrash: @12.3,
    }];
    __block NSArray<id<FTCrashReport>> *filteredReports = nil;

    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:report]]
              onCompletion:^(NSArray<id<FTCrashReport>> *reports, NSError *error) {
        XCTAssertNil(error);
        filteredReports = reports;
    }];
    [mutableValue appendString:@"-changed"];
    returnedFields[@"business_scene"] = @"replaced";

    XCTAssertEqual(providerCallCount, 1);
    XCTAssertEqual(receivedIssue.category, FTIssueCategoryCrash);
    XCTAssertEqualObjects(receivedIssue.errorType, @"ios_crash");
    XCTAssertEqualObjects(receivedIssue.message, @"mock crash message");
    XCTAssertEqualObjects(receivedIssue.stack, @"mock crash stack");
    XCTAssertEqualObjects(receivedIssue.appState, @"run");
    XCTAssertNil(receivedIssue.threadName);
    XCTAssertTrue(receivedIssue.isHistorical);
    XCTAssertTrue(receivedIssue.occurredAtNanoseconds > 0);

    FTCrashReportRUMModel *rumReport = (FTCrashReportRUMModel *)filteredReports.lastObject;
    RUMModel *model = rumReport.value;
    XCTAssertEqualObjects(model.fields[@"business_scene"], @"captured");
    XCTAssertEqualObjects(FTRUMDecodeCustomKeys(model.tags[FT_RUM_CUSTOM_KEYS]), [NSSet setWithObject:@"business_scene"]);
    XCTAssertEqualObjects(model.fields[FT_KEY_ERROR_MESSAGE], @"mock crash message");
    XCTAssertEqualObjects(model.fields[FT_KEY_FOREGROUND_CRASH_FREE_DURATION], @12300000000LL);
    XCTAssertNil(model.fields[FT_RUM_KEY_SESSION_ID]);
}

- (void)testCrashIssueDataProviderExceptionDoesNotDropReport{
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    [wrapper setIssueDataProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        @throw [NSException exceptionWithName:@"ProviderException" reason:@"test" userInfo:nil];
    }];
    NSDictionary *report = [self mockCrashReportWithAppStats:@{
        FTCrashField_ActiveTimeSinceCrash: @12.3,
    }];
    __block NSArray<id<FTCrashReport>> *filteredReports = nil;

    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:report]]
              onCompletion:^(NSArray<id<FTCrashReport>> *reports, NSError *error) {
        XCTAssertNil(error);
        filteredReports = reports;
    }];

    XCTAssertEqual(filteredReports.count, 1);
    FTCrashReportRUMModel *rumReport = (FTCrashReportRUMModel *)filteredReports.firstObject;
    XCTAssertTrue([rumReport isKindOfClass:FTCrashReportRUMModel.class]);
    RUMModel *model = rumReport.value;
    XCTAssertEqualObjects(model.fields[FT_KEY_ERROR_MESSAGE], @"mock crash message");
    XCTAssertEqualObjects(model.fields[FT_KEY_ERROR_STACK], @"mock crash stack");
}

- (void)testRUMShutdownReleasesCrashIssueDataProvider{
    FTCrashReportWrapper *wrapper = [[FTCrash shared] valueForKey:@"crashReportWrapper"];
    __weak NSObject *weakCapturedObject = nil;
    @autoreleasepool {
        NSObject *capturedObject = [[NSObject alloc] init];
        weakCapturedObject = capturedObject;
        [wrapper setIssueDataProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
            return @{@"captured_object": capturedObject.description};
        }];
    }

    XCTAssertNotNil(weakCapturedObject);
    [[FTGlobalRumManager sharedInstance] shutDown];
    XCTAssertNil(weakCapturedObject);
}

- (void)testActiveIssueDataProviderUsesInitializationSnapshot{
    FTSDKConfig *mobileConfig = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    mobileConfig.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:mobileConfig];

    __block NSInteger initialProviderCalls = 0;
    __block NSInteger replacementProviderCalls = 0;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.issueDataProvider = ^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        initialProviderCalls += 1;
        return @{@"snapshot_provider": @"initial"};
    };
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    rumConfig.issueDataProvider = ^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        replacementProviderCalls += 1;
        return @{@"snapshot_provider": @"replacement"};
    };

    [[FTGlobalRumManager sharedInstance].rumManager
        addAutomaticIssueWithCategory:FTIssueCategoryANR
                           errorType:@"anr_error"
                            appState:@"run"
                             message:@"ios_anr"
                               stack:@"stack"
                          threadName:@"main"
                                time:[NSDate ft_currentNanosecondTimeStamp]
                          historical:NO];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    __block NSString *snapshotValue = nil;
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:20 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:datas
                           callBack:^(NSString *source,
                                      NSDictionary *tags,
                                      NSDictionary *fields,
                                      BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            snapshotValue = fields[@"snapshot_provider"];
            XCTAssertEqualObjects(FTRUMDecodeCustomKeys(tags[FT_RUM_CUSTOM_KEYS]), [NSSet setWithObject:@"snapshot_provider"]);
            *stop = YES;
        }
    }];
    XCTAssertEqual(initialProviderCalls, 1);
    XCTAssertEqual(replacementProviderCalls, 0);
    XCTAssertEqualObjects(snapshotValue, @"initial");
}

- (void)testCrashErrorWithoutAppStatsDoesNotAddCrashFreeDurationFields{
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    NSDictionary *report = [self mockCrashReportWithAppStats:nil];
    __block NSArray<id<FTCrashReport>> *filteredReports = nil;

    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:report]]
              onCompletion:^(NSArray<id<FTCrashReport>> *reports, NSError *error) {
        XCTAssertNil(error);
        filteredReports = reports;
    }];

    XCTAssertEqual(filteredReports.count, 1);
    FTCrashReportRUMModel *rumReport = (FTCrashReportRUMModel *)filteredReports.firstObject;
    XCTAssertTrue([rumReport isKindOfClass:FTCrashReportRUMModel.class]);
    RUMModel *model = rumReport.value;
    XCTAssertNil(model.fields[FT_KEY_FOREGROUND_CRASH_FREE_DURATION]);
    XCTAssertNil(model.fields[FT_KEY_BACKGROUND_CRASH_FREE_DURATION]);
}

- (void)testCrashErrorIgnoresCrashFreeDurationFieldsOutsideSystemAppStats{
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    NSMutableDictionary *report = [[self mockCrashReportWithAppStats:nil] mutableCopy];
    NSMutableDictionary *infoReport = [report[FTCrashField_Report] mutableCopy];
    infoReport[FTCrashField_AppStats] = @{
        FTCrashField_ActiveTimeSinceCrash: @7.8,
        FTCrashField_BGTimeSinceCrash: @9.1,
    };
    report[FTCrashField_Report] = [infoReport copy];
    report[FTCrashField_AppStats] = @{
        FTCrashField_ActiveTimeSinceCrash: @1.2,
        FTCrashField_BGTimeSinceCrash: @3.4,
    };
    __block NSArray<id<FTCrashReport>> *filteredReports = nil;

    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:[report copy]]]
              onCompletion:^(NSArray<id<FTCrashReport>> *reports, NSError *error) {
        XCTAssertNil(error);
        filteredReports = reports;
    }];

    XCTAssertEqual(filteredReports.count, 1);
    FTCrashReportRUMModel *rumReport = (FTCrashReportRUMModel *)filteredReports.firstObject;
    XCTAssertTrue([rumReport isKindOfClass:FTCrashReportRUMModel.class]);
    RUMModel *model = rumReport.value;
    XCTAssertNil(model.fields[FT_KEY_FOREGROUND_CRASH_FREE_DURATION]);
    XCTAssertNil(model.fields[FT_KEY_BACKGROUND_CRASH_FREE_DURATION]);
}

- (void)testFractionalSamplingRatesArePreservedInSessionFields {
    FTRUMSessionState *sessionState = [[FTRUMSessionState alloc] init];
    sessionState.sampleRate = 0.1f;
    sessionState.sessionOnErrorSampleRate = 12.5f;

    NSDictionary *fields = [sessionState sessionFields];
    XCTAssertEqualWithAccuracy([fields[FT_RUM_SESSION_SAMPLE_RATE] floatValue], 0.1f, 0.00001f);
    XCTAssertEqualWithAccuracy([fields[FT_RUM_SESSION_ON_ERROR_SAMPLE_RATE] floatValue], 12.5f, 0.00001f);
}

#pragma mark ========== Mock Data ==========

- (FTCrashReportWrapper *)mockCrashReportWrapper{
    FTTestCrashReportWrapper *wrapper = [[FTTestCrashReportWrapper alloc] init];
    [wrapper setValue:@([NSDate ft_currentNanosecondTimeStamp]) forKey:@"crashDate"];
    [wrapper setValue:@"mock crash message" forKey:@"crashMessage"];
    return wrapper;
}

- (NSDictionary *)mockCrashReportWithAppStats:(NSDictionary *)appStats{
    FTRUMSessionState *sessionState = [[FTRUMSessionState alloc] init];
    sessionState.session_id = [FTBaseInfoHandler randomUUID];
    sessionState.session_type = @"user";
    sessionState.sampleRate = 100;
    sessionState.sessionOnErrorSampleRate = 0;
    FTFatalErrorContextModel *context = [[FTFatalErrorContextModel alloc] initWithAppState:FTStringFromAppState(FTAppStateRun)
                                                                           lastSessionState:sessionState
                                                                            lastViewContext:nil
                                                                             dynamicContext:nil
                                                                           globalAttributes:@{}
                                                                           errorMonitorInfo:@{}];
    NSMutableDictionary *report = [@{
        FTCrashField_Report: @{
            FTCrashField_Version: @3,
        },
        FTCrashField_System: @{},
        FTCrashField_User: [context toDictionary],
    } mutableCopy];
    if (appStats) {
        NSMutableDictionary *system = [report[FTCrashField_System] mutableCopy];
        system[FTCrashField_AppStats] = appStats;
        report[FTCrashField_System] = [system copy];
    }
    return [report copy];
}

- (void)addErrorData:(NSDictionary *)property{
    NSString *error_message = @"-[__NSSingleObjectArrayI objectForKey:]: unrecognized selector sent to instance 0x600002ac5270";
    NSString *error_stack = @"Slide_Address:74940416\nException Stack:\n0   CoreFoundation                      0x00007fff20421af6 __exceptionPreprocess + 242\n1   libobjc.A.dylib                     0x00007fff20177e78 objc_exception_throw + 48\n2   CoreFoundation                      0x00007fff204306f7 +[NSObject(NSObject) instanceMethodSignatureForSelector:] + 0\n3   CoreFoundation                      0x00007fff20426036 ___forwarding___ + 1489\n4   CoreFoundation                      0x00007fff20428068 _CF_forwarding_prep_0 + 120\n5   SampleApp                           0x000000010477fb06 __35-[Crasher throwUncaughtNSException]_block_invoke + 86\n6   libdispatch.dylib                   0x000000010561f7ec _dispatch_call_block_and_release + 12\n7   libdispatch.dylib                   0x00000001056209c8 _dispatch_client_callout + 8\n8   libdispatch.dylib                   0x0000000105622e46 _dispatch_queue_override_invoke + 1032\n9   libdispatch.dylib                   0x0000000105632508 _dispatch_root_queue_drain + 351\n10  libdispatch.dylib                   0x0000000105632e6d _dispatch_worker_thread2 + 135\n11  libsystem_pthread.dylib             0x00007fff611639f7 _pthread_wqthread + 220\n12  libsystem_pthread.dylib             0x00007fff61162b77 start_wqthread + 15";
    NSString *error_type = @"ios_crash";
    
    [[FTExternalDataManager sharedManager] addErrorWithType:error_type  message:error_message stack:error_stack property:property];
}
- (void)addLongTaskData:(NSDictionary *)property{
    NSString *stack = @"test_long_task";
    NSNumber *duration = @5000000000;
    [[FTExternalDataManager sharedManager] addLongTaskWithStack:stack duration:duration property:property];
}
- (void)addResource{
    [self addResource:nil endContext:nil];
}
- (void)addResource:(NSDictionary *)startContext endContext:(NSDictionary *)endContext{
    NSString *key = [FTBaseInfoHandler randomUUID];
    NSURL *url = [NSURL URLWithString:@"https://www.baidu.com/more/"];
    NSDictionary *traceHeader = [[FTExternalDataManager sharedManager] getTraceHeaderWithKey:key url:url];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key property:startContext];
    FTResourceContentModel *model = [FTResourceContentModel new];
    model.url = url;
    model.httpStatusCode = 200;
    model.httpMethod = @"GET";
    model.requestHeader = traceHeader;
    model.responseHeader = @{ @"Accept-Ranges": @"bytes",
                              @"Cache-Control": @"max-age=86400",
                              @"Content-Encoding": @"gzip",
                              @"Connection":@"keep-alive",
                              @"Content-Length":@"11328",
                              @"Content-Type": @"text/html",
                              @"Server": @"Apache",
                              @"Vary": @"Accept-Encoding,User-Agent"
                              
    };
    model.resourceType = @"native";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:key property:endContext];
    FTResourceMetricsModel *metrics = [FTResourceMetricsModel new];
    metrics.duration = @1000;
    metrics.resource_dns = @0;
    metrics.resource_ssl = @12;
    metrics.resource_tcp = @100;
    metrics.resource_ttfb = @101;
    metrics.resource_trans = @102;
    metrics.resource_first_byte = @103;
    [[FTExternalDataManager sharedManager] addResourceWithKey:key metrics:metrics content:model];
}
- (void)addLowercaseResource{
    NSString *key = [FTBaseInfoHandler randomUUID];
    NSURL *url = [NSURL URLWithString:@"https://www.baidu.com/more/"];
    NSDictionary *traceHeader = [[FTExternalDataManager sharedManager] getTraceHeaderWithKey:key url:url];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key];
    FTResourceContentModel *model = [FTResourceContentModel new];
    model.url = url;
    model.httpStatusCode = 200;
    model.httpMethod = @"GET";
    model.requestHeader = traceHeader;
    model.responseHeader = @{ @"accept-ranges": @"bytes",
                              @"cache-control": @"max-age=86400",
                              @"content-encoding": @"gzip",
                              @"connection":@"keep-alive",
                              @"content-length":@"11328",
                              @"content-type": @"text/html",
                              @"server": @"Apache",
                              @"Vary": @"Accept-Encoding,User-Agent",
                              
    };
    model.resourceType = @"native";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:key];
    FTResourceMetricsModel *metrics = [FTResourceMetricsModel new];
    metrics.duration = @1000;
    metrics.resource_dns = @0;
    metrics.resource_ssl = @12;
    metrics.resource_tcp = @100;
    metrics.resource_ttfb = @101;
    metrics.resource_trans = @102;
    metrics.resource_first_byte = @103;
    [[FTExternalDataManager sharedManager] addResourceWithKey:key metrics:metrics content:model];
}
- (void)addErrorResource{
    
    NSString *key = [FTBaseInfoHandler randomUUID];
    [[FTExternalDataManager sharedManager] startResourceWithKey:key];
    FTResourceContentModel *model = [FTResourceContentModel new];
    model.url = [NSURL URLWithString:@"https://www.baidu.com/more/"];
    model.httpStatusCode = 404;
    model.httpMethod = @"GET";
    [[FTExternalDataManager sharedManager] stopResourceWithKey:key];
    [[FTExternalDataManager sharedManager] addResourceWithKey:key metrics:nil content:model];
}

- (void)rumTags:(NSDictionary *)tags{
    NSArray *tagAry = @[@"sdk_name",
                        @"sdk_version",
                        @"app_id",
                        @"env",
                        @"version",
                        @"userid",
                        FT_RUM_KEY_SESSION_ID,
                        FT_RUM_KEY_SESSION_TYPE,
                        @"is_signin",
                        @"device",
                        @"model",
                        @"device_uuid",
                        @"os",
                        @"os_version",
                        @"os_version_major",
                        @"screen_size",
    ];
    [tagAry enumerateObjectsUsingBlock:^(NSString *obj, NSUInteger idx, BOOL * _Nonnull stop) {
        XCTAssertTrue([tags.allKeys containsObject:obj]);
    }];
}

- (void)setRumConfig{
    [self setRumConfigEnableResourceHostIP:NO enableTraceUserResource:NO];
}
- (void)setRumConfigEnableResourceHostIP:(BOOL)enable{
    [self setRumConfigEnableResourceHostIP:enable enableTraceUserResource:YES];
}
- (void)setRumConfigEnableResourceHostIP:(BOOL)enable enableTraceUserResource:(BOOL)resource{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.enableDataFilter = NO;
    config.enableSDKDebugLog = YES;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.enableTraceUserView = YES;
    rumConfig.enableTraceUserResource = resource;
    rumConfig.enableResourceHostIP = enable;
    rumConfig.errorMonitorType = FTErrorMonitorAll;
    [FTMobileAgent startWithConfigOptions:config];
    
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
}
- (void)waitForNetworkResourceFields{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:1.0];
    while ([[FTNetworkConnectivity sharedInstance] networkResourceFields][FT_KEY_NETWORK_AVAILABLE] == nil
           && [deadline timeIntervalSinceNow] > 0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}
- (NSSet *)customKeysForTags:(NSDictionary *)tags {
    return FTRUMDecodeCustomKeys(tags[FT_RUM_CUSTOM_KEYS]);
}
- (void)testCustomKeysEventLifecycle {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager startViewWithViewID:@"custom-view" viewName:@"custom-view" property:@{@"view_start": @1}];
    [manager addAction:@"custom-action" actionType:@"click" property:@{@"action_custom": @2}];
    [manager startResourceWithKey:@"custom-resource" property:@{@"resource_start": @3}];
    [manager stopResourceWithKey:@"custom-resource" property:@{@"resource_stop": @4}];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://custom.example/resource"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:@"custom-resource" metrics:nil content:content];
    [manager addErrorWithType:@"manual" message:@"message" stack:@"stack" property:@{@"error_custom": @5}];
    [manager addLongTaskWithStack:@"stack" duration:@1000000 startTime:[NSDate ft_currentNanosecondTimeStamp] property:@{@"long_custom": @6}];
    [manager stopViewWithViewID:@"custom-view" property:@{@"view_stop": @7}];
    [manager syncProcess];
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    NSMutableSet *seen = [NSMutableSet set];
    __block NSDictionary *latestViewTags;
    __block NSDictionary *latestViewFields;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        NSSet *expected;
        if ([source isEqual:FT_RUM_SOURCE_ACTION] && [fields[@"action_custom"] isEqual:@2]) expected = [NSSet setWithObject:@"action_custom"];
        if ([source isEqual:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_ID] isEqual:@"custom-resource"]) {
            expected = [NSSet setWithArray:@[@"resource_start", @"resource_stop"]];
            XCTAssertEqualObjects(fields[@"resource_start"], @3);
            XCTAssertEqualObjects(fields[@"resource_stop"], @4);
        }
        if ([source isEqual:FT_RUM_SOURCE_ERROR] && [fields[@"error_custom"] isEqual:@5]) expected = [NSSet setWithObject:@"error_custom"];
        if ([source isEqual:FT_RUM_SOURCE_LONG_TASK] && [fields[@"long_custom"] isEqual:@6]) expected = [NSSet setWithObject:@"long_custom"];
        if (expected) {
            XCTAssertEqualObjects([self customKeysForTags:tags], expected);
            [seen addObject:source];
        }
        if ([source isEqual:FT_RUM_SOURCE_VIEW] && [tags[FT_KEY_VIEW_ID] isEqual:@"custom-view"] &&
            (!latestViewFields || [fields[FT_KEY_VIEW_UPDATE_TIME] longLongValue] > [latestViewFields[FT_KEY_VIEW_UPDATE_TIME] longLongValue])) {
            latestViewTags = tags;
            latestViewFields = fields;
        }
    }];
    NSSet *expectedSources = [NSSet setWithArray:@[FT_RUM_SOURCE_ACTION, FT_RUM_SOURCE_RESOURCE, FT_RUM_SOURCE_ERROR, FT_RUM_SOURCE_LONG_TASK]];
    XCTAssertEqualObjects(seen, expectedSources);
    NSSet *viewKeys = [NSSet setWithArray:@[@"view_start", @"view_stop"]];
    XCTAssertEqualObjects([self customKeysForTags:latestViewTags], viewKeys);
    XCTAssertEqualObjects(latestViewFields[@"view_start"], @1);
    XCTAssertEqualObjects(latestViewFields[@"view_stop"], @7);
}
- (void)testCustomKeysWebBridgeMergesNativeAndBrowserMetadata {
    [self setRumConfig];
    [FTMobileAgent appendGlobalContext:@{@"native_base": @1}];
    [FTMobileAgent appendRUMGlobalContext:@{@"native_rum": @2, @"shared": @"native"}];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager addWebViewData:FT_RUM_SOURCE_VIEW
        tags:@{@"view_id": @"browser-view", @"visitor_id": @"browser-visitor",
               @"custom_keys": @"[\"web_field\",\"shared\",\"web_field\"]"}
        fields:@{@"web_field": @3, @"shared": @"browser"} tm:123456789];
    [manager syncProcess];
    __block NSUInteger count = 0;
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![tags[FT_KEY_VIEW_ID] isEqual:@"browser-view"]) return;
        count++;
        NSSet *expected = [NSSet setWithArray:@[@"native_base", @"native_rum", @"shared", @"web_field"]];
        XCTAssertEqualObjects([self customKeysForTags:tags], expected);
        XCTAssertEqualObjects(tags[@"shared"], @"native");
        XCTAssertEqualObjects(fields[@"shared"], @"browser");
        XCTAssertEqualObjects(tags[@"visitor_id"], @"browser-visitor");
        XCTAssertEqualObjects(fields[@"web_field"], @3);
    }];
    XCTAssertEqual(count, 1);
}
- (void)testCustomKeysWebBridgeOnlyMarksDeclaredFields {
    [self setRumConfig];
    [FTMobileAgent appendRUMGlobalContext:@{@"native": @1}];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager addWebViewData:FT_RUM_SOURCE_ERROR
        tags:@{@"tag_only": @2, @"custom_keys": @"[\"tag_only\",\"web_field\",\"web_field\",\"missing\"]"}
        fields:@{@"web_field": @3, @"unmarked_field": @4} tm:123456789];
    [manager syncProcess];
    __block NSUInteger count = 0;
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (!fields[@"web_field"]) return;
        count++;
        NSSet *expected = [NSSet setWithArray:@[@"native", @"web_field"]];
        XCTAssertEqualObjects([self customKeysForTags:tags], expected);
        XCTAssertEqualObjects(tags[@"tag_only"], @2);
        XCTAssertEqualObjects(fields[@"web_field"], @3);
        XCTAssertEqualObjects(fields[@"unmarked_field"], @4);
    }];
    XCTAssertEqual(count, 1);
}
- (void)testCustomKeysWriterUsesPassedSnapshotAndPrunesDeletedFields {
    [self setRumConfig];
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [FTMobileAgent appendRUMGlobalContext:@{@"snapshot_old": @1}];
    FTRUMPropertySnapshot *old = [preset rumPropertySnapshot];
    [FTMobileAgent appendRUMGlobalContext:@{@"snapshot_new": @2}];
    [preset setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
        return @{@"drop_field": [NSNull null], @"drop_tag": [NSNull null], @"custom_keys": @"invalid override"};
    }];
    FTDataWriterWorker *writer = [FTDataWriterWorker new];
    NSSet *tagKeys = [NSSet setWithArray:@[@"drop_tag", @"same_name"]];
    NSSet *fieldKeys = [NSSet setWithArray:@[@"drop_field", @"same_name", @"kept_field"]];
    FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_ACTION
        tags:@{@"drop_tag": @1, @"same_name": @"tag"}
        fields:@{@"drop_field": @1, @"same_name": @"field", @"kept_field": @2}
        context:old customTagKeys:tagKeys customFieldKeys:fieldKeys time:123456];
    XCTAssertTrue([writer writeRUMData:data]);
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    __block NSUInteger count = 0;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![fields[@"kept_field"] isEqual:@2]) return;
        count++;
        NSSet *expected = [NSSet setWithArray:@[@"snapshot_old", @"same_name", @"kept_field"]];
        XCTAssertEqualObjects([self customKeysForTags:tags], expected);
        XCTAssertNil(tags[@"snapshot_new"]);
        XCTAssertNil(tags[@"drop_tag"]);
        XCTAssertNil(fields[@"drop_field"]);
    }];
    XCTAssertEqual(count, 1);
}
- (void)testCustomKeysQueuedPropertyAndActionCompletionUseMatchingSnapshots {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [manager startViewWithViewID:@"queued-view" viewName:@"queued-view" property:nil];
    [manager syncProcess];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    dispatch_async(queue, ^{
        dispatch_semaphore_signal(entered);
        dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
    });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)), 0L);
    NSMutableArray *nested = [NSMutableArray arrayWithObject:@1.25];
    NSMutableDictionary *property = [@{@"event_owned": @1, @"nested": nested, @"fraction": @1.25} mutableCopy];
    [[FTGlobalRumManager sharedInstance] addActionName:@"queued-action" actionType:@"click" property:property];
    property[@"mutated_later"] = @2;
    [nested addObject:@99];
    [preset updateUser:@"start-user" name:nil email:nil extra:@{@"start_extra": @3}];
    dispatch_semaphore_signal(release);
    [manager syncProcess];
    [preset updateUser:@"end-user" name:nil email:nil extra:@{@"end_extra": @4}];
    [manager stopViewWithViewID:@"queued-view" property:nil];
    [manager syncProcess];
    __block NSUInteger count = 0;
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![source isEqual:FT_RUM_SOURCE_ACTION] || ![tags[FT_KEY_ACTION_NAME] isEqual:@"queued-action"]) return;
        count++;
        NSSet *expected = [NSSet setWithArray:@[@"event_owned", @"nested", @"fraction", @"end_extra"]];
        XCTAssertEqualObjects([self customKeysForTags:tags], expected);
        XCTAssertEqualObjects(fields[@"event_owned"], @1);
        XCTAssertEqualObjects(fields[@"nested"], @[@1.25]);
        XCTAssertEqualObjects(fields[@"fraction"], @"1.25");
        XCTAssertEqualObjects(tags[@"end_extra"], @4);
        XCTAssertNil(fields[@"mutated_later"]);
        XCTAssertNil(tags[@"start_extra"]);
    }];
    XCTAssertEqual(count, 1);
    [preset clearUser];
}
- (void)testBrowserVisitorIsPreservedWhileNativeVisitorIsEnabled {
    [self setRumConfig];
    FTVisitorIDManager *visitor = [FTVisitorIDManager sharedInstance];
    [visitor configureWithEnabled:YES headerName:@"x-visitor-test" ttl:86400 urlMatcher:^BOOL(NSURL *url) { return YES; }];
    @try {
        NSString *nativeVisitor = visitor.snapshot.value;
        XCTAssertTrue(nativeVisitor.length > 0);
        FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
        [manager dealRUMWebViewData:FT_RUM_SOURCE_ACTION
            tags:@{FT_VISITOR_ID: @"browser-visitor", @"app_id": @"browser-app"}
            fields:@{@"browser_visitor_probe": @1} tm:123];
        [manager syncProcess];
        __block NSUInteger count = 0;
        [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM]
            callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
            if (![fields[@"browser_visitor_probe"] isEqual:@1]) return;
            count++;
            XCTAssertEqualObjects(tags[FT_VISITOR_ID], @"browser-visitor");
            XCTAssertNotEqualObjects(tags[FT_VISITOR_ID], nativeVisitor);
            XCTAssertFalse([FTRUMDecodeCustomKeys(tags[FT_RUM_CUSTOM_KEYS]) containsObject:FT_VISITOR_ID]);
        }];
        XCTAssertEqual(count, 1u);
    } @finally {
        [visitor configureWithEnabled:NO headerName:nil ttl:0 urlMatcher:nil];
    }
}
- (void)testWriterComposesModelVisitorAfterOrdinaryModifierAndBeforeLineModifier {
    [self setRumConfig];
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    FTRUMPropertySnapshot *context = [[FTRUMPropertySnapshot alloc] initWithTags:@{FT_VISITOR_ID: @"global-spoof"}
        customKeys:[NSSet setWithObject:FT_VISITOR_ID]];
    __block NSString *lineVisitor;
    [preset setDataModifier:^id(NSString *key, id value) {
        return [key isEqual:FT_VISITOR_ID] ? @"modified-spoof" : value;
    } lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
        if (![source isEqual:FT_RUM_SOURCE_ACTION] || ![values[@"visitor_probe"] isEqual:@1]) return nil;
        lineVisitor = values[FT_VISITOR_ID];
        return @{FT_VISITOR_ID: @"line-visitor"};
    }];
    FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_ACTION
        tags:@{FT_VISITOR_ID: @"tag-spoof"} fields:@{FT_VISITOR_ID: @"field-spoof", @"visitor_probe": @1}
        context:context customTagKeys:[NSSet set] customFieldKeys:[NSSet set] time:123];
    data.visitorIDSnapshot = @"event-visitor";
    XCTAssertTrue([[FTDataWriterWorker new] writeRUMData:data]);
    XCTAssertEqualObjects(lineVisitor, @"event-visitor");
    XCTAssertEqualObjects(context.tags[FT_VISITOR_ID], @"global-spoof");
    __block NSUInteger count = 0;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM]
        callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![fields[@"visitor_probe"] isEqual:@1]) return;
        count++;
        XCTAssertEqualObjects(tags[FT_VISITOR_ID], @"line-visitor");
        XCTAssertNil(fields[FT_VISITOR_ID]);
        XCTAssertFalse([FTRUMDecodeCustomKeys(tags[FT_RUM_CUSTOM_KEYS]) containsObject:FT_VISITOR_ID]);
    }];
    XCTAssertEqual(count, 1);
}
- (void)testCustomKeysManualIngressOmitsEmptyNameWithoutChangingFieldValue {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager addAction:@"empty-custom-name" actionType:@"custom" property:@{@"": @1, @"allowed": @2}];
    [manager syncProcess];
    __block NSUInteger count = 0;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM]
        callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![source isEqual:FT_RUM_SOURCE_ACTION] || ![tags[FT_KEY_ACTION_NAME] isEqual:@"empty-custom-name"]) return;
        count++;
        XCTAssertEqualObjects(fields[@""], @1);
        XCTAssertEqualObjects(fields[@"allowed"], @2);
        XCTAssertEqualObjects(FTRUMDecodeCustomKeys(tags[FT_RUM_CUSTOM_KEYS]), [NSSet setWithObject:@"allowed"]);
    }];
    XCTAssertEqual(count, 1);
}
- (void)testCustomKeysResourceIgnoresRepeatedStopAndLateCompletion {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager startResourceWithKey:@"duplicates" property:@{@"start_field": @1}];
    [manager stopResourceWithKey:@"duplicates" property:@{@"first_stop": @2}];
    [manager stopResourceWithKey:@"duplicates" property:@{@"ignored_stop": @3}];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://custom.example/duplicates"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:@"duplicates" metrics:nil content:content];
    [manager stopResourceWithKey:@"duplicates" property:@{@"late_stop": @4}];
    [manager addResourceWithKey:@"duplicates" metrics:nil content:content];
    [manager syncProcess];
    __block NSUInteger count = 0;
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![source isEqual:FT_RUM_SOURCE_RESOURCE] || ![tags[FT_KEY_RESOURCE_ID] isEqual:@"duplicates"]) return;
        count++;
        NSSet *expected = [NSSet setWithArray:@[@"start_field", @"first_stop"]];
        XCTAssertEqualObjects([self customKeysForTags:tags], expected);
        XCTAssertEqualObjects(fields[@"first_stop"], @2);
        XCTAssertNil(fields[@"ignored_stop"]);
        XCTAssertNil(fields[@"late_stop"]);
    }];
    XCTAssertEqual(count, 1);
}
- (void)testCustomKeysMalformedWebMetadataDoesNotDropDataOrNativeKeys {
    [self setRumConfig];
    [FTMobileAgent appendRUMGlobalContext:@{@"native": @1}];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    for (id metadata in @[@"{invalid", @"{\"not\":\"array\"}", @42]) {
        [manager addWebViewData:FT_RUM_SOURCE_ERROR tags:@{@"custom_keys":metadata, @"web_unmarked": @2}
            fields:@{@"web_unmarked_field": @3} tm:123];
    }
    [manager syncProcess];
    __block NSUInteger count = 0;
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (!fields[@"web_unmarked_field"]) return;
        count++;
        XCTAssertEqualObjects([self customKeysForTags:tags], [NSSet setWithObject:@"native"]);
        XCTAssertEqualObjects(tags[@"web_unmarked"], @2);
        XCTAssertEqualObjects(fields[@"web_unmarked_field"], @3);
    }];
    XCTAssertEqual(count, 3);
}
- (void)testCustomKeysHistoricalContextAndViewRestoreSavedProvenance {
    [self setRumConfig];
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [FTMobileAgent appendRUMGlobalContext:@{@"historical_global": @1}];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [manager startViewWithViewID:@"historical-view" viewName:@"historical-view" property:@{@"historical_view": @2}];
    [manager syncProcess];
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    FTFatalErrorContextModel *saved = [dependencies.fatalErrorContext currentContextModel];
    NSMutableDictionary *encoded = [[saved toDictionary] mutableCopy];
    NSMutableDictionary *dynamicTags = [encoded[@"dynamicContext"] mutableCopy];
    dynamicTags[FT_VISITOR_ID] = @"historical-visitor";
    encoded[@"dynamicContext"] = dynamicTags;
    NSMutableDictionary *lastView = [encoded[@"lastViewContext"] mutableCopy];
    NSMutableDictionary *viewTags = [lastView[@"tags"] mutableCopy];
    viewTags[FT_VISITOR_ID] = @"historical-visitor";
    lastView[@"tags"] = viewTags;
    NSMutableDictionary *propertyTags = [lastView[@"propertyTags"] mutableCopy];
    propertyTags[FT_VISITOR_ID] = @"preset-attempt";
    lastView[@"propertyTags"] = propertyTags;
    lastView[@"propertyCustomKeys"] = @[@"historical_global", FT_VISITOR_ID];
    encoded[@"lastViewContext"] = lastView;
    [preset updateUser:@"new-process-user" name:nil email:nil extra:@{@"current_extra": @3}];
    [FTMobileAgent appendRUMGlobalContext:@{@"current_global": @4}];
    FTFatalErrorContextModel *restored = [[FTFatalErrorContextModel alloc] initWithDict:encoded];
    XCTAssertEqualObjects(restored.dynamicPropertySnapshot.customKeys, [NSSet setWithObject:@"historical_global"]);
    XCTAssertNil(restored.dynamicPropertySnapshot.tags[@"current_extra"]);
    NSMutableDictionary *report = [[self mockCrashReportWithAppStats:nil] mutableCopy];
    report[FTCrashField_User] = encoded;
    FTCrashReportWrapper *wrapper = [self mockCrashReportWrapper];
    [wrapper setIssueDataProvider:^NSDictionary *(FTIssueInfo *issue) { return @{@"provider_field": @5}; }];
    __block NSArray *reports;
    [wrapper filterReports:@[[FTCrashReportDictionary reportWithValue:report]] onCompletion:^(NSArray *result, NSError *error) { reports = result; }];
    XCTAssertEqual(reports.count, 2);
    for (FTCrashReportRUMModel *item in reports) {
        RUMModel *model = item.value;
        NSString *extraKey = [model.source isEqual:FT_RUM_SOURCE_VIEW] ? @"historical_view" : @"provider_field";
        NSSet *expected = [NSSet setWithArray:@[@"historical_global", extraKey]];
        XCTAssertEqualObjects([self customKeysForTags:model.tags], expected);
        XCTAssertNil(model.tags[@"current_extra"]);
        XCTAssertNil(model.tags[@"current_global"]);
        XCTAssertEqualObjects(model.tags[@"historical_global"], @1);
        XCTAssertEqualObjects(model.tags[FT_VISITOR_ID], @"historical-visitor");
    }
    [preset clearUser];
}
- (void)testCustomKeysLaunchSeparatesCallerHotStartPropertiesFromSDKPhases {
    [self setRumConfig];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    NSDate *now = [NSDate date];
    [manager addLaunch:@"cold-phases" type:FT_LAUNCH_COLD launchTime:now duration:@100 property:@{@"sdk_phase": @10}];
    [manager addLaunch:@"hot-custom" type:FT_LAUNCH_HOT launchTime:now duration:@100 property:@{@"hot_custom": @20}];
    [manager syncProcess];
    __block NSUInteger count = 0;
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([tags[FT_KEY_ACTION_NAME] isEqual:@"cold-phases"]) {
            count++;
            XCTAssertEqualObjects([self customKeysForTags:tags], [NSSet set]);
            XCTAssertEqualObjects(fields[@"sdk_phase"], @10);
        }
        if ([tags[FT_KEY_ACTION_NAME] isEqual:@"hot-custom"]) {
            count++;
            XCTAssertEqualObjects([self customKeysForTags:tags], [NSSet setWithObject:@"hot_custom"]);
            XCTAssertEqualObjects(fields[@"hot_custom"], @20);
        }
    }];
    XCTAssertEqual(count, 2);
}
@end
