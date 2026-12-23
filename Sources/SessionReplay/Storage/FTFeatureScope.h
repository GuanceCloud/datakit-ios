//
//  FTFeatureScope.h
//  SessionReplay
//
//  Created by hulilei on 2026/6/4.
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
#import "FTFeatureStorage.h"

NS_ASSUME_NONNULL_BEGIN

typedef FTRecordingSampleState (^FTRecordingSampleStateProvider)(void);

@interface FTFeatureContext : NSObject
@property (nonatomic, assign, readonly) FTRecordingSampleState sampleState;
@property (nonatomic, readonly) BOOL canWrite;

- (instancetype)initWithSampleState:(FTRecordingSampleState)sampleState collectionAllowed:(BOOL)collectionAllowed;

@end

typedef void (^FTFeatureWriteContext)(FTFeatureContext *context, id<FTWriter> writer);

@interface FTFeatureScope : NSObject
@property (nonatomic, strong, readonly) FTFeatureStorage *storage;
@property (nonatomic, assign, readonly) FTRecordingSampleState sampleState;
@property (nonatomic, readonly) BOOL canWrite;
@property (nonatomic, assign, readonly) BOOL isErrorSampled;
@property (nonatomic, readonly) BOOL managedByReplayStorage;

- (instancetype)initWithStorage:(FTFeatureStorage *)storage
        sampleStateProvider:(FTRecordingSampleStateProvider)sampleStateProvider;
- (void)updateSampleState;
- (void)eventWriteContext:(FTFeatureWriteContext)block;
/// Async bookkeeping only; does not select or submit another writer.
- (void)enqueueContextOperation:(void (^)(FTFeatureContext *context))operation;
- (void)webViewEventWriteContext:(FTFeatureWriteContext)block;

@end

NS_ASSUME_NONNULL_END

#endif
