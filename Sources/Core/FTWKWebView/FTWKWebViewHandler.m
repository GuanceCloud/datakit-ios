//
//  FTWKWebViewHandler.m
//  FTMobileAgent
//
//  Created by hulilei on 2020/9/16.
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

#import "FTWKWebViewHandler.h"
#import "FTWKWebViewHandler+Private.h"
#if !TARGET_OS_TV
#import "WKWebView+FTAutoTrack.h"
#import "FTWKWebViewJavascriptBridge.h"
#import "FTSwizzler.h"
#import "FTSwizzle.h"
#import "FTInnerLog.h"
#import "FTReadWriteHelper.h"
#import <os/lock.h>
#import "FTConstants.h"
#import "FTModuleManager.h"
#import "FTJSONUtil.h"
#import "FTRUMPropertySnapshot.h"
#import "FTWeakMapTable.h"
#import "FTThreadDispatchManager.h"
#import "NSDate+FTUtil.h"
#import "FTDateUtil.h"
#if TARGET_OS_OSX
#import "FTElectronWebViewTrackingProtocol.h"
#endif

@interface FTWKWebViewHandler ()
@property (nonatomic, weak, nullable) id<FTWKWebViewRumDelegate> rumTrackDelegate;
@property (nonatomic, weak, nullable) id<FTWKWebViewLogDelegate> logDelegate;
@property (nonatomic, strong) NSMapTable *webViewBridge;
@property (nonatomic, strong) NSHashTable<WKWebView *> *manuallyEnabledWebViews;
@property (nonatomic, copy) NSString *allowWebViewHostsString;
@property (nonatomic, copy, nullable) NSArray *allowedWebViewHosts;
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, assign) BOOL enableTraceWebView;
@property (nonatomic, assign) BOOL enableWebViewLog;
@end

// FTWKWebViewHandler+SessionReplay.h
@interface FTWKWebViewHandler ()
@property (nonatomic, copy) NSArray *enableLinkRUMKeys;

@property (nonatomic, readwrite, strong) NSSet<NSNumber *> *hiddenSlotIds;

- (void)takeSubsequentFullSnapshot;

- (void)bindInfo:(NSDictionary *)info viewId:(NSString *)viewId;
@end
@implementation FTWKWebViewHandler
@synthesize hiddenSlotIds = _hiddenSlotIds;
@synthesize enableLinkRUMKeys = _enableLinkRUMKeys;
static FTWKWebViewHandler *sharedInstance = nil;
static NSObject *sharedInstanceLock;
+ (void)initialize{
    if (self == [FTWKWebViewHandler class]) {
        sharedInstanceLock = [[NSObject alloc] init];
    }
}
+ (instancetype)sharedInstance {
    @synchronized(sharedInstanceLock) {
        if (!sharedInstance) {
            sharedInstance = [[self alloc] init];
        }
        return sharedInstance;
    }
}
-(instancetype)init{
    self = [super init];
    if (self) {
        self.webViewBridge = [NSMapTable weakToStrongObjectsMapTable];
        self.manuallyEnabledWebViews = [NSHashTable weakObjectsHashTable];
        self.lock = [NSLock new];
        self.enableTraceWebView = NO;
        self.enableWebViewLog = NO;
        self.allowWebViewHostsString = @"null";
    }
    return self;
}
- (void)setAllowWebViewHost:(NSArray *)hosts {
    NSArray *allowedHosts = [hosts copy];
    NSString *allowedHostsString = [self transHostsArrayToString:allowedHosts];
    [self.lock lock];
    @try {
        _allowedWebViewHosts = allowedHosts;
        _allowWebViewHostsString = allowedHostsString;
    } @finally {
        [self.lock unlock];
    }
}
- (void)startWithEnableTraceWebView:(BOOL)enable rumDelegate:(id<FTWKWebViewRumDelegate>)delegate{
    [self.lock lock];
    @try {
        _enableTraceWebView = enable;
        _rumTrackDelegate = delegate;
    } @finally {
        [self.lock unlock];
    }
    if (enable) {
        [self setWKWebViewTrace];
    }
}
- (void)startWithEnableWebViewLog:(BOOL)enable logDelegate:(id<FTWKWebViewLogDelegate>)delegate {
    [self.lock lock];
    @try {
        _enableWebViewLog = enable;
        _logDelegate = delegate;
    } @finally {
        [self.lock unlock];
    }
    if (enable) {
        [self setWKWebViewTrace];
    }
}
- (NSDictionary<NSString *, id> *)webViewTraceConfiguration{
    [self.lock lock];
    BOOL rumEnabled = _enableTraceWebView;
    BOOL logEnabled = _enableWebViewLog;
    NSArray *allowedHosts = [_allowedWebViewHosts copy];
    [self.lock unlock];
    return @{
        @"enableTraceWebView": @(rumEnabled),
        @"enableWebViewLog": @(logEnabled),
        @"allowedWebViewHosts": allowedHosts ?: NSNull.null,
    };
}
- (void)setWKWebViewTrace{
    static dispatch_once_t onceTokenWebView;
    dispatch_once(&onceTokenWebView, ^{
        NSError *error = NULL;
        [WKWebView ft_swizzleMethod:@selector(loadRequest:)
                         withMethod:@selector(ft_loadRequest:)
                              error:&error];
        [WKWebView ft_swizzleMethod:@selector(loadHTMLString:baseURL:)
                         withMethod:@selector(ft_loadHTMLString:baseURL:)
                              error:&error];
        [WKWebView ft_swizzleMethod:@selector(loadFileURL:allowingReadAccessToURL:)
                         withMethod:@selector(ft_loadFileURL:allowingReadAccessToURL:)
                              error:&error];
        SEL deallocMethod =  NSSelectorFromString(@"dealloc");
        [WKWebView ft_swizzleMethod:deallocMethod
                         withMethod:@selector(ft_dealloc)
                              error:&error];
    });
}
#pragma mark request
- (void)addWebView:(WKWebView *)webView bridge:(id)bridge{
    if (!webView || !bridge) {
        return;
    }
    [self.lock lock];
    @try {
        [self.webViewBridge setObject:bridge forKey:webView];
    } @finally {
        [self.lock unlock];
    }
}
- (id)getWebViewBridge:(WKWebView *)webView{
    if (!webView) {
        return nil;
    }
    id bridge = nil;
    [self.lock lock];
    @try {
        bridge = [self.webViewBridge objectForKey:webView];
    } @finally {
        [self.lock unlock];
    }
    return bridge;
}
- (void)removeWebViewBridge:(WKWebView *)webView{
    if (!webView) {
        return;
    }
    [self.lock lock];
    @try {
        [self.webViewBridge removeObjectForKey:webView];
        [self.manuallyEnabledWebViews removeObject:webView];
    } @finally {
        [self.lock unlock];
    }
}
- (void)removeAllWebViewBridges{
    NSArray *allBridges = nil;
    [self.lock lock];
    @try {
        allBridges = [[self.webViewBridge.objectEnumerator allObjects] copy];
        [self.webViewBridge removeAllObjects];
        [self.manuallyEnabledWebViews removeAllObjects];
    } @finally {
        [self.lock unlock];
    }
    for (FTWKWebViewJavascriptBridge *bridge in allBridges) {
        [bridge removeScriptMessageHandler];
    }
}
- (FTWKWebViewJavascriptBridge *)removeBridgeForWebView:(WKWebView *)webView{
    if (!webView) {
        return nil;
    }
    FTWKWebViewJavascriptBridge *bridge = nil;
    [self.lock lock];
    @try {
        bridge = [self.webViewBridge objectForKey:webView];
        [self.webViewBridge removeObjectForKey:webView];
        [self.manuallyEnabledWebViews removeObject:webView];
    } @finally {
        [self.lock unlock];
    }
    return bridge;
}
- (NSString *)transHostsArrayToString:(NSArray *)hosts{
    @try {
        if(hosts){
            NSArray *hostsCopy = [hosts copy];
            NSMutableArray<NSString *> *quotedHosts = [[NSMutableArray alloc] initWithCapacity:hostsCopy.count];
            [hostsCopy enumerateObjectsUsingBlock:^(NSString * _Nonnull host, NSUInteger idx, BOOL * _Nonnull stop) {
                [quotedHosts addObject:[NSString stringWithFormat:@"\\\"%@\\\"", host]];
            }];
            return  [NSString stringWithFormat:@"\"[%@]\"",[quotedHosts componentsJoinedByString:@","]];
        }else{
            return @"null";
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
    return @"null";
}
- (void)innerEnableWebView:(WKWebView *)webView{
    BOOL shouldInstall = NO;
    NSString *hostsString = nil;
    [self.lock lock];
    @try {
        shouldInstall = _enableTraceWebView || _enableWebViewLog;
        hostsString = [_allowWebViewHostsString copy];
    } @finally {
        [self.lock unlock];
    }
    if (shouldInstall) {
        [self _enableWebView:webView allowedWebViewHostsString:hostsString manuallyEnabled:NO];
    }
}
- (void)enableWebView:(WKWebView *)webView{
    [self _enableWebView:webView allowedWebViewHostsString:self.allowWebViewHostsString manuallyEnabled:YES];
}
- (void)enableWebView:(WKWebView *)webView allowWebViewHost:(NSArray *)hosts{
    NSString *allowedHosts = [self transHostsArrayToString:hosts];
    [self _enableWebView:webView allowedWebViewHostsString:allowedHosts manuallyEnabled:YES];
}
- (void)_enableWebView:(WKWebView *)webView
allowedWebViewHostsString:(NSString *)hostsString
        manuallyEnabled:(BOOL)manuallyEnabled {
    @try {
        if (!webView) {
            return;
        }
        if (manuallyEnabled) {
            [self.lock lock];
            @try {
                [self.manuallyEnabledWebViews addObject:webView];
            } @finally {
                [self.lock unlock];
            }
        }
        if ([self getWebViewBridge:webView]) {
            return;
        }
        FTInnerLogInfo(@"[WebView] webView(%lld) start bridge",(uint64_t)webView.hash);
        FTWKWebViewJavascriptBridge *bridge = [FTWKWebViewJavascriptBridge bridgeForWebView:webView allowWebViewHostsString:hostsString];
        FTBindInfo *bindInfo = [[FTBindInfo alloc] init];
        bindInfo.container = webView;
        __weak typeof(self) weakSelf = self;
        bridge.visitorIDProvider = self;
        [bridge registerHandler:@"sendEvent" handler:^(id data, int64_t slotId,WVJBResponseCallback responseCallback) {
            __strong __typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf processWebViewBridgeEvent:data slotId:slotId bindInfo:bindInfo];
        }];
        [self addWebView:webView bridge:bridge];
    }
    @catch (NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
}
- (long long)replayErrorTimestamp {
    return [NSDate ft_currentNanosecondTimeStamp];
}

- (void)processWebViewBridgeEvent:(id)message
                           slotId:(int64_t)slotID
                         bindInfo:(FTBindInfo *)info{
    NSTimeInterval captureTime = FTDateUtil.systemUptime;
    @try {
        NSDictionary *messageDic = [message isKindOfClass:NSDictionary.class]?message:[FTJSONUtil dictionaryWithJsonString:message];
        
        if (![messageDic isKindOfClass:[NSDictionary class]]) {
            FTInnerLogError(@"Message body is formatted failure from JS SDK");
            return;
        }
        NSString *name = messageDic[@"name"];
        BOOL enableTraceWebView = NO;
        BOOL enableWebViewLog = NO;
        BOOL manuallyEnabled = NO;
        id<FTWKWebViewRumDelegate> rumDelegate = nil;
        id<FTWKWebViewLogDelegate> logDelegate = nil;
        WKWebView *container = info.container;
        [self.lock lock];
        @try {
            enableTraceWebView = _enableTraceWebView;
            enableWebViewLog = _enableWebViewLog;
            manuallyEnabled = container && [_manuallyEnabledWebViews containsObject:container];
            rumDelegate = _rumTrackDelegate;
            logDelegate = _logDelegate;
        } @finally {
            [self.lock unlock];
        }
        if ([name isEqualToString:@"log"]) {
            id data = messageDic[@"data"];
            if (enableWebViewLog && logDelegate && [data isKindOfClass:NSDictionary.class]) {
                BOOL linkToNativeRum = (enableTraceWebView || manuallyEnabled) && rumDelegate != nil;
                [logDelegate logWebViewEvent:data linkToNativeRum:linkToNativeRum];
            }
            return;
        }
        if ([name isEqualToString:@"rum"]) {
            if ((!enableTraceWebView && !manuallyEnabled) || !rumDelegate) {
                return;
            }
            NSDictionary *data = messageDic[@"data"];
            NSString *measurement = data[FT_MEASUREMENT];
            NSMutableDictionary *tags = [data[FT_TAGS] mutableCopy];
            NSString *version = [tags valueForKey:FT_SDK_VERSION];
            if(version&&version.length>0){
                [tags setValue:@{@"web":version} forKey:FT_SDK_PKG_INFO];
            }
            NSDictionary *fields = data[FT_FIELDS];
            long long time = [data[@"time"] longLongValue];
            long long fixTime = time * 1000000;
            // Web time data is in milliseconds, native needs nanoseconds, need to convert units
            // Check if overflow
            if (time == fixTime/1000000) {
                time = fixTime;
            }
            if (measurement && fields.count>0) {
                if ([measurement isEqualToString:FT_RUM_SOURCE_VIEW]) {
                    NSString *nativeViewID = [rumDelegate getLastHasReplayViewID];
                    BOOL nativeViewChanged = nativeViewID != info.viewId
                        && ![nativeViewID isEqualToString:info.viewId];
                    if (nativeViewChanged) {
                        info.viewId = nativeViewID;
                        info.viewReferrer = [rumDelegate getLastViewName];
                        info.linkRUMKeysInfo = nil;
                        info.container.ft_linkRumKeysInfo = nil;
                    } else if (!info.viewReferrer) {
                        info.viewReferrer = [rumDelegate getLastViewName];
                    }
                    if (info.viewId) {
                        NSArray *linkRUMKeys = self.enableLinkRUMKeys;
                        NSDictionary *linkRUMKeysInfo = info.linkRUMKeysInfo ?: info.container.ft_linkRumKeysInfo;
                        if (linkRUMKeys.count>0 && linkRUMKeysInfo.count == 0) {
                            NSMutableDictionary *infoDict = [[NSMutableDictionary alloc]init];
                            NSEnumerator *en = [linkRUMKeys objectEnumerator];
                            NSString *key;
                            while ((key = en.nextObject) != nil) {
                                [infoDict setValue:fields[key] forKey:key];
                            }
                            if (infoDict.count>0) {
                                info.linkRUMKeysInfo = [infoDict copy];
                                info.container.ft_linkRumKeysInfo = info.linkRUMKeysInfo;
                                [self bindInfo:info.linkRUMKeysInfo viewId:info.viewId];
                            }else{
                                FTInnerLogDebug(@"[WebView] webView(%lld:%@) bindInfo fail.",slotID,tags[FT_KEY_VIEW_ID]);
                            }
                        }
#if TARGET_OS_OSX
                        NSString *containerSource = @"macos";
#elif TARGET_OS_IOS
                        NSString *containerSource = @"ios";
#endif
#if TARGET_OS_OSX || TARGET_OS_IOS
                        [tags setValue:@{@"source":containerSource,@"view_id":info.viewId} forKey:@"container"];
#endif
                    }
                    if (tags[FT_KEY_VIEW_REFERRER] == nil) {
                        [tags setValue:info.viewReferrer forKey:FT_KEY_VIEW_REFERRER];
                    }
                }else if ([measurement isEqualToString:FT_RUM_SOURCE_ERROR]){
                    [[FTModuleManager sharedInstance] postMessageWithKey:FTMessageKeyRumError message:@{
                        @"error_date":@([self replayErrorTimestamp]),
                        @"error_crash":@(NO)
                    } sync:NO];
                }
                [rumDelegate dealRUMWebViewData:measurement tags:FTRUMCopyDictionary(tags) fields:FTRUMCopyDictionary(fields) tm:time];
            }
        }else if ([name isEqualToString:@"session_replay"]){
            if ((!enableTraceWebView && !manuallyEnabled) || !rumDelegate) {
                return;
            }
            NSMutableDictionary *dict = [messageDic mutableCopy];
            dict[@"replayCaptureUptime"] = @(captureTime);
            [dict setValue:[NSString stringWithFormat:@"%lld",slotID] forKey:@"slotId"];
            [dict setValue:(info.linkRUMKeysInfo ?: info.container.ft_linkRumKeysInfo)
                    forKey:FT_LINK_RUM_KEYS];
            [[FTModuleManager sharedInstance] postMessageWithKey:FTMessageKeyWebViewSR message:dict];
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"%@ error: %@", self, exception);
    }
}
- (NSString *)currentVisitorID {
    // Take a strong reference for this synchronous read; existing bridges also
    // observe later provider replacement/removal and RUM startup.
    id<FTWebViewVisitorIDProvider> provider = self.visitorIDProvider;
    return [provider currentVisitorID];
}
- (void)disableWebView:(WKWebView *)webView{
    @try {
        FTWKWebViewJavascriptBridge *bridge = [self removeBridgeForWebView:webView];
        [bridge removeScriptMessageHandler];
    }
    @catch (NSException *exception) {
        FTInnerLogError(@"exception: %@",exception);
    }
}
+ (void)shutDown{
    @synchronized(sharedInstanceLock) {
        sharedInstance.visitorIDProvider = nil;
        [sharedInstance removeAllWebViewBridges];
        sharedInstance = nil;
    }
}
#pragma mark ========= FTWKWebViewHandler+SessionReplay ========
-(void)setEnableLinkRUMKeys:(NSArray *)enableLinkRUMKeys{
    [self.lock lock];
    @try {
        _enableLinkRUMKeys = [enableLinkRUMKeys copy];
    } @finally {
        [self.lock unlock];
    }
}
-(NSArray *)enableLinkRUMKeys{
    id list = nil;
    [self.lock lock];
    @try {
        list = [_enableLinkRUMKeys copy];
    } @finally {
        [self.lock unlock];
    }
    return list;
}
-(void)setHiddenSlotIds:(NSSet<NSNumber *> *)hiddenSlotIds{
    [self.lock lock];
    @try {
        _hiddenSlotIds = [hiddenSlotIds copy];
    } @finally {
        [self.lock unlock];
    }
}
-(NSSet<NSNumber *> *)hiddenSlotIds{
    NSSet<NSNumber *> *slotIds = nil;
    [self.lock lock];
    @try {
        slotIds = [_hiddenSlotIds copy];
    } @finally {
        [self.lock unlock];
    }
    return slotIds;
}
- (void)takeSubsequentFullSnapshot{
    // Resolving weak WebViews, hashing them and invoking WebKit all belong to UI.
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self takeSubsequentFullSnapshot]; });
        return;
    }
    NSMutableArray<WKWebView *> *webViews = [NSMutableArray array];
    [self.lock lock];
    @try {
        NSSet<NSNumber *> *hiddenSlotIds = [_hiddenSlotIds copy];
        NSArray *allKeys = [[self.webViewBridge keyEnumerator].allObjects copy];
        for (WKWebView *key in allKeys) {
            if (!key || [hiddenSlotIds containsObject:@(key.hash)]) {
                continue;
            }
            id value = [self.webViewBridge objectForKey:key];
            if (value) {
                [webViews addObject:key];
            }
        }
    } @finally {
        [self.lock unlock];
    }
    for (WKWebView *webView in webViews) {
        [FTThreadDispatchManager performBlockDispatchMainAsync:^{
            [webView evaluateJavaScript:@"window.DATAFLUX_RUM && window.DATAFLUX_RUM.takeSubsequentFullSnapshot()" completionHandler:nil];
        }];
    }
#if TARGET_OS_OSX
    id<FTElectronWebViewTrackingProtocol> electronProvider =
        [[FTModuleManager sharedInstance]
            getRegisterService:NSProtocolFromString(@"FTElectronWebViewTrackingProtocol")];
    [electronProvider takeSubsequentFullSnapshot];
#endif
}
- (void)bindInfo:(NSDictionary *)info viewId:(NSString *)viewId{
    if(self.rumTrackDelegate){
        [self.rumTrackDelegate bindSRInfo:info containerViewID:viewId];
    }
}
@end

#endif
