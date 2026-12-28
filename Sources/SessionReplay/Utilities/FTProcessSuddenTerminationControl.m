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

#import "FTProcessSuddenTerminationControl.h"
#import <TargetConditionals.h>

@implementation FTProcessSuddenTerminationControl

+ (FTProcessSuddenTerminationControl *)sharedControl {
    static FTProcessSuddenTerminationControl *control;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        control = [FTProcessSuddenTerminationControl new];
    });
    return control;
}

- (void)enqueueOnQueue:(dispatch_queue_t)queue operation:(dispatch_block_t)operation {
#if TARGET_OS_OSX
    [self disableSuddenTermination];
    dispatch_async(queue, ^{
        [self runAndReleaseProtection:operation];
    });
#else
    dispatch_async(queue, operation);
#endif
}

- (void)performProtectedOperation:(dispatch_block_t)operation {
#if TARGET_OS_OSX
    [self disableSuddenTermination];
    [self runAndReleaseProtection:operation];
#else
    operation();
#endif
}

#if TARGET_OS_OSX
- (void)runAndReleaseProtection:(dispatch_block_t)operation {
    @try {
        operation();
    } @finally {
        [self enableSuddenTermination];
    }
}
#endif

- (void)disableSuddenTermination {
#if TARGET_OS_OSX
    [NSProcessInfo.processInfo disableSuddenTermination];
#endif
}

- (void)enableSuddenTermination {
#if TARGET_OS_OSX
    [NSProcessInfo.processInfo enableSuddenTermination];
#endif
}

@end
