//
//  FTRUMConfigurationTest.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2025/7/25.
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
#import "FTRumConfig.h"
#import "FTMobileSDK.h"
#import "FTSDKConfig+Private.h"
#import "FTLoggerConfig+Private.h"
#import "FTRumConfig+Private.h"
#import "FTMobileAgent+Private.h"
#import "FTTrackerEventDBTool+Test.h"
#import "FTRecordModel.h"
#import "FTConstants.h"
#import "FTTrackDataManager+Test.h"
#import "FTModelHelper.h"
#import "FTGlobalRumManager+Private.h"
#import "FTRUMManager.h"
#import "FTRUMDependencies.h"
#import "FTFatalErrorContext.h"
#import "FTAutoTrackHandler.h"
#import "XCTestCase+Utils.h"
#import "UIEvent+Mock.h"
#import "FTDefaultUIKitViewTrackingHandler.h"
#import "FTDefaultActionTrackingHandler.h"
#import "FTDBDataCachePolicy.h"
#import "AddRumDatasHandlerMock.h"
#import "FTAutoTrackEventResolver.h"
#import "FTAutoTrackHeatmapResolver.h"
#import "FTAutoTrackActionPublisher.h"
#import "FTIssueFieldEnricher.h"
#import "FTVisitorIDConfig+Private.h"
#import "FTVisitorIDManager+Private.h"
#import "FTResourceContentModel.h"
#import <limits.h>
#import <math.h>
typedef FTRUMView* _Nullable (^FTViewTrackingBlock)(UIViewController *viewController);
typedef FTRUMAction* _Nullable (^FTActionTrackingBlock)(UIView *view);
typedef FTRUMAction* _Nullable (^FTLaunchActionTrackingBlock)(FTLaunchType type);

@interface FTRUMManager (FTVisitorIDQueueTesting)
@property (nonatomic, strong) dispatch_queue_t rumQueue;
@end

@class FTCountingIssueDictionary;

@interface FTCountingIssueKeyEnumerator : NSEnumerator
@property (nonatomic, weak) FTCountingIssueDictionary *dictionary;
@property (nonatomic, assign) NSUInteger index;
@end

#pragma mark - Visitor ID configuration and manager

@interface FTVisitorIDTestClock : NSObject <FTVisitorIDClock>
@property (nonatomic, strong) NSDate *date;
@end

@implementation FTVisitorIDTestClock
- (NSDate *)now {
    return self.date;
}
@end

@interface FTVisitorIDTestStorage : NSObject <FTVisitorIDStorage>
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *record;
@property (nonatomic, assign) BOOL failWrites;
@property (nonatomic, assign) NSInteger readCount;
@property (nonatomic, assign) NSInteger writeCount;
@property (nonatomic, assign) NSInteger removeCount;
@end

@implementation FTVisitorIDTestStorage
- (NSDictionary<NSString *,id> *)readRecord {
    self.readCount += 1;
    return [self.record copy];
}
- (BOOL)writeRecord:(NSDictionary<NSString *,id> *)record {
    self.writeCount += 1;
    if (self.failWrites) {
        return NO;
    }
    self.record = [record copy];
    return YES;
}
- (void)removeRecord {
    self.removeCount += 1;
    self.record = nil;
}
@end

@interface FTVisitorIDTest : XCTestCase
@end

@implementation FTVisitorIDTest

- (FTVisitorIDManager *)managerWithStorage:(FTVisitorIDTestStorage *)storage
                                     clock:(FTVisitorIDTestClock *)clock
                                       ttl:(NSTimeInterval)ttl {
    FTVisitorIDManager *manager = [[FTVisitorIDManager alloc] initWithStorage:storage clock:clock];
    [manager configureWithEnabled:YES
                       headerName:@"x-visitor"
                              ttl:ttl
                       urlMatcher:^BOOL(NSURL *url) {
        return [url.host isEqualToString:@"api.example.com"];
    }];
    return manager;
}

- (void)testVisitorConfigurationDefaultsCopySerializationAndValidation {
    FTRumConfig *rum = [[FTRumConfig alloc] initWithAppid:@"appid"];
    XCTAssertNil(rum.visitorIDConfig);

    FTVisitorIDConfig *config = [FTVisitorIDConfig new];
    XCTAssertEqual(config.ttlHours, 24.0);
    config.header = @"x-visitor";
    [config addMatchWithURLPrefix:@"https://api.example.com/base"];
    [config addMatchWithRegularExpression:[NSRegularExpression regularExpressionWithPattern:@"^https://regex\\.example/"
                                                                                     options:0
                                                                                       error:nil]];
    [config addMatchWithHandler:^BOOL(NSURL *url) {
        return [url.path hasSuffix:@"/special"];
    }];
    NSError *error = nil;
    FTVisitorIDConfig *validated = [config validatedCopyWithError:&error];
    XCTAssertNotNil(validated);
    XCTAssertNil(error);
    XCTAssertTrue([validated matchesURL:[NSURL URLWithString:@"https://api.example.com/base/one"]]);
    XCTAssertFalse([validated matchesURL:[NSURL URLWithString:@"https://api.example.com.evil.test/base/one"]]);
    XCTAssertFalse([validated matchesURL:[NSURL URLWithString:@"http://api.example.com/base/one"]]);
    XCTAssertTrue([validated matchesURL:[NSURL URLWithString:@"https://regex.example/api"]]);
    XCTAssertTrue([validated matchesURL:[NSURL URLWithString:@"https://callback.example/special"]]);

    FTVisitorIDConfig *copy = [config copy];
    XCTAssertEqualObjects(copy.header, @"x-visitor");
    XCTAssertEqual(copy.ttlHours, 24.0);
    NSDictionary *dictionary = [copy convertToDictionary];
    FTVisitorIDConfig *decoded = [[FTVisitorIDConfig alloc] initWithDictionary:dictionary];
    XCTAssertEqualObjects(decoded.header, @"x-visitor");
    XCTAssertEqual(decoded.ttlHours, 24.0);
    XCTAssertTrue([decoded matchesURL:[NSURL URLWithString:@"https://api.example.com/base/two"]]);
    XCTAssertTrue([decoded matchesURL:[NSURL URLWithString:@"https://regex.example/two"]]);
    XCTAssertFalse([decoded.debugDescription containsString:@"p012345"]);
}

- (void)testVisitorConfigurationRejectsInvalidHeadersTTLAndRules {
    NSArray *headers = @[[NSNull null], @"", @"X-Visitor", @"bad header", @"cookie",
                         @"traceparent", @"x-datadog-origin", @"x-b3-traceid",
                         @"x-rum-resource-id", @"x-api-key", @"x-xsrf-token", @"x-signature"];
    for (id value in headers) {
        FTVisitorIDConfig *config = [FTVisitorIDConfig new];
        config.header = value == NSNull.null ? nil : value;
        [config addMatchWithURLPrefix:@"https://api.example.com/"];
        XCTAssertNil([config validatedCopyWithError:nil], @"Accepted invalid header: %@", value);
    }
    for (NSNumber *ttl in @[@0, @(-1), @(NAN), @(INFINITY), @(DBL_MAX)]) {
        FTVisitorIDConfig *config = [FTVisitorIDConfig new];
        config.header = @"x-visitor";
        config.ttlHours = ttl.doubleValue;
        [config addMatchWithURLPrefix:@"https://api.example.com/"];
        XCTAssertNil([config validatedCopyWithError:nil], @"Accepted invalid TTL: %@", ttl);
    }
    FTVisitorIDConfig *missingRule = [FTVisitorIDConfig new];
    missingRule.header = @"x-visitor";
    XCTAssertNil([missingRule validatedCopyWithError:nil]);

    FTVisitorIDConfig *emptyRule = [FTVisitorIDConfig new];
    emptyRule.header = @"x-visitor";
    [emptyRule addMatchWithURLPrefix:@""];
    XCTAssertNil([emptyRule validatedCopyWithError:nil]);
}

- (void)testVisitorHeaderRequiresFullStringMatch {
    NSArray<NSString *> *headers = @[
        @"x-visitor\n", @"x-visitor\r", @"x-visitor\r\n",
        @"host\n", @"cookie\r\n", @"traceparent\n",
        @"\nx-visitor", @"x-\nvisitor", @"x-visitor\t",
        @" x-visitor", @"x-visitor ", @"x-visitor\u2028", @"x-visitor\u2029",
        [NSString stringWithFormat:@"x-visitor%C", (unichar)0x0085],
        [NSString stringWithFormat:@"x-visitor%C", (unichar)0],
    ];
    for (NSString *header in headers) {
        FTVisitorIDConfig *config = [FTVisitorIDConfig new];
        config.header = header;
        [config addMatchWithURLPrefix:@"https://api.example.com/"];
        NSError *error = nil;
        XCTAssertNil([config validatedCopyWithError:&error], @"Accepted invalid header bytes: %@",
                     [header dataUsingEncoding:NSUTF8StringEncoding]);
        XCTAssertNotNil(error);
    }
}

- (void)testVisitorHeaderAcceptsLowercaseHTTPTokenCharacters {
    for (NSString *header in @[@"x-visitor-id", @"visitorid",
                               @"!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyz"]) {
        FTVisitorIDConfig *config = [FTVisitorIDConfig new];
        config.header = header;
        [config addMatchWithURLPrefix:@"https://api.example.com/"];
        NSError *error = nil;
        FTVisitorIDConfig *validated = [config validatedCopyWithError:&error];
        XCTAssertNotNil(validated);
        XCTAssertNil(error);
        XCTAssertEqualObjects(validated.header, header);
    }
}

- (void)testVisitorMatcherExceptionIsANonMatchAndDoesNotAbortLaterRules {
    FTVisitorIDConfig *config = [FTVisitorIDConfig new];
    config.header = @"x-visitor";
    [config addMatchWithHandler:^BOOL(NSURL *url) {
        @throw [NSException exceptionWithName:@"test" reason:@"matcher" userInfo:nil];
    }];
    [config addMatchWithURLPrefix:@"https://api.example.com/"];
    FTVisitorIDConfig *validated = [config validatedCopyWithError:nil];
    XCTAssertTrue([validated matchesURL:[NSURL URLWithString:@"https://api.example.com/one"]]);
    XCTAssertFalse([validated matchesURL:[NSURL URLWithString:@"https://other.example/one"]]);
    XCTAssertFalse([validated matchesURL:[NSURL fileURLWithPath:@"/tmp/visitor-id-test"]]);
}

- (void)testDisabledVisitorDoesNotReadOrWriteStorageAndResetClearsPersistedRecord {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *manager = [[FTVisitorIDManager alloc] initWithStorage:storage clock:clock];
    [manager configureWithEnabled:NO headerName:nil ttl:0 urlMatcher:nil];
    XCTAssertNil(manager.snapshot);
    XCTAssertEqual(storage.readCount, 0);
    XCTAssertEqual(storage.writeCount, 0);
    XCTAssertEqual(storage.removeCount, 0);

    storage.record = @{@"version": @1,
                       @"id": @"p0123456789abcdef0123456789abcdef",
                       @"createdAt": @1000};
    [manager reset];
    XCTAssertNil(storage.record);
    XCTAssertEqual(storage.readCount, 0);
    XCTAssertEqual(storage.writeCount, 0);
    XCTAssertEqual(storage.removeCount, 1);
}

- (void)testVisitorFixedTTLBoundaryResetAndClockRollback {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *manager = [self managerWithStorage:storage clock:clock ttl:86400];
    NSString *first = manager.snapshot.value;
    XCTAssertTrue([first hasPrefix:@"p"]);
    XCTAssertEqual(first.length, 33);

    clock.date = [NSDate dateWithTimeIntervalSince1970:87399.999];
    XCTAssertEqualObjects(manager.snapshot.value, first);
    clock.date = [NSDate dateWithTimeIntervalSince1970:87400];
    NSString *expired = manager.snapshot.value;
    XCTAssertNotEqualObjects(expired, first);

    [manager reset];
    NSString *reset = manager.snapshot.value;
    XCTAssertNotEqualObjects(reset, expired);
    XCTAssertEqual(storage.removeCount, 1);

    clock.date = [NSDate dateWithTimeIntervalSince1970:87399];
    NSString *rollback = manager.snapshot.value;
    XCTAssertNotEqualObjects(rollback, reset);
}

- (void)testVisitorPersistenceFailureIsStableUntilExpiry {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    storage.failWrites = YES;
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *manager = [self managerWithStorage:storage clock:clock ttl:10];
    NSString *fallback = manager.snapshot.value;
    XCTAssertTrue([fallback hasPrefix:@"s"]);
    XCTAssertEqual(storage.writeCount, 1);
    for (NSInteger index = 0; index < 20; index++) {
        clock.date = [NSDate dateWithTimeIntervalSince1970:1000 + (index * 0.4)];
        XCTAssertEqualObjects(manager.snapshot.value, fallback);
    }
    XCTAssertEqual(storage.writeCount, 1);
    clock.date = [NSDate dateWithTimeIntervalSince1970:1010];
    XCTAssertNotEqualObjects(manager.snapshot.value, fallback);
    XCTAssertEqual(storage.writeCount, 2);
}

- (void)testVisitorCorruptVersionAndIdentifierFormatRepairAndPersistAcrossManagerRestart {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    storage.record = @{@"version": @99, @"id": @"invalid", @"createdAt": @1000};
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *firstManager = [self managerWithStorage:storage clock:clock ttl:86400];
    NSString *versionRepaired = firstManager.snapshot.value;
    XCTAssertTrue([versionRepaired hasPrefix:@"p"]);
    XCTAssertEqual(storage.writeCount, 1);

    [firstManager shutDown];
    storage.record = @{@"version": @1,
                       @"id": @"p0123456789abcdef0123456789abcdeg",
                       @"createdAt": @1000};
    FTVisitorIDManager *formatManager = [self managerWithStorage:storage clock:clock ttl:86400];
    NSString *formatRepaired = formatManager.snapshot.value;
    XCTAssertTrue([formatRepaired hasPrefix:@"p"]);
    XCTAssertNotEqualObjects(formatRepaired, versionRepaired);
    XCTAssertEqual(storage.writeCount, 2);

    [formatManager shutDown];
    FTVisitorIDManager *restartManager = [self managerWithStorage:storage clock:clock ttl:86400];
    XCTAssertEqualObjects(restartManager.snapshot.value, formatRepaired);
    XCTAssertEqual(storage.writeCount, 2);
}

- (void)testVisitorConcurrentReadsReturnOneIdentifier {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *manager = [self managerWithStorage:storage clock:clock ttl:86400];
    NSMutableSet<NSString *> *values = [NSMutableSet set];
    dispatch_group_t group = dispatch_group_create();
    for (NSInteger index = 0; index < 100; index++) {
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *value = manager.snapshot.value;
            @synchronized (values) {
                [values addObject:value];
            }
        });
    }
    XCTAssertEqual(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0);
    XCTAssertEqual(values.count, 1);
    XCTAssertEqual(storage.writeCount, 1);
}

- (void)testVisitorURLNonMatchDoesNotAcquireIdentifier {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *manager = [[FTVisitorIDManager alloc] initWithStorage:storage clock:clock];
    [manager configureWithEnabled:YES headerName:@"x-visitor" ttl:86400 urlMatcher:^BOOL(NSURL *url) {
        return NO;
    }];
    NSInteger readsAfterConfiguration = storage.readCount;
    NSInteger writesAfterConfiguration = storage.writeCount;
    XCTAssertNil([manager requestSnapshotForURL:[NSURL URLWithString:@"https://other.example/"]]);
    XCTAssertEqual(storage.readCount, readsAfterConfiguration);
    XCTAssertEqual(storage.writeCount, writesAfterConfiguration);
}

- (void)testResourceVisitorBindingIsOneShotAndSurvivesReset {
    FTVisitorIDTestStorage *storage = [FTVisitorIDTestStorage new];
    FTVisitorIDTestClock *clock = [FTVisitorIDTestClock new];
    clock.date = [NSDate dateWithTimeIntervalSince1970:1000];
    FTVisitorIDManager *manager = [self managerWithStorage:storage clock:clock ttl:86400];
    NSString *requestVisitorID = manager.snapshot.value;
    [manager bindResourceVisitorID:requestVisitorID forKey:@"resource-key"];

    [manager reset];
    XCTAssertNotEqualObjects(manager.snapshot.value, requestVisitorID);
    XCTAssertEqualObjects([manager consumeResourceVisitorIDForKey:@"resource-key"], requestVisitorID);
    XCTAssertNil([manager consumeResourceVisitorIDForKey:@"resource-key"]);
}

@end

@interface FTCountingIssueDictionary : NSDictionary
@property (nonatomic, assign) NSUInteger totalEntryCount;
@property (nonatomic, assign) NSUInteger invalidEntryCount;
@property (nonatomic, assign) NSUInteger visitedEntryCount;
@end

@implementation FTCountingIssueKeyEnumerator

- (id)nextObject {
    FTCountingIssueDictionary *dictionary = self.dictionary;
    if (!dictionary || self.index >= dictionary.totalEntryCount) {
        return nil;
    }
    NSUInteger index = self.index++;
    dictionary.visitedEntryCount += 1;
    if (index < dictionary.invalidEntryCount) {
        return @"";
    }
    return [NSString stringWithFormat:@"field_%lu", (unsigned long)index];
}

@end

@implementation FTCountingIssueDictionary

- (NSUInteger)count {
    return self.totalEntryCount;
}

- (NSEnumerator *)keyEnumerator {
    FTCountingIssueKeyEnumerator *enumerator = [FTCountingIssueKeyEnumerator new];
    enumerator.dictionary = self;
    return enumerator;
}

- (id)objectForKey:(id)aKey {
    return @1;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

@end

#if TARGET_OS_IOS || TARGET_OS_TV
@interface FTAutoTrackHandler (SwiftUIRUMViewTest)
- (void)applicationWillEnterForeground;
- (void)notifyOnAppearWithIdentity:(NSString *)identity name:(NSString *)name property:(nullable NSDictionary *)property loadTime:(NSNumber *)loadTime;
- (void)notifyOnDisappearWithIdentity:(NSString *)identity;
#if TARGET_OS_IOS
- (void)notify_swiftUIActionWithName:(NSString *)actionName property:(nullable NSDictionary *)property;
#endif
@end
#endif

#if TARGET_OS_IOS
@interface UIApplication (FTAutoTrackTest)
- (void)ftTrackTouchEvent:(UIEvent *)event;
@end
#endif

@interface ModalViewController : UIViewController

@end

@implementation ModalViewController


@end

@interface FTKeyboardWindowForAutoTrackTest : UIWindow
@end

@implementation FTKeyboardWindowForAutoTrackTest
@end

static void FTNotifyAutoTrackTestAction(UIView *view) {
#if TARGET_OS_IOS
    [[FTAutoTrackHandler sharedInstance].actionHandler notify_sendAction:view heatmapTargetView:view locationResolver:nil];
#elif TARGET_OS_TV
    [[FTAutoTrackHandler sharedInstance].actionHandler notify_sendActionWithPressType:UIPressTypeSelect view:view];
#endif
}

@interface TestTrackingHandler : NSObject<FTUIKitViewTrackingHandler,FTUITouchRUMActionsHandler,FTUIPressRUMActionsHandler>
@property (nonatomic, copy) FTViewTrackingBlock viewTrackingBlock;
@property (nonatomic, copy) FTActionTrackingBlock actionTrackingBlock;
@property (nonatomic, copy) FTLaunchActionTrackingBlock launchActionTrackingBlock;
@end
@implementation TestTrackingHandler

-(FTRUMView *)rumViewForViewController:(UIViewController *)viewController{
    if (self.viewTrackingBlock) {
        return self.viewTrackingBlock(viewController);
    }
    return nil;
}
-(FTRUMAction *)rumActionWithTargetView:(UIView *)targetView{
    if (self.actionTrackingBlock) {
        return self.actionTrackingBlock(targetView);
    }
    return nil;
}

- (nullable FTRUMAction *)rumLaunchActionWithLaunchType:(FTLaunchType)type {
    if (self.launchActionTrackingBlock) {
        return self.launchActionTrackingBlock(type);
    }
    return nil;
}

- (FTRUMAction *)rumActionWithPressType:(UIPressType)type targetView:(UIView *)targetView{
    if (self.actionTrackingBlock) {
        return self.actionTrackingBlock(targetView);
    }
    return nil;
}
@end

@interface TestHeatmapIdentifierRegistry : NSObject<FTHeatmapIdentifierRegistry>
@property (nonatomic, strong) NSDictionary<NSValue *, FTHeatmapIdentifier *> *identifiers;
@property (nonatomic, assign) BOOL enableHeatmap;
- (instancetype)initWithIdentifiers:(NSDictionary<NSValue *, FTHeatmapIdentifier *> *)identifiers;
@end
@implementation TestHeatmapIdentifierRegistry
- (instancetype)initWithIdentifiers:(NSDictionary<NSValue *, FTHeatmapIdentifier *> *)identifiers {
    self = [super init];
    if (self) {
        _identifiers = identifiers;
    }
    return self;
}
- (void)setHeatmapIdentifiers:(NSDictionary<NSValue *,FTHeatmapIdentifier *> *)heatmapIdentifiers {
    self.identifiers = heatmapIdentifiers;
}
- (FTHeatmapIdentifier *)heatmapIdentifierForObject:(id)object {
    NSValue *objectIdentifier = [FTHeatmapIdentifier objectIdentifierForObject:object];
    return objectIdentifier ? self.identifiers[objectIdentifier] : nil;
}
@end

static FTAutoTrackHeatmapResolver *FTMakeHeatmapResolver(TestHeatmapIdentifierRegistry *registry) {
    return [[FTAutoTrackHeatmapResolver alloc]initWithRegistry:registry];
}

static void FTStartAutoTrackActionTest(AddRumDatasHandlerMock *mock,
                                       TestTrackingHandler *handler,
                                       id<FTHeatmapIdentifierRegistry> registry) {
    [[FTAutoTrackHandler sharedInstance] startWithTrackView:NO
                                                     action:YES
                                      addRumDatasDelegate:mock
                                              viewHandler:nil
                                       swiftUIViewHandler:nil
                                            actionHandler:handler
                                  heatmapIdentifierRegistry:registry];
}

@interface FTRUMConfigurationTest : XCTestCase
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *appid;
@end

@implementation FTRUMConfigurationTest

-(void)setUp{
    NSProcessInfo *processInfo = [NSProcessInfo processInfo];
    self.url = [processInfo environment][@"ACCESS_SERVER_URL"];
    self.appid = [processInfo environment][@"APP_ID"];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
}
-(void)tearDown{
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [FTMobileAgent shutDown];
    [[FTVisitorIDManager sharedInstance] reset];
}

- (void)testRUMFreezeThreshold{
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:@"appid"];
    XCTAssertTrue(rumConfig.freezeDurationMs == 250);
    rumConfig.freezeDurationMs = 0;
    XCTAssertTrue(rumConfig.freezeDurationMs == 100);
    rumConfig.freezeDurationMs = 5000;
    XCTAssertTrue(rumConfig.freezeDurationMs == 5000);
}
- (void)testVisitorIDUsesWriteSnapshotAndManagedContextPrecedence {
    __block NSInteger finalModifierMode = 0;
    FTMobileConfig *mobileConfig = [[FTMobileConfig alloc] initWithDatakitUrl:self.url ?: @"http://127.0.0.1:9529"];
    mobileConfig.autoSync = NO;
    mobileConfig.globalContext = @{FT_VISITOR_ID: @"global-attempt"};
    mobileConfig.dataModifier = ^id _Nullable(NSString *key, id value) {
        return [key isEqualToString:FT_VISITOR_ID] ? @"data-modifier-attempt" : nil;
    };
    mobileConfig.lineDataModifier = ^NSDictionary<NSString *,id> * _Nullable(NSString *measurement, NSDictionary<NSString *,id> *data) {
        if (![measurement isEqualToString:FT_RUM_SOURCE_ACTION]) {
            return nil;
        }
        if (finalModifierMode == 1) {
            return @{FT_VISITOR_ID: @"final-override"};
        }
        if (finalModifierMode == 2) {
            return @{FT_VISITOR_ID: NSNull.null};
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:mobileConfig];

    FTRumConfig *rumConfig = [[FTRumConfig alloc] initWithAppid:@"visitor-app"];
    rumConfig.sampleRate = 100;
    rumConfig.enableTraceUserResource = NO;
    rumConfig.globalContext = @{FT_VISITOR_ID: @"rum-global-attempt"};
    FTVisitorIDConfig *visitorConfig = [FTVisitorIDConfig new];
    visitorConfig.header = @"x-visitor";
    [visitorConfig addMatchWithURLPrefix:@"https://api.example.com/"];
    rumConfig.visitorIDConfig = visitorConfig;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[FTExternalDataManager sharedManager] startViewWithName:@"visitor-view"];
    [manager syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];

    NSString *eventVisitorID = [FTVisitorIDManager sharedInstance].snapshot.value;
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    dispatch_async(manager.rumQueue, ^{
        dispatch_semaphore_signal(entered);
        dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
    });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)), 0);
    [[FTExternalDataManager sharedManager] addAction:@"visitor-event-snapshot"
                                         actionType:@"custom"
                                            property:@{FT_VISITOR_ID: @"event-attempt"}];
    [FTSDKAgent resetVisitorID];
    NSString *newVisitorID = [FTVisitorIDManager sharedInstance].snapshot.value;
    XCTAssertNotEqualObjects(newVisitorID, eventVisitorID);
    dispatch_semaphore_signal(release);
    [manager syncProcess];

    FTRUMDependencies *dependencies = [manager valueForKey:@"rumDependencies"];
    FTFatalErrorContextModel *historical = [dependencies.fatalErrorContext currentContextModel];
    XCTAssertEqualObjects(historical.dynamicContext[FT_VISITOR_ID], newVisitorID);
    XCTAssertEqualObjects(historical.lastViewContext[@"tags"][FT_VISITOR_ID], newVisitorID);
    XCTAssertEqualObjects(dependencies.lastViewUserCustomDatas[FT_VISITOR_ID], newVisitorID);

    finalModifierMode = 1;
    [[FTExternalDataManager sharedManager] addAction:@"visitor-final-override" actionType:@"custom" property:nil];
    [manager syncProcess];
    finalModifierMode = 2;
    [[FTExternalDataManager sharedManager] addAction:@"visitor-final-delete" actionType:@"custom" property:nil];
    [manager syncProcess];

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block NSDictionary *snapshotTags = nil;
    __block NSDictionary *overrideTags = nil;
    __block NSDictionary *deleteTags = nil;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if (![source isEqualToString:FT_RUM_SOURCE_ACTION]) {
            return;
        }
        NSString *name = tags[FT_KEY_ACTION_NAME];
        if ([name isEqualToString:@"visitor-event-snapshot"]) {
            snapshotTags = tags;
        } else if ([name isEqualToString:@"visitor-final-override"]) {
            overrideTags = tags;
        } else if ([name isEqualToString:@"visitor-final-delete"]) {
            deleteTags = tags;
        }
    }];
    XCTAssertEqualObjects(snapshotTags[FT_VISITOR_ID], newVisitorID);
    XCTAssertEqualObjects(overrideTags[FT_VISITOR_ID], @"final-override");
    XCTAssertNil(deleteTags[FT_VISITOR_ID]);
    XCTAssertEqualObjects(historical.dynamicContext[FT_VISITOR_ID], newVisitorID);
    XCTAssertEqualObjects([dependencies.fatalErrorContext currentContextModel].dynamicContext[FT_VISITOR_ID], newVisitorID);
}
- (void)testVisitorIDResourceAndNetworkErrorKeepRequestHeaderSnapshotAfterReset {
    FTMobileConfig *mobileConfig = [[FTMobileConfig alloc] initWithDatakitUrl:self.url ?: @"http://127.0.0.1:9529"];
    mobileConfig.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:mobileConfig];

    FTRumConfig *rumConfig = [[FTRumConfig alloc] initWithAppid:@"visitor-resource-app"];
    rumConfig.sampleRate = 100;
    FTVisitorIDConfig *visitorConfig = [FTVisitorIDConfig new];
    visitorConfig.header = @"x-visitor";
    [visitorConfig addMatchWithURLPrefix:@"https://api.example.com/"];
    rumConfig.visitorIDConfig = visitorConfig;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[FTExternalDataManager sharedManager] startViewWithName:@"visitor-resource-view"];
    [manager syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];

    NSURL *url = [NSURL URLWithString:@"https://api.example.com/failure"];
    FTVisitorIDRequestSnapshot *requestSnapshot = [[FTVisitorIDManager sharedInstance] requestSnapshotForURL:url];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:requestSnapshot.value forHTTPHeaderField:requestSnapshot.headerName];
    NSString *resourceKey = @"visitor-resource-key";
    [[FTVisitorIDManager sharedInstance] bindResourceVisitorID:requestSnapshot.value forKey:resourceKey];
    [manager startResourceWithKey:resourceKey property:nil time:[NSDate date]];
    XCTAssertNil([[FTVisitorIDManager sharedInstance] consumeResourceVisitorIDForKey:resourceKey]);

    [FTSDKAgent resetVisitorID];
    XCTAssertNotEqualObjects([FTVisitorIDManager sharedInstance].snapshot.value, requestSnapshot.value);
    [manager stopResourceWithKey:resourceKey property:nil time:[NSDate date]];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url
                                                             statusCode:500
                                                            HTTPVersion:@"1.1"
                                                           headerFields:@{@"Content-Type": @"text/plain"}];
    FTResourceContentModel *content = [[FTResourceContentModel alloc]
        initWithRequest:request
                response:response
                    data:[@"failure" dataUsingEncoding:NSUTF8StringEncoding]
                   error:nil];
    [manager addResourceWithKey:resourceKey
                         metrics:nil
                         content:content
                          spanID:nil
                         traceID:nil];
    [manager syncProcess];

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block NSDictionary *resourceTags = nil;
    __block NSDictionary *errorTags = nil;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_URL] isEqualToString:url.absoluteString]) {
            resourceTags = tags;
        } else if ([source isEqualToString:FT_RUM_SOURCE_ERROR] && [tags[FT_KEY_RESOURCE_URL] isEqualToString:url.absoluteString]) {
            errorTags = tags;
        }
    }];
    XCTAssertEqualObjects([request valueForHTTPHeaderField:@"x-visitor"], requestSnapshot.value);
    XCTAssertEqualObjects(resourceTags[FT_VISITOR_ID], requestSnapshot.value);
    XCTAssertEqualObjects(errorTags[FT_VISITOR_ID], requestSnapshot.value);
}
- (void)testVisitorIDManualResourceKeepsStartSnapshotAfterReset {
    FTMobileConfig *mobileConfig = [[FTMobileConfig alloc] initWithDatakitUrl:self.url ?: @"http://127.0.0.1:9529"];
    mobileConfig.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:mobileConfig];

    FTRumConfig *rumConfig = [[FTRumConfig alloc] initWithAppid:@"visitor-manual-resource-app"];
    rumConfig.sampleRate = 100;
    FTVisitorIDConfig *visitorConfig = [FTVisitorIDConfig new];
    visitorConfig.header = @"x-visitor";
    [visitorConfig addMatchWithURLPrefix:@"https://api.example.com/"];
    rumConfig.visitorIDConfig = visitorConfig;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    FTRUMManager *manager = [FTGlobalRumManager sharedInstance].rumManager;
    [[FTExternalDataManager sharedManager] startViewWithName:@"visitor-manual-resource-view"];
    [manager syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];

    NSString *startVisitorID = [FTVisitorIDManager sharedInstance].snapshot.value;
    NSString *resourceKey = @"visitor-manual-resource-key";
    [manager startResourceWithKey:resourceKey property:nil time:[NSDate date]];
    [FTSDKAgent resetVisitorID];
    NSString *completionVisitorID = [FTVisitorIDManager sharedInstance].snapshot.value;
    XCTAssertNotEqualObjects(completionVisitorID, startVisitorID);
    [manager stopResourceWithKey:resourceKey
                        property:@{FT_VISITOR_ID: @"stop-property-attempt"}
                            time:[NSDate date]];

    NSURL *url = [NSURL URLWithString:@"https://api.example.com/manual-success"];
    NSURLRequest *request = [NSURLRequest requestWithURL:url];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url
                                                             statusCode:200
                                                            HTTPVersion:@"1.1"
                                                           headerFields:@{ @"Content-Type": @"text/plain" }];
    FTResourceContentModel *content = [[FTResourceContentModel alloc]
        initWithRequest:request
                response:response
                    data:[NSData data]
                   error:nil];
    [manager addResourceWithKey:resourceKey metrics:nil content:content spanID:nil traceID:nil];
    [manager syncProcess];

    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block NSDictionary *resourceTags = nil;
    __block NSDictionary *resourceFields = nil;
    [FTModelHelper resolveModelArray:records callBack:^(NSString *source, NSDictionary *tags, NSDictionary *fields, BOOL *stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_RESOURCE] && [tags[FT_KEY_RESOURCE_URL] isEqualToString:url.absoluteString]) {
            resourceTags = tags;
            resourceFields = fields;
        }
    }];
    XCTAssertEqualObjects(resourceTags[FT_VISITOR_ID], startVisitorID);
    XCTAssertNotEqualObjects(resourceTags[FT_VISITOR_ID], completionVisitorID);
    XCTAssertNil(resourceFields[FT_VISITOR_ID]);
}
- (void)testViewLoadingTimeConfiguration {
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:@"appid"];
    XCTAssertTrue(rumConfig.enableTraceUserViewLoadingTime);

    rumConfig.enableTraceUserViewLoadingTime = NO;
    FTRumConfig *copiedConfig = [rumConfig copy];
    XCTAssertFalse(copiedConfig.enableTraceUserViewLoadingTime);
    XCTAssertTrue([[rumConfig debugDescription] containsString:@"enableTraceUserViewLoadingTime"]);
}
- (void)testIssueDataProviderConfigurationCopyAndSerialization{
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:@"appid"];
    __block NSInteger replacementCallCount = 0;
    rumConfig.issueDataProvider = ^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        return @{@"business_scene": issue.errorType};
    };

    FTRumConfig *copiedConfig = [rumConfig copy];
    XCTAssertNotNil(copiedConfig.issueDataProvider);
    rumConfig.issueDataProvider = ^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
        replacementCallCount += 1;
        return @{@"business_scene": @"replacement"};
    };
    FTIssueInfo *issue = [[FTIssueInfo alloc]initWithCategory:FTIssueCategoryANR
                                                   errorType:@"anr_error"
                                                     message:@"ios_anr"
                                                       stack:@"stack"
                                       occurredAtNanoseconds:123
                                                    appState:@"run"
                                                  threadName:@"main"
                                                  historical:NO];
    XCTAssertEqualObjects(copiedConfig.issueDataProvider(issue)[@"business_scene"], @"anr_error");
    XCTAssertEqual(replacementCallCount, 0);

    NSDictionary *dictionary = [rumConfig convertToDictionary];
    XCTAssertNil(dictionary[@"issueDataProvider"]);
    FTRumConfig *dictionaryConfig = [[FTRumConfig alloc]initWithDictionary:dictionary];
    XCTAssertNil(dictionaryConfig.issueDataProvider);
    XCTAssertFalse([[rumConfig debugDescription] containsString:@"business_scene"]);
}

- (void)testIssueFieldEnricherValidatesTypesLimitsAndReservedKeys{
    NSString *maximumKey = [@"" stringByPaddingToLength:100 withString:@"k" startingAtIndex:0];
    NSString *oversizedKey = [maximumKey stringByAppendingString:@"k"];
    NSString *maximumString = [@"" stringByPaddingToLength:4096 withString:@"v" startingAtIndex:0];
    NSString *oversizedString = [maximumString stringByAppendingString:@"v"];
    NSDictionary *providerFields = @{
        @"valid_string": @"value",
        @"valid_bool": @YES,
        @"valid_integer": @42,
        @"valid_float": @3.5,
        maximumKey: maximumString,
        oversizedKey: @"value",
        @"oversized_string": oversizedString,
        @"invalid_array": @[@"value"],
        @"invalid_object": NSObject.new,
        @"invalid_null": NSNull.null,
        @"invalid_nan": @(NAN),
        @"invalid_infinity": @(INFINITY),
        @"error_message": @"replacement",
        @"session_id": @"replacement",
        @"duration": @1,
        @"explicit_collision": @"replacement",
        @"": @"empty key",
    };
    FTIssueFieldEnricher *enricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *issue) {
            return providerFields;
        }];
    FTIssueInfo *issue = [[FTIssueInfo alloc]initWithCategory:FTIssueCategoryCrash
                                                   errorType:@"ios_crash"
                                                     message:nil
                                                       stack:@"stack"
                                       occurredAtNanoseconds:123
                                                    appState:@"run"
                                                  threadName:nil
                                                  historical:YES];
    FTIssueFieldEnricher *nilEnricher = [[FTIssueFieldEnricher alloc] initWithProvider:nil];
    XCTAssertEqual([nilEnricher fieldsForIssue:issue reservedKeys:nil].count, 0);
    FTIssueFieldEnricher *emptyEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            return @{};
        }];
    XCTAssertEqual([emptyEnricher fieldsForIssue:issue reservedKeys:nil].count, 0);

    NSDictionary *fields = [enricher fieldsForIssue:issue
                                        reservedKeys:[NSSet setWithObject:@"explicit_collision"]];

    XCTAssertEqualObjects(fields[@"valid_string"], @"value");
    XCTAssertEqualObjects(fields[@"valid_bool"], @YES);
    XCTAssertEqualObjects(fields[@"valid_integer"], @42);
    XCTAssertEqualObjects(fields[@"valid_float"], @3.5);
    XCTAssertEqualObjects(fields[maximumKey], maximumString);
    XCTAssertEqualObjects(fields[@"session_id"], @"replacement");
    XCTAssertEqualObjects(fields[@"duration"], @1);
    XCTAssertEqual(fields.count, 7);

    NSMutableDictionary *manyFields = [NSMutableDictionary dictionary];
    for (NSInteger index = 0; index < 100; index++) {
        manyFields[[NSString stringWithFormat:@"field_%02ld", (long)index]] = @(index);
    }
    FTIssueFieldEnricher *countEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            return manyFields;
        }];
    XCTAssertEqual([countEnricher fieldsForIssue:issue reservedKeys:nil].count, 50);

    FTIssueFieldEnricher *totalSizeEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            return @{
                @"payload_1": maximumString,
                @"payload_2": maximumString,
                @"payload_3": maximumString,
                @"payload_4": maximumString,
                @"payload_5": maximumString,
                @"payload_6": maximumString,
                @"payload_7": maximumString,
            };
        }];
    XCTAssertEqual([totalSizeEnricher fieldsForIssue:issue reservedKeys:nil].count, 6);
}

- (void)testIssueFieldEnricherBoundsProviderDictionaryTraversal {
    FTIssueInfo *issue = [[FTIssueInfo alloc]initWithCategory:FTIssueCategoryCrash
                                                   errorType:@"ios_crash"
                                                     message:@"message"
                                                       stack:@"stack"
                                       occurredAtNanoseconds:123
                                                    appState:@"run"
                                                  threadName:nil
                                                  historical:YES];
    FTCountingIssueDictionary *largeDictionary = [FTCountingIssueDictionary new];
    largeDictionary.totalEntryCount = 10000;
    FTIssueFieldEnricher *largeDictionaryEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            return largeDictionary;
        }];

    NSDictionary *fields = [largeDictionaryEnricher fieldsForIssue:issue reservedKeys:nil];

    XCTAssertEqual(fields.count, 50);
    XCTAssertEqual(largeDictionary.visitedEntryCount, 50);

    FTCountingIssueDictionary *invalidDictionary = [FTCountingIssueDictionary new];
    invalidDictionary.totalEntryCount = 60;
    invalidDictionary.invalidEntryCount = 50;
    FTIssueFieldEnricher *invalidDictionaryEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            return invalidDictionary;
        }];

    NSDictionary *invalidFields = [invalidDictionaryEnricher fieldsForIssue:issue reservedKeys:nil];

    XCTAssertEqual(invalidFields.count, 0);
    XCTAssertEqual(invalidDictionary.visitedEntryCount, 50);
}

- (void)testIssueFieldEnricherDefensiveCopyExceptionsConcurrencyReentrancyAndSlowProvider{
    NSMutableString *mutableValue = [NSMutableString stringWithString:@"before"];
    NSMutableDictionary *mutableFields = [@{@"mutable_value": mutableValue} mutableCopy];
    FTIssueInfo *issue = [[FTIssueInfo alloc]initWithCategory:FTIssueCategoryANR
                                                   errorType:@"anr_error"
                                                     message:@"ios_anr"
                                                       stack:@"stack"
                                       occurredAtNanoseconds:456
                                                    appState:@"background"
                                                  threadName:@"main"
                                                  historical:NO];
    FTIssueFieldEnricher *copyEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            return mutableFields;
        }];
    NSDictionary *copiedFields = [copyEnricher fieldsForIssue:issue reservedKeys:nil];
    [mutableValue appendString:@"-after"];
    mutableFields[@"mutable_value"] = @"replaced";
    XCTAssertEqualObjects(copiedFields[@"mutable_value"], @"before");

    FTIssueFieldEnricher *exceptionEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            @throw [NSException exceptionWithName:@"ProviderException" reason:@"test" userInfo:nil];
        }];
    XCTAssertEqual([exceptionEnricher fieldsForIssue:issue reservedKeys:nil].count, 0);

    NSObject *lock = NSObject.new;
    __block NSInteger concurrentCallCount = 0;
    __block BOOL concurrentResultsValid = YES;
    FTIssueFieldEnricher *concurrentEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            @synchronized (lock) {
                concurrentCallCount += 1;
            }
            return @{@"concurrent": @YES};
        }];
    dispatch_group_t group = dispatch_group_create();
    for (NSInteger index = 0; index < 20; index++) {
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *result = [concurrentEnricher fieldsForIssue:issue reservedKeys:nil];
            if (![result[@"concurrent"] isEqual:@YES]) {
                @synchronized (lock) {
                    concurrentResultsValid = NO;
                }
            }
        });
    }
    XCTAssertEqual(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)), 0);
    XCTAssertEqual(concurrentCallCount, 20);
    XCTAssertTrue(concurrentResultsValid);

    __block FTIssueFieldEnricher *reentrantEnricher = nil;
    __block NSInteger reentrantCallCount = 0;
    __block BOOL nestedResultValid = NO;
    reentrantEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            reentrantCallCount += 1;
            if (reentrantCallCount == 1) {
                NSDictionary *nestedResult = [reentrantEnricher fieldsForIssue:providedIssue reservedKeys:nil];
                nestedResultValid = [nestedResult[@"reentrant"] isEqual:@YES];
            }
            return @{@"reentrant": @YES};
        }];
    NSDictionary *reentrantResult = [reentrantEnricher fieldsForIssue:issue reservedKeys:nil];
    XCTAssertEqual(reentrantCallCount, 2);
    XCTAssertTrue(nestedResultValid);
    XCTAssertEqualObjects(reentrantResult[@"reentrant"], @YES);

    FTIssueFieldEnricher *slowEnricher = [[FTIssueFieldEnricher alloc]
        initWithProvider:^NSDictionary<NSString *,id> * _Nullable(FTIssueInfo *providedIssue) {
            [NSThread sleepForTimeInterval:0.055];
            return @{@"slow": @YES};
        }];
    XCTAssertEqualObjects([slowEnricher fieldsForIssue:issue reservedKeys:nil][@"slow"], @YES);
}
- (void)testDiscardNew{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.rumCacheLimitCount = 1000;
    rumConfig.rumDiscardType = FTRUMDiscard;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    XCTAssertTrue([[[FTTrackDataManager sharedInstance].dataCachePolicy valueForKey:@"rumCacheLimitCount"] intValue] == 10000);
    XCTAssertTrue([[[FTTrackDataManager sharedInstance].dataCachePolicy valueForKey:@"rumDiscardNew"] boolValue] == YES);

    [[FTTrackDataManager sharedInstance] setRUMCacheLimitCount:1000 discardNew:YES];
    for (int i = 0; i<1001; i++) {
        FTRecordModel *model = [FTRecordModel new];
        model.op = FT_DATA_TYPE_RUM;
        model.data = [NSString stringWithFormat:@"testData%d",i];
        [[FTTrackDataManager sharedInstance] addTrackData:model type:FTAddDataRUM];

    }
    NSInteger newCount =  [[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM];
    FTRecordModel *model = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:1 withType:FT_DATA_TYPE_RUM] firstObject];
    XCTAssertTrue([model.data isEqualToString:@"testData0"]);
    XCTAssertTrue(newCount == 1000);
}

- (void)testDiscardOldBulk{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.rumCacheLimitCount = 1000;
    rumConfig.rumDiscardType = FTRUMDiscardOldest;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    XCTAssertTrue([[[FTTrackDataManager sharedInstance].dataCachePolicy valueForKey:@"rumCacheLimitCount"] intValue] == 10000);
    XCTAssertTrue([[[FTTrackDataManager sharedInstance].dataCachePolicy valueForKey:@"rumDiscardNew"] boolValue] == NO);
    [[FTTrackDataManager sharedInstance] setRUMCacheLimitCount:1000 discardNew:NO];

    for (int i = 0; i<1001; i++) {
        FTRecordModel *model = [FTRecordModel new];
        model.op = FT_DATA_TYPE_RUM;
        model.data = [NSString stringWithFormat:@"testData%d",i];
        [[FTTrackDataManager sharedInstance] addTrackData:model type:FTAddDataRUM];

    }
    [[FTTrackDataManager sharedInstance] insertCacheToDB];
    NSInteger newCount = [[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM];
    FTRecordModel *model = [[[FTTrackerEventDBTool sharedManager] getFirstRecords:1 withType:FT_DATA_TYPE_RUM] firstObject];
    XCTAssertFalse([model.data isEqualToString:@"testData0"]);
    XCTAssertTrue(newCount == 1000);
}
- (void)testAddPkgInfo{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [config addPkgInfo:@"test_sdk" value:@"1.0.0"];
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [FTModelHelper addActionWithContext:nil];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count >= 1);
    __block BOOL hasActionData = NO;
    [FTModelHelper resolveModelArray:newArray callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        XCTAssertTrue([tags[FT_SDK_PKG_INFO] isEqualToDictionary:@{@"test_sdk":@"1.0.0"}]);
        hasActionData = YES;
        *stop = YES;
    }];
    XCTAssertTrue(hasActionData);
}
- (void)testViewTrackingStrategy_nil{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserView = YES;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    XCTAssertTrue([FTAutoTrackHandler sharedInstance].uiKitViewTrackingHandler != nil);
    XCTAssertTrue([[FTAutoTrackHandler sharedInstance].uiKitViewTrackingHandler isKindOfClass:FTDefaultUIKitViewTrackingHandler.class]);
}
- (void)testViewTrackingStrategy_disableTraceUserView{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserView = NO;
    __block BOOL noView = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.viewTrackingBlock = ^FTRUMView * _Nullable(UIViewController * _Nonnull viewController) {
        FTRUMView *rumView = [[FTRUMView alloc]initWithViewName:[NSString stringWithFormat:@"test:%@",NSStringFromClass(viewController.class)]];
        noView = NO;
        return rumView;
    };
    rumConfig.viewTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];

    UIViewController *vc = [[UIViewController alloc]init];

    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];
    
    XCTAssertTrue(noView);
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSInteger newCount = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    
    XCTAssertTrue(count == newCount);
}
- (void)testViewTrackingStrategy_enableTraceUserView{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserView = YES;
    __block BOOL noView = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.viewTrackingBlock = ^FTRUMView * _Nullable(UIViewController * _Nonnull viewController) {
        FTRUMView *rumView = [[FTRUMView alloc]initWithViewName:[NSString stringWithFormat:@"test:%@",NSStringFromClass(viewController.class)] property:@{@"test_strategy":@"enableTraceUserView"}];
        noView = NO;
        return rumView;
    };
    rumConfig.viewTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    UIViewController *vc = [[UIViewController alloc]init];

    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];
    
    XCTAssertTrue(noView == NO);
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    
    XCTAssertTrue(datas.count > count);
    
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            NSString *viewName = tags[FT_KEY_VIEW_NAME];
            XCTAssertTrue([viewName isEqualToString:@"test:UIViewController"]);
            XCTAssertTrue([fields[@"test_strategy"] isEqualToString:@"enableTraceUserView"]);
        }
    }];
}
- (void)testViewTrackingStrategy_abandoningViewStop{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserView = YES;
    __block BOOL noView = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.viewTrackingBlock = ^FTRUMView * _Nullable(UIViewController * _Nonnull viewController) {
        if ([viewController isKindOfClass:ModalViewController.class]) {
            return nil;
        }
        FTRUMView *rumView = [[FTRUMView alloc]initWithViewName:[NSString stringWithFormat:@"test:%@",NSStringFromClass(viewController.class)] property:@{@"test_strategy":@"abandoningViewStop"}];
        noView = NO;
        return rumView;
    };
    rumConfig.viewTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    UIViewController *vc = [[UIViewController alloc]init];
    ModalViewController *abandonVC = [[ModalViewController alloc]init];
    
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:abandonVC animated:YES];

    XCTAssertTrue(noView == NO);
    
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidDisappear:abandonVC animated:YES];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    
    XCTAssertTrue(datas.count > count);
    
    __block int viewUpdateTime = 0;
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            NSString *viewName = tags[FT_KEY_VIEW_NAME];
            viewUpdateTime = [fields[FT_KEY_VIEW_UPDATE_TIME] intValue];
            XCTAssertTrue([viewName isEqualToString:@"test:UIViewController"]);
            XCTAssertTrue([fields[@"test_strategy"] isEqualToString:@"abandoningViewStop"]);
        }
    }];
    
    XCTAssertTrue(viewUpdateTime == 1);
}
- (void)testViewTrackingStrategy_return_nil{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserView = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.viewTrackingBlock =  ^FTRUMView * _Nullable(UIViewController * _Nonnull viewController) {
        return nil;
    };
    rumConfig.viewTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    UIViewController *vc = [[UIViewController alloc]init];
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSInteger newCount = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    
    XCTAssertTrue(count == newCount);
    handler = nil;
    
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];

}

- (void)testViewTrackingStrategy_rumView_isUntrackedModal{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserView = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.viewTrackingBlock = ^FTRUMView * _Nullable(UIViewController * _Nonnull viewController) {
        FTRUMView *rumView = [[FTRUMView alloc]initWithViewName:[NSString stringWithFormat:@"test:%@",NSStringFromClass(viewController.class)]];
        rumView.isUntrackedModal = [viewController isKindOfClass:ModalViewController.class];
        return rumView;
    };
    rumConfig.viewTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    UIViewController *vc = [[UIViewController alloc]init];
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    
    ModalViewController *modalVC = [[ModalViewController alloc]init];

    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:vc animated:YES];
    
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidAppear:modalVC animated:YES];
    [[FTAutoTrackHandler sharedInstance] applicationWillEnterForeground];
    [[FTAutoTrackHandler sharedInstance].viewControllerHandler notify_viewDidDisappear:modalVC animated:YES];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(datas.count > count);
    NSMutableSet *set = [[NSMutableSet alloc]init];
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_VIEW]) {
            [set addObject:tags[FT_KEY_VIEW_ID]];
            XCTAssertTrue([tags[FT_KEY_VIEW_NAME] isEqualToString:@"test:UIViewController"]);
        }
    }];
    XCTAssertTrue(set.count == 2);
}
#if TARGET_OS_IOS || TARGET_OS_TV
- (void)testSwiftUIRUMViewTracking_startAndStop{
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    [[FTAutoTrackHandler sharedInstance] startWithTrackView:YES
                                                     action:NO
                                      addRumDatasDelegate:mock
                                              viewHandler:nil
                                           swiftUIViewHandler:nil
                                            actionHandler:nil];

    NSDictionary *property = @{@"source": @"swiftui"};
    [[FTAutoTrackHandler sharedInstance] notifyOnAppearWithIdentity:@"swiftui-home"
                                                               name:@"Home"
                                                           property:property
                                                           loadTime:@0];
    [[FTAutoTrackHandler sharedInstance] notifyOnDisappearWithIdentity:@"swiftui-home"];

    XCTAssertEqual(mock.viewStartCount, 1);
    XCTAssertEqual(mock.viewStopCount, 1);
    XCTAssertEqualObjects(mock.lastStartViewName, @"Home");
    XCTAssertEqualObjects(mock.lastStartProperty, property);
    XCTAssertEqual(mock.array.count, 2);
    XCTAssertEqualObjects(mock.array.firstObject.viewId, mock.array.lastObject.viewId);
}

- (void)testSwiftUIRUMViewTracking_ignoresRepeatedAppearForSameIdentity{
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    [[FTAutoTrackHandler sharedInstance] startWithTrackView:YES
                                                     action:NO
                                      addRumDatasDelegate:mock
                                              viewHandler:nil
                                           swiftUIViewHandler:nil
                                            actionHandler:nil];

    [[FTAutoTrackHandler sharedInstance] notifyOnAppearWithIdentity:@"swiftui-home"
                                                               name:@"Home"
                                                           property:nil
                                                           loadTime:@0];
    [[FTAutoTrackHandler sharedInstance] notifyOnAppearWithIdentity:@"swiftui-home"
                                                               name:@"Home"
                                                           property:nil
                                                           loadTime:@0];

    XCTAssertEqual(mock.viewStartCount, 1);
    XCTAssertEqual(mock.viewStopCount, 0);
    XCTAssertEqual(mock.array.count, 1);
}
#endif

#if TARGET_OS_IOS
- (void)testSwiftUIManualActionTracking_startAction{
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    NSDictionary *property = @{@"source": @"swiftui_action"};
    [[FTAutoTrackHandler sharedInstance] startWithTrackView:NO
                                                     action:NO
                                      addRumDatasDelegate:mock
                                              viewHandler:nil
                                           swiftUIViewHandler:nil
                                            actionHandler:nil];

    [[FTAutoTrackHandler sharedInstance] notify_swiftUIActionWithName:@"swiftui_tap"
                                                             property:property];

    XCTAssertEqual(mock.actionStartCount, 1);
    XCTAssertEqualObjects(mock.lastActionName, @"swiftui_tap");
    XCTAssertEqualObjects(mock.lastActionType, FT_KEY_ACTION_TYPE_CLICK);
    XCTAssertEqualObjects(mock.lastActionProperty, property);
}
#endif

#if TARGET_OS_IOS
- (void)testAutoTrackEventResolver_returnsNilForInvalidTouchEvents {
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseMoved view:button location:CGPointMake(20, 10)];
    UITouchMock *endedTouch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:button location:CGPointMake(20, 10)];
    UITouchMock *secondTouch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:button location:CGPointMake(30, 10)];
    UIView *plainView = [[UIView alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UITouchMock *plainTouch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:plainView location:CGPointMake(20, 10)];
    NSSet<UITouch *> *multiTouches = [NSSet setWithArray:@[endedTouch, secondTouch]];

    XCTAssertNil([FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouches:nil]]);
    XCTAssertNil([FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouches:multiTouches]]);
    XCTAssertNil([FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouch:touch]]);
    XCTAssertNil([FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouch:plainTouch]]);
}

- (void)testAutoTrackEventResolver_returnsNilForKeyboardWindow {
    FTKeyboardWindowForAutoTrackTest *keyboardWindow = [[FTKeyboardWindowForAutoTrackTest alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UIButton *button = [[UIButton alloc]initWithFrame:keyboardWindow.bounds];
    [keyboardWindow addSubview:button];
    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:button location:CGPointMake(20, 10)];

    XCTAssertNil([FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouch:touch]]);
}

- (void)testAutoTrackEventResolver_buttonLabelTouchUsesButtonActionTarget {
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UILabel *label = [[UILabel alloc]initWithFrame:CGRectMake(10, 5, 80, 20)];
    [button addSubview:label];
    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:label location:CGPointMake(12, 8)];

    FTAutoTrackActionEvent *actionEvent = [FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(actionEvent.actionTargetView, button);
    XCTAssertEqual(actionEvent.heatmapTargetView, label);
    XCTAssertTrue(CGPointEqualToPoint(actionEvent.locationResolver(label), CGPointMake(12, 8)));
    XCTAssertTrue(CGPointEqualToPoint(actionEvent.locationResolver(button), CGPointMake(22, 13)));
}

- (void)testAutoTrackEventResolver_cellSubviewTouchUsesCellActionTarget {
    UITableViewCell *cell = [[UITableViewCell alloc]initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.frame = CGRectMake(0, 0, 320, 44);
    cell.contentView.frame = cell.bounds;
    UILabel *label = [[UILabel alloc]initWithFrame:CGRectMake(15, 10, 100, 20)];
    [cell.contentView addSubview:label];
    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:label location:CGPointMake(5, 6)];

    FTAutoTrackActionEvent *actionEvent = [FTAutoTrackEventResolver actionEventFromTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(actionEvent.actionTargetView, cell);
    XCTAssertEqual(actionEvent.heatmapTargetView, label);
    XCTAssertTrue(CGPointEqualToPoint(actionEvent.locationResolver(cell.contentView), CGPointMake(20, 16)));
}

- (void)testHeatmapResolver_disabledHeatmapSkipsLocationResolver {
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{}];
    FTAutoTrackHeatmapResolver *resolver = FTMakeHeatmapResolver(registry);
    __block NSInteger locationResolveCount = 0;
    FTHeatmapLocationResolver locationResolver = ^CGPoint(UIView *targetView) {
        locationResolveCount++;
        return CGPointMake(20, 10);
    };

    FTHeatmapAttributes *attributes = [resolver heatmapAttributesForActionTargetView:button heatmapTargetView:button locationResolver:locationResolver];

    XCTAssertNil(attributes);
    XCTAssertEqual(locationResolveCount, 0);
}

- (void)testHeatmapResolver_doesNotRetainRegistry {
    __weak TestHeatmapIdentifierRegistry *weakRegistry = nil;
    FTAutoTrackHeatmapResolver *resolver = nil;
    @autoreleasepool {
        TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{}];
        weakRegistry = registry;
        resolver = [[FTAutoTrackHeatmapResolver alloc]initWithRegistry:registry];
        XCTAssertNotNil(resolver);
        XCTAssertNotNil(weakRegistry);
    }

    XCTAssertNotNil(resolver);
    XCTAssertNil(weakRegistry);
}

- (void)testHeatmapResolver_enabledEmptyRegistryReturnsNil {
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{}];
    registry.enableHeatmap = YES;
    FTAutoTrackHeatmapResolver *resolver = FTMakeHeatmapResolver(registry);
    __block NSInteger locationResolveCount = 0;
    FTHeatmapLocationResolver locationResolver = ^CGPoint(UIView *targetView) {
        locationResolveCount++;
        return CGPointMake(20, 10);
    };

    FTHeatmapAttributes *attributes = [resolver heatmapAttributesForActionTargetView:button heatmapTargetView:button locationResolver:locationResolver];

    XCTAssertNil(attributes);
    XCTAssertGreaterThan(locationResolveCount, 0);
}

- (void)testHeatmapResolver_directIdentifierWins {
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    FTHeatmapIdentifier *buttonIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"button-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:button]: buttonIdentifier,
    }];
    registry.enableHeatmap = YES;
    FTAutoTrackHeatmapResolver *resolver = FTMakeHeatmapResolver(registry);

    FTHeatmapAttributes *attributes = [resolver heatmapAttributesForActionTargetView:button
                                                                   heatmapTargetView:button
                                                                    locationResolver:^CGPoint(UIView *targetView) {
        return CGPointMake(20, 10);
    }];

    XCTAssertEqualObjects(attributes.targetPermanentID, @"button-id");
    XCTAssertEqual(attributes.targetWidth, 100);
    XCTAssertEqual(attributes.targetHeight, 40);
    XCTAssertEqual(attributes.positionX, 20);
    XCTAssertEqual(attributes.positionY, 10);
}

- (void)testHeatmapAttributes_clampsCGFloatAtLongLongLimits {
    FTHeatmapIdentifier *identifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"button-id"];
    CGFloat upperLimit = (CGFloat)LLONG_MAX;
    CGFloat lowerLimit = (CGFloat)LLONG_MIN;

    FTHeatmapAttributes *attributes = [[FTHeatmapAttributes alloc]initWithIdentifier:identifier
                                                                                size:CGSizeMake(upperLimit, lowerLimit)
                                                                            location:CGPointZero];

    XCTAssertEqual(attributes.targetWidth, LLONG_MAX);
    XCTAssertEqual(attributes.targetHeight, LLONG_MIN);
}

- (void)testActionPublisher_actionTrackingHandlerNilSkipsActionAndHeatmap {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    FTHeatmapIdentifier *buttonIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"button-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:button]: buttonIdentifier,
    }];
    registry.enableHeatmap = YES;
    FTAutoTrackActionPublisher *publisher = [[FTAutoTrackActionPublisher alloc]initWithActionTrackingHandler:handler
                                                                                         addRumDatasDelegate:mock
                                                                                             heatmapResolver:FTMakeHeatmapResolver(registry)];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return nil;
    };
    __block NSInteger locationResolveCount = 0;
    FTHeatmapLocationResolver locationResolver = ^CGPoint(UIView *targetView) {
        locationResolveCount++;
        return CGPointMake(20, 10);
    };

    [publisher publishUIKitActionWithTargetView:button heatmapTargetView:button locationResolver:locationResolver];

    XCTAssertEqual(mock.actionStartCount, 0);
    XCTAssertNil(mock.lastHeatmapAttributes);
    XCTAssertEqual(locationResolveCount, 0);
}

- (void)testActionPublisher_publishesUIKitActionWithHeatmap {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UILabel *label = [[UILabel alloc]initWithFrame:CGRectMake(10, 5, 80, 20)];
    [button addSubview:label];
    FTHeatmapIdentifier *labelIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"label-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:label]: labelIdentifier,
    }];
    registry.enableHeatmap = YES;
    FTAutoTrackActionPublisher *publisher = [[FTAutoTrackActionPublisher alloc]initWithActionTrackingHandler:handler
                                                                                         addRumDatasDelegate:mock
                                                                                             heatmapResolver:FTMakeHeatmapResolver(registry)];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return [[FTRUMAction alloc]initWithActionName:@"button_tap" property:@{@"source": @"publisher"}];
    };
    FTHeatmapLocationResolver locationResolver = ^CGPoint(UIView *targetView) {
        return [button convertPoint:CGPointMake(20, 10) toView:targetView];
    };

    [publisher publishUIKitActionWithTargetView:button heatmapTargetView:button locationResolver:locationResolver];

    XCTAssertEqual(mock.actionStartCount, 1);
    XCTAssertEqualObjects(mock.lastActionName, @"button_tap");
    XCTAssertEqualObjects(mock.lastActionProperty[@"source"], @"publisher");
    XCTAssertEqualObjects(mock.lastHeatmapAttributes.targetPermanentID, @"label-id");
    XCTAssertEqual(mock.lastHeatmapAttributes.positionX, 10);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionY, 5);
}

- (void)testActionPublisher_publishesUIKitActionWithoutHeatmap {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{}];
    FTAutoTrackActionPublisher *publisher = [[FTAutoTrackActionPublisher alloc]initWithActionTrackingHandler:handler
                                                                                         addRumDatasDelegate:mock
                                                                                             heatmapResolver:FTMakeHeatmapResolver(registry)];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return [[FTRUMAction alloc]initWithActionName:@"button_tap"];
    };

    [publisher publishUIKitActionWithTargetView:button heatmapTargetView:button locationResolver:nil];

    XCTAssertEqual(mock.actionStartCount, 1);
    XCTAssertEqualObjects(mock.lastActionName, @"button_tap");
    XCTAssertNil(mock.lastHeatmapAttributes);
}

- (void)testActionPublisherOwnsNestedUIKitPropertiesBeforeHandoff {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    NSMutableString *label = [NSMutableString stringWithString:@"before"];
    NSMutableDictionary *nested = [@{@"label": label} mutableCopy];
    handler.actionTrackingBlock = ^FTRUMAction *(UIView *view) {
        return [[FTRUMAction alloc] initWithActionName:@"owned-action" property:@{@"nested": nested, @"fraction": @1.25}];
    };
    FTAutoTrackActionPublisher *publisher = [[FTAutoTrackActionPublisher alloc] initWithActionTrackingHandler:handler
        addRumDatasDelegate:mock heatmapResolver:[FTAutoTrackHeatmapResolver new]];
    UIButton *button = [UIButton new];
    [publisher publishUIKitActionWithTargetView:button heatmapTargetView:button locationResolver:nil];
    [label appendString:@"-after"];
    nested[@"later"] = @2;
    XCTAssertEqualObjects(mock.lastActionProperty[@"nested"], (@{@"label": @"before"}));
    XCTAssertEqualObjects(mock.lastActionProperty[@"fraction"], @1.25);
    XCTAssertTrue([mock.lastActionProperty[@"fraction"] isKindOfClass:NSNumber.class]);
}

- (void)testActionPublisherOwnsNestedSwiftUIPropertiesBeforeHandoff {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    FTAutoTrackActionPublisher *publisher = [[FTAutoTrackActionPublisher alloc] initWithActionTrackingHandler:nil
        addRumDatasDelegate:mock heatmapResolver:[FTAutoTrackHeatmapResolver new]];
    NSMutableArray *items = [NSMutableArray arrayWithObject:@1];
    [publisher publishSwiftUIActionWithName:@"owned-swiftui-action" property:@{@"items": items, @"fraction": @1.25}];
    [items addObject:@2];
    XCTAssertEqualObjects(mock.lastActionProperty[@"items"], @[@1]);
    XCTAssertEqualObjects(mock.lastActionProperty[@"fraction"], @1.25);
    XCTAssertTrue([mock.lastActionProperty[@"fraction"] isKindOfClass:NSNumber.class]);
}

- (void)testSwiftUIViewOwnsNestedPropertiesBeforeHandoff {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    FTAutoTrackHandler *handler = [FTAutoTrackHandler sharedInstance];
    [handler startWithTrackView:YES action:NO addRumDatasDelegate:mock viewHandler:nil swiftUIViewHandler:nil actionHandler:nil];
    NSMutableArray *items = [NSMutableArray arrayWithObject:@1];
    [handler notifyOnAppearWithIdentity:@"owned-swiftui-view" name:@"OwnedView"
        property:@{@"items": items, @"fraction": @1.25} loadTime:@0];
    [items addObject:@2];
    XCTAssertEqualObjects(mock.lastStartProperty[@"items"], @[@1]);
    XCTAssertEqualObjects(mock.lastStartProperty[@"fraction"], @1.25);
    XCTAssertTrue([mock.lastStartProperty[@"fraction"] isKindOfClass:NSNumber.class]);
    [handler notifyOnDisappearWithIdentity:@"owned-swiftui-view"];
}

- (void)testActionPublisher_ignoresEmptySwiftUIActionName {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    FTAutoTrackActionPublisher *publisher = [[FTAutoTrackActionPublisher alloc]initWithActionTrackingHandler:nil
                                                                                         addRumDatasDelegate:mock
                                                                                             heatmapResolver:[FTAutoTrackHeatmapResolver new]];

    [publisher publishSwiftUIActionWithName:@"" property:@{@"source": @"swiftui"}];

    XCTAssertEqual(mock.actionStartCount, 0);
}

- (void)testHeatmapAttributes_fallsBackToRegisteredSubviewUnderActionTarget {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UILabel *label = [[UILabel alloc]initWithFrame:CGRectMake(10, 5, 80, 20)];
    [button addSubview:label];
    FTHeatmapIdentifier *labelIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"label-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:label]: labelIdentifier,
    }];
    registry.enableHeatmap = YES;
    __block UIView *actionTargetView = nil;
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        actionTargetView = view;
        return [[FTRUMAction alloc]initWithActionName:@"button_tap"];
    };
    FTStartAutoTrackActionTest(mock, handler, registry);

    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:button location:CGPointMake(20, 10)];
    [[UIApplication sharedApplication] ftTrackTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(actionTargetView, button);
    XCTAssertEqualObjects(mock.lastHeatmapAttributes.targetPermanentID, @"label-id");
    XCTAssertEqual(mock.lastHeatmapAttributes.targetWidth, 80);
    XCTAssertEqual(mock.lastHeatmapAttributes.targetHeight, 20);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionX, 10);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionY, 5);
}

- (void)testHeatmapAttributes_usesTouchViewIdentifierWhenSubviewIsTouched {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UILabel *label = [[UILabel alloc]initWithFrame:CGRectMake(10, 5, 80, 20)];
    [button addSubview:label];
    FTHeatmapIdentifier *labelIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"label-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:label]: labelIdentifier,
    }];
    registry.enableHeatmap = YES;
    __block UIView *actionTargetView = nil;
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        actionTargetView = view;
        return [[FTRUMAction alloc]initWithActionName:@"button_tap"];
    };
    FTStartAutoTrackActionTest(mock, handler, registry);

    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:label location:CGPointMake(10, 5)];
    [[UIApplication sharedApplication] ftTrackTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(actionTargetView, button);
    XCTAssertEqualObjects(mock.lastHeatmapAttributes.targetPermanentID, @"label-id");
    XCTAssertEqual(mock.lastHeatmapAttributes.targetWidth, 80);
    XCTAssertEqual(mock.lastHeatmapAttributes.targetHeight, 20);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionX, 10);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionY, 5);
}

- (void)testHeatmapAttributes_fallsBackToRegisteredUIControlActionTarget {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    // This tests UIControl fallback, so keep geometry independent of UISwitch system styling.
    UIControl *control = [[UIControl alloc]initWithFrame:CGRectMake(0, 0, 51, 31)];
    UIView *internalView = [[UIView alloc]initWithFrame:CGRectMake(0, 0, 51, 31)];
    [control addSubview:internalView];
    FTHeatmapIdentifier *controlIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"control-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:control]: controlIdentifier,
    }];
    registry.enableHeatmap = YES;
    __block UIView *actionTargetView = nil;
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        actionTargetView = view;
        return [[FTRUMAction alloc]initWithActionName:@"control_tap"];
    };
    FTStartAutoTrackActionTest(mock, handler, registry);

    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:internalView location:CGPointMake(12, 8)];
    [[UIApplication sharedApplication] ftTrackTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(actionTargetView, control);
    XCTAssertEqualObjects(mock.lastHeatmapAttributes.targetPermanentID, @"control-id");
    XCTAssertEqual(mock.lastHeatmapAttributes.targetWidth, 51);
    XCTAssertEqual(mock.lastHeatmapAttributes.targetHeight, 31);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionX, 12);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionY, 8);
}

- (void)testHeatmapAttributes_fallsBackToTableCellLabelAtTouchPoint {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UITableViewCell *cell = [[UITableViewCell alloc]initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.frame = CGRectMake(0, 0, 320, 44);
    cell.contentView.frame = cell.bounds;
    UILabel *label = cell.textLabel;
    label.text = @"Title";
    label.frame = CGRectMake(15, 10, 100, 20);
    FTHeatmapIdentifier *labelIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"cell-label-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:label]: labelIdentifier,
    }];
    registry.enableHeatmap = YES;
    __block UIView *actionTargetView = nil;
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        actionTargetView = view;
        return [[FTRUMAction alloc]initWithActionName:@"cell_tap"];
    };
    FTStartAutoTrackActionTest(mock, handler, registry);

    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:cell.contentView location:CGPointMake(20, 15)];
    [[UIApplication sharedApplication] ftTrackTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(actionTargetView, cell);
    XCTAssertEqualObjects(mock.lastHeatmapAttributes.targetPermanentID, @"cell-label-id");
    XCTAssertEqual(mock.lastHeatmapAttributes.targetWidth, 100);
    XCTAssertEqual(mock.lastHeatmapAttributes.targetHeight, 20);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionX, 5);
    XCTAssertEqual(mock.lastHeatmapAttributes.positionY, 5);
}

- (void)testHeatmapAttributes_doesNotUseUnrelatedRegisteredSibling {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    UILabel *label = [[UILabel alloc]initWithFrame:CGRectMake(60, 5, 30, 20)];
    [button addSubview:label];
    FTHeatmapIdentifier *labelIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"label-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:label]: labelIdentifier,
    }];
    registry.enableHeatmap = YES;
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return [[FTRUMAction alloc]initWithActionName:@"button_tap"];
    };
    FTStartAutoTrackActionTest(mock, handler, registry);

    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:button location:CGPointMake(20, 10)];
    [[UIApplication sharedApplication] ftTrackTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertNil(mock.lastHeatmapAttributes);
}

- (void)testHeatmapAttributes_actionTrackingHandlerNilSkipsActionAndHeatmap {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    FTHeatmapIdentifier *buttonIdentifier = [[FTHeatmapIdentifier alloc]initWithRawValue:@"button-id"];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{
        [FTHeatmapIdentifier objectIdentifierForObject:button]: buttonIdentifier,
    }];
    registry.enableHeatmap = YES;
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return nil;
    };
    FTStartAutoTrackActionTest(mock, handler, registry);

    UITouchMock *touch = [[UITouchMock alloc]initWithPhase:UITouchPhaseEnded view:button location:CGPointMake(20, 10)];
    [[UIApplication sharedApplication] ftTrackTouchEvent:[UIEvent mockWithTouch:touch]];

    XCTAssertEqual(mock.actionStartCount, 0);
    XCTAssertNil(mock.lastHeatmapAttributes);
}

- (void)testHeatmapAttributes_disabledHeatmapSkipsLocationResolver {
    AddRumDatasHandlerMock *mock = [AddRumDatasHandlerMock new];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    UIButton *button = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 40)];
    TestHeatmapIdentifierRegistry *registry = [[TestHeatmapIdentifierRegistry alloc]initWithIdentifiers:@{}];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return [[FTRUMAction alloc]initWithActionName:@"button_tap"];
    };
    FTStartAutoTrackActionTest(mock, handler, registry);
    __block NSInteger locationResolveCount = 0;
    FTHeatmapLocationResolver locationResolver = ^CGPoint(UIView *targetView) {
        locationResolveCount++;
        return CGPointMake(20, 10);
    };

    id<FTUIEventHandler> actionHandler = [FTAutoTrackHandler sharedInstance].actionHandler;
    [actionHandler notify_sendAction:button heatmapTargetView:button locationResolver:locationResolver];

    XCTAssertEqual(mock.actionStartCount, 1);
    XCTAssertNil(mock.lastHeatmapAttributes);
    XCTAssertEqual(locationResolveCount, 0);
}
#endif

- (void)testActionTrackingStrategy_nil{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    XCTAssertTrue([FTAutoTrackHandler sharedInstance].actionTrackingHandler != nil);
    XCTAssertTrue([[FTAutoTrackHandler sharedInstance].actionTrackingHandler isKindOfClass:FTDefaultActionTrackingHandler.class]);
}
- (void)testActionTrackingStrategy_disableTraceUserAction{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = NO;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        FTRUMAction *rumAction = [[FTRUMAction alloc]initWithActionName:@"disableTraceUserAction_click" property:@{@"test":@"disableTraceUserAction"}];
        return rumAction;
    };
    rumConfig.actionTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    

    UIButton *customButton = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 30)];
    
    FTNotifyAutoTrackTestAction(customButton);
    [self waitForTimeInterval:0.2];
    FTNotifyAutoTrackTestAction(customButton);


    [self waitForTimeInterval:0.1];

    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    NSMutableSet *set = [[NSMutableSet alloc]init];
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK ]) {
            [set addObject:tags[FT_KEY_ACTION_ID]];
        }
    }];
    XCTAssertTrue(set.count == 0);
}
- (void)testActionTrackingStrategy_enableTraceUserAction{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        FTRUMAction *rumAction = [[FTRUMAction alloc]initWithActionName:@"enableTraceUserAction_click" property:@{@"test":@"enableTraceUserAction"}];
        return rumAction;
    };
    rumConfig.actionTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    

    UIButton *customButton = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 30)];
    FTNotifyAutoTrackTestAction(customButton);
    FTNotifyAutoTrackTestAction(customButton);
    [self waitForTimeInterval:0.2];
    FTNotifyAutoTrackTestAction(customButton);


    [self waitForTimeInterval:0.1];

    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(datas.count > count);
    NSMutableSet *set = [[NSMutableSet alloc]init];
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK ]) {
            [set addObject:tags[FT_KEY_ACTION_ID]];
            XCTAssertTrue([tags[FT_KEY_ACTION_NAME] isEqualToString:@"enableTraceUserAction_click"]);
            XCTAssertTrue([fields[@"test"] isEqualToString:@"enableTraceUserAction"]);

        }
    }];
    XCTAssertTrue(set.count == 1);
}
- (void)testActionTrackingStrategy_return_nil{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.actionTrackingBlock = ^FTRUMAction * _Nullable(UIView *view) {
        return nil;
    };
    rumConfig.actionTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    
    NSInteger count = [[FTTrackerEventDBTool sharedManager] getDatasCount];
    

    UIButton *customButton = [[UIButton alloc]initWithFrame:CGRectMake(0, 0, 100, 30)];
    FTNotifyAutoTrackTestAction(customButton);
    FTNotifyAutoTrackTestAction(customButton);
    [self waitForTimeInterval:0.2];
    FTNotifyAutoTrackTestAction(customButton);
    [self waitForTimeInterval:0.1];
    
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    NSMutableSet *set = [[NSMutableSet alloc]init];
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_KEY_ACTION_TYPE_CLICK ]) {
            [set addObject:tags[FT_KEY_ACTION_ID]];
        }
    }];
    XCTAssertTrue(set.count == 0);
}
- (void)testActionTrackingStrategy_launchAction{
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];

    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.enableSDKDebugLog = YES;
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:self.appid];
    rumConfig.enableTraceUserAction = YES;
    __block NSString *actionName;
    NSMutableArray<NSNumber *> *launchTypes = [NSMutableArray array];
    TestTrackingHandler *handler = [TestTrackingHandler new];
    handler.launchActionTrackingBlock = ^FTRUMAction * _Nullable(FTLaunchType type) {
        [launchTypes addObject:@(type)];
        switch (type) {
            case FTLaunchHot:
                actionName = @"hot";
                break;
            case FTLaunchCold:
                actionName = @"cold";
                break;
            case FTLaunchWarm:
                actionName = @"warm";
                break;
        }
        return [[FTRUMAction alloc]initWithActionName:actionName];
    };
    rumConfig.actionTrackingHandler = handler;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    // Initial launch is process-scoped and may have been reported by an earlier
    // test. Exercise a new hot launch owned entirely by this SDK instance.
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    [launchTypes removeAllObjects];
    actionName = nil;
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationWillEnterForegroundNotification object:nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:UIApplicationDidBecomeActiveNotification object:nil];

    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    XCTAssertEqualObjects(launchTypes, (@[@(FTLaunchHot)]));
    XCTAssertEqualObjects(actionName, @"hot");
    NSArray *datas =[[FTTrackerEventDBTool sharedManager] getFirstRecords:50 withType:FT_DATA_TYPE_RUM];
    __block BOOL hasLaunchAction = NO;
    [FTModelHelper resolveModelArray:datas callBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, BOOL * _Nonnull stop) {
        if ([source isEqualToString:FT_RUM_SOURCE_ACTION] && [tags[FT_KEY_ACTION_TYPE] isEqualToString:FT_LAUNCH_HOT]) {
            XCTAssertEqualObjects(tags[FT_KEY_ACTION_NAME], @"hot");
            hasLaunchAction = YES;
            *stop = YES;
        }
    }];
    
    XCTAssertTrue(hasLaunchAction);
}
@end
