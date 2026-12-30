//
//  FTSDKAgent.h
//  FTSDK
//
//  Created by hulilei on 2019/11/28.
//  Copyright 2021 Shanghai Guance Information Technology Co., Ltd.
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

#ifndef FTSDKAgent_h
#define FTSDKAgent_h

#import <Foundation/Foundation.h>
#import "FTSDKConfig.h"
#import "FTLoggerConfig.h"
#import "FTMetrics.h"
#import "FTRumConfig.h"
#import "FTExternalDataManager.h"
#import "FTResourceMetricsModel.h"
#import "FTResourceContentModel.h"
#import "FTURLSessionDelegate.h"
#import "FTTraceManager.h"
#import "FTLogger.h"
#import "FTRumDatasProtocol.h"
#import "FTRemoteConfigModel.h"
#import "FTRemoteConfigTypeDefs.h"
NS_ASSUME_NONNULL_BEGIN

/// FTSDK
@interface FTSDKAgent : NSObject

-(instancetype) init __attribute__((unavailable("Please use sharedInstance to access")));

#pragma mark ========== init instance ==========
/// Returns YES after successful base SDK initialization in this process and until shutdown.
/// Safe to call from any thread, including before or during startup. Does not start the SDK.
+ (BOOL)isInitialized;

/// Returns the previously initialized singleton.
/// Before calling this method, you must first call the startWithConfigOptions method
+ (instancetype)sharedInstance;

/// Record at native main entry, before UIApplicationMain. Safe before SDK initialization.
/// Used only for opt-in duration-based prewarm inference; first valid call wins.
+ (void)prewarmCheckStart;
/// Record at the beginning of application:willFinishLaunchingWithOptions:.
/// Do not substitute Dart/JavaScript or bridge-ready callbacks. First valid pair wins.
+ (void)prewarmCheckEnd;
/// SDK initialization method
///
/// Configure basic configuration items when starting the SDK. The necessary configuration items include the FT-GateWay metrics write address.
///
/// The SDK must be initialized in the main thread, otherwise unpredictable problems may occur (such as losing launch events).
/// - Parameter configOptions: SDK basic configuration items.
+ (void)startWithConfigOptions:(FTSDKConfig *)configOptions;

/// Configure RUM Config to enable RUM functionality
///
/// RUM user monitoring, collects user behavior data, supports collecting View, Action, Resource, LongTask, Error. Supports automatic collection and manual addition.
/// - Parameter rumConfigOptions: rum configuration items.
- (void)startRumWithConfigOptions:(FTRumConfig *)rumConfigOptions;
/// Snapshots the sampling percentage and RUM link keys for subsequent custom points.
/// Base SDK initialization alone enables writes at the remote rate or 100% by default.
- (void)startMetricsWithConfigOptions:(FTMetricsConfig *)config;

/// Configure Logger Config to enable Logger functionality
///
/// - Parameters:
///   - loggerConfigOptions: logger configuration items.
- (void)startLoggerWithConfigOptions:(FTLoggerConfig *)loggerConfigOptions;

/// Configure Trace Config to enable Trace functionality
///
/// - Parameters:
///   - traceConfigOptions: trace configuration items.
- (void)startTraceWithConfigOptions:(FTTraceConfig *)traceConfigOptions;
/// Add custom logs
///
/// - Parameters:
///   - content: log content, can be json string
///   - status: event level and status
-(void)logging:(NSString *)content status:(FTLogStatus)status;

/// Add custom logs
/// - Parameters:
///   - content: log content, can be json string
///   - status: event level and status
///   - property: event custom properties (optional)
-(void)logging:(NSString *)content status:(FTLogStatus)status property:(nullable NSDictionary *)property;

/// Bind user information
///
/// - Parameters:
///   - userId:  user ID
- (void)bindUserWithUserID:(NSString *)userId;

/// Bind user information
///
/// - Parameters:
///   - Id:  user ID
///   - userName: user name
///   - userEmail: user email
- (void)bindUserWithUserID:(NSString *)Id userName:(nullable NSString *)userName userEmail:(nullable NSString *)userEmail;
/// Bind user information
///
/// - Parameters:
///   - Id:  user ID
///   - userName: user name
///   - userEmail: user email
///   - extra: user's extra information
- (void)bindUserWithUserID:(NSString *)Id userName:(nullable NSString *)userName userEmail:(nullable NSString *)userEmail extra:(nullable NSDictionary *)extra;

/// Unbind current user
- (void)unbindUser;

/// Add SDK global tags, applies to RUM and Log data.
///
/// The SDK must be initialized first. Calls made before `startWithConfigOptions:` succeeds are ignored.
/// - Parameter context: custom data
+ (void)appendGlobalContext:(NSDictionary <NSString*,id>*)context;

/// Add RUM custom tags, applies to RUM data.
///
/// RUM must be initialized first. Calls made before `startRumWithConfigOptions:` succeeds are ignored.
/// - Parameter context: custom data
+ (void)appendRUMGlobalContext:(NSDictionary <NSString*,id>*)context;

/// Add Log global tags, applies to Log data.
///
/// Logger must be initialized first. Calls made before `startLoggerWithConfigOptions:` succeeds are ignored.
/// - Parameter context: custom data
+ (void)appendLogGlobalContext:(NSDictionary <NSString*,id>*)context;

/// Track data cached in App Extension groupIdentifier
/// - Parameters:
///   - groupIdentifier: groupIdentifier
///   - completion: callback after track completion
- (void)trackEventFromExtensionWithGroupIdentifier:(NSString *)groupIdentifier completion:(nullable void (^)(NSString *groupIdentifier, NSArray *events)) completion;

/// Request an upload of persisted data. This does not wait for queued metric writes.
/// With automatic sync disabled, later writes need another upload request.
- (void)flushSyncData;

/// Shut down running objects within the SDK
+ (void)shutDown;

/// Clear all data that hasn't been uploaded to the server yet
+ (void)clearAllData;

/// Rotates the SDK-managed anonymous Visitor ID.
///
/// Call this when the application needs to begin a new anonymous visitor
/// lifecycle, for example after a user signs out or switches accounts. This
/// does not unbind the user, restart the RUM Session, or change Trace state.
/// Requests already sent keep their original Visitor ID snapshot. Calling this
/// before Visitor ID is enabled clears any previously persisted record. Avoid
/// automatically calling it for transient HTTP 401 or request failures.
+ (void)resetVisitorID;

/// Trigger request to get remote configuration environment variables
/// The minimum update time interval defaults to FTSDKConfig.remoteConfigMiniUpdateInterval. If the time interval since the last request doesn't meet the setting, no request will be initiated
+ (void)updateRemoteConfig;

/// Trigger request to get remote configuration environment variables
/// - Parameters:
///   - miniUpdateInterval: minimum time interval since last request
///   - completion: request callback
+ (void)updateRemoteConfigWithMiniUpdateInterval:(NSInteger)miniUpdateInterval
                                         completion:(nullable FTRemoteConfigFetchCompletionBlock)completion;

/// Set the Datakit upload URL
///
/// Use this method to dynamically set the Datakit upload URL after SDK initialization.
/// When using Datakit mode, only the Datakit URL is required.
///
/// - Parameter url: The Datakit upload URL
+ (void)setDatakitURL:(NSString *)url;


/// Set the Dataway upload URL and client token
///
/// Use this method to dynamically set the Dataway upload URL and client token after SDK initialization.
/// When using Dataway mode, both the Dataway URL and client token are required.
///
/// - Parameters:
///   - url: The Dataway upload URL
///   - token: The client authentication token for Dataway
+ (void)setDatawayURL:(NSString *)url clientToken:(NSString *)token;


/**
 * Reinstalls the Guance SDK's handlers for uncaught Objective-C exceptions
 * and BSD signals, excluding SIGPIPE and SIGTERM.
 *
 * Use this method only if another crash reporter replaces the SDK's handlers
 * without forwarding crash events to them and the order in which the crash
 * reporters are enabled cannot be changed.
 *
 * Call this method after Guance RUM crash collection is active and the other
 * crash reporter has installed its handlers.
 *
 * @warning Handler registration is process-wide. Serialize this call with
 * other handler registrations. The SDK handles the crash event first and,
 * when applicable, forwards it to the handler it displaced. Further forwarding
 * depends on that handler and the SDK's recursion protection. Previously
 * registered handlers may miss the event. Verify that each crash reporter
 * you rely on still receives crash events.
 */
+ (void)reinstallCrashHandlers;

#pragma mark ========== DEPRECATED ==========
/// Set filter Resource domain
/// - Parameter handler: Determine whether to collect callback, returns YES to collect, NO to filter out
- (void)isIntakeUrl:(BOOL(^)(NSURL *url))handler DEPRECATED_MSG_ATTRIBUTE("Deprecated, please set `resourceUrlHandler` when configuring FTRumConfig as replacement");

/// Trigger request to get remote configuration environment variables
/// - Parameters:
///   - miniUpdateInterval: minimum time interval since last request
///   - callback: request callback
+ (void)updateRemoteConfigWithMiniUpdateInterval:(int)miniUpdateInterval callback:(void (^)(BOOL success, NSDictionary<NSString *, id> * _Nullable config))callback DEPRECATED_MSG_ATTRIBUTE("Deprecated, please use -updateRemoteConfigWithMiniUpdateInterval:completion: instead");

/// Unbind current user
- (void)logout DEPRECATED_MSG_ATTRIBUTE("Deprecated, please use -unbindUser instead");

/// Shut down running objects within the SDK
/// If the SDK is not initialized, using `[[FTSDKAgent sharedInstance] shutDown]` operation in test environment will cause assertion crash, it's recommended to use class method instead `[FTSDKAgent shutDown]`
- (void)shutDown DEPRECATED_MSG_ATTRIBUTE("Deprecated, please use +shutDown instead");
@end

NS_ASSUME_NONNULL_END

#endif /* FTSDKAgent_h */
