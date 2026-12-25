import Foundation

#if os(iOS)
import SwiftUI
import ActivityKit
import UIKit
import PhotosUI
import UniformTypeIdentifiers

@main
struct LivePinApp: App {
    var body: some Scene {
        WindowGroup { ContentView().preferredColorScheme(.dark) }
    }
}

enum Palette {
    static let ink = Color(red: 0.043, green: 0.051, blue: 0.078)
    static let field = Color(red: 0.133, green: 0.149, blue: 0.204)
    static let text = Color(red: 0.945, green: 0.949, blue: 0.965)
    static let muted = Color(red: 0.620, green: 0.643, blue: 0.718)
    static let amber = Color(red: 1.0, green: 0.624, blue: 0.102)
    static let red = Color(red: 1.0, green: 0.42, blue: 0.40)
}

struct ContentView: View {
    static let libraryURL = PinStore.url
    @State private var library: PinLibrary?
    @State private var activeIDs: Set<String> = []
    private var pins: [Pinned] { library?.notes ?? [] }
    @State private var expanded: String?
    @State private var pinToEdit: Pinned?
    @State private var allowed = true
    @State private var note = ""
    @State private var message: String?
    @State private var showSettings = false
    @State private var focusAfterSettings = false
    @AppStorage("cardSize") private var cardSize = CardSize.standard.rawValue
    @AppStorage("centered") private var centered = false
    @AppStorage("theme") private var theme = CardTheme.midnight.rawValue
    @State private var editing = false
    @State private var photo: Data?            // thumbnail JPEG attached to the next pin
    @State private var pickedPhoto: PhotosPickerItem?

    static let demoOff = ProcessInfo.processInfo.arguments.contains("-demoOff")

    var ready: Bool { library != nil && (photo != nil || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
    static let cardPreview = ProcessInfo.processInfo.arguments.contains("-cardPreview")

    var body: some View {
        // Scroll only when the content doesn't fit (many pins or very large text).
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollDismissesKeyboard(.interactively)
        }
        // Taps on empty background close the keyboard; the note field gets its own taps.
        .background(Palette.ink.ignoresSafeArea().onTapGesture { editing = false })
        .onAppear(perform: launch)
        .sheet(isPresented: $showSettings, onDismiss: {
            if focusAfterSettings {
                focusAfterSettings = false
                editing = true
            }
        }) {
            SettingsView(cardSize: $cardSize, centered: $centered, theme: $theme)
                .presentationDetents([.fraction(0.72), .large])
        }
        .sheet(item: $pinToEdit) { pin in
            PinEditor(pin: pin, theme: CardTheme(stored: theme), size: CardSize(stored: cardSize), centered: centered) { text in
                await saveEdit(id: pin.id, text: text)
            }
        }
        .onChange(of: cardSize) { _ in restyle() }
        .onChange(of: centered) { _ in restyle() }
        .onChange(of: theme) { _ in restyle() }
        .onChange(of: pickedPhoto) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let thumb = PinImage.thumbnail(data) {
                    await MainActor.run { photo = thumb }
                }
                await MainActor.run { pickedPhoto = nil }
            }
        }
        .onOpenURL(perform: open)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: PinStore.changed)) { _ in refresh() }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("LivePin").font(.largeTitle.bold()).foregroundColor(Palette.text)
                Spacer()
                Button { showSettings = true } label: {
                    Image(systemName: "textformat.size").font(.title3.weight(.semibold))
                        .foregroundColor(Palette.text).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Lock Screen text settings")
            }
            if !allowed {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Label("Live Activities are off. Turn on in Settings", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold)).foregroundColor(Palette.red)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            if Self.cardPreview, let pin = pins.first {   // screenshot hook: Lock Screen card and expanded island
                PinCard(text: pin.body, size: CardSize(stored: cardSize), centered: centered,
                        theme: CardTheme(stored: theme), image: PinImage.load(pin.image))
                    .frame(maxHeight: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                IslandNote(text: pin.body, tick: .none)
                    .padding(.horizontal, 14).padding(.top, 44).padding(.bottom, 14)
                    .frame(maxHeight: 160, alignment: .top)
                    .background(Color.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
            }
            composer
            if let message {
                Text(message).font(.footnote).foregroundColor(Palette.red)
            }
            if !pins.isEmpty { pinnedList }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var composer: some View {
        VStack(spacing: 10) {
            NoteCard(text: $note, focused: $editing, theme: CardTheme(stored: theme), size: CardSize(stored: cardSize),
                     centered: centered, onPasteImage: { data in
                if let thumb = PinImage.thumbnail(data) { photo = thumb }
            }) {
                if let photo, let image = UIImage(data: photo) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            Button { self.photo = nil } label: {
                                Image(systemName: "xmark.circle.fill").font(.title3)
                                    .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.7))
                                    .frame(width: 44, height: 44)
                            }
                            .offset(x: 14, y: -14)
                            .accessibilityLabel("Remove photo")
                        }
                        .padding(10)
                }
            }
            .frame(height: 160)

            HStack(spacing: 10) {
                Button(action: pinFromField) {
                    Label("Pin", systemImage: "pin.fill")
                        .font(.headline).foregroundColor(ready ? Palette.ink : Palette.muted)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(ready ? Palette.amber : Palette.field))
                }
                .disabled(!ready)
                PhotosPicker(selection: $pickedPhoto, matching: .images) {
                    Image(systemName: "photo").font(.title3.weight(.semibold))
                        .foregroundColor(Palette.text)
                        .frame(width: 56, height: 50)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.field))
                }
                .accessibilityLabel("Add a photo")
            }
        }
    }

    var pinnedList: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Pinned").font(.headline).foregroundColor(Palette.text)
                Spacer()
                if pins.count > 1 {
                    Button("Unpin all", action: unpinAll)
                        .font(.subheadline.weight(.semibold)).foregroundColor(Palette.red)
                        .frame(minHeight: 44)
                }
            }
            ForEach(pins) { pin in
                let open = expanded == pin.id
                HStack(alignment: .top, spacing: 10) {
                    if let image = PinImage.load(pin.image) {
                        Image(uiImage: image).resizable().scaledToFill()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(.top, 6)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "pin.fill").foregroundColor(Palette.amber).padding(.top, 12)
                            .accessibilityHidden(true)
                    }
                    NoteLines(text: pin.body.isEmpty ? " " : pin.body, points: 16, ink: Palette.text, accent: Palette.amber,
                              tick: .action { line in toggle(pin.id, line: line) }, limit: open ? nil : 4)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .onTapGesture { openEditor(pin) }
                        .accessibilityAddTraits(.isButton)
                    if allowed && !activeIDs.contains(pin.id) {
                        Button { showOnLockScreen(pin) } label: {
                            Image(systemName: "pin").foregroundColor(Palette.amber)
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Pin \(Pin.label(pin.body)) on Lock Screen")
                    }
                    Button { unpin(pin.id) } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2).foregroundColor(Palette.muted)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Unpin \(Pin.label(pin.body))")
                }
                .padding(.leading, 14).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.field))
            }
        }
    }

    // MARK: Actions

    func launch() {
        let args = ProcessInfo.processInfo.arguments
        refresh()
        if args.contains("-demoText") { note = "Trip\nSeat 12A, car 5" }
        if let i = args.firstIndex(of: "-size"), i + 1 < args.count, let n = Int(args[i + 1]) { cardSize = n }
        if args.contains("-center") { centered = true }
        if let i = args.firstIndex(of: "-theme"), i + 1 < args.count, let n = Int(args[i + 1]) { theme = n }
        if args.contains("-demoPaste") { note = "Trip\nSeat 12A, car 5\nPlatform 3, departs 18:40" }
        if args.contains("-demoSettings") { showSettings = true }
        if args.contains("-demoImage") {
            let sample = Self.sampleImage()
            pin("Parking\nLevel B2, spot 41\nNear the lifts", image: PinImage.save(sample))
            photo = PinImage.thumbnail(sample)
            note = "Gate\nB14 boards 18:40"
        }
        if args.contains("-demoCheck") {
            pin("Packing\n- [ ] Passport\n- [x] Charger\n- [ ] Running shoes")
            note = "Groceries\n- [x] Milk\n- [ ] Eggs\n- [ ] Bread"
        }
        if args.contains("-demoFit") {   // a long checklist must shrink, never cut off
            pin("Weekend\n- [ ] Passport and tickets\n- [x] Phone charger and adapter\n- [ ] Running shoes\n- [ ] Sunglasses\n- [ ] Book for the flight\n- [x] Snacks\n- [ ] Car keys\nCall the hotel about late check-in")
        }
        if args.contains("-testEditor") {
            var value = "A\n- [ ] Milk\n- [x] Eggs\n- [ ] Tea"
            let field = NoteField(text: Binding(get: { value }, set: { value = $0 }), focused: .constant(false))
            let coordinator = field.makeCoordinator()
            let view = UITextView()
            view.attributedText = NoteField.styled(value, NoteStyle())
            precondition(view.textStorage.attribute(.strikethroughStyle, at: 4, effectiveRange: nil) == nil)
            precondition(view.textStorage.attribute(.strikethroughStyle, at: 11, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
            precondition(view.textStorage.attribute(.strikethroughStyle, at: 9, effectiveRange: nil) == nil)
            coordinator.view = view
            func back(_ at: Int) {
                let range = NSRange(location: at, length: 1)
                if coordinator.textView(view, shouldChangeTextIn: range, replacementText: "") {
                    view.textStorage.deleteCharacters(in: range)
                    coordinator.changed(view)
                }
            }
            // "A\n" + box(2) space(3) "Milk" "\n"(8) box(9) space(10) "Eggs" "\n"(15) box(16) space(17) "Tea"
            back(3)
            precondition(value == "A\nMilk\n- [x] Eggs\n- [ ] Tea", value)       // backspace at item start
            back(7)
            precondition(value == "A\nMilk\nEggs\n- [ ] Tea", value)             // the box itself
            back(11)
            precondition(value == "A\nMilk\nEggsTea", value)                      // joining lines drops the box
            back(10)
            precondition(value == "A\nMilk\nEggTea", value)                       // plain text unaffected
            precondition(NoteField.plain(NoteField.styled("x\n- [ ] y", NoteStyle())) == "x\n- [ ] y")
            testMarker("livepin-editor-passed")
        }
        if args.contains("-testToggle") {
            Task { @MainActor in
                precondition(pin("Shop\n- [ ] Milk\n[x] Eggs"))
                let id = pins.first!.id
                precondition(pins.first!.body == "Shop\n- [ ] Milk\n- [x] Eggs")
                func tick(_ line: Int, _ done: Bool) async {
                    let intent = ToggleItemIntent(note: id, line: line, done: done)
                    try! await intent.perform()
                }
                await tick(1, true)
                await tick(1, true)    // repeated tap with the same state: no flip back
                await tick(2, false)
                await tick(0, true)    // not an item: no change
                let saved = try! PinLibrary.load(from: Self.libraryURL).notes.first { $0.id == id }!
                precondition(saved.body == "Shop\n- [x] Milk\n- [ ] Eggs", saved.body)
                try? await Task.sleep(nanoseconds: 500_000_000)
                precondition(pins.first { $0.id == id }?.body == saved.body)
                let activity = Activity<PinAttributes>.activities.first { $0.attributes.noteID == id }!
                precondition(activity.content.state.body == saved.body && activity.content.state.title == "")
                testMarker("livepin-toggle-passed")
            }
        }
        if args.contains("-autopin") {
            pin("Shopping\nMilk, eggs, bread")
            pin("Trip\nSeat 12A, car 5")
            pin("Parking\nLevel B2, spot 41")
        }
        // Test hook: run a link without the system "Open in LivePin?" prompt.
        if args.contains("-focus") { editing = true }
        if args.contains("-demoLong") {
            pin("Packing list\nPassport and tickets\nPhone charger and adapter\nRunning shoes\nSunglasses\nBook for the flight\nSnacks")
            expanded = pins.first?.id
        }
        if args.contains("-demoEdit") {
            pin("Trip\nSeat 12A, car 5")
            pin("Groceries\n- [x] Milk\n- [ ] Eggs\n- [ ] Bread")
            if let pin = pins.first(where: { $0.body.hasPrefix("Groceries") }) { openEditor(pin) }
        }
        if args.contains("-testEdit") {
            Task { @MainActor in
                let image = PinImage.save(Self.sampleImage())!
                let source = URL(string: "obsidian://open?vault=Test")!
                precondition(pin("Before\nOriginal", source: source, image: image))
                let id = pins.first(where: { $0.image == image })!.id
                let error = await saveEdit(id: id, text: "After\nUpdated note")
                precondition(error == nil, error ?? "")
                if #available(iOS 16.1, *) {
                    let activity = Activity<PinAttributes>.activities.first(where: { $0.attributes.noteID == id })!
                    precondition(activity.attributes.source == source.absoluteString && activity.attributes.image == image)
                }
                let file = URL.documentsDirectory.appendingPathComponent("livepin-edit-passed")
                try! "PASS".write(to: file, atomically: true, encoding: .utf8)
            }
        }
        if args.contains("-testSaveBeforeUpgrade") {
            Task { @MainActor in
                guard #available(iOS 16.1, *) else { preconditionFailure() }
                let image = PinImage.save(Self.sampleImage())!
                let source = "obsidian://open?vault=Test"
                let legacy = try! Activity<PinAttributes>.request(
                    attributes: PinAttributes(title: "Legacy", pinnedAt: Date(), source: source, image: image),
                    contentState: PinContent(body: "Original"))
                refresh()
                precondition(pins.contains { $0.id == legacy.id && $0.body == "Original" })
                await legacy.end(using: nil, dismissalPolicy: .immediate)
                refresh()
                let error = await saveEdit(id: legacy.id, text: "Trip\nSeat 14A")
                precondition(error == nil, error ?? "")
                precondition(pin("Packing\nTickets"))
                for activity in Activity<PinAttributes>.activities {
                    await activity.end(using: nil, dismissalPolicy: .immediate)
                }
                refresh()
                precondition(activeIDs.isEmpty)
                testMarker("livepin-before-upgrade")
            }
        }
        if args.contains("-testReadAfterUpgrade") {
            let trip = pins.first { $0.body == "Trip\nSeat 14A" }
            precondition(trip?.title == "" && trip?.source == "obsidian://open?vault=Test")
            precondition(PinImage.load(trip?.image) != nil)
            precondition(pins.contains { $0.title == "" && $0.body == "Packing\nTickets" })
            precondition(activeIDs.isEmpty)
            testMarker("livepin-after-upgrade")
        }
        if let i = args.firstIndex(of: "-link"), i + 1 < args.count, let url = URL(string: args[i + 1]) { open(url) }
    }

    func testMarker(_ name: String) {
        try! "PASS".write(to: URL.documentsDirectory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func refresh() {
        guard #available(iOS 16.1, *) else { allowed = false; return }
        allowed = ActivityAuthorizationInfo().areActivitiesEnabled && !Self.demoOff
        let activities = Activity<PinAttributes>.activities
        activeIDs = Set(activities.filter { $0.activityState == .active }.map { $0.attributes.noteID ?? $0.id })
        do {
            var saved = try PinLibrary.load(from: Self.libraryURL)
            let legacy = activities.reversed().filter { $0.attributes.noteID == nil }.map {
                Pinned(id: $0.id, title: $0.contentState.title ?? $0.attributes.title,
                       body: $0.contentState.body, image: $0.attributes.image, source: $0.attributes.source)
            }
            if saved.importLegacy(legacy) { try saved.save(to: Self.libraryURL) }
            library = saved
        } catch {
            library = nil
            message = "Couldn't open saved notes: \(error.localizedDescription)"
        }
    }

    func save(_ updated: PinLibrary) throws {
        try updated.save(to: Self.libraryURL)
        library = updated
    }

    /// Screenshot hook: a colourful test photo.
    static func sampleImage() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400)).jpegData(withCompressionQuality: 0.9) { context in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 600, y: 400), options: [])
            UIColor.white.setFill()
            UIBezierPath(ovalIn: CGRect(x: 220, y: 120, width: 160, height: 160)).fill()
        }
    }

    /// Handle links from Shortcuts, the share sheet, Obsidian, and Live Activities.
    func open(_ url: URL) {
        guard let link = Pin.link(url) else { return }
        switch link.action {
        case .compose:
            if showSettings {
                focusAfterSettings = true
                showSettings = false
            } else {
                editing = true
            }
        case .pin(let text, let attachment):
            var image: String?
            switch attachment {
            case .file(let name): image = PinImage.url(name).map { FileManager.default.fileExists(atPath: $0.path) } == true ? name : nil
            case .data(let data): image = PinImage.save(data)
            case nil: break
            }
            pin(text, source: link.back, image: image)
        case .unpin(let source):
            if let source { unpin(source: source) } else { unpinAll() }
        case .go(let target): UIApplication.shared.open(target)
        case .show(let id): expanded = id
        }
        if let back = link.back {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { UIApplication.shared.open(back) }
        }
    }

    func pinFromField() {
        editing = false
        let image = photo.flatMap(PinImage.save)
        if photo != nil && image == nil { message = "Couldn't save photo."; return }
        if pin(note, image: image) { note = ""; photo = nil }
    }

    func openEditor(_ pin: Pinned) {
        editing = false
        pinToEdit = pin
    }

    @MainActor
    func saveEdit(id: String, text: String) async -> String? {
        guard var updated = library, let index = updated.notes.firstIndex(where: { $0.id == id }) else {
            return "Couldn't find this saved note."
        }
        let body = Pin.clean(text)
        updated.notes[index].title = ""
        updated.notes[index].body = body
        do { try save(updated) } catch { return "Couldn't save changes: \(error.localizedDescription)" }
        if #available(iOS 16.1, *) {
            for activity in Activity<PinAttributes>.activities where (activity.attributes.noteID ?? activity.id) == id && activity.activityState == .active {
                var state = activity.contentState
                state.title = ""
                state.body = body
                if let encoded = try? JSONEncoder().encode(state), encoded.count <= 4096 {
                    await activity.update(using: state)
                } else {
                    message = "Note saved, but it's too large for the Lock Screen."
                }
            }
        }
        return nil
    }

    @discardableResult
    func pin(_ text: String, source: URL? = nil, image: String? = nil) -> Bool {
        if library == nil { refresh() }
        guard var updated = library else { return false }
        let body = Pin.clean(text)
        let replaced = source.map { url in updated.notes.filter { $0.source == url.absoluteString } } ?? []
        let oldIDs = Set(replaced.map(\.id))
        let saved = Pinned(id: UUID().uuidString, title: "", body: body, image: image, source: source?.absoluteString)
        updated.notes.removeAll { oldIDs.contains($0.id) }
        updated.notes.insert(saved, at: 0)
        do {
            try save(updated)
        } catch {
            message = "Couldn't save note: \(error.localizedDescription)"
            return false
        }
        message = nil
        endActivities(for: oldIDs, removedImages: replaced.compactMap(\.image))
        if allowed { showOnLockScreen(saved) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        return true
    }

    func showOnLockScreen(_ pin: Pinned) {
        guard #available(iOS 16.1, *), !activeIDs.contains(pin.id) else { return }
        do {
            _ = try Activity<PinAttributes>.request(
                attributes: PinAttributes(title: "", pinnedAt: Date(), source: pin.source, image: pin.image, noteID: pin.id),
                contentState: PinAttributes.ContentState(body: pin.body, size: cardSize, centered: centered, theme: theme))
            activeIDs.insert(pin.id)
            message = nil
        } catch {
            message = "Note saved, but couldn't pin to the Lock Screen: \(error.localizedDescription)"
        }
    }

    /// Applies the text settings to notes already on the Lock Screen.
    func restyle() {
        guard #available(iOS 16.1, *) else { return }
        let size = cardSize, center = centered, colors = theme
        Task {
            for activity in Activity<PinAttributes>.activities where activity.activityState == .active {
                var state = activity.contentState
                state.size = size
                state.centered = center
                state.theme = colors
                await activity.update(using: state)
            }
        }
    }

    func toggle(_ id: String, line: Int) {
        Task { @MainActor in
            do { try await PinStore.toggle(id: id, line: line) }
            catch { message = "Couldn't save changes: \(error.localizedDescription)" }
        }
    }

    func unpin(_ id: String) {
        removeNotes { $0.id == id }
    }

    func unpin(source: String) {
        removeNotes { $0.source == source }
    }

    func unpinAll() {
        removeNotes { _ in true }
    }

    func removeNotes(where matches: (Pinned) -> Bool) {
        if library == nil { refresh() }
        guard var updated = library else { return }
        let removed = updated.notes.filter(matches)
        guard !removed.isEmpty else { return }
        let ids = Set(removed.map(\.id))
        updated.notes.removeAll { ids.contains($0.id) }
        do {
            try save(updated)
            endActivities(for: ids, removedImages: removed.compactMap(\.image))
        } catch {
            message = "Couldn't remove notes: \(error.localizedDescription)"
        }
    }

    func endActivities(for ids: Set<String>, removedImages: [String]) {
        guard #available(iOS 16.1, *) else { return }
        activeIDs.subtract(ids)
        let activities = Activity<PinAttributes>.activities.filter { ids.contains($0.attributes.noteID ?? $0.id) }
        Task { @MainActor in
            for activity in activities {
                await activity.end(using: nil, dismissalPolicy: .immediate)
            }
            guard let library else { return }
            for image in Set(removedImages).subtracting(library.notes.compactMap(\.image)) {
                PinImage.delete(image)
            }
        }
    }
}
private struct PinEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var focused = false
    @State private var saving = false
    @State private var error: String?
    let pin: Pinned
    let theme: CardTheme
    let size: CardSize
    let centered: Bool
    let save: @MainActor (String) async -> String?

    init(pin: Pinned, theme: CardTheme, size: CardSize, centered: Bool, save: @escaping @MainActor (String) async -> String?) {
        self.pin = pin
        self.theme = theme
        self.size = size
        self.centered = centered
        self.save = save
        _text = State(initialValue: pin.body)
    }

    var body: some View {
        let ready = pin.image != nil || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Cancel")
                .disabled(saving)
                Spacer()
                Button {
                    saving = true
                    focused = false
                    Task { @MainActor in
                        error = await save(text)
                        saving = false
                        if error == nil { dismiss() }
                    }
                } label: {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                        .frame(width: 44, height: 44)
                }
                .tint(Palette.amber)
                .accessibilityLabel("Save")
                .disabled(!ready || saving)
            }
            NoteCard(text: $text, focused: $focused, theme: theme, size: size, centered: centered) {
                if let image = PinImage.load(pin.image) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: 76, height: 76)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(14)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 160, maxHeight: 320)
            .disabled(saving)
            Spacer(minLength: 0)
            if let error { Text(error).font(.footnote).foregroundColor(Palette.red) }
        }
        .foregroundStyle(Palette.text)
        .padding(20)
        .background(Palette.ink.ignoresSafeArea())
        .interactiveDismissDisabled(saving)
    }
}

struct SettingsView: View {
    @Binding var cardSize: Int
    @Binding var centered: Bool
    @Binding var theme: Int
    @Environment(\.dismiss) private var dismiss

    var size: CardSize { CardSize(stored: cardSize) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Lock Screen text").font(.title3.bold()).foregroundColor(Palette.text)
                Spacer()
                Button("Done") { dismiss() }.font(.headline).foregroundColor(Palette.amber).frame(minHeight: 44)
            }
            PinCard(text: "Trip\n- [x] Seat 12A, car 5\n- [ ] Platform 3, departs 18:40",
                    size: size, centered: centered, theme: CardTheme(stored: theme))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityHidden(true)
            HStack(spacing: 12) {
                Button { cardSize = max(cardSize - 1, 0) } label: {
                    Image(systemName: "textformat.size.smaller").frame(width: 52, height: 44)
                }
                .disabled(size == .small)
                .accessibilityLabel("Smaller text")
                Text(size.name).font(.headline).foregroundColor(Palette.text).frame(maxWidth: .infinity)
                Button { cardSize = min(cardSize + 1, CardSize.allCases.count - 1) } label: {
                    Image(systemName: "textformat.size.larger").frame(width: 52, height: 44)
                }
                .disabled(size == .extraLarge)
                .accessibilityLabel("Larger text")
            }
            .font(.title3.weight(.semibold))
            .buttonStyle(.bordered).tint(Palette.amber)
            Picker("Alignment", selection: $centered) {
                Text("Left").tag(false)
                Text("Center").tag(true)
            }
            .pickerStyle(.segmented)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 4) {
                ForEach(CardTheme.choices(for: theme), id: \.rawValue) { option in
                    Button { theme = option.rawValue } label: {
                        Circle().fill(option.fill)
                            .overlay(Circle().stroke(Palette.muted.opacity(0.6), lineWidth: 1))
                            .frame(width: 34, height: 34)
                            .overlay(Circle().stroke(Palette.text, lineWidth: theme == option.rawValue ? 3 : 0).padding(-5))
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .accessibilityLabel(option.name)
                    .accessibilityAddTraits(theme == option.rawValue ? .isSelected : [])
                }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .background(Palette.ink.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
/// How the text box looks: matches the Lock Screen card.
struct NoteStyle: Equatable {
    var size: CGFloat = 17
    var ink = UIColor(red: 0.945, green: 0.949, blue: 0.965, alpha: 1)
    var accent = UIColor(red: 1.0, green: 0.624, blue: 0.102, alpha: 1)
    var centered = false

    init() {}
    init(theme: CardTheme, size: CardSize, centered: Bool) {
        self.size = size.points
        ink = UIColor(theme.ink)
        accent = UIColor(theme.pin)
        self.centered = centered
    }

    var font: UIFont { .systemFont(ofSize: size, weight: .semibold) }
    var attributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = centered ? .center : .natural
        paragraph.paragraphSpacing = size * 0.22
        return [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
    }
}

/// The text box drawn as the Lock Screen card, so you type on the card itself.
struct NoteCard<Accessory: View>: View {
    @Binding var text: String
    @Binding var focused: Bool
    let theme: CardTheme
    let size: CardSize
    let centered: Bool
    var onPasteImage: ((Data) -> Void)? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        NoteField(text: $text, focused: $focused, style: NoteStyle(theme: theme, size: size, centered: centered),
                  onPasteImage: onPasteImage)
            .padding(.leading, 24)
            .padding(.trailing, centered ? 24 : 6)
            .padding(.vertical, 2)
            .overlay(alignment: .topLeading) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(theme.pin)
                    .rotationEffect(.degrees(30))
                    .padding(.leading, 13)
                    .padding(.top, 14 + (size.points * 1.2 - 13) / 2)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .bottomTrailing, content: accessory)
            .background(theme.fill)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The note text box. Checklist items show as tappable boxes; the keyboard bar adds or removes them.
struct NoteField: UIViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var style = NoteStyle()
    var onPasteImage: ((Data) -> Void)? = nil

    /// Accepts pasted images (handed to `onPasteImage`) as well as text.
    final class PasteView: UITextView {
        var onPasteImage: ((Data) -> Void)?

        override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
            if action == #selector(paste(_:)) && onPasteImage != nil && UIPasteboard.general.hasImages { return true }
            return super.canPerformAction(action, withSender: sender)
        }

        override func paste(_ sender: Any?) {
            let board = UIPasteboard.general
            if let onPasteImage, board.hasImages, let data = board.data(forPasteboardType: UTType.image.identifier)
                ?? board.image?.jpegData(compressionQuality: 0.9) {
                onPasteImage(data)
            }
            if board.hasStrings { super.paste(sender) }
        }
    }

    /// A checkbox inside the text; stands for `- [ ]` or `- [x]`.
    final class Box: NSTextAttachment {
        let done: Bool

        init(done: Bool, style: NoteStyle) {
            self.done = done
            super.init(data: nil, ofType: nil)
            let config = UIImage.SymbolConfiguration(pointSize: style.font.pointSize * 1.05, weight: .semibold)
            let symbol = UIImage(systemName: done ? "checkmark.square.fill" : "square", withConfiguration: config)
            image = symbol?.withTintColor(done ? style.accent : style.ink.withAlphaComponent(0.8), renderingMode: .alwaysOriginal)
            let size = image?.size ?? .zero
            bounds = CGRect(x: 0, y: (style.font.capHeight - size.height) / 2, width: size.width, height: size.height)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    }

    static func box(_ done: Bool, _ style: NoteStyle) -> NSAttributedString {
        let box = NSMutableAttributedString(attachment: Box(done: done, style: style))
        box.addAttributes(style.attributes, range: NSRange(location: 0, length: box.length))
        return box
    }

    /// Note text → text box contents.
    static func styled(_ text: String, _ style: NoteStyle) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let attributes = style.attributes
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { out.append(NSAttributedString(string: "\n", attributes: attributes)) }
            if let item = Pin.item(line) {
                out.append(box(item.done, style))
                out.append(NSAttributedString(string: " " + item.text, attributes: attributes))
            } else {
                out.append(NSAttributedString(string: line, attributes: attributes))
            }
        }
        updateCompletionStyles(in: out)
        return out
    }

    static func updateCompletionStyles(in text: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: text.length)
        guard full.length > 0 else { return }
        let string = text.string as NSString
        var completed: [NSRange] = []
        text.enumerateAttribute(.attachment, in: full) { attachment, range, _ in
            guard let box = attachment as? Box, box.done else { return }
            for index in range.location..<NSMaxRange(range)
                where index == 0 || string.character(at: index - 1) == 10 {
                var end = 0
                string.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: index, length: 0))
                if end > index + 1 { completed.append(NSRange(location: index + 1, length: end - index - 1)) }
            }
        }
        text.beginEditing()
        text.removeAttribute(.strikethroughStyle, range: full)
        for range in completed { text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        text.endEditing()
    }

    /// Text box contents → note text.
    static func plain(_ styled: NSAttributedString) -> String {
        var out = ""
        let string = styled.string as NSString
        styled.enumerateAttribute(.attachment, in: NSRange(location: 0, length: styled.length)) { value, range, _ in
            if let box = value as? Box {
                // Only a box at the start of a line is an item; a box merged into a line is dropped.
                for index in range.location..<NSMaxRange(range)
                    where index == 0 || string.character(at: index - 1) == 10 {
                    out += box.done ? "- [x]" : "- [ ]"
                }
            } else {
                out += string.substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            }
        }
        return out
    }

    func makeUIView(context: Context) -> UITextView {
        let view = PasteView()
        view.onPasteImage = onPasteImage
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.keyboardAppearance = .dark
        view.autocapitalizationType = .sentences
        view.alwaysBounceVertical = false
        view.delegate = context.coordinator
        view.accessibilityLabel = "Note"
        view.tintColor = style.ink
        view.attributedText = Self.styled(text, style)
        view.typingAttributes = style.attributes
        context.coordinator.applied = style

        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        bar.barStyle = .black
        let checklist = UIBarButtonItem(image: UIImage(systemName: "checklist"), style: .plain,
                                        target: context.coordinator, action: #selector(Coordinator.checklist))
        checklist.tintColor = UIColor(red: 1.0, green: 0.624, blue: 0.102, alpha: 1)
        checklist.accessibilityLabel = "Checklist"
        bar.items = [checklist, UIBarButtonItem(systemItem: .flexibleSpace)]
        bar.sizeToFit()
        view.inputAccessoryView = bar

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        context.coordinator.view = view
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let restyle = context.coordinator.applied != style
        if view.markedTextRange == nil && (restyle || Self.plain(view.attributedText) != text) {
            let selection = view.selectedRange
            view.attributedText = Self.styled(text, style)
            view.typingAttributes = style.attributes
            view.tintColor = style.ink
            context.coordinator.applied = style
            if restyle { view.selectedRange = NSRange(location: min(selection.location, view.textStorage.length), length: 0) }
        }
        if !focused && view.isFirstResponder { view.resignFirstResponder() }
        if focused && !view.isFirstResponder { DispatchQueue.main.async { view.becomeFirstResponder() } }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        var parent: NoteField
        var applied: NoteStyle?
        weak var view: UITextView?
        var style: NoteStyle { parent.style }
        init(_ parent: NoteField) { self.parent = parent }

        /// Sends the text up; typed or pasted `- [ ]` become boxes.
        func changed(_ view: UITextView) {
            let text = NoteField.plain(view.attributedText)
            if view.markedTextRange == nil {
                let styled = NoteField.styled(text, style)
                if styled.length != view.attributedText.length {
                    var selection = view.selectedRange
                    selection.location = max(0, min(styled.length, selection.location - (view.attributedText.length - styled.length)))
                    selection.length = 0
                    view.attributedText = styled
                    view.selectedRange = selection
                } else {
                    NoteField.updateCompletionStyles(in: view.textStorage)
                }
            }
            view.typingAttributes = style.attributes
            parent.text = text
        }

        func textViewDidChange(_ view: UITextView) { changed(view) }

        func textViewDidChangeSelection(_ view: UITextView) {
            if view.markedTextRange == nil { view.typingAttributes = style.attributes }
        }

        func textViewDidBeginEditing(_ view: UITextView) { parent.focused = true }
        func textViewDidEndEditing(_ view: UITextView) { parent.focused = false }

        func isBox(_ view: UITextView, _ index: Int) -> Bool {
            index >= 0 && index < view.textStorage.length && view.textStorage.attribute(.attachment, at: index, effectiveRange: nil) is Box
        }

        /// Return on an item starts a new item; Return on an empty item ends the list.
        /// Backspace next to a box removes the box and its space together, leaving a plain line.
        func removeBox(_ view: UITextView, deleting range: NSRange) -> Bool {
            guard range.length == 1 else { return false }
            let storage = view.textStorage
            let string = storage.string as NSString
            let at = range.location
            func space(_ index: Int) -> Int { index < string.length && string.character(at: index) == 32 ? 1 : 0 }
            var cut: NSRange
            if isBox(view, at) {                                         // the box itself
                cut = NSRange(location: at, length: 1 + space(at + 1))
            } else if string.character(at: at) == 32 && isBox(view, at - 1) {   // the space after it
                cut = NSRange(location: at - 1, length: 2)
            } else if string.character(at: at) == 10 && isBox(view, at + 1) {   // joining an item line upward
                cut = NSRange(location: at, length: 2 + space(at + 2))
            } else {
                return false
            }
            storage.deleteCharacters(in: cut)
            view.selectedRange = NSRange(location: cut.location, length: 0)
            changed(view)
            return true
        }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText string: String) -> Bool {
            if string.isEmpty, view.markedTextRange == nil, removeBox(view, deleting: range) { return false }
            guard string == "\n", range.length == 0, view.markedTextRange == nil else { return true }
            let storage = view.textStorage
            let line = (storage.string as NSString).lineRange(for: NSRange(location: range.location, length: 0))
            guard isBox(view, line.location), range.location > line.location else { return true }
            let content = (storage.string as NSString).substring(with: line)
                .replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if content.isEmpty {
                let end = (storage.string as NSString).substring(with: line).hasSuffix("\n") ? line.length - 1 : line.length
                storage.replaceCharacters(in: NSRange(location: line.location, length: end), with: "")
                view.selectedRange = NSRange(location: line.location, length: 0)
            } else {
                let insert = NSMutableAttributedString(string: "\n", attributes: style.attributes)
                insert.append(NoteField.box(false, style))
                insert.append(NSAttributedString(string: " ", attributes: style.attributes))
                storage.replaceCharacters(in: range, with: insert)
                view.selectedRange = NSRange(location: range.location + insert.length, length: 0)
            }
            changed(view)
            return false
        }

        /// Keyboard bar: makes the selected lines checklist items, or plain lines if they all are.
        @objc func checklist() {
            guard let view else { return }
            let storage = view.textStorage
            let string = storage.string as NSString
            let lines = string.lineRange(for: view.selectedRange)
            var starts: [Int] = []
            var location = lines.location
            repeat {
                let line = string.lineRange(for: NSRange(location: location, length: 0))
                starts.append(line.location)
                location = NSMaxRange(line)
            } while location < NSMaxRange(lines)
            let adding = starts.contains { !isBox(view, $0) }
            var selection = view.selectedRange
            for start in starts.reversed() {
                if adding && !isBox(view, start) {
                    let insert = NSMutableAttributedString(attributedString: NoteField.box(false, style))
                    insert.append(NSAttributedString(string: " ", attributes: style.attributes))
                    storage.insert(insert, at: start)
                    if start <= selection.location { selection.location += insert.length }
                    else if start < NSMaxRange(selection) { selection.length += insert.length }
                } else if !adding {
                    let length = start + 1 < storage.length && (storage.string as NSString).character(at: start + 1) == 32 ? 2 : 1
                    storage.deleteCharacters(in: NSRange(location: start, length: length))
                    if start < selection.location { selection.location -= min(length, selection.location - start) }
                    else if start < NSMaxRange(selection) { selection.length = max(0, selection.length - length) }
                }
            }
            view.selectedRange = selection
            changed(view)
        }

        /// The box under a tap, if any.
        func box(at point: CGPoint, in view: UITextView) -> Int? {
            guard let position = view.closestPosition(to: point) else { return nil }
            let offset = view.offset(from: view.beginningOfDocument, to: position)
            for index in [offset, offset - 1] where isBox(view, index) {
                guard let start = view.position(from: view.beginningOfDocument, offset: index),
                      let end = view.position(from: start, offset: 1),
                      let range = view.textRange(from: start, to: end) else { continue }
                if view.firstRect(for: range).insetBy(dx: -12, dy: -8).contains(point) { return index }
            }
            return nil
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let index = box(at: gesture.location(in: view), in: view),
                  let box = view.textStorage.attribute(.attachment, at: index, effectiveRange: nil) as? Box else { return }
            let selection = view.selectedRange
            view.textStorage.replaceCharacters(in: NSRange(location: index, length: 1), with: NoteField.box(!box.done, style))
            view.selectedRange = selection
            changed(view)
        }

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let view else { return false }
            return box(at: gesture.location(in: view), in: view) != nil
        }

        func gestureRecognizer(_ gesture: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
