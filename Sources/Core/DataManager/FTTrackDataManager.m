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
        _dataUploadWorker.counter = _dataCachePolicy;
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
    //Data writing doesn't need additional thread processing, data collection combinations except crash data are all performed in sub-threads
    BOOL insertItemResult = NO;
    switch (type) {
        case FTAddDataRUMCache:
            insertItemResult = [[FTTrackerEventDBTool sharedManager] insertItem:data];
            break;
        case FTAddDataLogging:
            [self.dataCachePolicy addLogData:data];
            break;
        case FTAddDataRUM:
            insertItemResult = [self.dataCachePolicy addRumData:data];
            break;
    }
    [self scheduleUploadAfterInsert:insertItemResult];
}
- (void)addMetric:(FTRecordModel *)record {
    [self scheduleUploadAfterInsert:[self.dataCachePolicy addMetricData:record]];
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
#else
-(void)applicationWillTerminate{
    @try {
        [self.dataCachePolicy insertCacheToDBWithoutCallback];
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
+ (void)shutDown{
    @synchronized(sharedInstanceLock) {
        if (sharedInstance) {
            [sharedInstance.dataCachePolicy insertCacheToDBWithoutCallback];
            [sharedInstance.dataUploadWorker invalidateAndCancelPendingUploads];
            [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:sharedInstance];
            [[FTTrackerEventDBTool sharedManager] close];
        }
        sharedInstance = nil;
    }
}
@end
