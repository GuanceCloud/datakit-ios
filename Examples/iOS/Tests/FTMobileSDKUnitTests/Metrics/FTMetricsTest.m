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
#import "ZY_FMDatabaseQueue.h"
#import "ZY_FMDatabase.h"
#import "FTDBDataCachePolicy.h"
#import "FTDiagnosticsBridge.h"
#import "FTMonitorItem.h"
#import <sqlite3.h>
#import "FTTrackerEventDBTool.h"
#import "FTTrackDataManager.h"
#import "FTRecordModel.h"
#import "FTInternalConstants.h"
#import "FTLogger.h"
#import "FTDataFilterManager.h"
#import "FTNetworkInfoManager.h"
#import "FTExtensionDataManager.h"
#import "FTPresetProperty.h"
#import "FTRUMManager.h"
#import "FTRUMContext.h"
#import "FTRUMDependencies.h"
#import "FTANRProcessor.h"
#import "FTCrash.h"
#import "FTCrashReport.h"
#import "FTCrashReportStore.h"
#import "FTNetworkConnectivity.h"
#import "FTCrashReportFields.h"
#import "FTCrashReportWrapper.h"
#import "FTDataWriterWorker.h"
#import "FTMonitorValue.h"
#import "FTDisplayRateMonitor.h"
#import "FTResourceContentModel.h"
#import "FTReadWriteHelper.h"
#import "FTRUMMonitor.h"
#import "FTHTTPClient.h"
#import "FTDataUploadWorker.h"
#import "FTAutoTrackHandler.h"
#import "FTAppLaunchTracker.h"
#import "FTAppLifeCycle.h"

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

@interface FTCrash (MetricRecoveryTest)
- (void)sendCrashReport;
@end

@interface FTSDKAgent (MetricLoggerTest)
- (void)remoteConfigurationDidChange;
@end

@interface FTMetricCrashWriter : NSObject <FTRUMDataWriteProtocol>
@property (nonatomic, strong) NSMutableArray<FTRUMWriteData *> *records;
@end
@implementation FTMetricCrashWriter
- (BOOL)writeRUMData:(FTRUMWriteData *)data {
    [self.records addObject:data];
    return YES;
}
@end

@interface FTMetricReportStore : FTCrashReportStore
@property (nonatomic, copy) NSArray *pending;
@property (nonatomic, copy) dispatch_block_t didRead;
@property (nonatomic, copy) dispatch_block_t didDelete;
@end
@implementation FTMetricReportStore
- (NSArray *)allReports {
    NSArray *reports = self.pending;
    if (self.didRead) self.didRead();
    return reports;
}
- (void)deleteAllReports {
    self.pending = @[];
    self.didDelete();
}
@end

@interface FTTrackerEventDBTool (MetricsTest)
- (void)shutDown;
@end

@interface FTDBDataCachePolicy (MetricsTest)
- (NSArray *)drainLogCacheThrough:(uint64_t)sequence;
@end

@interface FTMetricDelayedLogPolicy : FTDBDataCachePolicy
@property (nonatomic, copy) dispatch_block_t beforeDrain;
@end
@implementation FTMetricDelayedLogPolicy
- (NSArray *)drainLogCacheThrough:(uint64_t)sequence {
    dispatch_block_t beforeDrain = self.beforeDrain;
    self.beforeDrain = nil;
    if (beforeDrain) beforeDrain();
    return [super drainLogCacheThrough:sequence];
}
@end

static int FTRejectTransactionEnd(void *context, int action, const char *operation, const char *column,
                                  const char *database, const char *trigger) {
    if (action == SQLITE_TRANSACTION && operation && strcmp(operation, "BEGIN") != 0) return SQLITE_DENY;
    return SQLITE_OK;
}

static void FTCountAttemptedEvictions(void *context, int operation, const char *schema, const char *table, sqlite3_int64 rowID) {
    if (operation == SQLITE_DELETE && !strcmp(table, "trace_event")) (*(NSUInteger *)context)++;
}

static int FTCountChannelScans(unsigned event, void *context, void *statement, void *sql) {
    if (event == SQLITE_TRACE_STMT && sql && strcasestr(sql, "count(")) {
        (*(NSUInteger *)context)++;
    }
    return 0;
}

@interface FTDataWriterWorker (MetricsRecoveryTest)
- (void)checkLastProcessErrorSampled;
- (void)checkRUMSessionOnErrorDatasWithExpireTime:(long long)expireTime;
@end

@interface FTDataUploadWorker (MetricsTest)
- (BOOL)privateUpload;
- (void)performSynchronouslyOnNetworkQueue:(dispatch_block_t)block;
@end

@interface FTMetricTestClient : FTHTTPClient
@property (nonatomic, strong) NSMutableArray<NSData *> *requests;
@property (nonatomic, copy) NSDictionary *remoteFilters;
@property (nonatomic, copy) dispatch_block_t beforeSuccess;
@property (nonatomic) BOOL rejectMetrics;
@property (nonatomic) NSUInteger metricAttempts;
@end
@implementation FTMetricTestClient
- (void)sendRequest:(id<FTRequestProtocol>)request
         completion:(void (^)(NSHTTPURLResponse *, NSData *, NSError *))completion {
    if (self.remoteFilters && [request.path isEqualToString:@"/v1/datakit/pull"]) {
        NSData *body = [NSJSONSerialization dataWithJSONObject:@{@"filters":self.remoteFilters} options:0 error:nil];
        completion([[NSHTTPURLResponse alloc] initWithURL:request.absoluteURL statusCode:200 HTTPVersion:nil headerFields:nil], body, nil);
        return;
    }
    NSMutableURLRequest *wire = [request adaptedRequest:[NSMutableURLRequest requestWithURL:request.absoluteURL]];
    [self.requests addObject:wire.HTTPBody];
    NSInteger status = !self.beforeSuccess && self.requests.count == 1 ? 429 : 200;
    BOOL metric = [wire.URL.path hasSuffix:@"/metric"];
    if (metric) self.metricAttempts++;
    if (self.rejectMetrics) status = metric ? 429 : 200;
    if (self.beforeSuccess) self.beforeSuccess();
    completion([[NSHTTPURLResponse alloc] initWithURL:wire.URL statusCode:status HTTPVersion:nil headerFields:nil], nil, nil);
}
@end

@interface FTMetricTestUploader : FTDataUploadWorker
@property (nonatomic) NSTimeInterval delay;
@end
@implementation FTMetricTestUploader
- (void)waitBeforeRetry:(NSTimeInterval)delay {
    self.delay = delay;
}
@end

// Observe only the scheduling boundary. The retry test exercises the real batch worker.
@interface FTMetricFlushProbe : FTDataUploadWorker
@property (nonatomic, copy) NSArray<FTRecordModel *> *rowsAtFlush;
@property (nonatomic, assign) NSUInteger delayedCalls;
@property (nonatomic, assign) NSUInteger immediateCalls;
@end
@implementation FTMetricFlushProbe
- (void)flushWithSleep:(BOOL)delayed {
    if (delayed) self.delayedCalls++;
    else {
        self.immediateCalls++;
        self.rowsAtFlush = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_METRIC];
    }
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
@interface FTDisplayRateMonitor (MetricTests)
- (void)displayLink:(id)link;
@end
@interface FTMetricTestFrame : NSObject
@property (nonatomic) CFTimeInterval timestamp;
@end
@implementation FTMetricTestFrame
@end

// Feed exact frame intervals through the real display callback and observe both outputs.
@interface FTMetricFPSRecorder : NSObject <FTRUMDataWriteProtocol>
@property (nonatomic, strong) FTDisplayRateMonitor *display;
@property (nonatomic, strong) FTMetricTestFrame *frame;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *points;
@property (nonatomic, strong) FTRUMWriteData *lastView;
@property (nonatomic, strong) FTFatalErrorContext *fatalContext;
@property (nonatomic, strong) NSMutableArray<FTRUMWriteData *> *recovered;
@property (nonatomic) BOOL caching;
@end

@implementation FTMetricFPSRecorder
- (FTRUMManager *)managerWithRate:(float)rate errorRate:(float)errorRate metrics:(BOOL)metrics {
    FTRUMDependencies *deps = [FTRUMDependencies new];
    deps.appId = @"A";
    deps.sampleRate = rate;
    deps.sessionOnErrorSampleRate = errorRate;
    deps.writer = self;
    deps.fatalErrorContext = self.fatalContext;
    self.points = [NSMutableArray array];
    if (metrics) {
        deps.viewMetric = ^(NSDictionary *fields, int64_t time, NSDictionary *tags) { [self.points addObject:fields]; };
    }
    deps.monitor = [[FTRUMMonitor alloc] initWithMonitorType:DeviceMetricsMonitorFps frequency:0];
    self.display = [FTDisplayRateMonitor new];
    deps.monitor.displayMonitor = self.display;
    [self.display stop];
    self.frame = [FTMetricTestFrame new];
    self.frame.timestamp = 1;
    [self.display displayLink:self.frame];
    return [[FTRUMManager alloc] initWithRumDependencies:deps];
}
- (BOOL)writeRUMData:(FTRUMWriteData *)data {
    [self.recovered addObject:data];
    if ([data.source isEqualToString:@"view"]) self.lastView = data;
    return YES;
}
- (void)isCacheWriter:(BOOL)cache { self.caching = cache; }
- (void)sendFPS:(double)fps {
    self.frame.timestamp += 1.0 / fps;
    [self.display displayLink:self.frame];
}
- (NSArray<FTReadWriteHelper<FTMonitorValue *> *> *)subscribers {
    return [[self.display valueForKey:@"dataPublisher"] allObjects];
}
- (NSInteger)sampleCount {
    NSInteger total = 0;
    for (FTReadWriteHelper<FTMonitorValue *> *helper in self.subscribers) {
        total += helper.currentValue.sampleValueCount;
    }
    return total;
}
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

// Bind between dependency construction and publication without racing two threads.
@interface FTMetricBindingObserver : NSObject
@end
@implementation FTMetricBindingObserver
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if ([change[NSKeyValueChangeNotificationIsPriorKey] boolValue]) {
        [FTSDKAgent.sharedInstance bindUserWithUserID:@"at-install"];
    }
}
@end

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

- (void)startSDKBeforeSeedingHistoricalCache {
    [self startMetricTestSDK];
    // Synthetic timestamps predate any saved error. Finish startup recovery before inserting fixtures.
    [FTTrackDataManager.sharedInstance.dataWriterWorker checkRUMSessionOnErrorDatasExpired];
}

- (NSArray<FTRecordModel *> *)metricTestRecords {
    [[FTSDKAgent sharedInstance] syncProcess];
    return [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_METRIC];
}

- (void)testMetricCountPreservesExplicitEventTime {
    [self startSDKBeforeSeedingHistoricalCache];
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:[[FTRumConfig alloc] initWithAppid:@"A"]];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    int64_t time = 1797811350000000123LL;
    [metrics addMetricCount:@"business" fieldName:@"share" timestamp:time];
    [metrics addMetricCount:@"business" fieldName:@"share" tags:@{@"result":@"ok"} timestamp:time];
    [metrics addMetricCount:@"business" fieldName:@"share" tags:nil timestamp:time
                rumLinkKeys:@[@"app_id", @"device_uuid"]];
    [metrics addMetricCount:@"business" fieldName:@"share" timestamp:0];
    [metrics addMetricCount:@"business" fieldName:@"share" tags:nil timestamp:-1];
    [metrics addMetricCount:@"business" fieldName:@"" timestamp:time];

    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqualObjects([rows valueForKey:@"tm"], (@[@(time), @(time), @(time)]));
    FTRequest *request = [FTRequest createRequestWithEvents:rows type:FT_DATA_TYPE_METRIC];
    NSURLRequest *wire = [request adaptedRequest:[NSMutableURLRequest requestWithURL:request.absoluteURL]];
    NSString *expected = @"business share=1i 1797811350000000123\n"
                         @"business,result=ok share=1i 1797811350000000123\n"
                         @"business,app_id=A share=1i 1797811350000000123";
    XCTAssertEqualObjects([[NSString alloc] initWithData:wire.HTTPBody encoding:NSUTF8StringEncoding], expected);
}

- (void)testMetricDataFilterUsesFinalPointBeforeStorage {
    FTSDKConfig *config = [FTSDKConfig new];
    config.autoSync = NO;
    config.dataFilters = @{@"MeTrIc":@[
        @"{ measurement in ['cpu', 'memory'] }",
        @"{ measurement in ['network'] and env in ['test'] }",
        @"{ usage in [80] }",
        @"{ app_id = 'linked' and env = 'final' and usage = 81.5 }"
    ]};
    config.dataModifier = ^id(NSString *key, id value) {
        return [key isEqual:@"env"] && [value isEqual:@"raw"] ? @"final" : value;
    };
    config.lineDataModifier = ^NSDictionary *(NSString *name, NSDictionary *values) {
        return [name isEqual:@"modified"] ? @{@"usage":@81.5} : nil;
    };
    [FTSDKAgent startWithConfigOptions:config];
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:[[FTRumConfig alloc] initWithAppid:@"linked"]];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    [metrics addMetric:@"cpu" tags:nil fields:@{@"usage":@1} timestamp:1];
    [metrics addMetric:@"network" tags:@{@"env":@"prod"} fields:@{@"usage":@79} timestamp:2];
    [metrics addMetric:@"network" tags:@{@"env":@"test"} fields:@{@"usage":@79} timestamp:3];
    [metrics addMetric:@"disk" tags:nil fields:@{@"usage":@80} timestamp:4];
    [metrics addMetric:@"modified" tags:@{@"env":@"raw"} fields:@{@"usage":@1} timestamp:5 rumLinkKeys:@[@"app_id"]];
    [metrics addMetric:@"modified" tags:@{@"env":@"raw"} fields:@{@"usage":@80} timestamp:6 rumLinkKeys:@[]];
    [metrics.writer writeRumFields:@{@"usage":@80} tags:@{@"app_id":@"linked", @"platform":expectedPlatform} time:7];
    NSArray *lines = [[self metricTestRecords] valueForKey:@"data"];
    XCTAssertEqualObjects(lines, (@[@"network,env=prod usage=79i 2", @"modified,env=final usage=81.5 6"]));

    [FTDataFilterManager.sharedInstance enable:NO localFilters:config.dataFilters];
    [metrics addMetric:@"cpu" tags:nil fields:@{@"usage":@80} timestamp:8];
    XCTAssertEqualObjects([self metricTestRecords].lastObject.data, @"cpu usage=80i 8");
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

- (FTRecordModel *)clearTestRecord:(NSString *)op time:(int64_t)time {
    return [[FTRecordModel alloc] initWithSource:@"test" op:op tags:nil fields:@{@"n":@(time)} tm:time];
}

- (void)testClearDeletesPersistedRowsWhileMetricsAreBlocked {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    [FTMetrics.sharedInstance addMetric:@"old" tags:nil fields:@{@"n":@1} timestamp:123];
    XCTAssertEqual([self metricTestRecords].count, 1u);
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:123] type:FTAddDataRUM];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:123] type:FTAddDataRUMCache];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:123] type:FTAddDataLogging];
    [manager insertCacheToDB];
    XCTAssertEqual([db getDatasCount], 4);
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    [FTMetrics.sharedInstance.writer afterPendingWrites:^{
        dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }];
    @try {
        [FTSDKAgent clearAllData];
        XCTAssertEqual([db getDatasCount], 0);
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:123] type:FTAddDataLogging];
        [manager insertCacheToDB];
    } @finally {
        dispatch_semaphore_signal(resume);
    }
    [FTMetrics.sharedInstance.writer syncProcess];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@123]));
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_LOGGING], 1);
}

- (void)testClearAfterShutdownOrdersFinalLogsBeforeRestart {
    [self startMetricTestSDK];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [FTMetrics.sharedInstance addMetric:@"old" tags:nil fields:@{@"n":@1} timestamp:123];
    XCTAssertEqual([self metricTestRecords].count, 1u);
    [FTTrackDataManager.sharedInstance addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:234] type:FTAddDataLogging];
    [FTSDKAgent shutDown];
    [FTSDKAgent clearAllData];
    [self startMetricTestSDK];
    [FTMetrics.sharedInstance addMetric:@"new" tags:nil fields:@{@"n":@2} timestamp:123];
    [FTMetrics.sharedInstance.writer syncProcess];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"data"], (@[@"new n=2i 123"]));
}

- (void)testUnavailableStorageReleasesBufferedLogs {
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [db shutDown];
    @try {
        NSString *missing = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        XCTAssertNil([FTTrackerEventDBTool shareDatabaseWithPath:missing dbName:@"missing.sqlite"]);
        FTDBDataCachePolicy *policy = [FTDBDataCachePolicy new];
        [policy setLogCacheLimitCount:1 discardNew:YES];
        for (int i = 0; i < 20; i++) {
            [policy addLogData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:i + 1]];
        }
        XCTAssertFalse(policy.reachHalfLimit);
        [policy insertCacheToDB];
        XCTAssertEqual([[policy valueForKey:@"messageCaches"] count], 0u);
    } @finally {
        [db shutDown];
    }
}

- (void)testMixedEvictionDoesNotCountEntireChannels {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:1]];
    for (NSInteger i = 0; i < 102; i++) {
        NSString *type = @[FT_DATA_TYPE_RUM, FT_DATA_TYPE_LOGGING, FT_DATA_TYPE_METRIC][i % 3];
        [db insertItem:[self clearTestRecord:type time:i + 2]];
    }
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSUInteger scans = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        sqlite3_trace_v2(database.sqliteHandle, SQLITE_TRACE_STMT, FTCountChannelScans, &scans);
    }];
    int64_t cursor = 0;
    @try {
        NSCountedSet *removed = [db deleteOldestUploadRows:100 beforeID:LLONG_MAX cursor:&cursor];
        XCTAssertEqual([removed countForObject:FT_DATA_TYPE_RUM], 34u);
        XCTAssertEqual([removed countForObject:FT_DATA_TYPE_LOGGING], 33u);
        XCTAssertEqual([removed countForObject:FT_DATA_TYPE_METRIC], 33u);
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            sqlite3_trace_v2(database.sqliteHandle, 0, NULL, NULL);
        }];
    }
    XCTAssertEqual(scans, 0u);
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1, @102, @103]));
    NSCountedSet *tail = [db deleteOldestUploadRows:100 beforeID:LLONG_MAX cursor:&cursor];
    XCTAssertEqual([tail countForObject:FT_DATA_TYPE_LOGGING], 1u);
    XCTAssertEqual([tail countForObject:FT_DATA_TYPE_METRIC], 1u);
    NSCountedSet *empty = [db deleteOldestUploadRows:100 beforeID:LLONG_MAX cursor:&cursor];
    XCTAssertNotNil(empty);
    XCTAssertEqual(empty.count, 0u);
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 1);
}

- (void)testInFlightLogFlushLeavesLaterWritesForNextFlush {
    [self startMetricTestSDK];
    FTMetricDelayedLogPolicy *policy = [FTMetricDelayedLogPolicy new];
    [FTTrackDataManager.sharedInstance setValue:policy forKey:@"dataCachePolicy"];
    __weak FTDBDataCachePolicy *weakPolicy = policy;
    [policy addLogData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:1]];
    policy.beforeDrain = ^{
        // Storage was busy after this ordinary flush started. Clear precedes the new log.
        [FTSDKAgent clearAllData];
        [weakPolicy addLogData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:2]];
    };
    [policy insertCacheToDB];
    [policy insertCacheToDB];
    XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@2]));
}

- (void)testDelayedLifecycleFlushOnlyConsumesEarlierLogs {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTDBDataCachePolicy *policy = [manager valueForKey:@"dataCachePolicy"];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [policy setLogCacheLimitCount:1 discardNew:YES];
    __block NSUInteger callbacks = 0;
    policy.callback = ^{ callbacks++; };
    for (NSNumber *buffered in @[@NO, @YES]) {
        [FTSDKAgent clearAllData];
        // Hold storage until the lifecycle flush, clear and subsequent write have been submitted.
        [FTTrackerEventDBTool performStorageOperation:^{
            if (buffered.boolValue) [policy addLogData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:1]];
            [(id<FTAppLifeCycleDelegate>)manager applicationWillResignActive];
            [FTSDKAgent clearAllData];
            [policy addLogData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:2]];
        }];
        [policy insertCacheToDB];
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@2]));
        XCTAssertEqual(callbacks, 1u);
        callbacks = 0;
    }
}

- (void)testUploadAdmissionSkipsCountingAndIgnoresCachedRUM {
    [self startMetricTestSDK];
    [FTNetworkConnectivity.sharedInstance setValue:@YES forKey:@"isConnected"];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    FTMetricTestUploader *worker = [[FTMetricTestUploader alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTMetricTestClient *client = [[FTMetricTestClient alloc] initWithTimeoutIntervalForRequest:1];
    client.requests = [NSMutableArray array];
    client.beforeSuccess = ^{};
    worker.httpClient = client;
    worker.errorSampledConsume = FTTrackDataManager.sharedInstance.dataWriterWorker;
    // Finish startup quota reads on the storage queue before tracing upload admission.
    XCTAssertFalse([db hasUploadData]);
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSUInteger scans = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        sqlite3_trace_v2(database.sqliteHandle, SQLITE_TRACE_STMT, FTCountChannelScans, &scans);
    }];
    @try {
        for (NSString *op in @[@"", FT_DATA_TYPE_RUM_CACHE, FT_DATA_TYPE_METRIC]) {
            if (op.length) XCTAssertTrue([db insertItem:[self clearTestRecord:op time:1]]);
            XCTAssertEqual([db hasUploadData], [op isEqual:FT_DATA_TYPE_METRIC]);
            [worker flushWithSleep:NO];
            [worker performSynchronouslyOnNetworkQueue:^{}];
            [worker performSynchronouslyOnNetworkQueue:^{}];
            XCTAssertEqual(client.requests.count, [op isEqual:FT_DATA_TYPE_METRIC] ? 1u : 0u);
        }
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            sqlite3_trace_v2(database.sqliteHandle, 0, NULL, NULL);
        }];
    }
    XCTAssertEqual(scans, 0u);
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 1);
    XCTAssertEqual([db getUploadDatasCount], 0);
}

- (void)testLifecycleFlushDoesNotWaitForSQLite {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    XCTestExpectation *busy = [self expectationWithDescription:@"SQLite is busy"];
    dispatch_semaphore_t returned = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [queue inDatabase:^(ZY_FMDatabase *database) {
            [busy fulfill];
            XCTAssertEqual(dispatch_semaphore_wait(returned, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
        }];
    });
    [self waitForExpectations:@[busy] timeout:2];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:456] type:FTAddDataLogging];
    [(id<FTAppLifeCycleDelegate>)manager applicationWillResignActive];
    dispatch_semaphore_signal(returned);
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@456]));
}

- (void)testClearAllowsPendingWritesDuringCollection {
    [self startMetricTestSDK];
    FTSDKMetricPointWriter *writer = FTMetrics.sharedInstance.writer;
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    [writer afterPendingWrites:^{
        dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }];
    [FTMetrics.sharedInstance addMetric:@"pending" tags:nil fields:@{@"n":@1} timestamp:123];
    [FTSDKAgent clearAllData];
    dispatch_semaphore_signal(resume);
    XCTAssertEqualObjects([[self metricTestRecords] valueForKey:@"data"], (@[@"pending n=1i 123"]));
}

- (void)uploadPageBeforeSuccess:(dispatch_block_t)beforeSuccess {
    FTMetricTestUploader *uploader = [[FTMetricTestUploader alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTMetricTestClient *client = [[FTMetricTestClient alloc] initWithTimeoutIntervalForRequest:1];
    client.requests = [NSMutableArray array];
    client.beforeSuccess = beforeSuccess;
    uploader.httpClient = client;
    [uploader privateUpload];
    XCTAssertEqual(client.requests.count, 1u);
}

- (void)testUploadKeepsRUMPromotedInsideSelectedPage {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:1] type:FTAddDataRUM];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:2] type:FTAddDataRUMCache];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:3] type:FTAddDataRUM];
    XCTAssertEqualObjects([[db getFirstRecords:10 withType:FT_DATA_TYPE_RUM] valueForKey:@"tm"], (@[@1, @3]));
    [self uploadPageBeforeSuccess:^{
        XCTAssertTrue([db updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM toTime:2]);
    }];
    XCTAssertEqualObjects([[db getFirstRecords:10 withType:FT_DATA_TYPE_RUM] valueForKey:@"tm"], (@[@2]));
    [manager setRUMCacheLimitCount:1 discardNew:YES];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:4] type:FTAddDataRUM];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@2]));
}

- (void)testPromotedRUMConsumesQuotaUntilAcknowledged {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager setRUMCacheLimitCount:1 discardNew:YES];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:1] type:FTAddDataRUMCache];
    XCTAssertTrue([db updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM fromTime:1 toTime:1]);
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:2] type:FTAddDataRUM];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1]));
    [self uploadPageBeforeSuccess:^{}];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:3] type:FTAddDataRUM];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:4] type:FTAddDataRUM];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@3]));
}

- (void)testLateSuccessRestoresRestartedQuota {
    for (NSString *type in @[FT_DATA_TYPE_RUM, FT_DATA_TYPE_LOGGING]) {
        [self startMetricTestSDK];
        FTAddDataType addType = [type isEqualToString:FT_DATA_TYPE_RUM] ? FTAddDataRUM : FTAddDataLogging;
        FTTrackDataManager *old = FTTrackDataManager.sharedInstance;
        [old addTrackData:[self clearTestRecord:type time:1] type:addType];
        [old insertCacheToDB];
        [self uploadPageBeforeSuccess:^{
            [FTSDKAgent shutDown];
            [self startMetricTestSDK];
            XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCountWithType:type], 1);
        }];
        FTTrackDataManager *current = FTTrackDataManager.sharedInstance;
        [current setLogCacheLimitCount:1 discardNew:YES];
        [current setRUMCacheLimitCount:1 discardNew:YES];
        [current addTrackData:[self clearTestRecord:type time:2] type:addType];
        [current addTrackData:[self clearTestRecord:type time:3] type:addType];
        [current insertCacheToDB];
        XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@2]));
        [FTSDKAgent shutDown];
        [FTSDKAgent clearAllData];
    }
}

- (void)testFailedReplacementPreservesStoredRows {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager setRUMCacheLimitCount:1 discardNew:NO];
    [manager setLogCacheLimitCount:1 discardNew:NO];
    // Eviction must release pages so the size-based attempt reaches the INSERT trigger.
    FTRecordModel *rum = [self clearTestRecord:FT_DATA_TYPE_RUM time:1];
    rum.data = [@"x" stringByPaddingToLength:131072 withString:@"x" startingAtIndex:0];
    [manager addTrackData:rum type:FTAddDataRUM];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:2] type:FTAddDataLogging];
    [manager insertCacheToDB];
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER fail_insert BEFORE INSERT ON trace_event "
                       "BEGIN SELECT RAISE(ABORT, 'test'); END"]);
    }];
    @try {
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:3] type:FTAddDataRUM];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:4] type:FTAddDataLogging];
        [manager insertCacheToDB];
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1, @2]));
        [manager setEnableLimitWithDb:YES size:[db checkDatabaseSize] discardNew:NO];
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:5]];
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1, @2]));
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"DROP TRIGGER fail_insert"]);
        }];
    }
    // The same replacement must fit once the insertion failure is lifted.
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:5]];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@5]));
}

- (void)testFailedTransactionEndDoesNotLeakUncommittedRows {
    [self startMetricTestSDK];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertEqual(sqlite3_set_authorizer(database.sqliteHandle, FTRejectTransactionEnd, NULL), SQLITE_OK);
    }];
    @try {
        XCTAssertFalse([db insertItemsWithDatas:@[[self clearTestRecord:FT_DATA_TYPE_LOGGING time:1]]]);
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertEqual(sqlite3_get_autocommit(database.sqliteHandle), 1);
        }];
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            sqlite3_set_authorizer(database.sqliteHandle, NULL, NULL);
            if (!sqlite3_get_autocommit(database.sqliteHandle)) [database rollback];
        }];
    }
    XCTAssertTrue([db insertItemsWithDatas:@[[self clearTestRecord:FT_DATA_TYPE_LOGGING time:2]]]);
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@2]));
}

- (void)testExactCleanupUpdatesQuotaOnlyForMatchedRows {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager setRUMCacheLimitCount:1 discardNew:YES];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:1] type:FTAddDataRUM];
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:2]];
    NSArray *ids = [[db getAllDatas] valueForKey:@"_id"];
    XCTAssertEqual([db deleteUploadedRowsWithType:FT_DATA_TYPE_RUM recordIDs:ids], 1);
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:3] type:FTAddDataRUM];
    XCTAssertEqual([db deleteUploadedRowsWithType:FT_DATA_TYPE_RUM recordIDs:ids], 0);
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:4] type:FTAddDataRUM];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@2,@3]));
}

- (void)testProtectedCachePressureSkipsRepeatedEvictionsAndRecovers {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    FTRecordModel *cache = [self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:1];
    cache.data = [@"x" stringByPaddingToLength:131072 withString:@"x" startingAtIndex:0];
    [manager addTrackData:cache type:FTAddDataRUMCache];
    NSMutableArray *prior = [NSMutableArray array];
    for (NSInteger i = 0; i < 500; i++) [prior addObject:[self clearTestRecord:FT_DATA_TYPE_METRIC time:i+2]];
    XCTAssertTrue([db insertItemsWithDatas:prior]);
    [manager setEnableLimitWithDb:YES size:131072 discardNew:NO];
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSUInteger attempted = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        sqlite3_update_hook(database.sqliteHandle, FTCountAttemptedEvictions, &attempted);
    }];
    @try {
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:502]];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:503] type:FTAddDataRUM];
        XCTAssertEqual(attempted, 0u);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_METRIC], 500);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM], 0);
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) { sqlite3_update_hook(database.sqliteHandle, NULL, NULL); }];
    }
    XCTAssertTrue([db updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM toTime:1]);
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:504]];
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM], 0);
    XCTAssertEqualObjects([[db getAllDatas].lastObject valueForKey:@"tm"], @504);
}

- (void)testProtectedPagesPreventRepeatedEvictionUntilPromotion {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    FTRecordModel *cache = [self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:1];
    cache.data = [@"x" stringByPaddingToLength:131072 withString:@"x" startingAtIndex:0];
    [manager addTrackData:cache type:FTAddDataRUMCache];
    long long limit = [db checkDatabaseSize];
    XCTAssertGreaterThan(limit, (long long)cache.data.length + 1024);
    NSMutableArray *prior = [NSMutableArray array];
    for (NSInteger i = 0; i < 500; i++) [prior addObject:[self clearTestRecord:FT_DATA_TYPE_METRIC time:i+2]];
    XCTAssertTrue([db insertItemsWithDatas:prior]);
    [manager setEnableLimitWithDb:YES size:(long)limit discardNew:NO];
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSUInteger attempted = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        sqlite3_update_hook(database.sqliteHandle, FTCountAttemptedEvictions, &attempted);
    }];
    @try {
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:502]];
        attempted = 0;
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:503]];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:504] type:FTAddDataRUM];
        XCTAssertEqual(attempted, 0u);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_METRIC], 500);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 1);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM], 0);
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) { sqlite3_update_hook(database.sqliteHandle, NULL, NULL); }];
    }
    XCTAssertTrue([db updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM toTime:1]);
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:505]];
    XCTAssertEqualObjects([[db getAllDatas].lastObject valueForKey:@"tm"], @505);
}

- (void)testLargeReplacementFailureStillAllowsSmallerPoint {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSInteger pageSize = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        ZY_FMResultSet *pages = [database executeQuery:@"PRAGMA page_size"];
        if ([pages next]) pageSize = [pages intForColumnIndex:0];
        [pages close];
    }];
    XCTAssertGreaterThan(pageSize, 0);
    // A large provisional row can split a page. Deleting that row does not undo the split.
    NSArray *sizes = @[@1550,@1350,@500,@1300,@950,@1150,@750,@1000];
    long long base = 1777777777777777777LL;
    for (NSUInteger i = 0; i < sizes.count; i++) {
        NSString *type = i == 0 || i == 6 ? FT_DATA_TYPE_METRIC : FT_DATA_TYPE_RUM_CACHE;
        FTRecordModel *row = [self clearTestRecord:type time:base + i];
        row.data = [@"x" stringByPaddingToLength:[sizes[i] integerValue] * pageSize / 4096 withString:@"x" startingAtIndex:0];
        XCTAssertTrue([db insertItem:row]);
    }
    [manager setEnableLimitWithDb:YES size:(long)[db checkDatabaseSize] discardNew:NO];
    FTRecordModel *large = [self clearTestRecord:FT_DATA_TYPE_METRIC time:base + 8];
    large.data = [@"m" stringByPaddingToLength:3800 * pageSize / 4096 withString:@"m" startingAtIndex:0];
    [manager addMetric:large];
    XCTAssertEqualObjects([[db getFirstRecords:10 withType:FT_DATA_TYPE_METRIC] valueForKey:@"tm"], (@[@(base),@(base + 6)]));
    FTRecordModel *small = [self clearTestRecord:FT_DATA_TYPE_METRIC time:base + 9];
    small.data = @"m n=1i 1777777777777777786";
    [manager addMetric:small];
    XCTAssertEqualObjects([[db getFirstRecords:10 withType:FT_DATA_TYPE_METRIC] valueForKey:@"tm"], (@[@(base + 9)]));
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 6);
}

- (void)testLogPressureCannotBlockMetricReplacement {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    FTRecordModel *rum = [self clearTestRecord:FT_DATA_TYPE_RUM time:1];
    rum.data = [@"x" stringByPaddingToLength:131072 withString:@"x" startingAtIndex:0];
    [manager addTrackData:rum type:FTAddDataRUM];
    long long limit = [db checkDatabaseSize];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:2] type:FTAddDataLogging];
    [manager insertCacheToDB];
    [manager setEnableLimitWithDb:YES size:(long)limit discardNew:NO];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:3] type:FTAddDataLogging];
    [manager insertCacheToDB];
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSUInteger attempted = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        sqlite3_update_hook(database.sqliteHandle, FTCountAttemptedEvictions, &attempted);
    }];
    @try {
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:4] type:FTAddDataLogging];
        [manager insertCacheToDB];
        XCTAssertEqual(attempted, 0u);
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1,@2]));
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) { sqlite3_update_hook(database.sqliteHandle, NULL, NULL); }];
    }
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:5]];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@5]));
}

- (void)testCapacityRejectionsAndStorageFailuresHaveDistinctReasons {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager setEnableLimitWithDb:YES size:[db checkDatabaseSize] discardNew:YES];
    NSMutableArray *drops = [NSMutableArray array];
    FTDiagnosticsSink sink = ^(NSDictionary *event) {
        if ([event[@"event_type"] isEqual:@"discard"]) [drops addObject:@[event[@"channel"],event[@"reason"],event[@"count"]]];
    };
    XCTAssertTrue([FTDiagnosticsBridge install:sink]);
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    @try {
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:1] type:FTAddDataLogging];
        [manager insertCacheToDB];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:2] type:FTAddDataRUM];
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:3]];
        [manager setEnableLimitWithDb:YES size:1048576 discardNew:NO];
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER deny_insert BEFORE INSERT ON trace_event BEGIN SELECT RAISE(ABORT,'test'); END"]);
        }];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:4] type:FTAddDataRUM];
    } @finally {
        [FTDiagnosticsBridge uninstall:sink];
        [queue inDatabase:^(ZY_FMDatabase *database) { [database executeUpdate:@"DROP TRIGGER IF EXISTS deny_insert"]; }];
    }
    XCTAssertEqualObjects(drops, (@[@[@"log",@"cache_policy",@1], @[@"rum",@"cache_policy",@1],
                                   @[@"other",@"cache_policy",@1], @[@"rum",@"sqlite_rollback",@1]]));
    XCTAssertEqual([db getDatasCount], 0);
}

- (void)testFailedPromotionAfterSDKRestartProtectsCurrentProcessRows {
    [self startSDKBeforeSeedingHistoricalCache];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    FTDataWriterWorker *writer = FTTrackDataManager.sharedInstance.dataWriterWorker;
    long long start = [[writer valueForKey:@"processStartTime"] longLongValue];
    long long error = start + 30 * NSEC_PER_SEC;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNumber *saved = [defaults objectForKey:@"ft_last_error_time"];
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:error - NSEC_PER_SEC]];
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:error]];
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:error + NSEC_PER_SEC]];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER fail_restart BEFORE UPDATE ON trace_event BEGIN SELECT RAISE(ABORT,'test'); END"]);
    }];
    @try {
        [defaults setObject:@(error) forKey:@"ft_last_error_time"];
        FTDataWriterWorker *restarted = [[FTDataWriterWorker alloc] init];
        [restarted lastFatalErrorIfFound:0];
        [restarted checkRUMSessionOnErrorDatasWithExpireTime:error + 2 * NSEC_PER_SEC];
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 3);
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"DROP TRIGGER fail_restart"]);
        }];
        [restarted checkRUMSessionOnErrorDatasWithExpireTime:error + 2 * NSEC_PER_SEC];
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@(error - NSEC_PER_SEC), @(error)]));
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"op"], (@[FT_DATA_TYPE_RUM, FT_DATA_TYPE_RUM]));
    } @finally {
        [defaults setObject:saved forKey:@"ft_last_error_time"];
        [queue inDatabase:^(ZY_FMDatabase *database) { [database executeUpdate:@"DROP TRIGGER IF EXISTS fail_restart"]; }];
    }
}

- (void)testFailedStartupPromotionSurvivesEmptyFatalCheck {
    [self startSDKBeforeSeedingHistoricalCache];
    FTDataWriterWorker *writer = FTTrackDataManager.sharedInstance.dataWriterWorker;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSNumber *saved = [defaults objectForKey:@"ft_last_error_time"];
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:1]];
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:2]];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER fail_startup BEFORE UPDATE ON trace_event BEGIN SELECT RAISE(ABORT,'test'); END"]);
    }];
    @try {
        [defaults setObject:@1 forKey:@"ft_last_error_time"];
        [writer checkLastProcessErrorSampled];
        [writer lastFatalErrorIfFound:0];
        [writer checkRUMSessionOnErrorDatasExpired];
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE], 2);
    } @finally {
        [defaults setObject:saved forKey:@"ft_last_error_time"];
        [queue inDatabase:^(ZY_FMDatabase *database) { [database executeUpdate:@"DROP TRIGGER fail_startup"]; }];
    }
    // There may be no more fatal callbacks. The next upload check must finish recovery.
    [writer checkRUMSessionOnErrorDatasExpired];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1]));
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"op"], (@[FT_DATA_TYPE_RUM]));
}

- (void)testFailedPromotionSkipsFatalCacheDeletion {
    [self startSDKBeforeSeedingHistoricalCache];
    FTDataWriterWorker *writer = FTTrackDataManager.sharedInstance.dataWriterWorker;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    [db insertItem:[self clearTestRecord:FT_DATA_TYPE_RUM_CACHE time:1]];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER fail_promotion BEFORE UPDATE ON trace_event "
                       "BEGIN SELECT RAISE(ABORT, 'test'); END"]);
    }];
    @try {
        [writer lastFatalErrorIfFound:1];
        [writer checkRUMSessionOnErrorDatasExpired];
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"op"], (@[FT_DATA_TYPE_RUM_CACHE]));
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"DROP TRIGGER fail_promotion"]);
        }];
    }
    // The later ANR check finds no file. Its zero must not erase the failed crash cutoff.
    [writer lastFatalErrorIfFound:0];
    [writer checkRUMSessionOnErrorDatasExpired];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"op"], (@[FT_DATA_TYPE_RUM]));
    XCTAssertEqual([writer getLastProcessFatalErrorTime], 1);
}

- (void)testFailedMetricInsertKeepsFullCountQuota {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    XCTAssertFalse([db hasUploadData]);
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertTrue([database executeUpdate:@"WITH RECURSIVE rows(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM rows WHERE n<100000) "
                       "INSERT INTO trace_event(tm, op, data) SELECT n, 'metric', 'm n=1i 1' FROM rows"]);
        XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER fail_metric_insert BEFORE INSERT ON trace_event "
                       "BEGIN SELECT RAISE(ABORT, 'test'); END"]);
    }];
    @try {
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:100001]];
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_METRIC], 100000);
        XCTAssertEqual([[[db getFirstRecords:1 withType:FT_DATA_TYPE_METRIC] firstObject] tm], 1);
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"DROP TRIGGER fail_metric_insert"]);
        }];
    }
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:100002]];
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_METRIC], 99901);
    XCTAssertEqual([[[db getFirstRecords:1 withType:FT_DATA_TYPE_METRIC] firstObject] tm], 101);
}

- (void)testOversizedMetricDoesNotDisplacePriorData {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:1]];
    [manager setEnableLimitWithDb:YES size:[db checkDatabaseSize] + 4096 discardNew:NO];
    FTRecordModel *large = [self clearTestRecord:FT_DATA_TYPE_METRIC time:2];
    large.data = [@"m n=1i 2" stringByPaddingToLength:65536 withString:@"x" startingAtIndex:0];
    [manager addMetric:large];
    XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1]));
}

- (void)testLogEvictionRollbackDoesNotFallThroughToRUM {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    NSMutableArray *records = [NSMutableArray array];
    for (int i = 0; i < 100; i++) [records addObject:[self clearTestRecord:FT_DATA_TYPE_RUM time:i]];
    [records addObject:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:101]];
    XCTAssertTrue([db insertItemsWithDatas:records]);
    [manager setEnableLimitWithDb:YES size:[db checkDatabaseSize] discardNew:NO];
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    [queue inDatabase:^(ZY_FMDatabase *database) {
        XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER abort_log BEFORE DELETE ON trace_event "
                       "WHEN OLD.op='Logging' BEGIN SELECT RAISE(ROLLBACK, 'test'); END"]);
    }];
    @try {
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:102]];
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_RUM], 100);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_LOGGING], 1);
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_METRIC], 0);
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"DROP TRIGGER abort_log"]);
        }];
    }
}

- (void)testMetricEvictionRollsBackWhenNothingCanFit {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:1]];
    [manager setEnableLimitWithDb:YES size:[db checkDatabaseSize] discardNew:NO];
    // The row fits the byte preflight, but the database still needs its existing pages.
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    __block NSUInteger attempted = 0;
    [queue inDatabase:^(ZY_FMDatabase *database) {
        sqlite3_update_hook(database.sqliteHandle, FTCountAttemptedEvictions, &attempted);
    }];
    @try {
        [manager addMetric:[self clearTestRecord:FT_DATA_TYPE_METRIC time:2]];
        XCTAssertEqual(attempted, 1u);
        XCTAssertEqualObjects([[db getAllDatas] valueForKey:@"tm"], (@[@1]));
    } @finally {
        [queue inDatabase:^(ZY_FMDatabase *database) { sqlite3_update_hook(database.sqliteHandle, NULL, NULL); }];
    }
}

#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST
- (void)testExtensionImportAtCapacityPreservesOnlyLaterAppends {
    [self startMetricTestSDK];
    NSString *group = @"group.com.ft.widget.demo";
    FTExtensionDataManager *store = FTExtensionDataManager.sharedInstance;
    NSInteger saved = store.maxCount;
    [store deleteEventsWithGroupIdentifier:group];
    store.maxCount = 2;
    @try {
        XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"A"} tm:11 groupIdentifier:group]);
        XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"B"} tm:22 groupIdentifier:group]);
        __block NSUInteger calls = 0;
        [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
            if (++calls == 1) {
                XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"C"} tm:33 groupIdentifier:group]);
            }
            return nil;
        }];
        [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:nil];
        XCTAssertEqualObjects([[store readAllEventsWithGroupIdentifier:group] valueForKey:@"tm"], (@[@33]));
        [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:nil];
        [FTTrackDataManager.sharedInstance insertCacheToDB];
        XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@11,@22,@33]));
        XCTAssertEqual(calls, 3u);
    } @finally {
        store.maxCount = saved;
        [store deleteEventsWithGroupIdentifier:group];
    }
}

- (void)testExtensionImportPreservesIdenticalLaterEvent {
    [self startMetricTestSDK];
    NSString *group = @"group.com.ft.widget.demo";
    FTExtensionDataManager *store = FTExtensionDataManager.sharedInstance;
    NSInteger saved = store.maxCount;
    [store deleteEventsWithGroupIdentifier:group];
    store.maxCount = 1;
    @try {
        NSDictionary *fields = @{@"message":@"same"};
        XCTAssertTrue([store writeLoggerTags:@{} fields:fields tm:11 groupIdentifier:group]);
        NSArray *snapshot = @[@{@"dataType":FT_DATA_TYPE_LOGGING, @"tags":@{}, @"fields":fields, @"tm":@11}];
        XCTAssertEqualObjects([store readAllEventsWithGroupIdentifier:group], snapshot);
        __block NSUInteger calls = 0;
        [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
            if (++calls == 1) {
                XCTAssertTrue([store writeLoggerTags:@{} fields:fields tm:11 groupIdentifier:group]);
            }
            return nil;
        }];
        [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:^(NSString *identifier, NSArray *events) {
            XCTAssertEqualObjects(events, snapshot);
        }];
        XCTAssertEqualObjects([store readAllEventsWithGroupIdentifier:group], snapshot);
        [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:nil];
        [FTTrackDataManager.sharedInstance insertCacheToDB];
        XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@11,@11]));
    } @finally {
        store.maxCount = saved;
        [store deleteEventsWithGroupIdentifier:group];
    }
}

- (void)testExtensionImportPreservesAppendsAndRejectsReentry {
    [self startMetricTestSDK];
    NSString *group = @"group.com.ft.widget.demo";
    FTExtensionDataManager *store = FTExtensionDataManager.sharedInstance;
    [store deleteEventsWithGroupIdentifier:group];
    XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"first"} tm:11 groupIdentifier:group]);
    __block NSUInteger calls = 0;
    [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
        if (++calls == 1) {
            XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"next"} tm:22 groupIdentifier:group]);
            [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:nil];
        }
        return nil;
    }];
    @try {
        [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:nil];
        [FTTrackDataManager.sharedInstance insertCacheToDB];
        XCTAssertEqual(calls, 1u);
        XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@11]));
        XCTAssertEqualObjects([[store readAllEventsWithGroupIdentifier:group] valueForKey:@"tm"], (@[@22]));
    } @finally {
        [store deleteEventsWithGroupIdentifier:group];
    }
}

- (void)testExtensionImportRestartKeepsMixedBatchForNextWriter {
    NSString *group = @"group.com.ft.widget.demo";
    FTExtensionDataManager *store = FTExtensionDataManager.sharedInstance;
    [store deleteEventsWithGroupIdentifier:group];
    [self startMetricTestSDK];
    XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"first"} tm:11 groupIdentifier:group]);
    XCTAssertTrue([store writeRumEventType:@"action" tags:@{} fields:@{@"n":@2} tm:22 groupIdentifier:group]);
    XCTAssertTrue([store writeLoggerTags:@{} fields:@{@"message":@"last"} tm:33 groupIdentifier:group]);
    __block NSUInteger calls = 0;
    [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
        if (++calls == 2) {
            [FTSDKAgent shutDown];
            [self startMetricTestSDK];
        }
        return nil;
    }];
    NSMutableArray *completions = [NSMutableArray array];
    void (^completion)(NSString *, NSArray *) = ^(NSString *identifier, NSArray *events) {
        [completions addObject:@(events.count)];
    };
    [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:completion];
    [FTTrackDataManager.sharedInstance insertCacheToDB];
    XCTAssertEqual(calls, 2u);
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCount], 0);
    XCTAssertEqual([store readAllEventsWithGroupIdentifier:group].count, 3u);
    [FTSDKAgent.sharedInstance trackEventFromExtensionWithGroupIdentifier:group completion:completion];
    [FTTrackDataManager.sharedInstance insertCacheToDB];
    XCTAssertEqualObjects(completions, (@[@0,@3]));
    XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@11,@22,@33]));
    XCTAssertEqual([store readAllEventsWithGroupIdentifier:group].count, 0u);
}
#endif

- (void)testOldWriterCannotSubmitAfterRestartInsideModifier {
    [self startMetricTestSDK];
    FTDataWriterWorker *writer = FTTrackDataManager.sharedInstance.dataWriterWorker;
    __block NSUInteger calls = 0;
    [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
        calls++;
        [FTSDKAgent shutDown];
        [self startMetricTestSDK];
        return nil;
    }];
    FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_ACTION
        tags:@{} fields:@{@"old":@1} context:FTPresetProperty.sharedInstance.rumPropertySnapshot
        customTagKeys:nil customFieldKeys:nil time:1];
    XCTAssertFalse([writer writeRUMData:data]);
    XCTAssertEqual(calls, 1u);
    [writer loggingTags:@{} field:@{@"old":@1} time:2 linkRum:NO];
    [FTTrackDataManager.sharedInstance insertCacheToDB];
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCount], 0);
}

- (void)testClearKeepsQuotaWhenEarlierUploadCompletes {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    [manager setRUMCacheLimitCount:1 discardNew:YES];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:1] type:FTAddDataRUM];
    FTMetricTestUploader *uploader = [[FTMetricTestUploader alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTMetricTestClient *client = [[FTMetricTestClient alloc] initWithTimeoutIntervalForRequest:1];
    client.requests = [NSMutableArray array];
    client.beforeSuccess = ^{
        [FTSDKAgent clearAllData];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:2] type:FTAddDataRUM];
    };
    uploader.httpClient = client;
    [uploader privateUpload];
    XCTAssertEqual(client.requests.count, 1u);
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:3] type:FTAddDataRUM];
    XCTAssertEqualObjects([[FTTrackerEventDBTool.sharedManager getAllDatas] valueForKey:@"tm"], (@[@2]));
}

- (void)testClearRestoresFullRUMAndLogQuotas {
    [self startMetricTestSDK];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    [manager setLogCacheLimitCount:1 discardNew:YES];
    [manager setRUMCacheLimitCount:1 discardNew:YES];
    for (int i = 1; i <= 2; i++) {
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:i] type:FTAddDataLogging];
        [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:i] type:FTAddDataRUM];
        [manager insertCacheToDB];
        for (NSString *op in @[FT_DATA_TYPE_LOGGING, FT_DATA_TYPE_RUM]) {
            XCTAssertEqualObjects([[db getFirstRecords:2 withType:op] valueForKey:@"tm"], (@[@(i)]));
        }
        [FTSDKAgent clearAllData];
        [FTMetrics.sharedInstance.writer syncProcess];
        XCTAssertEqual([db getUploadDatasCount], 0);
    }
}

- (void)testShutdownDoesNotWaitForClearWithBufferedLog {
    [self startMetricTestSDK];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    dispatch_semaphore_t returned = dispatch_semaphore_create(0);
    XCTestExpectation *locked = [self expectationWithDescription:@"SQLite is busy"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [queue inDatabase:^(ZY_FMDatabase *database) {
            [locked fulfill];
            dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
        }];
    });
    [self waitForExpectations:@[locked] timeout:2];
    [FTSDKAgent clearAllData];
    [FTTrackDataManager.sharedInstance addTrackData:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:456] type:FTAddDataLogging];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [FTSDKAgent shutDown];
        dispatch_semaphore_signal(returned);
    });
    long blocked = dispatch_semaphore_wait(returned, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    dispatch_semaphore_signal(resume);
    if (blocked) dispatch_semaphore_wait(returned, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    XCTAssertEqual(blocked, 0);
    [self startMetricTestSDK];
    XCTAssertEqualObjects([[db getFirstRecords:2 withType:FT_DATA_TYPE_LOGGING] valueForKey:@"tm"], (@[@456]));
}

- (void)testClearSurvivesShutdownWithoutDeletingRestartedWrites {
    [self startMetricTestSDK];
    [FTMetrics.sharedInstance addMetricCount:@"old" fieldName:@"n"];
    XCTAssertEqual([self metricTestRecords].count, 1u);
    FTSDKMetricPointWriter *old = FTMetrics.sharedInstance.writer;
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [old afterPendingWrites:^{ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); }];
    [FTMetrics.sharedInstance addMetricCount:@"pending" fieldName:@"n"];
    [FTSDKAgent clearAllData];
    [FTSDKAgent shutDown];
    [self startMetricTestSDK];
    [FTMetrics.sharedInstance addMetric:@"new" tags:nil fields:@{@"n":@2} timestamp:234];
    NSArray *beforeRelease = [self metricTestRecords];
    dispatch_semaphore_signal(gate);
    [old syncProcess];
    XCTAssertEqualObjects([beforeRelease valueForKey:@"data"], (@[@"new n=2i 234"]));
    XCTAssertEqualObjects([[self metricTestRecords] valueForKey:@"data"], (@[@"new n=2i 234"]));
}

- (void)testClearOrdersSuccessivePersistedPoints {
    [self startMetricTestSDK];
    for (int i = 1; i <= 3; i++) {
        [FTMetrics.sharedInstance addMetric:@"point" tags:nil fields:@{@"n":@(i)} timestamp:345];
        NSString *expected = [NSString stringWithFormat:@"point n=%di 345", i];
        XCTAssertEqualObjects([[self metricTestRecords] valueForKey:@"data"], (@[expected]));
        [FTSDKAgent clearAllData];
    }
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCount], 0);
}

- (void)testCustomMetricSamplingOverridesApplyToOneWholePoint {
    [self startMetricTestSDK];
    FTMetricsConfig *config = [FTMetricsConfig new];
    XCTAssertEqual(config.metricsSamplingRate, 100.0f);
    config.metricsSamplingRate = 0;
    config.rumLinkKeys = @[@"app_id"];
    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    config.metricsSamplingRate = 100;
    config.rumLinkKeys = @[];

    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"sample"];
    rum.sessionSamplingRate = 0;
    rum.sessionOnErrorSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:rum];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    NSDictionary *fields = @{@"count":@3, @"latency":@42.5};
    [metrics addMetric:@"drop" tags:nil fields:fields];
    [metrics addMetric:@"keep" tags:nil fields:fields timestamp:123 rumLinkKeys:nil samplingRate:100];
    [metrics addMetricCount:@"keep" fieldName:@"n" tags:@{@"result":@"ok"}
                  timestamp:124 rumLinkKeys:@[] samplingRate:100];
    [metrics addMetricCount:@"drop" fieldName:@"n"];
    [metrics addMetricCount:@"keep" fieldName:@"n" samplingRate:100];

    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    [metrics addMetricCount:@"drop" fieldName:@"n" tags:nil rumLinkKeys:nil samplingRate:0];
    [metrics addMetric:@"drop" tags:nil fields:fields samplingRate:0];
    [metrics addMetric:@"keep" tags:nil fields:fields timestamp:125];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 4u);
    if (rows.count != 4) return;
    XCTAssertEqualObjects(rows[0].data, @"keep,app_id=sample count=3i,latency=42.5 123");
    XCTAssertEqualObjects(rows[1].data, @"keep,result=ok n=1i 124");
    XCTAssertEqualObjects(rows[2].data, ([NSString stringWithFormat:@"keep,app_id=sample n=1i %lld", rows[2].tm]));
    XCTAssertEqualObjects(rows[3].data, @"keep count=3i,latency=42.5 125");
}

- (void)testRemoteSamplingSurvivesLocalChangesAndPreservesLinkKeys {
    [self startMetricTestSDK];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    FTMetricsConfig *config = [FTMetricsConfig new];
    config.metricsSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    [metrics.writer updateRemoteSamplingRate:@100];
    [metrics addMetric:@"sample" tags:nil fields:@{@"n":@3, @"fps":@60} timestamp:123];
    [metrics addMetricCount:@"drop" fieldName:@"n" samplingRate:0];

    [metrics.writer updateRemoteSamplingRate:@0];
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"sample"];
    rum.sessionSamplingRate = 0;
    rum.sessionOnErrorSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:rum];
    config.metricsSamplingRate = 100;
    config.rumLinkKeys = @[@"app_id", @"device_uuid"];
    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    [metrics addMetric:@"drop" tags:nil fields:@{@"n":@3, @"fps":@60} timestamp:124];
    [metrics addMetricCount:@"live" fieldName:@"n" samplingRate:100];
    [metrics addMetricCount:@"historical" fieldName:@"n" tags:nil timestamp:125 rumLinkKeys:nil samplingRate:100];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 3u);
    if (rows.count != 3) return;
    NSString *device = [FTPresetProperty.sharedInstance metricTagsIncludingDevice:YES user:NO][@"device_uuid"];
    XCTAssertGreaterThan(device.length, 0u);
    XCTAssertEqualObjects(rows[0].data, @"sample fps=60i,n=3i 123");
    XCTAssertEqualObjects(rows[1].data, ([NSString stringWithFormat:@"live,app_id=sample,device_uuid=%@ n=1i %lld", device, rows[1].tm]));
    XCTAssertEqualObjects(rows[2].data, @"historical,app_id=sample n=1i 125");
}

- (void)testInvalidCustomSamplingRatesAndRestart {
    [self startMetricTestSDK];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    FTMetricsConfig *config = [FTMetricsConfig new];
    config.metricsSamplingRate = 0.125f;
    for (NSNumber *invalid in @[@(-1), @101, @(NAN), @(INFINITY), @(-INFINITY)]) {
        config.metricsSamplingRate = invalid.floatValue;
        XCTAssertEqual(config.metricsSamplingRate, 0.125f);
        [metrics addMetricCount:@"invalid" fieldName:@"n" samplingRate:invalid.floatValue];
    }
    config.metricsSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    [metrics addMetric:@"drop" tags:nil fields:@{@"n":@1} timestamp:123];
    XCTAssertEqual([self metricTestRecords].count, 0u);
    [FTSDKAgent shutDown];
    [self startMetricTestSDK];
    [metrics addMetric:@"default" tags:nil fields:@{@"n":@2} timestamp:124];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    XCTAssertEqualObjects(rows.firstObject.data, @"default n=2i 124");
}

- (void)testZeroCustomSamplingKeepsAutomaticLaunchMetrics {
    [self startMetricTestSDK];
    FTMetricsConfig *config = [FTMetricsConfig new];
    config.metricsSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startMetricsWithConfigOptions:config];
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"sample"];
    rum.sessionSamplingRate = 0;
    rum.sessionOnErrorSamplingRate = 0;
    rum.enableTraceUserAction = YES;
    rum.rumMetrics = FTRumMetricActive;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:rum];
    [[FTSDKAgent sharedInstance] syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [FTMetrics.sharedInstance addMetricCount:@"custom" fieldName:@"launch"];
    id<FTAppLaunchDataDelegate> tracker = (id)[FTAutoTrackHandler sharedInstance];
    [tracker ftAppColdStart:[NSDate dateWithTimeIntervalSince1970:1797811200]
                  duration:@320 isPreWarming:NO fields:@{}];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    XCTAssertTrue([rows.firstObject.data hasPrefix:@"rum_metrics,"]);
    XCTAssertTrue([rows.firstObject.data hasSuffix:@" launch=1i 1797811200000000000"]);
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

- (void)testRedactionCannotExposeFieldWithMatchingTag {
    [self startMetricTestSDK];
    __block NSUInteger calls = 0;
    [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *name, NSDictionary *values) {
        calls++;
        return @{@"account":NSNull.null};
    }];
    [FTMetrics.sharedInstance addMetric:@"business" tags:@{@"account":@"kind"} fields:@{@"account":@12345} timestamp:123];
    XCTAssertEqual([self metricTestRecords].count, 0u);
    XCTAssertEqual(calls, 0u);
}

- (void)testRestartDuringLoggerConfigurationKeepsNewPrivacySettings {
    [self startMetricTestSDK];
    FTSDKAgent *original = FTSDKAgent.sharedInstance;
    FTPresetProperty *preset = FTPresetProperty.sharedInstance;
    __block NSUInteger calls = 0;
    [preset setDataModifier:^id(NSString *key, id value) {
        if (++calls == 1) {
            [FTSDKAgent shutDown];
            [self startMetricTestSDK];
            [FTPresetProperty.sharedInstance setDataModifier:^id(NSString *name, id input) {
                return [name isEqual:@"account"] ? @"masked" : input;
            } lineDataModifier:nil];
            FTLoggerConfig *config = [[FTLoggerConfig alloc] init];
            config.globalContext = @{@"account":@"new"};
            config.enableCustomLog = NO;
            [FTSDKAgent.sharedInstance startLoggerWithConfigOptions:config];
        }
        return value;
    } lineDataModifier:nil];
    FTLoggerConfig *config = [[FTLoggerConfig alloc] init];
    config.globalContext = @{@"account":@"old", @"region":@"previous"};
    config.enableCustomLog = YES;
    [original startLoggerWithConfigOptions:config];
    XCTAssertEqual(calls, 1u);
    XCTAssertEqualObjects(preset.loggerTags[@"account"], @"masked");
    XCTAssertNil(preset.loggerTags[@"region"]);
    [FTLogger.sharedInstance info:@"disabled" property:nil];
    [FTSDKAgent.sharedInstance syncProcess];
    [FTTrackDataManager.sharedInstance insertCacheToDB];
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCountWithType:FT_DATA_TYPE_LOGGING], 0);
    [original remoteConfigurationDidChange];
    [FTLogger.sharedInstance info:@"still disabled" property:nil];
    [FTSDKAgent.sharedInstance syncProcess];
    [FTTrackDataManager.sharedInstance insertCacheToDB];
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCountWithType:FT_DATA_TYPE_LOGGING], 0);
}

- (void)testRestartDuringInitialUserRedactionKeepsNewRUM {
    [self startMetricTestSDK];
    FTSDKAgent *original = FTSDKAgent.sharedInstance;
    [original bindUserWithUserID:@"raw"];
    FTPresetProperty *preset = FTPresetProperty.sharedInstance;
    __block FTRUMManager *replacement;
    [preset setDataModifier:^id(NSString *key, id value) {
        if ([key isEqual:FT_USER_ID] && !replacement) {
            [FTSDKAgent shutDown];
            [self startMetricTestSDK];
            [FTPresetProperty.sharedInstance setDataModifier:^id(NSString *name, id input) {
                return [name isEqual:FT_USER_ID] ? @"masked" : input;
            } lineDataModifier:nil];
            [FTSDKAgent.sharedInstance startRumWithConfigOptions:[[FTRumConfig alloc] initWithAppid:@"B"]];
            replacement = FTGlobalRumManager.sharedInstance.rumManager;
        }
        return value;
    } lineDataModifier:nil];
    [original startRumWithConfigOptions:[[FTRumConfig alloc] initWithAppid:@"A"]];
    XCTAssertNotNil(replacement);
    XCTAssertEqual(FTGlobalRumManager.sharedInstance.rumManager, replacement);
    NSDictionary *tags = [preset metricTagsIncludingDevice:YES user:YES];
    XCTAssertEqualObjects(tags[FT_APP_ID], @"B");
    XCTAssertEqualObjects(tags[FT_USER_ID], @"masked");
    [FTSDKAgent.sharedInstance unbindUser];
}

- (void)testRestartInvalidatesPendingUserRedaction {
    FTPresetProperty *preset = [FTPresetProperty new];
    [preset setRUMAppID:@"A" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:nil];
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    XCTestExpectation *done = [self expectationWithDescription:@"Old modifier returned"];
    [preset setDataModifier:^id(NSString *key, id value) {
        if ([key isEqual:FT_USER_ID]) {
            dispatch_semaphore_signal(entered);
            XCTAssertEqual(dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC)), 0L);
        }
        return value;
    } lineDataModifier:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [preset updateUser:@"raw" name:nil email:nil extra:nil];
        [done fulfill];
    });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC)), 0L);
    [preset shutDown];
    [preset setDataModifier:^id(NSString *key, id value) {
        return [key isEqual:FT_USER_ID] ? @"masked" : value;
    } lineDataModifier:nil];
    [preset setRUMAppID:@"B" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:nil];
    XCTAssertEqualObjects(preset.rumTags[FT_USER_ID], @"masked");
    dispatch_semaphore_signal(resume);
    [self waitForExpectations:@[done] timeout:3];
    XCTAssertEqualObjects(preset.rumTags[FT_USER_ID], @"masked");
    XCTAssertEqualObjects([preset metricTagsIncludingDevice:YES user:YES][FT_USER_ID], @"masked");
    [preset clearUser];
    [preset shutDown];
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
    [writer writeRumFields:@{@"crash":@1} tags:@{@"app_id":@"old", @"platform":expectedPlatform} time:99];
    [writer syncProcess];
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testManualFlushStartsWhileMetricsAreBlocked {
    [self startMetricTestSDK];
    FTMetricFlushProbe *probe = [[FTMetricFlushProbe alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    [manager setValue:probe forKey:@"dataUploadWorker"];
    [manager addTrackData:[self clearTestRecord:FT_DATA_TYPE_RUM time:1] type:FTAddDataRUM];
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    [FTMetrics.sharedInstance.writer afterPendingWrites:^{
        dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }];
    @try {
        [FTMetrics.sharedInstance addMetric:@"pending" tags:nil fields:@{@"n":@1} timestamp:42];
        [FTSDKAgent.sharedInstance flushSyncData];
        XCTAssertEqual(probe.immediateCalls, 1u);
        XCTAssertEqual(probe.rowsAtFlush.count, 0u);
    } @finally {
        dispatch_semaphore_signal(resume);
    }
    [FTMetrics.sharedInstance.writer syncProcess];
    [probe performSynchronouslyOnNetworkQueue:^{}];
    XCTAssertEqual(probe.immediateCalls, 1u);
    XCTAssertEqual(probe.rowsAtFlush.count, 0u);
    XCTAssertEqualObjects([[self metricTestRecords] valueForKey:@"data"], (@[@"pending n=1i 42"]));
}

- (void)testManualFlushWithoutPendingMetricsOnlySchedulesOnce {
    [self startMetricTestSDK];
    FTMetricFlushProbe *probe = [[FTMetricFlushProbe alloc] initWithSyncPageSize:10 syncSleepTime:0];
    [FTTrackDataManager.sharedInstance setValue:probe forKey:@"dataUploadWorker"];
    [FTSDKAgent.sharedInstance flushSyncData];
    [FTMetrics.sharedInstance.writer syncProcess];
    [probe performSynchronouslyOnNetworkQueue:^{}];
    XCTAssertEqual(probe.immediateCalls, 1u);
}

- (void)testManualFlushSeesPersistedMetricsAndRestartPreservesOriginalLine {
    [self startMetricTestSDK];
    FTMetricFlushProbe *probe = [[FTMetricFlushProbe alloc] initWithSyncPageSize:10 syncSleepTime:0];
    [[FTTrackDataManager sharedInstance] setValue:probe forKey:@"dataUploadWorker"];
    [FTMetrics.sharedInstance addMetric:@"business" tags:@{@"from":@"first"} fields:@{@"n":@2} timestamp:88];
    [FTMetrics.sharedInstance.writer syncProcess];
    [[FTSDKAgent sharedInstance] flushSyncData];
    XCTAssertEqual(probe.immediateCalls, 1u);
    XCTAssertEqual(probe.delayedCalls, 0u);
    XCTAssertEqual(probe.rowsAtFlush.count, 1u);
    XCTAssertEqualObjects(probe.rowsAtFlush.firstObject.data, @"business,from=first n=2i 88");
    [FTMetrics.sharedInstance addMetric:@"business" tags:nil fields:@{@"n":@3} timestamp:89];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 2u);
    [FTSDKAgent shutDown];
    [self startMetricTestSDK];
    NSArray<FTRecordModel *> *restored = [self metricTestRecords];
    XCTAssertEqual(restored.count, 2u);
    XCTAssertEqualObjects(restored.firstObject.data, @"business,from=first n=2i 88");
    XCTAssertEqualObjects(restored.lastObject.data, @"business n=3i 89");
}

- (void)testBlockedMetricDoesNotRestartOnLogContinuation {
    [self checkFailedMetricDuringLogContinuation:NO];
}
- (void)testFailedMetricDeletionDoesNotRepeatAcceptedBatch {
    [self checkFailedMetricDuringLogContinuation:YES];
}
- (void)checkFailedMetricDuringLogContinuation:(BOOL)failDeletion {
    [self startMetricTestSDK];
    [FTNetworkConnectivity.sharedInstance setValue:@YES forKey:@"isConnected"];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    for (int i = 1; i <= 20; i++) {
        XCTAssertTrue([db insertItem:[self clearTestRecord:FT_DATA_TYPE_LOGGING time:i]]);
    }
    [FTMetrics.sharedInstance addMetricCount:@"business" fieldName:@"n"];
    XCTAssertEqual([self metricTestRecords].count, 1u);
    FTMetricTestUploader *uploader = [[FTMetricTestUploader alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTMetricTestClient *client = [[FTMetricTestClient alloc] initWithTimeoutIntervalForRequest:1];
    client.requests = [NSMutableArray array];
    client.rejectMetrics = !failDeletion;
    ZY_FMDatabaseQueue *queue = [db valueForKey:@"dbQueue"];
    if (failDeletion) {
        client.beforeSuccess = ^{};
        [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"CREATE TEMP TRIGGER fail_metric_delete BEFORE DELETE ON trace_event "
                "WHEN OLD.op = 'metric' BEGIN SELECT RAISE(ABORT, 'test'); END"]);
        }];
    }
    uploader.httpClient = client;
    @try {
        [uploader flushWithSleep:NO];
        // Submission, two full pages and the terminal pass each enqueue the next step.
        for (int i = 0; i < 4; i++) [uploader performSynchronouslyOnNetworkQueue:^{}];
        XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_LOGGING], 0);
        XCTAssertEqual(client.metricAttempts, failDeletion ? 1u : 6u);
        XCTAssertEqual([self metricTestRecords].count, 1u);
    } @finally {
        if (failDeletion) [queue inDatabase:^(ZY_FMDatabase *database) {
            XCTAssertTrue([database executeUpdate:@"DROP TRIGGER fail_metric_delete"]);
        }];
    }
    client.rejectMetrics = NO;
    [uploader flushWithSleep:NO];
    [uploader performSynchronouslyOnNetworkQueue:^{}];
    [uploader performSynchronouslyOnNetworkQueue:^{}];
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testMetricModifiersDoNotCrossRestart {
    [self startMetricTestSDK];
    FTSDKMetricPointWriter *old = FTMetrics.sharedInstance.writer;
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t resume = dispatch_semaphore_create(0);
    __block NSUInteger oldCalls = 0;
    [FTPresetProperty.sharedInstance setDataModifier:^id(NSString *key, id value) {
        if ([key hasPrefix:@"old_tag"] && ++oldCalls == 1) {
            dispatch_semaphore_signal(entered);
            dispatch_semaphore_wait(resume, dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC));
        }
        return value;
    } lineDataModifier:nil];
    [FTMetrics.sharedInstance addMetric:@"old" tags:@{@"old_tag1":@"A", @"old_tag2":@"B"} fields:@{@"old_field":@1}];
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 2*NSEC_PER_SEC)), 0L);
    [FTSDKAgent shutDown];
    [self startMetricTestSDK];
    __block NSUInteger leaked = 0;
    [FTPresetProperty.sharedInstance setDataModifier:^id(NSString *key, id value) {
        if ([key isEqual:@"old_field"]) leaked++;
        return value;
    } lineDataModifier:^NSDictionary *(NSString *name, NSDictionary *values) {
        if ([name isEqual:@"old"]) leaked++;
        return nil;
    }];
    dispatch_semaphore_signal(resume);
    [old syncProcess];
    XCTAssertEqual(leaked, 0u);
    XCTAssertEqual(oldCalls, 1u);
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testCrashSnapshotCannotOutliveInstallation {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricStability;
    config.enableTrackAppCrash = YES;
    config.crashMonitoring = 0;
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [FTGlobalRumManager.sharedInstance valueForKey:@"dependencies"];
    FTCrashContextChange delayed = deps.fatalErrorContext.onChange;
    XCTAssertNotNil(delayed);
    NSDictionary *previous = FTCrash.shared.userInfo;
    XCTAssertEqualObjects(previous[@"metricTags"][@"app_id"], @"A");
    [FTSDKAgent shutDown];
    NSDictionary *disabled = FTCrash.shared.userInfo;
    XCTAssertNil(disabled[@"metricTags"]);
    FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
    [parser setIssueDataProvider:^NSDictionary *(FTIssueInfo *issue) {
        XCTFail(@"A crash after shutdown must not reach the provider");
        return nil;
    }];
    parser.onCrashRecovered = ^(FTFatalErrorContextModel *context, int64_t time) {
        XCTFail(@"A crash after shutdown must not be counted");
    };
    NSMutableDictionary *report = [[self crashWithID:@"disabled" timestamp:@"2024-01-01T00:00:00Z"].value mutableCopy];
    report[FTCrashField_User] = disabled;
    [parser filterReports:@[[FTCrashReportDictionary reportWithValue:report]] onCompletion:nil];
    [self startMetricTestSDK];
    config.appid = @"B";
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
    if (delayed) delayed(previous);
    XCTAssertEqualObjects(FTCrash.shared.userInfo[@"metricTags"][@"app_id"], @"B");
}

- (void)testMetricUploadRetryAndRemoval {
    [self startMetricTestSDK];
    [[FTMetrics sharedInstance] addMetric:@"business" tags:nil fields:@{@"n":@1} timestamp:1234];
    XCTAssertEqual([self metricTestRecords].count, 1u);
    FTMetricTestUploader *uploader = [[FTMetricTestUploader alloc] initWithSyncPageSize:10 syncSleepTime:0];
    FTMetricTestClient *client = [[FTMetricTestClient alloc] initWithTimeoutIntervalForRequest:1];
    client.requests = [NSMutableArray array];
    uploader.httpClient = client;
    // Refresh after persistence. Only the later matching point should be discarded.
    FTDataFilterManager *manager = FTDataFilterManager.sharedInstance;
    FTHTTPClient *original = [manager valueForKey:@"httpClient"];
    client.remoteFilters = @{@"Metric":@[@"{ measurement = 'business' }"], @"logging":@[@"{ status = 'error' }"]};
    [manager setValue:client forKey:@"httpClient"];
    @try {
        [manager enable:YES localFilters:@{}];
        XCTAssertTrue(manager.shouldDisableServerFilter);
        [FTMetrics.sharedInstance addMetric:@"business" tags:nil fields:@{@"n":@2} timestamp:5678];
        XCTAssertEqualObjects([[self metricTestRecords] valueForKey:@"data"], (@[@"business n=1i 1234"]));
        XCTAssertFalse([uploader privateUpload]);
    } @finally {
        [manager setValue:original forKey:@"httpClient"];
    }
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

- (NSString *)fieldsForRumMetricWithDefaultTags:(NSString *)line {
    // Numeric fields and the timestamp follow the tags. An OS name can contain escaped spaces.
    NSArray *parts = [line componentsSeparatedByString:@" "];
    if (parts.count < 3) {
        XCTFail(@"Missing metric fields or timestamp");
        return @"";
    }
    NSString *header = [[parts subarrayWithRange:NSMakeRange(0, parts.count - 2)] componentsJoinedByString:@" "];
    NSArray *tags = [header componentsSeparatedByString:@","];
    NSDictionary *rumTags = FTPresetProperty.sharedInstance.rumTags;
    XCTAssertTrue([tags containsObject:@"app_id=A"]);
    XCTAssertTrue([tags containsObject:[@"platform=" stringByAppendingString:expectedPlatform]]);
    for (NSString *key in @[@"os", @"os_version", @"service", @"device_uuid"]) {
        NSString *value = [rumTags[key] stringByReplacingOccurrencesOfString:@" " withString:@"\\ "];
        NSString *expected = [NSString stringWithFormat:@"%@=%@", key, value];
        XCTAssertTrue([tags containsObject:expected], @"Missing %@", expected);
    }
    return parts[parts.count - 2];
}

- (void)testStabilityWithoutCollectorsSkipsIdentity {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricStability;
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [FTGlobalRumManager.sharedInstance valueForKey:@"dependencies"];
    XCTAssertNotNil(deps.fatalErrorContext);
    XCTAssertNil(deps.onLongTaskInterval);
    XCTAssertNil(deps.fatalErrorContext.currentContextModel.metricTags);
    [FTSDKAgent.sharedInstance bindUserWithUserID:@"unused"];
    XCTAssertNil(deps.fatalErrorContext.currentContextModel.metricTags);
    [FTSDKAgent.sharedInstance unbindUser];
    XCTAssertNil(deps.fatalErrorContext.currentContextModel.metricTags);
}

- (void)testEachStabilityCollectorKeepsIdentity {
    for (NSString *collector in @[@"crash", @"anr", @"freeze"]) {
        [self startMetricTestSDK];
        [FTSDKAgent.sharedInstance bindUserWithUserID:@"initial"];
        FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
        config.rumMetrics = FTRumMetricStability;
        config.enableTrackAppCrash = [collector isEqual:@"crash"];
        config.crashMonitoring = 0;
        config.enableTrackAppANR = [collector isEqual:@"anr"];
        config.enableTrackAppFreeze = [collector isEqual:@"freeze"];
        [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
        FTFatalErrorContext *context = [FTGlobalRumManager.sharedInstance valueForKeyPath:@"dependencies.fatalErrorContext"];
        XCTAssertEqualObjects(context.currentContextModel.metricTags[@"userid"], @"initial", @"%@", collector);
        [FTSDKAgent.sharedInstance bindUserWithUserID:@"updated"];
        XCTAssertEqualObjects(context.currentContextModel.metricTags[@"userid"], @"updated", @"%@", collector);
        [FTSDKAgent.sharedInstance unbindUser];
        NSDictionary *tags = context.currentContextModel.metricTags;
        XCTAssertNil(tags[@"userid"], @"%@", collector);
        XCTAssertEqualObjects(tags[@"device_uuid"], FTPresetProperty.sharedInstance.rumTags[@"device_uuid"], @"%@", collector);
        [FTSDKAgent shutDown];
    }
}

- (void)testStabilityTagsFollowQueuedUserChangesInOrder {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricStability;
    config.enableTrackAppCrash = YES;
    config.crashMonitoring = 0;
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
    FTFatalErrorContext *context = [FTGlobalRumManager.sharedInstance valueForKeyPath:@"dependencies.fatalErrorContext"];
    dispatch_queue_t queue = [context valueForKey:@"queue"];
    __block NSString *first, *second;
    dispatch_suspend(queue);
    @try {
        [FTSDKAgent.sharedInstance bindUserWithUserID:@"first"];
        dispatch_async(queue, ^{ first = context.metricTags[@"userid"]; });
        [FTSDKAgent.sharedInstance bindUserWithUserID:@"second"];
        dispatch_async(queue, ^{ second = context.metricTags[@"userid"]; });
        [FTSDKAgent.sharedInstance unbindUser];
    } @finally {
        dispatch_resume(queue);
    }
    XCTAssertNil(context.currentContextModel.metricTags[@"userid"]);
    XCTAssertEqualObjects(first, @"first");
    XCTAssertEqualObjects(second, @"second");
}

- (void)testStabilityCapturesBindingDuringDependencyInstallation {
    [self startMetricTestSDK];
    [FTSDKAgent.sharedInstance bindUserWithUserID:@"before-install"];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricStability;
    config.enableTrackAppCrash = YES;
    config.crashMonitoring = 0;
    FTGlobalRumManager *manager = FTGlobalRumManager.sharedInstance;
    FTMetricBindingObserver *observer = [FTMetricBindingObserver new];
    [manager addObserver:observer forKeyPath:@"dependencies" options:NSKeyValueObservingOptionPrior context:NULL];
    @try {
        [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
    } @finally {
        [manager removeObserver:observer forKeyPath:@"dependencies"];
    }
    FTRUMDependencies *deps = [manager valueForKey:@"dependencies"];
    XCTAssertEqualObjects(deps.fatalErrorContext.currentContextModel.metricTags[@"userid"], @"at-install");
    XCTAssertEqualObjects(FTCrash.shared.userInfo[@"metricTags"][@"userid"], @"at-install");
    [FTSDKAgent.sharedInstance unbindUser];
}

- (void)testLiveViewPreservesSelectedPresetTags {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricVital;
    config.enableTraceUserView = YES;
    config.enableTraceUserViewLoadingTime = YES;
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [FTGlobalRumManager.sharedInstance valueForKey:@"dependencies"];
    XCTAssertNotNil(deps.viewMetric);
    if (!deps.viewMetric) return;
    // Model a new key selected by the preset without repeating its allowlist in the live sink.
    deps.viewMetric(@{@"loading_time":@42}, 1797811200000000000LL, @{@"app_id":@"A", @"new_preset":@"selected"});
    NSString *line = [NSString stringWithFormat:@"rum_metrics,app_id=A,new_preset=selected,platform=%@ loading_time=42i 1797811200000000000", expectedPlatform];
    XCTAssertEqualObjects([self metricTestRecords].lastObject.data, line);
}

- (void)testAutomaticAndCustomPointsHaveIndependentTotals {
    [self startMetricTestSDK];
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"A"];
    rum.sessionSamplingRate = 0;
    rum.sessionOnErrorSamplingRate = 0;
    rum.enableTraceUserAction = YES;
    rum.rumMetrics = FTRumMetricActive | FTRumMetricStability;
    rum.enableTrackAppCrash = YES;
    rum.crashMonitoring = 0;
    rum.enableTrackAppANR = YES;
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
    FTCrashReportWrapper *installed = [[FTCrash shared] valueForKey:@"crashReportWrapper"];
    FTCrashRecoveryHandler recovered = installed.onCrashRecovered;
    XCTAssertNotNil(recovered);
    XCTAssertNotNil(deps.onLongTaskInterval);
    if (!recovered || !deps.onLongTaskInterval) return;
    FTFatalErrorContextModel *context = deps.fatalErrorContext.currentContextModel;
    XCTAssertEqualObjects(context.metricTags[@"userid"], @"U1");
    XCTAssertEqualObjects(FTCrash.shared.userInfo[@"metricTags"][@"userid"], @"U1");
    [FTSDKAgent.sharedInstance bindUserWithUserID:@"U2"];
    XCTAssertEqualObjects(deps.fatalErrorContext.currentContextModel.metricTags[@"userid"], @"U2");
    [FTSDKAgent.sharedInstance unbindUser];
    XCTAssertNil(deps.fatalErrorContext.currentContextModel.metricTags[@"userid"]);
    XCTAssertNil(FTCrash.shared.userInfo[@"metricTags"][@"userid"]);
    recovered(context, 1797811260000000000LL);
    context.metricFreezeThresholdNs = 250000000;
    deps.onLongTaskInterval(context, 1797811270000000000LL, 5000000001LL);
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
    for (NSUInteger i = 0; i < 4; i++) {
        XCTAssertTrue([rows[i].data containsString:@",userid=U1,"]);
        XCTAssertTrue(([rows[i].data containsString:[NSString stringWithFormat:@",device_uuid=%@", device]]));
        if (i < 2) XCTAssertTrue([rows[i].data containsString:@" launch=1i "]);
    }
    XCTAssertTrue([rows[2].data hasSuffix:@" crash=1i 1797811260000000000"]);
    XCTAssertTrue([rows[3].data hasSuffix:@" anr=1i 1797811270000000000"]);
    [self fieldsForRumMetricWithDefaultTags:rows[2].data];
    [self fieldsForRumMetricWithDefaultTags:rows[3].data];
    XCTAssertEqualObjects(rows[4].data, @"business,action_type=login,result=success duration_ms=320i,event_count=1i 1797811350000000000");
    XCTAssertEqualObjects(rows[5].data, @"business,action_type=login,result=failure duration_ms=850i,event_count=1i 1797811360000000000");
}

- (void)testAutomaticMetricsHonorDisabledCollectorsAndLoadingSwitch {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.rumMetrics = FTRumMetricVital | FTRumMetricActive;
    config.enableTrackAppCrash = YES;
    config.crashMonitoring = 0;
    config.enableTraceUserAction = NO;
    config.enableTraceUserView = YES;
    config.enableTraceUserViewLoadingTime = NO;
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    XCTAssertNil(deps.launchMetric);
    XCTAssertNil(deps.onLongTaskInterval);
    FTCrashReportWrapper *installed = [[FTCrash shared] valueForKey:@"crashReportWrapper"];
    XCTAssertNil(installed.onCrashRecovered);
    XCTAssertNil(deps.viewMetric);
    XCTAssertNil(deps.monitor.displayMonitor);
    XCTAssertEqual([self metricTestRecords].count, 0u);
}

- (void)testDisabledFPSDoesNotCreateDisplaySamples {
    FTMonitorItem *item = [[FTMonitorItem alloc] initWithCpuMonitor:nil memoryMonitor:nil displayRateMonitor:nil frequency:0];
    XCTAssertNil(item.refreshDisplay);
    [item stopDisplayMonitoring];
    XCTAssertNil(item.refreshDisplay);
}

- (void)testSingleGroupAndRuntimeSamplingChanges {
    [self startMetricTestSDK];
    [FTSDKAgent.sharedInstance unbindUser];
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
            [self fieldsForRumMetricWithDefaultTags:row.data];
            XCTAssertFalse([row.data containsString:@"userid="]);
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
    [FTSDKAgent.sharedInstance bindUserWithUserID:@"view-user"];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(queue);
    @try {
        [manager onCreateView:@"page" loadTime:@456789];
        [manager startViewWithViewID:@"V" viewName:@"page" property:nil];
        [FTSDKAgent.sharedInstance bindUserWithUserID:@"later-user"];
    } @finally {
        dispatch_resume(queue);
    }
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
        NSString *fields = [self fieldsForRumMetricWithDefaultTags:row.data];
        [values addObject:fields];
        if (row.tm == 1797811200000000000LL) {
            XCTAssertTrue([row.data containsString:@",userid=U1,"]);
        } else if ([fields isEqual:@"loading_time=456789i"]) {
            XCTAssertTrue([row.data containsString:@",userid=view-user,"]);
        } else {
            XCTAssertFalse([row.data containsString:@"userid="]);
        }
    }
    NSMutableArray *expected = [@[@"launch=1i", @"launch_cold=123456789i", @"launch=1i"] mutableCopy];
#if TARGET_OS_IOS || TARGET_OS_TV
    [expected addObjectsFromArray:@[@"launch=1i", @"launch_hot=222i"]];
#endif
    [expected addObject:@"loading_time=456789i"];
    XCTAssertEqualObjects(values, expected);
    [FTSDKAgent.sharedInstance unbindUser];
}

- (FTCrashReportDictionary *)crashWithID:(NSString *)identifier timestamp:(NSString *)timestamp {
    NSMutableDictionary *info = [@{FTCrashField_Version:@3, FTCrashField_Timestamp:timestamp} mutableCopy];
    info[FTCrashField_ID] = identifier;
    return [FTCrashReportDictionary reportWithValue:@{
        FTCrashField_Report:info, FTCrashField_System:@{FTCrashField_CPUArch:@"arm64"},
        FTCrashField_Crash:@{FTCrashField_Threads:@[], FTCrashField_Error:@{}},
        FTCrashField_User:@{@"appState":@"startup", @"metricTags":@{@"app_id":@"A"}}
    }];
}

- (void)testFilteredCrashConsumesReportAndKeepsMetric {
    [self startMetricTestSDK];
    [FTNetworkInfoManager.sharedInstance clearUploadInfo];
    [FTDataFilterManager.sharedInstance enable:YES localFilters:@{@"rum":@[@"{ source = 'error' }"]}];
    FTCrash *crash = [FTCrash new];
    FTMetricReportStore *store = [FTMetricReportStore new];
    [crash setValue:store forKey:@"reportStore"];
    FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    [context setLastSessionState:[FTRUMSessionState new]];
    NSMutableDictionary *report = [[self crashWithID:@"A" timestamp:@"2024-01-01T00:00:06Z"].value mutableCopy];
    report[FTCrashField_User] = context.currentContextModel.toDictionary;
    store.pending = @[[FTCrashReportDictionary reportWithValue:report]];
    FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
    [crash setValue:parser forKey:@"crashReportWrapper"];
    [crash setValue:FTTrackDataManager.sharedInstance.dataWriterWorker forKey:@"writer"];
    NSMutableArray *times = [NSMutableArray array];
    parser.onCrashRecovered = ^(FTFatalErrorContextModel *saved, int64_t time) { [times addObject:@(time)]; };
    XCTestExpectation *done = [self expectationWithDescription:@"Filtered details consumed"];
    store.didDelete = ^{ [done fulfill]; };
    [crash sendCrashReport];
    [self waitForExpectations:@[done] timeout:5];
    XCTAssertEqualObjects(times, (@[@1704067206000000000LL]));
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCountWithType:FT_DATA_TYPE_RUM], 0);
}

- (void)testRestartDuringLastCrashModifierPreservesWholeBatch {
    [self startMetricTestSDK];
    FTCrash *crash = [FTCrash new];
    FTMetricReportStore *store = [FTMetricReportStore new];
    [crash setValue:store forKey:@"reportStore"];
    FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    FTRUMSessionState *session = [FTRUMSessionState new];
    [context setLastSessionState:session];
    NSMutableDictionary *a = [[self crashWithID:@"A" timestamp:@"2024-01-01T00:00:06Z"].value mutableCopy];
    a[FTCrashField_User] = context.currentContextModel.toDictionary;
    [context setLastViewContext:@{@"tags":@{@"view_id":@"v", @"session_id":session.session_id},
                                 @"fields":@{}, @"time":@1704067206500000000LL}];
    NSMutableDictionary *b = [[self crashWithID:@"B" timestamp:@"2024-01-01T00:00:07Z"].value mutableCopy];
    b[FTCrashField_User] = context.currentContextModel.toDictionary;
    store.pending = @[[FTCrashReportDictionary reportWithValue:a], [FTCrashReportDictionary reportWithValue:b]];
    FTCrashReportWrapper *first = [FTCrashReportWrapper new], *second = [FTCrashReportWrapper new];
    [crash setValue:first forKey:@"crashReportWrapper"];
    [crash setValue:FTTrackDataManager.sharedInstance.dataWriterWorker forKey:@"writer"];
    __block NSUInteger reads = 0, deletes = 0, errors = 0;
    NSMutableArray *recovered = [NSMutableArray array];
    first.onCrashRecovered = ^(FTFatalErrorContextModel *saved, int64_t time) {
        XCTFail(@"Retired installation delivered a metric");
    };
    second.onCrashRecovered = ^(FTFatalErrorContextModel *saved, int64_t time) { [recovered addObject:@(time)]; };
    XCTestExpectation *done = [self expectationWithDescription:@"New writer handled the saved reports"];
    store.didRead = ^{ reads++; };
    store.didDelete = ^{ deletes++; if (reads == 2) [done fulfill]; };
    [FTPresetProperty.sharedInstance setDataModifier:nil lineDataModifier:^NSDictionary *(NSString *source, NSDictionary *values) {
        if ([source isEqual:FT_RUM_SOURCE_ERROR] && ++errors == 2) {
            dispatch_sync(dispatch_get_main_queue(), ^{
                [FTSDKAgent shutDown];
                [self startMetricTestSDK];
                [crash setValue:second forKey:@"crashReportWrapper"];
                [crash setValue:FTTrackDataManager.sharedInstance.dataWriterWorker forKey:@"writer"];
                [crash sendCrashReport];
            });
        }
        return nil;
    }];
    [crash sendCrashReport];
    [self waitForExpectations:@[done] timeout:5];
    XCTAssertEqual(deletes, 1u);
    XCTAssertEqualObjects(recovered, (@[@1704067206000000000LL, @1704067207000000000LL]));
    NSArray *rows = [FTTrackerEventDBTool.sharedManager getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertEqualObjects([rows valueForKey:@"tm"], (@[@1704067206000000000LL, @1704067206500000000LL, @1704067207000000000LL]));
}

- (void)testRestartDuringCrashProviderPreservesBatch {
    for (NSNumber *enabled in @[@NO, @YES]) {
        FTCrash *crash = [FTCrash new];
        FTMetricReportStore *store = [FTMetricReportStore new];
        [crash setValue:store forKey:@"reportStore"];
        FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
        [context setLastSessionState:[FTRUMSessionState new]];
        NSMutableDictionary *report = [[self crashWithID:@"A" timestamp:@"2024-01-01T00:00:07Z"].value mutableCopy];
        report[FTCrashField_User] = context.currentContextModel.toDictionary;
        store.pending = @[[self crashWithID:@"B" timestamp:@"2024-01-01T00:00:06Z"],
                          [FTCrashReportDictionary reportWithValue:report]];
        FTCrashReportWrapper *first = [FTCrashReportWrapper new], *second = [FTCrashReportWrapper new];
        FTMetricCrashWriter *writerA = [FTMetricCrashWriter new], *writerB = [FTMetricCrashWriter new];
        writerA.records = [NSMutableArray array];
        writerB.records = [NSMutableArray array];
        [crash setValue:writerA forKey:@"writer"];
        [crash setValue:first forKey:@"crashReportWrapper"];
        NSMutableArray *times = [NSMutableArray array];
        if (enabled.boolValue) {
            first.onCrashRecovered = ^(FTFatalErrorContextModel *saved, int64_t time) {
                XCTFail(@"Retired installation delivered a metric");
            };
            second.onCrashRecovered = ^(FTFatalErrorContextModel *saved, int64_t time) { [times addObject:@(time)]; };
        }
        XCTestExpectation *done = [self expectationWithDescription:@"Replacement recovered the batch"];
        __block NSUInteger reads = 0, deletes = 0;
        store.didRead = ^{ reads++; };
        store.didDelete = ^{ deletes++; if (reads == 2) [done fulfill]; };
        __weak FTCrash *weakCrash = crash;
        [first setIssueDataProvider:^NSDictionary *(FTIssueInfo *issue) {
            if (issue.occurredAtNanoseconds == 1704067207000000000LL) {
                [weakCrash setValue:writerB forKey:@"writer"];
                [weakCrash setValue:second forKey:@"crashReportWrapper"];
                [weakCrash sendCrashReport];
            }
            return nil;
        }];
        [crash sendCrashReport];
        [self waitForExpectations:@[done] timeout:3];
        XCTAssertEqual(deletes, 1u);
        XCTAssertEqual(writerA.records.count, 0u);
        XCTAssertEqualObjects([writerB.records valueForKey:@"source"], (@[@"error"]));
        XCTAssertEqualObjects(times, (enabled.boolValue ? @[@1704067206000000000LL, @1704067207000000000LL] : @[]));
    }
}

- (void)testRestartDuringCrashReadLeavesReportForNextInstallation {
    FTCrash *crash = [FTCrash new];
    FTMetricReportStore *store = [FTMetricReportStore new];
    [crash setValue:store forKey:@"reportStore"];
    store.pending = @[[self crashWithID:@"A" timestamp:@"2024-01-01T00:00:00Z"]];
    FTCrashReportWrapper *first = [FTCrashReportWrapper new], *second = [FTCrashReportWrapper new];
    NSObject *writerA = [NSObject new], *writerB = [NSObject new];
    [crash setValue:writerA forKey:@"writer"];
    [crash setValue:first forKey:@"crashReportWrapper"];
    store.sink = first;
    __block NSUInteger reads = 0;
    XCTestExpectation *done = [self expectationWithDescription:@"Second installation completed recovery"];
    __weak FTCrash *weakCrash = crash;
    __weak FTMetricReportStore *weakStore = store;
    store.didRead = ^{
        if (++reads != 1) return;
        [weakCrash setValue:writerB forKey:@"writer"];
        [weakCrash setValue:second forKey:@"crashReportWrapper"];
        weakStore.sink = second;
        [weakCrash sendCrashReport];
    };
    __block NSUInteger deliveries = 0;
    second.onCrashRecovered = ^(FTFatalErrorContextModel *context, int64_t time) {
        XCTAssertEqual(reads, 2u);
        deliveries++;
    };
    store.didDelete = ^{
        XCTAssertEqual(reads, 2u);
        if (reads == 2) [done fulfill];
    };
    [crash sendCrashReport];
    [self waitForExpectations:@[done] timeout:3];
    XCTAssertEqual(deliveries, 1u);
    XCTAssertNotNil(writerA);
    XCTAssertNotNil(writerB);
}

- (void)testCrashProviderDeduplicatesWithinEachBatchWithAndWithoutRecoveryHandler {
    NSString *time = @"2024-01-01T00:00:00.000000Z";
    NSArray *reports = @[[self crashWithID:@"A" timestamp:time], [self crashWithID:@"B" timestamp:time],
                         [self crashWithID:@"A" timestamp:time], [self crashWithID:nil timestamp:time],
                         [self crashWithID:nil timestamp:time]];
    for (NSNumber *enabled in @[@NO, @YES]) {
        FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
        __block NSUInteger issues = 0, recoveries = 0;
        [parser setIssueDataProvider:^NSDictionary *(FTIssueInfo *issue) { issues++; return nil; }];
        if (enabled.boolValue) parser.onCrashRecovered = ^(FTFatalErrorContextModel *context, int64_t time) { recoveries++; };
        for (NSUInteger batch = 1; batch <= 2; batch++) {
            [parser filterReports:reports onCompletion:nil];
            XCTAssertEqual(issues, 3 * batch);
            XCTAssertEqual(recoveries, enabled.boolValue ? 3 * batch : 0);
        }
    }
}

- (void)testCrashTimestampPreservesMicroseconds {
    FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
    NSMutableArray *issues = [NSMutableArray array], *recoveries = [NSMutableArray array];
    [parser setIssueDataProvider:^NSDictionary *(FTIssueInfo *issue) {
        [issues addObject:@(issue.occurredAtNanoseconds)];
        return nil;
    }];
    parser.onCrashRecovered = ^(FTFatalErrorContextModel *context, int64_t time) { [recoveries addObject:@(time)]; };
    [parser filterReports:@[[self crashWithID:@"A" timestamp:@"2024-01-01T00:00:00.123456Z"],
                            [self crashWithID:@"B" timestamp:@"2024-01-01T00:00:00.123999Z"],
                            [self crashWithID:@"C" timestamp:@"2024-01-01T00:00:01.000001Z"]]
              onCompletion:nil];
    NSArray *expected = @[@1704067200123456000LL, @1704067200123999000LL, @1704067201000001000LL];
    XCTAssertEqualObjects(recoveries, expected);
    XCTAssertEqualObjects(issues, expected);
}

- (void)testUnsampledCrashReportKeepsHistoricalTimestampAndPlatform {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"current"];
    config.rumMetrics = FTRumMetricStability;
    config.enableTrackAppCrash = YES;
    config.crashMonitoring = 0;
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTCrashReportWrapper *installed = [[FTCrash shared] valueForKey:@"crashReportWrapper"];
    FTCrashRecoveryHandler recovered = installed.onCrashRecovered;
    XCTAssertNotNil(recovered);
    if (!recovered) return;
    // Parse synthetic reports separately from the shared startup recovery queue.
    FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
    __block NSUInteger recoveries = 0;
    parser.onCrashRecovered = ^(FTFatalErrorContextModel *context, int64_t time) {
        recoveries++;
        recovered(context, time);
    };
    FTFatalErrorContextModel *saved = [[FTFatalErrorContextModel alloc] initWithAppState:@"startup"
        lastSessionState:nil lastViewContext:nil dynamicContext:nil globalAttributes:@{} errorMonitorInfo:@{}];
    saved.metricTags = @{@"app_id":@"previous", @"version":@"1.0", @"userid":@"previous-user", @"device_uuid":@"previous-device",
                         @"new_preset":@"unknown", @"platform":@"old", @"os":@"savedOS", @"os_version":@"15.1", @"service":@"previous-service"};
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
        XCTAssertEqual(recoveries, 1u);
    }];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    XCTAssertEqual(recoveries, 1u);
    NSString *prefix = [NSString stringWithFormat:@"rum_metrics,app_id=previous,device_uuid=previous-device,os=savedOS,os_version=15.1,platform=%@,service=previous-service,userid=previous-user,version=1.0 crash=1i ", expectedPlatform];
    NSString *line = [prefix stringByAppendingString:@"1704067200000000000"];
    XCTAssertEqualObjects(rows.firstObject.data, line);
    FTRequest *request = [FTRequest createRequestWithEvents:rows type:FT_DATA_TYPE_METRIC];
    NSURLRequest *wire = [request adaptedRequest:[NSMutableURLRequest requestWithURL:request.absoluteURL]];
    XCTAssertEqualObjects([[NSString alloc] initWithData:wire.HTTPBody encoding:NSUTF8StringEncoding], line);

    // Different reports can have the same formatted time. A repeated ID counts only once.
    NSMutableArray *batch = [NSMutableArray array];
    for (NSString *identifier in @[@"one", @"two", @"one"]) {
        NSMutableDictionary *copy = [report mutableCopy];
        copy[FTCrashField_Report] = @{FTCrashField_Version:@3, FTCrashField_ID:identifier,
                                      FTCrashField_Timestamp:@"2024-01-01T00:00:01.000000Z"};
        [batch addObject:[FTCrashReportDictionary reportWithValue:copy]];
    }
    [parser filterReports:batch onCompletion:nil];
    XCTAssertEqual(recoveries, 3u);
    NSArray<FTRecordModel *> *allRows = [self metricTestRecords];
    XCTAssertEqual(allRows.count, 3u);
    NSString *second = [prefix stringByAppendingString:@"1704067201000000000"];
    for (NSUInteger index = 1; index < allRows.count; index++) {
        XCTAssertEqualObjects(allRows[index].data, second);
    }
    NSMutableDictionary *legacy = [report mutableCopy];
    legacy[FTCrashField_User] = @{@"appState": @"startup"};
    [parser filterReports:@[[FTCrashReportDictionary reportWithValue:legacy],
                            [self crashWithID:@"invalid-time" timestamp:@"invalid"]] onCompletion:nil];
    XCTAssertEqual(recoveries, 5u);
    XCTAssertEqual([self metricTestRecords].count, 3u);
    [FTSDKAgent shutDown];
    XCTAssertNil(installed.onCrashRecovered);
}

- (void)testLongTaskMetricsUseStrictThresholdsAndSavedTags {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.sessionSamplingRate = 0;
    config.rumMetrics = FTRumMetricStability;
    config.enableTrackAppANR = YES;
    [config setEnableTrackAppFreeze:YES freezeDurationMs:250];
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    XCTAssertNotNil(deps.onLongTaskInterval);
    if (!deps.onLongTaskInterval) return;
    FTFatalErrorContextModel *context = deps.fatalErrorContext.currentContextModel;
    XCTAssertEqual(context.metricFreezeThresholdNs, 250000000LL);
    context.metricTags = @{@"app_id":@"saved", @"new_preset":@"selected"};
    deps.onLongTaskInterval(context, 100, 250000000LL);
    deps.onLongTaskInterval(context, 200, 250000001LL);
    deps.onLongTaskInterval(context, 300, 5000000000LL);
    deps.onLongTaskInterval(context, 400, 5000000001LL);
    context.metricFreezeThresholdNs = 0;
    deps.onLongTaskInterval(context, 500, 5000000001LL);
    context.metricTags = nil;
    deps.onLongTaskInterval(context, 600, 5000000001LL);
    NSString *prefix = [NSString stringWithFormat:@"rum_metrics,app_id=saved,new_preset=selected,platform=%@ ", expectedPlatform];
    NSArray *expected = @[[prefix stringByAppendingString:@"long_task=1i 200"],
                          [prefix stringByAppendingString:@"long_task=1i 300"],
                          [prefix stringByAppendingString:@"anr=1i,long_task=1i 400"],
                          [prefix stringByAppendingString:@"anr=1i 500"]];
    XCTAssertEqualObjects([[self metricTestRecords] valueForKey:@"data"], expected);
}

- (void)testUnsampledANRRecoveryConsumesSnapshotOnceAfterRestart {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"new"];
    config.sessionSamplingRate = 0;
    config.sessionOnErrorSamplingRate = 0;
    config.rumMetrics = FTRumMetricStability;
    config.enableTrackAppANR = YES;
    [config setEnableTrackAppFreeze:YES freezeDurationMs:7000];
    __block NSUInteger calls = 0;
    config.issueDataProvider = ^NSDictionary *(FTIssueInfo *issue) {
        XCTAssertTrue(issue.isHistorical);
        XCTAssertEqual(issue.category, FTIssueCategoryANR);
        XCTAssertEqual(issue.occurredAtNanoseconds, 1797811200000000001LL);
        calls++;
        return nil;
    };
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    FTFatalErrorContextModel *saved = deps.fatalErrorContext.currentContextModel;
    saved.metricFreezeThresholdNs = 250000000;
    saved.metricTags = @{@"app_id":@"original", @"version":@"1.0", @"device_uuid":@"D1", @"userid":@"U1",
                         @"new_preset":@"unknown"};
    FTLongTaskActiveEvent *event = [[FTLongTaskActiveEvent alloc] initWithStartTimeNs:1797811200000000001LL
        freezeDurationMs:250 appState:@"run"];
    event.effectiveDurationNs = 6000000000LL;
    event.lastObservedTimeNs = 1797811206000000001LL;
    [event updateErrorContext:saved];
    // A delayed stack capture refreshes the details after the user switches.
    saved.metricTags = @{@"app_id":@"original", @"device_uuid":@"D1", @"userid":@"U2"};
    [event updateErrorContext:saved];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    FTLongTaskANRDataStore *live = [FTLongTaskANRDataStore new];
    live.dataStorePath = path;
    [live writeANRData:event.anrData];
    dispatch_sync(live.queue, ^{});
    XCTAssertTrue([NSFileManager.defaultManager fileExistsAtPath:path]);
    FTANRProcessor *processor = [[FTANRProcessor alloc] initWithDependencies:deps
        backtraceReporting:FTCrash.shared.backtraceReporting ignoreBackgroundLongTaskAndANR:YES];
    processor.dataStore.dataStorePath = path;
    [processor reportPreviousANRIfFound];
    dispatch_sync(processor.dataStore.queue, ^{});
    XCTAssertEqual(calls, 1u);
    XCTAssertFalse([NSFileManager.defaultManager fileExistsAtPath:path]);
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    XCTAssertEqual(rows.count, 1u);
    NSString *line = [NSString stringWithFormat:@"rum_metrics,app_id=original,device_uuid=D1,platform=%@,userid=U1,version=1.0 anr=1i,long_task=1i 1797811200000000001", expectedPlatform];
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
- (void)testAppKitViewTrackingFollowsCurrentConfigAcrossRestarts {
    for (NSNumber *enabled in @[@YES, @NO, @YES]) {
        [self startMetricTestSDK];
        FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
        config.sessionSamplingRate = 100;
        config.enableTraceUserView = enabled.boolValue;
        config.enableTraceUserAction = YES;
        config.rumMetrics = FTRumMetricVital;
        [FTSDKAgent.sharedInstance startRumWithConfigOptions:config];
        FTRUMDependencies *deps = [FTGlobalRumManager.sharedInstance valueForKey:@"dependencies"];
        FTMetricTestWindow *window = [[FTMetricTestWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 120)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
        if (!enabled.boolValue) [FTGlobalRumManager.sharedInstance startViewWithName:@"manual"];
        [window becomeKeyWindow];
        [FTSDKAgent.sharedInstance syncProcess];
        NSString *expected = enabled.boolValue ? NSStringFromClass(window.class) : @"manual";
        XCTAssertEqualObjects(deps.linkRUMSessionContext[FT_KEY_VIEW_NAME], expected);
        [window resignKeyWindow];
        [FTSDKAgent.sharedInstance syncProcess];
        if (!enabled.boolValue) {
            XCTAssertEqualObjects(deps.linkRUMSessionContext[FT_KEY_VIEW_NAME], @"manual");
            XCTAssertNil(FTAutoTrackHandler.sharedInstance.onWindowFirstKey);
        }
        [FTSDKAgent shutDown];
    }
}

- (void)testAppKitSampledViewPreservesLongFirstKeyDuration {
    [self startMetricTestSDK];
    FTRumConfig *config = [[FTRumConfig alloc] initWithAppid:@"A"];
    config.sessionSamplingRate = 100;
    config.enableTraceUserView = YES;
    config.enableTraceUserViewLoadingTime = YES;
    config.rumMetrics = FTRumMetricVital;
    [[FTSDKAgent sharedInstance] startRumWithConfigOptions:config];
    FTMetricTestWindow *window = [[FTMetricTestWindow alloc] initWithContentRect:NSMakeRect(0, 0, 160, 120)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:YES];
    window.fixedFirstKey = [NSDate dateWithTimeIntervalSince1970:1797811200];
    window.datakit_viewLoadStartTime = [window.fixedFirstKey dateByAddingTimeInterval:-2.5];
    [window becomeKeyWindow];
    NSArray<FTRecordModel *> *rows = [self metricTestRecords];
    FTRUMDependencies *deps = [[FTGlobalRumManager sharedInstance] valueForKey:@"dependencies"];
    NSDictionary *view = deps.fatalErrorContext.currentContextModel.lastViewContext;
    XCTAssertEqualObjects(view[@"fields"][@"loading_time"], @2500000000LL);
    XCTAssertEqual(rows.count, 1u);
    XCTAssertTrue([rows.firstObject.data hasSuffix:@" loading_time=2500000000i 1797811200000000000"]);
    [window resignKeyWindow];
}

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
    XCTAssertNotNil([FTAutoTrackHandler sharedInstance].onWindowFirstKey);
    [FTSDKAgent.sharedInstance bindUserWithUserID:@"window-user"];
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
    [self fieldsForRumMetricWithDefaultTags:rows.firstObject.data];
    XCTAssertTrue([rows.firstObject.data containsString:@",userid=window-user,"]);
    XCTAssertTrue([rows.firstObject.data hasSuffix:@" loading_time=2500000000i 1797811200000000000"]);
    [FTSDKAgent.sharedInstance unbindUser];
    [FTSDKAgent shutDown];
    XCTAssertNil([FTAutoTrackHandler sharedInstance].onWindowFirstKey);
}
#else
- (void)syncViewAndDisplay:(FTRUMManager *)manager {
    [manager syncProcess];
    // Drain main after rumQueue has requested all subscription changes.
    XCTestExpectation *ready = [self expectationWithDescription:@"Display subscriptions applied"];
    dispatch_async(dispatch_get_main_queue(), ^{ [ready fulfill]; });
    [self waitForExpectations:@[ready] timeout:2];
}

- (void)checkSharedViewFPSWithErrorSampling:(BOOL)errorSampling {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:errorSampling ? 0 : 100
                                           errorRate:errorSampling ? 100 : 0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.caching, errorSampling);
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [recorder sendFPS:64];
    XCTAssertEqual(recorder.sampleCount, 1);
    [recorder sendFPS:32];
    XCTAssertEqual(recorder.sampleCount, 2);
    [manager stopView];
    [manager syncProcess];
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @48.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@48.0, @"fps_mini":@32.0}]));
    [manager shutDown];
}

- (void)testSampledViewRecordsEachFPSFrameOnce {
    [self checkSharedViewFPSWithErrorSampling:NO];
}

- (void)testErrorSampledViewRecordsEachFPSFrameOnce {
    [self checkSharedViewFPSWithErrorSampling:YES];
}

- (void)testAutomaticViewSwitchIgnoresLateStop {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
    [manager stopViewWithViewID:@"A" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [recorder sendFPS:32];
    [manager stopView];
    [manager stopView];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    XCTAssertEqualObjects(recorder.lastView.tags[@"view_id"], @"B");
    XCTAssertEqualObjects(recorder.lastView.fields[@"is_active"], @NO);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @32.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@64.0, @"fps_mini":@64.0},
                                              @{@"fps_avg":@32.0, @"fps_mini":@32.0}]));
    [manager shutDown];
}

- (void)completePendingResource:(FTRUMManager *)manager {
    [manager stopResourceWithKey:@"pending"];
    FTResourceContentModel *content = [FTResourceContentModel new];
    content.url = [NSURL URLWithString:@"https://example.invalid/resource"];
    content.httpMethod = @"GET";
    content.httpStatusCode = 200;
    [manager addResourceWithKey:@"pending" metrics:nil content:content];
    [manager syncProcess];
}

- (void)testRenewalNeverPublishesThePreviousSessionsView {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    recorder.fatalContext = context;
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager startResourceWithKey:@"pending"];
    [self completePendingResource:manager];
    FTFatalErrorContextModel *original = context.currentContextModel;
    XCTAssertEqualObjects(original.lastViewContext[@"fields"][@"fps_avg"], @64.0);

    NSMutableArray<NSDictionary *> *published = [NSMutableArray array];
    context.onChange = ^(NSDictionary *snapshot) { [published addObject:snapshot]; };
    [manager updateSampleRate:0 sessionOnErrorSampleRate:100];
    [self syncViewAndDisplay:manager];
    FTFatalErrorContextModel *renewed = context.currentContextModel;
    XCTAssertNotEqualObjects(renewed.lastSessionState.session_id, original.lastSessionState.session_id);
    XCTAssertNil(renewed.lastViewContext);
    XCTAssertGreaterThan(published.count, 0u);
    for (NSDictionary *snapshot in published) {
        XCTAssertNil(snapshot[@"lastViewContext"]);
    }
    context.onChange = nil;
    [recorder sendFPS:32];
    [manager startResourceWithKey:@"pending"];
    [self completePendingResource:manager];
    NSDictionary *fresh = context.currentContextModel.lastViewContext;
    XCTAssertEqualObjects(fresh[@"tags"][@"session_id"], renewed.lastSessionState.session_id);
    XCTAssertEqualObjects(fresh[@"fields"][@"fps_avg"], @32.0);
    [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
    [manager stopViewWithViewID:@"A" property:nil];
    [manager syncProcess];
    XCTAssertNil(context.currentContextModel.lastViewContext);
    [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
    [manager syncProcess];
    XCTAssertNil(context.currentContextModel.toDictionary[@"lastViewContext"]);
    [manager shutDown];
}

- (void)testCrashAndANRRecoveryOnlyCarryFPSOnTheMatchingView {
    FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    FTRUMSessionState *session = [FTRUMSessionState new];
    [context setLastSessionState:session];
    [context setLastViewContext:@{@"tags":@{@"view_id":@"A", @"session_id":session.session_id},
                                 @"fields":@{@"fps_avg":@48.0, @"fps_mini":@32.0},
                                 @"time":@1704067199000000000LL}];
    FTRUMSessionState *updated = [session copy];
    updated.session_error_timestamp = 1704067200000000000LL;
    [context setLastSessionState:updated];
    FTFatalErrorContextModel *sameSession = context.currentContextModel;
    [context setLastSessionState:[FTRUMSessionState new]];
    FTFatalErrorContextModel *nextSession = context.currentContextModel;
    for (FTFatalErrorContextModel *snapshot in @[sameSession, nextSession]) {
        BOOL hasView = snapshot == sameSession;
        NSMutableDictionary *input = [[self crashWithID:@"crash" timestamp:@"2024-01-01T00:00:07.000000Z"].value mutableCopy];
        input[FTCrashField_User] = snapshot.toDictionary;
        __block NSArray<FTCrashReportRUMModel *> *crash;
        [[FTCrashReportWrapper new] filterReports:@[[FTCrashReportDictionary reportWithValue:input]]
                                     onCompletion:^(NSArray *reports, NSError *error) { crash = reports; }];
        XCTAssertEqualObjects([crash valueForKeyPath:@"value.source"], (hasView ? @[@"view", @"error"] : @[@"error"]));
        RUMModel *error = crash.lastObject.value;
        XCTAssertEqualObjects(error.tags[@"session_id"], snapshot.lastSessionState.session_id);
        XCTAssertEqualObjects(error.tags[@"view_id"], hasView ? @"A" : nil);
        XCTAssertNil(error.fields[@"fps_avg"]);
        XCTAssertNil(error.fields[@"fps_mini"]);

        FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
        recorder.recovered = [NSMutableArray array];
        FTRUMDependencies *deps = [FTRUMDependencies new];
        deps.writer = recorder;
        FTANRProcessor *processor = [[FTANRProcessor alloc] initWithDependencies:deps
            backtraceReporting:FTCrash.shared.backtraceReporting ignoreBackgroundLongTaskAndANR:YES];
        FTLongTaskActiveEvent *event = [[FTLongTaskActiveEvent alloc] initWithStartTimeNs:1704067200000000000LL
            freezeDurationMs:250 appState:@"run"];
        event.effectiveDurationNs = 6000000000LL;
        event.lastObservedTimeNs = event.startTimeNs + event.effectiveDurationNs;
        [event updateErrorContext:snapshot];
        XCTAssertEqual([processor reportANRData:event.anrData], event.startTimeNs);
        XCTAssertEqualObjects([recorder.recovered valueForKey:@"source"],
                              (hasView ? @[@"view", @"long_task", @"error"] : @[@"long_task", @"error"]));
        for (FTRUMWriteData *record in recorder.recovered) {
            XCTAssertEqualObjects(record.tags[@"session_id"], snapshot.lastSessionState.session_id);
            if ([record.source isEqualToString:@"view"]) continue;
            XCTAssertNil(record.fields[@"fps_avg"]);
            XCTAssertNil(record.fields[@"fps_mini"]);
        }
        if (hasView) {
            XCTAssertEqualObjects(crash.firstObject.value.fields[@"fps_avg"], @48.0);
            XCTAssertEqualObjects(crash.firstObject.value.fields[@"fps_mini"], @32.0);
            XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @48.0);
            XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
        }
        [processor.dataStore shutDown];
    }
}

- (void)testQueuedStartAndStopLeaveNoFPSSubscription {
    XCTAssertTrue(NSThread.isMainThread);
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    dispatch_group_t started = dispatch_group_create();
    dispatch_group_async(started, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [manager startViewWithName:@"one" property:nil trackingType:FTRUMViewTrackingTypeAutomatic];
    });
    // Stop on main before the queued registration can run. The resource keeps the helper alive.
    XCTAssertEqual(dispatch_group_wait(started, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
    [manager startResourceWithKey:@"pending"];
    [manager stopView];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    [recorder sendFPS:16];
    [recorder sendFPS:32];
    [self completePendingResource:manager];
    XCTAssertEqualObjects(recorder.lastView.fields[@"view_resource_count"], @1);
    XCTAssertNil(recorder.lastView.fields[@"fps_avg"]);
    XCTAssertNil(recorder.lastView.fields[@"fps_mini"]);
    XCTAssertEqual(recorder.points.count, 0u);
    [manager shutDown];
}

- (void)testOriginalViewIDStopsRenewedDetailFPS {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:0 errorRate:100 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
    [self syncViewAndDisplay:manager];
    __block NSString *renewedID;
    [manager getLinkRUMDataWithCompletion:^(NSDictionary *context) { renewedID = context[@"view_id"]; }];
    [manager syncProcess];
    XCTAssertNotNil(renewedID);
    XCTAssertNotEqualObjects(renewedID, @"A");
    [manager stopViewWithViewID:@"unrelated" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 2u);
    [recorder sendFPS:32];
    [manager stopViewWithViewID:@"A" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    XCTAssertEqualObjects(recorder.lastView.tags[@"view_id"], renewedID);
    XCTAssertEqualObjects(recorder.lastView.fields[@"is_active"], @NO);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @32.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@48.0, @"fps_mini":@32.0}]));
    [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
    [manager stopViewWithViewID:@"A" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqualObjects(recorder.lastView.tags[@"view_id"], @"B");
    XCTAssertEqualObjects(recorder.lastView.fields[@"is_active"], @YES);
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [manager stopView];
    [manager shutDown];
}

- (void)testImplicitStopAfterFallbackClosesOriginalWindow {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:0 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
    [manager addAction:@"tap" actionType:@"click" property:nil];
    [manager stopView];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    [recorder sendFPS:16];
    [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@64, @"fps_mini":@64}]));
    [manager shutDown];
}

- (void)testSharedFPSFreezesBeforeMetricDelivery {
    [self startMetricTestSDK];
    [FTSDKAgent.sharedInstance startRumWithConfigOptions:[[FTRumConfig alloc] initWithAppid:@"A"]];
    [FTSDKAgent.sharedInstance bindUserWithUserID:@"fps-user"];
    NSString *device = FTPresetProperty.sharedInstance.rumTags[@"device_uuid"];
    XCTAssertTrue(device.length > 0);
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    FTReadWriteHelper<FTMonitorValue *> *helper = recorder.subscribers.firstObject;
    FTRUMDependencies *deps = [manager valueForKey:@"rumDependencies"];
    [FTSDKAgent.sharedInstance unbindUser];
    deps.viewMetric = ^(NSDictionary *fields, int64_t time, NSDictionary *tags) {
        XCTAssertEqualObjects(tags[@"userid"], @"fps-user");
        XCTAssertEqualObjects(tags[@"device_uuid"], device);
        [recorder.points addObject:fields];
        // A frame was already in flight when main received the unsubscribe.
        [helper concurrentWrite:^(FTMonitorValue *value) { [value addSample:32]; }];
    };
    [manager stopView];
    [manager syncProcess];
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@64, @"fps_mini":@64}]));
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @64);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @64);
    [manager shutDown];
}

- (void)testBackgroundDuringSamplingGapClosesOnlyAutomaticView {
    for (NSNumber *manual in @[@YES, @NO]) {
        FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
        FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
        id<FTAppLifeCycleDelegate> history = [manager valueForKeyPath:@"rumDependencies.appStateHistory"];
        [history applicationDidBecomeActive];
        if (manual.boolValue) {
            [manager startViewWithName:@"manual" property:nil];
        } else {
            [manager startViewWithViewID:@"A" viewName:@"automatic" property:nil];
        }
        [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
        [self syncViewAndDisplay:manager];
        [history applicationDidEnterBackground];
        [history applicationDidBecomeActive];
        [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
        [manager addAction:@"tap" actionType:@"click" property:nil];
        [self syncViewAndDisplay:manager];
        XCTAssertEqualObjects(recorder.lastView.tags[FT_KEY_VIEW_NAME], (manual.boolValue ? @"manual" : @"RootView"));
        [manager shutDown];
    }
}

- (void)testDroppedSessionDoesNotTransferPageProperties {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:NO];
    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    [manager startViewWithViewID:@"A" viewName:@"one" property:@{@"page_owner":@"A"}];
    [manager syncProcess];
    XCTAssertEqualObjects(dependencies.lastViewUserCustomDatas[@"page_owner"], @"A");
    [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
    [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
    [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
    [manager syncProcess];
    XCTAssertEqualObjects(dependencies.linkRUMSessionContext[FT_KEY_VIEW_NAME], @"two");
    XCTAssertNil(dependencies.lastViewUserCustomDatas[@"page_owner"]);
    [manager shutDown];
}

- (void)testSamplingRestoresOpenPageWithoutRevivingClosedPages {
    for (NSNumber *metrics in @[@NO, @YES]) {
        FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
        FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:metrics.boolValue];
        manager.appState = FTAppStateRun;
        [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
        [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
        [self syncViewAndDisplay:manager];
        XCTAssertEqual(recorder.subscribers.count, metrics.boolValue ? 1u : 0u);
        [manager updateViewLoadingTime:@32000000];
        [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
        [manager addAction:@"tap" actionType:@"click" property:nil];
        [self syncViewAndDisplay:manager];
        XCTAssertEqualObjects(recorder.lastView.tags[FT_KEY_VIEW_NAME], @"one");
        XCTAssertEqualObjects(recorder.lastView.fields[FT_KEY_LOADING_TIME], @32000000);
        [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
        [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
        [manager stopViewWithViewID:@"A" property:nil];
        [manager updateSampleRate:0 sessionOnErrorSampleRate:100];
        [manager addAction:@"tap" actionType:@"click" property:nil];
        [manager syncProcess];
        XCTAssertEqualObjects(recorder.lastView.tags[FT_KEY_VIEW_NAME], @"two");
        [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
        [manager stopView];
        [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
        [manager addAction:@"tap" actionType:@"click" property:nil];
        [manager syncProcess];
        XCTAssertEqualObjects(recorder.lastView.tags[FT_KEY_VIEW_NAME], @"RootView");
        [manager shutDown];
    }
}

- (void)testUnsampledRenewalKeepsOnlyMetricFPS {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager updateSampleRate:0 sessionOnErrorSampleRate:0];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [recorder sendFPS:32];
    XCTAssertEqual(recorder.sampleCount, 2);
    [manager stopView];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [recorder sendFPS:16];
    XCTAssertEqual(recorder.sampleCount, 1);
    [manager stopView];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@48.0, @"fps_mini":@32.0},
                                             @{@"fps_avg":@16.0, @"fps_mini":@16.0}]));
    [manager shutDown];
}

- (void)checkLateResourceFPSWithMetrics:(BOOL)metrics manual:(BOOL)manual renewed:(BOOL)renewed {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:metrics];
    if (manual) {
        [manager startViewWithName:@"manual" property:nil];
    } else {
        [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    }
    if (renewed) [manager updateSampleRate:0 sessionOnErrorSampleRate:100];
    [manager startResourceWithKey:@"pending"];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager stopView];
    [manager syncProcess];
    XCTAssertEqualObjects(recorder.lastView.fields[@"is_active"], @NO);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @64.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"view_resource_count"], @0);
    // A frame can arrive before main applies the removal.
    [recorder sendFPS:32];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    [recorder sendFPS:16];
    [self completePendingResource:manager];
    XCTAssertEqualObjects(recorder.lastView.fields[@"view_resource_count"], @1);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @64.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @64.0);
    NSArray *expected = metrics && !manual ? @[@{@"fps_avg":@64.0, @"fps_mini":@64.0}] : @[];
    XCTAssertEqualObjects(recorder.points, expected);
    [manager shutDown];
}

- (void)testLateResourcePreservesCompletedViewFPS {
    [self checkLateResourceFPSWithMetrics:YES manual:NO renewed:NO];
}

- (void)testLateResourcePreservesManualViewFPS {
    [self checkLateResourceFPSWithMetrics:YES manual:YES renewed:NO];
}

- (void)testLateResourcePreservesRUMOnlyViewFPS {
    [self checkLateResourceFPSWithMetrics:NO manual:NO renewed:NO];
}

- (void)testLateResourcePreservesRenewedViewFPS {
    [self checkLateResourceFPSWithMetrics:YES manual:NO renewed:YES];
}

- (void)testViewReplacementFreezesFPSBeforeMainQueueUnsubscribes {
    XCTAssertTrue(NSThread.isMainThread);
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithName:@"manual" property:nil];
    [manager startResourceWithKey:@"pending"];
    [self syncViewAndDisplay:manager];
    NSString *manualID = recorder.lastView.tags[@"view_id"];
    [recorder sendFPS:64];
    [manager startViewWithViewID:@"B" viewName:@"two" property:nil];
    [manager syncProcess];
    // Deliver a frame and finish the old resource before main drains the queued removal.
    [recorder sendFPS:8];
    [self completePendingResource:manager];
    XCTAssertEqualObjects(recorder.lastView.tags[@"view_id"], manualID);
    XCTAssertEqualObjects(recorder.lastView.fields[@"is_active"], @NO);
    XCTAssertEqualObjects(recorder.lastView.fields[@"view_resource_count"], @1);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @64.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @64.0);
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [recorder sendFPS:16];
    [manager stopView];
    [manager syncProcess];
    XCTAssertEqualObjects(recorder.lastView.tags[@"view_id"], @"B");
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @16.0);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@16.0, @"fps_mini":@16.0}]));
    [manager shutDown];
}

- (void)testRenewedSessionStartsFreshDetailFPS {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:0 errorRate:100 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager updateSampleRate:100 sessionOnErrorSampleRate:0];
    [self syncViewAndDisplay:manager];
    XCTAssertFalse(recorder.caching);
    XCTAssertEqual(recorder.subscribers.count, 2u);
    [recorder sendFPS:32];
    [manager stopView];
    [manager syncProcess];
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @32.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@48.0, @"fps_mini":@32.0}]));
    [manager shutDown];
}

- (void)testManualViewOwnsItsFPSAfterAutomaticViewEnds {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"automatic" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager startViewWithName:@"manual" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 1u);
    [recorder sendFPS:32];
    XCTAssertEqual(recorder.sampleCount, 1);
    [manager stopView];
    [manager syncProcess];
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @32.0);
    XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@64.0, @"fps_mini":@64.0}]));
    [manager shutDown];
}

- (void)testViewFPSWithOnlyOneConsumer {
    for (NSNumber *metrics in @[@NO, @YES]) {
        FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
        FTRUMManager *manager = [recorder managerWithRate:metrics.boolValue ? 0 : 100
                                               errorRate:0 metrics:metrics.boolValue];
        [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
        [self syncViewAndDisplay:manager];
        XCTAssertEqual(recorder.subscribers.count, 1u);
        [recorder sendFPS:32];
        XCTAssertEqual(recorder.sampleCount, 1);
        [manager stopView];
        [manager syncProcess];
        if (metrics.boolValue) {
            XCTAssertNil(recorder.lastView);
            XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@32.0, @"fps_mini":@32.0}]));
        } else {
            XCTAssertEqualObjects(recorder.lastView.fields[@"fps_avg"], @32.0);
            XCTAssertEqualObjects(recorder.lastView.fields[@"fps_mini"], @32.0);
            XCTAssertEqual(recorder.points.count, 0u);
        }
        [manager shutDown];
    }
}

- (void)testViewFPSBackgroundSubscriptionsFollowMainQueueOrder {
    XCTAssertTrue(NSThread.isMainThread);
    FTDisplayRateMonitor *display = [FTDisplayRateMonitor new];
    FTReadWriteHelper<FTMonitorValue *> *item = [[FTReadWriteHelper alloc] initWithValue:[FTMonitorValue new]];
    FTMetricTestFrame *frame = [FTMetricTestFrame new];
    frame.timestamp = 1;
    [display displayLink:frame];
    XCTestExpectation *finished = [self expectationWithDescription:@"Main queue processed frames"];
    dispatch_group_t submitted = dispatch_group_create();
    dispatch_group_async(submitted, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            frame.timestamp += 1.0/16;
            [display displayLink:frame];
        });
        [display addMonitorItem:item];
        dispatch_async(dispatch_get_main_queue(), ^{
            frame.timestamp += 1.0/64;
            [display displayLink:frame];
        });
        [display removeMonitorItem:item];
        dispatch_async(dispatch_get_main_queue(), ^{
            frame.timestamp += 1.0/32;
            [display displayLink:frame];
            [finished fulfill];
        });
    });
    // Both background calls must return before the main thread processes any frame.
    XCTAssertEqual(dispatch_group_wait(submitted, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
    [self waitForExpectations:@[finished] timeout:2];
    FTMonitorValue *value = item.currentValue;
    XCTAssertEqual(value.sampleValueCount, 1);
    XCTAssertEqual(value.meanValue, 64.0);
    XCTAssertEqual(value.minValue, 64.0);
}

- (void)testViewFPSFollowsQueuedLifecycleWhenRUMIsDelayed {
    XCTAssertTrue(NSThread.isMainThread);
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:0 errorRate:0 metrics:YES];
    dispatch_queue_t queue = [manager valueForKey:@"rumQueue"];
    dispatch_suspend(queue);
    @try {
        [manager onCreateView:@"one" loadTime:@12000000];
        [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
        XCTAssertEqual(recorder.subscribers.count, 0u);
        [recorder sendFPS:64];
        [manager updateViewLoadingTime:@24000000];
        [manager stopView];
    } @finally {
        dispatch_resume(queue);
    }
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    XCTAssertEqualObjects(recorder.points, (@[@{@"loading_time":@12000000}]));
    [manager shutDown];
}

- (void)testViewFPSUsesOneCompletedWindow {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:0 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"view" viewName:@"page" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager stopViewWithViewID:@"other" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:32];
    [manager stopView];
    [manager stopViewWithViewID:@"view" property:nil];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    XCTAssertNil(recorder.lastView);
    XCTAssertEqualObjects(recorder.points, (@[@{@"fps_avg":@48.0, @"fps_mini":@32.0}]));
    [manager shutDown];
}

- (void)testBackgroundEndsUnsampledAutomaticViewMetrics {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:0 errorRate:0 metrics:YES];
    id<FTAppLifeCycleDelegate> history = [manager valueForKeyPath:@"rumDependencies.appStateHistory"];
    [history applicationDidBecomeActive];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [manager updateViewLoadingTime:@0];
    [manager updateViewLoadingTime:@32000000];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [history applicationDidEnterBackground];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    [recorder sendFPS:16];
    [manager updateViewLoadingTime:@48000000];
    [manager stopView];
    [manager syncProcess];
    XCTAssertNil(recorder.lastView);
    XCTAssertEqualObjects(recorder.points, (@[@{@"loading_time":@32000000},
                                              @{@"fps_avg":@64.0, @"fps_mini":@64.0}]));
    [manager shutDown];
}

- (void)testShutdownDiscardsPendingViewMetrics {
    FTMetricFPSRecorder *recorder = [FTMetricFPSRecorder new];
    FTRUMManager *manager = [recorder managerWithRate:100 errorRate:0 metrics:YES];
    [manager startViewWithViewID:@"A" viewName:@"one" property:nil];
    [self syncViewAndDisplay:manager];
    [recorder sendFPS:64];
    [manager shutDown];
    [self syncViewAndDisplay:manager];
    XCTAssertEqual(recorder.subscribers.count, 0u);
    XCTAssertEqual(recorder.points.count, 0u);
}
#endif
@end
