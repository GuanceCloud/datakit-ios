//
//  FTReplayStorage.h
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

#import <TargetConditionals.h>
#if TARGET_OS_IOS || TARGET_OS_OSX

#import <Foundation/Foundation.h>
#import "FTModuleManager+Replay.h"

@class FTCoreDirectory, FTFeatureStorage, FTPerformancePreset;
@protocol FTDataStore, FTSessionOnErrorDataHandler;

NS_ASSUME_NONNULL_BEGIN

/// Stores positive resource checks for the file and upload queues. The optional snapshot is owned by the file queue.
@interface FTResourceAvailabilityStore : NSObject
- (instancetype)initWithSnapshotURL:(NSURL *)snapshotURL queue:(dispatch_queue_t)queue;
@property (nonatomic, readonly, nullable) NSString *currentDestination;
- (BOOL)containsResource:(NSString *)identifier;
- (BOOL)containsResource:(NSString *)identifier destination:(nullable NSString *)destination;
/// Records explicit responses for the requested resources. A negative response removes a matching confirmation.
- (void)recordCheckResults:(NSDictionary<NSString *, NSNumber *> *)results checkURL:(nullable NSURL *)checkURL;
@end

/// Shared storage for Replay records and resources, independent of the recorder lifetime.
@interface FTReplayStorage : NSObject
@property (nonatomic, strong, readonly) FTResourceAvailabilityStore *resourceAvailabilityStore;
@property (atomic, strong, readonly) FTReplayAuthorizationState *authorizationState;
- (instancetype)initWithDirectory:(FTCoreDirectory *)directory performance:(FTPerformancePreset *)performance;
- (nullable FTFeatureStorage *)storageForFeature:(NSString *)name performance:(FTPerformancePreset *)performance;
/// Startup requires writable normal and error routes. Cleanup can still use surviving directories.
- (nullable FTFeatureStorage *)prepareStorageForFeature:(NSString *)name performance:(FTPerformancePreset *)performance;
- (id<FTDataStore>)dataStoreForFeature:(NSString *)name;

/// Enqueues an error without waiting for the file queue.
- (void)enqueueError:(NSDictionary *)error;

/// Starts a new instance on the file queue. Discard old pending data before error recovery.
- (void)startWithAuthorization:(FTReplayAuthorization)authorization
                  errorHandler:(nullable id<FTSessionOnErrorDataHandler>)errorHandler;

/// Applies authorization on the file queue in order with writes and migrations.
/// If revocation cleanup needs a retry, only the latest request takes effect after cleanup.
- (void)applyAuthorization:(FTReplayAuthorization)authorization
        registeredStorages:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages;
/// Rejects Web records captured before the last clear request.
- (BOOL)allowsWebRecordAtTimestamp:(nullable NSNumber *)timestamp;

/// Clears local Replay files, scheduled image IDs and the legacy index.
/// Server confirmations remain valid in memory and on disk under their existing expiry policy.
- (void)clearAllData:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages
          completion:(void (^ _Nullable)(BOOL success))completion;
- (void)enqueueMaintenanceForFeature:(NSString *)name storage:(FTFeatureStorage *)storage;
@end

NS_ASSUME_NONNULL_END

#endif
