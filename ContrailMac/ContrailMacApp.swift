import SwiftUI

/// Contrail for Mac: the next flight in the menu bar, a small window with every flight, desktop widgets and
/// Notification Center alerts. Flights come from your own sync server (the same one your iPhone uses) or from a
/// lookup on this Mac with your own free AeroDataBox key.
@main
struct ContrailMacApp: App {
    @StateObject private var store = MacStore()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(store)
        } label: {
            MenuBarLabel(title: store.menuTitle)
        }
        .menuBarExtraStyle(.window)

        Window(Text(verbatim: "Contrail"), id: MacWindowID.main) {
            MainWindowView()
                .environmentObject(store)
        }
        .defaultSize(width: 880, height: 580)

        Settings {
            MacSettingsView()
                .environmentObject(store)
        }
    }
}

enum MacWindowID {
    static let main = "main"
}

struct MenuBarLabel: View {
    let title: String

    var body: some View {
        if title.isEmpty {
            Image(systemName: "airplane")
        } else {
            HStack(spacing: 4) {
                Image(systemName: "airplane")
                Text(verbatim: title)
            }
        }
    }
}
