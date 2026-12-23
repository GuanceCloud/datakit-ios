//
//  FTRecordingCoordinator.m
//  SessionReplay
//
//  Created by hulilei on 2026/6/4.
//
/*
 * This file is licensed under the Apache License Version 2.0.
 * This file contains software derived from software developed at Datadog (https://www.datadoghq.com/).
 * Copyright 2019-Present Datadog, Inc.
 *
 * Modifications Copyright 2021 Shanghai Guance Information Technology Co., Ltd.
 * This file has been translated/adapted to Objective-C with project-specific changes.
 */

#import <TargetConditionals.h>
#if TARGET_OS_IOS || TARGET_OS_OSX

#import "FTRecordingCoordinator.h"
#import "FTRecorder.h"
#import "FTSessionReplayConfig+Private.h"
#import "FTSessionReplayCoreImports.h"
#import "FTSessionReplayTouches.h"
#import "FTScheduler.h"
#import "FTViewAttributes.h"

static NSString * const FTDefaultExternalRecorderOwner = @"external";

static FTTrackingConsent FTTrackingConsentFromSampleState(FTRecordingSampleState sampleState) {
    switch (sampleState) {
        case FTRecordingSampleStateNormal:
            return FTTrackingConsentGranted;
        case FTRecordingSampleStateError:
            return FTTrackingConsentErrorSampled;
        case FTRecordingSampleStateNone:
            return FTTrackingConsentNotGranted;
    }
}

@interface FTRecordingCoordinator()
@property (nonatomic, strong) FTSessionReplayConfig *config;
@property (nonatomic, strong) FTSessionReplayTouches *touches;
@property (atomic, strong, nullable) NSDictionary *currentRUMContext;
@property (atomic, strong, nullable) NSDictionary *bindInfo;
@property (nonatomic, assign) FTRecordingSampleState sampleState;
@property (atomic, assign) BOOL recordingEnabled;
@property (nonatomic, copy, nullable) NSString *externalReplayViewID;
@property (atomic, assign) BOOL invalidated;
@property (nonatomic, copy, nullable) FTTrackingConsentChanged trackingConsentDidChange;
@property (nonatomic, strong) dispatch_queue_t processorsQueue;
@property (nonatomic, strong) NSMutableSet<NSString *> *activeExternalRecorderOwners;
#if TARGET_OS_IOS
// A claim can end before main observes it. Keep admission closed until main resets both monitors.
@property (nonatomic, assign) BOOL nativeMonitoringResetPending;
#endif
@end

@implementation FTRecordingCoordinator
@synthesize sampleState = _sampleState;

- (instancetype)initWithConfig:(FTSessionReplayConfig *)config
               processorsQueue:(dispatch_queue_t)processorsQueue
                     scheduler:(id<FTScheduler>)scheduler
                       touches:(FTSessionReplayTouches *)touches
      trackingConsentDidChange:(nullable FTTrackingConsentChanged)trackingConsentDidChange{
    self = [super init];
    if (self) {
        _config = config;
        _processorsQueue = processorsQueue;
        _touches = touches;
        _recordingEnabled = config.startRecordingImmediately;
        _sampleState = FTRecordingSampleStateNone;
        _trackingConsentDidChange = [trackingConsentDidChange copy];
        _activeExternalRecorderOwners = [NSMutableSet set];
        __weak typeof(self) weakSelf = self;
        _touches.collectionAllowed = ^BOOL{
#if TARGET_OS_IOS
            return [weakSelf canCaptureNativeViews];
#else
            return !weakSelf.invalidated && weakSelf.recordingEnabled;
#endif
        };
        [self setScheduler:scheduler];
#if TARGET_OS_OSX
        // Replay startup may hold its lifecycle lock on a background thread.
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.invalidated) return;
            [strongSelf.touches startMonitoringMouseEvents];
        });
#endif
    }
    return self;
}

- (void)setScheduler:(id<FTScheduler>)scheduler{
    _scheduler = scheduler;
    __weak typeof(self) weakSelf = self;
    [_scheduler scheduleWithOperation:^{
        [weakSelf captureNextRecord];
    }];
}

- (FTRecordingSampleState)sampleState{
    @synchronized (self) {
        return _sampleState;
    }
}

- (FTTrackingConsent)trackingConsent{
    return self.invalidated ? FTTrackingConsentNotGranted : FTTrackingConsentFromSampleState(self.sampleState);
}

- (void)setSampleState:(FTRecordingSampleState)sampleState{
    FTTrackingConsentChanged trackingConsentDidChange = nil;
    FTTrackingConsent trackingConsent = FTTrackingConsentNotGranted;
    @synchronized (self) {
        if (self.invalidated || _sampleState == sampleState) {
            return;
        }
        _sampleState = sampleState;
        trackingConsent = FTTrackingConsentFromSampleState(sampleState);
        trackingConsentDidChange = [self.trackingConsentDidChange copy];
    }
    if (trackingConsentDidChange) {
        trackingConsentDidChange(trackingConsent);
    }
}

// Called on the scheduler queue (main) under the coordinator lock.
- (void)updateNativeMonitoringForExplicitStart:(BOOL)explicitStart {
    BOOL interrupted = NO;
#if TARGET_OS_IOS
    interrupted = _nativeMonitoringResetPending;
    _nativeMonitoringResetPending = NO;
#endif
    BOOL eligible = [self canCaptureNativeViews];
    // Starting while ineligible changes intent only.
    if (explicitStart && !eligible && !interrupted) return;
    if (!eligible || interrupted) {
        [self.scheduler stop];
#if TARGET_OS_IOS
        [self.touches stopMonitoringTouches];
#else
        [self.touches reset];
#endif
    }
    if (eligible) {
        if (explicitStart || interrupted) [self.recorder forceFullSnapshot];
#if TARGET_OS_IOS
        [self.touches startMonitoringTouches];
#endif
        [self.scheduler start];
    }
}

- (void)startRecording {
    __weak typeof(self) weakSelf = self;
    [self.scheduler.queue run:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        @synchronized (strongSelf) {
            if (strongSelf.invalidated || strongSelf.recordingEnabled) return;
            strongSelf.recordingEnabled = YES;
            [strongSelf updateNativeMonitoringForExplicitStart:YES];
            [strongSelf updateHasReplay];
        }
    }];
}

- (void)stopRecording {
    __weak typeof(self) weakSelf = self;
    [self.scheduler.queue run:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        @synchronized (strongSelf) {
            if (strongSelf.invalidated || !strongSelf.recordingEnabled) return;
            strongSelf.recordingEnabled = NO;
            [strongSelf updateNativeMonitoringForExplicitStart:NO];
            [strongSelf updateHasReplay];
        }
    }];
}

- (void)invalidate {
    @synchronized (self) {
        if (self.invalidated) return;
        self.invalidated = YES;
        self.recordingEnabled = NO;
    }
    [self updateHasReplay];
    [self.scheduler.queue run:^{
        [self.scheduler stop];
        if ([self.scheduler respondsToSelector:@selector(shutdown)]) [self.scheduler shutdown];
        [self.touches shutdown];
        self.touches = nil;
        self.recorder = nil;
        self.currentRUMContext = nil;
        self.bindInfo = nil;
        @synchronized (self.activeExternalRecorderOwners) {
            [self.activeExternalRecorderOwners removeAllObjects];
        }
    }];
}

- (void)handleRUMContextMessage:(NSDictionary *)message{
    __weak typeof(self) weakSelf = self;
    [self.scheduler.queue run:^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (strongSelf.invalidated || [strongSelf.currentRUMContext isEqualToDictionary:message]) return;
        [strongSelf onRUMContextChanged:message];
    }];
}

- (void)handleSampleRateUpdate{
    __weak typeof(self) weakSelf = self;
    [self.scheduler.queue run:^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.invalidated) return;
        [strongSelf evaluateRecordingConditionsForSamplingRateUpdate];
    }];
}

- (void)requestSnapshot {
    __weak typeof(self) weakSelf = self;
    [self.scheduler.queue run:^{
        [weakSelf captureNextRecord];
    }];
}

- (BOOL)canCaptureNativeViews {
    @synchronized (self) {
#if TARGET_OS_IOS
        if (_nativeMonitoringResetPending) return NO;
#endif
        return !self.invalidated && self.recordingEnabled && self.recorder &&
            _sampleState != FTRecordingSampleStateNone && !self.config.externalRecorderMode && ![self isExternalRecorderActive];
    }
}

- (void)captureNextRecord{
    if (![self canCaptureNativeViews]) return;
    @try {
        NSDictionary *rumContext = [self.currentRUMContext copy];
        NSString *viewID = rumContext[FT_KEY_VIEW_ID];
        if (viewID.length == 0 || [rumContext[FT_APP_ID] length] == 0 ||
            [rumContext[FT_RUM_KEY_SESSION_ID] length] == 0 || !self.recorder) {
            return;
        }
        FTSRContext *context = [[FTSRContext alloc]init];
        context.sessionID = rumContext[FT_RUM_KEY_SESSION_ID];
        context.viewID = viewID;
        context.viewPath = rumContext[FT_KEY_VIEW_NAME];
        context.applicationID = rumContext[FT_APP_ID];
        context.date = [NSDate date];
        context.imagePrivacy = self.config.imagePrivacy;
        context.touchPrivacy = self.config.touchPrivacy;
        context.textAndInputPrivacy = self.config.textAndInputPrivacy;
        context.bindInfo = self.bindInfo;
        [self.recorder taskSnapShot:context touchSnapshot:[self.touches takeTouchSnapshotWithContext:context]];
    } @catch (NSException *exception) {
        FTInnerLogError(@"[session-replay] EXCEPTION: %@", exception.description);
    }
}

- (void)onRUMContextChanged:(NSDictionary *)context{
    NSDictionary *rumContext = [self.currentRUMContext copy];
    if ([context[FT_RUM_KEY_SESSION_ID] length] == 0) {
        self.sampleState = FTRecordingSampleStateNone;
    } else if(rumContext == nil || ![context[FT_RUM_KEY_SESSION_ID] isEqualToString:rumContext[FT_RUM_KEY_SESSION_ID]]){
        [self updateSamplingStatusWithRUMContext:context];
    }
    [self checkLinkRumKeys:context];
    @synchronized (self) {
        if (![self.externalReplayViewID isEqualToString:context[FT_KEY_VIEW_ID]]) self.externalReplayViewID = nil;
        self.currentRUMContext = [context copy];
    }
    [self evaluateRecordingConditions];
}

- (void)updateSamplingStatusWithRUMContext:(NSDictionary *)context{
    BOOL isErrorSession = [context[FT_RUM_KEY_SAMPLED_FOR_ERROR_SESSION] boolValue];
    BOOL isNormalSampled = [FTBaseInfoHandler randomSamplingWithRate:self.config.sessionReplaySamplingRate];
    BOOL isErrorSampled = isNormalSampled ? NO : [FTBaseInfoHandler randomSamplingWithRate:self.config.sessionReplayOnErrorSamplingRate];

    BOOL needSampleForErrorReplay = (isErrorSession && isNormalSampled) || isErrorSampled;

    FTRecordingSampleState sampleState = needSampleForErrorReplay ? FTRecordingSampleStateError
                                      : (isNormalSampled ? FTRecordingSampleStateNormal : FTRecordingSampleStateNone);
    self.sampleState = sampleState;
}

- (void)checkLinkRumKeys:(NSDictionary *)rumContext{
    self.bindInfo = nil;
    NSDictionary *bindInfo = rumContext[FT_LINK_RUM_KEYS];
    if (bindInfo) {
        NSArray *whiteLists = self.config.enableLinkRUMKeys;
        if (whiteLists.count>0) {
            NSMutableDictionary *infoDict = [[NSMutableDictionary alloc]init];
            NSEnumerator *en = [whiteLists objectEnumerator];
            NSString *key;
            while ((key = en.nextObject) != nil) {
                [infoDict setValue:bindInfo[key] forKey:key];
            }
            self.bindInfo = [infoDict copy];
        }
    }
}

- (void)evaluateRecordingConditions{
    [self.scheduler.queue run:^{
    @synchronized (self) {
        if (self.invalidated) return;
        [self updateNativeMonitoringForExplicitStart:NO];
        [self updateHasReplay];
    }
    }];
}

- (void)setExternalHasReplay:(BOOL)hasReplay forViewID:(NSString *)viewID {
    @synchronized (self) {
        if (self.invalidated || ![viewID isEqualToString:self.currentRUMContext[FT_KEY_VIEW_ID]]) return;
        self.externalReplayViewID = hasReplay ? viewID : nil;
        [self updateHasReplay];
    }
}

- (void)setExternalRecorderActive:(BOOL)active{
    [self setExternalRecorderActive:active forOwner:FTDefaultExternalRecorderOwner];
}

- (void)setExternalRecorderActive:(BOOL)active forOwner:(NSString *)owner{
    if (self.invalidated) return;
    NSString *normalizedOwner = [owner stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (normalizedOwner.length == 0) {
        FTInnerLogError(@"[session-replay] External recorder owner must not be empty.");
        return;
    }

    BOOL wasActive = NO;
    BOOL isActive = NO;
    @synchronized (self) {
        if (self.invalidated) return;
        @synchronized (self.activeExternalRecorderOwners) {
            wasActive = self.activeExternalRecorderOwners.count > 0;
            if (active) [self.activeExternalRecorderOwners addObject:normalizedOwner];
            else [self.activeExternalRecorderOwners removeObject:normalizedOwner];
            isActive = self.activeExternalRecorderOwners.count > 0;
#if TARGET_OS_IOS
            if (!wasActive && isActive) _nativeMonitoringResetPending = YES;
#endif
            if (wasActive && !isActive) self.externalReplayViewID = nil;
        }
    }
    if (wasActive == isActive) {
        return;
    }
    if (!isActive && [self canCaptureNativeViews]) {
        [self.recorder forceFullSnapshot];
    }
    [self evaluateRecordingConditions];
}

- (BOOL)isExternalRecorderActive{
    @synchronized (self.activeExternalRecorderOwners) {
        return self.activeExternalRecorderOwners.count > 0;
    }
}

- (void)evaluateRecordingConditionsForSamplingRateUpdate{
    [self.config mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];
    BOOL needUpdate = NO;
    FTRecordingSampleState sampleState = self.sampleState;

    if (sampleState != FTRecordingSampleStateNone) {
        if (self.config.sessionReplaySamplingRate == 0 && self.config.sessionReplayOnErrorSamplingRate == 0) {
            needUpdate = YES;
        }
        if (sampleState == FTRecordingSampleStateError && self.config.sessionReplaySamplingRate == 100) {
            needUpdate = YES;
        }
    } else {
        if (self.config.sessionReplaySamplingRate == 100 || self.config.sessionReplayOnErrorSamplingRate == 100) {
            needUpdate = YES;
        }
    }

    if (needUpdate) {
        [self updateSamplingStatusWithRUMContext:[self.currentRUMContext copy]];
        [self evaluateRecordingConditions];
    }
}

- (NSDictionary *)currentSamplingContext {
    FTRecordingSampleState sampleState = self.sampleState;
    // External recorders use the session sample even when native recording is paused.
    BOOL sampled = !self.invalidated && sampleState != FTRecordingSampleStateNone;
    return @{
        @"sampled": @(sampled),
        FT_RUM_SESSION_REPLAY_SAMPLE_RATE:@(self.config.sessionReplaySamplingRate),
        FT_RUM_SESSION_REPLAY_ON_ERROR_SAMPLE_RATE:@(self.config.sessionReplayOnErrorSamplingRate),
        FT_RUM_KEY_SAMPLED_FOR_ERROR_REPLAY:@(sampleState == FTRecordingSampleStateError)
    };
}

- (void)updateHasReplay {
    @synchronized (self) {
        NSMutableDictionary *message = [[self currentSamplingContext] mutableCopy];
        NSString *viewID = self.currentRUMContext[FT_KEY_VIEW_ID];
        BOOL recording = [message[@"sampled"] boolValue] && viewID.length &&
            ([self canCaptureNativeViews] || [self.externalReplayViewID isEqualToString:viewID]);
        message[FT_SESSION_HAS_REPLAY] = @(recording);
        message[FT_KEY_VIEW_ID] = viewID;
        [FTModuleManager.sharedInstance postMessageWithKey:FTMessageKeySessionHasReplay message:[message copy]];
    }
}

@end

#endif
