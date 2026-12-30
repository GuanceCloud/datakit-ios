//
//  FTRUMActionHandler.m
//  FTMobileAgent
//
//  Created by hulilei on 2021/5/21.
//  Copyright 2021 Shanghai Guance Information Technology Co., Ltd.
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

#import "FTRUMActionHandler.h"
#import "NSDate+FTUtil.h"
#import "FTConstants.h"
#import "FTBaseInfoHandler.h"
#import "FTRUMContext.h"
#import "FTHeatmap.h"

static const NSTimeInterval actionMaxDuration = 5; // 5 seconds
static const NSTimeInterval discreteActionTimeoutDuration = 0.1;
@interface FTRUMActionHandler ()<FTRUMSessionProtocol>
@property (nonatomic, strong) FTRUMDependencies *dependencies;
@property (nonatomic, assign) FTRUMDataType type;
@property (nonatomic, strong) FTRUMContext *context;
@property (nonatomic, copy) NSString *action_name;
@property (nonatomic, copy) NSString *action_type;
@property (nonatomic, copy) NSString *action_id;
//field
@property (nonatomic, strong) NSDate *actionStartTime;
@property (nonatomic, assign) long long actionStartNs;
@property (nonatomic, assign) BOOL completed;
@property (nonatomic, assign) NSInteger actionLongTaskCount;
@property (nonatomic, assign) NSInteger actionResourcesCount;
@property (nonatomic, assign) NSInteger actionErrorCount;
@property (nonatomic, strong) NSDictionary *actionProperty;
@property (nonatomic, copy) NSSet<NSString *> *actionCustomKeys;//Add to field
@property (nonatomic, strong) FTHeatmapAttributes *heatmapAttributes;
//private
@property (nonatomic, assign) NSInteger activeResourcesCount;
@property (nonatomic, strong) NSDate *lastResourceEndDate;
@end
@implementation FTRUMActionHandler

-(instancetype)initWithModel:(FTRUMActionModel *)model context:(FTRUMContext *)context dependencies:(nonnull FTRUMDependencies *)dependencies{
    self = [super init];
    if (self) {
        self.dependencies = dependencies;
        self.assistant = self;

        self.actionStartTime = model.time;
        self.actionStartNs = model.tm;
        self.action_id = [FTBaseInfoHandler randomUUID];
        self.action_name = model.action_name;
        self.action_type = model.action_type;
        self.heatmapAttributes = model.heatmapAttributes;
        self.type = model.type;
        context.action_id = self.action_id;
        context.action_name = self.action_name;
        self.context = context;
        self.actionProperty = model.fields;
        self.actionCustomKeys = model.customFieldKeys ?: [NSSet set];
        self.context.action_id = self.action_id;
    }
    return  self;
}
- (BOOL)process:(FTRUMDataModel *)model context:(nonnull FTRUMPropertySnapshot *)context{
    if (self.completed) return NO;

    NSDate *timedOutDate = [self timedOutOrExpired:model.time];
    if(timedOutDate && [self allResourcesCompletedLoading]){
        [self writeActionData:timedOutDate context:context];
        return NO;
    }
    NSDate *maxDuration = [self timedOutMaxDuration:model.time];
    if (maxDuration) {
        [self writeActionData:maxDuration context:context];
        return NO;
    }
    switch (model.type) {
        case FTRUMDataViewStart:
        case FTRUMDataViewStop:
        case FTRUMDataStopAction:
            [self writeActionData:model.time context:context];
            return NO;
            break;
        case FTRUMDataError:{
            self.actionErrorCount++;
        }
            break;
        case FTRUMDataResourceStart:
            self.activeResourcesCount += 1;
            break;
        case FTRUMDataResourceComplete:
            self.actionResourcesCount += 1;
            self.activeResourcesCount -= 1;
            self.lastResourceEndDate = model.time;
            break;
        case FTRUMDataLongTask:
            self.actionLongTaskCount++;
            break;
        case FTRUMDataResourceError:
            self.actionErrorCount++;
            break;
        default:
            break;
    }
    return YES;
}

-(NSDate *)timedOutOrExpired:(NSDate*)currentTime{
    if(self.lastResourceEndDate){
        NSTimeInterval duration = [self.lastResourceEndDate timeIntervalSinceDate:_actionStartTime];
        BOOL expired = duration >= discreteActionTimeoutDuration;
        if(expired){
            return self.lastResourceEndDate;
        }
    }
    NSTimeInterval actionDuration = [currentTime  timeIntervalSinceDate:_actionStartTime];
    BOOL expired = actionDuration >= discreteActionTimeoutDuration;
    if(expired){
        return [_actionStartTime dateByAddingTimeInterval:discreteActionTimeoutDuration];
    }
    return  nil;
}
-(NSDate *)timedOutMaxDuration:(NSDate *)currentTime{
    NSTimeInterval actionDuration = [currentTime  timeIntervalSinceDate:_actionStartTime];
    BOOL expired = actionDuration >= actionMaxDuration;
    if(expired){
        return [_actionStartTime dateByAddingTimeInterval:actionMaxDuration];
    }
    return  nil;
}
-(BOOL)allResourcesCompletedLoading{
    return self.activeResourcesCount<=0;
}
-(void)writeActionData:(NSDate *)endDate context:(FTRUMPropertySnapshot *)context{
    NSMutableSet *customKeys = [NSMutableSet set];
    if (self.completed) return;
    self.completed = YES;
    NSNumber *duration =  [endDate timeIntervalSinceDate:self.actionStartTime] >= actionMaxDuration?@(actionMaxDuration*1000000000):[self.actionStartTime ft_nanosecondTimeIntervalToDate:endDate];
    NSDictionary *sessionViewActionTag = [self.context getGlobalSessionViewActionTags];
    
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    [fields setValue:duration forKey:FT_DURATION];
    [fields setValue:@(self.actionLongTaskCount) forKey:FT_KEY_ACTION_LONG_TASK_COUNT];
    [fields setValue:@(self.actionResourcesCount) forKey:FT_KEY_ACTION_RESOURCE_COUNT];
    [fields setValue:@(self.actionErrorCount) forKey:FT_KEY_ACTION_ERROR_COUNT];
    [fields addEntriesFromDictionary:self.context.sessionState.sessionFields ?: @{}];
    [fields setValue:[self.dependencies hasReplayForViewID:self.context.view_id] forKey:FT_SESSION_HAS_REPLAY];

    if(self.actionProperty && self.actionProperty.allKeys.count>0){
        FTRUMMergeProperties(fields, customKeys, self.actionProperty, self.actionCustomKeys);
    }
    NSDictionary *heatmapAction = [self.heatmapAttributes heatmapActionDictionary];
    if (heatmapAction.count > 0) {
        [fields addEntriesFromDictionary:heatmapAction ?: @{}];
    }
    NSMutableDictionary *tags = [NSMutableDictionary new];
    [tags addEntriesFromDictionary:sessionViewActionTag];
    [tags setValue:self.action_type forKey:FT_KEY_ACTION_TYPE];
    FTRUMWriteData *writeData = [self.dependencies newNativeWriteDataWithSource:FT_RUM_SOURCE_ACTION tags:tags fields:fields
        context:context customTagKeys:[NSSet set] customFieldKeys:customKeys time:self.actionStartNs];

    BOOL accepted = [self.dependencies.writer writeRUMData:writeData];
    if (accepted && self.acceptedActionHandler) {
        self.acceptedActionHandler(self.actionStartNs, self.action_name, self.action_type);
    }
    if (self.handler) {
        self.handler();
    }
}
@end
