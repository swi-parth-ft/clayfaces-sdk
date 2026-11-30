import SwiftUI
import simd

/// The composed figure is prepared once per look. The reveal drives only the pose weights.
@MainActor enum StudioNotchAvatarView {
    struct Prepared: Sendable {
        let look: StudioLook
        let layout: LumaNotchLayout
        let device: StudioGPU
        let surface: StudioSurface
    }

    private struct Request: Hashable {
        let look: StudioLook
        let layout: LumaNotchLayout
    }
    private static var recent: [Prepared] = []
    private static var pending: [Request: Task<Prepared?, Error>] = [:]

    static let restingHands = LumaNotchHandScene(layout: .headAndHands)

    static func prepareForPlayback(look: StudioLook) async throws -> Prepared {
        async let avatar = prepare(look: look, layout: .headAndHands)
        await restingHands.loadRestingHands()
        guard let prepared = try await avatar else { throw StudioRenderError.missingModel }
        try Task.checkCancellation()
        return prepared
    }

    @MainActor static func prepare(look: StudioLook, layout: LumaNotchLayout) async throws -> Prepared? {
        let request = Request(look: look, layout: layout)
        if let index = recent.firstIndex(where: { $0.layout == layout && $0.look == look }) {
            let avatar = recent.remove(at: index)
            recent.append(avatar)
            return avatar
        }
        if let task = pending[request] {
            let avatar = try await task.value
            try Task.checkCancellation()
            return avatar
        }
        let task = Task { try await build(look: look, layout: layout, device: StudioGPU.shared.value) }
        pending[request] = task
        defer { pending[request] = nil }
        let avatar = try await task.value
        if let avatar {
            recent.append(avatar)
            if recent.count > 3 { recent.removeFirst() }
        }
        try Task.checkCancellation()
        return avatar
    }

    @MainActor private static func build(look: StudioLook, layout: LumaNotchLayout, device: StudioGPU) async throws -> Prepared? {
        guard let catalog = StudioCatalog.bundled else { throw StudioRenderError.missingModel }
        let request = catalog.request(for: catalog.compatible(look))
        let surface = try await StudioNativeAppearance.surface(for: request, device: device, layout: layout)
        return Prepared(look: look, layout: layout, device: device, surface: surface)
    }
}
