@import GuanceSDK;
#import <GuanceSDK/FTMessageReceiver.h>
#import <GuanceSDK/FTModuleManager.h>
#import <GuanceSDK/FTSessionReplayConfig+FrameworkIntegration.h>
#import <GuanceSDK/FTSRNodeSemantics.h>
#import <GuanceSDK/FTSRWireframe.h>

// Compile and link the supported lifecycle without starting or clearing the host SDK.
void checkReplayLifecycle(FTRumSessionReplay *replay, FTSessionReplayConfig *config) {
    config.startRecordingImmediately = NO;
    [replay startWithSessionReplayConfig:config];
    [replay startRecording];
    [replay stopRecording];
    [replay shutDown];
    [replay clearAllSessionReplayDataWithCompletion:^(BOOL success) {
        (void)success;
    }];
}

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
        FTDefaultActionTrackingHandler *actionHandler = [FTDefaultActionTrackingHandler new];
        FTDefaultUIKitViewTrackingHandler *viewHandler = [FTDefaultUIKitViewTrackingHandler new];
        FTSessionReplayConfig *replayConfig = [FTSessionReplayConfig new];
        replayConfig.additionalNodeRecorders = @[];
        FTSRNodeSemantics *semantics = [[FTSRNodeSemantics alloc] initWithSubtreeStrategy:NodeSubtreeStrategyRecord];
        NSDictionary *rumContext = [[FTRumSessionReplay sharedInstance] currentExternalRUMContext];
        id<FTMessageReceiver> receiver = nil;
        (void)[FTModuleManager sharedInstance];
        (void)FTMessageKeySessionHasReplay;
        (void)config;
        (void)agent;
        (void)actionHandler;
        (void)viewHandler;
        (void)replayConfig;
        (void)semantics;
        (void)rumContext;
        (void)receiver;
    }
    return 0;
}
