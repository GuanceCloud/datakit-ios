//
//  FTResourceProcessor.h
//  SessionReplay
//
//  Created by hulilei on 2024/6/12.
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
@protocol FTSRResource,FTResourcesWriting;
@class FTSRContext;
@interface FTResourceProcessor : NSObject

- (instancetype)initWithQueue:(dispatch_queue_t)queue resourceWriter:(id<FTResourcesWriting>)resourceWriter;
- (void)process:(NSArray<id<FTSRResource>> *)resources context:(FTSRContext *)context captureTime:(NSTimeInterval)captureTime;
@end

NS_ASSUME_NONNULL_END

#endif
