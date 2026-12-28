//
//  FTUncaughtExceptionHandler.m
//  FTAutoTrack
//
//  Created by hulilei on 2020/1/6.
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
#import "FTCrash.h"
#import "FTSDKCompat.h"
#import "FTCrashC.h"
#import "FTInnerLog.h"
#import "FTCrashMonitor.h"
#import "FTAppLifeCycle.h"
#import <pthread.h>
#import "FTCrashMonitor_Signal.h"
#import "FTCrashBacktrace.h"
#import "FTCrashReportFilterBasic.h"
#import "FTCrashReportWrapper.h"
#import "FTCrashReportStore.h"
#import "FTCrashMonitor_AppState.h"
#import "FTCrashMonitor_System.h"
#import "FTCrashReport.h"
#import "FTCrashBinaryImageCache.h"
#import "FTEarlyCrash.h"

@interface FTCrash()<FTAppLifeCycleDelegate,FTBacktraceReporting>
/** If YES, introspect memory contents during a crash.
 * Any Objective-C objects or C strings near the stack pointer or referenced by
 * cpu registers or exceptions will be recorded in the crash report, along with
 * their contents.
 *
 * Default: YES
 */
@property (nonatomic, readwrite, assign) BOOL introspectMemory;
@property (nonatomic, readwrite, copy) NSString *bundleName;

@property (nonatomic, weak) FTFatalErrorContext *contextOwner;
@property (nonatomic, strong) FTCrashReportStore *reportStore;
@property (atomic, strong) FTCrashReportWrapper *crashReportWrapper;
@property (atomic, weak, nullable) id<FTRUMDataWriteProtocol> writer;
@end

static FTCrash *sharedHandler = nil;
static mach_port_t main_thread_id;


@implementation FTCrash

+ (void)load
{   main_thread_id = (thread_t)ftcrashthread_self();
    [[self class] classDidBecomeLoaded];
}
+ (instancetype)shared {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedHandler = [[FTCrash alloc] init];
        sharedHandler.crashReportWrapper = [[FTCrashReportWrapper alloc]init];
        ftcrashbic_init();
    });
    return sharedHandler;
}
+ (void)reinstallHandlers {
    ftcrash_reinstallHandlers();
}
- (void)observeContext:(FTFatalErrorContext *)context initialInfo:(NSDictionary *)initialInfo {
    @synchronized (self) {
        self.contextOwner = context;
    }
    [self publishInfo:initialInfo owner:context];
    __weak FTFatalErrorContext *owner = context;
    context.onChange = ^(NSDictionary *info) {
        FTFatalErrorContext *source = owner;
        if (source) [self publishInfo:info owner:source];
    };
}
+ (void)clearIssueDataProvider {
    @synchronized (sharedHandler) {
        if (sharedHandler.contextOwner) {
            sharedHandler.contextOwner.onChange = nil;
            sharedHandler.contextOwner = nil;
            // Process-wide crash monitors remain installed after SDK shutdown.
            ftcrash_setUserInfoJSON("{\"collectionDisabled\":true}");
        }
    }
    sharedHandler.writer = nil;
    sharedHandler.crashReportWrapper.onCrashRecovered = nil;
    [sharedHandler.crashReportWrapper setIssueDataProvider:nil];
}
+ (void)setupWithMonitoringType:(FTCrashCMonitorType)monitoring
                         writer:(id<FTRUMDataWriteProtocol>)writer
            enableMonitorMemory:(BOOL)memory
               enableMonitorCpu:(BOOL)cpu {
    [self setupWithMonitoringType:monitoring
                           writer:writer
              enableMonitorMemory:memory
                 enableMonitorCpu:cpu
                issueDataProvider:nil
                  recoveryHandler:nil];
}
+ (void)setupWithMonitoringType:(FTCrashCMonitorType)monitoring
                    writer:(id<FTRUMDataWriteProtocol>)writer
       enableMonitorMemory:(BOOL)memory
       enableMonitorCpu:(BOOL)cpu
      issueDataProvider:(nullable FTIssueDataProvider)issueDataProvider
        recoveryHandler:(nullable FTCrashRecoveryHandler)handler
{
    FTCrash *crash = sharedHandler ? sharedHandler : [self shared];
    crash.monitoring = monitoring;
    FTCrashReportWrapper *parser = [FTCrashReportWrapper new];
    [parser setEnableCpu:cpu];
    [parser setEnableMemory:memory];
    [parser setIssueDataProvider:issueDataProvider];
    parser.onCrashRecovered = handler;
    crash.crashReportWrapper = parser;
    crash.writer = writer;
    [crash install];
    [crash sendCrashReport];
}
- (instancetype)init {
    self = [super init];
    if (self) {
        self.bundleName = [self getBundleName];
        self.introspectMemory = YES;
        self.maxReportCount = 1;
        self.enableSigtermReporting = NO;
        self.reportStore = [[FTCrashReportStore alloc]init];
        [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:self];
    }
    return self;
}

- (void)install{
    NSString *installPath = [self getDefaultInstallPath];
    if (!installPath) {
        return;
    }
    if (self.monitoring == 0) {
        return;
    }
    ftcrash_install(self.bundleName.UTF8String,installPath.UTF8String,self.monitoring);
}
-(id<FTBacktraceReporting>)backtraceReporting{
    return self;
}
- (NSString *)getBundleName{
    NSString *bundleName =
    [[[NSBundle mainBundle] infoDictionary] objectForKey:@"CFBundleName"] ?: @"Unknown";
    return [bundleName stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
}
- (NSString *)getDefaultInstallPath { return ft_crashInstallPath(); }

-(void)setIntrospectMemory:(BOOL)introspectMemory{
    _introspectMemory = introspectMemory;
    ftcrash_setIntrospectMemory(introspectMemory);
}
// ============================================================================
#pragma mark - API -
// ============================================================================
- (NSDictionary *)userInfo{
    const char *userInfoJSON = ftcrash_getUserInfoJSON();
    if (userInfoJSON != NULL && strlen(userInfoJSON) > 0) {
        NSError *error = nil;
        NSData *jsonData = [NSData dataWithBytes:userInfoJSON length:strlen(userInfoJSON)];
        NSDictionary *userInfoDict = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:&error];
        free((void *)userInfoJSON);  // Free the allocated memory
        
        if (userInfoDict == nil) {
            FTInnerLogError(@"Error parsing JSON: %@", error.localizedDescription);
            return nil;
        }
        return userInfoDict;
    }
    return nil;
}
- (void)setUserInfo:(NSDictionary *)userInfo{
    [self publishInfo:userInfo owner:nil];
}
- (void)publishInfo:(NSDictionary *)userInfo owner:(FTFatalErrorContext *)owner {
    NSError *error = nil;
    NSData *userInfoJSON = nil;
    
    if (userInfo != nil) {
        userInfoJSON = [NSJSONSerialization dataWithJSONObject:userInfo options:NSJSONWritingSortedKeys error:&error];
        
        if (userInfoJSON == nil) {
            FTInnerLogError(@"Could not serialize user info: %@", error.localizedDescription);
            return;
        }
    }
    
    NSString *userInfoString =
    userInfoJSON ? [[NSString alloc] initWithData:userInfoJSON encoding:NSUTF8StringEncoding] : nil;
    // Serialize outside the lock. An in-flight publication may finish after shutdown.
    @synchronized (self) {
        if (!owner || self.contextOwner == owner) ftcrash_setUserInfoJSON(userInfoString.UTF8String);
    }
}
-(void)setMaxReportCount:(int)maxReportCount{
    _maxReportCount = maxReportCount;
    ftcrash_setMaxReportCount(maxReportCount);
}

-(void)setEnableSigtermReporting:(BOOL)enableSigtermReporting{
    _enableSigtermReporting = enableSigtermReporting;
    ftcrashcm_signal_sigterm_setMonitoringEnabled(enableSigtermReporting);
}

+ (void)classDidBecomeLoaded
{
    ftcrash_notifyObjCLoad();
}

- (void)applicationDidBecomeActive{
    ftcrash_notifyAppActive(true);
}

- (void)applicationWillResignActive{
    ftcrash_notifyAppActive(false);
}
-(void)applicationDidEnterBackground{
    ftcrash_notifyAppInForeground(false);
}
-(void)applicationWillEnterForeground{
    ftcrash_notifyAppInForeground(true);
}
- (void)applicationWillTerminate{
    ftcrash_notifyAppTerminate();
}

-(NSString *)generateMainThreadBacktrace{
    return [self.crashReportWrapper generateBacktrace:main_thread_id];
}
-(NSString *)generateAllThreadsBacktrace{
    return [self.crashReportWrapper generateAllThreadsBacktrace];
}
- (NSString *)generateMainThreadBacktraceWithCaptureValidation:(FTBacktraceCaptureValidation)validation {
    return [self.crashReportWrapper generateBacktrace:main_thread_id captureValidation:validation];
}
- (NSString *)generateAllThreadsBacktraceWithCaptureValidation:(FTBacktraceCaptureValidation)validation {
    return [self.crashReportWrapper generateAllThreadsBacktraceWithCaptureValidation:validation];
}
- (double)crashedLastTimestamp{
    return ftcrashstate_currentState()->crashedLastTimestamp;
}
- (BOOL)crashedLastLaunch{
    return ftcrashstate_currentState()->crashedLastLaunch;
}
- (BOOL)previousEarlyCrash {
#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST
    if ([[NSBundle mainBundle].bundlePath.pathExtension isEqualToString:@"appex"]) return NO;
    return ftcrashcm_appstate_getAPI()->isEnabled() && ftcrashstate_currentState()->previousEarlyCrash;
#else
    return NO;
#endif
}
- (void)sendCrashReport{
    // Serialize recovery through cleanup so SDK restarts cannot read the same pending reports.
    static dispatch_once_t onceToken;
    static dispatch_queue_t recoveryQueue;
    dispatch_once(&onceToken, ^{
        recoveryQueue = dispatch_queue_create("com.ft.crash.recovery", DISPATCH_QUEUE_SERIAL);
    });
    FTCrashReportWrapper *parser = self.crashReportWrapper;
    __weak id<FTRUMDataWriteProtocol> destination = self.writer;
    dispatch_async(recoveryQueue, ^{
        BOOL (^ownsBatch)(void) = ^BOOL{
            id<FTRUMDataWriteProtocol> writer = destination;
            return writer && self.writer == writer && self.crashReportWrapper == parser;
        };
        if (!ownsBatch()) return;
        NSArray *reports = [self.reportStore allReports];
        if (!ownsBatch()) return;
        [parser filterReports:reports admitDetails:^BOOL(NSArray *filteredReports) {
            id<FTRUMDataWriteProtocol> writer = destination;
            if (!writer || !ownsBatch()) return NO;
            NSMutableArray<FTRUMWriteData *> *batch = [NSMutableArray arrayWithCapacity:filteredReports.count];
            for (FTCrashReportRUMModel *report in filteredReports) {
                RUMModel *model = report.value;
                FTRUMWriteData *data = [[FTRUMWriteData alloc] initWithSource:model.source tags:model.tags fields:model.fields
                    context:nil customTagKeys:nil customFieldKeys:nil time:model.createTime];
                data.cache = @NO;
                [batch addObject:data];
            }
            if ([writer respondsToSelector:@selector(writeRecoveredRUMBatch:ifCurrent:)]) {
                return [writer writeRecoveredRUMBatch:batch ifCurrent:ownsBatch];
            }
            // Widget writers have no customer modifiers or SQLite batch admission.
            for (FTRUMWriteData *data in batch) {
                if (!ownsBatch() || ![writer writeRUMData:data]) return NO;
            }
            return YES;
        } onCompletion:^(NSArray *filteredReports, NSError *error) {
            if (!error) [self.reportStore deleteAllReports];
        }];
    });
}

@end
