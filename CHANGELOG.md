# Changelog

## 4.0.3

Fix ad requests that were never sent while WebKit did not answer.

* Before every `/preload` the SDK reads the user agent from a `WKWebView` (`navigator.userAgent`), and it waited for the answer with no time limit. When WebKit was slow or stuck, the request was never sent and the app got no `ad.filled`, `ad.no-fill` or `ad.error` event. The SDK now waits at most 1 second and then sends the request without `network.userAgent`.
* The limit counts once per read, not once per request: while a read is still unanswered after its second, later requests are sent at once. A user agent that arrives late is used by the requests that follow; a read that ends without one is tried again on the next request.
* The read starts when `/init` enables the session, so the first request usually does not wait. No public API changes.

## 4.0.2

Fix a production crash during network-type collection and stop sending `network.type`.

* Bump KontextKit to `0.1.0`, which removes on-device `network.type` detection. It resolved the type by bridging `NWPathMonitor.pathUpdateHandler` into a `CheckedContinuation`, but that handler is not one-shot — a second callback (on flapping / constrained networks) resumed the continuation twice and crashed the app (`EXC_BREAKPOINT`). This ran on every `/preload`, so at scale it was a high-volume production crash. The ad server does not use `network.type` for ad selection, so the value is removed rather than guarded.
* `NetworkDTO.type` is now optional and sent as `null` (previously it coerced an unknown type to `.other`). `detail` is no longer collected. `userAgent` — the one field the server consumes — is unchanged. No public API changes.

Fix the server `sessionId` being dropped on skip / no-fill / ads-disabled / error preload responses.

* `Session` now persists the `sessionId` the server returns on skip / no-fill / ads-disabled / error responses, not only on filled ones. Previously the id was captured only from a filled (`.success`) preload, so a session that never filled — `trackOnly`, frequency-capped, or no-fill — sent an empty `sessionId` on every request and the server minted a fresh session each time, resetting per-session pacing / frequency capping / RTB bid cache. `PreloadResult.failure` now carries the `sessionId`, and `Session.applyPreloadResult` stores it; the update is guarded, so a response without a `sessionId` never clears a previously stored one. No public API changes.

## 4.0.0
### Breaking
Complete API redesign. The `AdsProvider`-centric model from v1–v2 is replaced by a session/ad pattern: `KontextAds.createSession(...)` returns a `Session`, you feed messages via `session.addMessage(...)`, then create one `Ad` per assistant message via `session.createAd(messageId:)`. Render with `InlineAdUIView` (UIKit). See https://docs.kontext.so/sdk/ios for the integration guide.

SwiftUI views (`InlineAdView`, `InterstitialAdView`) have been removed — the SDK is UIKit-only. SwiftUI hosts can wrap `InlineAdUIView` in a `UIViewRepresentable` (~10 lines).

* New `KontextAds`, `Session`, `Ad` entry points; `AdsProvider` and `AdsProviderConfiguration` removed.
* Event delivery via `Session.onEvent` callback and `eventPublisher` (Combine).
* Native primitives (IDFA / ATT / StoreKit / OMID / device info) moved to a separate shared package, [KontextKit](https://github.com/kontextso/kontextkit-ios). KontextSwiftSDK now depends on it instead of vendoring the OMID xcframework directly — smaller source tree and a single OMID certification path shared with `sdk-react-native` and `sdk-flutter` iOS halves.
* Add server-controlled telemetry toggles (`reportErrors`, `reportDebug`) gated by the `/init` response.
* Add `MutablePublisherOptions` for live-updating session options (consent, character, variant, etc.) without recreating the session.
* Add `sendUserEvent(name:payload:)` for forwarding events into the ad iframe.
* Refresh `Example` UIKit demo app for the v4 API. Consumes the SDK via SwiftPM local-path (`packages.KontextSwiftSDK.path: ../`) so cloning the repo gives a working integration playground out of the box. Xcode project is generated from `project.yml` via [XcodeGen](https://github.com/yonaskolb/XcodeGen).

## 2.1.1
* Fix crash in `AdScriptMessageHandler` when `WKScriptMessage.body` is not a valid JSON top-level object (e.g. a raw `String` posted by a third-party ad creative). `JSONSerialization.data(withJSONObject:)` was raising an Objective-C `NSException` that Swift `try/catch` could not catch; the bridge now validates with `JSONSerialization.isValidJSONObject` first and throws a catchable `DecodingError` instead.

## 2.1.0
* Add `requestTrackingAuthorization` option to `AdsProviderConfiguration` — set to `false` to suppress the SDK's ATT prompt and manage it yourself.
* Fix manually supplied `advertisingId`/`vendorId` now correctly take priority over automatically collected values.

## 2.0.4
* Add missing changelog entry for 2.0.3.

## 2.0.3
* Set NSPrivacyTracking to false and clear tracking domains.

## 2.0.2
* Remove UserAgent from request headers.

## 2.0.1
* Fix PrivacyInfo.xcprivacy file.

## 2.0.0
### Breaking
`AdsEvent.cleared` is a new case emitted when previously displayed ads are removed and a new preload is in progress. Integrations using exhaustive `switch` on `AdsEvent` without a `default` case must handle the new `.cleared` case.

* Added SKAdNetwork (SKAN) support for privacy-preserving install attribution.
* Added SKOverlay and SKStoreProductViewController support for native App Store presentation.
* Added App Tracking Transparency (ATT) and IFA collection support.
* Added Transparency & Consent Framework (TCF/GDPR) support.
* Added `skipCode` parameter to `AdsEvent.noFill` payload.
* Added request headers to preload API calls.
* Updated `isDisabled` — preload request still fires when disabled for session tracking, but no ad events are emitted.
* UserAgent, timestamp values and locale format (BCP 47) are now consistent across all SDKs.
* Fix battery level incorrectly reporting `-100` when battery state is unknown on simulator.
* Fix muted detection to use `< 0.01` threshold instead of float equality.
* Fix date format parsing.
* Fix component prop value parsing.

## 1.2.0
* Always send `ad.no-fill` event when ads are not available.

## 1.1.5
* Fix SDK name and version reported to backend (previously reported the containing app's values).
* Simplified README.

## 1.1.4
* Add `format` and `area` parameters to `AdsEvent.ClickedData`.
* Add `format` parameter to `AdsEvent.ViewedData`.
* Change `url` parameter on `AdsEvent.ClickedData` to non-optional.

## 1.1.3
* Make key properties on `Advertisement.Bid` public.

## 1.1.2
* Expose `AdsEvent` data properties as public.
* Add tests for `AdsProvider` event emitting.
* Fix decoding of events to use correct structure.
* Fix scroll behaviour disabled on WKWebView.
* Fix flaky tests.

## 1.1.1
* Remove predefined debugging messages from example apps.

## 1.1.0
* Add `AdsEvent` support: `filled`, `noFill`, `adHeight`, `viewed`, `clicked`, `renderCompleted`, `error`, `videoStarted`, `videoCompleted`, `rewardGranted`, `event`.
* Remove `AdsProviderDelegate` methods `didChangeAvailableAdsTo`, `didEncounterError`, `didUpdateHeightForAd`, `didReceiveEvent` and respective `AdsProviderEvent`s.
