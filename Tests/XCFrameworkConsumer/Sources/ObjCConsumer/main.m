@import GuanceSDK;

int main(void) {
    @autoreleasepool {
        [FTLog enableCrashMonitorLog:YES];
        FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:@"https://example.com"];
        FTSDKAgent *agent = [FTSDKAgent isInitialized] ? [FTSDKAgent sharedInstance] : nil;
        FTRemoteConfigModel *remoteConfig = [FTRemoteConfigModel new];
        remoteConfig.metricsSamplingRate = @12.5;
        FTMetricsConfig *metrics = [FTMetricsConfig new];
        metrics.metricsSamplingRate = 12.5f;
        if (agent) {
            [agent startMetricsWithConfigOptions:metrics];
            [[FTMetrics sharedInstance] addMetricCount:@"business" fieldName:@"share" samplingRate:100];
        }
#if TARGET_OS_IOS || TARGET_OS_TV
        FTDefaultActionTrackingHandler *actionHandler = [FTDefaultActionTrackingHandler new];
        FTDefaultUIKitViewTrackingHandler *viewHandler = [FTDefaultUIKitViewTrackingHandler new];
        (void)actionHandler;
        (void)viewHandler;
#endif
        (void)config;
        (void)agent;
    }
    return 0;
}
