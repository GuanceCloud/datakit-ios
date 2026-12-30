//
//  FTSessionReplayConfig+Private.h
//  SessionReplay
//
//  Created by hulilei on 2024/9/25.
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

#import "FTSessionReplayConfig.h"
#import "FTModuleManager+Replay.h"
#import "FTSessionReplayConfig+FrameworkIntegration.h"
NS_ASSUME_NONNULL_BEGIN
@class FTRemoteConfigModel;

#if 0 // Tracking consent is reserved for future use.
typedef NS_ENUM(NSInteger, FTSessionReplayTrackingConsent) {
    FTSessionReplayTrackingConsentGranted = 0,
    FTSessionReplayTrackingConsentPending = 1,
    FTSessionReplayTrackingConsentNotGranted = 2,
};

@interface FTSessionReplayConfig ()
@property (nonatomic, assign) FTSessionReplayTrackingConsent trackingConsent;
+ (FTReplayAuthorization)authorizationForConsent:(FTSessionReplayTrackingConsent)consent;
@end
#endif

@interface FTSessionReplayConfig ()
@property (nonatomic, assign) FTReplayAuthorization initialAuthorization;
-(void)mergeWithRemoteConfigModel:(FTRemoteConfigModel *)model;
@end

NS_ASSUME_NONNULL_END

#endif
