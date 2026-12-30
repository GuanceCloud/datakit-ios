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

#import "FTMetrics.h"
#import "FTMetricsDataWriteProtocol.h"

NS_ASSUME_NONNULL_BEGIN

/// Each base SDK installation owns one writer. RUM captures that writer, never the next one.
@interface FTSDKMetricPointWriter : NSObject
@property (atomic, copy) NSArray<NSString *> *linkKeys;
/// Publish both custom defaults together before subsequent calls enqueue work.
- (void)configureWithConfig:(FTMetricsConfig *)config;
/// Apply a normalized percentage. A missing value leaves this installation's rate unchanged.
- (void)updateRemoteSamplingRate:(nullable NSNumber *)rate;
/// The caller retains the destination for this installation. Stop detaches it without waiting.
- (instancetype)initWithWriter:(id<FTMetricsDataWriteProtocol>)writer;
- (instancetype)init NS_UNAVAILABLE;
- (int64_t)automaticTimeForClock:(int64_t)now;
- (void)writeRumFields:(NSDictionary *)fields tags:(NSDictionary *)tags time:(int64_t)time;
- (void)afterPendingWrites:(dispatch_block_t)work;
- (void)syncProcess;
- (void)stop;
@end

@interface FTMetrics ()
@property (atomic, strong, nullable) FTSDKMetricPointWriter *writer;
@end

NS_ASSUME_NONNULL_END
