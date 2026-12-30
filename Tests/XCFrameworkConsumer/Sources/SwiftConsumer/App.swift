import GuanceSDK

@main
enum SwiftConsumer {
    static func main() {
        FTLog.enableCrashMonitorLog(true)
        let remoteConfig = FTRemoteConfigModel()
        remoteConfig.metricsSamplingRate = 12.5
        if FTSDKAgent.isInitialized() {
            let metrics = FTMetricsConfig()
            metrics.metricsSamplingRate = 12.5
            FTSDKAgent.sharedInstance().startMetrics(withConfigOptions: metrics)
            FTMetrics.sharedInstance().addMetric("business", tags: nil, fields: ["duration_ms": 320], samplingRate: 25)
        }
#if canImport(UIKit)
        _ = FTDefaultActionTrackingHandler()
        _ = FTDefaultUIKitViewTrackingHandler()
#endif
    }
}
