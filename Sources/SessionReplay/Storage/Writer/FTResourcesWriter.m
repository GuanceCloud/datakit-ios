//
//  FTResourcesWriter.m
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

#import "FTResourcesWriter.h"
#import "FTSRRecord.h"
#import "FTFileWriter.h"
#import "FTFeatureScope.h"

static BOOL FTAdmitResource(BOOL (^admission)(void)) {
    @try { return admission && admission(); }
    @catch (NSException *exception) { return NO; }
}

@implementation FTResourcesWriter {
    FTFeatureScope *_featureScope;
    BOOL _externalImages;
}

- (instancetype)initWithFeatureScope:(FTFeatureScope *)featureScope {
    self = [super init];
    if (self) _featureScope = featureScope;
    return self;
}

- (instancetype)initForExternalImagesWithFeatureScope:(FTFeatureScope *)featureScope {
    self = [self initWithFeatureScope:featureScope];
    if (self) _externalImages = YES;
    return self;
}

- (BOOL)canSkipEncodingResource:(FTEnrichedResource *)resource {
    if (!_featureScope.canWrite) return YES;
    NSString *identifier = resource.availabilityIdentifier;
    return identifier && [_featureScope.storage containsResource:identifier sampleState:_featureScope.sampleState];
}

- (void)write:(NSArray<FTEnrichedResource *> *)resources {
    for (FTEnrichedResource *resource in resources) {
        [self writeAdmittedResource:resource admission:^BOOL{ return YES; } completion:^(BOOL persisted) {}];
    }
}

- (void)writeAdmittedResource:(FTEnrichedResource *)resource
                   admission:(BOOL (^)(void))admission
                  completion:(void (^)(BOOL))completion {
    if (!FTAdmitResource(admission) || !resource.appId.length || !resource.identifier.length ||
        !resource.mimeType.length || !resource.data.length) {
        completion(NO);
        return;
    }
    // Freeze bytes and upload context together before crossing queues.
    NSData *data;
    NSString *identifier;
    @try {
        identifier = resource.availabilityIdentifier;
        data = [resource toJSONData];
    } @catch (NSException *exception) {
        completion(NO);
        return;
    }
    if (!data.length) { completion(NO); return; }

    NSTimeInterval captureTime = resource.captureTime;
    FTFeatureScope *scope = _featureScope;
    BOOL externalImages = _externalImages;
    [scope eventWriteContext:^(FTFeatureContext *context, id<FTWriter> writer) {
        if (!context.canWrite || !FTAdmitResource(admission)) { completion(NO); return; }
        if (externalImages && context.sampleState == FTRecordingSampleStateError) {
            writer = [scope.storage writerForSampleState:FTRecordingSampleStateNormal];
        }
        [scope.storage writeResourceData:data identifier:identifier writer:writer sampleState:context.sampleState
            admission:^BOOL{
                // External images use the ordinary resource directory in both sampled states.
                if (captureTime > 0 && captureTime < scope.storage.latestClearTime) return NO;
                return scope.canWrite && (externalImages || scope.sampleState == context.sampleState) &&
                    FTAdmitResource(admission);
            } completion:^(BOOL persisted) {
                [scope enqueueContextOperation:^(FTFeatureContext *currentContext) {
                    completion(persisted && currentContext.canWrite && FTAdmitResource(admission));
                }];
            }];
    }];
}
@end

#endif
