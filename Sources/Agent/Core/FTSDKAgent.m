//
//  FTSDKAgent.m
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

#if ! __has_feature(objc_arc)
#error This file must be compiled with ARC. Either turn on ARC for the project or use -fobjc-arc flag on this file.
#endif
#import "FTSDKAgent.h"
#import "FTMetrics+Private.h"
#include <stdatomic.h>
#import "FTLoggerConfig.h"
#import "FTRecordModel.h"
#import "FTBaseInfoHandler.h"
#import "FTGlobalRumManager+Private.h"
#import "FTConstants.h"
#import "FTMobileAgent+Private.h"
#import "FTInnerLog.h"
#import "NSString+FTAdd.h"
#import "FTPresetProperty.h"
#import "FTTrackDataManager.h"
#import "FTAppLifeCycle.h"
#import "FTRUMManager.h"
#import "FTJSONUtil.h"
#import "FTUserInfo.h"
#import "FTExtensionDataManager.h"
#import "FTExternalDataManager+Private.h"
#import "FTSDKVersion.h"
#import "FTNetworkInfoManager.h"
#import "FTURLSessionInstrumentation.h"
#import "FTURLConnectionInstrumentation.h"
#import "FTInternalConstants.h"
#import "FTSDKConfig+Private.h"
#import "FTLoggerConfig+Private.h"
#import "FTRumConfig+Private.h"
#import "FTLogger+Private.h"
#import "NSDictionary+FTCopyProperties.h"
#import "FTTrackerEventDBTool.h"
#import "FTDataWriterWorker.h"
#import "FTModuleManager.h"
#import "FTRemoteConfigManager.h"
#import "FTDataFilterManager.h"
#import "FTRemoteConfigurationProtocol.h"
#import "FTRemoteConfigError.h"
#import "FTConfig+RemoteConfig.h"
#import "FTRemoteConfigTypeDefs.h"
#import "FTCrash.h"
#import "FTEarlyCrash.h"
#import "FTRemoteConfigError.h"
#import "FTDateUtil.h"
#import "FTAppLaunchTracker.h"
#import "FTVisitorIDConfig+Private.h"
#import "FTVisitorIDManager.h"
#if !TARGET_OS_TV
#import "FTWKWebViewHandler+Private.h"
#endif

@interface FTSDKAgent ()<FTAppLifeCycleDelegate,FTRemoteConfigurationProtocol>
@property (nonatomic, strong) FTLoggerConfig *loggerConfig;
@property (nonatomic, strong) FTRumConfig *rumConfig;
@property (nonatomic, strong) FTTraceConfig *traceConfig;
@property (nonatomic, strong) FTSDKConfig *sdkConfig;
@property (nonatomic, strong) FTSDKMetricPointWriter *metricWriter;
- (nullable NSArray *)effectiveAllowWebViewHost;
@end
@implementation FTSDKAgent

+ (void)prewarmCheckStart { [FTAppLaunchTracker prewarmCheckStart]; }
+ (void)prewarmCheckEnd { [FTAppLaunchTracker prewarmCheckEnd]; }

static NSObject *sharedInstanceLock;
static FTSDKAgent *sharedInstance = nil;
// Writers hold sharedInstanceLock. Readers must not wait for an in-progress startup.
static atomic_bool sdkInitialized;
+ (void)initialize{
    if (self == [FTSDKAgent class]) {
        sharedInstanceLock = [[NSObject alloc] init];
    }
}
#pragma mark --------- Initialize config settings ----------
+ (BOOL)isInitialized {
    return atomic_load(&sdkInitialized);
}

+ (void)startWithConfigOptions:(FTSDKConfig *)configOptions{
    const uint64_t sdkStart = ft_earlyCrashNow();
    NSAssert ((strcmp(dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL), dispatch_queue_get_label(dispatch_get_main_queue())) == 0),@"The SDK must be initialized on the main thread, otherwise unpredictable issues may occur (such as missing launch events).");

    @synchronized(sharedInstanceLock) {
        if (!sharedInstance) {
            ft_earlyCrashStart(sdkStart);
            BOOL configured = NO;
            sharedInstance = [[FTSDKAgent alloc] initWithConfig:configOptions configured:&configured];
            atomic_store(&sdkInitialized, configured);
        }
    }
}
// Singleton
+ (instancetype)sharedInstance {
    @synchronized(sharedInstanceLock) {
        NSAssert(sharedInstance, @"Please use `+startWithConfigOptions:` to initialize the SDK first");
        return sharedInstance;
    }
}

- (instancetype)initWithConfig:(FTSDKConfig *)config configured:(BOOL *)configured {
    @try {
        self = [super init];
        if (self) {
            _sdkConfig = [config copy];
            FTAppLaunchTracker.sdkStartDate = FTDateUtil.date;
            if (_sdkConfig.remoteConfiguration) {
                [[FTRemoteConfigManager sharedInstance] enable:YES updateInterval:_sdkConfig.remoteConfigMiniUpdateInterval remoteConfigFetchCompletionBlock:_sdkConfig.remoteConfigFetchCompletionBlock];
                [FTRemoteConfigManager sharedInstance].delegate = self;
                [_sdkConfig mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];
            }
            [self applyBaseConfig:_sdkConfig];
            *configured = _sdkConfig != nil;
        }
    }@catch(NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
    return self;
}
- (void)startMetricsWithConfigOptions:(FTMetricsConfig *)config {
    self.metricWriter.linkKeys = config.rumLinkKeys;
}

- (void)startRumWithConfigOptions:(FTRumConfig *)rumConfigOptions{
    NSAssert((rumConfigOptions.appid.length!=0 ), @"Please set appid for user access monitoring application ID");
    @try {
        if(!_rumConfig){
            _rumConfig = [rumConfigOptions copy];
            [FTNetworkInfoManager sharedInstance].setAppId(_rumConfig.appid);
            if (_sdkConfig.remoteConfiguration) {
                [[FTRemoteConfigManager sharedInstance] innerUpdateRemoteConfig];
                [_rumConfig mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];
            }
#if !TARGET_OS_TV
            // Compatibility only: explicit base hosts (including nil) and remote
            // overrides take precedence over the deprecated RUM host configuration.
            if (!_sdkConfig.allowWebViewHostConfigured && _sdkConfig.remoteAllowWebViewHost == nil) {
                [[FTWKWebViewHandler sharedInstance] setAllowWebViewHost:[self effectiveAllowWebViewHost]];
            }
#endif
            [self applyRUMConfig:_rumConfig];
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
}
- (void)startLoggerWithConfigOptions:(FTLoggerConfig *)loggerConfigOptions{
    @try {
        if (!_loggerConfig) {
            _loggerConfig = [loggerConfigOptions copy];
            if (_sdkConfig.remoteConfiguration) {
                [_loggerConfig mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];
            }
            [self applyLogConfig:_loggerConfig];
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
}
- (void)startTraceWithConfigOptions:(FTTraceConfig *)traceConfigOptions{
    @try {
        if(!_traceConfig){
            _traceConfig = [traceConfigOptions copy];
            if (_sdkConfig.remoteConfiguration) {
                [_traceConfig mergeWithRemoteConfigModel:[FTRemoteConfigManager sharedInstance].lastRemoteModel];
            }
            [self applyTraceConfig:_traceConfig];
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
}
#pragma mark ========== remote ==========
- (void)remoteConfigurationDidChange{
    // Publish to one installation. Shutdown must not replace individual modules
    // between validating this delegate and applying the same model to them.
    @synchronized (sharedInstanceLock) {
        if (sharedInstance != self) return;
        FTRemoteConfigModel *model = [FTRemoteConfigManager sharedInstance].lastRemoteModel;
        [self.sdkConfig mergeWithRemoteConfigModel:model];
        [self.rumConfig mergeWithRemoteConfigModel:model];
        [self.traceConfig mergeWithRemoteConfigModel:model];
        [[FTGlobalRumManager sharedInstance] updateSampleRate:self.rumConfig.sessionSamplingRate sessionOnErrorSampleRate:self.rumConfig.sessionOnErrorSamplingRate];
        [[FTURLSessionInstrumentation sharedInstance] updateTraceSamplingRate:self.traceConfig.traceSamplingRate];
        FTURLConnectionInstrumentation *urlConnectionInstrumentation = [FTURLConnectionInstrumentation existingInstance];
        [urlConnectionInstrumentation updateTraceSamplingRate:self.traceConfig.traceSamplingRate];
        [urlConnectionInstrumentation updateResourceEnabled:self.rumConfig.enableTraceURLConnectionResource];
        [urlConnectionInstrumentation updateTraceEnabled:self.traceConfig.enableAutoTraceURLConnection];
        [FTNetworkInfoManager sharedInstance].setCompressionIntakeRequests(self.sdkConfig.compressIntakeRequests);
        [[FTTrackDataManager sharedInstance] updateAutoSync:self.sdkConfig.autoSync syncPageSize:self.sdkConfig.syncPageSize syncSleepTime:self.sdkConfig.syncSleepTime];
        if (_loggerConfig) {
            [_loggerConfig mergeWithRemoteConfigModel:model];
            [FTLogger.sharedInstance updateLoggerConfiguration:_loggerConfig];
#if !TARGET_OS_TV
            [FTWKWebViewHandler.sharedInstance startWithEnableWebViewLog:_loggerConfig.enableWebViewLog
                                                            logDelegate:FTLogger.sharedInstance];
#endif
        }
        [[FTModuleManager sharedInstance] postMessageWithKey:FTMessageKeySRSampleRateUpdate message:@{}];
    }
}
+ (void)updateRemoteConfig{
    if (![self checkInstallState]) {
        return;
    }
    [[FTRemoteConfigManager sharedInstance] updateRemoteConfig];
}
+ (void)updateRemoteConfigWithMiniUpdateInterval:(int)miniUpdateInterval callback:(void (^)(BOOL, NSDictionary<NSString *,id> * _Nullable))callback{
    [self updateRemoteConfigWithMiniUpdateInterval:miniUpdateInterval completion:^(BOOL success, NSError * _Nullable error, FTRemoteConfigModel * _Nullable model, NSDictionary<NSString *,id> * _Nullable content) {
        if (callback) {
            callback(success,content);
        }
        return model;
    }];
}
+ (void)updateRemoteConfigWithMiniUpdateInterval:(NSInteger)miniUpdateInterval
                                         completion:(FTRemoteConfigFetchCompletionBlock)completion{
    if (![self checkInstallState]) {
        if (completion) {
            completion(NO,[FTRemoteConfigError errorWithSDKNotInitialized],nil,nil);
        }
        return;
    }
    [[FTRemoteConfigManager sharedInstance] updateRemoteConfigWithMinimumUpdateInterval:miniUpdateInterval completion:completion];
}
#pragma mark ========== real sdk init ==========
- (void)applyBaseConfig:(FTSDKConfig *)config{
    // Basic type recording
    [FTLog enableLog:config.enableSDKDebugLog];
    NSString *version = [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleShortVersionString"];
    [[FTPresetProperty sharedInstance] setDataModifier:config.dataModifier lineDataModifier:config.lineDataModifier];
    [[FTPresetProperty sharedInstance] startWithVersion:version
                                             sdkVersion:SDK_VERSION
                                                    env:config.env
                                                service:config.service
                                          globalContext:config.globalContext
                                                pkgInfo:config.pkgInfo];
    [FTExtensionDataManager sharedInstance].groupIdentifierArray = config.groupIdentifiers;
    [FTNetworkInfoManager sharedInstance]
        .setUploadURL(config.datakitUrl,config.datawayUrl,config.clientToken)
        .setSdkVersion(SDK_VERSION)
        .setCompressionIntakeRequests(config.compressIntakeRequests)
        .setEnableDataIntegerCompatible(config.enableDataIntegerCompatible);
    [[FTDataFilterManager sharedInstance] enable:config.enableDataFilter
                                    localFilters:config.dataFilters];
    BOOL autoSync = config.autoSync&&[FTNetworkInfoManager sharedInstance].isNetworkConfigured;
    // Start data processing manager
    [FTTrackerEventDBTool sharedManagerWithEnableLimitWithDbSize:config.enableLimitWithDbSize];
    [FTTrackDataManager startWithAutoSync:autoSync syncPageSize:config.syncPageSize syncSleepTime:config.syncSleepTime];
    self.metricWriter = [[FTSDKMetricPointWriter alloc] initWithWriter:[FTTrackDataManager sharedInstance].dataWriterWorker];
    [FTMetrics sharedInstance].writer = self.metricWriter;
    [[FTTrackDataManager sharedInstance] setEnableLimitWithDb:config.enableLimitWithDbSize size:config.dbCacheLimit discardNew:config.dbDiscardType == FTDBDiscard];

    [[FTExtensionDataManager sharedInstance] writeMobileConfig:[config convertToDictionary]];
#if !TARGET_OS_TV
    [[FTWKWebViewHandler sharedInstance] setAllowWebViewHost:[self effectiveAllowWebViewHost]];
#endif
    FTInnerLogInfo(@"Init Mobile Config Success: \n%@",config.debugDescription);
}
- (void)applyRUMConfig:(FTRumConfig *)rumConfig{
    FTInnerLogInfo(@"[RUM] APPID:%@",rumConfig.appid);
    NSError *visitorError = nil;
    FTVisitorIDConfig *visitorConfig = [rumConfig.visitorIDConfig validatedCopyWithError:&visitorError];
    if (rumConfig.visitorIDConfig && !visitorConfig) {
        FTInnerLogWarning(@"Invalid Visitor ID configuration; Visitor ID is disabled: %@", visitorError.localizedDescription);
    }
    [[FTVisitorIDManager sharedInstance]
        configureWithEnabled:visitorConfig != nil
                  headerName:visitorConfig.header
                         ttl:visitorConfig.ttlHours * 60.0 * 60.0
                  urlMatcher:visitorConfig ? ^BOOL(NSURL *url) {
                      return [visitorConfig matchesURL:url];
                  } : nil];
    [[FTURLSessionInstrumentation sharedInstance] setVisitorIDEnabled:visitorConfig != nil];
    [[FTPresetProperty sharedInstance] setRUMAppID:rumConfig.appid sampleRate:rumConfig.sessionSamplingRate sessionOnErrorSampleRate:rumConfig.sessionOnErrorSamplingRate rumGlobalContext:rumConfig.globalContext];
    [[FTTrackDataManager sharedInstance] setRUMCacheLimitCount:rumConfig.rumCacheLimitCount discardNew:rumConfig.rumDiscardType == FTRUMDiscard];
    [[FTGlobalRumManager sharedInstance] setRumConfig:rumConfig writer:[FTTrackDataManager sharedInstance].dataWriterWorker];
    [[FTURLSessionInstrumentation sharedInstance]setEnableAutoRumTrace:rumConfig.enableTraceUserResource
                                                    resourceUrlHandler:rumConfig.resourceUrlHandler
                                              resourcePropertyProvider:rumConfig.resourcePropertyProvider
                                                sessionTaskErrorFilter:rumConfig.sessionTaskErrorFilter
    ];
    [[FTURLSessionInstrumentation sharedInstance] setRumResourceHandler:[FTGlobalRumManager sharedInstance].rumManager];
    [[FTURLConnectionInstrumentation sharedInstance]
        setRumResourceHandler:[FTGlobalRumManager sharedInstance].rumManager];
    [[FTURLConnectionInstrumentation sharedInstance]
        setEnableAutoRumResource:rumConfig.enableTraceURLConnectionResource
        resourceUrlHandler:rumConfig.resourceUrlHandler
        resourcePropertyProvider:rumConfig.resourcePropertyProvider
        sessionTaskErrorFilter:rumConfig.sessionTaskErrorFilter];
    [FTExternalDataManager sharedManager].resourceDelegate = [FTURLSessionInstrumentation sharedInstance].externalResourceHandler;
    [[FTExtensionDataManager sharedInstance] writeRumConfig:[rumConfig convertToDictionary]];
    if (_loggerConfig) {
        [FTLogger sharedInstance].linkRumDataProvider = [FTGlobalRumManager sharedInstance].rumManager;
    }
#if !TARGET_OS_TV
    [FTWKWebViewHandler sharedInstance].visitorIDProvider = [FTVisitorIDManager sharedInstance];
    [[FTWKWebViewHandler sharedInstance] startWithEnableTraceWebView:rumConfig.enableTraceWebView
                                                       rumDelegate:[FTGlobalRumManager sharedInstance].rumManager];
#endif
    FTInnerLogInfo(@"Init RUM Config Success: \n%@",rumConfig.debugDescription);
}
- (void)applyLogConfig:(FTLoggerConfig *)loggerConfig{
    [[FTPresetProperty sharedInstance] setLogGlobalContext:loggerConfig.globalContext];
    [[FTTrackDataManager sharedInstance] setLogCacheLimitCount:loggerConfig.logCacheLimitCount discardNew:loggerConfig.discardType == FTDiscard];
    [[FTExtensionDataManager sharedInstance] writeLoggerConfig:[loggerConfig convertToDictionary]];
    [[FTLogger sharedInstance] startWithLoggerConfig:loggerConfig writer:[FTTrackDataManager sharedInstance].dataWriterWorker];
    [FTLogger sharedInstance].linkRumDataProvider = [FTGlobalRumManager sharedInstance].rumManager;
#if !TARGET_OS_TV
    [[FTWKWebViewHandler sharedInstance] startWithEnableWebViewLog:loggerConfig.enableWebViewLog
                                                     logDelegate:[FTLogger sharedInstance]];
#endif
    FTInnerLogInfo(@"Init Logger Config Success: \n%@",loggerConfig.debugDescription);
}
- (NSArray *)effectiveAllowWebViewHost {
    if (self.sdkConfig.remoteAllowWebViewHost != nil) {
        return self.sdkConfig.remoteAllowWebViewHost;
    }
    if (self.sdkConfig.allowWebViewHostConfigured) {
        return self.sdkConfig.allowWebViewHost;
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray *legacyHosts = self.rumConfig.allowWebViewHost;
#pragma clang diagnostic pop
    return legacyHosts;
}
- (void)applyTraceConfig:(FTTraceConfig *)traceConfig{
    [[FTURLSessionInstrumentation sharedInstance] setTraceEnableAutoTrace:traceConfig.enableAutoTrace
                                                        enableLinkRumData:traceConfig.enableLinkRumData
                                                        traceSamplingRate:traceConfig.traceSamplingRate
                                                                traceType:(NetworkTraceType)traceConfig.networkTraceType
                                                         traceInterceptor:traceConfig.traceInterceptor
                                                              serviceName:self.sdkConfig.service
    ];
    [[FTURLConnectionInstrumentation sharedInstance]
        setTraceEnableAutoTrace:traceConfig.enableAutoTraceURLConnection
        enableLinkRumData:traceConfig.enableLinkRumData
        traceSamplingRate:traceConfig.traceSamplingRate
        traceType:(NetworkTraceType)traceConfig.networkTraceType
        traceInterceptor:traceConfig.traceInterceptor
        serviceName:self.sdkConfig.service];
    [FTExternalDataManager sharedManager].resourceDelegate = [FTURLSessionInstrumentation sharedInstance].externalResourceHandler;
    [[FTExtensionDataManager sharedInstance] writeTraceConfig:[traceConfig convertToDictionary]];
    FTInnerLogInfo(@"Init Trace Config Success: \n%@",traceConfig.debugDescription);
}
+ (BOOL)checkInstallState{
    @synchronized(sharedInstanceLock) {
        return sharedInstance != nil;
    }
}
#pragma mark ========== public method ==========
- (void)isIntakeUrl:(BOOL(^)(NSURL *url))handler{
    if(handler){
        [[FTURLSessionInstrumentation sharedInstance] setIntakeUrlHandler:handler];
        [[FTURLConnectionInstrumentation sharedInstance] setIntakeUrlHandler:handler];
    }
}
-(void)logging:(NSString *)content status:(FTLogStatus)status{
    [self logging:content status:status property:nil];
}
-(void)logging:(NSString *)content status:(FTLogStatus)status property:(NSDictionary *)property{
    @try {
        [[FTLogger sharedInstance] log:content statusType:status property:property];
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
}
// User binding
- (void)bindUserWithUserID:(NSString *)Id{
    [self bindUserWithUserID:Id userName:nil userEmail:nil extra:nil];
}
-(void)bindUserWithUserID:(NSString *)Id userName:(NSString *)userName userEmail:(nullable NSString *)userEmail{
    [self bindUserWithUserID:Id userName:userName userEmail:userEmail extra:nil];
}
-(void)bindUserWithUserID:(NSString *)Id userName:(NSString *)userName userEmail:(nullable NSString *)userEmail extra:(NSDictionary *)extra{
    if(Id == nil || Id.length==0){
        FTInnerLogError(@"Failed to bind user ! User ID can't be empty");
        return;
    }
    NSDictionary *safeExtra = [extra ft_deepCopy];
    [[FTPresetProperty sharedInstance] updateUser:Id name:userName email:userEmail extra:safeExtra];
    FTInnerLogInfo(@"Bind User ID : %@ , Name : %@ , Email : %@ , Extra : %@",Id,userName,userEmail,safeExtra);
}
+ (void)appendGlobalContext:(NSDictionary <NSString*,id>*)context{
    @try {
        if (![self checkInstallState]) {
            return;
        }
        if(!context){
            FTInnerLogWarning(@"appendGlobalContext: context is nil");
        }
        NSDictionary *safeDict = [context ft_deepCopy];
        [[FTPresetProperty sharedInstance] appendGlobalContext:safeDict];
        FTInnerLogInfo(@"appendGlobalContext : %@",safeDict);
    } @catch (NSException *exception) {
        FTInnerLogError(@"appendGlobalContext exception: %@",exception);
    }
}
+ (void)appendRUMGlobalContext:(NSDictionary <NSString*,id>*)context{
    @try {
        if (![self checkInstallState]) {
            return;
        }
        if(!context){
            FTInnerLogWarning(@"appendRUMGlobalContext: context is nil");
        }
        NSDictionary *safeDict = [context ft_deepCopy];
        [[FTPresetProperty sharedInstance] appendRUMGlobalContext:safeDict];
        FTInnerLogInfo(@"appendRUMGlobalContext : %@",safeDict);
    } @catch (NSException *exception) {
        FTInnerLogError(@"appendRUMGlobalContext exception: %@",exception);
    }
}
+ (void)appendLogGlobalContext:(NSDictionary <NSString*,id>*)context{
    @try {
        if (![self checkInstallState]) {
            return;
        }
        if(!context){
            FTInnerLogWarning(@"appendLogGlobalContext: context is nil");
        }
        NSDictionary *safeDict = [context ft_deepCopy];
        [[FTPresetProperty sharedInstance] appendLogGlobalContext:safeDict];
        FTInnerLogInfo(@"appendLogGlobalContext : %@",safeDict);
    } @catch (NSException *exception) {
        FTInnerLogError(@"appendLogGlobalContext exception: %@",exception);
    }
}
// User logout
- (void)logout{
    [self unbindUser];
}
- (void)unbindUser{
    [[FTPresetProperty sharedInstance] clearUser];
    FTInnerLogInfo(@"Unbind User");
}
- (void)trackEventFromExtensionWithGroupIdentifier:(NSString *)groupIdentifier completion:(void (^)(NSString *groupIdentifier, NSArray *events)) completion{
    @try {
        if (groupIdentifier == nil || [groupIdentifier isEqualToString:@""]) {
            return;
        }
        NSArray *eventArray = [[FTExtensionDataManager sharedInstance] readAllEventsWithGroupIdentifier:groupIdentifier];
        if (eventArray) {
            for (NSDictionary *dict in eventArray) {
                NSString *dataType = dict[@"dataType"];
                NSNumber *time = dict[@"tm"];
                if([dataType isEqualToString:FT_DATA_TYPE_LOGGING]){
                    NSMutableDictionary *tags = [NSMutableDictionary new];
                    [tags addEntriesFromDictionary:dict[@"tags"]];
                    id status = dict[@"status"];
                    if (status) {
                        NSString *statusStr;
                        if([status isKindOfClass:NSNumber.class]){
                            statusStr = FTStringFromLogStatus((LogStatus)[status integerValue]);
                        }else{
                            statusStr = status;
                        }
                        tags[FT_KEY_STATUS] = statusStr;
                    }

                    NSMutableDictionary *fields = [NSMutableDictionary new];
                    [fields addEntriesFromDictionary:dict[@"fields"]];
                    if (dict[@"content"]) {
                        fields[FT_KEY_MESSAGE] = dict[@"content"];
                    }
                    [[FTTrackDataManager sharedInstance].dataWriterWorker loggingTags:tags.copy field:fields.copy time:time.longLongValue linkRum:self.loggerConfig.enableLinkRumData];
                }else if([dataType isEqualToString:FT_DATA_TYPE_RUM]){
                    NSString *eventType = dict[@"eventType"];
                    [[FTTrackDataManager sharedInstance].dataWriterWorker extensionRumWrite:eventType tags:dict[@"tags"] fields:dict[@"fields"] time:time.longLongValue];
                }
            }
            [[FTExtensionDataManager sharedInstance] deleteEventsWithGroupIdentifier:groupIdentifier];
            if (completion) {
                completion(groupIdentifier, eventArray);
            }
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"%@ error: %@", self, exception);
    }
}
- (void)flushSyncData{
    @try {
        if ([FTNetworkInfoManager sharedInstance].isNetworkConfigured) {
            FTTrackDataManager *manager = [FTTrackDataManager sharedInstance];
            [self.metricWriter afterPendingWrites:^{ [manager flushSyncData]; }];
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"%@ error: %@", self, exception);
    }
}
+ (void)setDatakitURL:(NSString *)url{
    [self updateUploadURLWithDatakitUrl:url datawayUrl:nil clientToken:nil];
}
+ (void)setDatawayURL:(NSString *)url clientToken:(NSString *)token{
    [self updateUploadURLWithDatakitUrl:nil datawayUrl:url clientToken:token];
}
+ (void)updateUploadURLWithDatakitUrl:(nullable NSString *)datakitUrl
                           datawayUrl:(nullable NSString *)datawayUrl
                          clientToken:(nullable NSString *)clientToken {
    if (![self checkInstallState]) {
        FTInnerLogError(@"SDK not initialized, please call +startWithConfigOptions: first");
        return;
    }

    [FTNetworkInfoManager sharedInstance].setUploadURL(datakitUrl,datawayUrl,clientToken);
    [[FTDataFilterManager sharedInstance] updateRemoteFilterIfNeededWithForce:YES];
    FTTrackDataManager *trackManager = [FTTrackDataManager sharedInstance];
    BOOL autoSync = [self sharedInstance].sdkConfig.autoSync && [FTNetworkInfoManager sharedInstance].isNetworkConfigured;
    if (trackManager.autoSync != autoSync) {
        [trackManager enableAutoSync:autoSync];
    }
    [[FTRemoteConfigManager sharedInstance] innerUpdateRemoteConfig];
}
#pragma mark - SDK shutdown
- (void)shutDown{
    [FTSDKAgent shutDown];
}
- (void)releaseInternalResources {
    id<FTSessionReplayLifecycle> replay = [[FTModuleManager sharedInstance] getRegisterService:@protocol(FTSessionReplayLifecycle)];
    [replay shutDown];
    [[FTLogger sharedInstance] shutDown];
    [[FTURLConnectionInstrumentation existingInstance] shutDown];
    [[FTGlobalRumManager sharedInstance] shutDown];
    [[FTURLSessionInstrumentation sharedInstance] shutDown];
    [[FTVisitorIDManager sharedInstance] shutDown];
    [[FTDataFilterManager sharedInstance] shutDown];
    [FTTrackDataManager shutDown];
    [[FTPresetProperty sharedInstance] shutDown];
    [[FTNetworkInfoManager sharedInstance] clearUploadInfo];
    FTInnerLogInfo(@"[SDK] SHUT DOWN");
    [[FTLog sharedInstance] shutDown];
}
+ (void)shutDown{
    @synchronized(sharedInstanceLock) {
        if (sharedInstance == nil) {
            return;
        }
        atomic_store(&sdkInitialized, false);
        [[FTRemoteConfigManager sharedInstance] shutDown];
        [sharedInstance.metricWriter stop];
        [FTMetrics sharedInstance].writer = nil;
        [sharedInstance releaseInternalResources];
        sharedInstance = nil;
    }
}
+ (void)clearAllData{
    @try {
        dispatch_block_t clear = ^{
            if([[FTTrackerEventDBTool sharedManager] deleteAllDatas]){
                FTInnerLogInfo(@"[SDK] Clear All Data Success!!!");
            }else{
                FTInnerLogInfo(@"[SDK] Clear All Data Error!!!");
            }
        };
        FTSDKMetricPointWriter *writer = [FTMetrics sharedInstance].writer;
        if (writer) {
            [writer afterPendingWrites:clear];
            return;
        }
        dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), clear);
    }
    @catch (NSException *exception) {
        FTInnerLogError(@"%@ error: %@", self, exception);
    }
}
+ (void)resetVisitorID{
    [[FTVisitorIDManager sharedInstance] reset];
}
+ (void)reinstallCrashHandlers{
    [FTCrash reinstallHandlers];
}
- (void)syncProcess{
    [[FTGlobalRumManager sharedInstance].rumManager syncProcess];
    [[FTLogger sharedInstance] syncProcess];
    [[FTMetrics sharedInstance].writer syncProcess];
}
- (void)additionalConfigurationWithSource:(NSString *)source{
    [FTPresetProperty sharedInstance].sessionReplaySource = source;
}
+ (NSString *)sdkVersion{
    return SDK_VERSION;
}
@end
