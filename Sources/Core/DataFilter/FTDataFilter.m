//
//  FTDataFilter.m
//  FTMobileSDK
//
//  Created by hulilei on 2026/5/14.
//  Copyright 2026 Shanghai Guance Information Technology Co., Ltd.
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

#import "FTDataFilter.h"
#import "FTFilterParser.h"
#import "FTInnerLog.h"

@interface FTDataFilter()
@property (nonatomic, copy) NSDictionary<NSString *, NSArray<FTDataFilterRuleBlock> *> *compiledFilters;
@end

@implementation FTDataFilter

- (instancetype)initWithFilters:(NSDictionary<NSString *, NSArray<NSString *> *> *)filters {
    self = [super init];
    if (self) {
        _compiledFilters = [self compileFilters:filters];
    }
    return self;
}

- (NSDictionary<NSString *, NSArray<FTDataFilterRuleBlock> *> *)compileFilters:(NSDictionary<NSString *, NSArray<NSString *> *> *)filters {
    if (![filters isKindOfClass:NSDictionary.class]) return @{};
    NSMutableDictionary *compiled = [NSMutableDictionary dictionary];
    BOOL validServerRules = YES;
    for (NSString *key in filters) {
        if (![key isKindOfClass:NSString.class]) continue;
        NSString *category = [key stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
        BOOL metric = [category isEqualToString:@"metric"];
        if (!metric && ![category isEqualToString:@"logging"] && ![category isEqualToString:@"rum"]) continue;
        NSArray *rules = filters[key];
        if (![rules isKindOfClass:NSArray.class]) {
            if (!metric) validServerRules = NO;
            continue;
        }
        NSMutableArray *predicates = [compiled[category] mutableCopy] ?: [NSMutableArray array];
        for (NSString *rule in rules) {
            if (![rule isKindOfClass:NSString.class]) {
                if (!metric) validServerRules = NO;
                continue;
            }
            if (![rule stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) continue;
            FTDataFilterRuleBlock predicate = nil;
            @try {
                predicate = [FTFilterParser predicateWithRule:rule typedValues:metric];
            } @catch (__unused NSException *exception) {
                // A malformed rule must not invalidate other rules or categories.
            }
            if (predicate) {
                [predicates addObject:[predicate copy]];
            } else {
                if (!metric) validServerRules = NO;
                FTInnerLogWarning(@"[data-filter] Invalid rule for category %@", category);
            }
        }
        if (predicates.count > 0) {
            compiled[category] = [predicates copy];
        }
    }
    _canDisableServerFilter = validServerRules && (compiled[@"logging"] || compiled[@"rum"]);
    return [compiled copy];
}

- (BOOL)isMatchedWithCategory:(NSString *)category
                       source:(NSString *)source
                         tags:(NSDictionary *)tags
                       fields:(NSDictionary *)fields {
    if (category.length == 0 || source.length == 0) {
        return NO;
    }
    category = category.lowercaseString;
    NSArray<FTDataFilterRuleBlock> *rules = self.compiledFilters[category];
    if (rules.count == 0) {
        return NO;
    }
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    if ([category isEqualToString:@"metric"]) {
        values[@"category"] = category;
        values[@"source"] = source;
        values[@"measurement"] = source;
        values[@"class"] = source;
        if ([fields isKindOfClass:NSDictionary.class]) [values addEntriesFromDictionary:fields];
        if ([tags isKindOfClass:NSDictionary.class]) [values addEntriesFromDictionary:tags];
    } else {
        // Keep the established Logging/RUM collision order.
        if ([tags isKindOfClass:NSDictionary.class]) [values addEntriesFromDictionary:tags];
        if ([fields isKindOfClass:NSDictionary.class]) [values addEntriesFromDictionary:fields];
        values[@"source"] = source;
        values[@"measurement"] = source;
    }
    for (FTDataFilterRuleBlock rule in rules) {
        if (rule(values)) {
            return YES;
        }
    }
    return NO;
}

@end
