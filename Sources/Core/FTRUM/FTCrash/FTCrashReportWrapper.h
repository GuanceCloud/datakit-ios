//
//  FTCrashReportWrapper.h
//
//  Created by hulilei on 2025/12/12.
//  Copyright 2025 Shanghai Guance Information Technology Co., Ltd.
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
#import "FTCrashReportFilter.h"
#import "FTIssueDataProvider.h"
#import "FTCrash.h"
#import "FTErrorDataProtocol.h"

NS_ASSUME_NONNULL_BEGIN

@interface FTCrashReportWrapper : NSObject<FTCrashReportFilter>

@property (atomic, copy, nullable) FTCrashRecoveryHandler onCrashRecovered;

/// Synchronous on the recovery queue. Only an admitted batch can emit metrics and be removed.
- (void)filterReports:(NSArray<id<FTCrashReport>> *)reports
         admitDetails:(BOOL (^_Nullable)(NSArray<id<FTCrashReport>> *details))admitDetails
         onCompletion:(nullable FTCrashReportFilterCompletion)onCompletion;

-(void)setEnableMemory:(BOOL)enableMemory;

-(void)setEnableCpu:(BOOL)enableCpu;

-(void)setIssueDataProvider:(nullable FTIssueDataProvider)issueDataProvider;

-(nullable NSString *)generateBacktrace:(thread_t)thread;

-(nullable NSString *)generateAllThreadsBacktrace;

- (nullable NSString *)generateBacktrace:(thread_t)thread captureValidation:(nullable FTBacktraceCaptureValidation)validation;

- (nullable NSString *)generateAllThreadsBacktraceWithCaptureValidation:(nullable FTBacktraceCaptureValidation)validation;

@end

NS_ASSUME_NONNULL_END
