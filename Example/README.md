# EYZFlowPush example

A small SwiftUI app that turns EYZFlow push on and off for a viewer, and a
Notification Service Extension for campaign images. Only the Swift sources
are here; make the Xcode project once:

1. Xcode > File > New > Project > iOS App, SwiftUI, named
   `EYZFlowPushExample`. Delete its generated `App` and `ContentView` files
   and add `EYZFlowPushExample/ExampleApp.swift`.
2. File > Add Package Dependencies > Add Local, pick this repository's root,
   and add `EYZFlowPush` to the app target.
3. File > New > Target > Notification Service Extension. Replace its source
   with `NotificationService/NotificationService.swift` and add the
   `EYZFlowPushNotificationService` product to that target.
4. Add the Push Notifications capability to the app, your
   `GoogleService-Info.plist`, and your storefront id in `ExampleConfig`.
5. Run on a device, paste a viewer access token, and tap
   "Turn on notifications".

See the main README for the storefront's Firebase and APNs setup.
