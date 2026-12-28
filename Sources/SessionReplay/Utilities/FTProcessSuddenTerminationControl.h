//
//  SessionReplay
//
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
#import <dispatch/dispatch.h>

NS_ASSUME_NONNULL_BEGIN

@interface FTProcessSuddenTerminationControl : NSObject
+ (FTProcessSuddenTerminationControl *)sharedControl;

/// Holds off macOS sudden termination while the operation is queued or running.
- (void)enqueueOnQueue:(dispatch_queue_t)queue operation:(dispatch_block_t)operation;

/// Protects an operation already executing on its owning queue.
- (void)performProtectedOperation:(dispatch_block_t)operation;

// Foundation hooks overridable by tests.
- (void)disableSuddenTermination;
- (void)enableSuddenTermination;
@end

NS_ASSUME_NONNULL_END
