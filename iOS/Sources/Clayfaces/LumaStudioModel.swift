import Foundation

nonisolated struct StudioField: Decodable, Identifiable {
    struct Option: Decodable, Hashable {
        let name: String
        let value: Int
    }
    let id, section, category, name, kind: String
    let initial: Double
    let options: [Option]
    let tileStart: Int?
}

nonisolated struct StudioPalette: Decodable {
    let skinNames: [String]
    let skin: [[[Double]]]
    let swatches: [String: [[Double]]]

    func skinRGB(_ index: Int, shade: Double) -> [Double] {
        let row = skin[skin.indices.contains(index) ? index : 12]
        let position = (min(1, max(-1, shade)) + 1) / 2 * Double(row.count - 1)
        let low = Int(position), high = min(low + 1, row.count - 1)
        return (0..<3).map { row[low][$0] + (row[high][$0] - row[low][$0]) * (position - Double(low)) }
    }

    func pigment(_ look: StudioLook) -> [Double] {
        func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        let rgb = skinRGB(look.skin, shade: look.shade)
        let yellow = skinRGB(12, shade: 0)
        return (0..<3).map { linear(rgb[$0]) / linear(yellow[$0]) * [0.84, 0.57, 0.14][$0] }
    }
}

typealias StudioLook = AvatarRecipe

struct StudioCatalog {
    static let bundled = try? StudioCatalog()
    let fields: [StudioField]
    let palette: StudioPalette
    private let defaults: [String: Double]

    init() throws {
        func read<T: Decodable>(_ name: String) throws -> T {
            guard let url = Bundle.module.url(forResource: name, withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        }
        fields = try read("LumaControls")
        palette = try read("LumaPalette")
        defaults = Dictionary(uniqueKeysWithValues: fields.map { ($0.id, $0.initial) })
    }

    func overrides(_ look: StudioLook) -> [String: Double] {
        look.values.filter { defaults[$0.key] != $0.value }
    }

    func compatible(_ look: StudioLook) -> StudioLook {
        var result = StudioLook(skin: palette.skin.indices.contains(look.skin) ? look.skin : 12,
                                shade: min(1, max(-1, look.shade)))
        for field in fields {
            guard let value = look.values[field.id], value.isFinite, value != field.initial else { continue }
            switch field.kind {
            case "Float": result.values[field.id] = min(1, max(-1, value))
            case "Bool": result.values[field.id] = value == 0 ? 0 : 1
            default:
                if field.options.contains(where: { Double($0.value) == value }) { result.values[field.id] = value }
            }
        }
        return result
    }

    func request(for look: StudioLook, body: Bool = false) -> StudioRequest {
        StudioRequest(values: overrides(look), tone: palette.pigment(look), body: body,
                      mesh: true, skin: look.skin, shade: look.shade)
    }

    var categories: [String] {
        fields.reduce(into: []) { if !$0.contains($1.category) { $0.append($1.category) } }
    }

}

nonisolated struct StudioRequest: Encodable, Equatable {
    var values: [String: Double]
    var tone: [Double]
    var pose = "Neutral"
    var yaw = 0.0
    var body = false
    var size = 420
    var mesh = false
    var usdz = false
    var rig = true
    var previewOnly = false
    var ticket: String?
    var skin = 12
    var shade = 0.0
}

