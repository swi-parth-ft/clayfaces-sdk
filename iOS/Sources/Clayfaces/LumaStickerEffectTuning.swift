import Foundation
import Observation

@MainActor
@Observable
final class LumaStickerEffectTuning {
    static let shared = LumaStickerEffectTuning()
    static let storageKey = "luma.notch.stickerEffects.tuning.v1"

    private struct Entry: Codable, Equatable {
        var whole = LumaStickerEffectAdjustment.identity
        var elements: [String: LumaStickerEffectAdjustment] = [:]

        var isEmpty: Bool { whole == .identity && elements.isEmpty }
    }

    @ObservationIgnored private let storage: UserDefaults
    private var entries: [String: Entry]
    var hasOverrides: Bool { !entries.isEmpty }

    init(storage: UserDefaults = ClayfacesStageDefaults.storage) {
        self.storage = storage
        let saved = storage.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = saved.compactMapValues { entry in
            let clean = Entry(whole: entry.whole.clamped(), elements: entry.elements.compactMapValues {
                let adjustment = $0.clamped()
                return adjustment == .identity ? nil : adjustment
            })
            return clean.isEmpty ? nil : clean
        }
    }

    func settings(for sticker: String, element: String? = nil) -> LumaStickerEffectAdjustment {
        guard let entry = entries[sticker] else { return .identity }
        if let element { return entry.elements[element] ?? .identity }
        return entry.whole
    }

    func elementSettings(for sticker: String) -> [String: LumaStickerEffectAdjustment] {
        entries[sticker]?.elements ?? [:]
    }

    func hasOverrides(for sticker: String) -> Bool {
        entries[sticker] != nil
    }

    func set(_ settings: LumaStickerEffectAdjustment, for sticker: String, element: String? = nil) {
        let settings = settings.clamped()
        var entry = entries[sticker] ?? Entry()
        if let element {
            entry.elements[element] = settings == .identity ? nil : settings
        } else {
            entry.whole = settings
        }
        let next = entry.isEmpty ? nil : entry
        guard entries[sticker] != next else { return }
        entries[sticker] = next
        persist()
    }

    func resetAction(_ sticker: String) {
        guard entries.removeValue(forKey: sticker) != nil else { return }
        persist()
    }

    func resetAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        persist()
    }

    private func persist() {
        if entries.isEmpty {
            storage.removeObject(forKey: Self.storageKey)
        } else if let data = try? JSONEncoder().encode(entries) {
            storage.set(data, forKey: Self.storageKey)
        }
    }
}
