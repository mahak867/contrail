import WidgetKit
import SwiftUI

/// The Mac's widget extension: the trip overview from ContrailWidgets/DesktopWidget.swift (the same widget the iPad
/// gets), on the desktop and in Notification Center. It reads the flights the Contrail menu bar app saves.
@main
struct ContrailMacWidgetBundle: WidgetBundle {
    var body: some Widget {
        DesktopWidget()
    }
}
