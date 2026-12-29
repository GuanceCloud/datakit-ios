//
//  FTReplayStorage.m
//  SessionReplay
//
/*
 * This file is licensed under the Apache License Version 2.0.
 * This file contains software derived from software developed at Datadog (https://www.datadoghq.com/).
 * Copyright 2019-Present Datadog, Inc.
 *
 * Modifications Copyright 2021 Shanghai Guance Information Technology Co., Ltd.
 * This file has been translated/adapted to Objective-C with project-specific changes.
 */

#import "FTReplayStorage.h"
#if TARGET_OS_IOS || TARGET_OS_OSX

#import "FTCoreDirectory.h"
#import "FTDirectory.h"
#import "FTFeatureDataStore.h"
#import "FTFeatureDirectories.h"
#import "FTFeatureStorage.h"
#import "FTFile.h"
#import "FTPerformancePreset.h"
#import "FTSessionReplayCoreImports.h"
#import "FTProcessSuddenTerminationControl.h"
#import "FTResourceCheckRequest.h"
#import "FTTLV.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>

static const NSTimeInterval FTReplayErrorSamplingWindow = 60;
static const NSTimeInterval FTReplayPreviousFatalRecoveryInterval = 3;
static NSString * const FTReplayRecordsFeature = @"session-replay";
static NSString * const FTReplayResourcesFeature = @"session-replay-resources";
static const NSTimeInterval FTResourceConfirmationLifetime = 30 * 24 * 60 * 60;
static const NSUInteger FTResourceCheckDestinationLength = 44; // SHA-256 encoded as base64.
static NSString * const FTReplayResourceAvailabilityFile = @"ft-resource-availability.json";

static NSString *FTResourceCheckDestination(NSURL *checkURL) {
    NSData *urlData = [checkURL.absoluteString dataUsingEncoding:NSUTF8StringEncoding];
    if (!urlData.length) return nil;
    // The URL includes the Dataway token. Keep only its digest in the cache.
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(urlData.bytes, (CC_LONG)urlData.length, digest);
    return [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
}

static BOOL FTResourceAvailabilityIsFresh(NSTimeInterval createdAt, NSTimeInterval now) {
    return createdAt > 0 && createdAt <= now && now - createdAt < FTResourceConfirmationLifetime;
}

typedef BOOL (^FTResourceConfirmationUpdate)(FTResourceAvailabilityStore *store);

@implementation FTResourceAvailabilityStore {
    // The file queue owns disk I/O. The confirmation lock protects memory shared with the uploader.
    NSMutableDictionary<NSString *, NSString *> *_confirmations;
    NSTimeInterval _createdAt;
    NSMutableArray<FTResourceConfirmationUpdate> *_updatesWhileLoading;
    BOOL _saveScheduled;
    dispatch_queue_t _fileQueue;
    FTFile *_snapshotFile;
    FTResourceCheckRequest *_destinationRequest;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _confirmations = [NSMutableDictionary new];
        _destinationRequest = [FTResourceCheckRequest new];
    }
    return self;
}

- (instancetype)initWithSnapshotURL:(NSURL *)snapshotURL queue:(dispatch_queue_t)queue {
    self = [self init];
    if (self) {
        _snapshotFile = [[FTFile alloc] initWithUrl:snapshotURL];
        _fileQueue = queue;
        _updatesWhileLoading = [NSMutableArray new];
        dispatch_async(queue, ^{ [self restoreSnapshotOnFileQueue]; });
    }
    return self;
}

- (NSURL *)currentCheckURL {
    return _destinationRequest.absoluteURL;
}

- (NSTimeInterval)currentTime {
    return NSDate.date.timeIntervalSince1970;
}

- (NSString *)currentDestination {
    return FTResourceCheckDestination([self currentCheckURL]);
}

- (BOOL)containsResource:(NSString *)identifier {
    return [self containsResource:identifier destination:self.currentDestination];
}

- (BOOL)containsResource:(NSString *)identifier destination:(NSString *)destination {
    if (!destination) return NO;
    @synchronized (_confirmations) {
        return [_confirmations[identifier] isEqualToString:destination] &&
            FTResourceAvailabilityIsFresh(_createdAt, [self currentTime]);
    }
}

- (void)recordCheckResults:(NSDictionary<NSString *, NSNumber *> *)results checkURL:(NSURL *)checkURL {
    if (!results.count) return;
    NSString *destination = FTResourceCheckDestination(checkURL);
    if (!destination) return;
    @synchronized (_confirmations) {
        if (_updatesWhileLoading) {
            // Replay results in order after restore, including negatives for entries not yet loaded.
            NSDictionary *capturedResults = [results copy];
            [_updatesWhileLoading addObject:^BOOL(FTResourceAvailabilityStore *store) {
                return [store applyCheckResults:capturedResults destination:destination];
            }];
            return;
        }
        if ([self applyCheckResults:results destination:destination]) [self scheduleSave];
    }
}

// Called under the confirmation lock.
- (BOOL)applyCheckResults:(NSDictionary<NSString *, NSNumber *> *)results destination:(NSString *)destination {
    NSTimeInterval now = [self currentTime];
    BOOL changed = _createdAt > 0 && !FTResourceAvailabilityIsFresh(_createdAt, now);
    if (changed) {
        [_confirmations removeAllObjects];
        _createdAt = 0;
    }
    // Each entry describes the most recent positive for one resource. A response from a
    // previous destination may cause a cache miss but cannot satisfy a different destination.
    for (NSString *identifier in results) {
        BOOL matches = [_confirmations[identifier] isEqualToString:destination];
        if ([results[identifier] boolValue]) {
            if (matches) continue;
            if (!_createdAt) _createdAt = now;
            _confirmations[identifier] = destination;
            changed = YES;
        } else if (matches) {
            [_confirmations removeObjectForKey:identifier];
            changed = YES;
        }
    }
    return changed;
}

- (void)restoreSnapshotOnFileQueue {
    long long size = _snapshotFile.size;
    NSData *data = nil;
    NSDictionary *entries = nil;
    NSTimeInterval createdAt = 0;
    if (size > 0 && (unsigned long long)size <= FT_MAX_DATA_LENGTH) {
        data = [NSData dataWithContentsOfURL:_snapshotFile.url];
        id stored = data.length && data.length <= FT_MAX_DATA_LENGTH ?
            [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if ([stored isKindOfClass:NSDictionary.class] && [stored[@"version"] isEqual:@1] &&
            [stored[@"createdAt"] isKindOfClass:NSNumber.class] && [stored[@"confirmations"] isKindOfClass:NSDictionary.class]) {
            createdAt = [stored[@"createdAt"] doubleValue];
            if (FTResourceAvailabilityIsFresh(createdAt, [self currentTime])) {
                entries = stored[@"confirmations"];
                for (NSString *identifier in entries) {
                    id destination = entries[identifier];
                    if (!identifier.length || ![destination isKindOfClass:NSString.class] ||
                        [destination length] != FTResourceCheckDestinationLength) {
                        entries = nil;
                        break;
                    }
                }
            }
        }
    }
    if (data && !entries) [_snapshotFile deleteFile];

    @synchronized (_confirmations) {
        if (entries) {
            _createdAt = createdAt;
            [_confirmations addEntriesFromDictionary:entries];
        }
        BOOL changed = NO;
        for (FTResourceConfirmationUpdate update in _updatesWhileLoading) {
            if (update(self)) changed = YES;
        }
        _updatesWhileLoading = nil;
        if (changed) [self scheduleSave];
    }
}

// Called under the confirmation lock. Coalesce updates queued before the file queue takes its snapshot.
- (void)scheduleSave {
    if (!_snapshotFile || _saveScheduled) return;
    _saveScheduled = YES;
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:_fileQueue operation:^{
        NSDictionary *snapshot = nil;
        @synchronized (self->_confirmations) {
            self->_saveScheduled = NO;
            if (FTResourceAvailabilityIsFresh(self->_createdAt, [self currentTime])) {
                snapshot = @{@"version": @1, @"createdAt": @(self->_createdAt),
                    @"confirmations": [self->_confirmations copy]};
            }
        }
        if (!snapshot) return;
        NSData *data = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
        if (data.length && data.length <= FT_MAX_DATA_LENGTH) [self->_snapshotFile write:data];
    }];
}

@end

typedef NS_ENUM(NSUInteger, FTPendingStorageState) {
    FTPendingStorageUnchecked,
    FTPendingStorageRetrying,
    FTPendingStorageReady,
};

@interface FTReplayStorage ()
@property (nonatomic, strong, readonly) FTCoreDirectory *directory;
@property (nonatomic, strong, readonly) FTPerformancePreset *performance;
@property (atomic, strong, readwrite) FTReplayAuthorizationState *authorizationState;
@property (nonatomic, strong, readonly) dispatch_queue_t filesQueue;
@property (nonatomic, strong, readonly) dispatch_queue_t contextQueue;
// Process uptime at the latest clear request and at its file-queue completion.
@property (atomic, assign) NSTimeInterval latestClearTime;
@property (atomic, assign) NSTimeInterval completedClearTime;
// Browser Replay timestamps are Unix milliseconds, independent of native uptime.
@property (atomic, assign) long long latestClearEpochMillis;
// Recovery state is owned by filesQueue and lasts across recorder restarts.
@property (nonatomic, assign) NSUInteger errorRevision;
@property (nonatomic, assign) long long restoredTimeline;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *errorsDuringRecovery;
@property (nonatomic, strong, nullable) id<FTSessionOnErrorDataHandler> previousFatalErrorHandler;
@property (nonatomic, assign) NSTimeInterval previousFatalRecoveryDeadline;
@property (nonatomic, assign) long long processStartNanoseconds;
// Owned by filesQueue. Each Replay start resets consent and pending cleanup together.
@property (nonatomic, assign) FTPendingStorageState pendingStorageState;
// Owned by filesQueue. Keep writes closed until removal of pending data succeeds.
@property (nonatomic, assign) BOOL revocationInProgress;
@property (nonatomic, assign) FTReplayAuthorization authorizationAfterRevocation;
@end

@implementation FTReplayStorage {
    dispatch_once_t _availabilityOnce;
    FTResourceAvailabilityStore *_resourceAvailabilityStore;
}

- (instancetype)initWithDirectory:(FTCoreDirectory *)directory performance:(FTPerformancePreset *)performance {
    self = [super init];
    if (self) {
        _directory = directory;
        _performance = performance;
        _authorizationState = [FTReplayAuthorizationState new];
        _filesQueue = dispatch_queue_create("com.ft.file.readwrite", DISPATCH_QUEUE_SERIAL);
        _contextQueue = dispatch_queue_create("com.ft.replay.context", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

// A clear before startup must not consume the one-time snapshot read while
// the root is inaccessible. Restore when the resource store is first used.
- (FTResourceAvailabilityStore *)resourceAvailabilityStore {
    dispatch_once(&_availabilityOnce, ^{
        NSURL *url = [self.directory.directory.url URLByAppendingPathComponent:FTReplayResourceAvailabilityFile isDirectory:NO];
        self->_resourceAvailabilityStore = [[FTResourceAvailabilityStore alloc] initWithSnapshotURL:url queue:self.filesQueue];
    });
    return _resourceAvailabilityStore;
}

- (FTFeatureStorage *)prepareStorageForFeature:(NSString *)name performance:(FTPerformancePreset *)performance {
    FTFeatureDirectories *directories = [self.directory writableDirectoriesForFeatureName:name];
    if (!directories) return nil;
    return [self storageForFeature:name directories:directories performance:performance];
}

- (FTFeatureStorage *)storageForFeature:(NSString *)name performance:(FTPerformancePreset *)performance {
    FTFeatureDirectories *directories = [self.directory featureDirectoriesForFeatureName:name];
    if (!directories) return nil;
    return [self storageForFeature:name directories:directories performance:performance];
}

- (FTFeatureStorage *)storageForFeature:(NSString *)name directories:(FTFeatureDirectories *)directories
                           performance:(FTPerformancePreset *)performance {
    FTResourceAvailabilityStore *availability = [name isEqualToString:FTReplayResourcesFeature] ? self.resourceAvailabilityStore : nil;
    FTFeatureStorage *store = [[FTFeatureStorage alloc] initWithFeatureName:name
                                                  queue:self.filesQueue
                                           contextQueue:self.contextQueue
                                            directories:directories
                                            performance:performance
                               managedByReplayStorage:YES
                               resourceAvailabilityStore:availability];
    __weak typeof(self) weakSelf = self;
    store.currentAuthorization = ^FTReplayAuthorization{
        FTReplayAuthorizationState *state = weakSelf.authorizationState;
        return state ? state.authorization : FTReplayAuthorizationNotGranted;
    };
    store.canUsePendingFiles = ^BOOL{ return weakSelf.pendingStorageState == FTPendingStorageReady; };
    store.latestClearTimeProvider = ^NSTimeInterval{ return weakSelf.latestClearTime; };
    store.clearInProgress = ^BOOL{ return weakSelf.latestClearTime > weakSelf.completedClearTime; };
    store.errorRevision = ^NSUInteger{ return weakSelf.errorRevision; };
    return store;
}

- (FTFeatureStorage *)storageForFeature:(NSString *)name
                     registeredStorages:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages {
    return registeredStorages[name] ?: [self storageForFeature:name performance:self.performance];
}

- (id<FTDataStore>)dataStoreForFeature:(NSString *)name {
    return [[FTFeatureDataStore alloc] initWithFeature:name queue:self.filesQueue directory:self.directory.directory];
}

- (void)enqueueError:(NSDictionary *)error {
    NSNumber *errorTimestamp = error[@"error_date"];
    if (![errorTimestamp isKindOfClass:NSNumber.class] || errorTimestamp.longLongValue <= 0) return;
    long long timestamp = errorTimestamp.longLongValue;
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.filesQueue operation:^{
        self.errorRevision++;
        // A fresh error must not claim old files before fatal recovery and startup cleanup.
        [self recoverPreviousFatalErrorIfReady];
        if (self.previousFatalErrorHandler) {
            [self.errorsDuringRecovery addObject:@(timestamp)];
        } else {
            [self promoteErrorSampledFilesAt:timestamp];
        }
    }];
}

- (void)promoteErrorSampledFilesAt:(long long)timestamp {
    // Live and recovered errors always apply to previously authorized batches.
    BOOL includePending = self.pendingStorageState == FTPendingStorageReady && self.authorizationState.collectionAllowed;
    for (NSString *name in @[FTReplayRecordsFeature, FTReplayResourcesFeature]) {
        FTFeatureDirectories *directories = [self.directory featureDirectoriesForFeatureName:name];
        [self promoteFrom:directories.errorSampled to:directories.granted atNanoseconds:timestamp];
        if (includePending) {
            [self promoteFrom:directories.pendingErrorSampled to:directories.pending atNanoseconds:timestamp];
        }
    }
}

- (void)promoteFrom:(FTDirectory *)cache to:(FTDirectory *)destination atNanoseconds:(long long)timestamp {
    // File names carry whole milliseconds. Round back to that precision before
    // comparing with the original nanosecond event to avoid shifting either endpoint.
    long long end = timestamp / NSEC_PER_MSEC + (timestamp % NSEC_PER_MSEC != 0);
    long long start = end - (long long)(FTReplayErrorSamplingWindow * 1000);
    for (FTFile *file in cache.files) {
        long long created = llround(file.fileCreationDate.timeIntervalSince1970 * 1000);
        if (created < start) {
            [file deleteFile];
        } else if (created < end) {
            [destination moveFile:file admission:nil];
        }
    }
}

// Run on every new instance before recovery or writer selection.
// A failed deletion isolates only pending data. Authorized writes and error recovery stay live.
- (void)preparePendingStorageIfNeeded {
    if (self.pendingStorageState != FTPendingStorageUnchecked) return;
    BOOL cleared = YES;
    for (NSString *name in @[FTReplayRecordsFeature, FTReplayResourcesFeature]) {
        NSURL *url = [self.directory.directory.url URLByAppendingPathComponent:name isDirectory:YES];
        cleared &= [FTFeatureStorage clearPendingFilesAtURL:url];
    }
    if (cleared) {
        self.pendingStorageState = FTPendingStorageReady;
        return;
    }
    self.pendingStorageState = FTPendingStorageRetrying;
    __weak typeof(self) weakSelf = self;
    FTReplayAuthorizationState *owner = self.authorizationState;
    [self scheduleRevocationRetry:^{
        __strong typeof(weakSelf) storage = weakSelf;
        if (storage.authorizationState != owner) return;
        // An explicit clear or revocation may already have retired the old files.
        if (storage.pendingStorageState != FTPendingStorageRetrying) return;
        storage.pendingStorageState = FTPendingStorageUnchecked;
        [storage preparePendingStorageIfNeeded];
    }];
}

- (void)startWithAuthorization:(FTReplayAuthorization)authorization
                  errorHandler:(id<FTSessionOnErrorDataHandler>)errorHandler {
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.filesQueue operation:^{
        // Keep the shared queue and process error timeline, but retire the previous consent and retries.
        FTReplayAuthorizationState *state = [FTReplayAuthorizationState new];
        [state setAuthorization:authorization];
        self.authorizationState = state;
        self.revocationInProgress = NO;
        self.pendingStorageState = FTPendingStorageUnchecked;
        [self preparePendingStorageIfNeeded];
        long long persisted = [errorHandler getErrorTimeLineFromFileCache];
        if (persisted > 0 && persisted != self.restoredTimeline) {
            [self promoteErrorSampledFilesAt:persisted];
            self.restoredTimeline = persisted;
        }
        if (!self.processStartNanoseconds) {
            self.processStartNanoseconds = [[FTDateUtil processStartTimestamp] ft_nanosecondTimeStamp];
            self.previousFatalErrorHandler = errorHandler;
            self.previousFatalRecoveryDeadline = [self previousErrorRecoveryUptime] + FTReplayPreviousFatalRecoveryInterval;
            if (errorHandler) {
                [self recoverPreviousFatalErrorIfReady];
                if (self.previousFatalErrorHandler) {
                    self.errorsDuringRecovery = [NSMutableArray new];
                    [self scheduleFatalRecovery];
                }
            } else {
                [self finishPreviousProcessRecovery];
            }
        }
    }];
}

- (NSTimeInterval)previousErrorRecoveryUptime {
    return [FTDateUtil systemUptime];
}

// Poll at the baseline one-second intervals without holding the shared file queue.
- (void)scheduleFatalRecovery {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), self.filesQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf.previousFatalErrorHandler) return;
        [FTProcessSuddenTerminationControl.sharedControl performProtectedOperation:^{
            [strongSelf recoverPreviousFatalErrorIfReady];
            if (strongSelf.previousFatalErrorHandler) [strongSelf scheduleFatalRecovery];
        }];
    });
}

- (void)recoverPreviousFatalErrorIfReady {
    id<FTSessionOnErrorDataHandler> handler = self.previousFatalErrorHandler;
    if (!handler) return;
    long long fatal = [handler getLastProcessFatalErrorTime];
    if (fatal == -1 && [self previousErrorRecoveryUptime] < self.previousFatalRecoveryDeadline) return;
    if (fatal > 0 && fatal != self.restoredTimeline) [self promoteErrorSampledFilesAt:fatal];
    self.previousFatalErrorHandler = nil;
    [self finishPreviousProcessRecovery];
}

- (void)finishPreviousProcessRecovery {
    NSDate *start = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)self.processStartNanoseconds / NSEC_PER_SEC];
    for (NSString *name in @[FTReplayRecordsFeature, FTReplayResourcesFeature]) {
        FTFeatureDirectories *dirs = [self.directory featureDirectoriesForFeatureName:name];
        [self discardFilesInDirectory:dirs.errorSampled before:start];
        [self discardFilesInDirectory:dirs.pendingErrorSampled before:start];
    }
    for (NSNumber *timestamp in self.errorsDuringRecovery) {
        [self promoteErrorSampledFilesAt:timestamp.longLongValue];
    }
    self.errorsDuringRecovery = nil;
}

- (void)applyAuthorization:(FTReplayAuthorization)authorization
        registeredStorages:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages {
    BOOL revoking = authorization == FTReplayAuthorizationNotGranted;
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.filesQueue operation:^{
        FTReplayAuthorizationState *state = self.authorizationState;
        // Publish consent in file-queue order so earlier appends use the preceding state.
        if (revoking) {
            [state setAuthorization:authorization];
            // Revocation owns both pending paths and holds consent denied until they are empty.
            self.pendingStorageState = FTPendingStorageReady;
        } else {
            [self preparePendingStorageIfNeeded];
        }
        BOOL cleanupInProgress = self.revocationInProgress;
        if (revoking || cleanupInProgress) {
            self.authorizationAfterRevocation = authorization;
            self.revocationInProgress = YES;
            if (!cleanupInProgress) [self discardRevokedFilesWithStorages:registeredStorages];
            return;
        }
        if (state.authorization == authorization) return;
        [state setAuthorization:authorization];
        if (authorization == FTReplayAuthorizationGranted) {
            [self migrateFilesForAuthorization:authorization registeredStorages:registeredStorages];
        }
    }];
}

- (void)enqueueMaintenanceForFeature:(NSString *)name storage:(FTFeatureStorage *)storage {
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.filesQueue operation:^{
        if (storage.invalidated) return;
        [self recoverPreviousFatalErrorIfReady];
        FTReplayAuthorization authorization = self.authorizationState.authorization;
        FTFeatureDirectories *directories = [self.directory featureDirectoriesForFeatureName:name];
        if (authorization == FTReplayAuthorizationGranted) {
            [storage migrateUnauthorizedDataToConsent:authorization];
        } else if (authorization == FTReplayAuthorizationPending) {
            NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-self.performance.maxFileAgeForRead];
            [self discardFilesInDirectory:directories.pending before:cutoff];
        }
        if (!self.previousFatalErrorHandler) {
            NSDate *errorCutoff = [NSDate dateWithTimeIntervalSinceNow:-FTReplayErrorSamplingWindow];
            [self discardFilesInDirectory:directories.errorSampled before:errorCutoff];
            if (authorization != FTReplayAuthorizationNotGranted) {
                [self discardFilesInDirectory:directories.pendingErrorSampled before:errorCutoff];
            }
        }
    }];
}

- (void)discardFilesInDirectory:(FTDirectory *)directory before:(NSDate *)cutoff {
    for (FTFile *file in directory.files) {
        if ([file.fileCreationDate compare:cutoff] == NSOrderedAscending) [file deleteFile];
    }
}

- (BOOL)migrateFilesForAuthorization:(FTReplayAuthorization)authorization
                  registeredStorages:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages {
    BOOL revoking = authorization == FTReplayAuthorizationNotGranted;
    BOOL migrated = YES;
    @try {
        NSArray<NSString *> *names = revoking ? @[FTReplayRecordsFeature, FTReplayResourcesFeature] :
                                              @[FTReplayResourcesFeature, FTReplayRecordsFeature];
        for (NSString *name in names) {
            FTFeatureStorage *storage = [self storageForFeature:name registeredStorages:registeredStorages];
            if (storage) {
                migrated &= [storage migrateUnauthorizedDataToConsent:authorization];
            } else if (revoking) {
                migrated = NO;
            }
        }
    } @catch (NSException *exception) {
        migrated = NO;
    }
    return migrated;
}

- (void)discardRevokedFilesWithStorages:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages {
    if (![self migrateFilesForAuthorization:FTReplayAuthorizationNotGranted registeredStorages:registeredStorages]) {
        __weak typeof(self) weakSelf = self;
        FTReplayAuthorizationState *owner = self.authorizationState;
        [self scheduleRevocationRetry:^{
            __strong typeof(weakSelf) storage = weakSelf;
            if (storage.authorizationState != owner || !storage.revocationInProgress) return;
            [storage discardRevokedFilesWithStorages:registeredStorages];
        }];
        return;
    }

    // Cleanup emptied both pending directories before any new consent can take effect.
    FTReplayAuthorization authorization = self.authorizationAfterRevocation;
    if (authorization != FTReplayAuthorizationNotGranted) {
        [self.authorizationState setAuthorization:authorization];
    }
    self.revocationInProgress = NO;
}

- (void)scheduleRevocationRetry:(dispatch_block_t)retry {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), self.filesQueue, ^{
        [FTProcessSuddenTerminationControl.sharedControl performProtectedOperation:retry];
    });
}

- (BOOL)allowsWebRecordAtTimestamp:(NSNumber *)timestamp {
    long long cutoff = self.latestClearEpochMillis;
    if (cutoff == 0) return YES;
    if (![timestamp isKindOfClass:NSNumber.class]) return NO;
    double milliseconds = timestamp.doubleValue;
    return isfinite(milliseconds) && milliseconds >= cutoff;
}

- (void)clearAllData:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages
          completion:(void (^)(BOOL))completion {
    // Called under the Replay lifecycle lock. Captures made during deletion can
    // still enqueue writes behind it, while older work is rejected at append.
    NSTimeInterval clearTime = FTDateUtil.systemUptime;
    self.latestClearTime = clearTime;
    self.latestClearEpochMillis = [NSDate ft_currentMillisecondTimeStamp];
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.filesQueue operation:^{
        BOOL success = [self.directory canInspectRoot];
        [self.errorsDuringRecovery removeAllObjects];
        if (success) success = [self clearFilesOnFileQueue:registeredStorages];
        self.completedClearTime = clearTime;
        if (!success) FTInnerLogError(@"[Session Replay] Failed to clear local data.");
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(success); });
    }];
}

- (BOOL)clearFilesOnFileQueue:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages {
    BOOL success = YES;
    for (NSString *name in @[FTReplayRecordsFeature, FTReplayResourcesFeature]) {
        @try {
            FTFeatureStorage *storage = registeredStorages[name];
            if (storage) {
                success &= [storage clearAllDataOnFileQueue];
            } else {
                NSURL *url = [self.directory.directory.url URLByAppendingPathComponent:name isDirectory:YES];
                success &= [FTFeatureStorage clearReplayFilesAtURL:url];
            }
        } @catch (NSException *exception) {
            success = NO;
        }
    }
    if (success) self.pendingStorageState = FTPendingStorageReady;
    @try {
        FTFeatureDataStore *index = (FTFeatureDataStore *)[self dataStoreForFeature:FTReplayResourcesFeature];
        success &= [index clearAllDataOnFileQueue];
    } @catch (NSException *exception) {
        success = NO;
    }
    return success;
}

@end

#endif
