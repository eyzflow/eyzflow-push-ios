# EYZFlowPush

Push notifications from an EYZFlow storefront for iOS apps, as a Swift package.

It does the device side of EYZFlow storefront campaigns and journeys:

- asks for the notification permission, gets the FCM token and registers it
  for the signed-in viewer (`PUT /v1/content/storefront/{id}/push-token`),
- registers again when the FCM token rotates,
- sends the viewer's marketing consent as its own question,
- removes the token when the viewer turns notifications off or signs out,
- shows campaign and journey notifications while the app is open, and
  opens the notification's link on a tap (or hands it to your app),
- reports every tap to the storefront, so campaigns and journeys get
  revenue credit (see "Opens and revenue"),
- with the Notification Service Extension target, shows the campaign image.

Only signed-in viewers: the library never sends anything without a viewer
access token.

## Requirements

- iOS 15 or later, Xcode 15 or later (Swift 5.9).
- Firebase Cloud Messaging (`firebase-ios-sdk` 11 or 12), added for you as a
  package dependency.
- A storefront with push set up in the EYZFlow dashboard (see below).

## Install

Swift Package Manager:

```swift
.package(url: "https://github.com/eyzflow/eyzflow-push-ios", from: "0.2.0"),
// in your app target:
.product(name: "EYZFlowPush", package: "eyzflow-push-ios"),
// in your Notification Service Extension target, for campaign images:
.product(name: "EYZFlowPushNotificationService", package: "eyzflow-push-ios"),
```

To follow unreleased changes, pin a branch or commit instead:

```swift
.package(url: "https://github.com/eyzflow/eyzflow-push-ios", branch: "main"),
```

In Xcode: File > Add Package Dependencies, paste the URL, and add
`EYZFlowPush` to the app target.

## Storefront setup

Each storefront has its own Firebase project. Once per storefront:

1. Create a Firebase project and add your iOS app (bundle id) to it.
   Download `GoogleService-Info.plist` and add it to the app target.
2. In the Apple Developer account, create an APNs authentication key
   (Keys > +, Apple Push Notifications service). Upload the `.p8` file with
   its Key ID and your Team ID in Firebase: Project settings > Cloud
   Messaging > Apple app configuration.
3. In Firebase, Project settings > Service accounts, generate a private key
   (JSON). In the EYZFlow dashboard, open the storefront's Push settings and
   add it. The storefront's `push-config` then answers `fcm_enabled: true`.
4. In Xcode, add the **Push Notifications** capability to the app, and
   **Background Modes > Remote notifications** if you want silent updates.

The website uses Web Push with a VAPID key pair, also in the dashboard's Push
settings; this package does not need it.

## Quick start

```swift
import EYZFlowPush
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        EYZFlowPush.shared.configure(
            storefrontId: "your-storefront-id",
            accessToken: { await Session.shared.validAccessToken() }, // nil when signed out
            viewerKey: { Session.shared.userId },                     // your own user id
            onOpen: { message in
                // Return true when your app handled the tap.
                Router.shared.open(link: message.linkURL)
            },
            onError: { error in
                // Token rotation failed on its own, such as a 401.
                print("Push:", error)
            }
        )
        return true
    }
}
```

`configure` also calls `FirebaseApp.configure()` when your app has not, and
at every launch registers for remote notifications when the viewer allowed
them before (Apple asks for this; it never shows the prompt). Call it early,
so a tap that launched the app is not missed.

Then, once the viewer is signed in and wants notifications:

```swift
do {
    let state = try await EYZFlowPush.shared.enable()
    print(state.registered, state.marketingOptIn)
} catch EYZFlowPushError.permissionDenied {
    // Show how to turn notifications on in Settings.
} catch EYZFlowPushError.notSignedIn {
    // Push is for signed-in viewers only.
}
```

`enable` asks for the permission (iOS asks once and remembers), waits for
the FCM token and registers it. From then on the library registers again
whenever the token changes.

### Firebase method swizzling off

If your app sets `FirebaseAppDelegateProxyEnabled` to `NO`, pass the APNs
token yourself:

```swift
func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    EYZFlowPush.shared.setAPNSToken(deviceToken)
}
```

## Consent

The system permission lets the app show notifications. Campaigns are
marketing, so the viewer is asked a second, separate question, "Get news and
offers as notifications?". The library never assumes a yes: a new token is
registered with consent off.

```swift
// With the permission:
try await EYZFlowPush.shared.enable(marketingOptIn: viewerSaidYes)

// Or later, from a settings switch:
let state = try await EYZFlowPush.shared.setConsent(true)

// The current answer, from the API:
let state = try await EYZFlowPush.shared.state()
```

`setConsent` throws `noPushToken` when `enable` has not run on this device.

## Sign-out

Call `disable()` before you drop the viewer's access token. It removes this
device's token for them on the server, and the library stops registering at
once:

```swift
try? await EYZFlowPush.shared.disable()
await Session.shared.signOut()
```

If the access token is already gone, call `signedOut()` instead. It sends
nothing, but stops the library from registering this device for the next
viewer. The old viewer's token then stays on the server until FCM drops it.

When the FCM token changes (at launch, or when it rotates) the library
sends it again only for the viewer who turned notifications on:

- With `viewerKey` (recommended), it compares the signed-in viewer's key
  with the one that registered, and sends nothing for another viewer.
- Without it, it asks the API first (`GET push-token`). When the signed-in
  viewer has no token on this device, it sends nothing and reports
  `noPushToken` to `onError`. Call `enable()` again if this viewer wants
  notifications: their token may also have been removed on the server after
  FCM dropped it.

## Tap handling

A tap on a campaign or journey notification calls `onOpen` with an
`EYZFlowPushMessage`:

| Property | |
|---|---|
| `campaignId` | The campaign that sent it; empty for a journey notification. |
| `journeyId` | The journey that sent it; nil for a campaign notification. |
| `journeyStepId` | The journey step that sent it; nil for a campaign notification. |
| `link` | The link as sent, empty when there is none. |
| `linkURL` | `link` when it is safe to open: https or an app link. |
| `imageURL` | The campaign image, when there is one. |
| `data` | The notification's string data. |

Return true from `onOpen` when you handled it. Return false, or pass no
handler, and the library opens `linkURL`: https links in the browser (or the
app that claims them as universal links), app links through iOS.

Campaign and journey notifications show while the app is open
(`presentation`, banner, list, sound and badge by default).

## Opens and revenue

Opens are reported automatically. When the viewer taps a campaign or journey
notification, the library tells the storefront
(`POST /v1/content/storefront/{id}/push-opens`, with the viewer's access
token and `x-device-id`), and what the viewer buys afterwards counts as
revenue of that campaign or journey in the dashboard. Your app does nothing
for it, and `onOpen` returning true does not stop it.

- **Signed in**: the open is sent at once, beside the link, never in its way.
- **Signed out**: the open waits on the device, across launches, and is sent
  once a viewer is signed in. Call `signedIn()` after your sign-in; the
  library also sends waiting opens at launch, when the app becomes active
  and on `enable()`. An open that waited 24 hours is dropped.
- **Failures** never reach the app and never block the tap: a failed send
  is tried once more later, then dropped. Repeats are harmless; the
  storefront only moves the last-opened time.

```swift
// After the viewer signs in:
await EYZFlowPush.shared.signedIn()
```

A journey notification without its step id, or a notification that is not
from EYZFlow, sends nothing.

### Your own notification delegate

By default the library becomes the `UNUserNotificationCenter` delegate. A
delegate your app set before `configure` still gets every notification that
is not an EYZFlow campaign or journey. If your app sets its delegate after `configure`,
pass `handlesNotificationCenter: false` and forward:

```swift
func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    if EYZFlowPushMessage(userInfo: notification.request.content.userInfo) != nil {
        completionHandler(EYZFlowPush.shared.willPresent(notification))
    } else {
        completionHandler([]) // your own notifications
    }
}

func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                            withCompletionHandler completionHandler: @escaping () -> Void) {
    if !EYZFlowPush.shared.didReceive(response) {
        // not an EYZFlow campaign or journey: your own handling
    }
    completionHandler()
}
```

## Campaign images

Add a Notification Service Extension target to the app, add the
`EYZFlowPushNotificationService` product to it, and make its principal class:

```swift
import EYZFlowPushNotificationService

final class NotificationService: EYZFlowPushNotificationService {}
```

It downloads the campaign image (https only) and attaches it. Without an
image, or when the download fails, the notification shows as sent. The
extension target uses no Firebase.

## API reference

`EYZFlowPush.shared`:

| Member | |
|---|---|
| `configure(storefrontId:accessToken:viewerKey:apiBaseURL:deviceId:locale:handlesNotificationCenter:presentation:onOpen:onError:)` | Sets up the library. `apiBaseURL` defaults to `https://api.eyzflow.com`. |
| `enable(marketingOptIn:) async throws -> ViewerPushState` | Permission, FCM token, registration. |
| `setConsent(_:) async throws -> ViewerPushState` | The marketing answer. |
| `state() async throws -> ViewerPushState` | The viewer's state on this device. |
| `disable() async throws` | Removes this device's token for the viewer. |
| `signedIn() async` | Sends the opens of notifications tapped while signed out. |
| `signedOut() async` | Stops registering, without a request. |
| `pushConfig() async throws -> PushConfig` | The storefront's push setup, no sign-in. |
| `authorizationStatus() async -> UNAuthorizationStatus` | The permission, without asking. |
| `deviceId() async throws -> String` | The id sent as `x-device-id`. |
| `setAPNSToken(_:)` | For apps with swizzling off. |
| `willPresent(_:)`, `didReceive(_:)` | For apps with their own delegate. |

`EYZFlowPushCore` (re-exported) has the plain parts, usable without Firebase:
`EYZFlowPushAPI` (the six endpoints), `PushRegistrar`, `PushOpenReporter`,
`EYZFlowPushMessage`, `PushOpenRef`, `EYZFlowPushError`, `ViewerPushState`, `PushConfig`,
and the device id stores `UserDefaultsPushDeviceIDStore` and
`MemoryPushDeviceIDStore`.

### Device id

The library sends the same `x-device-id` as the EYZFlow players, so a device
counts once: `UserDefaults.standard`, key `eyzflow.deviceId`, a UUID v4
created on first use. Pass `deviceId:` to `configure` to use your own.

### Errors

`EYZFlowPushError`: `notConfigured`, `notSignedIn` (nothing was sent),
`unauthorized` (401, not retried: get a fresh token and call again),
`noPushToken`, `permissionDenied`, `fcmTokenUnavailable`, `server(status:code:message:)`
with the API's code (`push_not_configured`, `token_required`, ...),
`invalidResponse`, `network`. Messages never include tokens.

## Troubleshooting

- **`server(400, push_not_configured)`**: the storefront has no Firebase
  service account in the dashboard's Push settings.
- **`fcmTokenUnavailable("no APNs token ...")`**: the app lacks the Push
  Notifications capability, the provisioning profile has no push
  entitlement, or the simulator cannot receive push (Xcode 14 and later on
  Apple silicon or T2 Macs can). Real delivery needs the APNs key in Firebase.
- **No notifications arrive**: check that the APNs key is uploaded to the
  same Firebase project as `GoogleService-Info.plist`, and that the bundle id
  matches.
- **`noPushToken` from `onError` at launch**: the signed-in viewer has no
  token on this device (another viewer turned notifications on, or the
  server removed it). Offer to turn notifications on, then call `enable()`.
- **`unauthorized`**: the access token provider gave an expired token. The
  library does not retry; it reads the provider again on the next call.
- **Notifications from your own code stopped showing while the app is open**:
  set your delegate before `configure`, or use
  `handlesNotificationCenter: false` and forward.

## Development

```sh
swift build
swift test
xcodebuild build -scheme EYZFlowPush -destination 'generic/platform=iOS Simulator'
```

`swift test` runs the `EYZFlowPushCore` tests on the Mac with a mocked HTTP
layer. The `EYZFlowPush` target needs iOS.

## Example

`Example/EYZFlowPushExample.xcodeproj` is a small SwiftUI app that turns
push on and off for a viewer, with a Notification Service Extension for
campaign images. Both use this package from the local folder. Open it in
Xcode, or build it without signing:

```sh
xcodebuild -project Example/EYZFlowPushExample.xcodeproj \
  -scheme EYZFlowPushExample \
  -destination 'generic/platform=iOS Simulator' \
  build CODE_SIGNING_ALLOWED=NO
```

It builds and starts without Firebase, with push off. To try push, put your
`GoogleService-Info.plist` in `Example/EYZFlowPushExample/` (git-ignored,
never committed) and set your storefront id; see
[Example/README.md](Example/README.md). The project is generated with
XcodeGen from `Example/project.yml`.

## License

MIT. See [LICENSE](LICENSE).
