import SwiftUI

/// Edit the airport routine that When to Leave uses instead of a flat buffer, and the holiday warning.
struct RoutineEditorView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Use my airport routine", isOn: $model.settings.useRoutine)
                    .sensoryFeedback(.selection, trigger: model.settings.useRoutine)
            } footer: {
                Text("When on, the total below replaces the domestic and international buffers in When to Leave.")
            }

            Section("Steps, in minutes") {
                step("Parking or drop-off", icon: "parkingsign", value: $model.settings.routine.parking)
                step("Bag drop", icon: "suitcase", value: $model.settings.routine.bagDrop)
                step("Security and passport control", icon: "person.badge.shield.checkmark", value: $model.settings.routine.security)
                step("Lounge or food", icon: "cup.and.saucer", value: $model.settings.routine.lounge)
                step("Walk to the gate", icon: "figure.walk", value: $model.settings.routine.walkToGate)
                HStack {
                    Text("Total at the airport").font(.headline)
                    Spacer()
                    Text("\(model.settings.routine.total) min").font(.headline.monospacedDigit())
                        .contrailNumeric(value: model.settings.routine.total)
                }
                .accessibilityElement(children: .combine)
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
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                Text("\(value.wrappedValue) min").monospacedDigit().foregroundStyle(Theme.muted)
            }
        }
        .accessibilityValue("\(value.wrappedValue) minutes")
    }
}
