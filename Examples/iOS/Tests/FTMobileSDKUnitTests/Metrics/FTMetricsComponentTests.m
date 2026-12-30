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
#import "FTMetrics+Private.h"

@interface FTMetricsTestSink : NSObject <FTMetricsDataWriteProtocol>
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *points;
@end

@implementation FTMetricsTestSink
- (void)writeMetric:(NSString *)measurement tags:(NSDictionary *)tags fields:(NSDictionary *)fields
               time:(int64_t)time {
    [self.points addObject:@{@"name":measurement, @"tags":tags, @"fields":fields,
                             @"time":@(time)}];
}
@end

@interface FTMetricsComponentTests : XCTestCase
@end

@implementation FTMetricsComponentTests
- (void)testIndependentWriterReceivesValidatedSnapshotsAndStops {
    FTMetricsTestSink *sink = [FTMetricsTestSink new];
    sink.points = [NSMutableArray array];
    FTSDKMetricPointWriter *producer = [[FTSDKMetricPointWriter alloc] initWithWriter:sink];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    FTSDKMetricPointWriter *previous = metrics.writer;
    metrics.writer = producer;
    @try {
        NSMutableString *result = [@"a b,c" mutableCopy];
        NSMutableDictionary *fields = [@{@"duration":@320, @"rate":@0.25} mutableCopy];
        [metrics addMetric:@"login" tags:@{@"result":result} fields:fields timestamp:1797811350000000123LL];
        [result setString:@"changed"];
        [fields removeAllObjects];
        [metrics addMetric:@"invalid" tags:nil fields:@{@"n":@(NAN)} timestamp:42];
        [producer writeRumFields:@{@"crash":@1} tags:@{@"app_id":@"app", @"platform":@"ios"} time:123];
        [producer syncProcess];
        [producer stop];
        [metrics addMetricCount:@"late" fieldName:@"n"];
        [producer syncProcess];
        XCTAssertEqualObjects(sink.points, (@[
            @{@"name":@"login", @"tags":@{@"result":@"a b,c"}, @"fields":@{@"duration":@320, @"rate":@0.25},
              @"time":@1797811350000000123LL},
            @{@"name":@"rum_metrics", @"tags":@{@"platform":@"ios", @"app_id":@"app"}, @"fields":@{@"crash":@1},
              @"time":@123}
        ]));
    } @finally {
        metrics.writer = previous;
    }
}

- (void)testCustomSamplingIsDecidedBeforeQueueingAndNeverAppliedToRum {
    FTMetricsTestSink *sink = [FTMetricsTestSink new];
    sink.points = [NSMutableArray array];
    FTSDKMetricPointWriter *producer = [[FTSDKMetricPointWriter alloc] initWithWriter:sink];
    FTMetrics *metrics = FTMetrics.sharedInstance;
    FTSDKMetricPointWriter *previous = metrics.writer;
    metrics.writer = producer;
    dispatch_semaphore_t gate = dispatch_semaphore_create(0);
    [producer afterPendingWrites:^{
        dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    }];
    @try {
        FTMetricsConfig *config = [FTMetricsConfig new];
        NSDictionary *fields = @{@"count":@3, @"latency":@42.5};
        [metrics addMetric:@"keep" tags:nil fields:fields timestamp:123];
        config.metricsSamplingRate = 0;
        [producer configureWithConfig:config];
        [metrics addMetric:@"drop" tags:nil fields:fields timestamp:124];
        [producer updateRemoteSamplingRate:@100];
        [metrics addMetric:@"remote" tags:nil fields:fields timestamp:125];
        [metrics addMetricCount:@"drop" fieldName:@"n" samplingRate:0];
        [producer updateRemoteSamplingRate:@0];
        config.metricsSamplingRate = 100;
        [producer configureWithConfig:config];
        [producer updateRemoteSamplingRate:nil];
        [metrics addMetricCount:@"drop" fieldName:@"n"];
        [metrics addMetric:@"override" tags:nil fields:fields rumLinkKeys:@[] samplingRate:100];
        [producer writeRumFields:@{@"crash":@1} tags:@{@"app_id":@"app", @"platform":@"ios"} time:125];
    } @finally {
        dispatch_semaphore_signal(gate);
        [producer syncProcess];
        metrics.writer = previous;
    }
    XCTAssertEqualObjects([sink.points valueForKey:@"name"], (@[@"keep", @"remote", @"override", @"rum_metrics"]));
    NSDictionary *expected = @{@"count":@3, @"latency":@42.5};
    XCTAssertEqualObjects([sink.points valueForKey:@"fields"], (@[expected, expected, expected, @{@"crash":@1}]));
}

- (void)testProducerDoesNotOwnItsDestination {
    __weak FTMetricsTestSink *weakSink;
    FTSDKMetricPointWriter *producer;
    @autoreleasepool {
        FTMetricsTestSink *sink = [FTMetricsTestSink new];
        weakSink = sink;
        producer = [[FTSDKMetricPointWriter alloc] initWithWriter:sink];
    }
    XCTAssertNil(weakSink);
    [producer afterPendingWrites:^{ XCTFail(@"A retired destination must not receive work"); }];
    [producer syncProcess];
}
@end
