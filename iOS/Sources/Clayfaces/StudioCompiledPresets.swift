import Compression
import Foundation

/// Authoring-time mesh packets for independent head, nose and ear choices.
nonisolated struct StudioCompiledPresets: Sendable {
    private struct Choice: Hashable {
        let field: String
        let value: Int
    }

    private struct Entry: Decodable, Sendable {
        let field: String
        let value, offset, compressed, decoded: Int
        let patches: [[Int]]
    }

    private struct Manifest: Decodable {
        let defaults: [String: Double]
        let baseCompressed, baseDecoded: Int
        let entries: [Entry]
    }

    private static let defaultTone = [0.84, 0.57, 0.14]
    private static let bundled: Self? = {
        guard let url = Bundle.module.url(forResource: "LumaPresets", withExtension: "lumapack"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return Self(data)
    }()

    private let archive: Data
    private let payloadStart: Int
    private let base: Data
    private let defaults: [String: Double]
    private let entries: [Choice: Entry]

    init?(_ data: Data) {
        let headerSize = 12
        guard data.count >= headerSize, data.starts(with: "LUMAPCK1".utf8) else { return nil }
        let manifestSize = data.withUnsafeBytes { bytes in
            Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
        }
        guard manifestSize <= min(data.count - headerSize, 1_000_000) else { return nil }
        let payloadStart = headerSize + manifestSize
        let manifestRange = (data.startIndex + headerSize)..<(data.startIndex + payloadStart)
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data[manifestRange]),
              let base = Self.decompress(data, at: payloadStart, count: manifest.baseCompressed,
                                         decoded: manifest.baseDecoded) else { return nil }
        var entries: [Choice: Entry] = [:]
        for entry in manifest.entries {
            let choice = Choice(field: entry.field, value: entry.value)
            guard entries[choice] == nil, entry.offset >= manifest.baseCompressed,
                  entry.offset <= data.count - payloadStart else { return nil }
            entries[choice] = entry
        }
        archive = data
        self.payloadStart = payloadStart
        self.base = base
        defaults = manifest.defaults
        self.entries = entries
    }

    static func packet(for request: StudioRequest) -> Data? {
        guard request.skin == 12, request.shade == 0, request.tone == defaultTone else { return nil }
        return bundled?.packetForDefaultComplexion(for: request)
    }

    /// Supplies neutral-complexion geometry for the editor's temporary color transfer.
    static func packetForDefaultComplexion(for request: StudioRequest) -> Data? {
        bundled?.packetForDefaultComplexion(for: request)
    }

    func packetForDefaultComplexion(for request: StudioRequest) -> Data? {
        guard request.mesh, request.rig, !request.usdz, !request.body, !request.previewOnly,
              request.pose == "Neutral" else { return nil }
        let selection = request.values.filter { defaults[$0.key] != $0.value }
        guard !selection.isEmpty else { return base }
        guard selection.count == 1, let (field, value) = selection.first,
              let ordinal = Int(exactly: value), let entry = entries[Choice(field: field, value: ordinal)],
              var result = Self.decompress(archive, at: payloadStart + entry.offset, count: entry.compressed,
                                           decoded: entry.decoded) else { return nil }

        var previousEnd = 0
        for patch in entry.patches {
            guard patch.count == 3 else { return nil }
            let (start, length, reference) = (patch[0], patch[1], patch[2])
            guard length > 0, start >= previousEnd, start <= result.count, reference >= 0,
                  reference <= base.count, length <= result.count - start, length <= base.count - reference
            else { return nil }
            previousEnd = start + length
        }
        let patches = entry.patches
        base.withUnsafeBytes { original in
            result.withUnsafeMutableBytes { bytes in
                let source = original.baseAddress!
                let destination = bytes.baseAddress!
                for patch in patches {
                    Self.restore(destination: destination.advanced(by: patch[0]),
                                 source: source.advanced(by: patch[2]), count: patch[1])
                }
            }
        }
        return result
    }

    private static func decompress(_ data: Data, at start: Int, count: Int, decoded: Int) -> Data? {
        guard count > 0, start >= 0, start <= data.count, count <= data.count - start,
              (1...64_000_000).contains(decoded) else { return nil }
        var output = Data(count: decoded + 1)
        let length = data.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, decoded + 1,
                                          source.bindMemory(to: UInt8.self).baseAddress!.advanced(by: start),
                                          count, nil, COMPRESSION_ZLIB)
            }
        }
        guard length == decoded else { return nil }
        output.removeLast()
        return output
    }

    private static func restore(destination: UnsafeMutableRawPointer, source: UnsafeRawPointer, count: Int) {
        var index = 0
        while index < count && Int(bitPattern: destination.advanced(by: index)) % 8 != 0 {
            let value = destination.load(fromByteOffset: index, as: UInt8.self)
                ^ source.load(fromByteOffset: index, as: UInt8.self)
            destination.storeBytes(of: value, toByteOffset: index, as: UInt8.self)
            index += 1
        }
        while index + 8 <= count {
            let value = destination.load(fromByteOffset: index, as: UInt64.self)
                ^ source.loadUnaligned(fromByteOffset: index, as: UInt64.self)
            destination.storeBytes(of: value, toByteOffset: index, as: UInt64.self)
            index += 8
        }
        while index < count {
            let value = destination.load(fromByteOffset: index, as: UInt8.self)
                ^ source.load(fromByteOffset: index, as: UInt8.self)
            destination.storeBytes(of: value, toByteOffset: index, as: UInt8.self)
            index += 1
        }
    }
}
