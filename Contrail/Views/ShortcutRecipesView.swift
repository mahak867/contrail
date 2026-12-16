import AppIntents
import SwiftUI

/// Step-by-step Shortcuts automations built from Contrail's actions. Contrail can't create an automation itself (iOS
/// only lets people make those in the Shortcuts app), so each recipe lists the steps and opens Shortcuts.
struct ShortcutRecipesView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Contrail's actions work in the Shortcuts app and with Siri. These recipes chain them into automations that run on their own.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                    SiriTipView(intent: HasMyFlightLandedIntent())
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            ForEach(ShortcutRecipe.all) { recipe in
                Section {
                    RecipeCard(recipe: recipe)
                }
            }
            Section {
                Button {
                    openURL(ShortcutRecipe.shortcutsAppURL)
                } label: {
                    Label("Open the Shortcuts app", systemImage: "square.on.square")
                }
                ShortcutsLink()
                    .shortcutsLinkStyle(.automaticOutline)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            } footer: {
                Text("In Shortcuts, tap Automation, then the plus button, and follow the steps above. Automations run on this iPhone only.")
            }
        }
        .navigationTitle("Shortcut recipes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}

/// One recipe: what it does, when it runs and each step.
private struct RecipeCard: View {
    let recipe: ShortcutRecipe

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: recipe.symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.route)
                    .frame(width: 36, height: 36)
                    .background(Theme.route.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(recipe.title).font(.headline)
                    Text(recipe.summary).font(.subheadline).foregroundStyle(Theme.muted)
                }
            }
            Label {
                Text(recipe.trigger).font(.subheadline.weight(.semibold))
            } icon: {
                Image(systemName: "bolt.fill").foregroundStyle(Theme.warn)
            }
            .accessibilityLabel(Text("When: \(recipe.trigger)"))
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(recipe.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(i + 1, format: .number)
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(Theme.sky)
                            .frame(width: 22, height: 22)
                            .background(Theme.sky.opacity(0.14), in: Circle())
                            .accessibilityHidden(true)
                        Text(step).font(.subheadline)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Step \(i + 1): \(step)"))
                }
            }
            if let note = recipe.note {
                Text(note).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 6)
    }
}

/// The automations Contrail suggests. Pure data, so the tests check every recipe names an action that exists.
struct ShortcutRecipe: Identifiable, Equatable {
    var id: String
    var symbol: String
    var title: String
    var summary: String
    var trigger: String
    var steps: [String]
    var note: String?
    /// Titles of the Contrail actions the steps use, as they appear in Shortcuts.
    var actions: [String]

    /// Opens the Shortcuts app (its Automation tab is one tap away).
    static let shortcutsAppURL = URL(string: "shortcuts://")!

    static var all: [ShortcutRecipe] { [textWhenLanded, gateAtAirport, muteOnBoard, importFromMail] }

    static var textWhenLanded: ShortcutRecipe {
        ShortcutRecipe(
            id: "landed-text",
            symbol: "message.fill",
            title: String(localized: "Text someone when you land"),
            summary: String(localized: "Turning off Airplane Mode after a flight sends your arrival to family, with the city and the local time."),
            trigger: String(localized: "When Airplane Mode is turned off"),
            steps: [
                String(localized: "Choose Run Immediately, so it doesn't ask first."),
                String(localized: "Add Contrail's Get recently landed flight. Keep Within hours at 3."),
                String(localized: "Add If, and set it to Flight has any value."),
                String(localized: "Inside If, add Send Message. Write “Landed in”, then insert Flight › To city, “at”, and Flight › Arrival local time."),
                String(localized: "Choose who gets it, and end the If.")
            ],
            note: String(localized: "Nothing is sent when no flight of yours landed in the last 3 hours, so switching Airplane Mode off at home stays quiet."),
            actions: ["Get recently landed flight"])
    }

    static var gateAtAirport: ShortcutRecipe {
        ShortcutRecipe(
            id: "airport-gate",
            symbol: "door.right.hand.open",
            title: String(localized: "Show your gate at the airport"),
            summary: String(localized: "Arriving at the airport shows your next flight's gate and terminal."),
            trigger: String(localized: "When I arrive at your airport"),
            steps: [
                String(localized: "Pick the airport as the location."),
                String(localized: "Add Contrail's Get upcoming flights, and set Up to 1."),
                String(localized: "Add Contrail's What's my gate."),
                String(localized: "Add Show Result, or Speak Text for AirPods.")
            ],
            note: String(localized: "Make one automation for each airport you fly from often."),
            actions: ["Get upcoming flights", "What's my gate"])
    }

    static var muteOnBoard: ShortcutRecipe {
        ShortcutRecipe(
            id: "travel-focus-quiet",
            symbol: "bell.slash.fill",
            title: String(localized: "Quiet alerts after boarding"),
            summary: String(localized: "Turning on a Focus you use on planes mutes your current flight. Cancellations and diversions still get through."),
            trigger: String(localized: "When a Focus you choose turns on"),
            steps: [
                String(localized: "Pick the Focus, for example a Travel Focus."),
                String(localized: "Add Contrail's Mute alerts for a flight. Leave Flight empty to use your current one, and keep Alerts at Muted."),
                String(localized: "Make a second automation for when the Focus turns off, with Alerts set to All alerts.")
            ],
            note: nil,
            actions: ["Mute alerts for a flight"])
    }

    static var importFromMail: ShortcutRecipe {
        ShortcutRecipe(
            id: "import-mail",
            symbol: "envelope.fill",
            title: String(localized: "Add flights from a booking email"),
            summary: String(localized: "Share a confirmation email to the shortcut and Contrail adds every flight it finds."),
            trigger: String(localized: "From the Share Sheet"),
            steps: [
                String(localized: "Make a new shortcut and turn on Show in Share Sheet."),
                String(localized: "Add Contrail's Import flights from text, using the Shortcut Input."),
                String(localized: "In Mail, open the booking, tap Share and pick the shortcut.")
            ],
            note: String(localized: "The text is read on this iPhone. Nothing is sent to a server."),
            actions: ["Import flights from text"])
    }
}

#Preview {
    NavigationStack { ShortcutRecipesView() }
}
