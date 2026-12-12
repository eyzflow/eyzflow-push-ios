# EYZFlowPush example

A small SwiftUI app that turns EYZFlow push on and off for a viewer, and a
Notification Service Extension for campaign images. Both use this
repository's package from the local folder.

## Open and build

Open `EYZFlowPushExample.xcodeproj` and run the `EYZFlowPushExample` scheme.
Without signing, from the command line:

```sh
xcodebuild -project Example/EYZFlowPushExample.xcodeproj \
  -scheme EYZFlowPushExample \
  -destination 'generic/platform=iOS Simulator' \
  build CODE_SIGNING_ALLOWED=NO
```

The app builds and starts without any Firebase file; push then stays off
and the app says so.

## Turn push on

1. Put your storefront's `GoogleService-Info.plist` in
   `Example/EYZFlowPushExample/`. It is git-ignored, never commit it; a
   build phase copies it into the app when it is there. Its bundle id must
   match the app's (`com.eyzflow.push.example`, change
   `PRODUCT_BUNDLE_IDENTIFIER` in `project.yml` to use yours).
2. Set your storefront id in `ExampleConfig` (`ExampleApp.swift`).
3. Pick your team under Signing & Capabilities for both targets (or set
   `DEVELOPMENT_TEAM` in `project.yml`). The app already has the Push
   Notifications entitlement and the remote-notification background mode.
4. Run on a device, paste a viewer access token, and tap
   "Turn on notifications".

See the main README for the storefront's Firebase and APNs setup.

## Changing the project

The Xcode project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
from `project.yml`. Edit `project.yml`, then in this folder:

```sh
xcodegen generate
```

and commit `project.yml` with the regenerated `EYZFlowPushExample.xcodeproj`
and Info.plist files.
