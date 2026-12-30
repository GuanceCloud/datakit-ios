//
//  FTTrackDataManager.m
//  FTSDK
//
//  Created by hulilei on 2021/8/4.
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

#import "FTTrackDataManager.h"
#import "FTRecordModel.h"
#import "FTNetworkConnectivity.h"
#import "FTTrackerEventDBTool.h"
#import "FTInnerLog.h"
#import "FTRequest.h"
#import "FTHTTPClient.h"
#import "FTAppLifeCycle.h"
#import "FTConstants.h"
#import <pthread.h>
#import "FTBaseInfoHandler.h"
#import "FTDBDataCachePolicy.h"
#import "FTJSONUtil.h"
#import "FTRUMDataWriteProtocol.h"
#import "FTDataUploadWorker.h"
#import "FTDataWriterWorker.h"
#import "FTNetworkInfoManager.h"
#import "FTSDKCompat.h"

@interface FTTrackDataManager ()<FTAppLifeCycleDelegate,FTNetworkChangeObserver>
/// Whether to enable automatic upload logic (on startup, network status changes, write interval 10s)
@property (atomic, assign) BOOL autoSync;
@property (nonatomic, strong) FTDBDataCachePolicy *dataCachePolicy;
@property (nonatomic, copy) dispatch_block_t uploadWork;
@property (nonatomic, strong) dispatch_source_t timerSource;
@property (nonatomic, strong) FTDataUploadWorker *dataUploadWorker;
@end
@implementation FTTrackDataManager
@synthesize uploadWork = _uploadWork;
@synthesize timerSource = _timerSource;

static NSObject *sharedInstanceLock;
static FTTrackDataManager *sharedInstance = nil;
+ (void)initialize{
    if (self == [FTTrackDataManager class]) {
        sharedInstanceLock = [[NSObject alloc] init];
    }
}
+(instancetype)sharedInstance{
    @synchronized(sharedInstanceLock) {
        if(!sharedInstance){
            FTInnerLogError(@"FTTrackDataManager not initialize or SDK already shutDown");
        }
        return sharedInstance;
    }
    return sharedInstance;
}
+(instancetype)startWithAutoSync:(BOOL)autoSync syncPageSize:(int)syncPageSize syncSleepTime:(int)syncSleepTime{
    @synchronized(sharedInstanceLock) {
        [sharedInstance.dataWriterWorker invalidate];
        sharedInstance = [[FTTrackDataManager alloc]initWithAutoSync:autoSync syncPageSize:syncPageSize syncSleepTime:syncSleepTime];
    }
    return sharedInstance;
}
-(instancetype)initWithAutoSync:(BOOL)autoSync
                   syncPageSize:(int)syncPageSize
                  syncSleepTime:(int)syncSleepTime{
    self = [super init];
    if (self) {
        _dataCachePolicy = [[FTDBDataCachePolicy alloc]init];
        __weak typeof(self) weakSelf = self;
        _dataCachePolicy.callback = ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (strongSelf.autoSync){
                [strongSelf.dataUploadWorker flushWithSleep:YES];
            };
        };
        _dataUploadWorker = [[FTDataUploadWorker alloc]initWithSyncPageSize:syncPageSize syncSleepTime:syncSleepTime];
        _dataWriterWorker = [[FTDataWriterWorker alloc]init];
        _dataUploadWorker.errorSampledConsume = _dataWriterWorker;
        [[FTNetworkConnectivity sharedInstance] start];
        [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:self];
        [FTTrackerEventDBTool sharedManager];
        [self enableAutoSync:autoSync];
    }
    return self;
}

-(FTHTTPClient *)httpClient{
    return _dataUploadWorker.httpClient;
}
- (void)updatePreviousEarlyCrash:(BOOL)previousEarlyCrash {
    [self.dataUploadWorker updatePreviousEarlyCrash:previousEarlyCrash];
}
- (void)enableAutoSync:(BOOL)autoSync{
    self.autoSync = autoSync;
    if (autoSync) {
        [[FTNetworkConnectivity sharedInstance] addNetworkObserver:self];
    }else{
        [self.dataUploadWorker cancelAsynchronously];
        [[FTNetworkConnectivity sharedInstance] removeNetworkObserver:self];
    }
}
- (void)updateAutoSync:(BOOL)autoSync
          syncPageSize:(int)syncPageSize
         syncSleepTime:(int)syncSleepTime{
    [self enableAutoSync:autoSync];
    [self.dataUploadWorker updateSyncPageSize:syncPageSize syncSleepTime:syncSleepTime];
}
-(void)setEnableLimitWithDb:(BOOL)enable size:(long)size discardNew:(BOOL)discardNew{
    if (enable) {
        [self.dataCachePolicy setDBLimitWithSize:size discardNew:discardNew];
    }
}
- (void)setLogCacheLimitCount:(int)count discardNew:(BOOL)discardNew{
    [self.dataCachePolicy setLogCacheLimitCount:count discardNew:discardNew];
}
- (void)setRUMCacheLimitCount:(int)count discardNew:(BOOL)discardNew{
    [self.dataCachePolicy setRumCacheLimitCount:count discardNew:discardNew];
}
- (void)addTrackData:(FTRecordModel *)data type:(FTAddDataType)type{
    if (data == nil) {
        return;
    }
    __block BOOL inserted = NO;
    if (type == FTAddDataLogging) {
        [self.dataCachePolicy addLogData:data];
    } else {
        FTTrackerEventDBTool *db = FTTrackerEventDBTool.sharedManager;
        [FTTrackerEventDBTool performStorageOperation:^{
            if (self.dataCachePolicy.closed) return;
            if (type == FTAddDataRUMCache) inserted = [db insertItem:data];
            if (type == FTAddDataRUM) inserted = [self.dataCachePolicy addRumData:data];
        }];
    }
    [self scheduleUploadAfterInsert:inserted];
}
- (void)addMetric:(FTRecordModel *)record {
    __block BOOL inserted = NO;
    [FTTrackerEventDBTool performStorageOperation:^{
        if (!self.dataCachePolicy.closed) inserted = [self.dataCachePolicy addMetricData:record];
    }];
    [self scheduleUploadAfterInsert:inserted];
}
- (void)scheduleUploadAfterInsert:(BOOL)insertItemResult {
    if(self.autoSync&&[self.dataCachePolicy reachHalfLimit]){
        FTInnerLogDebug(@"[NETWORK] reachHalfLimit start uploading");
        [self flushSyncData];
        return;
    }
    if(self.autoSync && insertItemResult){
        [self.dataUploadWorker flushWithSleep:YES];
    }
}
#pragma mark - Network Change Observer -
- (void)connectivityChanged:(BOOL)connected typeDescription:(NSString *)typeDescription{
    if (connected && self.autoSync){
        [self.dataUploadWorker flushWithSleep:YES];
    }
}
#pragma mark - App Life Cycle-
-(void)applicationDidBecomeActive{
    @try {
        if(self.autoSync){
            [self.dataUploadWorker flushWithSleep:YES];
        }
    }
    @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
}
-(void)applicationWillResignActive{
    @try {
        [self.dataCachePolicy insertCacheToDBWithoutCallback];
    }
    @catch (NSException *exception) {
        FTInnerLogError(@"applicationWillResignActive exception %@",exception);
    }
}
#if FT_HAS_UIKIT
- (void)applicationDidEnterBackground{
    @try {
        [self.dataCachePolicy insertCacheToDBWithoutCallback];
    }
    @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
}
#elif TARGET_OS_OSX
-(void)applicationWillTerminate{
    @try {
        dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC);
        if (![self.dataCachePolicy hasPendingLogWrites]) return;
        [self.dataCachePolicy insertCacheToDBWithoutCallback];
        [FTTrackerEventDBTool waitForLifecycleWritesUntil:deadline];
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
}
#endif
#pragma mark - Upload -
- (void)flushSyncData{
    [self.dataUploadWorker flushWithSleep:NO];
}
- (void)insertCacheToDB{
    [self.dataCachePolicy insertCacheToDB];
}
+ (void)clearAllData {
    @synchronized (sharedInstanceLock) {
        FTDBDataCachePolicy *policy = sharedInstance.dataCachePolicy;
        [FTTrackerEventDBTool enqueueStorageOperation:^{
            if ([FTTrackerEventDBTool.sharedManager deleteAllDatas]) [policy resetPersistedCounts];
            else FTInnerLogError(@"[SDK] Clear All Data Error");
        }];
    }
}
+ (void)shutDown{
    @synchronized(sharedInstanceLock) {
        if (sharedInstance) {
            [sharedInstance.dataWriterWorker invalidate];
            FTDBDataCachePolicy *policy = sharedInstance.dataCachePolicy;
            [sharedInstance.dataUploadWorker invalidateAndCancelPendingUploads];
            [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:sharedInstance];
            // Shutdown returns without waiting for the final flush. Buffered logs can be
            // lost if the process exits before SQLite commits, even after an SDK restart.
            [FTTrackerEventDBTool enqueueStorageOperation:^{
                [policy close];
                [FTTrackerEventDBTool.sharedManager close];
            }];
        }
        sharedInstance = nil;
    }
}
@end
