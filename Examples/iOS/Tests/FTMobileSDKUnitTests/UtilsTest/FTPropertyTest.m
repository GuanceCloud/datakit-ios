//
//  FTPropertyTest.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2020/9/18.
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
#import "FTMobileAgent.h"
#import "FTTrackerEventDBTool.h"
#import "FTTrackDataManager.h"
#import "FTBaseInfoHandler.h"
#import "FTRecordModel.h"
#import "FTMobileAgent+Private.h"
#import "FTMobileConfig+Private.h"
#import "FTConstants.h"
#import "NSDate+FTUtil.h"
#import <objc/runtime.h>
#import <math.h>
#import <FTJSONUtil.h>
#import "NSString+FTAdd.h"
#import "FTPresetProperty.h"
#import "FTRequest.h"
#import "FTHTTPClient.h"
#import "FTModelHelper.h"
#import "FTGlobalRumManager+Private.h"
#import "FTRUMManager.h"
#import "FTLogger+Private.h"
#import "FTUserInfo.h"
#import "FTDataWriterWorker.h"
#import "NSDictionary+FTCopyProperties.h"
#import "FTIDFVProvider.h"
#import "FTNetworkConnectivity.h"
#import "FTFatalErrorContext.h"
#import "FTRUMContext.h"
@interface FTPresetProperty (Testing)
- (FTUserInfo *)userInfo;
- (void)connectivityChanged:(BOOL)connected typeDescription:(NSString *)typeDescription;
@end
@interface FTPresetProperty (DeviceModelTesting)
+ (NSString *)modelIdentifier;
+ (NSString *)unameMachineIdentifier;
@end
#if TARGET_OS_IOS
static NSString *FTPropertyTestIPhoneIdentifier;

@interface FTPropertyTestIPhoneDevice : FTPresetProperty
@end
@implementation FTPropertyTestIPhoneDevice
+ (BOOL)isiOSAppOnMac { return NO; }
+ (NSString *)unameMachineIdentifier { return FTPropertyTestIPhoneIdentifier; }
@end
#endif
@interface FTPropertyTestIPadDevice : FTPresetProperty
@end
@implementation FTPropertyTestIPadDevice
+ (BOOL)isiOSAppOnMac { return NO; }
+ (NSString *)unameMachineIdentifier { return @"iPad13,4"; }
@end
#if TARGET_OS_TV
@interface FTPropertyTestAppleTVDevice : FTPresetProperty
@end
@implementation FTPropertyTestAppleTVDevice
+ (BOOL)isiOSAppOnMac { return NO; }
+ (NSString *)unameMachineIdentifier { return @"AppleTV14,1"; }
@end
#endif
@interface FTPropertyTestMacDevice : FTPropertyTestIPadDevice
@end
@implementation FTPropertyTestMacDevice
+ (BOOL)isiOSAppOnMac { return YES; }
+ (NSString *)modelIdentifier { return @"Mac14,2"; }
@end
@interface FTPropertyTestUnknownMacDevice : FTPropertyTestMacDevice
@end
@implementation FTPropertyTestUnknownMacDevice
+ (NSString *)modelIdentifier { return @"Unknown Mac"; }
@end

typedef NS_ENUM(NSInteger, FTPropertyTestNetworkStatus) {
    FTPropertyTestNetworkStatusNotReachable = 0,
    FTPropertyTestNetworkStatusWiFi = 2,
    FTPropertyTestNetworkStatusEthernet = 3,
    FTPropertyTestNetworkStatusUnknown = 4,
};
@interface FTNetworkConnectivity (PropertyTest)
@property (nonatomic, assign) FTPropertyTestNetworkStatus networkStatus;
- (void)connectivityChanged;
@end
@interface FTNetworkChangeObserverSpy : NSObject <FTNetworkChangeObserver>
@property (nonatomic, assign) NSInteger callbackCount;
@property (nonatomic, assign) BOOL connected;
@property (nonatomic, copy) NSString *typeDescription;
@end
@implementation FTNetworkChangeObserverSpy
- (void)connectivityChanged:(BOOL)connected typeDescription:(NSString *)typeDescription {
    self.callbackCount += 1;
    self.connected = connected;
    self.typeDescription = typeDescription;
}
@end
@interface FTIDFVProvider (PropertyTest)
+ (nullable NSString *)systemIdentifierForVendor;
+ (void)clearMemoryIdentifierCache;
@end
static NSString *const FTPropertyTestIDFVDefaultsKey = @"ft_idfv_cache";
static NSString *_Nullable (^FTPropertyTestIDFVSystemIdentifierLoader)(void) = nil;
static IMP FTPropertyTestOriginalIDFVSystemIdentifierIMP = NULL;

static NSString *_Nullable FTPropertyTestIDFVSystemIdentifierStub(id cls, SEL selector) {
    (void)cls;
    (void)selector;
    return FTPropertyTestIDFVSystemIdentifierLoader ? FTPropertyTestIDFVSystemIdentifierLoader() : nil;
}

static Method FTPropertyTestIDFVSystemIdentifierMethod(void) {
    return class_getClassMethod(FTIDFVProvider.class, @selector(systemIdentifierForVendor));
}

static void FTPropertyTestSetIDFVSystemIdentifierLoader(NSString *_Nullable (^loader)(void)) {
    Method method = FTPropertyTestIDFVSystemIdentifierMethod();
    if (!method) {
        return;
    }
    if (!FTPropertyTestOriginalIDFVSystemIdentifierIMP) {
        FTPropertyTestOriginalIDFVSystemIdentifierIMP = method_getImplementation(method);
    }
    FTPropertyTestIDFVSystemIdentifierLoader = [loader copy];
    method_setImplementation(method, (IMP)FTPropertyTestIDFVSystemIdentifierStub);
    [FTIDFVProvider clearMemoryIdentifierCache];
}

static void FTPropertyTestResetIDFVProvider(void) {
    Method method = FTPropertyTestIDFVSystemIdentifierMethod();
    if (method && FTPropertyTestOriginalIDFVSystemIdentifierIMP) {
        method_setImplementation(method, FTPropertyTestOriginalIDFVSystemIdentifierIMP);
    }
    FTPropertyTestIDFVSystemIdentifierLoader = nil;
    [FTIDFVProvider clearMemoryIdentifierCache];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:FTPropertyTestIDFVDefaultsKey];
}

static void FTPropertyTestStoreRawIDFVCache(NSString *identifier) {
    [FTIDFVProvider clearMemoryIdentifierCache];
    [[NSUserDefaults standardUserDefaults] setObject:identifier forKey:FTPropertyTestIDFVDefaultsKey];
}

static id FTPropertyTestCallClassSelector(Class cls, SEL selector) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
    return [cls respondsToSelector:selector] ? [cls performSelector:selector] : nil;
#pragma clang diagnostic pop
}

static NSArray<NSString *> *FTPropertyTestPropertyNamesForClass(Class cls) {
    NSMutableArray<NSString *> *propertyNames = [NSMutableArray array];
    Class baseModelClass = NSClassFromString(@"FTPresetPropertyModel");
    while (cls && cls != baseModelClass && cls != NSObject.class) {
        unsigned int count = 0;
        objc_property_t *properties = class_copyPropertyList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *name = property_getName(properties[i]);
            if (name) {
                [propertyNames addObject:[NSString stringWithUTF8String:name]];
            }
        }
        free(properties);
        cls = class_getSuperclass(cls);
    }
    return [propertyNames copy];
}

static NSDictionary *FTPropertyTestLastLogTags(void) {
    [[FTTrackDataManager sharedInstance] insertCacheToDB];
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_LOGGING];
    FTRecordModel *model = [datas lastObject];
    NSDictionary *dict = [FTJSONUtil dictionaryWithJsonString:model.data];
    return dict[FT_OPDATA][FT_TAGS];
}
static void FTPropertyTestAssertContainsKeys(XCTestCase *testCase, NSDictionary *tags, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        XCTAssertNotNil(tags[key], @"%@ should contain %@", testCase.name, key);
    }
}
static void FTPropertyTestAssertMissingKeys(XCTestCase *testCase, NSDictionary *tags, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        XCTAssertNil(tags[key], @"%@ should not contain %@", testCase.name, key);
    }
}

@interface FTPropertyTest : XCTestCase
@property (nonatomic, strong) FTMobileConfig *config;
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *appid;
@end

@implementation FTPropertyTest

- (void)testIOSAppOnMacUsesHostModelInsteadOfIPadModel {
    XCTAssertEqualObjects([FTPropertyTestMacDevice deviceInfo], @"Mac14,2");
}
- (void)testIOSAppOnMacMissingModelDoesNotFallBackToIPad {
    XCTAssertEqualObjects([FTPropertyTestUnknownMacDevice deviceInfo], @"Unknown Mac");
}
#if TARGET_OS_IOS
- (void)testNativeIPhoneDeviceNameMapping {
    NSDictionary<NSString *, NSString *> *expectedModels = @{
        @"iPhone19,2": @"iPhone 18 Pro",
        @"iPhone19,3": @"iPhone 18 Pro Max",
        @"iPhone19,7": @"iPhone 18 Pro Max",
        @"iPhone19,4": @"iPhone Duo",
        @"iPhone18,5": @"iPhone 17e",
    };
    for (NSString *identifier in expectedModels) {
        FTPropertyTestIPhoneIdentifier = identifier;
        XCTAssertEqualObjects([FTPropertyTestIPhoneDevice deviceInfo], expectedModels[identifier], @"%@", identifier);
    }
    FTPropertyTestIPhoneIdentifier = nil;
}
- (void)testNativeIPadKeepsDeviceNameMapping {
    XCTAssertEqualObjects([FTPropertyTestIPadDevice deviceInfo], @"iPad Pro 3 (11-inch) ");
}
#elif TARGET_OS_TV
- (void)testNativeAppleTVKeepsDeviceNameMapping {
    XCTAssertEqualObjects([FTPropertyTestAppleTVDevice deviceInfo], @"Apple TV 4K (3rd generation)");
}
#endif
- (void)testIOSAppOnMacMatchesProcessInfo {
#if TARGET_OS_IOS
    XCTAssertEqual([FTPresetProperty isiOSAppOnMac], [NSProcessInfo processInfo].isiOSAppOnMac);
#else
    XCTAssertFalse([FTPresetProperty isiOSAppOnMac]);
#endif
}

- (void)setUp {
    /**
     * Set Environment Variables for ft-sdk-iosTestUnitTests
     * Additionally add isUnitTests = 1 to prevent SDK from affecting unit tests when starting in AppDelegate
     */
    NSProcessInfo *processInfo = [NSProcessInfo processInfo];
    self.url = [processInfo environment][@"ACCESS_SERVER_URL"];
    self.appid = [processInfo environment][@"APP_ID"];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    FTPropertyTestResetIDFVProvider();
}

- (void)tearDown {
    FTPropertyTestResetIDFVProvider();
    [[FTPresetProperty sharedInstance] clearUser];
    // Put teardown code here. This method is called after the invocation of each test method in the class.
}

- (void)testSetEmptyEnv{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    NSDictionary *dict = [[FTPresetProperty sharedInstance] rumTags];
    NSString *env = dict[@"env"];
    XCTAssertTrue([env isEqualToString:@"prod"]);
    [FTMobileAgent shutDown];
}
- (void)testSetEnv{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [config setEnvWithType:FTEnvPre];
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    NSDictionary *dict = [[FTPresetProperty sharedInstance] rumTags];
    NSString *env = dict[@"env"];
    XCTAssertTrue([env isEqualToString:@"pre"]);
    [FTMobileAgent shutDown];
}
- (void)testIDFVProviderCachesIdentifierInUserDefaults{
    __block NSInteger loadCount = 0;
    NSString *expectedIDFV = @"11111111-1111-1111-1111-111111111111";
    FTPropertyTestSetIDFVSystemIdentifierLoader(^NSString * _Nullable{
        loadCount++;
        return expectedIDFV;
    });

    XCTAssertEqualObjects([FTIDFVProvider identifierForVendor], expectedIDFV);
    XCTAssertEqual(loadCount, 1);

    [FTIDFVProvider clearMemoryIdentifierCache];
    XCTAssertEqualObjects([FTIDFVProvider identifierForVendor], expectedIDFV);
    XCTAssertEqual(loadCount, 1);
}
- (void)testIDFVProviderIgnoresInvalidCachedIdentifier{
    __block NSInteger loadCount = 0;
    NSString *expectedIDFV = @"22222222-2222-2222-2222-222222222222";
    FTPropertyTestStoreRawIDFVCache(@"invalid-idfv");
    FTPropertyTestSetIDFVSystemIdentifierLoader(^NSString * _Nullable{
        loadCount++;
        return expectedIDFV;
    });

    XCTAssertEqualObjects([FTIDFVProvider identifierForVendor], expectedIDFV);
    XCTAssertEqual(loadCount, 1);

    [FTIDFVProvider clearMemoryIdentifierCache];
    XCTAssertEqualObjects([FTIDFVProvider identifierForVendor], expectedIDFV);
    XCTAssertEqual(loadCount, 1);
}
- (void)testIDFVProviderConcurrentReadsOnlyLoadOnce{
    __block NSInteger loadCount = 0;
    __block BOOL hasMismatch = NO;
    NSString *expectedIDFV = @"33333333-3333-3333-3333-333333333333";
    FTPropertyTestSetIDFVSystemIdentifierLoader(^NSString * _Nullable{
        loadCount++;
        return expectedIDFV;
    });

    NSInteger readCount = 50;
    XCTestExpectation *expectation = [self expectationWithDescription:@"Concurrent IDFV reads completed"];
    expectation.expectedFulfillmentCount = readCount;
    for (NSInteger i = 0; i < readCount; i++) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            NSString *identifier = [FTIDFVProvider identifierForVendor];
            @synchronized (self) {
                if (![identifier isEqualToString:expectedIDFV]) {
                    hasMismatch = YES;
                }
            }
            [expectation fulfill];
        });
    }

    [self waitForExpectationsWithTimeout:10 handler:^(NSError * _Nullable error) {
        if (error) {
            XCTFail(@"Concurrent IDFV reads timeout: %@", error.localizedDescription);
        }
    }];
    XCTAssertFalse(hasMismatch);
    XCTAssertEqual(loadCount, 1);
}
- (void)testPresetPropertyUsesCachedIDFV{
    __block NSInteger loadCount = 0;
    NSString *expectedIDFV = @"44444444-4444-4444-4444-444444444444";
    FTPropertyTestSetIDFVSystemIdentifierLoader(^NSString * _Nullable{
        loadCount++;
        return expectedIDFV;
    });

    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [preset startWithVersion:@"1.0.0"
                  sdkVersion:@"2.0.0"
                         env:@"test"
                     service:@"test_service"
               globalContext:nil
                     pkgInfo:nil];
    XCTAssertEqualObjects([preset rumTags][FT_COMMON_PROPERTY_DEVICE_UUID], expectedIDFV);
    [preset shutDown];

    [FTIDFVProvider clearMemoryIdentifierCache];
    [preset startWithVersion:@"1.0.0"
                  sdkVersion:@"2.0.0"
                         env:@"test"
                     service:@"test_service"
               globalContext:nil
                     pkgInfo:nil];
    XCTAssertEqualObjects([preset rumTags][FT_COMMON_PROPERTY_DEVICE_UUID], expectedIDFV);
    XCTAssertEqual(loadCount, 1);
    [preset shutDown];
}
/**
 * url is empty string
 * Verification standard: when url is empty string, FTMobileAgent calling - startWithConfigOptions: will crash as true
 */
- (void)testSetEmptyUrl{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:@""];

    XCTAssertNoThrow([FTMobileAgent startWithConfigOptions:config]);
    [FTMobileAgent shutDown];
}
- (void)testIllegalUrl{
    XCTestExpectation *expect = [self expectationWithDescription:@"Request timeout!"];
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:@"111"];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTLoggerConfig *logger = [[FTLoggerConfig alloc]init];
    logger.enableCustomLog = YES;
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:logger];
    [[FTMobileAgent sharedInstance] logging:@"testIllegalUrl" status:FTStatusInfo];
    [[FTMobileAgent sharedInstance] syncProcess];
    [[FTTrackDataManager sharedInstance] insertCacheToDB];
    FTRecordModel *model = [[[FTTrackerEventDBTool sharedManager] getAllDatas] lastObject];
    FTRequest *request = [FTRequest createRequestWithEvents:@[model] type:FT_DATA_TYPE_LOGGING];
    [[FTHTTPClient new] sendRequest:request completion:^(NSHTTPURLResponse * _Nonnull httpResponse, NSData * _Nullable data, NSError * _Nullable error) {
        NSInteger statusCode = httpResponse.statusCode;
        BOOL success = (statusCode >=200 && statusCode < 500);
        XCTAssertTrue(!success);
        [expect fulfill];
    }];
    [self waitForExpectationsWithTimeout:45 handler:^(NSError *error) {
        XCTAssertNil(error);
    }];
    [FTMobileAgent shutDown];
}
/**
 * After setting appid, Rum is enabled
 * Verification: Rum data can be written normally
 */
- (void)testSetAppid{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    [FTMobileAgent startWithConfigOptions:config];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    NSArray *oldArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    [self addRumData];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count>oldArray.count);
    [FTMobileAgent shutDown];
}
/**
 * When appid is not set, Rum is disabled
 * Verification: Rum data cannot be written normally
 */
-(void)testSetEmptyAppid{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    FTRumConfig *rumConfig = [[FTRumConfig alloc]init];
    rumConfig.enableTraceUserAction = YES;
    [FTMobileAgent startWithConfigOptions:config];
    XCTAssertThrows([[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig]);
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    NSArray *oldArray =[[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    [self addRumData];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *newArray = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    XCTAssertTrue(newArray.count == oldArray.count);
    [FTMobileAgent shutDown];
}
- (void)testDataModifier{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.dataModifier = ^id _Nullable(NSString * _Nonnull key, id  _Nonnull value) {
        if ([key isEqualToString: FT_APPLICATION_UUID]) {
            return @"xxx";
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumTags];
    XCTAssertTrue(rumTags.count > 1);
    [rumTags enumerateKeysAndObjectsUsingBlock:^(id  _Nonnull key, id  _Nonnull obj, BOOL * _Nonnull stop) {
        if ([key isEqualToString: FT_APPLICATION_UUID]) {
            XCTAssertTrue([obj isEqualToString:@"xxx"]);
        }
    }];
    [FTMobileAgent shutDown];
}
- (void)testDataModifier_return_nil{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.dataModifier = ^id _Nullable(NSString * _Nonnull key, id  _Nonnull value) {
        if ([key isEqualToString: FT_APPLICATION_UUID]) {
            return @"xxx";
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumTags];
    XCTAssertTrue(rumTags.count > 1);
    [rumTags enumerateKeysAndObjectsUsingBlock:^(id  _Nonnull key, id  _Nonnull obj, BOOL * _Nonnull stop) {
        if ([key isEqualToString: FT_APPLICATION_UUID]) {
            XCTAssertTrue([obj isEqualToString:@"xxx"]);
        }
    }];
    [FTMobileAgent shutDown];
}
- (void)testApplyModifierNilReturnEmptyDictionary{
    NSDictionary *dict = [[FTPresetProperty sharedInstance] applyModifier:nil];
    XCTAssertNotNil(dict);
    XCTAssertTrue([dict isKindOfClass:NSDictionary.class]);
    XCTAssertEqual(dict.count, 0);
}
- (void)testApplyModifierOnlyNormalizesDictionaryWithoutModifier{
    NSDictionary *dict = @{
        @1:@"number_key",
        @"null":[NSNull null],
        @"nan":NSDecimalNumber.notANumber,
        @"infinity":@(INFINITY),
        @"set":[NSSet setWithObjects:@"a", @"b", nil],
        @"date":[NSDate dateWithTimeIntervalSince1970:0],
        @"nested":@{@"valid":@"value", @"invalid":NSDecimalNumber.notANumber}
    };
    NSDictionary *normalizedDict = [[FTPresetProperty sharedInstance] applyModifier:dict];
    XCTAssertEqualObjects(normalizedDict[@1], @"number_key");
    XCTAssertEqualObjects(normalizedDict[@"null"], [NSNull null]);
    XCTAssertEqualObjects(normalizedDict[@"nan"], NSDecimalNumber.notANumber);
    XCTAssertEqualObjects(normalizedDict[@"infinity"], @(INFINITY));
    XCTAssertTrue([normalizedDict[@"set"] isKindOfClass:NSSet.class]);
    XCTAssertTrue([normalizedDict[@"date"] isKindOfClass:NSDate.class]);
    XCTAssertEqualObjects(normalizedDict[@"nested"][@"valid"], @"value");
    XCTAssertEqualObjects(normalizedDict[@"nested"][@"invalid"], NSDecimalNumber.notANumber);
}

- (void)testPresetPropertyModelCodingKeysCoverNormalProperties{
    NSArray<NSString *> *classNames = @[@"FTBasePropertyModel", @"FTRUMPropertyModel", @"FTLogPropertyModel"];
    for (NSString *className in classNames) {
        Class cls = NSClassFromString(className);
        XCTAssertNotNil(cls);
        NSDictionary *codingKeys = FTPropertyTestCallClassSelector(cls, @selector(ft_codingKeys)) ?: @{};
        NSSet *flattenNames = FTPropertyTestCallClassSelector(cls, @selector(ft_flattenPropertyNames)) ?: [NSSet set];
        NSSet *ignoredNames = FTPropertyTestCallClassSelector(cls, @selector(ft_ignoredPropertyNames)) ?: [NSSet set];
        for (NSString *propertyName in FTPropertyTestPropertyNamesForClass(cls)) {
            if ([flattenNames containsObject:propertyName] || [ignoredNames containsObject:propertyName]) {
                continue;
            }
            XCTAssertNotNil(codingKeys[propertyName], @"%@.%@ should be declared in ft_codingKeys", className, propertyName);
        }
    }
}
- (void)testConfigConvertToDictionaryNilServiceNoCrash{
    FTMobileConfig *config = [[FTMobileConfig alloc] initWithDictionary:@{}];
    XCTAssertNotNil(config.service);
    NSDictionary *dict = [config convertToDictionary];
    XCTAssertEqualObjects(dict[@"service"], config.service);
    XCTAssertTrue([NSJSONSerialization isValidJSONObject:dict]);

    FTMobileConfig *emptyServiceConfig = [[FTMobileConfig alloc] initWithDictionary:@{@"service":[NSNull null]}];
    XCTAssertNotNil(emptyServiceConfig.service);
    XCTAssertNoThrow([emptyServiceConfig convertToDictionary]);
}
- (void)testPresetPropertyNilPkgInfoDoesNotOutputEmptyDictionary{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumTags];
    XCTAssertNil(rumTags[FT_SDK_PKG_INFO]);
    [FTMobileAgent shutDown];
}
- (void)testAppendGlobalContextNilNoCrash{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];

    XCTAssertNoThrow([FTMobileAgent appendGlobalContext:nil]);
    XCTAssertNoThrow([FTMobileAgent appendRUMGlobalContext:nil]);
    XCTAssertNoThrow([FTMobileAgent appendLogGlobalContext:nil]);
    XCTAssertNotNil([[FTPresetProperty sharedInstance] rumDynamicTags]);
    XCTAssertNotNil([[FTPresetProperty sharedInstance] loggerDynamicTags]);
    [FTMobileAgent shutDown];
}
- (void)testDataWriterNilTagsFieldsNoCrash{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    FTDataWriterWorker *writer = [FTTrackDataManager sharedInstance].dataWriterWorker;
    XCTAssertNoThrow([writer writeRUMData:[[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_ACTION tags:nil fields:nil context:nil customTagKeys:nil customFieldKeys:nil time:[NSDate ft_currentNanosecondTimeStamp]]]);
    XCTAssertNoThrow([writer loggingTags:nil field:nil time:[NSDate ft_currentNanosecondTimeStamp] linkRum:NO]);
    [[FTTrackDataManager sharedInstance] insertCacheToDB];
    NSArray *rumDatas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_RUM];
    NSArray *logDatas = [[FTTrackerEventDBTool sharedManager] getFirstRecords:10 withType:FT_DATA_TYPE_LOGGING];
    XCTAssertTrue(rumDatas.count > 0);
    XCTAssertTrue(logDatas.count > 0);
    [FTMobileAgent shutDown];
}
- (void)testPresetRUMAndLoggerTagsContainOwnedKeys{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"global_key":@"global_value"};
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.globalContext = @{@"rum_key":@"rum_value"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.globalContext = @{@"log_key":@"log_value"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    [[FTMobileAgent sharedInstance] bindUserWithUserID:@"log_user" userName:@"log_name" userEmail:@"log@test.com"];
    [[FTPresetProperty sharedInstance] connectivityChanged:YES typeDescription:@"wifi"];

    NSArray *baseKeys = @[FT_APPLICATION_UUID, FT_COMMON_PROPERTY_DEVICE_UUID, FT_KEY_SERVICE, FT_VERSION, FT_ENV, FT_SDK_VERSION, FT_SDK_NAME, @"global_key"];
    NSArray *rumKeys = @[FT_COMMON_PROPERTY_DEVICE, FT_COMMON_PROPERTY_DEVICE_MODEL, FT_COMMON_PROPERTY_OS, FT_COMMON_PROPERTY_OS_VERSION, FT_COMMON_PROPERTY_OS_VERSION_MAJOR, FT_CPU_ARCH, FT_APP_ID, FT_NETWORK_TYPE, FT_USER_ID, FT_USER_NAME, FT_USER_EMAIL, FT_IS_SIGNIN, @"rum_key"];
    NSArray *logKeys = @[@"log_key"];
    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumTags];
    NSDictionary *loggerTags = [[FTPresetProperty sharedInstance] loggerTags];

    FTPropertyTestAssertContainsKeys(self, rumTags, baseKeys);
    FTPropertyTestAssertContainsKeys(self, rumTags, rumKeys);
    FTPropertyTestAssertContainsKeys(self, loggerTags, baseKeys);
    FTPropertyTestAssertContainsKeys(self, loggerTags, logKeys);
    FTPropertyTestAssertMissingKeys(self, loggerTags, rumKeys);
    [FTMobileAgent shutDown];
}
- (void)testLogWithoutRUMDoesNotIncludeRUMTags{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    [[FTMobileAgent sharedInstance] bindUserWithUserID:@"log_user" userName:@"log_name" userEmail:@"log@test.com"];

    FTDataWriterWorker *writer = [FTTrackDataManager sharedInstance].dataWriterWorker;
    [writer loggingTags:nil field:@{FT_KEY_MESSAGE:@"log"} time:[NSDate ft_currentNanosecondTimeStamp] linkRum:YES];

    NSDictionary *tags = FTPropertyTestLastLogTags();
    NSArray *rumOnlyKeys = @[FT_APP_ID, FT_NETWORK_TYPE, FT_USER_ID, FT_USER_NAME, FT_USER_EMAIL, FT_IS_SIGNIN];
    FTPropertyTestAssertMissingKeys(self, tags, rumOnlyKeys);
    [FTMobileAgent shutDown];
}
- (void)testLogLinkRumControlsRUMTags{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.globalContext = @{@"rum_key":@"rum_value"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    [[FTMobileAgent sharedInstance] bindUserWithUserID:@"log_user" userName:@"log_name" userEmail:@"log@test.com"];
    [[FTPresetProperty sharedInstance] connectivityChanged:YES typeDescription:@"wifi"];

    FTDataWriterWorker *writer = [FTTrackDataManager sharedInstance].dataWriterWorker;
    NSArray *rumLinkedKeys = @[FT_APP_ID, FT_NETWORK_TYPE, FT_USER_ID, FT_USER_NAME, FT_USER_EMAIL, FT_IS_SIGNIN, @"rum_key"];

    [writer loggingTags:nil field:@{FT_KEY_MESSAGE:@"log"} time:[NSDate ft_currentNanosecondTimeStamp] linkRum:NO];
    FTPropertyTestAssertMissingKeys(self, FTPropertyTestLastLogTags(), rumLinkedKeys);
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];

    [writer loggingTags:nil field:@{FT_KEY_MESSAGE:@"log"} time:[NSDate ft_currentNanosecondTimeStamp] linkRum:YES];
    NSDictionary *tags = FTPropertyTestLastLogTags();
    FTPropertyTestAssertContainsKeys(self, tags, rumLinkedKeys);

    XCTAssertEqualObjects(tags[FT_USER_ID], @"log_user");
    XCTAssertEqualObjects(tags[FT_USER_NAME], @"log_name");
    XCTAssertEqualObjects(tags[FT_USER_EMAIL], @"log@test.com");
    XCTAssertEqualObjects(tags[FT_IS_SIGNIN], @"T");
    XCTAssertEqualObjects(tags[FT_NETWORK_TYPE], @"wifi");
    [FTMobileAgent shutDown];
}
- (void)testNetworkTypeDataModifierUsesNetworkTypeKey{
    __block NSString *modifierKey = nil;
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.dataModifier = ^id _Nullable(NSString * _Nonnull key, id  _Nonnull value) {
        if ([value isEqual:@"wifi"]) {
            modifierKey = key;
            return @"cellular";
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];

    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [preset connectivityChanged:YES typeDescription:@"wifi"];

    XCTAssertEqualObjects(modifierKey, FT_NETWORK_TYPE);
    XCTAssertEqualObjects([preset rumTags][FT_NETWORK_TYPE], @"cellular");
    [FTMobileAgent shutDown];
}
- (void)testNetworkStatusSetterPersistsStatusAndUpdatesNetworkType {
    FTNetworkConnectivity *connectivity = [[FTNetworkConnectivity alloc] init];

    connectivity.networkStatus = FTPropertyTestNetworkStatusWiFi;
    XCTAssertEqual(connectivity.networkStatus, FTPropertyTestNetworkStatusWiFi);
    XCTAssertEqualObjects(connectivity.networkType, @"wifi");

    connectivity.networkStatus = FTPropertyTestNetworkStatusEthernet;
    XCTAssertEqual(connectivity.networkStatus, FTPropertyTestNetworkStatusEthernet);
    XCTAssertEqualObjects(connectivity.networkType, @"ethernet");

    connectivity.networkStatus = FTPropertyTestNetworkStatusUnknown;
    XCTAssertEqual(connectivity.networkStatus, FTPropertyTestNetworkStatusUnknown);
    XCTAssertEqualObjects(connectivity.networkType, @"unknown");

    connectivity.networkStatus = FTPropertyTestNetworkStatusNotReachable;
    XCTAssertEqual(connectivity.networkStatus, FTPropertyTestNetworkStatusNotReachable);
    XCTAssertEqualObjects(connectivity.networkType, @"unreachable");
}
- (void)testConnectivityChangedNotifiesStoredNetworkType {
    FTNetworkConnectivity *connectivity = [[FTNetworkConnectivity alloc] init];
    FTNetworkChangeObserverSpy *observer = [[FTNetworkChangeObserverSpy alloc] init];
    [connectivity addNetworkObserver:observer];

    connectivity.networkStatus = FTPropertyTestNetworkStatusWiFi;
    [connectivity connectivityChanged];

    XCTAssertEqual(observer.callbackCount, 1);
    XCTAssertEqualObjects(observer.typeDescription, @"wifi");
    XCTAssertEqualObjects(observer.typeDescription, connectivity.networkType);

    [connectivity removeNetworkObserver:observer];
}
- (void)testRecordModelNilTagsFieldsNoCrash{
    FTRecordModel *model = [[FTRecordModel alloc]initWithSource:FT_RUM_SOURCE_ACTION op:FT_DATA_TYPE_RUM tags:nil fields:nil tm:[NSDate ft_currentNanosecondTimeStamp]];
    XCTAssertNotNil(model);
    NSDictionary *dict = [FTJSONUtil dictionaryWithJsonString:model.data];
    NSDictionary *opData = dict[FT_OPDATA];
    XCTAssertEqualObjects(opData[FT_TAGS], @{});
    XCTAssertEqualObjects(opData[FT_FIELDS], @{});
}
- (void)testDataModifier_globalContext{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"sdk_config":@"sdk"};
    config.dataModifier = ^id _Nullable(NSString * _Nonnull key, id  _Nonnull value) {
        if ([key isEqualToString:@"rum_config"]) {
            return @"rum_xxx";
        }else if ([key isEqualToString:@"logger_config"]){
            return @"logger_xxx";
        }else if([key isEqualToString:@"sdk_config"]){
            return @"sdk_xxx";
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"rum_config":@"rum"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.globalContext = @{@"logger_config":@"logger"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
   
    
    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumTags];
    XCTAssertTrue(rumTags.count > 1);
    [rumTags enumerateKeysAndObjectsUsingBlock:^(id  _Nonnull key, id  _Nonnull obj, BOOL * _Nonnull stop) {
        if ([key isEqualToString:@"rum_config"]) {
            XCTAssertTrue([obj isEqualToString:@"rum_xxx"]);
        }else if([key isEqualToString:@"sdk_config"]){
            XCTAssertTrue([obj isEqualToString:@"sdk_xxx"]);
        }
    }];
    NSDictionary *loggerTags = [[FTPresetProperty sharedInstance] loggerTags];
    XCTAssertTrue(loggerTags.count > 1);
    [loggerTags enumerateKeysAndObjectsUsingBlock:^(id  _Nonnull key, id  _Nonnull obj, BOOL * _Nonnull stop) {
        if ([key isEqualToString:@"logger_config"]) {
            XCTAssertTrue([obj isEqualToString:@"logger_xxx"]);
        }
    }];
    [FTMobileAgent shutDown];
}
- (void)testDataModifier_appendGlobalContext{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.dataModifier = ^id _Nullable(NSString * _Nonnull key, id  _Nonnull value) {
        if ([key isEqualToString:@"append_rum"]) {
            return @"rum_***";
        }else if ([key isEqualToString:@"append_sdk"]){
            return @"sdk_***";
        }else if ([key isEqualToString:@"append_log"]){
            return @"log_***";
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    [[FTMobileAgent sharedInstance] unbindUser];
    [FTMobileAgent appendRUMGlobalContext:@{@"append_rum":@"rum",@"key":@"value"}];
    [FTMobileAgent appendGlobalContext:@{@"append_sdk":@"sdk",@"key2":@"value"}];
    [FTMobileAgent appendLogGlobalContext:@{@"append_log":@"log",@"key3":@"value"}];

    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumDynamicTags];
    NSDictionary *logTags = [[FTPresetProperty sharedInstance] loggerDynamicTags];
    XCTAssertTrue(rumTags.count >= 6);
    XCTAssertTrue(logTags.count >= 4);
    XCTAssertEqualObjects(rumTags[@"append_rum"], @"rum_***");
    XCTAssertEqualObjects(rumTags[@"append_sdk"], @"sdk_***");
    XCTAssertEqualObjects(rumTags[@"key"], @"value");
    XCTAssertEqualObjects(rumTags[@"key2"], @"value");
    XCTAssertEqualObjects(logTags[@"append_log"], @"log_***");
    XCTAssertEqualObjects(logTags[@"append_sdk"], @"sdk_***");
    XCTAssertEqualObjects(logTags[@"key3"], @"value");
    XCTAssertEqualObjects(logTags[@"key2"], @"value");
    [FTMobileAgent shutDown];
}
- (void)testAppendModuleContextBeforeModuleStartIsDiscarded{
    FTSDKConfig *config = [[FTSDKConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    [FTMobileAgent startWithConfigOptions:config];

    [FTMobileAgent appendGlobalContext:@{@"early_base":@"base"}];
    [FTMobileAgent appendRUMGlobalContext:@{@"early_rum":@"rum"}];
    [FTMobileAgent appendLogGlobalContext:@{@"early_log":@"log"}];

    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];

    NSDictionary *rumTags = [[FTPresetProperty sharedInstance] rumTags];
    NSDictionary *logTags = [[FTPresetProperty sharedInstance] loggerTags];
    XCTAssertEqualObjects(rumTags[@"early_base"], @"base");
    XCTAssertEqualObjects(logTags[@"early_base"], @"base");
    XCTAssertNil(rumTags[@"early_rum"]);
    XCTAssertNil(logTags[@"early_log"]);

    [FTMobileAgent appendRUMGlobalContext:@{@"late_rum":@"rum"}];
    [FTMobileAgent appendLogGlobalContext:@{@"late_log":@"log"}];
    NSDictionary *updatedRumTags = [[FTPresetProperty sharedInstance] rumTags];
    NSDictionary *updatedLogTags = [[FTPresetProperty sharedInstance] loggerTags];
    XCTAssertEqualObjects(updatedRumTags[@"late_rum"], @"rum");
    XCTAssertEqualObjects(updatedLogTags[@"late_log"], @"log");
    [FTMobileAgent shutDown];
}
- (void)testRUMTagsReflectUpdates{
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [preset startWithVersion:@"1.0.0"
                  sdkVersion:@"2.0.0"
                         env:@"test"
                     service:@"test_service"
               globalContext:@{@"init_key": @"init_value"}
                     pkgInfo:nil];
    [preset setRUMAppID:@"test_app" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:@{@"rum_key": @"rum_value"}];

    NSDictionary *firstTags = [preset rumTags];
    NSDictionary *secondTags = [preset rumTags];
    XCTAssertEqualObjects(firstTags, secondTags);
    XCTAssertEqualObjects(secondTags[@"init_key"], @"init_value");
    XCTAssertEqualObjects(secondTags[@"rum_key"], @"rum_value");

    [preset appendGlobalContext:@{@"global_added": @"global_value"}];
    NSDictionary *globalTags = [preset rumTags];
    XCTAssertNotEqualObjects(firstTags, globalTags);
    XCTAssertEqualObjects(globalTags[@"global_added"], @"global_value");

    [preset appendRUMGlobalContext:@{@"rum_added": @"rum_added_value"}];
    NSDictionary *rumTags = [preset rumTags];
    XCTAssertEqualObjects(rumTags[@"rum_added"], @"rum_added_value");
    XCTAssertTrue([rumTags[FT_RUM_CUSTOM_KEYS] containsString:@"rum_added"]);

    [preset updateUser:@"test_user" name:@"test_name" email:@"test@test.com" extra:@{@"extra": @"value"}];
    NSDictionary *userTags = [preset rumTags];
    XCTAssertEqualObjects(userTags[FT_USER_ID], @"test_user");
    XCTAssertEqualObjects(userTags[FT_USER_NAME], @"test_name");
    XCTAssertEqualObjects(userTags[@"extra"], @"value");

    [preset clearUser];
    NSDictionary *clearedUserTags = [preset rumTags];
    XCTAssertNotEqualObjects(userTags, clearedUserTags);
    XCTAssertNotEqualObjects(clearedUserTags[FT_USER_ID], @"test_user");
    XCTAssertNil(clearedUserTags[FT_USER_NAME]);
    XCTAssertNil(clearedUserTags[@"extra"]);

    [preset shutDown];
    XCTAssertEqualObjects([preset rumTags], @{});
}
- (void)testLineDataModifier_update{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"sdk_config":@"sdk"};
    config.lineDataModifier = ^NSDictionary<NSString *,id> * _Nullable(NSString * _Nonnull measurement, NSDictionary<NSString *,id> * _Nonnull data) {
        if ([measurement isEqualToString:FT_RUM_SOURCE_VIEW]) {
            return @{@"tag1":@"value3",@"field1":@"value4"};
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"rum_config":@"rum"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.globalContext = @{@"logger_config":@"logger"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    NSDictionary *tags = @{@"tag1":@"value1"};
    NSDictionary *fields = @{@"field1":@"value1"};
    NSArray *array = [[FTPresetProperty sharedInstance] applyLineModifier:FT_RUM_SOURCE_VIEW tags:@{@"tag1":@"value1"} fields:@{@"field1":@"value1"}];
    XCTAssertFalse([array[0] isEqual:tags]);
    XCTAssertFalse([array[1] isEqual:fields]);
    XCTAssertTrue([array[0][@"tag1"] isEqualToString:@"value3"]);
    XCTAssertTrue([array[1][@"field1"] isEqualToString:@"value4"]);
    [FTMobileAgent shutDown];
}
- (void)testLinePropertyBagNSNullDeletesExistingValuesWithoutAppendingUnknownKeys{
    FTLinePropertyBag *bag = [[FTLinePropertyBag alloc]
        initWithTags:@{@"visitor_id": @"p-old", @"keep_tag": @"tag"}
              fields:@{@"remove_field": @1, @"keep_field": @2}];
    FTLinePropertyBag *changed = [bag bagByApplyingChangedValues:@{
        @"visitor_id": NSNull.null,
        @"remove_field": NSNull.null,
        @"keep_tag": @"updated",
        @"unknown": @"must-not-be-added",
    }];
    XCTAssertNil(changed.tags[@"visitor_id"]);
    XCTAssertNil(changed.fields[@"remove_field"]);
    XCTAssertEqualObjects(changed.tags[@"keep_tag"], @"updated");
    XCTAssertEqualObjects(changed.fields[@"keep_field"], @2);
    XCTAssertNil(changed.mergedDictionary[@"unknown"]);
}
- (void)testLineDataModifier_append{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"sdk_config":@"sdk"};
    config.lineDataModifier = ^NSDictionary<NSString *,id> * _Nullable(NSString * _Nonnull measurement, NSDictionary<NSString *,id> * _Nonnull data) {
        if ([measurement isEqualToString:FT_RUM_SOURCE_VIEW]) {
            NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithDictionary:data];
            [dict setValue:@"111" forKey:@"111"];
            return dict;
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"rum_config":@"rum"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.globalContext = @{@"logger_config":@"logger"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    NSDictionary *tags = @{@"tag1":@"value1"};
    NSDictionary *fields = @{@"field1":@"value1"};
    NSArray *array = [[FTPresetProperty sharedInstance] applyLineModifier:FT_RUM_SOURCE_VIEW tags:@{@"tag1":@"value1"} fields:@{@"field1":@"value1"}];
    XCTAssertTrue([array[0] isEqual:tags]);
    XCTAssertTrue([array[1] isEqual:fields]);
    [FTMobileAgent shutDown];
}
- (void)testLineDataModifier_measurement{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"sdk_config":@"sdk"};
    config.lineDataModifier = ^NSDictionary<NSString *,id> * _Nullable(NSString * _Nonnull measurement, NSDictionary<NSString *,id> * _Nonnull data) {
        if ([measurement isEqualToString:FT_RUM_SOURCE_ACTION]) {
            return @{@"tag1":@"value3",@"field1":@"value4"};;
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"rum_config":@"rum"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.globalContext = @{@"logger_config":@"logger"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    NSDictionary *tags = @{@"tag1":@"value1"};
    NSDictionary *fields = @{@"field1":@"value1"};
    NSArray *array = [[FTPresetProperty sharedInstance] applyLineModifier:FT_RUM_SOURCE_VIEW tags:@{@"tag1":@"value1"} fields:@{@"field1":@"value1"}];
    XCTAssertTrue([array[0] isEqual:tags]);
    XCTAssertTrue([array[1] isEqual:fields]);
    [FTMobileAgent shutDown];
}
- (void)testLineDataModifier_return_nil{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"sdk_config":@"sdk"};
    config.lineDataModifier = ^NSDictionary<NSString *,id> * _Nullable(NSString * _Nonnull measurement, NSDictionary<NSString *,id> * _Nonnull data) {
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"rum_config":@"rum"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.globalContext = @{@"logger_config":@"logger"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    NSDictionary *tags = @{@"tag1":@"value1"};
    NSDictionary *fields = @{@"field1":@"value1"};
    NSArray *array = [[FTPresetProperty sharedInstance] applyLineModifier:@"view" tags:@{@"tag1":@"value1"} fields:@{@"field1":@"value1"}];
    XCTAssertTrue([array[0] isEqual:tags]);
    XCTAssertTrue([array[1] isEqual:fields]);
    [FTMobileAgent shutDown];
}
- (void)testModifier_rum_log{
    FTMobileConfig *config = [[FTMobileConfig alloc]initWithDatakitUrl:self.url];
    config.autoSync = NO;
    config.globalContext = @{@"sdk_config":@"sdk"};
    __block BOOL hasRumProperty = NO;
    config.dataModifier = ^id _Nullable(NSString * _Nonnull key, id  _Nonnull value) {
        if ([key isEqualToString:@"append_rum"]) {
            return @"append_rum_***";
        }else if ([key isEqualToString:@"rum_config"]){
            return @"rum_***";
        }else if ([key isEqualToString:@"logger_config"]){
            return @"log_***";
        }else if ([key isEqualToString:@"action_name"]){
            hasRumProperty = YES;
        }
        return nil;
    };
    config.lineDataModifier = ^NSDictionary<NSString *,id> * _Nullable(NSString * _Nonnull measurement, NSDictionary<NSString *,id> * _Nonnull data) {
        if ([measurement isEqualToString:FT_RUM_SOURCE_ACTION]) {
            return @{@"field2":@"value4"};;
        }else if ([measurement isEqualToString:FT_LOGGER_SOURCE]){
            return @{@"field1":@"value3"};
        }else if ([measurement isEqualToString:FT_LOGGER_TVOS_SOURCE]){
            return @{@"field1":@"value3"};
        }
        return nil;
    };
    [FTMobileAgent startWithConfigOptions:config];
    FTRumConfig *rumConfig = [[FTRumConfig alloc]initWithAppid:_appid];
    rumConfig.enableTraceUserAction = YES;
    rumConfig.globalContext = @{@"rum_config":@"rum"};
    [[FTMobileAgent sharedInstance] startRumWithConfigOptions:rumConfig];
   
    FTLoggerConfig *loggerConfig = [[FTLoggerConfig alloc]init];
    loggerConfig.enableCustomLog = YES;
    loggerConfig.globalContext = @{@"logger_config":@"logger"};
    [[FTMobileAgent sharedInstance] startLoggerWithConfigOptions:loggerConfig];
    
    [[FTLogger sharedInstance] info:@"testModifier_rum_log" property:@{@"field1":@"value1"}];
    [[FTLogger sharedInstance] syncProcess];
    [[FTTrackDataManager sharedInstance] insertCacheToDB];
    [[FTExternalDataManager sharedManager] addAction:@"testModifier_rum_log" actionType:@"click" property:@{@"field2":@"value2"}];
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    NSArray *datas = [[FTTrackerEventDBTool sharedManager] getAllDatas];
    __block BOOL hasLog = NO,hasRum = NO;
    [FTModelHelper resolveModelArray:datas dataTypeCallBack:^(NSString * _Nonnull source, NSDictionary * _Nonnull tags, NSDictionary * _Nonnull fields, NSString * _Nonnull type, BOOL * _Nonnull stop){
        if ([type isEqualToString:FT_DATA_TYPE_RUM]) {
            if (fields[@"field2"]) {
                XCTAssertTrue([fields[@"field2"] isEqualToString:@"value4"]);
                hasRum = YES;
            }
            XCTAssertTrue([tags[@"rum_config"] isEqualToString:@"rum_***"]);
        }else if ([type isEqualToString:FT_DATA_TYPE_LOGGING]){
            XCTAssertTrue([fields[@"field1"] isEqualToString:@"value3"]);
            XCTAssertTrue([tags[@"logger_config"] isEqualToString:@"log_***"]);
            hasLog = YES;
        }
    }];
    XCTAssertTrue(hasRumProperty);
    XCTAssertTrue(hasLog);
    XCTAssertTrue(hasRum);
    [FTMobileAgent shutDown];
}
 
- (void)testConcurrentReadWriteThreadSafety {
    
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [preset startWithVersion:@"1.0.0"
                  sdkVersion:@"2.0.0"
                         env:@"test"
                     service:@"test_service"
               globalContext:@{@"init_key": @"init_value"}
                     pkgInfo:@{@"pkg_name": @"test_pkg"}];
    [preset setRUMAppID:@"aaa" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:@{@"a":@"b"}];
    [preset setLogGlobalContext:@{@"log_init":@"log_value"}];
    
    NSInteger writeThreadCount = 5;
    NSInteger readThreadCount = 10;
    NSInteger operationCountPerThread = 100;
    XCTestExpectation *expectation = [self expectationWithDescription:@"Concurrent read/write completed"];
    expectation.expectedFulfillmentCount = writeThreadCount + readThreadCount;
    
    for (NSInteger i = 0; i < writeThreadCount; i++) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            for (NSInteger j = 0; j < operationCountPerThread; j++) {
                NSString *key = [NSString stringWithFormat:@"write_key_%ld_%ld", i, j];
                NSString *value = [NSString stringWithFormat:@"write_value_%ld_%ld", i, j];
                [preset appendGlobalContext:@{key: value}];
                [preset appendLogGlobalContext:@{key: value}];
                [preset appendRUMGlobalContext:@{[NSString stringWithFormat:@"rum_key_%ld_%ld", i, j]: value}];
                [preset updateUser:[NSString stringWithFormat:@"write_key_%ld_%ld", i, j] name:[NSString stringWithFormat:@"rum_key_%ld_%ld", i, j] email:[NSString stringWithFormat:@"%ld@test.com", (long)i] extra:@{key: value}];
                if (j % 10 == 0) {
                    [preset clearUser];
                }

            }
            [expectation fulfill];
        });
    }
    
    for (NSInteger i = 0; i < readThreadCount; i++) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            for (NSInteger j = 0; j < operationCountPerThread; j++) {
                NSDictionary *rumDynamicTags = preset.rumDynamicTags;
                NSDictionary *loggerDynamicTags = preset.loggerDynamicTags;

            
                XCTAssertNotNil(rumDynamicTags, @"RUM dynamic tags should not be nil (thread: %ld, op: %ld)", i, j);
                XCTAssertNotNil(loggerDynamicTags, @"Log dynamic tags should not be nil (thread: %ld, op: %ld)", i, j);

                XCTAssertTrue([loggerDynamicTags isKindOfClass:[NSDictionary class]], @"Log Dynamic tags should be NSDictionary");
                XCTAssertTrue([rumDynamicTags isKindOfClass:[NSDictionary class]], @"RUM dynamic tags should be NSDictionary");
            }
            [expectation fulfill];
        });
    }
    
    [self waitForExpectationsWithTimeout:30 handler:^(NSError * _Nullable error) {
        if (error) {
            XCTFail(@"Concurrent read/write timeout: %@", error.localizedDescription);
        }
    }];
    
    NSDictionary *finalDynamicLog = preset.loggerDynamicTags;
    NSDictionary *finalDynamicRUM = preset.rumDynamicTags;
    XCTAssertGreaterThan(finalDynamicLog.count, 0, @"Final dynamic Log context should have data");
    XCTAssertGreaterThan(finalDynamicRUM.count, 0, @"Final dynamic RUM context should have data");
}
- (void)testShutDownDataRelease {
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [preset startWithVersion:@"1.0.0"
                  sdkVersion:@"2.0.0"
                         env:@"test"
                     service:@"test_service"
               globalContext:@{@"test_key": @"test_value"}
                     pkgInfo:@{@"pkg_name": @"test_pkg"}];
    [preset appendGlobalContext:@{@"shutdown_key": @"shutdown_value"}];
    [preset updateUser:@"test_user" name:@"test_name" email:@"test@test.com" extra:@{@"extra": @"value"}];
    
    
    [preset shutDown];
    
    NSDictionary *loggerTags = preset.loggerTags;
    NSDictionary *rumTags = preset.rumTags;
    FTUserInfo *user = preset.userInfo;
    NSString *rumCustomKeys = [preset.rumDynamicTags valueForKey:FT_RUM_CUSTOM_KEYS];
    
    XCTAssertTrue(loggerTags == nil || [loggerTags isEqual:@{}], @"log tags should be nil or empty after shutdown");
    XCTAssertTrue(rumTags == nil || [rumTags isEqual:@{}], @"rum tags context should be nil or empty after shutdown");
    XCTAssertTrue(rumTags == nil || [rumTags isEqual:@{}], @"RUM tags should be nil or empty after shutdown");
    XCTAssertNotNil(user, @"User info should not be nil after shutdown");
    XCTAssertNil(rumCustomKeys, @"RUM custom keys should be nil after shutdown");
    
    [preset appendGlobalContext:@{@"after_shutdown": @"value"}];
    NSDictionary *afterShutdownTags = preset.rumDynamicTags;
    XCTAssertNotNil(afterShutdownTags, @"Operation after shutdown should not crash");
}
- (void)testSDKShutDown{
    NSInteger startThreadCount = 5;
    NSInteger shutdownThreadCount = 5;
    NSInteger operationCountPerThread = 100;
    XCTestExpectation *expectation = [self expectationWithDescription:@"Concurrent read/write completed"];
    expectation.expectedFulfillmentCount = startThreadCount + shutdownThreadCount;
    
    for (NSInteger i = 0; i < startThreadCount; i++) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            for (NSInteger j = 0; j < operationCountPerThread; j++) {
                [self startProperty];
            }
            [expectation fulfill];
        });
    }
    
    for (NSInteger i = 0; i < shutdownThreadCount; i++) {
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            for (NSInteger j = 0; j < operationCountPerThread; j++) {
                [[FTPresetProperty sharedInstance] shutDown];
            }
            [expectation fulfill];
        });
    }
    [self waitForExpectationsWithTimeout:30 handler:^(NSError * _Nullable error) {
        if (error) {
            XCTFail(@"Concurrent read/write timeout: %@", error.localizedDescription);
        }
    }];
    
}
- (void)startProperty{
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    [preset startWithVersion:@"1.0.0"
                  sdkVersion:@"2.0.0"
                         env:@"test"
                     service:@"test_service"
               globalContext:@{@"test_key": @"test_value"}
                     pkgInfo:@{@"pkg_name": @"test_pkg"}];
    [preset appendGlobalContext:@{@"shutdown_key": @"shutdown_value"}];
    [preset setRUMAppID:@"111" sampleRate:100 sessionOnErrorSampleRate:100 rumGlobalContext:@{@"a":@"b"}];
    [preset setLogGlobalContext:@{@"c":@"d"}];
    [preset updateUser:@"test_user" name:@"test_name" email:@"test@test.com" extra:@{@"extra": @"value"}];
}
- (void)addRumData{
    [FTModelHelper startView];
    [FTModelHelper addActionWithContext:nil];
}
- (void)testCustomKeysIncludeBaseContextAndUserExtra {
    FTPresetProperty *preset = [FTPresetProperty new];
    [preset startWithVersion:@"1" sdkVersion:@"1" env:@"test" service:@"test"
              globalContext:@{@"base_custom": @"base"} pkgInfo:nil];
    [preset updateUser:@"custom-key-user" name:@"name" email:nil extra:@{@"user_custom": @"extra"}];
    [preset setRUMAppID:@"app" sampleRate:100 sessionOnErrorSampleRate:0
      rumGlobalContext:@{@"rum_custom": @"rum"}];
    [preset appendGlobalContext:@{@"base_dynamic": @1}];
    [preset appendRUMGlobalContext:@{@"rum_dynamic": @2}];
    NSString *json = preset.rumTags[FT_RUM_CUSTOM_KEYS];
    NSArray *keys = json ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil] : @[];
    NSSet *expected = [NSSet setWithArray:@[@"base_custom", @"base_dynamic", @"rum_custom", @"rum_dynamic", @"user_custom"]];
    XCTAssertEqualObjects([NSSet setWithArray:keys], expected);
    [preset clearUser];
    [preset shutDown];
}
- (void)testRUMMergeUpdatesProvenanceOnlyForOverwrittenValues {
    NSMutableDictionary *values = [@{@"kept": @1, @"to_system": @2, @"to_custom": @3, @"replace": @4} mutableCopy];
    NSMutableSet *keys = [NSMutableSet setWithArray:@[@"kept", @"to_system", @"replace"]];
    NSDictionary *incoming = @{@"to_system": @20, @"to_custom": @30, @"replace": @40,
        @"added": @50, @"null": NSNull.null, FT_RUM_CUSTOM_KEYS: @"stale"};
    NSSet *incomingKeys = [NSSet setWithArray:@[@"to_custom", @"replace", @"added", @"null", @"missing", FT_RUM_CUSTOM_KEYS]];
    FTRUMMergeProperties(values, keys, incoming, incomingKeys);
    XCTAssertEqualObjects(values, (@{@"kept": @1, @"to_system": @20, @"to_custom": @30, @"replace": @40,
        @"added": @50, @"null": NSNull.null, FT_RUM_CUSTOM_KEYS: @"stale"}));
    NSSet *expectedKeys = [NSSet setWithArray:@[@"kept", @"to_custom", @"replace", @"added", @"null"]];
    XCTAssertEqualObjects(keys, expectedKeys);
    FTRUMEncodeCustomKeys(values, @{}, keys, nil);
    NSSet *encodedKeys = [NSSet setWithArray:@[@"kept", @"to_custom", @"replace", @"added"]];
    XCTAssertEqualObjects(FTRUMDecodeCustomKeys(values[FT_RUM_CUSTOM_KEYS]), encodedKeys);
}
- (void)testRUMMergeEmptyInputsAndSystemOnlyOverwrites {
    for (id input in @[@{}, NSNull.null, @[]]) {
        NSMutableDictionary *values = [@{@"kept": @1} mutableCopy];
        NSMutableSet *keys = [NSMutableSet setWithObject:@"kept"];
        FTRUMMergeProperties(values, keys, input == NSNull.null ? nil : input, [NSSet setWithObject:@"missing"]);
        XCTAssertEqualObjects(values, (@{@"kept": @1}));
        XCTAssertEqualObjects(keys, [NSSet setWithObject:@"kept"]);
    }
    for (id sourceKeys in @[[NSSet set], NSNull.null]) {
        NSMutableDictionary *values = [@{@"kept": @1, @"overwritten": @2} mutableCopy];
        NSMutableSet *keys = [NSMutableSet setWithArray:@[@"kept", @"overwritten"]];
        FTRUMMergeProperties(values, keys, @{@"overwritten": @20, @"system": @30},
            sourceKeys == NSNull.null ? nil : sourceKeys);
        XCTAssertEqualObjects(values, (@{@"kept": @1, @"overwritten": @20, @"system": @30}));
        XCTAssertEqualObjects(keys, [NSSet setWithObject:@"kept"]);
    }
    NSMutableDictionary *systemValues = [NSMutableDictionary dictionary];
    NSMutableSet *systemKeys = [NSMutableSet set];
    FTRUMMergeProperties(systemValues, systemKeys, @{@"system": @1}, nil);
    XCTAssertEqualObjects(systemValues, (@{@"system": @1}));
    XCTAssertEqualObjects(systemKeys, [NSSet set]);
}
- (void)testRUMWriteDataUsesExplicitKeysAndDecodesOnlyMissingLegacyKeys {
    NSDictionary *tags = @{@"tag": @1, @"legacy_tag": @2,
        FT_RUM_CUSTOM_KEYS: @"[\"legacy_tag\",\"legacy_field\"]"};
    NSDictionary *fields = @{@"field": @3, @"legacy_field": @4};
    for (NSUInteger mask = 0; mask < 4; mask++) {
        NSSet *tagKeys = mask & 1 ? [NSSet setWithObject:@"tag"] : nil;
        NSSet *fieldKeys = mask & 2 ? [NSSet setWithObject:@"field"] : nil;
        FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_VIEW tags:tags fields:fields
            context:nil customTagKeys:tagKeys customFieldKeys:fieldKeys time:123];
        XCTAssertEqualObjects(data.customTagKeys, tagKeys ?: [NSSet setWithObject:@"legacy_tag"]);
        XCTAssertEqualObjects(data.customFieldKeys, fieldKeys ?: [NSSet setWithObject:@"legacy_field"]);
        XCTAssertEqualObjects(data.tags, tags);
        XCTAssertEqualObjects(data.fields, fields);
        XCTAssertEqual(data.time, 123);
    }
    FTRUMWriteData *explicitEmpty = [[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_VIEW tags:tags fields:fields
        context:nil customTagKeys:[NSSet set] customFieldKeys:[NSSet set] time:123];
    XCTAssertEqualObjects(explicitEmpty.customTagKeys, [NSSet set]);
    XCTAssertEqualObjects(explicitEmpty.customFieldKeys, [NSSet set]);
    XCTAssertNil(FTTestRUMTags(explicitEmpty)[FT_RUM_CUSTOM_KEYS]);
}
- (void)testRUMWriteDataFreezesMutableExplicitKeySets {
    NSMutableSet *tagKeys = [NSMutableSet setWithObject:@"tag"];
    NSMutableSet *fieldKeys = [NSMutableSet setWithObject:@"field"];
    FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:FT_RUM_SOURCE_ACTION
        tags:@{@"tag": @1, FT_RUM_CUSTOM_KEYS: @"[\"ignored_legacy\"]"} fields:@{@"field": @2}
        context:nil customTagKeys:tagKeys customFieldKeys:fieldKeys time:123];
    [tagKeys removeAllObjects];
    [fieldKeys addObject:@"late_field"];
    XCTAssertEqualObjects(data.customTagKeys, [NSSet setWithObject:@"tag"]);
    XCTAssertEqualObjects(data.customFieldKeys, [NSSet setWithObject:@"field"]);
    NSMutableDictionary *tags = [data.tags mutableCopy];
    FTRUMEncodeCustomKeys(tags, data.fields, data.customTagKeys, data.customFieldKeys);
    XCTAssertEqualObjects(FTRUMDecodeCustomKeys(tags[FT_RUM_CUSTOM_KEYS]), ([NSSet setWithArray:@[@"tag", @"field"]]));
}
- (void)testRUMSnapshotValidatesInputOnceAndPreservesDerivedOwnership {
    NSSet *inputKeys = [NSSet setWithArray:@[@"custom", @"missing", @"", @7, FT_RUM_CUSTOM_KEYS]];
    FTRUMPropertySnapshot *snapshot = [[FTRUMPropertySnapshot alloc] initWithTags:
        @{@"custom": @1, FT_RUM_CUSTOM_KEYS: @"legacy metadata"} customKeys:inputKeys];
    XCTAssertEqualObjects(snapshot.tags, (@{@"custom": @1}));
    XCTAssertEqualObjects(snapshot.customKeys, [NSSet setWithObject:@"custom"]);
    FTRUMPropertySnapshot *visitor = [snapshot snapshotBySettingSystemValue:@"request-visitor" forKey:FT_VISITOR_ID];
    XCTAssertEqualObjects(visitor.tags, (@{@"custom": @1, FT_VISITOR_ID: @"request-visitor"}));
    XCTAssertEqualObjects(visitor.customKeys, [NSSet setWithObject:@"custom"]);
    FTRUMPropertySnapshot *removed = [visitor snapshotBySettingSystemValue:nil forKey:@"custom"];
    XCTAssertEqualObjects(removed.tags, (@{FT_VISITOR_ID: @"request-visitor"}));
    XCTAssertEqualObjects(removed.customKeys, [NSSet set]);
    XCTAssertEqualObjects(visitor.tags[@"custom"], @1);
    FTRUMPropertySnapshot *legacy = [FTRUMPropertySnapshot snapshotWithLegacyTags:
        @{@"custom": @1, FT_RUM_CUSTOM_KEYS: @"[\"custom\",\"missing\",\"\",7]"}];
    XCTAssertEqualObjects(legacy.tags, snapshot.tags);
    XCTAssertEqualObjects(legacy.customKeys, snapshot.customKeys);
}
- (void)testUnsampledFatalContextPersistsOnlyIncidentFacts {
    FTFatalErrorContextModel *model = [[FTFatalErrorContextModel alloc] initWithAppState:@"run"
        lastSessionState:nil lastViewContext:@{@"view_id":@"A"}
        dynamicContext:@{FT_VISITOR_ID:@"visitor"} globalAttributes:@{@"custom":@1}
        errorMonitorInfo:@{@"memory":@3}];
    model.metricTags = @{@"app_id":@"app"};
    model.metricFreezeThresholdNs = 250000000;
    NSDictionary *expected = @{@"appState":@"run", @"metricTags":@{@"app_id":@"app"},
                               @"metricFreezeThresholdNs":@250000000};
    XCTAssertEqualObjects(model.toDictionary, expected);
    FTFatalErrorContextModel *restored = [[FTFatalErrorContextModel alloc] initWithDict:expected];
    XCTAssertNil(restored.lastSessionState);
    XCTAssertEqualObjects(restored.toDictionary, expected);
}
- (void)testFatalContextReusesManagedVisitorUntilPresetOrVisitorChanges {
    FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    [context setLastSessionState:[[FTRUMContext alloc] initWithSampleRate:100 sessionOnErrorSampleRate:0 appId:@"app"].sessionState];
    FTRUMPropertySnapshot *preset = [[FTRUMPropertySnapshot alloc] initWithTags:@{@"custom": @1}
        customKeys:[NSSet setWithObject:@"custom"]];
    NSMutableString *visitor = [@"event-visitor" mutableCopy];
    [context setDynamicPropertySnapshot:preset visitorIDSnapshot:visitor];
    [visitor setString:@"later-visitor"];
    FTFatalErrorContextModel *first = [context currentContextModel];
    XCTAssertEqualObjects(first.dynamicContext[FT_VISITOR_ID], @"event-visitor");
    XCTAssertEqualObjects(first.dynamicContext[@"custom"], @1);
    XCTAssertEqualObjects(first.dynamicPropertySnapshot.customKeys, [NSSet setWithObject:@"custom"]);
    XCTAssertNil(preset.tags[FT_VISITOR_ID]);
    [context setDynamicPropertySnapshot:preset visitorIDSnapshot:@"event-visitor"];
    XCTAssertTrue(first.dynamicPropertySnapshot == [context currentContextModel].dynamicPropertySnapshot);
    [context setDynamicPropertySnapshot:preset visitorIDSnapshot:@"reset-visitor"];
    FTFatalErrorContextModel *reset = [context currentContextModel];
    XCTAssertEqualObjects(reset.dynamicContext[FT_VISITOR_ID], @"reset-visitor");
    FTFatalErrorContextModel *restored = [[FTFatalErrorContextModel alloc] initWithDict:[first toDictionary]];
    XCTAssertEqualObjects(restored.dynamicContext[FT_VISITOR_ID], @"event-visitor");
    FTRUMPropertySnapshot *changed = [[FTRUMPropertySnapshot alloc] initWithTags:@{@"custom": @2}
        customKeys:[NSSet setWithObject:@"custom"]];
    [context setDynamicPropertySnapshot:changed visitorIDSnapshot:@"reset-visitor"];
    XCTAssertEqualObjects([context currentContextModel].dynamicContext[@"custom"], @2);
    [context setDynamicPropertySnapshot:changed visitorIDSnapshot:nil];
    XCTAssertNil([context currentContextModel].dynamicContext[FT_VISITOR_ID]);
}
- (void)testFatalContextReusesSnapshotsAndRoundTripsHistoricalProvenance {
    FTRUMPropertySnapshot *global = [[FTRUMPropertySnapshot alloc] initWithTags:@{@"base": @1}
        customKeys:[NSSet setWithObject:@"base"]];
    FTRUMPropertySnapshot *dynamic = [[FTRUMPropertySnapshot alloc] initWithTags:@{@"dynamic": @2}
        customKeys:[NSSet setWithObject:@"dynamic"]];
    FTFatalErrorContextModel *model = [[FTFatalErrorContextModel alloc] initWithAppState:@"run"
        lastSessionState:[[FTRUMContext alloc] initWithSampleRate:100 sessionOnErrorSampleRate:0 appId:@"app"].sessionState
        lastViewContext:nil dynamicPropertySnapshot:dynamic globalPropertySnapshot:global
        errorMonitorInfo:@{@"memory": @3}];
    XCTAssertTrue(model.globalPropertySnapshot == global);
    XCTAssertTrue(model.dynamicPropertySnapshot == dynamic);
    XCTAssertTrue(model.globalAttributes == global.tags);
    XCTAssertTrue(model.dynamicContext == dynamic.tags);
    NSDictionary *encoded = [model toDictionary];
    XCTAssertEqualObjects(encoded[@"globalAttributes"], @{@"base": @1});
    XCTAssertEqualObjects(encoded[@"dynamicContext"], @{@"dynamic": @2});
    XCTAssertEqualObjects(encoded[@"globalCustomKeys"], @[@"base"]);
    XCTAssertEqualObjects(encoded[@"dynamicCustomKeys"], @[@"dynamic"]);
    FTFatalErrorContextModel *restored = [[FTFatalErrorContextModel alloc] initWithDict:encoded];
    XCTAssertEqualObjects([restored toDictionary], encoded);
    XCTAssertEqualObjects(restored.globalPropertySnapshot.customKeys, global.customKeys);
    XCTAssertEqualObjects(restored.dynamicPropertySnapshot.customKeys, dynamic.customKeys);
    FTFatalErrorContext *context = [[FTFatalErrorContext alloc] initWithErrorInfoProvider:nil];
    [context setDynamicPropertySnapshot:dynamic];
    FTFatalErrorContextModel *live = [context currentContextModel];
    XCTAssertTrue(live.dynamicPropertySnapshot == dynamic);
    XCTAssertEqualObjects(live.dynamicContext, @{@"dynamic": @2});
}
- (void)testRUMPropertySnapshotCacheAndUserExtraInvalidation {
    FTPresetProperty *preset = [FTPresetProperty new];
    [preset clearUser];
    [preset startWithVersion:@"1" sdkVersion:@"1" env:@"test" service:@"test"
              globalContext:@{@"base": @1, @"os": @"base-user-value"} pkgInfo:nil];
    [preset updateUser:@"before-rum" name:nil email:nil extra:@{@"old_extra": @1}];
    [preset setRUMAppID:@"app" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:@{@"rum": @2}];
    FTRUMPropertySnapshot *first = [preset rumPropertySnapshot];
    XCTAssertTrue(first == [preset rumPropertySnapshot]);
    NSSet *firstKeys = [NSSet setWithArray:@[@"base", @"rum", @"old_extra"]];
    XCTAssertEqualObjects(first.customKeys, firstKeys);
    XCTAssertEqualObjects(first.tags[@"old_extra"], @1);
    [preset appendGlobalContext:@{@"new_global": @3}];
    FTRUMPropertySnapshot *second = [preset rumPropertySnapshot];
    XCTAssertFalse(first == second);
    XCTAssertTrue(second == [preset rumPropertySnapshot]);
    XCTAssertNil(first.tags[@"new_global"]);
    XCTAssertFalse([first.customKeys containsObject:@"new_global"]);
    XCTAssertEqualObjects(second.tags[@"new_global"], @3);
    [preset updateUser:@"new-user" name:nil email:nil extra:@{@"new_extra": @4}];
    FTRUMPropertySnapshot *third = [preset rumPropertySnapshot];
    NSSet *thirdKeys = [NSSet setWithArray:@[@"base", @"rum", @"new_global", @"new_extra"]];
    XCTAssertEqualObjects(third.customKeys, thirdKeys);
    XCTAssertNil(third.tags[@"old_extra"]);
    [preset clearUser];
    NSSet *unboundKeys = [NSSet setWithArray:@[@"base", @"rum", @"new_global"]];
    XCTAssertEqualObjects([preset rumPropertySnapshot].customKeys, unboundKeys);
    [preset connectivityChanged:YES typeDescription:@"wifi"];
    FTRUMPropertySnapshot *network = [preset rumPropertySnapshot];
    XCTAssertEqualObjects(network.tags[FT_NETWORK_TYPE], @"wifi");
    XCTAssertEqualObjects(network.customKeys, unboundKeys);
    XCTAssertTrue(network == [preset rumPropertySnapshot]);
    [preset shutDown];
    XCTAssertEqual([preset rumPropertySnapshot].tags.count, 0);
}
- (void)testRUMUserExtraKeysFollowModifierAndNilKeepsOriginalValue {
    FTPresetProperty *preset = [FTPresetProperty new];
    [preset clearUser];
    [preset setDataModifier:^id(NSString *key, id value) {
        if ([key isEqualToString:@"removed_extra"]) return nil;
        return value;
    } lineDataModifier:nil];
    [preset setRUMAppID:@"app" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:nil];
    [preset updateUser:@"user" name:@"standard-name" email:nil extra:@{@"kept_extra": @1, @"removed_extra": @2}];
    NSSet *expected = [NSSet setWithArray:@[@"kept_extra", @"removed_extra"]];
    XCTAssertEqualObjects([preset rumPropertySnapshot].customKeys, expected);
    XCTAssertEqualObjects([preset rumPropertySnapshot].tags[@"removed_extra"], @2);
    XCTAssertEqualObjects([preset rumPropertySnapshot].tags[FT_USER_NAME], @"standard-name");
    [preset clearUser];
    [preset shutDown];
}
- (void)testRUMPropertySnapshotOwnsNestedValuesAndPreservesNumberTypes {
    NSMutableString *name = [NSMutableString stringWithString:@"before"];
    NSMutableDictionary *nested = [@{@"name": name, @"fraction": @1.25} mutableCopy];
    NSMutableArray *array = [NSMutableArray arrayWithObject:nested];
    FTRUMPropertySnapshot *snapshot = [[FTRUMPropertySnapshot alloc] initWithTags:@{@"nested": array}
        customKeys:[NSSet setWithObject:@"nested"]];
    [name appendString:@"-after"];
    nested[@"fraction"] = @99;
    [array removeAllObjects];
    XCTAssertEqualObjects(snapshot.tags[@"nested"][0][@"name"], @"before");
    XCTAssertEqualObjects(snapshot.tags[@"nested"][0][@"fraction"], @1.25);
    XCTAssertTrue([snapshot.tags[@"nested"][0][@"fraction"] isKindOfClass:NSNumber.class]);
    FTRUMPropertySnapshot *visitor = [snapshot snapshotBySettingSystemValue:@"visitor" forKey:@"visitor_id"];
    XCTAssertEqualObjects(visitor.customKeys, snapshot.customKeys);
    XCTAssertTrue(visitor.tags[@"nested"] == snapshot.tags[@"nested"]);
    XCTAssertTrue(visitor == [visitor snapshotBySettingSystemValue:@"visitor" forKey:@"visitor_id"]);
}
- (void)testRUMSlowUserModifierCannotPublishAnOlderUserSnapshot {
    FTPresetProperty *preset = [FTPresetProperty new];
    [preset clearUser];
    [preset setRUMAppID:@"app" sampleRate:100 sessionOnErrorSampleRate:0 rumGlobalContext:nil];
    dispatch_semaphore_t entered = dispatch_semaphore_create(0);
    dispatch_semaphore_t release = dispatch_semaphore_create(0);
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [preset setDataModifier:^id(NSString *key, id value) {
        if ([key isEqual:@"slow_extra"]) {
            dispatch_semaphore_signal(entered);
            dispatch_semaphore_wait(release, DISPATCH_TIME_FOREVER);
        }
        return value;
    } lineDataModifier:nil];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        [preset updateUser:@"old-user" name:nil email:nil extra:@{@"slow_extra": @1}];
        dispatch_semaphore_signal(done);
    });
    XCTAssertEqual(dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)), 0L);
    [preset updateUser:@"new-user" name:nil email:nil extra:@{@"new_extra": @2}];
    dispatch_semaphore_signal(release);
    XCTAssertEqual(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC)), 0L);
    FTRUMPropertySnapshot *snapshot = [preset rumPropertySnapshot];
    XCTAssertEqualObjects(snapshot.tags[FT_USER_ID], @"new-user");
    XCTAssertEqualObjects(snapshot.customKeys, [NSSet setWithObject:@"new_extra"]);
    XCTAssertEqualObjects(snapshot.tags[@"new_extra"], @2);
    XCTAssertNil(snapshot.tags[@"slow_extra"]);
    [preset clearUser];
    [preset shutDown];
}
- (void)testRUMSnapshotReevaluatesSystemOwnershipWithoutLosingSourceKeys {
    FTPresetProperty *preset = [FTPresetProperty new];
    [preset clearUser];
    [preset setRUMAppID:@"app" sampleRate:100 sessionOnErrorSampleRate:0
        rumGlobalContext:@{FT_NETWORK_TYPE: @"caller-network"}];
    [preset connectivityChanged:YES typeDescription:@"wifi"];
    FTRUMPropertySnapshot *system = [preset rumPropertySnapshot];
    XCTAssertEqualObjects(system.tags[FT_NETWORK_TYPE], @"wifi");
    XCTAssertFalse([system.customKeys containsObject:FT_NETWORK_TYPE]);
    [preset connectivityChanged:NO typeDescription:nil];
    FTRUMPropertySnapshot *custom = [preset rumPropertySnapshot];
    XCTAssertEqualObjects(custom.tags[FT_NETWORK_TYPE], @"caller-network");
    XCTAssertEqualObjects(custom.customKeys, [NSSet setWithObject:FT_NETWORK_TYPE]);
    XCTAssertEqualObjects(system.tags[FT_NETWORK_TYPE], @"wifi");
    [preset shutDown];
}
@end
