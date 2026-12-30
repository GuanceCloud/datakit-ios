//
//  FTGlobalRumManager.m
//  FTMobileAgent
//
//  Created by hulilei on 2020/4/14.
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

#if ! __has_feature(objc_arc)
#error This file must be compiled with ARC. Either turn on ARC for the project or use -fobjc-arc flag on this file.
#endif
#import <TargetConditionals.h>
#import "FTGlobalRumManager+Private.h"
#import "FTInnerLog.h"
#if !TARGET_OS_TV
#import "FTWKWebViewHandler+Private.h"
#endif
#import "FTSDKCompat.h"
#import "FTLongTaskManager.h"
#import "FTMetrics+Private.h"
#import "FTPresetProperty.h"
#import "FTLongTaskEvent.h"
#import "FTAutoTrackHandler.h"
#import "FTRUMManager.h"
#import "FTDisplayRateMonitor.h"
#import "FTRumConfig+Private.h"
#import "FTRUMMonitor.h"
#import "FTExternalDataManager+Private.h"
#import "FTInternalConstants.h"
#import "FTConstants.h"
#import "FTCrash.h"
#import "FTTrackDataManager.h"
#import "FTFatalErrorContext.h"
#import "FTErrorMonitorInfo.h"
#import "FTModuleManager.h"
#import "FTHeatmapIdentifierStore.h"
#import "NSDate+FTUtil.h"
#import "NSDictionary+FTCopyProperties.h"

#if TARGET_OS_OSX
static NSString * const FTMetricPlatform = @"macos";
#elif TARGET_OS_TV
static NSString * const FTMetricPlatform = @"tvos";
#else
// Mac Catalyst uses the same RUM platform tag as iOS.
static NSString * const FTMetricPlatform = @"ios";
#endif

// Live presets and decoded incidents already contain only the selected metric tags.
static NSDictionary *FTRUMMetricTags(NSDictionary *source) {
    if ([source[@"platform"] isEqual:FTMetricPlatform]) return source;
    NSMutableDictionary *tags = [source mutableCopy];
    tags[@"platform"] = FTMetricPlatform;
    return [tags copy];
}

static NSDictionary *FTCurrentRUMMetricTags(void) {
    return FTRUMMetricTags([FTPresetProperty.sharedInstance metricTagsIncludingDevice:YES user:YES]);
}

@interface FTGlobalRumManager ()<FTRunloopDetectorDelegate>
@property (nonatomic, strong) FTRUMManager *rumManager;
@property (nonatomic, strong) FTRUMDependencies *dependencies;
@property (nonatomic, strong) FTLongTaskManager *longTaskManager;
@property (nonatomic, strong) FTHeatmapIdentifierStore *heatmapIdentifierStore;
@end

@implementation FTGlobalRumManager
static FTGlobalRumManager *sharedInstance = nil;
static NSObject *sharedInstanceLock;
+ (void)initialize{
    if (self == [FTGlobalRumManager class]) {
        sharedInstanceLock = [[NSObject alloc] init];
    }
}
+ (instancetype)sharedInstance {
    @synchronized(sharedInstanceLock) {
        if(!sharedInstance){
            sharedInstance = [[super allocWithZone:NULL] init];
        }
        return sharedInstance;
    }
}
+ (instancetype)sharedManager {
    return [self sharedInstance];
}

#pragma mark ========== Public RUM compatibility ==========
- (void)onCreateView:(NSString *)viewName loadTime:(NSNumber *)loadTime{
    [self.rumManager onCreateView:viewName loadTime:loadTime];
}
- (void)onCreateView:(NSString *)viewName loadTime:(NSNumber *)loadTime loadStartEpochNs:(NSNumber *)loadStartEpochNs {
    [self.rumManager onCreateView:viewName loadTime:loadTime loadStartEpochNs:loadStartEpochNs];
}
- (void)startViewWithName:(NSString *)viewName {
    [self.rumManager startViewWithName:viewName];
}
- (void)startViewWithName:(NSString *)viewName property:(NSDictionary *)property{
    [self.rumManager startViewWithName:viewName property:[property ft_deepCopy]];
}
- (void)startViewWithName:(NSString *)viewName property:(nullable NSDictionary *)property trackingType:(FTRUMViewTrackingType)trackingType {
    [self.rumManager startViewWithName:viewName property:[property ft_deepCopy] trackingType:trackingType];
}
- (void)stopView{
    [self.rumManager stopView];
}
- (void)stopViewWithProperty:(NSDictionary *)property{
    [self.rumManager stopViewWithProperty:[property ft_deepCopy]];
}
- (void)addActionName:(NSString *)actionName actionType:(NSString *)actionType{
    [self.rumManager startAction:actionName actionType:actionType property:nil];
}
- (void)addActionName:(NSString *)actionName actionType:(NSString *)actionType property:(NSDictionary *)property{
    [self.rumManager startAction:actionName actionType:actionType property:[property ft_deepCopy]];
}
- (void)addErrorWithType:(NSString *)type message:(NSString *)message stack:(NSString *)stack{
    [self.rumManager addErrorWithType:type message:message stack:stack];
}
- (void)addErrorWithType:(NSString *)type message:(NSString *)message stack:(NSString *)stack property:(NSDictionary *)property{
    [self.rumManager addErrorWithType:type message:message stack:stack property:[property ft_deepCopy]];
}
- (void)addErrorWithType:(NSString *)type state:(FTAppState)state message:(NSString *)message stack:(NSString *)stack property:(NSDictionary *)property {
    [self.rumManager addErrorWithType:type state:state message:message stack:stack property:[property ft_deepCopy]];
}
- (void)addLongTaskWithStack:(NSString *)stack duration:(NSNumber *)duration{
    long long startTime = [NSDate ft_currentNanosecondTimeStamp] - [duration longLongValue];
    [self.rumManager addLongTaskWithStack:stack duration:duration startTime:startTime];
}
- (void)addLongTaskWithStack:(NSString *)stack duration:(NSNumber *)duration property:(NSDictionary *)property{
    long long startTime = [NSDate ft_currentNanosecondTimeStamp] - [duration longLongValue];
    [self.rumManager addLongTaskWithStack:stack duration:duration startTime:startTime property:[property ft_deepCopy]];
}
- (void)startResourceWithKey:(NSString *)key{
    [self.rumManager startResourceWithKey:key];
}
- (void)startResourceWithKey:(NSString *)key property:(NSDictionary *)property{
    [self.rumManager startResourceWithKey:key property:[property ft_deepCopy]];
}
- (void)addResourceWithKey:(NSString *)key metrics:(FTResourceMetricsModel *)metrics content:(FTResourceContentModel *)content{
    [self.rumManager addResourceWithKey:key metrics:metrics content:content];
}
- (void)stopResourceWithKey:(NSString *)key{
    [self.rumManager stopResourceWithKey:key];
}
- (void)stopResourceWithKey:(NSString *)key property:(NSDictionary *)property{
    [self.rumManager stopResourceWithKey:key property:[property ft_deepCopy]];
}

-(void)setRumConfig:(FTRumConfig *)rumConfig writer:(id<FTRUMDataWriteProtocol>)writer{
    FTDisplayRateMonitor *displayMonitor = [self displayMonitorWithRumConfig:rumConfig];
    FTRUMMonitor *monitor = [self rumMonitorWithRumConfig:rumConfig displayMonitor:displayMonitor];
    FTErrorMonitorInfo *errorInfoWrapper = [[FTErrorMonitorInfo alloc]initWithMonitorType:(ErrorMonitorType)rumConfig.errorMonitorType];
    FTRUMDependencies *dependencies = [self dependenciesWithRumConfig:rumConfig writer:writer monitor:monitor errorInfoWrapper:errorInfoWrapper];
    @synchronized (self) {
        self.dependencies = dependencies;
        BOOL hasStabilityCollector = rumConfig.enableTrackAppCrash || dependencies.onLongTaskInterval != nil;
        if (hasStabilityCollector && (rumConfig.rumMetrics & FTRumMetricStability) && FTMetrics.sharedInstance.writer) {
            dependencies.fatalErrorContext.metricTags = FTCurrentRUMMetricTags();
        }
    }
    self.rumManager = [[FTRUMManager alloc]initWithRumDependencies:self.dependencies];
    [self setupAutoTrackWithRumConfig:rumConfig];
    BOOL lastSessionHadCrash = [self setupCrashWithRumConfig:rumConfig writer:writer errorInfoWrapper:errorInfoWrapper dependencies:self.dependencies];
    [self setupLongTaskWithRumConfig:rumConfig dependencies:self.dependencies lastSessionHadCrash:lastSessionHadCrash];
    [self setupWebViewAndExternalDataWithRumConfig:rumConfig];
}
- (FTDisplayRateMonitor *)displayMonitorWithRumConfig:(FTRumConfig *)rumConfig{
    FTDisplayRateMonitor *displayMonitor = nil;
#if FT_HAS_UIKIT
    if (rumConfig.deviceMetricsMonitorType & FTDeviceMetricsMonitorFps) {
        displayMonitor = [[FTDisplayRateMonitor alloc]init];
    }
#endif
    return displayMonitor;
}
- (FTRUMMonitor *)rumMonitorWithRumConfig:(FTRumConfig *)rumConfig displayMonitor:(FTDisplayRateMonitor *)displayMonitor{
    FTRUMMonitor *monitor = [[FTRUMMonitor alloc]initWithMonitorType:(DeviceMetricsMonitorType)rumConfig.deviceMetricsMonitorType frequency:(MonitorFrequency)rumConfig.monitorFrequency];
    monitor.displayMonitor = displayMonitor;
    return monitor;
}
- (FTRUMDependencies *)dependenciesWithRumConfig:(FTRumConfig *)rumConfig
                                          writer:(id<FTRUMDataWriteProtocol>)writer
                                         monitor:(FTRUMMonitor *)monitor
                                errorInfoWrapper:(FTErrorMonitorInfo *)errorInfoWrapper{
    FTRUMDependencies *dependencies = [[FTRUMDependencies alloc]init];
    dependencies.appId = rumConfig.appid;
    dependencies.nextViewActionPredicate = [rumConfig configuredNextViewActionPredicate];
    dependencies.networkSettledResourcePredicate = rumConfig.networkSettledResourcePredicate;
    dependencies.monitor = monitor;
    dependencies.writer = writer;
    dependencies.sessionOnErrorSampleRate = rumConfig.sessionOnErrorSamplingRate;
    dependencies.sampleRate = rumConfig.sessionSamplingRate;
    dependencies.enableResourceHostIP = rumConfig.enableResourceHostIP;
    dependencies.enableTraceUserAction = rumConfig.enableTraceUserAction;
    dependencies.errorMonitorInfoWrapper = errorInfoWrapper;
    dependencies.fatalErrorContext = [[FTFatalErrorContext alloc]initWithErrorInfoProvider:errorInfoWrapper];
    dependencies.issueDataProvider = rumConfig.issueDataProvider;
    FTSDKMetricPointWriter *metrics = [FTMetrics sharedInstance].writer;
    FTRumMetric groups = rumConfig.rumMetrics;
    if (metrics && groups) {
        if (rumConfig.enableTraceUserAction && (groups & (FTRumMetricActive | FTRumMetricVital))) {
            dependencies.launchMetric = ^(NSString *type, NSNumber *duration, int64_t time) {
                NSDictionary *tags = FTCurrentRUMMetricTags();
                if (groups & FTRumMetricActive) {
                    [metrics writeRumFields:@{@"launch":@1} tags:tags time:time];
                }
                if ((groups & FTRumMetricVital) && duration.longLongValue > 0 &&
                    ([type isEqualToString:FT_LAUNCH_COLD] || [type isEqualToString:FT_LAUNCH_HOT])) {
                    [metrics writeRumFields:@{type:@(duration.longLongValue)} tags:tags time:time];
                }
            };
        }
        BOOL loading = rumConfig.enableTraceUserViewLoadingTime;
        if (rumConfig.enableTraceUserView && (groups & FTRumMetricVital) && (loading || monitor.displayMonitor)) {
            dependencies.viewMetric = ^(NSDictionary *fields, int64_t time, NSDictionary *tags) {
                if (!loading && fields[@"loading_time"]) return;
                [metrics writeRumFields:fields tags:FTRUMMetricTags(tags) time:time];
            };
        }
        if (groups & FTRumMetricStability) {
            BOOL freeze = rumConfig.enableTrackAppFreeze;
            BOOL anr = rumConfig.enableTrackAppANR;
            if (freeze) {
                dependencies.fatalErrorContext.metricFreezeThresholdNs = (int64_t)rumConfig.freezeDurationMs * NSEC_PER_MSEC;
            }
            if (freeze || anr) {
                dependencies.onLongTaskInterval = ^(FTFatalErrorContextModel *context, int64_t startTimeNs, int64_t durationNs) {
                    if (!context.metricTags.count || startTimeNs <= 0) return;
                    int64_t threshold = context.metricFreezeThresholdNs;
                    NSMutableDictionary *fields = [NSMutableDictionary dictionaryWithCapacity:2];
                    if (freeze && threshold > 0 && durationNs > threshold) fields[@"long_task"] = @1;
                    if (anr && durationNs > FT_ANR_THRESHOLD_NS) fields[@"anr"] = @1;
                    if (fields.count) [metrics writeRumFields:fields tags:FTRUMMetricTags(context.metricTags) time:startTimeNs];
                };
            }
        }
    }
    return dependencies;
}
- (void)refreshMetricIdentity {
    // Keep snapshot and submission ordered with installation and other user changes.
    @synchronized (self) {
        FTFatalErrorContext *context = self.dependencies.fatalErrorContext;
        if (context.metricTags) [context updateMetricTags:FTCurrentRUMMetricTags()];
    }
}
#if TARGET_OS_OSX
- (void)setupAutoTrackWithRumConfig:(FTRumConfig *)rumConfig{
    self.heatmapIdentifierStore = [[FTHeatmapIdentifierStore alloc] init];
    [[FTModuleManager sharedInstance] registerService:@protocol(FTHeatmapIdentifierRegistry) instance:self.heatmapIdentifierStore];
    void (^viewMetric)(NSDictionary *, int64_t, NSDictionary *) = self.dependencies.viewMetric;
    if (viewMetric) {
        [FTAutoTrackHandler sharedInstance].onWindowFirstKey = ^(int64_t durationNs, int64_t timeNs) {
            viewMetric(@{FT_KEY_LOADING_TIME: @(durationNs)}, timeNs,
                       [FTPresetProperty.sharedInstance metricTagsIncludingDevice:YES user:YES]);
        };
    }
    [[FTAutoTrackHandler sharedInstance] startWithTrackView:rumConfig.enableTraceUserView
                                                     action:rumConfig.enableTraceUserAction
                                        addRumDatasDelegate:self.rumManager];
}
#else
- (void)setupAutoTrackWithRumConfig:(FTRumConfig *)rumConfig{
    self.heatmapIdentifierStore = [[FTHeatmapIdentifierStore alloc] init];
    [[FTModuleManager sharedInstance] registerService:@protocol(FTHeatmapIdentifierRegistry) instance:self.heatmapIdentifierStore];
    [[FTAutoTrackHandler sharedInstance] startWithRumConfig:rumConfig
                                         addRumDatasDelegate:self.rumManager
                                     heatmapIdentifierRegistry:self.heatmapIdentifierStore];
}
#endif
- (BOOL)setupCrashWithRumConfig:(FTRumConfig *)rumConfig
                          writer:(id<FTRUMDataWriteProtocol>)writer
                errorInfoWrapper:(FTErrorMonitorInfo *)errorInfoWrapper
                    dependencies:(FTRUMDependencies *)dependencies{
    BOOL lastSessionHadCrash = NO;
    if(rumConfig.enableTrackAppCrash){
        FTSDKMetricPointWriter *metrics = [FTMetrics sharedInstance].writer;
        FTCrashRecoveryHandler recovery = nil;
        if (metrics && (rumConfig.rumMetrics & FTRumMetricStability)) {
            recovery = ^(FTFatalErrorContextModel *context, int64_t time) {
                if (context.metricTags.count && time > 0) {
                    [metrics writeRumFields:@{@"crash": @1} tags:FTRUMMetricTags(context.metricTags) time:time];
                }
            };
        }
        // Cover installation without waiting for the context queue or sampling device monitors.
        NSMutableDictionary *initial = [NSMutableDictionary dictionary];
        initial[@"appState"] = FTStringFromAppState(self.rumManager.appState);
        initial[@"metricTags"] = dependencies.fatalErrorContext.metricTags;
        [[FTCrash shared] observeContext:dependencies.fatalErrorContext initialInfo:initial];
        [FTCrash setupWithMonitoringType:(FTCrashCMonitorType)rumConfig.crashMonitoring
                                  writer:writer
                     enableMonitorMemory:[errorInfoWrapper enableMonitorMemory]
                        enableMonitorCpu:[errorInfoWrapper enableMonitorCpu]
                       issueDataProvider:rumConfig.issueDataProvider
                         recoveryHandler:recovery];
#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST
        [[FTTrackDataManager sharedInstance] updatePreviousEarlyCrash:[FTCrash shared].previousEarlyCrash];
#endif
        [dependencies.fatalErrorContext publishCurrentContext];
        // for sessionOnErrorSampled
        if([FTCrash shared].crashedLastLaunch){
            lastSessionHadCrash = YES;
            long long crashDate = [FTCrash shared].crashedLastTimestamp * 1e9;
            [dependencies.writer lastFatalErrorIfFound:crashDate];
        }
    }
    return lastSessionHadCrash;
}
- (void)setupLongTaskWithRumConfig:(FTRumConfig *)rumConfig dependencies:(FTRUMDependencies *)dependencies lastSessionHadCrash:(BOOL)lastSessionHadCrash{
    if (rumConfig.enableTrackAppANR||rumConfig.enableTrackAppFreeze) {
        _longTaskManager = [[FTLongTaskManager alloc]initWithDependencies:dependencies
                                                                  delegate:self
                                                        backtraceReporting:[FTCrash shared].backtraceReporting
                                                         enableTrackAppANR:rumConfig.enableTrackAppANR
                                                      enableTrackAppFreeze:rumConfig.enableTrackAppFreeze
                                                          freezeDurationMs:rumConfig.freezeDurationMs];
    }else if(!lastSessionHadCrash){
        [dependencies.writer lastFatalErrorIfFound:0];
    }
}
- (void)setupWebViewAndExternalDataWithRumConfig:(FTRumConfig *)rumConfig{
    [FTExternalDataManager sharedManager].delegate = self.rumManager;
}
-(void)updateSampleRate:(float)sampleRate sessionOnErrorSampleRate:(float)sessionOnErrorSampleRate{
    [self.rumManager updateSampleRate:sampleRate sessionOnErrorSampleRate:sessionOnErrorSampleRate];
}
#pragma mark ========== FTRunloopDetectorDelegate ==========
- (void)longTaskDetected:(FTLongTaskEvent *)event {
    [self.rumManager addLongTaskEvent:event];
}
- (void)anrStackDetected:(NSString*)slowStack appState:(NSString *)appState time:(long long)time{
    [self.rumManager addAutomaticIssueWithCategory:FTIssueCategoryANR
                                         errorType:@"anr_error"
                                          appState:appState
                                           message:@"ios_anr"
                                             stack:slowStack
                                        threadName:@"main"
                                              time:time
                                        historical:NO];
}
#pragma mark ========== Shutdown ==========
- (void)shutDown{
    [[FTAutoTrackHandler sharedInstance] shutDown];
    [self.rumManager shutDown];
    self.heatmapIdentifierStore = nil;
    [_longTaskManager shutDown];
    [FTCrash clearIssueDataProvider];
#if !TARGET_OS_TV
    [FTWKWebViewHandler shutDown];
#endif
    @synchronized(sharedInstanceLock) {
        sharedInstance = nil;
    }
    FTInnerLogInfo(@"[RUM] SHUT DOWN");
}
@end
