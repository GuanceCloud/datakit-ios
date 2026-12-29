//
//  FTSessionReplayFeature.m
//  SessionReplay
//
//  Created by hulilei on 2024/7/4.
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

#import "FTSessionReplayFeature.h"
#import "FTRumSessionReplay+ExternalRecorder.h"
#import "FTSegmentRequest.h"
#import "FTPerformancePresetOverride.h"
#import "FTSessionReplayCoreImports.h"

#import "FTRecorder.h"
#import "FTSessionReplayTouches.h"
#import "FTWindowObserver.h"
#import "FTRecordingCoordinator.h"
#import "FTSessionReplayConfig+Private.h"
#import "FTTLV.h"
#import "FTResourceProcessor.h"
#import "FTResourcesWriter.h"
#import "FTSnapshotProcessor.h"
#import "FTRecordWriter.h"
#import "FTSRRecord.h"
#import "FTFileWriter.h"
#import "FTFeatureStorage.h"
#import "FTReplayStorage.h"
#import "FTFeatureScope.h"
#import "FTLimitedSizeSet.h"
#import "FTScreenChangeScheduler.h"
#import <CommonCrypto/CommonDigest.h>

NSString * const FTSessionReplayRUMContextApplicationIDKey = @"applicationId";
NSString * const FTSessionReplayRUMContextSessionIDKey = @"sessionId";
NSString * const FTSessionReplayRUMContextViewIDKey = @"viewId";
NSString * const FTSessionReplayRUMContextGlobalContextKey = @"globalContext";
NSString * const FTSessionReplayRUMContextSampledForErrorSessionKey = @"sampledForErrorSession";

@interface FTSessionReplayFeature()<FTMessageReceiver,FTSRWebTrackingProtocol>
@property (nonatomic, strong) FTWindowObserver *windowObserver;
@property (nonatomic, strong) dispatch_queue_t processorsQueue;
@property (nonatomic, strong) FTSessionReplayConfig *config;
@property (nonatomic, strong) FTFeatureScope *recordScope;
@property (nonatomic, strong) FTFeatureScope *resourceScope;
@property (nonatomic, strong) FTResourceProcessor *resourceProcessor;
@property (nonatomic, copy) NSString *lastViewID;
@property (nonatomic, strong) FTLimitedSizeSet *needCheckSlots;
@property (nonatomic, strong) FTRecordingCoordinator *recordingCoordinator;
@property (atomic, strong) id<FTResourcesWriting> externalResourceWriter;
@property (nonatomic, copy) NSString *lastExternalViewID;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *externalRecordsCountByViewID;

@end
@implementation FTSessionReplayFeature
+ (FTPerformancePresetOverride *)recordPerformanceOverride {
    FTPerformancePresetOverride *performancePresetOverride = [[FTPerformancePresetOverride alloc]initWithMeanFileAge:2 minUploadDelay:0.6];
    performancePresetOverride.maxFileSize = FT_MAX_DATA_LENGTH;
    performancePresetOverride.maxObjectSize = FT_MAX_DATA_LENGTH;
    performancePresetOverride.initialUploadDelay = 1;
    performancePresetOverride.uploadDelayChangeRate = 0.75;
    return performancePresetOverride;
}

- (instancetype)initWithConfig:(FTSessionReplayConfig *)config {
    return [self initWithConfig:config replayStorage:nil];
}

- (instancetype)initWithConfig:(FTSessionReplayConfig *)config
                 replayStorage:(FTReplayStorage *)storage {
    self = [super init];
    if(self){
        _name = @"session-replay";
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        _processorsQueue = dispatch_queue_create("com.ft.session-replay.processors", attr);
        _requestBuilder = [[FTSegmentRequest alloc]init];
        _performanceOverride = [FTSessionReplayFeature recordPerformanceOverride];
        _windowObserver = [[FTWindowObserver alloc]init];
        FTSessionReplayTouches *touches = [[FTSessionReplayTouches alloc]initWithWindowObserver:_windowObserver];
        _config = [config copy];
        _needCheckSlots = [[FTLimitedSizeSet alloc]initWithMaxCount:10];
        _externalRecordsCountByViewID = [NSMutableDictionary new];
        #if TARGET_OS_OSX
        NSTimeInterval captureInterval = FTSessionReplayMacOSCaptureInterval;
        #else
        NSTimeInterval captureInterval = 0.1;
        #endif
        FTScreenChangeScheduler *scheduler = [[FTScreenChangeScheduler alloc]
            initWithMinimumInterval:captureInterval];
        __weak typeof(self) weakSelf = self;
        _recordingCoordinator = [[FTRecordingCoordinator alloc]initWithConfig:_config
                                                                     scheduler:scheduler
                                                                       touches:touches
                                                         sampleStateDidChange:^(FTRecordingSampleState sampleState) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf.recordScope updateSampleState];
            [strongSelf.resourceScope updateSampleState];
        }];
        _replayStorage = storage;
        [[FTModuleManager sharedInstance] addMessageReceiver:self];
        [[FTModuleManager sharedInstance] registerService:NSProtocolFromString(@"FTSRWebTrackingProtocol") instance:self];
    }
    return self;
}
- (void)configureHeatmapIdentifierRegistry {
    id<FTHeatmapIdentifierRegistry> registry = [[FTModuleManager sharedInstance] getRegisterService:@protocol(FTHeatmapIdentifierRegistry)];
    [registry setEnableHeatmap:self.config.enableHeatmap];
    [registry setHeatmapIdentifiers:@{}];
}
-(void)startWithRecordStorage:(FTFeatureStorage *)recordStorage resourceStorage:(FTFeatureStorage *)resourceStorage{
    [self configureHeatmapIdentifierRegistry];
    __weak typeof(self) weakSelf = self;
    FTRecordingSampleStateProvider sampleStateProvider = ^FTRecordingSampleState{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.recordingCoordinator.invalidated) {
            return FTRecordingSampleStateNone;
        }
        return strongSelf.recordingCoordinator.sampleState;
    };
    FTFeatureScope *recordScope = [[FTFeatureScope alloc]initWithStorage:recordStorage sampleStateProvider:sampleStateProvider];
    self.recordScope = recordScope;
    FTFeatureScope *resourceScope = [[FTFeatureScope alloc]initWithStorage:resourceStorage sampleStateProvider:sampleStateProvider];
    self.resourceScope = resourceScope;

    FTResourcesWriter *resource = [[FTResourcesWriter alloc]initWithFeatureScope:resourceScope];
    self.externalResourceWriter = [[FTResourcesWriter alloc] initForExternalImagesWithFeatureScope:resourceScope];
    FTResourceProcessor *resourceProcessor = [[FTResourceProcessor alloc]initWithQueue:self.processorsQueue resourceWriter:resource];
    self.resourceProcessor = resourceProcessor;
    FTRecordWriter *recordWriter = [[FTRecordWriter alloc]initWithFeatureScope:recordScope];
    FTSnapshotProcessor *srProcessor = [[FTSnapshotProcessor alloc]initWithQueue:self.processorsQueue recordWriter:recordWriter resourceProcessor:resourceProcessor];

    if (!self.config.externalRecorderMode) {
        FTRecorder *windowRecorder = [[FTRecorder alloc]initWithWindowObserver:self.windowObserver snapshotProcessor:srProcessor additionalNodeRecorders:self.config.additionalNodeRecorders enableSwiftUI:self.config.enableSwiftUI enableHeatmap:self.config.enableHeatmap];
        self.recordingCoordinator.recorder = windowRecorder;
    }
    [self.recordScope updateSampleState];
    [self.resourceScope updateSampleState];
    [self.recordingCoordinator evaluateRecordingConditions];
    [self loadInitialRUMContext];
}

- (void)loadInitialRUMContext {
    __weak typeof(self) weakSelf = self;
    // The Core receiver is already registered. Its live updates and this read share the bus queue.
    [[FTModuleManager sharedInstance] rumContextWithCompletion:^(NSDictionary *context) {
        [weakSelf handleRUMContextMessage:context];
    }];
}

- (void)startRecording {
    [self.recordingCoordinator startRecording];
}

- (void)stopRecording {
    [self.recordingCoordinator stopRecording];
}

- (void)shutDown {
    @synchronized (self) {
        [self.recordingCoordinator invalidate];
        [[FTModuleManager sharedInstance] removeMessageReceiver:self];
        dispatch_async(self.processorsQueue, ^{
            self.resourceProcessor = nil;
            self.externalResourceWriter = nil;
            self.lastViewID = nil;
            self.lastExternalViewID = nil;
            self.needCheckSlots = nil;
            @synchronized (self.externalRecordsCountByViewID) {
                [self.externalRecordsCountByViewID removeAllObjects];
            }
        });
    }
}
#pragma mark =========== FTMessageReceiver ============
- (void)receive:(NSString *)key message:(NSDictionary *)message {
    if([key isEqualToString:FTMessageKeyRUMContext]){
        [self handleRUMContextMessage:message];
    }else if ([key isEqualToString:FTMessageKeyWebViewSR]){
        [self handleWebViewSRMessage:message];
    }else if([key isEqualToString:FTMessageKeySRSampleRateUpdate]){
        [self handleSRSampleRateUpdateMessage];
    }else if ([key isEqualToString:FTMessageKeyRumError]) {
        // Decide on the bus. Resampling before the file queue runs must not change this decision.
        FTRecordingCoordinator *coordinator = self.recordingCoordinator;
        if (coordinator.sampleState == FTRecordingSampleStateError && !coordinator.invalidated) {
            [self.replayStorage enqueueError:message];
        }
    }
}
#pragma mark - deal receive message
- (void)handleRUMContextMessage:(NSDictionary *)message{
    [self.recordingCoordinator handleRUMContextMessage:message];
}
- (void)handleWebViewSRMessage:(NSDictionary *)message{
    NSNumber *captureUptime = message[@"replayCaptureUptime"];
    NSTimeInterval captureTime = captureUptime ? captureUptime.doubleValue : FTDateUtil.systemUptime;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.processorsQueue, ^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        @try {
            NSString *slotID = message[@"slotId"];
            NSDictionary *view = message[@"view"];
            NSString *viewID = view[@"id"];
            NSDictionary *event = message[@"data"];
            NSNumber *eventTimestamp = event[@"timestamp"];
            FTReplayStorage *storage = strongSelf.replayStorage;
            if (storage && ![storage allowsWebRecordAtTimestamp:eventTimestamp]) return;
            NSDictionary *bindInfo = message[FT_LINK_RUM_KEYS];
            if (event && slotID && viewID) {
                NSDictionary *currentRumContext = strongSelf.recordingCoordinator.currentRUMContext;
                if (!currentRumContext) {
                    return;
                }
                [strongSelf.recordScope webViewEventWriteContext:^(FTFeatureContext *context, id<FTWriter> writer) {
                    if (!context.canWrite) {
                        return;
                    }
                    NSMutableDictionary *newEvent = [event mutableCopy];
                    [newEvent setValue:slotID forKey:@"slotId"];
                    [strongSelf checkLocalFiles:newEvent slotID:slotID];
                    BOOL force = strongSelf.lastViewID == nil || ![strongSelf.lastViewID isEqualToString:viewID];
                    FTSRWebRecord *record = [[FTSRWebRecord alloc]init];
                    record.viewID = viewID;
                    record.sessionID = currentRumContext[FT_RUM_KEY_SESSION_ID];
                    record.applicationID = currentRumContext[FT_APP_ID];
                    record.records = @[newEvent];
                    record.bindInfo = bindInfo;
                    NSData *data = [record toJSONData];
                    if (strongSelf.recordScope.managedByReplayStorage) {
                        FTWriteWithAdmission(writer, data, force, ^BOOL{
                            return strongSelf.recordScope.canWrite &&
                                captureTime >= strongSelf.recordScope.storage.latestClearTime &&
                                (!storage || [storage allowsWebRecordAtTimestamp:eventTimestamp]);
                        }, nil);
                    } else {
                        [writer write:data forceNewFile:force];
                    }
                    strongSelf.lastViewID = viewID;
                }];
            }
        } @catch (NSException *exception) {
            FTInnerLogError(@"[Session Replay] EXCEPTION: %@", exception.description);
        }
    });
}
- (void)handleSRSampleRateUpdateMessage{
    [self.recordingCoordinator handleSampleRateUpdate];
}
#pragma mark -- deal web sr local file
- (void)checkLocalFiles:(NSMutableDictionary *)rootNodeDict slotID:(NSString *)slotID{
    @try {
        NSNumber *type = [rootNodeDict valueForKey:@"type"];
        if ([type isEqualToNumber:@4]) {
            NSDictionary *data = [rootNodeDict valueForKey:@"data"];
            NSString *href = [data valueForKey:@"href"];
            if ([href containsString:@"file://"]) {
                [self.needCheckSlots addObject:slotID];
            }
        } else if ([_needCheckSlots containsObject:slotID] && ([type isEqualToNumber:@2] || [type isEqualToNumber:@3])) {
            NSMutableDictionary *data = [self mutableDictionaryFromObject:[rootNodeDict valueForKey:@"data"]];
            if (!data) {
                return;
            }
            rootNodeDict[@"data"] = data;
            if ([type isEqualToNumber:@2]) {
                NSMutableDictionary *node = [self mutableDictionaryFromObject:data[@"node"]];
                if (!node) {
                    return;
                }
                data[@"node"] = node;
                [self addCssTextToHrefWithFileScheme:node slotID:slotID];
            }else{
                NSMutableArray *childNodes = [self mutableArrayFromObject:data[@"adds"]];
                if (childNodes.count>0) {
                    data[@"adds"] = childNodes;
                    for (NSUInteger i = 0; i < childNodes.count; i++) {
                        NSMutableDictionary *childNode = [self mutableDictionaryFromObject:childNodes[i]];
                        if (childNode) {
                            childNodes[i] = childNode;
                            NSMutableDictionary *node = [self mutableDictionaryFromObject:childNode[@"node"]];
                            if (!node) {
                                continue;
                            }
                            childNode[@"node"] = node;
                            [self addCssTextToHrefWithFileScheme:node slotID:slotID];
                        }
                    }
                }
            }
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"[session-replay] checkLocalFiles fail: %@", exception.description);
    }
}
- (void)addCssTextToHrefWithFileScheme:(NSMutableDictionary *)rootNodeDict slotID:(NSString *)slotID {
    if (!rootNodeDict) return;
    
    // 1. Process the current node first (check if it meets the condition that href contains file://)
    [self processSingleNode:rootNodeDict];
    
    // 2. Recursively process the child nodes of the current node (handle nested structures)
    NSMutableArray *childNodes = [self mutableArrayFromObject:rootNodeDict[@"childNodes"]];
    if (childNodes) {
        rootNodeDict[@"childNodes"] = childNodes;
        for (NSUInteger i = 0; i < childNodes.count; i++) {
            NSMutableDictionary *childNode = [self mutableDictionaryFromObject:childNodes[i]];
            if (!childNode) {
                continue;
            }
            childNodes[i] = childNode;
            [self addCssTextToHrefWithFileScheme:childNode slotID:slotID];
        }
    }
}
/// Process a single node (check href and add _cssText)
- (void)processSingleNode:(NSMutableDictionary *)nodeDict {
    if (!nodeDict) return;
    
    // Step 1: First check if the tagName is link; if not, return directly (no subsequent logic processing)
    NSString *nodeTagName = nodeDict[@"tagName"];
    if (!nodeTagName || ![nodeTagName isEqualToString:@"link"]) {
        return; // Not a link node, no need to process href
    }
    
    // Step 2: Get the attributes dictionary of the current node.
    NSMutableDictionary *attributes = [self mutableDictionaryFromObject:nodeDict[@"attributes"]];
    if (!attributes) return; // No attributes dictionary, return directly
    nodeDict[@"attributes"] = attributes;
    
    // Step 3: Check if href exists in attributes and its value contains file://
    id hrefObject = attributes[@"href"];
    if (![hrefObject isKindOfClass:NSString.class]) {
        return;
    }
    NSString *hrefValue = hrefObject;
    if (hrefValue && [hrefValue containsString:@"file://"] && !attributes[@"_cssText"]) {
        // Step 4: Add _cssText:fileDataStr
        NSString *cssPath = [hrefValue stringByReplacingOccurrencesOfString:@"file://" withString:@""];
        NSFileManager *fileManager = [NSFileManager defaultManager];
        if ([fileManager fileExistsAtPath:cssPath]) {
            NSData *fileData = [NSData dataWithContentsOfFile:cssPath];
            NSString *cssString = [[NSString alloc] initWithData:fileData encoding:NSUTF8StringEncoding];
            if (cssString) {
                attributes[@"_cssText"] = cssString;
            }
        }
    }
}
- (NSMutableDictionary *)mutableDictionaryFromObject:(id)object {
    if (![object isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    if ([object isKindOfClass:NSMutableDictionary.class]) {
        return object;
    }
    return [object mutableCopy];
}
- (NSMutableArray *)mutableArrayFromObject:(id)object {
    if (![object isKindOfClass:NSArray.class]) {
        return nil;
    }
    if ([object isKindOfClass:NSMutableArray.class]) {
        return object;
    }
    return [object mutableCopy];
}

- (void)setExternalRecorderActive:(BOOL)active {
    [self.recordingCoordinator setExternalRecorderActive:active];
}

- (void)setExternalRecorderActive:(BOOL)active forOwner:(NSString *)owner {
    [self.recordingCoordinator setExternalRecorderActive:active forOwner:owner];
}

- (NSDictionary<NSString *, id> *)externalContextFromRUMContext:(NSDictionary *)rumContext {
    NSString *applicationID = rumContext[FT_APP_ID];
    NSString *sessionID = rumContext[FT_RUM_KEY_SESSION_ID];
    NSString *viewID = rumContext[FT_KEY_VIEW_ID];
    if (applicationID.length == 0 || sessionID.length == 0 || viewID.length == 0) {
        return nil;
    }
    NSMutableDictionary *context = [@{
        FTSessionReplayRUMContextApplicationIDKey: [applicationID copy],
        FTSessionReplayRUMContextSessionIDKey: [sessionID copy],
        FTSessionReplayRUMContextViewIDKey: [viewID copy],
        FTSessionReplayRUMContextSampledForErrorSessionKey: @([rumContext[FT_RUM_KEY_SAMPLED_FOR_ERROR_SESSION] boolValue]),
    } mutableCopy];
    NSDictionary *bindInfo = rumContext[FT_LINK_RUM_KEYS];
    if ([bindInfo isKindOfClass:NSDictionary.class] && bindInfo.count > 0) {
        context[FTSessionReplayRUMContextGlobalContextKey] = [bindInfo copy];
    }
    return [context copy];
}

- (NSDictionary *)currentExternalRUMContext {
    if (!self.recordScope.canWrite) {
        return nil;
    }
    return [self externalContextFromRUMContext:[self.recordingCoordinator.currentRUMContext copy]];
}

- (void)setExternalHasReplay:(BOOL)hasReplay {
    [self.recordingCoordinator setExternalHasReplay:hasReplay forViewID:self.recordingCoordinator.currentRUMContext[FT_KEY_VIEW_ID]];
}

- (void)setExternalRecordCountForViewID:(NSString *)viewID count:(NSUInteger)count {
    if (viewID.length == 0) {
        return;
    }
    @synchronized (self.externalRecordsCountByViewID) {
        self.externalRecordsCountByViewID[viewID] = @{ FT_RECORDS_COUNT: @(count) };
        [[FTModuleManager sharedInstance] postMessageWithKey:FTMessageKeyRecordsCountByViewID
                                                    message:[self.externalRecordsCountByViewID copy]];
    }
}

- (void)writeExternalSegment:(NSString *)segment viewID:(NSString *)viewID {
    NSTimeInterval captureTime = FTDateUtil.systemUptime;
    if (segment.length == 0 || viewID.length == 0 || !self.recordScope) {
        return;
    }
    NSData *data = [segment dataUsingEncoding:NSUTF8StringEncoding];
    if (data.length == 0) {
        return;
    }
    NSString *capturedViewID = [viewID copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.processorsQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf.recordScope eventWriteContext:^(FTFeatureContext *context, id<FTWriter> writer) {
            if (!context.canWrite) {
                return;
            }
            BOOL force = strongSelf.lastExternalViewID == nil || ![strongSelf.lastExternalViewID isEqualToString:capturedViewID];
            if (strongSelf.recordScope.managedByReplayStorage) {
                FTWriteWithAdmission(writer, data, force, ^BOOL{
                    return captureTime >= strongSelf.recordScope.storage.latestClearTime;
                }, nil);
            } else {
                [writer write:data forceNewFile:force];
            }
            strongSelf.lastExternalViewID = capturedViewID;
            [strongSelf.recordingCoordinator setExternalHasReplay:YES forViewID:capturedViewID];
        }];
    });
}

- (NSString *)saveExternalImageResourceData:(NSData *)data mimeType:(NSString *)mimeType {
    NSTimeInterval captureTime = FTDateUtil.systemUptime;
    NSDictionary *rumContext = [self.recordingCoordinator.currentRUMContext copy];
    NSDictionary *candidateBindInfo = rumContext[FT_LINK_RUM_KEYS];
    NSMutableDictionary *filteredBindInfo = [NSMutableDictionary new];
    if ([candidateBindInfo isKindOfClass:NSDictionary.class]) {
        for (id key in self.config.enableLinkRUMKeys) {
            if ([key isKindOfClass:NSString.class] && candidateBindInfo[key]) {
                filteredBindInfo[key] = candidateBindInfo[key];
            }
        }
    }
    __weak typeof(self) weakSelf = self;
    return [self enqueueExternalImageData:data mimeType:mimeType applicationID:rumContext[FT_APP_ID]
                                 bindInfo:filteredBindInfo captureTime:captureTime admission:^BOOL{
        return weakSelf.resourceScope.canWrite;
    }];
}

// The caller needs a content identifier for its wireframe, independent of file I/O.
- (NSString *)enqueueExternalImageData:(NSData *)data
                             mimeType:(NSString *)mimeType
                        applicationID:(NSString *)applicationID
                             bindInfo:(NSDictionary *)bindInfo
                          captureTime:(NSTimeInterval)captureTime
                            admission:(BOOL (^)(void))admission {
    id<FTResourcesWriting> writer = self.externalResourceWriter;
    if (![data isKindOfClass:NSData.class] || !data.length ||
        ![mimeType isKindOfClass:NSString.class] || !mimeType.length ||
        !applicationID.length || !admission || !admission() ||
        ![writer respondsToSelector:@selector(writeAdmittedResource:admission:completion:)]) return nil;

    FTEnrichedResource *resource = [FTEnrichedResource new];
    resource.captureTime = captureTime;
    resource.data = [data copy];
    resource.identifier = [self externalResourceIdentifierForData:resource.data];
    if (!resource.identifier.length) return nil;
    resource.mimeType = [mimeType copy];
    resource.appId = [applicationID copy];
    resource.bindInfo = [bindInfo copy];
    dispatch_async(self.processorsQueue, ^{
        [writer writeAdmittedResource:resource admission:admission completion:^(BOOL persisted) {}];
    });
    return resource.identifier;
}

- (NSString *)externalResourceIdentifierForData:(NSData *)data {
    if (data.length > UINT32_MAX) {
        return nil;
    }
    unsigned char digest[CC_MD5_DIGEST_LENGTH];
    CC_MD5(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *identifier = [NSMutableString stringWithCapacity:CC_MD5_DIGEST_LENGTH * 2];
    for (NSUInteger index = 0; index < CC_MD5_DIGEST_LENGTH; index++) {
        [identifier appendFormat:@"%02x", digest[index]];
    }
    return identifier;
}

#pragma mark =========== FTSRWebTrackingProtocol ============
-(NSString *)getSessionReplayPrivacyLevel{
    if (self.config.touchPrivacy == FTTouchPrivacyLevelShow) {
        if (self.config.textAndInputPrivacy == FTTextAndInputPrivacyLevelMaskSensitiveInputs) {
            return @"allow";
        }else if (self.config.textAndInputPrivacy == FTTextAndInputPrivacyLevelMaskAllInputs){
            return @"mask-user-input";
        }
    }
    return @"mask";
}
-(void)dealloc{
    [[FTModuleManager sharedInstance] removeMessageReceiver:self];
    FTInnerLogDebug(@"[session-replay] SessionReplayFeature dealloc");
}
@end

#endif
