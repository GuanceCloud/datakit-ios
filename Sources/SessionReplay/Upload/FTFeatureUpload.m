//
//  FTFeatureUpload.m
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

#import "FTDiagnosticsBridge.h"
#import <TargetConditionals.h>
#if TARGET_OS_IOS || TARGET_OS_OSX

#import "FTFeatureUpload.h"
#import "FTSessionReplayCoreImports.h"
#import "FTResourceRequest.h"
#import "FTReader.h"
#import "FTFeatureRequestBuilder.h"
#import "FTPerformancePreset.h"
#import "FTDataUploadDelay.h"
#import <pthread.h>
#import "FTTLV.h"
#import "FTFile.h"
#import "FTUploadConditions.h"
#import "FTSegmentJSON.h"
#import "FTSegmentRequest.h"
#import "FTDataStore.h"
#import "FTFileWriter.h"
#import "FTResourceCheckRequest.h"
#import "FTSRRecord.h"
#import "FTUploadStatus.h"
#import "FTReplayStorage.h"

static NSString * const FTReplayAssetsTagsKey = @"tags";

@interface FTFeatureUpload(){
    pthread_rwlock_t _readWorkLock;
    pthread_rwlock_t _uploadWorkLock;
}
@property (nonatomic, strong) FTHTTPClient *httpClient;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, copy) dispatch_block_t readWork;
@property (nonatomic, copy) dispatch_block_t uploadWork;
@property (nonatomic, strong) id<FTReader> fileReader;
@property (nonatomic, strong) id<FTCacheWriter> cacheWriter;
@property (nonatomic, strong) id<FTFeatureRequestBuilder> requestBuilder;
@property (nonatomic, strong) FTPerformancePreset *performance;
@property (nonatomic, strong) FTDataUploadDelay *delay;
@property (nonatomic, strong) FTUploadConditions *uploadConditions;
@property (nonatomic, strong) NSDictionary *context;
@property (nonatomic, copy) NSString *featureName;
@property (nonatomic, strong) FTUploadStatus *lastUploadStatus;
@property (atomic, assign) BOOL cancelled;
// The serial upload queue owns retry progress until each file succeeds.
@property (nonatomic, copy) NSString *uploadingFileKey;
// Files should contain one view ID each. If a file contains several, this safeguard
// prevents retries from resending groups that the server has already accepted.
// Remove this tracking once a single request can carry multiple view IDs.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *acceptedSegmentGroups;

@end
@implementation FTFeatureUpload
@synthesize readWork = _readWork;
@synthesize uploadWork = _uploadWork;
+(FTFeatureUpload *)createWithFeatureName:(NSString *)featureName
                               fileReader:(id<FTReader>)fileReader
                              cacheWriter:(id<FTCacheWriter>)cacheWriter
                           requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
                      maxBatchesPerUpload:(int)maxBatchesPerUpload
                              performance:(FTPerformancePreset *)performance
                                  context:(NSDictionary *)context
                resourceAvailabilityStore:(FTResourceAvailabilityStore *)resourceAvailabilityStore {
    if ([featureName isEqualToString:@"session-replay-resources"]) {
        return [[FTImageFeatureUpload alloc] initWithFeatureName:featureName fileReader:fileReader cacheWriter:cacheWriter
            requestBuilder:requestBuilder maxBatchesPerUpload:maxBatchesPerUpload performance:performance context:context
            resourceAvailabilityStore:resourceAvailabilityStore];
    }else{
        return [[FTFeatureUpload alloc]initWithFeatureName:featureName fileReader:fileReader cacheWriter:cacheWriter requestBuilder:requestBuilder maxBatchesPerUpload:maxBatchesPerUpload performance:performance context:context];
    }
}
-(instancetype)initWithFeatureName:(NSString *)featureName
                        fileReader:(id<FTReader>)fileReader
                       cacheWriter:(id<FTCacheWriter>)cacheWriter
                    requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
               maxBatchesPerUpload:(int)maxBatchesPerUpload
                       performance:(FTPerformancePreset *)performance
                           context:(nonnull NSDictionary *)context
{
    return [self initWithFeatureName:featureName fileReader:fileReader cacheWriter:cacheWriter requestBuilder:requestBuilder
        maxBatchesPerUpload:maxBatchesPerUpload performance:performance context:context startImmediately:YES];
}

- (instancetype)initWithFeatureName:(NSString *)featureName
                         fileReader:(id<FTReader>)fileReader
                        cacheWriter:(id<FTCacheWriter>)cacheWriter
                     requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
                maxBatchesPerUpload:(int)maxBatchesPerUpload
                        performance:(FTPerformancePreset *)performance
                            context:(NSDictionary *)context
                   startImmediately:(BOOL)startImmediately
{
    self = [super init];
    if(self){
        NSString *serialLabel = [NSString stringWithFormat:@"com.ft.%@-upload", featureName];
        _queue = dispatch_queue_create([serialLabel UTF8String], 0);
        _featureName = [featureName copy];
        pthread_rwlock_init(&_readWorkLock, NULL);
        pthread_rwlock_init(&_uploadWorkLock, NULL);
        _fileReader = fileReader;
        _cacheWriter = cacheWriter;
        _requestBuilder = requestBuilder;
        _performance = performance;
        _context = context;
        _delay = [[FTDataUploadDelay alloc]initWithPerformance:performance];
        _maxBatchesPerUpload = maxBatchesPerUpload;
        _httpClient = [[FTHTTPClient alloc]initWithTimeoutIntervalForRequest:30];
        _uploadConditions = [[FTUploadConditions alloc]init];
        [_uploadConditions startObserver];
        if (startImmediately) [self startReadWork];
    }
    return self;
}

- (void)startReadWork{
    __weak typeof(self) weakSelf = self;
    dispatch_block_t readWorkItem = dispatch_block_create(0, ^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.cancelled) {
            return;
        }
        [strongSelf.cacheWriter cleanup];
        dispatch_block_t maintenance = strongSelf.storageMaintenance;
        if (maintenance) maintenance();
        NSArray *conditions = [strongSelf.uploadConditions checkForUpload];
        if(conditions.count > 0){
            if([conditions containsObject:@"Upload URL Not Configured"]){
                FTInnerLogWarning(@"[NETWORK][%@] Upload blocked: Upload URL Not Configured",strongSelf.featureName);
            }else{
                FTInnerLogDebug(@"[NETWORK][%@] Upload skipped: %@",strongSelf.featureName,[conditions componentsJoinedByString:@" AND "]);
            }
            [strongSelf.delay increase];
            [strongSelf scheduleNextCycle];
            return;
        }
        //Read upload files
        NSArray<id <FTReadableFile>> *files = [strongSelf.fileReader readFiles:strongSelf.maxBatchesPerUpload];
        if(files == nil || files.count == 0){
            FTInnerLogDebug(@"[NETWORK][%@] No upload: No files to upload",strongSelf.featureName);
            [strongSelf.delay increase];
            [strongSelf scheduleNextCycle];
        }else{
            FTInnerLogDebug(@"[NETWORK][%@] Uploading batches... count:%lu",strongSelf.featureName,(unsigned long)files.count);
            [strongSelf uploadFile:files parameters:strongSelf.context];
        }
    });
    self.readWork = readWorkItem;
    dispatch_async(_queue, readWorkItem);
}
#pragma mark ========== block_item readwrite lock ==========
-(void)setReadWork:(dispatch_block_t)readWork{
    pthread_rwlock_wrlock(&_readWorkLock);
    _readWork = [readWork copy];
    pthread_rwlock_unlock(&_readWorkLock);
}
-(dispatch_block_t)readWork{
    dispatch_block_t block_t;
    pthread_rwlock_rdlock(&_readWorkLock);
    block_t = _readWork;
    pthread_rwlock_unlock(&_readWorkLock);
    return block_t;
}
-(void)setUploadWork:(dispatch_block_t)uploadWork{
    pthread_rwlock_wrlock(&_uploadWorkLock);
    _uploadWork = [uploadWork copy];
    pthread_rwlock_unlock(&_uploadWorkLock);
}
-(dispatch_block_t)uploadWork{
    dispatch_block_t block_t;
    pthread_rwlock_rdlock(&_uploadWorkLock);
    block_t = _uploadWork;
    pthread_rwlock_unlock(&_uploadWorkLock);
    return block_t;
}
#pragma mark ========== deal upload data ==========
- (void)uploadFile:(NSArray<id<FTReadableFile>>*)files parameters:(NSDictionary *)parameters{
    __weak typeof(self) weakSelf = self;
    dispatch_block_t uploadWork = dispatch_block_create(0, ^{
        @autoreleasepool {
            __strong __typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || strongSelf.cancelled) return;
            if(files.count == 0){
                [strongSelf scheduleNextCycle];
                return;
            }
            NSMutableArray<id<FTReadableFile>>*mutableFiles = [[NSMutableArray alloc]initWithArray:files];
            id<FTReadableFile> file = [mutableFiles firstObject];
            [mutableFiles removeObject:file];
            
            FTBatch *batch = [strongSelf.fileReader readBatch:file];
            if(batch){
                NSString *fileKey = [file isKindOfClass:FTFile.class] ? ((FTFile *)file).url.path : file.name;
                strongSelf.uploadingFileKey = fileKey;
                FTUploadStatus *uploadStatus = [strongSelf flushWithEvent:batch.events parameters:parameters];
                strongSelf.uploadingFileKey = nil;
                if (strongSelf.cancelled) return;
                if(uploadStatus.success){
                    if (![strongSelf.requestBuilder isKindOfClass:FTSegmentRequest.class]) {
                        [strongSelf.requestBuilder.classSerialGenerator increaseRequestSerialNumber];
                    }
                    if(mutableFiles.count == 0){
                        [strongSelf.delay decrease];
                    }
                    FTInnerLogDebug(@"[NETWORK][%@] Upload succeeded: %@",strongSelf.featureName,uploadStatus.debugDescription);
                    strongSelf.lastUploadStatus = nil;
                    if (fileKey) [strongSelf.acceptedSegmentGroups removeObjectForKey:fileKey];
                    [strongSelf.fileReader markBatchAsRead:batch];
                }else{
                    strongSelf.lastUploadStatus = uploadStatus;
                    [FTDiagnosticsBridge record:@"retry" channel:@"replay" count:1 bytes:-1 reason:@"retry_scheduled"];
                    [strongSelf.delay increase];
                    FTInnerLogWarning(@"[NETWORK][%@] Upload failed, will retry: %@, next retry delay: %.3fs",strongSelf.featureName,uploadStatus.debugDescription,strongSelf.delay.current);
                    [strongSelf scheduleNextCycle];
                    return;
                }
            }
            if(mutableFiles.count == 0){
                [strongSelf scheduleNextCycle];
            }else{
                [strongSelf uploadFile:mutableFiles parameters:parameters];
            }
        }
    });
    self.uploadWork = uploadWork;
    dispatch_async(self.queue, uploadWork);
}
- (void)scheduleNextCycle{
    dispatch_block_t readWork = self.readWork;
    if (!readWork) return;
    dispatch_time_t deadline = dispatch_time(DISPATCH_TIME_NOW, (int64_t)(_delay.current * NSEC_PER_SEC));
    // Keep the final check and enqueue together with respect to cancel clearing readWork.
    pthread_rwlock_rdlock(&_readWorkLock);
    if (!self.cancelled && _readWork == readWork) {
        dispatch_after(deadline, self.queue, readWork);
    }
    pthread_rwlock_unlock(&_readWorkLock);
}
#pragma mark upload
-(FTUploadStatus *)flushWithEvent:(id)event parameters:(NSDictionary *)parameters{
    if (self.cancelled) return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:nil];
    @try {
        if ([self.requestBuilder isKindOfClass:FTSegmentRequest.class]) {
            return [self flushReplaySegments:event parameters:parameters];
        }
        [self.requestBuilder requestWithEvents:event parameters:parameters];
        return [self sendPreparedRequest];
    }  @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }

    return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:self.lastUploadStatus];
}
- (FTUploadStatus *)flushReplaySegments:(NSArray<NSData *> *)events parameters:(NSDictionary *)parameters {
    FTSegmentRequest *request = (FTSegmentRequest *)self.requestBuilder;
    NSArray<FTSegmentJSON *> *groups = [request mergedSegmentsFromEvents:events];
    if (!groups.count) {
        return [FTUploadStatus successStatus];
    }
    NSString *fileKey = self.uploadingFileKey;
    NSUInteger start = fileKey ? self.acceptedSegmentGroups[fileKey].unsignedIntegerValue : 0;
    for (NSUInteger index = start; index < groups.count; index++) {
        if (self.cancelled) return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:nil];
        [request prepareSegment:groups[index] parameters:parameters];
        FTUploadStatus *status = [self sendPreparedRequest];
        if (!status.success) return status;
        [request.classSerialGenerator increaseRequestSerialNumber];
        if (groups.count > 1 && fileKey) {
            if (!self.acceptedSegmentGroups) {
                self.acceptedSegmentGroups = [NSMutableDictionary new];
            }
            self.acceptedSegmentGroups[fileKey] = @(index + 1);
        }
    }
    return [FTUploadStatus successStatus];
}

- (FTUploadStatus *)sendPreparedRequest {
    __block FTUploadStatus *uploadStatus = nil;
    __weak typeof(self) weakSelf = self;
    dispatch_semaphore_t flushSemaphore = dispatch_semaphore_create(0);
    [self.httpClient sendRequest:self.requestBuilder completion:^(NSHTTPURLResponse * _Nullable httpResponse, NSData * _Nullable data, NSError * _Nullable error) {
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.cancelled) {
            dispatch_semaphore_signal(flushSemaphore);
            return;
        }
        if (error || ![httpResponse isKindOfClass:[NSHTTPURLResponse class]]) {
            FTInnerLogError(@"[NETWORK][%@] %@", strongSelf.featureName,[NSString stringWithFormat:@"Network failure: %@", error ? error : @"Unknown error"]);
        }else{
            NSInteger statusCode = httpResponse.statusCode;
            FTInnerLogDebug(@"[NETWORK][%@] Upload Response statusCode : %ld",strongSelf.featureName,(long)statusCode);
            if (statusCode != 200 && data.length>0) {
                FTInnerLogError(@"[NETWORK][%@] Server exception, try again later responseData = %@",strongSelf.featureName,[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]);
            }
        }
        uploadStatus = [FTUploadStatus statusWithHTTPResponse:httpResponse error:error previousStatus:strongSelf.lastUploadStatus];
        dispatch_semaphore_signal(flushSemaphore);
    }];
    dispatch_semaphore_wait(flushSemaphore, DISPATCH_TIME_FOREVER);
    return uploadStatus ?: [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:self.lastUploadStatus];
}
- (void)cancel {
    self.cancelled = YES;
    [self.uploadConditions cancel];
    [self.httpClient cancel];
    dispatch_block_t uploadWork = self.uploadWork;
    dispatch_block_t readWork = self.readWork;
    if (uploadWork) dispatch_block_cancel(uploadWork);
    if (readWork) dispatch_block_cancel(readWork);
    self.uploadWork = nil;
    self.readWork = nil;
}
- (void)cancelSynchronously{
    [self.uploadConditions cancel];
    __weak typeof(self) weakSelf = self;
    dispatch_sync(self.queue, ^{
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if(strongSelf.uploadWork){
            dispatch_block_cancel(strongSelf.uploadWork);
            strongSelf.uploadWork = nil;
        }
        if(strongSelf.readWork){
            dispatch_block_cancel(strongSelf.readWork);
            strongSelf.readWork = nil;
        }
    });
}
@end

@interface FTImageFeatureUpload()
@property (nonatomic, strong) FTResourceCheckRequest *checkRequest;
@property (nonatomic, strong, readonly, nullable) FTResourceAvailabilityStore *resourceAvailabilityStore;

@end

@implementation FTImageFeatureUpload

-(instancetype)initWithFeatureName:(NSString *)featureName
                        fileReader:(id<FTReader>)fileReader
                       cacheWriter:(id<FTCacheWriter>)cacheWriter
                    requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
               maxBatchesPerUpload:(int)maxBatchesPerUpload
                       performance:(FTPerformancePreset *)performance
                           context:(nonnull NSDictionary *)context{
    return [self initWithFeatureName:featureName fileReader:fileReader cacheWriter:cacheWriter requestBuilder:requestBuilder
        maxBatchesPerUpload:maxBatchesPerUpload performance:performance context:context resourceAvailabilityStore:nil];
}

- (instancetype)initWithFeatureName:(NSString *)featureName
                         fileReader:(id<FTReader>)fileReader
                        cacheWriter:(id<FTCacheWriter>)cacheWriter
                     requestBuilder:(id<FTFeatureRequestBuilder>)requestBuilder
                maxBatchesPerUpload:(int)maxBatchesPerUpload
                        performance:(FTPerformancePreset *)performance
                            context:(NSDictionary *)context
          resourceAvailabilityStore:(FTResourceAvailabilityStore *)resourceAvailabilityStore {
    self = [super initWithFeatureName:featureName fileReader:fileReader cacheWriter:cacheWriter requestBuilder:requestBuilder
        maxBatchesPerUpload:maxBatchesPerUpload performance:performance context:context startImmediately:NO];
    if (self) {
        _checkRequest = [FTResourceCheckRequest new];
        _resourceAvailabilityStore = resourceAvailabilityStore;
        [self startReadWork];
    }
    return self;
}

-(FTUploadStatus *)flushWithEvent:(id)event parameters:(NSDictionary *)parameters{
    @try {
        NSMutableArray<FTEnrichedResource *> *resources = [NSMutableArray new];
        for (NSData *data in event) {
            FTEnrichedResource *resource = [[FTEnrichedResource alloc]initWithData:data];
            if (resource) {
                [resources addObject:resource];
            }
        }
        if (resources.count == 0) {
            return [FTUploadStatus successStatus];
        }
        NSArray<NSArray<FTEnrichedResource *> *> *groupedResources = [self groupedResourcesByUploadContext:resources];
        for (NSUInteger idx = 0; idx < groupedResources.count; idx++) {
            if (self.cancelled) return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:nil];
            NSArray<FTEnrichedResource *> *resourceGroup = groupedResources[idx];
            NSDictionary *groupParameters = [self parametersForResources:resourceGroup baseParameters:parameters];
            NSMutableArray<NSString *> *files = [NSMutableArray new];
            for (FTEnrichedResource *resource in resourceGroup) {
                [files addObject:resource.identifier];
            }
            NSDictionary<NSString *, NSNumber *> *content = nil;
            NSURL *checkURL = nil;
            FTUploadStatus *checkStatus = [self checkImageWithEvent:files parameters:groupParameters content:&content checkURL:&checkURL];
            if (self.cancelled) return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:nil];
            if (!content) {
                return checkStatus;
            }
            NSMutableArray<FTEnrichedResource *> *uploadResources = [NSMutableArray new];
            NSMutableDictionary<NSString *, NSNumber *> *results = self.resourceAvailabilityStore && checkURL ? [NSMutableDictionary new] : nil;
            for (FTEnrichedResource *resource in resourceGroup) {
                NSNumber *fileExist = content[resource.identifier];
                if (!fileExist.boolValue) {
                    [uploadResources addObject:resource];
                }
                if (results) {
                    NSString *identifier = resource.availabilityIdentifier;
                    if (identifier) results[identifier] = fileExist;
                }
            }
            if (results.count) [self.resourceAvailabilityStore recordCheckResults:results checkURL:checkURL];
            if (uploadResources.count > 0) {
                FTUploadStatus *uploadStatus = [super flushWithEvent:uploadResources parameters:groupParameters];
                if (!uploadStatus.success) {
                    return uploadStatus;
                }
                if (idx < groupedResources.count - 1) {
                    [self.requestBuilder.classSerialGenerator increaseRequestSerialNumber];
                }
            }
            if (idx < groupedResources.count - 1) {
                [self.checkRequest.classSerialGenerator increaseRequestSerialNumber];
            }
        }
        return [FTUploadStatus successStatus];
    } @catch (NSException *exception) {
        FTInnerLogError(@"exception %@",exception);
    }
    return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:self.lastUploadStatus];
}

- (FTUploadStatus *)checkImageWithEvent:(NSArray<NSString *> *)event
                            parameters:(NSDictionary *)parameters
                               content:(NSDictionary<NSString *, NSNumber *> **)content
                              checkURL:(NSURL **)checkURL {
    if (self.cancelled) return [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:nil];
    __weak typeof(self) weakSelf = self;
    __block NSDictionary<NSString *, NSNumber *> *responseContent = nil;
    __block NSURL *responseURL = nil;
    __block FTUploadStatus *uploadStatus = nil;
    dispatch_semaphore_t flushSemaphore = dispatch_semaphore_create(0);
    [self.checkRequest requestWithEvents:event parameters:parameters];
    [self.httpClient sendRequest:self.checkRequest completion:^(NSHTTPURLResponse * _Nullable httpResponse, NSData * _Nullable data, NSError * _Nullable error) {
        __strong __typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.cancelled) {
            dispatch_semaphore_signal(flushSemaphore);
            return;
        }
        NSError *statusError = error;
        if (!error && [httpResponse isKindOfClass:NSHTTPURLResponse.class]) {
            NSInteger statusCode = httpResponse.statusCode;
            if (statusCode >= 200 && statusCode < 300) {
                id body = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
                id value = [body isKindOfClass:NSDictionary.class] ? body[@"content"] : nil;
                NSDictionary *availability = [value isKindOfClass:NSDictionary.class] ? value : nil;
                for (NSString *identifier in event) {
                    NSNumber *exists = availability[identifier];
                    if (![exists isKindOfClass:NSNumber.class] ||
                        (![exists isEqualToNumber:@YES] && ![exists isEqualToNumber:@NO])) {
                        availability = nil;
                        break;
                    }
                }
                if (availability) {
                    responseContent = availability;
                    responseURL = httpResponse.URL;
                } else {
                    statusError = [NSError errorWithDomain:@"FTSessionReplayUploadErrorDomain"
                        code:-1 userInfo:@{NSLocalizedDescriptionKey:@"Resource check response is missing valid results"}];
                }
            } else {
                FTInnerLogError(@"[NETWORK][%@] Resource check HTTP status %ld", strongSelf.featureName, (long)statusCode);
            }
        } else {
            FTInnerLogError(@"[NETWORK][%@] Resource check network failure with code %ld", strongSelf.featureName, (long)error.code);
        }
        uploadStatus = [FTUploadStatus statusWithHTTPResponse:httpResponse error:statusError previousStatus:strongSelf.lastUploadStatus];
        dispatch_semaphore_signal(flushSemaphore);
    }];
    dispatch_semaphore_wait(flushSemaphore, DISPATCH_TIME_FOREVER);
    if (content) {
        *content = responseContent;
    }
    if (checkURL) {
        *checkURL = responseURL;
    }
    return uploadStatus ?: [FTUploadStatus statusWithHTTPResponse:nil error:nil previousStatus:self.lastUploadStatus];
}

- (NSArray<NSArray<FTEnrichedResource *> *> *)groupedResourcesByUploadContext:(NSArray<FTEnrichedResource *> *)resources{
    // Match the JSON tag types used by the check request. NSDictionary equality equates true and 1.
    NSMutableDictionary<NSData *, NSMutableArray *> *byContext = [NSMutableDictionary new];
    NSMutableArray *groups = [NSMutableArray new];
    for (FTEnrichedResource *resource in resources) {
        NSArray *context = @[resource.appId ?: @"", resource.bindInfo ?: @{}];
        NSData *key = [NSJSONSerialization isValidJSONObject:context] ?
            [NSJSONSerialization dataWithJSONObject:context options:NSJSONWritingSortedKeys error:nil] : nil;
        NSMutableArray *group = key ? byContext[key] : nil;
        if (!group) {
            group = [NSMutableArray new];
            [groups addObject:group];
            if (key) byContext[key] = group;
        }
        [group addObject:resource];
    }
    return [groups copy];
}

- (NSDictionary *)parametersForResources:(NSArray<FTEnrichedResource *> *)resources baseParameters:(NSDictionary *)baseParameters{
    FTEnrichedResource *resource = resources.firstObject;
    NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
    [parameters setValue:resource.appId forKey:FT_APP_ID];
    if (resource.bindInfo.count > 0) {
        [parameters setValue:resource.bindInfo forKey:FTReplayAssetsTagsKey];
    }
    return [parameters copy];
}
@end

#endif
