# Guance Cloud SDK for iOS, tvOS, and macOS

![Cocoapods platforms](https://img.shields.io/badge/dynamic/json?label=platform&color=lightgrey&query=$.platform&uri=https://static.guance.com/ft-sdk-package/badge/ios/info.json&link=https://github.com/GuanceCloud/datakit-ios)
![Cocoapods](https://img.shields.io/badge/dynamic/json?label=pod&color=orange&query=$.version&uri=https://static.guance.com/ft-sdk-package/badge/ios/version.json&link=https://github.com/GuanceCloud/datakit-ios)
![Cocoapods](https://img.shields.io/badge/dynamic/json?label=license&color=lightgrey&query=$.license&uri=https://static.guance.com/ft-sdk-package/badge/ios/info.json&link=https://github.com/GuanceCloud/datakit-ios)

[![](https://img.shields.io/badge/dynamic/json?label=iOS&color=brightgreen&query=$.ios_api_support&uri=https://static.guance.com/ft-sdk-package/badge/ios/info.json&link=https://github.com/GuanceCloud/datakit-ios)]() [![](https://img.shields.io/badge/Demo-click%20here-blue)](https://github.com/GuanceCloud/datakit-ios/tree/develop/demo)



## Introduction

Guance Cloud Application Monitoring collects and analyzes application
performance data on iOS, tvOS, and macOS.

## Supported Platforms

- iOS 15.0+
- tvOS 15.0+
- macOS 12.0+

macOS support previously maintained in
[GuanceCloud/datakit-macos](https://github.com/GuanceCloud/datakit-macos) has
been consolidated into this repository. Use this repository for source code,
releases, and issue tracking across all supported Apple platforms.

## Examples

[Guance Cloud SDK Demo](https://github.com/GuanceCloud/datakit-ios/tree/develop/demo)

## Documentation

[iOS Documentation](https://docs.guance.com/real-user-monitoring/ios/app-access/)

### Session Replay on iOS and macOS

Check user consent before starting the SDK or Session Replay. A default configuration permits writes. It does not indicate that the user has agreed to recording. After starting Core and RUM, use the app's recording preference to decide whether to start Replay.

```swift
let replay = FTRumSessionReplay.shared()
if hasUserConsent && recordingEnabled {
    let config = FTSessionReplayConfig()
    config.startRecordingImmediately = false
    replay.start(with: config)
    replay.startRecording() // Start when the screen is ready.
}
```

Use `stopRecording()` and `startRecording()` for a temporary pause in native capture. Pausing leaves external recorders and uploads running. Calling `start(with:)` again keeps the active instance's settings.

On withdrawal or before switching accounts or environments, block new starts and external submissions first. Shut down Replay and, on withdrawal, the SDK. When changing accounts or environments, also shut down Core if the host needs to replace it. Let the host that owns Core perform that step.

```swift
replay.shutDown()
FTSDKAgent.shutDown() // The Core owner handles withdrawal.
replay.clearAllSessionReplayData { success in
    guard success else {
        // Keep recording disabled and retry cleanup before allowing a restart.
        return
    }
    // Recheck user consent and the recording preference before starting again.
}
```

Cleanup works before initialization, during recording and after shutdown. Its completion runs on the main thread. Active recording can create new files after cleanup. Requests already in flight may finish.

## Open Source Code Usage

* [FTSessionReplay](https://github.com/GuanceCloud/datakit-ios/tree/feature-sessionReplay/Sources/SessionReplay)  Based on datadog [dd-sdk-ios-session-replay](https://github.com/DataDog/dd-sdk-ios/tree/develop/DatadogSessionReplay) secondary development

## Third Party Licenses

* Datadog [dd-sdk-ios](https://github.com/DataDog/dd-sdk-ios/blob/develop/LICENSE)

## SDK self-monitoring

Optional local diagnostics: [integration and metric contract](Sources/Diagnostics/README.md).
