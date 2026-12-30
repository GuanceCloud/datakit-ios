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

/// Start Session Replay after initializing RUM and enabling View tracking.
/// To defer native recording, set `startRecordingImmediately` to NO before this call.
/// Calling this method again while Session Replay is active preserves the current configuration.
- (void)startWithSessionReplayConfig:(FTSessionReplayConfig *)config;

/// Deletes local Replay data asynchronously and preserves cached server confirmations for images.
/// Available even before initialization or after shutdown.
- (void)clearAllSessionReplayData;

/// Deletes local Replay files and resets scheduled image IDs in file queue order.
/// Preserves cached server confirmations for images.
/// The optional completion runs once on the main thread. Empty storage succeeds.
/// Recording and uploads continue. Later writes can create new files.
- (void)clearAllSessionReplayDataWithCompletion:(void (^ _Nullable)(BOOL success))completion;

/// Starts or resumes native view capture for an initialized Session Replay instance.
/// Capture remains subject to sampling and framework recorder ownership.
/// Call on the main thread to apply the recording state synchronously.
/// Calls before initialization have no effect.
- (void)startRecording;

/// Pauses native view capture. External recordings and uploads continue.
/// Call on the main thread for immediate effect. Calls before initialization have no effect.
- (void)stopRecording;

/// Shuts down Session Replay without shutting down the main SDK or deleting local files.
/// Calling this more than once is safe. To restart, call `startWithSessionReplayConfig:`.
/// In-flight requests may finish. To also delete local data, prevent restarts and
/// external submissions, then call `clearAllSessionReplayDataWithCompletion:` after
/// shutdown. Wait for cleanup to succeed before restarting.
- (void)shutDown;

@end

NS_ASSUME_NONNULL_END

#endif
