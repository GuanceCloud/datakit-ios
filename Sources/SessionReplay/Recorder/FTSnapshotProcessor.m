//
//  FTSnapshotProcessor.m
//  SessionReplay
//
//  Created by hulilei on 2024/6/12.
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

#import "FTSnapshotProcessor.h"
#import "FTViewTreeSnapshot.h"
#import "FTViewTreeSnapshotBuilder.h"
#import "FTViewAttributes.h"
#import "FTViewAttributes.h"
#import "FTSRWireframe.h"
#import "FTSRNodeWireframesBuilder.h"
#import "FTSessionReplayCoreImports.h"
#import "FTSRRecord.h"
#import "FTNodesFlattener.h"
#import "FTFileWriter.h"
#import "FTSRUtils.h"
#import "FTTouchSnapshot.h"
#import "FTSessionReplayWireframesBuilder.h"
#import "FTWKWebViewHandler+SessionReplay.h"
#import "FTResourceProcessor.h"
#import "FTRecordWriter.h"
NSTimeInterval const kFullSnapshotInterval = 20.0;

static NSArray<FTSRRecord> *FTNativeBaseline(FTSRMetaRecord *meta, long long timestamp, NSArray<FTSRWireframe> *frames) {
    FTSRFocusRecord *focus = [[FTSRFocusRecord alloc] initWithTimestamp:timestamp];
    focus.hasFocus = YES;
    FTSRFullSnapshotRecord *full = [[FTSRFullSnapshotRecord alloc] initWithTimestamp:timestamp];
    full.wireframes = frames;
    return (NSArray<FTSRRecord> *)@[meta, focus, full];
}

@interface FTSnapshotProcessor()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) FTRecordWriter *recordWriter;
/// Record basic data of the previous page to determine if it's a new page
@property (nonatomic, strong) FTViewTreeSnapshot *lastSnapshot;
@property (nonatomic, assign) CFTimeInterval lastSnapshotTimestamp;
/// Used to compare incremental data
@property (nonatomic, strong) NSArray<FTSRWireframe *> *lastSRWireframes;
@property (nonatomic, strong) FTNodesFlattener *flattener;
@property (nonatomic, strong) NSMutableDictionary *recordsCountByViewID;
@property (nonatomic, strong) NSDictionary *lastBindInfo;
@property (nonatomic, strong) FTResourceProcessor *resourceProcessor;
@property (nonatomic, assign) BOOL forceFullSnapshotPending;
@end
@implementation FTSnapshotProcessor
-(instancetype)initWithQueue:(dispatch_queue_t)queue recordWriter:(FTRecordWriter *)recordWriter resourceProcessor:(FTResourceProcessor *)resourceProcessor{
    self = [super init];
    if(self){
        _queue = queue;
        _recordWriter = recordWriter;
        _flattener = [[FTNodesFlattener alloc]init];
        _recordsCountByViewID = [NSMutableDictionary new];
        _resourceProcessor = resourceProcessor;
    }
    return self;
}
- (void)process:(FTViewTreeSnapshot *)viewTreeSnapshot touchSnapshot:(FTTouchSnapshot *)touchSnapshot{
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.queue, ^{
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf processSync:viewTreeSnapshot touchSnapshot:touchSnapshot];
    });
}
- (void)forceFullSnapshot{
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.queue, ^{
        weakSelf.forceFullSnapshotPending = YES;
    });
}
- (void)processSync:(FTViewTreeSnapshot *)viewTreeSnapshot touchSnapshot:(FTTouchSnapshot *)touchSnapshot{
    @try {
        FTSessionReplayWireframesBuilder *srBuilder = [[FTSessionReplayWireframesBuilder alloc]initWithResources:@[] webViewSlotIDs:viewTreeSnapshot.webViewSlotIDs];
        NSMutableArray<FTSRWireframe> *wireframes = (NSMutableArray<FTSRWireframe>*)[[NSMutableArray alloc]init];
        NSArray<id <FTSRNodeWireframesBuilder>> *nodes = [self.flattener flattenNodes:viewTreeSnapshot];
        for (id<FTSRNodeWireframesBuilder> builder in nodes) {
            FTHeatmapIdentifier *heatmapIdentifier = nil;
            if ([builder respondsToSelector:@selector(heatmapIdentifier)]) {
                heatmapIdentifier = builder.heatmapIdentifier;
            }
            srBuilder.heatmapIdentifier = heatmapIdentifier;
            NSArray<FTSRWireframe *> *builtWireframes = [builder buildWireframesWithBuilder:srBuilder];
            if (heatmapIdentifier) {
                for (FTSRWireframe *wireframe in builtWireframes) {
                    wireframe.permanentId = heatmapIdentifier.rawValue;
                }
            }
            [wireframes addObjectsFromArray:builtWireframes];
        }
        srBuilder.heatmapIdentifier = nil;
        // -hiddenWebViewSlotIDs methods must all after all nodes call [builder buildWireframesWithBuilder:srBuilder]
        [[FTWKWebViewHandler sharedInstance] setHiddenSlotIds:[srBuilder hiddenWebViewSlotIDs]];
        NSArray<FTSRWireframe*> *hiddenWebs = [srBuilder hiddenWebViewWireframes];
        if(hiddenWebs.count>0){
            [wireframes insertObjects:hiddenWebs atIndexes:[[NSIndexSet alloc] initWithIndexesInRange:NSMakeRange(0, hiddenWebs.count)]];
        }
        // 2.Convert data to storage required format
        NSMutableArray<FTSRRecord> *records =(NSMutableArray<FTSRRecord>*)[[NSMutableArray alloc]init];
        // 3.Determine if it's new addition or new View
        BOOL isNewView = self.lastSnapshot == nil || self.lastSnapshot.context.sessionID != viewTreeSnapshot.context.sessionID || self.lastSnapshot.context.viewID != viewTreeSnapshot.context.viewID;
        BOOL needFullSnapOnLinkRumKeysBind = [self needFullSnapOnLinkRumKeysBind:[srBuilder linkRumKeysInfo] context:viewTreeSnapshot.context];
        // when enable sessionErrorSampled
        BOOL isTimeForFullSnapshot = [self isTimeForFullSnapshot:isNewView];
        BOOL forceFullSnapshot = self.forceFullSnapshotPending;
        self.forceFullSnapshotPending = NO;
        BOOL fullSnapshotRequired = isNewView || needFullSnapOnLinkRumKeysBind || isTimeForFullSnapshot || forceFullSnapshot;
        
        // 3.1.New view full save
        if (fullSnapshotRequired){
            FTSRMetaRecord *meta = [[FTSRMetaRecord alloc] initWithViewTreeSnapshot:viewTreeSnapshot];
            [records addObjectsFromArray:FTNativeBaseline(meta, [viewTreeSnapshot.context.date ft_millisecondTimeStamp], wireframes)];
            [[FTWKWebViewHandler sharedInstance] takeSubsequentFullSnapshot];
        }else if(self.lastSRWireframes == nil){
            //3.2 Has lastSnapshot, but no wireframe collected
            FTSRFullSnapshotRecord *fullRecord = [[FTSRFullSnapshotRecord alloc]initWithTimestamp:[viewTreeSnapshot.context.date ft_millisecondTimeStamp]];
            fullRecord.wireframes = wireframes;
            [records addObject:fullRecord];
        }else{
            // 3.3.1.View already exists, perform incremental judgment, algorithm comparison, get increment, decrement, update
            MutationData *mutation = [[MutationData alloc]init];
            NSError *error = nil;
            BOOL success = [mutation createIncrementalSnapshotRecords:wireframes lastWireframes:self.lastSRWireframes error:&error];
            // 3.3.2.If exception occurs during incremental judgment, don't do incremental processing, add a FullSnapshotRecord
            if(!success && error){
                FTSRFullSnapshotRecord *fullRecord = [[FTSRFullSnapshotRecord alloc]initWithTimestamp:[viewTreeSnapshot.context.date ft_millisecondTimeStamp]];
                fullRecord.wireframes = wireframes;
                [records addObject:fullRecord];
            }else if(!mutation.isEmpty){
                FTSRIncrementalSnapshotRecord *mutationRecord = [[FTSRIncrementalSnapshotRecord alloc]initWithData:mutation timestamp:[viewTreeSnapshot.date ft_millisecondTimeStamp]];
                [records addObject:mutationRecord];
            }
            // 3.3.3.Whether page size changes, landscape/portrait switching
            if(FTCGSizeAspectRatio(self.lastSnapshot.viewportSize) != FTCGSizeAspectRatio(viewTreeSnapshot.viewportSize)){
                ViewportResizeData *viewport = [[ViewportResizeData alloc]initWithViewportSize:viewTreeSnapshot.viewportSize];
                FTSRIncrementalSnapshotRecord *viewportRecord = [[FTSRIncrementalSnapshotRecord alloc]initWithData:viewport timestamp:[viewTreeSnapshot.date ft_millisecondTimeStamp]];
                [records addObject:viewportRecord];
            }
        }
        NSUInteger pointerStart = records.count;
        // 4.Treat touches as incremental addition
        NSTimeInterval captureTime = viewTreeSnapshot.captureTime;
        NSTimeInterval clearTime = self.recordWriter.latestClearTime;
        if (touchSnapshot!=nil){
            long long pointerTimestamp = touchSnapshot.timestamp;
            for (FTTouchCircle *touch in touchSnapshot.touches) {
                if (touch.captureTime < clearTime) continue;
                // Keep the oldest included input so a later clear can still
                // reject the batch before append, including baseline fallback.
                if (touch.captureTime > 0) captureTime = MIN(captureTime, touch.captureTime);
                if (records.count == pointerStart) pointerTimestamp = touch.timestamp;
                PointerInteractionData *pointer = [[PointerInteractionData alloc]initWithTouch:touch];
                FTSRIncrementalSnapshotRecord *pointerRecord = [[FTSRIncrementalSnapshotRecord alloc]initWithData:pointer timestamp:pointerTimestamp];
                [records addObject:pointerRecord];
            }
        }
        // 5.Data writing
        if (records.count || self.recordWriter.nativeBaselineMissing) {
            FTEnrichedRecord *fullRecord = [[FTEnrichedRecord alloc]initWithContext:viewTreeSnapshot.context records:records];
            fullRecord.bindInfo = self.lastBindInfo;
            fullRecord.webViewSlotIDs = viewTreeSnapshot.webViewSlotIDs.count>0? viewTreeSnapshot.webViewSlotIDs.allObjects:nil;
            // 5.1. Synchronize page collection status to RUM-View
            if (records.count) [self trackRecord:fullRecord];
            // 5.2. Write data to file
            NSData *data = records.count ? [fullRecord toJSONData] : nil;
            if (data || !records.count) {
                if (fullSnapshotRequired) {
                    [self.recordWriter write:data forceNewFile:isNewView captureTime:captureTime baseline:^{ return data; }];
                } else {
                    // Keep only this frame's masked wireframes and pointers in flight. Never retain
                    // the view tree or replay a rejected event. Encode a replacement only on loss.
                    FTSRMetaRecord *meta = [[FTSRMetaRecord alloc] initWithViewTreeSnapshot:viewTreeSnapshot];
                    long long timestamp = [viewTreeSnapshot.context.date ft_millisecondTimeStamp];
                    NSArray *pointers = [records subarrayWithRange:NSMakeRange(pointerStart, records.count - pointerStart)];
                    NSArray<FTSRWireframe> *frames = [wireframes copy];
                    FTEnrichedRecord *replacement = [[FTEnrichedRecord alloc] initWithContext:viewTreeSnapshot.context
                                                                                      records:(NSArray<FTSRRecord> *)pointers];
                    replacement.bindInfo = [fullRecord.bindInfo copy];
                    replacement.webViewSlotIDs = fullRecord.webViewSlotIDs;
                    [self.recordWriter write:data forceNewFile:NO captureTime:captureTime baseline:^NSData *{
                        NSArray *base = FTNativeBaseline(meta, timestamp, frames);
                        replacement.records = (NSArray<FTSRRecord> *)[base arrayByAddingObjectsFromArray:pointers];
                        return [replacement toJSONData];
                    }];
                }
                // 6.Record current data for comparison with next data
                self.lastSnapshot = viewTreeSnapshot;
                self.lastSRWireframes = wireframes;
            }else{
                self.lastSRWireframes = nil;
                FTInnerLogError(@"[Session Replay] Snapshot Records to Json Data error");
            }
        }
        [self.resourceProcessor process:srBuilder.resources context:viewTreeSnapshot.context captureTime:viewTreeSnapshot.captureTime];

        if (isTimeForFullSnapshot) {
            [[FTWKWebViewHandler sharedInstance] takeSubsequentFullSnapshot];
        }
    } @catch (NSException *exception) {
        self.lastSRWireframes = nil;
        FTInnerLogError(@"[Session Replay] EXCEPTION: %@", exception.description);
    }
}
- (void)trackRecord:(FTEnrichedRecord *)record{
    NSString *key = record.viewID;
    NSDictionary *existingValue = [self.recordsCountByViewID valueForKey:key];
    NSUInteger count = record.records.count;
    if(existingValue!=nil){
        count = [existingValue[FT_RECORDS_COUNT] integerValue] + count;
    }
    self.recordsCountByViewID[key] = @{
        FT_RECORDS_COUNT:@(count),
    };
    [[FTModuleManager sharedInstance] postMessageWithKey:FTMessageKeyRecordsCountByViewID message:[self.recordsCountByViewID copy]];
}
#pragma mark ===== sessionErrorSampled =====
- (BOOL)isTimeForFullSnapshot:(BOOL)isNewView{
    if(self.recordWriter.isErrorSampled){
        CFTimeInterval currentTime = CACurrentMediaTime();
        if (isNewView) {
            self.lastSnapshotTimestamp = currentTime;
            return YES;
        }else if(currentTime - self.lastSnapshotTimestamp >= kFullSnapshotInterval) {
            self.lastSnapshotTimestamp = currentTime;
            return YES;
        }
    }
    return NO;
}
#pragma mark ===== bindinfo =====
- (BOOL)needFullSnapOnLinkRumKeysBind:(NSDictionary *)webLinkRumKeysInfo context:(FTSRContext *)context {
    // linkRumKeys
    NSDictionary *web = webLinkRumKeysInfo?:@{};
    NSDictionary *native = context.bindInfo?:@{};
    NSMutableDictionary *bindInfo = [NSMutableDictionary dictionaryWithDictionary:native];
    [bindInfo addEntriesFromDictionary:web];
    if (![[NSSet setWithArray:web.allKeys] isSubsetOfSet:[NSSet setWithArray:native.allKeys]]) {
        [[FTWKWebViewHandler sharedInstance] bindInfo:webLinkRumKeysInfo viewId:context.viewID];
    }
   
    BOOL need = bindInfo.count>0?![bindInfo isEqualToDictionary:self.lastBindInfo] : NO;
    self.lastBindInfo = bindInfo;
    return need;
}
@end

#endif
