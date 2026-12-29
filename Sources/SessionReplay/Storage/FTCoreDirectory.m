//
//  FTCoreDirectory.m
//  SessionReplay
//
//  Created by hulilei on 2026/6/4.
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

#import "FTCoreDirectory.h"
#import "FTDirectory.h"
#import <errno.h>
#import <sys/stat.h>
#import <unistd.h>
#import "FTFeatureDirectories.h"

@implementation FTCoreDirectory

- (instancetype)initWithDirectory:(FTDirectory *)directory{
    self = [super init];
    if (self) {
        _directory = directory;
    }
    return self;
}

- (instancetype)initWithSubdirectoryPath:(NSString *)path{
    // Keep the location, not the result of a one-time mkdir. A cold clear must
    // also be able to inspect a missing or obstructed root without creating it.
    NSURL *cache = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *url = [cache URLByAppendingPathComponent:path isDirectory:YES];
    if (!url) return nil;
    return [self initWithDirectory:[[FTDirectory alloc] initWithUrl:url]];
}

// Do not infer absence from a failed lookup of a child below a non-directory
// or inaccessible root. Only ENOENT establishes that there is nothing to clear.
- (BOOL)canInspectRoot {
    const char *path = self.directory.url.fileSystemRepresentation;
    if (!path) return NO;
    struct stat info;
    if (lstat(path, &info) != 0) return errno == ENOENT;
    return S_ISDIR(info.st_mode) && access(path, R_OK | X_OK) == 0;
}

static BOOL FTWritableReplayDirectory(FTDirectory *directory) {
    const char *path = directory.url.fileSystemRepresentation;
    struct stat info;
    return path && lstat(path, &info) == 0 && S_ISDIR(info.st_mode) && access(path, R_OK | W_OK | X_OK) == 0;
}

- (FTFeatureDirectories *)writableDirectoriesForFeatureName:(NSString *)featureName {
    if (![self canInspectRoot]) return nil;
    FTFeatureDirectories *dirs = [self featureDirectoriesForFeatureName:featureName];
    // Pending cleanup has its own isolation and retry policy. Both authorized
    // routes are required even when the current session is normally sampled.
    if (!FTWritableReplayDirectory(dirs.granted) || !FTWritableReplayDirectory(dirs.errorSampled)) return nil;
    return dirs;
}

- (FTFeatureDirectories *)featureDirectoriesForFeatureName:(NSString *)featureName{
    FTDirectory *granted = [self.directory createSubdirectoryWithPath:featureName];
    if (!granted) {
        return nil;
    }
    FTDirectory *pending = [self.directory createSubdirectoryWithPath:[featureName stringByAppendingString:@".pending"]];
    FTDirectory *errorSampled = [self.directory createSubdirectoryWithPath:[featureName stringByAppendingString:@".cache"]];
    FTDirectory *pendingCache = [self.directory createSubdirectoryWithPath:[featureName stringByAppendingString:@".pending.cache"]];
    return [[FTFeatureDirectories alloc]initWithGranted:granted
                                                pending:pending
                                           errorSampled:errorSampled
                                    pendingErrorSampled:pendingCache];
}

@end

#endif
