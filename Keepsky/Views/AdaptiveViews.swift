import SwiftUI

// MARK: - Picking a flight in the list

/// Set by the iPad layout, where the list and the open flight show side by side: tapping a row picks the flight
/// instead of pushing its details over the list.
struct FlightPicker {
    var selected: UUID?
    var pick: (UUID) -> Void
}

private struct FlightPickerKey: EnvironmentKey { static let defaultValue: FlightPicker? = nil }

extension EnvironmentValues {
    var flightPicker: FlightPicker? {
        get { self[FlightPickerKey.self] }
        set { self[FlightPickerKey.self] = newValue }
    }
}

/// A row that opens a flight: a navigation link on iPhone, a selectable row beside the open flight on iPad.
struct FlightLink<Label: View>: View {
    @Environment(\.flightPicker) private var picker
    @Environment(\.openFlight) private var openFlight
    var id: UUID
    @ViewBuilder var label: Label

    var body: some View {
        if let picker {
            let selected = picker.selected == id
            Button { picker.pick(id) } label: {
                label
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .rowHover()
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
        } else if let openFlight {
            // Through the window (FlightOpening.swift).
            Button { openFlight(id) } label: {
                label
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .rowHover()
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink(value: id) { label.rowHover() }
        }
    }
}

extension FlightPicker {
    /// Background for a row in the list: a soft route tint on the open flight.
    func rowBackground(_ id: UUID) -> Color {
        selected == id ? Theme.route.opacity(0.16) : Color.clear
    }
}

// MARK: - Pointer and width

extension View {
    /// A rounded highlight under the pointer on iPad and Mac. Does nothing on touch.
    func rowHover() -> some View {
        contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .hoverEffect(.highlight)
    }

    /// Keeps cards and stacks to a readable width, centred, on wide iPad and Mac windows. A no-op on iPhone, which is
    /// narrower than the limit.
    func readableWidth() -> some View {
        frame(maxWidth: AdaptiveLayout.readableWidth)
            .frame(maxWidth: .infinity)
    }

    /// For a whole list or form: narrows it to the readable width and paints the space beside it.
    func readableList(background: Color) -> some View {
        frame(maxWidth: AdaptiveLayout.readableWidth)
            .frame(maxWidth: .infinity)
            .background(background.ignoresSafeArea())
    }
}

/// A full-width list keeps to the readable width in the split view. The iPhone shell's sheet is never that wide, and
/// is left exactly as it was.
struct SplitReadableWidth: ViewModifier {
    var isShell: Bool
    var background: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if isShell {
            content
        } else {
            content.readableList(background: background)
        }
    }
}

// MARK: - Keyboard commands

/// Command-N, Command-F and Command-R. They show in the iPad shortcut overlay (hold Command) and the Mac menu bar,
/// and the screen on show carries them out (`AppModel.pendingCommand`).
struct KeepskyCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            button(.addFlight)
        }
        CommandMenu("Flights") {
            button(.find)
            button(.refresh)
        }
    }

    private func button(_ command: AppCommand) -> some View {
        Button {
            Task { @MainActor in model.pendingCommand = command }
        } label: {
            Label(command.title, systemImage: command.symbol)
        }
        .keyboardShortcut(KeyEquivalent(command.key), modifiers: .command)
    }
}
