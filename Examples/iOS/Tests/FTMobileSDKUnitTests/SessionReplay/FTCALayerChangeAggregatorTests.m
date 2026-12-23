//
//  FTCALayerChangeAggregatorTests.m
//  FTMobileSDKUnitTests
//
//  Created by hulilei on 2026/4/17.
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

#import <XCTest/XCTest.h>
#import "FTCALayerChangeAggregator.h"
#import "FTScreenChangeMonitor.h"
#import "FTScreenChangeScheduler.h"
#import "FTSessionReplayTouches.h"
#import "FTWindowObserver.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

@interface FTTestScheduledTimer : NSObject <FTScheduledTimer>
@property (nonatomic, assign) NSTimeInterval fireTime;
@property (nonatomic, assign, getter=isCancelled) BOOL cancelled;
@property (nonatomic, copy) dispatch_block_t action;
- (void)fire;
@end

@implementation FTTestScheduledTimer

- (instancetype)initWithFireTime:(NSTimeInterval)fireTime action:(dispatch_block_t)action {
    if (self = [super init]) {
        _fireTime = fireTime;
        _action = [action copy];
    }
    return self;
}

- (void)cancel {
    self.cancelled = YES;
    self.action = nil;
}

- (void)fire {
    if (self.isCancelled) {
        return;
    }
    
    dispatch_block_t action = self.action;
    [self cancel];
    
    if (action) {
        action();
    }
}

@end

@interface FTTestTimerScheduler : NSObject <FTTimerScheduler>
@property (nonatomic, assign) NSTimeInterval now;
@property (nonatomic, strong) NSMutableArray<FTTestScheduledTimer *> *timers;
- (void)advanceToTime:(NSTimeInterval)time;
@end

@implementation FTTestTimerScheduler

- (instancetype)init {
    if (self = [super init]) {
        _timers = [NSMutableArray array];
    }
    return self;
}

- (id<FTScheduledTimer>)scheduleAfterInterval:(NSTimeInterval)interval action:(dispatch_block_t)action {
    FTTestScheduledTimer *timer = [[FTTestScheduledTimer alloc] initWithFireTime:self.now + MAX(0, interval)
                                                                          action:action];
    [self.timers addObject:timer];
    return timer;
}

- (void)advanceToTime:(NSTimeInterval)time {
    self.now = time;
    
    BOOL firedTimer = NO;
    do {
        firedTimer = NO;
        
        NSArray<FTTestScheduledTimer *> *timers = [self.timers copy];
        for (FTTestScheduledTimer *timer in timers) {
            if (!timer.isCancelled && timer.fireTime <= self.now) {
                [timer fire];
                [self.timers removeObject:timer];
                firedTimer = YES;
            }
        }
    } while (firedTimer);
}

@end

@interface FTCALayerChangeAggregatorTests : XCTestCase
@property (nonatomic, strong) FTTestTimerScheduler *timerScheduler;
@property (nonatomic, strong) FTCALayerChangeAggregator *aggregator;
@property (nonatomic, strong) NSMutableArray<FTCALayerChangeSnapshot *> *snapshots;
@end

@implementation FTCALayerChangeAggregatorTests

- (void)setUp {
    [super setUp];
    
    self.timerScheduler = [[FTTestTimerScheduler alloc] init];
    self.timerScheduler.now = 1;
    self.snapshots = [NSMutableArray array];
    
    __weak typeof(self) weakSelf = self;
    self.aggregator = [[FTCALayerChangeAggregator alloc] initWithMinimumDeliveryInterval:0.1
                                                                          timerScheduler:self.timerScheduler
                                                                                 handler:^(FTCALayerChangeSnapshot * _Nonnull snapshot) {
        [weakSelf.snapshots addObject:snapshot];
    }];
}

- (void)tearDown {
    [self.aggregator stop];
    self.aggregator = nil;
    self.timerScheduler = nil;
    self.snapshots = nil;
    
    [super tearDown];
}

- (void)testDefersDeliveryWhenOutsideThrottleWindow {
    [self runOnMainThreadAndWait:^{
        CALayer *layer = [CALayer layer];
        
        [self.aggregator start];
        
        [self.timerScheduler advanceToTime:1.05];
        [self.aggregator layerDidDisplay:layer];
        XCTAssertEqual(self.snapshots.count, 0);
        
        [self.timerScheduler advanceToTime:1.1];
        XCTAssertEqual(self.snapshots.count, 1);
        XCTAssertEqual([self.snapshots.lastObject aspectsForLayer:layer], FTCALayerChangeAspectDisplay);
        
        [self.timerScheduler advanceToTime:1.3];
        [self.aggregator layerDidLayoutSublayers:layer];
        XCTAssertEqual(self.snapshots.count, 1, @"Should not deliver synchronously from the CALayer callback.");
        
        [self.timerScheduler advanceToTime:1.3];
        XCTAssertEqual(self.snapshots.count, 2);
        XCTAssertEqual([self.snapshots.lastObject aspectsForLayer:layer], FTCALayerChangeAspectLayout);
    }];
}

- (void)testRetainedSwizzlesRouteOnlyToNewMonitorAfterRestart {
    [self runOnMainThreadAndWait:^{
        FTTestTimerScheduler *clock = [FTTestTimerScheduler new];
        clock.now = 1;
        __block NSInteger oldDeliveries = 0;
        __block NSInteger newDeliveries = 0;
        FTScreenChangeMonitor *oldMonitor = [[FTScreenChangeMonitor alloc] initWithMinimumDeliveryInterval:0.1 timerScheduler:clock handler:^(FTCALayerChangeSnapshot *snapshot) { oldDeliveries += 1; }];
        [oldMonitor start];
        IMP installed = method_getImplementation(class_getInstanceMethod(CALayer.class, @selector(layoutSublayers)));
        CALayer *layer = [CALayer layer];
        [layer layoutSublayers];
        dispatch_block_t lateDelivery = [[clock.timers lastObject].action copy];
        [oldMonitor stop];
        lateDelivery();
        XCTAssertEqual(oldDeliveries, 0);
        FTScreenChangeMonitor *newMonitor = [[FTScreenChangeMonitor alloc] initWithMinimumDeliveryInterval:0.1 timerScheduler:clock handler:^(FTCALayerChangeSnapshot *snapshot) { newDeliveries += 1; }];
        [newMonitor start];
        [oldMonitor stop];
        [layer layoutSublayers];
        [clock advanceToTime:2];
        XCTAssertEqual(oldDeliveries, 0);
        XCTAssertEqual(newDeliveries, 1);
        for (NSInteger cycle = 0; cycle < 3; cycle++) {
            [newMonitor stop];
            [newMonitor start];
            [layer layoutSublayers];
            [clock advanceToTime:clock.now + 1];
        }
        XCTAssertEqual(newDeliveries, 4);
        XCTAssertEqual(method_getImplementation(class_getInstanceMethod(CALayer.class, @selector(layoutSublayers))), installed);
        [newMonitor stop];
    }];
}

- (void)testTouchMonitoringBindsOnlyOnStartAndDetachesOnlyItsOwnReceiver {
    [self runOnMainThreadAndWait:^{
        Method sendEvent = class_getInstanceMethod(UIApplication.class, @selector(sendEvent:));
        IMP original = method_getImplementation(sendEvent);
        FTSessionReplayTouches *oldTouches = [[FTSessionReplayTouches alloc] initWithWindowObserver:[FTWindowObserver new]];
        XCTAssertFalse(oldTouches.isMonitoringTouches);
        XCTAssertEqual(method_getImplementation(sendEvent), original);

        [oldTouches startMonitoringTouches];
        IMP installed = method_getImplementation(sendEvent);
        XCTAssertTrue(oldTouches.isMonitoringTouches);
        NSMutableArray *buffer = [oldTouches valueForKey:@"touches"];
        [buffer addObject:@"buffered-value"];
        [oldTouches startMonitoringTouches];
        XCTAssertEqual(buffer.count, 1u);
        [oldTouches stopMonitoringTouches];
        [oldTouches stopMonitoringTouches];
        XCTAssertFalse(oldTouches.isMonitoringTouches);
        XCTAssertEqual(buffer.count, 0u);

        [oldTouches startMonitoringTouches];
        [buffer addObject:@"old-value"];
        FTSessionReplayTouches *newTouches = [[FTSessionReplayTouches alloc] initWithWindowObserver:[FTWindowObserver new]];
        XCTAssertTrue(oldTouches.isMonitoringTouches);
        XCTAssertFalse(newTouches.isMonitoringTouches);
        [newTouches startMonitoringTouches];
        XCTAssertFalse(oldTouches.isMonitoringTouches);
        [oldTouches shutdown];
        [oldTouches startMonitoringTouches];
        XCTAssertEqual(buffer.count, 0u);
        XCTAssertTrue(newTouches.isMonitoringTouches);
        [newTouches shutdown];
        XCTAssertFalse(newTouches.isMonitoringTouches);
        XCTAssertEqual(method_getImplementation(sendEvent), installed);
    }];
}

- (void)testCancelledTimerCannotDeliverAfterSameAggregatorRestarts {
    [self runOnMainThreadAndWait:^{
        CALayer *layer = [CALayer layer];
        [self.aggregator start];
        [self.aggregator layerDidDisplay:layer];
        dispatch_block_t oldCallback = [self.timerScheduler.timers.lastObject.action copy];
        [self.aggregator stop];
        [self.aggregator start];
        [self.aggregator layerDidDisplay:layer];
        oldCallback();
        XCTAssertEqual(self.snapshots.count, 0);
        [self.timerScheduler advanceToTime:2];
        XCTAssertEqual(self.snapshots.count, 1);
    }];
}

- (void)testSchedulerWaitsForChangesAndShutdownIsTerminal {
    [self runOnMainThreadAndWait:^{
        FTTestTimerScheduler *clock = [FTTestTimerScheduler new];
        clock.now = 1;
        FTScreenChangeScheduler *scheduler = [[FTScreenChangeScheduler alloc] initWithMinimumInterval:0.1 timerScheduler:clock];
        __block NSInteger captures = 0;
        [scheduler scheduleWithOperation:^{ captures += 1; }];
        [scheduler start];
        [scheduler start];
        XCTAssertEqual(captures, 0);
        CALayer *layer = [CALayer layer];
        [layer layoutSublayers];
        [clock advanceToTime:2];
        XCTAssertEqual(captures, 1);
        [scheduler shutdown];
        [scheduler shutdown];
        [scheduler start];
        [scheduler scheduleWithOperation:^{ captures += 1; }];
        [layer layoutSublayers];
        [clock advanceToTime:3];
        XCTAssertEqual(captures, 1);
        XCTAssertNil([scheduler valueForKey:@"monitor"]);
        XCTAssertEqual([[scheduler valueForKey:@"operations"] count], 0);
    }];
}

- (void)testShutdownInsideDeliveryStopsRemainingOperations {
    [self runOnMainThreadAndWait:^{
        FTTestTimerScheduler *clock = [FTTestTimerScheduler new];
        clock.now = 1;
        FTScreenChangeScheduler *scheduler = [[FTScreenChangeScheduler alloc] initWithMinimumInterval:0.1 timerScheduler:clock];
        __block NSInteger captures = 0;
        [scheduler scheduleWithOperation:^{ captures += 1; [scheduler shutdown]; }];
        [scheduler scheduleWithOperation:^{ captures += 10; }];
        [scheduler start];
        CALayer *layer = [CALayer layer];
        [layer layoutSublayers];
        [clock advanceToTime:2];
        XCTAssertEqual(captures, 1);
        XCTAssertEqual([[scheduler valueForKey:@"operations"] count], 0);
    }];
}

- (void)testMergesChangesRecordedBeforeDeferredDeliveryRuns {
    [self runOnMainThreadAndWait:^{
        CALayer *layer = [CALayer layer];
        
        [self.aggregator start];
        
        [self.timerScheduler advanceToTime:1.5];
        [self.aggregator layerDidDisplay:layer];
        [self.aggregator layerDidLayoutSublayers:layer];
        XCTAssertEqual(self.snapshots.count, 0, @"Should defer delivery until the scheduled timer runs.");
        
        [self.timerScheduler advanceToTime:1.5];
        XCTAssertEqual(self.snapshots.count, 1);
        XCTAssertEqual([self.snapshots.lastObject aspectsForLayer:layer],
                       FTCALayerChangeAspectDisplay | FTCALayerChangeAspectLayout);
    }];
}

- (void)runOnMainThreadAndWait:(dispatch_block_t)block {
    if ([NSThread isMainThread]) {
        block();
        return;
    }
    
    XCTestExpectation *expectation = [self expectationWithDescription:@"Run on main thread"];
    dispatch_async(dispatch_get_main_queue(), ^{
        block();
        [expectation fulfill];
    });
    [self waitForExpectationsWithTimeout:1 handler:nil];
}

@end
