@import GuanceSDK;
#import <GuanceSDK/FTMessageReceiver.h>
#import <GuanceSDK/FTModuleManager.h>
#import <GuanceSDK/FTSessionReplayConfig+FrameworkIntegration.h>
#import <GuanceSDK/FTSRNodeSemantics.h>
#import <GuanceSDK/FTSRWireframe.h>

int main(void) {
    @autoreleasepool {
        [FTLog enableCrashMonitorLog:YES];
        FTSDKConfig *config = [[FTSDKConfig alloc] initWithDatakitUrl:@"https://example.com"];
        FTSDKAgent *agent = [FTSDKAgent isInitialized] ? [FTSDKAgent sharedInstance] : nil;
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
