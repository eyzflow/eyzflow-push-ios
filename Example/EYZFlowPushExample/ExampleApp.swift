import EYZFlowPush
import SwiftUI
import UIKit

/// A small app that turns EYZFlow push on and off for a signed-in viewer.
/// Paste a viewer access token from your storefront's sign-in to try it.
@main
struct ExampleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

/// Where the example keeps the viewer's access token. A real app reads it
/// from its sign-in and refreshes it when it expires.
final class ExampleSession: @unchecked Sendable {
    static let shared = ExampleSession()
    private let lock = NSLock()
    private var token: String?

    var accessToken: String? {
        get { lock.withLock { token } }
        set { lock.withLock { token = newValue } }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // `configure` sets up Firebase, which stops the app when it has no
        // GoogleService-Info.plist. Without the file the example still runs,
        // with push off.
        guard ExampleConfig.hasFirebaseConfig else {
            print("Push: no GoogleService-Info.plist in the app, push stays off")
            return true
        }
        EYZFlowPush.shared.configure(
            storefrontId: ExampleConfig.storefrontId,
            accessToken: { ExampleSession.shared.accessToken },
            onOpen: { message in
                // The library reports the open to the storefront either way.
                if let journeyId = message.journeyId {
                    print("Opened journey", journeyId, "step", message.journeyStepId ?? "-")
                } else {
                    print("Opened campaign", message.campaignId)
                }
                return false // let the library open the link
            },
            onError: { error in
                print("Push:", error.description)
            }
        )
        return true
    }
}

enum ExampleConfig {
    /// Your storefront id from the EYZFlow dashboard.
    static let storefrontId = "00000000-0000-0000-0000-000000000000"

    /// True when your `GoogleService-Info.plist` was copied into the app
    /// (put it in `Example/EYZFlowPushExample/`).
    static var hasFirebaseConfig: Bool {
        Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil
    }
}

struct ContentView: View {
    @State private var token = ""
    @State private var marketing = false
    @State private var status = ExampleConfig.hasFirebaseConfig
        ? "Not enabled"
        : "Add GoogleService-Info.plist to turn push on"

    var body: some View {
        NavigationView {
            Form {
                Section("Viewer") {
                    SecureField("Access token", text: $token)
                        .textInputAutocapitalization(.never)
                        .onChange(of: token) { value in
                            ExampleSession.shared.accessToken = value.isEmpty ? nil : value
                            // Opens tapped while signed out go out now.
                            if !value.isEmpty, ExampleConfig.hasFirebaseConfig {
                                Task { await EYZFlowPush.shared.signedIn() }
                            }
                        }
                }
                Section("Notifications") {
                    Button("Turn on notifications") { run { try await EYZFlowPush.shared.enable() } }
                    // Only the viewer's own change sends their answer.
                    Toggle("Get news and offers as notifications", isOn: Binding(
                        get: { marketing },
                        set: { value in
                            marketing = value
                            run { try await EYZFlowPush.shared.setConsent(value) }
                        }
                    ))
                    Button("Refresh state") { run { try await EYZFlowPush.shared.state() } }
                    Button("Turn off notifications", role: .destructive) {
                        run {
                            try await EYZFlowPush.shared.disable()
                            return nil
                        }
                    }
                }
                Section("Status") {
                    Text(status)
                }
            }
            .navigationTitle("EYZFlowPush")
        }
    }

    private func run(_ action: @escaping () async throws -> ViewerPushState?) {
        Task { @MainActor in
            do {
                if let state = try await action() {
                    status = "Registered: \(state.registered), news and offers: \(state.marketingOptIn)"
                    marketing = state.marketingOptIn
                } else {
                    status = "Turned off"
                }
            } catch let error as EYZFlowPushError {
                status = error.description
            } catch {
                status = error.localizedDescription
            }
        }
    }
}
