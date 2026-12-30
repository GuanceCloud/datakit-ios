//
//  FTRemoteConfigModel.m
//  FTMobileSDK
//
//  Created by hulilei on 2025/12/23.
//  Copyright 2025 Shanghai Guance Information Technology Co., Ltd.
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

#import "FTRemoteConfigModel.h"
#import "FTRemoteConfigModel+Private.h"
#import "FTJSONUtil.h"
#include <math.h>

#define isNSNumber(obj) (obj && [obj isKindOfClass:[NSNumber class]])
#define isNSString(obj) (obj && [obj isKindOfClass:[NSString class]])

#define SetNumberFromDict(obj, key, prop) do { \
    id val = obj[key]; \
    if (isNSNumber(val)) prop = val; \
} while (0)

#define SetStringFromDict(obj, key, prop) do { \
    id val = obj[key]; \
    if (isNSString(val)) prop = val; \
} while (0)

static BOOL FTIsRemoteSamplingNumberValid(NSNumber *value, double maximum) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
        return NO;
    }
    double rate = value.doubleValue;
    return isfinite(rate) && rate >= 0.0 && rate <= maximum;
}

static void FTNormalizeRemoteSamplingPair(NSMutableDictionary *dict,
                                          NSDictionary *rawContext,
                                          BOOL includeRawContext,
                                          NSString *newKey,
                                          NSNumber *newValue,
                                          NSNumber *previousNewValue,
                                          NSString *legacyKey,
                                          NSNumber *legacyValue,
                                          NSNumber *previousLegacyValue) {
    BOOL newPresent = newValue != nil || (includeRawContext && rawContext[newKey] != nil);
    BOOL legacyPresent = legacyValue != nil || (includeRawContext && rawContext[legacyKey] != nil);

    [dict removeObjectForKey:newKey];
    [dict removeObjectForKey:legacyKey];

    if (newPresent) {
        if (FTIsRemoteSamplingNumberValid(newValue, 100.0)) {
            dict[newKey] = newValue;
            if (legacyPresent && FTIsRemoteSamplingNumberValid(legacyValue, 1.0)) {
                dict[legacyKey] = legacyValue;
            }
            return;
        }
    } else if (legacyPresent && FTIsRemoteSamplingNumberValid(legacyValue, 1.0)) {
        dict[legacyKey] = legacyValue;
        return;
    } else if (!legacyPresent) {
        return;
    }

    if (FTIsRemoteSamplingNumberValid(previousNewValue, 100.0)) {
        dict[newKey] = previousNewValue;
        if (FTIsRemoteSamplingNumberValid(previousLegacyValue, 1.0)) {
            dict[legacyKey] = previousLegacyValue;
        }
    } else if (FTIsRemoteSamplingNumberValid(previousLegacyValue, 1.0)) {
        dict[legacyKey] = previousLegacyValue;
    }
}

NSString * const FT_R_ENV = @"env";
NSString * const FT_R_SERVICE_NAME = @"serviceName";
NSString * const FT_R_AUTO_SYNC = @"autoSync";
NSString * const FT_R_COMPRESS_INTAKE_REQUESTS = @"compressIntakeRequests";
NSString * const FT_R_SYNC_PAGE_SIZE = @"syncPageSize";
NSString * const FT_R_SYNC_SLEEP_TIME = @"syncSleepTime";

NSString * const FT_R_RUM_SAMPLERATE = @"rumSampleRate";
NSString * const FT_R_RUM_SAMPLING_RATE = @"sessionSamplingRate";
NSString * const FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE = @"rumSessionOnErrorSampleRate";
NSString * const FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE = @"sessionOnErrorSamplingRate";
NSString * const FT_R_RUM_ENABLE_TRACE_USER_ACTION = @"rumEnableTraceUserAction";
NSString * const FT_R_RUM_ENABLE_TRACE_USER_VIEW = @"rumEnableTraceUserView";
NSString * const FT_R_RUM_ENABLE_TRACE_USER_RESOURCE = @"rumEnableTraceUserResource";
NSString * const FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE = @"rumEnableTraceURLConnectionResource";
NSString * const FT_R_RUM_ENABLE_RESOURCE_HOST_IP = @"rumEnableResourceHostIP";
NSString * const FT_R_RUM_ENABLE_TRACE_APP_FREEZE = @"rumEnableTrackAppUIBlock";
NSString * const FT_R_RUM_FREEZE_DURATION_MS = @"rumBlockDurationMs";
NSString * const FT_R_RUM_ENABLE_TRACK_APP_CRASH = @"rumEnableTrackAppCrash";
NSString * const FT_R_RUM_ENABLE_TRACK_APP_ANR = @"rumEnableTrackAppANR";
NSString * const FT_R_RUM_ENABLE_TRACE_WEBVIEW = @"rumEnableTraceWebView";
NSString * const FT_R_RUM_ALLOW_WEBVIEW_HOST = @"rumAllowWebViewHost";

NSString * const FT_R_TRACE_SAMPLERATE = @"traceSampleRate";
NSString * const FT_R_TRACE_SAMPLING_RATE = @"traceSamplingRate";
NSString * const FT_R_TRACE_ENABLE_AUTO_TRACE = @"traceEnableAutoTrace";
NSString * const FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION = @"traceEnableAutoTraceURLConnection";
NSString * const FT_R_TRACE_TRACE_TYPE = @"traceType";

NSString * const FT_R_LOG_SAMPLERATE = @"logSampleRate";
NSString * const FT_R_LOG_SAMPLING_RATE = @"logSamplingRate";
NSString * const FT_R_LOG_LEVEL_FILTERS = @"logLevelFilters";
NSString * const FT_R_LOG_ENABLE_CUSTOM_LOG = @"logEnableCustomLog";
NSString * const FT_R_LOG_ENABLE_WEBVIEW_LOG = @"logEnableWebViewLog";

static NSString * const FT_R_METRICS_SAMPLING_RATE = @"metricsSamplingRate";

NSString * const FT_R_SR_SAMPLERATE = @"sessionReplaySampleRate";
NSString * const FT_R_SR_SAMPLING_RATE = @"sessionReplaySamplingRate";
NSString * const FT_R_SR_ON_ERROR_SAMPLE_RATE = @"sessionReplayOnErrorSampleRate";
NSString * const FT_R_SR_ON_ERROR_SAMPLING_RATE = @"sessionReplayOnErrorSamplingRate";

NSString * const FT_MD5 = @"MD5";

@interface FTRemoteConfigModel()
@property (nonatomic, copy, readwrite, nullable) NSString *md5Str;
@property (nonatomic, strong, readwrite, nullable) NSDictionary *context;
@property (nonatomic, strong, nullable) NSNumber *rumSampleRate;
@property (nonatomic, strong, nullable) NSNumber *rumSessionOnErrorSampleRate;
@property (nonatomic, strong, nullable) NSNumber *traceSampleRate;
@property (nonatomic, strong, nullable) NSNumber *logSampleRate;
@property (nonatomic, strong, nullable) NSNumber *sessionReplaySampleRate;
@property (nonatomic, strong, nullable) NSNumber *sessionReplayOnErrorSampleRate;

@end
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
@implementation FTRemoteConfigModel

- (instancetype)initWithDict:(NSDictionary *)dict md5:(NSString *)md5{
    NSMutableDictionary *context = [NSMutableDictionary dictionary];
    [context setValue:md5 forKey:FT_MD5];
    [context addEntriesFromDictionary:dict];
    return [self initWithDict:context];
}
- (instancetype)initWithDict:(NSDictionary *)dict{
    self = [super init];
    if (self) {
        if (dict) {
            [self paras:dict];
        }else{
            return nil;
        }
    }
    return self;
}
- (void)paras:(NSDictionary *)dict{
    self.context = [dict copy];
    // ---- CORE ----
    SetStringFromDict(dict,FT_R_ENV,self.env);
    SetStringFromDict(dict,FT_R_SERVICE_NAME,self.serviceName);
    SetNumberFromDict(dict,FT_R_AUTO_SYNC,self.autoSync);
    SetNumberFromDict(dict,FT_R_COMPRESS_INTAKE_REQUESTS,self.compressIntakeRequests);
    SetNumberFromDict(dict,FT_R_SYNC_PAGE_SIZE,self.syncPageSize);
    SetNumberFromDict(dict,FT_R_SYNC_SLEEP_TIME,self.syncSleepTime);

    // ---- RUM ----
    SetNumberFromDict(dict,FT_R_RUM_SAMPLING_RATE,self.sessionSamplingRate);
    SetNumberFromDict(dict,FT_R_RUM_SAMPLERATE,self.rumSampleRate);
    SetNumberFromDict(dict,FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE,self.sessionOnErrorSamplingRate);
    SetNumberFromDict(dict,FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE,self.rumSessionOnErrorSampleRate);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACE_USER_ACTION,self.rumEnableTraceUserAction);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACE_USER_VIEW,self.rumEnableTraceUserView);    
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACE_USER_RESOURCE,self.rumEnableTraceUserResource);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE,self.rumEnableTraceURLConnectionResource);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_RESOURCE_HOST_IP,self.rumEnableResourceHostIP);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACE_APP_FREEZE,self.rumEnableTrackAppUIBlock);
    SetNumberFromDict(dict,FT_R_RUM_FREEZE_DURATION_MS,self.rumBlockDurationMs);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACK_APP_CRASH,self.rumEnableTrackAppCrash);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACK_APP_ANR,self.rumEnableTrackAppANR);
    SetNumberFromDict(dict,FT_R_RUM_ENABLE_TRACE_WEBVIEW,self.rumEnableTraceWebView);
    
    NSString *rumAllowWebViewHost;
    SetStringFromDict(dict,FT_R_RUM_ALLOW_WEBVIEW_HOST,rumAllowWebViewHost);
    
    if (rumAllowWebViewHost) {
        NSArray *hosts = [FTJSONUtil arrayWithJsonString:rumAllowWebViewHost];
        if (hosts) {
            self.rumAllowWebViewHost = hosts;
        }
    }
    // ---- Trace ----
    SetNumberFromDict(dict,FT_R_TRACE_SAMPLING_RATE,self.traceSamplingRate);
    SetNumberFromDict(dict,FT_R_TRACE_SAMPLERATE,self.traceSampleRate);
    SetNumberFromDict(dict,FT_R_TRACE_ENABLE_AUTO_TRACE,self.traceEnableAutoTrace);
    SetNumberFromDict(dict,FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION,self.traceEnableAutoTraceURLConnection);
    SetStringFromDict(dict,FT_R_TRACE_TRACE_TYPE,self.traceType);

    // ---- Log ----
    SetNumberFromDict(dict,FT_R_LOG_SAMPLING_RATE,self.logSamplingRate);
    SetNumberFromDict(dict,FT_R_LOG_SAMPLERATE,self.logSampleRate);
    NSString *logLevelFilters;
    SetStringFromDict(dict,FT_R_LOG_LEVEL_FILTERS,logLevelFilters);
    if (logLevelFilters) {
        NSArray *filters = [FTJSONUtil arrayWithJsonString:logLevelFilters];
        if (filters.count>0) {
            self.logLevelFilters = filters;
        }
    }
    SetNumberFromDict(dict,FT_R_LOG_ENABLE_CUSTOM_LOG,self.logEnableCustomLog);
    SetNumberFromDict(dict,FT_R_LOG_ENABLE_WEBVIEW_LOG,self.logEnableWebViewLog);

    if (FTIsRemoteSamplingNumberValid(dict[FT_R_METRICS_SAMPLING_RATE], 100.0)) {
        self.metricsSamplingRate = dict[FT_R_METRICS_SAMPLING_RATE];
    }

    // ---- SessionReplay ----
    SetNumberFromDict(dict,FT_R_SR_SAMPLING_RATE,self.sessionReplaySamplingRate);
    SetNumberFromDict(dict,FT_R_SR_SAMPLERATE,self.sessionReplaySampleRate);
    SetNumberFromDict(dict,FT_R_SR_ON_ERROR_SAMPLING_RATE,self.sessionReplayOnErrorSamplingRate);
    SetNumberFromDict(dict,FT_R_SR_ON_ERROR_SAMPLE_RATE,self.sessionReplayOnErrorSampleRate);
    
    // ---- MD5 ----
    SetStringFromDict(dict, FT_MD5, self.md5Str);
}
- (NSString *)md5Str{
    return _md5Str;
}

- (NSDictionary *)toDictionary{
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    
    // ===== 1. CORE  =====
    if (self.env) {
        dict[FT_R_ENV] = self.env;
    }
    if (self.serviceName) {
        dict[FT_R_SERVICE_NAME] = self.serviceName;
    }
    if (self.autoSync != nil) {
        dict[FT_R_AUTO_SYNC] = self.autoSync;
    }
    if (self.compressIntakeRequests != nil) {
        dict[FT_R_COMPRESS_INTAKE_REQUESTS] = self.compressIntakeRequests;
    }
    if (self.syncPageSize != nil) {
        dict[FT_R_SYNC_PAGE_SIZE] = self.syncPageSize;
    }
    if (self.syncSleepTime != nil) {
        dict[FT_R_SYNC_SLEEP_TIME] = self.syncSleepTime;
    }
    
    // ===== 2. RUM  =====
    if (FTIsRemoteSamplingNumberValid(self.sessionSamplingRate, 100.0)) {
        dict[FT_R_RUM_SAMPLING_RATE] = self.sessionSamplingRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.rumSampleRate, 1.0)) {
        dict[FT_R_RUM_SAMPLERATE] = self.rumSampleRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.sessionOnErrorSamplingRate, 100.0)) {
        dict[FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE] = self.sessionOnErrorSamplingRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.rumSessionOnErrorSampleRate, 1.0)) {
        dict[FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE] = self.rumSessionOnErrorSampleRate;
    }
    if (self.rumEnableTraceUserAction != nil) {
        dict[FT_R_RUM_ENABLE_TRACE_USER_ACTION] = self.rumEnableTraceUserAction;
    }
    if (self.rumEnableTraceUserView != nil) {
        dict[FT_R_RUM_ENABLE_TRACE_USER_VIEW] = self.rumEnableTraceUserView;
    }
    if (self.rumEnableTraceUserResource != nil) {
        dict[FT_R_RUM_ENABLE_TRACE_USER_RESOURCE] = self.rumEnableTraceUserResource;
    }
    if (self.rumEnableTraceURLConnectionResource != nil) {
        dict[FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE] = self.rumEnableTraceURLConnectionResource;
    }
    if (self.rumEnableResourceHostIP != nil) {
        dict[FT_R_RUM_ENABLE_RESOURCE_HOST_IP] = self.rumEnableResourceHostIP;
    }
    if (self.rumEnableTrackAppUIBlock != nil) {
        dict[FT_R_RUM_ENABLE_TRACE_APP_FREEZE] = self.rumEnableTrackAppUIBlock;
    }
    if (self.rumBlockDurationMs != nil) {
        dict[FT_R_RUM_FREEZE_DURATION_MS] = self.rumBlockDurationMs;
    }
    if (self.rumEnableTrackAppCrash != nil) {
        dict[FT_R_RUM_ENABLE_TRACK_APP_CRASH] = self.rumEnableTrackAppCrash;
    }
    if (self.rumEnableTrackAppANR != nil) {
        dict[FT_R_RUM_ENABLE_TRACK_APP_ANR] = self.rumEnableTrackAppANR;
    }
    if (self.rumEnableTraceWebView != nil) {
        dict[FT_R_RUM_ENABLE_TRACE_WEBVIEW] = self.rumEnableTraceWebView;
    }

    if (self.rumAllowWebViewHost) {
        NSString *hostJson = [FTJSONUtil convertToJsonDataWithObject:self.rumAllowWebViewHost];
        if (hostJson) {
            dict[FT_R_RUM_ALLOW_WEBVIEW_HOST] = hostJson;
        }
    }
    
    // ===== 3. Trace  =====
    if (FTIsRemoteSamplingNumberValid(self.traceSamplingRate, 100.0)) {
        dict[FT_R_TRACE_SAMPLING_RATE] = self.traceSamplingRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.traceSampleRate, 1.0)) {
        dict[FT_R_TRACE_SAMPLERATE] = self.traceSampleRate;
    }
    if (self.traceEnableAutoTrace != nil) {
        dict[FT_R_TRACE_ENABLE_AUTO_TRACE] = self.traceEnableAutoTrace;
    }
    if (self.traceEnableAutoTraceURLConnection != nil) {
        dict[FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION] = self.traceEnableAutoTraceURLConnection;
    }
    if (self.traceType) {
        dict[FT_R_TRACE_TRACE_TYPE] = self.traceType;
    }
    
    // ===== 4. Log  =====
    if (FTIsRemoteSamplingNumberValid(self.logSamplingRate, 100.0)) {
        dict[FT_R_LOG_SAMPLING_RATE] = self.logSamplingRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.logSampleRate, 1.0)) {
        dict[FT_R_LOG_SAMPLERATE] = self.logSampleRate;
    }

    if (self.logLevelFilters && self.logLevelFilters.count > 0) {
        NSString *filterJson = [FTJSONUtil convertToJsonDataWithObject:self.logLevelFilters];
        if (filterJson) {
            dict[FT_R_LOG_LEVEL_FILTERS] = filterJson;
        }
    }
    if (self.logEnableCustomLog != nil) {
        dict[FT_R_LOG_ENABLE_CUSTOM_LOG] = self.logEnableCustomLog;
    }
    if (self.logEnableWebViewLog != nil) {
        dict[FT_R_LOG_ENABLE_WEBVIEW_LOG] = self.logEnableWebViewLog;
    }
    // ===== 5. Metrics  =====
    if (FTIsRemoteSamplingNumberValid(self.metricsSamplingRate, 100.0)) {
        dict[FT_R_METRICS_SAMPLING_RATE] = self.metricsSamplingRate;
    }
    // ===== 6. SessionReplay  =====
    if (FTIsRemoteSamplingNumberValid(self.sessionReplaySamplingRate, 100.0)) {
        dict[FT_R_SR_SAMPLING_RATE] = self.sessionReplaySamplingRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.sessionReplaySampleRate, 1.0)) {
        dict[FT_R_SR_SAMPLERATE] = self.sessionReplaySampleRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.sessionReplayOnErrorSamplingRate, 100.0)) {
        dict[FT_R_SR_ON_ERROR_SAMPLING_RATE] = self.sessionReplayOnErrorSamplingRate;
    }
    if (FTIsRemoteSamplingNumberValid(self.sessionReplayOnErrorSampleRate, 1.0)) {
        dict[FT_R_SR_ON_ERROR_SAMPLE_RATE] = self.sessionReplayOnErrorSampleRate;
    }
    
    // ===== 6. MD5  =====
    if (self.md5Str) {
        dict[FT_MD5] = self.md5Str;
    }
    
    static NSSet<NSString *> *s_knownKeys = nil;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            s_knownKeys = [NSSet setWithObjects:
                            // CORE
                            FT_R_ENV, FT_R_SERVICE_NAME, FT_R_AUTO_SYNC, FT_R_COMPRESS_INTAKE_REQUESTS, FT_R_SYNC_PAGE_SIZE, FT_R_SYNC_SLEEP_TIME,
                            // RUM
                            FT_R_RUM_SAMPLING_RATE, FT_R_RUM_SAMPLERATE, FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE, FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE, FT_R_RUM_ENABLE_TRACE_USER_ACTION, FT_R_RUM_ENABLE_TRACE_USER_VIEW,
                            FT_R_RUM_ENABLE_TRACE_USER_RESOURCE, FT_R_RUM_ENABLE_TRACE_URLCONNECTION_RESOURCE, FT_R_RUM_ENABLE_RESOURCE_HOST_IP, FT_R_RUM_ENABLE_TRACE_APP_FREEZE, FT_R_RUM_FREEZE_DURATION_MS,
                            FT_R_RUM_ENABLE_TRACK_APP_CRASH, FT_R_RUM_ENABLE_TRACK_APP_ANR, FT_R_RUM_ENABLE_TRACE_WEBVIEW, FT_R_RUM_ALLOW_WEBVIEW_HOST,
                            // Trace
                            FT_R_TRACE_SAMPLING_RATE, FT_R_TRACE_SAMPLERATE, FT_R_TRACE_ENABLE_AUTO_TRACE, FT_R_TRACE_ENABLE_AUTO_TRACE_URLCONNECTION, FT_R_TRACE_TRACE_TYPE,
                            // Log
                            FT_R_LOG_SAMPLING_RATE, FT_R_LOG_SAMPLERATE, FT_R_LOG_LEVEL_FILTERS, FT_R_LOG_ENABLE_CUSTOM_LOG, FT_R_LOG_ENABLE_WEBVIEW_LOG,
                            // Metrics
                            FT_R_METRICS_SAMPLING_RATE,
                            // SessionReplay
                            FT_R_SR_SAMPLING_RATE, FT_R_SR_SAMPLERATE, FT_R_SR_ON_ERROR_SAMPLING_RATE, FT_R_SR_ON_ERROR_SAMPLE_RATE,
                            // MD5
                            FT_MD5,
                            nil];
        });
    
    for (NSString *key in self.context.allKeys) {
        id value = self.context[key];
        if (![s_knownKeys containsObject:key] && value != nil) {
            dict[key] = value;
        }
    }
    
    return [dict copy];
}

- (FTRemoteConfigModel *)modelByNormalizingSamplingWithPreviousModel:(FTRemoteConfigModel *)previousModel
                                                   includeRawContext:(BOOL)includeRawContext {
    NSMutableDictionary *dict = [[self toDictionary] mutableCopy];
    NSDictionary *rawContext = self.context ?: @{};

    // Invalid input keeps the previous cache entry. An omitted key removes it.
    BOOL metricsPresent = self.metricsSamplingRate != nil || (includeRawContext && rawContext[FT_R_METRICS_SAMPLING_RATE] != nil);
    if (metricsPresent && !dict[FT_R_METRICS_SAMPLING_RATE] &&
        FTIsRemoteSamplingNumberValid(previousModel.metricsSamplingRate, 100.0)) {
        dict[FT_R_METRICS_SAMPLING_RATE] = previousModel.metricsSamplingRate;
    }

    FTNormalizeRemoteSamplingPair(dict, rawContext, includeRawContext,
                                  FT_R_RUM_SAMPLING_RATE, self.sessionSamplingRate, previousModel.sessionSamplingRate,
                                  FT_R_RUM_SAMPLERATE, self.rumSampleRate, previousModel.rumSampleRate);
    FTNormalizeRemoteSamplingPair(dict, rawContext, includeRawContext,
                                  FT_R_RUM_SESSION_ON_ERROR_SAMPLING_RATE, self.sessionOnErrorSamplingRate, previousModel.sessionOnErrorSamplingRate,
                                  FT_R_RUM_SESSION_ON_ERROR_SAMPLE_RATE, self.rumSessionOnErrorSampleRate, previousModel.rumSessionOnErrorSampleRate);
    FTNormalizeRemoteSamplingPair(dict, rawContext, includeRawContext,
                                  FT_R_LOG_SAMPLING_RATE, self.logSamplingRate, previousModel.logSamplingRate,
                                  FT_R_LOG_SAMPLERATE, self.logSampleRate, previousModel.logSampleRate);
    FTNormalizeRemoteSamplingPair(dict, rawContext, includeRawContext,
                                  FT_R_TRACE_SAMPLING_RATE, self.traceSamplingRate, previousModel.traceSamplingRate,
                                  FT_R_TRACE_SAMPLERATE, self.traceSampleRate, previousModel.traceSampleRate);
    FTNormalizeRemoteSamplingPair(dict, rawContext, includeRawContext,
                                  FT_R_SR_SAMPLING_RATE, self.sessionReplaySamplingRate, previousModel.sessionReplaySamplingRate,
                                  FT_R_SR_SAMPLERATE, self.sessionReplaySampleRate, previousModel.sessionReplaySampleRate);
    FTNormalizeRemoteSamplingPair(dict, rawContext, includeRawContext,
                                  FT_R_SR_ON_ERROR_SAMPLING_RATE, self.sessionReplayOnErrorSamplingRate, previousModel.sessionReplayOnErrorSamplingRate,
                                  FT_R_SR_ON_ERROR_SAMPLE_RATE, self.sessionReplayOnErrorSampleRate, previousModel.sessionReplayOnErrorSampleRate);

    return [[FTRemoteConfigModel alloc] initWithDict:dict];
}
#pragma mark - NSCopying
- (id)copyWithZone:(NSZone *)zone {
    FTRemoteConfigModel *copyModel = [[[self class] allocWithZone:zone] init];
    
    // ---- CORE ----
    copyModel.env = [self.env copy];
    copyModel.serviceName = [self.serviceName copy];
    copyModel.autoSync = self.autoSync;
    copyModel.compressIntakeRequests = self.compressIntakeRequests;
    copyModel.syncPageSize = self.syncPageSize;
    copyModel.syncSleepTime = self.syncSleepTime;
    
    // ---- RUM ----
    copyModel.sessionSamplingRate = self.sessionSamplingRate;
    copyModel.rumSampleRate = self.rumSampleRate;
    copyModel.sessionOnErrorSamplingRate = self.sessionOnErrorSamplingRate;
    copyModel.rumSessionOnErrorSampleRate = self.rumSessionOnErrorSampleRate;
    copyModel.rumEnableTraceUserAction = self.rumEnableTraceUserAction;
    copyModel.rumEnableTraceUserView = self.rumEnableTraceUserView;
    copyModel.rumEnableTraceUserResource = self.rumEnableTraceUserResource;
    copyModel.rumEnableTraceURLConnectionResource = self.rumEnableTraceURLConnectionResource;
    copyModel.rumEnableResourceHostIP = self.rumEnableResourceHostIP;
    copyModel.rumEnableTrackAppUIBlock = self.rumEnableTrackAppUIBlock;
    copyModel.rumBlockDurationMs = self.rumBlockDurationMs;
    copyModel.rumEnableTrackAppCrash = self.rumEnableTrackAppCrash;
    copyModel.rumEnableTrackAppANR = self.rumEnableTrackAppANR;
    copyModel.rumEnableTraceWebView = self.rumEnableTraceWebView;
    copyModel.rumAllowWebViewHost = [self.rumAllowWebViewHost copy];
    
    // ---- Trace ----
    copyModel.traceSamplingRate = self.traceSamplingRate;
    copyModel.traceSampleRate = self.traceSampleRate;
    copyModel.traceEnableAutoTrace = self.traceEnableAutoTrace;
    copyModel.traceEnableAutoTraceURLConnection = self.traceEnableAutoTraceURLConnection;
    copyModel.traceType = [self.traceType copy];
    
    // ---- Log ----
    copyModel.logSamplingRate = self.logSamplingRate;
    copyModel.logSampleRate = self.logSampleRate;
    copyModel.logLevelFilters = [self.logLevelFilters copy];
    copyModel.logEnableCustomLog = self.logEnableCustomLog;
    copyModel.logEnableWebViewLog = self.logEnableWebViewLog;
    copyModel.metricsSamplingRate = self.metricsSamplingRate;
    
    // ---- SessionReplay ----
    copyModel.sessionReplaySamplingRate = self.sessionReplaySamplingRate;
    copyModel.sessionReplaySampleRate = self.sessionReplaySampleRate;
    copyModel.sessionReplayOnErrorSamplingRate = self.sessionReplayOnErrorSamplingRate;
    copyModel.sessionReplayOnErrorSampleRate = self.sessionReplayOnErrorSampleRate;
    
    copyModel.context = [self.context copy];
    copyModel.md5Str = [self.md5Str copy];
    return copyModel;
}
@end
#pragma clang diagnostic pop
