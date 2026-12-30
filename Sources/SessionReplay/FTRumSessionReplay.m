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

static NSString *const FTRecordFeatureName = @"session-replay";

@interface FTFeatureStores : NSObject
@property (nonatomic, strong) FTFeatureStorage *storage;
@property (nonatomic, strong) FTFeatureUpload *upload;
- (instancetype)initWithStorage:(FTFeatureStorage *)storage;
@end
@implementation FTFeatureStores
- (instancetype)initWithStorage:(FTFeatureStorage *)storage {
    self = [super init];
    if (self) _storage = storage;
    return self;
}
@end
@interface FTRumSessionReplay ()<FTSessionReplayLifecycle>
@property (nonatomic, strong) FTCoreDirectory *coreDirectory;
@property (nonatomic, strong) FTPerformancePreset *performancePreset;
@property (nonatomic, strong) NSDictionary<NSString *, FTFeatureStores *> *stores;
@property (nonatomic, strong) NSDictionary<NSString *, id<FTRemoteFeature>> *features;
// Protected by the lifecycle lock, including publication after directory preparation.
@property (nonatomic, assign) NSUInteger shutdownGeneration;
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
        _stores = @{};
        _features = @{};
    }
    return self;
}
- (void)startWithSessionReplayConfig:(FTSessionReplayConfig *)config {
    FTModuleManager *modules = FTModuleManager.sharedInstance;
    NSObject *token = modules.replayStartupToken;
    if (!token || !config) return;
    NSUInteger generation;
    FTReplayStorage *storage;
    @synchronized (self) {
        if (self.stores.count) {
            FTInnerLogInfo(@"[session-replay] already initialized; reusing existing feature stores");
            return;
        }
        // Zero rates leave recording idle but still allow cached and live remote updates.
        generation = self.shutdownGeneration;
        storage = [self prepareReplayStorage];
    }
    if (!storage) return;
    FTSessionReplayConfig *copyConfig = [config copy];
    [copyConfig mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];

    // Prepare on the caller outside the lifecycle lock. Shutdown can retire
    // this start without waiting for directory creation or the file queue.
    FTFeatureStorage *recordStorage = [storage prepareStorageForFeature:FTRecordFeatureName
        performance:[self.performancePreset updateWithOverride:FTSessionReplayFeature.recordPerformanceOverride]];
    if (!recordStorage) return;

    FTResourcesFeature *resourcesFeature = [FTResourcesFeature new];
    FTFeatureStorage *resourceStorage = [storage prepareStorageForFeature:resourcesFeature.name
        performance:[self.performancePreset updateWithOverride:resourcesFeature.performanceOverride]];
    if (!resourceStorage) {
        [recordStorage invalidate];
        return;
    }

    id<FTSessionOnErrorDataHandler> errorHandler = [self previousProcessErrorHandler];
    @synchronized (self) {
        // Core must be able to stop this instance before recovery, listeners or uploads start.
        if (generation != self.shutdownGeneration || self.stores.count ||
            ![modules registerReplayLifecycle:self forStartupToken:token]) {
            [resourceStorage invalidate];
            [recordStorage invalidate];
            return;
        }

        // Bind both stores together so a reentrant shutdown can invalidate the entire pair.
        self.stores = @{FTRecordFeatureName: [[FTFeatureStores alloc] initWithStorage:recordStorage],
                        resourcesFeature.name: [[FTFeatureStores alloc] initWithStorage:resourceStorage]};
        // Queue recovery before the feature subscribes to live RUM errors.
        [storage startWithAuthorization:copyConfig.initialAuthorization errorHandler:errorHandler];
        [[FTWKWebViewHandler sharedInstance] setEnableLinkRUMKeys:copyConfig.enableLinkRUMKeys];
        FTSessionReplayFeature *feature = [[FTSessionReplayFeature alloc] initWithConfig:copyConfig replayStorage:storage];
        if (recordStorage.invalidated) {
            [feature shutDown];
            return;
        }
        self.features = @{feature.name: feature, resourcesFeature.name: resourcesFeature};
        for (id<FTRemoteFeature> part in @[feature, resourcesFeature]) {
            FTFeatureStores *store = self.stores[part.name];
            store.upload = [self makeUploadForFeature:part storage:store.storage];
            if (store.storage.invalidated) {
                [store.upload cancel];
                return;
            }
        }
        [feature startWithRecordStorage:recordStorage resourceStorage:resourceStorage];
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
        if (!self.coreDirectory) self.coreDirectory = [[FTCoreDirectory alloc] initWithSubdirectoryPath:@"com.ft"];
        if (!self.coreDirectory) return nil;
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

#if 0 // Tracking consent is reserved for future use.
- (void)setTrackingConsent:(FTSessionReplayTrackingConsent)trackingConsent {
    [self applyReplayAuthorization:[FTSessionReplayConfig authorizationForConsent:trackingConsent]];
}
#endif

- (void)applyReplayAuthorization:(FTReplayAuthorization)authorization {
    @synchronized (self) {
        if (![self sessionReplayFeature]) return;
        [self.replayStorage applyAuthorization:authorization
                            registeredStorages:[self registeredFeatureStorages]];
    }
}

- (void)clearAllSessionReplayData {
    [self clearAllSessionReplayDataWithCompletion:nil];
}

- (void)clearAllSessionReplayDataWithCompletion:(void (^)(BOOL))completion {
    @synchronized (self) {
        FTReplayStorage *storage = [self prepareReplayStorage];
        if (!storage) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
            return;
        }
        [storage clearAllData:[self registeredFeatureStorages] completion:completion];
    }
}

- (void)startRecording {
    [[self sessionReplayFeature] startRecording];
}

- (void)stopRecording {
    [[self sessionReplayFeature] stopRecording];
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
        self.shutdownGeneration++;
        FTSessionReplayFeature *feature = [self sessionReplayFeature];
        NSArray<FTFeatureStores *> *stores = self.stores.allValues;
        self.features = @{};
        self.stores = @{};
        // Close both write paths before recorder or uploader teardown can release queued work.
        for (FTFeatureStores *store in stores) [store.storage invalidate];
        [feature shutDown];
        for (FTFeatureStores *store in stores) [store.upload cancel];
    }
}

- (FTSessionReplayFeature *)sessionReplayFeature {
    @synchronized (self) {
        id feature = self.features[FTRecordFeatureName];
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
