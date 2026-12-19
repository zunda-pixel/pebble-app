import SwiftUI

/// Whether iOS forwards this watch's notifications to it, and the way to
/// change that. iOS asks the reader and keeps the choice; this only shows it.
struct NotificationForwardingSection: View {
    /// Nil until iOS has answered.
    var forwarding: NotificationForwarding?
    var allow: () -> Void
    var openSettings: () -> Void
    var addWatch: (() -> Void)?

    var body: some View {
        Section {
            LabeledContent("Status") {
                switch forwarding {
                case .on: Text("On")
                case .someApps: Text("Some Apps")
                case .undetermined: Text("Permission Needed")
                case .off: Text("Off")
                case .notSetUp: Text("Not Set Up")
                case .unsupportedAccessory: Text("Setup Failed")
                case .unavailable: Text("Unavailable")
                case nil: ProgressView()
                }
            }
            switch forwarding?.action {
            case .allow:
                Button("Allow Forwarding", systemImage: "bell.badge", action: allow)
            case .retry:
                Button("Try Again", systemImage: "arrow.clockwise", action: allow)
                Button("Choose Apps", systemImage: "gear", action: openSettings)
            case .chooseApps:
                Button("Choose Apps", systemImage: "gear", action: openSettings)
            case .addWatch:
                if let addWatch {
                    Button("Add Watch", systemImage: "plus", action: addWatch)
                }
            case nil:
                EmptyView()
            }
        } header: {
            Text("iPhone Notifications")
        } footer: {
            switch forwarding {
            case .notSetUp:
                Text("This watch is saved in the app. To forward notifications, add it as an accessory through iOS.")
            case .undetermined, .off:
                Text("Bluetooth can still show notifications. To reply from your watch, allow forwarding for the apps you want to use.")
            case .unsupportedAccessory:
                Text("iOS couldn’t enable notification forwarding for this watch. Make sure the watch is connected and try again. If this continues, prepare a diagnostic report in Settings.")
            case .unavailable:
                Text("iOS does not forward notifications to this watch. It needs firmware that supports it, and outside development iOS offers this only in the EU.")
            case .on, .someApps:
                Text("iOS sends the watch its notifications encrypted, and the watch shows them in place of the ones it reads over Bluetooth itself. When you reply from the watch, it offers the reply templates in Settings › Notifications.")
            case nil:
                EmptyView()
            }
        }
    }
}

#Preview("Permission Needed") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: .undetermined, allow: {}, openSettings: {})
        }
    }
}

#Preview("Off") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: .off, allow: {}, openSettings: {})
        }
    }
}

#Preview("On") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: .on, allow: {}, openSettings: {})
        }
    }
}

#Preview("Saved without an iOS accessory") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: .notSetUp, allow: {}, openSettings: {}, addWatch: {})
        }
    }
}

#Preview("Setup Failed") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: .unsupportedAccessory, allow: {}, openSettings: {})
        }
    }
}

#Preview("Unavailable") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: .unavailable, allow: {}, openSettings: {})
        }
    }
}

#Preview("Asking iOS") {
    NavigationStack {
        Form {
            NotificationForwardingSection(forwarding: nil, allow: {}, openSettings: {})
        }
    }
}
