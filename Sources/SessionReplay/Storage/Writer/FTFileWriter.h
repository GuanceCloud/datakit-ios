//
//  FTFileWriter.h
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

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@protocol FTAbstractJSONModelProtocol,FTFilesOrchestratorType;
@protocol FTWriter <NSObject>
- (void)write:(NSData *)datas;
- (void)write:(NSData *)datas forceNewFile:(BOOL)update;
@optional
/// Only for native frames. Build the current frame's baseline on the file queue if a prior write was lost.
- (void)writeNativeData:(nullable NSData *)data forceNewFile:(BOOL)force
              admission:(nullable BOOL (^)(void))admission
               baseline:(NSData * _Nullable (^)(void))baseline;
/// Internal guarded route. Completion reports append success, not upload success.
- (void)writeAdmittedData:(NSData *)data forceNewFile:(BOOL)force
               admission:(nullable BOOL (^)(void))admission
              completion:(nullable void (^)(BOOL appended))completion;

@end
/// Unknown/custom writers cannot silently discard a required late admission.
static inline void FTWriteWithAdmission(id<FTWriter> writer, NSData *data, BOOL force,
                                       BOOL (^admission)(void), void (^ _Nullable completion)(BOOL)) {
    if ([writer respondsToSelector:@selector(writeAdmittedData:forceNewFile:admission:completion:)]) {
        [writer writeAdmittedData:data forceNewFile:force admission:admission completion:completion];
    } else if (completion) {
        completion(NO);
    }
}
@protocol FTCacheWriter <NSObject,FTWriter>
- (void)active;
- (void)inactive;
- (void)cleanup;
@end
@interface FTFileWriter : NSObject<FTWriter>
-(instancetype)initWithOrchestrator:(id<FTFilesOrchestratorType>)orchestrator queue:(dispatch_queue_t)queue;
/// Last successful batch boundary for this writer. Owned by the file queue.
@property (nonatomic, assign) NSUInteger errorRevision;
/// Only for a storage transaction already running on the writer's file queue.
- (BOOL)appendData:(NSData *)data forceNewFile:(BOOL)force admission:(nullable BOOL (^)(void))admission;
@end

NS_ASSUME_NONNULL_END

#endif
