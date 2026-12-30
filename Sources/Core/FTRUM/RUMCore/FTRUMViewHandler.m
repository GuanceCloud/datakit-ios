//
//  FTRUMViewHandler.m
//  FTMobileAgent
//
//  Created by hulilei on 2021/5/24.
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

#import "FTRUMViewHandler.h"
#import "FTLongTaskEvent.h"
#import "FTRUMViewMetrics.h"
#import "FTRUMNetworkSettledMetric.h"
#import "FTRUMDependencies.h"
#import "FTRUMActionHandler.h"
#import "FTRUMResourceHandler.h"
#import "FTConstants.h"
#import "FTInternalConstants.h"
#import "NSDate+FTUtil.h"
#import "FTBaseInfoHandler.h"
#import "FTMonitorItem.h"
#import "FTMonitorValue.h"
#import "FTInnerLog.h"
#import "FTRUMMonitor.h"
#import "FTRUMContext.h"

@interface FTRUMViewHandler()
@property (nonatomic, strong) FTRUMDependencies *rumDependencies;
@property (nonatomic, strong) FTRUMContext *context;
@property (nonatomic, strong) FTRUMActionHandler *actionHandler;
@property (nonatomic, strong) NSMutableDictionary *resourceHandlers;
@property (nonatomic, assign) NSInteger viewLongTaskCount;
@property (nonatomic, assign) long long viewLongTaskDuration;
@property (nonatomic, assign) NSInteger viewResourceCount;
@property (nonatomic, assign) NSInteger viewErrorCount;
@property (nonatomic, assign) NSInteger viewActionCount;
@property (nonatomic, assign) BOOL didReceiveStartData;
@property (nonatomic, strong) NSDate *viewStartTime;
@property (nonatomic, strong, nullable, readwrite) FTRUMViewMetrics *metrics;
@property (nonatomic, strong, nullable) FTRUMNetworkSettledMetric *networkMetric;
@property (nonatomic, strong, nullable) NSNumber *interactionTime;
@property (nonatomic, strong, nullable) NSNumber *networkSettledTime;
@property (nonatomic, assign) BOOL closed;
@property (nonatomic, strong) NSDate *latestEventTime;
@property (nonatomic, assign) long long loadingStartEpochNs;
@property (nonatomic, assign) BOOL needUpdateView;
@property (nonatomic, strong) FTMonitorItem *monitorItem;
@property (nonatomic, strong) NSMutableDictionary *viewProperty;
@property (nonatomic, strong) NSMutableSet<NSString *> *viewCustomKeys;//Stored in field
@property (nonatomic, assign) uint64_t updateTime;
@property (nonatomic, assign) BOOL sessionHasReplay;
@end
@implementation FTRUMViewHandler
-(instancetype)initWithModel:(FTRUMViewModel *)model context:(nonnull FTRUMContext *)context rumDependencies:(FTRUMDependencies *)rumDependencies{
    return [self initWithModel:model context:context rumDependencies:rumDependencies needsMonitoring:YES];
}
- (instancetype)initWithModel:(FTRUMViewModel *)model
                      context:(FTRUMContext *)context
              rumDependencies:(FTRUMDependencies *)rumDependencies
              needsMonitoring:(BOOL)needsMonitoring {
    self = [super init];
    if (self) {
        self.assistant = self;
        self.isActiveView = YES;
        _trackingType = model.trackingType;
        self.fallbackView = NO;
        self.updateTime = 0;

        self.view_id = model.view_id;
        self.lifecycleViewID = model.view_id;
        self.view_name = model.view_name;
        self.view_referrer = model.view_referrer;
        self.loading_time = model.loading_time;
        self.loadingStartEpochNs = model.loading_start_epoch_ns ? model.loading_start_epoch_ns.longLongValue : [model.time ft_nanosecondTimeStamp];
        self.didReceiveStartData = NO;
        self.viewStartTime = model.time;
        self.latestEventTime = model.time;
        self.metrics = [[FTRUMViewMetrics alloc] initWithStartNs:model.tm predicate:rumDependencies.nextViewActionPredicate];
        self.networkMetric = [[FTRUMNetworkSettledMetric alloc] initWithStartNs:model.tm viewName:model.view_name predicate:rumDependencies.networkSettledResourcePredicate];
        self.resourceHandlers = [NSMutableDictionary new];
        self.viewCustomKeys = [NSMutableSet set];
        self.viewProperty = [NSMutableDictionary new];
        self.rumDependencies = rumDependencies;
        if(model.fields && model.fields.allKeys.count>0){
            FTRUMMergeProperties(self.viewProperty, self.viewCustomKeys, model.fields, model.customFieldKeys);
        }
        _context = [context copy];
        _context.view_name = self.view_name;
        _context.view_id = self.view_id;
        _context.view_referrer = self.view_referrer;
        if (needsMonitoring) {
            FTRUMMonitor *monitor = rumDependencies.monitor;
            self.monitorItem = [[FTMonitorItem alloc] initWithCpuMonitor:monitor.cpuMonitor
                                                          memoryMonitor:monitor.memoryMonitor
                                                     displayRateMonitor:monitor.displayMonitor
                                                          displayHelper:model.displayHelper
                                                              frequency:monitor.frequency];
        }
    }
    return self;
}
- (void)setIsActiveView:(BOOL)isActiveView {
    _isActiveView = isActiveView;
    if (!isActiveView) [self.monitorItem stopDisplayMonitoring];
}
- (void)setFallbackView:(BOOL)fallbackView {
    _fallbackView = fallbackView;
    if (fallbackView) {
        // Fallbacks preserve their ordinary event lifecycle, but own no timing metrics.
        self.metrics = nil;
        self.previousViewMetrics = nil;
        self.networkMetric = nil;
        self.interactionTime = nil;
        self.networkSettledTime = nil;
    }
}
- (BOOL)process:(FTRUMDataModel *)model context:(nonnull FTRUMPropertySnapshot *)context{
    if (self.closed) return NO;
    if ([model isKindOfClass:FTRUMResourceModel.class]) {
        NSString *owner = ((FTRUMResourceModel *)model).ownerViewID;
        if (owner && ![owner isEqualToString:self.view_id]) return YES;
    }

    if ([model.time compare:self.latestEventTime] == NSOrderedDescending) self.latestEventTime = model.time;
    if (model.type == FTRUMDataAppStateChange) {
        FTRUMAppStateChangeModel *stateModel = (FTRUMAppStateChangeModel *)model;
        if (stateModel.appState != FTRUMAppStateBackgroundOnly || !self.isActiveView || self.fallbackView ||
            self.trackingType != FTRUMViewTrackingTypeAutomatic ||
            (stateModel.timeComparable && [model.time compare:self.viewStartTime] == NSOrderedAscending)) {
            return self.isActiveView || self.resourceHandlers.count > 0;
        }
        // Reuse Stop so the associated Action closes at the same lifecycle boundary.
        FTRUMViewModel *stopModel = [[FTRUMViewModel alloc] initWithViewID:self.view_id viewName:self.view_name viewReferrer:self.view_referrer];
        stopModel.type = FTRUMDataViewStop;
        stopModel.time = model.time;
        return [self process:stopModel context:context];
    }
    if (model.type == FTRUMDataViewStop) {
        FTRUMViewModel *stopModel = (FTRUMViewModel *)model;
        // A duplicate or unrelated Stop must not affect this View or its Action.
        if (!self.isActiveView || (![self.view_id isEqualToString:stopModel.view_id] &&
                                   ![self.lifecycleViewID isEqualToString:stopModel.view_id])) {
            return self.isActiveView || self.resourceHandlers.count > 0;
        }
    }
    self.needUpdateView = NO;
    NSDate *viewEndTime = model.time;
    self.actionHandler =(FTRUMActionHandler *)[self.assistant manage:(FTRUMHandler *)self.actionHandler byPropagatingData:model context:context];
    switch (model.type) {
        case FTRUMDataViewStart:{
            FTRUMViewModel *viewModel = (FTRUMViewModel *)model;
            if (self.view_id && [self.view_id isEqualToString:viewModel.view_id]) {
                if (self.didReceiveStartData ) {
                    self.isActiveView = NO;
                }
                self.didReceiveStartData = YES;
                self.needUpdateView = YES;
            }else if(self.isActiveView == YES){
                self.isActiveView = NO;
                self.needUpdateView = YES;
            }
        }
            break;
        case FTRUMDataViewUpdateLoadingTime:
            if (self.isActiveView) {
                FTRUMViewLoadingModel *loadingModel = (FTRUMViewLoadingModel *)model;
                self.loading_time = loadingModel.duration;
                self.loadingStartEpochNs = [self.viewStartTime ft_nanosecondTimeStamp];
            }
            break;
        case FTRUMDataViewStop:{
            FTRUMViewModel *viewModel = (FTRUMViewModel *)model;
            self.needUpdateView = YES;
            self.isActiveView = NO;
            if (viewModel.fields.count > 0) {
                FTRUMMergeProperties(self.viewProperty, self.viewCustomKeys, viewModel.fields, viewModel.customFieldKeys);
            }
        }
            break;

        case FTRUMDataStartAction:
            if (self.isActiveView && self.actionHandler == nil) {
                [self startAction:model];
            }else{
                FTInnerLogDebug(@"RUM Action %@ was dropped, because another action is still active for the same view.",((FTRUMActionModel *)model).action_name);
            }
            break;
        case FTRUMDataAddAction:
            if (self.isActiveView){
                [self addAction:model context:context];
            }
            break;
        case FTRUMDataLaunch: {
            FTRUMLaunchDataModel *launchModel = (FTRUMLaunchDataModel *)model;
            BOOL canHandleApplicationLaunch = launchModel.isInitialLaunchAction
                && self.isApplicationLaunchView
                && self.isActiveView;
            BOOL handlesHotLaunch = self.isActiveView && [self isHotLaunchActionModel:model];
            if (canHandleApplicationLaunch) {
                self.viewActionCount += 1;
                self.needUpdateView = YES;
                viewEndTime = [self launchEndTimeForModel:launchModel];
                if (self.closeAfterInitialLaunchAction) {
                    self.isActiveView = NO;
                }
            } else if (handlesHotLaunch) {
                self.viewActionCount += 1;
                self.needUpdateView = YES;
            }
            if (canHandleApplicationLaunch || handlesHotLaunch) {
                [self writeLaunchData:launchModel context:context];
            }
            break;
        }
        case FTRUMDataError:
            if (self.isActiveView) {
                self.viewErrorCount++;
                self.needUpdateView = YES;
                [self writeErrorData:model context:context];
            }
            break;
        case FTRUMDataResourceStart: {
            FTRUMResourceDataModel *resource = (FTRUMResourceDataModel *)model;
            BOOL belongsHere = !resource.ownerViewID || [resource.ownerViewID isEqualToString:self.view_id];
            if (belongsHere && (self.isActiveView || self.resourceHandlers[resource.identifier]) && !self.resourceHandlers[resource.identifier]) {
                [self startResource:resource];
            }
            break;
        }
        case FTRUMDataLongTask:
            if (self.isActiveView) {
                self.viewLongTaskCount++;
                self.needUpdateView = YES;
                [self writeErrorData:model context:context];
            }
            break;
        case FTRUMSRLinkInfo:
            if (self.isActiveView) {
                FTRUMSRLinkInfoData *info = (FTRUMSRLinkInfoData *)model;
                if (info.fields && [self.view_id isEqualToString:info.view_id]) {
                    FTRUMMergeProperties(self.viewProperty, self.viewCustomKeys, info.fields, info.customFieldKeys);
                }
                self.needUpdateView = YES;
            }
            break;
        default:
            break;
    }

    if ([model isKindOfClass:FTRUMResourceModel.class]) {
        FTRUMResourceDataModel *newModel = (FTRUMResourceDataModel *)model;
        FTRUMResourceHandler *handler =  self.resourceHandlers[newModel.identifier];
        self.resourceHandlers[newModel.identifier] =[handler.assistant manage:handler byPropagatingData:model context:context];
    }
    
    BOOL hasNoPendingResources = self.resourceHandlers.count == 0;
    BOOL shouldComplete = !self.isActiveView && hasNoPendingResources;
    [self updateNetworkSettledTime];
    if (self.needUpdateView) self.interactionTime = [self.previousViewMetrics interactionToViewAt:self.metrics.startNs name:self.view_name];
    if (shouldComplete) {
        [self.actionHandler writeActionData:viewEndTime context:context];
    }
    if (self.needUpdateView) {
        [self writeViewDataWithContext:context viewEndTime:viewEndTime];
    }
    self.closed = shouldComplete;
    return !shouldComplete;
}

- (void)updateNetworkSettledTime {
    NSNumber *value = [self.networkMetric valueWithHistory:self.rumDependencies.appStateHistory];
    if (value == self.networkSettledTime || (value && self.networkSettledTime && [value isEqualToNumber:self.networkSettledTime])) return;
    self.networkSettledTime = value;
    self.needUpdateView = YES;
}

- (void)refreshInteractionMetricWithContext:(FTRUMPropertySnapshot *)context {
    if (self.closed) return;
    NSNumber *value = [self.previousViewMetrics interactionToViewAt:self.metrics.startNs name:self.view_name];
    if (value == self.interactionTime || (value && self.interactionTime && [value isEqualToNumber:self.interactionTime])) return;
    self.interactionTime = value;

    [self writeViewDataWithContext:context viewEndTime:self.latestEventTime];
}

- (BOOL)isHotLaunchActionModel:(FTRUMDataModel *)model {
    return model.type == FTRUMDataLaunch && [((FTRUMLaunchDataModel *)model).action_type isEqualToString:FT_LAUNCH_HOT];
}

- (NSDate *)launchEndTimeForModel:(FTRUMLaunchDataModel *)model {
    if (model.launchEndDate && [model.launchEndDate compare:model.time] != NSOrderedAscending) return model.launchEndDate;
    NSTimeInterval duration = MAX(0, model.duration.doubleValue / 1000000000.0);
    return [model.time dateByAddingTimeInterval:duration] ?: model.time;
}


- (void)updateViewStartTimeIfEarlierThan:(NSDate *)time {
    if (time && [time compare:self.viewStartTime] == NSOrderedAscending) {
        self.viewStartTime = time;
        [self.metrics moveStartEarlierTo:[time ft_nanosecondTimeStamp]];
        [self.networkMetric moveStartEarlierTo:[time ft_nanosecondTimeStamp]];
    }
}


- (void)writeLaunchData:(FTRUMLaunchDataModel *)model context:(FTRUMPropertySnapshot *)context {
    NSMutableSet *customKeys = [NSMutableSet set];
    NSMutableDictionary *tags = [NSMutableDictionary dictionary];
    [tags addEntriesFromDictionary:[self.context getGlobalSessionViewActionTags]];
    [tags setValue:[FTBaseInfoHandler randomUUID] forKey:FT_KEY_ACTION_ID];
    [tags setValue:model.action_name forKey:FT_KEY_ACTION_NAME];
    [tags setValue:model.action_type forKey:FT_KEY_ACTION_TYPE];

    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    if (model.fields) {
        FTRUMMergeProperties(fields, customKeys, model.fields, model.customFieldKeys);
    }
    if ([model.action_type isEqualToString:FT_LAUNCH_WARM]) {
        NSString *source = model.fields[FT_KEY_PREWARM_TYPE];
        if ([source isKindOfClass:NSString.class] &&
            ([source isEqualToString:@"system"] || [source isEqualToString:@"custom"])) {
            tags[FT_KEY_PREWARM_TYPE] = source;
        }
        [fields removeObjectForKey:FT_KEY_PREWARM_TYPE];
        [customKeys removeObject:FT_KEY_PREWARM_TYPE];
    }
    [fields setValue:model.duration forKey:FT_DURATION];
    [fields setValue:@(0) forKey:FT_KEY_ACTION_LONG_TASK_COUNT];
    [fields setValue:@(0) forKey:FT_KEY_ACTION_RESOURCE_COUNT];
    [fields setValue:@(0) forKey:FT_KEY_ACTION_ERROR_COUNT];
    [fields addEntriesFromDictionary:self.context.sessionState.sessionFields ?: @{}];
    FTRUMWriteData *writeData = [self.rumDependencies newNativeWriteDataWithSource:FT_RUM_SOURCE_ACTION tags:tags fields:fields
        context:context customTagKeys:[NSSet set] customFieldKeys:customKeys time:model.tm];

    [self.rumDependencies.writer writeRUMData:writeData];
}

-(void)setViewErrorCount:(NSInteger)viewErrorCount{
    _viewErrorCount = viewErrorCount;
    if (self.rumDependencies.sampledForErrorReplay) {
        self.sessionHasReplay = YES;
    }
}
- (void)startAction:(FTRUMDataModel *)model{
    __weak typeof(self) weakSelf = self;
    FTRUMActionHandler *actionHandler = [[FTRUMActionHandler alloc]initWithModel:(FTRUMActionModel *)model context:self.context dependencies:self.rumDependencies];
    FTRUMViewMetrics *metrics = self.metrics;
    actionHandler.acceptedActionHandler = ^(long long startNs, NSString *name, NSString *type) { [metrics recordActionStart:startNs name:name type:type]; };
    actionHandler.handler = ^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.viewActionCount +=1;
        strongSelf.needUpdateView = YES;
        strongSelf.context.action_id = nil;
        strongSelf.context.action_name = nil;
    };
    self.actionHandler = actionHandler;
}
- (void)addAction:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context{
    __weak typeof(self) weakSelf = self;
    FTRUMActionHandler *actionHandler = [[FTRUMActionHandler alloc]initWithModel:(FTRUMActionModel *)model context:self.context dependencies:self.rumDependencies];
    model.type = FTRUMDataStopAction;
    FTRUMViewMetrics *metrics = self.metrics;
    actionHandler.acceptedActionHandler = ^(long long startNs, NSString *name, NSString *type) { [metrics recordActionStart:startNs name:name type:type]; };
    actionHandler.handler = ^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.viewActionCount +=1;
        strongSelf.needUpdateView = YES;
    };
    [actionHandler.assistant process:model context:context];
}
- (void)startResource:(FTRUMResourceDataModel *)model{
    __weak typeof(self) weakSelf = self;
    FTRUMResourceHandler *resourceHandler = [[FTRUMResourceHandler alloc] initWithModel:model context:self.context dependencies:self.rumDependencies networkMetric:self.networkMetric];
    resourceHandler.resourceHandler = ^(BOOL add){
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if(add){
            strongSelf.viewResourceCount+=1;
            strongSelf.needUpdateView = YES;
        }
    };
    resourceHandler.errorHandler = ^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.viewErrorCount+=1;
    };
    self.resourceHandlers[model.identifier] =resourceHandler;
}
- (void)writeErrorData:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context{
    NSMutableSet *customKeys = [NSMutableSet set];
    if (model.type == FTRUMDataLongTask) {
        long long duration = [model.fields[FT_DURATION] longLongValue];
        if (duration > 0) {
            self.viewLongTaskDuration += duration;
        }
    }
    NSDictionary *sessionViewTag = [self.context getGlobalSessionViewActionTags];
    NSMutableDictionary *tags = [NSMutableDictionary new];
    [tags addEntriesFromDictionary:sessionViewTag];
    [tags addEntriesFromDictionary:model.tags];
    NSMutableDictionary *fields = [NSMutableDictionary new];
    FTRUMMergeProperties(fields, customKeys, model.fields, model.customFieldKeys);
    [fields addEntriesFromDictionary:self.context.sessionState.sessionFields ?: @{}];
    if (model.type == FTRUMDataLongTask) {
        long long eventStart = model.tm;
        long long duration = [model.fields[FT_DURATION] longLongValue];
        NSString *appState = [self.rumDependencies.appStateHistory stateFrom:eventStart duration:duration] ?: @"unknown";
        FTRUMSetSystemProperty(fields, customKeys, @"app_state", appState);
    }
    NSNumber *activity = [self.rumDependencies hasReplayForViewID:self.view_id];
    if (activity != nil) {
        // Errors and long tasks use current activity. Keep the existing error-sampling promotion.
        BOOL sessionHasReplay = activity.boolValue ||
            (self.rumDependencies.sampledForErrorReplay && self.sessionHasReplay);
        [fields setValue:@(sessionHasReplay) forKey:FT_SESSION_HAS_REPLAY];
    }
    NSString *error = model.type == FTRUMDataLongTask?FT_RUM_SOURCE_LONG_TASK :FT_RUM_SOURCE_ERROR;
    FTRUMWriteData *writeData = [self.rumDependencies newNativeWriteDataWithSource:error tags:tags fields:fields
        context:context customTagKeys:[NSSet set] customFieldKeys:customKeys time:model.tm];

    [self.rumDependencies.writer writeRUMData:writeData];
}
- (void)writeViewDataWithContext:(FTRUMPropertySnapshot *)context viewEndTime:(NSDate *)viewEndTime{
    NSMutableSet *customKeys = [NSMutableSet set];
    self.updateTime+=1;
    //Second level
    NSTimeInterval sTimeSpent = MAX(1e-9, [viewEndTime timeIntervalSinceDate:self.viewStartTime]);
    //Nanosecond level
    NSNumber *nTimeSpent = [NSNumber numberWithLongLong:sTimeSpent * 1000000000];
    
    NSMutableDictionary *tags = [NSMutableDictionary new];
    NSMutableDictionary *viewUserCustomDatas = [NSMutableDictionary new];
    if (context) {
        [viewUserCustomDatas addEntriesFromDictionary:context.tags];
    }
    [tags addEntriesFromDictionary:[self.context getGlobalSessionViewTags]];
    FTMonitorValue *cpu = self.monitorItem.cpu;
    FTMonitorValue *memory = self.monitorItem.memory;
    FTMonitorValue *refreshRateInfo = self.monitorItem.refreshDisplay;
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    double viewLongTaskRate = self.viewLongTaskDuration > 0 ? self.viewLongTaskDuration / MAX(1.0, [nTimeSpent doubleValue]) : 0;
    [fields setValue:@(self.viewErrorCount) forKey:FT_KEY_VIEW_ERROR_COUNT];
    [fields setValue:@(self.viewResourceCount) forKey:FT_KEY_VIEW_RESOURCE_COUNT];
    [fields setValue:@(self.viewLongTaskCount) forKey:FT_KEY_VIEW_LONG_TASK_COUNT];
    [fields setValue:@(viewLongTaskRate) forKey:FT_KEY_VIEW_LONG_TASK_RATE];
    [fields setValue:@(self.viewActionCount) forKey:FT_KEY_VIEW_ACTION_COUNT];
    [fields setValue:nTimeSpent forKey:FT_KEY_TIME_SPENT];
    [fields setValue:@(self.updateTime) forKey:FT_KEY_VIEW_UPDATE_TIME];
    [fields setValue:@(self.isActiveView) forKey:FT_KEY_IS_ACTIVE];
    [fields addEntriesFromDictionary:[self.context.sessionState sessionFields] ?: @{}];
    [fields setValue:@(self.context.sessionState.sampled_for_error_session) forKey:FT_RUM_KEY_SAMPLED_FOR_ERROR_SESSION];
    [fields addEntriesFromDictionary:self.rumDependencies.sessionReplaySampledFields ?: @{}];
    // session-replay
    NSNumber *activity = [self.rumDependencies hasReplayForViewID:self.view_id];
    if (activity != nil) {
        self.sessionHasReplay = self.sessionHasReplay || activity.boolValue;
        [fields setValue:@(self.sessionHasReplay) forKey:FT_SESSION_HAS_REPLAY];
        if (self.sessionHasReplay) {
            NSDictionary *dict = self.rumDependencies.sessionReplayStats[self.view_id];
            if(dict){
                [fields setValue:dict forKey:FT_SESSION_REPLAY_STATS];
            }
        }
    }
    if(self.viewProperty && self.viewProperty.allKeys.count>0){
        FTRUMMergeProperties(fields, customKeys, self.viewProperty, self.viewCustomKeys);
        [viewUserCustomDatas addEntriesFromDictionary:self.viewProperty];
    }
    if (cpu && cpu.greatestDiff>=0) {
        [fields setValue:@(cpu.greatestDiff) forKey:FT_CPU_TICK_COUNT];
        if(sTimeSpent>1.0){
            [fields setValue:@(cpu.greatestDiff/sTimeSpent) forKey:FT_CPU_TICK_COUNT_PER_SECOND];
        }
    }
    if (memory && memory.maxValue>0) {
        [fields setValue:@(memory.meanValue) forKey:FT_MEMORY_AVG];
        [fields setValue:@(memory.maxValue) forKey:FT_MEMORY_MAX];
    }
    if (refreshRateInfo && refreshRateInfo.minValue>0) {
        [fields setValue:@(refreshRateInfo.minValue) forKey:FT_FPS_MINI];
        [fields setValue:@(refreshRateInfo.meanValue) forKey:FT_FPS_AVG];
    }
    if (![self.loading_time isEqual:@0]) {
        [fields setValue:self.loading_time forKey:FT_KEY_LOADING_TIME];
    }
    [fields addEntriesFromDictionary:self.context.sessionState.sessionFields ?: @{}];
    [fields setValue:self.interactionTime forKey:FT_KEY_INTERACTION_TO_NEXT_VIEW_TIME];
    [fields setValue:self.networkSettledTime forKey:FT_KEY_NETWORK_SETTLED_TIME];
    long long viewEndNs = [viewEndTime ft_nanosecondTimeStamp];
    long long stateStartNs = self.loadingStartEpochNs;
    [fields setValue:viewEndNs == stateStartNs
        ? [self.rumDependencies.appStateHistory stateAt:stateStartNs]
        : [self.rumDependencies.appStateHistory stateFrom:stateStartNs to:viewEndNs] forKey:@"app_state"];

    long long time = [self.viewStartTime ft_nanosecondTimeStamp];
    FTRUMWriteData *writeData = [self.rumDependencies newNativeWriteDataWithSource:FT_RUM_SOURCE_VIEW tags:tags fields:fields
        context:context customTagKeys:[NSSet set] customFieldKeys:customKeys time:time];

    writeData.updateTime = [viewEndTime ft_nanosecondTimeStamp];
    [self.rumDependencies.writer writeRUMData:writeData];
    if (self.isActiveView) {
        if (writeData.visitorIDSnapshot.length > 0) {
            tags[FT_VISITOR_ID] = writeData.visitorIDSnapshot;
            viewUserCustomDatas[FT_VISITOR_ID] = writeData.visitorIDSnapshot;
        }
        self.rumDependencies.lastViewUserCustomDatas = viewUserCustomDatas;
        self.rumDependencies.fatalErrorContext.lastViewContext = @{@"tags":tags,
                                                                   @"fields":fields,
                                                                   @"customFieldKeys":customKeys.allObjects,
                                                                   @"propertyTags":context.tags ?: @{},
                                                                   @"propertyCustomKeys":context.customKeys.allObjects ?: @[],
                                                                   @"time":[NSNumber numberWithLongLong:time]
        };
    }
}

@end
