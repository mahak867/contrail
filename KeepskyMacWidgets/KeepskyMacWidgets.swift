import WidgetKit
import SwiftUI

/// The Mac's widget extension: the trip overview from KeepskyWidgets/DesktopWidget.swift (the same widget the iPad
/// gets), on the desktop and in Notification Center. It reads the flights the Keepsky menu bar app saves.
@main
struct KeepskyMacWidgetBundle: WidgetBundle {
    var body: some Widget {
        DesktopWidget()
    }
}
