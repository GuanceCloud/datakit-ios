//
//  FTDirectory.m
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

#import <TargetConditionals.h>
#if TARGET_OS_IOS || TARGET_OS_OSX

#import "FTDirectory.h"
#import "FTFile.h"
#import "FTSessionReplayCoreImports.h"

static BOOL FTDirectoryIsMissing(NSError *error) {
    return [error.domain isEqualToString:NSCocoaErrorDomain] &&
           (error.code == NSFileReadNoSuchFileError || error.code == NSFileNoSuchFileError);
}

@interface FTDirectory()
@property (nonatomic, strong, readwrite) NSURL *url;

@end
@implementation FTDirectory
-(instancetype)initWithSubdirectoryPath:(NSString *)path{
    return [[self cache] createSubdirectoryWithPath:path];
}
-(instancetype)initWithUrl:(NSURL *)url{
    self = [super init];
    if(self){
        _url = url;
    }
    return self;
}
- (FTDirectory *)createSubdirectoryWithPath:(NSString *)path{
    NSURL *subdirectoryURL = [self.url URLByAppendingPathComponent:path isDirectory:YES];
    NSError *error;
    BOOL success = [[NSFileManager defaultManager] createDirectoryAtURL:subdirectoryURL withIntermediateDirectories:YES attributes:nil error:&error];
    if(success){
        return [[FTDirectory alloc] initWithUrl:subdirectoryURL];
    }
    if(error){
        FTInnerLogError(@"Create directory at %@ fail with error : %@",path,error.localizedDescription);
    }
    return nil;
}
- (NSDate *)modifiedAt{
    NSError *error;
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:self.url.path error:&error];
    if(error){
        FTInnerLogError(@"Get file[%@] attributes fail with error : %@",self.url.path,error.localizedDescription);
    }else{
        NSDate *date = [attributes fileCreationDate];
        return date;
    }
    return nil;
}
- (FTFile *)createFile:(NSString *)fileName{
    NSURL *fileURL = [self.url URLByAppendingPathComponent:fileName isDirectory:NO];
    
    BOOL result = [[NSFileManager defaultManager] createFileAtPath:fileURL.path contents:nil attributes:nil];
    if(result == YES){
        return [[FTFile alloc]initWithUrl:fileURL];
    }else{
        FTInnerLogError(@"Create file[%@] attributes fail.",fileURL.path);
    }
    return nil;
}
- (BOOL)hasFileWithName:(NSString *)fileName{
    NSURL *fileUrl = [self.url URLByAppendingPathComponent:fileName isDirectory:NO];
    return [[NSFileManager defaultManager] fileExistsAtPath:fileUrl.path];
}
- (FTFile *)fileWithName:(NSString *)fileName{
    if([self hasFileWithName:fileName]){
        NSURL *fileUrl = [self.url URLByAppendingPathComponent:fileName isDirectory:NO];
        return [[FTFile alloc]initWithUrl:fileUrl];
    }
    return nil;
}
- (NSArray<FTFile*>*)files{
    NSMutableArray *array = [NSMutableArray new];
    NSError *error;
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager] contentsOfDirectoryAtURL:self.url includingPropertiesForKeys:@[NSURLIsRegularFileKey,NSURLCanonicalPathKey] options:0 error:&error];
    if(urls && urls.count>0){
        [urls enumerateObjectsUsingBlock:^(NSURL * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
            [array addObject:[[FTFile alloc]initWithUrl:obj]];
        }];
    }
    return array;
}
+ (BOOL)removeIndexAtURL:(NSURL *)url {
    if (!url) return NO;
    NSError *error = nil;
    return [NSFileManager.defaultManager removeItemAtURL:url error:&error] || FTDirectoryIsMissing(error);
}

- (BOOL)deleteAllFiles {
    NSFileManager *files = NSFileManager.defaultManager;
    NSError *attributesError = nil;
    NSDictionary *attributes = [files attributesOfItemAtPath:self.url.path error:&attributesError];
    if (!attributes) return FTDirectoryIsMissing(attributesError);
    if (![attributes.fileType isEqualToString:NSFileTypeDirectory]) return NO;

    FTDirectory *temporaryDirectory = [[FTDirectory alloc] initWithSubdirectoryPath:NSUUID.UUID.UUIDString];
    if (temporaryDirectory) {
        __block BOOL replaced = NO;
        [self retry:3 delay:0.001 block:^(NSError **error) {
            NSError *replaceError = nil;
            replaced = [files replaceItemAtURL:self.url
                                 withItemAtURL:temporaryDirectory.url
                                backupItemName:nil
                                       options:0
                              resultingItemURL:nil
                                         error:&replaceError];
            *error = replaceError;
        }];
        [files removeItemAtURL:temporaryDirectory.url error:nil];
        if (replaced) return YES;
    }

    // A failed replacement can still leave an empty or already absent directory.
    NSError *readError = nil;
    NSArray<NSURL *> *entries = [files contentsOfDirectoryAtURL:self.url
                                     includingPropertiesForKeys:nil
                                                        options:0
                                                          error:&readError];
    if (entries) return entries.count == 0;
    return FTDirectoryIsMissing(readError);
}
- (void)moveFile:(FTFile *)file admission:(BOOL (^)(void))admission {
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *name = file.url.lastPathComponent;
    NSURL *destination = [self.url URLByAppendingPathComponent:name];
    if ([self hasFileWithName:name]) {
        if ([files contentsEqualAtPath:file.url.path andPath:destination.path]) {
            if (!admission || admission()) [file deleteFile];
            return;
        }
        // Existing SDK versions could reuse a timestamp-only filename.
        destination = [self.url URLByAppendingPathComponent:
            [name stringByAppendingFormat:@"-%@", NSUUID.UUID.UUIDString]];
    }
    if (!admission || admission()) [files moveItemAtURL:file.url toURL:destination error:nil];
}
- (void)moveAllFilesToDestinationDirectory:(FTDirectory *)directory{
    [[self files] enumerateObjectsUsingBlock:^(FTFile * _Nonnull obj, NSUInteger idx, BOOL * _Nonnull stop) {
        NSURL *destinationFileURL = [directory.url URLByAppendingPathComponent:obj.name];
        [self retry:3 delay:0.001 block:^(NSError **error) {
            NSError *lastCriticalError = nil;
            [[NSFileManager defaultManager] moveItemAtURL:obj.url toURL:destinationFileURL error:&lastCriticalError];
            if (error != NULL) {
               *error = lastCriticalError;
            }
        }];
    }];
}
- (void)retry:(NSUInteger)times delay:(NSTimeInterval)delay block:(void(^)(NSError **error))block{
    NSError *error;
    int count = 0;
    do {
        count++;
        block(&error);
        if(error){
            [NSThread sleepForTimeInterval:delay];
        }
    } while (error!=nil&&count<times);
}
- (instancetype)cache{
    NSURL *cachesDirectoryURL = [[[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] firstObject];
    return [self initWithUrl:cachesDirectoryURL];
}
@end

#endif
