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
- (void)write:(NSData *)datas forceNewFile:(BOOL)force{
    [FTProcessSuddenTerminationControl.sharedControl enqueueOnQueue:self.queue operation:^{
        @try {
            NSData *data = datas;
            FTTLV *tlv = [[FTTLV alloc]initWithType:1 value:data];
            data = [tlv serialize];
            if (!data) {
                [FTDiagnosticsBridge record:@"discard" channel:@"replay" count:1 bytes:datas.length reason:@"item_size_limit"];
                FTInnerLogWarning(@"[Session Replay] Dropping data: payload size %llu bytes exceeds the maximum allowed size of %llu bytes.",
                                  (unsigned long long)datas.length,
                                  (unsigned long long)FT_MAX_DATA_LENGTH);
                return;
            }
            long long fileSize = data.length;
            id<FTWritableFile> file = [self.orchestrator getWritableFile:fileSize forceNewFile:force];
            [file append:data];
        } @catch (NSException *exception) {
            FTInnerLogError(@"[Session Replay] EXCEPTION: %@", exception.description);
        }
    }];
}
@end

#endif
