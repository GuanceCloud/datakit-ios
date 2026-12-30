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

#import "FTMetrics+Private.h"
#import "FTBaseInfoHandler.h"
#import "FTConstants.h"
#import "FTPresetProperty.h"
#import <time.h>

static BOOL FTMetricString(NSString *value) {
    return [value isKindOfClass:NSString.class] &&
        [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length &&
        [value rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound &&
        [value canBeConvertedToEncoding:NSUTF8StringEncoding];
}

static BOOL FTMetricNumberIsValid(NSNumber *number) {
    return [number isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)number) != CFBooleanGetTypeID() &&
        isfinite(number.doubleValue) &&
        (CFNumberIsFloatType((__bridge CFNumberRef)number) || [number compare:@(INT64_MAX)] != NSOrderedDescending);
}

static BOOL FTMetricFieldsAreValid(NSDictionary *fields) {
    if (![fields isKindOfClass:NSDictionary.class] || !fields.count) return NO;
    for (NSString *key in fields) {
        if (!FTMetricString(key) || !FTMetricNumberIsValid(fields[key])) return NO;
    }
    return YES;
}

static NSArray *FTMetricLinkKeys(NSArray *keys) {
    if (![keys isKindOfClass:NSArray.class]) return @[];
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *key in @[FT_APP_ID, FT_VERSION, FT_COMMON_PROPERTY_DEVICE_UUID]) {
        if ([keys containsObject:key]) [result addObject:key];
    }
    return [result copy];
}

static char FTMetricQueueKey;

@implementation FTSDKMetricPointWriter {
    __weak id<FTMetricsDataWriteProtocol> _writer;
    dispatch_queue_t _queue;
    int64_t _lastAutomaticTime;
    float _localSamplingRate;
    NSNumber *_remoteSamplingRate;
}

- (instancetype)initWithWriter:(id<FTMetricsDataWriteProtocol>)writer {
    if ((self = [super init])) {
        _writer = writer;
        _linkKeys = @[];
        _localSamplingRate = 100.0f;
        _queue = dispatch_queue_create("com.ft.metrics", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_queue, &FTMetricQueueKey, (__bridge void *)self, NULL);
    }
    return self;
}

- (void)configureWithConfig:(FTMetricsConfig *)config {
    NSArray *keys = FTMetricLinkKeys(config.rumLinkKeys);
    float rate = config ? config.metricsSamplingRate : 100.0f;
    @synchronized (self) {
        _linkKeys = keys;
        _localSamplingRate = rate;
    }
}

- (void)updateRemoteSamplingRate:(NSNumber *)rate {
    if (!rate) return;
    @synchronized (self) {
        _remoteSamplingRate = rate;
    }
}

- (void)setLinkKeys:(NSArray *)linkKeys {
    NSArray *snapshot = FTMetricLinkKeys(linkKeys);
    @synchronized (self) { _linkKeys = snapshot; }
}

- (NSArray *)linkKeys {
    @synchronized (self) { return _linkKeys; }
}

@synthesize linkKeys = _linkKeys;

- (void)stop {
    _writer = nil;
}

- (void)afterPendingWrites:(dispatch_block_t)work {
    dispatch_async(_queue, ^{
        if (self->_writer) work();
    });
}

- (void)syncProcess {
    if (dispatch_get_specific(&FTMetricQueueKey) != (__bridge void *)self) dispatch_sync(_queue, ^{});
}

// Serialize allocation only. Explicit event times bypass this sequence, including repeated times.
- (int64_t)automaticTime {
    int64_t now = (int64_t)clock_gettime_nsec_np(CLOCK_REALTIME);
    return [self automaticTimeForClock:now];
}

- (int64_t)automaticTimeForClock:(int64_t)now {
    @synchronized (self) {
        _lastAutomaticTime = MAX(now, _lastAutomaticTime + 1);
        return _lastAutomaticTime;
    }
}

- (void)writeCustom:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields
               time:(int64_t)time keys:(NSArray *)keys historical:(BOOL)historical
       samplingRate:(NSNumber *)samplingRate {
    @try {
        if (dispatch_get_specific(&FTMetricQueueKey)) return; // A modifier called back into Metrics.
        NSArray *selected;
        float rate;
        @synchronized (self) {
            selected = _linkKeys;
            NSNumber *override = samplingRate ?: _remoteSamplingRate;
            rate = override ? override.floatValue : _localSamplingRate;
        }
        if (rate != 100.0f && ![FTBaseInfoHandler randomSamplingWithRate:rate]) return;
        if (!FTMetricString(name) || [name hasPrefix:@"#"] || [name isEqualToString:@"rum_metrics"] ||
            (tags && ![tags isKindOfClass:NSDictionary.class]) ||
            !FTMetricFieldsAreValid(fields) || time <= 0) return;
        if (keys) selected = FTMetricLinkKeys(keys);
        NSMutableDictionary *business = [NSMutableDictionary dictionary];
        for (NSString *key in tags) {
            if (!FTMetricString(key) || !FTMetricString(tags[key])) return;
            if ([selected containsObject:key] || [key isEqualToString:FT_COMMON_PROPERTY_DEVICE_UUID] ||
                [key isEqualToString:FT_USER_ID]) continue;
            business[key] = [tags[key] copy];
        }
        NSDictionary *preset = selected.count ? [[FTPresetProperty sharedInstance]
            metricTagsIncludingDevice:!historical && [selected containsObject:FT_COMMON_PROPERTY_DEVICE_UUID] user:NO] : nil;
        NSMutableDictionary *linked = [NSMutableDictionary dictionary];
        for (NSString *key in selected) {
            if (FTMetricString(preset[key])) linked[key] = preset[key];
        }
        [self enqueue:[name copy] tags:[business copy] fields:[fields copy] linked:[linked copy] time:time automatic:NO];
    } @catch (__unused NSException *exception) {
        // Malformed bridge input must not affect the host app.
    }
}

- (void)writeRumFields:(NSDictionary *)fields tags:(NSDictionary *)tags time:(int64_t)time {
    if (time <= 0 || !fields.count || !FTMetricString(tags[FT_APP_ID]) || !FTMetricString(tags[@"platform"])) return;
    NSMutableDictionary *official = [NSMutableDictionary dictionary];
    for (NSString *key in tags) {
        if (FTMetricString(tags[key])) official[key] = [tags[key] copy];
    }
    [self enqueue:@"rum_metrics" tags:@{} fields:[fields copy] linked:[official copy] time:time automatic:YES];
}

// Only owned scalar dictionaries cross this boundary. Run user modifiers and SQLite off main.
- (void)enqueue:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields
         linked:(NSDictionary *)linked time:(int64_t)time automatic:(BOOL)automatic {
    [self afterPendingWrites:^{
        @try {
            FTDataModifier dataModifier;
            FTLineDataModifier lineModifier;
            [FTPresetProperty.sharedInstance getDataModifier:&dataModifier lineDataModifier:&lineModifier];
            if (!self->_writer) return;
            NSDictionary *combined = linked;
            NSDictionary *values = fields;
            if (!automatic) {
                // Shutdown can occur inside the first tag of a multi-key point.
                FTDataModifier activeModifier = nil;
                if (dataModifier) activeModifier = ^id(NSString *key, id value) {
                    return self->_writer ? dataModifier(key, value) : nil;
                };
                NSMutableDictionary *business = [[FTPresetProperty applyModifier:activeModifier toDictionary:tags] mutableCopy];
                if (!self->_writer) return;
                [business addEntriesFromDictionary:linked];
                // Flattening a tag and field with the same key makes redaction ambiguous.
                for (NSString *key in business) {
                    if (fields[key]) return;
                }
                combined = business;
                values = [FTPresetProperty applyModifier:activeModifier toDictionary:fields];
                if (!self->_writer) return;
            }
            NSArray *modified = [FTPresetProperty applyLineModifier:lineModifier measurement:name tags:combined fields:values];
            NSDictionary *finalTags = modified ? modified.firstObject : combined;
            NSDictionary *finalFields = modified ? modified.lastObject : values;
            if (automatic && (![finalTags[@"platform"] isEqual:linked[@"platform"]] || !FTMetricString(finalTags[FT_APP_ID]))) return;
            if (!FTMetricFieldsAreValid(finalFields)) return;
            for (NSString *key in finalTags) {
                if (!FTMetricString(key) || !FTMetricString(finalTags[key]) || finalFields[key]) return;
            }
            [self->_writer writeMetric:name
                                  tags:[finalTags copy]
                                fields:[finalFields copy]
                                  time:time];
        } @catch (__unused NSException *exception) {
            // Never include customer values in diagnostics.
        }
    }];
}

@end

@implementation FTMetrics

+ (instancetype)sharedInstance {
    static FTMetrics *metrics;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ metrics = [[self alloc] initPrivate]; });
    return metrics;
}

- (instancetype)initPrivate { return [super init]; }

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field {
    [self addMetricCount:name fieldName:field tags:nil rumLinkKeys:nil];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field samplingRate:(float)rate {
    [self addMetricCount:name fieldName:field tags:nil rumLinkKeys:nil samplingRate:rate];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field tags:(NSDictionary *)tags {
    [self addMetricCount:name fieldName:field tags:tags rumLinkKeys:nil];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field
                  tags:(NSDictionary *)tags rumLinkKeys:(NSArray *)keys {
    if (FTMetricString(field)) [self addMetric:name tags:tags fields:@{field:@1LL} rumLinkKeys:keys];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field
                  tags:(NSDictionary *)tags rumLinkKeys:(NSArray *)keys samplingRate:(float)rate {
    if (FTMetricString(field)) {
        [self addMetric:name tags:tags fields:@{field:@1LL} rumLinkKeys:keys samplingRate:rate];
    }
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field timestamp:(int64_t)time {
    [self addMetricCount:name fieldName:field tags:nil timestamp:time rumLinkKeys:nil];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field
                  tags:(NSDictionary *)tags timestamp:(int64_t)time {
    [self addMetricCount:name fieldName:field tags:tags timestamp:time rumLinkKeys:nil];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field
                  tags:(NSDictionary *)tags timestamp:(int64_t)time rumLinkKeys:(NSArray *)keys {
    if (FTMetricString(field)) [self addMetric:name tags:tags fields:@{field:@1LL} timestamp:time rumLinkKeys:keys];
}

- (void)addMetricCount:(NSString *)name fieldName:(NSString *)field tags:(NSDictionary *)tags
             timestamp:(int64_t)time rumLinkKeys:(NSArray *)keys samplingRate:(float)rate {
    if (FTMetricString(field)) {
        [self addMetric:name tags:tags fields:@{field:@1LL} timestamp:time rumLinkKeys:keys samplingRate:rate];
    }
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields {
    [self addMetric:name tags:tags fields:fields rumLinkKeys:nil];
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields
     samplingRate:(float)rate {
    [self addMetric:name tags:tags fields:fields rumLinkKeys:nil samplingRate:rate];
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags
           fields:(NSDictionary *)fields rumLinkKeys:(NSArray *)keys {
    FTSDKMetricPointWriter *writer = self.writer;
    [writer writeCustom:name tags:tags fields:fields time:[writer automaticTime]
                   keys:keys historical:NO samplingRate:nil];
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields
      rumLinkKeys:(NSArray *)keys samplingRate:(float)rate {
    FTSDKMetricPointWriter *writer = self.writer;
    [writer writeCustom:name tags:tags fields:fields time:[writer automaticTime]
                   keys:keys historical:NO samplingRate:@(rate)];
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields timestamp:(int64_t)time {
    [self addMetric:name tags:tags fields:fields timestamp:time rumLinkKeys:nil];
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags
           fields:(NSDictionary *)fields timestamp:(int64_t)time rumLinkKeys:(NSArray *)keys {
    [self.writer writeCustom:name tags:tags fields:fields time:time keys:keys historical:YES samplingRate:nil];
}

- (void)addMetric:(NSString *)name tags:(NSDictionary *)tags fields:(NSDictionary *)fields
        timestamp:(int64_t)time rumLinkKeys:(NSArray *)keys samplingRate:(float)rate {
    [self.writer writeCustom:name tags:tags fields:fields time:time keys:keys historical:YES samplingRate:@(rate)];
}

@end
