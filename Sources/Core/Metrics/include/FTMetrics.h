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

#import <Foundation/Foundation.h>
#import "FTMetricsConfig.h"

NS_ASSUME_NONNULL_BEGIN

/// Custom metric points. The measurement rum_metrics is reserved for the SDK.
/// Names must be nonempty. Tags are strings and fields are integers or finite floats.
/// nil link keys inherit the configured defaults. An empty array disables linking.
/// Omit the timestamp to use the SDK clock at call time. Explicit timestamps are
/// Unix nanoseconds and are preserved as supplied, including repeated values.
/// Nonpositive timestamps are rejected. Explicit writes omit the live device ID.
/// Each call samples all fields together before enqueueing. Kept values are never scaled.
/// An explicit samplingRate (0...100 percent) overrides remote and local rates for one call.
/// A non-finite or out-of-range override drops only that point.
@interface FTMetrics : NSObject
+ (instancetype)sharedInstance;
- (instancetype)init NS_UNAVAILABLE;

- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
          samplingRate:(float)samplingRate;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
                  tags:(nullable NSDictionary<NSString *, NSString *> *)tags;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
                  tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
                  tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys
          samplingRate:(float)samplingRate;

- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
             timestamp:(int64_t)timestamp;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
                  tags:(nullable NSDictionary<NSString *, NSString *> *)tags
             timestamp:(int64_t)timestamp;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
                  tags:(nullable NSDictionary<NSString *, NSString *> *)tags
             timestamp:(int64_t)timestamp
           rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys;
- (void)addMetricCount:(NSString *)measurement fieldName:(NSString *)fieldName
                  tags:(nullable NSDictionary<NSString *, NSString *> *)tags
             timestamp:(int64_t)timestamp rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys
          samplingRate:(float)samplingRate;

- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields;
- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields samplingRate:(float)samplingRate;
- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields
      rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys;
- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields
      rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys samplingRate:(float)samplingRate;

- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields timestamp:(int64_t)timestamp;
- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields timestamp:(int64_t)timestamp
      rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys;
- (void)addMetric:(NSString *)measurement tags:(nullable NSDictionary<NSString *, NSString *> *)tags
           fields:(NSDictionary<NSString *, NSNumber *> *)fields timestamp:(int64_t)timestamp
      rumLinkKeys:(nullable NSArray<NSString *> *)rumLinkKeys samplingRate:(float)samplingRate;
@end

NS_ASSUME_NONNULL_END
