import SwiftUI

/// Edit the airport routine that When to Leave uses instead of a flat buffer, and the holiday warning.
struct RoutineEditorView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            Section {
                Toggle("Use my airport routine", isOn: $model.settings.useRoutine)
                    .sensoryFeedback(.selection, trigger: model.settings.useRoutine)
            } footer: {
                Text("When on, the total below replaces the domestic and international buffers in When to Leave.")
            }

            Section {
                step(String(localized: "Parking or drop-off"), icon: "parkingsign", value: $model.settings.routine.parking)
                step(String(localized: "Bag drop"), icon: "suitcase", value: $model.settings.routine.bagDrop)
                step(String(localized: "Security and passport control"), icon: "person.badge.shield.checkmark", value: $model.settings.routine.security)
                step(String(localized: "Lounge or food"), icon: "cup.and.saucer", value: $model.settings.routine.lounge)
                step(String(localized: "Walk to the gate"), icon: "figure.walk", value: $model.settings.routine.walkToGate)
                let totalLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
                totalLayout {
                    Text("Total at the airport").font(.headline)
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Text("\(model.settings.routine.total) min").font(.headline.monospacedDigit())
                        .contrailNumeric(value: model.settings.routine.total)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Total at the airport")
                .accessibilityValue("\(model.settings.routine.total) minutes")
            } header: {
                Text("Steps, in minutes").accessibilityAddTraits(.isHeader)
            } footer: {
                if !model.settings.useRoutine { Text("Turn on \"Use my airport routine\" to edit these steps.") }
            }
            .disabled(!model.settings.useRoutine)

            Section {
                Toggle("Warn me about public holidays", isOn: $model.settings.holidayWarnings)
            } footer: {
                Text("If your departure day or the day before is a public holiday in the departure country, Contrail adds 20 minutes. Holiday dates come from date.nager.at.")
            }
        }
        .navigationTitle("Airport routine")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ title: String, icon: String, value: Binding<Int>) -> some View {
        Stepper(value: value, in: 0...120, step: 5) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
            layout {
                Label(title, systemImage: icon)
                if !typeSize.isAccessibilitySize { Spacer() }
                Text("\(value.wrappedValue) min").monospacedDigit().foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value.wrappedValue) minutes")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value.wrappedValue = min(120, value.wrappedValue + 5)
            case .decrement: value.wrappedValue = max(0, value.wrappedValue - 5)
            @unknown default: break
            }
        }
    }
}
