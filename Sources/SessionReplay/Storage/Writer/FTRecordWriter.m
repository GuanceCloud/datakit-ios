//
//  FTRecordWriter.m
//  SessionReplay
//
//  Created by hulilei on 2026/6/4.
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

#import "FTRecordWriter.h"
#import "FTFileWriter.h"
#import "FTFeatureScope.h"

@interface FTRecordWriter()
@property (nonatomic, strong) FTFeatureScope *featureScope;
@end

@implementation FTRecordWriter

- (instancetype)initWithFeatureScope:(FTFeatureScope *)featureScope{
    self = [super init];
    if(self){
        _featureScope = featureScope;
    }
    return self;
}

- (BOOL)isErrorSampled{
    return self.featureScope.isErrorSampled;
}

- (void)write:(NSData *)data{
    [self write:data forceNewFile:NO];
}

- (BOOL)nativeBaselineMissing {
    FTFeatureStorage *storage = self.featureScope.storage;
    return storage.nativeBaselineMissing || (storage.clearInProgress && storage.clearInProgress());
}

- (void)write:(NSData *)data forceNewFile:(BOOL)force{
    [self write:data forceNewFile:force captureTime:0 baseline:^{ return data; }];
}

- (NSTimeInterval)latestClearTime {
    return self.featureScope.storage.latestClearTime;
}

- (void)write:(NSData *)data forceNewFile:(BOOL)force captureTime:(NSTimeInterval)captureTime
     baseline:(NSData *(^)(void))baseline {
    [self.featureScope eventWriteContext:^(__unused FTFeatureContext *context, id<FTWriter> writer) {
        if ([writer respondsToSelector:@selector(writeNativeData:forceNewFile:admission:baseline:)]) {
            [writer writeNativeData:data forceNewFile:force admission:^BOOL{
                return captureTime == 0 || captureTime >= self.latestClearTime;
            } baseline:baseline];
        } else if (data.length) {
            [writer write:data forceNewFile:force];
        }
    }];
}

@end

#endif
