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
- (instancetype)initWithDirectory:(FTCoreDirectory *)directory
                      performance:(FTPerformancePreset *)performance;
- (nullable FTFeatureStorage *)storageForFeature:(NSString *)name performance:(FTPerformancePreset *)performance;
- (id<FTDataStore>)dataStoreForFeature:(NSString *)name;

/// Enqueues an error without waiting for the file queue.
- (void)enqueueError:(NSDictionary *)error;

/// Restore the previous error timeline before expiring cached files.
- (void)restoreCachedDataWithErrorHandler:(nullable id<FTSessionOnErrorDataHandler>)errorHandler;

/// Enqueues deletion of local Replay files and the persisted resource index.
- (void)clearAllData:(NSDictionary<NSString *, FTFeatureStorage *> *)registeredStorages
          completion:(void (^ _Nullable)(BOOL success))completion;
- (void)enqueueMaintenanceForFeature:(NSString *)name;
@end

NS_ASSUME_NONNULL_END

#endif
