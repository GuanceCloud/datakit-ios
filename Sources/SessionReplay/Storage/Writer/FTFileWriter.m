//
//  FTFileWriter.m
//  SessionReplay
//
//  Created by hulilei on 2024/6/25.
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

#import "FTFileWriter.h"
#import "FTDiagnosticsBridge.h"
#import "FTFilesOrchestrator.h"
#import "FTTLV.h"
#import "FTFile.h"
#import "FTSRBaseFrame.h"
#import "FTSessionReplayCoreImports.h"
#import "FTProcessSuddenTerminationControl.h"
@interface FTFileWriter()
@property (nonatomic, strong) id<FTFilesOrchestratorType> orchestrator;
@property (nonatomic, strong) dispatch_queue_t queue;
@end
@implementation FTFileWriter
-(instancetype)initWithOrchestrator:(id<FTFilesOrchestratorType>)orchestrator queue:(dispatch_queue_t)queue{
    self = [super init];
    if(self){
        _orchestrator = orchestrator;
        _queue = queue;
    }
    return self;
}
-(void)write:(NSData *)datas{
    [self write:datas forceNewFile:NO];
}
- (void)write:(NSData *)datas forceNewFile:(BOOL)force {
    [self writeAdmittedData:datas forceNewFile:force admission:nil completion:nil];
}
- (void)writeAdmittedData:(NSData *)datas forceNewFile:(BOOL)force
               admission:(BOOL (^)(void))admission completion:(void (^)(BOOL))completion {
    NSData *ownedData = [datas copy];
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.queue operation:^{
        BOOL appended = [self appendData:ownedData forceNewFile:force admission:admission];
        if (completion) completion(appended);
    }];
}

- (BOOL)appendData:(NSData *)ownedData forceNewFile:(BOOL)force admission:(BOOL (^)(void))admission {
    @try {
        if (admission && !admission()) return NO;
        FTTLV *tlv = [[FTTLV alloc]initWithType:1 value:ownedData];
        NSData *data = [tlv serialize];
        if (!data) {
            [FTDiagnosticsBridge record:@"discard" channel:@"replay" count:1 bytes:ownedData.length reason:@"item_size_limit"];
            FTInnerLogWarning(@"[Session Replay] Dropping oversized replay data.");
            return NO;
        }
        id<FTWritableFile> file = [self.orchestrator getWritableFile:data.length forceNewFile:force];
        if (!file || (admission && !admission())) return NO;
        if ([file respondsToSelector:@selector(appendWithResult:)]) {
            return [file appendWithResult:data];
        }
        if (!admission) {
            [file append:data];
            return YES;
        }
    } @catch (NSException *exception) {
        FTInnerLogError(@"[Session Replay] EXCEPTION: %@", exception.description);
    }
    return NO;
}
@end

#endif
