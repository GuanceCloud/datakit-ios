//
//  FTRumSessionReplay.m
//  SessionReplay
//
//  Created by hulilei on 2022/12/23.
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

#import "FTRumSessionReplay.h"
#import "FTRumSessionReplay+ExternalRecorder.h"
#import "FTResourcesFeature.h"
#import "FTFeatureUpload.h"
#import "FTPerformancePreset.h"
#import "FTFeatureStorage.h"
#import "FTReplayStorage.h"
#import "FTCoreDirectory.h"
#import "FTSessionReplayFeature.h"
#import "FTSessionReplayConfig+Private.h"
#import "FTSessionReplayCoreImports.h"
#import "FTWKWebViewHandler+SessionReplay.h"
#import "FTModuleManager+Replay.h"

static FTReplayAuthorization FTAuthorizationForConsent(FTSessionReplayTrackingConsent consent) {
    switch (consent) {
        case FTSessionReplayTrackingConsentGranted: return FTReplayAuthorizationGranted;
        case FTSessionReplayTrackingConsentPending: return FTReplayAuthorizationPending;
        case FTSessionReplayTrackingConsentNotGranted:
        default: return FTReplayAuthorizationNotGranted;
    }
}

@interface FTFeatureStores : NSObject
@property (nonatomic, strong) FTFeatureStorage *storage;
@property (nonatomic, strong) FTFeatureUpload *upload;
-(instancetype)initWithStorage:(FTFeatureStorage *)storage upload:(FTFeatureUpload *)upload;
@end
@implementation FTFeatureStores
-(instancetype)initWithStorage:(FTFeatureStorage *)storage upload:(FTFeatureUpload *)upload{
    self = [super init];
    if(self){
        _storage = storage;
        _upload = upload;
    }
    return self;
}
@end
@interface FTRumSessionReplay ()<FTSessionReplayLifecycle>
@property (nonatomic, strong) FTCoreDirectory *coreDirectory;
@property (nonatomic, strong) FTPerformancePreset *performancePreset;
@property (nonatomic, strong) NSMutableDictionary<NSString*,FTFeatureStores*>*stores;
@property (nonatomic, strong) NSMutableDictionary<NSString*,id<FTRemoteFeature>>*features;
@property (nonatomic, copy) NSString *source;
@property (atomic, strong) FTReplayStorage *replayStorage;
- (nullable FTSessionReplayFeature *)sessionReplayFeature;
- (nullable id<FTSessionOnErrorDataHandler>)previousProcessErrorHandler;
@end
@implementation FTRumSessionReplay
static FTRumSessionReplay *sharedInstance = nil;
static dispatch_once_t onceToken;
+ (instancetype)sharedInstance {
    dispatch_once(&onceToken, ^{
        sharedInstance = [[super allocWithZone:NULL] init];
    });
    return sharedInstance;
}
-(instancetype)init{
    self = [super init];
    if(self){
        _coreDirectory = [[FTCoreDirectory alloc]initWithSubdirectoryPath:@"com.ft"];
        _performancePreset = [[FTPerformancePreset alloc]init];
        _stores = [NSMutableDictionary new];
        _features = [NSMutableDictionary new];
    }
    return self;
}
- (void)startWithSessionReplayConfig:(FTSessionReplayConfig *)config{
    @synchronized (self) {
    if ([self sessionReplayFeature]) {
        FTInnerLogInfo(@"[session-replay] already initialized; reusing existing feature stores");
        return;
    }
    if(config.sessionReplaySamplingRate<=0&&config.sessionReplayOnErrorSamplingRate<=0){
        FTInnerLogWarning(@"[session-replay] skipped: both sampleRate and sessionReplayOnErrorSampleRate are disabled");
        return;
    }
    FTSessionReplayConfig *copyConfig = [config copy];
    [copyConfig mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];
    FTInnerLogInfo(@"[session-replay] %@",copyConfig.debugDescription);
    [[FTWKWebViewHandler sharedInstance] setEnableLinkRUMKeys:copyConfig.enableLinkRUMKeys];
    FTSessionReplayFeature *sessionReplayFeature = [[FTSessionReplayFeature alloc]initWithConfig:copyConfig];
    // Queue startup recovery before enabling live errors for this feature.
    FTReplayStorage *storage = [self prepareReplayStorage];
    [storage startWithAuthorization:FTAuthorizationForConsent(copyConfig.trackingConsent)
                     errorHandler:[self previousProcessErrorHandler]];
    sessionReplayFeature.replayStorage = storage;
    FTFeatureStores *srStore = [self registerFeature:sessionReplayFeature];
    [self.stores setValue:srStore forKey:sessionReplayFeature.name];
    [self.features setValue:sessionReplayFeature forKey:sessionReplayFeature.name];
    
    FTResourcesFeature *resourcesFeature = [[FTResourcesFeature alloc]init];
    FTFeatureStores *resourceStore = [self registerFeature:resourcesFeature];
    [self.stores setValue:resourceStore forKey:resourcesFeature.name];
    [self.features setValue:resourcesFeature forKey:resourcesFeature.name];
    [sessionReplayFeature startWithRecordStorage:srStore.storage resourceStorage:resourceStore.storage];
    [[FTModuleManager sharedInstance] registerService:@protocol(FTSessionReplayLifecycle) instance:self];
    FTInnerLogInfo(@"[session-replay] initialized success");
    }
}
- (id<FTSessionOnErrorDataHandler>)previousProcessErrorHandler {
    return [FTTrackDataManager sharedInstance].dataWriterWorker;
}

// Called under the lifecycle lock.
- (FTReplayStorage *)prepareReplayStorage {
    FTReplayStorage *storage = self.replayStorage;
    if (!storage) {
        storage = [[FTReplayStorage alloc] initWithDirectory:self.coreDirectory
                                                performance:self.performancePreset];
        self.replayStorage = storage;
    }
    return storage;
}

// Snapshot the active storage instances under the lifecycle lock before queueing file work.
- (NSDictionary<NSString *, FTFeatureStorage *> *)registeredFeatureStorages {
    NSMutableDictionary<NSString *, FTFeatureStorage *> *storages = [NSMutableDictionary dictionaryWithCapacity:self.stores.count];
    [self.stores enumerateKeysAndObjectsUsingBlock:^(NSString *name, FTFeatureStores *store, BOOL *stop) {
        storages[name] = store.storage;
    }];
    return [storages copy];
}

- (void)setTrackingConsent:(FTSessionReplayTrackingConsent)trackingConsent {
    @synchronized (self) {
        if (![self sessionReplayFeature]) return;
        [self.replayStorage applyAuthorization:FTAuthorizationForConsent(trackingConsent)
                            registeredStorages:[self registeredFeatureStorages]];
    }
}

- (void)clearAllSessionReplayData {
    [self clearAllSessionReplayDataWithCompletion:nil];
}

- (void)clearAllSessionReplayDataWithCompletion:(void (^)(BOOL))completion {
    @synchronized (self) {
        FTReplayStorage *storage = [self prepareReplayStorage];
        [storage clearAllData:[self registeredFeatureStorages] completion:completion];
    }
}

- (void)startRecording {
    [[self sessionReplayFeature] startRecording];
}

- (void)stopRecording {
    [[self sessionReplayFeature] stopRecording];
}

- (FTFeatureStores *)registerFeature:(id<FTRemoteFeature>)feature {
    FTPerformancePreset *performance = [self.performancePreset updateWithOverride:feature.performanceOverride];
    FTFeatureStorage *storage = [self.replayStorage storageForFeature:feature.name performance:performance];
    if (!storage) return nil;
    FTFeatureUpload *upload = [self makeUploadForFeature:feature storage:storage];
    return [[FTFeatureStores alloc] initWithStorage:storage upload:upload];
}

- (FTFeatureUpload *)makeUploadForFeature:(id<FTRemoteFeature>)feature storage:(FTFeatureStorage *)storage {
    FTFeatureUpload *upload = [FTFeatureUpload createWithFeatureName:feature.name fileReader:storage.reader
                                                        cacheWriter:storage.cacheWriter requestBuilder:feature.requestBuilder
                                                maxBatchesPerUpload:10 performance:[self.performancePreset updateWithOverride:feature.performanceOverride]
                                                            context:[FTPresetProperty sharedInstance].sessionReplayTags
                                          resourceAvailabilityStore:storage.resourceAvailabilityStore];
    FTReplayStorage *replayStorage = self.replayStorage;
    NSString *featureName = feature.name;
    upload.storageMaintenance = ^{ [replayStorage enqueueMaintenanceForFeature:featureName storage:storage]; };
    return upload;
}

- (void)shutDown {
    @synchronized (self) {
        FTSessionReplayFeature *feature = [self sessionReplayFeature];
        NSArray<FTFeatureStores *> *stores = self.stores.allValues;
        [self.features removeAllObjects];
        [self.stores removeAllObjects];
        // Close both write paths before recorder or uploader teardown can release queued work.
        for (FTFeatureStores *store in stores) [store.storage invalidate];
        [feature shutDown];
        for (FTFeatureStores *store in stores) [store.upload cancel];
    }
}

- (FTSessionReplayFeature *)sessionReplayFeature {
    @synchronized (self) {
        id feature = self.features[@"session-replay"];
        if ([feature isKindOfClass:FTSessionReplayFeature.class]) {
            return feature;
        }
        return nil;
    }
}

@end

@implementation FTRumSessionReplay (ExternalRecorder)

- (NSDictionary<NSString *, id> *)currentExternalRUMContext {
    return [[self sessionReplayFeature] currentExternalRUMContext];
}

- (void)setExternalRecorderActive:(BOOL)active {
    [[self sessionReplayFeature] setExternalRecorderActive:active];
}

- (void)setExternalRecorderActive:(BOOL)active forOwner:(NSString *)owner {
    [[self sessionReplayFeature] setExternalRecorderActive:active forOwner:owner];
}

- (void)setExternalHasReplay:(BOOL)hasReplay {
    [[self sessionReplayFeature] setExternalHasReplay:hasReplay];
}

- (void)setExternalRecordCountForViewID:(NSString *)viewID count:(NSUInteger)count {
    [[self sessionReplayFeature] setExternalRecordCountForViewID:viewID count:count];
}

- (void)writeExternalSegment:(NSString *)segment viewID:(NSString *)viewID {
    [[self sessionReplayFeature] writeExternalSegment:segment viewID:viewID];
}

- (NSString *)saveExternalImageResourceData:(NSData *)data mimeType:(NSString *)mimeType {
    return [[self sessionReplayFeature] saveExternalImageResourceData:data mimeType:mimeType];
}

- (void)updateExternalRecordCount:(NSUInteger)count viewID:(NSString *)viewID {
    [[self sessionReplayFeature] setExternalRecordCountForViewID:viewID count:count];
}

@end

#endif
