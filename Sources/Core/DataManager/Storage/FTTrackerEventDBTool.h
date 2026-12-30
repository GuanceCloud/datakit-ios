//
//  ZYSQLite3.h
//  FTMobileAgent
//
//  Created by hulilei on 2019/12/2.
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

#import <Foundation/Foundation.h>
#import "FTUploadProtocol.h"

NS_ASSUME_NONNULL_BEGIN
#define FT_DB_TRACE_EVENT_TABLE_NAME @"trace_event"
@class FTRecordModel;

/// Eviction results below zero abort the provisional insert.
enum {
    FTEvictionFailed = -1,
    FTEvictionNoSpace = -2,
};

@protocol FTStorageQuota <FTUploadCountProtocol>
- (void)didPromoteRUMCount:(NSInteger)count;
@end

/// Tool for operating database data
@interface FTTrackerEventDBTool : NSObject
/// Singleton
+ (nullable FTTrackerEventDBTool *)sharedManager;
/// Submit lifecycle work without opening SQLite or waiting for disk I/O on the caller.
+ (void)enqueueStorageOperation:(dispatch_block_t)operation;
#if TARGET_OS_OSX
/// AppKit termination only. Expiry leaves queued writes intact.
+ (void)waitForLifecycleWritesUntil:(dispatch_time_t)deadline;
#endif
/// Keep a cache policy decision and its SQL together, after earlier lifecycle work.
+ (void)performStorageOperation:(dispatch_block_t)operation;
/// Singleton
/// @param enableLimitWithDbSize whether to enable DB size limit related storage recovery
+ (nullable FTTrackerEventDBTool *)sharedManagerWithEnableLimitWithDbSize:(BOOL)enableLimitWithDbSize;
/// Singleton
/// @param dbPath database path
/// @param dbName database name
+ (nullable FTTrackerEventDBTool *)shareDatabaseWithPath:(nullable NSString *)dbPath dbName:(nullable NSString *)dbName;

/// Add an object to the database
/// @param item data to be recorded
-(BOOL)insertItem:(FTRecordModel *)item;

/// Add a group of objects to the database
/// @param items data to be recorded
-(BOOL)insertItemsWithDatas:(NSArray<FTRecordModel*> *)items;
/// Eviction runs inside one transaction, after insertion and optionally before it
/// when already full. Return cumulative removals or a negative eviction result.
/// The exclusive ID bound is LLONG_MAX before insertion, then the first new ID.
- (BOOL)insertItemsWithDatas:(NSArray<FTRecordModel *> *)items
               makeRoomFirst:(BOOL)makeRoomFirst
                    eviction:(NSInteger (^ _Nullable)(int64_t beforeID))evict;

/// Get all data from the database
-(NSArray *)getAllDatas;

/// Get data from the front end of the database according to specified type and quantity
/// @param recordSize number of data records to get
/// @param type data type
-(NSArray *)getFirstRecords:(NSUInteger)recordSize withType:(NSString *)type;

/// Storage queue only. Installed with the initial count snapshot, including on restart.
@property (nonatomic, weak, nullable) id<FTStorageQuota> quota;
/// Acknowledge the original SQLite page, including records coalesced for transport.
/// Returns the number of matching rows removed, or -1 on failure.
- (NSInteger)deleteUploadedRowsWithType:(NSString *)type recordIDs:(NSArray<NSString *> *)recordIDs;
- (BOOL)hasRecordsWithType:(NSString *)type;

/// Delete all data
-(BOOL)deleteAllDatas;

/// Delete log data
/// @param count delete the first count data
-(BOOL)deleteDataWithType:(NSString *)type count:(NSInteger)count;

-(BOOL)deleteDataWithCount:(NSInteger)count;
/// Actual removals for cache accounting. A failed delete removes no rows.
- (NSInteger)deleteOldestRowsWithType:(NSString *)type count:(NSInteger)count beforeID:(int64_t)firstID;
/// Advance the cursor only inside the current eviction transaction.
/// An empty set means no candidates. Nil indicates a database error.
- (nullable NSCountedSet<NSString *> *)deleteOldestUploadRows:(NSInteger)count beforeID:(int64_t)firstID cursor:(int64_t *)cursor;

- (BOOL)deleteDatasWithType:(NSString *)type;

- (BOOL)deleteDatasWithType:(NSString *)type toTime:(long long)toTime;
- (BOOL)deleteDatasWithType:(NSString *)type fromTime:(long long)fromTime toTime:(long long)toTime;

- (BOOL)updateDatasWithType:(NSString *)type toType:(NSString *)toType toTime:(long long)toTime;
- (BOOL)updateDatasWithType:(NSString *)type toType:(NSString *)toType fromTime:(long long)fromTime toTime:(long long)toTime;
/// Get total number of database data
- (NSInteger)getDatasCount;

/// Stops at the first eligible row. Error-sampled RUM still in cache is excluded.
- (BOOL)hasUploadData;
- (NSInteger)getUploadDatasCount;

/// Get total number of database data of a certain type
/// @param type data type
- (NSInteger)getDatasCountWithType:(NSString *)type;

- (long long)checkDatabaseSize;
/// Reject only if the protected cache rules out the incoming batch.
- (BOOL)protectedCacheBlocksBytes:(long long)bytes limit:(long long)limit logOnly:(BOOL)logOnly;

/// close db
- (void)close;
@end
NS_ASSUME_NONNULL_END
