//
//  FTResourcesWriter.h
//  SessionReplay
//
//  Created by hulilei on 2024/6/25.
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

NS_ASSUME_NONNULL_BEGIN
@class FTEnrichedResource,FTFeatureScope;
@protocol FTResourcesWriting <NSObject>

- (void)write:(NSArray<FTEnrichedResource*>*)resources;

@optional
/// Native fast path. No reservation is made until the file queue admits a write.
- (BOOL)canSkipEncodingResource:(FTEnrichedResource *)resource;
/// Shared resource route. Completion acknowledges admitted local append
/// (or a deduplication hit for the same upload context).
- (void)writeAdmittedResource:(FTEnrichedResource *)resource
                   admission:(BOOL (^)(void))admission
                  completion:(void (^)(BOOL persisted))completion;
@end
@interface FTResourcesWriter : NSObject<FTResourcesWriting>
- (instancetype)initWithFeatureScope:(FTFeatureScope *)featureScope;
/// External images share deduplication and consent but never wait for a Replay error.
- (instancetype)initForExternalImagesWithFeatureScope:(FTFeatureScope *)featureScope;
@end

NS_ASSUME_NONNULL_END

#endif
