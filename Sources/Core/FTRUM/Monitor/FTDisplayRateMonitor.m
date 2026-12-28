//
//  FTDisplayRate.m
//  FTMobileAgent
//
//  Created by hulilei on 2022/6/30.
//  Copyright 2022 Shanghai Guance Information Technology Co., Ltd.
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

#import "FTSDKCompat.h"
#if FT_HAS_UIKIT
#import <UIKit/UIKit.h>
#import "FTDisplayRateMonitor.h"
#import "FTAppLifeCycle.h"
#import "FTMonitorItem.h"
#import "FTMonitorValue.h"
#import "FTInnerLog.h"

// The main run loop owns both the display link callback and its subscriber list.
static void FTUpdateDisplaySubscriptions(dispatch_block_t update) {
    if (NSThread.isMainThread) {
        update();
    } else {
        dispatch_async(dispatch_get_main_queue(), update);
    }
}

@interface FTDisplayRateMonitor()<FTAppLifeCycleDelegate>
@property (nonatomic, strong) CADisplayLink *displayLink;
@property (nonatomic, assign) CFTimeInterval lastFrameTimestamp;
@property (nonatomic, strong) NSPointerArray *dataPublisher;
@property (atomic, assign) int startCount;
@end
@implementation FTDisplayRateMonitor
-(instancetype)init{
    self = [super init];
    if (self) {
        _dataPublisher = [NSPointerArray pointerArrayWithOptions:NSPointerFunctionsWeakMemory];
        _startCount = 0;
        [[FTAppLifeCycle sharedInstance] addAppLifecycleDelegate:self];
    }
    return self;
}
- (void)start{
    self.startCount += 1;
    if (self.displayLink) {
        return;
    }
    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(displayLink:)];
    [self.displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}
- (void)displayLink:(CADisplayLink *)link{
    if (self.lastFrameTimestamp > 0) {
        double frameDuration = link.timestamp - self.lastFrameTimestamp;
        double currentFPS = 1.0 / frameDuration;
        for (id publisher in self.dataPublisher) {
            [publisher concurrentWrite:^(FTMonitorValue *value) {
                [value addSample:currentFPS];
            }];
        }
    }
    self.lastFrameTimestamp = link.timestamp;
}
- (void)addMonitorItem:(FTReadWriteHelper<FTMonitorValue *> *)item{
    FTUpdateDisplaySubscriptions(^{
        if (![self.dataPublisher.allObjects containsObject:item]) {
            [self.dataPublisher addPointer:(__bridge void *)item];
        }
    });
}
- (void)removeMonitorItem:(FTReadWriteHelper<FTMonitorValue *> *)item{
    FTUpdateDisplaySubscriptions(^{
        for (NSUInteger i=0; i<self.dataPublisher.count; i++) {
            if ([self.dataPublisher pointerAtIndex:i] == (__bridge void *)item) {
                [self.dataPublisher removePointerAtIndex:i];
                break;
            }
        }
    });
}
- (void)stop{
    if (self.startCount <= 0) {
        return;
    }
    self.startCount -= 1;
    if (self.startCount == 0) {
        [self.displayLink invalidate];
        self.displayLink = nil;
        self.lastFrameTimestamp = -1;
    }
}
- (void)applicationDidBecomeActive{
    if (self.autoStartWithAppLifecycle && self.displayLink == nil) {
        [self start];
    }
}

- (void)applicationWillResignActive{
    if (self.autoStartWithAppLifecycle) {
        [self stop];
    }
}
-(void)dealloc{
    [self stop];
    [[FTAppLifeCycle sharedInstance] removeAppLifecycleDelegate:self];
}
@end
#endif
