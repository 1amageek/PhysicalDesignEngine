import Darwin

/// Cosine and sine sums over the first index of a square matrix whose side is a power of two.
///
/// Every step combines complete rows, so the compiler can vectorize it and the order of the
/// additions is fixed.
struct CosineTransform {
    enum Kind {
        /// Sum of x[j] cos(pi u (2j + 1) / 2n) for each u.
        case analysis
        /// Sum of x[u] cos(pi u (2j + 1) / 2n) for each j.
        case cosines
        /// Sum of x[u] sin(pi u (2j + 1) / 2n) for each j.
        case sines
    }

    let side: Int
    /// cos and sin of pi u / 2n.
    private let phases: [(cos: Double, sin: Double)]
    /// cos and sin of 2 pi k / n.
    private let roots: [(cos: Double, sin: Double)]
    private let reversed: [Int]
    private var real: [Double]
    private var imaginary: [Double]

    init(side: Int) {
        precondition(side >= 2 && side & (side - 1) == 0)
        self.side = side
        phases = (0..<side).map { (__cospi(Double($0) / Double(2 * side)), __sinpi(Double($0) / Double(2 * side))) }
        roots = (0..<(side / 2)).map { (__cospi(Double(2 * $0) / Double(side)), __sinpi(Double(2 * $0) / Double(side))) }
        let bits = side.trailingZeroBitCount
        reversed = (0..<side).map { index in (0..<bits).reduce(0) { $0 | ((index >> $1) & 1) << (bits - 1 - $1) } }
        real = [Double](repeating: 0, count: side * side)
        imaginary = real
    }

    /// Replaces the matrix by its transform along the first index.
    mutating func apply(_ kind: Kind, to matrix: inout [Double]) {
        precondition(matrix.count == side * side)
        let n = side, reversed = reversed, phases = phases, roots = roots
        matrix.withUnsafeMutableBufferPointer { x in
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    switch kind {
                    case .analysis:
                        for j in 0..<n {
                            // Even rows ascend and odd rows descend.
                            let target = reversed[j % 2 == 0 ? j / 2 : n - 1 - j / 2] * n
                            for c in 0..<n {
                                re[target + c] = x[j * n + c]
                                im[target + c] = 0
                            }
                        }
                        Self.transform(re, im, side: n, roots: roots, sign: -1)
                        for u in 0..<n {
                            let (cosine, sine) = phases[u]
                            for c in 0..<n { x[u * n + c] = re[u * n + c] * cosine + im[u * n + c] * sine }
                        }
                    case .cosines, .sines:
                        let isSine = kind == .sines
                        /// The row that holds the coefficient of an index, or `nil` for zero.
                        func row(_ u: Int) -> Int? {
                            if isSine { return u == 0 || u == n ? nil : n - u }
                            return u == n ? nil : u
                        }
                        for u in 0..<n {
                            let (cosine, sine) = phases[u], target = reversed[u] * n
                            let first = row(u), second = u == 0 ? nil : row(n - u), scale = u == 0 ? 1.0 : 0.5
                            for c in 0..<n {
                                let a = first.map { x[$0 * n + c] * scale } ?? 0, b = second.map { x[$0 * n + c] * scale } ?? 0
                                re[target + c] = a * cosine + b * sine
                                im[target + c] = a * sine - b * cosine
                            }
                        }
                        Self.transform(re, im, side: n, roots: roots, sign: 1)
                        for j in 0..<n {
                            let source = (j % 2 == 0 ? j / 2 : n - 1 - j / 2) * n
                            let sign = isSine && j % 2 == 1 ? -1.0 : 1.0
                            for c in 0..<n { x[j * n + c] = sign * re[source + c] }
                        }
                    }
                }
            }
        }
    }

    /// The butterflies of a Fourier transform whose input rows are in bit-reversed order.
    private static func transform(_ re: UnsafeMutableBufferPointer<Double>, _ im: UnsafeMutableBufferPointer<Double>, side n: Int,
                                  roots: [(cos: Double, sin: Double)], sign: Double) {
        var half = 1
        while half < n {
            let step = n / (2 * half)
            for k in 0..<half {
                let cosine = roots[k * step].cos, sine = sign * roots[k * step].sin
                var top = k
                while top < n {
                    let a = top * n, b = (top + half) * n
                    for c in 0..<n {
                        let x = re[b + c] * cosine - im[b + c] * sine, y = re[b + c] * sine + im[b + c] * cosine
                        re[b + c] = re[a + c] - x
                        im[b + c] = im[a + c] - y
                        re[a + c] += x
                        im[a + c] += y
                    }
                    top += 2 * half
                }
            }
            half *= 2
        }
    }

    /// Exchanges the two indices of the matrix.
    func transpose(_ matrix: inout [Double]) {
        let n = side, block = 16
        matrix.withUnsafeMutableBufferPointer { x in
            for top in stride(from: 0, to: n, by: block) {
                for left in stride(from: top, to: n, by: block) {
                    for i in top..<min(n, top + block) {
                        for j in max(left, i + 1)..<max(max(left, i + 1), min(n, left + block)) { x.swapAt(i * n + j, j * n + i) }
                    }
                }
            }
        }
    }
}
