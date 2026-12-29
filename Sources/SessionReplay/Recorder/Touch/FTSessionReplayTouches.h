//
//  FTSessionReplayTouches.h
//  SessionReplay
//
//  Created by hulilei on 2022/12/23.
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
#import "FTViewAttributes.h"
NS_ASSUME_NONNULL_BEGIN
@class FTTouchSnapshot,FTWindowObserver;
@interface FTSessionReplayTouches : NSObject
@property (nonatomic, copy, nullable) BOOL (^collectionAllowed)(void);
- (void)reset;
- (void)shutDown;
-(instancetype)initWithWindowObserver:(FTWindowObserver *)observer;
#if TARGET_OS_IOS
/// Main-thread routing only. Stopping detaches the receiver but retains the process-wide hook.
@property (nonatomic, readonly, getter=isMonitoringTouches) BOOL monitoringTouches;
- (void)startMonitoringTouches;
- (void)stopMonitoringTouches;
#elif TARGET_OS_OSX
/// Installs the AppKit event monitor on the main thread.
- (void)startMonitoringMouseEvents;
/// Removes the AppKit monitor and discards buffered pointer events on the main thread.
- (void)stopMonitoringMouseEvents;
#endif
/// Get collection of touch points (main thread operation)
-(nullable FTTouchSnapshot *)takeTouchSnapshotWithContext:(FTSRContext *)context;

@end

NS_ASSUME_NONNULL_END

#endif
