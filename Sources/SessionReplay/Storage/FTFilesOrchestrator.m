//
//  FTFilesOrchestrator.m
//  SessionReplay
//
//  Created by hulilei on 2024/6/21.
//
/*
 * This file is licensed under the Apache License Version 2.0.
 * This file contains software derived from software developed at Datadog (https://www.datadoghq.com/).
 * Copyright 2019-Present Datadog, Inc.
 *
 * Modifications Copyright 2021 Shanghai Guance Information Technology Co., Ltd.
 * This file has been translated/adapted to Objective-C with project-specific changes.
 */

#import "FTDiagnosticsBridge.h"
#import <TargetConditionals.h>
#if TARGET_OS_IOS || TARGET_OS_OSX

#import "FTFilesOrchestrator.h"
#import "FTFile.h"
#import "FTPerformancePreset.h"
#import "FTSessionReplayCoreImports.h"
#import "FTDirectory.h"
@interface FTFilesOrchestrator()
@property (nonatomic, copy) NSString *lastWritableFileName;
@property (nonatomic, assign) int lastWritableFileObjectsCount;
@property (nonatomic, assign) long long lastWritableFileApproximatedSize;
@property (nonatomic, strong) NSDate *lastWritableFileLastWriteDate;
@property (nonatomic, strong) FTDirectory *directory;
@property (nonatomic, copy) NSString *prefix;
@end
@implementation FTFilesOrchestrator
-(instancetype)initWithDirectory:(FTDirectory *)directory performance:(id <FTStoragePerformancePreset>)performance{
    self = [super init];
    if(self){
        _directory = directory;
        _performance = performance;
    }
    return self;
}
-(instancetype)initWithDirectory:(FTDirectory *)directory performance:(id <FTStoragePerformancePreset>)performance prefix:(NSString *)prefix{
    self = [self initWithDirectory:directory performance:performance];
    if (self) {
        _prefix = [prefix copy];
    }
    return self;
}

- (id<FTWritableFile>)getWritableFile:(long long)writeSize{
    return [self getWritableFile:writeSize forceNewFile:NO];
}
- (id<FTWritableFile>)getWritableFile:(long long)writeSize forceNewFile:(BOOL)force{
    if(![self validate:writeSize])
        return nil;
    id<FTWritableFile> lastWritableFile = nil;
    if(!force){
        lastWritableFile = [self reuseLastWritableFileIfPossible:writeSize];
    }
    if(lastWritableFile!=nil){
        self.lastWritableFileObjectsCount += 1;
        self.lastWritableFileApproximatedSize += writeSize;
        self.lastWritableFileLastWriteDate = [NSDate date];
        return lastWritableFile;
    }else{
        return [self createNewWritableFile:writeSize];
    }
}
- (BOOL)validate:(long long)writeSize{
    if(writeSize<=self.performance.maxObjectSize){
        return YES;
    }else{
        FTInnerLogWarning(@"data exceeds the maximum size of %lld bytes.",self.performance.maxObjectSize);
        return NO;
    }
}
- (id<FTWritableFile>)createNewWritableFile:(long long)writeSize{
    [self purgeFilesDirectoryIfNeeded];
    NSTimeInterval current = [[NSDate date] timeIntervalSinceReferenceDate];
    NSString *name = [NSString stringWithFormat:@"%.f",round(current*1000)];
    if (self.usesUniqueFileNames) name = [name stringByAppendingFormat:@"-%@", NSUUID.UUID.UUIDString];
    if (self.prefix.length > 0) {
        name = [NSString stringWithFormat:@"%@_%@", self.prefix, name];
    }
    FTFile *file = [self.directory createFile:name];
    if(file){
        self.lastWritableFileName = name;
        self.lastWritableFileObjectsCount = 1;
        self.lastWritableFileApproximatedSize = writeSize;
        self.lastWritableFileLastWriteDate = [NSDate date];
    }
    return file;
}
- (void)purgeFilesDirectoryIfNeeded{
    NSMutableArray<FTFile *> *filesSortedByCreationDate = [NSMutableArray arrayWithArray: [[self.directory files] sortedArrayUsingComparator:^NSComparisonResult(FTFile * obj1, FTFile * obj2) {
        return obj1.fileCreationDate > obj2.fileCreationDate;
    }]];
    
    __block long long accumulatedFilesSize = 0;
    [filesSortedByCreationDate enumerateObjectsUsingBlock:^(FTFile * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        accumulatedFilesSize += [obj size];
    }];
    
    if (accumulatedFilesSize > self.performance.maxDirectorySize) {
        long long sizeToFree = accumulatedFilesSize - self.performance.maxDirectorySize;
        long long sizeFreed = 0;
        while (sizeFreed<sizeToFree && !(filesSortedByCreationDate.count==0)) {
            FTFile *file = [filesSortedByCreationDate lastObject];
            [filesSortedByCreationDate removeLastObject];
            [file deleteFile];
            sizeFreed += file.size;
        }
    }
}
- (id<FTWritableFile>)reuseLastWritableFileIfPossible:(long long)writeSize{
    if(self.lastWritableFileName){
        if(![self.directory hasFileWithName:self.lastWritableFileName]){
            return nil;
        }
        FTFile *file = [self.directory fileWithName:self.lastWritableFileName];
        NSDate *lastFileCreationDate = file.fileCreationDate;
        NSTimeInterval lastFileAge = [[NSDate date] timeIntervalSinceDate:lastFileCreationDate];
        BOOL fileIsRecentEnough = lastFileAge <= self.performance.maxFileAgeForWrite;
        BOOL fileHasRoomForMore = [file size] + writeSize <= self.performance.maxFileSize;
        BOOL fileCanBeUsedMoreTimes = self.lastWritableFileObjectsCount + 1 <= self.performance.maxObjectsInFile;
        if(fileIsRecentEnough && fileHasRoomForMore && fileCanBeUsedMoreTimes){
            return file;
        }
    }
    return nil;
}
- (NSArray<FTFile *>*)getReadableFiles:(NSSet *)excludedFileNames limit:(int)limit{
    NSMutableArray<FTFile *> *deleteObsolete = [NSMutableArray new];
    [[self.directory files] enumerateObjectsUsingBlock:^(FTFile * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        FTFile *file = [self deleteFileIfItsObsolete:obj];
        if(file){
            [deleteObsolete addObject:file];
        }
    }];
    NSArray *filesFromOldest = [deleteObsolete sortedArrayUsingComparator:^NSComparisonResult(FTFile * obj1, FTFile * obj2) {
        NSComparisonResult order = [obj1.fileCreationDate compare:obj2.fileCreationDate];
        return order == NSOrderedSame ? [obj1.url.lastPathComponent compare:obj2.url.lastPathComponent] : order;
    }];
    NSMutableArray *readableArray = [NSMutableArray new];
    [filesFromOldest enumerateObjectsUsingBlock:^(FTFile * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        if(![excludedFileNames containsObject:obj.name]){
            [readableArray addObject:obj];
        }
    }];
    [FTDiagnosticsBridge record:@"backlog" channel:@"replay" count:readableArray.count bytes:-1 reason:@"observed_storage_files_before_age_filter"];
    if(self.ignoreFilesAgeWhenReading){
        NSInteger length = limit > readableArray.count?readableArray.count:limit;
        return [readableArray subarrayWithRange:NSMakeRange(0, length)];
    }
    __block NSInteger index = -1;
    if(readableArray.count == 0){
        return nil;
    }
    [readableArray enumerateObjectsUsingBlock:^(FTFile * obj, NSUInteger idx, BOOL * _Nonnull stop) {
        NSTimeInterval fileAge = [[NSDate date] timeIntervalSinceDate:obj.fileCreationDate];
        if(fileAge >= self.performance.minFileAgeForRead){
            index = idx;
        }else{
            *stop = YES;
        }
    }];
    if(index>=0){
        NSInteger length = limit > index+1?index+1:limit;
        return [readableArray subarrayWithRange:NSMakeRange(0, length)];
    }
    return nil;
}

- (void)deleteReadableFile:(nonnull id<FTReadableFile>)readableFile { 
    [readableFile deleteFile];
}

- (FTFile *)deleteFileIfItsObsolete:(FTFile *)file{
    NSTimeInterval fileAge = [[NSDate date] timeIntervalSinceDate:file.fileCreationDate];
    if(fileAge >= self.performance.maxFileAgeForRead){
        if([FTDiagnosticsBridge enabled]) [FTDiagnosticsBridge record:@"discard" channel:@"replay" count:1 bytes:file.size reason:@"expired_file"];
        [file deleteFile];
        return nil;
    }
    return file;
}
@end

#endif
