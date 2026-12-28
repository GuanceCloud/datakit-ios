//
//  FTFeatureStorage.h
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

#import <Foundation/Foundation.h>
#import "FTModuleManager+Replay.h"
@class FTPerformancePreset,FTDirectory,FTFeatureDirectories,FTResourceAvailabilityStore;
NS_ASSUME_NONNULL_BEGIN
@protocol FTWriter,FTReader,FTCacheWriter;
typedef NS_ENUM(NSInteger, FTRecordingSampleState) {
    FTRecordingSampleStateNormal,
    FTRecordingSampleStateError,
    FTRecordingSampleStateNone
};
@interface FTFeatureStorage : NSObject
@property (atomic, assign, readonly) BOOL invalidated;
/// A hint for stationary frames. Only the file queue decides whether to replace an increment.
@property (atomic, assign, readonly) BOOL nativeBaselineMissing;
@property (nonatomic, readonly) BOOL managedByReplayStorage;
/// File queue only. Each error writer observes the boundary independently.
@property (nonatomic, copy, nullable) NSUInteger (^errorRevision)(void);
/// Shared process-uptime cutoff for captures queued before a clear request.
@property (nonatomic, copy, nullable) NSTimeInterval (^latestClearTimeProvider)(void);
@property (nonatomic, readonly) NSTimeInterval latestClearTime;
/// Pending clear may invalidate a baseline or in-memory resource reservation.
@property (nonatomic, copy, nullable) BOOL (^clearInProgress)(void);
/// Read on the file queue when selecting the concrete writer.
@property (nonatomic, copy, nullable) FTReplayAuthorization (^currentAuthorization)(void);
/// Keep new pending writes and promotions away from prior-instance files.
@property (nonatomic, copy, nullable) BOOL (^canUsePendingFiles)(void);
/// Provided by FTReplayStorage for the resource feature.
@property (nonatomic, strong, readonly, nullable) FTResourceAvailabilityStore *resourceAvailabilityStore;
- (BOOL)containsResource:(NSString *)identifier sampleState:(FTRecordingSampleState)sampleState;
- (void)writeResourceData:(NSData *)data identifier:(nullable NSString *)identifier
                   writer:(id<FTWriter>)writer sampleState:(FTRecordingSampleState)sampleState
                admission:(BOOL (^)(void))admission completion:(void (^)(BOOL))completion;
- (void)invalidate;
- (void)performContextOperation:(dispatch_block_t)operation;
/// Always queues bookkeeping without blocking a file-writer completion.
- (void)enqueueContextOperation:(dispatch_block_t)operation;
- (instancetype)initWithFeatureName:(NSString *)featureName
                             queue:(dispatch_queue_t)queue
                      contextQueue:(dispatch_queue_t)contextQueue
                       directories:(FTFeatureDirectories *)directories
                       performance:(FTPerformancePreset *)performance;
-(instancetype)initWithFeatureName:(NSString *)featureName
                             queue:(dispatch_queue_t)queue
                       directories:(FTFeatureDirectories *)directories
                       performance:(FTPerformancePreset *)performance;
- (instancetype)initWithFeatureName:(NSString *)featureName queue:(dispatch_queue_t)queue
                      contextQueue:(dispatch_queue_t)contextQueue directories:(FTFeatureDirectories *)directories
                       performance:(FTPerformancePreset *)performance managedByReplayStorage:(BOOL)managedByReplayStorage
          resourceAvailabilityStore:(nullable FTResourceAvailabilityStore *)resourceAvailabilityStore;

- (void)updateSampleState:(FTRecordingSampleState)sampleState;
- (id<FTWriter>)writerForSampleState:(FTRecordingSampleState)sampleState NS_SWIFT_NAME(writer(for:));
- (id<FTWriter>)webViewWriterForSampleState:(FTRecordingSampleState)sampleState NS_SWIFT_NAME(webViewWriter(for:));
- (id<FTReader>)reader;
- (nullable id<FTCacheWriter>)cacheWriter;
/// Applies the consent transition on the owning file queue.
- (BOOL)migrateUnauthorizedDataToConsent:(FTReplayAuthorization)consent;
/// Deletes all local files on the owning file queue, enqueueing work for other callers.
- (void)clearAllData;
/// Deletes only the two pending paths, even before feature registration.
+ (BOOL)clearPendingFilesAtURL:(nullable NSURL *)grantedURL;
/// Deletes all four paths without opening writers, even when one path is inaccessible.
+ (BOOL)clearReplayFilesAtURL:(nullable NSURL *)grantedURL;
/// Synchronous only inside an existing file queue operation.
- (BOOL)clearAllDataOnFileQueue;
- (void)setIgnoreFilesAgeWhenReading:(BOOL)ignore;
@end

NS_ASSUME_NONNULL_END

#endif
