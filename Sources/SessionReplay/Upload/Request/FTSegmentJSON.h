//
//  FTSegmentJSON.h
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

#import <Foundation/Foundation.h>
#import "FTSRBaseFrame.h"
NS_ASSUME_NONNULL_BEGIN

@interface FTSegmentJSON : FTSRBaseFrame
@property (nonatomic, copy) NSString *appId;
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, copy) NSString *viewID;
@property (nonatomic, copy) NSString *source;
@property (nonatomic, strong) NSArray *records;
@property (nonatomic, assign) long long start;
@property (nonatomic, assign) long long end;
@property (nonatomic, assign) long long recordsCount;
@property (nonatomic, assign) BOOL hasFullSnapshot;
@property (nonatomic, strong, nullable) NSDictionary *bindInfo;

/// Returns nil if the stored segment cannot be merged safely.
- (nullable instancetype)initWithData:(NSData *)data;
- (void)mergeAnother:(FTSegmentJSON *)another;
@end

NS_ASSUME_NONNULL_END

#endif
