import Foundation
import simd

/// Static head rotations and rig weights compiled by Art/Luma/compile_sticker_faces.py.
nonisolated enum LumaStickerFaceCatalog {
    struct Pose: Decodable, Sendable {
        let orientation: SIMD4<Float>
        let weights: [String: Float]

        var rotation: simd_quatf { simd_normalize(simd_quatf(vector: orientation)) }
    }

    static let ids = poses.keys.sorted()

    static func pose(for id: String) -> Pose? { poses[id] }

    private static let poses: [String: Pose] = {
        guard let url = Bundle.module.url(forResource: "LumaStickerFaces", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let poses = try? JSONDecoder().decode([String: Pose].self, from: data) else { return [:] }
        return poses
    }()
}
