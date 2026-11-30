import CryptoKit
import ImageIO
import SwiftUI
import Synchronization
import simd
import UniformTypeIdentifiers

/// The same neutral portrait can be framed for the editor or the smaller animated stage.
nonisolated final class ClayfacesPoster: Sendable {
    let image: CGImage
    let skull: SIMD4<Float>

    static let bundled = Bundle.module.url(forResource: "LumaDefault-Neutral", withExtension: "png").flatMap(read)

    static func read(_ url: URL) -> ClayfacesPoster? {
        guard FileManager.default.fileExists(atPath: url.path),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let png = info[kCGImagePropertyPNGDictionary] as? [CFString: Any],
              let coordinates = png[kCGImagePropertyPNGDescription] as? String,
              let skull = try? JSONDecoder().decode(SIMD4<Float>.self, from: Data(coordinates.utf8)),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return ClayfacesPoster(image: image, skull: skull)
    }

    init(image: CGImage, skull: SIMD4<Float>) {
        self.image = image
        self.skull = skull
    }
}

actor ClayfacesPosterCache {
    static let shared = ClayfacesPosterCache()
    private let memory = Mutex(NSCache<NSString, ClayfacesPoster>())
    private var pending: [String: Task<Void, Error>] = [:]
    // Bump the directory version when the neutral camera or avatar artwork changes.
    private let directory = URL.cachesDirectory.appending(path: "Clayfaces/Portraits-v1", directoryHint: .isDirectory)

    init() { memory.withLock { $0.totalCostLimit = 12 * 1024 * 1024 } }

    nonisolated private func key(_ look: AvatarRecipe) throws -> String {
        SHA256.hash(data: try look.encoded()).map { String(format: "%02x", $0) }.joined()
    }

    private func cache(_ poster: ClayfacesPoster, key: String) {
        memory.withLock { $0.setObject(poster, forKey: key as NSString, cost: poster.image.bytesPerRow * poster.image.height) }
    }

    nonisolated func inMemory(for look: AvatarRecipe) -> ClayfacesPoster? {
        guard let key = try? key(look) else { return nil }
        return memory.withLock { $0.object(forKey: key as NSString) }
    }

    private func read(_ key: String) -> ClayfacesPoster? {
        if let hit = memory.withLock({ $0.object(forKey: key as NSString) }) { return hit }
        let url = directory.appending(path: key + ".png")
        guard let poster = ClayfacesPoster.read(url) else { return nil }
        cache(poster, key: key)
        return poster
    }

    func saved(for look: AvatarRecipe) -> ClayfacesPoster? {
        guard let key = try? key(look) else { return nil }
        return read(key)
    }

    func prepare(for look: AvatarRecipe, surface: StudioSurface, gpu: StudioGPU) async throws {
        let key = try key(look)
        if let work = pending[key] { return try await work.value }
        if read(key) != nil { return }
        let work = Task {
            let image = try await StudioPortrait.render(surface, gpu: gpu, pose: nil)
            let poster = ClayfacesPoster(image: image, skull: surface.portraitSkull)
            try write(poster, key: key)
            cache(poster, key: key)
        }
        pending[key] = work
        defer { pending[key] = nil }
        try await work.value
    }

    private func write(_ poster: ClayfacesPoster, key: String) throws {
        let data = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw StudioRenderError.ended
        }
        let coordinates = String(decoding: try JSONEncoder().encode(poster.skull), as: UTF8.self)
        let metadata = [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: coordinates]]
        CGImageDestinationAddImage(output, poster.image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(output) else { throw StudioRenderError.ended }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try (data as Data).write(to: directory.appending(path: key + ".png"), options: .atomic)
        let dates: Set<URLResourceKey> = [.contentModificationDateKey]
        if let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(dates)),
           entries.count > 32 {
            let snapshots = entries.filter { $0.pathExtension == "png" }.map {
                ($0, (try? $0.resourceValues(forKeys: dates).contentModificationDate) ?? .distantPast)
            }
            for (url, _) in snapshots.sorted(by: { $0.1 > $1.1 }).dropFirst(32) {
                try? fm.removeItem(at: url)
            }
        }
    }
}

struct ClayfacesPosterView: View {
    let appearance: AvatarRecipe
    let stageFraming: Bool
    @State private var poster: ClayfacesPoster?
    @State private var checkedDisk = false

    init(appearance: AvatarRecipe, stageFraming: Bool) {
        self.appearance = appearance
        self.stageFraming = stageFraming
        let warm = ClayfacesPosterCache.shared.inMemory(for: appearance)
        _poster = State(initialValue: warm ?? (appearance == AvatarRecipe() ? ClayfacesPoster.bundled : nil))
    }

    var body: some View {
        GeometryReader { bounds in
            let side = min(bounds.size.width, bounds.size.height)
            let skull = poster?.skull ?? SIMD4(0.5, 0.09070, 0.5, 0.90443)
            let crown = SIMD2(skull.x, skull.y), chin = SIMD2(skull.z, skull.w)
            let scale = stageFraming ? CGFloat(StudioSurface.expressionHeadFraction / max(0.01, simd_distance(crown, chin))) : 1
            let center = stageFraming ? (crown + chin) / 2 : SIMD2<Float>(repeating: 0.5)
            Group {
                if let poster {
                    Image(decorative: poster.image, scale: 1).resizable()
                } else if checkedDisk {
                    Image(systemName: "person.crop.circle").resizable().scaledToFit()
                        .padding(side * scale * 0.12).foregroundStyle(.quaternary)
                }
            }
            .frame(width: side * scale, height: side * scale)
            .position(x: bounds.size.width / 2 + side * scale * CGFloat(0.5 - center.x),
                      y: bounds.size.height / 2 + side * scale * CGFloat(0.5 - center.y))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Avatar preview")
        .allowsHitTesting(false)
        .task(id: appearance) {
            guard poster == nil else { return }
            let saved = await ClayfacesPosterCache.shared.saved(for: appearance)
            guard !Task.isCancelled else { return }
            poster = saved
            checkedDisk = true
        }
    }
}
