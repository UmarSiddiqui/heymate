import SwiftUI

struct SettingsNotchPane: View {
    @ObservedObject var activityCenter: NotchActivityCenter
    @ObservedObject var navigation: SettingsNavigationModel
    @ObservedObject private var usage = NotchUsageStore.shared
    @AppStorage(NotchCompanionController.hoverOpensCardPreferenceKey) private var hoverOpensCard = true

    var body: some View {
        SettingsPage(tab: .notch, navigation: navigation) {
            SettingsSection(footer: "AI usage rings and the file shelf moved to Utilities.") {
                SettingsRow("Utilities") {
                    Button("Open Utilities") {
                        UserDefaults.standard.set(DesktopSettingsTab.utilities.rawValue, forKey: DesktopSettingsTab.storageKey)
                    }
                    .dsCapsuleButtonStyle(.quiet)
                }
            }
            SettingsSection("Behavior") {
                SettingsToggleRow(SettingsItem.hoverOpensCard.title, item: .hoverOpensCard, isOn: $hoverOpensCard)
            }
        }
    }
}

struct NotchCustomSourceForm: View {
    @ObservedObject var usage: NotchUsageStore
    @State private var name = ""
    @State private var url = ""
    @State private var token = ""
    @State private var headerName = "Authorization"
    @State private var glyph = "generic"
    @State private var percentPath = ""
    @State private var usedPath = ""
    @State private var limitPath = ""
    @State private var resetPath = ""

    private var spec: NotchCustomProviderSpec {
        NotchCustomProviderSpec(id: "custom.\(UUID().uuidString.prefix(8).lowercased())", name: name, url: url, glyph: glyph,
                                headerName: headerName, percentPath: percentPath, usedPath: usedPath,
                                limitPath: limitPath, resetPath: resetPath)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            field("Name", "My gateway", $name)
            field("Usage URL", "https://example.com/api/usage", $url)
            SecureField("Token (optional)", text: $token).textFieldStyle(.roundedBorder)
            field("Auth header", "Authorization", $headerName)
            field("Percent used path", "data.usage.percent", $percentPath)
            HStack {
                field("Or used path", "data.used", $usedPath)
                field("Limit path", "data.limit", $limitPath)
            }
            field("Reset time path (optional)", "data.resets_at", $resetPath)
            HStack {
                Picker("Logo", selection: $glyph) {
                    ForEach(NotchGlyphOutline.choices, id: \.key) { Text($0.name).tag($0.key) }
                }.frame(maxWidth: 220)
                Spacer()
                Button("Add source") {
                    usage.addCustom(spec, token: token)
                    name = ""; url = ""; token = ""; percentPath = ""; usedPath = ""; limitPath = ""; resetPath = ""; glyph = "generic"
                }
                .dsCapsuleButtonStyle(.secondary).disabled(!spec.isValid)
            }
        }
        .settingsRowInsets()
    }

    private func field(_ title: String, _ prompt: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, prompt: Text(prompt)).textFieldStyle(.roundedBorder).autocorrectionDisabled()
    }
}
