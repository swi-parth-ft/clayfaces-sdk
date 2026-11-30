import SwiftUI
import simd

@MainActor
final class IOSAvatarViewport {
    static let shared = IOSAvatarViewport()
    struct Frame {
        let request: StudioRequest
        let gpu: StudioGPU
        let surface: StudioSurface
    }
    private(set) var last: Frame?
    private var pending: (StudioRequest, UUID, Task<Frame, Error>)?

    func frame(for request: StudioRequest) async throws -> Frame {
        if let last, last.request == request { return last }
        if let pending, pending.0 == request { return try await pending.2.value }
        pending?.2.cancel()
        let id = UUID()
        let work = Task {
            let gpu = try await StudioGPU.shared.value
            let surface = try await StudioNativeAppearance.surface(for: request, device: gpu)
            try Task.checkCancellation()
            return Frame(request: request, gpu: gpu, surface: surface)
        }
        pending = (request, id, work)
        defer { if pending?.1 == id { pending = nil } }
        let next = try await work.value
        if pending?.1 == id { last = next }
        return next
    }
}

struct IOSAvatarEditor: View {
    let finish: () -> Void
    let save: (AvatarRecipe) -> Void
    let catalog: StudioCatalog
    @State private var look: StudioLook
    @State private var frame: IOSAvatarViewport.Frame?
    @State private var firstFramePresented = false
    @State private var category = "Skin"
    @State private var pose = "Neutral"
    @State private var weights: [String: Float] = [:]
    @State private var muscles = false
    @State private var orientation = StudioTrackball.forward
    @GestureState private var drag: simd_quatf?
    @State private var zoom = 1.0
    @GestureState private var magnification = 1.0
    @State private var error: String?
    @State private var retry = 0
    @State private var saving = false

    init(catalog: StudioCatalog, saved: AvatarRecipe, save: @escaping (AvatarRecipe) -> Void, finish: @escaping () -> Void) {
        self.finish = finish
        self.save = save
        self.catalog = catalog
        _look = State(initialValue: saved)
        let warm = IOSAvatarViewport.shared.last
        _frame = State(initialValue: warm?.request == catalog.request(for: saved) ? warm : nil)
    }

    private struct Load: Equatable { let request: StudioRequest; let retry: Int }
    private var request: StudioRequest { catalog.request(for: look) }

    var body: some View {
        NavigationStack {
            GeometryReader { area in
                VStack(spacing: 0) {
                    preview.frame(height: min(340, max(96, area.size.height * 0.39)))
                    HStack {
                        Picker("Expression", selection: $pose) {
                            ForEach(StudioExpression.presets.map(\.0), id: \.self) { Text($0) }
                            if pose == "Custom" { Text("Custom").tag("Custom") }
                        }.labelsHidden()
                        Spacer()
                        Button("Facial controls", systemImage: "slider.horizontal.3") { muscles = true }.labelStyle(.iconOnly)
                    }.padding(.horizontal).padding(.vertical, 5)
                    Divider()
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            HStack(spacing: 5) {
                                ForEach(catalog.categories, id: \.self) { name in
                                    Button(name) { category = name }
                                        .buttonStyle(.bordered)
                                        .tint(category == name ? .accentColor : .secondary)
                                        .id(name)
                                        .accessibilityAddTraits(category == name ? .isSelected : [])
                                }
                            }.padding(.horizontal)
                        }.scrollIndicators(.hidden).padding(.vertical, 6)
                        .onChange(of: category) { _, name in
                            withAnimation { reader.scrollTo(name, anchor: .center) }
                        }
                    }
                    Divider()
                    StudioControls(catalog: catalog, category: category, look: $look, pose: $pose).id(category)
                }
            }
            .navigationTitle("Edit Avatar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finish() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Avatar options", systemImage: "ellipsis.circle") {
                        Button("Face forward") { orientation = StudioTrackball.forward; zoom = 1 }
                        Button("Start from basic face") {
                            look = StudioLook(); category = "Skin"; pose = "Neutral"
                            orientation = StudioTrackball.forward; zoom = 1
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { saving = true }.disabled(frame?.request != request || error != nil)
                }
            }
        }
        .disabled(saving)
        .task(id: saving) {
            guard saving, let frame else { return }
            let selected = look
            try? await ClayfacesPosterCache.shared.prepare(for: catalog.compatible(selected), surface: frame.surface, gpu: frame.gpu)
            guard !Task.isCancelled else { return }
            save(selected)
            finish()
        }
        .onAppear { IOSAvatarOpenTiming.start = .now }
        .task(id: Load(request: request, retry: retry)) {
            let target = request
            error = nil
            do {
                let next = try await IOSAvatarViewport.shared.frame(for: target)
                try Task.checkCancellation()
                frame = next
            } catch where Task.isCancelled { }
            catch { self.error = error.localizedDescription }
        }
        .onChange(of: pose) { _, next in if next != "Custom" { weights = StudioExpression.weights(for: next) } }
        .sheet(isPresented: $muscles) {
            StudioFacialControls(channels: frame?.surface.controls ?? [], weights: Binding(get: { weights }, set: { weights = $0; pose = "Custom" }))
                .presentationDetents([.large])
        }
    }

    private var preview: some View {
        GeometryReader { area in
            ZStack {
                if let frame {
                    StudioExpressionPreview(gpu: frame.gpu, surface: frame.surface, orientation: (drag ?? orientation),
                        zoom: min(2.5, max(0.6, zoom * magnification)), target: weights, manual: muscles,
                        onFirstFrame: { firstFramePresented = true })
                        .allowsHitTesting(false)
                }
                if !firstFramePresented {
                    ClayfacesPosterView(appearance: look, stageFraming: false).id(look)
                }
                if let error {
                    VStack { Text(error); Button("Retry") { retry += 1 } }
                        .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture().updating($drag) { value, state, _ in state = rotation(value, in: area.size) }
                .onEnded { orientation = rotation($0, in: area.size) })
            .simultaneousGesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { zoom = min(2.5, max(0.6, zoom * $0.magnification)) })
            .onTapGesture(count: 2) { orientation = StudioTrackball.forward; zoom = 1 }
            .accessibilityLabel("Avatar preview")
        }
    }

    private func rotation(_ drag: DragGesture.Value, in size: CGSize) -> simd_quatf {
        let from = StudioTrackball.vector(drag.startLocation, size: size)
        let to = StudioTrackball.vector(drag.location, size: size)
        return simd_normalize(simd_quatf(from: from, to: to) * orientation)
    }
}
