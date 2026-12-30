//
//  FTSegmentJSON.m
//  SessionReplay
//
//  Created by hulilei on 2024/6/28.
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

#import "FTSegmentJSON.h"
#import "FTJSONKeyMapper.h"
#import "FTSessionReplayCoreImports.h"

#if TARGET_OS_OSX
static NSString *const FTSessionReplayDefaultSource = @"macos";
#else
static NSString *const FTSessionReplayDefaultSource = @"ios";
#endif

static BOOL FTValidSegmentID(id value) {
    return [value isKindOfClass:NSString.class] && [value length] > 0;
}

static BOOL FTReadRecordInteger(id value, long long *result) {
    if ([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID()) {
        *result = [value longLongValue];
        return YES;
    }
    // External recorders can encode record types and timestamps as strings.
    if (![value isKindOfClass:NSString.class]) return NO;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    return [scanner scanLongLong:result] && scanner.isAtEnd;
}

@implementation FTSegmentJSON
- (nullable instancetype)initWithData:(NSData *)data {
    self = [super init];
    if (!self || ![data isKindOfClass:NSData.class]) return nil;

    NSDictionary *dict = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    _appId = dict[@"applicationID"];
    _sessionID = dict[@"sessionID"];
    _viewID = dict[@"viewID"];
    if (!FTValidSegmentID(_appId) || !FTValidSegmentID(_sessionID) || !FTValidSegmentID(_viewID)) return nil;

    _source = dict[@"source"] ?: FTSessionReplayDefaultSource;
    _bindInfo = dict[FT_LINK_RUM_KEYS];
    if (![_source isKindOfClass:NSString.class] || (_bindInfo && ![_bindInfo isKindOfClass:NSDictionary.class])) return nil;

    _records = dict[@"records"];
    if (![_records isKindOfClass:NSArray.class] || !_records.count) return nil;
    _start = LLONG_MAX;
    _end = LLONG_MIN;
    for (NSDictionary *record in _records) {
        if (![record isKindOfClass:NSDictionary.class]) return nil;
        long long timestamp;
        long long type = 0;
        if (!FTReadRecordInteger(record[@"timestamp"], &timestamp)) return nil;
        if (record[@"type"] && !FTReadRecordInteger(record[@"type"], &type)) return nil;
        if (type == 2 || type == 10) _hasFullSnapshot = YES;
        _start = MIN(_start, timestamp);
        _end = MAX(_end, timestamp);
    }
    _recordsCount = _records.count;
    return self;
}
- (void)mergeAnother:(FTSegmentJSON *)another{
    NSMutableArray *records = [NSMutableArray arrayWithArray:_records];
    [records addObjectsFromArray:another.records];
    self.records = records;
    _start = MIN(_start, another.start);
    _end = MAX(_end, another.end);
    _recordsCount = _recordsCount + another.recordsCount;
    _hasFullSnapshot = _hasFullSnapshot || another.hasFullSnapshot;
    if (_bindInfo || another.bindInfo) {
        NSMutableDictionary *dict = [NSMutableDictionary new];
        if (_bindInfo) {
            [dict addEntriesFromDictionary:_bindInfo];
        }
        if (another.bindInfo) {
            [dict addEntriesFromDictionary:another.bindInfo];
        }
        _bindInfo = dict;
    }
}
+(FTJSONKeyMapper *)keyMapper{
    FTJSONKeyMapper *keyMapper = [[FTJSONKeyMapper alloc]initWithModelToJSONDictionary:@{
        @"hasFullSnapshot":@"has_full_snapshot",
        @"recordsCount":@"records_count",
        @"sessionID":@"session.id",
        @"viewID":@"view.id",
        @"appId":@"application.id",
    }];
    return keyMapper;
}
@end

#endif
