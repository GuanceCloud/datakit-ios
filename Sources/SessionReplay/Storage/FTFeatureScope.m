//
//  FTFeatureScope.m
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

#import "FTFeatureScope.h"

@interface FTFeatureContext()
@property (nonatomic, assign, readwrite) FTRecordingSampleState sampleState;
@end

@implementation FTFeatureContext

- (instancetype)initWithSampleState:(FTRecordingSampleState)sampleState collectionAllowed:(BOOL)collectionAllowed {
    self = [super init];
    if (self) {
        _sampleState = sampleState;
        _canWrite = collectionAllowed && sampleState != FTRecordingSampleStateNone;
    }
    return self;
}

@end

@interface FTFeatureScope()
@property (nonatomic, copy) FTRecordingSampleStateProvider sampleStateProvider;
@end

@implementation FTFeatureScope

- (instancetype)initWithStorage:(FTFeatureStorage *)storage
        sampleStateProvider:(FTRecordingSampleStateProvider)sampleStateProvider{
    self = [super init];
    if(self){
        _storage = storage;
        _sampleStateProvider = [sampleStateProvider copy];
    }
    return self;
}

- (FTRecordingSampleState)sampleState{
    if (self.sampleStateProvider) {
        return self.sampleStateProvider();
    }
    return FTRecordingSampleStateNone;
}

- (BOOL)collectionAllowed {
    return !self.storage.invalidated;
}

- (BOOL)canWrite {
    return self.collectionAllowed && self.sampleState != FTRecordingSampleStateNone;
}

- (BOOL)isErrorSampled{
    return self.sampleState == FTRecordingSampleStateError;
}

- (BOOL)managedByReplayStorage {
    return self.storage.managedByReplayStorage;
}

- (void)updateSampleState{
    // Managed storage queues resource transitions on the file queue in sampling order.
    if (self.managedByReplayStorage) {
        [self.storage updateSampleState:self.sampleState];
        return;
    }
    [self.storage performContextOperation:^{
        [self.storage updateSampleState:self.sampleState];
    }];
}

- (void)eventWriteContext:(FTFeatureWriteContext)block{
    if (!block) {
        return;
    }
    [self.storage performContextOperation:^{
        FTFeatureContext *context = [self featureContext];
        id<FTWriter> writer = [self.storage writerForSampleState:context.sampleState];
        block(context, writer);
    }];
}

- (void)enqueueContextOperation:(void (^)(FTFeatureContext *context))operation {
    if (!operation) return;
    [self.storage enqueueContextOperation:^{ operation([self featureContext]); }];
}

- (void)webViewEventWriteContext:(FTFeatureWriteContext)block{
    if (!block) {
        return;
    }
    [self.storage performContextOperation:^{
        FTFeatureContext *context = [self featureContext];
        id<FTWriter> writer = [self.storage webViewWriterForSampleState:context.sampleState];
        block(context, writer);
    }];
}

- (FTFeatureContext *)featureContext{
    return [[FTFeatureContext alloc]initWithSampleState:self.sampleState collectionAllowed:self.collectionAllowed];
}

@end

#endif
