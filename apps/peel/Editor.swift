import SwiftUI
import UIKit
import PhotosUI
import AVFoundation
import CoreTransferable
import UniformTypeIdentifiers

private struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { file in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(file.file.pathExtension)
            try FileManager.default.copyItem(at: file.file, to: url)
            return Self(url: url)
        }
    }
}

private struct StickerDraft: Identifiable, Codable, Equatable {
    let id: UUID
    let video: Bool
    let duration: Double
    let ext: String
    var edit: StickerEdit
    var kind: StickerKind { video ? .animated : .still }
    var source: URL { Self.folder.appendingPathComponent(id.uuidString).appendingPathExtension(ext) }
    var png: URL { Self.folder.appendingPathComponent(id.uuidString + ".png") }
    var webp: URL { Self.folder.appendingPathComponent(id.uuidString + ".webp") }
    var manifest: URL { Self.folder.appendingPathComponent(id.uuidString + ".json") }
    static var folder: URL { URL.applicationSupportDirectory.appendingPathComponent("Stickers", isDirectory: true) }
    func save() throws { try JSONEncoder().encode(self).write(to: manifest, options: .atomic) }
    func delete() throws {
        let fm = FileManager.default
        try fm.removeItem(at: manifest)
        // Once the manifest is gone, this sticker cannot appear in a future export.
        for url in Set([source, png, webp]) where fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
    }
    static func all() -> [Self] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted {
            ($0.modification ?? .distantPast) > ($1.modification ?? .distantPast)
        }.compactMap { try? JSONDecoder().decode(Self.self, from: Data(contentsOf: $0)) }
    }
}

private extension URL {
    var modification: Date? { try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
}

private struct TrimVideo: UIViewRepresentable {
    let player: AVPlayer
    let edit: StickerEdit
    let aspect: CGFloat

    final class Surface: UIView {
        let video = AVPlayerLayer()
        let windowLayer = CALayer()
        var edit = StickerEdit()
        var aspect: CGFloat = 1
        override init(frame: CGRect) {
            super.init(frame: frame)
            windowLayer.masksToBounds = true
            layer.addSublayer(windowLayer)
            windowLayer.addSublayer(video)
            video.videoGravity = .resizeAspect
        }
        required init?(coder: NSCoder) { nil }
        override func layoutSubviews() {
            super.layoutSubviews()
            let r = edit.cropRegion ?? StickerCrop.full
            let side = min(bounds.width, bounds.height)
            let scale = min(side / (aspect * r.width), side / r.height) * edit.zoom
            let w = aspect * r.width * scale, h = r.height * scale
            CATransaction.begin(); CATransaction.setDisableActions(true)
            windowLayer.frame = CGRect(x: (bounds.width - w) / 2 + edit.x * side,
                                       y: (bounds.height - h) / 2 + edit.y * side, width: w, height: h)
            video.frame = CGRect(x: -r.minX * aspect * scale, y: -r.minY * scale, width: aspect * scale, height: scale)
            CATransaction.commit()
        }
    }
    func makeUIView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateUIView(_ view: Surface, context: Context) {
        if view.video.player !== player { view.video.player = player }
        view.edit = edit; view.aspect = aspect; view.setNeedsLayout()
    }
}

struct StickerEditor: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var item: PhotosPickerItem?
    @State private var pendingSharedPhoto: UUID?
    @State private var draft: StickerDraft?
    @State private var drafts: [StickerDraft] = StickerDraft.all()
    @State private var original: CGImage?
    @State private var subject: CGImage?
    @State private var preview: CGImage?
    @State private var playback: [CGImage] = []
    @State private var playbackStart = Date()
    @State private var busy = false
    @State private var library = false
    @State private var crop = false
    @State private var trim = false
    @State private var cropAnchor: CGRect?
    @State private var editBeforeSheet: StickerEdit?
    @State private var cropFrame: CGImage?
    @State private var trimFrame: CGImage?
    @State private var filmstrip: [CGImage?] = []
    @State private var previewTime: Double = 0
    @State private var trackAnchor: Double?
    @State private var trimPlayer: AVQueuePlayer?
    @State private var trimLooper: AVPlayerLooper?
    @State private var trimAspect: CGFloat = 1
    @State private var libraryTab: StickerKind = .still
    @State private var confirmDelete = false
    @State private var libraryError: String?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Cutout")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { drafts = StickerDraft.all(); library = true } label: {
                        Image(systemName: "square.grid.2x2").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("My Stickers")
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView().padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)) } }
        }
        .task(id: item) { if let item { await importItem(item) } }
        .task(id: draft) { await refresh() }
        .task {
            if scenePhase == .active { checkSharedPhotos() }
            await simulatorDemo()
        }
        .onOpenURL { url in
            guard let id = SharedPhoto.id(from: url) else { return }
            pendingSharedPhoto = id
            checkSharedPhotos()
        }
        .onChange(of: scenePhase) { if $0 == .active { checkSharedPhotos() } }
        .onChange(of: busy) { if !$0, pendingSharedPhoto != nil { checkSharedPhotos() } }
        .sheet(isPresented: $library) { librarySheet }
        .sheet(isPresented: $crop) { cropSheet }
        .sheet(isPresented: $trim) { if let draft { trimSheet(draft) } }
        .alert("Cutout", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            canvas
            PhotosPicker(selection: $item, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current) {
                actionLabel(draft == nil ? "Choose Photo or Video" : "Choose Another", "photo.on.rectangle")
            }.buttonStyle(.borderedProminent)
            if let draft {
                ViewThatFits(in: .horizontal) {
                    HStack { editButtons(draft) }
                    VStack { editButtons(draft) }
                }
                Button { perform(.save) } label: { actionLabel("Save Sticker", "tray.and.arrow.down") }
                Button { perform(.whatsapp) } label: { actionLabel("Add to WhatsApp", "arrow.up.right.square") }
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 16).padding(.bottom, 20)
        .frame(maxWidth: 540).frame(maxWidth: .infinity)
    }

    private var checkerboard: some View {
        Canvas { context, size in
            let edge = 16.0
            for row in 0..<Int(ceil(size.height / edge)) {
                for col in 0..<Int(ceil(size.width / edge)) where (row + col) % 2 == 0 {
                    let rect = CGRect(x: Double(col) * edge, y: Double(row) * edge, width: edge, height: edge)
                    context.fill(Path(rect), with: .color(Color(uiColor: .tertiarySystemFill)))
                }
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private var canvas: some View {
        checkerboard.overlay {
            if playback.count > 1, let draft {
                TimelineView(.animation(minimumInterval: 0.08)) { value in
                    let elapsed = max(0, value.date.timeIntervalSince(playbackStart))
                    let duration = max(0.1, draft.edit.end - draft.edit.start)
                    let fraction = elapsed.truncatingRemainder(dividingBy: duration) / duration
                    picture(playback[min(playback.count - 1, Int(fraction * Double(playback.count)))])
                }
            } else if let preview {
                picture(preview)
            } else {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 40)).foregroundStyle(.secondary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 340)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityHidden(true)
    }

    private func picture(_ image: CGImage) -> some View {
        Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFit()
    }

    @ViewBuilder private func editButtons(_ draft: StickerDraft) -> some View {
        Button { playback = []; editBeforeSheet = draft.edit; crop = true } label: { actionLabel("Crop", "crop") }
        if draft.video {
            Button { playback = []; editBeforeSheet = draft.edit; previewTime = draft.edit.start; trim = true } label: { actionLabel("Trim", "scissors") }
            Button { if playback.isEmpty { perform(.play) } else { playback = [] } } label: {
                actionLabel(playback.isEmpty ? "Play" : "Stop", playback.isEmpty ? "play" : "stop")
            }
        } else if #available(iOS 17.0, *) {
            Button { toggleCutout() } label: {
                actionLabel(draft.edit.cutout ? "Original" : "Cut Out", "person.crop.rectangle")
            }
        }
    }

    private func actionLabel(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 44)
    }

    private var cropSheet: some View {
        NavigationStack {
            GeometryReader { geo in
                VStack(spacing: 16) {
                    if let image = draft?.video == true ? cropFrame : (draft?.edit.cutout == true ? subject : original) {
                        cropSurface(image, size: geo.size).padding(24)
                    } else { ProgressView() }
                    HStack(spacing: 16) {
                        Button { zoomCrop(by: 0.8) } label: {
                            Image(systemName: "minus.magnifyingglass").frame(width: 44, height: 44)
                        }.accessibilityLabel("Zoom Out")
                        Button("Reset Crop") {
                            setCrop(StickerCrop.full)
                        }.frame(minHeight: 44)
                        Button { zoomCrop(by: 1.25) } label: {
                            Image(systemName: "plus.magnifyingglass").frame(width: 44, height: 44)
                        }.accessibilityLabel("Zoom In")
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("Crop").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { discardSheetEdit(); crop = false } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { crop = false } }
            }
        }
        .task {
            guard let d = draft, d.video else { return }
            do { cropFrame = try await frame(d.source, at: d.edit.start) }
            catch { if !Task.isCancelled { crop = false; self.error = PeelError.media.localizedDescription } }
        }
        .interactiveDismissDisabled()
        .onDisappear { cropFrame = nil; cropAnchor = nil; editBeforeSheet = nil }
    }

    private func cropSurface(_ image: CGImage, size: CGSize) -> some View {
        let factor = min(max(1, size.width - 48) / CGFloat(image.width), max(1, size.height - 112) / CGFloat(image.height))
        let width = CGFloat(image.width) * factor, height = CGFloat(image.height) * factor
        let unit = draft?.edit.cropRegion ?? StickerCrop.full
        let rect = CGRect(x: unit.minX * width, y: unit.minY * height, width: unit.width * width, height: unit.height * height)
        return ZStack(alignment: .topLeading) {
            checkerboard
            picture(image).frame(width: width, height: height)
            Canvas { context, _ in
                var shade = Path(CGRect(x: 0, y: 0, width: width, height: height))
                shade.addRect(rect)
                context.fill(shade, with: .color(.black.opacity(0.62)), style: FillStyle(eoFill: true))
                var grid = Path(rect)
                for fraction in [1.0 / 3, 2.0 / 3] {
                    let x = rect.minX + rect.width * fraction, y = rect.minY + rect.height * fraction
                    grid.move(to: CGPoint(x: x, y: rect.minY)); grid.addLine(to: CGPoint(x: x, y: rect.maxY))
                    grid.move(to: CGPoint(x: rect.minX, y: y)); grid.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.72)), lineWidth: 1)
            }.allowsHitTesting(false)
            Rectangle().fill(.clear).contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .gesture(cropDrag(width: width, height: height, corner: nil))
                .simultaneousGesture(MagnificationGesture().onChanged { amount in
                    if cropAnchor == nil { cropAnchor = unit }
                    if let anchor = cropAnchor { setCrop(StickerCrop.zoom(anchor, by: amount)) }
                }.onEnded { _ in cropAnchor = nil })
                .accessibilityLabel("Crop Area")
                .accessibilityAction(named: "Move Left") { setCrop(StickerCrop.move(unit, dx: -0.05, dy: 0)) }
                .accessibilityAction(named: "Move Right") { setCrop(StickerCrop.move(unit, dx: 0.05, dy: 0)) }
                .accessibilityAction(named: "Move Up") { setCrop(StickerCrop.move(unit, dx: 0, dy: -0.05)) }
                .accessibilityAction(named: "Move Down") { setCrop(StickerCrop.move(unit, dx: 0, dy: 0.05)) }
            ForEach(0..<4) { corner in
                cropCorner(corner, rect: rect, width: width, height: height)
            }
        }
        .frame(width: width, height: height)
        .coordinateSpace(name: "CropImage")
    }

    private func cropCorner(_ corner: Int, rect: CGRect, width: CGFloat, height: CGFloat) -> some View {
        let right = corner % 2 == 1, bottom = corner >= 2
        let name = (bottom ? "Bottom " : "Top ") + (right ? "Right" : "Left")
        return Canvas { context, _ in
            let dx: CGFloat = right ? -16 : 16, dy: CGFloat = bottom ? -16 : 16
            var mark = Path()
            mark.move(to: CGPoint(x: 22 + dx, y: 22)); mark.addLine(to: CGPoint(x: 22, y: 22)); mark.addLine(to: CGPoint(x: 22, y: 22 + dy))
            context.stroke(mark, with: .color(.black.opacity(0.5)), lineWidth: 6)
            context.stroke(mark, with: .color(.white), lineWidth: 4)
        }
        .frame(width: 44, height: 44).contentShape(Rectangle())
        .position(x: right ? rect.maxX : rect.minX, y: bottom ? rect.maxY : rect.minY)
        .gesture(cropDrag(width: width, height: height, corner: corner))
        .accessibilityLabel(name)
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            let unit = draft?.edit.cropRegion ?? StickerCrop.full
            setCrop(StickerCrop.resizeCropCorner(unit, corner: corner, dx: right ? step : -step, dy: bottom ? step : -step))
        }
    }

    private func cropDrag(width: CGFloat, height: CGFloat, corner: Int?) -> some Gesture {
        DragGesture(coordinateSpace: .named("CropImage")).onChanged { v in
            if cropAnchor == nil { cropAnchor = draft?.edit.cropRegion ?? StickerCrop.full }
            guard let anchor = cropAnchor else { return }
            let dx = v.translation.width / width, dy = v.translation.height / height
            if let corner { setCrop(StickerCrop.resizeCropCorner(anchor, corner: corner, dx: dx, dy: dy)) }
            else { setCrop(StickerCrop.move(anchor, dx: dx, dy: dy)) }
        }.onEnded { _ in cropAnchor = nil }
    }

    private func setCrop(_ rect: CGRect) {
        guard var d = draft else { return }
        d.edit.zoom = 1; d.edit.x = 0; d.edit.y = 0
        d.edit.cropRegion = rect
        draft = d
    }

    private func zoomCrop(by factor: Double) {
        setCrop(StickerCrop.zoom(draft?.edit.cropRegion ?? StickerCrop.full, by: factor))
    }

    private func discardSheetEdit() {
        if let editBeforeSheet { draft?.edit = editBeforeSheet }
    }

    private func trimSheet(_ d: StickerDraft) -> some View {
        NavigationStack {
            ViewThatFits(in: .vertical) {
                trimContent(d)
                ScrollView { trimContent(d) }
            }
            .navigationTitle("Trim").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { discardSheetEdit(); trim = false } }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { trim = false } }
            }
        }
        .task(id: d.id) { await loadFilmstrip(d) }
        .task(id: previewTime) {
            do {
                let time = min(previewTime, max(0, d.duration - 1 / 60.0))
                let raw = try await frame(d.source, at: time)
                let image = try StickerEngine.render(raw, edit: d.edit)
                if !Task.isCancelled { trimFrame = image; trimAspect = CGFloat(raw.width) / CGFloat(raw.height) }
            } catch { /* Retain the last frame while seeking. */ }
        }
        .task {
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-playDemo") {
                playTrim(d)
                let start = ContinuousClock.now
                while !Task.isCancelled, let player = trimPlayer, ContinuousClock.now - start < .seconds(3) {
                    let time = player.currentTime().seconds
                    if time > d.edit.start + 0.05 && time < d.edit.end, player.rate > 0 { return }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                if !Task.isCancelled { trim = false; error = PeelError.media.localizedDescription }
            }
            #endif
        }
        .interactiveDismissDisabled()
        .onDisappear { filmstrip = []; trimFrame = nil; editBeforeSheet = nil; stopTrimPlayback() }
    }

    private func trimContent(_ d: StickerDraft) -> some View {
        VStack(spacing: 16) {
            ZStack {
                checkerboard
                if let trimPlayer {
                    TrimVideo(player: trimPlayer, edit: d.edit, aspect: trimAspect)
                } else if let image = trimFrame ?? preview { picture(image) }
            }
            .aspectRatio(1, contentMode: .fit).frame(maxWidth: 280)
            .clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack { endpointButton(d, end: false); endpointButton(d, end: true) }
                VStack { endpointButton(d, end: false); endpointButton(d, end: true) }
            }
            filmstripTrack(d)
            Button {
                if trimPlayer != nil { stopTrimPlayback() } else { playTrim(d) }
            } label: {
                let playing = trimPlayer != nil
                actionLabel(playing ? "Stop" : "Play Selection", playing ? "stop.fill" : "play.fill")
            }.buttonStyle(.borderedProminent)
        }
        .buttonStyle(.bordered)
        .padding(16).frame(maxWidth: 540).frame(maxWidth: .infinity)
    }

    private func endpointButton(_ d: StickerDraft, end: Bool) -> some View {
        let time = end ? d.edit.end : d.edit.start
        let title = end ? "End" : "Start"
        return Button {
            stopTrimPlayback(); previewTime = time
        } label: {
            actionLabel("\(title) \(time.formatted(.number.precision(.fractionLength(2)))) s", end ? "arrow.right.to.line" : "arrow.left.to.line")
                .monospacedDigit()
        }
        .accessibilityAdjustableAction { direction in
            if direction == .increment || direction == .decrement {
                moveTrim(end, to: time + (direction == .increment ? 0.1 : -0.1))
            }
        }
    }

    private func filmstripTrack(_ d: StickerDraft) -> some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - 44)
            let left = 22 + width * d.edit.start / d.duration
            let right = 22 + width * d.edit.end / d.duration
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<8) { i in
                        Color(uiColor: .secondarySystemFill)
                            .overlay {
                                if i < filmstrip.count, let thumbnail = filmstrip[i] {
                                    GeometryReader { g in
                                        picture(thumbnail).aspectRatio(contentMode: .fill)
                                            .frame(width: g.size.width, height: g.size.height).clipped()
                                    }
                                }
                            }
                    }
                }.frame(width: width, height: 54).offset(x: 22)
                Color.black.opacity(0.55).frame(width: max(0, left - 22), height: 54).offset(x: 22)
                Color.black.opacity(0.55).frame(width: max(0, width + 22 - right), height: 54).offset(x: right)
                Rectangle().strokeBorder(Color.yellow, lineWidth: 3)
                    .frame(width: max(2, right - left), height: 56).offset(x: left)
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .frame(width: width, height: 54).offset(x: 22)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("TrimTrack"))
                        .onChanged { value in scrubTrim(to: (value.location.x - 22) / width * d.duration) })
                TimelineView(.animation(minimumInterval: 0.06, paused: trimPlayer == nil)) { _ in
                    let current = trimPlayer?.currentTime().seconds ?? previewTime
                    let time = current.isFinite ? current : previewTime
                    Capsule().fill(.white).frame(width: 3, height: 66).shadow(radius: 2)
                        .offset(x: 20.5 + width * min(1, max(0, time / d.duration)))
                }.allowsHitTesting(false)
                trimHandle(end: false).offset(x: left - 22)
                    .gesture(trimHandleDrag(false, width: width, duration: d.duration))
                trimHandle(end: true).offset(x: right)
                    .gesture(trimHandleDrag(true, width: width, duration: d.duration))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .coordinateSpace(name: "TrimTrack")
        }
        .frame(height: 64)
        .accessibilityHidden(true)
    }

    private func scrubTrim(to time: Double) {
        guard let draft else { return }
        stopTrimPlayback()
        previewTime = min(draft.duration, max(0, time))
    }

    private func trimHandleDrag(_ end: Bool, width: CGFloat, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("TrimTrack")).onChanged { value in
            if trackAnchor == nil, let d = draft { trackAnchor = end ? d.edit.end : d.edit.start }
            if let trackAnchor { moveTrim(end, to: trackAnchor + value.translation.width / width * duration) }
        }.onEnded { _ in trackAnchor = nil }
    }

    private func trimHandle(end: Bool) -> some View {
        Image(systemName: end ? "chevron.right" : "chevron.left")
            .font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
            .frame(width: 22, height: 56)
            .background(Color.yellow, in: RoundedRectangle(cornerRadius: 6))
    }

    private func moveTrim(_ end: Bool, to time: Double) {
        guard var d = draft else { return }
        stopTrimPlayback()
        let range = TrimRange.moving(end, to: time, start: d.edit.start, finish: d.edit.end, duration: d.duration)
        d.edit.start = range.lowerBound; d.edit.end = range.upperBound
        previewTime = end ? d.edit.end : d.edit.start
        draft = d
    }

    private func frame(_ url: URL, at time: Double) async throws -> CGImage {
        let reader = StickerEngine.generator(url)
        reader.requestedTimeToleranceBefore = .zero
        reader.requestedTimeToleranceAfter = .zero
        return try await withTaskCancellationHandler {
            try await reader.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
        } onCancel: { reader.cancelAllCGImageGeneration() }
    }

    private func loadFilmstrip(_ d: StickerDraft) async {
        let reader = StickerEngine.generator(d.source)
        reader.maximumSize = CGSize(width: 120, height: 120)
        for i in 0..<8 {
            let time = d.duration * (Double(i) + 0.5) / 8
            let thumbnail = try? await reader.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
            guard !Task.isCancelled else { return }
            filmstrip.append(thumbnail)
        }
    }

    private func stopTrimPlayback() {
        trimPlayer?.pause()
        trimLooper?.disableLooping()
        trimPlayer?.removeAllItems()
        trimLooper = nil; trimPlayer = nil
    }

    private func playTrim(_ d: StickerDraft) {
        let player = AVQueuePlayer()
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        let range = CMTimeRange(start: CMTime(seconds: d.edit.start, preferredTimescale: 600),
                                end: CMTime(seconds: d.edit.end, preferredTimescale: 600))
        trimLooper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: d.source), timeRange: range)
        trimPlayer = player
        player.playImmediately(atRate: 1)
    }

    private var librarySheet: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Sticker Type", selection: $libraryTab) {
                    Text("Photos").tag(StickerKind.still)
                    Text("Animated").tag(StickerKind.animated)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 44)
                .padding(.horizontal, 16)
                List {
                    libraryRows(drafts.filter { $0.kind == libraryTab })
                    if !drafts.isEmpty {
                        Button("Delete All Stickers", role: .destructive) { confirmDelete = true }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Button {
                        do { try exportLibraryTab(libraryTab) }
                        catch { libraryError = error.localizedDescription }
                    } label: { actionLabel("Add to WhatsApp", "arrow.up.right.square") }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(.regularMaterial)
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("My Stickers")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { library = false } } }
            .confirmationDialog("Delete All Stickers?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete All Stickers", role: .destructive) { deleteStickers(StickerDraft.all()) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Cutout", isPresented: Binding(get: { libraryError != nil }, set: { if !$0 { libraryError = nil } })) {
                Button("OK", role: .cancel) { libraryError = nil }
            } message: { Text(libraryError ?? "") }
        }
    }

    private func libraryRows(_ rows: [StickerDraft]) -> some View {
        ForEach(rows) { saved in
            Button {
                library = false
                load(saved)
            } label: {
                HStack(spacing: 12) {
                    if let image = UIImage(contentsOfFile: saved.png.path) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 40, height: 40).accessibilityHidden(true)
                    }
                    Label(saved.video ? "Animated Sticker" : "Photo Sticker", systemImage: saved.video ? "film" : "photo")
                }.frame(minHeight: 44)
            }
            .swipeActions(allowsFullSwipe: false) {
                Button("Delete", role: .destructive) { deleteStickers([saved]) }
            }
            .contextMenu {
                Button(role: .destructive) { deleteStickers([saved]) } label: { Label("Delete", systemImage: "trash") }
            }
        }
    }

    private func deleteStickers(_ stickers: [StickerDraft]) {
        defer { drafts = StickerDraft.all() }
        for sticker in stickers {
            do { try sticker.delete() }
            catch { libraryError = error.localizedDescription }
            if draft?.id == sticker.id, !FileManager.default.fileExists(atPath: sticker.manifest.path) {
                draft = nil; original = nil; subject = nil; preview = nil; playback = []; item = nil
            }
        }
    }

    @MainActor private func importItem(_ item: PhotosPickerItem) async {
        busy = true
        defer { busy = false }
        do {
            try FileManager.default.createDirectory(at: StickerDraft.folder, withIntermediateDirectories: true)
            let id = UUID()
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let file = try await item.loadTransferable(type: PickedMovie.self) else { throw PeelError.media }
                defer { try? FileManager.default.removeItem(at: file.url) }
                let duration = try await StickerEngine.duration(file.url)
                var edit = StickerEdit(); edit.end = min(duration, 3)
                let d = StickerDraft(id: id, video: true, duration: duration, ext: file.url.pathExtension.isEmpty ? "mov" : file.url.pathExtension, edit: edit)
                try FileManager.default.moveItem(at: file.url, to: d.source)
                load(d)
            } else {
                guard let bytes = try await item.loadTransferable(type: Data.self) else { throw PeelError.media }
                let d = StickerDraft(id: id, video: false, duration: 0, ext: "photo", edit: StickerEdit())
                try bytes.write(to: d.source, options: .atomic)
                load(d)
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    @MainActor private func checkSharedPhotos() {
        guard let inbox = SharedPhoto.inbox, let id = pendingSharedPhoto ?? SharedPhoto.newest(in: inbox) else { return }
        guard !busy else { pendingSharedPhoto = id; return }
        pendingSharedPhoto = nil
        do { try importSharedPhoto(id, from: inbox) }
        catch { self.error = error.localizedDescription }
    }

    @MainActor private func importSharedPhoto(_ id: UUID, from inbox: URL) throws {
        let source = SharedPhoto.file(id, in: inbox)
        let fm = FileManager.default
        // The foreground and URL callbacks can both arrive for a single share.
        guard fm.fileExists(atPath: source.path) else { return }
        let photo = StickerDraft(id: id, video: false, duration: 0, ext: "photo", edit: StickerEdit())
        try fm.createDirectory(at: StickerDraft.folder, withIntermediateDirectories: true)
        try fm.moveItem(at: source, to: photo.source)
        library = false; crop = false; trim = false
        load(photo)
    }

    @MainActor private func load(_ value: StickerDraft) {
        playback = []; original = nil; subject = nil; preview = nil
        draft = value
    }

    @MainActor private func refresh() async {
        guard let d = draft else { return }
        do {
            if d.video {
                try await Task.sleep(nanoseconds: 90_000_000)
                let image = try await StickerEngine.frames(d.source, edit: d.edit, count: 1).first
                if !Task.isCancelled { preview = image }
            } else {
                let input: CGImage
                if let original { input = original } else {
                    input = try await Task.detached { try StickerEngine.photo(d.source) }.value
                    guard !Task.isCancelled else { return }
                    original = input
                }
                var image = input
                if d.edit.cutout {
                    if let subject { image = subject } else {
                        image = try await Task.detached { try StickerEngine.cutout(input) }.value
                        guard !Task.isCancelled else { return }
                        subject = image
                    }
                }
                preview = try StickerEngine.render(image, edit: d.edit)
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    @MainActor private func toggleCutout() {
        guard let input = original else { return }
        if draft?.edit.cutout == true { draft?.edit.cutout = false; return }
        if subject != nil { draft?.edit.cutout = true; return }
        busy = true
        Task {
            defer { busy = false }
            do {
                subject = try await Task.detached { try StickerEngine.cutout(input) }.value
                draft?.edit.cutout = true
            } catch { self.error = PeelError.subject.localizedDescription }
        }
    }

    private enum Output { case play, save, whatsapp }
    @MainActor private func perform(_ output: Output) {
        guard let d = draft, !busy else { return }
        let still = d.edit.cutout ? subject : original
        let seconds = d.edit.end - d.edit.start
        busy = true
        Task {
            defer { busy = false }
            do {
                if output != .play, drafts.contains(d), FileManager.default.fileExists(atPath: d.webp.path),
                   let savedPNG = try? Data(contentsOf: d.png) {
                    if output == .whatsapp { try handoff(d, png: savedPNG) }
                    return
                }
                let (webp, png): (Data, Data)
                if d.video {
                    let count = max(2, min(180, Int((seconds * 24).rounded())))
                    let frames = try await StickerEngine.frames(d.source, edit: d.edit, count: count)
                    if output == .play { playbackStart = Date(); playback = frames; return }
                    (webp, png) = try await Task.detached {
                        (try StickerCodec.encode(frames, duration: seconds), try StickerEngine.png(frames[0]))
                    }.value
                } else {
                    guard let still else { throw PeelError.media }
                    (webp, png) = try await Task.detached {
                        let image = try StickerEngine.render(still, edit: d.edit)
                        return (try StickerCodec.encode([image], duration: 0), try StickerEngine.png(image))
                    }.value
                }
                try webp.write(to: d.webp, options: .atomic)
                try png.write(to: d.png, options: .atomic)
                try d.save()
                drafts = StickerDraft.all()
                switch output {
                case .whatsapp: try handoff(d, png: png)
                case .play, .save: break
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func exportLibraryTab(_ kind: StickerKind) throws {
        drafts = StickerDraft.all()
        let payload = try packPayload(kind)
        openWhatsApp(payload, fromLibrary: true)
    }

    private func handoff(_ d: StickerDraft, png: Data) throws {
        let payload = try packPayload(d.kind, trayPNG: png)
        openWhatsApp(payload, fromLibrary: false)
    }

    private func packPayload(_ kind: StickerKind, trayPNG: Data? = nil) throws -> Data {
        var seen = Set<Data>()
        var items: [String] = []
        var preview = trayPNG
        for saved in drafts where saved.kind == kind {
            guard let bytes = try? Data(contentsOf: saved.webp), seen.insert(bytes).inserted else { continue }
            if preview == nil { preview = try? Data(contentsOf: saved.png) }
            items.append(bytes.base64EncodedString())
            if items.count == 30 { break }
        }
        guard items.count >= 3 else { throw PeelError.pack }
        guard let preview, let cg = UIImage(data: preview)?.cgImage else { throw PeelError.media }
        let tray = try StickerEngine.png(cg, edge: 96)
        return try StickerPack.payload(for: kind, id: "com.jombazi.peel.\(kind.rawValue)", tray: tray.base64EncodedString(), images: items)
    }

    private func openWhatsApp(_ payload: Data, fromLibrary: Bool) {
        UIPasteboard.general.setItems([[StickerPack.pasteboardType: payload]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        openURL(StickerPack.url) { accepted in
            if !accepted { DispatchQueue.main.async {
                if fromLibrary { libraryError = PeelError.whatsapp.localizedDescription }
                else { error = PeelError.whatsapp.localizedDescription }
            } }
        }
    }

    @MainActor private func simulatorDemo() async {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-sharedPhotoTest") {
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let mark = URL.documentsDirectory.appendingPathComponent("shared-photo-pass")
            try? FileManager.default.removeItem(at: mark)
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
                let input = temp.appendingPathComponent("sample.webp")
                let inbox = temp.appendingPathComponent("Inbox")
                let bytes = Data(base64Encoded: PeelMedia.still0)!
                try bytes.write(to: input)
                let id = try SharedPhoto.stage(input, in: inbox)
                try FileManager.default.removeItem(at: input)
                guard let linkID = SharedPhoto.id(from: SharedPhoto.link(for: id)) else { throw PeelError.media }
                try importSharedPhoto(linkID, from: inbox)
                guard let draft, draft.id == id, !draft.video, SharedPhoto.newest(in: inbox) == nil,
                      try Data(contentsOf: draft.source) == bytes else { throw PeelError.media }
                await refresh()
                guard original != nil, preview != nil else { throw PeelError.media }
                try bytes.write(to: mark)
            } catch { self.error = error.localizedDescription }
            return
        }
        guard ProcessInfo.processInfo.arguments.contains("-editorDemo"), draft == nil else { return }
        do {
            try FileManager.default.createDirectory(at: StickerDraft.folder, withIntermediateDirectories: true)
            if ProcessInfo.processInfo.arguments.contains("-trimDemo") {
                let d = StickerDraft(id: UUID(), video: true, duration: 5, ext: "mp4", edit: StickerEdit(start: 1, end: 4))
                try Data(base64Encoded: Self.demoVideo)!.write(to: d.source)
                load(d)
                previewTime = ProcessInfo.processInfo.arguments.contains("-endFrame") ? d.edit.end : d.edit.start
                if ProcessInfo.processInfo.arguments.contains("-saveDemo") {
                    let frames = try await StickerEngine.frames(d.source, edit: d.edit, count: 72)
                    let webp = try await Task.detached { try StickerCodec.encode(frames, duration: 3) }.value
                    guard webp.count <= 500_000, webp.range(of: Data("ANMF".utf8)) != nil else { throw PeelError.media }
                    try webp.write(to: d.webp)
                    try StickerEngine.png(frames[0]).write(to: d.png)
                    try d.save()
                    guard StickerDraft.all().contains(d) else { throw PeelError.media }
                    drafts = StickerDraft.all(); library = true
                } else {
                    try await Task.sleep(nanoseconds: 200_000_000)
                    trim = true
                }
                return
            }
            let d = StickerDraft(id: UUID(), video: false, duration: 0, ext: "input", edit: StickerEdit())
            let originalData = Data(base64Encoded: PeelMedia.still0)!
            if ProcessInfo.processInfo.arguments.contains("-cropRegion"), let sample = UIImage(data: originalData) {
                let media = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 420)).image { canvas in
                    UIColor.systemIndigo.setFill(); canvas.fill(CGRect(x: 0, y: 0, width: 640, height: 420))
                    sample.draw(in: CGRect(x: 265, y: 30, width: 350, height: 350))
                }
                try media.pngData()?.write(to: d.source)
            } else { try originalData.write(to: d.source) }
            load(d)
            if ProcessInfo.processInfo.arguments.contains("-codecTest") {
                let img = try StickerEngine.photo(d.source)
                let still = try StickerCodec.encode([img], duration: 0)
                let animation = try StickerCodec.encode([img, StickerEngine.render(img, edit: StickerEdit(zoom: 1.2))], duration: 1)
                if ProcessInfo.processInfo.arguments.contains("-fpsTest") {
                    let frames = try (0..<24).map { index in
                        try StickerEngine.render(img, edit: StickerEdit(x: Double(index) / 120))
                    }
                    let fast = try StickerCodec.encode(frames, duration: 1)
                    let bytes = [UInt8](fast)
                    var i = 12, count = 0, time = 0
                    while i + 8 <= bytes.count {
                        let size = (0..<4).reduce(0) { $0 | Int(bytes[i + 4 + $1]) << (8 * $1) }
                        guard i + size + 8 <= bytes.count else { throw PeelError.media }
                        if String(decoding: bytes[i..<i+4], as: UTF8.self) == "ANMF", size >= 16 {
                            count += 1
                            time += Int(bytes[i+20]) | Int(bytes[i+21]) << 8 | Int(bytes[i+22]) << 16
                        }
                        i += 8 + size + size % 2
                    }
                    guard count == 24, time == 1000, fast.count <= 500_000 else { throw PeelError.media }
                    // The smoke check expects a two-frame artifact. Preserve it and include the verified stats in the file name.
                    try fast.write(to: URL.documentsDirectory.appendingPathComponent("fps-\(count)-\(fast.count).webp"))
                }
                try still.write(to: URL.documentsDirectory.appendingPathComponent("codec-still.webp"))
                try animation.write(to: URL.documentsDirectory.appendingPathComponent("codec-motion.webp"))
            }
            if ProcessInfo.processInfo.arguments.contains("-libraryDemo") {
                let kinds: [Bool] = [false, false, false, true, true, true, false]
                let image = try StickerEngine.photo(d.source)
                let png = try StickerEngine.png(image)
                var seeded: [StickerDraft] = []
                for (index, isVideo) in kinds.enumerated() {
                    let id = UUID(uuidString: "ABCDEF01-3210-4321-ABCD-00000000000\(index)")!
                    let saved = StickerDraft(id: id, video: isVideo, duration: isVideo ? 5 : 0, ext: "input", edit: StickerEdit())
                    try png.write(to: saved.png)
                    try Data([UInt8(index)]).write(to: saved.webp)
                    try saved.save()
                    seeded.append(saved)
                }
                let removed = seeded.removeLast()
                load(removed)
                deleteStickers([removed])
                guard draft == nil, !drafts.contains(removed), !FileManager.default.fileExists(atPath: removed.webp.path) else { throw PeelError.media }
                for (kind, allowed) in [(StickerKind.still, 0...2), (.animated, 3...5)] {
                    let data = try packPayload(kind)
                    let pack = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    let rows = pack?["stickers"] as? [[String: Any]] ?? []
                    let values = rows.compactMap { ($0["image_data"] as? String).flatMap { Data(base64Encoded: $0) }?.first }
                    guard rows.count == 3, Set(values) == Set(allowed.map { UInt8($0) }),
                          (pack?["animated_sticker_pack"] as? Bool ?? false) == (kind == .animated) else { throw PeelError.media }
                }
                libraryTab = ProcessInfo.processInfo.arguments.contains("-animatedTab") ? .animated : .still
                library = true
            }
            if ProcessInfo.processInfo.arguments.contains("-cropDemo") {
                if ProcessInfo.processInfo.arguments.contains("-cropRegion") {
                    setCrop(StickerCrop.resizeCropCorner(StickerCrop.full, corner: 0, dx: 0.22, dy: 0.31))
                }
                crop = true
            }
        } catch { self.error = error.localizedDescription }
        #endif
    }
}

#if targetEnvironment(simulator)
private extension StickerEditor {
    static let demoVideo = "AAAAIGZ0eXBpc29tAAACAGlzb21pc28yYXZjMW1wNDEAAAWUbW9vdgAAAGxtdmhkAAAAAAAAAAAAAAAAAAAD6AAAE4gAAQAAAQAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgAABL90cmFrAAAAXHRraGQAAAADAAAAAAAAAAAAAAABAAAAAAAAE4gAAAAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAABAAAAAAAAAAAAAAAAAABAAAAAAIAAAABgAAAAAAAkZWR0cwAAABxlbHN0AAAAAAAAAAEAABOIAAAIAAABAAAAAAQ3bWRpYQAAACBtZGhkAAAAAAAAAAAAAAAAAAAwAAAA8ABVxAAAAAAALWhkbHIAAAAAAAAAAHZpZGUAAAAAAAAAAAAAAABWaWRlb0hhbmRsZXIAAAAD4m1pbmYAAAAUdm1oZAAAAAEAAAAAAAAAAAAAACRkaW5mAAAAHGRyZWYAAAAAAAAAAQAAAAx1cmwgAAAAAQAAA6JzdGJsAAAAwnN0c2QAAAAAAAAAAQAAALJhdmMxAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAIAAYABIAAAASAAAAAAAAAABFExhdmM2My4xLjEwMSBsaWJ4MjY0AAAAAAAAAAAAAAAAGP//AAAAOGF2Y0MBZAAL/+EAGmdkAAuscgRCDbARAAADAAEAAAMAGA8UKYRgAQAHaOhDh0siwP34+AAAAAAQcGFzcAAAAAEAAAABAAAAFGJ0cnQAAAAAAABvJAAAAAAAAAAYc3R0cwAAAAAAAAABAAAAPAAABAAAAAAUc3RzcwAAAAAAAAABAAAAAQAAAXhjdHRzAAAAAAAAAC0AAAABAAAIAAAAAAEAABAAAAAAAgAABAAAAAABAAAUAAAAAAEAAAgAAAAAAQAAAAAAAAABAAAEAAAAAAEAABAAAAAAAgAABAAAAAABAAAgAAAAAAEAAAwAAAAAAgAAAAAAAAADAAAEAAAAAAEAAAgAAAAAAQAAFAAAAAABAAAIAAAAAAEAAAAAAAAAAQAABAAAAAABAAAIAAAAAAEAABgAAAAAAQAACAAAAAABAAAAAAAAAAIAAAQAAAAAAQAAFAAAAAABAAAIAAAAAAEAAAAAAAAAAQAABAAAAAABAAAgAAAAAAEAAAwAAAAAAgAAAAAAAAADAAAEAAAAAAEAAAgAAAAAAQAAJAAAAAABAAAQAAAAAAMAAAAAAAAAAwAABAAAAAABAAAUAAAAAAEAAAgAAAAAAQAAAAAAAAABAAAEAAAAAAEAAAgAAAAAAQAAHAAAAAABAAAMAAAAAAIAAAAAAAAAAgAABAAAAAAcc3RzYwAAAAAAAAABAAAAAQAAADwAAAABAAABBHN0c3oAAAAAAAAAAAAAADwAAAgCAAAB7wAAAJwAAACYAAACDQAAANoAAACAAAAAnAAAAaYAAACmAAAArQAAAdEAAADxAAAAgAAAAKgAAACZAAAAyAAAAJYAAAE1AAABkwAAAMgAAAB4AAAA4gAAARoAAAHiAAAA+QAAAPMAAADIAAAAywAAAkEAAAD+AAAAogAAAMEAAAHqAAABZwAAANkAAAC2AAAA7AAAAPsAAADLAAABiwAAAkAAAAGAAAAAvQAAAMsAAACxAAAA3QAAARkAAADYAAAB4gAAANAAAACXAAAA4AAAATMAAAG4AAABIgAAAOcAAAC2AAAA/gAAALkAAAAUc3RjbwAAAAAAAAABAAAFxAAAAGF1ZHRhAAAAWW1ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAG1kaXJhcHBsAAAAAAAAAAAAAAAALGlsc3QAAAAkqXRvbwAAABxkYXRhAAAAAQAAAABMYXZmNjMuMS4xMDEAAAAIZnJlZQAARX9tZGF0AAACogYF//+e3EXpvebZSLeWLNgg2SPu73gyNjQgLSBjb3JlIDE2NSAtIEguMjY0L01QRUctNCBBVkMgY29kZWMgLSBDb3B5bGVmdCAyMDAzLTIwMjUgLSBodHRwOi8vd3d3LnZpZGVvbGFuLm9yZy94MjY0Lmh0bWwgLSBvcHRpb25zOiBjYWJhYz0xIHJlZj0xNiBkZWJsb2NrPTE6MDowIGFuYWx5c2U9MHgzOjB4MTMzIG1lPXVtaCBzdWJtZT0xMCBwc3k9MSBwc3lfcmQ9MS4wMDowLjAwIG1peGVkX3JlZj0xIG1lX3JhbmdlPTI0IGNocm9tYV9tZT0xIHRyZWxsaXM9MiA4eDhkY3Q9MSBjcW09MCBkZWFkem9uZT0yMSwxMSBmYXN0X3Bza2lwPTEgY2hyb21hX3FwX29mZnNldD0tMiB0aHJlYWRzPTMgbG9va2FoZWFkX3RocmVhZHM9MSBzbGljZWRfdGhyZWFkcz0wIG5yPTAgZGVjaW1hdGU9MSBpbnRlcmxhY2VkPTAgYmx1cmF5X2NvbXBhdD0wIGNvbnN0cmFpbmVkX2ludHJhPTAgYmZyYW1lcz04IGJfcHlyYW1pZD0yIGJfYWRhcHQ9MiBiX2JpYXM9MCBkaXJlY3Q9MyB3ZWlnaHRiPTEgb3Blbl9nb3A9MCB3ZWlnaHRwPTIga2V5aW50PTI1MCBrZXlpbnRfbWluPTEyIHNjZW5lY3V0PTQwIGludHJhX3JlZnJlc2g9MCByY19sb29rYWhlYWQ9NjAgcmM9Y3JmIG1idHJlZT0xIGNyZj0zMy4wIHFjb21wPTAuNjAgcXBtaW49MCBxcG1heD02OSBxcHN0ZXA9NCBpcF9yYXRpbz0xLjQwIGFxPTE6MS4wMACAAAAFWGWIgQAX/9Pf5HogMw0yT8It8ZN04epcMQw6qhb/CUK0xjdAUwIedYdywtULqqf7GKPsD2cQkS1eqNZs5bLI2iPjlRmajTM4udVhmUTgw+qx8cKGczDyqvc6mUego+KSgW92sDag3/1J0hs/pgU16Z71vX0BgNZWPIHAfQsHOX2mBYb7ezzK9vqqxynySYwtNqK0aXZz6QNOd2kmm5socqSMOi1+4CyN4h7FOYXANaGu+MwEda9/f50LegPWTA58JzhFv5kiDA6Ni8HkTVNeTBRzgP4zQ95WzGJZXAZDaog8kT7xvNThzTO9fI6npkWEH2+hNUiwW9yBIR084+bbqeh2kKVIah+AqCa2yE7vwtaXijmNfn4FOLV4+gfGIOL526W//B8yGCpbJf5EhX+GggqwHJj+33A3MwLSPlrm3deS1AYannsNXVgYqtFDa1nrbXtrVdfSSh8AhUUQDlfvyIHANR4cpW/E4U5PkM5tT2rnN5SjP6zN1U4CogqKehLSQFAZBTToM/48U14QfOTAFo8PixoNwGNx0/eTtbJJFTIQyjYGCA6rgOgvgWq1R1EFLgJT+Bf5fAjY27MJsitlfcXSUc1mnBHvS4jKPpwy2lbWsa8MEvIhHX6k1Kdo2/72Fy/kspp1dentlR70wjZG1UgwNB2sF6CeEP1EYwjAVkt99LWD/nxi6RQuezKwzajVsVeD80oyKVvdwXb0bnACRkQoaSTJHuPA7b685Knpi3yDQz0Uw2nqI/V3td8IDwRNJsQ9Pl5C/AmtP/+9ZK8Rf+NZ8waR030o6yD8TIJXhE3v6vrEFmTSz7R++D5UQGeij2NGWdtXMZeCgxYhJQ1X6gJ+vq8ANpo/S05l1AqFTNO9ZG00CZlLzAXEbckmp0v7W+A78uVjgAuTgGO17XJ7h9SETx/9Zfgd9eHfpAMwl0Mm5DH76FmLN7eRdTHJUY6E4GKWtMd/9eym0LQW0rySGM+LeeRx6uRIF4f0+2fmu5gf2zRd56QXGLLG7T7xjyBu8mTTMEpkCGbMepZA51zIh2p5IqEpFfj2v1AnumgyCYxCaNvhtDW4UcbFFKGd4+K+6QHjkHr0nLBX4Ti4VKSQHXIzwPWeWJM5Ka+K2UXCrt33UcHCg60UxpD4rwwSnNu6hbY6cWPi1q/qVhENX06fW8oJXaRF2q0Kg+Ma8r2MVc7HEcE6aXx0yKimq7p8hNZ2ITbuF2T26+p4J0n3/LPzh8/WWTONilrZTFAQ98p6HqS3RTRf7LLo97FOQpJ2q19WtvmYPMuj4c/ILEq8C90Y9BxbWtKJBWAA3ziPOjyEjiNlsDHDFamU12kFXmIL5DybZWHSGWLhBXAHPZ4dVVGk2ViuSr5FcjAFcp9jPcIQ+0ghWaaS/96qw5vuRoYd29v+JK/us1UET286p1FxJKZYhj/vl2c1lmlJ/OiZB/+nu7luj3E+rJqApZztZAv99liovbJgXiC6/jpfQf+7cEgBjuvz7CqVe2y+umDlQmBXtw9rEiBDCRHTyRFJnqEbjZT5R3iDrtrnf4Bs/YO9nIo2UwKnaCSqnWGXGK6vL9yjWL/pzeWm05biESfdw/9VkrM+E/tSinfVtcYRo+cuAFUGNaqhihnqiGBaDYbCLQdibS1lVnLnuBywMzScJ64lkebvoB5cpJIZsjG5Dxm8112KN6Fk9x1/NaqD96HGx/9xu9hVKwqewNVhxwrjPUgOj4FyLXOaJAzeBUTG49uwSe2GBTrfOE3MaVcGm+DfFse/NEOPoq/jP54uOHlzLbDT5tZErwE4+fvA+j+lyPjfCcilcys6dNXWsIVLYQAAAetBmghtiX/FN++9Elzb49r9LwxCkYCP6B1hCBAkDMrX/4jf+KOwyJQ1E0Wj3gPPE+Fnxe7wVmyE9JYfYA02fDihbSm6hAD30knoi21TJevYjg14wTjg8HEuAo7Wf4O5LegSmE7zHMHgHlC6mYtCqlvXX41/v8wYm1E+ZGugiT0s3jDB9nK3F2rL3L1fWKg6z0/R3mguPpBhaHMrU7vkINPapZp1JM5NhSubbhKtHdPH/Hi762J82W+lUlXpcbqBOrxkAhmFVvwKyOF/01P6OTYgcE3KdreMXae9u0gqlhYgSyL5/PJEMd7knCmwew365K21zK6EJcbA+v6yt6YGdCp5hVYAY9BOW02WsRewOO+bjcNJJu1EZYu0PFLq2jBjBvKHlvfmOGnJYLl2vorIJ/3dFdVmCCG0+xHEdolSJHiedHW7d7s+B+D7kk7jus92xl/b06pSfz5ro+MR2ILnoSjiKf6g4EV8ZESgBwPhlG2vrVaZqI9AheeRbduL2nOfyjJ5ZwvnT9HS1sX7KPpgYfeNFmXclJTDnWpdt+Y+yyVBZcpCKTW0Xf4A49VW+9Ut7ua7Xg/066xtlwBmDpPJpNlfni3/9rnUL1o6KVRKdjc/dHdzjf3F2U3RqRtimR97Jrn16o5E7lLb0Jvm9gAAAJhBnhAnEd/+xGK1YjLeO8rqusCf/v119nyI4so6ClxMT7neJ/s1+A/H/vi6c+rAidH5XYsEqnIhqpDRkreqXKKdZds9fzBAnjS1kVom9fst3NrYS5ASTGN9HSsde/xpDX+HmYUIg1FlCYgFO+szdgynorzoMN7PmyoBe2tdxJUbVZXLKSVQACWlo46PzKsPCC96+YCUOs4gawAAAJQBnhhNSEP/6VH/eBl0J06BSCLct0zLkh3///zuFWh5S9GpTE08OZ9+AQxlfzDsac7+sdb9Nx5Mk4LjAGjg81WHeM9Wh+CaDzSqGmF95Uc6wYVX7nEFu1iiuBINX1eKCsc+y4YGwpVkd0jCLGlcJ3+NCQ4Enh8d92kXFzYgnuhWg8A/Ji/waL7o7Xip0rp5f+7Vkea4AAACCUGaGOk1AgLRMpgS/+aChMWtwduaqg+Hr+KOIFdPte2wGX383oNeD4r/mh4KOqIQd3Fm/5QVO7WauyTUTm6eGRtv+wejThilDlQbVL8cVb2QLT2R8GuSLQLizAfe708y5PU/D/uiX0w/X9og/NdlDR9FiDeBn5bUMbxvj4uZxH3jbdB5yXpgDr2/vzwdiTT+X1K/Lo4v2Mfjwl+gxIx/p0skcm6rXTII4AH4H1ZLHMQwgOboTSnj6695rGkSZPS6hke+xXU5GxwjO8PDvH1UGF6ccggA1CiUgLKp0fQZgzcGJwIMu2ChBgimAiM/9s+pIm1LIrdwi04u9Npm/fdD/iTVw0HBZ5uetrBO3RGPHx1/8rsmKYpKZxHtDL1bAEKZPjutaVNfVQe2S9HeQiGiGEXJvv2nlWV0RJYO8PT39KdaBnO9DTMeUDDfV8m6bnpm+y8XsU12fkAKeo78XgwjzsOL9QbqPOMCGHP7J3cWov2Nm347DpOLR5KrytbmmGQ/anKtQhq/b0270SvuAWDpB+R4rlCEIzdcy4OdeIdM9aBM5f0YGtGjKCNHKk+lmO/qKfHrCNy89b6jlwyojpX+JYBbTDUSmn/LjxSwBWMrcUanGNSx/HBzdhO5SdIB9hrSMPcxyjsORo6sJdYyrmlhFXe6oaxI9YP604a6tW9LOcASNTDYAi2Fq1+BAAAA1kGeIKXEd9E91vB6ieI//O8KlDmeh10GlMiOEWPdB5iUZxIs4fAl7sKZjlwn+Na71M3/a54Dk6B9xFUk79L9WF01pu0ETnR2PtWJcg6/MRpqop0vNXA/WHCqiymCn8I6zH0myQ58JG2JVMp7Z8b2V9/dq8NNMLBqRihqHiDAmGJw1QK/P3aPh1Tua+4gty1gUwfToe8MSw+/KldAACbxvIQ2b9cu1m6+DkwGtWId3PhD7z5dBtZEr/aY/VdjYaktksdBQ7Fq4Ki/Ixn+/PIRTlkjnJLThykAAAB8AZ4ohaIQ/9NKMJyqt+YHbYEYWwRsVZ02b1bXM7I909ZliGMuh2fu10iRhJeejUulq1vYy/Jorntfr0k3/fcq9UQ5z/kQXwo7BlZAXl+Sdy4p5pFw29zDpXP0A1TS3nCsH+j0lu87/ZLYJnjS32wHo+bLaJW5f4divqFb7QAAAJgBnijMkhD/zRD5dO/pmv3j6QPf6rSjUJeSMew3IrreASMjzg+G7oijWEnsthxmn9kBi6TUKZcy2hhAWIMHmYHtuf2kDx1bNDIrW1kbJHUZkYcpxOoo3ePjJ/l/ptf7XVLohJ/0JGsmVTi0S8Dn811ZpEptStQ4TRxqQHV79R2ceOVfi/w+z6EMlB/3mfudQYdOZ06TDviIQQAAAaJBmilJtQIC2tEymAEvqGT9+gJryin9ZpCAWYddqt1jI7eqE6LhOFj6XGREpf+LczyLQX5JI66JaP/cMne1WdMakQP2lAZZGGLJBZQeza6QjvwMCPgbT+biBMmmrjqZb54Jvq9BpbVWv6f1JdeBub0ysHivXHFTbqKYavi9nZ305NQmIVJMp1jfIQ3L9gFvpKOeAsDznL3tPu1d+gcIdxWJ1wsOPHudCvUTFp+C+aexydhHuos707c/b229Hf4HNhbF/dDzPSp6J9cb8eIopHU1WlJTW+luo/pnCYepZ9ouHt44JBka6PS1tXkpd6r06NOqY5z3/mDQcLTseNDKsV7jwRQJINm1zQvkSeCyXxfWgM04MKIfLX1y3hdKkUvDGhaVSde9DFu6OYomIwPf6aKqQfqJIuV0VK90ru6bEMdisZV+TJZZkPG/i0IBsnmW42fwOK+I98eoMQZl2Y9D76KKKhVLoGhI4jfHUC3oxaqdzQo0czDIokjMrYBajGzBFv8/qXhyWW6b/sdvPrCFcfay6LfuG3W9AoN1YF+4v578ynRcAAAAokGeMQyxHf/RPdSE9+u/U//Pz0O/68PLhF0CQU/s3rHg94qYlRb9ozV5y+IazAiKTptHIjvgt6Q2LYX2+4ihGOhhJ3u4bmoR0mxz9TkGWYm7ExKSsCb0QlIw23u3nVNqj7DhKi3OyQQ0v2d6u2ESSP7EADB+gf1N8lh5XL/OK76xNsYYEjAGQVdb1U0jwrNVtq3ANCBdVDPrXqFb54PyRvhScgAAAKkBnjks0hD/004+icceOJzDuvfLVjHriktPlGXp9HmTSaYWe3iMPwdKUMbvep0W6zEXgxQd73S8osJY4RfpgAEPXjvxeXsxBn+ucmdr6aQh/IMWK3frrNaGXKAxFdVxXGpiFgySKXjWM/1bnYOJESEZCTvXMIyg97PdAiVBFAmBDu9Tuf5ROvV4sBfkvZub3RPJBQQQM1z7YUJbI9OIflVyKDDp/yw1Bk/5AAABzUGaOiiNQIC2trRMpgAEv1iiygtxLl//OU1x9rUNtfPbZafHN2ccBv7j2TP/+O9YgqcQbRYAIIo9h4Rj1Zbfz1CbrzM6Uia7zQXeug2PQyVhiurrvTpsYEdH1TLE+BezgEJLSmDSEULgJCX+2k8y3nJCPr58fh5QYHHHpj1p8k/JwdeM7HLsJYn++HtqBGFAllsDcJ331DHd4wNyDUW8Y9lAy1DiaQvRG7lHwAm36HlfPMO5EQg4vLlni1RVvwaQsH0Nvxw7/at2MrV5FdfBKKzZOsVqLrRl5dbz5/L3EgILKWNi1y1UhUz2+BdD1bwZ67DxVTwaOkidhVamseUbRVfNUM4jR5KHiCnQz3KiCZiiRvBlBn70CS7JZo55is3x7xCyFNvL90L5gXlqK5RdUwTUp5PSkcfzuCfqHEBHmrBhhwC6IqjyelqG8IXqIsvABOFmYloEAYl1RPwYpDTBiQCaF69TMCcKoCwaUI+aparSl/yUtLdH4DnHKM5Dp0HQG1JwKAFRAxHQVx4tMqCEF29y7DPK8OTUbDgcKh83YABVO2zCQtfDRkljLaoss7QT3D/PJeruJ9xWpNT2nGkH+dDOzZQxNF/HjwyfG0nSAAAA7UGeQazxEf/KJodD15gRZbwfuDef+RdOD6RZuPJawB78p9RencR+ZF16+gvdVBSdQ0Rcq7Rix8lh+o2Te+dfW+tftMiZ7lDWGSn1YmA5h+R54yEUoF4xm8fxoMI/m8uLs264kR2eGt6RnrlESLcmVAULniXb02oiepqHZX3qZvq9NzjoT4/pN2u8e8yko7Bwd23BTNX7Pn7HmsqDyyxWzyghSQM7///uH/lUgv8eLrNK5SkSGHgoOYc8GZi1kI/6OFvG7zERhMJyEXtS6Xfu06RloJVuDTeAg7KzSdpU6FpJeAjyqu7IggBShhg3EAAAAHwBnkls6IQ/2dGWAndHSCFARnYJZ6ebHVQMt6wtBaihTzNizdqlXN9FvlGeNx/PJ1ZR+GAoZMdP7ksK9lRAY7VHarEVJpFIVo3pHCM7cmvzZfMSkqLDxj8BNtnxosOZ+J8QAfH9caftWaKv0pIjaN+km6JrnkFeVga6osjFAAAApAGeSYzohD/VB96Bk9FJW3lcA4rnL/VN+1M7i/bM6tjqboLRRPI1SBEf1Dx+VZLn9O23o7hEnSSteLBNitvqH1WNnSvbsfZSpK33nVmBD/8qwkEstZwXjAuQ3MbzFW1/dDpq5hskUoqHDU++pAgcs4DpBK6oNKwsON5DTsYWjNFj19YiL+a/xIpHT6NL08JoLvLKE7u+2gCEstnCOS5f/4mZyVxhAAAAlQGeScxEhD/TOo4P+ZP+ecMLoq4XvWQWl0vgjnGnbTroodKc1cK7xkb//HX2vVRvNVWV4Wqp16gChNqW3OeqGz0B697mi2tv0oIp5ZSyjsfkjzDo7UDksJqZZRX+WR8DtQUvzc155npzieVfKn0k8KWyWNPXDeTd/DWe8B8hLOhVdDj/3ivb99wScn/uyTWXv9l3TllzAAAAxAGeSexEhD/TUcQRlRLvqzDzKdxVEcxxnDtoETOTaVN+nxHhuTjFot2KeqtA+IlE6y0mr6KqPpf07Swwjf8R+yOtOIomaCB3V5NMf+KpA//0T68AvkvxsN/f7alZiwEAtu9uYJ4NqEhJq6/Q4ek+3JbOd+CbH04Q2gS7FEPQ2Lk5SO47myZOli2/iHr/nl3arPipo6r6mCrWJLKO3wv+8aW8adVmaNUg+z6GR87aiBbNBhaujKxpaCn1OuDbs7kqYjjJU8AAAACSAZ5KDESEP9NRtlH/quhRn0ayh6qH4BDFCE+ZkzFxgfgFglrlYxzUdKTrbbIVEe4pZErt+0hj2x1Xh4RqeWIN8PKv3sTq7RTC96ZTYJtKe/jjDEnMOGxNH2cYXEu41QH+/FwaR3dK9Om/iuSL6XeJyuU/wn0g2LJZ3uQoty9T3TOhiy482XsfP89dmhwma0pl6pwAAAExQZpKSK1AgLa2trRMpgAAS/9+Yj/G+kpkOJ4bDxXOy0dcZVB0X1YfZWmqmbXzxnR/3at8Rca14BGUxKAfnbJSXa6ZPw4T7LSu3Ayg34AvNyIfUjpt2QwWM1cP/0Hn5y8JRQkveGU0ItCP/ojy5iC1Jfm6sOj5h3xF/UTpKmqPrL+lDRKH5l6ODtyWB33tgIgD3d4pOTtgOzslU4m+a5DNgLHL8v65n71v53BmEsM3tJqojd41mjFtpOEkoJMAl1K9JxTgjfLir7P73NbjoSeWNoTdUZ3Y7Ts9RmGLlr607frgeHqnzYd5+8kFrkBooExBSH1SoSrKwzenaCYVVwdZ6NjeGx2GqbTw6j4lbjMEsQSalQHpUf8uVTyCNyGP7qbk3E2uLsDzYXP1GSTK7jZDG/kAAAGPQZpSyL8CBS2tra0TKYAABf9bjoAxLYfmHsq2t5Q2M5ZgN/YgDsfaMbyadECqGUh2s5E+u+W7/A31O9fBj0nkPymjAM4wWfhDFX5w+gvNtFtWRw0m2ksRorx3QlTwDX2FWVzO6iEmZN9oMIQUS4BKej7prd2DHJKKw60i6L7sgHl7z1j/dYTs2BusOPHLRvdrNIjdkfILGJZdHHRfnNRncpHZ/37bAgXwH8MgHaJIJADVNkRQGPPeDxIzpQl5weB6wwR0zP18BxbY7TeaUN7EuSOVrENWMnR2K493fdDa3zxS2U/uw27kmHZhDux/TE7WLuplIzITwCBRtceYDwHqz9FLHVZda1Bnx9bHHef61MEmr5T98Gagcmdvl8DfYBCsX6u1ghP0v96meQ70LGvmfyXw7SfFb8gYwWJhbDIatvew4SZYX7bJ2rqw8624DCA72sowGdwN+xamYgsmkLIfJKuxpiBvF1j9z+IWvuvSlaPPHqgQL/+PrMvWDtcjjR5ZshsntEGrN2hcPBCwjrfAAAAAxEGeWoxURn/NPdLLsm8UjwahHQWrlrKELrzz1QoLD0r00kJKIZz+B3LeyrJ5nVjEGOY31PmeW0epsNI5eDQiL9kCQutJiJKbqsEi5/0kQuTVD1XypknNUQe1o7GMdWeNP0j7JH0P3vJzX43k2rjgE8C/wtV9GOe6acJecEaqWQ7bxtvFpgHrHN37/JDhfG/NtpNl5AYfSozjJe7kFvkplKhOrqJq+qfCd7k3kbeUD5yaKpisH//+rWet0bHBPbaGwBugUEAAAAB0AZ5ibFIhD9DcVibPw0D94l9YWe9gzsKw0ZYm4xOqUf8FJfNp9+wne8Kv96cGrjI36ujvS1Bd82m1YUwGGFtzV/ZY8ZY6VAGNz6CJqz8+OPoKKBAZRV8XfnU9PNXo/4ly/ZPyITnjrNoH2I/ZABLehXcOQacAAADeAZ5irFyEP9NOPXSruTb80Cm43nUUvFj491eXZ+8zYLr8Olu1i4WGJGW5xLzQYje6jjopjHbGT2hDu+lEtEXQN2TCkcW3s/WwKnzJYiP9qnvP1d/rBc3lTEgyvZjlye8bZ15+qEqqC1kPcJgCMRid2Knq4sq0EcXxh3RoodlRaiF9mpxuRpHnB4yO/MnTKQvXJtbRji6t1oWX5i9CVRPvAxBsc1iFI+OhUXMiefBknGSsfUl1SbESu/rrcdc5sJTAuSg5YAd10B0LZIjIFNvSloab0WBx2/E1OZGSkliYAAABFkGaYujdQIC1S2tra0TKYAAAF/9bjKTEhYpTA7Au5EUNJwbrlR/wwh22KFZ/N7aypVwzPF0omrF3FG1KhUFI5b0QBnL1cBH9bsQlW26xTPJ0IqceVitXSQOn/Cf68SR4kn8bMkR7EVnN+vXgsXOqvQPiz8JuLAf++4DoyEIjTzeMBkEpWMR9ZESoDshpYnaPQuwZT/ruF0YyOKNfsm+V7l/N5wsTqTj/JXTj+wh/Uw97RUBgmldyHLBEhm/cNrfSDSbYTuP+xoawoEk31dxL911OfgMSvmAm3ORBfMyaATjgQ0jES62n2HoFK8r9s0whX909ho49k767Rm60ZgfnhJ0kLm5EoLDDlitKkMfmz5sGvh3lMY7ZAAAB3kGaa4jvAgUtUtra2tEymAAAAwF/c2g3xS0iUmo/cymwAc09P1MwsqrCJVrsBq6NBXL2btp+x+g36p91lwT+tU9GyO38RkiHaMU/SW47TN+2jlRPHibJyFvPRwctZhJKvfbvu1AbETjI49qq4gBxKXI/TLgQYhvDomp5bMGLILRNYLeyFXTmjwu3u+VhtmcjgnXcaA8Yq//M8DLPnEsXz/ut16P1z8E3QsjgvOfzxqH2BXGrIBpuVJ3Pwusjnx2dyyMbepUSJSohxwhQWyYWXpI7rw0QcqlZvGjd+S3t/VV/88jO9zqD4iZnPAPfFAMyaNSav8b5fwGQogZZeNW1xBLVxqkmfEMgeSYFc/dftslc6z6jNC0K8n/NtrTQ/Ovf76e44t6iUMvDuYQiHRm+pODw4OQvTLmmucgJsp27YktmMpxG/oClECnezpenN1lY+DpZAI/8UANfk/uoK310Est4osdvKPQ3PLCWLv4gZAWJJRQ9IS8IP1+2oVAs2/pK8aBr5hNHA4sRoYF6gnVQHL4aU5lcnhWwThSdLzp6c9VFi/zcShS9BlRmPavVKkcv+AN6M4zxNdl/rLWcYLdqcEvPHQP6IH+NjyxdMJmBwRnulYfjJ2U8pqI3yul8WikAAAD1QZ5zLGxFf82XKUXBuIquvuhHNuKxygZFPqvNI1/s7YY0f94fxiHz7iChRGnwn7saQzqRUw9720UWLYiQfpmq5ZwOUHUZ9YCDVGHBEFWtRd5CJqdB9rT/mF+vFdglei2NJswo8nIiGEqXKJkpabnWPnPsyF0T3/IG8CXFqvOOmg0cT+ZoMjuc0YOV4/YCtantT4pv9aClukB/DStkmnlzYat6HgKh9saqx0YEykYSgiLLIj9QKuUmc/m2jMYFS5Rr3xPJlUafrJk5/zb2e4ixHhDXZG21zZZm8D9B2N45x0o76rgVLcipn3QMFKT0WjkEDHqozLAAAADvAZ57DGohD9UH3BGoNKV9JfevkNCdTJfzDh7//MQyf9qg8T73SrwkEi2hqm7xr/p1l38ysQoyqij8c0r+VLfO8A5/8xMs6nWm+ujNc2h1u4n8gEepwggQm9PCxgIcqDE3j3asqW2F4SqmGhlO/btxaXdMsWpRyWd6tl8lAEEyvLKjyA53hD+ST828nKF1jfIMPTATaYt9yWCOxxD2GwsYl47OuvOA8HdiQt6fk2YT1FOLS9sQYo0Um8+lvABS870Ac0X8BNfNCqT57OmnKBHw7xQ0QzJnLohqGpPtzrlVD9SR/+vzan6hw4mH1AEaeh0AAADEAZ57THSEP9NOif/jJUXt+hxfMDvjx+JkscEum9RYPEnNU3uh4tMZbuHXn+vwYQp0tuzTu2iF5co4Jc9PE8m0tApKAQPa39H959es5ODfo6y3uyT8tK09bHyrbxtcb3seCor6bfZ+6pjk17HwAAKoQg8cwW6znpPAnrnIyCgFIwGf3bRP/2+Y5z+Tp3sbKAdjwqLck7IN8ZXY0gz/iBKoGs8DGKbpDnK9wtClpuYBbvPbkBIBaQxPDAS2on/CHcQipbu90AAAAMcBnntsdIQ/01HGDCS5J1UdVnAamlhlOqyCNOLc7VfPqeRBEgL/L4Nkxo/e+nS6TZRXr9K60lb2oLzH1hWveMb9XjQ+fWaI2+a2kBNlbQZ8bUIc3IBvIn+oX01MGcQi32XFnU/yaiIfBCqWAeAtW+Kmb/nW+O6NzTmaFkUJZGuN3sii0vHEzlX8F8k/HohOE32GsVyo7NrmdqdZ/QQUSqC9uPMeC75+q5zfq674T+TIXGffGU8P2CyJbvZQQcvP08exiQ3YP3pxAAACPUGafAagQFqlqltbW1omUwAAAwAD/2TWCz/B6B25DFRmMaGvTVvnI1ENCJHYDO+rGal3tGr2YwAk7jrXEcP7MCnzYlWwL0Iex5N8CGeO1J5ZVzZYc6DzZQ5oFalKkw/fS0vpY+7J4MRJQdbxl4kc+xm8QLiDqkJo/9if6+SHJo3jWGKkCL/Ad7IG8+FL32MDJ38r6zwfnissMYDcGEVuHM+c0I/aiR5G3/huN2fBqr1ib+/JpKORGvxrPi4+ij7XJp/qqXlLdNVJi0/WDl+uaU7MujyFm2I1x433/sbclrOPPUsGT+LHDRUJ/10YQBq3Gm2O1sIF20EKxVoOkPjfYuhqm46HnexDqR3cQUARGDp3GMaCFMMYhvab5Bzt/mOZhrYlDSaRgnjvK7DAq2rEOpciLPMb9aUM8lQLqPDJdCSsT3kq/TocjAYil1oSPRX5wVg7VF4CWUlEVnwjiIJ0wCSPllfelT8FOcztq5VfNUJt4uH5oPG676O4xWFxPTQsMC3Uv0AUKqO+D67ds+kEltwEmdiHAQAKiOYtXF8TJMaP4tXQHQP0osqzbkEHWEpaAsqp99S/TSYgzm+qgmQQfXnS1ud0WHKqsBFbxmL5AJApYJLJub9F71DYJ0SuSGwMZkN1FKgz5qnDj1osW77SRr9QxiLGiHAFeTDdKSVsKrniPDOS/JNmgMnEzXwH0jianiUH/EKxgDO4T2rWMM9tdwGdaF/xqgQLNEhIZyp4ngLBfPa2TV4TtwJIe/GRcQAAAPpBnoPMfKCCHYz/zT3Z/fzNfykBG5tYtjQLqVFkvpVsGIMd8yBUqWemEG75PCe83GDwLwbDQEOq5v/4H/VBP69ee1rH+tPj/+KIJlfdjrQijcwBLE2Bpn1+DROHIIzFDQpj6jAgjw6uAYdo5Jm+w3q1sxP8z8gPXp+/vfJJETzKIsi+ieLcHnO9Bl14Ol3Ao8cvCZLNpX7J6L6/9C4s5ReTqeP7qyTpn8yc1krL7X4NjbJw8jP7WbWI2T4Cc+hx5+f+666wTM3/VJw1KEbgezawqphB9qPXTXf9pqGpz42+HBSv2ht2VTvn4TQbWRQpPuBxjZHy5eO/eC3fAAAAngGei6xqIQ/TUcexyebyvcgLx/TdNvjGeNU5T4fJr+AHI4fitbz/Eqm0r5aVGZGrhul87Vln2/DfOHfq1JFhggEJosfnl+Pf++9S+VgW7Z1PZ53A6+t7HZxPSy3CPHoyt13/n6DLgX/o9HX4d2xhNpSk1dbGEBaXvavTuczERSkzvTi8q4AloQkKZ5wYzpH3tWANPxnG7zrocIEPtPOAAAAAvQGei+x0hD/Q3ekucIbqrsWC3lyBQVTFGr/0e1z27eVRU8dbsnGpFSG28qp1f/c1eKsT7KSEdjVoRAahSO/0DNazrrOVPoeIGStvR8KjpnjZU43QfC1lOP8ZZd9TdIlh/p1AkyA5ooIvyEhaAq5GYgiov0UEaGsi0IID7ng4F97KMsi8iBDlk33zWTri2yn2WkUrJLbcRkbE5aTq7gurLLmGJaYdXaBMS6nw/ehqUnlkMU8daQwDPEQmqJndwQAAAeZBmozmoEBbWqWqW1tbJlMAAAMAAr+FY/B6p84G3c8gU9Qhfk/LTSk9+4S85bb0Um0JL+uuXLsC4hJbS1qfBOYY01sj3IcvhuK8qkc141Mao4mAZ8DgLCn30f6kWYfOptwh2ofyHi6hmq92PrGo+Zb9ZcGBSF5GVncKeYiqdCDSt6Uv6j7dw0pzCzh/sUx3fX6D+vkzTBcneB5We74N8hXjb9hmh2c/yYh1k6YcO95dmoj9MOR9lVWbSMmDkvN5R4Hgwpo165VitaYJ5AMBgJSx/XMc+YId6BQbpBteq+LCy4XNenOKJh3vEiNeVa9SmOOEJ+Vx62wEzQYFnMa0d5/VU6KU4O5DagReEVKXmN0/oWmx1zteeMCFsBEBMzErSxmB0iU85XOBkcR+ZcUKIAQSGnSqOJI1ER0nSmkBRD81Dn3PcOfWUBbibR6Uq4yFW3Q2OET6y27QUlCVddJbtpkhsiTEZk8rVgSFB8SN60sL9nUQ06C1PMnSCd+jNuyZu0XLQr+EtvKjUdUWvT4IubiLETpGdecTIw2UgY/8ryoBpO/Z0dtFmTUuIa5ttr9Wql8juWN0Vc9+3IEXJB5DiqWr0mlI8WAG7NUFfQaypyg2+xs913RTefgdKoeGGIaXoKah6mzXOO8AAAFjQZ6UbHygih2I/9z+FSBVOhnK9/7yvekdaXZa6zQb/6EmrCw66fJdw6M7sm9/7UGrlr1BSs8vkLvbUO/Z72Mtattao9daqyyAd00y3dnnsEN1w/YJEQQFl3ZfGrTO9EtoCg8VSq2UCMEuF1TP8R2TIvpL1ryPzcWxDwLMowgw1kOVjbC65T7/oWeUNDOKJD1Amyc8Q1AEOymUdCqvfWAAIS3ilQivDwS/QkqSxmEJ2fNNqRG1gyLgbORGEgGBhJVhZUBpfL2/O9Id/GZ3a18wah1NMIp74T/T+prPrRoY8M/lRkJ7oQt6QvVfEYhj0f5gekGAU/aPa31TMJtUr86FLhLJdZtPvkK7xMGJeRbLTDUbqdNVzUTjbzHHaXjUWi78KqRdYls+k2t3tjy34Ld3HMSu1FNuBpL7k0KztieekQ70V6RJpm6tdofVNU3tcvGzDzR5R7KRRNRBVbmNzvi/cEzQzQAAANUBnpwsaiEP006OpdZr2x9JPIdZq4ElPOvXVNdIrF3zcB52JySnxepeczM/JxrFxIZA0b9oSCPI9A5h9GqD/y/rSQ0xJZOYEnR0OJ6gM/R9zMTRWBYgC6Ws0g+G+HBKcrQpgKuPbPObrgQ5mnSCD6vEy/li6LUugVgwSHMpt4fgaQolRqVsBhhvmztbuaj2h1jAsF/48zsQBEh909cfcCQW7pk49q4YtxtuQ5sKc6GQUa6q1fY2kK6hw5p1FBCuvTFknHv066+jSMdTd0C/iUYb4lIPA7AAAACyAZ6cTGohD9MkeTC+mDL/OEJPgOwOxBv//tt2NdQjtEnfAhxPcocT6ABcqAOnQJ97f0s3vzCGyvDykIG26Ifqxlmu7qN+zHntcRtcaH7eFZy+csyPggVDbxff9GCx0VteJ7xP/Orzmpkz/pSmG/CAbTA2EWOp1b7ti7uhWp5gAYdVQwjO8lHLcmt4MhVY0eUc6JOzboxYZMFnj/Oi+bQ8jsL//VioezZHU5t/UKqBTw+sGQAAAOgBnpyMdIQ/005fIw/ld6Lv7CI5usWK8nsbcLnCBifIGwvK95nAS/9LozRCTJyNwg4x4vebRMDgzt962hf20GscerWeZt5IgiB1DRwBSOp6x6cfyWuob4iYdjBTHJ1A+NXZ/IItS2nZaIpkD4nf0sEUnh+quCCo+QB0aplT2f0yxAHOssoyxYbXRaQzmZIKfmPp6Ss9p0LAuK9YoVP3cf/2fKOJi6CsvTra4p7Q9Ndx2blBUpbK+jo1RMVBKXnu+QH/zQV5u6FS3Bggkavhf57bneiS+gFOVzV/o9n1lfYDdMWZcowVG8DVAAAA9wGenKx0hD/kKEBXtgpoUWW282YwW/7dZdVU5IgGU7ZvFVMtIT2hDum0cv//nYrJTdtrBpJDf25CBK8LrHLkfIZJKlzVbz8P8IIuhBHzvFM1ku5TDcMli7IN+X+NQ9a93C+ZNyxkkPfdBFzQpVHkMocnD9ExSKDhailvY33BLeaGcKz78Yw+6RYN8ZVm/lIBtIqhrZGXXv14OpgbKoA9ElBnQXpCMeFSShynKjJya6wIUvJLUQYmOvh1aFTeflIgzNBMeeHJamIC2ggHzZoE2gxU0pN8qRzo35jZrhS7kNejtXefLtnL3J8wkdPYk4wch9VvZ9hltUEAAADHAZ6czHSEP+Q+z73xqn7PUpZC0h8tv94b/eOnT55DqwWm4S7DAGqqKQURaEIlBitcf/+Vv3BQWbNtDdnKLOIvjHOmYcAcLEVZIj+v5MnmFYKPcF9t4kyrNvYWKvZz8+ufd2EsmBPmNfdYvwjnJP3NWn3Z8HZG5AsGCZ8n0h+2DtLV/fMMkmVxE7D5LyMWe8UlUoWiP8NtWGioq5yBoQEDg071+2PM469C+IQ6fTtUmE/23TltM4vQYYIZ6SlHiVb9PJDGf1pj1QAAAYdBmp0GoEBbW1qlqltbJlMAAAMAAk+R2exaKXcA0tBoUk9384J2rxKxR5IlEnocsv+HPcuvtSWM4F/xpm2b7TwPyddeTQRagpfidgkVpOQy5wD+PEJIz3yNvdei1TysjHIvMrqDv+/uFASW53vVE2Eq2jL6+hPo/oBN4rR9etVTVfpPrZAQf3yEZSI2KL4HleVV59oXpaGiyG0AsbijHfIjkEvZ/syYZlA33AS07GgTxpBoTwsdBySNVixKz7ck0r0FOxRBGMqp27+wXjsLv7oGQM1Hz5pUp5WkTPmZoaTCSLSfAM69DZ0npOnY5x+HugXdzgspbNbWidTD6shbjI7yoPbOTFPkbY69hOTNzB8e7N07kenFLcpqn//JDshnkPp/xerC+vrXLLupkNR4GVRZi8NjFnr5mFyK+of2xc1/+7yyc7W79cPAfRQFLKmlFzXjHufuaJ1sOkBCrlI3m65YMze2MtW92aEM/xqiQrGlsgOrZBtmBacZp7DBcmYypAory0Z0eGjIAAACPEGapgeBApbW1qlqltSZTAAAAwAJv++Se6K7mQmpqunriOVEh9ZshfwE1eTJ5bn/8bgKMsbx83QP2kUKFeva0S3JkPusCg0tOrjPuVZTOfAtBZwQfdCsHM+Yi0r7/9pIh4Y9+Rcez9+UiLlxLDre3QuAcfK1duv/fFgjLDeQMvrzQgV9dp3uXbq0vSAOCkzYnS2SxX7WZAAtCLzvOmzjf4JXY3ekb3yZPQ9+ZabBcxXZEceVH8XwDBjEfTSZlV66//kJxgZQOuHHAArKx+m2BqGCtVyZDcjzZ/hEtpWiZfz5Wi20Q12HQMNpEKNkjNFYgcdr9/s4FcO9BhxQmfVJ/wnOK4UdCLoCIIMPFTpkpMA7+5Hyq3ZMQdZvRdGszGF0ObFj1WDSKA6lMkhYBbZpa5QCd+6gNzaJN54+KodAo5hXc7vZzILGXrBwj4kLNchMUXOPwyL18/xg40F7eylBe1IvA5qjb/Vnx3LEL1B7VSEcMXxqYiNo7dr4C2D8FP683/G1epg+gqhwo/SMR3kd4dKktv6g7+2SKbcakmsFkBGc0dD6QNuxmk4bsQYyxp3W8nFazs+m2uHbSbwtmBxUv9UWYqFsvLTvgqHfIoXS007egdhR7haaq8UaBlKye+D1d84vt5ih3ygHDM8MgXOt+KThlXhZw2RWLG1mxoEnC/MngoG5Lu3qNYqcX00uwdVc93Qoei73iUSb9XTWvl5V/Ack68XDwi+M/kJ0Bn8CurDJ0MImKYvp/BxSnKYKAAABfEGerYx8oeghjv/+xwOHVDXndL6vBn//8uuRPA2qJFfT/AxTU1ubfs8k+0z7//NR6F6GFDAWWTcF3aIlnYXdd+gZNtHJE8ya58BdtSLd6HpZ68XsRxgecb2rr40mnhUCKQR0DHl/ZSfv9psEXbd1Hl+TgMACpuw+PmYVkCnEZMKfYlYv5/C4vMKOpYnpaB7qP0UGWOKBHn+gJNsnLC+vi1TfZqFPpYs/ymyyF1uCU3lOsWV4Wmv69wH6JZTUOAIJVpV1pJdnt0g1jRe8ki+I0EeL0B6dAWbYYuIFEz5UV7TbgQCbXXi5opCmpuwpEHEMFe7evoJp4UbtCePVCLVQsyGUhNyUx9MoiHrwVytDfv5ineqM+MM0sWgdlliHpwdOVG2C4dktqaH7U0wqFzuIlv9qGHVRp3eBK1lVddpOKujb85LIqrYuPJ2s/FArj38E5iTLYAzSLqy+i0VT7oBeoQb6070j2lmze/lcRWyojT4VV5bmIiwouEbS9q9fAAAAuQGetSxqIQ/6cJwz5XZbQhKBhMV6mLV/pRQySNfLtIhobkOr7vZvFR4STsbs0ZshndOmfg/koBd5dAHqReW+tE1bcPMMywMkW2dJygTKhF1fRr0ezL4PXUcpOzEHKiylnFFOIXZGDpXw9v4z0Rc68ETKWvB6XUcORpwqYg0/FGu25BT0o6YFEM4ZxiJ7DuqlrDdhZV7SfvkBTpmeb+irGjuyfQQhlP/eXd5/1FYIyRQ2fJc56r1EfX0SAAAAxwGetUxqIQ/6t+94tWEzbuk/J6R12i1CzhU2WtP4Q+R8JDSRD29/VRSoyRcgCkRAMStkOWT9mrppUyH5AmtKp/m9/X7oCFlkYM5dYPK9mScGRW3iqZ3ltuJs4hHWH3AakAVCDZ6k8FesmZ0gc8ftmZUoz7qVG/D3hJm/Z8BZ679fSNNFxN6nyX0E5MtHVac2brRMVQEn46FuxpgSkfsVyfRMWrb3YNAldiqRI4o2B5Tu0k8cryg9KOHEHW9wUuZJS3SnSGXgHJAAAACtAZ61bGohD/60zixOYlfiBezRp90Fzts+7K9Zm0/EF6Wbh5IegH+coTGL3NH/wss8DJZHLaZIAtRKbxODB7UOYYx0OPhw/JVSiRM28Blh1H+KsrpxpMLkdyAQKZkMT1Q3KBFLIinZYID9xOvA/fb/ZFTX+yKBMt8rT0G0pm3LCBSENkzwX7fcmicAG2VfS7SUsjYufP1502b5nUntuivCvvyYCNikRWe6XzebjcEAAADZAZ61rHSEP/6IgXzTR/1Z4A/D+jswDXDCfwNxgWHFdy2LRcHYEgyevDc0CC2R9SzZMnvPOZkhZtEiX3P0lMTMWBPy1+fltExJj5gCiQ3qKpTXo65F29vE5NlmlFi4gLFKnfk/s/tT2+ZHMEGkKfKvL/7G1q4OYOZtBXkun74lxWcsrjZ+MAvZpIvcTmpR8VovCEcqZgar0KgCfpakAhMwIN/+UOdCr/pFtwsqhL6sf+7iWp5uOgAUHHqE4QkJ6VskSPJQx1y5vUmJ938K3of4XO+FclBNweFjYQAAARUBnrXMdIQ//oiBV6sGbrXGBWpuLVSVx0Bqf4H4Iq0MhXKrTOlqFLAIYAIQkmZ4ZI9bJ5qfxOcL4NBXCDxbo0CpMg4oCnREy1iDkJDkTLjk+zLlVXMEnNbOCEooRYy51xlaMWilBYGm41vzu+Vr4WdB3MqGB2/onWGJlhwWs85zQGQJgqgen2Hxjkwb1bUcDPlkK56Es2VLfx6HzCGQcTWXUMn8EDMUlb3ETrKWrly2nIBPSItScHwguvH7BBNgKLGJWnHqzmXa0naCJuJED/grMHMRTCR7YMyjjb30gu5/nL4R2+mp08PVuqo/rX/JHK5E/qn5PirvhTl/pTv4E+ID8am4otjNeRGBjZcfLrLnCET+djmBAAAA1AGetex0hD/1jj8qj/rmBgv/8XKMHjRmi7I6Se9n1/MGmoT+36/9A+Uq9Qvd9doLRTsWs8hX8ZVcCIRans+jwnLuDM+IbOp+SnkC5X+Y/rNA5QMBJDtwFl5z3P9AUoCKTXEfEUk6NyA7Rz7101esMiwGQz9smEvE4u9bjOV8+cDUB1SADndZLz02l/HX2jyTHKOP1ONPPJGucrGDLZ06QFeNt5FVs59EwMgCy0szsW5iN8B8noDZR5vqPWwrDu6VZBb6dM4r8Hn7iUcuK44RZQ57n1TAAAAB3kGatoagQFqltbWqWqUmUwAAAwACT/1PVE7fbwraw9XyPEhPCfgRdylILIb1Yl/EUC0rv+0/Yj0nrlJffdXNk21AWNAenvCxP/LydAX7MrYngM3lCjYH6CQKopQZyKuAgxAzRmKh35Cauqa+TviRrKvqpTBed9BIP5XGFEB7fsDpBkltRUi/NeEqNQe+BQ+2msTyUsIGKWU76DitU/5tb0v8H2m8jCVdPcDXsPlJOTa/v1if2cDUWuCxUST4IHGBxYX9ZenHfec8Yu2nIrBcgBUNjx87T+oqnAr1VhbNgmIHDGK4beRiZIURBQKnZ2aT/EtFFfWbSCDTPLxBfGQXH1VyQUnoBVEd8d/1FDulnUfiD1al0gguj85XoJhx9XWwVzbP7arAb3nphw9zMlUbDE4tZwwyz0qNb3SFqSlpE+qOO9pKBqFYgIcgOAfheYbC1Bbv8GauxWx7UnPx9DYWN2ppe7VdCMkzgPhcdqcF9e0pRIhcXHOF6LGtbxFNqxmjZoQGtaZ74du2O0sLNUn5mIa07/B0Cjx/0TVREvyLBcY4ZdSf2FqQlYbKv+I7onw0g5+VgZhhvd+uNPLHa4IXq2LNro70lqMhM/YZJLVB28AHk/fhh41MNu9tBAZQP3wAAADMQZ6+THyh6CGM//5A1QDT7FjTPk3YmLjUPdD4BjBwlEfEgDe8KCN/5ymEiiawVqD3P+9gouiq6SJocaqt9tmO5QWJK+vcSh+rfKnVEBlLmgvFoccpxrxw6QVrtu6Htxv9CBAoN9dXxqPQ8QQeAkjq8Isw25bY/6gtwHb9/IqxzDZ8ZlHxXez0RzrxOEcv1djtT11nVLl5hADMaBDp59hC9ugfwhyG9/2L4+ZO+S0gbUR4V6Fcf7IQpEzlrwhr2bQwfQfiWcfgVALHRt3JAAAAkwGexixqIQ/+8pW9V3r+z48IBEDBTEU5q/seiWtCkPxFfRtTOWBnp5eIQzlmplRVEMrCFdrPVVddydXZ4TSCtXHGs+cfr8Yfg0+bogi3vADzXsiTtEYAYFYIdA6uclYhK2KyA04i2tqnkSck/b9zbCvzowkQAz9M9SXq21sNX84Uw77mbg8raFpR5TbZTMXynB4hgAAAANwBnsZsdIQ//uNZDx8r913NMD6CHCylpGW6ABrkzQPWCRyVAcx2Q2929D4Rv8jHqAR4s+W5DSNfbbHty9o13VHE6Q7uLGrXSiRj27YKrjiGIT62oDM0Te65F4HK1Fnm5HBWpkACAqmr1puvjqouJLdcRchQ0cQgXJla3aS43oBlk8/6Yf1fsOu7eBK0U+RD6af2W9KyuclEOimAvrgW34OPEGf8h7n8yjOO4QP4X/aPidkxyQWADFUTyYbwcfsXiwi8kxzxD4erfJ8A9QsmjzaZGPs3JzKzYOgdZIWAAAABL0GaxqagQFtapbW1qlomUwAAAwACT+4VFglci8CijxVCNYwdNOc2NfpTgUU/HJn3cvtz9pNCcVJfcUP94a06Lqbgm2mwmnpJ6MuhH5r6O0ynCeI/OAOKD6WMFHECq1mYw51P9Rl/Ix9lUQkao6BDWubZS77YwwcYrh8mzAAFAd7iGhl6Wkxgdc/OzfdT4LC7SjP8+xpbKH1kJMxcRSC9+aisVPjrm5VNocGESJMtJIPdleHtLHvKLM78ndpaDfecEQv/pVZByS+6IcXU9jGDA0W2HwJpEq1TMAqYuIS/FahbtZBobhml7ZfB/Dx7qjeVvwm29FzdlPLruaRoG+W81FPhhOsABBrpNLc/EJYFIUg/rPAhExk98drQefbyuGVYwOKj3tPHDAKpaTkYoOZwVwAAAbRBms9ngQKW1qltbWqUmUwAAAMACEP/lyohTsaJQeKBZJH2uuXjoqFz/amqFi4v2pDIubwIz7Wi4J3X3QtAEHQ4zFb8DD4OET+h5Zkr4q3ziy8WYBRlf789HKCow/7SJe82KLcCpkHDDaZjdw72l6tV4w/9daDll4JBAuROJjJD9d/hIUGeKB/Ou8TeM+Zemm28RNCNSEomqysJCb/49B6YKp519JbP8Fh89nvX07A+XEW2mqhmj9p9nCHEU6Tur2LESmEr0vx7e/fuYFpogutDZxx6LL05udep7IdJnrl1HG/RHY9lpl/GIxyXKcZ+ZitKUVi9BlYYIV9pVRK+7nh6SbgyDrEEa6gN8TdSQdn1P1qexX/aDsIw8dTmV3IF0cz2zQByqLwQc6tMWWVQxvsC2ODDdDmSv7plYIIxy+TJgKZvZdrA8gqJ0u0sSxwcBgWhhWNhzWSEzNFAov8hjbRyXvj/Cx8x2Ga24VziNvhOOIeRQtGbxVUYOOp7dAgIcPHKQu/nESrCFz0LikVLBnmTSAeBi/hLSQjELkaaDgfKCVncqYVNwNiVj3zkZKPheQ3UOt2AAAABHkGe1wx8oeghiv/Kugkya5SKYjKX/wn9hNKdfoOcNghpcyQr3//hpBpszp1SVHWmwXcEbVS1FAdiR0hB/2o0bU86WYpW+dMFD/RPviQMN84pVDqtdEt2c2AREdHzdkBDqR9SHRmtyssIG1AAHJ5N2+V/xB0lQxAl6KpY+xpxN/LVrMRDGWNUp4QjcctNVLq4fhS2eotksYKFtQM8sRHGK2GNhge+LgB9wr0kVZP1xZdu2oIfhd05rloZqZjv5ugdKXAZbGOh/7iupUCHX/46hwQM2d3GeK4WGHuYUvYbSf1JgwE02VOgJTfIX+ZffYI5hl0ljjenGLdFGJnpkkWvgFprYpkDKOjMGECwX0eC8YmHX4DvL8oqArquhgqOWSkAAADjAZ7ezGohD9NRxjfQRFIAeVGQw2cEY9E0gg43uTpaOuv2/jH3a4byH/7/+dFfsZlt5I3Qk61CAo8/OTJ+qlagA0zS+ZagGVmHCUaERsYcGY5bOId3/7/t1adNRMeG/hRXTJgesj6k+8lEo5ypKaGarC8TQfXzr2BUhh/vitemJohAOswaix0T4/TZj7bb9fqoPvuVi4HiOYDoPeRn464vvJ4a8HTWZSFXv7vCpwGhNIKaveJD6+5PS5v5rWZFm3AywI+6gX8PHb8JO4Kt8XgEiwmhAp6eTkMF9ZdClgWK6bPIt4EAAACyAZ7e7GohD9NRxjgOkg6A+YI+BH0As+WSzrJeXTY6k/oUDltwJr4t2J6w0r+QWZfr2j2M/GaOEX3SiE/gsGfanL9LHje+NvUSaklr0GrdKDXVY36ZZ1P2cQqf2M04OkeK4Btfoxu6NCGcAv775HOBW00Rk5CVn9oWbOsRdYYhfupv2e8fbA30Bpt4pw/UB8JQjiQX96XxjXsBXmMy3ckaPRjbVMTPtccqZsiPqq62sYpIFgAAAPoBnt8sdIQ/0046PVNUHnNAo/ojPjnUR2mVD+7nN1RVuEyt3pSm164a+CTfGIcHIkjLBfwC+7CdRHgo42l1b7bRpKAzXA0+WVJ1IQoksLw4vwNpmVaEqX28kzV2Dln2nX9DdzSMfhqRfIrgVtLlo5OqgIiWpuIswXUU2GsKX/0LfL8UA0PUXeb49DgLDBkmyXAfcSSfAUvDa+//8CgDE0h+Va5e/YWT8kVnOTfcsg2kPudlpXMb9f4PZIbJc6bbsCPS0mG0xN2qjrtzCseBo88GrwvrICG5niu2V8nP43W70xazPbwbWmavXeJh86vmoFDrBgiVZtvjWaKBAAAAtQGe30x0hD/TJMQQ13bcL/UaFfTs7FpX1wloWv0f//nC6/9aCbm8SNE8oLvxTLt09YJNpN5BCJnLLxR5hE9Z8WaaqowX6AfpMk9QMUDNuP3EJYc/O7WZu4Hxc9VNMKFiLTmr+a8yecXLQZTjzNEVHgZF/Y9UjoXJDWe59bLpq6gPpF5G1mhk13+F8X8C12hr8lW/+/Ej66Tw+pJfydijVTTa729i+MKcnlA6d0Ti7Cj7yby9xlg="
}
#endif
