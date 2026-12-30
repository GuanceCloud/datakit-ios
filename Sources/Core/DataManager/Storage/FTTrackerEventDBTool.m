//
//  ZYSQLite3.m
//  FTMobileAgent
//
//  Created by hulilei on 2019/12/2.
//  Copyright © 2019 hll. All rights reserved.
//

#import "FTDiagnosticsBridge.h"
#import "FTTrackerEventDBTool.h"
#import "ZY_FMDB.h"
#import <sqlite3.h>
#import "FTRecordModel.h"
#import "FTInnerLog.h"
#import "FTConstants.h"
#import "FTInternalConstants.h"
#import "FTSDKCompat.h"
static NSString * const FT_DB_REMOTE_FILTER_CHECKED = @"remote_filter_checked";
static NSInteger const FT_DB_AUTO_VACUUM_INCREMENTAL = 2;
@interface FTTrackerEventDBTool ()
@property (nonatomic, strong) NSString *dbPath;
@property (nonatomic, strong) ZY_FMDatabaseQueue *dbQueue;
@property (nonatomic, assign) BOOL incrementalAutoVacuumEnabled;
/// Reuse the pressure check only on the same unchanged SQLite connection.
@property (nonatomic, weak) ZY_FMDatabase *cacheSizeDatabase;
@property (nonatomic) int cacheSizeRevision;
@property (nonatomic) long long cachedProtectedBytes;
@property (nonatomic) long long protectedPageBytes;
/// Log may only evict older Log rows, so its remaining pages include RUM and Metric.
@property (nonatomic) long long nonLogPageBytes;

@end
@implementation FTTrackerEventDBTool
static FTTrackerEventDBTool *dbTool = nil;
static dispatch_once_t onceToken;
static dispatch_queue_t storageQueue;
static NSMutableArray<dispatch_block_t> *pendingLifecycle;

+ (void)initialize {
    if (self == FTTrackerEventDBTool.class) {
        storageQueue = dispatch_queue_create("com.ft.storage", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(storageQueue, &storageQueue, &storageQueue, NULL);
    }
}

// Submit without waiting for SQLite. A synchronous caller can also
// run this work if all GCD workers are already waiting to access storage.
+ (void)enqueueStorageOperation:(dispatch_block_t)operation {
    @synchronized (self) {
        if (!pendingLifecycle) pendingLifecycle = [NSMutableArray array];
        [pendingLifecycle addObject:[operation copy]];
        if (pendingLifecycle.count > 1) return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self performStorageOperation:^{}];
    });
}

// Called only on storageQueue. Each pending operation belongs to exactly one drain.
+ (void)drainPendingLifecycle {
    NSArray *pending;
    @synchronized (self) {
        pending = pendingLifecycle;
        pendingLifecycle = nil;
    }
    for (dispatch_block_t work in pending) work();
}

#if TARGET_OS_OSX
+ (void)waitForLifecycleWritesUntil:(dispatch_time_t)deadline {
    if (dispatch_get_specific(&storageQueue)) return;
    // Direct submission lets GCD boost earlier serial work while the caller waits.
    dispatch_block_t drain = dispatch_block_create(0, ^{ [self drainPendingLifecycle]; });
    dispatch_async(storageQueue, drain);
    dispatch_block_wait(drain, deadline);
}
#endif

+ (void)performStorageOperation:(dispatch_block_t)operation {
    if (dispatch_get_specific(&storageQueue)) {
        operation();
        return;
    }
    dispatch_sync(storageQueue, ^{
        [self drainPendingLifecycle];
        operation();
    });
}

#pragma mark --Create database
+ (instancetype)sharedManager
{
    return [FTTrackerEventDBTool shareDatabaseWithPath:nil dbName:nil];
}
+ (instancetype)sharedManagerWithEnableLimitWithDbSize:(BOOL)enableLimitWithDbSize{
    return [FTTrackerEventDBTool shareDatabaseWithPath:nil dbName:nil enableLimitWithDbSize:enableLimitWithDbSize];
}
+ (instancetype)shareDatabaseWithPath:(NSString *)dbPath dbName:(NSString *)dbName{
    return [FTTrackerEventDBTool shareDatabaseWithPath:dbPath dbName:dbName enableLimitWithDbSize:NO];
}
+ (instancetype)shareDatabaseWithPath:(NSString *)dbPath dbName:(NSString *)dbName enableLimitWithDbSize:(BOOL)enableLimitWithDbSize{
    dispatch_once(&onceToken, ^{
        NSString *path = dbPath;
        NSString *name = dbName;
        if (!path) {
#if !TARGET_OS_TV
            path = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) lastObject];
#else
            path = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) lastObject];
#endif
        }
        if(!name){
            name = @"ZYFMDB.sqlite";
        }
        path = [path stringByAppendingPathComponent:name];
        ZY_FMDatabaseQueue *dbQueue = [ZY_FMDatabaseQueue databaseQueueWithPath:path];
        if (dbQueue) {
            dbTool = [[FTTrackerEventDBTool alloc]init];
            dbTool.dbPath = path;
            dbTool.dbQueue = dbQueue;
            // Schema setup runs under dispatch_once before any storage caller can use the connection.
            [dbTool createTableWithEnableLimitWithDbSize:enableLimitWithDbSize];
        }
    });
    if (!dbTool) {
        FTInnerLogError(@"database can not open !");
        return nil;
    };
    return dbTool;
}
- (id)copyWithZone:(struct _NSZone *)zone {
    return self;
}
- (id)mutableCopyWithZone:(struct _NSZone *)zone {
    return self;
}
- (void)createTableWithEnableLimitWithDbSize:(BOOL)enableLimitWithDbSize{
    @try {
        if (enableLimitWithDbSize) {
            [self enableIncrementalAutoVacuum];
        }
        [self createEventTable];
        [self enableWAL];
    } @catch (NSException *exception) {
        FTInnerLogError(@"%@",exception);
    }
}
-(void)createEventTable{
    if ([self zy_isExistTable:FT_DB_TRACE_EVENT_TABLE_NAME]) {
        [self migrateEventTableIfNeeded];
        return;
    }
    [[self dbQueue] inTransaction:^(ZY_FMDatabase *db, BOOL *rollback) {
        NSDictionary *keyTypes = @{@"_id":@"INTEGER",
                                   @"tm":@"INTEGER",
                                   @"data":@"TEXT",
                                   @"op":@"TEXT",
                                   FT_DB_REMOTE_FILTER_CHECKED:@"INTEGER DEFAULT 0",
        };
        
        NSMutableString *sql = [[NSMutableString alloc] initWithString:[NSString stringWithFormat:@"CREATE TABLE IF NOT EXISTS %@ (",FT_DB_TRACE_EVENT_TABLE_NAME]];
        int count = 0;
        for (NSString *key in keyTypes) {
            count++;
            [sql appendString:key];
            [sql appendString:@" "];
            [sql appendString:[keyTypes valueForKey:key]];
            if ([key isEqualToString:@"_id"]) {
                [sql appendString:@" primary key AUTOINCREMENT"];
            }
            if (count != [keyTypes count]) {
                [sql appendString:@", "];
            }
        }
        [sql appendString:@")"];
        BOOL success =[db executeUpdate:sql];
        FTInnerLogDebug(@"createTable success == %d",success);
    }];
}
- (void)migrateEventTableIfNeeded{
    [self.dbQueue inDatabase:^(ZY_FMDatabase *db){
        if (![self table:FT_DB_TRACE_EVENT_TABLE_NAME hasColumn:FT_DB_REMOTE_FILTER_CHECKED database:db]) {
            NSString *sqlStr = [NSString stringWithFormat:@"ALTER TABLE %@ ADD COLUMN %@ INTEGER DEFAULT 0",FT_DB_TRACE_EVENT_TABLE_NAME,FT_DB_REMOTE_FILTER_CHECKED];
            BOOL success = [db executeUpdate:sqlStr];
            FTInnerLogDebug(@"migrate %@ column %@ success == %d",FT_DB_TRACE_EVENT_TABLE_NAME,FT_DB_REMOTE_FILTER_CHECKED,success);
        }
    }];
}
- (BOOL)table:(NSString *)tableName hasColumn:(NSString *)columnName database:(ZY_FMDatabase *)db{
    NSString *sqlStr = [NSString stringWithFormat:@"PRAGMA table_info(%@)",tableName];
    ZY_FMResultSet *set = [db executeQuery:sqlStr];
    BOOL hasColumn = NO;
    while ([set next]) {
        NSString *name = [set stringForColumn:@"name"];
        if ([name isEqualToString:columnName]) {
            hasColumn = YES;
            break;
        }
    }
    [set close];
    return hasColumn;
}
-(void)enableWAL{
    [self.dbQueue inDatabase:^(ZY_FMDatabase *db){
        ZY_FMResultSet *set = [db executeQuery:@"PRAGMA journal_mode=WAL;"];
        [set close];
    }];
}
-(BOOL)insertItem:(FTRecordModel *)item{
    __block BOOL success = NO;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"INSERT INTO %@ ( tm , data , op , %@) VALUES (  ? , ? , ? , ? );",FT_DB_TRACE_EVENT_TABLE_NAME,FT_DB_REMOTE_FILTER_CHECKED];
        success=  [db executeUpdate:sqlStr,@(item.tm),item.data,item.op,@(item.remoteFilterChecked)];
    }];
    if ([FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:success ? @"storage_write" : @"discard"
        channel:item.op count:1 bytes:success ? [item.data lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : -1
        reason:success ? @"sqlite_insert" : @"sqlite_write_failed"];
    return success;
}
-(BOOL)insertItemsWithDatas:(NSArray<FTRecordModel*> *)items{
    return [self insertItemsWithDatas:items makeRoomFirst:NO eviction:nil];
}
- (BOOL)insertItemsWithDatas:(NSArray<FTRecordModel *> *)items
               makeRoomFirst:(BOOL)makeRoomFirst
                    eviction:(NSInteger (^)(int64_t beforeID))evict {
    if (!items.count) return NO;
    __block BOOL committed = NO, noSpace = NO;
    [FTTrackerEventDBTool performStorageOperation:^{
        // Keep storage ownership throughout. The policy issues SQL outside
        // FMDB's non-reentrant block, on this same serialized connection.
        __block BOOL began = NO, inserted = NO;
        __block int64_t firstID = 0;
        @try {
            // A provisional row can split a page even if it is later deleted.
            // Measure an exhausted database before any insert can change its layout.
            if (makeRoomFirst && evict) {
                [self.dbQueue inDatabase:^(ZY_FMDatabase *db) { began = [db beginTransaction]; }];
                if (!began) return;
                NSInteger removed = evict(LLONG_MAX);
                if (removed == FTEvictionNoSpace) {
                    noSpace = YES;
                    [self rememberExhaustedPagesForLogOnly:[items.firstObject.op isEqualToString:FT_DATA_TYPE_LOGGING]];
                }
                if (removed < 0) return;
            }
            [self.dbQueue inDatabase:^(ZY_FMDatabase *db) {
                if (!began) began = [db beginTransaction];
                if (!began || !db.sqliteHandle || sqlite3_get_autocommit(db.sqliteHandle)) return;
                NSString *sql = [NSString stringWithFormat:@"INSERT INTO %@ (tm, data, op, %@) VALUES (?, ?, ?, ?)",
                                 FT_DB_TRACE_EVENT_TABLE_NAME, FT_DB_REMOTE_FILTER_CHECKED];
                for (FTRecordModel *item in items) {
                    if (![db executeUpdate:sql, @(item.tm), item.data, item.op, @(item.remoteFilterChecked)]) return;
                    if (!firstID) firstID = db.lastInsertRowId;
                }
                inserted = YES;
                if (!evict) committed = [db commit];
            }];
            if (!inserted || !evict) return;
            NSInteger removed = evict(firstID);
            noSpace = removed == FTEvictionNoSpace;
            if (removed < 0) return;
            [self.dbQueue inDatabase:^(ZY_FMDatabase *db) {
                if (!db.sqliteHandle || sqlite3_get_autocommit(db.sqliteHandle)) return;
                committed = [db commit];
                if (committed) [self didEvictRows:removed channel:@"other" database:db];
            }];
        } @finally {
            if (began && !committed) {
                __block BOOL close = NO;
                [self.dbQueue inDatabase:^(ZY_FMDatabase *db) {
                    // A failed statement may already have rolled back the transaction.
                    if (!db.sqliteHandle || sqlite3_get_autocommit(db.sqliteHandle)) return;
                    if (![db rollback]) close = YES;
                }];
                if (close) [self.dbQueue close];
            }
        }
    }];
    if ([FTDiagnosticsBridge enabled]) for (FTRecordModel *item in items) {
        [FTDiagnosticsBridge record:committed ? @"storage_write" : @"discard" channel:item.op count:1
                              bytes:committed ? [item.data lengthOfBytesUsingEncoding:NSUTF8StringEncoding] : -1
                             reason:committed ? @"sqlite_insert" : (noSpace ? @"cache_policy" : @"sqlite_rollback")];
    }
    return committed;
}
-(NSArray *)getAllDatas{
    NSString* sql = [NSString stringWithFormat:@"SELECT * FROM %@ ORDER BY tm ASC  ;",FT_DB_TRACE_EVENT_TABLE_NAME];
    return [self getDatasWithFormat:sql arguments:nil];
}

-(NSArray *)getFirstRecords:(NSUInteger)recordSize withType:(NSString *)type{
    if (recordSize == 0) {
        return @[];
    }
    NSString* sql = [NSString stringWithFormat:@"SELECT * FROM %@ WHERE op = ? ORDER BY _id ASC limit ? ;",FT_DB_TRACE_EVENT_TABLE_NAME];
    
    return [self getDatasWithFormat:sql arguments:@[type,@(recordSize)]];
}

-(NSArray *)getDatasWithFormat:(NSString *)format arguments:(NSArray *)arguments{
    __block  NSMutableArray *array = [NSMutableArray new];
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        //ORDER BY ID DESC --Find by ID in descending order: ORDER BY ID ASC --Find by ID in ascending order
        ZY_FMResultSet *set = nil;
        if (arguments && arguments.count > 0) {
            set = [db executeQuery:format withArgumentsInArray:arguments];
        } else {
            set = [db executeQuery:format];
        }
        if (!set) return;
        while(set.next) {
            //Create object and assign values
            FTRecordModel* item = [[FTRecordModel alloc]init];
            item.tm = [set longForColumn:@"tm"];
            item.data= [set stringForColumn:@"data"];
            item.op = [set stringForColumn:@"op"];
            item._id = [NSString stringWithFormat:@"%ld",[set longForColumn:@"_id"]];
            int remoteFilterCheckedColumn = [set columnIndexForName:FT_DB_REMOTE_FILTER_CHECKED];
            item.remoteFilterChecked = remoteFilterCheckedColumn >= 0 ? [set boolForColumnIndex:remoteFilterCheckedColumn] : NO;
            [array addObject:item];
        }
        [set close];
    }];
    return [array copy];
}
- (NSInteger)getDatasCount{
    __block NSInteger count =0;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"SELECT count(*) as 'count' FROM %@", FT_DB_TRACE_EVENT_TABLE_NAME];
        ZY_FMResultSet *set = [db executeQuery:sqlStr];
        while ([set next]) {
            count= [set intForColumn:@"count"];
        }
        [set close];
    }];
    return count;
}
- (BOOL)hasRecordsWithType:(NSString *)type {
    __block BOOL found = NO;
    [self zy_inDatabase:^(ZY_FMDatabase *db) {
        NSString *sql = [NSString stringWithFormat:@"SELECT 1 FROM %@ WHERE op = ? LIMIT 1", FT_DB_TRACE_EVENT_TABLE_NAME];
        ZY_FMResultSet *rows = [db executeQuery:sql, type];
        found = [rows next];
        [rows close];
    }];
    return found;
}
- (BOOL)hasUploadData {
    __block BOOL found = NO;
    [self zy_inDatabase:^(ZY_FMDatabase *db) {
        NSString *sql = [NSString stringWithFormat:@"SELECT 1 FROM %@ WHERE op IN (?, ?, ?) LIMIT 1", FT_DB_TRACE_EVENT_TABLE_NAME];
        ZY_FMResultSet *rows = [db executeQuery:sql, FT_DATA_TYPE_LOGGING, FT_DATA_TYPE_RUM, FT_DATA_TYPE_METRIC];
        found = [rows next];
        [rows close];
    }];
    return found;
}
- (NSInteger)getUploadDatasCount{
    __block NSInteger count =0;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"SELECT count(*) as 'count' FROM %@ WHERE op IN (?, ?, ?)", FT_DB_TRACE_EVENT_TABLE_NAME];
        ZY_FMResultSet *set = [db executeQuery:sqlStr,FT_DATA_TYPE_LOGGING,FT_DATA_TYPE_RUM,FT_DATA_TYPE_METRIC];
        while ([set next]) {
            count= [set intForColumn:@"count"];
        }
        [set close];
    }];
    return count;
}
- (NSInteger)getDatasCountWithType:(NSString *)op{
    __block NSInteger count =0;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"SELECT count(*) as 'count' FROM %@ WHERE op = ?", FT_DB_TRACE_EVENT_TABLE_NAME];
        ZY_FMResultSet *set = [db executeQuery:sqlStr,op];
        while ([set next]) {
            count= [set intForColumn:@"count"];
            [FTDiagnosticsBridge record:@"backlog" channel:op count:count bytes:-1 reason:@"observed_storage"];
        }
        [set close];
    }];
    return count;
}
- (NSInteger)deleteUploadedRowsWithType:(NSString *)type recordIDs:(NSArray<NSString *> *)recordIDs {
    if (!recordIDs.count) return 0;
    // Use only SQLite integer IDs. A single statement stays atomic even for pages
    // larger than the connection's bind variable limit.
    NSMutableString *ids = [NSMutableString string];
    for (NSString *identifier in recordIDs) {
        long long rowID = identifier.longLongValue;
        if (rowID <= 0) return -1;
        if (ids.length) [ids appendString:@","];
        [ids appendFormat:@"%lld", rowID];
    }
    NSString *sql = [NSString stringWithFormat:@"DELETE FROM %@ WHERE op = ? AND _id IN (%@)", FT_DB_TRACE_EVENT_TABLE_NAME, ids];
    __block NSInteger count = -1;
    [FTTrackerEventDBTool performStorageOperation:^{
        [self.dbQueue inDatabase:^(ZY_FMDatabase *db) {
            if (![db executeUpdate:sql, type]) return;
            count = db.changes;
            if ([FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"storage_remove" channel:type count:count bytes:-1 reason:@"upload_cleanup"];
            [self reclaimPagesForRemovedRows:count database:db];
        }];
        // A late HTTP response belongs to the quota currently tracking these rows.
        if (count <= 0) return;
        if ([type isEqualToString:FT_DATA_TYPE_LOGGING]) [self.quota uploadLogCount:count];
        if ([type isEqualToString:FT_DATA_TYPE_RUM]) [self.quota uploadRUMCount:count];
    }];
    return count;
}
-(BOOL)deleteDataWithType:(NSString *)type count:(NSInteger)count{
    return [self deleteOldestRowsWithType:type count:count beforeID:LLONG_MAX] >= 0;
}
- (NSInteger)deleteOldestRowsWithType:(NSString *)type count:(NSInteger)count beforeID:(int64_t)firstID {
    __block NSInteger removed = -1;
    [self zy_inDatabase:^(ZY_FMDatabase *db) {
        NSString *sql = [NSString stringWithFormat:@"DELETE FROM %@ WHERE _id IN (SELECT _id FROM %@ WHERE op = ? AND _id < ? ORDER BY _id LIMIT ?)", FT_DB_TRACE_EVENT_TABLE_NAME, FT_DB_TRACE_EVENT_TABLE_NAME];
        if (![db executeUpdate:sql, type, @(firstID), @(count)]) return;
        removed = db.changes;
        if (!db.isInTransaction) [self didEvictRows:removed channel:type database:db];
    }];
    return removed;
}
- (void)didEvictRows:(NSInteger)count channel:(NSString *)channel database:(ZY_FMDatabase *)db {
    if (count <= 0) return;
    if ([FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"storage_remove" channel:channel count:count bytes:-1 reason:@"capacity_cleanup"];
    [self reclaimPagesForRemovedRows:count database:db];
}
- (void)reclaimPagesForRemovedRows:(NSInteger)count database:(ZY_FMDatabase *)db {
    if (count <= 0 || !self.incrementalAutoVacuumEnabled) return;
    ZY_FMResultSet *set = [db executeQuery:[NSString stringWithFormat:@"PRAGMA incremental_vacuum(%ld)", (long)count]];
    [set close];
}
-(BOOL)deleteDataWithCount:(NSInteger)count{
    __block BOOL is;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"DELETE FROM %@ WHERE _id in (SELECT _id from '%@' ORDER by _id ASC LIMIT ?)",FT_DB_TRACE_EVENT_TABLE_NAME,FT_DB_TRACE_EVENT_TABLE_NAME];
        is = [db executeUpdate:sqlStr,@(count)];
        if (is) [self didEvictRows:db.changes channel:@"other" database:db];
    }];
    return is;
}
- (NSCountedSet<NSString *> *)deleteOldestUploadRows:(NSInteger)count beforeID:(int64_t)firstID cursor:(int64_t *)cursor {
    __block NSCountedSet *removed = nil;
    [self zy_inDatabase:^(ZY_FMDatabase *db) {
        // Inspect only the batch being evicted, on the same connection as the delete.
        NSString *query = [NSString stringWithFormat:@"SELECT _id, op FROM %@ WHERE op IN (?, ?, ?) AND _id > ? AND _id < ? ORDER BY _id LIMIT ?", FT_DB_TRACE_EVENT_TABLE_NAME];
        ZY_FMResultSet *rows = [db executeQuery:query, FT_DATA_TYPE_LOGGING, FT_DATA_TYPE_RUM, FT_DATA_TYPE_METRIC, @(*cursor), @(firstID), @(count)];
        if (!rows) return;
        NSError *error = nil;
        NSCountedSet *types = [NSCountedSet set];
        long long lastID = 0;
        while ([rows nextWithError:&error]) {
            lastID = [rows longLongIntForColumn:@"_id"];
            [types addObject:[rows stringForColumn:@"op"]];
        }
        [rows close];
        if (error) return;
        if (!types.count) {
            removed = types;
            return;
        }
        NSString *sql = [NSString stringWithFormat:@"DELETE FROM %@ WHERE op IN (?, ?, ?) AND _id > ? AND _id <= ?", FT_DB_TRACE_EVENT_TABLE_NAME];
        if (![db executeUpdate:sql, FT_DATA_TYPE_LOGGING, FT_DATA_TYPE_RUM, FT_DATA_TYPE_METRIC, @(*cursor), @(lastID)]) return;
        *cursor = lastID;
        removed = types;
        if (!db.isInTransaction) [self didEvictRows:db.changes channel:@"other" database:db];
    }];
    return removed;
}
-(BOOL)deleteAllDatas{
    __block BOOL is;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"DELETE FROM %@;",FT_DB_TRACE_EVENT_TABLE_NAME];
        is = [db executeUpdate:sqlStr];
        if(is && [FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"storage_remove" channel:@"other" count:db.changes bytes:-1 reason:@"explicit_cleanup"];
    }];
    return is;
}
- (BOOL)deleteDatasWithType:(NSString *)type{
    __block BOOL is;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"DELETE FROM %@ WHERE  op = ? ",FT_DB_TRACE_EVENT_TABLE_NAME];
        is = [db executeUpdate:sqlStr,type];
        if(is && [FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"storage_remove" channel:type count:db.changes bytes:-1 reason:@"explicit_cleanup"];
    }];
    return is;
}
- (BOOL)deleteDatasWithType:(NSString *)type toTime:(long long)toTime{
    __block BOOL is;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"DELETE FROM %@ WHERE _id in (SELECT _id from '%@' WHERE  op = ? AND tm < ? )",FT_DB_TRACE_EVENT_TABLE_NAME,FT_DB_TRACE_EVENT_TABLE_NAME];
        is = [db executeUpdate:sqlStr,type,@(toTime)];
        if(is && [FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"storage_remove" channel:type count:db.changes bytes:-1 reason:@"expired_or_cache_cleanup"];
    }];
    return is;
}
- (BOOL)deleteDatasWithType:(NSString *)type fromTime:(long long)fromTime toTime:(long long)toTime{
    __block BOOL is;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        NSString *sqlStr = [NSString stringWithFormat:@"DELETE FROM %@ WHERE _id in (SELECT _id from '%@' WHERE  op = ? AND tm >= ? AND tm <= ? )",FT_DB_TRACE_EVENT_TABLE_NAME,FT_DB_TRACE_EVENT_TABLE_NAME];
        is = [db executeUpdate:sqlStr,type,@(fromTime),@(toTime)];
        if(is && [FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"storage_remove" channel:type count:db.changes bytes:-1 reason:@"expired_or_cache_cleanup"];
    }];
    return is;
}
- (BOOL)updateDatasWithType:(NSString *)type toType:(NSString *)toType toTime:(long long)toTime{
    return [self updateDatasWithType:type toType:toType fromTime:LLONG_MIN toTime:toTime];
}
- (BOOL)updateDatasWithType:(NSString *)type toType:(NSString *)toType fromTime:(long long)fromTime toTime:(long long)toTime{
    __block BOOL success = NO;
    [FTTrackerEventDBTool performStorageOperation:^{
        __block NSInteger changed = 0;
        [self.dbQueue inDatabase:^(ZY_FMDatabase *db) {
            NSString *sql = [NSString stringWithFormat:@"UPDATE %@ SET op = ? WHERE tm BETWEEN ? AND ? AND op = ?", FT_DB_TRACE_EVENT_TABLE_NAME];
            success = [db executeUpdate:sql, toType, @(fromTime), @(toTime), type];
            if (success) changed = db.changes;
        }];
        if (changed && [type isEqualToString:FT_DATA_TYPE_RUM_CACHE] && [toType isEqualToString:FT_DATA_TYPE_RUM]) {
            [self.quota didPromoteRUMCount:changed];
        }
    }];
    return success;
}
- (void)close{
    [FTTrackerEventDBTool performStorageOperation:^{ [self.dbQueue close]; }];
}
static long pageSize = 0;
- (BOOL)protectedCacheBlocksBytes:(long long)bytes limit:(long long)limit logOnly:(BOOL)logOnly {
    __block BOOL blocked = NO;
    [self zy_inDatabase:^(ZY_FMDatabase *db) {
        if (!db.sqliteHandle) return;
        int revision = sqlite3_total_changes(db.sqliteHandle);
        if (self.cacheSizeDatabase != db || self.cacheSizeRevision != revision) {
            self.cacheSizeDatabase = nil;
            self.protectedPageBytes = 0;
            self.nonLogPageBytes = 0;
            NSString *sql = [NSString stringWithFormat:@"SELECT COALESCE(SUM(length(CAST(data AS BLOB))), 0) FROM %@ WHERE op = ?", FT_DB_TRACE_EVENT_TABLE_NAME];
            ZY_FMResultSet *rows = [db executeQuery:sql, FT_DATA_TYPE_RUM_CACHE];
            if ([rows next]) {
                self.cachedProtectedBytes = [rows longLongIntForColumnIndex:0];
                self.cacheSizeDatabase = db;
                self.cacheSizeRevision = revision;
            }
            [rows close];
            if (!self.cacheSizeDatabase) return;
        }
        // Free space on existing pages can fit a smaller batch. Do not add its bytes to page usage.
        blocked = self.protectedPageBytes >= limit || (logOnly && self.nonLogPageBytes >= limit)
            || self.cachedProtectedBytes + bytes >= limit;
    }];
    return blocked;
}

// Only a pre-insert attempt that exhausted all eligible rows can establish
// this limit. SQLite counts rolled-back changes and ROLLBACK keeps the revision.
- (void)rememberExhaustedPagesForLogOnly:(BOOL)logOnly {
    long long bytes = [self checkDatabaseSize];
    [self.dbQueue inDatabase:^(ZY_FMDatabase *db) {
        if (self.cacheSizeDatabase != db || !db.sqliteHandle || sqlite3_get_autocommit(db.sqliteHandle)) return;
        self.cacheSizeRevision = sqlite3_total_changes(db.sqliteHandle);
        if (logOnly) self.nonLogPageBytes = bytes;
        else self.protectedPageBytes = bytes;
    }];
}

- (long long)checkDatabaseSize {
    __block long long actualUsedSize = -1;
    [self zy_inDatabase:^(ZY_FMDatabase *db){
        if (pageSize <= 0) {
            ZY_FMResultSet *pageSizeSet = [db executeQuery:@"PRAGMA page_size;"];
            if ([pageSizeSet next]) {
                pageSize = [pageSizeSet longForColumn:@"page_size"];
            }
            [pageSizeSet close];
            
            if (pageSize <= 0) {
                FTInnerLogError(@"get page_size fail, default set 4096");
                pageSize = 4096;
            }
        }
        
        long totalPageCount = 0;
        ZY_FMResultSet *pageCountSet = [db executeQuery:@"PRAGMA page_count;"];
        if ([pageCountSet next]) {
            totalPageCount = [pageCountSet longForColumn:@"page_count"];
        }
        [pageCountSet close];
        
        long freePageCount = 0;
        ZY_FMResultSet *freePageSet = [db executeQuery:@"PRAGMA freelist_count;"];
        if ([freePageSet next]) {
            freePageCount = [freePageSet longForColumn:@"freelist_count"];
        }
        [freePageSet close];
        
        long usedPageCount = totalPageCount - freePageCount;
        actualUsedSize = (long long)usedPageCount * pageSize;
    }];
    return actualUsedSize;
}
- (BOOL)zy_isExistTable:(NSString *)tableName{
    __block NSInteger count = 0;
    [self.dbQueue inDatabase:^(ZY_FMDatabase *db){
        ZY_FMResultSet *set = [db executeQuery:@"SELECT count(*) as 'count' FROM sqlite_master "
                               "WHERE type ='table' and name = ?", tableName];
        while([set next]) {
            count = [set intForColumn:@"count"];
        }
        [set close];
    }];
    
    return count > 0;
}
- (void)zy_inDatabase:(void (^)(ZY_FMDatabase *db))block{
    [FTTrackerEventDBTool performStorageOperation:^{
        [self.dbQueue inDatabase:block];
    }];
}

- (NSInteger)autoVacuumModeWithDatabase:(ZY_FMDatabase *)db{
    NSInteger mode = 0;
    ZY_FMResultSet *set = [db executeQuery:@"PRAGMA auto_vacuum"];
    if ([set next]) {
        mode = [set intForColumnIndex:0];
    }
    [set close];
    return mode;
}

- (BOOL)enableIncrementalAutoVacuum{
    __block BOOL is;
    [self.dbQueue inDatabase:^(ZY_FMDatabase *db){
        is = [db executeUpdate:@"PRAGMA auto_vacuum = INCREMENTAL"];
        NSInteger mode = [self autoVacuumModeWithDatabase:db];
        self.incrementalAutoVacuumEnabled = mode == FT_DB_AUTO_VACUUM_INCREMENTAL;
        if(is){
            FTInnerLogDebug(@"PRAGMA auto_vacuum = INCREMENTAL Success, incrementalAutoVacuumEnabled = %d",self.incrementalAutoVacuumEnabled);
        }
    }];
    return is;
}
/**
 * Only used for testing.
 */
- (void)shutDown{
    [self close];
    onceToken = 0;
    dbTool = nil;
}
@end
