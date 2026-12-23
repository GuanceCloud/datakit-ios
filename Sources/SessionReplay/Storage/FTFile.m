//
//  FTFile.m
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

#import "FTFile.h"
@interface FTFile()

@end
@implementation FTFile
-(instancetype)initWithUrl:(NSURL *)url{
    self = [super init];
    if(self){
        _url = url;
        _name = [url lastPathComponent];
        [self removeNamePrefixAndSeparator];
    }
    return self;
}
- (NSDate *)modifiedAt{
    NSError *error;
    NSDate *date = [[[NSFileManager defaultManager] attributesOfItemAtPath:self.url.path error:&error] fileCreationDate];
    return date;
}
- (void)append:(NSData *)data {
    [self appendWithResult:data];
}
- (BOOL)appendWithResult:(NSData *)data {
    NSError *error = nil;
    NSFileHandle *fileHandle = [NSFileHandle fileHandleForWritingToURL:self.url error:&error];
    BOOL written = fileHandle && !error;
    if (written) written = [fileHandle seekToEndReturningOffset:nil error:&error];
    if (written) written = [fileHandle writeData:data error:&error];
    NSError *closeError = nil;
    if (fileHandle) written = [fileHandle closeAndReturnError:&closeError] && written;
    written = written && !error && !closeError;
    [FTDiagnosticsBridge record:written ? @"storage_write" : @"discard" channel:@"replay"
                          count:-1 bytes:written ? data.length : -1 reason:@"file_append"];
    return written;
}
- (void)write:(NSData *)data{
    NSError *error;
    BOOL written = [data writeToURL:self.url options:NSDataWritingAtomic error:&error];
    [FTDiagnosticsBridge record:written ? @"storage_write" : @"discard" channel:@"replay" count:-1 bytes:written ? data.length : -1 reason:@"file_write"];
}
- (NSInputStream *)stream{
    NSInputStream *stream = [NSInputStream inputStreamWithURL:self.url];
    return stream;
}
- (long long)size{
    NSError *error;
    long long size = [[[NSFileManager defaultManager] attributesOfItemAtPath:self.url.path error:&error] fileSize];
    return size;
}
- (void)deleteFile{
    NSError *error;
    int64_t bytes = [FTDiagnosticsBridge enabled] ? self.size : -1;
    BOOL removed = [[NSFileManager defaultManager] removeItemAtURL:self.url error:&error];
    if(removed)[FTDiagnosticsBridge record:@"storage_remove" channel:@"replay" count:1 bytes:bytes reason:@"file_delete"];
}
-(NSDate *)fileCreationDate{
    if(!_fileCreationDate){
        NSTimeInterval time = self.name?[self.name doubleValue]/1000:0;
        _fileCreationDate = [NSDate dateWithTimeIntervalSinceReferenceDate:time];
    }
    return _fileCreationDate;
}
- (void)removeNamePrefixAndSeparator{
    if (!self.name) {
        return;
    }
    NSString *separator = @"_";
    NSRange lastSeparatorRange = [self.name rangeOfString:separator options:NSBackwardsSearch];
    if (lastSeparatorRange.location != NSNotFound) {
        NSString *pureName = [self.name substringFromIndex:lastSeparatorRange.location + 1];
        if (pureName.length > 0 ) {
            self.name = pureName;
        }
    }
}
@end

#endif
