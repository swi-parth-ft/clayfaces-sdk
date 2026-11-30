import Compression
import Foundation

/// A raw DEFLATE block from the Blender asset compiler.
nonisolated struct StudioPackedBlock: Decodable, Sendable {
    let length: Int
    let data: Data

    func unpack() throws -> Data {
        guard length >= 0, length < 64 * 1024 * 1024, !data.isEmpty else { throw StudioRenderError.ended }
        if length == 0 { return Data() }
        var output = Data(count: length + 1)
        let written = output.withUnsafeMutableBytes { destination in
            data.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, destination.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, source.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == length else { throw StudioRenderError.ended }
        output.removeLast()
        return output
    }
}
