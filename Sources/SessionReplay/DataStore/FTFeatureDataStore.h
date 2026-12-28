//
//  FTFeatureDataStore.h
//  SessionReplay
//
//  Created by hulilei on 2024/7/1.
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
#import "FTDataStore.h"
NS_ASSUME_NONNULL_BEGIN
@class FTDirectory;
@interface FTFeatureDataStore : NSObject<FTDataStore>
/// Call on the file queue that owns this data store.
- (BOOL)clearAllDataOnFileQueue;
-(instancetype)initWithFeature:(NSString *)feature 
                         queue:(dispatch_queue_t)queue
                     directory:(FTDirectory *)directory;
@end

NS_ASSUME_NONNULL_END

#endif
