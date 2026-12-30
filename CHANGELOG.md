# 1.6.11

1. Added `FTMetrics` for custom counters and numeric metrics, with optional timestamps, RUM context linking, and configurable sampling. Use `FTRumConfig.rumMetrics` to enable automatic stability, activity, and performance metrics independently of RUM session sampling and custom metric sampling. Both metric types support filtering via the `metric` key in `FTSDKConfig.dataFilters`.
2. Added `+[FTSDKAgent isInitialized]` to check whether the SDK is initialized in the current process.
3. Added `startRecordingImmediately` (enabled by default), `startRecording`, and `stopRecording` to control native Session Replay capture. Pausing capture leaves external recorders and uploads running.
4. Added `shutDown` to stop Session Replay independently of the main SDK. Use `clearAllSessionReplayData` or `clearAllSessionReplayDataWithCompletion:` to delete local Replay data.
5. Fixed Session Replay ignoring remote sampling settings when both local rates were zero.
6. Fixed Session Replay retries resending previously accepted View groups or blocking later uploads on invalid segments. Improved image deduplication and recovery of error-sampled recordings.
7. Fixed SwiftUI capture in iOS apps using CocoaPods with `FTSessionReplayConfig.enableSwiftUI` enabled. Fixed compatibility issues when an iOS app and its extensions share a dynamic SDK framework.
8. On macOS, the SDK now waits up to 50 ms for pending log writes during normal app termination. Fixed an issue where AppKit window events could interfere with manual View tracking after the SDK restarted with automatic View tracking disabled.
9. Fixed a potential out-of-bounds write when capturing crash snapshots in processes with more than 100 threads. For ANRs in processes with more than 70 threads, the SDK now skips all-thread stack capture and uses the main thread stack when available.

---

# 1.6.11-beta.1

1. Added custom metric sampling via `FTMetricsConfig.metricsSamplingRate` (default 100%). When remote configuration is enabled, cached and live rates override the local setting. Pass `samplingRate:` to `addMetric` or `addMetricCount` to override both for one point. The SDK samples all fields together, preserves count values, and leaves automatic RUM metrics unaffected.
2. Fixed an issue where RUM could incorrectly report that new Views and errors had Replay data after Session Replay was shut down independently of the SDK.
3. On iOS, clearing local Session Replay data now also discards earlier touch events that the app was still processing when cleanup began.
4. Fixed an issue where retrying a partially uploaded Session Replay file containing multiple Views could resend View groups the server had already accepted.
5. On macOS, the SDK now waits up to 50 ms for pending log writes during normal app termination. It skips the wait when no logs are buffered or being written.

---

# 1.6.11-alpha.3

1. Fixed Session Replay ignoring cached and live remote configuration when both local sampling rates were zero. Setting either the session or error sampling rate to 100% remotely can now enable recording in the current RUM session.
2. Session Replay initialization now fails if storage directories for recordings or images cannot be created. Initialization can be retried once storage is available.
3. Fixed `clearAllSessionReplayDataWithCompletion:` incorrectly reporting success when the SDK could not access the Replay cache directory.
4. On macOS, Session Replay now monitors mouse events only while native recording is active.
5. Added `rumMetrics` to the debug description of `FTRumConfig`.

---

# 1.6.11-alpha.2

1. Added `FTMetrics` for custom counters and numeric metrics, with optional RUM context linking via `FTMetricsConfig`.
2. Added opt-in stability, activity, and performance metrics via `FTRumConfig.rumMetrics`. Enabled RUM collectors report these metrics independently of RUM session sampling.
3. Deprecated the Session Replay consent controls introduced in 1.6.11-alpha.1. Existing calls remain supported. Start Replay after obtaining user consent. On withdrawal or account changes, stop new submissions, shut down Replay, and wait for local cleanup to succeed before restarting.
4. Fixed local Session Replay cleanup so older queued captures cannot recreate deleted files. WebView records captured before cleanup are discarded even when they reach the SDK afterward.
5. Fixed Replay activity reporting when recording ownership changes and preserved external image writes across sampling changes.
6. Improved the reliability of local caching, upload retries, and error-sampled RUM recovery. Remote configuration ignores late responses from an earlier SDK instance after shutdown or restart.
7. Fixed automatic AppKit View callbacks interfering with manual View tracking after restart. Skipped long-task diagnostics for unsampled RUM sessions.

---

# 1.6.11-alpha.1

1. Added `+[FTSDKAgent isInitialized]` to check whether the SDK is initialized in the current process.
2. Added `startRecordingImmediately` (enabled by default), `startRecording`, and `stopRecording` to control native Session Replay capture. Pausing native capture leaves external recorders and uploads running.
3. Set initial Session Replay consent with `FTSessionReplayConfig.trackingConsent` (default: granted) and update it with `setTrackingConsent:` while Replay is running. Each new Replay instance discards previous pending data and keeps authorized data. Denying consent discards pending data and blocks new writes. Capture continues, and previously authorized uploads can finish.
4. Added `shutDown` to stop Session Replay independently of the main SDK. Use `clearAllSessionReplayData` or `clearAllSessionReplayDataWithCompletion:` to delete local Replay data.
5. Fixed Session Replay uploads for files containing multiple Views. Failed uploads retry the remaining View groups, and batches with no uploadable segments no longer block later files.
6. Improved Replay image deduplication and recovery of error-sampled recordings. Fixed an issue that could reschedule uploads after shutdown.
7. Improved WebView snapshot and macOS mouse monitoring reliability. Protected queued Replay file operations from sudden termination on macOS.
8. Fixed an issue that prevented Session Replay from recording SwiftUI views in iOS apps using CocoaPods even when `FTSessionReplayConfig.enableSwiftUI` was enabled.
9. Fixed compatibility issues when an iOS app and its extensions share a dynamic SDK framework.
10. Fixed crash snapshot handling when the process exceeds the supported thread limit.
---

# 1.6.10

1. Improved automatic `URLSession` instrumentation compatibility with dynamically generated delegate classes and cyclic delegate forwarding.
2. Added `+[FTSDKAgent reinstallCrashHandlers]` to restore Guance crash collection when another crash reporter replaces its handlers. Call it after Guance RUM crash collection is active and the other reporter has installed its handlers. Improved forwarding for uncaught Objective-C exceptions and BSD signals when multiple crash reporters are installed.
3. Added opt-in local Crash Monitor diagnostics via `[FTLog enableCrashMonitorLog:YES]`. Logging is disabled by default, can be enabled before SDK initialization, and works independently of SDK debug logging.
4. Fixed a potential SDK shutdown deadlock involving RUM Resource callbacks. After restart, the SDK ignores late callbacks from requests it was tracking before shutdown.
5. Added device model mappings for iPhone 18 Pro, iPhone 18 Pro Max, iPhone Duo, and iPhone 17e.
---

# 1.6.10-beta.1

1. Added `+[FTSDKAgent reinstallCrashHandlers]` to restore Guance crash collection when another crash reporter replaces its handlers. Improved forwarding for uncaught Objective-C exceptions and BSD signals when multiple crash reporters are installed.
---

# 1.6.10-alpha.1

1. Improved automatic `URLSession` instrumentation compatibility with dynamically generated delegate classes and cyclic delegate forwarding.
2. Fixed a potential SDK shutdown deadlock involving RUM Resource callbacks. The restarted SDK ignores late callbacks from requests started before shutdown.
3. Added opt-in local Crash Monitor diagnostics via `[FTLog enableCrashMonitorLog:YES]`. Logging is disabled by default, can be enabled before SDK initialization, and works independently of SDK debug logging.
4. Added device model mappings for iPhone 18 Pro, iPhone 18 Pro Max, iPhone Duo, and iPhone 17e.
---

# 1.6.9

1. Automatic Long Task and ANR collection now ignores background stalls by default, and ANR reports retain the application state captured at stall start. Improved stall timing accuracy, captured stack preservation, and monitor startup reliability. Prevented SDK method swizzling and automatic View scanning from triggering Objective-C `+initialize` prematurely.
2. Added `FTRumConfig.enableTraceUserViewLoadingTime` and `viewLoadingTimeClassNameExcludes` to disable automatic page loading-time collection globally or by controller class while preserving RUM View tracking.
3. Added the RUM Resource `network_signal_strength` field to report network link quality on iOS 26, tvOS 26, and macOS 26 or later. Network state is captured when the Resource starts.
4. Improved RUM `custom_keys` reporting to include global custom context, user extra properties, and custom event properties.
5. Fixed RUM cold launch source detection and added the `foreground_and_background` classification to `app_launch_type` for foreground launches interrupted by a transition to the background.
6. Fixed cellular network type detection to use the SIM currently providing the data service.
7. Fixed device model reporting for iOS apps running on Mac to use the host Mac model.
8. Fixed RUM context correlation when Session Replay starts late, ensuring recording can link to the existing session and View.
9. Shortened the first automatic upload wait on the next launch after an early startup crash, and improved crash history persistence and upload scheduling reliability.
10. Removed diagnostic symbol lookup during automatic instrumentation to reduce startup overhead in SDK Debug builds. Swizzle diagnostic logging is disabled by default and must be explicitly enabled with `[FTLog enableSwizzleLog:YES]`, with SDK debug logging also enabled.
11. Added the `launchPrewarmInterval` configuration option for custom launch prewarm detection (disabled by default) and manual detection APIs, with improved prewarm duration trimming and timeline calibration.
12. Fixed duplicate initial launch reports after SDK shutdown and reinitialization. The initial launch Action is reported only once per process, while subsequent hot launches continue to be tracked after reinitialization.
---

# 1.6.9-beta.1

1. Fixed interval-based `app_state` reporting for automatically collected Long Tasks. Recovered historical Long Task events report `unknown`.
2. `FTRumConfig.viewLoadingTimeClassNameExcludes` now accepts `NSArray<NSString *>` instead of `NSSet<NSString *>`. Update existing configurations to use arrays.
3. Added opt-in iOS launch prewarm inference through `FTRumConfig.launchPrewarmInterval` (in milliseconds, disabled by default), with `prewarmCheckStart` / `prewarmCheckEnd` markers for the detection interval. Launch event timestamps, total duration, and phase offsets are calibrated consistently.
4. System-detected prewarm launches now exclude pre-runtime and runtime intervals from total duration even when duration inference is disabled.
5. Added process-wide launch event deduplication to prevent duplicate initial launch reports after SDK restarts.
---

# 1.6.9-alpha.4

1. Improved RUM `custom_keys` reporting for global context, user extra properties, and event properties, including WebView, Widget, and historical Crash/ANR events.
2. **Changed:** Automatic Long Task and ANR collection now ignores background stalls by default, and ANR reports retain the application state captured at stall start. Automatically collected Long Task and ANR events no longer include interval-based `app_state`; manually reported Long Tasks retain interval-based reporting.
---

# 1.6.9-alpha.3

1. Reduced SDK startup overhead by initializing network connectivity monitoring asynchronously and avoiding eager controller class initialization during automatic View scanning.
2. Added `FTRumConfig.enableTraceUserViewLoadingTime` and `viewLoadingTimeClassNameExcludes` to disable automatic page loading-time collection globally or for specific controller classes while preserving RUM View tracking.
3. Added the RUM Resource `network_signal_strength` field to report network link quality on iOS 26, tvOS 26, and macOS 26 or later. Network state is captured when the Resource starts.
4. Fixed cellular network type detection to use the SIM currently providing the data service.
5. Fixed device model reporting for iOS apps running on Mac to use the host Mac model.
6. Improved Long Task and ANR timing, application state classification, captured stack preservation, and monitor startup reliability.
7. Fixed RUM context correlation when Session Replay starts and prevented ended Views from being used as the current View.
8. Shortened the first automatic upload wait after an early startup crash and improved crash history persistence and upload scheduling reliability.
---
# 1.6.9-alpha.2

1. Reduced Debug startup overhead by removing diagnostic symbol lookup during automatic instrumentation. Swizzle diagnostic logging for troubleshooting SDK compatibility issues is disabled by default and also requires SDK debug logging to be enabled.
---

# 1.6.9-alpha.1

1. Fixed RUM cold launch source detection and added `foreground_and_background` classification for interrupted foreground launches.
---

# 1.6.8

1. **Breaking:** Raised minimum supported versions to iOS 15, tvOS 15, and macOS 12.
2. Added opt-in SDK-managed Visitor ID support through `FTRumConfig.visitorIDConfig`, including a configurable TTL, automatic request header injection for matching URLSession requests, native RUM correlation, manual reset, and host allowlist-controlled Visitor ID sharing in WebViews.
3. Added RUM View metrics `interaction_to_next_view_time` and `network_settled_time` to measure the time from a click interaction to the next View start and the time from a View start until its initial network requests complete, respectively. Matching rules are configurable through `FTRumConfig.nextViewActionPredicate` and `networkSettledResourcePredicate`.
4. Added automatic NSURLConnection RUM Resource collection and Trace correlation, enabled through `FTRumConfig.enableTraceURLConnectionResource` and `FTTraceConfig.enableAutoTraceURLConnection`; both default to disabled.
5. Added WebView Log Bridge support through `FTLoggerConfig.enableWebViewLog` for Browser Logger API calls, console logs, and JavaScript error logs, using the shared host allowlist and supporting remote configuration.
6. Added macOS Electron RUM and Session Replay integration, including Full Mode, Native-owned Mixed Mode, multi-process isolation, and Universal native runtime package distribution.
7. Added automatic Session Replay shutdown when `FTSDKAgent.shutDown` is called, stopping recording and uploads.
8. Unified RUM, Log, Trace, and Session Replay sampling APIs with support for fractional percentages, preserving compatibility with deprecated APIs and legacy remote configuration behavior.
9. Added event interval-based `app_state` reporting for View, Resource, and LongTask events, and `session_start_reason` for native RUM events. Requests that complete later, cached data, and historical ANRs retain the start reason of their associated session; older cached data without this information uses `unknown`. Improved View and Action handling during app foreground and background transitions.
10. Fixed RUM Resource timing and WebSocket handshake failure classification, and prevented request initiation from being blocked by asynchronous Trace storage.
11. Improved Long Task detection under delayed scheduling and prevented RunLoop state updates from blocking the main thread. Fixed duplicate ANR reports after RUM session renewal.
12. Fixed automatic uploads being indefinitely delayed by continuous data writes and corrected network connectivity status updates.
13. Added general-purpose external Session Replay integration APIs so framework and engine recorders can reuse RUM context, segment storage, image resources, and replay metadata, while coordinating native recorder pause and resume.
---

# 1.6.8-beta.4

1. same as 1.6.8-beta.1
---

# 1.6.8-beta.3

1. same as 1.6.8-beta.1
---

# 1.6.8-beta.2

1. same as 1..6.8-beta.1
---

# 1.6.8-beta.1

1. Reduced overhead in automatic UIKit View loading-time collection and removed synchronous waits when passing loading data to RUM processing.
2. Marked `FTRumConfig.nextViewActionPredicate` as unavailable in app extensions and included View timing predicates in configuration debug output.
3. Fixed Electron Native Runtime validation failures caused by merged Objective-C Categories, with independent checks for arm64 and x86_64.
---

# 1.6.8-alpha.11

1. Added native Visitor ID sharing in WebViews, with access to the current identifier subject to the WebView host allowlist.
2. Added RUM View metrics `interaction_to_next_view_time` and `network_settled_time` to measure the time from a click to the next View start and the time for a View's initial network requests to complete. Matching rules are configurable through `FTRumConfig.nextViewActionPredicate` and `networkSettledResourcePredicate`; synthetic fallback Views are excluded.
3. Added automatic Session Replay shutdown when `FTSDKAgent.shutDown` is called, stopping recording and uploads without exposing a standalone Replay shutdown API.
4. Removed the `process_start_time_ns` field from RUM events and persisted Session state.
5. Improved Long Task detection under delayed scheduling and prevented RunLoop state updates from blocking the main thread.
6. Fixed automatic View tracking order so requests started in `viewDidAppear` are attributed to the newly visible View, without duplicate View events.
---

# 1.6.8-alpha.10

1. Exposed public APIs required for React Native and Flutter Swift Package Manager integrations, including custom Session Replay recorders, wireframe builders, and external recording.
2. Improved external Session Replay write ordering, image resource handling for error-sampled sessions, and repeated initialization safety.
3. Added opt-in SDK-managed Visitor ID support through `FTRumConfig.visitorIDConfig`, including persistent identifiers with configurable fixed TTL, automatic custom-header injection for matching URLSession requests, native RUM `visitor_id` correlation, and manual reset via `+[FTSDKAgent resetVisitorID]`.
4. Added RUM session start reasons, process start timestamps, and interval-based app state reporting; improved automatic View and Action handling during background transitions.
5. Fixed prewarmed app launch duration measurement to start from runtime initialization.
---

# 1.6.8-alpha.9

1. Fixed automatic uploads being indefinitely delayed by continuous data writes by preserving the first scheduled upload deadline.
---
# 1.6.8-alpha.8

1. **Breaking:** Raised minimum supported versions to iOS 15, tvOS 15, and macOS 12.
2. Added optional local SDK diagnostics through CocoaPods (`GuanceSDK/Diagnostics`) and Swift Package Manager (`GuanceDiagnostics`), with independent lifecycle, bounded storage, and export. Collection is disabled by default and diagnostics are not uploaded automatically.
3. Added diagnostic observations for storage, batch selection, retries, cleanup, and SDK HTTP upload attempts.
4. Unified RUM, Log, Trace, and Session Replay sampling APIs with support for fractional percentages, preserving deprecated APIs and legacy remote configuration behavior.
5. Improved external Session Replay write validation and separated external recorder APIs into dedicated public headers.
6. Fixed network connectivity status updates and duplicate ANR reports after RUM session renewal.
7. Completed Widget Extension framework umbrella header exports.
---
# 1.6.8-alpha.7

1. Improved multi-process isolation and simplified child process configuration for macOS Electron Native-owned Mixed Mode.
---
# 1.6.8-alpha.6
1. Added macOS Electron Universal runtime packaging and GitHub Actions publishing, with arm64, x86_64, and SHA-256 verification.
2. Added macOS Electron Full Mode and Native-owned Mixed Mode integration examples.
3. Merge from 1.6.8-alpha.5.
---
# 1.6.8-alpha.5
1. Merge from 1.6.8-alpha.2 and 1.6.8-alpha.4.
---
# 1.6.8-alpha.4
1. Added automatic NSURLConnection RUM Resource collection and Trace correlation, independently enabled through `FTRumConfig.enableTraceURLConnectionResource` and `FTTraceConfig.enableAutoTraceURLConnection`; both default to disabled.
2. Added WebView Log Bridge support through `FTLoggerConfig.enableWebViewLog` for Browser Logger API calls and automatic Console and JavaScript error logs, with reduced main-thread processing overhead.
3. Added `FTSDKConfig.allowWebViewHost` as a shared host allowlist for WebView RUM and Log collection; deprecated `FTRumConfig.allowWebViewHost`.
4. Added the `logEnableWebViewLog` remote configuration option to enable or disable WebView Log collection at runtime.
5. Fixed numeric conversion overflow at Int64 boundaries in heatmap data.
6. Fixed RUM Resource timing and WebSocket handshake rejection classification.
---
# 1.6.8-alpha.3
1. Added the macOS `GuanceElectronNative` static Swift Package Manager product for building the Electron native runtime bridge.
2. Reorganized the Electron integration so the Native SDK owns the bridge and Node-API addon sources, while the standalone Electron Adapter repository owns JavaScript adapter code, packaging, and host integration.
---
# 1.6.8-alpha.2
1. Added reusable external Session Replay recorder control for framework integrations, including external-only recording, owner-aware native capture switching, linked RUM context access, enriched segment writes, and image resource storage.
---
# 1.6.8-alpha.1
1. Added `GuanceElectronWebView` integration through Swift Package Manager and CocoaPods for macOS Electron Web RUM and Session Replay.
2. Added Electron Full Mode and Native-owned Mixed Mode, including automatic/manual BrowserWindow attachment and authenticated cross-process Bridge communication.
---
# 1.6.7
1. Added RUM Resource collection for WebSocket handshake requests.
2. Added `FTRumConfig.issueDataProvider` to attach validated custom fields and historical context to automatically collected Crash and ANR RUM Errors.
3. Added macOS Session Replay recording support for common AppKit views and controls.
4. Added automatic macOS app launch Action collection and aligned macOS default service and Log source tags.
5. Added an `FTMobileAgent` compatibility proxy for existing integrations.
6. Added Session Replay asset uploading and routing through Datakit using linked RUM context tags, with resource preservation and deduplication across linked contexts.
7. Improved RUM lifecycle handling for fallback Views, application launch, first-frame tracking, delayed initial Actions, and session expiration.
8. Improved automatic RUM View `loading_time` measurement for UIKit and SwiftUI by excluding pre-render and preloading idle time.
---
# 1.6.7-beta.1
1. same as 1.6.7-alpha.3
---
# 1.6.7-alpha.3
1. Added support for uploading and routing Session Replay asset resources through Datakit using linked RUM context tags.
2. Improved Session Replay resource deduplication to preserve assets across linked RUM contexts.
3. Fixed SwiftUI RUM View `loading_time` measurement to start from `body` evaluation, preventing pre-render idle time from inflating the duration.
---
# 1.6.7-alpha.2
1. Added RUM Resource collection for WebSocket handshake requests.
2. Added `FTRumConfig.issueDataProvider` to attach validated custom fields to automatically collected Crash and ANR RUM Errors, including historical context; improved validation limits and shutdown cleanup.
3. Added macOS Session Replay recording support for common AppKit views and controls.
4. Added an `FTMobileAgent` compatibility proxy for existing integrations.
5. Improved RUM launch, first-frame, delayed initial Action, and session-expiration handling for more stable lifecycle data.
6. Improved automatic UIKit RUM View `loading_time` measurement for custom ViewControllers by excluding preloading idle time to prevent inflated durations.
---
# 1.6.7-alpha.1
1. Improved RUM fallback View lifecycle handling for application launch events and session transitions.
2. Added automatic macOS app launch Action collection.
3. Aligned macOS default tags, including `service=df_rum_macos` and Log `source=df_rum_macos_log`.
---
# 1.6.6
1. **Breaking:** Renamed the CocoaPods and SwiftPM distribution products from the `FTMobileSDK` family to the `GuanceSDK` family. Use `GuanceSDK`, `GuanceWidgetExtension`, and `GuanceSessionReplay`; CocoaPods aliases `GuanceSDK/Extension` and `GuanceSDK/FTSessionReplay` remain available.
2. Added experimental Session Replay heatmap correlation through `FTSessionReplayConfig.enableHeatmap`.
3. Added missing system `compression` and `zlib` headers.
4. Improved URLSession Resource stability by preserving request and trace data during asynchronous processing and limiting cached response bodies to reduce OOM risk.
5. Fixed RUM CPU calculation, app launch, app state, session timeout, crash context, and active View context handling.
6. Improved ANR reliability by avoiding SQLite `VACUUM` during background transitions and retrying all-thread backtrace collection.
7. Fixed potential array out-of-bounds crashes caused by invalid enum values.
---
# 1.6.6-beta.3
1. same as 1.6.6-beta.1
---
# 1.6.6-beta.1
1. Restored the macOS `FTGlobalRumManager` manual RUM APIs for backward compatibility with existing View, Action, Error, LongTask, and Resource integrations.
2. Fixed potential out-of-bounds crashes caused by invalid enum values in logging, RUM, Session Replay, environment, monitoring, and battery-state paths by applying safe fallback values.
---
# 1.6.6-alpha.3
1. Improved RUM duration breakdown response body handling to avoid caching large response bodies and prevent potential OOM.
2. Fixed RUM crash and link context updates so inactive View writes no longer overwrite the current active View context.
3. Fixed tvOS umbrella header imports by excluding WebView APIs on tvOS.
4. Fixed compression imports to use system `compression` and `zlib` headers.
---
# 1.6.6-alpha.2
1. Added experimental Session Replay heatmap correlation through `FTSessionReplayConfig.enableHeatmap`.
2. Fixed RUM CPU usage calculation when the system tick counter rolls over.
3. Fixed RUM app launch, app state, and session timeout handling when display monitoring is unavailable or sessions transition between states.
4. Fixed ANR all-thread backtrace collection retry handling.
5. Improved logger and message bus performance, including skipping disabled internal log argument evaluation and debouncing log flushes.
6. Improved Objective-C ownership handling for properties and associated objects to reduce memory-management risks.
7. Improved SDK framework packaging, including separate XCFramework zip archives, dSYM packaging, tvOS/macOS framework builds, packaging header fixes, and framework Info.plist metadata.
---
# 1.6.6-alpha.1
1. Fixed URLSession Resource collection to keep request and trace data stable during asynchronous processing.
2. Fixed an ANR risk caused by SQLite `VACUUM` during app background transitions.
3. Added legacy CocoaPods subspec aliases `GuanceSDK/Extension` and `GuanceSDK/FTSessionReplay`.
---
# 1.6.5
1. Added `FTSessionReplayConfig.enableSwiftUI` to explicitly enable SwiftUI recording in Session Replay. SwiftUI recording is disabled by default.
2. Added support for custom Session Replay `source` values on iOS segment uploads to support Flutter Session Replay scenarios.
3. Fixed Session Replay crashes caused by dynamic `UIColor` resolution, and improved background snapshot processing and SwiftUI recording stability.
4. Improved Session Replay data cache handling after sampling state changes so error-sampled sessions start recording reliably and recording continuity stays stable.
5. Improved Session Replay, RUM, and Log upload scheduling and retry handling, including upload worker isolation, lifecycle-triggered cache flush behavior, and Session Replay segment/resource retry status handling.
6. Improved Session Replay rendering correctness and performance by optimizing node flattening, raising snapshot processor queue priority, inheriting view-tree privacy overrides, and clipping unsupported placeholders correctly.
7. Fixed RUM View timing and upload package consistency by preserving event time and deduplicating View data before package ID generation.
---
# 1.6.5-beta.1
1. Fixed Session Replay SwiftUI recorder registration so SwiftUI recording stays disabled unless `FTSessionReplayConfig.enableSwiftUI` is enabled.
2. Improved Session Replay SwiftUI reflection alignment and type-safe display list access to reduce SwiftUI recording crash risk.
3. Reverted the WebView Session Replay file naming change from 1.6.5-alpha and restored the w file prefix.
---
# 1.6.5-alpha.2
1. Fixed a RUM View time display issue where View data could use update time instead of event time.
2. Fixed RUM View deduplication before upload package ID generation so package counts, `sdk_data_id`, and payload lines stay consistent.
3. Improved Session Replay writer registration when tracking consent changes, ensuring cache writers are available synchronously.
4. Improved Session Replay SwiftUI recording stability and rendering support.
5. Improved Session Replay node flattening performance.
6. Improved Session Replay processor queue priority.
7. Fixed Session Replay view-tree privacy override inheritance.
8. Fixed unsupported Session Replay placeholders so they are clipped correctly.
---
# 1.6.5-alpha.1
1. Fixed Session Replay crashes related to dynamic `UIColor` resolution and background snapshot processing
2. Added `FTSessionReplayConfig.enableSwiftUI` to explicitly enable SwiftUI recording in Session Replay. The default is `NO`.
3. Added support for custom Session Replay `source` values on iOS segment uploads.
4. Improved Session Replay writer management based on tracking consent.
5. Fixed Session Replay error-sampled sessions so recording starts when error replay sampling is active.
6. Improved Session Replay, RUM, and Log upload scheduling and retry handling.
---
# 1.6.4
1. Added Session Replay support for SwiftUI views.
2. Added RUM SwiftUI view tracking and manual tap action tracking support.
3. Added the `app_launch_type` field to cold start actions to distinguish foreground and background launches.
4. Added `FTMobileConfig.enableDataFilter` and `FTMobileConfig.dataFilters` to enable SDK-side DataFilter and configure local blacklist rules. DataFilter rules are applied after `lineDataModifier` and before local cache writes.
5. Improved upload worker shutdown isolation, upload callback synchronization, and RUM upload behavior to avoid duplicate uploads, stale retry loops, upload execution conflicts, and duplicate View data during uploads.
6. Replaced RUM placeholder View handling with fallback View resolution to improve View tracking consistency when the original View is unavailable.
7. Improved preset property tag handling for nil, empty, and user info update scenarios.
---
# 1.6.4-beta.1
1. Used the remotely delivered pull interval to control DataFilter refresh frequency.
2. Fixed CocoaPods linker warnings.
3. Marked SwiftUI bridge symbols as private SPI to keep Swift packaging compatibility without exposing them as public API.
---
# 1.6.4-alpha.4
1. Improved DataFilter rule parsing and invalid rule handling for RUM and logging blacklist rules.
2. Hardened remote DataFilter refresh to prevent stale callbacks after shutdown, reinit, or upload endpoint changes from overwriting current filter state.
3. Appended `disable_filter=true` only in Datakit mode when every uploaded record in the batch has already been checked by remote DataFilter.
4. Improved upload worker shutdown isolation so stale workers stop retrying and stop starting new upload loops, while successful in-flight uploads can still delete their corresponding local records.
5. Replaced RUM placeholder view handling with fallback view resolution to improve view tracking consistency when the original view is unavailable.
6. Removed SwiftUI automatic action tracking support.
7. Improved preset property tag handling for nil, empty, and user info update scenarios.
---
# 1.6.4-alpha.3
1. Added SDK-side DataKit-compatible data filtering with local and remote filter rules for RUM and logging data.
2. Improved upload state handling and callback synchronization to avoid duplicate or conflicting upload execution.
3. Improved SDK internal request filtering by marking internal requests with `X-FT-SDK-Internal-Request`.
4. Updated privacy manifest declarations.
---
# 1.6.4-alpha.2
1. Fixed CocoaPods validation Swift version.
---
# 1.6.4-alpha.1
1. Added Session Replay support for SwiftUI views.
2. Added RUM view and action tracking support for SwiftUI views.
3. Added app launch type tracking for cold start scenarios.
4. Added C++ and zlib settings to the podspec and SwiftPM package configuration.
5. Improved preset property handling by guarding against nil property dictionaries.
6. Improved RUM upload handling by skipping duplicate view data during uploads and handling 403/429 upload retry responses.
7. Added `UIKeyboardHiddenViewController_Save` to the automatic view tracking blacklist.
---
# 1.6.3
1. Added `view_long_task_rate` to count page jank rate for RUM views.
2. Added `network_available` field to RUM Resource data, captured as a start-time network availability snapshot.
3. Added RUM crash duration fields from app stats: `foreground_crash_free_duration` and `background_crash_free_duration`.
4. Added link RUM key support for Session Replay resource asset uploads.
5. Enabled intake request compression by default.
6. Fixed long task detector race conditions by using timestamps.
7. Fixed WKWebView bridge locking and duplicate enable handling to improve WebView RUM/session replay stability.
8. Fixed Session Replay local CSS injection for immutable nested WebView node data, preventing mutation failures during WebView replay processing.
---
# 1.6.3-beta.3
1. same as 1.6.3-beta.2
---
# 1.6.3-beta.2
1. Fixed Session Replay local CSS injection for immutable nested WebView node data, preventing mutation failures during WebView replay processing.
2. Enabled intake request compression by default.
---
# 1.6.3-beta.1
1. Fixed WKWebView bridge locking and duplicate enable handling to improve WebView RUM/session replay stability.
2. Added `network_available` field to RUM Resource data, captured as a start-time network availability snapshot.
---
# 1.6.3-alpha.1
1. Added `view_long_task_rate` to count page jank rate for RUM views.
2. Fixed long task detector race conditions by using timestamps.
3. Added link RUM key support for Session Replay resource asset uploads.
4. Improved URLSession swizzling compatibility with no-op delegate placeholders.
5. Added RUM crash duration fields from app stats: `foreground_crash_free_duration` and `background_crash_free_duration`.
---
# 1.6.2
1. Session Replay supports configuring fine-grained privacy masking for touches, text & input, and images via touchPrivacy, textAndInputPrivacy, and imagePrivacy.
2. Supported view-level privacy overrides for UIView using sessionReplayPrivacyOverrides.
3. Added FTSessionReplayConfig.sessionReplayOnErrorSampleRate for error-based sampling. If not captured by the normal sample rate, the previous 1 minute of session replay data can be triggered and sampled on errors.
4. Supported WebView session replay.
5. Added image upload support for Session Replay.
6. Added remote configuration hot reload support for Session Replay
--- 
# 1.6.2-beta.2
1. Fix Session Replay snapshot capture running on the swizzled CALayer callback stack, avoiding layout reentry and related rendering issues
---
# 1.6.2-beta.1
1. Merge from 1.5.21
2. Same as 1.6.2-alpha.17
---
# 1.6.2-alpha.17
1. Merge from 1.5.21-alpha.3
2. Session Replay adds image upload support
3. Replace timer-based snapshot collection with layer change monitoring via FTScreenChangeMonitor for more efficient screen capture triggering 
---
# 1.6.2-alpha.16
1. Merge from 1.5.21-alpha.1
2. Add remote configuration hot reload support for Session Replay
---
# 1.6.2-alpha.15
1. Fix iOS `isNull` naming conflict by marking as static (file-scoped)
---
# 1.6.2-alpha.14
1. Fix the issue where SessionReplay (SR) collection fails due to NaN value of layerCornerRadius on iOS 26
2. Support the error sampling for webView session replay
3. Same as 1.5.19-alpha.4
---
# 1.6.2-alpha.13
1. Added RUM Session Replay context association feature and established WebView container binding with loaded HTML content
---
# 1.6.2-alpha.12
1. Fix webView replay failure due to `isVisible` update issue
---
# 1.6.2-alpha.11
1. Fix webView session replay display issue
---
# 1.6.2-alpha.10
1. Same as 1.5.19-alpha.2
---
# 1.6.2-alpha.9
1. Fix the issue of missing local css
---
# 1.6.2-alpha.8
1. Fix the webView invisibility in session replay due to missing wireframeRect accessor
2. Fix the problem that webView session replay cannot collect local CSS
---
# 1.6.2-alpha.7
1. Fix the viewReferrer assignment error
2. Fix WebView memory leaks and viewId binding failures
3. Fix the repeated addition of webView Script Messages
4. Same as 1.6.2-alpha.5 and 1.6.2-alpha.6
---
# 1.6.2-alpha.6
1. Fix the equality comparison logic of FTPadding
2. Same as 1.6.2-alpha.4
---
# 1.6.2-alpha.5
1. WebView Session Replay support
---
# 1.6.2-alpha.4
1. Fix the memory crash issue caused by incorrect use of the assign modifier for NSNumber properties
---
# 1.6.2-alpha.3
1. Expose public interfaces for React Native session replay functionality
2. Same as 1.5.18
---
# 1.6.2-alpha.2
1. Same as 1.5.17
---
# 1.6.2-alpha.1 
1. Add `FTSessionReplayConfig.sessionReplayOnErrorSampleRate` to support error sampling. When not sampled by sampleRate, session replay data from 1 minute ago can be sampled when errors occur
2. Same as 1.5.16
---
# 1.6.1-alpha.4
1. Resource performance resource data processing optimization, filter dns abnormal data
2. Same as 1.5.15
---
# 1.6.1-alpha.3
1. Fix crash caused by multi-threaded access to `currentRUMContext`
---
# 1.6.1-alpha.2
1. Add priority handling for `privacy` and fine-grained privacy, fine-grained privacy level settings have higher priority than `privacy`
---
# 1.6.1-alpha.1
1. Session Replay adds support for fine-grained privacy level settings through `touchPrivacy` touch masking available privacy levels and `textAndInputPrivacy` text and input masking available privacy levels
2. Session Replay adds support for UIView to set view-level privacy overrides through `sessionReplayPrivacyOverrides`
3. Session Replay data synchronization adds X-Pkg-Id tracking adaptation
4. Same as 1.5.15-alpha.2
---
# 1.5.21
1. Add `setDatakitURL:` and `setDatawayURL:clientToken:` APIs to support dynamic upload endpoint configuration
2. Bump minimum deployment target to iOS 12+, macOS 10.14+
3. Fix view association failure when using `addAction:`
4. Optimize log & RUM correlation logic, supplement missing `action_id` field
5. Fix RemoteConfig fetch interval logic: validate request interval using local last request timestamp on SDK startup
6. Fixed the issue where sampling rate modifications did not take effect dynamically
---
# 1.5.21-beta.1
1. Same as 1.5.21-alpha.3
---
# 1.5.21-alpha.3
1. Rename `updateDatakitURL:` to `setDatakitURL:`, `updateDatawayURL:clientToken:` to `setDatawayURL:clientToken:`
---
# 1.5.21-alpha.2
1. Add `updateDatakitURL:` and `updateDatawayURL:clientToken:` APIs to support dynamic upload endpoint configuration
2. Bump minimum deployment target to iOS 12+, macOS 10.14+
3. Fix view association failure when using `addAction:`
4. Optimize log & RUM correlation logic, supplement missing `action_id` field
5. Fix RemoteConfig fetch interval logic: validate request interval using local last request timestamp on SDK startup
---
# 1.5.21-alpha.1
1. Fixed the issue where sampling rate modifications did not take effect dynamically
---
# 1.5.20
1. Fix concurrent read/write issues in `FTPresetProperty` causing corrupted dictionaries and double free crashes
2. Enable WAL mode for sqlite
3. Replace deprecated `SCNetworkReachability` with `NWPathMonitor`
4. Remove usage of deprecated API `UIScreen.mainScreen`
5. Fix `FTMobileConfig.dataModifier` block processing to cover all data entries
6. Delay swizzling of `URLSession` methods to resolve conflicts with multiple AF libraries
---
# 1.5.20-beta.3
1. Resolve deadlock in rumDynamicTags caused by screenSize and FTAppLifeCycleDelegate's removeAppLifecycleDelegate method
---
# 1.5.20-beta.2
1. Refactor shutDown logic to fix memory safety
---
# 1.5.20-beta.1
1. Same as 1.5.20-alpha.2
---
# 1.5.20-alpha.2
1. Fix dataModifier block processing to cover all data entries
---
# 1.5.20-alpha.1
1. Fix concurrent read/write issues in FTPresetProperty causing corrupted dictionaries and double free crashes
2. Enable WAL mode for sqlite
3. Replace deprecated SCNetworkReachability with NWPathMonitor
4. Remove usage of deprecated API UIScreen.mainScreen 
5. Delay swizzling of `URLSession` methods to resolve conflicts with multiple AF libraries
---
# 1.5.19
1. Extended resource_type to include new types: image, media, font, CSS, JS, and native
2. Added resource_id in network errors to associate corresponding resource data
3. Supported custom configuration of remote variables
4. Added resource_http_protocol, resource_request_size, and resource_connection_reuse fields to Resource
5. Refined cold start and warm start time metrics, adding app_pre_runtime_init_time, app_runtime_init_time, app_uikit_init_time, app_application_init_time, and app_first_frame_init_time
6. Fixed data loss caused by missing RUM View
7. Enhanced crash and ANR stack information to include full thread stacks, and added support for configuring crash monitoring types
---
# 1.5.19-beta.1
1. Fix displayMonitor callback failure caused by early stop call
2. RemoteConfiguration support hot activation of `sampleRate`
---
# 1.5.19-alpha.5
1. Refined cold start timing by adding `app_pre_runtime_init_time`, `app_runtime_init_time`,`app_uikit_init_time`, `app_application_init_time`, and `app_first_frame_init_time`.
2. RUM Resource added `resource_http_protocol`, `resource_request_size`, `resource_connection_reuse`
3. Support customizable configuration of remote variables
4. Enhance Crash/ANR Report with full thread stack and Crash monitor type settings
---
# 1.5.19-alpha.4
1. Fix CPU and memory utilization collection methods
2. Replace the mutable `const char* kThreadSecondary` pointer with a read-only string literal macro to eliminate pointer tampering risks
---
# 1.5.19-alpha.3
1. Added `resource_id` to network error types for data correlation. 
---
# 1.5.19-alpha.2
1. Fix RUM data loss when using `-addErrorWithType:state:message:stack:property:` method add error
2. Avoid re-registering script message handlers when collecting webView RUM data
---
# 1.5.19-alpha.1
1. Fixed data loss when RUM view is missing
---
# 1.5.18
1. Added support for RUM View/Action collection filtering and custom View/Action naming via `FTRumConfig.viewTrackingHandler` and `FTRumConfig.actionTrackingHandler`
2. Added the `-updateViewLoadingTime:` method to support updating the loading time for the currently active RUM View
3. Made `sdk_name` a mandatory basic field
4. Fixed the UserScripts conflict issue in WebView data collection
5. Fixed the thread-safety issue of SDK shutdown operations
6. Fixed the crash caused by modifying the name of the main thread during Long task monitoring
---
# 1.5.18-beta.1
1. Same as 1.5.18-alpha.6
---
# 1.5.18-alpha.6
1. Add custom RUM Launch Action handler via `FTRumConfig.actionTrackingHandler` 
---
# 1.5.18-alpha.5
1. Changes `FTRumConfig.viewTrackingStrategy` implementation from block to delegate protocol and Changes `FTRumConfig.viewTrackingStrategy` to `FTRumConfig.viewTrackingHandler`
2. Added support for custom RUM Action tracking handler via `FTRumConfig.actionTrackingHandler`
3. Adds method `-updateViewLoadingTime:` to support update loading time for currently active RUM view
---
# 1.5.18-alpha.4
1. Fix: made the SDK's -shutdown method thread-safe
2. Added support for custom RUM View tracking strategy via `FTRumConfig.viewTrackingStrategy`
3. Fix: made `sdk_name` a mandatory baseline field
---
# 1.5.18-alpha.3
1. Fix: missing `#include <string.h>` in tvOS platform
---
# 1.5.18-alpha.2
1. Crash monitor improvements: debug logs added, duplicate/secondary crash protection 
---
# 1.5.18-alpha.1
1. Fix SDK collecting webView data injection UserScripts deleting user-added UserScripts issue
2. Fix Longtask monitoring crash caused by modifying main thread name in sub-thread when getting main thread stack
---
# 1.5.17
1. Add `FTRUMConfig.enableTraceWebView` configuration to enable webView data collection through SDK, control host address filtering through `FTRUMConfig.allowWebViewHost`
2. Add `FTRumConfig.sessionTaskErrorFilter` to filter local network errors
3. Add `FTMobileConfig.remoteConfiguration` to support remote conditional configuration, `FTMobileConfig.remoteConfigMiniUpdateInterval` to set minimum update interval after enabling remote control
---
# 1.5.17-beta.2
1. Same as 1.5.17-beta.1
---
# 1.5.17-beta.1
1. Fix webView unable to collect when `FTRUMConfig.allowWebViewHost` is empty
2. Optimize remote dynamic parameter update logic, add protection code to prevent parsing exceptions caused by parameter type configuration errors
3. Support intercepting SessionTask Error through `FTRUMConfig.sessionTaskErrorFilter`
---
# 1.5.17-alpha.1
1. Add `FTRUMConfig.enableTraceWebView` configuration to enable webView data collection through SDK, control host address filtering through `FTRUMConfig.allowWebViewHost`
2. Add `FTURLSessionDelegate.errorFilter` to filter local network errors
3. Add `FTMobileConfig.remoteConfiguration`, `FTMobileConfig.remoteConfigMiniUpdateInterval` to configure remote configuration and dynamic parameter configuration. `FTMobileAgent` adds `+updateRemoteConfig` and `+ updateRemoteConfigWithMiniUpdateInterval:callback:` remote configuration update request methods
---
# 1.5.16
1. Add `FTMobileConfig.lineDataModifier`, `FTMobileConfig.dataModifier` to support data write replacement and data desensitization
2. Add `FTRUMConfig.sessionErrorSampleRate` to support error sampling, when not sampled by setSamplingRate, can sample RUM data from 1 minute ago when errors occur
3. Logger supports filtering custom log levels through `logLevelFilter`
4. When native page jumps to WebView page, fill view_referrer with native page name
5. Resolve unexpectedly long DNS duration in resource collection
---
# 1.5.16-beta.4
1. Same as 1.5.16-beta.3
---
# 1.5.16-beta.3
1. Logger line data write replacement omission supplement
2. Fix fatal ANR data write failure
---
# 1.5.16-beta.2
1. Same as 1.5.16-beta.1
---
# 1.5.16-beta.1
1. Same as 1.5.15-alpha.1-1.5.15-alpha.6
2. Complete `sessionOnErrorSampleRate` functionality implementation
---
# 1.5.16-alpha.1
1. Same as 1.5.15-alpha.1-1.5.15-alpha.6
2. Adjust RUM error Session sampling logic
3. Logger supports filtering custom log levels through `logLevelFilter`
4. Fix crash error causing redundant invalid action write issues
5. Add `FTMobileConfig.lineDataModifier`, `FTMobileConfig.dataModifier` to support data write replacement, applicable for data desensitization
6. When native page jumps to WebView page, fill view_referrer with native page name
---
# 1.5.15
1. Fix Swift Package Manager compilation error issues
---
# 1.5.15-alpha.6
1. Resolve conflict with `AFNetworking` URLSession resume method swizzle
---
# 1.5.15-alpha.5
1. Change `sessionOnErrorSampleRate` type to `int`. Adjust Error Session collection logic, start collection from 1 minute before error occurs.
---
# 1.5.15-alpha.3
1. Add `sessionOnErrorSampleRate` field to FTRumConfig. If enabled, when errors occur in Sessions not selected by sampling rate, SDK will collect data from these originally uncollected Sessions
---
# 1.5.15-alpha.2
1. Adjust data sync UserAgent format
---
# 1.5.15-alpha.1
1. Fix custom metrics loss when adding RUM Error using `[FTExternalDataManager addErrorWithType:state:message:stack:property:]`
2. Update tvOS environment default `sdk_name` to `df_tvos_rum_sdk`
3. Optimize data sync packageId generation logic
---
# 1.6.0-alpha.9
1. Same as 1.5.14
---
# 1.5.14
1. Add RUM `Resource` data fields `resource_first_byte_time`, `resource_dns_time`, `resource_download_time`, `resource_connect_time`, `resource_ssl_time`, `resource_redirect_time`, support optimized display on Guance Cloud and APM flame graph time alignment
2. Enable `FTMobileConfig.enableDataIntegerCompatible` by default
3. Add support to disable SDK internal URLSession Method Swizzling through macro `FT_DISABLE_SWIZZLING_RESOURCE`
4. Optimize data sync, add failure retransmission logic
---
# 1.5.14-beta.3
1. Same as 1.5.14-beta.1
---
# 1.5.14-beta.1
1. Add support to disable SDK internal URLSession Method Swizzling through macro `FT_DISABLE_SWIZZLING_RESOURCE`
2. Optimize data sync link tracing methods
---
# 1.5.14-alpha.1
1. Optimize data sync, add failure retransmission logic
2. Enable `FTMobileConfig.enableDataIntegerCompatible` by default
3. Add RUM Resource data fields `resource_first_byte_time`, `resource_dns_time`, `resource_download_time`, `resource_connect_time`, `resource_ssl_time`, `resource_redirect_time`, optimize display on Guance Cloud and support APM flame graph time alignment
---
# 1.6.0-alpha.8
1. Fix Session Replay snapshot Record incremental comparison exception causing snapshot loss and full snapshot update issue
2. Same as 1.5.13
---
# 1.5.13
1. Optimize page collection logic, prevent RUM View collection loss caused by special views
---
# 1.5.13-beta.1
1. Update ViewController viewUUID logic to prevent RUM from adding Views with same view_id
---
# 1.6.0-alpha.7
1. Modify keyWindow acquisition method, fix compilation issue in Widget Extension environment
2. Optimize Session Replay upload condition judgment and internal log output during synchronization
3. Optimize Session Replay collection, change logic from only collecting keyWindow to collecting multiple windows
4. Same as 1.5.4 - 1.5.13-alpha.3
---
# 1.5.13-alpha.3
1. RUM View collection optimization, prevent duplicate View collection
2. RUM View subpage collection logic adjustment, only collect subviews of parent views UITabBarController, UINavigationController, UISplitViewController
---
# 1.5.13-alpha.2
1. tvOS environment class name replacement, fix usage of undeclared class
---
# 1.5.13-alpha.1
1. Optimize page collection logic, prevent view collection loss caused by special views
---
# 1.5.12
1. Adjust file storage path configuration, fix database creation failure issues
2. Updated tvOS environment default `service` and log `source` to `df_rum_tvos` and `df_rum_tvos_log` respectively
3. Fix RUM Action event `duration` calculation inaccuracy
---
# 1.5.12-beta.1
1. Modify tvOS environment default service to `df_rum_tvos`, log source to `df_rum_tvos_log`
2. Fix RUM Action duration error
---
# 1.5.12-alpha.1
1. Modify tvOS environment file storage path, fix inability to create database
---
# 1.5.11
1. RUM Resource collection optimization, prevent RUM Resource automatic collection from collecting SDK internal requests when RUM Resource automatic collection is enabled
2. Fix skyWalking type link tracing failure in Widget Extension
---
# 1.5.11-beta.1
1. RUM Resource collection optimization, prevent RUM Resource automatic collection from collecting SDK internal requests when RUM Resource automatic collection is enabled due to nil task.currentRequest when task.resume() is called
2. Fix skyWalking type link tracing failure in Widget Extension
---
# 1.5.10
1. Support intercepting Request custom Trace through `FTTraceConfig.traceInterceptor`,
    add RUM Resource custom properties through `FTRumConfig.resourcePropertyProvider`
2. Fix dynamic global property method exception in multi-threaded access
3. Optimize WebView passed data information
---
# 1.5.10-beta.3
1. SDK version information content transmission optimization
2. Optimize Resource data processing, prevent multi-threaded use of NSMutableData exception, NSURLResponse forced to NSHTTPURLResponse exception
---
# 1.5.10-beta.2
1. Adjust WebView RUM passed data format
---
# 1.5.10-beta.1
1. `traceInterceptor` and `resourcePropertyProvider` block alias added `FT` prefix, return value NSDictionary added type declaration
2. Fix dynamic global property method multi-threaded access exception
---
# 1.5.10-alpha.1
1. Support global `traceInterceptor` and `resourcePropertyProvider`
---
# 1.5.9
1. Add support for intercepting `URLRequest` through `FTURLSessionDelegate.traceInterceptor` block, perform custom link tracing, change spanId and traceId in the link
2. RUM Resource supports collecting network requests initiated by swift async/await URLSession API
3. Fix LongTask and Anr associated View error
---
# 1.5.9-beta.3
1. Fix LongTask and Anr associated View error
---
# 1.5.9-beta.2
1. Fix Resource collection filtering SDK internal URL issues
2. Fix swift package compilation configuration errors
---
# 1.5.9-beta.1
1. Same as 1.5.9-alpha.1
---
# 1.5.9-alpha.1
1. Add custom Trace association RUM
2. Support collecting Resource data initiated by swift async/await URLSession API
---
# 1.5.8
1. Add tvOS support
2. Add RUM item limit function, support limiting SDK maximum cache item data through `FTRUMConfig.rumCacheLimitCount`, support specifying discard new data or old data through `FTRUMConfig.rumDiscardType`
3. Add support for limiting total cache size through `FTMobileConfig.enableLimitWithDbSize`, after enabling
   `FTLoggerConfig.logCacheLimitCount` and `FTRUMConfig.rumCacheLimitCount` will be invalid,
   support setting db discard strategy through `FTMobileConfig.dbDiscardType`,
   support setting db cache limit size through `FTMobileConfig.dbCacheLimit`
4. Add configuration information debug log output
---
# 1.5.8-beta.2
1. Same as 1.5.8-beta.1
---
# 1.5.8-beta.1
1. db total cache size optimization
2. `FTRUMConfig.rumCacheLimitCount` default value changed to 100_1000
---
# 1.5.8-alpha.2
1. Add tvOS support
2. Add support for enabling db size limit through `FTMobileConfig.enableLimitWithDbSize`,
    support setting db discard strategy through `FTMobileConfig.dbDiscardType`,
    support setting db cache limit size through `FTMobileConfig.dbCacheLimit`
3. Add configuration information debug log output
---
# 1.5.8-alpha.1
1. Add RUM item limit function, support limiting SDK maximum cache item data through `FTRUMConfig.rumCacheLimitCount`, support specifying discard new data or old data through `FTRUMConfig.rumDiscardType`
---
# 1.5.7
1. Support setting `FTRUMConfig.freezeDurationMs` for card detection threshold
2. Optimize SDK `shutDown` method to avoid carding or WatchDog crash caused by synchronous waiting on the main thread
---
# 1.5.7-beta.1
1. Same as 1.5.7-alpha.1, 1.5.7-alpha.2
---
# 1.5.7-alpha.2
1. Replace longtask detection time range setting parameter `blockDurationMs` with `freezeDurationMs`
---
# 1.5.7-alpha.1
1. Add method to set longtask detection time range
2. Optimize SDK `shutDown` method to avoid carding or WatchDog crash caused by synchronous waiting on the main thread
---
# 1.5.6
1. Support `FTMobileConfig.compressIntakeRequests` for synchronous data deflation configuration
2. RUM adds `addAction:actionType:property` and `startAction:actionType:property:` methods, optimize RUM Action collection logic
3. Fix crash caused by NSFileHandle deprecated API
---
# 1.5.6-beta.1
1. Same as 1.5.5-alpha.1
2. Fix crash caused by NSFileHandle deprecated API

---
# 1.5.5
1. Fix crash caused by array out of bounds in `FTResourceMetricsModel`
---
# 1.5.5-beta.1
1. Same as 1.5.2-hotfix.2
---
# 1.5.5-alpha.1
1. Add support for compressing SDK internal data requests
2. RUM adds `addAction:actionType:property` and `startAction:actionType:property:` methods, optimize RUM Action collection logic
---
# 1.5.4
1. Add global, log, RUM globalContext property dynamic setting method
2. Add clear data method, support deleting all data not yet uploaded to the server
3. Adjust maximum interval for synchronous intermittent support to 5000 milliseconds
---
# 1.5.4-beta.1
1. Same as 1.5.4-alpha.1-1.5.4-alpha.4
2. SDK `shutDown` method internal close order adjustment
3. RUM `addError` method parameter `stack` allows null
---
# 1.5.4-alpha.4
1. Adjust maximum interval for synchronous intermittent support to 5000 milliseconds
2. Global, log, RUM globalContext property dynamic setting method modified to class method
3. Abandon `FTMobileConfig.version` property
4. Optimize dynamic tags assignment timing
---
# 1.5.4-alpha.3
1. Add clear data method, support deleting all data not yet uploaded to the server
2. Optimize SDK `shutDown` method, changed from instance method to class method to prevent test environment assertion error
3. Adjust maximum interval for synchronous intermittent support to 500 milliseconds
4. Supplement internal error prompt log
---
# 1.5.4-alpha.2
1. Optimize dynamic tags assignment timing
---
# 1.5.4-alpha.1
1. Add global, log, RUM globalContext property dynamic setting method
---
# 1.6.0-alpha.6
1. Fix `updates` data loss issue in incremental snapshots
2. Optimize `keyWindow` acquisition method
---
# 1.6.0-alpha.5
1. Fix `unrecognized selector` crash issue during Wireframes incremental judgment
2. Optimize Session Replay by adding try catch protection
---
# 1.6.0-alpha.4
1. Same as 1.5.3
---
# 1.5.3
1. Fix crash caused by improper attribute modifier memory access
2. Use internal warning log instead of method signature verification assertion in `FTSwizzler`
3. Optimize decimal precision of collected data
---
# 1.6.0-alpha.3
1. Supplement background masking for `UISegment` selected options
2. `FTSessionReplayConfig` adds `additionalNodeRecorders` private method to assist react-native custom view collection
---
# 1.6.0-alpha.2
1. Session Replay display detail optimization, text privacy permission display effect modification
2. Fix crash issue caused by CGColor release
3. Fix launch_cold loss issue
___
# 1.6.0-alpha.1
1. Add Session Replay functionality
2. RUM-View automatic collection logic optimization, fix View collection interruption loss issue
___
# 1.5.2-hotfix.2
1. Fix crash caused by array out of bounds in `FTResourceMetricsModel`
---
# 1.5.2
1. Fix Xcode 16 compilation missing `#include <arm/_mcontext.h>` header file issue
2. Filter out Resource directly obtained from local cache or of unknown type when auto-collecting RUM-Resource, prevent duplicate collection
3. Fix UITabBarController subview loadingTime calculation logic
---
# 1.5.2-beta.1
1. Same as 1.5.2-alpha.1 - 1.5.2-alpha.3
2. Fix UITabBarController subview loadingTime calculation logic
---
# 1.5.2-alpha.3
1. Fix Xcode 16 compilation missing `#include <arm/_mcontext.h>` header file issue
---
# 1.5.2-alpha.2
1. Increase filter condition for auto-collecting RUM-Resource, filter out Resource of unknown resource type
---
# 1.5.2-alpha.1
1. Filter out Resource directly obtained from local cache when auto-collecting RUM-Resource, prevent duplicate collection
---
# 1.5.1
1. Fix line protocol data escape algorithm, solve data synchronization failure due to line break
2. Optimize error type `network_error` error message, unify English description of network request error code
3. Optimize data sync logic, fix crash caused by releasing `uploadDelayTimer` in multi-threaded access
4. Fix crash caused by incorrect encoding format when converting OC string to C string during crash information collection
---

# 1.5.1-beta.2
1. Optimize data sync logic, fix crash caused by releasing `uploadDelayTimer` in multi-threaded access
2. Fix crash caused by incorrect encoding format when converting OC string to C string during crash information collection
---
# 1.5.1-beta.1
1. Same as 1.5.1-alpha.1, 1.5.1-alpha.2
---
# 1.5.1-alpha.2
1. Optimize error type `network_error` error message, unify English description of network request error code
---
# 1.5.1-alpha.1
1. Fix line protocol data escape algorithm, solve data synchronization failure due to line break
---
# 1.5.0
1. RUM resource network request adds remote ip address parsing function
2. Add line protocol Integer data compatible mode, handle web data type conflict issues
3. Log adds custom status method
4. Log data writing optimization, data sync optimization
5. Format parameters of NSDictionary type passed to SDK to prevent data loss due to json conversion failure
---
# 1.5.0-beta.1
1. Same as 1.5.0-alpha.2
---
# 1.5.0-alpha.2
1. Fix mutex lock not initialized during log data writing, causing access conflict
2. Optimize logic for incorrectly formatted error data
3. sdk_data_id algorithm modified
4. Format parameters of NSDictionary type passed to SDK to prevent data loss due to json conversion failure
---
# 1.5.0-alpha.1
1. RUM resource network request adds remote ip address parsing function
2. Add line protocol Integer data compatible mode, handle web data type conflict issues
3. Log adds custom status method
4. Log data writing optimization, data sync optimization
---
# 1.4.14
1. Fix crash caused by accessing destroyed Class object in `FTSwizzler`
2. Fix data consistency and operation conflict issues when NSDictionary type parameters passed to SDK are actually mutable objects
---

# 1.4.14-beta.1
1. Same as 1.4.14-alpha.2
---
# 1.4.14-alpha.2
1. Fix conflict issues when variable properties are passed in
---
# 1.4.14-alpha.1
1. Fix swizzle method conflict with other library swizzle methods

---
# 1.4.13
1. RUM LongTask, Anr collection optimization, fix LongTask stack information collection inaccuracy, support fatal card collection
2. Fix crash caused by multi-threaded operation of NSMutableSet in `FTSwizzler`
3. Fix version information missing in SDK Framework info.plist
4. Fix performance metrics collection failure for Resource when custom NSURLSession is not set delegate
5. SDK internal log conversion to file function optimization, add method to specify file path

---
# 1.4.13-beta.1
1. LongTask, Anr collection optimization, file operation added thread protection
2. Fix NSURLSession metrics collection failure when delegate is not set
3. SDK internal log conversion to file backup file name assignment error fix

---
# 1.4.13-alpha.1
1. LongTask, Anr collection optimization, fix LongTask stack information inaccuracy
2. Fix multi-threaded access causing Resource data swizzle crash
3. Framework info.plist version information supplement
4. sdk_data_id algorithm modified
5. SDK internal log conversion to file function optimization, add method to specify file path

---
# 1.4.12
1. Fix memory leak caused by SDK call shutDown method
2. Fix crash caused by conflict with other libraries when collecting RUM-Resource
3. Fix UncaughtExceptionHandler not passed problem
4. Fix data anomalies caused by multiple SDK initializations

---
# 1.4.12-beta.1
1. Fix memory leak caused by shutDown SDK
2. Fix crash caused by conflict with other libraries when collecting RUM-Resource
3. Process UncaughtException and pass UncaughtExceptionHandler
4. Fix data anomalies caused by duplicate SDK configuration

---
# 1.4.12-alpha.1
1. Data sync, log writing optimization
2. Framework info.plist version information supplement
3. sdk_data_id algorithm modified
---

# 1.4.11
1. Add support for data sync parameter configuration, request item data, sync intermittent time, and log cache item count
2. Add internal log conversion to file method
3. Log associated RUM data acquisition error fix
4. Time-consuming operation optimization
5. Fix crash caused by WebView jsBridge, change WebView reference to weak reference
---

# 1.4.11-beta.1
1. Fix crash caused by WebView jsBridge, change WebView reference to weak reference
---
# 1.4.11-alpha.2
1. Timeout setting for data sync ineffective fix
2. Avoid symbol conflict method name modification
2. Debug log output format optimization
---

# 1.4.11-alpha.1
1. Add support for data sync parameter configuration, request item data, sync intermittent time, and log cache item count
2. Add internal log conversion to file method
3. Log associated RUM data acquisition error fix
4. Time-consuming operation optimization

---
# 1.4.10-beta.2
1. Fix data sync failure

---
# 1.4.10-beta.1
1. Same as 1.4.10-alpha.1-1.4.10-alpha.2
2. Adjust privacy policy reference

---
# 1.4.10-alpha.2
1. Fix data sync failure
2. Fix multi-threaded access causing Resource data swizzle crash

---
# 1.4.10-alpha.1
1. Add privacy policy

---
# 1.4.9-beta.5
1. WebView passed data time precision adaptation

---
# 1.4.9-beta.4
1. Same as 1.4.9-alpha.7, .c file header file reference adjustment

---
# 1.4.9-alpha.7
1. Supplement missing header files, fix compilation failure

---
# 1.4.9-beta.3
1. Use `currentRequest` instead of `originalRequest` when intercepting URLSession data collection, fix data type conversion failure in some scenarios when user customizes RUM-resource rules

---
# 1.4.9-beta.2
1. Optimize RUM-Resource automatic collection logic, fix some collection anomalies
2. Custom priority is higher than automatic tracking when customizing link tracing through `FTURLSessionDelegate`

---
# 1.4.9-beta.1
1. Same as 1.4.9-alpha.1 - 1.4.9-alpha.6
2. longtask, anr occurrence time assignment error fix
3. RUM-Resource automatic collection and `FTURLSessionDelegate` custom collection compatibility handling

---
# 1.4.9-alpha.6
1. WebView passed data time precision adaptation
2. SkyWalking propagation header service parameter adjustment
2. Fix ANR duplicate collection, optimize Error error message, thread backtrace

---
# 1.4.9-alpha.5
1. Add method to get Trace link request header when not associated with RUM
2. BOOL type data format processing modified during data upload

---
# 1.4.9-alpha.4
1. `RUM-View` new metric `view_update_time`

---
# 1.4.9-alpha.3
1. `RUM-View.is_active` page active state modified to metric

---
# 1.4.9-alpha.2
1. `RUM-Action` start event time assignment error fix

---
# 1.4.9-alpha.1
1. Fix arm64e symbol translation failure

---
# 1.4.8-beta.1
1. Same as 1.4.8-alpha.5, debug log output adjustment

---
# 1.4.8-alpha.5
1. Fix `RUM-view.duration` time too long problem
2. RUM-ResourceError `error_type` corresponding value adjusted to `network_error`

---
# 1.4.8-alpha.4
1. Fix crash caused by adding extra parameter SEL when creating IMP in block
2. Fix sampling rate algorithm
3. Optimize debug log output, UUID String format change

---
# 1.4.8-alpha.3
1. Add dataway public network data upload logic
2. Add upload data unique identifier
3. Fix resource duration negative value, resource_first_byte calculation logic modified
4. Auto-collect HTTP Resource logic modified, solve the problem that URLSession cannot be collected when URLSession is created before SDK initialization

---
# 1.4.8-alpha.2
1. RUM Session expiration logic modified, sync reset view, fix RUM-View continuous duration problem caused by HTTP request suspension in APP background
2. Auto-collect HTTP Resource logic modified
3. Add custom HTTP Resource collection function
4. Optimize RUM-ResourceError error message description

---
# 1.4.8-alpha.1
1. Add custom TraceHeader function
2. Set `resourceUrlHandler` in FTRumConfig to replace FTMobileAgent `-isIntakeUrl:` method
3. Fix multiple URLSession resource custom data overwriting issues

---
# 1.4.7-beta.4
1. Data upload logic optimization

---
# 1.4.7-beta.3
1. Data upload logic optimization, prevent stack overflow crash caused by recursion

---
# 1.4.7-beta.2
1. Solve the problem that URLSession is created before SDK and cannot be collected

---
# 1.4.7-beta.1
1. Same as 1.4.7-alpha.2, 1.4.7-alpha.1

---
# 1.4.7-alpha.2
1. RUM LongTask collection optimization
2. RUM Resource supports user-defined resource properties

---
# 1.4.7-alpha.1
1. Solve RUM View timeSpend abnormal problem
2. When View auto-collection is enabled, app Enter background, foreground synchronize view start, stop

---
# 1.4.6-beta.1
1. Same as 1.4.6-alpha.6

---
# 1.4.6-alpha.6
1. Enum naming modified

---
# 1.4.6-alpha.5
1. RUM AddError method adds state parameter
2. User logout method -unbindUser replaced -logout

---
# 1.4.6-alpha.4
1. app Become, Resign Active synchronize view start, stop

---

# 1.4.6-alpha.3
1. FPS calculation error for high-refresh-rate devices fixed

---
# 1.4.6-alpha.2
1. Handle UITabBarController subview loadingTime abnormality

---
# 1.4.6-alpha.1
1. Data upload handles empty value data logic modification

---
# 1.4.5-beta.1
1. Fix RUM View time assignment error

---
# 1.4.5-alpha.1

1. Webview RUM data format adjustment

---
# 1.4.4-beta.1
1. Custom log printing console format adjustment

---
# 1.4.4-alpha.1
1. Remove log auto-collection function, add custom log printing console switch
2. Add custom env

---
# 1.4.3-beta.1
1. Same as 1.4.3-alpha.1

---

# 1.4.3-alpha.1
1. Fix RUM data loss
2. RUM resource, error, long_task missing action related fields supplement

---

# 1.4.2-alpha.3
1. FTSDKCore basic library supports custom database path and name

---
# 1.4.2-alpha.2
1. Delete dataKitUUID

---
# 1.4.2-alpha.1
1. Solve package without module problem
2. Fix known BUG

---
# 1.4.1-alpha.3
1. Fix RUM resource data format error

---
# 1.4.1-alpha.2
1. RUM resource resource_type assignment modified

---
# 1.4.1-alpha.1
1. Fix RUM resource processing response header without considering case-insensitive compatibility

---

# 1.4.0-beta.3
1. Add SDK shutDown API

---
# 1.4.0-beta.2
1. podspec source_files adjustment, solve duplicate warning caused by soft link file

---
# 1.4.0-beta.1
1. Add Widget Extension data collection function
2. Network link tracing auto-tracking optimization
3. Add SPM support, add support for carthage packaging FTMobileExtension
4. Fix known BUG

---
# 1.3.12-alpha.4
1. macos error monitoring supports collecting device power usage rate

---
# 1.3.12-alpha.3
1. Project structure adjustment, FTSDKCore supports macOS

---
# 1.3.12-alpha.2
1. Package structure adjustment, sdk supports platform version modification

---
# 1.3.12-alpha.1
1. Package structure adjustment, basic functions support macOS

---
# 1.3.11-alpha.1
1. Fix known BUG
2. NSURLProtocol protocolClasses setting optimization
3. Add SPM support, add support for carthage packaging FTMobileExtension

---
# 1.3.10-beta.3
1. Fix memory leak
2. Fix other known BUG

---
# 1.3.10-alpha.7
1. Fix memory leak caused by multi-threaded arraycopy
2. Fix known BUG

---
# 1.3.10-alpha.6
1. Fix memory leak caused by log collection
2. SDK supports version modification, iOS supports 10.0+, macOS supports 10.13+

---
# 1.3.10-beta.2
1. Fix Error monitoring attribute field error

---

# 1.3.10-beta.1
1. Add intakeUrl Resource filtering method
2. Resource,Action,View,Error,LongTask,Logger support adding extension parameters
3. config service parameter adjustment
4. Fix known BUG

---

# 1.3.10-alpha.3
1. config service parameter adjustment
2. Fix startup duration statistics anomaly caused by switching from application to APP
3. Action Type adds launch_warm adaptation for iOS15, which is warmed up before APP startup
4. Fix dispatch_semaphore_t priority inversion

---
# 1.3.10-alpha.1
1. Add intakeUrl Resource filtering method
2. Resource,Action,View,Error,LongTask,Logger support adding extension parameters

---
# 1.3.8-beta.4
1. Modify DDtrace Header Propagation rules

---

# 1.3.8-beta.3
1. File reference format fix

---

# 1.3.8-beta.2
1. Fix GMT time modification causing global timezone issue
2. Internal data upload URLSession uses custom session instead of sharedSession

---
# 1.3.8-beta.1
1. External RUM supplement custom actionType method
2. Add iPhone14 device information adaptation
3. Add active_pre_warm to determine if startup is pre-warmed

---
# 1.3.8-alpha.3
1. Test case modification
---

# 1.3.8-alpha.2
1. Add iPhone14 device information adaptation
2. Add active_pre_warm to determine if startup is pre-warmed

---

# 1.3.8-alpha.1
1. External RUM supplement custom actionType method

---

# 1.3.7-beta.1
1. User binding data extension
2. Crash log symbolization

---

# 1.3.7-alpha.4
1. FTDeviceMetricsMonitorType type value adaptation

---

# 1.3.7-alpha.4
1. userLogout user email cache cleanup

---
# 1.3.7-alpha.3
1. Solve potential cold start event omission

---

# 1.3.7-alpha.2
1. User binding data extension
2. import reference error adjustment

---
# 1.3.7-alpha.1
1. User binding data extension

---
# 1.3.6-beta.2
1. Solve potential data omission during startup

---
# 1.3.6-beta.1
1. Configure monitoring items, collect fps, memory, cpu related data
2. Crash log, card log collection content format adjustment

---

# 1.3.6-alpha.4
1. Supplement public header files

---

# 1.3.6-alpha.3
1. cpu collection field name modified, cpu data assignment error modified

---

# 1.3.6-alpha.2
1. cpu collection rules modified

---

# 1.3.6-alpha.1
1. Configure monitoring items, collect fps, memory, cpu related data
2. Crash log, card log format adjustment, missing information supplement

---

# 1.3.5-beta.4
1. Solve action duplicate write problem caused by resource error.

---

# 1.3.5-beta.3
1. Solve data upload failure caused by empty string in data.

---

# 1.3.5-beta.2
1. Solve launch event collection error in flutter, reactNative.

---

# 1.3.5-beta.1
1. Correct use of kvo causing hook failure to affect project normal process.
2. Filter out format error data.
3. SDK internal URL filter bug fix.

---

# 1.3.5-alpha.4
1. SDK internal URL filter bug fix.

---
# 1.3.5-alpha.3
1. Filter out format error data.
2. SDK internal log using os_log instead of NSLog.

---
# 1.3.5-alpha.2
1. SDK internal NSLog deletion.

___
# 1.3.5-alpha.1
1. Solve use of kvo causing hook failure to affect project normal process.

___
# 1.3.4-beta.2
1. Supplement static library public header files missing
2. FTMobileSDK scheme shared

___

# 1.3.4-beta.1
1. Improve test case coverage

---

# 1.3.4-alpha.3
1. Add onCreateView method to record view loading duration

___
# 1.3.4-alpha.2
1. Modify launch event calculation rules

2. RUM page viewReferrer recording rules modified

___
# 1.3.4-alpha.1
1. Modify launch event calculation rules

2. RUM page viewReferrer recording rules modified

___
# 1.3.3-alpha.5
1. trace enableAutoTrace error fix

___
# 1.3.3-alpha.4
1. DDtrace header modified

___
# 1.3.3-alpha.3
1. NetworkTraceType default to DDtrace, DDtrace traceid algorithm modified

2. External RUM api adjustment

___
# 1.3.3-alpha.2
1. Support Skywalking, W3c TraceParent,

2. Zipkin adds single header support

3. External RUM api adjustment

___

# 1.3.3-alpha.1
1. Support Skywalking, W3c TraceParent,

2. Zipkin adds single header support

___

# 1.3.2-alpha.1
1. Add setGlobalTag method.

___

# 1.3.1-alpha.11
1. Fix bug in multi-threaded access to common properties

___
# 1.3.1-alpha.10
1. Modify RUM string data length to 0 error
2. rum constant usage adjustment

___
# 1.3.1-alpha.9
1. RUM, Trace data organization, provide external call API
2. Fix RUM data errors

---

# 1.3.1-alpha.8
1. RUM, Trace data organization, provide external call API

---
# 1.3.1-alpha.7
1. RUM, Trace data organization, provide external call API
2. RUM Config adds enableTraceUserResource method

---
# 1.3.1-alpha.6
1. RUM, Trace data organization, provide external call API

---
# 1.2.8-alpha.7
1. unused code organization

2. RUM, Trace data processing methods adjusted

---
# 1.2.8-alpha.4
1. unused code organization

2. RUM, Trace data processing methods adjusted

---
# 1.2.8-alpha.3
1. unused code organization

2. RUM, Trace data processing methods adjusted

---
# 1.2.8-alpha.2
1. unused code organization

2. RUM data processing methods adjusted

---
# 1.2.8-alpha.1
1. unused code organization

2. RUM data processing methods adjusted

---
# 1.2.7-alpha.3
1. RUM view data collection, parameter viewController passed as nil bug fix

2. Trace ID algorithm correction

---
# 1.2.7-alpha.1
1. RUM view data collection, parameter viewController passed as nil bug fix

---
# 1.2.6-alpha.2
1. RUM user-defined global tag function added

2. Fix IP address bug

---
# 1.2.6-alpha.1
1. RUM user-defined global tag function added

---
# 1.2.5-alpha.2
1. Log discard strategy added

2. APP lifecycle monitoring optimization

3. UISegmentedControl click event collection bug fix

4. Page load duration bug fix

5. Fix IP address bug

---
# 1.2.5-alpha.1
1. Log discard strategy added

2. APP lifecycle monitoring optimization

3. UISegmentedControl click event collection bug fix

4. Page load duration bug fix

---
# 1.2.4-alpha.2
1. Fix crash problem appearing on iOS14.5+ devices

---
# 1.2.3-alpha.1
1. Multi-threaded lazy loading BUG fix

---
# 1.2.2-alpha.1
1. logger add filter condition

---
# 1.2.1-alpha.7
1. Extract common methods, set sub-package

2. podspec modification compatible with osx, header file reference modification

---
# 1.2.1-alpha.6
1. Extract common methods, set sub-package

2. podspec modification compatible with osx, header file reference modification

---
# 1.2.1-alpha.5
1. Extract common methods, set sub-package

2. podspec syntax error, sub-package removes header file referencing the main package

---
# 1.2.1-alpha.4
1. Extract common methods, set sub-package
2. podspec syntax error, sub-package removes header file referencing the main package

---
# 1.2.1-alpha.3
1. Extract common methods, set sub-package
2. podspec syntax error

---
# 1.2.1-alpha.2
1. Extract common methods, set sub-package

---
# 1.2.1-alpha.1
1. swizzle method modified

---

# 1.2.0-alpha.5
1. Config configuration modified

2. Logger and Trace data support binding RUM

---
# 1.2.0-alpha.4
1. Config configuration modified

2. Logger and Trace data support binding RUM

---
# 1.2.0-alpha.3
1. Config configuration modified

2. Logger and Trace data support binding RUM

---
# 1.2.0-alpha.2
1. Config configuration modified
2. Logger and Trace data support binding RUM

---
# 1.2.0-alpha.1
1. Config configuration modified
2. Logger and Trace data support binding RUM

---

# 1.1.0-alpha.10
1. RUM data adjustment
2. Test case added

---
# 1.1.0-alpha.9
1. RUM data adjustment
2. Test case added

---
# 1.1.0-alpha.8
1. RUM data adjustment
2. Test case added

---
# 1.1.0-alpha.7
1. RUM data adjustment
2. Test case added

---
# 1.1.0-alpha.6
1. RUM data adjustment
2. resource_size added response header size

---
# 1.1.0-alpha.5
1. RUM data adjustment

---
# 1.1.0-alpha.4
1. RUM data adjustment

---
# 1.1.0-alpha.3
1. RUM data adjustment

---
# 1.1.0-alpha.2
1. RUM data adjustment

---
# 1.1.0-alpha.1
1. RUM data adjustment

---

# 1.0.4-alpha.9
1. Add escape character processing for tag, field, measurement values

---
# 1.0.4-alpha.8
1. Fix time unit microsecond, nanosecond usage errors
2. Fix int overflow issues

---
# 1.0.4-alpha.7
1. Fix time unit microsecond, nanosecond usage errors

---
# 1.0.4-alpha.6
1. Network link data collection and reporting

---

# 1.0.4-alpha.5
1. RUM data collection
2. Stutter, ANR collection

---
# 1.0.4-alpha.4
1. RUM data collection
2. Stutter, ANR collection
3. Config configuration for enabling UIBlock, ANR collection

---

# 1.0.4-alpha.2
1. Network error rate, time overhead collection
2. Stutter, ANR collection
3. Config configuration for enabling UIBlock, ANR collection

---
# 1.0.4-alpha.1
1. Network error rate, time overhead collection
2. Stutter, ANR collection

---
# 1.0.3-beta.2
1. Fix various error issues, release stable version

---

# 1.0.3-beta.1
1. Fix errors, improve performance

---

# 1.0.3-alpha.11
1. Batch log writing to database
2. Log __content size limit

---

# 1.0.3-alpha.10
1. Adjust sampling rate to network request information collection sampling rate
2. Use XML files to set page description and view tree description

---

# 1.0.3-alpha.9
1. Response parsing modifications
2. Add new fields to logging type

---

# 1.0.3-alpha.8
1. Process body content based on content-type
2. Network trace __content size limit
3. Bug fixes

---
# 1.0.3-alpha.7
1. Process body content based on content-type
2. Network trace __content size limit
3. Bug fixes

---
# 1.0.3-alpha.6
1. Object __name concatenate application bundleID
2. Network trace spanID changed to UUID

---
# 1.0.3-alpha.5
1. Add logging, object, keyevent reporting types
2. Add network information collection link tracing, log collection, event log collection
3. Set NSLog not to print in release, avoid database writing in main thread, modify token request result processing logic

---
# 1.0.3-alpha.4
1. logging, object, keyevent reporting types added
2. Increase network information collection link tracing, log collection, event log collection
3. dSYMUUID acquisition method modified
4. SDK internal log loop bug fix

---
# 1.0.3-alpha.2
1. logging, object, keyevent reporting types added
2. Increase network information collection link tracing, log collection, event log collection
3. dSYMUUID acquisition method modified

---
# 1.0.3-alpha.1
1. logging, object, keyevent reporting types added
2. Increase network information collection link tracing, log collection, event log collection

---
# 1.0.2-alpha.26
1. Add sampling rate
2. Add method to get crash log
3. object, keyevent, logging upload methods added

---
# 1.0.2-alpha.25
1. Modify connected Bluetooth device list

---

# 1.0.2-alpha.24
1. Add intercept https request
2. Connected Bluetooth device key modified

---

# 1.0.2-alpha.23
1. Network speed optimization
2. Monitoring item upload enabled but no monitoring type set
3. Distance sensor distance status acquisition modified

---

# 1.0.2-alpha.22
1. Process flow chart duration i processing
2. page_desc default value modified to N/A

---
# 1.0.2-alpha.21
1. Add UIView category, add attribute to set whether to add descriptionVtp to NSIndexPath in vtp, add descriptionVtp attribute
2. Add switch to determine whether to replace description
3. Add description log switch

---
# 1.0.2-alpha.19
1. vtp_desc, page_desc field added
2. addVtpDescDict, addPageDescDict methods added
3. Header file reference error fix

---
# 1.0.2-alpha.17
1. vtp changed to tag vtp_id changed to field
2. UITabBar click event without vtp adjustment

---
# 1.0.2-alpha.16
1. Add vtp_id tag

---
# 1.0.2-alpha.15
1. Network request error rate acquisition failure fix

---
# 1.0.2-alpha.12
1. Add method to set monitoring item type for monitoring item cycle upload
2. autotrack click event filtering method modified

---

# 1.0.2-alpha.11
1. Remove product
2. Change event_id from field to tag
3. Adjust some tag names

---

# 1.0.2-alpha.5
1. Change latitude, longitude from tag to field
2. Set location update distance to 200 meters

---

# 1.0.2-alpha.4
1. Change vtp from tag to field
2. Add event_id
3. Fix flow chart flowId initialization bug

---
# 1.0.2-alpha.1
1. Extend monitoring items
2. Product setting, corresponding to full tracking, flow chart, monitoring item upload metric names

---
# 1.0.1-alpha.22
1. Fix method name spelling errors
2. Fix blacklist/whitelist judgment logic

---
# 1.0.1-alpha.21
1. trackImmediate and trackImmediateList methods main thread callback
2. CLLocationManagerDelegate callback logic processing

---
# 1.0.1-alpha.20
1. Optimize data storage structure, optimize network upload module
2. Optimize log printing, optimize full tracking
3. Add startLocation method to Agent

---
# 1.0.1-alpha.19
1. Fix page flow chart metric set name validation
2. Location information - municipality province city consistency

---
# 1.0.1-alpha.18
1. Add validation for page flow chart metric set names
2. Fix error code spelling errors
3. Fix parameter concatenation bug during upload

---
# 1.0.1-alpha.17
1. Fix application name acquisition bug

---
# 1.0.1-alpha.16
1. Fix SDK unable to get version number issue
2. Change real-time monitoring items from tag to field, remove flow chart device tag data

---

# 1.0.1-alpha.15
1. Optimize network framework parameters concatenation method
2. Fix network speed acquisition bug
3. Add country to Location

---
# 1.0.1
1. Report flow chart

---
# 1.0.0

1. User custom tracking
2. FT Gateway data synchronization
