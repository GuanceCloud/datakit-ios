//
//  FTDataFilterTest.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2026/5/14.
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
#import "FTDataFilter.h"
#import "FTDataFilterManager.h"
#import "FTDataFilterPullRequest.h"
#import "FTHTTPClient.h"
#import "FTNetworkInfoManager.h"
#import "FTDataUploadWorker.h"
#import "FTRequest.h"
#import "FTRecordModel.h"
#import "FTConstants.h"
#import "FTInternalConstants.h"
#import "FTTrackerEventDBTool.h"
#import "FTTrackerEventDBTool+Test.h"

typedef void(^FTDataFilterMockHTTPCompletion)(NSHTTPURLResponse * _Nullable response, NSData * _Nullable data, NSError * _Nullable error);

@interface FTDataFilterMockHTTPClient : FTHTTPClient
@property (nonatomic, strong) NSMutableArray<FTDataFilterMockHTTPCompletion> *completions;
- (void)completeRequestAtIndex:(NSUInteger)index responseObject:(id)responseObject;
- (void)completeRequestAtIndex:(NSUInteger)index rawString:(NSString *)rawString;
- (void)completeRequestAtIndex:(NSUInteger)index data:(NSData *)data;
- (void)completeRequestAtIndex:(NSUInteger)index statusCode:(NSInteger)statusCode responseObject:(id)responseObject;
- (void)completeRequestAtIndex:(NSUInteger)index statusCode:(NSInteger)statusCode data:(NSData *)data error:(NSError *)error;
@end

@implementation FTDataFilterMockHTTPClient

- (instancetype)init {
    self = [super init];
    if (self) {
        _completions = [NSMutableArray array];
    }
    return self;
}

- (void)sendRequest:(id<FTRequestProtocol>)request completion:(void (^)(NSHTTPURLResponse * _Nonnull, NSData * _Nullable, NSError * _Nullable))callback {
    if (callback) {
        [self.completions addObject:[callback copy]];
    }
}

- (void)completeRequestAtIndex:(NSUInteger)index responseObject:(id)responseObject {
    NSData *data = [NSJSONSerialization dataWithJSONObject:responseObject options:0 error:nil];
    [self completeRequestAtIndex:index data:data];
}

- (void)completeRequestAtIndex:(NSUInteger)index rawString:(NSString *)rawString {
    [self completeRequestAtIndex:index data:[rawString dataUsingEncoding:NSUTF8StringEncoding]];
}

- (void)completeRequestAtIndex:(NSUInteger)index data:(NSData *)data {
    [self completeRequestAtIndex:index statusCode:200 data:data error:nil];
}

- (void)completeRequestAtIndex:(NSUInteger)index statusCode:(NSInteger)statusCode responseObject:(id)responseObject {
    NSData *data = [NSJSONSerialization dataWithJSONObject:responseObject options:0 error:nil];
    [self completeRequestAtIndex:index statusCode:statusCode data:data error:nil];
}

- (void)completeRequestAtIndex:(NSUInteger)index statusCode:(NSInteger)statusCode data:(NSData *)data error:(NSError *)error {
    if (index >= self.completions.count) {
        return;
    }
    NSURL *url = [NSURL URLWithString:@"http://example.com/v1/datakit/pull"];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:statusCode HTTPVersion:nil headerFields:nil];
    self.completions[index](response, data, error);
}

@end

@interface FTTrackerEventDBTool (DataFilterMigrationTest)
- (void)createEventTable;
@end

@interface FTDataFilterTest : XCTestCase
@end

@implementation FTDataFilterTest

- (void)setUp {
    [super setUp];
    [[FTDataFilterManager sharedInstance] shutDown];
    [[FTDataFilterManager sharedInstance] setValue:[[FTHTTPClient alloc] init] forKey:@"httpClient"];
    [[FTNetworkInfoManager sharedInstance] clearUploadInfo];
}

- (void)tearDown {
    [[FTDataFilterManager sharedInstance] shutDown];
    [[FTDataFilterManager sharedInstance] setValue:[[FTHTTPClient alloc] init] forKey:@"httpClient"];
    [[FTNetworkInfoManager sharedInstance] clearUploadInfo];
    [super tearDown];
}

- (FTDataFilterManager *)dataFilterManagerWithMockClient:(FTDataFilterMockHTTPClient *)client {
    FTDataFilterManager *manager = [FTDataFilterManager sharedInstance];
    [manager setValue:client forKey:@"httpClient"];
    return manager;
}

- (void)configureDatakitURL:(NSString *)url {
    [FTNetworkInfoManager sharedInstance].setUploadURL(url, nil, nil);
    XCTAssertTrue([FTNetworkInfoManager sharedInstance].isNetworkConfigured);
}

- (void)configureDatawayURL:(NSString *)url token:(NSString *)token {
    [FTNetworkInfoManager sharedInstance].setUploadURL(nil, url, token);
    XCTAssertTrue([FTNetworkInfoManager sharedInstance].isNetworkConfigured);
}

- (BOOL)validateRemoteFiltersSchema:(NSDictionary *)response {
    id filters = response[@"filters"];
    if (![filters isKindOfClass:NSDictionary.class]) {
        return NO;
    }
    NSDictionary *filtersDictionary = filters;
    for (NSString *category in @[@"logging", @"rum", @"metric"]) {
        id rules = filtersDictionary[category];
        if (!rules) {
            continue;
        }
        if (![rules isKindOfClass:NSArray.class]) {
            return NO;
        }
        for (id rule in rules) {
            if (![rule isKindOfClass:NSString.class]) {
                return NO;
            }
        }
    }
    return YES;
}

#pragma mark - Remote Pull Schema

- (void)testRemoteDataFilterPullSchemaWithAccessServerURL {
    NSDictionary *environment = NSProcessInfo.processInfo.environment;
    NSString *datakitURLString = environment[@"ACCESS_SERVER_URL"];
    if (datakitURLString.length == 0) {
        XCTSkip(@"ACCESS_SERVER_URL is required for the real DataKit filter pull schema test.");
        return;
    }
    NSURL *datakitURL = [NSURL URLWithString:datakitURLString];
    if (datakitURL.scheme.length == 0 || datakitURL.host.length == 0) {
        XCTSkip(@"ACCESS_SERVER_URL must be a valid absolute DataKit URL.");
        return;
    }

    [self configureDatakitURL:datakitURLString];
    XCTestExpectation *expectation = [self expectationWithDescription:@"Pull real DataKit filter schema"];
    __block NSHTTPURLResponse *receivedResponse = nil;
    __block NSData *receivedData = nil;
    __block NSError *receivedError = nil;

    FTHTTPClient *httpClient = [[FTHTTPClient alloc] init];
    FTDataFilterPullRequest *request = [[FTDataFilterPullRequest alloc] init];
    [httpClient sendRequest:request completion:^(NSHTTPURLResponse * _Nonnull httpResponse, NSData * _Nullable data, NSError * _Nullable error) {
        receivedResponse = httpResponse;
        receivedData = data;
        receivedError = error;
        [expectation fulfill];
    }];

    [self waitForExpectations:@[expectation] timeout:35];
    XCTAssertNil(receivedError);
    if (receivedError) {
        return;
    }
    if (receivedResponse.statusCode == 403) {
        XCTSkip(@"ACCESS_SERVER_URL returned 403 for DataKit filter pull; this environment does not allow schema verification.");
        return;
    }
    XCTAssertEqual(receivedResponse.statusCode, 200);
    XCTAssertTrue(receivedData.length > 0);
    if (receivedResponse.statusCode != 200 || receivedData.length == 0) {
        return;
    }

    NSError *jsonError = nil;
    id responseObject = [NSJSONSerialization JSONObjectWithData:receivedData options:0 error:&jsonError];
    XCTAssertNil(jsonError);
    if (jsonError) {
        return;
    }
    XCTAssertTrue([responseObject isKindOfClass:NSDictionary.class]);
    if (![responseObject isKindOfClass:NSDictionary.class]) {
        return;
    }
    NSDictionary *responseDictionary = responseObject;
    BOOL hasValidFilterSchema = [self validateRemoteFiltersSchema:responseDictionary];
    XCTAssertTrue(hasValidFilterSchema);
    if (!hasValidFilterSchema) {
        return;
    }

    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    [client completeRequestAtIndex:0 data:receivedData];
    XCTAssertNotNil([manager valueForKey:@"remoteFilter"]);
}

#pragma mark - Rule Matching

- (void)testMetricAliasesAndValuePriority {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"MeTrIc": @[@"{ category = 'metric' and measurement = 'cpu' and source = 'cpu' and class = 'cpu' }"],
        @"metric": @[@"{ source = 'tag' and measurement in [42] and class = 'cpu' }"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"METRIC" source:@"cpu" tags:@{} fields:@{}]);
    NSDictionary *fields = @{@"measurement":@42, @"source":@1};
    XCTAssertTrue([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{@"source":@"tag"} fields:fields]);
    XCTAssertFalse([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{@"category":@"other"} fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{} fields:fields]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging" source:@"cpu" tags:@{} fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"rum" source:@"cpu" tags:@{} fields:@{}]);
}

- (void)testMetricNumericFiltersKeepFieldTypes {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"metric": @[@"{ usage in [80, 81.5] }", @"{ count = 2 }", @"{ usage match ['^9'] }"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{} fields:@{@"usage":@80}]);
    XCTAssertTrue([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{} fields:@{@"usage":@81.5}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{@"usage":@"80"} fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"metric" source:@"cpu" tags:@{@"count":@"2"} fields:@{@"usage":@90}]);
}

- (void)testRemoteMetricRulesAndServerFiltering {
    [self configureDatakitURL:@"https://example.invalid"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{@"METRIC":@[@"{ measurement = 'cpu' }"]}];
    NSDictionary *response = @{@"filters":@{@"Metric":@[@"{ usage in [80] }"]}};
    for (NSUInteger i = 0; i < 2; i++) {
        if (i) [manager updateRemoteFilterIfNeededWithForce:YES];
        [client completeRequestAtIndex:i responseObject:response];
        XCTAssertFalse(manager.shouldDisableServerFilter);
        XCTAssertTrue([manager isFilteredWithCategory:@"metric" source:@"cpu" uuid:@"a" tags:@{} fields:@{}]);
        XCTAssertTrue([manager isFilteredWithCategory:@"metric" source:@"memory" uuid:@"b" tags:@{} fields:@{@"usage":@80}]);
        XCTAssertFalse([manager isFilteredWithCategory:@"rum" source:@"cpu" uuid:@"c" tags:@{} fields:@{@"usage":@80}]);
        XCTAssertFalse([manager isFilteredWithCategory:@"logging" source:@"cpu" uuid:@"d" tags:@{} fields:@{@"usage":@80}]);
    }
    [manager updateRemoteFilterIfNeededWithForce:YES];
    [client completeRequestAtIndex:2 responseObject:@{@"filters":@{@"logging":@[], @"rum":@[]}}];
    XCTAssertFalse(manager.shouldDisableServerFilter);
    [manager updateRemoteFilterIfNeededWithForce:YES];
    [client completeRequestAtIndex:3 responseObject:@{@"filters":@{
        @"LOGGING":@[@"{ status = 'error' }"], @"rum":@[@"invalid"]
    }}];
    XCTAssertFalse(manager.shouldDisableServerFilter);
    [manager updateRemoteFilterIfNeededWithForce:YES];
    [client completeRequestAtIndex:4 responseObject:@{@"filters":@{
        @"RuM":@[@"{ source = 'view' }"], @"metric":@[@"invalid", @"{ measurement = 'memory' }"]
    }}];
    XCTAssertTrue(manager.shouldDisableServerFilter);
    XCTAssertTrue([manager isFilteredWithCategory:@"rum" source:@"view" uuid:@"e" tags:@{} fields:@{}]);

    // A cached point predating the rule must still reach the server, even with a stale marker.
    FTRecordModel *row = [FTRecordModel new];
    row.op = FT_DATA_TYPE_METRIC;
    row.data = @"memory usage=80i 1234";
    row.remoteFilterChecked = YES;
    FTRequest *request = [FTRequest createRequestWithEvents:@[row] type:FT_DATA_TYPE_METRIC];
    XCTAssertEqualObjects(request.absoluteURL.absoluteString, @"https://example.invalid/v1/write/metric?precision=n");
    XCTAssertEqualObjects([request.requestBody getRequestBodyWithEventArray:request.events packageId:@"pkg"
                                                   enableIntegerCompatible:NO], row.data);
}

#pragma mark Operators

- (void)testMatchesOnlineConfigInOperator_in {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `status` in [ 'ok' , 'info' , 'debug' ] )}"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"logging"
                                         source:@"df_rum_ios_log"
                                           tags:@{@"status": @"info"}
                                         fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{@"status": @"error"}
                                          fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"other"
                                            tags:@{@"status": @"info"}
                                          fields:@{}]);
}

- (void)testMatchesOnlineConfigInOperator_not_in {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `env` notin [ 'prod' , 'gray' ] )}"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"logging"
                                         source:@"df_rum_ios_log"
                                           tags:@{@"env": @"test"}
                                         fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{@"env": @"prod"}
                                          fields:@{}]);
}

- (void)testMatchesOnlineConfigInOperator_match {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `message` match [ '.*password.*' ] )}"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"logging"
                                         source:@"df_rum_ios_log"
                                           tags:@{}
                                         fields:@{@"message": @"user password leaked"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{}
                                          fields:@{@"message": @"upload completed"}]);
}

- (void)testMatchesOnlineConfigInOperator_not_match {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `message` notmatch [ '.*error.*' ] )}"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"logging"
                                         source:@"df_rum_ios_log"
                                           tags:@{}
                                         fields:@{@"message": @"password leaked"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{}
                                          fields:@{@"message": @"password error leaked"}]);
}

#pragma mark Categories

- (void)testMatchesOnlineConfigCategory_logging {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `status` in [ 'error' ] )}"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"logging"
                                         source:@"df_rum_ios_log"
                                           tags:@{@"status": @"error"}
                                         fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"other"
                                            tags:@{@"status": @"error"}
                                          fields:@{}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{@"status": @"info"}
                                          fields:@{}]);
}

- (void)testMatchesOnlineConfigCategory_rum {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"rum": @[@"{  `app_id` in [ 'appid_xxx' ]  and ( `source` in [ 'resource' ]  and  `resource_status` in [ '404' ] )}"]
    }];
    NSDictionary *matchedTags = @{@"app_id": @"appid_xxx"};
    XCTAssertTrue([filter isMatchedWithCategory:@"rum"
                                         source:@"resource"
                                           tags:matchedTags
                                         fields:@{@"resource_status": @"404"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"rum"
                                          source:@"error"
                                            tags:matchedTags
                                          fields:@{@"resource_status": @"404"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"rum"
                                          source:@"resource"
                                            tags:@{@"app_id": @"other_appid"}
                                          fields:@{@"resource_status": @"404"}]);
}

#pragma mark AND OR

- (void)testMatchesOnlineConfigLogic_and {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `status` in [ 'ok' , 'info' , 'debug' ]  and  `message` match [ 'timeout.*' ] )}"]
    }];
    XCTAssertTrue([filter isMatchedWithCategory:@"logging"
                                         source:@"df_rum_ios_log"
                                           tags:@{@"status": @"info"}
                                         fields:@{@"message": @"timeout while uploading"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{@"status": @"error"}
                                          fields:@{@"message": @"timeout while uploading"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"df_rum_ios_log"
                                            tags:@{@"status": @"info"}
                                          fields:@{@"message": @"upload completed"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"logging"
                                          source:@"other"
                                            tags:@{@"status": @"info"}
                                          fields:@{@"message": @"timeout while uploading"}]);
}

- (void)testMatchesOnlineConfigLogic_or {
    FTDataFilter *filter = [[FTDataFilter alloc] initWithFilters:@{
        @"rum": @[@"{  `app_id` in [ 'appid_xxx' ]  and ( `resource_status` in [ '404' ]  or  `resource_status` match [ '5..' ] )}"]
    }];
    NSDictionary *matchedTags = @{@"app_id": @"appid_xxx"};
    XCTAssertTrue([filter isMatchedWithCategory:@"rum"
                                         source:@"resource"
                                           tags:matchedTags
                                         fields:@{@"resource_status": @"404"}]);
    XCTAssertTrue([filter isMatchedWithCategory:@"rum"
                                         source:@"resource"
                                           tags:matchedTags
                                         fields:@{@"resource_status": @"500"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"rum"
                                          source:@"resource"
                                            tags:matchedTags
                                          fields:@{@"resource_status": @"200"}]);
    XCTAssertFalse([filter isMatchedWithCategory:@"rum"
                                          source:@"resource"
                                            tags:@{@"app_id": @"other_appid"}
                                          fields:@{@"resource_status": @"500"}]);
}

#pragma mark Remote Response

- (void)testAppliesRemoteResponseFilters {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual([[manager valueForKey:@"updateInterval"] intValue], 10);
    XCTAssertEqual(client.completions.count, 1u);

    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{
            @"logging": @[@"{  `source` in [ 'df_rum_ios_log' ]  and ( `status` in [ 'error' ] )}"],
            @"rum": @[@"{  `app_id` in [ 'appid_xxx' ]  and ( `source` in [ 'resource' ]  and  `resource_status` match [ '5..' ] )}"]
        }
    }];

    NSDictionary *matchedRumTags = @{@"app_id": @"appid_xxx"};
    XCTAssertTrue(manager.shouldDisableServerFilter);
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"df_rum_ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"error"}
                                           fields:@{}]);
    XCTAssertTrue([manager isFilteredWithCategory:@"rum"
                                           source:@"resource"
                                             uuid:@"uuid"
                                             tags:matchedRumTags
                                           fields:@{@"resource_status": @"500"}]);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"resource"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"error"}
                                            fields:@{}]);
    XCTAssertFalse([manager isFilteredWithCategory:@"rum"
                                            source:@"df_rum_ios_log"
                                              uuid:@"uuid"
                                              tags:matchedRumTags
                                            fields:@{@"resource_status": @"500"}]);
    XCTAssertFalse([manager isFilteredWithCategory:@"rum"
                                            source:@"resource"
                                              uuid:@"uuid"
                                              tags:@{@"app_id": @"other_appid"}
                                            fields:@{@"resource_status": @"500"}]);
}

- (void)testMatchesObservedOnlineRuleFormat {
    NSString *loggingRule = @"{  `source` in [ 'df_rum_ios_log' ]  and ( `status` in [ 'ok' ,  'info' ,  'debug' ]  and  `message` match [ '.*password.*' ]  and  `env` notin [ 'prod' ,  'gray' ]  and  `message` notmatch [ '.*error.*' ] )}";
    NSString *rumStatusGroupRule = @"{  `app_id` in [ 'appid_xxx' ]  and ( `source` in [ 'resource' ]  and  `resource_status_group` notmatch [ '2xx' ] )}";
    NSString *rumStatusRule = @"{  `app_id` in [ 'appid_xxx' ]  and ( `resource_status` in [ '404' ]  or  `resource_status` match [ '5..' ] )}";

    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);

    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{
            @"logging": @[loggingRule],
            @"rum": @[rumStatusGroupRule, rumStatusRule]
        },
        @"pull_interval": @10000000000
    }];
    XCTAssertEqual([[manager valueForKey:@"updateInterval"] intValue], 10);

    NSDictionary *matchedLoggingTags = @{@"status": @"info", @"env": @"test"};
    NSDictionary *matchedLoggingFields = @{@"message": @"user password leaked"};
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"df_rum_ios_log"
                                             uuid:@"uuid"
                                             tags:matchedLoggingTags
                                           fields:matchedLoggingFields]);

    NSDictionary *prodLoggingTags = @{@"status": @"info", @"env": @"prod"};
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"df_rum_ios_log"
                                              uuid:@"uuid"
                                              tags:prodLoggingTags
                                            fields:matchedLoggingFields]);

    NSDictionary *errorLoggingFields = @{@"message": @"password error leaked"};
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"df_rum_ios_log"
                                              uuid:@"uuid"
                                              tags:matchedLoggingTags
                                            fields:errorLoggingFields]);

    NSDictionary *matchedRumTags = @{@"app_id": @"appid_xxx"};
    NSDictionary *matchedRumStatusGroupFields = @{@"resource_status_group": @"4xx"};
    XCTAssertTrue([manager isFilteredWithCategory:@"rum"
                                           source:@"resource"
                                             uuid:@"uuid"
                                             tags:matchedRumTags
                                           fields:matchedRumStatusGroupFields]);

    NSDictionary *unmatchedRumStatusGroupFields = @{@"resource_status_group": @"2xx"};
    XCTAssertFalse([manager isFilteredWithCategory:@"rum"
                                            source:@"resource"
                                              uuid:@"uuid"
                                              tags:matchedRumTags
                                            fields:unmatchedRumStatusGroupFields]);

    NSDictionary *matchedRumStatusFields = @{@"resource_status": @"404"};
    XCTAssertTrue([manager isFilteredWithCategory:@"rum"
                                           source:@"resource"
                                             uuid:@"uuid"
                                             tags:matchedRumTags
                                           fields:matchedRumStatusFields]);

    NSDictionary *matchedRum5xxFields = @{@"resource_status": @"500"};
    XCTAssertTrue([manager isFilteredWithCategory:@"rum"
                                           source:@"resource"
                                             uuid:@"uuid"
                                             tags:matchedRumTags
                                           fields:matchedRum5xxFields]);

    NSDictionary *unmatchedRumFields = @{@"resource_status": @"200"};
    XCTAssertFalse([manager isFilteredWithCategory:@"rum"
                                            source:@"resource"
                                              uuid:@"uuid"
                                              tags:matchedRumTags
                                            fields:unmatchedRumFields]);
}

- (void)testRemotePullIntervalParsesNumberLikeAndroid {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual([[manager valueForKey:@"updateInterval"] intValue], 10);
    XCTAssertEqual(client.completions.count, 1u);

    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{@"logging": @[]},
        @"pull_interval": @10000000000
    }];
    XCTAssertEqual([[manager valueForKey:@"updateInterval"] intValue], 10);

    [manager updateRemoteFilterIfNeededWithForce:YES];
    XCTAssertEqual(client.completions.count, 2u);
    [client completeRequestAtIndex:1 responseObject:@{
        @"filters": @{@"logging": @[]},
        @"pull_interval": @60
    }];
    XCTAssertEqual([[manager valueForKey:@"updateInterval"] intValue], 60);
}

#pragma mark - Remote Refresh and Lifecycle Safety

- (void)testRemoteCallbackAfterShutdownDoesNotCommitState {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    
    [manager shutDown];
    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'old_remote' }"]}
    }];
    
    XCTAssertFalse(manager.shouldDisableServerFilter);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"old_remote"}
                                            fields:@{}]);
}

- (void)testRemoteCallbackFromPreviousGenerationDoesNotOverrideReinit {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    
    [manager enable:YES localFilters:@{@"logging": @[@"{ status = 'local_new' }"]}];
    XCTAssertEqual(client.completions.count, 2u);
    
    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'old_remote' }"]}
    }];
    XCTAssertFalse(manager.shouldDisableServerFilter);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"old_remote"}
                                            fields:@{}]);
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"local_new"}
                                           fields:@{}]);
    
    [client completeRequestAtIndex:1 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'new_remote' }"]}
    }];
    XCTAssertTrue(manager.shouldDisableServerFilter);
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"new_remote"}
                                           fields:@{}]);
}

- (void)testForceRefreshDiscardsPreviousDatakitEndpointResponse {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    
    [self configureDatakitURL:@"http://datakit-b.example"];
    [manager updateRemoteFilterIfNeededWithForce:YES];
    XCTAssertEqual(client.completions.count, 2u);
    
    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'old_endpoint' }"]}
    }];
    XCTAssertFalse(manager.shouldDisableServerFilter);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"old_endpoint"}
                                            fields:@{}]);
    
    [client completeRequestAtIndex:1 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'new_endpoint' }"]}
    }];
    XCTAssertTrue(manager.shouldDisableServerFilter);
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"new_endpoint"}
                                           fields:@{}]);
}

- (void)testForceRefreshDiscardsPreviousDatawayTokenResponse {
    [self configureDatawayURL:@"http://dataway.example" token:@"token-a"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    
    [self configureDatawayURL:@"http://dataway.example" token:@"token-b"];
    [manager updateRemoteFilterIfNeededWithForce:YES];
    XCTAssertEqual(client.completions.count, 2u);
    
    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'old_token' }"]}
    }];
    XCTAssertFalse(manager.shouldDisableServerFilter);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"old_token"}
                                            fields:@{}]);
    
    [client completeRequestAtIndex:1 responseObject:@{
        @"filters": @{@"logging": @[@"{ status = 'new_token' }"]}
    }];
    XCTAssertTrue(manager.shouldDisableServerFilter);
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"new_token"}
                                           fields:@{}]);
}

- (void)testInvalidRemoteResponseDoesNotDisableServerFilter {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    
    [client completeRequestAtIndex:0 rawString:@"not-json"];
    XCTAssertFalse(manager.shouldDisableServerFilter);
    
    [manager updateRemoteFilterIfNeededWithForce:YES];
    XCTAssertEqual(client.completions.count, 2u);
    [client completeRequestAtIndex:1 responseObject:@{@"filters": @"bad-schema"}];
    XCTAssertFalse(manager.shouldDisableServerFilter);
}

- (void)testRemoteErrorStatusDoesNotDisableServerFilter {
    NSArray<NSNumber *> *statusCodes = @[@403, @429, @500];
    for (NSNumber *statusCode in statusCodes) {
        [self configureDatakitURL:[NSString stringWithFormat:@"http://datakit-status-%@.example", statusCode]];
        FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
        FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
        [manager enable:YES localFilters:@{}];
        XCTAssertEqual(client.completions.count, 1u);

        [client completeRequestAtIndex:0 statusCode:statusCode.integerValue responseObject:@{
            @"filters": @{@"logging": @[@"{  status in [ 'error' ]  }"]}
        }];

        XCTAssertFalse(manager.shouldDisableServerFilter);
        BOOL remoteFilterChecked = YES;
        XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                                source:@"ios_log"
                                                  uuid:@"uuid"
                                                  tags:@{@"status": @"error"}
                                                fields:@{}
                                   remoteFilterChecked:&remoteFilterChecked]);
        XCTAssertFalse(remoteFilterChecked);
        [manager shutDown];
    }
}

- (void)testRemoteFilterIntervalCheckRunsOnUploadPollingNotFiltering {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    [client completeRequestAtIndex:0 responseObject:@{@"filters": @{@"logging": @[]}}];

    [manager setValue:@0 forKey:@"lastRequestTimeInterval"];
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"info"}
                                            fields:@{}]);
    XCTAssertEqual(client.completions.count, 1u);

    FTDataUploadWorker *worker = [[FTDataUploadWorker alloc] initWithSyncPageSize:10 syncSleepTime:0];
    [worker flushWithSleep:NO];
    dispatch_queue_t networkQueue = [worker valueForKey:@"networkQueue"];
    // Immediate submission first enqueues admission, which then enqueues polling.
    dispatch_sync(networkQueue, ^{});
    dispatch_sync(networkQueue, ^{});

    XCTAssertEqual(client.completions.count, 2u);
    [worker invalidateAndCancelPendingUploads];
}

- (void)testRemoteFilterCheckedFlagReflectsRemoteFilterAvailability {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);

    BOOL remoteFilterChecked = NO;
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"info"}
                                            fields:@{}
                               remoteFilterChecked:&remoteFilterChecked]);
    XCTAssertFalse(remoteFilterChecked);

    [client completeRequestAtIndex:0 responseObject:@{
        @"filters": @{@"logging": @[@"{  status in [ 'error' ]  }"]}
    }];
    XCTAssertTrue(manager.shouldDisableServerFilter);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"info"}
                                            fields:@{}
                               remoteFilterChecked:&remoteFilterChecked]);
    XCTAssertTrue(remoteFilterChecked);
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"error"}
                                           fields:@{}
                              remoteFilterChecked:&remoteFilterChecked]);
    XCTAssertTrue(remoteFilterChecked);
}

- (void)testDisableServerFilterRequiresAllEventsRemoteFilterChecked {
    [self configureDatakitURL:@"http://datakit-a.example"];
    FTDataFilterMockHTTPClient *client = [FTDataFilterMockHTTPClient new];
    FTDataFilterManager *manager = [self dataFilterManagerWithMockClient:client];
    [manager enable:YES localFilters:@{}];
    XCTAssertEqual(client.completions.count, 1u);
    [client completeRequestAtIndex:0 responseObject:@{@"filters": @{@"logging": @[@"{ status = 'error' }"]}}];
    XCTAssertTrue(manager.shouldDisableServerFilter);

    FTRecordModel *checkedModel = [[FTRecordModel alloc] initWithSource:@"ios_log" op:FT_DATA_TYPE_LOGGING tags:@{} fields:@{} tm:1];
    checkedModel.remoteFilterChecked = YES;
    FTRequest *checkedRequest = [FTRequest createRequestWithEvents:@[checkedModel] type:FT_DATA_TYPE_LOGGING];
    XCTAssertTrue([checkedRequest.absoluteURL.absoluteString containsString:@"disable_filter=true"]);

    FTRecordModel *uncheckedModel = [[FTRecordModel alloc] initWithSource:@"ios_log" op:FT_DATA_TYPE_LOGGING tags:@{} fields:@{} tm:2];
    uncheckedModel.remoteFilterChecked = NO;
    FTRequest *uncheckedRequest = [FTRequest createRequestWithEvents:@[uncheckedModel] type:FT_DATA_TYPE_LOGGING];
    XCTAssertFalse([uncheckedRequest.absoluteURL.absoluteString containsString:@"disable_filter=true"]);

    FTRequest *mixedRequest = [FTRequest createRequestWithEvents:@[checkedModel, uncheckedModel] type:FT_DATA_TYPE_LOGGING];
    XCTAssertFalse([mixedRequest.absoluteURL.absoluteString containsString:@"disable_filter=true"]);
}

- (void)testRemoteFilterCheckedFlagPersistsInDatabase {
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
    FTRecordModel *model = [[FTRecordModel alloc] initWithSource:@"ios_log" op:FT_DATA_TYPE_LOGGING tags:@{} fields:@{} tm:1];
    model.remoteFilterChecked = YES;

    XCTAssertTrue([[FTTrackerEventDBTool sharedManager] insertItem:model]);
    NSArray *records = [[FTTrackerEventDBTool sharedManager] getFirstRecords:1 withType:FT_DATA_TYPE_LOGGING];
    FTRecordModel *storedModel = records.firstObject;
    XCTAssertTrue(storedModel.remoteFilterChecked);
    [[FTTrackerEventDBTool sharedManager] deleteAllDatas];
}

- (void)testOldDatabaseWithoutRemoteFilterCheckedColumnMigratesWithDefaultFalse {
    FTTrackerEventDBTool *dbTool = [FTTrackerEventDBTool sharedManager];
    NSString *oldData = @"old-db-line";
    __block BOOL setupSuccess = NO;
    [dbTool.dbQueue inDatabase:^(ZY_FMDatabase *db) {
        [db executeUpdate:[NSString stringWithFormat:@"DROP TABLE IF EXISTS %@", FT_DB_TRACE_EVENT_TABLE_NAME]];
        setupSuccess = [db executeUpdate:[NSString stringWithFormat:@"CREATE TABLE %@ (_id INTEGER primary key AUTOINCREMENT, tm INTEGER, data TEXT, op TEXT)", FT_DB_TRACE_EVENT_TABLE_NAME]];
        setupSuccess = setupSuccess && [db executeUpdate:[NSString stringWithFormat:@"INSERT INTO %@ (tm, data, op) VALUES (?, ?, ?)", FT_DB_TRACE_EVENT_TABLE_NAME], @1, oldData, FT_DATA_TYPE_LOGGING];
    }];
    XCTAssertTrue(setupSuccess);

    [dbTool createEventTable];

    __block BOOL migrated = NO;
    [dbTool.dbQueue inDatabase:^(ZY_FMDatabase *db) {
        ZY_FMResultSet *set = [db executeQuery:[NSString stringWithFormat:@"PRAGMA table_info(%@)", FT_DB_TRACE_EVENT_TABLE_NAME]];
        while ([set next]) {
            if ([[set stringForColumn:@"name"] isEqualToString:@"remote_filter_checked"]) {
                migrated = YES;
                break;
            }
        }
        [set close];
    }];
    XCTAssertTrue(migrated);

    NSArray *records = [dbTool getFirstRecords:1 withType:FT_DATA_TYPE_LOGGING];
    XCTAssertEqual(records.count, 1u);
    FTRecordModel *storedModel = records.firstObject;
    XCTAssertEqualObjects(storedModel.data, oldData);
    XCTAssertFalse(storedModel.remoteFilterChecked);
    [dbTool deleteAllDatas];
}

- (void)testInvalidLocalFiltersDoNotCrash {
    FTDataFilterManager *manager = [FTDataFilterManager sharedInstance];
    id invalidFilters = @"bad-filters";
    XCTAssertNoThrow([manager enable:YES
                        localFilters:(NSDictionary<NSString *,NSArray<NSString *> *> *)invalidFilters]);
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"anything"}
                                            fields:@{}]);
}

- (void)testFilteringWhileEnableAndShutdownDoesNotCrash {
    FTDataFilterManager *manager = [FTDataFilterManager sharedInstance];
    NSDictionary *filters = @{@"logging": @[@"{ status = 'drop' }"]};
    dispatch_queue_t queue = dispatch_queue_create("com.ft.data-filter.concurrent-test", DISPATCH_QUEUE_CONCURRENT);
    dispatch_group_t group = dispatch_group_create();
    
    for (NSInteger index = 0; index < 100; index++) {
        dispatch_group_async(group, queue, ^{
            @autoreleasepool {
                [manager enable:YES localFilters:filters];
            }
        });
        dispatch_group_async(group, queue, ^{
            @autoreleasepool {
                [manager isFilteredWithCategory:@"logging"
                                         source:@"ios_log"
                                           uuid:@"uuid"
                                           tags:@{@"status": @"drop"}
                                         fields:@{}];
            }
        });
        dispatch_group_async(group, queue, ^{
            @autoreleasepool {
                [manager shutDown];
            }
        });
    }
    
    XCTAssertEqual(dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))), 0);
    [manager enable:YES localFilters:filters];
    XCTAssertTrue([manager isFilteredWithCategory:@"logging"
                                           source:@"ios_log"
                                             uuid:@"uuid"
                                             tags:@{@"status": @"drop"}
                                           fields:@{}]);
    [manager shutDown];
    XCTAssertFalse([manager isFilteredWithCategory:@"logging"
                                            source:@"ios_log"
                                              uuid:@"uuid"
                                              tags:@{@"status": @"drop"}
                                            fields:@{}]);
}

@end
