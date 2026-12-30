//
//  FTLogDataCache.m
//  FTMobileSDK
//
//  Created by hulilei on 2024/5/17.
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

#import "FTDBDataCachePolicy.h"
#import "FTDiagnosticsBridge.h"
#import "FTRecordModel.h"
#import "FTTrackerEventDBTool.h"
#import "FTConstants.h"
#import "FTInternalConstants.h"
#import "FTInnerLog.h"
#import "FTSerialTimer.h"
#import <pthread.h>

static const NSUInteger kLogMemoryCacheFlushCount = 20;
static const NSTimeInterval kLogMemoryCacheFlushDelay = 0.1;
static const NSTimeInterval kLogMemoryCacheFlushLeeway = 0.01;
static const NSInteger kDBLimitRemoveCount = 100;

@interface FTDBDataCachePolicy() <FTStorageQuota>

@property (atomic, assign) int logCacheLimitCount;
/// Whether to discard the latest data when logging type data exceeds the maximum value
@property (atomic, assign) BOOL logDiscardNew;
@property (atomic, assign) int  rumCacheLimitCount;
/// Whether to discard the latest data when logging type data exceeds the maximum value
@property (atomic, assign) BOOL rumDiscardNew;
@property (nonatomic, strong) NSMutableArray *messageCaches;
@property (nonatomic, strong) FTSerialTimer *logFlushTimer;
@property (nonatomic, assign) BOOL enableLimitWithDbSize;
@property (nonatomic, assign) long dbLimitSize;
@property (atomic, assign) NSInteger logCount;
@property (atomic, assign) NSInteger rumCount;
// Storage queue only. Uploads can only lower this upper bound.
@property (nonatomic, strong) NSNumber *metricCountBound;

@end
@implementation FTDBDataCachePolicy{
    pthread_mutex_t _logCacheLock;
    // Protected by _logCacheLock. Each drain removes a prefix of the same FIFO.
    uint64_t _logSequence;
#if TARGET_OS_OSX
    // The serial storage queue persists one batch at a time. AppKit reads under _logCacheLock.
    BOOL _logWriteInProgress;
#endif
}
- (instancetype)init{
    self = [super init];
    if(self){
        _enableLimitWithDbSize = NO;
        pthread_mutex_init(&_logCacheLock, NULL);
        _rumCacheLimitCount = FT_DB_RUM_MAX_COUNT;
        _logCacheLimitCount = FT_DB_LOG_MAX_COUNT;
        _messageCaches = [NSMutableArray array];
        [FTTrackerEventDBTool enqueueStorageOperation:^{
            FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
            db.quota = self;
            [self restoreCountsFromDatabase:db];
        }];
        __weak typeof(self) weakSelf = self;
        _logFlushTimer = [[FTSerialTimer alloc] initWithEventHandler:^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf flushLogCache];
        }];
    }
    return self;
}
-(void)setDBLimitWithSize:(long)size discardNew:(BOOL)discardNew{
    _enableLimitWithDbSize = YES;
    _dbLimitSize = size;
    _dbDiscardNew = discardNew;
}
- (void)setLogCacheLimitCount:(int)count discardNew:(BOOL)discardNew{
    _logCacheLimitCount = count;
    _logDiscardNew = discardNew;

}
- (void)setRumCacheLimitCount:(int)count discardNew:(BOOL)discardNew{
    _rumCacheLimitCount = count;
    _rumDiscardNew = discardNew;
}
- (void)addLogData:(id)data{
    if (!data) {
        return;
    }
    BOOL shouldFlush = NO;
    pthread_mutex_lock(&_logCacheLock);
    if (_closed) {
        pthread_mutex_unlock(&_logCacheLock);
        return;
    }
    self.logCount += 1;
    [self.messageCaches addObject:data];
    _logSequence++;
    shouldFlush = self.messageCaches.count >= kLogMemoryCacheFlushCount;
    pthread_mutex_unlock(&_logCacheLock);
    if (shouldFlush) {
        [self flushLogCache];
    } else {
        [self scheduleLogCacheFlush];
    }
}
- (void)restoreCountsFromDatabase:(FTTrackerEventDBTool *)db {
    self.rumCount = [db getDatasCountWithType:FT_DATA_TYPE_RUM];
    NSInteger persisted = [db getDatasCountWithType:FT_DATA_TYPE_LOGGING];
    pthread_mutex_lock(&_logCacheLock);
    self.logCount = persisted + self.messageCaches.count;
    pthread_mutex_unlock(&_logCacheLock);
}
- (BOOL)addMetricData:(id)data {
    if (self.enableLimitWithDbSize) return [self persistWithSizeLimit:@[data] type:FT_DATA_TYPE_METRIC];
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    // Uploads can only lower this bound. Recheck when it would force eviction.
    if (!_metricCountBound || _metricCountBound.integerValue >= FT_DB_RUM_MAX_COUNT) {
        _metricCountBound = @([db getDatasCountWithType:FT_DATA_TYPE_METRIC]);
    }
    NSInteger count = _metricCountBound.integerValue;
    NSInteger evict = count >= FT_DB_RUM_MAX_COUNT ? kDBLimitRemoveCount : 0;
    if (![self persist:@[data] replacing:evict type:FT_DATA_TYPE_METRIC]) return NO;
    _metricCountBound = @(count + 1 - evict);
    return YES;
}
- (BOOL)addRumData:(id)data {
    if (self.enableLimitWithDbSize) return [self persistWithSizeLimit:@[data] type:FT_DATA_TYPE_RUM];
    NSInteger overflow = MAX(0, self.rumCount + 1 - self.rumCacheLimitCount);
    if (overflow && self.rumDiscardNew) {
        [FTDiagnosticsBridge record:@"discard" channel:@"rum" count:1 bytes:-1 reason:@"cache_policy"];
        return NO;
    }
    if (![self persist:@[data] replacing:overflow type:FT_DATA_TYPE_RUM]) return NO;
    self.rumCount += 1 - overflow;
    return YES;
}
// Count limits only replace rows from the same channel.
- (BOOL)persist:(NSArray *)items replacing:(NSInteger)count type:(NSString *)type {
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    if (!count) return items.count == 1 ? [db insertItem:items.firstObject] : [db insertItemsWithDatas:items];
    return [db insertItemsWithDatas:items makeRoomFirst:NO eviction:^NSInteger(int64_t firstID) {
        NSInteger removed = [db deleteOldestRowsWithType:type count:count beforeID:firstID];
        return removed == count ? removed : FTEvictionFailed;
    }];
}
// Only older rows can make space for an incoming batch. Publish quota deltas
// after commit so a failed eviction cannot charge another channel.
- (BOOL)persistWithSizeLimit:(NSArray *)items type:(NSString *)type {
    FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
    BOOL rum = [type isEqualToString:FT_DATA_TYPE_RUM];
    BOOL log = [type isEqualToString:FT_DATA_TYPE_LOGGING];
    BOOL discardNew = self.dbDiscardNew;
    long long limit = self.dbLimitSize;
    long long previousSize = [db checkDatabaseSize];
    if (previousSize < 0) return NO;
    self.currentDbSize = previousSize;
    BOOL full = previousSize >= limit;
    // Avoid a doomed delete-and-rollback sweep when the protected payload
    // and incoming batch alone already reach the limit. SQLite pages add overhead.
    BOOL reject = discardNew && full && !rum;
    if (!discardNew) {
        long long bytes = 0;
        for (FTRecordModel *item in items) {
            bytes += [item.data lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        }
        reject = bytes >= limit || (full && [db protectedCacheBlocksBytes:bytes limit:limit logOnly:log]);
    }
    if (reject) {
        [FTDiagnosticsBridge record:@"discard" channel:type count:items.count bytes:-1 reason:@"cache_policy"];
        return NO;
    }
    __block NSInteger logsRemoved = 0, rumRemoved = 0, metricsRemoved = 0;
    __block long long size = previousSize;
    __block int64_t cursor = 0;
    __block BOOL logsExhausted = NO;
    __block BOOL replaceOldest = full && (rum || log);
    BOOL inserted = [db insertItemsWithDatas:items makeRoomFirst:full && !discardNew eviction:^NSInteger(int64_t firstID) {
        if (replaceOldest) {
            replaceOldest = NO;
            // RUM has priority over Log even when the policy discards new data.
            NSInteger batch = log ? (NSInteger)items.count : kDBLimitRemoveCount;
            logsRemoved = [db deleteOldestRowsWithType:FT_DATA_TYPE_LOGGING count:batch beforeID:firstID];
            if (logsRemoved < 0) return FTEvictionFailed;
            if (!logsRemoved && (log || discardNew)) return FTEvictionNoSpace;
            logsExhausted = logsRemoved < batch;
            if (!logsRemoved) {
                rumRemoved = [db deleteOldestRowsWithType:FT_DATA_TYPE_RUM count:1 beforeID:firstID];
                if (rumRemoved < 0) return FTEvictionFailed;
            }
        }
        size = [db checkDatabaseSize];
        while (!discardNew && size >= limit) {
            if (!logsExhausted) {
                NSInteger logs = [db deleteOldestRowsWithType:FT_DATA_TYPE_LOGGING count:kDBLimitRemoveCount beforeID:firstID];
                if (logs < 0) return FTEvictionFailed;
                logsRemoved += logs;
                logsExhausted = logs < kDBLimitRemoveCount;
            } else {
                if (log) return FTEvictionNoSpace;
                NSCountedSet *types = [db deleteOldestUploadRows:kDBLimitRemoveCount beforeID:firstID cursor:&cursor];
                if (!types) return FTEvictionFailed;
                if (!types.count) return FTEvictionNoSpace;
                rumRemoved += [types countForObject:FT_DATA_TYPE_RUM];
                metricsRemoved += [types countForObject:FT_DATA_TYPE_METRIC];
            }
            size = [db checkDatabaseSize];
        }
        return size >= 0 ? logsRemoved + rumRemoved + metricsRemoved : FTEvictionFailed;
    }];
    if (!inserted) return NO;
    self.currentDbSize = size;
    [self decreaseLogCount:logsRemoved];
    self.rumCount = MAX(0, self.rumCount - rumRemoved) + (rum ? 1 : 0);
    return YES;
}
- (BOOL)reachHalfLimit{
    if(_enableLimitWithDbSize){
        return self.dbLimitSize>0 && self.currentDbSize > self.dbLimitSize / 2;
    }else{
        return [self reachLogHalfLimit] || [self reachRumHalfLimit];
    }
}
// Added log count exceeds half the limit
- (BOOL)reachLogHalfLimit{
    pthread_mutex_lock(&_logCacheLock);
    BOOL reach = self.logCacheLimitCount > 0 && self.logCount > self.logCacheLimitCount / 2;
    pthread_mutex_unlock(&_logCacheLock);
    return reach;
}
- (BOOL)reachRumHalfLimit{
    return self.rumCacheLimitCount > 0 && self.rumCount > self.rumCacheLimitCount / 2;
}

- (void)scheduleLogCacheFlush{
    [self.logFlushTimer scheduleAfter:kLogMemoryCacheFlushDelay leeway:kLogMemoryCacheFlushLeeway];
}
- (void)cancelLogCacheFlush{
    [self.logFlushTimer cancel];
}
- (void)decreaseLogCount:(NSInteger)count{
    if (count <= 0) {
        return;
    }
    pthread_mutex_lock(&_logCacheLock);
    self.logCount = MAX(0, self.logCount - count);
    pthread_mutex_unlock(&_logCacheLock);
}
#if TARGET_OS_OSX
- (BOOL)hasPendingLogWrites {
    pthread_mutex_lock(&_logCacheLock);
    BOOL pending = self.messageCaches.count > 0 || _logWriteInProgress;
    pthread_mutex_unlock(&_logCacheLock);
    return pending;
}
#endif
- (NSArray *)drainLogCacheThrough:(uint64_t)sequence {
    pthread_mutex_lock(&_logCacheLock);
    uint64_t later = _logSequence > sequence ? _logSequence - sequence : 0;
    NSUInteger count = self.messageCaches.count;
    NSArray *array = @[];
    if (count > later) {
        NSRange prefix = NSMakeRange(0, count - later);
        array = [self.messageCaches subarrayWithRange:prefix];
        [self.messageCaches removeObjectsInRange:prefix];
#if TARGET_OS_OSX
        _logWriteInProgress = YES;
#endif
    }
    pthread_mutex_unlock(&_logCacheLock);
    return array;
}
- (void)resetPersistedCounts {
    self.rumCount = 0;
    self.currentDbSize = 0;
    self.metricCountBound = nil;
    pthread_mutex_lock(&_logCacheLock);
    self.logCount = self.messageCaches.count;
    pthread_mutex_unlock(&_logCacheLock);
}
- (void)close {
    [self.logFlushTimer invalidate];
    pthread_mutex_lock(&_logCacheLock);
    _closed = YES;
    pthread_mutex_unlock(&_logCacheLock);
    [self persistLogCacheThrough:UINT64_MAX];
}
- (BOOL)persistLogCacheThrough:(uint64_t)sequence {
    NSArray *logs = [self drainLogCacheThrough:sequence];
    if (!logs.count) return NO;
#if TARGET_OS_OSX
    @try {
        return [self persistDrainedLogs:logs];
    } @finally {
        pthread_mutex_lock(&_logCacheLock);
        _logWriteInProgress = NO;
        pthread_mutex_unlock(&_logCacheLock);
    }
#else
    return [self persistDrainedLogs:logs];
#endif
}
- (BOOL)persistDrainedLogs:(NSArray *)logs {
    NSInteger count = logs.count;
    if (self.enableLimitWithDbSize) {
        if ([self persistWithSizeLimit:logs type:FT_DATA_TYPE_LOGGING]) return YES;
        [self decreaseLogCount:count];
        return NO;
    }
    pthread_mutex_lock(&_logCacheLock);
    // Later buffered logs have their own admission decision.
    NSInteger persisted = MAX(0, self.logCount - (NSInteger)self.messageCaches.count - count);
    pthread_mutex_unlock(&_logCacheLock);
    BOOL discardNew = self.logDiscardNew;
    NSInteger overflow = MAX(0, persisted + count - self.logCacheLimitCount);
    NSInteger evict = discardNew ? 0 : MIN(persisted, overflow);
    NSInteger drop = MIN(count, overflow - evict);
    if (drop) {
        [self decreaseLogCount:drop];
        [FTDiagnosticsBridge record:@"discard" channel:@"log" count:drop bytes:-1 reason:@"cache_policy"];
        if (drop == count) return NO;
        logs = [logs subarrayWithRange:NSMakeRange(discardNew ? 0 : drop, count - drop)];
    }
    BOOL inserted = [self persist:logs replacing:evict type:FT_DATA_TYPE_LOGGING];
    [self decreaseLogCount:inserted ? evict : (NSInteger)logs.count];
    return inserted;
}
// Snapshot before waiting for storage. Even a timer already in flight can run
// earlier lifecycle work while a clear and another log arrive.
- (uint64_t)pendingLogSequence {
    pthread_mutex_lock(&_logCacheLock);
    [self cancelLogCacheFlush];
    uint64_t sequence = self.messageCaches.count ? _logSequence : 0;
    pthread_mutex_unlock(&_logCacheLock);
    return sequence;
}
- (void)flushLogCache {
    uint64_t sequence = [self pendingLogSequence];
    if (!sequence) return;
    __block BOOL inserted = NO;
    [FTTrackerEventDBTool performStorageOperation:^{
        if (!self.closed) inserted = [self persistLogCacheThrough:sequence];
    }];
    if (inserted && self.callback) self.callback();
}
- (void)insertCacheToDB{
    [self flushLogCache];
}
- (void)insertCacheToDBWithoutCallback{
    uint64_t sequence = [self pendingLogSequence];
    if (!sequence) return;
    [FTTrackerEventDBTool enqueueStorageOperation:^{
        if (!self.closed) [self persistLogCacheThrough:sequence];
    }];
}
#pragma mark --------- FTUploadCountProtocol ----------
- (void)uploadLogCount:(NSInteger)count{
    [self decreaseLogCount:count];
}
- (void)didPromoteRUMCount:(NSInteger)count {
    self.rumCount += count;
}
- (void)uploadRUMCount:(NSInteger)count{
    self.rumCount = MAX(0, self.rumCount - count);
}
-(void)dealloc{
    [self.logFlushTimer invalidate];
    pthread_mutex_destroy(&_logCacheLock);
}
@end
