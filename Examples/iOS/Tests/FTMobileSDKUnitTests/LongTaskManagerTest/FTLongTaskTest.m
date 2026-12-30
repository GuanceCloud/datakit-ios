//
//  FTLongTaskTest.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2020/10/26.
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
#import "TestLongTaskVC.h"
#import "DemoViewController.h"
#import "FTMobileAgent.h"
#import "FTMobileAgent+Private.h"
#import "FTTrackerEventDBTool.h"
#import "NSDate+FTUtil.h"
#import "FTRecordModel.h"
#import "FTJSONUtil.h"
#import "FTConstants.h"
#import <KIF/KIF.h>
#import "FTModelHelper.h"
#import "FTRUMManager.h"
#import "FTRUMDependencies.h"
#import "FTGlobalRumManager+Private.h"
#import "FTLongTaskManager+Test.h"
#import "FTTestUtils.h"
#import "FTAppLifeCycle.h"
#import "FTDateUtil.h"

@interface FTLongTaskDetector (FTANRStartTimeTesting)
@property (nonatomic, weak) id<FTLongTaskTimingDelegate> longTaskDelegate;
- (BOOL)readRunLoopSnapshot:(FTLongTaskRunLoopSnapshot *)snapshot;
@end

// Configured on the main thread before installation, then read by the detector worker.
@interface FTANRTimingProbe : NSObject <FTLongTaskTimingDelegate>
@property (nonatomic, strong) id<FTLongTaskTimingDelegate> delegate;
@property (nonatomic) uint64_t generation;
@property (nonatomic, copy) void (^onQualified)(FTLongTaskTiming);
@end

@implementation FTANRTimingProbe
- (uint64_t)longTaskDetector:(FTLongTaskDetector *)detector didObserveTiming:(FTLongTaskTiming)timing {
    uint64_t next = [self.delegate longTaskDetector:detector didObserveTiming:timing];
    if (timing.generation == self.generation && timing.phase == FTLongTaskPhaseCheckpoint &&
        timing.durationNs > 5ULL * NSEC_PER_SEC) {
        self.onQualified(timing);
    }
    return next;
}
@end

@interface FTANRFormatBacktrace : NSObject <FTBacktraceReporting>
@end

@implementation FTANRFormatBacktrace
- (NSString *)generateMainThreadBacktrace { return @"format main stack"; }
- (NSString *)generateAllThreadsBacktrace { return @"format all threads stack"; }
- (NSString *)generateMainThreadBacktraceWithCaptureValidation:(FTBacktraceCaptureValidation)validation {
    return validation() ? [self generateMainThreadBacktrace] : nil;
}
- (NSString *)generateAllThreadsBacktraceWithCaptureValidation:(FTBacktraceCaptureValidation)validation {
    return validation() ? [self generateAllThreadsBacktrace] : nil;
}
@end

@interface FTLongTaskTest : KIFTestCase
@property (nonatomic, copy, nullable) FTIssueDataProvider issueDataProvider;
@property (nonatomic, strong) UIWindow *testWindow;
@property (nonatomic, strong) UIWindow *hostWindow;
@end
@implementation FTLongTaskTest
-(void)setUp{
    [super setUp];
    self.hostWindow = UIApplication.sharedApplication.keyWindow;
    // Own the navigation state rather than relying on the preceding KIF test's page or tab.
    if (self.hostWindow.windowScene) {
        self.testWindow = [[UIWindow alloc] initWithWindowScene:self.hostWindow.windowScene];
    } else {
        self.testWindow = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    }
    DemoViewController *home = [DemoViewController new];
    home.title = @"home";
    self.testWindow.rootViewController = [[UINavigationController alloc] initWithRootViewController:home];
    [self.testWindow makeKeyAndVisible];
    [tester waitForTappableViewWithAccessibilityLabel:@"TrackAppLongTask"];
    NSString *pathString = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) lastObject];
    pathString = [pathString stringByAppendingPathComponent:@"FTLongTask.txt"];
    NSError *error;
    [[NSFileManager defaultManager] removeItemAtPath:pathString error:&error];
}
-(void)tearDown{
    self.issueDataProvider = nil;
    // KIF failures can skip the shutdown at the end of a test body.
    [FTMobileAgent shutDown];
    self.testWindow.hidden = YES;
    self.testWindow.rootViewController = nil;
    self.testWindow = nil;
    [self.hostWindow makeKeyAndVisible];
    self.hostWindow = nil;
    [super tearDown];
}
- (void)initSDKWithEnableTrackAppANR:(BOOL)enable longTask:(BOOL)longTask{
    NSProcessInfo *processInfo = [NSProcessInfo processInfo];
    NSString *url = [processInfo environment][@"ACCESS_SERVER_URL"];
    NSString *appID = [processInfo environment][@"APP_ID"];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:appID];
    rumConfig.enableTrackAppANR = enable;
    rumConfig.enableTrackAppFreeze = longTask;
    rumConfig.enableTrackAppCrash = YES;
    rumConfig.issueDataProvider = self.issueDataProvider;
    config.enableSDKDebugLog = YES;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
}
- (void)testTrackLongTask{
    [self initSDKWithEnableTrackAppANR:YES longTask:YES];
    NSInteger lastCount = [[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM];
    
    [tester tapViewWithAccessibilityLabel:@"TrackAppLongTask"];
    
    XCTestExpectation *expect = [self expectationWithDescription:@"Request timeout!"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[FTMobileAgent sharedInstance] syncProcess];
        NSInteger newCount = [[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM];
        XCTAssertTrue(newCount-lastCount>0);
        NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
        [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
            if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
                XCTAssertTrue([fields.allKeys containsObject:FT_KEY_LONG_TASK_STACK]&&[fields.allKeys containsObject:FT_DURATION]);
            }
        }];
        NSString *pathString = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) lastObject];
        pathString = [pathString stringByAppendingPathComponent:@"FTLongTask.txt"];
        XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:pathString]);
        [expect fulfill];
    });
    [self waitForExpectationsWithTimeout:45 handler:^(NSError *error) {
        XCTAssertNil(error);
    }];
    [FTMobileAgent shutDown];
}

- (void)testAutomaticLongTaskUsesHistoryWhileANROmitsIntervalState {
    [self initSDKWithEnableTrackAppANR:YES longTask:YES];
    [FTModelHelper startViewWithName:@"tracked-anr-state"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTLongTaskManager *manager = [[FTGlobalRumManager sharedInstance] valueForKey:@"longTaskManager"];
    long long startTime = [NSDate ft_currentNanosecondTimeStamp] - 6000000000LL;
    FTRUMDependencies *dependencies = [manager valueForKey:@"dependencies"];
    id<FTRUMAppStateHistoryDelegate> stateDelegate = dependencies.appStateHistory.delegate;
    [dependencies.appStateHistory stopMonitoring];
    dependencies.appStateHistory = [[FTRUMAppStateHistory alloc] initWithState:@"foreground"
                                                                          timeNs:startTime - 1];
    dependencies.appStateHistory.delegate = stateDelegate;
    [dependencies.appStateHistory startMonitoring];
    FTLongTaskDetector *detector = [manager valueForKey:@"longTaskDetector"];
    [detector stopDetecting];
    FTTestDrainDetector(detector);
    FTTestObserveLongTaskState(manager, FTLongTaskPhaseBegin, startTime, 0, startTime, FTAppStateRun);
    FTTestObserveLongTaskState(manager, FTLongTaskPhaseCheckpoint, startTime, 5001*NSEC_PER_MSEC, startTime + 5001*NSEC_PER_MSEC, FTAppStateRun);
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidEnterBackgroundNotification object:nil];
    FTTestObserveLongTaskState(manager, FTLongTaskPhaseEnd, startTime, 6LL*NSEC_PER_SEC, [NSDate ft_currentNanosecondTimeStamp], FTAppStateRun);
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];

    __block BOOL foundLongTask = NO;
    __block BOOL foundANR = NO;
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas] callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            foundLongTask = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"foreground");
            XCTAssertEqualObjects(fields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_SDK_INIT);
            XCTAssertNil(fields[@"process_start_time_ns"]);
        }
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR] && [tags[FT_KEY_ERROR_TYPE] isEqualToString:@"anr_error"]) {
            foundANR = YES;
            XCTAssertNil(fields[@"app_state"]);
            XCTAssertEqualObjects(tags[FT_KEY_ERROR_SITUATION], @"run");
            XCTAssertEqualObjects(fields[FT_RUM_KEY_SESSION_START_REASON], FT_RUM_SESSION_START_REASON_SDK_INIT);
            XCTAssertNil(fields[@"process_start_time_ns"]);
        }
    }];
    XCTAssertTrue(foundLongTask);
    XCTAssertTrue(foundANR);
    [FTMobileAgent shutDown];
}

- (void)testNoTrackLongTask{
    [self initSDKWithEnableTrackAppANR:NO longTask:NO];
    [tester tapViewWithAccessibilityLabel:@"TrackAppLongTask"];
    
    XCTestExpectation *expect = [self expectationWithDescription:@"Request Time!"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[FTMobileAgent sharedInstance] syncProcess];
        NSArray *datas = [[FTTrackerEventDBTool sharedManager] getAllDatas];
        __block BOOL noLongTask = YES;
        __block long long longStarTime = 0;
        [FTModelHelper resolveModelArray:datas timeCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, long long time,BOOL * _Nonnull stop) {
            if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
                noLongTask = NO;
                longStarTime = time;
            }
            if(noLongTask == NO && [source isEqualToString:FT_RUM_SOURCE_VIEW]){
                XCTAssertTrue(time<longStarTime);
                *stop = YES;
            }
        }];
        XCTAssertTrue(noLongTask == YES);
        [expect fulfill];
        
    });
    [self waitForExpectationsWithTimeout:45 handler:^(NSError *error) {
        XCTAssertNil(error);
    }];
    [FTMobileAgent shutDown];

}

// Keep the main thread blocked until the detector credits more than five seconds.
// Scheduling delays and slow stack captures can make elapsed time longer.
// Run beforeRecovery on the detector worker after the manager submits its writes.
- (FTLongTaskRunLoopSnapshot)blockUntilANRWithDetector:(FTLongTaskDetector *)detector
                                       beforeRecovery:(void (^)(FTLongTaskTiming))beforeRecovery {
    FTLongTaskRunLoopSnapshot snapshot = {0};
    XCTAssertTrue([detector readRunLoopSnapshot:&snapshot]);
    XCTAssertTrue(snapshot.running);

    dispatch_semaphore_t qualified = dispatch_semaphore_create(0);
    FTANRTimingProbe *probe = [FTANRTimingProbe new];
    probe.delegate = detector.longTaskDelegate;
    probe.generation = snapshot.sequence / 2;
    probe.onQualified = ^(FTLongTaskTiming timing) {
        if (beforeRecovery) beforeRecovery(timing);
        dispatch_semaphore_signal(qualified);
    };

    detector.longTaskDelegate = probe;
    long result = dispatch_semaphore_wait(qualified,
                                          dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
    detector.longTaskDelegate = probe.delegate;
    XCTAssertEqual(result, 0L, @"No ANR checkpoint for the blocked RunLoop interval");
    return snapshot;
}

- (void)testTrackAnrAndAnrStartTime {
    XCTestExpectation *delivered = [self expectationWithDescription:@"Live ANR issue delivered"];
    __block NSInteger providerCallCount = 0;
    __block FTIssueInfo *receivedIssue = nil;
    self.issueDataProvider = ^NSDictionary<NSString *,id> *(FTIssueInfo *issue) {
        providerCallCount += 1;
        receivedIssue = issue;
        [delivered fulfill];
        return @{@"current_anr_field": @"current"};
    };
    [self initSDKWithEnableTrackAppANR:YES longTask:NO];
    // A valid ANR can follow more than one page of unrelated RUM records.
    for (NSUInteger i = 0; i < 10; i++) {
        [[FTExternalDataManager sharedManager] addLongTaskWithStack:@"unrelated" duration:@(NSEC_PER_SEC)];
    }
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTLongTaskManager *manager = [[FTGlobalRumManager sharedInstance] valueForKey:@"longTaskManager"];
    FTLongTaskDetector *detector = [manager valueForKey:@"longTaskDetector"];
    __block FTLongTaskRunLoopSnapshot blockedInterval = {0};
    dispatch_async(dispatch_get_main_queue(), ^{
        blockedInterval = [self blockUntilANRWithDetector:detector beforeRecovery:nil];
    });
    [self waitForExpectationsWithTimeout:20 handler:nil];
    // The provider runs inside RUM processing, before the Error is written.
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    XCTAssertEqual(providerCallCount, 1);
    XCTAssertEqual(receivedIssue.category, FTIssueCategoryANR);
    XCTAssertEqualObjects(receivedIssue.errorType, @"anr_error");
    XCTAssertEqualObjects(receivedIssue.message, @"ios_anr");
    XCTAssertEqualObjects(receivedIssue.appState, @"run");
    XCTAssertEqualObjects(receivedIssue.threadName, @"main");
    XCTAssertFalse(receivedIssue.isHistorical);
    XCTAssertEqual(receivedIssue.occurredAtNanoseconds, blockedInterval.startTimeNs);

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    NSPredicate *rum = [NSPredicate predicateWithFormat:@"op == %@", FT_DATA_TYPE_RUM];
    __block NSUInteger anrCount = 0;
    [FTModelHelper resolveModelArray:[records filteredArrayUsingPredicate:rum] timeCallBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, long long time, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ERROR] && [tags[FT_KEY_ERROR_TYPE] isEqualToString:@"anr_error"]) {
            anrCount++;
            XCTAssertEqual(time, blockedInterval.startTimeNs);
            XCTAssertEqualObjects(fields[@"current_anr_field"], @"current");
        }
    }];
    XCTAssertEqual(anrCount, 1u);

    [[FTExternalDataManager sharedManager] addErrorWithType:@"anr_error" message:@"manual" stack:@"manual stack"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    XCTAssertEqual(providerCallCount, 1);
}

- (void)testNoTrackAnr{
    [self initSDKWithEnableTrackAppANR:NO longTask:NO];
    [self mockAnr];
    XCTestExpectation *expect = [self expectationWithDescription:@"Request Time!"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [[FTMobileAgent sharedInstance] syncProcess];
        NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
        __block BOOL noAnr = YES;
        [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
            if ([source isEqualToString:FT_RUM_SOURCE_ERROR]) {
                noAnr = NO;
                *stop = YES;
            }
        }];
        XCTAssertTrue(noAnr == YES);
        [expect fulfill];
        
    });
    [self waitForExpectationsWithTimeout:45 handler:^(NSError *error) {
        XCTAssertNil(error);
    }];
    [FTMobileAgent shutDown];
}
- (void)testLongTaskStartTime{
    [self initSDKWithEnableTrackAppANR:NO longTask:NO];
    __block long long startTime;
    CFTimeInterval duration = [FTTestUtils functionElapsedTime:^{
        startTime = [NSDate ft_currentNanosecondTimeStamp]-1000000000;
        [[FTExternalDataManager sharedManager] addLongTaskWithStack:@"test_stack" duration:@(1000000000)];
    }]*1000000000;
    
    [[FTMobileAgent sharedInstance] syncProcess];
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    __block BOOL noLongTask = YES;
    [FTModelHelper resolveModelArray:datas timeCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, long long time,BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]&&[fields[FT_KEY_LONG_TASK_STACK] isEqualToString:@"test_stack"]) {
            noLongTask = NO;
            XCTAssertTrue(time-startTime<duration);
            *stop = YES;
        }
    }];
    XCTAssertTrue(noLongTask == NO);
    [FTMobileAgent shutDown];
}
// Verify the v3 base snapshot and timing records without real RunLoop waits.
- (void)testDataSoreANRDataFormat{
    [self initSDKWithEnableTrackAppANR:YES longTask:NO];
    [FTModelHelper startViewWithName:@"TestAnrFormat"];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    FTLongTaskManager *manager = [[FTGlobalRumManager sharedInstance] valueForKey:@"longTaskManager"];
    FTLongTaskDetector *detector = [manager valueForKey:@"longTaskDetector"];
    [detector stopDetecting];
    FTTestDrainDetector(detector);
    __attribute__((objc_precise_lifetime)) FTANRFormatBacktrace *backtrace = [FTANRFormatBacktrace new];
    [manager setValue:backtrace forKey:@"backtraceReporting"];
    [FTTestANRProcessor(manager) setValue:backtrace forKey:@"backtraceReporting"];
    FTLongTaskANRDataStore *store = FTTestANRStore(manager);
    __block NSString *dataStorePath;
    dispatch_sync(store.queue, ^{ dataStorePath = store.dataStorePath; });
    long long startTime = 1700000000000000000LL;
    long long initialDuration = 3500000000LL;

    for (NSNumber *delayWrites in @[@NO, @YES]) {
        [store deleteFile];
        dispatch_semaphore_t writeGate = dispatch_semaphore_create(0);
        if (delayWrites.boolValue) {
            dispatch_async(store.queue, ^{
                dispatch_semaphore_wait(writeGate, DISPATCH_TIME_FOREVER);
            });
        }
        @try {
            dispatch_sync([detector valueForKey:@"longTaskQueue"], ^{
                FTTestObserveLongTaskState(manager, FTLongTaskPhaseBegin, startTime, 0, startTime, FTAppStateRun);
                FTTestObserveLongTaskState(manager, FTLongTaskPhaseCheckpoint, startTime, initialDuration,
                                          startTime + initialDuration, FTAppStateRun);
                FTTestObserveLongTaskState(manager, FTLongTaskPhaseCheckpoint, startTime, 4500000000LL,
                                          startTime + 4500000000LL, FTAppStateRun);
                FTTestObserveLongTaskState(manager, FTLongTaskPhaseCheckpoint, startTime, 5500000000LL,
                                          startTime + 5500000000LL, FTAppStateRun);
            });
            if (delayWrites.boolValue) {
                XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:dataStorePath]);
            }
        } @finally {
            dispatch_semaphore_signal(writeGate);
        }

        // Read on the file queue after all queued snapshot/timing writes, including
        // writes deliberately held above. No elapsed-time assumption is needed.
        XCTestExpectation *expect = [self expectationWithDescription:@"ANR format writes completed"];
        __block NSData *data = nil;
        __block NSError *readError = nil;
        dispatch_async(store.queue, ^{
            data = [NSData dataWithContentsOfFile:dataStorePath options:0 error:&readError];
            [expect fulfill];
        });
        [self waitForExpectations:@[expect] timeout:5];
        XCTAssertNil(readError);
        XCTAssertNotNil(data);
        NSString *str = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        NSArray *parts = [str componentsSeparatedByString:@"\n___boundary.info.date___\n"];
        XCTAssertEqual(parts.count, 3u);
        if (parts.count != 3) return;
        XCTAssertEqualObjects(parts[0], @"3.0.0");
        NSDictionary *snapshot = [FTJSONUtil dictionaryWithJsonString:parts[1]];
        XCTAssertEqualObjects(snapshot[@"startDate"], @(startTime));
        XCTAssertEqualObjects(snapshot[@"duration"], @(initialDuration));
        XCTAssertEqualObjects(snapshot[@"effectiveDuration"], @(initialDuration));
        XCTAssertEqualObjects(snapshot[@"endDate"], @(startTime + initialDuration));
        XCTAssertEqualObjects(snapshot[@"isANR"], @NO);
        XCTAssertEqualObjects(snapshot[@"mainThreadBacktrace"], @"format main stack");
        XCTAssertEqualObjects(snapshot[@"allThreadsBacktrace"], @"format all threads stack");
        NSDictionary *context = snapshot[@"errorContextModel"];
        XCTAssertEqualObjects(context[@"lastViewContext"][@"tags"][FT_KEY_VIEW_NAME], @"TestAnrFormat");
        XCTAssertNotNil(context[@"lastSessionState"]);

        NSMutableArray *timings = [NSMutableArray array];
        for (NSString *line in [parts[2] componentsSeparatedByString:@"\n"]) {
            if (line.length > 0) [timings addObject:line];
        }
        XCTAssertEqual(timings.count, 2u);
        if (timings.count != 2) return;
        for (NSUInteger index = 0; index < timings.count; index++) {
            NSDictionary *timing = [FTJSONUtil dictionaryWithJsonString:timings[index]];
            long long duration = index == 0 ? 4500000000LL : 5500000000LL;
            XCTAssertEqualObjects(timing[@"effectiveDuration"], @(duration));
            XCTAssertEqualObjects(timing[@"endDate"], @(startTime + duration));
        }
        FTLongTaskANRData *recovered = [store readANRData];
        XCTAssertEqual(recovered.startTimeNs, startTime);
        XCTAssertEqual(recovered.durationNs, 5500000000LL);
        XCTAssertEqual(recovered.endTimeNs, startTime + 5500000000LL);
    }
}

- (void)testShutdownWhenLongTaskNotEnd {
    [self initSDKWithEnableTrackAppANR:YES longTask:NO];
    FTRUMManager *rum = [FTGlobalRumManager sharedInstance].rumManager;
    FTLongTaskManager *manager = [[FTGlobalRumManager sharedInstance] valueForKey:@"longTaskManager"];
    FTLongTaskDetector *detector = [manager valueForKey:@"longTaskDetector"];
    FTLongTaskANRDataStore *store = FTTestANRStore(manager);
    XCTestExpectation *finished = [self expectationWithDescription:@"Shutdown during a live ANR"];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self blockUntilANRWithDetector:detector beforeRecovery:^(FTLongTaskTiming timing) {
            // Read on the store queue behind the writes for this exact interval.
            FTLongTaskANRData *saved = [store readANRData];
            XCTAssertEqual(saved.startTimeNs, timing.startTimeNs);
            XCTAssertEqual(saved.durationNs, timing.durationNs);
            CFTimeInterval duration = [FTTestUtils functionElapsedTime:^{
                [FTMobileAgent shutDown];
            }];
            XCTAssertLessThan(duration, 0.1, @"SDK shutdown duration in seconds");
        }];
        [finished fulfill];
    });
    [self waitForExpectations:@[finished] timeout:20];
    XCTAssertTrue(store.isClosed);
    if (!store.isClosed) return;

    FTTestDrainDetector(detector);
    [rum syncProcess];
    [FTModelHelper resolveModelArray:[[FTTrackerEventDBTool sharedManager] getAllDatas]
                            callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        XCTAssertNotEqualObjects(source, FT_RUM_SOURCE_ERROR);
    }];
    dispatch_sync(store.queue, ^{
        XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:store.dataStorePath]);
    });
}

- (void)test_reportFatalANRDataIfFound_fatalAnr{
    __block NSInteger providerCallCount = 0;
    __block FTIssueInfo *receivedIssue = nil;
    self.issueDataProvider = ^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        providerCallCount += 1;
        receivedIssue = issue;
        return @{@"historical_anr_field": @"historical"};
    };
    NSString *path = [[NSBundle mainBundle] pathForResource:@"longtask" ofType:@"log"];
    
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSURL *appSupportDir = [[fileManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *sdkDirectory = [appSupportDir URLByAppendingPathComponent:@"com.ft.sdk"];

    if (![fileManager fileExistsAtPath:sdkDirectory.path]) {
        [fileManager createDirectoryAtURL:sdkDirectory withIntermediateDirectories:YES attributes:nil error:nil];
    }
    NSURL *fileURL = [sdkDirectory URLByAppendingPathComponent:@"longtask.log"];
    [fileManager copyItemAtPath:path toPath:fileURL.path error:nil];
    [self initSDKWithEnableTrackAppANR:YES longTask:NO];
    XCTestExpectation *expect = [self expectationWithDescription:@"Request Time!"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [expect fulfill];
    });
    [self waitForExpectationsWithTimeout:45 handler:^(NSError *error) {
        XCTAssertNil(error);
    }];
                   
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasLongTask = NO,hasAnr = NO,hasView = NO;
    [FTModelHelper resolveModelArray:datas dataTypeCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, NSString * _Nonnull type, BOOL * _Nonnull stop){
        XCTAssertTrue([type isEqualToString:FT_DATA_TYPE_RUM]);
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            hasLongTask = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"unknown");
        }else if ([source isEqualToString:FT_RUM_SOURCE_ERROR]){
            hasAnr = YES;
            XCTAssertNil(fields[@"app_state"]);
            XCTAssertEqualObjects(tags[FT_KEY_ERROR_SITUATION], @"unknown");
            XCTAssertEqualObjects(fields[@"historical_anr_field"], @"historical");
        }else if ([source isEqualToString:FT_RUM_SOURCE_VIEW]){
            XCTAssertTrue([fields[FT_KEY_VIEW_LONG_TASK_COUNT] isEqual:@1]);
            XCTAssertTrue([fields[FT_KEY_VIEW_UPDATE_TIME] isEqual:@2]);
            XCTAssertTrue([fields[FT_KEY_VIEW_ERROR_COUNT] isEqual:@1]);
            XCTAssertTrue([fields[FT_KEY_TIME_SPENT] isEqual:@5667554048]);
            XCTAssertEqualObjects(fields[@"app_state"], @"unknown");
            XCTAssertEqualWithAccuracy([fields[FT_KEY_VIEW_LONG_TASK_RATE] doubleValue], 0.9613205417816246, 0.000001);
            hasView = YES;
        }
    }];
    XCTAssertTrue(hasLongTask);
    XCTAssertTrue(hasAnr);
    XCTAssertTrue(hasView);
    XCTAssertEqual(providerCallCount, 1);
    XCTAssertEqual(receivedIssue.category, FTIssueCategoryANR);
    XCTAssertEqualObjects(receivedIssue.errorType, @"anr_error");
    XCTAssertEqualObjects(receivedIssue.message, @"ios_anr");
    XCTAssertEqualObjects(receivedIssue.threadName, @"main");
    XCTAssertTrue(receivedIssue.isHistorical);
    XCTAssertTrue(receivedIssue.occurredAtNanoseconds > 0);
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:fileURL.path]);
    [FTMobileAgent shutDown];

}
- (void)test_reportFatalANRDataIfFound_noAnr{
    NSString *path = [[NSBundle mainBundle] pathForResource:@"longtask_no_anr" ofType:@"log"];
    
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSURL *appSupportDir = [[fileManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *sdkDirectory = [appSupportDir URLByAppendingPathComponent:@"com.ft.sdk"];

    if (![fileManager fileExistsAtPath:sdkDirectory.path]) {
        [fileManager createDirectoryAtURL:sdkDirectory withIntermediateDirectories:YES attributes:nil error:nil];
    }
    
    NSURL *fileURL = [sdkDirectory URLByAppendingPathComponent:@"longtask.log"];
    [fileManager copyItemAtPath:path toPath:fileURL.path error:nil];

    [self initSDKWithEnableTrackAppANR:YES longTask:NO];
    XCTestExpectation *expect = [self expectationWithDescription:@"Request Time!"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [expect fulfill];
    });
    [self waitForExpectationsWithTimeout:45 handler:^(NSError *error) {
        XCTAssertNil(error);
    }];
                   
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasLongTask = NO,hasAnr = NO,hasView = NO;
    [FTModelHelper resolveModelArray:datas dataTypeCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, NSString * _Nonnull type, BOOL * _Nonnull stop){
        XCTAssertTrue([type isEqualToString:FT_DATA_TYPE_RUM]);
        if ([source isEqualToString:FT_RUM_SOURCE_LONG_TASK]) {
            hasLongTask = YES;
            XCTAssertEqualObjects(fields[@"app_state"], @"unknown");
        }else if ([source isEqualToString:FT_RUM_SOURCE_ERROR]){
            hasAnr = YES;
        }else if ([source isEqualToString:FT_RUM_SOURCE_VIEW]){
            XCTAssertTrue([fields[FT_KEY_VIEW_LONG_TASK_COUNT] isEqual:@1]);
            XCTAssertTrue([fields[FT_KEY_VIEW_ERROR_COUNT] isEqual:@0]);
            XCTAssertTrue([fields[FT_KEY_VIEW_UPDATE_TIME] isEqual:@2]);
            XCTAssertTrue([fields[FT_KEY_TIME_SPENT] isEqual:@3667554048]);
            XCTAssertEqualWithAccuracy([fields[FT_KEY_VIEW_LONG_TASK_RATE] doubleValue], 0.9402277602099567, 0.000001);
            hasView = YES;
        }
    }];
    XCTAssertTrue(hasLongTask);
    XCTAssertFalse(hasAnr);
    XCTAssertTrue(hasView);
    XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:fileURL.path]);
    [FTMobileAgent shutDown];
}
- (void)mockAnr{
    NSLock *lock = [[NSLock alloc]init];
    [lock lock];
    [NSThread sleepForTimeInterval:0.2f];
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        [NSThread sleepForTimeInterval:6];
        [lock unlock];
    });
    dispatch_async(dispatch_get_main_queue(), ^
                   {
        [lock lock];
    });
    dispatch_async(dispatch_get_main_queue(), ^
                   {
        [lock unlock];
    });
}
@end
