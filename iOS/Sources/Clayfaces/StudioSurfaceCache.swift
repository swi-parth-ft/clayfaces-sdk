import CryptoKit
import Foundation

/// Disk cache for the worker's immutable fitted meshes. The authored assets and
/// exporter version determine compatibility across installs and app updates.
actor StudioSurfaceCache {
    static let shared = StudioSurfaceCache()
    private let folder = URL.cachesDirectory.appending(path: "Luma Meshes")
    private let signature: Data

    init() {
        let inputs = ["Luma-Clothing.blend","LumaStudio.py","LumaRig.py","LumaSurface.py","LumaExtraRig.py","LumaFabric.py",
                      "LumaFacialTargets.npz","LumaSkinResponse.npz","LumaBasic.lumamesh",
                      "LumaEyeDetail.png","LumaFaceDetail.png","LumaFaceDetailFair.png"]
        let values = inputs.compactMap { file -> String? in
            guard let url = Bundle.module.url(forResource: file, withExtension: nil),
                  let meta = try? url.resourceValues(forKeys: [.fileSizeKey,.contentModificationDateKey]) else { return nil }
            return "\(file)/\(meta.fileSize ?? 0)/\(meta.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        signature = Data((["material-\(3)"] + values).joined(separator: "|").utf8)
    }

    private func url(_ request: StudioRequest) throws -> URL {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var hash = SHA256(); hash.update(data: signature); hash.update(data: try encoder.encode(request))
        return folder.appending(path: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
    func read(_ request: StudioRequest) -> Data? {
        guard let path = try? url(request), let data = try? Data(contentsOf: path, options: .mappedIfSafe) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: path.path)
        return data
    }
    func write(_ data: Data, for request: StudioRequest) {
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url(request), options: .atomic)
            let keys: Set<URLResourceKey> = [.fileSizeKey,.contentModificationDateKey]
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
            let dated = files.compactMap { url in (try? url.resourceValues(forKeys: keys)).map { (url, $0) } }
            var bytes = 0
            for (url, meta) in dated.sorted(by: { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }) {
                bytes += meta.fileSize ?? 0
                if bytes > 64 * 1024 * 1024 { try? fm.removeItem(at: url) }
            }
        } catch { /* A cache miss can always be rebuilt from the authored scene. */ }
    }
}
