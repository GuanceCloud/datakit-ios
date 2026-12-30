//
//  FTDataFilter.h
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

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface FTDataFilter : NSObject

/// Only a nonempty, fully compiled set of Logging/RUM rules permits DataKit bypass.
@property (nonatomic, readonly) BOOL canDisableServerFilter;

- (instancetype)initWithFilters:(NSDictionary<NSString *, NSArray<NSString *> *> *)filters;
- (BOOL)isMatchedWithCategory:(NSString *)category
                       source:(NSString *)source
                         tags:(NSDictionary *)tags
                       fields:(NSDictionary *)fields;

@end

NS_ASSUME_NONNULL_END
