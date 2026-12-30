//
//  FTFatalErrorContext.m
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

#import "FTFatalErrorContext.h"
#import "FTPresetProperty.h"
#import "FTErrorMonitorInfo.h"
#import "FTRUMContext.h"
#import "FTInnerLog.h"
#import "FTConstants.h"

static BOOL FTDictionaryIsEqual(NSDictionary *a, NSDictionary *b) {
    if (a == b) return YES;
    if (a == nil || b == nil) return NO;
    return [a isEqualToDictionary:b];
}

static BOOL FTObjectIsEqual(id a, id b) {
    if (a == b) return YES;
    if (a == nil || b == nil) return NO;
    return [a isEqual:b];
}

@implementation FTFatalErrorContextModel
- (instancetype)initWithAppState:(nullable NSString *)appState
               lastSessionState:(nullable FTRUMSessionState *)lastSessionState
                 lastViewContext:(nullable NSDictionary *)lastViewContext
                  dynamicContext:(nullable NSDictionary *)dynamicContext
               globalAttributes:(nullable NSDictionary *)globalAttributes
               errorMonitorInfo:(nullable NSDictionary *)errorMonitorInfo {
    self = [self initWithAppState:appState lastSessionState:lastSessionState lastViewContext:lastViewContext
        dynamicPropertySnapshot:[FTRUMPropertySnapshot snapshotWithLegacyTags:dynamicContext]
        globalPropertySnapshot:[FTRUMPropertySnapshot snapshotWithLegacyTags:globalAttributes] errorMonitorInfo:errorMonitorInfo];
    if (self) {
        _dynamicContext = dynamicContext;
        _globalAttributes = globalAttributes;
    }
    return self;
}
- (instancetype)initWithAppState:(NSString *)appState
               lastSessionState:(FTRUMSessionState *)lastSessionState
                lastViewContext:(NSDictionary *)lastViewContext
        dynamicPropertySnapshot:(FTRUMPropertySnapshot *)dynamicSnapshot
         globalPropertySnapshot:(FTRUMPropertySnapshot *)globalSnapshot
               errorMonitorInfo:(NSDictionary *)errorMonitorInfo {
    if (self = [super init]) {
        _appState = [appState copy];
        _lastSessionState = lastSessionState;
        _lastViewContext = lastViewContext;
        _dynamicContext = dynamicSnapshot.tags;
        _globalAttributes = globalSnapshot.tags;
        _errorMonitorInfo = errorMonitorInfo;
        _globalPropertySnapshot = globalSnapshot;
        _dynamicPropertySnapshot = dynamicSnapshot;
    }
    return self;
}

- (instancetype)initWithDict:(NSDictionary *)dict {
    if (!dict) {
        return nil;
    }
    NSString *appState = [dict valueForKey:@"appState"];
    NSDictionary *lastViewContext = [dict valueForKey:@"lastViewContext"];
    FTRUMSessionState *lastSessionState = [[FTRUMSessionState alloc] initWithDict:[dict valueForKey:@"lastSessionState"]];
    NSDictionary *globalAttributes = [dict valueForKey:@"globalAttributes"];
    NSDictionary *errorMonitorInfo = [dict valueForKey:@"errorMonitorInfo"];
    NSDictionary *dynamicContext = [dict valueForKey:@"dynamicContext"];
        
    FTRUMPropertySnapshot *globalSnapshot = dict[@"globalCustomKeys"]
        ? [[FTRUMPropertySnapshot alloc] initWithTags:globalAttributes customKeys:FTRUMDecodeCustomKeys(dict[@"globalCustomKeys"])]
        : [FTRUMPropertySnapshot snapshotWithLegacyTags:globalAttributes];
    FTRUMPropertySnapshot *dynamicSnapshot = dict[@"dynamicCustomKeys"]
        ? [[FTRUMPropertySnapshot alloc] initWithTags:dynamicContext customKeys:FTRUMDecodeCustomKeys(dict[@"dynamicCustomKeys"])]
        : [FTRUMPropertySnapshot snapshotWithLegacyTags:dynamicContext];
    self = [self initWithAppState:appState lastSessionState:lastSessionState lastViewContext:lastViewContext
        dynamicPropertySnapshot:dynamicSnapshot globalPropertySnapshot:globalSnapshot errorMonitorInfo:errorMonitorInfo];
    if (self) {
        _dynamicContext = dynamicContext;
        _globalAttributes = globalAttributes;
        // Only trust known keys from saved incidents. Never fill gaps from the current user.
        NSDictionary *saved = dict[@"metricTags"];
        if ([saved isKindOfClass:NSDictionary.class]) {
            NSMutableDictionary *tags = [NSMutableDictionary dictionary];
            for (NSString *key in @[FT_APP_ID, FT_ENV, FT_VERSION, FT_KEY_SERVICE, FT_COMMON_PROPERTY_OS,
                                    FT_COMMON_PROPERTY_OS_VERSION, FT_COMMON_PROPERTY_DEVICE_UUID, FT_USER_ID, @"platform"]) {
                if ([saved[key] isKindOfClass:NSString.class]) tags[key] = saved[key];
            }
            _metricTags = [tags copy];
        }
        if ([dict[@"metricFreezeThresholdNs"] isKindOfClass:NSNumber.class])
            _metricFreezeThresholdNs = [dict[@"metricFreezeThresholdNs"] longLongValue];
    }
    return self;
}
- (NSDictionary *)toDictionary {
    NSMutableDictionary *dict = [NSMutableDictionary new];
    dict[@"metricTags"] = self.metricTags;
    if (self.metricFreezeThresholdNs > 0) dict[@"metricFreezeThresholdNs"] = @(self.metricFreezeThresholdNs);
    if (!self.lastSessionState) {
        // Unsampled incidents need no view, customer context or session identity.
        dict[@"appState"] = self.appState;
        return [dict copy];
    }
    dict[@"globalCustomKeys"] = self.globalPropertySnapshot.customKeys.allObjects ?: @[];
    dict[@"dynamicCustomKeys"] = self.dynamicPropertySnapshot.customKeys.allObjects ?: @[];
    [dict setValue:self.lastViewContext forKey:@"lastViewContext"];
    [dict setValue:self.lastSessionState ? [self.lastSessionState toDictionary] : nil forKey:@"lastSessionState"];
    [dict setValue:self.appState forKey:@"appState"];
    [dict setValue:self.globalAttributes forKey:@"globalAttributes"];
    [dict setValue:self.errorMonitorInfo forKey:@"errorMonitorInfo"];
    [dict setValue:self.dynamicContext forKey:@"dynamicContext"];
    return [dict copy];
}

@end

@interface FTFatalErrorContext ()
@property (nonatomic, strong) FTRUMPropertySnapshot *dynamicBaseSnapshot;
@property (nonatomic, copy, nullable) NSString *dynamicVisitorID;
@property (nonatomic, strong) FTRUMPropertySnapshot *globalPropertySnapshot;
@property (nonatomic, strong) FTRUMPropertySnapshot *dynamicPropertySnapshot;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, weak, nullable) id<FTErrorMonitorInfoProvider> provider;

@property (nonatomic, copy, nullable) NSString *appState;
@property (nonatomic, strong, nullable) FTRUMSessionState *lastSessionState;
@property (nonatomic, strong, nullable) NSDictionary *lastViewContext;
@property (nonatomic, strong, nullable) NSDictionary *dynamicContext;
@property (nonatomic, strong, nullable) NSDictionary *globalAttributes;
@property (nonatomic, strong, nullable) NSDictionary *errorMonitorInfo;
@end
@implementation FTFatalErrorContext
- (instancetype)init{
    return [self initWithErrorInfoProvider:nil];
}
-(instancetype)initWithErrorInfoProvider:(id<FTErrorMonitorInfoProvider>)provider{
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.ft.error-context",DISPATCH_QUEUE_SERIAL);
        _globalPropertySnapshot = [[FTPresetProperty sharedInstance] rumPropertySnapshot];
        _globalAttributes = _globalPropertySnapshot.tags;
        _provider = provider;
    }
    return self;
}

- (void)setAppState:(nullable NSString *)appState {
    NSString *appStateCopy = [appState copy];
    dispatch_async(self.queue, ^{
        @try {
            if (FTObjectIsEqual(self.appState, appStateCopy)) return;
            self->_appState = appStateCopy;
            [self triggerChangeCallbackIfNeeded];
        } @catch (NSException *exception) {
            FTInnerLogError(@"setAppState exception: %@", exception);
        }
    });
}
-(void)setLastSessionState:(FTRUMSessionState *)lastSessionState{
    FTRUMSessionState *snapshot = [lastSessionState copy];
    dispatch_async(self.queue, ^{
        @try {
            if (FTObjectIsEqual(self.lastSessionState, snapshot)) return;
            // Publish the session and its View together. Same-session error updates keep the View.
            if (!FTObjectIsEqual(self.lastSessionState.session_id, snapshot.session_id)) {
                self->_lastViewContext = nil;
            }
            self->_lastSessionState = snapshot;
            [self triggerChangeCallbackIfNeeded];
        } @catch (NSException *exception) {
            FTInnerLogError(@"setLastSessionState exception: %@", exception);
        }
    });
}
-(void)setErrorMonitorInfo:(NSDictionary *)errorMonitorInfo{
    dispatch_async(self.queue, ^{
        @try {
            if (!FTDictionaryIsEqual(self.errorMonitorInfo,errorMonitorInfo)) {
                self->_errorMonitorInfo = errorMonitorInfo;
                [self triggerChangeCallbackIfNeeded];
            }
        } @catch (NSException *exception) {
            FTInnerLogError(@"setErrorMonitorInfo exception: %@", exception);
        }
    });
}
-(void)setDynamicContext:(NSDictionary *)dynamicContext {
    [self setDynamicPropertySnapshot:[FTRUMPropertySnapshot snapshotWithLegacyTags:dynamicContext]];
}
- (void)setDynamicPropertySnapshot:(FTRUMPropertySnapshot *)snapshot {
    [self setDynamicPropertySnapshot:snapshot visitorIDSnapshot:nil];
}
- (void)setDynamicPropertySnapshot:(FTRUMPropertySnapshot *)snapshot visitorIDSnapshot:(NSString *)visitorID {
    NSString *capturedVisitorID = [visitorID copy];
    dispatch_async(self.queue, ^{
        @try {
            if (self.dynamicBaseSnapshot == snapshot && FTObjectIsEqual(self.dynamicVisitorID, capturedVisitorID)) return;
            self.dynamicBaseSnapshot = snapshot;
            self.dynamicVisitorID = capturedVisitorID;
            FTRUMPropertySnapshot *historical = capturedVisitorID.length > 0
                ? [snapshot snapshotBySettingSystemValue:capturedVisitorID forKey:FT_VISITOR_ID] : snapshot;
            if (self->_dynamicPropertySnapshot == historical) return;
            if (FTDictionaryIsEqual(self.dynamicContext, historical.tags) &&
                [self.dynamicPropertySnapshot.customKeys isEqualToSet:historical.customKeys]) return;
            self->_dynamicPropertySnapshot = historical;
            self->_dynamicContext = historical.tags;
            [self triggerChangeCallbackIfNeeded];
        } @catch (NSException *exception) {
            FTInnerLogError(@"setDynamicContext exception: %@", exception);
        }
    });
}
-(void)setLastViewContext:(NSDictionary *)lastViewContext{
    dispatch_async(self.queue, ^{
        @try {
            if (!FTDictionaryIsEqual(self.lastViewContext,lastViewContext)) {
                self->_lastViewContext = lastViewContext;
                [self triggerChangeCallbackIfNeeded];
            }
        } @catch (NSException *exception) {
            FTInnerLogError(@"setLastViewContext exception: %@", exception);
        }
    });
}
- (FTFatalErrorContextModel *)currentContextModel {
    __block FTFatalErrorContextModel *model = nil;
    dispatch_sync(self.queue, ^{
        @try {
            model = [[FTFatalErrorContextModel alloc] initWithAppState:self.appState
                                                      lastSessionState:self.lastSessionState
                                                       lastViewContext:self.lastViewContext
                                               dynamicPropertySnapshot:self.dynamicPropertySnapshot
                                                globalPropertySnapshot:self.globalPropertySnapshot
                                                      errorMonitorInfo:self.lastSessionState ? [self.provider errorMonitorInfo] : nil];
            model.metricTags = self.metricTags;
            model.metricFreezeThresholdNs = self.metricFreezeThresholdNs;
        } @catch (NSException *exception) {
            FTInnerLogError(@"currentContextModel exception: %@", exception);
        }
    });
    return model;
}
- (void)publishCurrentContext {
    dispatch_async(self.queue, ^{ [self triggerChangeCallbackIfNeeded]; });
}
- (void)updateMetricTags:(NSDictionary *)tags {
    NSDictionary *snapshot = [tags copy];
    dispatch_async(self.queue, ^{
        if (FTDictionaryIsEqual(self.metricTags, snapshot)) return;
        self.metricTags = snapshot;
        [self triggerChangeCallbackIfNeeded];
    });
}
// call in async queue
- (void)triggerChangeCallbackIfNeeded{
    @try {
        FTCrashContextChange publish = self.onChange;
        if (publish) {
            FTFatalErrorContextModel *model = [[FTFatalErrorContextModel alloc] initWithAppState:self.appState
                                                                                lastSessionState:self.lastSessionState
                                                                                 lastViewContext:self.lastViewContext
                                                                         dynamicPropertySnapshot:self.dynamicPropertySnapshot
                                                                          globalPropertySnapshot:self.globalPropertySnapshot
                                                                                errorMonitorInfo:self.errorMonitorInfo];
            model.metricTags = self.metricTags;
            publish([model toDictionary]);
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"triggerChangeCallbackIfNeeded exception: %@", exception);
    }
}

@end
