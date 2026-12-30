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

NS_ASSUME_NONNULL_BEGIN

@interface FTMetricsConfig : NSObject
/// Percentage of custom metric points to keep, from 0 to 100. Defaults to 100.
/// Fractional values are supported. Invalid values leave the previous setting unchanged.
/// A remote metricsSamplingRate overrides this local value. A per-call rate takes priority.
/// Automatic RUM metrics are independent of these settings.
@property (nonatomic, assign) float metricsSamplingRate;

/// Defaults to empty. Supported keys are app_id, version and device_uuid.
@property (nonatomic, copy) NSArray<NSString *> *rumLinkKeys;
@end

NS_ASSUME_NONNULL_END
