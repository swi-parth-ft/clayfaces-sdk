import Foundation

/// Version 1 addresses the bundled appearance controls by their stable catalog IDs.
public nonisolated struct AvatarRecipe: Codable, Hashable, Sendable {
    public var values: [String: Double]
    public var skin: Int
    public var shade: Double

    public init(values: [String: Double] = [:], skin: Int = 12, shade: Double = 0) {
        self.values = values
        self.skin = skin
        self.shade = shade
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data?) -> Self? {
        guard let data, data.count <= 32_768, let look = try? JSONDecoder().decode(Self.self, from: data),
              (0..<256).contains(look.skin), (-1...1).contains(look.shade), look.values.count <= 512,
              look.values.allSatisfy({ $0.key.utf8.count <= 128 && (-65536...65536).contains($0.value) })
        else { return nil }
        return look
    }
}
