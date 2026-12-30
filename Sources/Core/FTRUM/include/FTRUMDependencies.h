//
//  FTRUMDependencies.h
//  FTMobileSDK
//
//  Created by hulilei on 2024/5/10.
//  Copyright 2024 Shanghai Guance Information Technology Co., Ltd.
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

#import <Foundation/Foundation.h>
#import "FTRUMDataWriteProtocol.h"
#import "FTInternalConstants.h"
#import "FTRUMMonitor.h"
#import "FTFatalErrorContext.h"
#import "FTErrorDataProtocol.h"
#import "FTIssueDataProvider.h"
#import "FTRUMAppStateHistory.h"

NS_ASSUME_NONNULL_BEGIN

@class FTIssueFieldEnricher;
@protocol FTRUMNetworkSettledResourcePredicate;
@protocol FTRUMNextViewActionPredicate;

@interface FTRUMDependencies : NSObject
/// Installed once during RUM initialization. Only enabled producers receive a sink.
@property (nonatomic, copy, nullable) void (^launchMetric)(NSString *type, NSNumber *duration, int64_t time);
@property (nonatomic, copy, nullable) void (^viewMetric)(NSDictionary *fields, int64_t time, NSDictionary *tags);
/// Synchronous on the detector or recovery queue. Uses the producer start and effective duration.
@property (nonatomic, copy, nullable) void (^onLongTaskInterval)(FTFatalErrorContextModel *context, int64_t startTimeNs, int64_t durationNs);
@property (nonatomic, assign) BOOL collectANRIssues;
@property (nonatomic, assign) float sampleRate;
@property (nonatomic, assign) float sessionOnErrorSampleRate;
@property (nonatomic, assign) BOOL enableResourceHostIP;
@property (nonatomic, assign) BOOL enableTraceUserAction;
@property (nonatomic, copy) NSString *appId;
@property (nonatomic, weak, nullable) id<FTRUMDataWriteProtocol> writer;
@property (nonatomic, strong) id<FTErrorMonitorInfoWrapper> errorMonitorInfoWrapper;
@property (nonatomic, strong) FTRUMMonitor *monitor;
@property (nonatomic, strong, nullable) FTFatalErrorContext *fatalErrorContext;
@property (nonatomic, copy, nullable) FTIssueDataProvider issueDataProvider;
@property (nonatomic, strong, nullable, readonly) FTIssueFieldEnricher *issueFieldEnricher;
@property (atomic, strong) NSDictionary *linkRUMSessionContext;
@property (atomic, strong, nullable) NSDictionary *lastViewUserCustomDatas;
@property (nonatomic, strong, nullable) FTRUMAppStateHistory *appStateHistory;
/// Internal per-View rule injection; not a public SDK configuration option.
@property (nonatomic, strong, nullable) id<FTRUMNetworkSettledResourcePredicate> networkSettledResourcePredicate;
/// Internal INV rule injection; default is click within an inclusive three seconds.
@property (nonatomic, strong, nullable) id<FTRUMNextViewActionPredicate> nextViewActionPredicate;

//The following properties need to be readwrite in rumQueue
@property (nonatomic, strong, nullable) NSNumber *sessionHasReplay;
/// Only external recorders signal activity for an individual View.
@property (nonatomic, copy, nullable) NSString *externalReplayViewID;
- (nullable NSNumber *)hasReplayForViewID:(nullable NSString *)viewID;
@property (nonatomic, assign) BOOL sampledForErrorReplay;
@property (nonatomic, strong, nullable) NSDictionary *sessionReplaySampledFields;
@property (nonatomic, strong) NSDictionary *sessionReplayStats;

/// Creates a live native event and captures the current Visitor at this write boundary.
/// Resource, Browser and historical data use FTRUMWriteData's explicit initializer instead.
- (FTRUMWriteData *)newNativeWriteDataWithSource:(NSString *)source
                                          tags:(nullable NSDictionary *)tags
                                        fields:(nullable NSDictionary *)fields
                                       context:(FTRUMPropertySnapshot *)context
                                 customTagKeys:(NSSet<NSString *> *)tagKeys
                               customFieldKeys:(NSSet<NSString *> *)fieldKeys
                                          time:(long long)time;

@end

NS_ASSUME_NONNULL_END
