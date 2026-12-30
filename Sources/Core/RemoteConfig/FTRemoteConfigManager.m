//
//  FTRemoteConfigManager.m
//  FTMobileSDK
//
//  Created by hulilei on 2025/6/5.
//  Copyright 2025 Shanghai Guance Information Technology Co., Ltd.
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

#import "FTRemoteConfigManager.h"
#import "FTHTTPClient.h"
#import "FTTrackDataManager.h"
#import "FTRemoteConfigurationRequest.h"
#import "FTJSONUtil.h"
#import "FTInnerLog.h"
#import "FTNetworkInfoManager.h"
#import "FTAppLifeCycle.h"
#import "FTRemoteConfigModel+Private.h"
#import "NSString+FTAdd.h"
#import "FTRemoteConfigError.h"

static NSString *const kFTRemoteConfigCacheKey = @"FT_REMOTE_CONFIG_CACHE";
static NSString *const kFTRemoteConfigCacheModelKey = @"model";
static NSString *const kFTRemoteConfigCacheTimeKey = @"fetchedAt";
static NSString *const kFTRemoteConfigLegacyModelKey = @"FT_REMOTE_CONFIG";
static NSString *const kFTRemoteConfigLegacyTimeKey = @"FT_REMOTE_CONFIG_LAST_FETCHED_TIME";

@interface FTRemoteConfigManager()<FTAppLifeCycleDelegate>
// Guard admission, publication and shutdown with @synchronized(self).
// The request owns the fetch slot from before task creation through delegate delivery.
@property (nonatomic, strong) FTRemoteConfigurationRequest *currentRequest;
@property (nonatomic, strong) NSURLSessionDataTask *task;
@property (nonatomic, assign) NSTimeInterval lastRequestTimeInterval;
// Enqueue commits under the manager lock. The queue writes defaults without it.
@property (nonatomic, strong, readonly) dispatch_queue_t cacheQueue;
@property (nonatomic, copy) NSDictionary<NSString *, id> *pendingCache;
@property (nonatomic, assign) BOOL enable;
@property (nonatomic, assign) int updateInterval;
@property (nonatomic, strong) FTRemoteConfigModel *lastRemoteModel;
@property (nonatomic, copy) FTRemoteConfigFetchCompletionBlock fetchCompletionBlock;
@end

@implementation FTRemoteConfigManager
@synthesize lastRemoteModel = _lastRemoteModel;

#pragma mark - Initialization

static FTRemoteConfigManager *sharedManager = nil;
static dispatch_once_t onceToken;
+ (instancetype)sharedInstance{
    dispatch_once(&onceToken, ^{
        sharedManager = [[FTRemoteConfigManager alloc] init];
    });
    return sharedManager;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _cacheQueue = dispatch_queue_create("com.ft.remote-config.cache", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

#pragma mark - Configuration

- (void)enable:(BOOL)enable updateInterval:(int)updateInterval remoteConfigFetchCompletionBlock:(FTRemoteConfigFetchCompletionBlock)fetchCompletionBlock{
    if (!enable) {
        [self shutDown];
        return;
    }
    @synchronized (self) {
        _enable = YES;
        _updateInterval = updateInterval;
        self.fetchCompletionBlock = fetchCompletionBlock;
        NSDictionary *snapshot = [self cacheSnapshot];
        FTRemoteConfigModel *cachedModel = [[FTRemoteConfigModel alloc] initWithDict:snapshot[kFTRemoteConfigCacheModelKey]];
        _lastRemoteModel = [cachedModel modelByNormalizingSamplingWithPreviousModel:nil includeRawContext:YES];
        _lastRequestTimeInterval = [snapshot[kFTRemoteConfigCacheTimeKey] doubleValue];
    }
    [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:self];
}

- (BOOL)isFetching {
    @synchronized (self) {
        return _currentRequest != nil;
    }
}

#pragma mark - Public API

- (void)innerUpdateRemoteConfig {
    [self fetchWithInterval:nil automatic:YES completion:nil];
}

- (void)updateRemoteConfig {
    [self fetchWithInterval:nil automatic:NO completion:nil];
}

- (void)updateRemoteConfigWithMinimumUpdateInterval:(NSInteger)minimumUpdateInterval
                                         completion:(FTRemoteConfigFetchCompletionBlock)completion {
    [self fetchWithInterval:@(minimumUpdateInterval) automatic:NO completion:completion];
}

#pragma mark - Core Request Logic

- (NSError *)admissionErrorForInterval:(NSInteger)minimumInterval {
    if (!_enable) return [FTRemoteConfigError errorWithDisabled];
    if (![FTNetworkInfoManager.sharedInstance isNetworkConfiguredForRemote]) {
        return [FTRemoteConfigError errorWithCode:FTRemoteConfigErrorCodeSyncConfigMissing customDescription:nil];
    }
    if (_currentRequest) return [FTRemoteConfigError errorWithRequesting];
    NSTimeInterval elapsed = NSDate.date.timeIntervalSince1970 - _lastRequestTimeInterval;
    if (_lastRequestTimeInterval > 0 && minimumInterval > 0 && elapsed < minimumInterval) {
        NSString *wait = [self formatTimeIntervalShort:minimumInterval - elapsed];
        return [FTRemoteConfigError errorWithIntervalNotMet:
                [NSString stringWithFormat:@"Please wait %@ before fetching remote config again", wait]];
    }
    return nil;
}

- (void)fetchWithInterval:(NSNumber *)interval automatic:(BOOL)automatic
               completion:(FTRemoteConfigFetchCompletionBlock)completion {
    FTRemoteConfigurationRequest *request;
    FTHTTPClient *client;
    NSError *error;
    @synchronized (self) {
        error = [self admissionErrorForInterval:interval ? interval.integerValue : _updateInterval];
        if (!error) {
            client = FTTrackDataManager.sharedInstance.httpClient;
            if (!client) error = [FTRemoteConfigError errorWithSDKNotInitialized];
        }
        // Automatic skips are silent. An explicit interval uses only its own callback on rejection.
        if (!error || (!automatic && !interval)) completion = completion ?: self.fetchCompletionBlock;
        if (!error) {
            request = [FTRemoteConfigurationRequest new];
            _currentRequest = request;
        }
    }
    if (error) {
        if (completion) completion(NO, error, nil, nil);
        return;
    }

    // Task creation can reenter the SDK or fail synchronously. Never hold the
    // manager lock across transport calls or a customer callback.
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [client dataTaskWithRequest:request completion:^(NSHTTPURLResponse *response, NSData *data, NSError *failure) {
        [weakSelf handleRemoteConfigResponse:response data:data error:failure request:request completion:completion];
    }];
    if (!task) return;
    BOOL current;
    @synchronized (self) {
        current = _currentRequest == request;
        if (current) _task = task;
    }
    if (current) [task resume];
    else [task cancel];
}

- (NSString *)formatTimeIntervalShort:(NSTimeInterval)interval {
    NSInteger totalSeconds = (NSInteger)interval;
    NSInteger hours = totalSeconds / 3600;
    NSInteger minutes = (totalSeconds % 3600) / 60;
    NSInteger seconds = totalSeconds % 60;
    
    if (hours > 0) {
        return [NSString stringWithFormat:@"%ldh %02ldm %02lds", (long)hours, (long)minutes, (long)seconds];
    } else if (minutes > 0) {
        return [NSString stringWithFormat:@"%ldm %02lds", (long)minutes, (long)seconds];
    } else {
        return [NSString stringWithFormat:@"%lds", (long)seconds];
    }
}
- (void)handleRemoteConfigResponse:(NSHTTPURLResponse *)httpResponse
                              data:(NSData *)data
                             error:(NSError *)error
                           request:(FTRemoteConfigurationRequest *)request
                        completion:(FTRemoteConfigFetchCompletionBlock)completion {
    FTRemoteConfigModel *previousModel;
    @synchronized (self) {
        if (_currentRequest != request) return;
        previousModel = _lastRemoteModel;
    }
    NSError *requestError = nil;
    FTRemoteConfigModel *model = nil;
    NSDictionary *content = nil;
    NSTimeInterval fetchTime = NSDate.date.timeIntervalSince1970;
    if (error) {
        requestError = [FTRemoteConfigError errorWithNetworkFailed:error];
        FTInnerLogError(@"[remote-config] Network request failed (code: %ld)", (long)error.code);
    } else if (httpResponse.statusCode != 200) {
        NSString *desc = [NSString stringWithFormat:@"Invalid HTTP status code: %ld (expected 200)", 
                         (long)httpResponse.statusCode];
        requestError = [FTRemoteConfigError errorWithCode:FTRemoteConfigErrorCodeNetworkFailed
                                         customDescription:desc];
        FTInnerLogError(@"[remote-config] Invalid status code: %ld", (long)httpResponse.statusCode);
    } else if (!data || data.length == 0) {
        requestError = [FTRemoteConfigError errorWithParseFailed:@"Empty response data from remote config server"];
        FTInnerLogError(@"[remote-config] Empty response data");
    } else {
        model = [self handleRemoteConfigData:data previousModel:previousModel];
        content = model.context;
        model = [model modelByNormalizingSamplingWithPreviousModel:previousModel includeRawContext:YES];
    }

    @try {
        if (completion) {
            @synchronized (self) {
                if (_currentRequest != request) return;
            }
            FTRemoteConfigModel *override = completion(!requestError, requestError, [model copy], [content copy]);
            if (override && !requestError) model = [override copy];
        }
        if (requestError) return;
        model = [model modelByNormalizingSamplingWithPreviousModel:previousModel includeRawContext:NO];
        id<FTRemoteConfigurationProtocol> delegate;
        @synchronized (self) {
            // The completion may have stopped the SDK and started another fetch.
            if (_currentRequest != request) return;
            _lastRemoteModel = model;
            delegate = self.delegate;
        }
        if (model) [delegate remoteConfigurationDidChange];

        NSDictionary *cache = [model toDictionary];
        @synchronized (self) {
            if (_currentRequest != request) return;
            _lastRequestTimeInterval = fetchTime;
            [self enqueueCacheWithConfig:cache fetchTime:fetchTime];
        }
    } @finally {
        @synchronized (self) {
            if (_currentRequest == request) {
                _currentRequest = nil;
                _task = nil;
            }
        }
    }
}

#pragma mark - Data Processing & Local Storage

- (FTRemoteConfigModel *)handleRemoteConfigData:(NSData *)data previousModel:(FTRemoteConfigModel *)model {
    @try {
        NSString *str = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        NSString *md5 = [str ft_md5HashToLower16Bit];
        if (model && [md5 isEqualToString:model.md5Str]) {
            FTInnerLogDebug(@"[remote-config] remote config no change");
            return model;
        }
        NSDictionary *remoteConfig = [FTJSONUtil dictionaryWithJsonString:[self removePrefixInString:str]];
        model = [[FTRemoteConfigModel alloc]initWithDict:remoteConfig[@"content"] md5:md5];
        
    } @catch (NSException *exception) {
        FTInnerLogError(@"[remote-config] Failed to parse configuration");
    }
    return model;
}

- (NSString *)removePrefixInString:(NSString *)jsonString {
    if (!jsonString || jsonString.length == 0) return jsonString;
    NSString *appId = [FTNetworkInfoManager sharedInstance].appId;
    NSString *pattern = [NSString stringWithFormat:@"\"R\\.%@\\.(.*?)\":", appId];
    NSString *replacedJson = [jsonString stringByReplacingOccurrencesOfString:pattern
                                                                     withString:@"\"$1\":"
                                                                        options:NSRegularExpressionSearch
                                                                          range:NSMakeRange(0, jsonString.length)];
    return replacedJson;
}

- (void)setLastRemoteModel:(FTRemoteConfigModel *)lastRemoteModel{
    @synchronized (self) {
        _lastRemoteModel = lastRemoteModel;
    }
}

-(FTRemoteConfigModel *)lastRemoteModel{
    @synchronized (self) {
        return [_lastRemoteModel copy];
    }
}

- (NSDictionary *)getLastFetchedRemoteConfig{
    @synchronized (self) {
        return _enable ? [self cacheSnapshot][kFTRemoteConfigCacheModelKey] : nil;
    }
}

// Called under the manager lock. During a defaults write the pending snapshot
// also lets a reentrant startup read without touching the preferences store.
- (NSDictionary *)cacheSnapshot {
    if (_pendingCache) return _pendingCache;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *saved = [defaults dictionaryForKey:kFTRemoteConfigCacheKey];
    id savedModel = saved[kFTRemoteConfigCacheModelKey];
    if ([saved[kFTRemoteConfigCacheTimeKey] isKindOfClass:NSNumber.class] &&
        (!savedModel || [savedModel isKindOfClass:NSDictionary.class])) {
        return saved;
    }
    NSMutableDictionary *legacy = [NSMutableDictionary dictionary];
    legacy[kFTRemoteConfigCacheModelKey] = [defaults dictionaryForKey:kFTRemoteConfigLegacyModelKey];
    legacy[kFTRemoteConfigCacheTimeKey] = @([defaults doubleForKey:kFTRemoteConfigLegacyTimeKey]);
    return legacy;
}

// Called under the manager lock. Keep the accepted model and timestamp available
// to a restarted SDK even while a synchronous defaults observer delays the write.
- (void)enqueueCacheWithConfig:(NSDictionary *)config fetchTime:(NSTimeInterval)fetchTime {
    NSMutableDictionary *pending = [NSMutableDictionary dictionaryWithObject:@(fetchTime) forKey:kFTRemoteConfigCacheTimeKey];
    pending[kFTRemoteConfigCacheModelKey] = config;
    NSDictionary *snapshot = [pending copy];
    if (![NSPropertyListSerialization propertyList:snapshot isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
        FTInnerLogError(@"[remote-config] Invalid cache snapshot");
        return;
    }
    _pendingCache = snapshot;
    dispatch_async(_cacheQueue, ^{
        [NSUserDefaults.standardUserDefaults setObject:snapshot forKey:kFTRemoteConfigCacheKey];
        @synchronized (self) {
            if (self->_pendingCache == snapshot) self->_pendingCache = nil;
        }
    });
}

#pragma mark - App Lifecycle Delegate

- (void)applicationDidBecomeActive {
    [self innerUpdateRemoteConfig];
}

#pragma mark - Cleanup

- (void)shutDown {
    NSURLSessionDataTask *task;
    @synchronized (self) {
        _enable = NO;
        _currentRequest = nil;
        task = _task;
        _task = nil;
        _fetchCompletionBlock = nil;
        _delegate = nil;
        _lastRequestTimeInterval = 0;
        _lastRemoteModel = nil;
    }
    [task cancel];
    [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:self];
}
@end
