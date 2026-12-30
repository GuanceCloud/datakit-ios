import GuanceSDK
import Foundation

final class ConsumerINVRule: NSObject, FTRUMNextViewActionPredicate {
    func isLastAction(_ params: FTRUMNextViewActionParams) -> Bool {
        params.actionType == "custom" && params.timeToNextViewNs <= 5_000_000_000
    }
}
final class ConsumerTNSRule: NSObject, FTRUMNetworkSettledResourcePredicate {
    func isInitialResource(_ params: FTRUMNetworkSettledResourceParams) -> Bool {
        params.resourceURL?.contains("/api/") == true && params.timeSinceViewStartNs >= 0
    }
}

@main
enum SwiftConsumer {
    static func main() {
        FTLog.enableCrashMonitorLog(true)
        let remoteConfig = FTRemoteConfigModel()
        remoteConfig.metricsSamplingRate = 12.5
        if FTSDKAgent.isInitialized() {
            _ = FTSDKAgent.sharedInstance()
        }
        let rum = FTRumConfig(appid: "app")
        rum.rumMetrics = [.stability, .active, .vital]
        let metrics = FTMetricsConfig()
        metrics.metricsSamplingRate = 12.5
        metrics.rumLinkKeys = ["app_id", "version"]
        if FTSDKAgent.isInitialized() {
            FTSDKAgent.sharedInstance().startMetrics(withConfigOptions: metrics)
            FTMetrics.sharedInstance().addMetricCount("business", fieldName: "share")
            let eventTime: Int64 = 1_797_811_350_000_000_123
            FTMetrics.sharedInstance().addMetricCount("business", fieldName: "share", timestamp: eventTime)
            FTMetrics.sharedInstance().addMetricCount("business", fieldName: "share", tags: ["result": "ok"],
                                                     timestamp: eventTime)
            FTMetrics.sharedInstance().addMetricCount("business", fieldName: "share", tags: nil,
                                                     timestamp: eventTime, rumLinkKeys: ["app_id"])
            FTMetrics.sharedInstance().addMetricCount("business", fieldName: "share", tags: nil,
                                                     timestamp: 1_797_811_350_000_000_000, rumLinkKeys: [], samplingRate: 100)
            FTMetrics.sharedInstance().addMetric("business", tags: nil, fields: ["duration_ms": 320],
                                                 rumLinkKeys: nil, samplingRate: 25)
            FTMetrics.sharedInstance().addMetric("business", tags: ["result": "success"],
                                                fields: ["duration_ms": 320], timestamp: 1_797_811_350_000_000_000)
        }
        rum.nextViewActionPredicate = FTRUMTimeBasedNextViewActionPredicate(maxTimeNs: 5_000_000_000)
        rum.networkSettledResourcePredicate = FTRUMTimeBasedNetworkSettledPredicate(thresholdNs: 200_000_000)
        rum.nextViewActionPredicate = ConsumerINVRule()
        rum.networkSettledResourcePredicate = ConsumerTNSRule()
        rum.nextViewActionPredicate = nil
        rum.networkSettledResourcePredicate = nil
#if canImport(UIKit)
        _ = FTDefaultActionTrackingHandler()
        _ = FTDefaultUIKitViewTrackingHandler()
#endif
    }
}
