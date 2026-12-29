//
//  FTSessionReplayFeature.h
//  SessionReplay
//
//  Created by hulilei on 2024/7/4.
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
#import "FTFeature.h"

NS_ASSUME_NONNULL_BEGIN
@protocol FTRemoteFeature,FTCacheWriter,FTScheduler;
@class FTSessionReplayConfig,FTFeatureStorage,FTReplayStorage;
@interface FTSessionReplayFeature : NSObject<FTRemoteFeature>
@property (nonatomic, copy) NSString *name;
/// The runtime owns the shared storage and publishes it to the message bus after scheduling recovery.
@property (atomic, weak, nullable) FTReplayStorage *replayStorage;
@property (nonatomic, strong) FTPerformancePresetOverride *performanceOverride;
@property (nonatomic, strong) id<FTFeatureRequestBuilder> requestBuilder;

+ (FTPerformancePresetOverride *)recordPerformanceOverride;
-(instancetype)initWithConfig:(FTSessionReplayConfig *)config;
- (instancetype)initWithConfig:(FTSessionReplayConfig *)config
                 replayStorage:(nullable FTReplayStorage *)storage;

-(void)startWithRecordStorage:(FTFeatureStorage *)recordStorage resourceStorage:(FTFeatureStorage *)resourceStorage;

- (void)startRecording;
- (void)stopRecording;
- (void)shutDown;

- (nullable NSDictionary *)currentExternalRUMContext;
- (void)setExternalHasReplay:(BOOL)hasReplay;
- (void)setExternalRecordCountForViewID:(NSString *)viewID count:(NSUInteger)count;
- (void)writeExternalSegment:(NSString *)segment viewID:(NSString *)viewID;
- (nullable NSString *)saveExternalImageResourceData:(NSData *)data mimeType:(NSString *)mimeType;
- (void)setExternalRecorderActive:(BOOL)active;
- (void)setExternalRecorderActive:(BOOL)active forOwner:(NSString *)owner;

@end

NS_ASSUME_NONNULL_END

#endif
