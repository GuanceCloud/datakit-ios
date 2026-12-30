//
//  FTRemoteConfigTest.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2025/6/10.
//  Copyright 2025 Shanghai Guance Information Technology Co., Ltd.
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
#import <TargetConditionals.h>
#import "FTRemoteConfigurationRequest.h"
#import "FTMobileAgent.h"
#import "FTMobileAgent+Private.h"
#import "FTRemoteConfigurationProtocol.h"
#import "FTSDKConfig+Private.h"
#import "FTLoggerConfig+Private.h"
#import "FTRumConfig+Private.h"
#import "FTConstants.h"
#import "OHHTTPStubs.h"
#import "FTJSONUtil.h"
#import "FTRemoteConfigManager.h"
#import "FTLogger.h"
#import "FTTrackDataManager+Test.h"
#import "FTDataUploadWorker.h"
#import "FTHTTPClient.h"
#import "FTInternalConstants.h"
#import "XCTestCase+Utils.h"
#import "FTRemoteConfigModel+Test.h"
#import "FTRemoteConfigError.h"
#import "FTConfig+RemoteConfig.h"
#import "FTGlobalRumManager+Private.h"
#import "FTRUMManager.h"
#import "FTTrackerEventDBTool.h"
#import "FTModelHelper.h"
#import "FTNetworkInfoManager.h"
#include <float.h>
#include <math.h>

#if !TARGET_OS_TV
#import "FTSessionReplayConfig+Private.h"
#import "FTRumSessionReplay+ExternalRecorder.h"
#import "FTModuleManager.h"
#endif
@interface FTDataUploadWorker (Testing)
@property (nonatomic, assign,readonly) int uploadPageSize;
@property (nonatomic, assign,readonly) int syncSleepTime;
@property (nonatomic, strong,readonly) dispatch_queue_t networkQueue;
@end
@interface FTLogger (Testing)
@property (nonatomic, strong,readonly) NSSet *logLevelFilterSet;
@property (nonatomic, strong,readonly) dispatch_queue_t loggerQueue;
@property (nonatomic, strong,readonly) FTLoggerConfig *config;
@end
@interface FTRemoteConfigManager (Testing)
@property (atomic, assign, readonly) BOOL isFetching;
@property (nonatomic, strong) FTRemoteConfigModel *lastRemoteModel;
@property (nonatomic, strong, readonly) dispatch_queue_t cacheQueue;
- (NSDictionary *)getLastFetchedRemoteConfig;
@end

@interface FTSDKAgent (Testing) <FTRemoteConfigurationProtocol>
@end

// Keep the real shared HTTP client and deliver transport callbacks in a controlled order.
@interface FTRemoteTestTask : NSObject
@property (nonatomic, copy) void (^reply)(NSData *, NSURLResponse *, NSError *);
@property (nonatomic) BOOL resumed;
@property (nonatomic) BOOL cancelled;
@end
@implementation FTRemoteTestTask
- (void)resume { self.resumed = YES; }
- (void)cancel { self.cancelled = YES; }
- (void)deliverPageSize:(NSInteger)size {
    [self deliverContent:@{FT_R_SYNC_PAGE_SIZE:@(size)}];
}
- (void)deliverContent:(NSDictionary *)content {
    NSURL *url = [NSURL URLWithString:@"https://example.invalid/v1/env_variable"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:nil headerFields:nil];
    self.reply([NSJSONSerialization dataWithJSONObject:@{@"content":content} options:0 error:nil], response, nil);
}
@end

@interface FTRemoteTestSession : NSObject
@property (nonatomic, strong) FTRemoteTestTask *lastTask;
@property (nonatomic, copy) dispatch_block_t onCreate;
@property (nonatomic) BOOL failCreation;
@property (nonatomic) BOOL cancelled;
@end
@implementation FTRemoteTestSession
- (id)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))reply {
    if (self.failCreation) return nil;
    FTRemoteTestTask *task = [FTRemoteTestTask new];
    task.reply = reply;
    self.lastTask = task;
    if (self.onCreate) self.onCreate();
    return task;
}
- (void)invalidateAndCancel { self.cancelled = YES; }
- (void)finishTasksAndInvalidate {}
@end

@interface FTRemoteConfigTest : XCTestCase<FTRemoteConfigurationProtocol>
@property (nonatomic, strong) XCTestExpectation *expectation;
@end

@implementation FTRemoteConfigTest

- (void)setUp {
    [super setUp];
    [self resetRemoteConfigTestState];
}

- (void)tearDown {
    [OHHTTPStubs removeAllStubs];
    [self resetRemoteConfigTestState];
    [super tearDown];
}
- (void)resetRemoteConfigTestState {
    self.expectation = nil;
    [FTMobileAgent shutDown];
    [[FTRemoteConfigManager sharedInstance] shutDown];
    [self clearRemoteConfigCache];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"FT_REMOTE_CONFIG_LAST_FETCHED_TIME"];
    [[FTNetworkInfoManager sharedInstance] clearUploadInfo];
}
- (void)clearRemoteConfigCache {
    dispatch_sync(FTRemoteConfigManager.sharedInstance.cacheQueue, ^{});
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:@"FT_REMOTE_CONFIG_CACHE"];
    [defaults removeObjectForKey:@"FT_REMOTE_CONFIG"];
}
- (NSDictionary *)waitForLastFetchedRemoteConfigMatching:(BOOL (^)(NSDictionary *dict))predicate timeout:(NSTimeInterval)timeout {
    NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + timeout;
    NSDictionary *dict = nil;
    do {
        dict = [[FTRemoteConfigManager sharedInstance] getLastFetchedRemoteConfig];
        if (dict && (!predicate || predicate(dict))) {
            return dict;
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    } while ([NSDate timeIntervalSinceReferenceDate] < deadline);
    return dict;
}
- (FTRemoteTestSession *)startWithControlledTransport {
    FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:@"https://example.invalid"];
    config.remoteConfiguration = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTNetworkInfoManager.sharedInstance.setAppId(@"test-app");
    FTHTTPClient *client = FTTrackDataManager.sharedInstance.httpClient;
    [[client valueForKey:@"session"] finishTasksAndInvalidate];
    FTRemoteTestSession *session = [FTRemoteTestSession new];
    [client setValue:session forKey:@"session"];
    return session;
}

- (void)assertCustomMetricKept:(BOOL)kept {
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    NSInteger before = [db getDatasCountWithType:FT_DATA_TYPE_METRIC];
    [FTMetrics.sharedInstance addMetricCount:@"remote_sample" fieldName:@"n"];
    [FTSDKAgent.sharedInstance syncProcess];
    XCTAssertEqual([db getDatasCountWithType:FT_DATA_TYPE_METRIC], before + (kept ? 1 : 0));
}

- (void)testShutdownCancelsOnlyRemoteTaskAndIgnoresLateReplies {
    FTRemoteConfigManager *manager = FTRemoteConfigManager.sharedInstance;
    [NSUserDefaults.standardUserDefaults setObject:@{FT_R_SYNC_PAGE_SIZE:@12} forKey:@"FT_REMOTE_CONFIG"];
    [NSUserDefaults.standardUserDefaults setDouble:42 forKey:@"FT_REMOTE_CONFIG_LAST_FETCHED_TIME"];
    FTRemoteTestSession *old = [self startWithControlledTransport];
    FTRequest *upload = [FTRequest createRequestWithEvents:@[@{@"data":@"metric n=1i 42"}] type:FT_DATA_TYPE_METRIC];
    __block NSUInteger uploads = 0;
    [FTTrackDataManager.sharedInstance.httpClient sendRequest:upload completion:^(NSHTTPURLResponse *response, NSData *data, NSError *error) {
        XCTAssertNil(error);
        uploads++;
    }];
    FTRemoteTestTask *other = old.lastTask;
    __block NSUInteger calls = 0;
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel *(BOOL ok, NSError *error, FTRemoteConfigModel *model, NSDictionary *raw) {
        calls++;
        return nil;
    }];
    FTRemoteTestTask *fetch = old.lastTask;
    XCTAssertTrue(other.resumed);
    XCTAssertTrue(fetch.resumed);
    XCTAssertNotEqual(other, fetch);
    [FTMobileAgent shutDown];
    XCTAssertTrue(fetch.cancelled);
    XCTAssertFalse(other.cancelled);
    XCTAssertFalse(old.cancelled);
    other.reply(nil, nil, nil);
    XCTAssertEqual(uploads, 1u);

    FTRemoteTestSession *next = [self startWithControlledTransport];
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [fetch deliverContent:@{FT_R_SYNC_PAGE_SIZE:@91, @"metricsSamplingRate":@0}];
    fetch.reply(nil, nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]);
    XCTAssertEqual(calls, 0u);
    XCTAssertTrue(manager.isFetching);
    XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @12);
    XCTAssertNil(manager.lastRemoteModel.metricsSamplingRate);
    [self assertCustomMetricKept:YES];
    XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][FT_R_SYNC_PAGE_SIZE], @12);
    XCTAssertEqualObjects([NSUserDefaults.standardUserDefaults objectForKey:@"FT_REMOTE_CONFIG_LAST_FETCHED_TIME"], @42);
    [next.lastTask deliverContent:@{FT_R_SYNC_PAGE_SIZE:@27, @"metricsSamplingRate":@0}];
    XCTAssertFalse(manager.isFetching);
    XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @27);
    XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][FT_R_SYNC_PAGE_SIZE], @27);
    [fetch deliverContent:@{FT_R_SYNC_PAGE_SIZE:@90, @"metricsSamplingRate":@100}];
    XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @27);
    XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][@"metricsSamplingRate"], @0);
    [self assertCustomMetricKept:NO];
}

- (void)testRestartInsideRemoteCompletionDiscardsOldResult {
    FTRemoteConfigManager *manager = FTRemoteConfigManager.sharedInstance;
    [NSUserDefaults.standardUserDefaults setDouble:42 forKey:@"FT_REMOTE_CONFIG_LAST_FETCHED_TIME"];
    FTRemoteTestSession *old = [self startWithControlledTransport];
    __block FTRemoteTestSession *next;
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:^FTRemoteConfigModel *(BOOL ok, NSError *error, FTRemoteConfigModel *model, NSDictionary *raw) {
        XCTAssertTrue(ok);
        [FTMobileAgent shutDown];
        next = [self startWithControlledTransport];
        [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
        model.syncPageSize = @88;
        model.metricsSamplingRate = @0;
        return model;
    }];
    [old.lastTask deliverPageSize:17];
    XCTAssertTrue(next.lastTask.resumed);
    XCTAssertTrue(manager.isFetching);
    XCTAssertNil(manager.lastRemoteModel.syncPageSize);
    XCTAssertNil(manager.lastRemoteModel.metricsSamplingRate);
    [self assertCustomMetricKept:YES];
    XCTAssertNil([manager getLastFetchedRemoteConfig]);
    XCTAssertEqualObjects([NSUserDefaults.standardUserDefaults objectForKey:@"FT_REMOTE_CONFIG_LAST_FETCHED_TIME"], @42);
    [next.lastTask deliverPageSize:32];
    XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @32);
}

- (void)testShutdownDuringRemoteTaskCreation {
    FTRemoteTestSession *session = [self startWithControlledTransport];
    session.onCreate = ^{ [FTMobileAgent shutDown]; };
    [FTRemoteConfigManager.sharedInstance updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    XCTAssertTrue(session.lastTask.cancelled);
    XCTAssertFalse(session.lastTask.resumed);
    XCTAssertFalse(FTRemoteConfigManager.sharedInstance.isFetching);
}

- (void)testShutdownAndRestartWhileCacheObserverIsRunning {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setDouble:42 forKey:@"FT_REMOTE_CONFIG_LAST_FETCHED_TIME"];
    FTRemoteConfigManager *manager = FTRemoteConfigManager.sharedInstance;
    FTRemoteTestSession *first = [self startWithControlledTransport];
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];

    XCTestExpectation *entered = [self expectationWithDescription:@"Defaults observer entered"];
    XCTestExpectation *stopped = [self expectationWithDescription:@"Shutdown completed while observer was running"];
    dispatch_semaphore_t releaseObserver = dispatch_semaphore_create(0);
    __block BOOL handled = NO;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification
                object:defaults queue:nil usingBlock:^(NSNotification *notification) {
        NSDictionary *saved = [defaults dictionaryForKey:@"FT_REMOTE_CONFIG_CACHE"];
        if (![saved[@"model"][FT_R_SYNC_PAGE_SIZE] isEqual:@61]) return;
        @synchronized (entered) {
            if (handled) return;
            handled = YES;
        }
        [entered fulfill];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            [FTMobileAgent shutDown];
            [stopped fulfill];
        });
        // A slow host observer must not hold up SDK shutdown or persist a stale model.
        dispatch_semaphore_wait(releaseObserver, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    }];
    @try {
        [first.lastTask deliverPageSize:61];
        XCTWaiterResult result = [XCTWaiter waitForExpectations:@[entered, stopped] timeout:4 enforceOrder:YES];
        XCTAssertEqual(result, XCTWaiterResultCompleted);
        if (result != XCTWaiterResultCompleted) return;
        FTRemoteTestSession *second = [self startWithControlledTransport];
        XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @61);
        XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][FT_R_SYNC_PAGE_SIZE], @61);
        __block NSError *rejection;
        [manager updateRemoteConfigWithMinimumUpdateInterval:3600 completion:^FTRemoteConfigModel *(BOOL ok, NSError *error, FTRemoteConfigModel *model, NSDictionary *raw) {
            rejection = error;
            return nil;
        }];
        XCTAssertEqual(rejection.code, FTRemoteConfigErrorCodeIntervalNotMet);
        XCTAssertNil(second.lastTask);
        [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
        [second.lastTask deliverPageSize:72];
        XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][FT_R_SYNC_PAGE_SIZE], @72);
        XCTAssertEqualObjects([defaults dictionaryForKey:@"FT_REMOTE_CONFIG_CACHE"][@"model"][FT_R_SYNC_PAGE_SIZE], @61);
        [FTMobileAgent shutDown];
        [self startWithControlledTransport];
        XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @72);
    } @finally {
        [NSNotificationCenter.defaultCenter removeObserver:observer];
        dispatch_semaphore_signal(releaseObserver);
    }
    dispatch_sync(manager.cacheQueue, ^{});
    NSDictionary *saved = [defaults dictionaryForKey:@"FT_REMOTE_CONFIG_CACHE"];
    XCTAssertEqualObjects(saved[@"model"][FT_R_SYNC_PAGE_SIZE], @72);
    XCTAssertGreaterThan([saved[@"fetchedAt"] doubleValue], 42.0);
}

- (void)testNullInCustomContentSkipsCacheWriteAndPreservesLastValidSnapshot {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *saved = @{@"model":@{FT_R_SYNC_PAGE_SIZE:@12}, @"fetchedAt":@42};
    [defaults setObject:saved forKey:@"FT_REMOTE_CONFIG_CACHE"];
    FTRemoteConfigManager *manager = FTRemoteConfigManager.sharedInstance;
    FTRemoteTestSession *session = [self startWithControlledTransport];

    // Check what a restart would read before the writer can drain pending snapshots.
    dispatch_suspend(manager.cacheQueue);
    @try {
        for (id custom in @[NSNull.null, @{@"items":@[@"valid", NSNull.null]}]) {
            __block id received;
            [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:^FTRemoteConfigModel *(BOOL ok, NSError *error, FTRemoteConfigModel *model, NSDictionary *raw) {
                XCTAssertTrue(ok);
                received = raw[@"custom"];
                return nil;
            }];
            [session.lastTask deliverContent:@{FT_R_SYNC_PAGE_SIZE:@27, @"custom":custom}];
            XCTAssertEqualObjects(received, custom);
            XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @27);
            XCTAssertEqualObjects([manager getLastFetchedRemoteConfig], saved[@"model"]);
        }
    } @finally {
        dispatch_resume(manager.cacheQueue);
    }
    dispatch_sync(manager.cacheQueue, ^{});
    XCTAssertEqualObjects([defaults dictionaryForKey:@"FT_REMOTE_CONFIG_CACHE"], saved);

    [FTMobileAgent shutDown];
    session = [self startWithControlledTransport];
    XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @12);
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{FT_R_SYNC_PAGE_SIZE:@33, @"custom":@[@"valid"]}];
    dispatch_sync(manager.cacheQueue, ^{});
    NSDictionary *updated = [defaults dictionaryForKey:@"FT_REMOTE_CONFIG_CACHE"];
    XCTAssertEqualObjects(updated[@"model"][FT_R_SYNC_PAGE_SIZE], @33);
    XCTAssertEqualObjects(updated[@"model"][@"custom"], (@[@"valid"]));
    XCTAssertGreaterThan([updated[@"fetchedAt"] doubleValue], 42.0);
}

- (void)testInvalidCombinedCacheFallsBackToLegacyCache {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{@"model":@[], @"fetchedAt":@{}} forKey:@"FT_REMOTE_CONFIG_CACHE"];
    [defaults setObject:@{FT_R_SYNC_PAGE_SIZE:@15} forKey:@"FT_REMOTE_CONFIG"];
    [self startWithControlledTransport];
    XCTAssertEqualObjects(FTRemoteConfigManager.sharedInstance.lastRemoteModel.syncPageSize, @15);
}

- (void)testRemoteTaskCreationFailureReleasesRequest {
    FTRemoteTestSession *session = [self startWithControlledTransport];
    FTRemoteConfigManager *manager = FTRemoteConfigManager.sharedInstance;
    session.failCreation = YES;
    __block NSUInteger failures = 0;
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:^FTRemoteConfigModel *(BOOL ok, NSError *error, FTRemoteConfigModel *model, NSDictionary *raw) {
        XCTAssertFalse(ok);
        XCTAssertEqual(error.code, FTRemoteConfigErrorCodeNetworkFailed);
        failures++;
        return nil;
    }];
    XCTAssertEqual(failures, 1u);
    XCTAssertFalse(manager.isFetching);
    session.failCreation = NO;
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverPageSize:23];
    XCTAssertEqualObjects(manager.lastRemoteModel.syncPageSize, @23);
}

- (void)testRequestFormat{
    NSString *datakit = @"http://datakit-test.com";
    NSString *dataWay = @"http://dataway-test.com";
    NSString *token = @"rum-token";
    NSString *appId = @"appid-test";
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:datakit];
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rum = [[FTRumConfig alloc]initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    
    FTRemoteConfigurationRequest *request = [[FTRemoteConfigurationRequest alloc]init];
    XCTAssertTrue([request.httpMethod isEqualToString:@"GET"]);
    NSURL *url = request.absoluteURL;
    XCTAssertTrue([url.host isEqualToString:[NSURL URLWithString:datakit].host]);
    NSURLComponents *components = [NSURLComponents componentsWithURL:url
                                             resolvingAgainstBaseURL:NO];
    NSArray<NSURLQueryItem *> *queryItems = components.queryItems;
    XCTAssertTrue(queryItems.count == 1);
    XCTAssertTrue([queryItems.firstObject.name isEqualToString:@"app_id"]);
    XCTAssertTrue([queryItems.firstObject.value isEqualToString:appId]);
    [FTMobileAgent shutDown];
    
    FTSDKConfig *datawayConfig = [[FTSDKConfig alloc]initWithDatawayUrl:dataWay clientToken:token];
    [FTMobileAgent startWithConfigOptions:datawayConfig];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    
    FTRemoteConfigurationRequest *datawayRequest = [[FTRemoteConfigurationRequest alloc]init];
    XCTAssertTrue([datawayRequest.httpMethod isEqualToString:@"GET"]);
    NSURL *datawayUrl = datawayRequest.absoluteURL;
    XCTAssertTrue([datawayUrl.host isEqualToString:[NSURL URLWithString:dataWay].host]);
    NSURLComponents *datawayComponents = [NSURLComponents componentsWithURL:datawayUrl
                                                    resolvingAgainstBaseURL:NO];
    NSArray<NSURLQueryItem *> *datawayQueryItems = datawayComponents.queryItems;
    XCTAssertTrue(datawayQueryItems.count == 3);
    int count = 0;
    for (NSURLQueryItem *item in datawayQueryItems) {
        if ([item.name isEqualToString:@"app_id"]) {
            count++;
            XCTAssertTrue([item.value isEqualToString:appId]);
        }else if ([item.name isEqualToString:@"token"]){
            count++;
            XCTAssertTrue([item.value isEqualToString:token]);
        }else if ([item.name isEqualToString:@"to_headless"]){
            count++;
            XCTAssertTrue([item.value isEqualToString:@"true"]);
        }
    }
    XCTAssertTrue(count == 3);
    [FTMobileAgent shutDown];
}
- (void)testRemoteConfigMiniUpdateInterval_lessThen{
    [self remoteConfigMiniUpdateIntervalWithLess:YES];
}
- (void)testRemoteConfigMiniUpdateInterval_greaterThen{
    [self remoteConfigMiniUpdateIntervalWithLess:NO];
}
- (void)remoteConfigMiniUpdateIntervalWithLess:(BOOL)less{
    [self clearRemoteConfigCache];
    __block int rCount = 0;
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteDataCallBack:^(int count) {
        rCount = count;
    } withOriginalRemoteDict:nil];
    NSString *datakit = @"http://datakit-test.com";
    NSString *appId = @"appid-test";
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:datakit];
    config.enableSDKDebugLog = YES;
    config.remoteConfiguration = YES;
    config.enableDataFilter = NO;
    config.remoteConfigMiniUpdateInterval = less?4:1;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rum = [[FTRumConfig alloc]initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    [self waitForTimeInterval:2];
    NSDictionary *remoteConfig = [[FTRemoteConfigManager sharedInstance] getLastFetchedRemoteConfig];
    XCTAssertTrue(remoteConfig != nil);
    [FTMobileAgent updateRemoteConfig];
    [self waitForTimeInterval:1];
    if (less) {
        XCTAssertTrue(rCount == 1);
    }else{
        XCTAssertTrue(rCount == 2);
    }
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (void)testRemoteConfigMerge{
    NSDictionary *testBaseDict = @{
        FT_R_AUTO_SYNC:@(NO),
        FT_ENV:@"test",
        FT_R_SERVICE_NAME:@"test_remote",
        FT_R_SYNC_PAGE_SIZE:@(120),
        FT_R_SYNC_SLEEP_TIME:@(100),
        FT_R_RUM_ALLOW_WEBVIEW_HOST:@"[]"
    };
    NSString *datakit = @"http://datakit-test.com";
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:datakit];
    FTSDKConfig *copyConfig = [config copy];
    [copyConfig mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testBaseDict]];
    XCTAssertTrue(config.autoSync == YES && copyConfig.autoSync == NO);
    XCTAssertTrue([config.env isEqualToString:@"prod"] && [copyConfig.env isEqualToString:@"test"]);
    XCTAssertTrue(![config.service isEqualToString:copyConfig.service] && [copyConfig.service isEqualToString:@"test_remote"]);
    XCTAssertTrue(config.syncPageSize != copyConfig.syncPageSize && copyConfig.syncPageSize == 120);
    XCTAssertTrue(config.syncSleepTime != copyConfig.syncSleepTime && copyConfig.syncSleepTime == 100);
    XCTAssertEqualObjects(copyConfig.remoteAllowWebViewHost, @[]);
    
    NSDictionary *testRumDict = @{
        FT_R_RUM_SAMPLERATE:@(0.5),
        FT_R_RUM_FREEZE_DURATION_MS:@(200),
        FT_R_RUM_ALLOW_WEBVIEW_HOST:@"[\"100.0.0.1\"]",
        FT_R_RUM_ENABLE_TRACE_WEBVIEW:@(NO),
        FT_R_RUM_ENABLE_TRACK_APP_ANR:@(YES),
        FT_R_RUM_ENABLE_TRACE_USER_VIEW:@(YES),
        FT_R_RUM_ENABLE_TRACK_APP_CRASH:@(YES),
        FT_R_RUM_ENABLE_RESOURCE_HOST_IP:@(YES),
        FT_R_RUM_ENABLE_TRACE_USER_ACTION:@(YES),
        FT_R_RUM_ENABLE_TRACE_USER_RESOURCE:@(YES),
        FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE:@(YES),
        FT_R_RUM_ENABLE_TRACE_APP_FREEZE:@(YES),
        FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE:@(0.5),
    };
    
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:@"appid"];
    FTRumConfig *copyRumConfig = [rumConfig copy];
    
    [copyRumConfig mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testRumDict]];

    XCTAssertEqualWithAccuracy(copyRumConfig.sessionSamplingRate, 50.0f, FLT_EPSILON);
    XCTAssertTrue(rumConfig.enableTrackAppFreeze != copyRumConfig.enableTrackAppFreeze && copyRumConfig.enableTrackAppFreeze == YES);
    XCTAssertTrue(rumConfig.freezeDurationMs != copyRumConfig.freezeDurationMs && copyRumConfig.freezeDurationMs == 200);
    XCTAssertTrue(rumConfig.allowWebViewHost != copyRumConfig.allowWebViewHost && [copyRumConfig.allowWebViewHost isEqualToArray:@[@"100.0.0.1"]]);
    XCTAssertTrue(rumConfig.enableTraceWebView != copyRumConfig.enableTraceWebView && copyRumConfig.enableTraceWebView == NO);
    XCTAssertTrue(rumConfig.enableTrackAppANR != copyRumConfig.enableTrackAppANR && copyRumConfig.enableTrackAppANR == YES);
    XCTAssertTrue(rumConfig.enableTraceUserView != copyRumConfig.enableTraceUserView && copyRumConfig.enableTraceUserView == YES);
    XCTAssertTrue(rumConfig.enableTrackAppANR != copyRumConfig.enableTrackAppANR && copyRumConfig.enableTrackAppANR == YES);
    XCTAssertTrue(rumConfig.enableTrackAppCrash != copyRumConfig.enableTrackAppCrash && copyRumConfig.enableTrackAppCrash == YES);
    XCTAssertTrue(rumConfig.enableResourceHostIP != copyRumConfig.enableResourceHostIP && copyRumConfig.enableResourceHostIP == YES);
    XCTAssertTrue(rumConfig.enableTraceUserAction != copyRumConfig.enableTraceUserAction && copyRumConfig.enableTraceUserAction == YES);
    XCTAssertTrue(rumConfig.enableTraceUserResource != copyRumConfig.enableTraceUserResource && copyRumConfig.enableTraceUserResource == YES);
    XCTAssertTrue(rumConfig.enableTraceURLConnectionResource != copyRumConfig.enableTraceURLConnectionResource && copyRumConfig.enableTraceURLConnectionResource == YES);
    XCTAssertEqualWithAccuracy(copyRumConfig.sessionOnErrorSamplingRate, 50.0f, FLT_EPSILON);
    
    NSDictionary *testTraceDict = @{
        FT_R_TRACE_SAMPLERATE:@(0.4),
        FT_R_TRACE_TRACE_TYPE:@"jaeger",
        FT_R_TRACE_ENABLE_AUTO_TRACE:@(YES),
        FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION:@(YES),
    };
    
    FTTraceConfig *trace = [[FTTraceConfig alloc]init];
    FTTraceConfig *copyTrace = [trace copy];
    
    [copyTrace mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testTraceDict]];

    XCTAssertEqualWithAccuracy(copyTrace.traceSamplingRate, 40.0f, FLT_EPSILON);
    XCTAssertTrue(trace.networkTraceType != copyTrace.networkTraceType && copyTrace.networkTraceType == FTNetworkTraceTypeJaeger);
    XCTAssertTrue(trace.enableAutoTrace != copyTrace.enableAutoTrace && copyTrace.enableAutoTrace == YES);
    XCTAssertTrue(trace.enableAutoTraceURLConnection != copyTrace.enableAutoTraceURLConnection && copyTrace.enableAutoTraceURLConnection == YES);
    
    
    NSDictionary *testLoggerDict = @{
        FT_R_LOG_SAMPLERATE:@(0.8),
        FT_R_LOG_LEVEL_FILTERS:@"[\"info\",\"error\"]",
        FT_R_LOG_ENABLE_CUSTOM_LOG:@(YES),
        FT_R_LOG_ENABLE_WEBVIEW_LOG:@(YES),
    };
    FTLoggerConfig *logger = [[FTLoggerConfig alloc]init];
    FTLoggerConfig *copyLogger = [logger copy];
    
    [copyLogger mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testLoggerDict]];

    XCTAssertEqualWithAccuracy(copyLogger.logSamplingRate, 80.0f, FLT_EPSILON);
    XCTAssertTrue(logger.enableCustomLog != copyLogger.enableCustomLog && copyLogger.enableCustomLog == YES);
    XCTAssertTrue(logger.enableWebViewLog != copyLogger.enableWebViewLog && copyLogger.enableWebViewLog == YES);
    XCTAssertTrue(![logger.logLevelFilter isEqual:copyLogger.logLevelFilter]);
    NSArray *array = @[@"info",@"error"];
    XCTAssertTrue([copyLogger.logLevelFilter isEqualToArray:array]);
    
#if !TARGET_OS_TV
    NSDictionary *testSRDict = @{
        FT_R_SR_SAMPLERATE:@(0.8),
        FT_R_SR_ON_ERROR_SAMPLE_RATE:@(0.5),
    };
    FTSessionReplayConfig *srConfig = [[FTSessionReplayConfig alloc]init];
    FTSessionReplayConfig *copySrConfig = [srConfig copy];
    [copySrConfig mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testSRDict]];
    XCTAssertEqualWithAccuracy(copySrConfig.sessionReplaySamplingRate, 80.0f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(copySrConfig.sessionReplayOnErrorSamplingRate, 50.0f, FLT_EPSILON);
#endif

    [[FTRemoteConfigManager sharedInstance] shutDown];
}
- (void)testNewSamplingRatesTakePriorityAndPreserveUnits{
    FTRemoteConfigModel *model = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_SAMPLING_RATE: @0,
        FT_R_RUM_SAMPLERATE: @0.9,
        FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE: @0.1,
        FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE: @0.8,
        FT_R_LOG_SAMPLING_RATE: @1,
        FT_R_LOG_SAMPLERATE: @0.2,
        FT_R_TRACE_SAMPLING_RATE: @12.5,
        FT_R_TRACE_SAMPLERATE: @0.3,
        FT_R_SR_SAMPLING_RATE: @25.25,
        FT_R_SR_SAMPLERATE: @0.4,
        FT_R_SR_ON_ERROR_SAMPLING_RATE: @50.5,
        FT_R_SR_ON_ERROR_SAMPLE_RATE: @0.5,
    }];

    FTRumConfig *rumConfig = [[FTRumConfig alloc] initWithAppid:@"appid"];
    [rumConfig mergeWithRemoteConfigModel:model];
    XCTAssertEqualWithAccuracy(rumConfig.sessionSamplingRate, 0.0f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(rumConfig.sessionOnErrorSamplingRate, 0.1f, FLT_EPSILON);

    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc] init];
    [loggerConfig mergeWithRemoteConfigModel:model];
    XCTAssertEqualWithAccuracy(loggerConfig.logSamplingRate, 1.0f, FLT_EPSILON);

    FTTraceConfig *traceConfig = [[FTTraceConfig alloc] init];
    [traceConfig mergeWithRemoteConfigModel:model];
    XCTAssertEqualWithAccuracy(traceConfig.traceSamplingRate, 12.5f, FLT_EPSILON);

#if !TARGET_OS_TV
    FTSessionReplayConfig *replayConfig = [[FTSessionReplayConfig alloc] init];
    [replayConfig mergeWithRemoteConfigModel:model];
    XCTAssertEqualWithAccuracy(replayConfig.sessionReplaySamplingRate, 25.25f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(replayConfig.sessionReplayOnErrorSamplingRate, 50.5f, FLT_EPSILON);
#endif

    NSDictionary *serialized = model.toDictionary;
    XCTAssertEqualObjects(serialized[FT_R_RUM_SAMPLING_RATE], @0);
    XCTAssertEqualObjects(serialized[FT_R_RUM_SAMPLERATE], @0.9);
}

- (void)testLegacyRemoteSamplingRateOneMeansFullSampling{
    FTRemoteConfigModel *model = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_SAMPLERATE: @1,
        FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE: @1,
        FT_R_LOG_SAMPLERATE: @1,
        FT_R_TRACE_SAMPLERATE: @1,
        FT_R_SR_SAMPLERATE: @1,
        FT_R_SR_ON_ERROR_SAMPLE_RATE: @1,
    }];
    FTRumConfig *rumConfig = [[FTRumConfig alloc] initWithAppid:@"appid"];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc] init];
    FTTraceConfig *traceConfig = [[FTTraceConfig alloc] init];
    [rumConfig mergeWithRemoteConfigModel:model];
    [loggerConfig mergeWithRemoteConfigModel:model];
    [traceConfig mergeWithRemoteConfigModel:model];
    XCTAssertEqualWithAccuracy(rumConfig.sessionSamplingRate, 100.0f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(rumConfig.sessionOnErrorSamplingRate, 100.0f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(loggerConfig.logSamplingRate, 100.0f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(traceConfig.traceSamplingRate, 100.0f, FLT_EPSILON);
#if !TARGET_OS_TV
    FTSessionReplayConfig *replayConfig = [[FTSessionReplayConfig alloc] init];
    [replayConfig mergeWithRemoteConfigModel:model];
    XCTAssertEqualWithAccuracy(replayConfig.sessionReplaySamplingRate, 100.0f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(replayConfig.sessionReplayOnErrorSamplingRate, 100.0f, FLT_EPSILON);
#endif
}

- (void)testInvalidNewSamplingRatesPreservePreviousValuesWithoutLegacyFallback{
    FTRemoteConfigModel *previous = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_SAMPLING_RATE: @10.1,
        FT_R_RUM_SAMPLERATE: @0.101,
        FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE: @20.2,
        FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE: @0.202,
        FT_R_LOG_SAMPLING_RATE: @30.3,
        FT_R_LOG_SAMPLERATE: @0.303,
        FT_R_TRACE_SAMPLING_RATE: @40.4,
        FT_R_TRACE_SAMPLERATE: @0.404,
        FT_R_SR_SAMPLING_RATE: @50.5,
        FT_R_SR_SAMPLERATE: @0.505,
        FT_R_SR_ON_ERROR_SAMPLING_RATE: @60.6,
        FT_R_SR_ON_ERROR_SAMPLE_RATE: @0.606,
        @"futureSamplingOption": @YES,
    }];
    FTRemoteConfigModel *incoming = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_SAMPLING_RATE: @(-0.1),
        FT_R_RUM_SAMPLERATE: @0.9,
        FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE: @(100.1),
        FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE: @0.8,
        FT_R_LOG_SAMPLING_RATE: @(NAN),
        FT_R_LOG_SAMPLERATE: @0.7,
        FT_R_TRACE_SAMPLING_RATE: @(INFINITY),
        FT_R_TRACE_SAMPLERATE: @0.6,
        FT_R_SR_SAMPLING_RATE: @(-INFINITY),
        FT_R_SR_SAMPLERATE: @0.5,
        FT_R_SR_ON_ERROR_SAMPLING_RATE: @101,
        FT_R_SR_ON_ERROR_SAMPLE_RATE: @0.4,
        @"futureSamplingOption": @NO,
    }];

    FTRemoteConfigModel *normalized = [incoming modelByNormalizingSamplingWithPreviousModel:previous
                                                                         includeRawContext:YES];
    XCTAssertEqualObjects(normalized.sessionSamplingRate, @10.1);
    XCTAssertEqualObjects(normalized.sessionOnErrorSamplingRate, @20.2);
    XCTAssertEqualObjects(normalized.logSamplingRate, @30.3);
    XCTAssertEqualObjects(normalized.traceSamplingRate, @40.4);
    XCTAssertEqualObjects(normalized.sessionReplaySamplingRate, @50.5);
    XCTAssertEqualObjects(normalized.sessionReplayOnErrorSamplingRate, @60.6);
    XCTAssertEqualObjects(normalized.rumSampleRate, @0.101);
    XCTAssertEqualObjects(normalized.rumSessionOnErrorSampleRate, @0.202);
    XCTAssertEqualObjects(normalized.logSampleRate, @0.303);
    XCTAssertEqualObjects(normalized.traceSampleRate, @0.404);
    XCTAssertEqualObjects(normalized.sessionReplaySampleRate, @0.505);
    XCTAssertEqualObjects(normalized.sessionReplayOnErrorSampleRate, @0.606);
    XCTAssertEqualObjects(normalized.toDictionary[@"futureSamplingOption"], @NO);

    FTRumConfig *rumConfig = [[FTRumConfig alloc] initWithAppid:@"appid"];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc] init];
    FTTraceConfig *traceConfig = [[FTTraceConfig alloc] init];
    [rumConfig mergeWithRemoteConfigModel:normalized];
    [loggerConfig mergeWithRemoteConfigModel:normalized];
    [traceConfig mergeWithRemoteConfigModel:normalized];
    XCTAssertEqualWithAccuracy(rumConfig.sessionSamplingRate, 10.1f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(rumConfig.sessionOnErrorSamplingRate, 20.2f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(loggerConfig.logSamplingRate, 30.3f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(traceConfig.traceSamplingRate, 40.4f, FLT_EPSILON);
#if !TARGET_OS_TV
    FTSessionReplayConfig *replayConfig = [[FTSessionReplayConfig alloc] init];
    [replayConfig mergeWithRemoteConfigModel:normalized];
    XCTAssertEqualWithAccuracy(replayConfig.sessionReplaySamplingRate, 50.5f, FLT_EPSILON);
    XCTAssertEqualWithAccuracy(replayConfig.sessionReplayOnErrorSamplingRate, 60.6f, FLT_EPSILON);
#endif

    FTRemoteConfigModel *invalidTypes = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_SAMPLING_RATE: @YES,
        FT_R_LOG_SAMPLING_RATE: @"30.3",
    }];
    FTRemoteConfigModel *typeNormalized = [invalidTypes modelByNormalizingSamplingWithPreviousModel:previous
                                                                                  includeRawContext:YES];
    XCTAssertEqualObjects(typeNormalized.sessionSamplingRate, @10.1);
    XCTAssertEqualObjects(typeNormalized.rumSampleRate, @0.101);
    XCTAssertEqualObjects(typeNormalized.logSamplingRate, @30.3);
    XCTAssertEqualObjects(typeNormalized.logSampleRate, @0.303);
}

- (void)testSamplingRateDeletionKeepsRuntimeValueAndRemovesCachedKeys{
    FTRemoteConfigModel *previous = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_LOG_SAMPLING_RATE: @12.5,
        @"unknownKey": @"preserved",
    }];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc] init];
    [loggerConfig mergeWithRemoteConfigModel:previous];

    FTRemoteConfigModel *deleted = [[[FTRemoteConfigModel alloc] initWithDict:@{
        @"unknownKey": @"preserved",
    }] modelByNormalizingSamplingWithPreviousModel:previous includeRawContext:YES];
    [loggerConfig mergeWithRemoteConfigModel:deleted];

    XCTAssertEqualWithAccuracy(loggerConfig.logSamplingRate, 12.5f, FLT_EPSILON);
    XCTAssertNil(deleted.toDictionary[FT_R_LOG_SAMPLING_RATE]);
    XCTAssertNil(deleted.toDictionary[FT_R_LOG_SAMPLERATE]);
    XCTAssertEqualObjects(deleted.toDictionary[@"unknownKey"], @"preserved");
}

#if !TARGET_OS_TV
- (void)testRemoteResponseEnablesZeroRateExternalReplayInCurrentView {
    FTRemoteTestSession *transport = [self startWithControlledTransport];
    FTModuleManager *bus = FTModuleManager.sharedInstance;
    FTRumSessionReplay *replay = [FTRumSessionReplay new];
    [bus registerRUMContextSource:self];
    @try {
        [bus postRUMContext:@{FT_APP_ID:@"test-app", FT_RUM_KEY_SESSION_ID:@"session", FT_KEY_VIEW_ID:@"view"}
                     source:self];
        FTSessionReplayConfig *config = [FTSessionReplayConfig new];
        config.externalRecorderMode = YES;
        config.sessionReplaySamplingRate = 0;
        config.sessionReplayOnErrorSamplingRate = 0;
        [replay startWithSessionReplayConfig:config];
        // Each read follows prior bus messages and their main-queue sampling decisions.
        void (^settle)(void) = ^{
            XCTestExpectation *ready = [self expectationWithDescription:@"Replay sampling applied"];
            [bus rumContextWithCompletion:^(NSDictionary *context) {
                dispatch_async(dispatch_get_main_queue(), ^{ [ready fulfill]; });
            }];
            [self waitForExpectations:@[ready] timeout:2];
        };
        settle();
        XCTAssertNil(replay.currentExternalRUMContext);
        [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:nil];
        XCTAssertTrue(transport.lastTask.resumed);
        [transport.lastTask deliverContent:@{FT_R_SR_SAMPLING_RATE:@100, FT_R_SR_ON_ERROR_SAMPLING_RATE:@0}];
        settle();
        NSDictionary *context = replay.currentExternalRUMContext;
        XCTAssertEqualObjects(context[FTSessionReplayRUMContextSessionIDKey], @"session");
        XCTAssertEqualObjects(context[FTSessionReplayRUMContextViewIDKey], @"view");
    } @finally {
        [replay shutDown];
        [bus unregisterRUMContextSource:self];
    }
}
#endif

- (void)testMetricsSamplingPercentValidationAndRoundTrip {
    NSString *key = @"metricsSamplingRate";
    for (NSNumber *value in @[@0, @0.125, @1, @12.5, @100]) {
        FTRemoteConfigModel *model = [[FTRemoteConfigModel alloc] initWithDict:@{key:value}];
        FTRemoteConfigModel *copy = [model copy];
        XCTAssertEqualObjects(copy.metricsSamplingRate, value);
        XCTAssertEqualObjects(copy.toDictionary[key], value);
    }
    FTRemoteConfigModel *previous = [[FTRemoteConfigModel alloc] initWithDict:@{key:@12.5}];
    for (id invalid in @[@NO, @YES, @"0", NSNull.null, @(-DBL_MIN), @100.0000001, @(NAN), @(INFINITY), @(-INFINITY)]) {
        FTRemoteConfigModel *model = [[FTRemoteConfigModel alloc] initWithDict:@{key:invalid}];
        XCTAssertNil(model.toDictionary[key]);
        XCTAssertNil([model modelByNormalizingSamplingWithPreviousModel:nil includeRawContext:YES].metricsSamplingRate);
        XCTAssertEqualObjects([model modelByNormalizingSamplingWithPreviousModel:previous includeRawContext:YES].metricsSamplingRate, @12.5);
    }
    FTRemoteConfigModel *alias = [[FTRemoteConfigModel alloc] initWithDict:@{@"metricsSampleRate":@1}];
    XCTAssertNil(alias.metricsSamplingRate);
    FTRemoteConfigModel *override = [previous copy];
    override.metricsSamplingRate = @NO;
    XCTAssertEqualObjects([override modelByNormalizingSamplingWithPreviousModel:previous includeRawContext:NO].metricsSamplingRate, @12.5);
    override.metricsSamplingRate = nil;
    XCTAssertNil([override modelByNormalizingSamplingWithPreviousModel:previous includeRawContext:NO].metricsSamplingRate);
}

- (void)testMetricsSamplingCacheRequiresRemoteConfigurationAndValidValue {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:@{@"metricsSamplingRate":@0} forKey:@"FT_REMOTE_CONFIG"];
    FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:@"https://example.invalid"];
    config.autoSync = NO;
    config.remoteConfiguration = NO;
    [FTSDKAgent startWithConfigOptions:config];
    [self assertCustomMetricKept:YES];
    [FTSDKAgent shutDown];

    config.remoteConfiguration = YES;
    [FTSDKAgent startWithConfigOptions:config];
    [self assertCustomMetricKept:NO];
    NSInteger before = [FTTrackerEventDBTool.sharedManager getDatasCountWithType:FT_DATA_TYPE_METRIC];
    [FTMetrics.sharedInstance addMetricCount:@"override" fieldName:@"n" samplingRate:100];
    [FTSDKAgent.sharedInstance syncProcess];
    XCTAssertEqual([FTTrackerEventDBTool.sharedManager getDatasCountWithType:FT_DATA_TYPE_METRIC], before + 1);
    [FTSDKAgent shutDown];

    // UserDefaults can retain the numeric @0 when it compares equal to @NO.
    [defaults removeObjectForKey:@"FT_REMOTE_CONFIG"];
    [defaults setObject:@{@"metricsSamplingRate":@NO} forKey:@"FT_REMOTE_CONFIG"];
    [FTSDKAgent startWithConfigOptions:config];
    XCTAssertNil(FTRemoteConfigManager.sharedInstance.lastRemoteModel.metricsSamplingRate);
    [self assertCustomMetricKept:YES];
}

- (void)testMetricsSamplingCallbackCacheFailureAndDeletion {
    FTRemoteConfigManager *manager = FTRemoteConfigManager.sharedInstance;
    FTRemoteTestSession *session = [self startWithControlledTransport];
    [self assertCustomMetricKept:YES];
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:^FTRemoteConfigModel *(BOOL ok, NSError *error, FTRemoteConfigModel *model, NSDictionary *raw) {
        XCTAssertTrue(ok);
        XCTAssertEqualObjects(raw[@"metricsSamplingRate"], @12.5);
        XCTAssertEqualObjects(model.metricsSamplingRate, @12.5);
        model.metricsSamplingRate = @0;
        return model;
    }];
    [session.lastTask deliverContent:@{@"metricsSamplingRate":@12.5}];
    XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][@"metricsSamplingRate"], @0);
    [self assertCustomMetricKept:NO];

    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    session.lastTask.reply(nil, nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil]);
    [self assertCustomMetricKept:NO];
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{@"metricsSamplingRate":@"100"}];
    XCTAssertEqualObjects([manager getLastFetchedRemoteConfig][@"metricsSamplingRate"], @0);
    [FTSDKAgent shutDown];
    session = [self startWithControlledTransport];
    [self assertCustomMetricKept:NO];

    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{@"other":@1}];
    NSDictionary *cache = [manager getLastFetchedRemoteConfig];
    XCTAssertEqualObjects(cache[@"other"], @1);
    XCTAssertNil(cache[@"metricsSamplingRate"]);
    XCTAssertNil(manager.lastRemoteModel.metricsSamplingRate);
    [self assertCustomMetricKept:NO];
    [FTSDKAgent shutDown];
    session = [self startWithControlledTransport];
    [self assertCustomMetricKept:YES];

    FTMetricsConfig *local = [FTMetricsConfig new];
    local.metricsSamplingRate = 0;
    [FTSDKAgent.sharedInstance startMetricsWithConfigOptions:local];
    [self assertCustomMetricKept:NO];
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{@"metricsSamplingRate":@100}];
    [FTSDKAgent.sharedInstance startMetricsWithConfigOptions:local];
    [self assertCustomMetricKept:YES];
}

- (void)testSamplingRateHotUpdateCacheInvalidUpdateAndDeletion{
    FTRemoteConfigManager *manager = [FTRemoteConfigManager sharedInstance];
    FTRemoteTestSession *session = [self startWithControlledTransport];
    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{FT_R_LOG_SAMPLING_RATE: @12.5, @"unknownKey": @"value"}];
    NSDictionary *cached = [manager getLastFetchedRemoteConfig];
    XCTAssertEqualObjects(manager.lastRemoteModel.logSamplingRate, @12.5);
    XCTAssertEqualObjects(cached[FT_R_LOG_SAMPLING_RATE], @12.5);
    XCTAssertEqualObjects(cached[@"unknownKey"], @"value");

    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{FT_R_LOG_SAMPLING_RATE: @101, FT_R_LOG_SAMPLERATE: @0.8}];
    cached = [manager getLastFetchedRemoteConfig];
    XCTAssertEqualObjects(manager.lastRemoteModel.logSamplingRate, @12.5);
    XCTAssertNil(manager.lastRemoteModel.logSampleRate);
    XCTAssertEqualObjects(cached[FT_R_LOG_SAMPLING_RATE], @12.5);
    XCTAssertNil(cached[FT_R_LOG_SAMPLERATE]);

    [manager updateRemoteConfigWithMinimumUpdateInterval:0 completion:nil];
    [session.lastTask deliverContent:@{@"unknownKey": @"after-delete"}];
    cached = [manager getLastFetchedRemoteConfig];
    XCTAssertNil(manager.lastRemoteModel.logSamplingRate);
    XCTAssertNil(cached[FT_R_LOG_SAMPLING_RATE]);
    XCTAssertNil(cached[FT_R_LOG_SAMPLERATE]);
    XCTAssertEqualObjects(cached[@"unknownKey"], @"after-delete");
}
- (void)testWrongTypeMerge{
    NSDictionary *testBaseDict = @{
        FT_R_AUTO_SYNC:@"false",
        FT_ENV:@(2),
        FT_R_SERVICE_NAME:@(1),
        FT_R_SYNC_PAGE_SIZE:@"120",
        FT_R_SYNC_SLEEP_TIME:@"100"
    };
    NSString *datakit = @"http://datakit-test.com";
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:datakit];
    FTSDKConfig *copyConfig = [config copy];
    
    XCTAssertNoThrow([copyConfig mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testBaseDict]]);
    XCTAssertTrue(config != copyConfig);
    XCTAssertTrue(config.autoSync == copyConfig.autoSync);
    XCTAssertTrue([config.env isEqual:copyConfig.env]);
    XCTAssertTrue([config.service isEqual:copyConfig.service]);
    XCTAssertTrue(config.syncPageSize == copyConfig.syncPageSize);
    XCTAssertTrue(config.syncSleepTime == copyConfig.syncSleepTime);
    
    
    NSDictionary *testRumDict = @{
        FT_R_RUM_SAMPLERATE:@"0.5",
        FT_R_RUM_FREEZE_DURATION_MS:@"qw",
        FT_R_RUM_ALLOW_WEBVIEW_HOST:@"[100.0.0.1]",
        FT_R_RUM_ENABLE_TRACE_WEBVIEW:@"true",
        FT_R_RUM_ENABLE_TRACK_APP_ANR:@"true",
        FT_R_RUM_ENABLE_TRACE_USER_VIEW:@"true",
        FT_R_RUM_ENABLE_TRACK_APP_CRASH:@"true",
        FT_R_RUM_ENABLE_RESOURCE_HOST_IP:@"true",
        FT_R_RUM_ENABLE_TRACE_USER_ACTION:@"true",
        FT_R_RUM_ENABLE_TRACE_USER_RESOURCE:@"true",
        FT_R_RUM_ENABLE_TRACE_APP_FREEZE:@"true",
        FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE:@"1",
    };
    
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:@"appid"];
    FTRumConfig *copyRumConfig = [rumConfig copy];
    
    XCTAssertNoThrow([copyRumConfig mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testRumDict]]);

    XCTAssertTrue(rumConfig.samplerate == copyRumConfig.samplerate);
    XCTAssertTrue(rumConfig.enableTrackAppFreeze == copyRumConfig.enableTrackAppFreeze);
    XCTAssertTrue(rumConfig.freezeDurationMs == copyRumConfig.freezeDurationMs);
    XCTAssertTrue(rumConfig.allowWebViewHost == copyRumConfig.allowWebViewHost);
    XCTAssertTrue(rumConfig.enableTraceWebView == copyRumConfig.enableTraceWebView);
    XCTAssertTrue(rumConfig.enableTrackAppANR == copyRumConfig.enableTrackAppANR);
    XCTAssertTrue(rumConfig.enableTraceUserView == copyRumConfig.enableTraceUserView);
    XCTAssertTrue(rumConfig.enableTrackAppANR == copyRumConfig.enableTrackAppANR);
    XCTAssertTrue(rumConfig.enableTrackAppCrash == copyRumConfig.enableTrackAppCrash);
    XCTAssertTrue(rumConfig.enableResourceHostIP == copyRumConfig.enableResourceHostIP);
    XCTAssertTrue(rumConfig.enableTraceUserAction == copyRumConfig.enableTraceUserAction);
    XCTAssertTrue(rumConfig.enableTraceUserResource == copyRumConfig.enableTraceUserResource);
    XCTAssertTrue(rumConfig.sessionOnErrorSampleRate == copyRumConfig.sessionOnErrorSampleRate);
    
    NSDictionary *testTraceDict = @{
        FT_R_TRACE_SAMPLERATE:@"0.4",
        FT_R_TRACE_TRACE_TYPE:@"jaeger123",
        FT_R_TRACE_ENABLE_AUTO_TRACE:@"true",
    };
    
    FTTraceConfig *trace = [[FTTraceConfig alloc]init];
    FTTraceConfig *copyTrace = [trace copy];
    
    XCTAssertNoThrow([copyTrace mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testTraceDict]]);

    XCTAssertTrue(trace.samplerate == copyTrace.samplerate);
    XCTAssertTrue(trace.networkTraceType == copyTrace.networkTraceType && copyTrace.networkTraceType == FTNetworkTraceTypeDDtrace);
    XCTAssertTrue(trace.enableAutoTrace == copyTrace.enableAutoTrace);
    
    
    NSDictionary *testLoggerDict = @{
        FT_R_LOG_SAMPLERATE:@"0.8",
        FT_R_LOG_LEVEL_FILTERS:@"[info]",
        FT_R_LOG_ENABLE_CUSTOM_LOG:@"1",
        FT_R_LOG_ENABLE_WEBVIEW_LOG:@"1",
    };
    FTLoggerConfig *logger = [[FTLoggerConfig alloc]init];
    FTLoggerConfig *copyLogger = [logger copy];
    
    XCTAssertNoThrow([copyLogger mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testLoggerDict]]);

    XCTAssertTrue(logger.samplerate == copyLogger.samplerate);
    XCTAssertTrue(logger.enableCustomLog == copyLogger.enableCustomLog);
    XCTAssertTrue(logger.enableWebViewLog == copyLogger.enableWebViewLog);
    XCTAssertTrue(logger.logLevelFilter == copyLogger.logLevelFilter);
    
    
#if !TARGET_OS_TV
    NSDictionary *testSRDict = @{
        FT_R_SR_SAMPLERATE:@"0.8",
        FT_R_SR_ON_ERROR_SAMPLE_RATE:@"0.5",
    };
    FTSessionReplayConfig *srConfig = [[FTSessionReplayConfig alloc]init];
    FTSessionReplayConfig *copySrConfig = [srConfig copy];
    [copySrConfig mergeWithRemoteConfigModel:[[FTRemoteConfigModel alloc] initWithDict:testSRDict]];
    XCTAssertTrue(srConfig.sampleRate == copySrConfig.sampleRate);
    XCTAssertTrue(srConfig.sessionReplayOnErrorSampleRate == copySrConfig.sessionReplayOnErrorSampleRate);
#endif
}
- (void)testRemoteWebViewConfigurationSerializationPreservesEmptyHosts {
    FTRemoteConfigModel *model = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_ALLOW_WEBVIEW_HOST: @"[]",
        FT_R_LOG_ENABLE_WEBVIEW_LOG: @(YES),
    }];

    XCTAssertEqualObjects(model.rumAllowWebViewHost, @[]);
    XCTAssertEqualObjects(model.logEnableWebViewLog, @(YES));
    XCTAssertEqualObjects(model.toDictionary[FT_R_RUM_ALLOW_WEBVIEW_HOST], @"[]");
    XCTAssertEqualObjects(model.toDictionary[FT_R_LOG_ENABLE_WEBVIEW_LOG], @(YES));
    FTRemoteConfigModel *copy = [model copy];
    XCTAssertEqualObjects(copy.rumAllowWebViewHost, @[]);
    XCTAssertEqualObjects(copy.logEnableWebViewLog, @(YES));
}

- (void)testRemoteURLConnectionConfigurationSerializationAndCopy {
    FTRemoteConfigModel *model = [[FTRemoteConfigModel alloc] initWithDict:@{
        FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE: @YES,
        FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION: @NO,
    }];
    XCTAssertEqualObjects(model.rumEnableTraceURLConnectionResource, @YES);
    XCTAssertEqualObjects(model.traceEnableAutoTraceURLConnection, @NO);
    XCTAssertEqualObjects(model.toDictionary[FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE], @YES);
    XCTAssertEqualObjects(model.toDictionary[FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION], @NO);
    FTRemoteConfigModel *copy = [model copy];
    XCTAssertEqualObjects(copy.rumEnableTraceURLConnectionResource, @YES);
    XCTAssertEqualObjects(copy.traceEnableAutoTraceURLConnection, @NO);
}
- (void)testDefaultUpdateRemoteConfig{
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    NSString *datakit = @"http://datakit-test.com";
    NSString *appId = @"appid-test";
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    self.expectation = [self expectationWithDescription:@"UpdateRemoteConfig"];
    [self clearRemoteConfigCache];
    dispatch_semaphore_t allowRemoteConfig = dispatch_semaphore_create(0);
    
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:datakit];
    config.remoteConfiguration = YES;
    config.remoteConfigFetchCompletionBlock = ^FTRemoteConfigModel *(BOOL success, NSError *error, FTRemoteConfigModel *model, NSDictionary *content) {
        XCTAssertTrue(success);
        XCTAssertNil(error);
        // The SDK applies the fetched config after this callback returns.
        XCTAssertEqual(dispatch_semaphore_wait(allowRemoteConfig, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)), 0L);
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    [FTRemoteConfigManager sharedInstance].delegate = self;
    FTRumConfig *rum = [[FTRumConfig alloc]initWithAppid:appId];
    rum.samplerate = 0;
    rum.sessionOnErrorSampleRate = 0;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    FTLoggerConfig *log = [[FTLoggerConfig alloc]init];
    log.enableCustomLog = NO;
    log.enableWebViewLog = NO;
    log.samplerate = 0;
    FTTraceConfig *trace = [[FTTraceConfig alloc]init];
    trace.samplerate = 0;
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:log];
    [[FTMobileAgent sharedInstance] startTraceWithConfigOptions:trace];

    FTRUMManager *rumManager = [FTGlobalRumManager sharedInstance].rumManager;
    @try {
        [[FTExternalDataManager sharedManager] addAction:@"testUpdate_no" actionType:@"test" property:nil];
        [rumManager syncProcess];
    } @finally {
        dispatch_semaphore_signal(allowRemoteConfig);
    }
    [self waitForExpectations:@[self.expectation] timeout:5];

    dispatch_sync([FTLogger sharedInstance].loggerQueue, ^{
        FTLoggerConfig *log = [FTLogger sharedInstance].config;
        XCTAssertTrue([[FTLogger sharedInstance].logLevelFilterSet containsObject:@"logTest"]);
        XCTAssertTrue(log.enableCustomLog == YES);
        XCTAssertTrue(log.enableWebViewLog == YES);
        XCTAssertTrue(log.samplerate == 100);
    });
    XCTAssertTrue([FTTrackDataManager sharedInstance].autoSync == NO);
    dispatch_sync([FTTrackDataManager sharedInstance].dataUploadWorker.networkQueue, ^{
        XCTAssertTrue([FTTrackDataManager sharedInstance].dataUploadWorker.syncSleepTime == 300);
        XCTAssertTrue([FTTrackDataManager sharedInstance].dataUploadWorker.uploadPageSize == 15);
    });
    NSDictionary *lastFetchedRemoteConfig = [self waitForLastFetchedRemoteConfigMatching:^BOOL(NSDictionary *dict) {
        return dict.count > 0;
    } timeout:1];
    XCTAssertTrue(lastFetchedRemoteConfig != nil);
    NSDictionary *traceHeader = [[FTExternalDataManager sharedManager] getTraceHeaderWithUrl:[NSURL URLWithString:@"http:test.com"]];
    XCTAssertTrue([traceHeader[FT_NETWORK_DDTRACE_SAMPLING_PRIORITY] intValue] == 2);
    
    [[FTExternalDataManager sharedManager] addAction:@"testUpdate" actionType:@"test" property:nil];
    
    [rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:100 withType:FT_DATA_TYPE_RUM];
    NSMutableArray<NSString *> *actionNames = [NSMutableArray array];
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            [actionNames addObject:tags[FT_KEY_ACTION_NAME] ?: @""];
        }
    }];
    XCTAssertEqualObjects(actionNames, (@[@"testUpdate"]));
    
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (id<OHHTTPStubsDescriptor>)mockRemoteData{
    return [self mockRemoteDataCallBack:nil withOriginalRemoteDict:nil];
}
- (id<OHHTTPStubsDescriptor>)mockRemoteDataWithResponseDelay:(NSTimeInterval)responseDelay {
    return [self mockRemoteDataCallBack:nil withOriginalRemoteDict:nil responseDelay:responseDelay];
}
- (id<OHHTTPStubsDescriptor>)mockRemoteDataCallBack:(nullable void (^)(int))callback withOriginalRemoteDict:(nullable NSDictionary *)originalRemoteDict{
    return [self mockRemoteDataCallBack:callback withOriginalRemoteDict:originalRemoteDict responseDelay:0];
}
- (id<OHHTTPStubsDescriptor>)mockRemoteDataCallBack:(nullable void (^)(int))callback withOriginalRemoteDict:(nullable NSDictionary *)originalRemoteDict responseDelay:(NSTimeInterval)responseDelay{
    NSString *datakit = @"http://datakit-test.com";
    NSString *prefix = @"R.appid-test.";
    NSDictionary *defaultOriginalDict = @{
        FT_R_AUTO_SYNC: @NO,
        FT_R_SERVICE_NAME: @"debug",
        FT_R_SYNC_PAGE_SIZE: @15,
        FT_R_SYNC_SLEEP_TIME: @300,
        FT_R_COMPRESS_INTAKE_REQUESTS: @YES,
        FT_R_LOG_LEVEL_FILTERS: @"[\"logTest\"]",
        FT_R_LOG_ENABLE_CUSTOM_LOG: @YES,
        FT_R_LOG_ENABLE_WEBVIEW_LOG: @YES,
        FT_R_TRACE_SAMPLERATE:@(1),
        FT_R_RUM_SAMPLERATE:@(1),
        FT_R_LOG_SAMPLERATE:@(1),
    };
    NSDictionary *effectiveOriginalDict = originalRemoteDict ?: defaultOriginalDict;
    
    NSMutableDictionary *remoteDict = [NSMutableDictionary dictionary];
    [effectiveOriginalDict enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        NSString *newKey = [NSString stringWithFormat:@"%@%@", prefix, key];
        remoteDict[newKey] = obj;
    }];
    
    NSDictionary *content = @{@"content":remoteDict};
    NSString *contentStr = [FTJSONUtil convertToJsonDataWithObject:content];
    if (!contentStr) {
        contentStr = @"{\"content\": {}}";
    }
    __block int count = 0;
    id<OHHTTPStubsDescriptor> stubs = [OHHTTPStubs stubRequestsPassingTest:^BOOL(NSURLRequest *request) {
        return [request.URL.host isEqualToString:[NSURL URLWithString:datakit].host];
    } withStubResponse:^OHHTTPStubsResponse*(NSURLRequest *request) {
        count++;
        if (callback) {
            callback(count);
        }
        OHHTTPStubsResponse *response = [OHHTTPStubsResponse responseWithData:[contentStr dataUsingEncoding:NSUTF8StringEncoding] statusCode:200 headers:nil];
        if (responseDelay > 0) {
            return [response requestTime:responseDelay responseTime:0];
        }
        return response;
    }];
    return stubs;
}
- (void)remoteConfigurationDidChange{
    if (self.expectation) {
        [[FTSDKAgent sharedInstance] remoteConfigurationDidChange];
        [self.expectation fulfill];
    }
}
- (void)testUpdateRemoteConfigWithMiniUpdateInterval_disable{
    [self updateRemoteConfigWithMiniUpdateIntervalWithEnable:NO];
}
- (void)testUpdateRemoteConfigWithMiniUpdateInterval_enable_greaterThenInterval{
    [self updateRemoteConfigWithMiniUpdateIntervalWithEnable:YES];
}
- (void)testUpdateRemoteConfigWithMiniUpdateInterval_enable_lessThenInterval{
    [self clearRemoteConfigCache];
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    [self waitForTimeInterval:1];
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"testDisableRemoteConfig"];
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:5 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == NO);
        XCTAssertTrue(error.code == FTRemoteConfigErrorCodeIntervalNotMet);
        [expectation fulfill];
        return model;
    }];
    [self waitForExpectations:@[expectation] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (void)testUpdateRemoteConfigWithMiniUpdateInterval_enable_isFetching{
    [self clearRemoteConfigCache];
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    [self waitForTimeInterval:1];
    
    XCTestExpectation *expectation1 = [self expectationWithDescription:@"expectation1"];
    XCTestExpectation *expectation2 = [self expectationWithDescription:@"expectation2"];
    
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == YES);
        [expectation1 fulfill];
        return model;
    }];
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 callback:^(BOOL success, NSDictionary<NSString *,id> * _Nullable config) {
        XCTAssertTrue(success == NO);
        [expectation2 fulfill];
    }];
    [self waitForExpectations:@[expectation1,expectation2] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (void)testUpdateRemoteConfigCallBack_configFormat{
    [self clearRemoteConfigCache];
    NSDictionary *remoteDict = @{
        FT_R_AUTO_SYNC: @YES,
        FT_R_SYNC_PAGE_SIZE: @20,
        FT_R_SYNC_SLEEP_TIME: @300,
        FT_R_COMPRESS_INTAKE_REQUESTS: @YES,
        FT_R_LOG_LEVEL_FILTERS: @"[\"logTest\"]",
        FT_R_LOG_ENABLE_CUSTOM_LOG: @YES
    };
    
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteDataCallBack:nil withOriginalRemoteDict:remoteDict];
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    [self waitForTimeInterval:1];
    
    XCTestExpectation *expectation1 = [self expectationWithDescription:@"expectation1"];
    
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 callback:^(BOOL success, NSDictionary<NSString *,id> * _Nullable config) {
        XCTAssertTrue(success == YES);
        XCTAssertTrue(config != nil && [config isKindOfClass:NSDictionary.class]);
        NSMutableDictionary *content = [NSMutableDictionary dictionaryWithDictionary:config];
        [content removeObjectForKey:@"MD5"];
        XCTAssertTrue([content isEqualToDictionary:remoteDict]);
        [expectation1 fulfill];
    }];
    [self waitForExpectations:@[expectation1] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
/**
 * Verification: No crashes occur when call '+updateRemoteConfig','+updateRemoteConfigWithMiniUpdateInterval' method
 *  during SDK shutdown.
 */
- (void)testSDKShutdown{
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    
    XCTestExpectation *exp = [[XCTestExpectation alloc] initWithDescription:@"Thread contention test"];
    dispatch_queue_t queue1 = dispatch_queue_create("com.queue1", DISPATCH_QUEUE_SERIAL);
    dispatch_queue_t queue2 = dispatch_queue_create("com.queue2", DISPATCH_QUEUE_SERIAL);
    
    for (NSInteger i = 0; i < 500; i++) {
        dispatch_async(queue1, ^{
            [FTMobileAgent updateRemoteConfig];
        });
        
        dispatch_async(queue2, ^{
            [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:nil];
        });
        
        dispatch_async(dispatch_get_main_queue(), ^{
            [FTMobileAgent shutDown];
            [self sdkInitWithRemoteConfiguration:YES interval:60];
        });
    }
    
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [exp fulfill];
    });
    
    [self waitForExpectations:@[exp] timeout:30];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}

- (void)updateRemoteConfigWithMiniUpdateIntervalWithEnable:(BOOL)enable{
    [self clearRemoteConfigCache];
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    [self sdkInitWithRemoteConfiguration:enable interval:60];
    [self waitForTimeInterval:1];
    NSDictionary *remoteConfig = [[FTRemoteConfigManager sharedInstance] getLastFetchedRemoteConfig];
    if (enable) {
        XCTAssertTrue(remoteConfig != nil);
    }else{
        XCTAssertTrue(remoteConfig == nil);
    }
    XCTestExpectation *expectation = [self expectationWithDescription:@"testDisableRemoteConfig"];
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == enable);
        [expectation fulfill];
        return nil;
    }];
    [self waitForExpectations:@[expectation] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (void)sdkInitWithRemoteConfiguration:(BOOL)enable interval:(int)interval{
    [self sdkInitWithRemoteConfiguration:enable interval:interval block:nil];
}
- (void)sdkInitWithRemoteConfiguration:(BOOL)enable interval:(int)interval block:(nullable FTRemoteConfigFetchCompletionBlock)block{
    NSString *datakit = @"http://datakit-test.com";
    NSString *appId = @"appid-test";
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:datakit];
    config.remoteConfiguration = enable;
    config.remoteConfigMiniUpdateInterval = interval;
    config.remoteConfigFetchCompletionBlock = block;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rum = [[FTRumConfig alloc]initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    FTLoggerConfig *log = [[FTLoggerConfig alloc]init];
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:log];
}
#pragma mark ========== RemoteConfigError ============
- (void)testRemoteConfigError_SDKNotInitialized{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"SDKNotInitialized"];
    
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == NO);
        XCTAssertEqual(error.code, FTRemoteConfigErrorCodeSDKNotInitialized);
        [expectation fulfill];
        return nil;
    }];
    [self waitForExpectations:@[expectation] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}

- (void)testRemoteConfigError_Disabled{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Disabled"];
    [self sdkInitWithRemoteConfiguration:NO interval:60];
    
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == NO);
        XCTAssertEqual(error.code, FTRemoteConfigErrorCodeDisabled);
        [expectation fulfill];
        return nil;
    }];
    [self waitForExpectations:@[expectation] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}

- (void)testRemoteConfigError_IntervalNotMet{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"IntervalNotMet"];
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    [self waitForTimeInterval:1];
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:10 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == NO);
        XCTAssertEqual(error.code, FTRemoteConfigErrorCodeIntervalNotMet);
        [expectation fulfill];
        return nil;
    }];
    [self waitForExpectations:@[expectation] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (void)testRemoteConfigError_Requesting{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteDataWithResponseDelay:0.5];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    XCTestExpectation *initialRequestExpectation = [self expectationWithDescription:@"InitialRequest"];
    [self sdkInitWithRemoteConfiguration:YES interval:60 block:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == YES);
        [initialRequestExpectation fulfill];
        return nil;
    }];
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == NO);
        XCTAssertEqual(error.code, FTRemoteConfigErrorCodeRequesting);
        [expectation fulfill];
        return nil;
    }];
    [self waitForExpectations:@[expectation, initialRequestExpectation] timeout:10];
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
#pragma mark ==================FTRemoteConfigFetchCompletionBlock========================

- (void)testFetchCompletionBlock_return_nil_method{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    [self waitForRemoteConfigApplication];

    __block FTRemoteConfigModel *resultModel;
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == YES);
        resultModel = [model copy];
        [expectation fulfill];
        return nil;
    }];
    [self waitForExpectations:@[expectation] timeout:10];
    [self waitForRemoteConfigApplication];
    XCTAssertTrue([resultModel.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
    
}
- (void)testFetchCompletionBlock_return_model_method{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Callback entered"];
    dispatch_semaphore_t allowReturn = dispatch_semaphore_create(0);
    [self sdkInitWithRemoteConfiguration:YES interval:60];
    [self waitForRemoteConfigApplication];

    __block FTRemoteConfigModel *resultModel;
    @try {
        [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
            XCTAssertTrue(success);
            XCTAssertNil(error);
            resultModel = [model copy];
            model.autoSync = @NO;
            model.syncPageSize = @1;
            [expectation fulfill];
            dispatch_semaphore_wait(allowReturn, DISPATCH_TIME_FOREVER);
            return model;
        }];
        [self waitForExpectations:@[expectation] timeout:10];
        // The return value cannot be applied while the callback is still running.
        XCTAssertEqualObjects(resultModel.syncPageSize, @15);
        XCTAssertEqualObjects([FTRemoteConfigManager sharedInstance].lastRemoteModel.syncPageSize, @15);
        dispatch_semaphore_signal(allowReturn);
        [self waitForRemoteConfigApplication];
        FTRemoteConfigModel *appliedModel = [FTRemoteConfigManager sharedInstance].lastRemoteModel;
        XCTAssertEqualObjects(appliedModel.autoSync, @NO);
        XCTAssertEqualObjects(appliedModel.syncPageSize, @1);
    } @finally {
        dispatch_semaphore_signal(allowReturn);
        [self waitForRemoteConfigApplication];
        [OHHTTPStubs removeStub:stubs];
    }
}

- (void)waitForRemoteConfigApplication {
    FTRemoteConfigManager *manager = [FTRemoteConfigManager sharedInstance];
    // isFetching becomes NO after the callback returns, the delegate applies the
    // model and the manager queues its cache snapshot. Callback fulfillment alone is too early.
    NSPredicate *idle = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary *bindings) {
        return !manager.isFetching;
    }];
    XCTestExpectation *applied = [[XCTNSPredicateExpectation alloc] initWithPredicate:idle object:manager];
    [self waitForExpectations:@[applied] timeout:10];
}

- (void)testFetchCompletionBlock_return_nil_global{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    __block FTRemoteConfigModel *resultModel;

    [self sdkInitWithRemoteConfiguration:YES interval:60 block:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        resultModel = [model copy];
        [expectation fulfill];
        return nil;
    }];
   
    [self waitForExpectations:@[expectation] timeout:10];
    [self waitForRemoteConfigApplication];
    XCTAssertTrue([resultModel.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
    
}

- (void)testFetchCompletionBlock_return_model_global{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    __block FTRemoteConfigModel *resultModel;

    [self sdkInitWithRemoteConfiguration:YES interval:60 block:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        resultModel = [model copy];
        model.syncPageSize = @(2);
        [expectation fulfill];
        return model;
    }];
    
    [self waitForExpectations:@[expectation] timeout:10];
    [self waitForRemoteConfigApplication];
    XCTAssertFalse([resultModel.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
    
}
- (void)testFetchCompletionBlock_return_model{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    XCTestExpectation *expectation2 = [self expectationWithDescription:@"Requesting2"];

    __block FTRemoteConfigModel *resultModel;

    [self sdkInitWithRemoteConfiguration:YES interval:60 block:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        resultModel = [model copy];
        resultModel.syncPageSize = @(2);
        [expectation fulfill];
        return resultModel;
    }];
    
    [self waitForRemoteConfigApplication];

    __block FTRemoteConfigModel *resultModel2;
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == YES);
        resultModel2 = [model copy];
        resultModel2.syncPageSize = @(1);
        [expectation2 fulfill];
        return resultModel2;
    }];
    
    [self waitForExpectations:@[expectation,expectation2] timeout:10];
    [self waitForRemoteConfigApplication];
    XCTAssertFalse([resultModel.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    XCTAssertTrue([resultModel2.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}
- (void)testFetchCompletionBlock_return_nil{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteData];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    XCTestExpectation *expectation2 = [self expectationWithDescription:@"Requesting2"];

    __block FTRemoteConfigModel *resultModel;

    [self sdkInitWithRemoteConfiguration:YES interval:60 block:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        model.serviceName = @"a";
        resultModel = [model copy];
        [expectation fulfill];
        return nil;
    }];
    
    [self waitForRemoteConfigApplication];

    __block FTRemoteConfigModel *resultModel2;
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertTrue(success == YES);
        model.serviceName = @"b";
        resultModel2 = [model copy];
        [expectation2 fulfill];
        return nil;
    }];
    
    [self waitForExpectations:@[expectation,expectation2] timeout:10];
    [self waitForRemoteConfigApplication];
    XCTAssertFalse([resultModel.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    XCTAssertFalse([resultModel2.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}

#pragma mark ==================FTRemoteConfig custom content========================

- (void)testCustomContent{
    id<OHHTTPStubsDescriptor> stubs = [self mockRemoteDataCallBack:nil withOriginalRemoteDict:@{@"vips":@"[\"user1\"]"}];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Requesting"];
    __block FTRemoteConfigModel *resultModel;

    [self sdkInitWithRemoteConfiguration:YES interval:60 block:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        resultModel = [model copy];
        XCTAssertTrue([content[@"vips"] isEqualToString:@"[\"user1\"]"]);
        [expectation fulfill];
        return nil;
    }];
   
    [self waitForExpectations:@[expectation] timeout:10];
    [self waitForRemoteConfigApplication];
    XCTAssertTrue([resultModel.toDictionary isEqualToDictionary:[[FTRemoteConfigManager sharedInstance].lastRemoteModel toDictionary]]);
    NSDictionary *dict = [self waitForLastFetchedRemoteConfigMatching:^BOOL(NSDictionary *dict) {
        return [dict[@"vips"] isEqualToString:@"[\"user1\"]"];
    } timeout:1];
    XCTAssertTrue([dict[@"vips"] isEqualToString:@"[\"user1\"]"]);
    
    [OHHTTPStubs removeStub:stubs];
    [FTMobileAgent shutDown];
}

#pragma mark  ================== Network Configured ========================
- (void)testIsNetworkConfiguredForRemote_WithoutAppId {
    [self clearRemoteConfigCache];
    
    NSString *datakit = @"http://datakit-test.com";
    
    FTSDKConfig *config = [[FTSDKConfig alloc] init];
    config.remoteConfiguration = YES;
    config.remoteConfigMiniUpdateInterval = 0;
    config.enableDataFilter = NO;
    [FTMobileAgent startWithConfigOptions:config];
    
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    [FTMobileAgent setDatakitURL:datakit];
    
    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"RemoteConfigUpdateWithoutAppId"];
    
    [FTMobileAgent updateRemoteConfigWithMiniUpdateInterval:0 completion:^FTRemoteConfigModel * _Nullable(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        XCTAssertFalse(success);
        XCTAssertEqual(error.code, FTRemoteConfigErrorCodeSyncConfigMissing);
        [expectation fulfill];
        return nil;
    }];
    
    [self waitForExpectations:@[expectation] timeout:10];
    
    [FTMobileAgent shutDown];
}

- (void)testInnerUpdateRemoteConfig_NoNetworkConfigured {
    [self clearRemoteConfigCache];
    
    NSString *datakit = @"http://datakit-test.com";
    NSString *appId = @"appid-test";
    
    __block int requestCount = 0;
    
    id<OHHTTPStubsDescriptor> remoteStub = [OHHTTPStubs stubRequestsPassingTest:^BOOL(NSURLRequest *request) {
        return [request.URL.host isEqualToString:[NSURL URLWithString:datakit].host];
    } withStubResponse:^OHHTTPStubsResponse*(NSURLRequest *request) {
        requestCount++;
        NSDictionary *content = @{@"content": @{}};
        NSString *contentStr = [FTJSONUtil convertToJsonDataWithObject:content];
        return [OHHTTPStubsResponse responseWithData:[contentStr dataUsingEncoding:NSUTF8StringEncoding] statusCode:200 headers:nil];
    }];
    
    FTSDKConfig *config = [[FTSDKConfig alloc] init];
    config.remoteConfiguration = YES;
    config.remoteConfigMiniUpdateInterval = 0;
    config.enableDataFilter = NO;
    [FTMobileAgent startWithConfigOptions:config];
    
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    
    [self waitForTimeInterval:0.5];
    
    XCTAssertEqual(requestCount, 0, @"innerUpdateRemoteConfig should not send network requests when upload address is not configured");
    
    [OHHTTPStubs removeStub:remoteStub];
    [FTMobileAgent shutDown];
}

- (void)testInnerUpdateRemoteConfig_NoAppId {
    [self clearRemoteConfigCache];
    
    NSString *datakit = @"http://datakit-test.com";
    
    __block int requestCount = 0;
    
    id<OHHTTPStubsDescriptor> remoteStub = [OHHTTPStubs stubRequestsPassingTest:^BOOL(NSURLRequest *request) {
        return [request.URL.host isEqualToString:[NSURL URLWithString:datakit].host];
    } withStubResponse:^OHHTTPStubsResponse*(NSURLRequest *request) {
        requestCount++;
        NSDictionary *content = @{@"content": @{}};
        NSString *contentStr = [FTJSONUtil convertToJsonDataWithObject:content];
        return [OHHTTPStubsResponse responseWithData:[contentStr dataUsingEncoding:NSUTF8StringEncoding] statusCode:200 headers:nil];
    }];
    
    FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:datakit];
    config.remoteConfiguration = YES;
    config.remoteConfigMiniUpdateInterval = 0;
    config.enableDataFilter = NO;
    [FTMobileAgent startWithConfigOptions:config];
    
    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    [self waitForTimeInterval:0.5];
    
    XCTAssertEqual(requestCount, 0, @"innerUpdateRemoteConfig should not send network requests when appId is not set");
    
    [OHHTTPStubs removeStub:remoteStub];
    [FTMobileAgent shutDown];
}

- (void)testInnerUpdateRemoteConfig_TriggeredBySetDatakitURL {
    [self clearRemoteConfigCache];
    
    NSString *datakit = @"http://datakit-test.com";
    NSString *appId = @"appid-test";
    
    __block int requestCount = 0;
    XCTestExpectation *expectation = [self expectationWithDescription:@"RemoteConfigUpdateTriggered"];
    
    id<OHHTTPStubsDescriptor> remoteStub = [OHHTTPStubs stubRequestsPassingTest:^BOOL(NSURLRequest *request) {
        return [request.URL.host isEqualToString:[NSURL URLWithString:datakit].host];
    } withStubResponse:^OHHTTPStubsResponse*(NSURLRequest *request) {
        requestCount++;
        if (requestCount == 1) {
            NSDictionary *content = @{@"content": @{}};
            NSString *contentStr = [FTJSONUtil convertToJsonDataWithObject:content];
            [expectation fulfill];
            return [OHHTTPStubsResponse responseWithData:[contentStr dataUsingEncoding:NSUTF8StringEncoding] statusCode:200 headers:nil];
        }
        return nil;
    }];
    
    FTSDKConfig *config = [[FTSDKConfig alloc] init];
    config.remoteConfiguration = YES;
    config.remoteConfigMiniUpdateInterval = 0;
    config.enableDataFilter = NO;
    [FTMobileAgent startWithConfigOptions:config];
    
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    [self waitForTimeInterval:0.5];
    
    XCTAssertEqual(requestCount, 0, @"No remoteConfig update should be triggered during initialization without upload address");
    
    [FTMobileAgent setDatakitURL:datakit];
    
    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    [self waitForExpectations:@[expectation] timeout:5];
    
    XCTAssertEqual(requestCount, 1, @"One remoteConfig update should be triggered after calling setDatakitURL");
    
    [OHHTTPStubs removeStub:remoteStub];
    [FTMobileAgent shutDown];
}

- (void)testInnerUpdateRemoteConfig_TriggeredBySetDatawayURL {
    [self clearRemoteConfigCache];
    
    NSString *dataway = @"http://dataway-test.com";
    NSString *token = @"test-token";
    NSString *appId = @"appid-test";
    
    __block int requestCount = 0;
    XCTestExpectation *expectation = [self expectationWithDescription:@"RemoteConfigUpdateTriggered"];
    
    id<OHHTTPStubsDescriptor> remoteStub = [OHHTTPStubs stubRequestsPassingTest:^BOOL(NSURLRequest *request) {
        return [request.URL.host isEqualToString:[NSURL URLWithString:dataway].host];
    } withStubResponse:^OHHTTPStubsResponse*(NSURLRequest *request) {
        requestCount++;
        if (requestCount == 1) {
            NSDictionary *content = @{@"content": @{}};
            NSString *contentStr = [FTJSONUtil convertToJsonDataWithObject:content];
            [expectation fulfill];
            return [OHHTTPStubsResponse responseWithData:[contentStr dataUsingEncoding:NSUTF8StringEncoding] statusCode:200 headers:nil];
        }
        return nil;
    }];
    
    FTSDKConfig *config = [[FTSDKConfig alloc] init];
    config.remoteConfiguration = YES;
    config.remoteConfigMiniUpdateInterval = 0;
    config.enableDataFilter = NO;
    [FTMobileAgent startWithConfigOptions:config];
    
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    [self waitForTimeInterval:0.5];
    
    XCTAssertEqual(requestCount, 0, @"No remoteConfig update should be triggered during initialization without upload address");
    
    [FTMobileAgent setDatawayURL:dataway clientToken:token];
    
    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    XCTAssertEqual([[FTNetworkInfoManager sharedInstance] configState], FTNetworkConfigStateDatawayMode);
    
    [self waitForExpectations:@[expectation] timeout:5];
    
    XCTAssertEqual(requestCount, 1, @"One remoteConfig update should be triggered after calling setDatawayURL");
    
    [OHHTTPStubs removeStub:remoteStub];
    [FTMobileAgent shutDown];
}

- (void)testInnerUpdateRemoteConfig_AlreadyConfigured {
    [self clearRemoteConfigCache];
    
    NSString *datakit = @"http://datakit-test.com";
    NSString *appId = @"appid-test";
    
    __block int requestCount = 0;
    XCTestExpectation *expectation = [self expectationWithDescription:@"RemoteConfigUpdateTriggered"];
    
    id<OHHTTPStubsDescriptor> remoteStub = [OHHTTPStubs stubRequestsPassingTest:^BOOL(NSURLRequest *request) {
        return [request.URL.host isEqualToString:[NSURL URLWithString:datakit].host];
    } withStubResponse:^OHHTTPStubsResponse*(NSURLRequest *request) {
        requestCount++;
        if (requestCount == 1) {
            NSDictionary *content = @{@"content": @{}};
            NSString *contentStr = [FTJSONUtil convertToJsonDataWithObject:content];
            [expectation fulfill];
            return [OHHTTPStubsResponse responseWithData:[contentStr dataUsingEncoding:NSUTF8StringEncoding] statusCode:200 headers:nil];
        }
        return nil;
    }];
    
    FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:datakit];
    config.remoteConfiguration = YES;
    config.remoteConfigMiniUpdateInterval = 0;
    config.enableDataFilter = NO;
    [FTMobileAgent startWithConfigOptions:config];
    

    XCTAssertTrue([[FTNetworkInfoManager sharedInstance] isNetworkConfigured]);
    XCTAssertFalse([[FTNetworkInfoManager sharedInstance] isNetworkConfiguredForRemote]);
    
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:appId];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rum];
    
    [self waitForExpectations:@[expectation] timeout:5];
    
    XCTAssertEqual(requestCount, 1, @"startRumWithConfigOptions should trigger remoteConfig update when upload address is configured and appId is set");
    
    [OHHTTPStubs removeStub:remoteStub];
    [FTMobileAgent shutDown];
}

@end
