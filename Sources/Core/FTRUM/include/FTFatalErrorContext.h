//
//  FTFatalErrorContext.h
//
//  Created by hulilei on 2024/4/30.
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
#import "FTErrorDataProtocol.h"
#import "FTRUMPropertySnapshot.h"

NS_ASSUME_NONNULL_BEGIN
@class FTRUMSessionState;
@protocol FTErrorMonitorInfoProvider;
typedef void (^FTCrashContextChange)(NSDictionary *context);


@interface FTFatalErrorContextModel : NSObject<FTDictionaryConvertible>
@property (nonatomic, copy, nullable) NSDictionary *metricTags;
/// Zero disables long task counting for this incident.
@property (nonatomic, assign) int64_t metricFreezeThresholdNs;
@property (nonatomic, strong) FTRUMPropertySnapshot *globalPropertySnapshot;
@property (nonatomic, strong) FTRUMPropertySnapshot *dynamicPropertySnapshot;

@property (nonatomic, copy, readonly, nullable) NSString *appState;
@property (nonatomic, strong, readonly, nullable) FTRUMSessionState *lastSessionState;
@property (nonatomic, strong, readonly, nullable) NSDictionary *lastViewContext;
@property (nonatomic, strong, readonly, nullable) NSDictionary *dynamicContext;
@property (nonatomic, strong, readonly, nullable) NSDictionary *globalAttributes;
@property (nonatomic, strong, readonly, nullable) NSDictionary *errorMonitorInfo;

- (instancetype)initWithAppState:(nullable NSString *)appState
                lastSessionState:(nullable FTRUMSessionState *)lastSessionState
                 lastViewContext:(nullable NSDictionary *)lastViewContext
                  dynamicContext:(nullable NSDictionary *)dynamicContext
                globalAttributes:(nullable NSDictionary *)globalAttributes
                errorMonitorInfo:(nullable NSDictionary *)errorMonitorInfo;

/// Reuse owned snapshots on the live path; dictionary decoding is for legacy input.
- (instancetype)initWithAppState:(nullable NSString *)appState
                lastSessionState:(nullable FTRUMSessionState *)lastSessionState
                 lastViewContext:(nullable NSDictionary *)lastViewContext
         dynamicPropertySnapshot:(nullable FTRUMPropertySnapshot *)dynamicSnapshot
          globalPropertySnapshot:(nullable FTRUMPropertySnapshot *)globalSnapshot
                errorMonitorInfo:(nullable NSDictionary *)errorMonitorInfo NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
@end

// Provide Session and View data for crash and longtask
@interface FTFatalErrorContext : NSObject


@property (atomic, copy, nullable) FTCrashContextChange onChange;
/// Crash installation can read this snapshot while a user change is being published.
@property (atomic, copy, nullable) NSDictionary *metricTags;
@property (nonatomic, assign) int64_t metricFreezeThresholdNs;
/// Publish the initial snapshot even if the current session was dropped.
- (void)publishCurrentContext;
/// Refresh the saved crash and hang tags on the context queue after a user change.
- (void)updateMetricTags:(NSDictionary *)tags;

- (instancetype)initWithErrorInfoProvider:(nullable id<FTErrorMonitorInfoProvider>)provider;
- (instancetype)init NS_UNAVAILABLE;

- (void)setAppState:(nullable NSString *)appState;
- (void)setLastSessionState:(nullable FTRUMSessionState *)lastSessionState;
- (void)setLastViewContext:(nullable NSDictionary *)lastViewContext;
- (void)setDynamicContext:(nullable NSDictionary *)dynamicContext;
- (void)setDynamicPropertySnapshot:(FTRUMPropertySnapshot *)snapshot;
/// Retain the shared preset and captured Visitor; rebuild historical context only on changes.
- (void)setDynamicPropertySnapshot:(FTRUMPropertySnapshot *)snapshot visitorIDSnapshot:(nullable NSString *)visitorID;

- (FTFatalErrorContextModel *)currentContextModel;

@end

NS_ASSUME_NONNULL_END
