//
//  FTExtensionDataManager.m
//  FTWidgetExtension
//
//  Created by hulilei on 2022/9/9.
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

#import "FTExtensionDataManager.h"
#import "FTConstants.h"
void *FTAppExtensionQueueTag = &FTAppExtensionQueueTag;
static NSString * const FTQueueEntryID = @"_ft_queue_id";
NSString * const FT_MOBILE_CONFIG = @"MOBILE_CONFIG";
NSString * const FT_RUM_CONFIG = @"RUM_CONFIG";
NSString * const FT_TRACE_CONFIG = @"TRACE_CONFIG";
NSString * const FT_LOGGER_CONFIG = @"LOGGER_CONFIG";
@interface FTExtensionDataManager()
@property (nonatomic, strong) dispatch_queue_t appExtensionQueue;
@property (nonatomic, strong) NSMutableDictionary *filePaths;
@property (nonatomic, strong) NSMutableSet<NSString *> *importingGroups;
@end
@implementation FTExtensionDataManager
+ (instancetype)sharedInstance {
    static FTExtensionDataManager *manager = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        manager = [[FTExtensionDataManager alloc] init];
    });
    return manager;
}
- (instancetype)init {
    if (self = [super init]) {
        self.appExtensionQueue = dispatch_queue_create("com.ft.extension", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(self.appExtensionQueue, FTAppExtensionQueueTag, &FTAppExtensionQueueTag, NULL);
        _filePaths = [[NSMutableDictionary alloc]init];
        _importingGroups = [NSMutableSet set];
        _maxCount = NSIntegerMax;
    }
    return self;
}

- (void)setGroupIdentifierArray:(NSArray *)groupIdentifierArray {
    dispatch_block_t block = ^() {
        self->_groupIdentifierArray = groupIdentifierArray;
    };
    if (dispatch_get_specific(FTAppExtensionQueueTag)) {
        block();
    } else {
        dispatch_async(self.appExtensionQueue, block);
    }
}
- (NSArray *)groupIdentifierArray {
    @try {
        __block NSArray *groupArray = nil;
        dispatch_block_t block = ^() {
            groupArray = self->_groupIdentifierArray;
        };
        if (dispatch_get_specific(FTAppExtensionQueueTag)) {
            block();
        } else {
            dispatch_sync(self.appExtensionQueue, block);
        }
        return groupArray;
    } @catch (NSException *exception) {
        return nil;
    }
}
-(void)writeMobileConfig:(NSDictionary *)agentConfig{
    @try {
        [self writeConfig:agentConfig forKey:FT_MOBILE_CONFIG];
    } @catch (NSException *exception) {
        
    }
}
-(void)writeRumConfig:(NSDictionary *)rumConfig{
    @try {
        [self writeConfig:rumConfig forKey:FT_RUM_CONFIG];
    } @catch (NSException *exception) {
        
    }
}
-(void)writeTraceConfig:(NSDictionary *)traceConfig{
    @try {
        [self writeConfig:traceConfig forKey:FT_TRACE_CONFIG];
    } @catch (NSException *exception) {
        
    }
}
// Preserve ordering with group changes and subsequent reads without holding the SDK lock during I/O.
- (void)enqueueLoggerConfig:(NSDictionary *)loggerConfig {
    NSDictionary *snapshot = [loggerConfig copy];
    dispatch_async(self.appExtensionQueue, ^{
        [self writeLoggerConfig:snapshot];
    });
}
-(void)writeLoggerConfig:(NSDictionary *)loggerConfig{
    @try {
        [self writeConfig:loggerConfig forKey:FT_LOGGER_CONFIG];
    } @catch (NSException *exception) {
        
    }
}
-(void)writeConfig:(NSDictionary *)config forKey:(NSString *)key{
    if (config == nil) {
        return;
    }
    dispatch_block_t block = ^() {
        [self.groupIdentifierArray enumerateObjectsUsingBlock:^(NSString  *obj, NSUInteger idx, BOOL * _Nonnull stop) {
            NSString *path = [self filePathForConfigWithApplicationGroupIdentifier:obj];
            NSMutableDictionary *configDict = [[NSMutableDictionary alloc] initWithContentsOfFile:path];
            if (configDict.allKeys.count) {
                [configDict setObject:config forKey:key];
            } else {
                configDict = [NSMutableDictionary dictionaryWithDictionary:@{key:config}];
            }
            NSError *err = NULL;
            NSData *data= [NSPropertyListSerialization dataWithPropertyList:configDict
                                                                     format:NSPropertyListBinaryFormat_v1_0
                                                                    options:0
                                                                      error:&err];
            if (path.length && data.length) {
                [data  writeToFile:path options:NSDataWritingAtomic error:nil];
            }
        }];
    };
    if (dispatch_get_specific(FTAppExtensionQueueTag)) {
        block();
    } else {
        dispatch_sync(self.appExtensionQueue, block);
    }
}
-(NSDictionary *)getMobileConfigWithGroupIdentifier:(NSString *)groupIdentifier{
    return [self getConfigWithKey:FT_MOBILE_CONFIG groupIdentifier:groupIdentifier];
}
-(NSDictionary *)getRumConfigWithGroupIdentifier:(NSString *)groupIdentifier{
    return [self getConfigWithKey:FT_RUM_CONFIG groupIdentifier:groupIdentifier];
}
-(NSDictionary *)getTraceConfigWithGroupIdentifier:(NSString *)groupIdentifier{
    return [self getConfigWithKey:FT_TRACE_CONFIG groupIdentifier:groupIdentifier];
}
-(NSDictionary *)getLoggerConfigWithGroupIdentifier:(NSString *)groupIdentifier{
    return [self getConfigWithKey:FT_LOGGER_CONFIG groupIdentifier:groupIdentifier];
}
- (NSDictionary *)getConfigWithKey:(NSString *)key groupIdentifier:(NSString *)groupIdentifier{
    @try {
        __block NSDictionary *config = nil;

        dispatch_block_t block = ^() {
            NSString *path = [self filePathForConfigWithApplicationGroupIdentifier:groupIdentifier];
            NSDictionary *configDict = [[NSDictionary alloc] initWithContentsOfFile:path];
            config = [configDict valueForKey:key];
        };
        if (dispatch_get_specific(FTAppExtensionQueueTag)) {
            block();
        } else {
            dispatch_sync(self.appExtensionQueue, block);
        }
        return config;
    } @catch (NSException *exception) {
        return nil;
    }
}
- (NSUInteger)fileDataCountForGroupIdentifier:(NSString *)groupIdentifier {
    return [self readAllEventsWithGroupIdentifier:groupIdentifier].count;
}
- (NSString *)filePathForApplicationGroupIdentifier:(NSString *)groupIdentifier {
    @try {
        if (![groupIdentifier isKindOfClass:NSString.class] || !groupIdentifier.length) {
            return nil;
        }
        __block NSString *filePath = nil;
        dispatch_block_t block = ^() {
            NSURL *pathUrl = [[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:groupIdentifier] URLByAppendingPathComponent:@"ft_event_data.plist"];
            filePath = pathUrl.path;
        };
        if (dispatch_get_specific(FTAppExtensionQueueTag)) {
            block();
        } else {
            dispatch_sync(self.appExtensionQueue, block);
        }
        return filePath;
    } @catch (NSException *exception) {
        return nil;
    }
}
- (NSString *)filePathForConfigWithApplicationGroupIdentifier:(NSString *)groupIdentifier {
    @try {
        if (![groupIdentifier isKindOfClass:NSString.class] || !groupIdentifier.length) {
            return nil;
        }
        __block NSString *filePath = nil;
        dispatch_block_t block = ^() {
            NSString *fileKey = [@"config_" stringByAppendingString:groupIdentifier];
            filePath = [self.filePaths objectForKey:fileKey];
            if(!filePath){
                NSURL *pathUrl = [[[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:groupIdentifier] URLByAppendingPathComponent:@"ft_config.plist"];
                filePath = pathUrl.path;
                if(![[NSFileManager defaultManager] fileExistsAtPath:filePath]) {
                    [[NSFileManager defaultManager] createFileAtPath:filePath contents:nil attributes:nil];
                }
                [self.filePaths setValue:filePath forKey:fileKey];
            }
        };
        if (dispatch_get_specific(FTAppExtensionQueueTag)) {
            block();
        } else {
            dispatch_sync(self.appExtensionQueue, block);
        }
        return filePath;
    } @catch (NSException *exception) {
        return nil;
    }
}
- (BOOL)writeRumEventType:(NSString *)eventType tags:(NSDictionary *)tags fields:(NSDictionary *)fields tm:(long long)tm groupIdentifier:(NSString *)groupIdentifier {
    @try {
        if (eventType == nil) {
            return NO;
        }
        if (groupIdentifier == nil || groupIdentifier.length == 0) {
            return NO;
        }
        NSDictionary *event = @{@"dataType":FT_DATA_TYPE_RUM,
                                @"eventType": eventType,
                                @"fields": fields ? : @{},
                                @"tags": tags ? : @{},
                                @"tm":[NSNumber numberWithLongLong:tm]};
        return  [self writeEvent:event groupIdentifier:groupIdentifier];
    } @catch (NSException *exception) {
        return NO;
    }
}
- (BOOL)writeLoggerTags:(NSDictionary *)tags fields:(NSDictionary *)fields tm:(long long)tm groupIdentifier:(NSString *)groupIdentifier{
    @try {
        if (groupIdentifier == nil || groupIdentifier.length == 0) {
            return NO;
        }
        NSDictionary *event = @{@"dataType":FT_DATA_TYPE_LOGGING,
                                @"fields": fields ? : @{},
                                @"tags": tags ? : @{},
                                @"tm":[NSNumber numberWithLongLong:tm]};
        return [self writeEvent:event groupIdentifier:groupIdentifier];
    } @catch (NSException *exception) {
        return NO;
    }
}
// Atomic replacement protects readers. Coordinate each read-modify-write with
// the other processes sharing the group, without holding the file during import.
- (BOOL)updateEventsForGroup:(NSString *)group change:(BOOL (^)(NSMutableArray *entries))change {
    if (![group isKindOfClass:NSString.class] || !group.length) return NO;
    __block BOOL updated = NO;
    dispatch_block_t block = ^{
        NSString *path = [self filePathForApplicationGroupIdentifier:group];
        if (!path.length) return;
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        [coordinator coordinateWritingItemAtURL:[NSURL fileURLWithPath:path] options:0 error:nil byAccessor:^(NSURL *url) {
            NSMutableArray *entries = [[NSMutableArray alloc] initWithContentsOfURL:url] ?: [NSMutableArray array];
            if (!change(entries)) return;
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:entries
                format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
            updated = [data writeToURL:url options:NSDataWritingAtomic error:nil];
        }];
    };
    if (dispatch_get_specific(FTAppExtensionQueueTag)) block();
    else dispatch_sync(self.appExtensionQueue, block);
    return updated;
}

- (BOOL)writeEvent:(NSDictionary *)event groupIdentifier:(NSString *)groupIdentifier {
    if (!event) return NO;
    return [self updateEventsForGroup:groupIdentifier change:^BOOL(NSMutableArray *entries) {
        if (entries.count && entries.count >= self.maxCount) [entries removeObjectAtIndex:0];
        // Identical events, including equal timestamps, are independent queue entries.
        NSMutableDictionary *entry = [event mutableCopy];
        entry[FTQueueEntryID] = NSUUID.UUID.UUIDString;
        [entries addObject:entry];
        return YES;
    }];
}

- (NSArray *)readAllEventsWithGroupIdentifier:(NSString *)groupIdentifier {
    return [self eventsForGroup:groupIdentifier tailID:nil];
}

- (NSArray *)eventsForGroup:(NSString *)group tailID:(NSString * __autoreleasing *)tailID {
    @try {
        if (![group isKindOfClass:NSString.class] || !group.length) return @[];
        __block NSMutableArray *events;
        dispatch_block_t block = ^{
            NSString *path = [self filePathForApplicationGroupIdentifier:group];
            events = [[NSMutableArray alloc] initWithContentsOfFile:path];
        };
        if (dispatch_get_specific(FTAppExtensionQueueTag)) block();
        else dispatch_sync(self.appExtensionQueue, block);
        if (tailID) *tailID = events.lastObject[FTQueueEntryID];
        // Keep queue metadata out of public reads, modifiers and completion callbacks.
        for (NSUInteger i = 0; i < events.count; i++) {
            if (!events[i][FTQueueEntryID]) continue;
            NSMutableDictionary *event = [events[i] mutableCopy];
            [event removeObjectForKey:FTQueueEntryID];
            events[i] = event;
        }
        return events;
    } @catch (NSException *exception) {
        return @[];
    }
}

// A modifier may reenter the host or restart it. Claim the group across
// installations without holding a lock or the file queue during callbacks.
- (NSArray *)consumeEventsForGroup:(NSString *)group consumer:(BOOL (^)(NSArray *events))consumer {
    group = [group copy];
    @synchronized (_importingGroups) {
        if ([_importingGroups containsObject:group]) return @[];
        [_importingGroups addObject:group];
    }
    @try {
        NSString *tailID = nil;
        NSArray *events = [self eventsForGroup:group tailID:&tailID];
        if (!events.count) return events;
        if (!consumer(events)) return @[];
        [self updateEventsForGroup:group change:^BOOL(NSMutableArray *entries) {
            NSUInteger end = 0;
            if (tailID) {
                // FIFO rollover can remove part or all of the original snapshot.
                NSUInteger index = [entries indexOfObjectPassingTest:^BOOL(NSDictionary *entry, NSUInteger idx, BOOL *stop) {
                    return [tailID isEqual:entry[FTQueueEntryID]];
                }];
                if (index == NSNotFound) return NO;
                end = index + 1;
            } else {
                // Pre-upgrade files have no IDs. New appends always have one.
                while (end < entries.count && end < events.count && !entries[end][FTQueueEntryID]) end++;
            }
            if (!end) return NO;
            [entries removeObjectsInRange:NSMakeRange(0, end)];
            return YES;
        }];
        return events;
    } @finally {
        @synchronized (_importingGroups) {
            [_importingGroups removeObject:group];
        }
    }
}

- (BOOL)deleteEventsWithGroupIdentifier:(NSString *)groupIdentifier {
    @try {
        return [self updateEventsForGroup:groupIdentifier change:^BOOL(NSMutableArray *entries) {
            [entries removeAllObjects];
            return YES;
        }];
    } @catch (NSException *exception) {
        return NO;
    }
}
@end
