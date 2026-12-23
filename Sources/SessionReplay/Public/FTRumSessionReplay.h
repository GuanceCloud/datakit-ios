//
//  FTRumSessionReplay.h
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
#import "FTSessionReplayConfig.h"
NS_ASSUME_NONNULL_BEGIN

@interface FTRumSessionReplay : NSObject

/// Singleton
+ (instancetype)sharedInstance NS_SWIFT_NAME(shared());

/// Configure Config to enable Session Replay
/// - Parameter config: Session Replay configuration items
- (void)startWithSessionReplayConfig:(FTSessionReplayConfig *)config;

/// Updates consent for the active Replay instance only. Calls outside its lifetime have no effect.
/// Set FTSessionReplayConfig.trackingConsent for the initial choice on each new instance.
/// The change takes effect asynchronously, in order with queued Replay writes.
/// Each record and image uses the consent in effect when its file writer is selected.
/// To pause native capture, call stopRecording separately.
/// Previously authorized uploads can finish.
- (void)setTrackingConsent:(FTSessionReplayTrackingConsent)trackingConsent NS_SWIFT_NAME(set(trackingConsent:));

/// Deletes local Replay data asynchronously and preserves cached server confirmations for images.
/// Available even before initialization or after shutdown.
- (void)clearAllSessionReplayData;

/// Deletes local Replay files and resets scheduled image IDs in file queue order.
/// Preserves cached server confirmations for images.
/// The optional completion runs once on the main thread. Empty storage succeeds.
/// Recording and uploads continue. Later writes can create new files.
- (void)clearAllSessionReplayDataWithCompletion:(void (^ _Nullable)(BOOL success))completion;

/// Resumes native view capture for an initialized Session Replay instance.
/// Capture remains subject to sampling and framework recorder ownership.
/// The next eligible capture is a full snapshot.
/// Call on the main thread to apply the recording state synchronously.
/// Calls before initialization have no effect.
- (void)startRecording;

/// Pauses native view capture. External recordings and uploads continue.
/// Call on the main thread for immediate effect. Calls before initialization have no effect.
- (void)stopRecording;

/// Shuts down Session Replay without shutting down the main SDK or deleting local files.
/// Calling this more than once is safe. To restart, call `startWithSessionReplayConfig:`.
/// Restarting discards pending records and images but retains authorized data.
- (void)shutDown;

@end

NS_ASSUME_NONNULL_END

#endif
