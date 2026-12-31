#if os(iOS)
import SwiftUI
import UIKit

/// The choices made in Settings, read by the editor and the list.
struct Prefs: DynamicProperty {
    enum Start: String, CaseIterable { case new, last }
    enum Sort: String, CaseIterable { case edited, title }
    enum Layout: String, CaseIterable { case tiles, bar }
    enum PhotoSize: String, CaseIterable {
        case original, large, medium, small
        /// The longest side.
        var pixels: Int? {
            switch self {
            case .original: return nil
            case .large: return 2400
            case .medium: return 1600
            case .small: return 1000
            }
        }
    }

    @AppStorage("editorFace") var face = EditorStyle.Face.system
    @AppStorage("editorSize") var size = 17.0
    @AppStorage("editorSpacing") var spacing = EditorStyle.Spacing.normal
    @AppStorage("editorMargin") var margin = EditorStyle.Margin.normal
    @AppStorage("editorTitleSize") var titleSize = EditorStyle.TitleSize.normal
    @AppStorage("editorPictures") var showPictures = true
    @AppStorage("editorPictureSize") var pictureSize = EditorStyle.PictureSize.full
    @AppStorage("editorStrikeDone") var strikeDone = true
    @AppStorage("editorKeepAwake") var keepAwake = false
    @AppStorage("editorHaptics") var haptics = true

    @AppStorage("typingAutocorrect") var autocorrect = true
    @AppStorage("typingSpelling") var spelling = true
    @AppStorage("typingCapitals") var capitals = true
    @AppStorage("typingSmartPunctuation") var smartPunctuation = false
    @AppStorage("typingPredictions") var predictions = true
    @AppStorage("typingContinueLists") var continueLists = true
    @AppStorage("typingScrollHides") var scrollHidesKeyboard = false
    @AppStorage("typingBar") var storedBar = BarButton.store(BarButton.standard)

    @AppStorage("startWith") var start = Start.new
    @AppStorage("idleSeconds") var idleSeconds = 300.0        // negative: never
    @AppStorage("newNoteFolder") var newNoteFolder = ""       // "": top of the vault
    @AppStorage("newNoteKeyboard") var newNoteKeyboard = true
    @AppStorage("confirmDelete") var confirmDelete = true

    @AppStorage("listLayout") var layout = Layout.tiles
    @AppStorage("listSort") var sort = Sort.edited
    @AppStorage("listFolders") var folders = true
    @AppStorage("listPreviewLines") var previewLines = 1
    @AppStorage("listDates") var dates = true
    @AppStorage("listReversed") var reversed = false
    @AppStorage("listFavorites") var bookmarks = true
    @AppStorage("listHidden") var hiddenFolders = ""          // one per line

    @AppStorage("photoSize") var photoSize = PhotoSize.original

    @AppStorage("syncSeconds") var syncSeconds = 30.0         // 0: only when asked
    @AppStorage("syncCellular") var cellular = true
    @AppStorage("syncPull") var pullToSync = true

    var hidden: Set<String> { Set(hiddenFolders.components(separatedBy: "\n").filter { !$0.isEmpty }) }
    /// Without the notes in folders that are turned off, or in folders inside those.
    func listed(_ notes: [VaultNote]) -> [VaultNote] {
        let hidden = hidden
        guard !hidden.isEmpty else { return notes }
        return notes.filter { note in
            var folder = NoteNaming.folder(note.path)
            while !folder.isEmpty {
                if hidden.contains(folder) { return false }
                folder = NoteNaming.folder(folder)
            }
            return true
        }
    }
    /// Every choice on the settings pages, without the vault's address and login.
    static func reset() {
        let kinds = ["editor", "typing", "list", "card", "sync", "photo"], names = ["startWith", "idleSeconds", "newNoteFolder", "newNoteKeyboard", "confirmDelete"]
        for key in UserDefaults.standard.dictionaryRepresentation().keys where names.contains(key) || kinds.contains(where: { key.hasPrefix($0) }) {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    var style: EditorStyle {
        var style = EditorStyle()
        style.face = face
        style.size = size
        style.spacing = spacing
        style.margin = margin
        style.autocorrect = autocorrect
        style.spelling = spelling
        style.capitals = capitals
        style.smartPunctuation = smartPunctuation
        style.titleSize = titleSize
        style.pictureSize = pictureSize
        style.strikeDone = strikeDone
        style.haptics = haptics
        style.predictions = predictions
        style.continueLists = continueLists
        style.scrollHidesKeyboard = scrollHidesKeyboard
        style.bar = BarButton.stored(storedBar)
        return style
    }
}

extension View {
    /// Todoist Dark behind lists and forms.
    func themed() -> some View {
        scrollContentBackground(.hidden)
            .background(Color(Theme.textBackground))
            .foregroundStyle(Color(Theme.textForeground))
            .toolbarBackground(Color(Theme.textBackground), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

struct SettingsScreen: View {
    @EnvironmentObject var model: NotesModel
    @State private var resetting = false

    var body: some View {
        NavigationStack {
            SettingsPage(title: "Settings") {
                Section {
                    link("Vault", "externaldrive") { VaultSettings() }
                }
                Section {
                    link("Editor", "textformat.size") { EditorSettings() }
                    link("Typing", "keyboard") { TypingSettings() }
                    link("Keyboard bar", "rectangle.bottomthird.inset.filled") { BarSettings() }
                }
                Section {
                    link("New notes", "square.and.pencil") { NewNoteSettings() }
                    link("Notes list", "list.bullet") { ListSettings() }
                    link("Live card", "pin") { SettingsPage(title: "Live card") { LiveCardSettings() } }
                }
                Section { Button("Reset settings", role: .destructive) { resetting = true } }
            }
        }
        .tint(Color(Theme.tint))
        .task { await model.loadFolders() }
        .alert("Reset settings?", isPresented: $resetting) {
            Button("Reset", role: .destructive) { Prefs.reset(); LiveBridge.restyle() }
            Button("Cancel", role: .cancel) { }
        }
        .alert("Error", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
    }
    private func link<Page: View>(_ title: String, _ icon: String, @ViewBuilder _ page: @escaping () -> Page) -> some View {
        NavigationLink { page() } label: { Label(title, systemImage: icon) }.accessibilityIdentifier("settings." + title)
    }
}

/// The look every settings page shares. Done closes Settings from any of them.
private struct SettingsPage<Content: View>: View {
    @EnvironmentObject private var model: NotesModel
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        Form {
            Group { content }
                .listRowBackground(Color(Theme.background))
                .listRowSeparatorTint(Color(Theme.border))
        }
        .themed()
        .toggleStyle(SwitchToggleStyle(tint: Color(Theme.tintGreen)))
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.settingsOpen = false } } }
    }
}

/// A menu of plainly named choices.
private struct Choice<Value: CaseIterable & Hashable & RawRepresentable>: View where Value.RawValue == String {
    let title: String
    @Binding var selection: Value
    init(_ title: String, _ selection: Binding<Value>) { self.title = title; _selection = selection }
    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Array(Value.allCases), id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }
    }
}

private struct VaultSettings: View {
    @EnvironmentObject private var model: NotesModel
    private var prefs = Prefs()
    var body: some View {
        SettingsPage(title: "Vault") {
            Section {
                field("Address") { TextField("https://", text: $model.endpoint).keyboardType(.URL) }
                field("Username") { TextField("", text: $model.username) }
                field("Password") { SecureField("", text: $model.password) }
            }
            .multilineTextAlignment(.trailing).textInputAutocapitalization(.never).autocorrectionDisabled()
            Section {
                Picker("Sync", selection: prefs.$syncSeconds) {
                    Text("Every 30 seconds").tag(30.0)
                    Text("Every minute").tag(60.0)
                    Text("Every 5 minutes").tag(300.0)
                    Text("Every 15 minutes").tag(900.0)
                    Text("Manually").tag(0.0)
                }
                Toggle("Pull down to sync", isOn: prefs.$pullToSync)
                Toggle("Use mobile data", isOn: prefs.$cellular)
                Choice("Added photos", prefs.$photoSize)
            }
            Section {
                LabeledContent("Last synced") {
                    if let date = model.lastSync { Text(NoteNaming.when(date)) } else { Text("Never") }
                }
                if let problem = model.syncProblem { Text(problem).foregroundStyle(Color(Theme.link)) }
                Button("Sync now") {
                    model.saveSettings()
                    Task { await model.sync(asked: true) }
                }
                .disabled(model.syncing || model.config == nil)
            }
        }
    }
    /// The name is read out once, with the box it belongs to.
    private func field<Box: View>(_ name: String, @ViewBuilder _ box: () -> Box) -> some View {
        HStack(spacing: 16) {
            Text(name).accessibilityHidden(true)
            box().accessibilityLabel(name).frame(maxWidth: .infinity)
        }
    }
}

private struct EditorSettings: View {
    private var prefs = Prefs()
    var body: some View {
        SettingsPage(title: "Editor") {
            Section {
                sample
                Picker("Font", selection: prefs.$face) {
                    ForEach(EditorStyle.Face.allCases, id: \.self) { face in
                        Text("Aa").fontDesign(design(face)).accessibilityLabel(face.rawValue.capitalized).tag(face)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                HStack(spacing: 14) {
                    Text("A").font(.system(size: 13)).accessibilityHidden(true)
                    Slider(value: prefs.$size, in: 13...28, step: 1).accessibilityLabel("Text size").tint(Color(Theme.textCaret))
                    Text("A").font(.system(size: 26)).accessibilityHidden(true)
                }
                Choice("Title", prefs.$titleSize)
                Choice("Line spacing", prefs.$spacing)
                Choice("Margins", prefs.$margin)
            }
            Section {
                Toggle("Pictures", isOn: prefs.$showPictures)
                Choice("Picture size", prefs.$pictureSize).disabled(!prefs.showPictures)
            }
            Section {
                Toggle("Strike through completed items", isOn: prefs.$strikeDone)
                Toggle("Vibrate when ticking", isOn: prefs.$haptics)
                Toggle("Keep screen on", isOn: prefs.$keepAwake)
            }
        }
    }
    /// The chosen look on a real piece of note.
    private var sample: some View {
        let style = prefs.style
        return VStack(alignment: .leading, spacing: style.lineSpacing + 2) {
            Text("Weekend trip").font(Font(style.font(scale: style.titleScale, bold: true)))
            Text("Leave at 7, call the hotel first").font(Font(style.font()))
            Label { Text("Passport") } icon: { Image(systemName: "square") }.font(Font(style.font()))
            Label { Text("Charger").strikethrough(style.strikeDone) } icon: { Image(systemName: "checkmark.square.fill") }.font(Font(style.font()))
        }
        .foregroundStyle(Color(Theme.foreground))
        .padding(.vertical, 14).padding(.horizontal, style.sideMargin)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets()).listRowBackground(Color(Theme.textBackground))
        .accessibilityElement(children: .ignore).accessibilityIdentifier("settings.sample")
    }
    private func design(_ face: EditorStyle.Face) -> Font.Design {
        switch face {
        case .system: return .default
        case .serif: return .serif
        case .rounded: return .rounded
        case .mono: return .monospaced
        }
    }
}

private struct TypingSettings: View {
    private var prefs = Prefs()
    var body: some View {
        SettingsPage(title: "Typing") {
            Section {
                Toggle("Auto-correction", isOn: prefs.$autocorrect)
                Toggle("Predictive text", isOn: prefs.$predictions)
                Toggle("Check spelling", isOn: prefs.$spelling)
                Toggle("Auto-capitalization", isOn: prefs.$capitals)
                Toggle("Smart punctuation", isOn: prefs.$smartPunctuation)
            }
            Section {
                Toggle("Continue lists on Return", isOn: prefs.$continueLists)
                Toggle("Hide keyboard when scrolling", isOn: prefs.$scrollHidesKeyboard)
            }
        }
    }
}

/// Which buttons are above the keyboard, and their order.
private struct BarSettings: View {
    private var prefs = Prefs()
    private var chosen: [BarButton] { BarButton.stored(prefs.storedBar) }
    var body: some View {
        SettingsPage(title: "Keyboard bar") {
            Section {
                ForEach(chosen, id: \.self) { Label($0.title, systemImage: $0.icon) }
                    .onMove { from, to in change { $0.move(fromOffsets: from, toOffset: to) } }
                    .onDelete { offsets in change { $0.remove(atOffsets: offsets) } }
            }
            Section {
                ForEach(BarButton.allCases.filter { !chosen.contains($0) }, id: \.self) { item in
                    Button { change { $0.append(item) } } label: {
                        HStack {
                            Label(item.title, systemImage: item.icon)
                            Spacer()
                            Image(systemName: "plus.circle.fill").foregroundStyle(Color(Theme.tintGreen))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Add " + item.title)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
    }
    private func change(_ edit: (inout [BarButton]) -> Void) {
        var buttons = chosen
        edit(&buttons)
        prefs.storedBar = BarButton.store(buttons)
    }
}

private struct NewNoteSettings: View {
    @EnvironmentObject private var model: NotesModel
    private var prefs = Prefs()
    private var delays: [Double] {
        Array(Set([0, 60, 300, 900, 1800, 3600, 86400, max(prefs.idleSeconds, 0)])).sorted()
    }
    private func label(_ seconds: Double) -> String {
        if seconds == 0 { return "Immediately" }
        return Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide))
    }
    var body: some View {
        SettingsPage(title: "New notes") {
            Section {
                Picker("Start with", selection: prefs.$start) {
                    Text("New note").tag(Prefs.Start.new)
                    Text("Last note").tag(Prefs.Start.last)
                }
                Picker("New note after", selection: prefs.$idleSeconds) {
                    ForEach(delays, id: \.self) { seconds in Text(label(seconds)).tag(seconds) }
                    Text("Never").tag(-1.0)
                }
                Picker("Folder", selection: prefs.$newNoteFolder) {
                    ForEach(model.folderChoices(including: prefs.newNoteFolder), id: \.self) { folder in
                        Text(NoteNaming.folderName(folder)).tag(folder)
                    }
                }
                Toggle("Keyboard on new notes", isOn: prefs.$newNoteKeyboard)
            }
        }
    }
}

private struct ListSettings: View {
    @EnvironmentObject private var model: NotesModel
    private var prefs = Prefs()
    var body: some View {
        SettingsPage(title: "Notes list") {
            Section { Choice("Layout", prefs.$layout).accessibilityIdentifier("settings.layout") }
            Section {
                Picker("Sort by", selection: prefs.$sort) {
                    Text("Last edited").tag(Prefs.Sort.edited)
                    Text("Title").tag(Prefs.Sort.title)
                }
                Toggle("Reverse order", isOn: prefs.$reversed)
                Toggle("Group by folder", isOn: prefs.$folders)
                Toggle("Bookmarks at the top", isOn: prefs.$bookmarks)
            }
            Section {
                Picker("Preview", selection: prefs.$previewLines) {
                    Text("Off").tag(0)
                    Text("1 line").tag(1)
                    Text("2 lines").tag(2)
                    Text("3 lines").tag(3)
                }
                Toggle("Dates", isOn: prefs.$dates)
                Toggle("Confirm before deleting", isOn: prefs.$confirmDelete)
            }
            if !model.folders.isEmpty {
                Section("Folders") {
                    ForEach(model.folders, id: \.self) { folder in
                        Toggle(folder, isOn: Binding(get: { !prefs.hidden.contains(folder) }, set: { show in
                            prefs.hiddenFolders = (show ? prefs.hidden.subtracting([folder]) : prefs.hidden.union([folder])).sorted().joined(separator: "\n")
                        }))
                    }
                }
            }
        }
    }
}
#endif
