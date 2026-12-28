//
//  FTSegmentRequest.m
//  SessionReplay
//
//  Created by hulilei on 2024/6/18.
//
//  Copyright 2024 Shanghai Guance Information Technology Co., Ltd.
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

#import "FTSegmentRequest.h"
#import "FTRequestMultipartFormBody.h"
#import "FTSessionReplayCoreImports.h"
#import "FTCompression.h"
#import "FTSegmentJSON.h"

@interface FTSegmentRequest()
@property (nonatomic, strong) id<FTMultipartFormBodyProtocol> multipartFormBody;
@property (nonatomic, strong) NSDictionary *parameters;
@property (nonatomic, strong) FTSegmentJSON *segment;
@end
@implementation FTSegmentRequest
-(instancetype)init{
    self = [super init];
    if(self){
        self.multipartFormBody = [[FTRequestMultipartFormBody alloc]init];
    }
    return self;
}
-(NSString *)path{
    return @"/v1/write/rum/replay";
}
-(NSString *)contentType{
    return [[NSString alloc]initWithFormat:@"multipart/form-data; boundary=%@",[self.multipartFormBody boundary]];
}
-(NSString *)userAgent{
    return [[super userAgent] stringByAppendingString:@" (Mode=Replay)"];
}
- (void)requestWithEvents:(NSArray *)events parameters:(NSDictionary *)parameters {
    NSArray<FTSegmentJSON *> *merged = [self mergedSegmentsFromEvents:events];
    if (merged.count > 1) {
        FTInnerLogWarning(@"[SegmentRequest] Expected one upload group");
    }
    [self prepareSegment:merged.firstObject parameters:parameters];
}

- (void)prepareSegment:(FTSegmentJSON *)segment parameters:(NSDictionary *)parameters {
    self.parameters = parameters;
    self.segment = segment;
    NSString *source = parameters[FT_KEY_SOURCE];
    if ([source isKindOfClass:NSString.class] && source.length > 0) {
        self.segment.source = source;
    }
}

- (NSArray<FTSegmentJSON *> *)mergedSegmentsFromEvents:(NSArray<NSData *> *)events {
    NSMutableArray<FTSegmentJSON *> *groups = [NSMutableArray array];
    NSMutableDictionary<NSString *, FTSegmentJSON *> *byViewID = [NSMutableDictionary dictionary];
    for (NSData *data in events) {
        FTSegmentJSON *segment = [[FTSegmentJSON alloc] initWithData:data];
        if (!segment.appId.length || !segment.sessionID.length || !segment.viewID.length || !segment.records.count) continue;

        FTSegmentJSON *previous = byViewID[segment.viewID];
        if (previous) {
            [previous mergeAnother:segment];
        } else {
            byViewID[segment.viewID] = segment;
            [groups addObject:segment];
        }
    }
    return groups;
}
-(NSURL *)absoluteURL{
    FTNetworkInfoManager *networkInfo = [FTNetworkInfoManager sharedInstance];
    NSString *datakitUrl = networkInfo.datakitUrl;
    if (datakitUrl) {
        return [NSURL URLWithString:[NSString stringWithFormat:@"%@%@?precision=ms",datakitUrl,self.path]];
    }
    NSString *datawayUrl = networkInfo.datawayUrl;
    NSString *clientToken = networkInfo.clientToken;
    if(datawayUrl && clientToken){
        return [NSURL URLWithString:[NSString stringWithFormat:@"%@%@?token=%@&to_headless=true&precision=ms",datawayUrl,self.path,clientToken]];
    }
    return nil;
}
- (NSMutableURLRequest *)adaptedRequest:(NSMutableURLRequest *)mutableRequest{
    if (!self.multipartFormBody || !self.segment) {
        return nil;
    }
    // header
    [self addHTTPHeaderFields:mutableRequest packageId:[FTPackageIdGenerator generatePackageId:self.serialNumber count:self.segment.records.count]];
    // method
    mutableRequest.HTTPMethod = self.httpMethod;
    // body
    NSDictionary *bindInfo = self.segment.bindInfo;
    self.segment.bindInfo = nil;
    NSData *segmentData = [self.segment toJSONData];
    self.segment.bindInfo = bindInfo;
    NSMutableData *mutableData = [NSMutableData dataWithData:segmentData];
    [mutableData appendData:[self.multipartFormBody newlineByte]];
    NSData *compress = [FTCompression compress:mutableData];
    [self.multipartFormBody addFormData:@"segment" filename:[NSString stringWithFormat:@"%@-%lld",self.segment.sessionID,self.segment.start] data:compress mimeType:@"application/octet-stream"];
    NSMutableDictionary *segmentJson = [NSMutableDictionary new];
    [segmentJson addEntriesFromDictionary:self.parameters];
    if (bindInfo) {
        [segmentJson addEntriesFromDictionary:bindInfo];
    }
    [segmentJson setValue:self.segment.sessionID forKey:@"session_id"];
    [segmentJson setValue:self.segment.viewID forKey:@"view_id"];
    [segmentJson setValue:self.segment.appId forKey:@"app_id"];
    [segmentJson setValue:@(self.segment.hasFullSnapshot) forKey:@"has_full_snapshot"];
    [segmentJson setValue:@(self.segment.recordsCount) forKey:@"records_count"];
    [segmentJson setValue:@(self.segment.end) forKey:@"end"];
    [segmentJson setValue:@(self.segment.start) forKey:@"start"];
    FTInnerLogDebug(@"[Segment Request] segmentJson:%@",segmentJson);
    for (NSString *key in segmentJson.allKeys) {
        [self.multipartFormBody addFormField:key value:segmentJson[key]];
    }
    [self.multipartFormBody addFormField:@"raw_segment_size" value:@(compress.length)];
    mutableRequest.HTTPBody = [self.multipartFormBody build];
    return mutableRequest;
}
@end

#endif
