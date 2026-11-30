import Foundation
import simd

/// Evaluates the moving hair's shadow beneath a selected, fitted hat.
nonisolated enum StudioWearableShadow {
    private typealias Point = SIMD3<Float>

    private static let samples: [(Point, Float)] = {
        let samples: [(Float, Float, Float)] = [
            (-0.0436, 0.5500, 0.09566), (0.0136, 0.6200, 0.08866), (-0.0436, 0.6200, 0.08139),
            (0.0136, 0.5500, 0.06632), (0.0136, 0.4800, 0.08507), (-0.1009, 0.6900, 0.07305),
            (-0.1582, 0.7600, 0.07832), (-0.3300, 0.4100, 0.08272), (0.0136, 0.6900, 0.03473),
            (0.0709, 0.7600, 0.08164), (0.0709, 0.6900, 0.05147), (-0.2155, 0.7600, 0.03180),
            (-0.2155, 0.8300, 0.09148), (-0.0436, 0.6900, 0.02012), (0.0709, 0.5500, 0.03757)
        ]
        return samples.map { (simd_normalize(Point($0.0, -1, $0.1)), $0.2) }
    }()

    private struct Triangle {
        let origin, edge1, edge2, minimum, maximum: Point

        init(_ a: Point, _ b: Point, _ c: Point) {
            origin = a
            edge1 = b - a
            edge2 = c - a
            minimum = simd_min(a, simd_min(b, c))
            maximum = simd_max(a, simd_max(b, c))
        }

        func intersects(_ start: Point, _ direction: Point) -> Bool {
            let cross = simd_cross(direction, edge2)
            let determinant = simd_dot(edge1, cross)
            guard abs(determinant) >= 1e-8 else { return false }
            let inverse = 1 / determinant
            let difference = start - origin
            let u = simd_dot(difference, cross) * inverse
            guard u >= 0, u <= 1 else { return false }
            let perpendicular = simd_cross(difference, edge1)
            let v = simd_dot(direction, perpendicular) * inverse
            guard v >= 0, u + v <= 1 else { return false }
            let distance = simd_dot(edge2, perpendicular) * inverse
            return distance > 1e-5 && distance <= 0.65
        }
    }

    private struct Node {
        let minimum, maximum: Point
        let span: Range<Int>
        var children: (Int, Int)?

        func intersects(_ start: Point, _ inverse: Point) -> Bool {
            let a = (minimum - start) * inverse
            let b = (maximum - start) * inverse
            let enter = simd_max(simd_min(a, b), .zero)
            let exit = simd_min(simd_max(a, b), Point(repeating: 0.65))
            return max(enter.x, max(enter.y, enter.z)) <= min(exit.x, min(exit.y, exit.z))
        }
    }

    private struct Tree {
        var triangles: [Triangle]
        var nodes: [Node] = []

        init(points: [Point], indices: [Int]) {
            triangles = stride(from: 0, to: indices.count, by: 3).map { i in
                Triangle(points[indices[i]], points[indices[i + 1]], points[indices[i + 2]])
            }
            if !triangles.isEmpty { _ = build(triangles.indices) }
        }

        mutating func build(_ range: Range<Int>) -> Int {
            var minimum = Point(repeating: .infinity), maximum = -minimum
            for i in range {
                minimum = simd_min(minimum, triangles[i].minimum)
                maximum = simd_max(maximum, triangles[i].maximum)
            }
            let index = nodes.count
            nodes.append(Node(minimum: minimum, maximum: maximum, span: range, children: nil))
            if range.count > 8 {
                let extent = maximum - minimum
                let axis = extent.x >= extent.y && extent.x >= extent.z ? 0 : extent.y >= extent.z ? 1 : 2
                triangles[range].sort {
                    $0.minimum[axis] + $0.maximum[axis] < $1.minimum[axis] + $1.maximum[axis]
                }
                let middle = range.lowerBound + range.count / 2
                let left = build(range.lowerBound..<middle)
                let right = build(middle..<range.upperBound)
                nodes[index].children = (left, right)
            }
            return index
        }

        func blocked(_ start: Point, _ direction: Point, _ inverse: Point, node index: Int) -> Bool {
            let node = nodes[index]
            guard node.intersects(start, inverse) else { return false }
            if let (left, right) = node.children {
                return blocked(start, direction, inverse, node: left) || blocked(start, direction, inverse, node: right)
            }
            return node.span.contains { triangles[$0].intersects(start, direction) }
        }
    }

    static func hair(_ hairVertices: Data, indices hairIndexData: Data,
                     under hatVertices: Data, indices hatIndexData: Data) -> [Float]? {
        let hair = positions(hairVertices), hat = positions(hatVertices)
        guard let hairIndices = indices(hairIndexData, limit: hair.count),
              let hatIndices = indices(hatIndexData, limit: hat.count), !hatIndices.isEmpty else { return nil }
        let tree = Tree(points: hat, indices: hatIndices)
        var normals = [Point](repeating: .zero, count: hair.count)
        var neighbors = [[Int]](repeating: [], count: hair.count)
        for i in stride(from: 0, to: hairIndices.count, by: 3) {
            let a = hairIndices[i], b = hairIndices[i + 1], c = hairIndices[i + 2]
            let cross = simd_cross(hair[b] - hair[a], hair[c] - hair[a])
            if simd_length_squared(cross) > 1e-16 {
                let normal = simd_normalize(cross)
                normals[a] += normal
                normals[b] += normal
                normals[c] += normal
            }
            for (vertex, edge) in [(a, b), (a, c), (b, a), (b, c), (c, a), (c, b)] where !neighbors[vertex].contains(edge) {
                neighbors[vertex].append(edge)
            }
        }
        let rays = samples.map { (direction, weight) in (direction, 1 / direction, weight) }
        let key = Point(0, -0.876, 0.483)
        var values = [Float](repeating: 0, count: hair.count)
        for i in hair.indices {
            if i % 512 == 0, Task.isCancelled { return nil }
            let normal = simd_length_squared(normals[i]) > 0 ? simd_normalize(normals[i]) : .zero
            let start = hair[i] + 0.0015 * normal
            let direct = min(1, max(0, simd_dot(normal, key) * 1.7 + 0.05))
            let response = 0.65 + 0.35 * direct
            for (direction, inverse, weight) in rays where tree.blocked(start, direction, inverse, node: 0) {
                values[i] += weight * response
            }
        }
        return values.indices.map { i in
            let adjacent = neighbors[i]
            let weight: Float = 0.25
            let sum = adjacent.reduce(Float.zero) { $0 + values[$1] }
            return (values[i] + weight * sum) / (1 + weight * Float(adjacent.count))
        }
    }

    private static func positions(_ data: Data) -> [Point] {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            stride(from: 0, to: bytes.count, by: 16).map {
                let p = bytes.loadUnaligned(fromByteOffset: $0, as: SIMD4<Float>.self)
                return Point(p.x, p.y, p.z)
            }
        }
    }

    private static func indices(_ data: Data, limit: Int) -> [Int]? {
        guard data.count.isMultiple(of: 12) else { return nil }
        let values = data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            stride(from: 0, to: bytes.count, by: 4).map {
                Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
            }
        }
        return values.allSatisfy { $0 < limit } ? values : nil
    }
}
