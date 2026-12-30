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
#import "FTDateUtil.h"
#import "FTDataFilterManager.h"
#import "FTBaseInfoHandler.h"
#import "FTSDKCompat.h"

static BOOL FTShouldFilterRecord(NSString *op, NSString *source, NSDictionary *tags,
                                 NSDictionary *fields, BOOL *remoteFilterChecked) {
    NSString *category = nil;
    if ([op isEqualToString:FT_DATA_TYPE_LOGGING]) {
        category = @"logging";
    } else if ([op isEqualToString:FT_DATA_TYPE_RUM] || [op isEqualToString:FT_DATA_TYPE_RUM_CACHE]) {
        category = @"rum";
    } else if ([op isEqualToString:FT_DATA_TYPE_METRIC]) {
        category = @"metric";
    }
    if (!category) return NO;
    return [FTDataFilterManager.sharedInstance isFilteredWithCategory:category
                                                              source:source
                                                                uuid:[FTBaseInfoHandler random16UUID]
                                                                tags:tags
                                                              fields:fields
                                                 remoteFilterChecked:remoteFilterChecked];
}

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
@property (atomic, assign) BOOL invalidated;
@property (atomic, assign) BOOL isCache;
@property (nonatomic, assign) NSTimeInterval cacheInvalidTimeInterval;
@property (atomic, assign) NSTimeInterval lastErrorTimeInterval;
@property (nonatomic, assign) long long processStartTime;
@property (atomic, assign) long long lastProcessFatalErrorTime;
@property (nonatomic, strong) dispatch_queue_t errorSampledConsumeQueue;
/// Only the recovery queue can advance or clear a failed promotion.
@property (nonatomic, assign) long long pendingPromotionTime;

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
- (void)invalidate {
    self.invalidated = YES;
}
// Preparing a record runs customer callbacks and filtering, without writing to storage.
- (FTRecordModel *)recordForSource:(NSString *)source
                                op:(NSString *)op
                       contextTags:(NSDictionary *)contextTags
                              tags:(NSDictionary *)tags
                            fields:(NSDictionary *)fields
                              time:(long long)time
                        updateTime:(long long)updateTime
                           rumData:(FTRUMWriteData *)rumData {
    if (![source isKindOfClass:NSString.class] || source.length == 0 || ![op isKindOfClass:NSString.class] || op.length == 0) {
        return nil;
    }
    BOOL webViewLog = [op isEqualToString:FT_DATA_TYPE_LOGGING]
        && [tags[FT_IS_WEBVIEW] respondsToSelector:@selector(boolValue)]
        && [tags[FT_IS_WEBVIEW] boolValue];
    BOOL webViewRUM = ([op isEqualToString:FT_DATA_TYPE_RUM] || [op isEqualToString:FT_DATA_TYPE_RUM_CACHE])
        && [tags[FT_IS_WEBVIEW] respondsToSelector:@selector(boolValue)]
        && [tags[FT_IS_WEBVIEW] boolValue];
    FTDataModifier modifier;
    FTLineDataModifier lineModifier;
    [FTPresetProperty.sharedInstance getDataModifier:&modifier lineDataModifier:&lineModifier];
    if (self.invalidated) return nil;
    FTDataModifier activeModifier = nil;
    if (modifier) activeModifier = ^id(NSString *key, id value) {
        return self.invalidated ? nil : modifier(key, value);
    };
    NSDictionary *eventTags = [FTPresetProperty applyModifier:activeModifier toDictionary:tags];
    NSMutableSet *customTagKeys = [rumData.customTagKeys mutableCopy] ?: [NSMutableSet set];
    NSSet *customFieldKeys = rumData.customFieldKeys;
    NSDictionary *eventFields = [FTPresetProperty applyModifier:activeModifier toDictionary:fields];
    if (self.invalidated) return nil;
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
    NSArray *array = [FTPresetProperty applyLineModifier:lineModifier measurement:source tags:tagsDict fields:eventFields];
    if (self.invalidated) return nil;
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
    BOOL remoteFilterChecked = NO;
    if (FTShouldFilterRecord(op, source, recordTags, recordFields, &remoteFilterChecked)) return nil;
    FTRecordModel *model = [[FTRecordModel alloc] initWithSource:source op:op tags:recordTags fields:recordFields tm:time];
    if (!model) {
        return nil;
    }
    // View updates keep the event time in payload, but use updateTime for DB tm
    // so error-sampled cache deletion/expiration evaluates the active view by update time.
    if (updateTime > 0 && [source isEqualToString:FT_RUM_SOURCE_VIEW]) {
        model.tm = updateTime;
    }
    model.remoteFilterChecked = remoteFilterChecked;
    return model;
}
- (FTRecordModel *)recordForRUMData:(FTRUMWriteData *)data cache:(BOOL)cache {
    return [self recordForSource:data.source op:cache ? FT_DATA_TYPE_RUM_CACHE : FT_DATA_TYPE_RUM
                     contextTags:data.context.tags tags:data.tags fields:data.fields time:data.time
                      updateTime:data.updateTime rumData:data];
}
- (BOOL)writeRUMData:(FTRUMWriteData *)data {
    @try {
        FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
        BOOL cache = data.cache ? data.cache.boolValue : self.isCache;
        FTRecordModel *model = [self recordForRUMData:data cache:cache];
        if (!model || self.invalidated) return NO;
        [manager addTrackData:model type:cache ? FTAddDataRUMCache : FTAddDataRUM];
        if (cache && [data.source isEqualToString:FT_RUM_SOURCE_ERROR]) {
            [self lastErrorTimeInterval:model.tm];
        }
        return YES;
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@", exception);
        return NO;
    }
}
- (BOOL)writeRecoveredRUMBatch:(NSArray<FTRUMWriteData *> *)batch ifCurrent:(BOOL (^)(void))isCurrent {
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    if (manager.dataWriterWorker != self || self.invalidated) return NO;
    NSMutableArray<FTRecordModel *> *records = [NSMutableArray arrayWithCapacity:batch.count];
    @try {
        for (FTRUMWriteData *data in batch) {
            FTRecordModel *record = [self recordForRUMData:data cache:NO];
            if (self.invalidated || !isCurrent()) return NO;
            // A filtered row is consumed, even if all details were filtered.
            if (record) [records addObject:record];
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"[RUM] Failed to prepare historical crash details");
        return NO;
    }
    return [self admitRecords:records manager:manager ifCurrent:isCurrent];
}

- (BOOL)admitRecords:(NSArray<FTRecordModel *> *)records manager:(FTTrackDataManager *)manager
           ifCurrent:(BOOL (^)(void))isCurrent {
    // Shutdown queues the old policy's close on this same queue. Once admitted,
    // finish the entire batch there before a replacement can use the database.
    __block BOOL admitted = NO;
    [FTTrackerEventDBTool performStorageOperation:^{
        if (self.invalidated || (isCurrent && !isCurrent())) return;
        for (FTRecordModel *record in records) {
            BOOL log = [record.op isEqualToString:FT_DATA_TYPE_LOGGING];
            [manager addTrackData:record type:log ? FTAddDataLogging : FTAddDataRUM];
        }
        // YES confirms batch admission only. addTrackData does not report SQLite write failures,
        // so callers may delete crash reports or App Group events after a failed RUM insert.
        // We accept this as a low-priority limitation when storage is exhausted or the database
        // is corrupt. Reassess failures under normal storage conditions.
        //
        // Extension logs can be lost even with a healthy database. If the host exits after
        // removing the App Group events but before flushing buffered logs, no copy remains.
        admitted = YES;
    }];
    return admitted;
}

- (BOOL)writeExtensionEvents:(NSArray<NSDictionary *> *)events linkRum:(BOOL)linkRum {
    FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
    if (manager.dataWriterWorker != self || self.invalidated) return NO;
    NSMutableArray *records = [NSMutableArray arrayWithCapacity:events.count];
    for (NSDictionary *event in events) {
        if (self.invalidated) return NO;
        NSString *type = event[@"dataType"];
        long long time = [event[@"tm"] longLongValue];
        FTRecordModel *record = nil;
        if ([type isEqualToString:FT_DATA_TYPE_LOGGING]) {
            NSMutableDictionary *tags = [event[@"tags"] mutableCopy] ?: [NSMutableDictionary dictionary];
            NSMutableDictionary *fields = [event[@"fields"] mutableCopy] ?: [NSMutableDictionary dictionary];
            // Older extensions stored status and content outside tags and fields.
            id status = event[@"status"];
            if (status) tags[FT_KEY_STATUS] = [status isKindOfClass:NSNumber.class]
                ? FTStringFromLogStatus((LogStatus)[status integerValue]) : status;
            if (event[@"content"]) fields[FT_KEY_MESSAGE] = event[@"content"];
            record = [self recordForLogTags:tags fields:fields time:time linkRum:linkRum];
        } else if ([type isEqualToString:FT_DATA_TYPE_RUM]) {
            NSString *source = event[@"eventType"];
            if (![source isKindOfClass:NSString.class] || !source.length) continue;
            FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:source tags:event[@"tags"] fields:event[@"fields"]
                context:FTPresetProperty.sharedInstance.rumPropertySnapshot customTagKeys:nil customFieldKeys:nil time:time];
            record = [self recordForRUMData:data cache:NO];
        }
        if (record) [records addObject:record];
    }
    return [self admitRecords:records manager:manager ifCurrent:nil];
}
// Filter the final, typed point once. Retries reuse the stored line.
- (void)writeMetric:(NSString *)measurement tags:(NSDictionary *)tags fields:(NSDictionary *)fields
               time:(int64_t)time {
    FTTrackDataManager *manager = [FTTrackDataManager sharedInstance];
    if (self.invalidated || manager.dataWriterWorker != self) return;
    if (FTShouldFilterRecord(FT_DATA_TYPE_METRIC, measurement, tags, fields, NULL)) return;
    FTRecordModel *record = [FTRecordModel new];
    record.op = FT_DATA_TYPE_METRIC;
    record.tm = time;
    record.data = FTMetricLine(measurement, tags, fields, time);
    [manager addMetric:record];
}

// FT_DATA_TYPE_LOGGING
- (FTRecordModel *)recordForLogTags:(NSDictionary *)tags fields:(NSDictionary *)fields time:(long long)time linkRum:(BOOL)linkRum {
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

    return [self recordForSource:source op:FT_DATA_TYPE_LOGGING contextTags:contextTags
                            tags:tags fields:fields time:time updateTime:0 rumData:nil];
}
-(void)loggingTags:(nullable NSDictionary *)tags field:(nullable NSDictionary *)field time:(long long)time linkRum:(BOOL)linkRum{
    @try {
        FTTrackDataManager *manager = FTTrackDataManager.sharedInstance;
        FTRecordModel *record = [self recordForLogTags:tags fields:field time:time linkRum:linkRum];
        if (record && !self.invalidated) [manager addTrackData:record type:FTAddDataLogging];
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
}
-(void)isCacheWriter:(BOOL)cache{
    self.isCache = cache;
}
- (void)lastErrorTimeInterval:(NSTimeInterval)lastErrorTimeInterval{
    //  Do not process data before the previous error, do not process data from the previous process
    if (self.invalidated || lastErrorTimeInterval <= self.lastErrorTimeInterval || lastErrorTimeInterval < self.processStartTime){
        return;
    }
    [[NSUserDefaults standardUserDefaults] setObject:@(lastErrorTimeInterval) forKey:@"ft_last_error_time"];
    [self checkRUMSessionOnErrorDatasWithExpireTime:lastErrorTimeInterval-self.cacheInvalidTimeInterval];
    self.lastErrorTimeInterval = lastErrorTimeInterval;
}
- (long long)getLastProcessFatalErrorTime{
    @synchronized (self) { return _lastProcessFatalErrorTime; }
}
- (long long)getErrorTimeLineFromFileCache{
    NSNumber *lastError = [[NSUserDefaults standardUserDefaults] objectForKey:@"ft_last_error_time"];
    return lastError.longLongValue;
}
#pragma mark - RUM ERROR SAMPLED CONSUME
#pragma mark ========== LAST PROCESS ==========
- (void)checkLastProcessErrorSampled {
    long long cutoff = [self getErrorTimeLineFromFileCache];
    if (cutoff > 0) [self recoverPreviousCacheThrough:cutoff];
}
- (void)lastFatalErrorIfFound:(long long)errorDate {
    if (self.invalidated) return;
    @synchronized (self) {
        _lastProcessFatalErrorTime = MAX(_lastProcessFatalErrorTime, errorDate);
    }
    [self recoverPreviousCacheThrough:errorDate];
}
- (void)recoverPreviousCacheThrough:(long long)cutoff {
    dispatch_async(self.errorSampledConsumeQueue, ^{
        [FTTrackerEventDBTool performStorageOperation:^{
            if (self.invalidated) return;
            self.pendingPromotionTime = MAX(self.pendingPromotionTime, cutoff);
            [self finishPreviousCacheRecovery:FTTrackerEventDBTool.sharedManager];
        }];
    });
}
// The recovery queue owns this operation and waits for storage. A failed
// promotion survives both an empty ANR report and the last fatal callback.
- (void)finishPreviousCacheRecovery:(FTTrackerEventDBTool *)db {
    long long fatal = [self getLastProcessFatalErrorTime];
    self.pendingPromotionTime = MAX(self.pendingPromotionTime, fatal);
    if (self.pendingPromotionTime > 0) {
        if (![db updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM
                              toTime:self.pendingPromotionTime]) return;
        self.pendingPromotionTime = 0;
    }
    if (fatal >= 0) [db deleteDatasWithType:FT_DATA_TYPE_RUM_CACHE toTime:self.processStartTime];
}
#pragma mark ========== CURRENT PROCESS ==========
/// Process cache data for the current process
- (void)checkRUMSessionOnErrorDatasExpired{
    FTInnerLogDebug(@"[RUM errorSampledConsume] Start Check.");
    [self checkRUMSessionOnErrorDatasWithExpireTime:[NSDate ft_currentNanosecondTimeStamp] - self.cacheInvalidTimeInterval];
}
- (void)checkRUMSessionOnErrorDatasWithExpireTime:(long long)expireTime{
    dispatch_sync(self.errorSampledConsumeQueue, ^{
        [FTTrackerEventDBTool performStorageOperation:^{
            if (self.invalidated) return;
            FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
            if (self.pendingPromotionTime > 0) {
                [self finishPreviousCacheRecovery:db];
                // A restarted SDK can inherit a cutoff inside this process's expiry range.
                // Only disjoint expiry is safe while promotion is still pending.
                if (self.pendingPromotionTime >= self.processStartTime) return;
            }
            if (![db hasRecordsWithType:FT_DATA_TYPE_RUM_CACHE]) return;
            long long expire = expireTime > 0 ? expireTime : [NSDate ft_currentNanosecondTimeStamp] - self.cacheInvalidTimeInterval;
            long long cutoff = self.lastErrorTimeInterval;
            if (cutoff > 0 && ![db updateDatasWithType:FT_DATA_TYPE_RUM_CACHE toType:FT_DATA_TYPE_RUM
                                              fromTime:self.processStartTime toTime:cutoff]) return;
            [db deleteDatasWithType:FT_DATA_TYPE_RUM_CACHE fromTime:self.processStartTime toTime:expire];
            FTInnerLogDebug(@"[RUM errorSampledConsume] End");
        }];
    });
}
@end
