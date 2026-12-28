//
//  FTFeatureStorage.m
//  SessionReplay
//
//  Created by hulilei on 2024/6/21.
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

#import "FTFeatureStorage.h"
#import "FTFeatureDirectories.h"
#import "FTFilesOrchestrator.h"
#import "FTDirectory.h"
#import "FTFile.h"
#import "FTPerformancePreset.h"
#import "FTFileWriter.h"
#import "FTDataReader.h"
#import "FTFileReader.h"
#import "FTSessionReplayCoreImports.h"
#import "FTTmpCacheManager.h"
#import "FTProcessSuddenTerminationControl.h"
#import "FTReplayStorage.h"

static NSString * const FTWebViewFilePrefix = @"w";

@interface FTNoOpWriter : NSObject<FTWriter>
@end

@implementation FTNoOpWriter
- (void)write:(NSData *)datas {
}

- (void)write:(NSData *)datas forceNewFile:(BOOL)update {
}
@end

@interface FTFeatureStorage()
// File queue owns mutations. Native encoding can read the committed set under its lock.
@property (nonatomic, strong) NSMutableSet<NSString *> *scheduledIdentifiers;
// File queue only. Subset of scheduledIdentifiers backed by pending appends.
@property (nonatomic, strong) NSMutableSet<NSString *> *pendingScheduledIdentifiers;
@property (nonatomic, assign) BOOL wasErrorSampled;
@property (nonatomic, strong) FTFilesOrchestrator *authorizedFilesOrchestrator;
@property (nonatomic, strong, nullable) FTFilesOrchestrator *unauthorizedFilesOrchestrator;
@property (nonatomic, strong, nullable) FTFilesOrchestrator *cacheAuthorizedFilesOrchestrator;
@property (nonatomic, strong) FTFilesOrchestrator *webAuthorizedFilesOrchestrator;
@property (nonatomic, strong, nullable) FTFilesOrchestrator *webUnauthorizedFilesOrchestrator;
@property (nonatomic, strong, nullable) FTFilesOrchestrator *webCacheAuthorizedFilesOrchestrator;
@property (nonatomic, strong) FTPerformancePreset *performance;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) FTFeatureDirectories *directories;
@property (nonatomic, strong) id<FTWriter> authorizedWriter;
@property (nonatomic, strong) id<FTWriter> pendingWriter;
@property (nonatomic, strong) id<FTWriter> errorSampledWriter;
@property (nonatomic, strong) id<FTWriter> pendingCacheWriter;
@property (nonatomic, strong) id<FTWriter> webViewPendingCacheWriter;
@property (nonatomic, strong, nullable) id<FTCacheWriter> cacheWriter;
@property (nonatomic, strong) id<FTWriter> webViewAuthorizedWriter;
@property (nonatomic, strong) id<FTWriter> webViewPendingWriter;
@property (nonatomic, strong) id<FTWriter> webViewCacheWriter;
@property (nonatomic, strong) id<FTWriter> noOpWriter;
@property (nonatomic, assign) BOOL cacheWriterActive;
@property (atomic, assign) BOOL invalidated;
// Updated in append/migration order. External segments and WebView have their own baselines.
@property (atomic, assign) BOOL nativeBaselineMissing;
@property (nonatomic, assign) BOOL hasPendingNativeFrame;
@property (nonatomic, strong) dispatch_queue_t contextQueue;
@property (nonatomic, assign) BOOL managedByReplayStorage;
@end

@interface FTReplayQueuedWriter : NSObject<FTWriter>
@property (nonatomic, weak) FTFeatureStorage *storage;
@property (nonatomic, assign) BOOL errorSampled;
@property (nonatomic, assign) BOOL web;
@end

@implementation FTReplayQueuedWriter
- (void)write:(NSData *)data {
    [self write:data forceNewFile:NO];
}
- (void)write:(NSData *)data forceNewFile:(BOOL)force {
    [self writeAdmittedData:data forceNewFile:force admission:nil completion:nil];
}
- (void)writeAdmittedData:(NSData *)data forceNewFile:(BOOL)force
               admission:(BOOL (^)(void))admission completion:(void (^)(BOOL))completion {
    [self enqueueData:data forceNewFile:force admission:admission completion:^(BOOL appended, BOOL pending) {
        if (completion) completion(appended);
    } baseline:nil];
}
- (void)writeNativeData:(NSData *)data forceNewFile:(BOOL)force
              admission:(BOOL (^)(void))admission baseline:(NSData *(^)(void))baseline {
    [self enqueueData:data forceNewFile:force admission:admission completion:nil baseline:baseline];
}
- (void)enqueueData:(NSData *)data forceNewFile:(BOOL)force admission:(BOOL (^)(void))admission
         completion:(void (^)(BOOL appended, BOOL pending))completion baseline:(NSData *(^)(void))baseline {
    FTFeatureStorage *storage = self.storage;
    if ((!data.length && !baseline) || !storage) {
        if (completion) completion(NO, NO);
        return;
    }
    NSData *encoded = [data copy];
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:storage.queue operation:^{
        BOOL (^mayAppend)(void) = ^BOOL {
            return !storage.invalidated && (!admission || admission());
        };
        // A previous queued frame may have resolved since the processor built this delta.
        BOOL recover = baseline && storage.nativeBaselineMissing;
        if (!encoded.length && !recover) return;
        BOOL appended = NO;
        BOOL pending = NO;
        @try {
            FTReplayAuthorization authorization = storage.currentAuthorization ? storage.currentAuthorization() : FTReplayAuthorizationNotGranted;
            if (authorization == FTReplayAuthorizationNotGranted || !mayAppend()) return;
            pending = authorization == FTReplayAuthorizationPending;
            if (pending && storage.canUsePendingFiles && !storage.canUsePendingFiles()) return;
            id<FTWriter> writer;
            if (self.errorSampled) {
                writer = self.web ? (pending ? storage.webViewPendingCacheWriter : storage.webViewCacheWriter) :
                    (pending ? storage.pendingCacheWriter : storage.errorSampledWriter);
            } else {
                writer = self.web ? (pending ? storage.webViewPendingWriter : storage.webViewAuthorizedWriter) :
                    (pending ? storage.pendingWriter : storage.authorizedWriter);
            }
            if ([writer isKindOfClass:FTFileWriter.class]) {
                NSData *payload = recover ? baseline() : encoded;
                if (!payload.length) return;
                FTFileWriter *fileWriter = (FTFileWriter *)writer;
                NSUInteger revision = self.errorSampled && storage.errorRevision ? storage.errorRevision() : 0;
                BOOL rotate = fileWriter.errorRevision != revision;
                appended = [fileWriter appendData:payload forceNewFile:force || rotate admission:mayAppend];
                if (appended) fileWriter.errorRevision = revision;
            }
        } @catch (NSException *exception) {
            FTInnerLogError(@"[Session Replay] Failed to store Replay payload.");
        } @finally {
            if (baseline) {
                storage.nativeBaselineMissing = !appended;
                if (appended) storage.hasPendingNativeFrame = pending;
            }
            if (completion) completion(appended, pending);
        }
    }];
}
@end

static void *FTStorageContextQueueKey = &FTStorageContextQueueKey;
static void *FTStorageFileQueueKey = &FTStorageFileQueueKey;
static NSString *FTScheduledKey(NSString *identifier, NSString *destination) {
    return destination ? [destination stringByAppendingString:identifier] : identifier;
}

@implementation FTFeatureStorage

-(instancetype)initWithFeatureName:(NSString *)featureName
                             queue:(dispatch_queue_t)queue
                       directories:(FTFeatureDirectories *)directories
                       performance:(FTPerformancePreset *)performance{
    return [self initWithFeatureName:featureName queue:queue contextQueue:dispatch_queue_create("com.ft.replay.context", DISPATCH_QUEUE_SERIAL) directories:directories performance:performance];
}
- (instancetype)initWithFeatureName:(NSString *)featureName
                              queue:(dispatch_queue_t)queue
                       contextQueue:(dispatch_queue_t)contextQueue
                        directories:(FTFeatureDirectories *)directories
                        performance:(FTPerformancePreset *)performance {
    return [self initWithFeatureName:featureName queue:queue contextQueue:contextQueue
                         directories:directories performance:performance managedByReplayStorage:NO resourceAvailabilityStore:nil];
}
- (instancetype)initWithFeatureName:(NSString *)featureName queue:(dispatch_queue_t)queue
                      contextQueue:(dispatch_queue_t)contextQueue directories:(FTFeatureDirectories *)directories
                       performance:(FTPerformancePreset *)performance managedByReplayStorage:(BOOL)managedByReplayStorage
          resourceAvailabilityStore:(FTResourceAvailabilityStore *)resourceAvailabilityStore {
    self = [super init];
    if(self){
        _contextQueue = contextQueue;
        dispatch_queue_set_specific(contextQueue, FTStorageContextQueueKey, (__bridge void *)contextQueue, NULL);
        _queue = queue;
        dispatch_queue_set_specific(queue, FTStorageFileQueueKey, (__bridge void *)queue, NULL);
        _performance = performance;
        _directories = directories;
        _managedByReplayStorage = managedByReplayStorage;
        _resourceAvailabilityStore = resourceAvailabilityStore;
        if ([featureName isEqualToString:@"session-replay-resources"]) {
            _scheduledIdentifiers = [NSMutableSet new];
            _pendingScheduledIdentifiers = [NSMutableSet new];
        }
        _noOpWriter = [[FTNoOpWriter alloc]init];
        _authorizedFilesOrchestrator = [self orchestratorForDirectory:directories.granted];
        _unauthorizedFilesOrchestrator = [self orchestratorForDirectory:directories.pending];
        _cacheAuthorizedFilesOrchestrator = [self orchestratorForDirectory:directories.errorSampled];
        // WebView records share the native record directories. Keep the "w" file prefix
        // to avoid same-millisecond native/web file collisions and preserve web file identity.
        _webAuthorizedFilesOrchestrator = [self orchestratorForDirectory:directories.granted prefix:FTWebViewFilePrefix];
        _webUnauthorizedFilesOrchestrator = [self orchestratorForDirectory:directories.pending prefix:FTWebViewFilePrefix];
        _webCacheAuthorizedFilesOrchestrator = [self orchestratorForDirectory:directories.errorSampled prefix:FTWebViewFilePrefix];
        if (managedByReplayStorage) {
            FTFilesOrchestrator *pendingCache = [self orchestratorForDirectory:directories.pendingErrorSampled];
            FTFilesOrchestrator *webPendingCache = [self orchestratorForDirectory:directories.pendingErrorSampled prefix:FTWebViewFilePrefix];
            pendingCache.usesUniqueFileNames = YES;
            webPendingCache.usesUniqueFileNames = YES;
            _pendingCacheWriter = [self fileWriterForOrchestrator:pendingCache] ?: _noOpWriter;
            _webViewPendingCacheWriter = [self fileWriterForOrchestrator:webPendingCache] ?: _noOpWriter;
            _cacheAuthorizedFilesOrchestrator.usesUniqueFileNames = YES;
            _webCacheAuthorizedFilesOrchestrator.usesUniqueFileNames = YES;
            _authorizedFilesOrchestrator.usesUniqueFileNames = YES;
            _unauthorizedFilesOrchestrator.usesUniqueFileNames = YES;
            _webAuthorizedFilesOrchestrator.usesUniqueFileNames = YES;
            _webUnauthorizedFilesOrchestrator.usesUniqueFileNames = YES;
        }
        _authorizedWriter = [self fileWriterForOrchestrator:_authorizedFilesOrchestrator] ?: _noOpWriter;
        _pendingWriter = [self fileWriterForOrchestrator:_unauthorizedFilesOrchestrator] ?: _noOpWriter;
        _errorSampledWriter = [self fileWriterForOrchestrator:_cacheAuthorizedFilesOrchestrator] ?: _noOpWriter;
        if (_cacheAuthorizedFilesOrchestrator && !managedByReplayStorage) {
            _cacheWriter = [[FTTmpCacheManager alloc]initWithCacheFileWriter:_errorSampledWriter
                                                              cacheDirectory:directories.errorSampled
                                                                    directory:directories.granted
                                                                        queue:queue];
        }
        _webViewAuthorizedWriter = [self fileWriterForOrchestrator:_webAuthorizedFilesOrchestrator] ?: _noOpWriter;
        _webViewPendingWriter = [self fileWriterForOrchestrator:_webUnauthorizedFilesOrchestrator] ?: _noOpWriter;
        _webViewCacheWriter = [self fileWriterForOrchestrator:_webCacheAuthorizedFilesOrchestrator] ?: _noOpWriter;
    }
    return self;
}

- (id<FTWriter>)writer{
    return self.authorizedWriter;
}
- (id<FTWriter>)webViewWriter{
    return self.webViewAuthorizedWriter;
}
- (void)writeResourceData:(NSData *)data identifier:(NSString *)identifier
                   writer:(id<FTWriter>)writer sampleState:(FTRecordingSampleState)sampleState
                admission:(BOOL (^)(void))admission completion:(void (^)(BOOL))completion {
    // Admission may run more than once. Reserve once and roll back on the same serial
    // file queue, before dispatching a receipt that could outlive this registration.
    __block BOOL duplicate = NO;
    __block NSString *key = nil;
    BOOL (^reserve)(void) = ^BOOL{
        if (!admission()) return NO;
        if (!key && identifier) {
            [self applyResourceSampleState:sampleState];
            NSString *destination = self.resourceAvailabilityStore.currentDestination;
            key = FTScheduledKey(identifier, destination);
            duplicate = [self.resourceAvailabilityStore containsResource:identifier destination:destination];
            if (!duplicate) {
                @synchronized (self->_scheduledIdentifiers) {
                    duplicate = [self->_scheduledIdentifiers containsObject:key];
                    if (!duplicate) [self->_scheduledIdentifiers addObject:key];
                }
            }
        }
        return !duplicate;
    };
    void (^finish)(BOOL, BOOL) = ^(BOOL appended, BOOL pending) {
        if (appended && pending && key) {
            [self->_pendingScheduledIdentifiers addObject:key];
        } else if (!appended && key && !duplicate) {
            @synchronized (self->_scheduledIdentifiers) { [self->_scheduledIdentifiers removeObject:key]; }
        }
        completion(duplicate || appended);
    };
    if ([writer isKindOfClass:FTReplayQueuedWriter.class]) {
        // Use the concrete writer's destination, even if another consent change is already queued.
        [(FTReplayQueuedWriter *)writer enqueueData:data forceNewFile:NO admission:reserve completion:finish baseline:nil];
    } else {
        FTWriteWithAdmission(writer, data, NO, reserve, ^(BOOL appended) { finish(appended, NO); });
    }
}

- (void)resetScheduledResources {
    @synchronized (_scheduledIdentifiers) { [_scheduledIdentifiers removeAllObjects]; }
    [_pendingScheduledIdentifiers removeAllObjects];
}

- (void)applyResourceSampleState:(FTRecordingSampleState)sampleState {
    if (sampleState == FTRecordingSampleStateNone) return;
    @synchronized (_scheduledIdentifiers) {
        if (_wasErrorSampled && sampleState == FTRecordingSampleStateNormal) {
            [_scheduledIdentifiers removeAllObjects];
            [_pendingScheduledIdentifiers removeAllObjects];
        }
        _wasErrorSampled = sampleState == FTRecordingSampleStateError;
    }
}

- (NSTimeInterval)latestClearTime {
    return self.latestClearTimeProvider ? self.latestClearTimeProvider() : 0;
}

- (BOOL)containsResource:(NSString *)identifier sampleState:(FTRecordingSampleState)sampleState {
    NSString *destination = self.resourceAvailabilityStore.currentDestination;
    @synchronized (_scheduledIdentifiers) {
        if ((!self.clearInProgress || !self.clearInProgress()) &&
            !(sampleState == FTRecordingSampleStateNormal && _wasErrorSampled) &&
            [_scheduledIdentifiers containsObject:FTScheduledKey(identifier, destination)]) return YES;
    }
    return [self.resourceAvailabilityStore containsResource:identifier destination:destination];
}

- (void)updateSampleState:(FTRecordingSampleState)sampleState{
    if (_scheduledIdentifiers && sampleState != FTRecordingSampleStateNone) {
        dispatch_async(self.queue, ^{ [self applyResourceSampleState:sampleState]; });
    }
    if (self.managedByReplayStorage) return;
    [self performContextOperation:^{
        BOOL shouldActivateCacheWriter = !self.invalidated && sampleState == FTRecordingSampleStateError;
        if (self.cacheWriterActive == shouldActivateCacheWriter) {
            return;
        }
        self.cacheWriterActive = shouldActivateCacheWriter;
        id<FTCacheWriter> cacheWriter = self.cacheWriter;
        if (shouldActivateCacheWriter) {
            [cacheWriter active];
        } else {
            [cacheWriter inactive];
        }
    }];
}
- (id<FTWriter>)managedWriterForSampleState:(FTRecordingSampleState)sampleState web:(BOOL)web {
    if (sampleState == FTRecordingSampleStateNone || self.invalidated) return self.noOpWriter;
    FTReplayQueuedWriter *writer = [FTReplayQueuedWriter new];
    writer.storage = self;
    writer.errorSampled = sampleState == FTRecordingSampleStateError;
    writer.web = web;
    return writer;
}
- (id<FTWriter>)writerForSampleState:(FTRecordingSampleState)sampleState{
    if (self.managedByReplayStorage) return [self managedWriterForSampleState:sampleState web:NO];
    if (self.invalidated) return self.noOpWriter;
    [self updateSampleState:sampleState];
    switch (sampleState) {
        case FTRecordingSampleStateNormal:
            return self.authorizedWriter;
        case FTRecordingSampleStateNone:
            return self.noOpWriter;
        case FTRecordingSampleStateError:
            return self.cacheWriter ?: self.noOpWriter;
    }
}
- (id<FTWriter>)webViewWriterForSampleState:(FTRecordingSampleState)sampleState{
    if (self.managedByReplayStorage) return [self managedWriterForSampleState:sampleState web:YES];
    if (self.invalidated) return self.noOpWriter;
    [self updateSampleState:sampleState];
    switch (sampleState) {
        case FTRecordingSampleStateNormal:
            return self.webViewAuthorizedWriter;
        case FTRecordingSampleStateNone:
            return self.noOpWriter;
        case FTRecordingSampleStateError:
            return self.webViewCacheWriter;
    }
}
- (FTFilesOrchestrator *)orchestratorForDirectory:(FTDirectory *)directory{
    return [self orchestratorForDirectory:directory prefix:nil];
}
- (FTFilesOrchestrator *)orchestratorForDirectory:(FTDirectory *)directory prefix:(NSString *)prefix{
    if (!directory) {
        return nil;
    }
    if (prefix.length > 0) {
        return [[FTFilesOrchestrator alloc]initWithDirectory:directory
                                                 performance:self.performance
                                                      prefix:prefix];
    }
    return [[FTFilesOrchestrator alloc]initWithDirectory:directory performance:self.performance];
}
- (id<FTWriter>)fileWriterForOrchestrator:(FTFilesOrchestrator *)orchestrator{
    if (!orchestrator) {
        return nil;
    }
    return [[FTFileWriter alloc]initWithOrchestrator:orchestrator queue:self.queue];
}
- (void)performContextOperation:(dispatch_block_t)operation {
    if (dispatch_get_specific(FTStorageContextQueueKey) == (__bridge void *)self.contextQueue) {
        operation();
    } else {
        dispatch_sync(self.contextQueue, operation);
    }
}
- (void)enqueueContextOperation:(dispatch_block_t)operation {
    if (operation) dispatch_async(self.contextQueue, operation);
}
- (void)invalidate {
    // Existing writer proxies check this atomic flag on the file queue.
    self.invalidated = YES;
    if (!self.managedByReplayStorage) {
        [self enqueueContextOperation:^{ [self updateSampleState:FTRecordingSampleStateNone]; }];
    }
}
- (BOOL)migrateUnauthorizedDataToConsent:(FTReplayAuthorization)consent {
    @try {
        switch (consent) {
            case FTReplayAuthorizationNotGranted:
                if (_pendingScheduledIdentifiers.count) {
                    @synchronized (_scheduledIdentifiers) { [_scheduledIdentifiers minusSet:_pendingScheduledIdentifiers]; }
                    [_pendingScheduledIdentifiers removeAllObjects];
                }
                if (self.hasPendingNativeFrame) self.nativeBaselineMissing = YES;
                self.hasPendingNativeFrame = NO;
                return [self clearUnauthorizedData];
            case FTReplayAuthorizationGranted:
                if (self.canUsePendingFiles && !self.canUsePendingFiles()) return NO;
                [self promotePendingFiles];
                // A failed move leaves the original file in place for a later migration.
                if ((self.hasPendingNativeFrame || _pendingScheduledIdentifiers.count) &&
                    !self.directories.pending.files.count && !self.directories.pendingErrorSampled.files.count) {
                    self.hasPendingNativeFrame = NO;
                    [_pendingScheduledIdentifiers removeAllObjects];
                }
                break;
            case FTReplayAuthorizationPending:
                break;
        }
        return YES;
    } @catch (NSException *exception) {
        FTInnerLogError(@"[Session Replay] Failed to migrate local Replay data.");
        return NO;
    }
}
- (void)promotePendingFiles {
    // Keep the creation timestamp in the filename. Only an error can release these batches.
    for (FTFile *file in self.directories.pendingErrorSampled.files) {
        [self.directories.errorSampled moveFile:file admission:nil];
    }
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-self.performance.maxFileAgeForRead];
    for (FTFile *file in self.directories.pending.files) {
        if ([file.fileCreationDate compare:cutoff] == NSOrderedAscending) {
            [file deleteFile];
        } else {
            [self.directories.granted moveFile:file admission:nil];
        }
    }
}
+ (BOOL)deleteDirectory:(FTDirectory *)directory {
    @try {
        return !directory || [directory deleteAllFiles];
    } @catch (NSException *exception) {
        return NO;
    }
}

+ (BOOL)clearPendingFilesAtURL:(NSURL *)grantedURL {
    if (!grantedURL) return NO;
    BOOL cleared = YES;
    for (NSString *extension in @[@"pending", @"pending.cache"]) {
        NSURL *url = [grantedURL URLByAppendingPathExtension:extension];
        cleared &= [self deleteDirectory:[[FTDirectory alloc] initWithUrl:url]];
    }
    return cleared;
}

+ (BOOL)clearReplayFilesAtURL:(NSURL *)grantedURL {
    if (!grantedURL) return NO;
    BOOL cleared = [self clearPendingFilesAtURL:grantedURL];
    NSURL *cache = [grantedURL URLByAppendingPathExtension:@"cache"];
    cleared &= [self deleteDirectory:[[FTDirectory alloc] initWithUrl:cache]];
    cleared &= [self deleteDirectory:[[FTDirectory alloc] initWithUrl:grantedURL]];
    return cleared;
}

- (BOOL)clearUnauthorizedData {
    if (self.managedByReplayStorage) return [FTFeatureStorage clearPendingFilesAtURL:self.directories.granted.url];
    return [FTFeatureStorage deleteDirectory:self.directories.pending];
}

- (BOOL)clearAllDataOnFileQueue {
    self.nativeBaselineMissing = YES;
    self.hasPendingNativeFrame = NO;
    [self resetScheduledResources];
    if (self.managedByReplayStorage) return [FTFeatureStorage clearReplayFilesAtURL:self.directories.granted.url];
    BOOL cleared = [self clearUnauthorizedData];
    cleared &= [FTFeatureStorage deleteDirectory:self.directories.errorSampled];
    cleared &= [FTFeatureStorage deleteDirectory:self.directories.granted];
    return cleared;
}

- (void)clearAllData {
    dispatch_block_t clear = ^{
        if (![self clearAllDataOnFileQueue]) FTInnerLogError(@"[Session Replay] Failed to clear feature files.");
    };
    // Keep cleanup in order when the caller already owns the file queue.
    if (dispatch_get_specific(FTStorageFileQueueKey) == (__bridge void *)self.queue) {
        clear();
    } else {
        [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.queue operation:clear];
    }
}
- (void)setIgnoreFilesAgeWhenReading:(BOOL)ignore{
    dispatch_sync(self.queue, ^{
        self.authorizedFilesOrchestrator.ignoreFilesAgeWhenReading = ignore;
        self.unauthorizedFilesOrchestrator.ignoreFilesAgeWhenReading = ignore;
        self.cacheAuthorizedFilesOrchestrator.ignoreFilesAgeWhenReading = ignore;
        self.webAuthorizedFilesOrchestrator.ignoreFilesAgeWhenReading = ignore;
        self.webUnauthorizedFilesOrchestrator.ignoreFilesAgeWhenReading = ignore;
        self.webCacheAuthorizedFilesOrchestrator.ignoreFilesAgeWhenReading = ignore;
    });
}
- (id<FTReader>)reader {
    FTDataReader *reader = [[FTDataReader alloc]
                            initWithQueue:self.queue
                            fileReader:[[FTFileReader alloc] initWithOrchestrator:self.authorizedFilesOrchestrator]];
    return reader;
}

@end

#endif
