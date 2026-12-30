//  Copyright 2026 Shanghai Guance Information Technology Co., Ltd.
//
//  Licensed under the Apache License, Version 2.0 (the "License");
//  you may not use this file except in compliance with the License.
//  You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
//  Unless required by applicable law or agreed to in writing, software
//  distributed under the License is distributed on an "AS IS" BASIS,
//  WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
//  See the License for the specific language governing permissions and
//  limitations under the License.
//

#import "FTModuleManager.h"

NS_ASSUME_NONNULL_BEGIN

/// Called on the publisher's queue. Only enqueue the snapshot on rumQueue.
@protocol FTRUMReplayStateReceiver <NSObject>
- (void)enqueueReplayState:(NSDictionary *)state sessionID:(nullable NSString *)sessionID external:(BOOL)external;
@end

// Core closes admission before looking up the registered lifecycle service.
// A start still preparing storage must not publish across that boundary.
@interface FTModuleManager ()
/// Bound to the current RUM context source without waiting for the message bus.
@property (atomic, weak, readonly, nullable) id<FTRUMReplayStateReceiver> replayStateReceiver;
@property (atomic, strong, nullable) NSObject *replayStartupToken;
- (BOOL)registerReplayLifecycle:(id<FTSessionReplayLifecycle>)instance forStartupToken:(NSObject *)token;
@end

typedef NS_ENUM(NSInteger, FTReplayAuthorization) {
    FTReplayAuthorizationGranted,
    FTReplayAuthorizationPending,
    FTReplayAuthorizationNotGranted,
};

/// One Replay instance shares its authorization between the record and resource writers.
@interface FTReplayAuthorizationState : NSObject
@property (atomic, readonly) FTReplayAuthorization authorization;
@property (atomic, readonly, getter=isCollectionAllowed) BOOL collectionAllowed;
- (void)setAuthorization:(FTReplayAuthorization)authorization;
@end

NS_ASSUME_NONNULL_END
