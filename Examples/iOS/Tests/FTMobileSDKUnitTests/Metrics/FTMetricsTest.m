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
#import "FTMobileSDK.h"
#import "FTMobileAgent+Private.h"
#import "FTGlobalRumManager+Private.h"
#import "FTMetrics+Private.h"
#import "FTTrackerEventDBTool.h"
#import "FTTrackDataManager.h"
#import "FTRecordModel.h"
#import "FTInternalConstants.h"
#import "FTPresetProperty.h"
#import "FTRUMManager.h"
#import "FTRUMDependencies.h"
#import "FTANRProcessor.h"
#import "FTCrash.h"
#import "FTCrashReport.h"
#import "FTCrashReportFields.h"
#import "FTCrashReportWrapper.h"
#import "FTDataWriterWorker.h"
#import "FTMonitorValue.h"
#import "FTRUMMonitor.h"
#import "FTHTTPClient.h"
#import "FTDataUploadWorker.h"
#import "FTAutoTrackHandler.h"
#import "FTAppLaunchTracker.h"

#if TARGET_OS_OSX
#import "NSWindow+FTAutoTrack.h"
@interface NSWindow (FTMetricTesting)
- (void)datakit_recordFirstKeyAtDate:(NSDate *)date;
@end
// Exercise AppKit's real hooked selector, replacing only the end date for the test.
@interface FTMetricTestWindow : NSWindow
@property (nonatomic, strong) NSDate *fixedFirstKey;
@end
@implementation FTMetricTestWindow
- (void)datakit_recordFirstKeyAtDate:(NSDate *)date {
    [super datakit_recordFirstKeyAtDate:self.fixedFirstKey ?: date];
}
@end
static NSString * const expectedPlatform = @"macos";
#elif TARGET_OS_TV
static NSString * const expectedPlatform = @"tvos";
#else
static NSString * const expectedPlatform = @"ios";
#endif

@interface FTDataUploadWorker (MetricsTest)
- (BOOL)privateUpload;
@end

@interface FTMetricTestClient : FTHTTPClient
@property (nonatomic, strong) NSMutableArray<NSData *> *requests;
@end
@implementation FTMetricTestClient
- (void)sendRequest:(id<FTRequestProtocol>)request
         completion:(void (^)(NSHTTPURLResponse *, NSData *, NSError *))completion {
    NSMutableURLRequest *wire = [request adaptedRequest:[NSMutableURLRequest requestWithURL:request.absoluteURL]];
    [self.requests addObject:wire.HTTPBody];
    NSInteger status = self.requests.count == 1 ? 429 : 200;
    completion([[NSHTTPURLResponse alloc] initWithURL:wire.URL statusCode:status HTTPVersion:nil headerFields:nil], nil, nil);
}
@end

@interface FTMetricTestUploader : FTDataUploadWorker
@property (nonatomic) NSTimeInterval delay;
@end
@implementation FTMetricTestUploader
- (void)waitBeforeRetry:(NSTimeInterval)delay { self.delay = delay; }
@end

// Observe only the scheduling boundary. The retry test exercises the real batch worker.
@interface FTMetricFlushProbe : FTDataUploadWorker
@property (nonatomic, copy) NSArray<FTRecordModel *> *rowsAtFlush;
@property (nonatomic, assign) NSUInteger delayedCalls;
@end
@implementation FTMetricFlushProbe
- (void)flushWithSleep:(BOOL)delayed {
    if (delayed) self.delayedCalls++;
    else self.rowsAtFlush = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_METRIC];
}
@end

@interface FTFixedClockMetricWriter : FTSDKMetricPointWriter
@end
@implementation FTFixedClockMetricWriter
- (int64_t)automaticTime {
    return [self automaticTimeForClock:1797811200000000000LL];
}
@end

#if TARGET_OS_IOS || TARGET_OS_TV
@interface FTMetricTestDisplay : NSObject
@property (nonatomic, strong) FTMonitorValue *refreshDisplay;
@end
@implementation FTMetricTestDisplay
@end

@interface FTMetricLaunchHandler : FTDefaultActionTrackingHandler
@property (nonatomic, assign) NSUInteger calls;
@property (nonatomic, assign) BOOL reject;
@end
@implementation FTMetricLaunchHandler
- (FTRUMAction *)rumLaunchActionWithLaunchType:(FTLaunchType)type {
    self.calls++;
    return self.reject ? nil : [super rumLaunchActionWithLaunchType:type];
}
@end

#endif

@interface FTMetricsTest : XCTestCase
@end
@implementation FTMetricsTest

- (void)setUp {
    [super setUp];
    // The example host may have installed RUM before the first test starts.
    if ([FTSDKAgent isInitialized]) [FTSDKAgent shutDown];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
}

- (void)tearDown {
    [FTSDKAgent shutDown];
    [super tearDown];
}

- (void)startMetricTestSDK {
    FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:@"https://example.invalid"];
    config.autoSync = NO;
    config.enableDataFilter = NO;
    config.compressIntakeRequests = NO;
    [FTSDKAgent startWithConfigOptions:config];
}

- (NSArray<FTRecordModel *> *)metricTestRecords {
    [[FTSDKAgent sharedInstance] syncProcess];
    return [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_METRIC];
}

- (void)testMetricsBaseOnlyWireFormatAndRetry {
    [self startMetricTestSDK];
    FTMetrics *metrics = [FTMetrics sharedInstance];
    NSMutableString *value = [@"a b,c=d" mutableCopy];
    NSMutableDictionary *fields = [@{@"count":@1, @"fps":@42.0, @"ratio":@0.75} mutableCopy];
    int64_t time = 1797811350000000123LL;
    [metrics addMetric:@"business" tags:@{@"result":value} fields:fields timestamp:time];
    [value setString:@"changed"];
    [fields removeAllObjects];
    [metrics addMetric:@"business" tags:nil fields:@{@"count":@1} timestamp:time];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 2u);
    XCTAssertEqual(rows.firstObject.tm, time);
    XCTAssertEqual(rows.lastObject.tm, time);
    XCTAssertEqual([[FTTrackerEventDBTool sharedManager] getUploadDatasCount], 2);
    NSString *expected = @"business,result=a\\ b\\,c\\=d count=1i,fps=42.0,ratio=0.75 1797811350000000123\nbusiness count=1i 1797811350000000123";
    for (NSUInteger attempt = 0; attempt < 2; attempt++) {
        FTRequest *request = [FTRequest createRequestWithEvents:rows type:FT_DATA_TYPE_METRIC];
        XCTAssertEqualObjects(request.absoluteURL.absoluteString, @"https://example.invalid/v1/write/metric?precision=n");
        NSURLRequest *wire = [request adaptedRequest:[NSMutableURLRequest requestWithURL:request.absoluteURL]];
        XCTAssertEqualObjects(wire.HTTPMethod, @"POST");
        XCTAssertEqualObjects([[NSString alloc] initWithData:wire.HTTPBody encoding:NSUTF8StringEncoding], expected);
    }
    [FTSDKAgent setDatawayURL:@"https://gateway.invalid" clientToken:@"test-client"];
    FTRequest *gateway = [FTRequest createRequestWithEvents:rows type:FT_DATA_TYPE_METRIC];
    XCTAssertEqualObjects(gateway.absoluteURL.path, @"/v1/write/metric");
    XCTAssertEqualObjects(gateway.absoluteURL.query, @"token=test-client&to_headless=true&precision=n");
    [FTSDKAgent clearAllData];
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testMetricsRejectInvalidPoints {
    [self startMetricTestSDK];
    FTMetrics *metrics = [FTMetrics sharedInstance];
    for (NSString *name in @[@"", @"  ", @"#comment", @"bad\nname", @"rum_metrics"])
        [metrics addMetricCount:name fieldName:@"n"];
    for (id bad in @[@NO, @(NAN), @(INFINITY), @"42", NSNull.null, @(UINT64_MAX)])
        [metrics addMetric:@"business" tags:nil fields:@{@"bad":bad}];
    [metrics addMetric:@"business" tags:nil fields:@{}];
    [metrics addMetricCount:@"business" fieldName:@""];
    [metrics addMetric:@"business" tags:nil fields:@{@"n":@1} timestamp:0];
    [metrics addMetric:@"business" tags:nil fields:@{@"n":@1} timestamp:-1];
    [metrics addMetricCount:@"business" fieldName:@"n" tags:@{@"x":@"bad\nvalue"}];
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testMetricsConcurrentAndSerialCounts {
    [self startMetricTestSDK];
    FTMetrics *metrics = [FTMetrics sharedInstance];
    for (NSUInteger mode = 0; mode < 3; mode++) {
        metrics.writer = [[FTFixedClockMetricWriter alloc] initWithWriter:[FTTrackDataManager sharedInstance].dataWriterWorker];
        void (^add)(size_t) = ^(size_t index) {
            if (mode == 2 && index == 1) [metrics addMetric:@"business" tags:nil fields:@{@"n":@1}];
            else [metrics addMetricCount:@"business" fieldName:@"n"];
        };
        if (mode == 0) for (NSUInteger i = 0; i < 3; i++) add(i);
        else dispatch_apply(3, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), add);
        NSArray<FTRecordModel *> *rows = [self metricTestRecords];
        XCTAssertEqual(rows.count, 3u);
        NSMutableSet *times = [NSMutableSet set];
        for (FTRecordModel *row in rows) {
            XCTAssertEqualObjects(row.data, ([NSString stringWithFormat:@"business n=1i %lld", row.tm]));
            [times addObject:@(row.tm)];
        }
        XCTAssertEqualObjects(times, ([NSSet setWithArray:@[@1797811200000000000LL, @1797811200000000001LL, @1797811200000000002LL]]));
        [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    }
}

- (void)testMetricsLateRUMAndLinkOverrides {
    [self startMetricTestSDK];
    FTMetricsConfig *config = [FTMetricsConfig new];
    config.rumLinkKeys = @[@"app_id", @"app_id", @"device_uuid", @"", @"unsupported"];
    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    config.rumLinkKeys = @[];
    FTMetrics *metrics = [FTMetrics sharedInstance];
    NSDictionary *spoof = @{@"device_uuid":@"spoof", @"userid":@"spoof", @"app_id":@"spoof"};
    [metrics addMetricCount:@"business" fieldName:@"n" tags:spoof];
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"real"];
    XCTAssertEqual(rum.rumMetrics, 0u);
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:rum];
    [metrics addMetricCount:@"business" fieldName:@"n" tags:spoof];
    [metrics addMetricCount:@"business" fieldName:@"n" tags:nil rumLinkKeys:@[]];
    [metrics addMetricCount:@"business" fieldName:@"n" tags:nil rumLinkKeys:@[@"app_id"]];
    [metrics addMetric:@"business" tags:spoof fields:@{@"n":@1} timestamp:1234];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 5u);
    if (rows.count != 5) return;
    NSString *device = [[FTPresetProperty sharedInstance] metricTagsIncludingDevice:YES user:YES][@"device_uuid"];
    XCTAssertEqualObjects(rows[0].data, ([NSString stringWithFormat:@"business n=1i %lld", rows[0].tm]));
    XCTAssertEqualObjects(rows[1].data, ([NSString stringWithFormat:@"business,app_id=real,device_uuid=%@ n=1i %lld", device, rows[1].tm]));
    XCTAssertEqualObjects(rows[2].data, ([NSString stringWithFormat:@"business n=1i %lld", rows[2].tm]));
    XCTAssertEqualObjects(rows[3].data, ([NSString stringWithFormat:@"business,app_id=real n=1i %lld", rows[3].tm]));
    XCTAssertEqualObjects(rows[4].data, @"business,app_id=real n=1i 1234");
}

- (void)testModifierRedactionAndReentry {
    [self startMetricTestSDK];
    [[FTPresetProperty sharedInstance] setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *name, NSDictionary *values) {
        [[FTMetrics sharedInstance] addMetricCount:@"recursive" fieldName:@"n"];
        return @{@"secret":NSNull.null, @"total":@5};
    }];
    [[FTMetrics sharedInstance] addMetric:@"business" tags:@{@"secret":@"redact"} fields:@{@"total":@10} timestamp:123];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    XCTAssertEqualObjects(rows.firstObject.data, @"business total=5i 123");
}

- (void)testFixedClockAndRestart {
    [self startMetricTestSDK];
    FTSDKMetricPointWriter *writer = FTMetrics.sharedInstance.writer;
    for (int i = 0; i < 3; ++i) {
        XCTAssertEqual([writer automaticTimeForClock:1797811200000000000LL], 1797811200000000000LL + i);
    }
    [FTSDKAgent shutDown];
    [self startMetricTestSDK];
    XCTAssertNotEqual(writer, FTMetrics.sharedInstance.writer);
    [writer afterPendingWrites:^{ XCTFail(@"A retired writer must ignore queued work"); }];
    [writer writeRumFields:@{@"crash":@1} tags:@{@"app_id":@"old"} time:99];
    [writer syncProcess];
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testManualFlushSeesPendingWritesAndRestartPreservesOriginalLine {
    [self startMetricTestSDK];
    FTMetricFlushProbe *probe = [[FTMetricFlushProbe alloc] initWithSyncPageSize:10 syncSleepTime:0];
    [[FTTrackDataManager sharedInstance] setValue:probe forKey:@"dataUploadWorker"];
    [FTMetrics.sharedInstance addMetric:@"business" tags:@{@"from":@"first"} fields:@{@"n":@2} timestamp:88];
    [[FTSDKAgent sharedInstance] flushSyncData];
    [FTMetrics.sharedInstance addMetric:@"business" tags:nil fields:@{@"n":@3} timestamp:89];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(probe.delayedCalls, 0u);
    XCTAssertEqual(probe.rowsAtFlush.count, 1u);
    XCTAssertEqualObjects(probe.rowsAtFlush.firstObject.data, @"business,from=first n=2i 88");
    XCTAssertEqual(rows.count, 2u);
    [FTSDKAgent shutDown];
    [self startMetricTestSDK];
    NSArray<FTRecordModel *> *restored = [self metricTestRecords];
    XCTAssertEqual(restored.count, 2u);
    XCTAssertEqualObjects(restored.firstObject.data, @"business,from=first n=2i 88");
    XCTAssertEqualObjects(restored.lastObject.data, @"business n=3i 89");
}

- (void)testMetricUploadRetryAndRemoval {
    [self startMetricTestSDK];
    [[FTMetrics sharedInstance] addMetric:@"business" tags:nil fields:@{@"n":@1} timestamp:1234];
    XCTAssertEqual([self metricTestRecords].count, 1u);
    FTMetricTestUploader *uploader = [[FTMetricTestUploader alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTMetricTestClient *client = [[FTMetricTestClient alloc] initWithTimeoutIntervalForRequest:1];
    client.requests = [NSMutableArray array];
    uploader.httpClient = client;
    XCTAssertFalse([uploader privateUpload]);
    XCTAssertEqual(client.requests.count, 2u);
    XCTAssertEqual(uploader.delay, 0.5);
    XCTAssertEqualObjects(client.requests.firstObject, [@"business n=1i 1234" dataUsingEncoding:NSUTF8StringEncoding]);
    XCTAssertEqualObjects(client.requests.firstObject, client.requests.lastObject);
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

#if TARGET_OS_IOS || TARGET_OS_TV
- (void)testLaunchCallbackWithoutGroupsAndWithRejectedActions {
    for (NSNumber *group in @[@0, @(FTRumMetricActive)]) {
        [self startMetricTestSDK];
        FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"A"];
        rum.sessionSamplingRate = 0;
        rum.sessionOnErrorSamplingRate = 0;
        rum.rumMetrics = group.unsignedIntegerValue;
        rum.enableTraceUserAction = YES;
        FTMetricLaunchHandler *handler = [FTMetricLaunchHandler new];
        rum.actionTrackingHandler = handler;
        [[FTSDKAgent sharedInstance] startRumWithConfigOptions:rum];
        [[FTSDKAgent sharedInstance] syncProcess];
        [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
        handler.calls = 0;
        id<FTAppLaunchDataDelegate> tracker = (id)[FTAutoTrackHandler sharedInstance];
        NSDate *when = [NSDate dateWithTimeIntervalSince1970:1797811200];
        [tracker ftAppHotStart:when duration:@333];
        handler.reject = YES;
        [tracker ftAppColdStart:[when dateByAddingTimeInterval:1] duration:@222 isPreWarming:NO fields:@{}];
        XCTAssertEqual(handler.calls, 2u);
        NSArray<FTRecordModel *> *points = [self metricTestRecords];
        XCTAssertEqual(points.count, group.boolValue ? 1u : 0u);
        if (group.boolValue) XCTAssertTrue([points.firstObject.data hasSuffix:@" launch=1i 1797811200000000000"]);
        XCTAssertEqual([[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM], 0);
        [FTSDKAgent shutDown];
    }
}

#endif

- (void)testAutomaticAndCustomPointsHaveIndependentTotals {
    [self startMetricTestSDK];
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"A"];
    rum.sessionSamplingRate = 0;
    rum.sessionOnErrorSamplingRate = 0;
    rum.enableTraceUserAction = YES;
    rum.rumMetrics = FTRumMetricActive | FTRumMetricStability;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:rum];
    [[FTSDKAgent sharedInstance] bindUserWithUserID:@"U1"];
    [[FTSDKAgent sharedInstance] syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    NSDate *when = [NSDate dateWithTimeIntervalSince1970:1797811200];
    id<FTAppLaunchDataDelegate> tracker = (id)[FTAutoTrackHandler sharedInstance];
    [tracker ftAppColdStart:when duration:@320 isPreWarming:NO fields:@{}];
#if TARGET_OS_OSX
    [tracker ftAppColdStart:[when dateByAddingTimeInterval:10] duration:@850 isPreWarming:NO fields:@{}];
#else
    [tracker ftAppHotStart:[when dateByAddingTimeInterval:10] duration:@850];
#endif
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    XCTAssertNotNil(deps.incidentMetric);
    if (!deps.incidentMetric) return;
    NSDictionary *tags = deps.fatalErrorContext.metricTags;
    deps.incidentMetric(@{@"crash":@1}, tags, 1797811260000000000LL);
    deps.incidentMetric(@{@"anr":@1}, tags, 1797811270000000000LL);
    FTMetrics *metrics = FTMetrics.sharedInstance;
    [metrics addMetric:@"business" tags:@{@"action_type":@"login", @"result":@"success"}
                fields:@{@"event_count":@1, @"duration_ms":@320} timestamp:1797811350000000000LL];
    [metrics addMetric:@"business" tags:@{@"action_type":@"login", @"result":@"failure"}
                fields:@{@"event_count":@1, @"duration_ms":@850} timestamp:1797811360000000000LL];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 6u);
    if (rows.count != 6) return;
    NSString *device = [[FTPresetProperty sharedInstance] metricTagsIncludingDevice:YES user:NO][@"device_uuid"];
    XCTAssertTrue(device.length > 0);
    for (NSUInteger i = 0; i < 2; i++) {
        XCTAssertTrue([rows[i].data containsString:@",userid=U1"]);
        XCTAssertTrue(([rows[i].data containsString:[NSString stringWithFormat:@",device_uuid=%@", device]]));
        XCTAssertTrue([rows[i].data containsString:@" launch=1i "]);
    }
    XCTAssertTrue([rows[2].data hasSuffix:@" crash=1i 1797811260000000000"]);
    XCTAssertTrue([rows[3].data hasSuffix:@" anr=1i 1797811270000000000"]);
    XCTAssertEqualObjects(rows[4].data, @"business,action_type=login,result=success duration_ms=320i,event_count=1i 1797811350000000000");
    XCTAssertEqualObjects(rows[5].data, @"business,action_type=login,result=failure duration_ms=850i,event_count=1i 1797811360000000000");
}

- (void)testAutomaticMetricsHonorDisabledCollectorsAndLoadingSwitch {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricVital | FTRumMetricActive;
    config.enableTraceUserAction = NO;
    config.enableTraceUserView = YES;
    config.enableTraceUserViewLoadingTime = NO;
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    XCTAssertNil(deps.launchMetric);
    XCTAssertNil(deps.incidentMetric);
    XCTAssertNotNil(deps.viewMetric);
    if (deps.viewMetric) deps.viewMetric(@{@"loading_time":@320000000}, 1797811200000000000LL);
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testSingleGroupAndRuntimeSamplingChanges {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricVital;
    config.enableTraceUserAction = YES;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    NSArray *rates = @[@[@100, @0], @[@0, @0], @[@0, @100], @[@10, @0], @[@100, @0]];
    for (NSUInteger i = 0; i < rates.count; i++) {
        [manager updateSampleRate:[rates[i][0] floatValue] sessionOnErrorSampleRate:[rates[i][1] floatValue]];
        [manager syncProcess];
        NSDate *time = [NSDate dateWithTimeIntervalSince1970:1797811200 + i];
        [manager addLaunch:@"cold" type:FT_LAUNCH_COLD launchTime:time duration:@(1000 + i) property:nil];
        int64_t ns = (1797811200LL + i) * NSEC_PER_SEC;
        NSUInteger hits = 0;
        for (FTRecordModel *row in [self metricTestRecords]) {
            if (row.tm != ns) continue;
            hits++;
            XCTAssertTrue(([row.data hasSuffix:[NSString stringWithFormat:@" launch_cold=%lui %lld", (unsigned long)(1000+i), ns]]));
            XCTAssertFalse([row.data containsString:@"device_uuid="]);
        }
        XCTAssertEqual(hits, 1u);
    }
}

- (void)testMetricsZeroSamplingLaunchAndView {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    config.rumMetrics = FTRumMetricActive | FTRumMetricVital;
    config.enableTraceUserView = YES;
    config.enableTraceUserAction = YES;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    config.rumMetrics = 0;
    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[FTSDKAgent sharedInstance] syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [[FTSDKAgent sharedInstance] bindUserWithUserID:@"U1"];
    NSDate *start = [NSDate dateWithTimeIntervalSince1970:1797811200];
    [manager addLaunch:@"cold" type:FT_LAUNCH_COLD launchTime:start duration:@123456789 property:nil];
    [[FTSDKAgent sharedInstance] unbindUser];
    [manager addLaunch:@"warm" type:FT_LAUNCH_WARM launchTime:[start dateByAddingTimeInterval:1] duration:@333 property:nil];
#if TARGET_OS_IOS || TARGET_OS_TV
    [manager addLaunch:@"hot" type:FT_LAUNCH_HOT launchTime:[start dateByAddingTimeInterval:2] duration:@222 property:nil];
#endif
    [manager onCreateView:@"page" loadTime:@456789];
    [manager startViewWithViewID:@"V" viewName:@"page" property:nil];
    [manager updateViewLoadingTime:@999];
    [manager updateViewLoadingTime:@111];
    [manager stopViewWithViewID:@"V" property:nil];
    [manager stopViewWithViewID:@"V" property:nil];
    [manager onCreateView:@"reload" loadTime:@0];
    [manager startViewWithViewID:@"W" viewName:@"reload" property:nil];
    [manager updateViewLoadingTime:@(-1)];
    [manager stopView];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual([[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM], 0);
    XCTAssertEqual([[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 0);
    NSMutableArray *values = [NSMutableArray array];
    for (FTRecordModel *row in rows) {
        NSArray *parts = [row.data componentsSeparatedByString:@" "];
        XCTAssertTrue([[parts.firstObject componentsSeparatedByString:@","] containsObject:
                       [@"platform=" stringByAppendingString:expectedPlatform]]);
        XCTAssertTrue([parts.firstObject containsString:@"app_id=A"]);
        [values addObject:parts[1]];
        XCTAssertEqual([row.data containsString:@"userid=U1"], row.tm == 1797811200000000000LL && [parts[1] isEqual:@"launch=1i"]);
        if (![parts[1] isEqual:@"launch=1i"]) XCTAssertFalse([row.data containsString:@"device_uuid="]);
    }
    NSMutableArray *expected = [@[@"launch=1i", @"launch_cold=123456789i", @"launch=1i"] mutableCopy];
#if TARGET_OS_IOS || TARGET_OS_TV
    [expected addObjectsFromArray:@[@"launch=1i", @"launch_hot=222i"]];
#endif
    [expected addObject:@"loading_time=456789i"];
    XCTAssertEqualObjects(values, expected);
}

- (void)testUnsampledCrashReportKeepsHistoricalTimestampAndPlatform {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"current"];
    config.rumMetrics = FTRumMetricStability;
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
    __block NSUInteger submissions = 0;
    parser.incidentMetric = ^(NSDictionary *fields, NSDictionary *tags, int64_t time) {
        submissions++;
        deps.incidentMetric(fields, tags, time);
    };
    FTFatalErrorContextModel *saved = [[FTFatalErrorContextModel alloc] initWithAppState:@"startup"
        lastSessionState:nil lastViewContext:nil dynamicContext:nil globalAttributes:@{} errorMonitorInfo:@{}];
    saved.metricTags = @{@"app_id":@"previous", @"version":@"1.0"};
    NSDictionary *report = @{
        FTCrashField_Report:@{FTCrashField_Version:@3, FTCrashField_Timestamp:@"2024-01-01T00:00:00.000000Z"},
        FTCrashField_System:@{FTCrashField_CPUArch:@"arm64"},
        FTCrashField_Crash:@{FTCrashField_Threads:@[], FTCrashField_Error:@{}},
        FTCrashField_User:saved.toDictionary,
    };
    FTCrashReportDictionary *input = [FTCrashReportDictionary reportWithValue:report];
    [parser filterReports:@[input, input] onCompletion:^(NSArray *reports, NSError *error) {
        XCTAssertNil(error);
        XCTAssertEqual(reports.count, 0u);
    }];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    XCTAssertEqual(submissions, 1u);
    NSString *line = [NSString stringWithFormat:@"rum_metrics,app_id=previous,platform=%@,version=1.0 crash=1i 1704067200000000000", expectedPlatform];
    XCTAssertEqualObjects(rows.firstObject.data, line);

    // Different reports can have the same formatted time. A repeated ID counts only once.
    NSMutableArray *batch = [NSMutableArray array];
    for (NSString *identifier in @[@"one", @"two", @"one"]) {
        NSMutableDictionary *copy = [report mutableCopy];
        copy[FTCrashField_Report] = @{FTCrashField_Version:@3, FTCrashField_ID:identifier,
                                      FTCrashField_Timestamp:@"2024-01-01T00:00:01.000000Z"};
        [batch addObject:[FTCrashReportDictionary reportWithValue:copy]];
    }
    [parser filterReports:batch onCompletion:nil];
    XCTAssertEqual(submissions, 3u);
    NSArray<FTRecordModel *> *allRows = [self metricTestRecords];
    XCTAssertEqual(allRows.count, 3u);
    NSString *second = [NSString stringWithFormat:@"rum_metrics,app_id=previous,platform=%@,version=1.0 crash=1i 1704067201000000000", expectedPlatform];
    for (NSUInteger index = 1; index < allRows.count; index++) {
        XCTAssertEqualObjects(allRows[index].data, second);
    }
    [parser filterReports:batch onCompletion:^(NSArray *reports, NSError *error) {
        parser.incidentMetric = nil;
    }];
    XCTAssertEqual(submissions, 3u);
}

- (void)testUnsampledANRRecoveryConsumesSnapshotOnceAfterRestart {
    [self startMetricTestSDK];
    FTSDKMetricPointWriter *writer = FTMetrics.sharedInstance.writer;
    FTRUMDependencies *deps = [FTRUMDependencies new];
    deps.writer = [FTTrackDataManager sharedInstance].dataWriterWorker;
    deps.collectANRIssues = YES;
    deps.fatalErrorContext = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    deps.fatalErrorContext.metricFreezeThresholdNs = 250000000;
    deps.fatalErrorContext.metricTags = @{@"app_id":@"original", @"version":@"1.0"};
    deps.incidentMetric = ^(NSDictionary *fields, NSDictionary *tags, int64_t time) {
        [writer writeRumFields:fields tags:tags time:time];
    };
    __block NSUInteger calls = 0;
    deps.issueDataProvider = ^NSDictionary *(FTIssueInfo *issue) {
        XCTAssertTrue(issue.isHistorical);
        XCTAssertEqual(issue.category, FTIssueCategoryANR);
        XCTAssertEqual(issue.occurredAtNanoseconds, 1797811200000000001LL);
        calls++;
        return nil;
    };
    FTLongTaskActiveEvent *event = [[FTLongTaskActiveEvent alloc] initWithStartTimeNs:1797811200000000001LL
        freezeDurationMs:250 appState:@"run"];
    event.effectiveDurationNs = 6000000000LL;
    event.lastObservedTimeNs = 1797811206000000001LL;
    [event updateErrorContext:deps.fatalErrorContext.currentContextModel];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    FTLongTaskANRDataStore *live = [FTLongTaskANRDataStore new];
    live.dataStorePath = path;
    [live writeANRData:event.anrData];
    dispatch_sync(live.queue, ^{});
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:path]);
    deps.fatalErrorContext.metricTags = @{@"app_id":@"new"};
    FTANRProcessor *processor = [[FTANRProcessor alloc] initWithDependencies:deps
        backtraceReporting:FTCrash.shared.backtraceReporting ignoreBackgroundLongTaskAndANR:YES];
    processor.dataStore.dataStorePath = path;
    [processor reportPreviousANRIfFound];
    dispatch_sync(processor.dataStore.queue, ^{});
    XCTAssertEqual(calls, 1u);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:path]);
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    NSString *line = [NSString stringWithFormat:@"rum_metrics,app_id=original,platform=%@,version=1.0 anr=1i,long_task=1i 1797811200000000001", expectedPlatform];
    XCTAssertEqualObjects(rows.firstObject.data, line);
    [[FTTrackerEventDBTool sharedManager] deleteDatasWithType:FT_DATA_TYPE_METRIC];
    FTANRProcessor *restart = [[FTANRProcessor alloc] initWithDependencies:deps
        backtraceReporting:FTCrash.shared.backtraceReporting ignoreBackgroundLongTaskAndANR:YES];
    restart.dataStore.dataStorePath = path;
    [restart reportPreviousANRIfFound];
    dispatch_sync(restart.dataStore.queue, ^{});
    XCTAssertEqual(calls, 1u);
    // Re-parsing a retained object can enrich details but cannot consume a source file again.
    XCTAssertEqual([restart reportANRData:event.anrData], 0LL);
    XCTAssertEqual(calls, 2u);
    XCTAssertEqual([self metricTestRecords].count, 0u);
    XCTAssertEqual([[FTTrackerEventDBTool sharedManager] getDatasCount], 0);
    [processor.dataStore shutDown];
}

#if TARGET_OS_OSX
- (void)testAppKitFirstKeyDurationUsesOriginalTimeOnceWithoutFPS {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    config.rumMetrics = FTRumMetricVital;
    config.enableTraceUserView = YES;
    config.enableTraceUserViewLoadingTime = YES;
    config.deviceMetricsMonitorType = FTDeviceMetricsMonitorAll;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    XCTAssertNil(deps.monitor.displayMonitor);
    XCTAssertNotNil([FTAutoTrackHandler sharedInstance].windowLoadingMetric);
    FTMetricTestWindow *window = [[FTMetricTestWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 120)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
    XCTAssertNotNil(window.datakit_viewLoadStartTime);
    NSDate *firstKey = [NSDate dateWithTimeIntervalSince1970:1797811200];
    window.datakit_viewLoadStartTime = [firstKey dateByAddingTimeInterval:-2.5];
    window.fixedFirstKey = firstKey;
    [window becomeKeyWindow];
    [window resignKeyWindow];
    window.fixedFirstKey = [firstKey dateByAddingTimeInterval:10];
    [window becomeKeyWindow];
    [window resignKeyWindow];
    XCTAssertEqualObjects(window.datakit_loadDuration, @2500000000LL);
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 160, 120)
                                              styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
    panel.becomesKeyOnlyIfNeeded = YES;
    panel.datakit_viewLoadStartTime = [firstKey dateByAddingTimeInterval:-1];
    [panel datakit_recordFirstKeyAtDate:firstKey];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    XCTAssertTrue([rows.firstObject.data containsString:@",platform=macos"]);
    XCTAssertTrue([rows.firstObject.data hasSuffix:@" loading_time=2500000000i 1797811200000000000"]);
    [FTSDKAgent shutDown];
    XCTAssertNil([FTAutoTrackHandler sharedInstance].windowLoadingMetric);
}
#else
- (void)testViewFPSUsesOneCompletedWindow {
    FTRUMDependencies *deps = [FTRUMDependencies new];
    deps.appId = @"A";
    deps.sampleRate = 0;
    NSMutableArray *points = [NSMutableArray array];
    deps.viewMetric = ^(NSDictionary *fields, int64_t time) { [points addObject:fields]; };
    FTRUMManager *manager = [[FTRUMManager alloc] initWithRumDependencies:deps];
    [manager startViewWithViewID:@"view" viewName:@"page" property:nil];
    [manager syncProcess];
    FTMetricTestDisplay *display = [FTMetricTestDisplay new];
    display.refreshDisplay = [FTMonitorValue new];
    [display.refreshDisplay addSample:42.0];
    [display.refreshDisplay addSample:59.0];
    [manager setValue:display forKey:@"metricDisplay"];
    [manager stopViewWithViewID:@"other" property:nil];
    [manager stopViewWithViewID:@"view" property:nil];
    [manager stopViewWithViewID:@"view" property:nil];
    [manager syncProcess];
    XCTAssertEqualObjects(points, (@[@{@"fps_avg":@50.5, @"fps_mini":@42.0}]));
    [manager shutDown];
}
#endif
@end
