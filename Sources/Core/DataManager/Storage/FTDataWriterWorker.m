//
//  FTDataWriterWorker.m
//  FTMobileSDK
//
//  Created by hulilei on 2025/3/26.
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

#import "FTDataWriterWorker.h"
#import "FTRUMDataWriteProtocol.h"
#import "FTConstants.h"
#import "FTInternalConstants.h"
#import "FTTrackDataManager.h"
#import "FTRecordModel.h"
#import "FTPresetProperty.h"
#import "FTInnerLog.h"
#import "FTTrackerEventDBTool.h"
#import "NSDate+FTUtil.h"
#import "NSDictionary+FTCopyProperties.h"
#import <os/lock.h>
#import "FTDateUtil.h"
#import "FTDataFilterManager.h"
#import "FTBaseInfoHandler.h"
#import "FTSDKCompat.h"

static NSString *FTMetricEscape(NSString *value, BOOL measurement) {
    NSString *escaped = [value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@" " withString:@"\\ "];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"," withString:@"\\,"];
    return measurement ? escaped : [escaped stringByReplacingOccurrencesOfString:@"=" withString:@"\\="];
}

static NSString *FTMetricNumber(NSNumber *number) {
    if (CFNumberIsFloatType((__bridge CFNumberRef)number)) {
        NSString *value = number.stringValue;
        return [value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@".eE"]].location == NSNotFound
            ? [value stringByAppendingString:@".0"] : value;
    }
    return [NSString stringWithFormat:@"%lldi", number.longLongValue];
}

static NSString *FTMetricLine(NSString *name, NSDictionary *tags, NSDictionary *fields, int64_t time) {
    NSMutableString *line = [FTMetricEscape(name, YES) mutableCopy];
    for (NSString *key in [tags.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [line appendFormat:@",%@=%@", FTMetricEscape(key, NO), FTMetricEscape(tags[key], NO)];
    }
    NSString *separator = @" ";
    for (NSString *key in [fields.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *value = FTMetricNumber(fields[key]);
        [line appendFormat:@"%@%@=%@", separator, FTMetricEscape(key, NO), value];
        separator = @",";
    }
    [line appendFormat:@" %lld", time];
    return [line copy];
}

@interface FTDataWriterWorker()
@property (atomic, assign) BOOL isCache;
@property (nonatomic, assign) NSTimeInterval cacheInvalidTimeInterval;
@property (atomic, assign) NSTimeInterval lastErrorTimeInterval;
@property (nonatomic, assign) BOOL isTimerRunning;
@property (nonatomic, assign) long long processStartTime;
@property (nonatomic, assign) long long lastProcessFatalErrorTime;
@property (nonatomic, strong) dispatch_queue_t errorSampledConsumeQueue;

- (BOOL)writeSource:(NSString *)source
                 op:(NSString *)op
        contextTags:(NSDictionary *)contextTags
               tags:(NSDictionary *)tags
             fields:(NSDictionary *)fields
               time:(long long)time
         updateTime:(long long)updateTime
              cache:(BOOL)cache
            rumData:(nullable FTRUMWriteData *)rumData;
@end
@implementation FTDataWriterWorker
-(instancetype)init{
    return [self initWithCacheInvalidTimeInterval:60];
}
-(instancetype)initWithCacheInvalidTimeInterval:(NSTimeInterval)timeInterval{
    self = [super init];
    if(self){
        _cacheInvalidTimeInterval = timeInterval*1e9;
        _processStartTime = [[FTDateUtil processStartTimestamp] ft_nanosecondTimeStamp];
        _errorSampledConsumeQueue = dispatch_queue_create("com.ft.errorSampledConsume", 0);
        _lastProcessFatalErrorTime = -1;
        _lastErrorTimeInterval = 0;
        [self checkLastProcessErrorSampled];
    }
    return self;
}
// Called in RUM queue or longtask queue
- (BOOL)writeRUMData:(FTRUMWriteData *)data {
    @try {
        BOOL cache = data.cache ? data.cache.boolValue : self.isCache;
        return [self writeSource:data.source op:cache ? FT_DATA_TYPE_RUM_CACHE : FT_DATA_TYPE_RUM
                     contextTags:data.context.tags tags:data.tags fields:data.fields time:data.time
                     updateTime:data.updateTime cache:cache rumData:data];
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@", exception);
        return NO;
    }
}
- (BOOL)writeSource:(NSString *)source
                 op:(NSString *)op
        contextTags:(NSDictionary *)contextTags
               tags:(NSDictionary *)tags
             fields:(NSDictionary *)fields
               time:(long long)time
         updateTime:(long long)updateTime
              cache:(BOOL)cache
            rumData:(FTRUMWriteData *)rumData {
    if (![source isKindOfClass:NSString.class] || source.length == 0 || ![op isKindOfClass:NSString.class] || op.length == 0) {
        return NO;
    }
    BOOL webViewLog = [op isEqualToString:FT_DATA_TYPE_LOGGING]
        && [tags[FT_IS_WEBVIEW] respondsToSelector:@selector(boolValue)]
        && [tags[FT_IS_WEBVIEW] boolValue];
    BOOL webViewRUM = ([op isEqualToString:FT_DATA_TYPE_RUM] || [op isEqualToString:FT_DATA_TYPE_RUM_CACHE])
        && [tags[FT_IS_WEBVIEW] respondsToSelector:@selector(boolValue)]
        && [tags[FT_IS_WEBVIEW] boolValue];
    FTPresetProperty *preset = [FTPresetProperty sharedInstance];
    NSDictionary *eventTags = [preset applyModifier:tags];
    NSMutableSet *customTagKeys = [rumData.customTagKeys mutableCopy] ?: [NSMutableSet set];
    NSSet *customFieldKeys = rumData.customFieldKeys;
    NSDictionary *eventFields = [preset applyModifier:fields];
    NSDictionary *safeContextTags = [NSObject ft_normalizedDictionaryWithObject:contextTags];
    NSMutableDictionary *tagsDict = [eventTags mutableCopy] ?: [NSMutableDictionary dictionary];
    id browserVisitorID = webViewRUM ? eventTags[FT_VISITOR_ID] : nil;
    if (rumData) {
        [tagsDict removeObjectForKey:FT_RUM_CUSTOM_KEYS];
        FTRUMMergeProperties(tagsDict, customTagKeys, safeContextTags, rumData.context.customKeys);
    } else {
        [tagsDict addEntriesFromDictionary:safeContextTags];
    }
    if (!webViewRUM && rumData.visitorIDSnapshot.length > 0) {
        FTRUMSetSystemProperty(tagsDict, customTagKeys, FT_VISITOR_ID, rumData.visitorIDSnapshot);
        if (eventFields[FT_VISITOR_ID]) {
            NSMutableDictionary *nativeFields = [eventFields mutableCopy];
            [nativeFields removeObjectForKey:FT_VISITOR_ID];
            eventFields = nativeFields;
        }
    }
    NSDictionary *eventPkgInfo = [eventTags[FT_SDK_PKG_INFO] isKindOfClass:NSDictionary.class]
        ? eventTags[FT_SDK_PKG_INFO] : nil;
    NSDictionary *contextPkgInfo = [safeContextTags[FT_SDK_PKG_INFO] isKindOfClass:NSDictionary.class]
        ? safeContextTags[FT_SDK_PKG_INFO] : nil;
    NSMutableDictionary *pkgInfo = [contextPkgInfo mutableCopy] ?: [NSMutableDictionary dictionary];
    [pkgInfo addEntriesFromDictionary:eventPkgInfo ?: @{}];
    if (webViewLog) {
        id browserService = eventTags[FT_KEY_SERVICE];
        if (browserService) {
            tagsDict[FT_KEY_SERVICE] = browserService;
        }
        id browserSDKVersion = eventTags[FT_SDK_VERSION];
        if (browserSDKVersion) {
            pkgInfo[@"web"] = browserSDKVersion;
        }
        tagsDict[FT_IS_WEBVIEW] = @(YES);
    }
    if (webViewRUM) {
        // Browser Visitor ID is an SDK tag, not a Browser custom field.
        [customTagKeys removeObject:FT_VISITOR_ID];
        if (browserVisitorID) {
            tagsDict[FT_VISITOR_ID] = browserVisitorID;
        } else {
            [tagsDict removeObjectForKey:FT_VISITOR_ID];
        }
    }
    if (pkgInfo.count > 0) {
        tagsDict[FT_SDK_PKG_INFO] = [pkgInfo copy];
        [customTagKeys removeObject:FT_SDK_PKG_INFO];
    }
    NSArray *array = [preset applyLineModifier:source tags:tagsDict fields:eventFields];
    NSDictionary *recordTags = tagsDict;
    NSDictionary *recordFields = eventFields;
    if (array) {
        recordTags = array[0];
        recordFields = array[1];
    }
    if (rumData) {
        NSMutableDictionary *finalTags = [[NSObject ft_normalizedDictionaryWithObject:recordTags] mutableCopy];
        recordFields = [NSObject ft_normalizedDictionaryWithObject:recordFields];
        FTRUMEncodeCustomKeys(finalTags, recordFields, customTagKeys, customFieldKeys);
        recordTags = [finalTags copy];
    }
    NSString *category = nil;
    if ([op isEqualToString:FT_DATA_TYPE_LOGGING]) {
        category = @"logging";
    } else if ([op isEqualToString:FT_DATA_TYPE_RUM] || [op isEqualToString:FT_DATA_TYPE_RUM_CACHE]) {
        category = @"rum";
    }
    BOOL remoteFilterChecked = NO;
    if (category) {
        NSString *uuid = [FTBaseInfoHandler random16UUID];
        if ([[FTDataFilterManager sharedInstance] isFilteredWithCategory:category
                                                                  source:source
                                                                    uuid:uuid
                                                                    tags:recordTags
                                                                  fields:recordFields
                                                     remoteFilterChecked:&remoteFilterChecked]) {
            return NO;
        }
    }
    FTRecordModel *model = [[FTRecordModel alloc] initWithSource:source op:op tags:recordTags fields:recordFields tm:time];
    if (!model) {
        return NO;
    }
    // View updates keep the event time in payload, but use updateTime for DB tm
    // so error-sampled cache deletion/expiration evaluates the active view by update time.
    if (updateTime > 0 && [source isEqualToString:FT_RUM_SOURCE_VIEW]) {
        model.tm = updateTime;
    }
    model.remoteFilterChecked = remoteFilterChecked;
    FTAddDataType addType = FTAddDataLogging;
    if ([op isEqualToString:FT_DATA_TYPE_RUM_CACHE]) {
        addType = FTAddDataRUMCache;
    } else if ([op isEqualToString:FT_DATA_TYPE_RUM]) {
        addType = FTAddDataRUM;
    }
    [[FTTrackDataManager sharedInstance] addTrackData:model type:addType];
    if (cache && [source isEqualToString:FT_RUM_SOURCE_ERROR]) {
        [self lastErrorTimeInterval:model.tm];
    }
    return YES;
}
- (void)extensionRumWrite:(NSString *)source tags:(NSDictionary *)tags fields:(NSDictionary *)fields time:(long long)time{
    if (![source isKindOfClass:NSString.class] || source.length == 0) {
        return;
    }
    FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:source tags:tags fields:fields
        context:[[FTPresetProperty sharedInstance] rumPropertySnapshot] customTagKeys:nil customFieldKeys:nil time:time];
    data.cache = @NO;
    [self writeRUMData:data];
}
// Metrics arrive validated and redacted. Encode once so retries keep the original line.
- (void)writeMetric:(NSString *)measurement tags:(NSDictionary *)tags fields:(NSDictionary *)fields
               time:(int64_t)time {
    FTTrackDataManager *manager = [FTTrackDataManager sharedInstance];
    if (manager.dataWriterWorker != self) return;
    FTRecordModel *record = [FTRecordModel new];
    record.op = FT_DATA_TYPE_METRIC;
    record.tm = time;
    record.data = FTMetricLine(measurement, tags, fields, time);
    [manager addMetric:record];
}

// FT_DATA_TYPE_LOGGING
-(void)loggingTags:(nullable NSDictionary *)tags field:(nullable NSDictionary *)field time:(long long)time linkRum:(BOOL)linkRum{
    @try {
        FTPresetProperty *preset = [FTPresetProperty sharedInstance];
        NSMutableDictionary *contextTags = [NSMutableDictionary dictionary];
        [contextTags addEntriesFromDictionary:[preset loggerTags]];
        if (linkRum) {
            [contextTags addEntriesFromDictionary:[preset rumTags]];
        }
#if FT_HOST_TV
        NSString *source = FT_LOGGER_TVOS_SOURCE;
#elif FT_HOST_MAC
        NSString *source = FT_LOGGER_MACOS_SOURCE;
#else
        NSString *source = FT_LOGGER_SOURCE;
#endif

        [self writeSource:source
                       op:FT_DATA_TYPE_LOGGING
              contextTags:contextTags
                     tags:tags
                   fields:field
                     time:time
               updateTime:0
                    cache:NO rumData:nil];
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
}
-(void)isCacheWriter:(BOOL)cache{
    self.isCache = cache;
}
- (void)lastErrorTimeInterval:(NSTimeInterval)lastErrorTimeInterval{
    //  Do not process data before the previous error, do not process data from the previous process
    if (lastErrorTimeInterval <= self.lastErrorTimeInterval || lastErrorTimeInterval < self.processStartTime){
        return;
    }
    [[NSUserDefaults standardUserDefaults] setObject:@(lastErrorTimeInterval) forKey:@"ft_last_error_time"];
    [self checkRUMSessionOnErrorDatasWithExpireTime:lastErrorTimeInterval-self.cacheInvalidTimeInterval];
    self.lastErrorTimeInterval = lastErrorTimeInterval;
}
- (long long)getLastProcessFatalErrorTime{
    return _lastProcessFatalErrorTime;
}
- (long long)getErrorTimeLineFromFileCache{
    NSNumber *lastError = [[NSUserDefaults standardUserDefaults] objectForKey:@"ft_last_error_time"];
    if (lastError != nil) {
        return [lastError longLongValue];
    }
    return 0;
}
#pragma mark - RUM ERROR SAMPLED CONSUME
#pragma mark ========== LAST PROCESS ==========
- (void)checkLastProcessErrorSampled{
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.errorSampledConsumeQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        long long error = [strongSelf getErrorTimeLineFromFileCache];
        if (error > 0) {
            FTInnerLogDebug(@"[RUM errorSampledConsume] Deal last process datas");
            [[FTTrackerEventDBTool sharedManager] updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM toTime:error];
        }
    });
}
/// Check if the previous process has ANR crash data, update and delete error sampled from the previous process
-(void)lastFatalErrorIfFound:(long long)errorDate{
    _lastProcessFatalErrorTime = errorDate;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.errorSampledConsumeQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (errorDate>0) {
            FTInnerLogDebug(@"[RUM errorSampledConsume] Last process has fatal error.");
            [[FTTrackerEventDBTool sharedManager] updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM toTime:errorDate];
        }
        FTInnerLogDebug(@"[RUM errorSampledConsume] Delete last process datas");
        [[FTTrackerEventDBTool sharedManager] deleteDatasWithType:FT_DATA_TYPE_RUM_CACHE toTime:strongSelf.processStartTime];
    });
}
#pragma mark ========== CURRENT PROCESS ==========
/// Process cache data for the current process
- (void)checkRUMSessionOnErrorDatasExpired{
    FTInnerLogDebug(@"[RUM errorSampledConsume] Start Check.");
    [self checkRUMSessionOnErrorDatasWithExpireTime:[NSDate ft_currentNanosecondTimeStamp] - self.cacheInvalidTimeInterval];
}
- (void)checkRUMSessionOnErrorDatasWithExpireTime:(long long)expireTime{
    __weak typeof(self) weakSelf = self;
    dispatch_sync(self.errorSampledConsumeQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if([[FTTrackerEventDBTool sharedManager] getDatasCountWithType:FT_DATA_TYPE_RUM_CACHE]==0){
            FTInnerLogDebug(@"[RUM errorSampledConsume] No datas.");
            return;
        }
        long long expire = expireTime;
        if (expire <= 0) {
            expire = [NSDate ft_currentNanosecondTimeStamp] - strongSelf.cacheInvalidTimeInterval;
        }
        if(self.lastErrorTimeInterval>0){
            FTInnerLogDebug(@"[RUM errorSampledConsume] has last error, update Datas Type");
            [[FTTrackerEventDBTool sharedManager] updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM fromTime:strongSelf.processStartTime toTime:strongSelf.lastErrorTimeInterval];
        }
        FTInnerLogDebug(@"[RUM errorSampledConsume] Delete expire(%lld) datas",expire);
        [[FTTrackerEventDBTool sharedManager] deleteDatasWithType:FT_DATA_TYPE_RUM_CACHE fromTime:strongSelf.processStartTime toTime:expire];
        FTInnerLogDebug(@"[RUM errorSampledConsume] End");

    });
}
@end
