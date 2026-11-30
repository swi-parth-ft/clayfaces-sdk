import Foundation
import Synchronization

/// Assembles the visible parts and the fitted facial morphs without launching Blender.
nonisolated enum StudioNativeAppearance {
    private static let basicData: Data? = Bundle.module.url(forResource: "LumaBasic", withExtension: "lumamesh")
        .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }

    private struct Key: Equatable, Sendable {
        let request: StudioRequest
        let device: ObjectIdentifier
        let layout: LumaNotchLayout?
    }
    private struct Mesh: Sendable {
        let key: Key
        let surface: StudioSurface
    }
    private static let recent = Mutex<[Mesh]>([])
    private static let geometry = Mutex<[Mesh]>([])

    @concurrent static func surface(for request: StudioRequest, device: StudioGPU,
                                    layout: LumaNotchLayout? = nil) async throws -> StudioSurface {
        let key = Key(request: request, device: ObjectIdentifier(device), layout: layout)
        if let hit = recent.withLock({ $0.first { $0.key == key } }) { return hit.surface }
        try Task.checkCancellation()
        let mesh: StudioSurface
        if let cached = await StudioSurfaceCache.shared.read(request),
           let framed = packet(cached, layout: layout), let exact = try? await StudioSurface.load(framed, renderer: device) {
            mesh = exact
        } else if let fit = try await assemble(request, device: device, layout: layout) {
            mesh = fit
        } else if let compiled = StudioCompiledPresets.packet(for: request),
                  let framed = packet(compiled, layout: layout) {
            mesh = try await StudioSurface.load(framed, renderer: device)
        } else {
            throw StudioRenderError.render("Clayfaces could not load the compiled parts for this avatar.")
        }
        try Task.checkCancellation()
        remember(Mesh(key: key, surface: mesh), in: recent, limit: 6)
        return mesh
    }

    private static func remember(_ mesh: Mesh, in cache: borrowing Mutex<[Mesh]>, limit: Int) {
        cache.withLock { entries in
            entries.removeAll { $0.key == mesh.key }
            entries.insert(mesh, at: 0)
            if entries.count > limit { entries.removeLast() }
        }
    }

    private static func packet(_ data: Data, layout: LumaNotchLayout?) -> Data? {
        switch layout {
        case nil: data
        case .headAndHands: StudioNotchBody.headPacket(data)
        }
    }

    private struct Head: Sendable {
        let wear, face: [String: Double]
        let packet: Data
        let smallEars: Bool
    }
    private static let lastHead = Mutex<Head?>(nil)

    private static func shapedHead(wear: StudioRequest, face: [String: Double]) async throws -> Head? {
        if let cached = lastHead.withLock({ $0 }), cached.wear == wear.values && cached.face == face {
            return cached
        }
        let base: Data?
        if wear.values.isEmpty { base = basicData }
        else { base = await StudioWearablePresets.packetForDefaultComplexion(for: wear) }
        try Task.checkCancellation()
        guard let base, let packet = try StudioFaceShapes.applying(face, to: base) else { return nil }
        struct EarFit: Decodable { let wearableSmallEars: Bool? }
        let smallEars = !wear.values.isEmpty && (try? PropertyListDecoder().decode(EarFit.self, from: base))?.wearableSmallEars == true
        let head = Head(wear: wear.values, face: face, packet: packet, smallEars: smallEars)
        lastHead.withLock { $0 = head }
        return head
    }

    private static func assemble(_ request: StudioRequest, device: StudioGPU,
                                 layout: LumaNotchLayout?) async throws -> StudioSurface? {
        guard request.mesh, !request.usdz, request.rig else { return nil }
        var wear = request
        wear.body = false
        let eyes = StudioEyePigments.Selection(values: request.values)
        let controls = StudioEyePigments.removingControls(from: request.values)
        let face = controls.filter { StudioFaceShapes.fields.contains($0.key) }
        let paint = controls.filter { StudioFacePaint.fields.contains($0.key) }
        let accessories = controls.filter { StudioAccessories.keys.contains($0.key) }
        let finishes = controls.filter { StudioAccessoryPigments.fields.contains($0.key) }
        wear.values = controls.filter { face[$0.key] == nil && accessories[$0.key] == nil && paint[$0.key] == nil && finishes[$0.key] == nil }
        guard wear.values.keys.allSatisfy(StudioWearablePresets.appearanceFields.contains) else { return nil }
        guard let shaped = try await shapedHead(wear: wear, face: face) else { return nil }
        var unpainted = request
        unpainted.values = StudioEyePigments.removingControls(from: request.values).filter { !StudioFacePaint.fields.contains($0.key) }
        if !request.body {
            // Skin and makeup on a head use the existing geometry and rig buffers.
            unpainted.skin = 12
            unpainted.shade = 0
            unpainted.tone = []
        }
        let key = Key(request: unpainted, device: ObjectIdentifier(device), layout: layout)
        var mesh: StudioSurface
        if let hit = geometry.withLock({ $0.first { $0.key == key } }) {
            mesh = hit.surface
        } else {
            guard let head = try StudioAccessories.applying(accessories, pigments: finishes,
                        hat: wear.values["Headwear/Style"].flatMap(Int.init(exactly:)), to: shaped.packet) else { return nil }
            try Task.checkCancellation()
            guard let framed = packet(head, layout: layout) else { return nil }
            mesh = try await StudioSurface.load(framed, renderer: device)
            remember(Mesh(key: key, surface: mesh), in: geometry, limit: 3)
        }
        if request.skin != 12 || request.shade != 0 {
            let correction = try StudioFaceShapes.lightCorrection(for: face, smallEars: shaped.smallEars)
            guard let colored = try StudioBasicSkin.bundled?.applyingToCanonicalHead(mesh, skin: request.skin, shade: request.shade,
                                                                                     shapeLighting: correction, renderer: device) else { return nil }
            mesh = colored
        }
        guard let painted = try StudioFacePaint.applying(paint, to: mesh, device: device) else { return nil }
        mesh = painted
        if !eyes.isNeutral {
            guard let colored = StudioEyePigments.bundled?.applying(eyes, to: mesh, renderer: device) else { return nil }
            mesh = colored
        }
        return mesh
    }
}
