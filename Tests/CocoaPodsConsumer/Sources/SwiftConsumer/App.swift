import GuanceSDK

@main
enum SwiftConsumer {
    static func main() {
        FTLog.enableCrashMonitorLog(true)
        if FTSDKAgent.isInitialized() {
            _ = FTSDKAgent.sharedInstance()
        }
        _ = FTDefaultActionTrackingHandler()
        _ = FTDefaultUIKitViewTrackingHandler()
    }
}
