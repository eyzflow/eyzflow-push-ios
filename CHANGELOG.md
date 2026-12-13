# Changelog

## 0.2.0 (2026-12-13)

- Opens and revenue: a tap on a campaign or journey notification is
  reported to the storefront (`POST .../push-opens`), so the campaign or
  journey gets revenue credit. Sent at once when a viewer is signed in;
  otherwise kept on the device and sent after sign-in (`signedIn()`, and at
  launch, when the app becomes active and on `enable()`), dropped after 24
  hours. A failed send is tried once more, then dropped. It never throws and
  never holds up the link.
- Journey notifications: `EYZFlowPushMessage` reads `journey_id` and
  `journey_step_id` (new `journeyId` and `journeyStepId`), so journey
  notifications show while the app is open and their taps reach `onOpen`.
  `campaignId` stays a `String` and is empty for a journey notification.
- `EYZFlowPushCore`: `EYZFlowPushAPI.reportOpen`, `PushOpenRef`,
  `PushOpenReporter` and its pending-open stores
  (`UserDefaultsPendingPushOpenStore`, `MemoryPendingPushOpenStore`).

## 0.1.0 (2026-12-12)

- First version. `EYZFlowPush` registers the FCM token of the signed-in
  viewer with an EYZFlow storefront, registers again when it rotates, sends
  the viewer's marketing consent, and removes the token with `disable()`.
- At every launch the app registers for remote notifications when the
  viewer allowed them, so Firebase always has a current APNs token.
- A changed token is registered again only for the viewer who turned
  notifications on for this device: by the app's `viewerKey`, or else by
  asking the API first (`noPushToken` to `onError` when that viewer has no
  token here). `signedOut()` stops registering without a request.
- Campaign notifications show while the app is open, and a tap calls
  `onOpen` or opens the campaign link. Other notifications go to the
  notification-center delegate the app set before `configure`.
- `EYZFlowPushNotificationService` attaches the campaign image.
- `EYZFlowPushCore`: the API client, the registrar, message parsing and the
  device id store (`UserDefaultsPushDeviceIDStore`, key `eyzflow.deviceId`,
  shared with the EYZFlow players), with names that do not clash with
  `EYZFlowPlayerCore`.
- `Example/`: an Xcode project (XcodeGen) with the example app and its
  Notification Service Extension on the local package. It builds without a
  `GoogleService-Info.plist`, with push off.
