# Changelog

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
