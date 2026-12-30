//
//  FTRUMDataModel.h
//  FTMobileAgent
//
//  Created by hulilei on 2021/5/25.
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

#import <Foundation/Foundation.h>
#import "FTInternalConstants.h"
#import "FTRumDatasProtocol.h"
typedef NS_ENUM(NSUInteger, FTRUMDataType) {
    FTRUMViewPlaceholder,
    FTRUMDataLaunch,
    FTRUMDataStartAction,
    FTRUMDataAddAction,
    FTRUMDataStopAction,
    FTRUMDataViewStart,
    FTRUMDataViewUpdateLoadingTime,
    FTRUMDataViewStop,
    FTRUMDataLongTask,
    FTRUMDataError,
    FTRUMDataResourceStart,
    FTRUMDataResourceComplete,
    FTRUMDataResourceAbandon,
    FTRUMDataResourceStop,
    FTRUMDataResourceError,
    FTRUMDataWebViewJSBData,
    FTRUMSRLinkInfo,
    FTRUMSampleRateUpdate,
    FTRUMDataAppStateChange,
};

NS_ASSUME_NONNULL_BEGIN
@class FTResourceMetricsModel,FTResourceContentModel,FTHeatmapAttributes,FTLongTaskEvent;
@class FTReadWriteHelper<ValueType>, FTMonitorValue;
@interface FTRUMDataModel : NSObject
@property (nonatomic, strong) NSDate *time;
@property (nonatomic, assign) FTRUMDataType type;
@property (nonatomic, strong) NSDictionary *tags;
@property (nonatomic, strong) NSDictionary *fields;
@property (nonatomic, copy) NSSet<NSString *> *customFieldKeys;
@property (nonatomic, copy) NSSet<NSString *> *customTagKeys;
@property (nonatomic, assign) long long tm;
/// Automatic LongTask facts captured before asynchronous RUM processing.
@property (nonatomic, strong, nullable) FTLongTaskEvent *longTaskEvent;
@property (nonatomic, assign, readonly) BOOL isUserInteraction;
-(instancetype)initWithType:(FTRUMDataType)type time:(NSDate *)time;
@end

/// Lifecycle control command; time is the boundary recorded by AppStateHistory.
@interface FTRUMAppStateChangeModel : FTRUMDataModel
@property (nonatomic, assign, readonly) FTRUMAppState appState;
@property (nonatomic, assign, readonly) BOOL timeComparable;
- (instancetype)initWithAppState:(FTRUMAppState)appState time:(NSDate *)time;
- (instancetype)initWithAppState:(FTRUMAppState)appState time:(NSDate *)time timeComparable:(BOOL)timeComparable;
@end

/// Data model for handling Action events
@interface FTRUMActionModel : FTRUMDataModel
@property (nonatomic, copy) NSString *action_name;
@property (nonatomic, copy) NSString *action_type;
@property (nonatomic, strong, nullable) FTHeatmapAttributes *heatmapAttributes;
-(instancetype)initWithActionName:(NSString *)actionName actionType:(NSString *)actionType;

@end
/// Data model for handling View events
@interface FTRUMViewModel : FTRUMDataModel
@property (nonatomic, copy) NSString *view_id;
@property (nonatomic, copy) NSString *view_name;
@property (nonatomic, copy) NSString *view_referrer;
@property (nonatomic, assign) FTRUMViewTrackingType trackingType;
@property (nonatomic, strong) NSNumber *loading_time;
@property (nonatomic, strong, nullable) NSNumber *loading_start_epoch_ns;
/// Effective metric tags captured before ViewStart enters the RUM queue.
@property (nonatomic, copy, nullable) NSDictionary *metricTags;
/// Only the original automatic ViewStart shares the Metrics window's FPS samples.
@property (nonatomic, strong, nullable) FTReadWriteHelper<FTMonitorValue *> *displayHelper;
-(instancetype)initWithViewID:(NSString *)viewID viewName:(NSString *)viewName viewReferrer:(NSString *)viewReferrer;
@end

@interface FTRUMViewLoadingModel : FTRUMDataModel

@property (nonatomic, strong) NSNumber *duration;
-(instancetype)initWithDuration:(NSNumber *)duration;
@end


@interface FTRUMResourceModel : FTRUMDataModel
/// Request/Start Visitor captured before queueing; nil stays absent throughout this Resource.
@property (nonatomic, copy, nullable) NSString *visitorIDSnapshot;
@property (nonatomic, copy) NSString *identifier;
/// Latest network facts captured at Resource Start API entry, before RUM queue processing.
/// The Handler retains only the first Start values; nil means the field is absent.
@property (nonatomic, strong, nullable) NSNumber *networkAvailable;
/// Ordinal link quality: unknown=0, minimal=1, moderate=2, good=3.
@property (nonatomic, strong, nullable) NSNumber *networkSignalStrength;
/// Resource terminals retain the View associated when Start is processed.
@property (nonatomic, copy, nullable) NSString *ownerViewID;

-(instancetype)initWithType:(FTRUMDataType)type identifier:(NSString *)identifier;
@end
@interface FTRUMResourceDataModel : FTRUMResourceModel
@property (nonatomic, strong) FTResourceMetricsModel *metrics;
@end
@interface FTRUMLaunchDataModel : FTRUMActionModel
/// Captured endpoint; calibration must not shorten the owning View lifecycle.
@property (nonatomic, strong, nullable) NSDate *launchEndDate;
@property (nonatomic, strong) NSNumber *duration;
@property (nonatomic, assign, readonly) BOOL isInitialLaunchAction;
-(instancetype)initWithDuration:(NSNumber *)duration;
@end
@interface FTRUMWebViewData : FTRUMDataModel
@property (nonatomic, copy) NSString *measurement;
-(instancetype)initWithMeasurement:(NSString *)measurement tm:(long long )tm;
@end
@interface FTRUMSRLinkInfoData : FTRUMDataModel
@property (nonatomic, copy) NSString *view_id;
@end

@interface FTRUMErrorData : FTRUMDataModel
@end
NS_ASSUME_NONNULL_END
