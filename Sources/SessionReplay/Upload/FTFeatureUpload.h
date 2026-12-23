//
//  FTFeatureUpload.h
//  SessionReplay
//
//  Created by hulilei on 2023/1/11.
//
//  Copyright 2023 Shanghai Guance Information Technology Co., Ltd.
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

#import <TargetConditionals.h>
#if TARGET_OS_IOS || TARGET_OS_OSX

#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

@protocol FTReader,FTFeatureRequestBuilder,FTDataStore,FTCacheWriter;
@class FTPerformancePreset, FTResourceAvailabilityStore;
@interface FTFeatureUpload : NSObject
@property (atomic, copy, nullable) dispatch_block_t storageMaintenance;
@property (nonatomic, assign) int maxBatchesPerUpload;
- (void)cancel;


+(FTFeatureUpload *)createWithFeatureName:(NSString *)featureName
                               fileReader:(id<FTReader>)fileReader
                              cacheWriter:(id<FTCacheWriter>)cacheWriter
                           requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
                      maxBatchesPerUpload:(int)maxBatchesPerUpload
                              performance:(FTPerformancePreset *)performance
                                  context:(NSDictionary *)context
                resourceAvailabilityStore:(nullable FTResourceAvailabilityStore *)resourceAvailabilityStore;

-(instancetype)initWithFeatureName:(NSString *)featureName
                        fileReader:(id<FTReader>)fileReader
                       cacheWriter:(id<FTCacheWriter>)cacheWriter
                    requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
               maxBatchesPerUpload:(int)maxBatchesPerUpload
                       performance:(FTPerformancePreset *)performance
                           context:(NSDictionary *)context;

@end

@interface FTImageFeatureUpload : FTFeatureUpload
- (instancetype)initWithFeatureName:(NSString *)featureName
                         fileReader:(id<FTReader>)fileReader
                        cacheWriter:(id<FTCacheWriter>)cacheWriter
                     requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
                maxBatchesPerUpload:(int)maxBatchesPerUpload
                        performance:(FTPerformancePreset *)performance
                            context:(NSDictionary *)context
          resourceAvailabilityStore:(nullable FTResourceAvailabilityStore *)resourceAvailabilityStore;
@end
NS_ASSUME_NONNULL_END

#endif
