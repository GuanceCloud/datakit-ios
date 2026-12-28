//
//  FTResourceProcessor.m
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

#import "FTResourceProcessor.h"
#import "FTSRNodeWireframesBuilder.h"
#import "FTSRRecord.h"
#import "FTViewAttributes.h"
#import "FTFileWriter.h"
#import "FTResourcesWriter.h"
#import "FTSessionReplayCoreImports.h"

@interface FTResourceProcessor()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) id<FTResourcesWriting> resourceWriter;
@end
@implementation FTResourceProcessor
- (instancetype)initWithQueue:(dispatch_queue_t)queue resourceWriter:(id<FTResourcesWriting>)resourceWriter{
    self = [super init];
    if(self){
        _queue = queue;
        _resourceWriter = resourceWriter;
    }
    return self;
}
- (void)process:(NSArray<id<FTSRResource>> *)resources context:(FTSRContext *)context captureTime:(NSTimeInterval)captureTime {
    if (!resources.count) return;
    NSArray *batch = [resources copy];
    NSString *appId = [context.applicationID copy];
    NSDictionary *tags = [context.bindInfo copy];
    dispatch_async(self.queue, ^{
        @try {
            // All images in this batch share one app and tag context. Keep only successful encodes.
            NSMutableDictionary<NSString *, FTEnrichedResource *> *encoded = [NSMutableDictionary new];
            BOOL canCheck = [self.resourceWriter respondsToSelector:@selector(canSkipEncodingResource:)];
            for (id<FTSRResource> image in batch) {
                NSString *identifier = [image calculateIdentifier];
                if (!identifier.length || encoded[identifier]) continue;
                FTEnrichedResource *resource = [FTEnrichedResource new];
                resource.identifier = identifier;
                resource.captureTime = captureTime;
                resource.appId = appId;
                resource.mimeType = image.mimeType;
                resource.bindInfo = tags;
                if (canCheck && [self.resourceWriter canSkipEncodingResource:resource]) continue;
                resource.data = [image calculateData];
                if (resource.data.length) encoded[identifier] = resource;
            }
            if (encoded.count) [self.resourceWriter write:encoded.allValues];
        } @catch (NSException *exception) {
            FTInnerLogError(@"[Session Replay] Failed to process image resources.");
        }
    });
}
@end

#endif
