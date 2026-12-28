//
//  FTCrashReportStore.h
//
//  Created by Nikolay Volosatov on 2024-08-28.
//
//  Copyright (c) 2012 Karl Stenerud. All rights reserved.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall remain in place
// in this source code.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.
//
#import <Foundation/Foundation.h>

#import "FTCrashReportFilter.h"

NS_ASSUME_NONNULL_BEGIN
@class FTCrashReportDictionary;
@class FTCrashReportStoreConfiguration;

typedef NS_ENUM(NSUInteger, FTCrashReportCleanupPolicy) {
    FTCrashReportCleanupPolicyNever,
    FTCrashReportCleanupPolicyOnSuccess,
    FTCrashReportCleanupPolicyAlways,
};

@interface FTCrashReportStore : NSObject
/** The default folder name inside the FTCrash install path that is used for report store.
 */
@property(nonatomic, class, copy, readonly) NSString *defaultInstallSubfolder;


#pragma mark - Configuration

/** The report sink where reports get sent.
 * This MUST be set or else the reporter will not send reports (although it will
 * still record them).
 *
 * Note: If you use an installation, it will automatically set this property.
 *       Do not modify it in such a case.
 */
@property(nonatomic, readwrite, strong, nullable) id<FTCrashReportFilter> sink;

/** What to do after sending reports via `-[FTCrashReportStore sendAllReportsWithCompletion:]`.
 *
 * - Use `FTCrashReportCleanupPolicyNever` if you manually manage the reports.
 * - Use `FTCrashReportCleanupPolicyAlways` if you are using an alert confirmation
 *   (otherwise it will nag the user incessantly until he selects "yes").
 * - Use `FTCrashReportCleanupPolicyOnSucess` for all other situations.
 *
 * Initial value is provided from store configuration.
 * If no configuration is provided, the default value from `FTCrashReportStoreConfiguration` is used.
 */
@property(nonatomic, assign) FTCrashReportCleanupPolicy reportCleanupPolicy;

/** The total number of unsent reports. Note: This is an expensive operation.
 */
@property(nonatomic, readonly, assign) NSInteger reportCount;

#pragma mark - Reports API

/// Read without delivering or deleting. Recovery checks installation ownership after disk I/O.
- (NSArray<FTCrashReportDictionary *> *)allReports;

/** Get all unsent report IDs. */
@property(nonatomic, readonly, strong) NSArray<NSNumber *> *reportIDs;

/** Send all outstanding crash reports to the current sink.
 * It will only attempt to send the most recent 5 reports. All others will be
 * deleted. Once the reports are successfully sent to the server, they may be
 * deleted locally, depending on the property "reportCleanupPolicy".
 *
 * @note Property "sink" MUST be set or else this method will call `onCompletion` with an error.
 *
 * @param onCompletion Called when sending is complete (nil = ignore).
 */
- (void)sendAllReportsWithCompletion:(nullable FTCrashReportFilterCompletion)onCompletion;

/** Get report.
 *
 * @param reportID An ID of report.
 *
 * @return A crash report with a dictionary value. The dectionary fields are described in FTCrashReportFields.h.
 */
- (nullable FTCrashReportDictionary *)reportForID:(int64_t)reportID;

/** Delete all unsent reports.
 */
- (void)deleteAllReports;

/** Delete report.
 *
 * @param reportID An ID of report to delete.
 */
- (void)deleteReportWithID:(int64_t)reportID;

@end
NS_ASSUME_NONNULL_END
