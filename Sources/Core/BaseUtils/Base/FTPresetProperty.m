//
//  FTPresetProperty.m
//  FTMobileAgent
//
//  Created by hulilei on 2020/10/23.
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

#import "FTBaseInfoHandler.h"
#import "FTSDKCompat.h"
#if FT_HAS_UIKIT
#import <UIKit/UIKit.h>
#endif
#import "FTIDFVProvider.h"
#import "FTPresetProperty.h"
#import <sys/utsname.h>
#import "FTJSONUtil.h"
#import "FTUserInfo.h"
#import "FTConstants.h"
#include <mach-o/dyld.h>
#include <mach-o/nlist.h>
#import "FTInnerLog.h"
#import "FTNetworkConnectivity.h"
#import "NSDictionary+FTCopyProperties.h"
#include <mach-o/arch.h>
#include <sys/sysctl.h>
#include <string.h>
#import "FTThreadDispatchManager.h"
#import "FTAppLifeCycle.h"
#if FT_HOST_MAC
#import <AppKit/AppKit.h>
#import <IOKit/IOKitLib.h>
#endif
#import <pthread.h>
static BOOL FTPresetIsAppExtension(void) {
    return [[[NSBundle mainBundle] bundleURL].pathExtension isEqualToString:@"appex"];
}

@interface MobileDevice : NSObject
@property (nonatomic,copy,readonly) NSString *os;
@property (nonatomic,copy,readonly) NSString *device;
@property (nonatomic,copy,readonly) NSString *model;
@property (nonatomic,copy,readonly) NSString *deviceUUID;
@property (nonatomic,copy,readonly) NSString *osVersion;
@property (nonatomic,copy,readonly) NSString *osVersionMajor;
@property (nonatomic,copy,readonly) NSString *screenSize;
@property (nonatomic,copy,readonly) NSString *cpuArch;
@property (nonatomic,copy,readonly) NSString *appUUID;
@end
@implementation MobileDevice
-(instancetype)init{
    self = [super init];
    if (self) {
        _device = @"APPLE";
#if FT_HAS_UIKIT
        _model = [FTPresetProperty deviceInfo];
        _os = [UIDevice currentDevice].systemName;
        if (!FTPresetIsAppExtension()) {
            _appUUID = [FTPresetProperty getApplicationUUID];
        }
#elif FT_HOST_MAC
        _os = @"macOS";
        NSRect rect = [NSScreen mainScreen].frame;
        _screenSize = [[NSString alloc] initWithFormat:@"%.f*%.f",rect.size.height,rect.size.width];
        _deviceUUID = [FTPresetProperty getDeviceUUID];
        _model = [FTPresetProperty macOSDeviceModel];
#endif
        _cpuArch = [FTPresetProperty cpuArch];
        _osVersion = [FTPresetProperty getOSVersion];
        NSArray *versionComponents = [_osVersion componentsSeparatedByString:@"."];
        if (versionComponents.count > 0) {
            _osVersionMajor = versionComponents.firstObject;
        } else {
            _osVersionMajor = _osVersion;
        }
    }
    return self;
}
#if FT_HAS_UIKIT
- (NSArray<UIWindow *> *)windows{
    __block NSArray<UIWindow *> *windows = nil;
    [FTThreadDispatchManager performBlockDispatchMainSyncSafe:^{
        UIApplication *app = [self sharedApplication];
        NSMutableSet *result = [NSMutableSet set];
        
        NSArray<UIScene *> *scenes = [self getApplicationConnectedScenes:app];
        for (UIScene *scene in scenes) {
            if (scene.activationState == UISceneActivationStateForegroundActive
                && scene.delegate &&
                [scene.delegate respondsToSelector:@selector(window)]) {
                id window = [scene.delegate performSelector:@selector(window)];
                if (window) {
                    [result addObject:window];
                }
            }
        }
        id<UIApplicationDelegate> appDelegate = [self getApplicationDelegate:app];
        if ([appDelegate respondsToSelector:@selector(window)] && appDelegate.window != nil) {
            [result addObject:appDelegate.window];
        }
        windows = [result allObjects];
    }
                                                      timeout:0.1];
    return windows ?: @[];
}
- (NSArray<UIScene *> *)getApplicationConnectedScenes:(UIApplication *)application{
    if (application && [application respondsToSelector:@selector(connectedScenes)]) {
        return [application.connectedScenes allObjects];
    }
    return @[];
}
- (nullable id<UIApplicationDelegate>)getApplicationDelegate:(UIApplication *)application{
    return application.delegate;
}
- (UIApplication *)sharedApplication{
    if (![UIApplication respondsToSelector:@selector(sharedApplication)])
        return nil;
    return [UIApplication performSelector:@selector(sharedApplication)];
}
- (NSString *)screenSize{
    NSArray<UIWindow *> *appWindows = self.windows;
    if ([appWindows count] > 0) {
        __block UIScreen *appScreen;
        [FTThreadDispatchManager performBlockDispatchMainSyncSafe:^{
            appScreen = appWindows.firstObject.screen;
        } timeout:0.1];
        if (appScreen != nil) {
            return [[NSString alloc] initWithFormat:@"%.f*%.f",appScreen.nativeBounds.size.width,appScreen.nativeBounds.size.height];
        }
    }
    return nil;
}
#endif
- (NSString *)deviceIdentifier{
#if FT_HAS_UIDEVICE
    return [FTIDFVProvider identifierForVendor];
#elif FT_HOST_MAC
    return self.deviceUUID;
#else
    return nil;
#endif
}
@end

static NSString *FTPresetStringKey(id key) {
    if ([key isKindOfClass:NSString.class]) {
        return key;
    }
    if ([key respondsToSelector:@selector(description)]) {
        return [key description];
    }
    return nil;
}

static id FTPresetApplyModifier(FTDataModifier modifier, NSString *key, id value, Class expectedClass) {
    if (!value || key.length == 0) {
        return nil;
    }
    if (!modifier) {
        return value;
    }
    id modifiedValue = nil;
#if defined(DEBUG) && DEBUG
    modifiedValue = modifier(key, value);
#else
    @try {
        modifiedValue = modifier(key, value);
    } @catch (NSException *exception) {
        FTInnerLogWarning(@"dataModifier exception for key: %@, exception: %@", key, exception);
        return value;
    }
#endif
    if (!modifiedValue) {
        return value;
    }
    if (expectedClass && ![modifiedValue isKindOfClass:expectedClass]) {
        FTInnerLogWarning(@"dataModifier returned invalid value type for key: %@, value: %@, type: %@", key, modifiedValue, [modifiedValue class]);
        return value;
    }
    return modifiedValue;
}

static id FTPresetModifiedValue(FTDataModifier modifier, NSString *key, id value, Class expectedClass) {
    if (!value || value == (id)kCFNull || [value isKindOfClass:NSNull.class] || key.length == 0) {
        return nil;
    }
    if (expectedClass == NSDictionary.class && [value isKindOfClass:NSDictionary.class] && [(NSDictionary *)value count] == 0) {
        return nil;
    }
    id modifiedValue = FTPresetApplyModifier(modifier, key, value, expectedClass);
    if (expectedClass == NSDictionary.class && [modifiedValue isKindOfClass:NSDictionary.class] && [(NSDictionary *)modifiedValue count] == 0) {
        return nil;
    }
    return modifiedValue;
}

static NSDictionary *FTPresetApplyModifierToDictionary(NSDictionary *dictionary, FTDataModifier modifier) {
    NSDictionary *normalizedDictionary = [NSObject ft_normalizedDictionaryWithObject:dictionary];
    if (!modifier || normalizedDictionary.count == 0) {
        return normalizedDictionary;
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithCapacity:normalizedDictionary.count];
    [normalizedDictionary enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        NSString *stringKey = FTPresetStringKey(key);
        if (stringKey.length == 0 || !obj) {
            return;
        }
        id value = FTPresetApplyModifier(modifier, stringKey, obj, nil);
        if (value) {
            result[stringKey] = value;
        }
    }];
    return [result copy];
}

static NSDictionary *FTPresetOptionalDictionary(id object) {
    if (![object isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    NSDictionary *dictionary = [(NSDictionary *)object copy];
    return dictionary.count > 0 ? dictionary : nil;
}

static NSDictionary *FTPresetMergeTags(NSDictionary *baseTags, NSDictionary *moduleTags) {
    NSMutableDictionary *mergedTags = [NSMutableDictionary dictionaryWithDictionary:baseTags ?: @{}];
    [mergedTags addEntriesFromDictionary:moduleTags ?: @{}];
    return [mergedTags copy];
}

static Class FTPresetExpectedValueClass(id value) {
    if ([value isKindOfClass:NSString.class]) return NSString.class;
    if ([value isKindOfClass:NSNumber.class]) return NSNumber.class;
    if ([value isKindOfClass:NSDictionary.class]) return NSDictionary.class;
    if ([value isKindOfClass:NSArray.class]) return NSArray.class;
    if ([value isKindOfClass:NSSet.class]) return NSSet.class;
    return Nil;
}

@interface FTPresetPropertyModel : NSObject
@property (nonatomic, copy) NSSet<NSString *> *customKeys;
@property (nonatomic, copy) NSSet<NSString *> *userExtraKeys;
- (void)ft_appendPropertiesToTags:(NSMutableDictionary *)tags customKeys:(NSMutableSet *)customKeys;
- (void)updateCustomKeys;
+ (NSDictionary<NSString *, NSString *> *)ft_codingKeys;
+ (NSSet<NSString *> *)ft_flattenPropertyNames;
+ (NSSet<NSString *> *)ft_ignoredPropertyNames;
- (void)ft_applyModifier:(FTDataModifier)modifier;
- (NSDictionary *)ft_tags;
@end

@implementation FTPresetPropertyModel
+ (NSDictionary<NSString *, NSString *> *)ft_codingKeys {
    static NSDictionary *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @{};
    });
    return keys;
}
+ (NSSet<NSString *> *)ft_flattenPropertyNames {
    static NSSet *names = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet set];
    });
    return names;
}
+ (NSSet<NSString *> *)ft_ignoredPropertyNames {
    static NSSet *names = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet set];
    });
    return names;
}
- (id)ft_modifiedValue:(id)value key:(NSString *)key expectedClass:(Class)expectedClass modifier:(FTDataModifier)modifier {
    return FTPresetModifiedValue(modifier, key, value, expectedClass);
}
- (void)ft_applyModifier:(FTDataModifier)modifier {
    if (!modifier) {
        return;
    }
    for (NSString *propertyName in [[self class] ft_flattenPropertyNames]) {
        @try {
            id value = [self valueForKey:propertyName];
            [self setValue:FTPresetApplyModifierToDictionary(value, modifier) forKey:propertyName];
        } @catch (NSException *exception) {
            FTInnerLogWarning(@"preset property modifier failed: %@, %@", propertyName, exception);
            continue;
        }
    }
    [[[self class] ft_codingKeys] enumerateKeysAndObjectsUsingBlock:^(NSString *propertyName, NSString *key, BOOL *stop) {
        @try {
            id value = [self valueForKey:propertyName];
            id modifiedValue = [self ft_modifiedValue:value key:key expectedClass:FTPresetExpectedValueClass(value) modifier:modifier];
            [self setValue:modifiedValue forKey:propertyName];
        } @catch (NSException *exception) {
            FTInnerLogWarning(@"preset property modifier failed: %@, %@", propertyName, exception);
        }
    }];
}
- (void)updateCustomKeys {
    NSMutableSet *keys = [NSMutableSet set];
    for (NSString *name in [[self class] ft_flattenPropertyNames]) {
        NSDictionary *values = [NSObject ft_normalizedDictionaryWithObject:[self valueForKey:name]];
        NSSet *sourceKeys = [name isEqualToString:@"userInfo"] ? self.userExtraKeys : [NSSet setWithArray:values.allKeys];
        for (NSString *key in sourceKeys) if (values[key]) [keys addObject:key];
    }
    // Source candidates survive temporary system masks. Snapshot assembly applies
    // the current precedence and identity in the same pass as the field values.
    self.customKeys = [keys copy];
}
- (void)ft_appendPropertiesToTags:(NSMutableDictionary *)tags customKeys:(NSMutableSet *)keys {
    for (NSString *name in [[self class] ft_flattenPropertyNames]) {
        NSDictionary *values = [NSObject ft_normalizedDictionaryWithObject:[self valueForKey:name]];
        NSSet *sourceKeys = [name isEqualToString:@"userInfo"] ? self.userExtraKeys : self.customKeys;
        FTRUMMergeProperties(tags, keys, values, sourceKeys);
    }
    [[[self class] ft_codingKeys] enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *key, BOOL *stop) {
        id value = [self valueForKey:name];
        if (value && ![value isKindOfClass:NSNull.class]) FTRUMSetSystemProperty(tags, keys, key, value);
    }];
}
- (NSDictionary *)ft_tags {
    NSMutableDictionary *tags = [NSMutableDictionary dictionary];
    for (NSString *propertyName in [[self class] ft_flattenPropertyNames]) {
        @try {
            [tags addEntriesFromDictionary:[NSObject ft_normalizedDictionaryWithObject:[self valueForKey:propertyName]]];
        } @catch (NSException *exception) {
            FTInnerLogWarning(@"preset property read failed: %@, %@", propertyName, exception);
            continue;
        }
    }
    [[[self class] ft_codingKeys] enumerateKeysAndObjectsUsingBlock:^(NSString *propertyName, NSString *key, BOOL *stop) {
        @try {
            id value = [self valueForKey:propertyName];
            if (key.length > 0 && value && value != (id)kCFNull && ![value isKindOfClass:NSNull.class]) {
                tags[key] = value;
            }
        } @catch (NSException *exception) {
            FTInnerLogWarning(@"preset property read failed: %@, %@", propertyName, exception);
        }
    }];
    return [tags copy];
}
@end

@interface FTBasePropertyModel : FTPresetPropertyModel
@property (nonatomic, copy) NSString *applicationUUID;
@property (nonatomic, copy) NSString *deviceUUID;
@property (nonatomic, copy) NSString *service;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *env;
@property (nonatomic, strong) NSDictionary *sdkPkgInfo;
@property (nonatomic, copy) NSString *sdkVersion;
@property (nonatomic, copy) NSString *sdkName;

@property (nonatomic, strong) NSDictionary *globalContext;
@property (nonatomic, strong) NSDictionary *dynamicGlobalContext;

- (void)appendGlobalContext:(NSDictionary *)context;
@end
@implementation FTBasePropertyModel
+ (NSDictionary<NSString *, NSString *> *)ft_codingKeys {
    static NSDictionary *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @{
            @"applicationUUID": FT_APPLICATION_UUID,
            @"deviceUUID": FT_COMMON_PROPERTY_DEVICE_UUID,
            @"service": FT_KEY_SERVICE,
            @"version": FT_VERSION,
            @"env": FT_ENV,
            @"sdkPkgInfo": FT_SDK_PKG_INFO,
            @"sdkVersion": FT_SDK_VERSION,
            @"sdkName": FT_SDK_NAME,
        };
    });
    return keys;
}
+ (NSSet<NSString *> *)ft_flattenPropertyNames {
    static NSSet *names = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet setWithArray:@[@"globalContext", @"dynamicGlobalContext"]];
    });
    return names;
}
- (void)appendGlobalContext:(NSDictionary *)context {
    if (context.count == 0) {
        return;
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:self.dynamicGlobalContext ?: @{}];
    [result addEntriesFromDictionary:context];
    self.dynamicGlobalContext = [result copy];
    [self updateCustomKeys];
}
@end

@interface FTRUMPropertyModel : FTPresetPropertyModel
@property (nonatomic, copy) NSString *device;
@property (nonatomic, copy) NSString *deviceModel;
@property (nonatomic, copy) NSString *os;
@property (nonatomic, copy) NSString *osVersion;
@property (nonatomic, copy) NSString *osVersionMajor;
@property (nonatomic, copy) NSString *cpuArch;
@property (nonatomic, copy) NSString *appId;
@property (nonatomic, strong) NSDictionary *rumGlobalContext;
@property (nonatomic, strong) NSDictionary *dynamicRUMGlobalContext;
@property (nonatomic, strong) NSDictionary *userInfo;
@property (nonatomic, copy) NSString *screenSize;
@property (nonatomic, copy) NSString *networkType;
- (void)appendRUMGlobalContext:(NSDictionary *)context;
- (void)updateUserInfo:(NSDictionary *)userInfo customKeys:(NSSet *)customKeys;
- (void)updateScreenSize:(NSString *)screenSize;
- (void)updateNetworkType:(NSString *)networkType;
@end
@implementation FTRUMPropertyModel
+ (NSDictionary<NSString *, NSString *> *)ft_codingKeys {
    static NSDictionary *keys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = @{
            @"device": FT_COMMON_PROPERTY_DEVICE,
            @"deviceModel": FT_COMMON_PROPERTY_DEVICE_MODEL,
            @"os": FT_COMMON_PROPERTY_OS,
            @"osVersion": FT_COMMON_PROPERTY_OS_VERSION,
            @"osVersionMajor": FT_COMMON_PROPERTY_OS_VERSION_MAJOR,
            @"cpuArch": FT_CPU_ARCH,
            @"appId": FT_APP_ID,
            @"screenSize": FT_SCREEN_SIZE,
            @"networkType": FT_NETWORK_TYPE,
        };
    });
    return keys;
}
+ (NSSet<NSString *> *)ft_flattenPropertyNames {
    static NSSet *names = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet setWithArray:@[@"rumGlobalContext", @"dynamicRUMGlobalContext", @"userInfo"]];
    });
    return names;
}
- (void)appendRUMGlobalContext:(NSDictionary *)context {
    if (context.count == 0) {
        return;
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:self.dynamicRUMGlobalContext ?: @{}];
    [result addEntriesFromDictionary:context];
    self.dynamicRUMGlobalContext = [result copy];
    [self updateCustomKeys];
}
- (void)updateUserInfo:(NSDictionary *)userInfo customKeys:(NSSet *)customKeys {
    self.userInfo = [NSObject ft_normalizedDictionaryWithObject:userInfo];
    self.userExtraKeys = [customKeys copy];
    [self updateCustomKeys];
}
- (void)updateScreenSize:(NSString *)screenSize {
    self.screenSize = screenSize;
}
- (void)updateNetworkType:(NSString *)networkType {
    self.networkType = networkType;
}
@end

@interface FTLogPropertyModel : FTPresetPropertyModel
@property (nonatomic, strong) NSDictionary *logGlobalContext;
@property (nonatomic, strong) NSDictionary *dynamicLogGlobalContext;
- (void)appendLogGlobalContext:(NSDictionary *)context;
@end
@implementation FTLogPropertyModel
+ (NSSet<NSString *> *)ft_flattenPropertyNames {
    static NSSet *names = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        names = [NSSet setWithArray:@[@"logGlobalContext", @"dynamicLogGlobalContext"]];
    });
    return names;
}
- (void)appendLogGlobalContext:(NSDictionary *)context {
    if (context.count == 0) {
        return;
    }
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:self.dynamicLogGlobalContext ?: @{}];
    [result addEntriesFromDictionary:context];
    self.dynamicLogGlobalContext = [result copy];
}
@end

@interface FTPresetProperty ()<FTNetworkChangeObserver, FTAppLifeCycleDelegate>
+ (NSString *)modelIdentifier;
+ (NSString *)unameMachineIdentifier;
@property (nonatomic, copy) FTDataModifier dataModifier;
@property (nonatomic, copy) FTLineDataModifier lineDataModifier;
@property (nonatomic, strong, readwrite) NSDictionary *sessionReplayTags;
@property (nonatomic, strong) FTBasePropertyModel *basePropertyModel;
@property (nonatomic, strong) FTRUMPropertyModel *rumPropertyModel;
@property (nonatomic, strong) FTLogPropertyModel *logPropertyModel;

/// device basic info
@property (nonatomic, strong) MobileDevice *mobileDevice;
@property (nonatomic, strong) FTUserInfo *userInfo;
@property (nonatomic, strong) FTRUMPropertySnapshot *cachedRUMPropertySnapshot;
@property (nonatomic, assign) NSUInteger userRevision;
@property (nonatomic, assign) NSUInteger publishedUserRevision;
@end
@implementation FTPresetProperty{
    pthread_rwlock_t _rwLock;
}
@synthesize dataModifier = _dataModifier;
@synthesize lineDataModifier = _lineDataModifier;
@synthesize sessionReplayTags = _sessionReplayTags;

+ (instancetype)sharedInstance{
    static dispatch_once_t onceToken;
    static FTPresetProperty *sharedInstance = nil;
    dispatch_once(&onceToken, ^{
        sharedInstance = [[FTPresetProperty alloc]init];
    });
    return sharedInstance;
}
-(instancetype)init{
    self = [super init];
    if (self){
        _mobileDevice = [[MobileDevice alloc]init];
        _userInfo = [FTUserInfo new];
        [[FTNetworkConnectivity sharedInstance] start];
        pthread_rwlock_init(&_rwLock, NULL);
    }
    return self;
}
// sdkConfig
- (void)startWithVersion:(NSString *)version
              sdkVersion:(NSString *)sdkVersion
                     env:(NSString *)env
                 service:(NSString *)service
           globalContext:(NSDictionary *)globalContext
                  pkgInfo:(NSDictionary *)pkgInfo{
    FTDataModifier modifier = self.dataModifier;
    FTBasePropertyModel *baseModel = [FTBasePropertyModel new];
    baseModel.applicationUUID = self.mobileDevice.appUUID;
    baseModel.deviceUUID = [self.mobileDevice deviceIdentifier];
    baseModel.service = service;
    baseModel.version = version;
    baseModel.env = env;
    baseModel.sdkPkgInfo = FTPresetOptionalDictionary(pkgInfo);
    baseModel.sdkVersion = sdkVersion;
    baseModel.sdkName = FT_SDK_NAME_VALUE;
    baseModel.globalContext = FTPresetOptionalDictionary(globalContext);
    [baseModel ft_applyModifier:modifier];
    [baseModel updateCustomKeys];

    NSMutableDictionary *srDict = [NSMutableDictionary dictionary];
    [srDict setValue:service forKey:FT_KEY_SERVICE];
    [srDict setValue:version forKey:FT_VERSION];
    [srDict setValue:env forKey:FT_ENV];
    [srDict setValue:sdkVersion forKey:FT_SDK_VERSION];
    [srDict setValue:FT_SDK_NAME_VALUE forKey:FT_SDK_NAME];
#if FT_HOST_IOS
    [srDict setValue:@"ios" forKey:FT_KEY_SOURCE];
#elif FT_HOST_MAC
    [srDict setValue:@"macos" forKey:FT_KEY_SOURCE];
#endif
    [self safeWrite:^{
        self->_basePropertyModel = baseModel;
        self->_cachedRUMPropertySnapshot = nil;
        self->_sessionReplayTags = [srDict copy];
    }];
    [[FTNetworkConnectivity sharedInstance] addNetworkObserver:self];
}
// rumTags
- (void)setRUMAppID:(NSString *)appID
         sampleRate:(float)sampleRate
 sessionOnErrorSampleRate:(float)sessionOnErrorSampleRate
   rumGlobalContext:(NSDictionary *)rumGlobalContext {
    pthread_rwlock_rdlock(&_rwLock);
    FTBasePropertyModel *installation = _basePropertyModel;
    FTDataModifier modifier = _dataModifier;
    pthread_rwlock_unlock(&_rwLock);
    [self removeRUMScreenSizeActiveRetryIfNeeded];
    BOOL isAppExtension = FTPresetIsAppExtension();
    FTRUMPropertyModel *rumModel = [FTRUMPropertyModel new];
    rumModel.device = self.mobileDevice.device;
    rumModel.deviceModel = self.mobileDevice.model;
    rumModel.os = self.mobileDevice.os;
    rumModel.osVersion = self.mobileDevice.osVersion;
    rumModel.osVersionMajor = self.mobileDevice.osVersionMajor;
    rumModel.cpuArch = self.mobileDevice.cpuArch;
    rumModel.appId = appID;
    rumModel.networkType = [FTNetworkConnectivity sharedInstance].networkType;
    if (!isAppExtension) {
        rumModel.screenSize = [self.mobileDevice screenSize];
    }
    rumModel.rumGlobalContext = FTPresetOptionalDictionary(rumGlobalContext);

    BOOL needsScreenSizeRetry = !isAppExtension && rumModel.screenSize.length == 0;
    [rumModel ft_applyModifier:modifier];
    // A user callback may bind/unbind while the new RUM model is being prepared.
    // Retry outside the lock, then publish only the matching user revision.
    __block BOOL installed = NO;
    while (!installed) {
        pthread_rwlock_rdlock(&_rwLock);
        // Retry user changes only within the base installation that started RUM.
        if (installation != _basePropertyModel) {
            pthread_rwlock_unlock(&_rwLock);
            return;
        }
        NSDictionary *userInfo = [self->_userInfo userInfoDict];
        NSSet *extraKeys = [NSSet setWithArray:self->_userInfo.extra.allKeys ?: @[]];
        NSUInteger revision = self->_userRevision;
        pthread_rwlock_unlock(&_rwLock);
        NSDictionary *effectiveUser = FTPresetApplyModifierToDictionary(userInfo, modifier);
        [rumModel updateUserInfo:effectiveUser customKeys:extraKeys];
        [self safeWrite:^{
            if (installation == self->_basePropertyModel && revision == self->_userRevision) {
                self->_publishedUserRevision = revision;
                self->_rumPropertyModel = rumModel;
                self->_cachedRUMPropertySnapshot = nil;
                installed = YES;
            }
        }];
    }
    if (needsScreenSizeRetry) {
        [self registerRUMScreenSizeActiveRetryIfNeeded];
    }
}
- (void)connectivityChanged:(BOOL)connected typeDescription:(NSString *)typeDescription{
    FTDataModifier modifier = self.dataModifier;
    NSString *modifiedNetworkType = FTPresetModifiedValue(modifier, FT_NETWORK_TYPE, typeDescription, NSString.class);
    [self safeWrite:^{
        [self->_rumPropertyModel updateNetworkType:modifiedNetworkType];
        self->_cachedRUMPropertySnapshot = nil;
    }];
}
- (void)setLogGlobalContext:(NSDictionary *)logGlobalContext {
    [self logGlobalContextUpdate:logGlobalContext]();
}
- (dispatch_block_t)logGlobalContextUpdate:(NSDictionary *)logGlobalContext {
    pthread_rwlock_rdlock(&_rwLock);
    FTBasePropertyModel *installation = _basePropertyModel;
    FTDataModifier modifier = _dataModifier;
    pthread_rwlock_unlock(&_rwLock);
    return ^{
        FTLogPropertyModel *logModel = [FTLogPropertyModel new];
        logModel.logGlobalContext = FTPresetOptionalDictionary(logGlobalContext);
        if (modifier) {
            [logModel ft_applyModifier:^id(NSString *key, id value) {
                pthread_rwlock_rdlock(&self->_rwLock);
                BOOL current = installation == self->_basePropertyModel;
                pthread_rwlock_unlock(&self->_rwLock);
                return current ? modifier(key, value) : nil;
            }];
        }
        [self safeWrite:^{
            if (installation == self->_basePropertyModel) self->_logPropertyModel = logModel;
        }];
    };
}
#pragma mark ----property setter/getter thread safe ----
-(NSDictionary *)loggerTags{
    __block NSDictionary *tags;
    pthread_rwlock_rdlock(&_rwLock);
    if (self->_logPropertyModel) {
        tags = FTPresetMergeTags([self->_basePropertyModel ft_tags], [self->_logPropertyModel ft_tags]);
    }
    pthread_rwlock_unlock(&_rwLock);
    return tags ?: @{};
}
-(void)setDataModifier:(FTDataModifier)dataModifier{
    pthread_rwlock_wrlock(&_rwLock);
    _dataModifier = [dataModifier copy];
    pthread_rwlock_unlock(&_rwLock);
}
-(FTDataModifier)dataModifier{
    __block FTDataModifier obj;
    pthread_rwlock_rdlock(&_rwLock);
    obj = [self->_dataModifier copy];
    pthread_rwlock_unlock(&_rwLock);
    return obj;
}
-(void)setLineDataModifier:(FTLineDataModifier)lineDataModifier{
    pthread_rwlock_wrlock(&_rwLock);
    _lineDataModifier = [lineDataModifier copy];
    pthread_rwlock_unlock(&_rwLock);
}
-(FTLineDataModifier)lineDataModifier{
    __block FTLineDataModifier obj;
    pthread_rwlock_rdlock(&_rwLock);
    obj = [self->_lineDataModifier copy];
    pthread_rwlock_unlock(&_rwLock);
    return obj;
}
-(NSDictionary *)sessionReplayTags{
    __block NSDictionary *tags;
    pthread_rwlock_rdlock(&_rwLock);
    tags = [self->_sessionReplayTags copy];
    pthread_rwlock_unlock(&_rwLock);
    return tags;
}
-(void)setSessionReplayTags:(NSDictionary *)sessionReplayTags{
    NSDictionary *tags = [sessionReplayTags copy];
    [self safeWrite:^{
        self->_sessionReplayTags = tags;
    }];
}
#pragma mark -- screen size retry --
- (void)registerRUMScreenSizeActiveRetryIfNeeded{
#if FT_HAS_UIKIT
    if (FTPresetIsAppExtension()) {
        return;
    }
    [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:self];
#endif
}
- (void)removeRUMScreenSizeActiveRetryIfNeeded{
#if FT_HAS_UIKIT
    [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:self];
#endif
}
- (void)applicationDidBecomeActive{
    NSString *screenSize = [self.mobileDevice screenSize];
    if (screenSize) {
        FTDataModifier dataModifier = [self.dataModifier copy];
        NSString *modifiedScreenSize = FTPresetModifiedValue(dataModifier, FT_SCREEN_SIZE, screenSize, NSString.class);
        [self safeWrite:^{
            [self->_rumPropertyModel updateScreenSize:modifiedScreenSize];
            self->_cachedRUMPropertySnapshot = nil;
        }];
    }
    [self removeRUMScreenSizeActiveRetryIfNeeded];
}
- (FTRUMPropertySnapshot *)rumPropertySnapshot {
    pthread_rwlock_rdlock(&_rwLock);
    FTRUMPropertySnapshot *snapshot = self->_cachedRUMPropertySnapshot;
    pthread_rwlock_unlock(&_rwLock);
    if (snapshot) return snapshot;
    pthread_rwlock_wrlock(&_rwLock);
    @try {
        snapshot = self->_cachedRUMPropertySnapshot;
        if (!snapshot) {
            NSMutableDictionary *tags = [NSMutableDictionary dictionary];
            NSMutableSet *keys = [NSMutableSet set];
            [self->_basePropertyModel ft_appendPropertiesToTags:tags customKeys:keys];
            [self->_rumPropertyModel ft_appendPropertiesToTags:tags customKeys:keys];
            snapshot = [[FTRUMPropertySnapshot alloc] initWithTags:tags customKeys:keys];
            self->_cachedRUMPropertySnapshot = snapshot;
        }
    } @finally {
        pthread_rwlock_unlock(&_rwLock);
    }
    return snapshot;
}
- (NSDictionary *)metricTagsIncludingDevice:(BOOL)device user:(BOOL)includeUser {
    NSMutableDictionary *tags = [NSMutableDictionary dictionary];
    pthread_rwlock_rdlock(&_rwLock);
    @try {
        FTBasePropertyModel *base = _basePropertyModel;
        FTRUMPropertyModel *rum = _rumPropertyModel;
        if (rum.appId.length) {
            tags[FT_APP_ID] = rum.appId;
            if (base.version.length) tags[FT_VERSION] = base.version;
            if (base.env.length) tags[FT_ENV] = base.env;
            if (base.service.length) tags[FT_KEY_SERVICE] = base.service;
            if (rum.os.length) tags[FT_COMMON_PROPERTY_OS] = rum.os;
            if (rum.osVersion.length) tags[FT_COMMON_PROPERTY_OS_VERSION] = rum.osVersion;
            if (device && base.deviceUUID.length) tags[FT_COMMON_PROPERTY_DEVICE_UUID] = base.deviceUUID;
            NSString *user = includeUser ? rum.userInfo[FT_USER_ID] : nil;
            if (includeUser && _publishedUserRevision == _userRevision && _userInfo.isSignIn && ![rum.userExtraKeys containsObject:FT_USER_ID] &&
                [user isKindOfClass:NSString.class] && user.length) tags[FT_USER_ID] = [user copy];
        }
    } @finally {
        pthread_rwlock_unlock(&_rwLock);
    }
    return [tags copy];
}

-(NSDictionary *)rumTags{
    return [[self rumPropertySnapshot] legacyTags];
}
- (void)safeWrite:(void (^)(void))block{
    if (!block) return;
    pthread_rwlock_wrlock(&_rwLock);
    @try {
        block();
    } @finally {
        pthread_rwlock_unlock(&_rwLock);
    }
}
#pragma mark ---- api ----
-(void)setDataModifier:(FTDataModifier )dataModifier lineDataModifier:(FTLineDataModifier)lineDataModifier{
    FTDataModifier copyDataModifier = [dataModifier copy];
    FTLineDataModifier copyLineDataModifier = [lineDataModifier copy];
    [self safeWrite:^{
        self->_dataModifier = copyDataModifier;
        self->_lineDataModifier = copyLineDataModifier;
    }];
}
-(void)updateUser:(NSString *)Id name:(NSString *)name email:(NSString *)email extra:(NSDictionary *)extra {
    [self updateUserState:^{ return [self->_userInfo updateUser:Id name:name email:email extra:extra]; }];
}
-(void)clearUser {
    [self updateUserState:^{ return [self->_userInfo clearUser]; }];
}
- (void)updateUserState:(NSDictionary *(^)(void))update {
    __block FTDataModifier modifier;
    __block NSDictionary *userInfo;
    __block NSSet *extraKeys;
    __block NSUInteger revision;
    [self safeWrite:^{
        modifier = self->_dataModifier;
        userInfo = update();
        extraKeys = [NSSet setWithArray:self->_userInfo.extra.allKeys ?: @[]];
        revision = ++self->_userRevision;
    }];
    NSDictionary *effectiveUser = FTPresetApplyModifierToDictionary(userInfo, modifier);
    [self safeWrite:^{
        if (revision != self->_userRevision) return;
        self->_publishedUserRevision = revision;
        [self->_rumPropertyModel updateUserInfo:effectiveUser customKeys:extraKeys];
        self->_cachedRUMPropertySnapshot = nil;
    }];
}
- (NSDictionary *)loggerDynamicTags{
    return [self loggerTags] ?: @{};
}
-(void)setSessionReplaySource:(NSString *)sessionReplaySource{
    [self safeWrite:^{
        NSMutableDictionary *srDict = [self->_sessionReplayTags mutableCopy] ?: [NSMutableDictionary dictionary];
        [srDict setValue:sessionReplaySource forKey:FT_KEY_SOURCE];
        self->_sessionReplayTags = [srDict copy];
    }];
}
- (NSDictionary *)rumDynamicTags{
    return [self rumTags] ?: @{};
}
- (void)appendGlobalContext:(NSDictionary *)context{
    FTDataModifier modifier = self.dataModifier;
    NSDictionary *modifiedContext = FTPresetApplyModifierToDictionary(context, modifier);
    [self safeWrite:^{
        [self->_basePropertyModel appendGlobalContext:modifiedContext];
        self->_cachedRUMPropertySnapshot = nil;
    }];
}
- (void)appendRUMGlobalContext:(NSDictionary *)context{
    FTDataModifier modifier = self.dataModifier;
    NSDictionary *modifiedContext = FTPresetApplyModifierToDictionary(context, modifier);
    [self safeWrite:^{
        [self->_rumPropertyModel appendRUMGlobalContext:modifiedContext];
        self->_cachedRUMPropertySnapshot = nil;
    }];
}
- (void)appendLogGlobalContext:(NSDictionary *)context{
    FTDataModifier modifier = self.dataModifier;
    NSDictionary *modifiedContext = FTPresetApplyModifierToDictionary(context, modifier);
    [self safeWrite:^{
        [self->_logPropertyModel appendLogGlobalContext:modifiedContext];
    }];
}
- (void)getDataModifier:(FTDataModifier *)data lineDataModifier:(FTLineDataModifier *)line {
    pthread_rwlock_rdlock(&_rwLock);
    *data = _dataModifier;
    *line = _lineDataModifier;
    pthread_rwlock_unlock(&_rwLock);
}
+ (NSDictionary *)applyModifier:(FTDataModifier)modifier toDictionary:(NSDictionary *)dict {
    return FTPresetApplyModifierToDictionary(dict, modifier);
}
- (NSDictionary *)applyModifier:(NSDictionary *)dict {
    return FTPresetApplyModifierToDictionary(dict, self.dataModifier);
}
- (NSArray<NSDictionary *> *)applyLineModifier:(NSString *)measurement
                                         tags:(NSDictionary *)tags
                                       fields:(NSDictionary *)fields {
    return [FTPresetProperty applyLineModifier:self.lineDataModifier measurement:measurement tags:tags fields:fields];
}
+ (NSArray<NSDictionary *> *)applyLineModifier:(FTLineDataModifier)tempLineModifier
                                   measurement:(NSString *)measurement
                                          tags:(NSDictionary *)tags
                                        fields:(NSDictionary *)fields {
    if (!tempLineModifier) {
        return nil;
    }

    FTLinePropertyBag *lineBag = [[FTLinePropertyBag alloc] initWithTags:tags fields:fields];
    // Execute Block and validate return value
    NSDictionary *changedValues = nil;
#if defined(DEBUG) && DEBUG
    changedValues = tempLineModifier(measurement, lineBag.mergedDictionary);
#else
    @try {
        changedValues = tempLineModifier(measurement, lineBag.mergedDictionary);
    } @catch (NSException *exception) {
        FTInnerLogWarning(@"lineDataModifier exception for measurement: %@, exception: %@", measurement, exception);
        return nil;
    }
#endif
    FTLinePropertyBag *changedBag = [lineBag bagByApplyingChangedValues:changedValues];
    return @[ changedBag.tags, changedBag.fields ];
}
+ (NSString *)getApplicationUUID{
    // Get image index
    const uint32_t imageCount = _dyld_image_count();
    uint32_t mainImg = 0;
    NSBundle *mainBundle = [NSBundle mainBundle];
    NSDictionary *infoDict = [mainBundle infoDictionary];
    NSString *bundlePath = [mainBundle bundlePath];
    NSString *executableName = infoDict[@"CFBundleExecutable"];
    for(uint32_t iImg = 0; iImg < imageCount; iImg++) {
        const char* name = _dyld_get_image_name(iImg);
        NSString *imagePath = [NSString stringWithUTF8String:name];
        if ([imagePath containsString:bundlePath]&&[[imagePath lastPathComponent] isEqualToString:executableName]){
            mainImg = iImg;
            // Get header based on index
            const struct mach_header* header = _dyld_get_image_header(mainImg);
            uintptr_t cmdPtr = firstCmdAfterHeader(header);
            if(cmdPtr == 0) {
                return @"NULL";
            }
            uint8_t* uuid = NULL;
            for(uint32_t iCmd = 0; iCmd < header->ncmds; iCmd++){
                struct load_command* loadCmd = (struct load_command*)cmdPtr;
                if (loadCmd->cmd == LC_UUID) {
                    struct uuid_command* uuidCmd = (struct uuid_command*)cmdPtr;
                    uuid = uuidCmd->uuid;
                    break;
                }
                cmdPtr += loadCmd->cmdsize;
            }
            if(uuid != NULL){
                CFUUIDRef uuidRef = CFUUIDCreateFromUUIDBytes(NULL, *((CFUUIDBytes*)uuid));
                NSString* str = (__bridge_transfer NSString*)CFUUIDCreateString(NULL, uuidRef);
                CFRelease(uuidRef);
                return str == NULL ? @"NULL" : str;
            }
        }
    }
    return @"NULL";
}
//// Get Load Command
static uintptr_t firstCmdAfterHeader(const struct mach_header* const header) {
    switch(header->magic)
    {
        case MH_MAGIC:
        case MH_CIGAM:
            return (uintptr_t)(header + 1);
        case MH_MAGIC_64:
        case MH_CIGAM_64:
            return (uintptr_t)(((struct mach_header_64*)header) + 1);
        default:
            // Header is corrupt
            return 0;
    }
}
+ (NSString *)cpuArch{
    int32_t cpuType = 0;
    size_t size = sizeof(cpuType);
    
    int res = sysctlbyname("hw.cputype", &cpuType, &size, NULL, 0);
    if(res != 0){
        cpuType = 0;
    }
    int32_t cpuSubType = 0;
    size_t subSize = sizeof(cpuSubType);
    res = sysctlbyname("hw.cpusubtype", &cpuSubType, &subSize, NULL, 0);
    if(res != 0){
        cpuSubType = 0;
    }
    return [FTPresetProperty CPUArchForMajor:cpuType minor:cpuSubType];
}
+ (NSString*)CPUArchForMajor:(cpu_type_t)majorCode minor:(cpu_subtype_t)minorCode{
#ifdef __APPLE__
    // In Apple platforms we can use this function to get the name of a particular architecture
    const NXArchInfo* info = NXGetArchInfoFromCpuType(majorCode, minorCode);
    if (info && info->name) {
        return [[NSString alloc] initWithUTF8String: info->name];
    }
#endif

    switch(majorCode)
    {
        case CPU_TYPE_ARM:
        {
            switch (minorCode)
            {
                case CPU_SUBTYPE_ARM_V6:
                    return @"armv6";
                case CPU_SUBTYPE_ARM_V7:
                    return @"armv7";
                case CPU_SUBTYPE_ARM_V7F:
                    return @"armv7f";
                case CPU_SUBTYPE_ARM_V7K:
                    return @"armv7k";
#ifdef CPU_SUBTYPE_ARM_V7S
                case CPU_SUBTYPE_ARM_V7S:
                    return @"armv7s";
#endif
            }
            return @"arm";
        }
        case CPU_TYPE_ARM64:
        {
            switch (minorCode)
            {
                case CPU_SUBTYPE_ARM64E:
                    return @"arm64e";
            }
            return @"arm64";
        }
        case CPU_TYPE_X86:
            return @"i386";
        case CPU_TYPE_X86_64:
            return @"x86_64";
    }
    return [NSString stringWithFormat:@"unknown(%d,%d)", majorCode, minorCode];
}
+ (BOOL)isiOSAppOnMac {
#if TARGET_OS_IOS
    if (@available(iOS 14.0, *)) {
        return [NSProcessInfo processInfo].isiOSAppOnMac;
    }
#endif
    return NO;
}
+ (NSString *)modelIdentifier {
    size_t length = 0;
    if (sysctlbyname("hw.model", NULL, &length, NULL, 0) != 0 || length == 0) {
        return @"Unknown Mac";
    }
    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (sysctlbyname("hw.model", data.mutableBytes, &length, NULL, 0) != 0 || length == 0) {
        return @"Unknown Mac";
    }
    // Decode only the returned bytes; do not rely on a terminating NUL.
    const char *bytes = data.bytes;
    size_t modelLength = strnlen(bytes, MIN(length, data.length));
    NSString *model = [[NSString alloc] initWithBytes:bytes length:modelLength encoding:NSUTF8StringEncoding];
    return model.length > 0 ? model : @"Unknown Mac";
}
+ (NSString *)unameMachineIdentifier {
    struct utsname systemInfo = {0};
    if (uname(&systemInfo) != 0) {
        return @"Unknown";
    }
    return [NSString stringWithCString:systemInfo.machine encoding:NSASCIIStringEncoding] ?: @"Unknown";
}
+ (NSString *)deviceInfo{
    if ([self isiOSAppOnMac]) {
        return [self modelIdentifier];
    }
    NSString *platform = [self unameMachineIdentifier];
#if TARGET_OS_IOS
    //------------------------------iPhone---------------------------
    if ([platform isEqualToString:@"iPhone19,4"]) return @"iPhone Duo";
    if ([platform isEqualToString:@"iPhone19,3"] || [platform isEqualToString:@"iPhone19,7"]) return @"iPhone 18 Pro Max";
    if ([platform isEqualToString:@"iPhone19,2"]) return @"iPhone 18 Pro";
    if ([platform isEqualToString:@"iPhone18,5"]) return @"iPhone 17e";
    if ([platform isEqualToString:@"iPhone18,4"]) return @"iPhone Air";
    if ([platform isEqualToString:@"iPhone18,3"]) return @"iPhone 17";
    if ([platform isEqualToString:@"iPhone18,2"]) return @"iPhone 17 Pro Max";
    if ([platform isEqualToString:@"iPhone18,1"]) return @"iPhone 17 Pro";
    if ([platform isEqualToString:@"iPhone17,5"]) return @"iPhone 16e";
    if ([platform isEqualToString:@"iPhone17,3"]) return @"iPhone 16";
    if ([platform isEqualToString:@"iPhone17,4"]) return @"iPhone 16 Plus";
    if ([platform isEqualToString:@"iPhone17,1"]) return @"iPhone 16 Pro";
    if ([platform isEqualToString:@"iPhone17,2"]) return @"iPhone 16 Pro Max";
    if ([platform isEqualToString:@"iPhone16,2"]) return @"iPhone 15 Pro Max";
    if ([platform isEqualToString:@"iPhone16,1"]) return @"iPhone 15 Pro";
    if ([platform isEqualToString:@"iPhone15,5"]) return @"iPhone 15 Plus";
    if ([platform isEqualToString:@"iPhone15,4"]) return @"iPhone 15";
    if ([platform isEqualToString:@"iPhone15,3"]) return @"iPhone 14 Pro Max";
    if ([platform isEqualToString:@"iPhone15,2"]) return @"iPhone 14 Pro";
    if ([platform isEqualToString:@"iPhone14,8"]) return @"iPhone 14 Plus";
    if ([platform isEqualToString:@"iPhone14,7"]) return @"iPhone 14";
    if ([platform isEqualToString:@"iPhone14,3"]) return @"iPhone 13 Pro Max";
    if ([platform isEqualToString:@"iPhone14,2"]) return @"iPhone 13 Pro";
    if ([platform isEqualToString:@"iPhone14,5"]) return @"iPhone 13";
    if ([platform isEqualToString:@"iPhone14,4"]) return @"iPhone 13 mini";
    if ([platform isEqualToString:@"iPhone13,4"]) return @"iPhone 12 Pro Max";
    if ([platform isEqualToString:@"iPhone13,3"]) return @"iPhone 12 Pro";
    if ([platform isEqualToString:@"iPhone13,2"]) return @"iPhone 12";
    if ([platform isEqualToString:@"iPhone13,1"]) return @"iPhone 12 mini";
    if ([platform isEqualToString:@"iPhone12,8"]) return @"iPhone SE 2";
    if ([platform isEqualToString:@"iPhone12,5"]) return @"iPhone 11 Pro Max";
    if ([platform isEqualToString:@"iPhone12,3"]) return @"iPhone 11 Pro";
    if ([platform isEqualToString:@"iPhone12,1"]) return @"iPhone 11";
    if ([platform isEqualToString:@"iPhone11,8"]) return @"iPhone XR";
    if ([platform isEqualToString:@"iPhone11,6"]) return @"iPhone XS MAX";
    if ([platform isEqualToString:@"iPhone11,4"]) return @"iPhone XS MAX";
    if ([platform isEqualToString:@"iPhone11,2"]) return @"iPhone XS";
    if ([platform isEqualToString:@"iPhone10,6"]) return @"iPhone X";
    if ([platform isEqualToString:@"iPhone10,3"]) return @"iPhone X";
    if ([platform isEqualToString:@"iPhone10,5"]) return @"iPhone 8 Plus";
    if ([platform isEqualToString:@"iPhone10,2"]) return @"iPhone 8 Plus";
    if ([platform isEqualToString:@"iPhone10,4"]) return @"iPhone 8";
    if ([platform isEqualToString:@"iPhone10,1"]) return @"iPhone 8";
    if ([platform isEqualToString:@"iPhone9,4"]) return @"iPhone 7 Plus";
    if ([platform isEqualToString:@"iPhone9,2"]) return @"iPhone 7 Plus";
    if ([platform isEqualToString:@"iPhone9,3"]) return @"iPhone 7";
    if ([platform isEqualToString:@"iPhone9,1"]) return @"iPhone 7";
    if ([platform isEqualToString:@"iPhone8,4"]) return @"iPhone SE 1";
    if ([platform isEqualToString:@"iPhone8,2"]) return @"iPhone 6s Plus";
    if ([platform isEqualToString:@"iPhone8,1"]) return @"iPhone 6s";
    if ([platform isEqualToString:@"iPhone7,2"]) return @"iPhone 6";
    if ([platform isEqualToString:@"iPhone7,1"]) return @"iPhone 6 Plus";
    if ([platform isEqualToString:@"iPhone6,2"]) return @"iPhone 5s";
    if ([platform isEqualToString:@"iPhone6,1"]) return @"iPhone 5s";
    if ([platform isEqualToString:@"iPhone5,4"]) return @"iPhone 5c";
    if ([platform isEqualToString:@"iPhone5,3"]) return @"iPhone 5c";
    if ([platform isEqualToString:@"iPhone5,2"]) return @"iPhone 5";
    if ([platform isEqualToString:@"iPhone5,1"]) return @"iPhone 5";
    if ([platform isEqualToString:@"iPhone4,1"]) return @"iPhone 4S";
    if ([platform isEqualToString:@"iPhone3,3"]) return @"iPhone 4";
    if ([platform isEqualToString:@"iPhone3,2"]) return @"iPhone 4";
    if ([platform isEqualToString:@"iPhone3,1"]) return @"iPhone 4";
    if ([platform isEqualToString:@"iPhone2,1"]) return @"iPhone 3GS";
    if ([platform isEqualToString:@"iPhone1,2"]) return @"iPhone 3G";
    if ([platform isEqualToString:@"iPhone1,1"]) return @"iPhone 2G";
    
    
    //------------------------------iPad--------------------------
    if ([platform isEqualToString:@"iPad1,1"])  return @"iPad 1";
    if ([platform isEqualToString:@"iPad2,1"])  return @"iPad 2";
    if ([platform isEqualToString:@"iPad2,2"]) return @"iPad 2";
    if ([platform isEqualToString:@"iPad2,3"])  return @"iPad 2";
    if ([platform isEqualToString:@"iPad2,4"])  return @"iPad 2";
    if ([platform isEqualToString:@"iPad2,5"])  return @"iPad Mini 1";
    if ([platform isEqualToString:@"iPad2,6"])  return @"iPad Mini 1";
    if ([platform isEqualToString:@"iPad2,7"])  return @"iPad Mini 1";
    if ([platform isEqualToString:@"iPad3,1"])  return @"iPad 3";
    if ([platform isEqualToString:@"iPad3,2"])  return @"iPad 3";
    if ([platform isEqualToString:@"iPad3,3"])  return @"iPad 3";
    if ([platform isEqualToString:@"iPad3,4"])  return @"iPad 4";
    if ([platform isEqualToString:@"iPad3,5"])  return @"iPad 4";
    if ([platform isEqualToString:@"iPad3,6"])  return @"iPad 4";
    if ([platform isEqualToString:@"iPad4,1"])  return @"iPad Air";
    if ([platform isEqualToString:@"iPad4,2"])  return @"iPad Air";
    if ([platform isEqualToString:@"iPad4,3"])  return @"iPad Air";
    if ([platform isEqualToString:@"iPad4,4"])  return @"iPad mini 2";
    if ([platform isEqualToString:@"iPad4,5"])  return @"iPad mini 2";
    if ([platform isEqualToString:@"iPad4,6"])  return @"iPad mini 2";
    if ([platform isEqualToString:@"iPad4,7"])  return @"iPad mini 3";
    if ([platform isEqualToString:@"iPad4,8"])  return @"iPad mini 3";
    if ([platform isEqualToString:@"iPad4,9"])  return @"iPad mini 3";
    if ([platform isEqualToString:@"iPad5,1"])  return @"iPad mini 4";
    if ([platform isEqualToString:@"iPad5,2"])  return @"iPad mini 4";
    if ([platform isEqualToString:@"iPad5,3"])  return @"iPad Air 2";
    if ([platform isEqualToString:@"iPad5,4"])  return @"iPad Air 2";
    if ([platform isEqualToString:@"iPad6,3"])  return @"iPad Pro (9.7-inch)";
    if ([platform isEqualToString:@"iPad6,4"])  return @"iPad Pro (9.7-inch)";
    if ([platform isEqualToString:@"iPad6,7"])  return @"iPad Pro (12.9-inch)";
    if ([platform isEqualToString:@"iPad6,8"])  return @"iPad Pro (12.9-inch)";
    if ([platform isEqualToString:@"iPad6,11"])  return @"iPad 5";
    if ([platform isEqualToString:@"iPad6,12"])  return @"iPad 5";
    if ([platform isEqualToString:@"iPad7,1"])  return @"iPad Pro 2(12.9-inch)";
    if ([platform isEqualToString:@"iPad7,2"])  return @"iPad Pro 2(12.9-inch)";
    if ([platform isEqualToString:@"iPad7,3"])  return @"iPad Pro (10.5-inch)";
    if ([platform isEqualToString:@"iPad7,4"])  return @"iPad Pro (10.5-inch)";
    if ([platform isEqualToString:@"iPad7,5"])  return @"iPad 6";
    if ([platform isEqualToString:@"iPad7,6"])  return @"iPad 6";
    if ([platform isEqualToString:@"iPad7,11"])  return @"iPad 7";
    if ([platform isEqualToString:@"iPad7,12"])  return @"iPad 7";
    if ([platform isEqualToString:@"iPad8,1"])  return @"iPad Pro (11-inch) ";
    if ([platform isEqualToString:@"iPad8,2"])  return @"iPad Pro (11-inch) ";
    if ([platform isEqualToString:@"iPad8,3"])  return @"iPad Pro (11-inch) ";
    if ([platform isEqualToString:@"iPad8,4"])  return @"iPad Pro (11-inch) ";
    if ([platform isEqualToString:@"iPad8,5"])  return @"iPad Pro 3 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad8,6"])  return @"iPad Pro 3 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad8,7"])  return @"iPad Pro 3 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad8,8"])  return @"iPad Pro 3 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad8,9"])  return @"iPad Pro 2 (11-inch) ";
    if ([platform isEqualToString:@"iPad8,10"])  return @"iPad Pro 2 (11-inch) ";
    if ([platform isEqualToString:@"iPad8,11"])  return @"iPad Pro 4 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad8,12"])  return @"iPad Pro 4 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad11,1"])  return @"iPad mini 5";
    if ([platform isEqualToString:@"iPad11,2"])  return @"iPad mini 5";
    if ([platform isEqualToString:@"iPad11,3"])  return @"iPad Air 3";
    if ([platform isEqualToString:@"iPad11,4"])  return @"iPad Air 3";
    if ([platform isEqualToString:@"iPad11,6"])  return @"iPad 8";
    if ([platform isEqualToString:@"iPad11,7"])  return @"iPad 8";
    if ([platform isEqualToString:@"iPad12,1"])  return @"iPad 9";
    if ([platform isEqualToString:@"iPad12,2"])  return @"iPad 9";
    if ([platform isEqualToString:@"iPad13,1"])  return @"iPad Air 4";
    if ([platform isEqualToString:@"iPad13,2"])  return @"iPad Air 4";
    if ([platform isEqualToString:@"iPad13,4"])  return @"iPad Pro 3 (11-inch) ";
    if ([platform isEqualToString:@"iPad13,5"])  return @"iPad Pro 3 (11-inch) ";
    if ([platform isEqualToString:@"iPad13,6"])  return @"iPad Pro 3 (11-inch) ";
    if ([platform isEqualToString:@"iPad13,7"])  return @"iPad Pro 3 (11-inch) ";
    if ([platform isEqualToString:@"iPad13,8"])  return @"iPad Pro 5 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad13,9"])  return @"iPad Pro 5 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad13,10"])  return @"iPad Pro 5 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad13,11"])  return @"iPad Pro 5 (12.9-inch) ";
    if ([platform isEqualToString:@"iPad13,16"])   return @"iPad Air 5";
    if ([platform isEqualToString:@"iPad13,17"])   return @"iPad Air 5";
    if ([platform isEqualToString:@"iPad13,18"])  return @"iPad 10";
    if ([platform isEqualToString:@"iPad13,19"])  return @"iPad 10";
    if ([platform isEqualToString:@"iPad14,1"])  return @"iPad mini 6";
    if ([platform isEqualToString:@"iPad14,2"])  return @"iPad mini 6";
    if ([platform isEqualToString:@"iPad14,3"]) return @"iPad Pro 4_11";
    if ([platform isEqualToString:@"iPad14,4"]) return @"iPad Pro 4_11";
    if ([platform isEqualToString:@"iPad14,5"]) return @"iPad Pro 6_12.9";
    if ([platform isEqualToString:@"iPad14,6"]) return @"iPad Pro 6_12.9";
    if ([platform isEqualToString:@"iPad14,8"]) return @"iPad Air M2_11";
    if ([platform isEqualToString:@"iPad14,9"]) return @"iPad Air M2_11";
    if ([platform isEqualToString:@"iPad14,10"])   return @"iPad Air M2_13";
    if ([platform isEqualToString:@"iPad14,11"])   return @"iPad Air M2_13";
    if ([platform isEqualToString:@"iPad16,3"]) return @"iPad Pro M4_11";
    if ([platform isEqualToString:@"iPad16,4"]) return @"iPad Pro M4_11";
    if ([platform isEqualToString:@"iPad16,5"]) return @"iPad Pro M4_13";
    if ([platform isEqualToString:@"iPad16,6"]) return @"iPad Pro M4_13";
    
    //------------------------------iTouch------------------------
    if ([platform isEqualToString:@"iPod1,1"]) return @"iTouch";
    if ([platform isEqualToString:@"iPod2,1"]) return @"iTouch2";
    if ([platform isEqualToString:@"iPod3,1"]) return  @"iTouch3";
    if ([platform isEqualToString:@"iPod4,1"]) return  @"iTouch4";
    if ([platform isEqualToString:@"iPod5,1"]) return  @"iTouch5";
    if ([platform isEqualToString:@"iPod7,1"]) return  @"iTouch6";
   
    //------------------------------Samulitor----------------------------------
    if ([platform isEqualToString:@"i386"] ||
        [platform isEqualToString:@"x86_64"] || [platform isEqualToString:@"arm64"]){
        return  @"iPhone Simulator";
    }
#elif TARGET_OS_TV
    if ([platform isEqualToString:@"AppleTV1,1"]) return @"Apple TV (1st generation)";
    if ([platform isEqualToString:@"AppleTV2,1"]) return @"Apple TV (2nd generation)";
    if ([platform isEqualToString:@"AppleTV3,1"]||[platform isEqualToString:@"AppleTV3,2"]) return @"Apple TV (3rd generation)";
    if ([platform isEqualToString:@"AppleTV5,3"]) return @"Apple TV (4th generation)";
    if ([platform isEqualToString:@"AppleTV6,2"]) return @"Apple TV 4K";
    if ([platform isEqualToString:@"AppleTV11,1"]) return @"Apple TV 4K (2nd generation)";
    if ([platform isEqualToString:@"AppleTV14,1"]) return @"Apple TV 4K (3rd generation)";
   //------------------------------Samulitor----------------------------------
    if ([platform isEqualToString:@"i386"] ||
        [platform isEqualToString:@"x86_64"] || [platform isEqualToString:@"arm64"]){
        return  @"AppleTV Simulator";
    }
#endif
    return platform;
}
#if FT_HOST_MAC
+ (NSString *)getDeviceUUID{
    io_registry_entry_t ioRegistryRoot = IORegistryEntryFromPath(kIOMainPortDefault, "IOService:/");
    CFStringRef uuidCf = (CFStringRef) IORegistryEntryCreateCFProperty(ioRegistryRoot, CFSTR(kIOPlatformUUIDKey), kCFAllocatorDefault, 0);
    IOObjectRelease(ioRegistryRoot);
    NSString * uuid = (__bridge NSString *)uuidCf;
    CFRelease(uuidCf);
    return uuid;
}
+ (NSString *)macOSDeviceModel {
    NSString *macDevTypeStr = @"Unknown Mac";//Device model
    size_t len = 0;
    sysctlbyname("hw.model", NULL, &len, NULL, 0);
    if (len) {
        NSMutableData *data = [NSMutableData dataWithLength:len];
        sysctlbyname("hw.model", [data mutableBytes], &len, NULL, 0);
        macDevTypeStr = [NSString stringWithUTF8String:[data bytes]];
        NSDictionary *deviceNamesByCode = @{
            //MacBook Pro
            @"Mac14,5":@"MacBook Pro (14-inch, 2023)",
            @"Mac14,9":@"MacBook Pro (14-inch, 2023)",
            @"Mac14,6":@"MacBook Pro (16-inch, 2023)",
            @"Mac14,10":@"MacBook Pro (16-inch, 2023)",
            @"Mac14,7":@"MacBook Pro (13-inch, M2, 2022)",
            @"MacBookPro18,3":@"MacBook Pro (14-inch, 2021)",
            @"MacBookPro18,4":@"MacBook Pro (14-inch, 2021)",
            @"MacBookPro18,1":@"MacBook Pro (16-inch, 2021)",
            @"MacBookPro18,2":@"MacBook Pro (16-inch, 2021)",
            @"MacBookPro17,1":@"MacBook Pro (13-inch, M1, 2020)",
            @"MacBookPro16,3":@"MacBook Pro (13-inch, 2020, two Thunderbolt 3 ports)",
            @"MacBookPro16,2":@"MacBook Pro (13-inch, 2020, four Thunderbolt 3 ports)",
            @"MacBookPro16,1":@"MacBook Pro (16-inch, 2019)",
            @"MacBookPro16,4":@"MacBook Pro (16-inch, 2019)",
            @"MacBookPro15,4":@"MacBook Pro (13-inch, 2019, two Thunderbolt 3 ports)",
            @"MacBookPro15,1":@"MacBook Pro (15-inch, 2019/2018)",
            @"MacBookPro15,3":@"MacBook Pro (15-inch, 2019)",
            @"MacBookPro15,2":@"MacBook Pro (13-inch, 2019/2018, four Thunderbolt 3 ports)",
            @"MacBookPro14,3":@"MacBook Pro (15-inch, 2017)",
            @"MacBookPro14,2":@"MacBook Pro (13-inch, 2017, four Thunderbolt 3 ports)",
            @"MacBookPro14,1":@"MacBook Pro (13-inch, 2017, two Thunderbolt 3 ports)",
            @"MacBookPro13,3":@"MacBook Pro (15-inch, 2016)",
            @"MacBookPro13,2":@"MacBook Pro (13-inch, 2016, four Thunderbolt 3 ports)",
            @"MacBookPro13,1":@"MacBook Pro (13-inch, 2016, two Thunderbolt 3 ports)",
            @"MacBookPro11,4":@"MacBook Pro (Retina, 15-inch, Mid 2015)",
            @"MacBookPro11,5":@"MacBook Pro (Retina, 15-inch, Mid 2015)",
            @"MacBookPro12,1":@"MacBook Pro (Retina, 13-inch, Early 2015)",
            @"MacBookPro11,2":@"MacBook Pro (Retina, 15-inch, Mid 2014/Late 2013)",
            @"MacBookPro11,3":@"MacBook Pro (Retina, 15-inch, Mid 2014/Late 2013)",
            @"MacBookPro11,1":@"MacBook Pro (Retina, 13-inch, Mid 2014/Late 2013)",
            @"MacBookPro10,1":@"MacBook Pro (Retina,  15-inch, Early 2013/Mid 2012)",
            @"MacBookPro10,2":@"MacBook Pro (Retina, 13-inch, 2013/2012)",
            @"MacBookPro9,1":@"MacBook Pro (15-inch, Mid 2012)",
            @"MacBookPro9,2":@"MacBook Pro (13-inch, Mid 2012)",
            @"MacBookPro8,3":@"MacBook Pro (17-inch, 2011)",
            @"MacBookPro8,2":@"MacBook Pro (15-inch, 2011)",
            @"MacBookPro8,1":@"MacBook Pro (13-inch, 2011)",
            @"MacBookPro6,1":@"MacBook Pro (17-inch, Mid 2010)",
            @"MacBookPro6,2":@"MacBook Pro (15-inch, Mid 2010)",
            @"MacBookPro7,1":@"MacBook Pro (13-inch, Mid 2010)",
            //MacBook
            @"MacBook10,1":@"MacBook (Retina, 12-inch, 2017)",
            @"MacBook9,1":@"MacBook (Retina Display, 12-inch, Early 2016)",
            @"MacBook8,1":@"MacBook (Retina, 12-inch, Early 2015)",
            @"MacBook7,1":@"MacBook (13-inch, Mid 2010)",
            @"MacBook6,1":@"MacBook (13-inch, Late 2009)",
            @"MacBook5,2":@"MacBook (13-inch, 2009)",
            //MacBook Air
            @"Mac14,2":@"MacBook Air (M2, 2022)",
            @"MacBookAir10,1":@"MacBook Air (M1, 2020)",
            @"MacBookAir9,1":@"MacBook Air (Retina, 13-inch, 2020)",
            @"MacBookAir8,2":@"MacBook Air (Retina, 13-inch, 2019)",
            @"MacBookAir8,1":@"MacBook Air (Retina Display, 13-inch, 2018)",
            @"MacBookAir7,2":@"MacBook Air (13-inch, 2017/Early 2015)",
            @"MacBookAir7,1":@"MacBook Air (11-inch, Early 2015)",
            @"MacBookAir6,2":@"MacBook Air (13-inch, Mid 2013/Early 2014)",
            @"MacBookAir6,1":@"MacBook Air (11-inch, Mid 2013/Early 2014)",
            @"MacBookAir5,2":@"MacBook Air (13-inch, Mid 2012)",
            @"MacBookAir5,1":@"MacBook Air (11-inch, Mid 2012)",
            @"MacBookAir4,2":@"MacBook Air (13-inch, Mid 2011)",
            @"MacBookAir4,1":@"MacBook Air (11-inch, Mid 2011)",
            @"MacBookAir3,2":@"MacBook Air (13-inch, Late 2010)",
            @"MacBookAir3,1":@"MacBook Air (11-inch, Late 2010)",
            @"MacBookAir2,1":@"MacBook Air (Mid 2009)",
            //Mac Pro
            @"MacPro7,1":@"Mac Pro (2019)",
            @"MacPro7,1Technical":@"Mac Pro (Rackmount, 2019)",
            @"MacPro6,1":@"Mac Pro (Late 2013)",
            @"MacPro5,1":@"Mac Pro Server/Mac Pro (Mid 2010)",
            //iMac
            @"iMac21,1":@"iMac (24-inch, M1, 2021)",
            @"iMac21,2":@"iMac (24-inch, M1, 2021)",
            @"iMac20,1":@"iMac (Retina 5K Display, 27-inch, 2020)",
            @"iMac20,2":@"iMac (Retina 5K Display, 27-inch, 2020)",
            @"iMac19,1":@"iMac (Retina 5K Display, 27-inch, 2019)",
            @"iMac19,2":@"iMac (Retina 4K Display, 21.5-inch, 2019)",
            @"iMacPro1,1":@"iMac Pro",
            @"iMac18,3":@"iMac (Retina 5K Display, 27-inch, 2017)",
            @"iMac18,2":@"iMac (Retina 4K Display, 21.5-inch, 2017)",
            @"iMac18,1":@"iMac (21.5-inch, 2017)",
            @"iMac17,1":@"iMac (Retina 5K Display, 27-inch, Late 2015)",
            @"iMac16,2":@"iMac (Retina 4K, 21.5-inch, Late 2015)",
            @"iMac16,1":@"iMac (21.5-inch, Late 2015)",
            @"iMac15,1":@"iMac (Retina 5K, 27-in, Late 2014/Mid 2015)",
            @"iMac14,4":@"iMac (21.5-inch, Mid 2014)",
            @"iMac14,2":@"iMac (27-inch, Late 2013)",
            @"iMac14,1":@"iMac (21.5-inch, Late 2013)",
            @"iMac13,2":@"iMac (27-inch, Late 2012)",
            @"iMac13,1":@"iMac (21.5-inch, Late 2012)",
            @"iMac12,2":@"iMac (27-inch, Mid 2011)",
            @"iMac12,1":@"iMac (21.5-inch, Mid 2011)",
            @"iMac11,3":@"iMac (27-inch, Mid 2010)",
            @"iMac11,2":@"iMac (21.5-inch, Mid 2010)",
            @"iMac10,1":@"iMac (27-inch/21.5-inch, Late 2009)",
            //Mac mini
            @"Mac14,3":@"The Mac mini (2023)",
            @"Mac14,12":@"The Mac mini (2023)",
            @"Macmini9,1":@"Mac mini (M1, 2020)",
            @"Macmini8,1":@"Mac mini (2018)",
            @"Macmini7,1":@"Mac mini (Late 2014)",
            @"Macmini6,1":@"Mac mini (Late 2012)",
            @"Macmini6,2":@"Mac mini (Late 2012)",
            @"Macmini5,1":@"Mac mini (Mid 2011)",
            @"Macmini5,2":@"Mac mini (Mid 2011)",
            @"Macmini4,1":@"Mac mini (Mid 2010)",
        };
        NSString* deviceName = [deviceNamesByCode objectForKey:macDevTypeStr];
        if (deviceName) {
            macDevTypeStr = deviceNamesByCode[macDevTypeStr];
        }
    }
    return macDevTypeStr;
}
#endif

+ (NSString *)getOSVersion{
#if FT_HAS_UIKIT
    return  [UIDevice currentDevice].systemVersion;
#else
    NSOperatingSystemVersion version = [NSProcessInfo processInfo].operatingSystemVersion;
    ;
    NSString *systemVersion;
    if (version.patchVersion == 0) {
        systemVersion = [NSString stringWithFormat:@"%d.%d", (int)version.majorVersion, (int)version.minorVersion];
    } else {
        systemVersion = [NSString stringWithFormat:@"%d.%d.%d", (int)version.majorVersion,
                                                   (int)version.minorVersion, (int)version.patchVersion];
    }
    return systemVersion;
#endif
}
- (void)shutDown{
    [[FTNetworkConnectivity sharedInstance] removeNetworkObserver:self];
    [self removeRUMScreenSizeActiveRetryIfNeeded];
    [self safeWrite:^{
        // A pending user modifier belongs to the installation that captured it.
        self->_userRevision++;
        self->_basePropertyModel = nil;
        self->_rumPropertyModel = nil;
        self->_cachedRUMPropertySnapshot = nil;
        self->_logPropertyModel = nil;
        self->_dataModifier = nil;
        self->_lineDataModifier = nil;
        self->_sessionReplayTags = nil;
    }];
}
@end
