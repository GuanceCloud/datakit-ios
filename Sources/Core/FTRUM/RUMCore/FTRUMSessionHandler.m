//
//  FTRUMsessionHandler.m
//  FTMobileAgent
//
//  Created by hulilei on 2021/5/26.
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

#import "FTRUMSessionHandler.h"
#import "FTVisitorIDManager.h"
#import "FTRUMViewHandler.h"
#import "FTRUMViewMetrics.h"
#import "FTBaseInfoHandler.h"
#import "NSDate+FTUtil.h"
#import "FTConstants.h"
#import "FTInnerLog.h"
#import "FTRUMContext.h"
#import "FTModuleManager.h"
#import "FTInternalConstants.h"
#import "FTRUMManager.h"
static const NSTimeInterval sessionTimeoutDuration = 15 * 60; // 15 minutes
static const NSTimeInterval sessionMaxDuration = 4 * 60 * 60; // 4 hours
static NSString * const FTRUMFallbackViewNameApplicationLaunch = @"ApplicationLaunch";
static NSString * const FTRUMFallbackViewNameBackground = @"BackgroundView";
static NSString * const FTRUMFallbackViewNameRoot = @"RootView";
static NSString * const FTRUMFallbackViewReferrerRoot = @"root";
typedef NS_ENUM(NSUInteger, FTRUMSessionRenewalCause) {
    FTRUMSessionRenewalCauseNone,
    FTRUMSessionRenewalCauseInactivity,
    FTRUMSessionRenewalCauseMaxDuration,
    FTRUMSessionRenewalCauseSamplingChange,
};

static NSString *FTRUMSessionStartReasonForCause(FTRUMSessionRenewalCause cause) {
    switch (cause) {
        case FTRUMSessionRenewalCauseInactivity:
            return FT_RUM_SESSION_START_REASON_INACTIVITY_TIMEOUT;
        case FTRUMSessionRenewalCauseMaxDuration:
            return FT_RUM_SESSION_START_REASON_MAX_DURATION;
        case FTRUMSessionRenewalCauseSamplingChange:
            return FT_RUM_SESSION_START_REASON_SAMPLING_CHANGED;
        case FTRUMSessionRenewalCauseNone:
            return FT_RUM_SESSION_START_REASON_UNKNOWN;
    }
    return FT_RUM_SESSION_START_REASON_UNKNOWN;
}

@interface FTRUMSessionHandler()<FTRUMSessionProtocol>
@property (nonatomic, strong) FTRUMContext *context;
@property (nonatomic, strong) NSDate *sessionStartTime;
@property (nonatomic, strong) NSDate *lastInteractionTime;
@property (nonatomic, strong) NSMutableArray<FTRUMHandler*> *viewHandlers;
// Only for dropped sessions. No custom properties, detail handlers or monitors.
@property (nonatomic, strong, nullable) FTRUMViewModel *unsampledView;
@property (nonatomic, assign) BOOL sampling;
@property (nonatomic, assign) BOOL sessionOnErrorSampling;
@property (nonatomic, assign) FTRUMSessionRenewalCause renewalCause;
@property (nonatomic, strong) FTRUMViewMetrics *lastViewMetrics;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSString *> *resourceViewIDs;
@property (nonatomic, strong) NSMutableSet<NSString *> *startedResourceKeys;

@end
@implementation FTRUMSessionHandler
-(instancetype)initWithModel:(FTRUMDataModel *)model dependencies:(FTRUMDependencies *)dependencies{
    self = [super init];
    if (self) {
        self.rumDependencies = dependencies;
        self.assistant = self;
        self.sessionStartTime = model.time;
        self.lastInteractionTime = self.sessionStartTime;
        self.viewHandlers = [NSMutableArray new];
        self.resourceViewIDs = [NSMutableDictionary new];
        self.startedResourceKeys = [NSMutableSet new];
        self.context = [[FTRUMContext alloc] initWithSampleRate:dependencies.sampleRate sessionOnErrorSampleRate:dependencies.sessionOnErrorSampleRate appId:dependencies.appId];
        self.context.sessionState.session_start_reason = FT_RUM_SESSION_START_REASON_SDK_INIT;
        self.appState = FTAppStateStartUp;
        self.sampling = [FTBaseInfoHandler randomSamplingWithRate:dependencies.sampleRate];
    }
    return  self;
}
-(instancetype)initWithExpiredSession:(FTRUMSessionHandler *)expiredSession time:(NSDate *)time{
    self = [super init];
    if (self) {
        self.assistant = self;
        self.rumDependencies = expiredSession.rumDependencies;
        self.sessionStartTime = time;
        self.lastInteractionTime = self.sessionStartTime;
        self.context = [[FTRUMContext alloc]initWithSampleRate:expiredSession.rumDependencies.sampleRate sessionOnErrorSampleRate:expiredSession.rumDependencies.sessionOnErrorSampleRate appId:self.rumDependencies.appId];
        FTRUMSessionRenewalCause cause = expiredSession.renewalCause;
        if (cause == FTRUMSessionRenewalCauseNone) {
            cause = [expiredSession renewalCauseAtTime:time];
        }
        self.context.sessionState.session_start_reason = FTRUMSessionStartReasonForCause(cause);
        self.sampling = [FTBaseInfoHandler randomSamplingWithRate:expiredSession.rumDependencies.sampleRate];
        self.appState = expiredSession.appState;
        self.viewHandlers = [NSMutableArray new];
        self.resourceViewIDs = [NSMutableDictionary new];
        self.startedResourceKeys = [NSMutableSet new];
        // A renewed View must publish its own link properties, even before its first write.
        self.rumDependencies.lastViewUserCustomDatas = nil;
        FTRUMViewModel *page = expiredSession.unsampledView;
        for (FTRUMViewHandler *viewHandler in expiredSession.viewHandlers) {
            if (!viewHandler.isActiveView) {
                continue;
            }
            // Synthetic views are scoped to their original session and must not affect the next one.
            if (viewHandler.fallbackView) {
                FTRUMViewModel *viewStopModel = [[FTRUMViewModel alloc]initWithViewID:viewHandler.view_id
                                                                              viewName:viewHandler.view_name
                                                                          viewReferrer:viewHandler.view_referrer];
                viewStopModel.time = time;
                viewStopModel.type = FTRUMDataViewStop;
                [viewHandler.assistant process:viewStopModel context:[[FTRUMPropertySnapshot alloc] initWithTags:nil customKeys:nil]];
                continue;
            }
            page = [[FTRUMViewModel alloc] initWithViewID:viewHandler.lifecycleViewID
                                                 viewName:viewHandler.view_name viewReferrer:viewHandler.view_referrer];
            page.time = viewHandler.viewStartTime;
            page.loading_time = viewHandler.loading_time;
            page.trackingType = viewHandler.trackingType;
        }
        if (!self.sampling && !self.sessionOnErrorSampling) {
            self.unsampledView = page;
        } else if (page) {
            NSString *lifecycleID = page.view_id;
            page.view_id = [FTBaseInfoHandler randomUUID];
            page.time = time;
            FTRUMViewHandler *renewed = [self startView:page];
            renewed.lifecycleViewID = lifecycleID;
        }
    }
    return  self;
}
-(void)setSampling:(BOOL)sampling{
    _sampling = sampling;
    [self updateWriterCacheWriterState:NO];
    FTRUMSessionState *sessionState = self.context.sessionState;
    if (!sampling) {
        float errorSampleRate = self.rumDependencies.sessionOnErrorSampleRate;
        BOOL sessionOnErrorSamplingResult = [FTBaseInfoHandler randomSamplingWithRate:errorSampleRate];
        self.sessionOnErrorSampling = sessionOnErrorSamplingResult;
        
        if (sessionOnErrorSamplingResult) {
            self.context.sessionState.sampled_for_error_session = YES;
            [self updateWriterCacheWriterState:YES];
            FTInnerLogInfo(@"[RUM] The current 'Session' is sampled on error.");
        } else {
            sessionState = nil;
            FTInnerLogInfo(@"[RUM] The current 'Session' is not sampled.");
        }
    }
    self.rumDependencies.fatalErrorContext.lastSessionState = sessionState;
}
- (void)updateWriterCacheWriterState:(BOOL)enable {
    id writer = self.rumDependencies.writer;
    if ([writer respondsToSelector:@selector(isCacheWriter:)]) {
        [writer isCacheWriter:enable];
    }
}
- (BOOL)process:(FTRUMDataModel *)model context:(nonnull FTRUMPropertySnapshot *)context{
    // Lifecycle control closes existing Views without renewing or extending the Session.
    if (model.type == FTRUMDataAppStateChange) {
        FTRUMAppStateChangeModel *change = (FTRUMAppStateChangeModel *)model;
        if (self.unsampledView && self.unsampledView.trackingType == FTRUMViewTrackingTypeAutomatic &&
            change.appState == FTRUMAppStateBackgroundOnly &&
            (!change.timeComparable || [change.time compare:self.unsampledView.time] != NSOrderedAscending)) {
            self.unsampledView = nil;
        }
        [self propagateDataToViews:model context:context];
        return YES;
    }
    if ([model isKindOfClass:FTRUMResourceModel.class]) {
        FTRUMResourceModel *resource = (FTRUMResourceModel *)model;
        resource.ownerViewID = self.resourceViewIDs[resource.identifier];
        BOOL starts = model.type == FTRUMDataResourceStart;
        if (!starts && !resource.ownerViewID) return YES;
        if (model.type == FTRUMDataResourceStart && [self.startedResourceKeys containsObject:resource.identifier]) return YES;
    }
    self.renewalCause = [self renewalCauseAtTime:model.time];
    if (self.renewalCause != FTRUMSessionRenewalCauseNone) {
        return NO;
    }
    if (model.type == FTRUMSampleRateUpdate) {
        BOOL keepSession = [self checkSessionStateForSamplingRateUpdate];
        if (!keepSession) {
            self.renewalCause = FTRUMSessionRenewalCauseSamplingChange;
        }
        return keepSession;
    }
    if (model.isUserInteraction && [model.time compare:self.lastInteractionTime] == NSOrderedDescending) {
        self.lastInteractionTime = model.time;
    }
    if (!self.sampling) {
        if(self.sessionOnErrorSampling == NO){
            [self updateUnsampledView:model];
            return YES;
        }else if(model.type == FTRUMDataError || model.type == FTRUMDataResourceError){
            long long timestamp = model.tm;
            self.context.sessionState.session_error_timestamp = timestamp;
            FTRUMViewHandler *lastViewHandler = (FTRUMViewHandler *)self.viewHandlers.lastObject;
            lastViewHandler.context.sessionState.session_error_timestamp = timestamp;
            [self.rumDependencies.fatalErrorContext setLastSessionState:self.context.sessionState];
        }
    }
    NSString *contextVisitorID = model.type == FTRUMDataWebViewJSBData ? nil : [FTVisitorIDManager sharedInstance].snapshot.value;
    [self.rumDependencies.fatalErrorContext setDynamicPropertySnapshot:context visitorIDSnapshot:contextVisitorID];
    switch (model.type) {
        case FTRUMDataViewStart:
            [self startView:model];
            break;
        case FTRUMDataViewUpdateLoadingTime:
            if(![self hasActivityView]){
                return YES;
            }
            break;
        case FTRUMDataWebViewJSBData:
            [self writeWebViewJSBData:(FTRUMWebViewData *)model context:context];
            break;
        case FTRUMDataStartAction:
        case FTRUMDataAddAction:
        case FTRUMDataError:
        case FTRUMDataLongTask:
        case FTRUMDataResourceStart:
            if ([model isKindOfClass:FTRUMResourceModel.class]) {
                FTRUMResourceModel *resource = (FTRUMResourceModel *)model;
                resource.ownerViewID = self.resourceViewIDs[resource.identifier];
            }
            if (![model isKindOfClass:FTRUMResourceModel.class] || !((FTRUMResourceModel *)model).ownerViewID) {
                [self prepareFallbackViewForModel:model context:context];
            }
            if (model.type == FTRUMDataResourceStart) {
                FTRUMResourceModel *resource = (FTRUMResourceModel *)model;
                resource.ownerViewID = resource.ownerViewID ?: [self activeViewHandler].view_id;
                if (resource.ownerViewID) self.resourceViewIDs[resource.identifier] = resource.ownerViewID;
                [self.startedResourceKeys addObject:resource.identifier];
            }
            break;
        case FTRUMDataLaunch:
            if (((FTRUMLaunchDataModel *)model).isInitialLaunchAction) {
                [self prepareApplicationLaunchFallbackForModel:model];
            } else {
                [self prepareFallbackViewForModel:model context:context];
            }
            break;
        default:
            break;
    }
    [self propagateDataToViews:model context:context];
    if (model.type == FTRUMDataResourceComplete || model.type == FTRUMDataResourceAbandon) {
        [self.resourceViewIDs removeObjectForKey:((FTRUMResourceModel *)model).identifier];
        [self.startedResourceKeys removeObject:((FTRUMResourceModel *)model).identifier];
    }
    return YES;
}

- (void)propagateDataToViews:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context {
    self.viewHandlers = [self.assistant manageChildHandlers:self.viewHandlers byPropagatingData:model context:context];
    for (FTRUMViewHandler *view in self.viewHandlers) [view refreshInteractionMetricWithContext:context];
    if(![self hasActivityView]){
        [self.rumDependencies.fatalErrorContext setLastViewContext:nil];
        self.rumDependencies.lastViewUserCustomDatas = nil;
    }
}

- (BOOL)checkSessionStateForSamplingRateUpdate{
    // 1. The previous session is being sampled; end the current session if the updated sampling rate is set to non-sampling
    if (self.sampling) {
        if (self.rumDependencies.sampleRate == 0) {
            return NO;
        }
    } else {
        // The previous session was not sampled
        // 2.1. End the current session if the updated sampling rate is set to full sampling
        if (self.rumDependencies.sampleRate == 100) {
            return NO;
        }
        // 2.2. The previous session was performing error sampling; end the current session if the updated error sampling is disabled
        if (self.sessionOnErrorSampling && self.rumDependencies.sessionOnErrorSampleRate == 0) {
            return NO;
        }
        // 2.3. The previous session was not performing error sampling; end the current session if the updated error sampling is set to full sampling
        if (!self.sessionOnErrorSampling && self.rumDependencies.sessionOnErrorSampleRate == 100) {
            return NO;
        }
    }
    return YES;
}
- (BOOL)hasActivityView{
    return [self activeViewHandler] != nil;
}
-(FTRUMViewHandler *)activeViewHandler{
    for (FTRUMViewHandler *viewHandler in [self.viewHandlers reverseObjectEnumerator]) {
        if(viewHandler.isActiveView){
            return viewHandler;
        }
    }
    return nil;
}
-(FTRUMViewHandler *)activeFallbackViewHandlerWithName:(NSString *)viewName{
    for (FTRUMViewHandler *viewHandler in [self.viewHandlers reverseObjectEnumerator]) {
        if(viewHandler.isActiveView && viewHandler.fallbackView && [viewHandler.view_name isEqualToString:viewName]){
            return viewHandler;
        }
    }
    return nil;
}
-(void)prepareFallbackViewForModel:(FTRUMDataModel *)model context:(FTRUMPropertySnapshot *)context{
    NSString *fallbackViewName = [self fallbackViewNameForModel:model];
    FTRUMViewHandler *activeViewHandler = [self activeViewHandler];
    if(!activeViewHandler){
        [self startFallbackViewWithName:fallbackViewName time:model.time];
    }else if(activeViewHandler.fallbackView && ![activeViewHandler.view_name isEqualToString:fallbackViewName]){
        [self startFallbackViewByClosingActiveFallbackWithName:fallbackViewName time:model.time context:context];
    }
}
-(void)prepareApplicationLaunchFallbackForModel:(FTRUMDataModel *)model{
    FTRUMViewHandler *applicationLaunchViewHandler = [self activeFallbackViewHandlerWithName:FTRUMFallbackViewNameApplicationLaunch];
    if (applicationLaunchViewHandler) {
        [applicationLaunchViewHandler updateViewStartTimeIfEarlierThan:model.time];
        return;
    }
    FTRUMViewHandler *activeViewHandler = [self activeViewHandler];
    FTRUMViewMetrics *precedingMetrics = self.lastViewMetrics;
    applicationLaunchViewHandler = [self startFallbackViewWithName:FTRUMFallbackViewNameApplicationLaunch time:model.time];
    applicationLaunchViewHandler.closeAfterInitialLaunchAction = activeViewHandler != nil;
    if (activeViewHandler) {
        // A late initial-launch report uses a temporary fallback alongside the
        // active page. It must not become the predecessor of the next page.
        self.lastViewMetrics = precedingMetrics;
    }
}
-(NSString *)fallbackViewNameForModel:(FTRUMDataModel *)model{
    NSString *errorSituation = model.tags[FT_KEY_ERROR_SITUATION];
    if ([errorSituation isEqualToString:FTStringFromAppState(FTAppStateStartUp)]) {
        return FTRUMFallbackViewNameApplicationLaunch;
    }
    if ([errorSituation isEqualToString:FTStringFromAppState(FTAppStateBackground)]) {
        return FTRUMFallbackViewNameBackground;
    }
    switch (self.appState) {
        case FTAppStateStartUp:
            return FTRUMFallbackViewNameApplicationLaunch;
        case FTAppStateBackground:
            return FTRUMFallbackViewNameBackground;
        default:
            return FTRUMFallbackViewNameRoot;
    }
}
-(FTRUMViewModel *)fallbackViewModelWithName:(NSString *)viewName time:(NSDate *)time{
    FTRUMViewModel *viewModel = [[FTRUMViewModel alloc]initWithViewID:[FTBaseInfoHandler randomUUID]
                                                             viewName:viewName
                                                         viewReferrer:FTRUMFallbackViewReferrerRoot];
    viewModel.time = time;
    viewModel.loading_time = @(-1);
    viewModel.type = FTRUMDataViewStart;
    return viewModel;
}
-(FTRUMViewHandler *)startFallbackViewWithName:(NSString *)viewName time:(NSDate *)time{
    return [self startFallbackViewWithModel:[self fallbackViewModelWithName:viewName time:time]];
}
-(FTRUMViewHandler *)startFallbackViewByClosingActiveFallbackWithName:(NSString *)viewName time:(NSDate *)time context:(FTRUMPropertySnapshot *)context{
    FTRUMViewModel *viewModel = [self fallbackViewModelWithName:viewName time:time];
    self.viewHandlers = [self.assistant manageChildHandlers:self.viewHandlers byPropagatingData:viewModel context:context];
    return [self startFallbackViewWithModel:viewModel];
}
-(FTRUMViewHandler *)startFallbackViewWithModel:(FTRUMViewModel *)viewModel{
    FTRUMViewHandler *viewHandler = [[FTRUMViewHandler alloc]initWithModel:viewModel context:self.context rumDependencies:self.rumDependencies needsMonitoring:NO];
    viewHandler.fallbackView = YES;
    viewHandler.isApplicationLaunchView = [viewModel.view_name isEqualToString:FTRUMFallbackViewNameApplicationLaunch];
    // A real fallback boundary breaks INV linkage; do not bridge across it.
    self.lastViewMetrics = nil;
    [self.viewHandlers addObject:viewHandler];
    return viewHandler;
}
-(FTRUMViewHandler *)startView:(FTRUMDataModel *)model{
    FTRUMViewHandler *viewHandler = [[FTRUMViewHandler alloc]initWithModel:(FTRUMViewModel *)model context:self.context rumDependencies:self.rumDependencies];
    viewHandler.previousViewMetrics = self.lastViewMetrics;
    self.lastViewMetrics = viewHandler.metrics;
    [self.viewHandlers addObject:viewHandler];
    return viewHandler;
}
- (FTRUMSessionRenewalCause)renewalCauseAtTime:(NSDate *)eventTime{
    NSDate *effectiveTime = [eventTime compare:self.lastInteractionTime] == NSOrderedAscending
        ? self.lastInteractionTime
        : eventTime;
    NSTimeInterval timeElapsedSinceLastInteraction = [effectiveTime timeIntervalSinceDate:self.lastInteractionTime];
    if (timeElapsedSinceLastInteraction >= sessionTimeoutDuration) {
        return FTRUMSessionRenewalCauseInactivity;
    }

    NSTimeInterval sessionDuration = [effectiveTime timeIntervalSinceDate:self.sessionStartTime];
    if (sessionDuration >= sessionMaxDuration) {
        return FTRUMSessionRenewalCauseMaxDuration;
    }
    return FTRUMSessionRenewalCauseNone;
}
- (void)writeWebViewJSBData:(FTRUMWebViewData *)data context:(FTRUMPropertySnapshot *)context{
    NSDictionary *sessionTag = [self.context getGlobalSessionTags];
    NSMutableDictionary *tags = [NSMutableDictionary new];
    [tags addEntriesFromDictionary:data.tags];
    [tags addEntriesFromDictionary:sessionTag];
    [tags setValue:@(YES) forKey:FT_IS_WEBVIEW];
    NSMutableDictionary *fields = [[NSMutableDictionary alloc]initWithDictionary:data.fields];
    [fields setValue:@(NO) forKey:FT_KEY_IS_ACTIVE];
    [fields addEntriesFromDictionary:self.context.sessionState.sessionFields ?: @{}];
    FTRUMWriteData *writeData = [[FTRUMWriteData alloc] initWithSource:data.measurement tags:tags fields:fields
        context:context customTagKeys:[NSSet set] customFieldKeys:data.customFieldKeys ?: [NSSet set] time:data.tm];
    [self.rumDependencies.writer writeRUMData:writeData];
}
- (void)updateUnsampledView:(FTRUMDataModel *)model {
    if (model.type == FTRUMDataViewStart) {
        FTRUMViewModel *view = (FTRUMViewModel *)model;
        FTRUMViewModel *page = [[FTRUMViewModel alloc] initWithViewID:view.view_id
                                                             viewName:view.view_name viewReferrer:view.view_referrer];
        page.time = view.time;
        page.loading_time = view.loading_time;
        page.trackingType = view.trackingType;
        self.unsampledView = page;
    } else if (model.type == FTRUMDataViewStop &&
               [self.unsampledView.view_id isEqualToString:((FTRUMViewModel *)model).view_id]) {
        self.unsampledView = nil;
    } else if (model.type == FTRUMDataViewUpdateLoadingTime) {
        self.unsampledView.loading_time = ((FTRUMViewLoadingModel *)model).duration;
    }
}
- (NSString *)currentViewLifecycleID {
    return self.unsampledView.view_id ?: self.activeViewHandler.lifecycleViewID;
}
-(NSString *)getCurrentViewID{
    FTRUMViewHandler *view = (FTRUMViewHandler *)[self.viewHandlers lastObject];
    if (view) {
        return view.context.view_id;
    }
    return nil;
}
-(NSDictionary *)getCurrentSessionInfo{
    FTRUMViewHandler *view = (FTRUMViewHandler *)[self.viewHandlers lastObject];
    if (view.isActiveView) {
        return [view.context getGlobalSessionViewActionTags];
    }
    return [self.context getGlobalSessionTags];
}
@end
