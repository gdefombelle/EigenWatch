import Foundation

/// QR Model 2, version 5-L, byte mode, mask 0. watchOS has no Core Image QR generator.
struct PairingQR {
    static let size = 37
    let modules: [[Bool]]

    init?(_ value: String) {
        let bytes = Array(value.utf8)
        guard bytes.count <= 106 else { return nil }

        var bits = [Bool]()
        func append(_ value: Int, count: Int) {
            for bit in (0..<count).reversed() { bits.append(value & (1 << bit) != 0) }
        }
        append(4, count: 4)
        append(bytes.count, count: 8)
        for byte in bytes { append(Int(byte), count: 8) }
        append(0, count: 4)
        var data = stride(from: 0, to: bits.count, by: 8).map { start in
            bits[start..<start + 8].reduce(UInt8(0)) { ($0 << 1) | ($1 ? 1 : 0) }
        }
        for index in data.count..<108 {
            data.append((index - bits.count / 8).isMultiple(of: 2) ? 0xEC : 0x11)
        }
        let codewords = data + Self.correction(for: data)

        let size = Self.size
        var grid = Array(repeating: Array<Bool?>(repeating: nil, count: size), count: size)
        func set(_ x: Int, _ y: Int, _ dark: Bool) {
            guard (0..<size).contains(x), (0..<size).contains(y) else { return }
            grid[y][x] = dark
        }
        for i in 0..<size {
            set(6, i, i.isMultiple(of: 2))
            set(i, 6, i.isMultiple(of: 2))
        }
        for (x, y) in [(3, 3), (size - 4, 3), (3, size - 4)] {
            for dy in -4...4 {
                for dx in -4...4 {
                    let distance = max(abs(dx), abs(dy))
                    set(x + dx, y + dy, distance != 2 && distance != 4)
                }
            }
        }
        for dy in -2...2 {
            for dx in -2...2 { set(30 + dx, 30 + dy, max(abs(dx), abs(dy)) != 1) }
        }

        func format(_ bit: Int) -> Bool { 0x77C4 & (1 << bit) != 0 }
        for bit in 0..<6 { set(8, bit, format(bit)) }
        set(8, 7, format(6))
        set(8, 8, format(7))
        set(7, 8, format(8))
        for bit in 9..<15 { set(14 - bit, 8, format(bit)) }
        for bit in 0..<8 { set(size - 1 - bit, 8, format(bit)) }
        for bit in 8..<15 { set(8, size - 15 + bit, format(bit)) }
        set(8, size - 8, true)

        var offset = 0
        var right = size - 1
        var upward = true
        while right >= 1 {
            if right == 6 { right = 5 }
            for step in 0..<size {
                let y = upward ? size - 1 - step : step
                for x in [right, right - 1] where grid[y][x] == nil {
                    var dark = false
                    if offset < codewords.count * 8 {
                        dark = codewords[offset / 8] & (1 << (7 - offset % 8)) != 0
                    }
                    set(x, y, dark != (x + y).isMultiple(of: 2))
                    offset += 1
                }
            }
            right -= 2
            upward.toggle()
        }
        modules = grid.map { row in row.map { $0 == true } }
    }

    private static func correction(for data: [UInt8]) -> [UInt8] {
        let degree = 26
        var polynomial = [UInt8](repeating: 0, count: degree)
        polynomial[degree - 1] = 1
        var root: UInt8 = 1
        for _ in 0..<degree {
            for i in polynomial.indices {
                polynomial[i] = multiply(polynomial[i], root)
                if i + 1 < degree { polynomial[i] ^= polynomial[i + 1] }
            }
            root = multiply(root, 2)
        }

        var remainder = [UInt8](repeating: 0, count: degree)
        for byte in data {
            let factor = byte ^ remainder.removeFirst()
            remainder.append(0)
            for i in remainder.indices { remainder[i] ^= multiply(polynomial[i], factor) }
        }
        return remainder
    }

    private static func multiply(_ lhs: UInt8, _ rhs: UInt8) -> UInt8 {
        var result: UInt8 = 0
        for i in (0..<8).reversed() {
            let reduction: UInt8 = result & 0x80 == 0 ? 0 : 0x1D
            result = (result << 1) ^ reduction
            if (rhs >> i) & 1 == 1 { result ^= lhs }
        }
        return result
    }
}
