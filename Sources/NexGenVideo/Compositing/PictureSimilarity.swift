import Foundation

/// One 8-bit picture plane without row padding.
struct PicturePlane: Sendable, Equatable {
    let width: Int
    let height: Int
    let samples: [UInt8]
}

/// Structural similarity (SSIM) as ffmpeg's `ssim` filter computes it: 8×8 windows every 4 pixels, averaged.
enum PictureSimilarity {
    // (0.01 · 255)² · 64 and (0.03 · 255)² · 64 · 63, rounded like the filter does.
    private static let luminanceConstant = 416.0
    private static let structureConstant = 235_963.0

    private struct Sums {
        var first = 0, second = 0, squares = 0, products = 0

        static func + (lhs: Sums, rhs: Sums) -> Sums {
            Sums(first: lhs.first + rhs.first, second: lhs.second + rhs.second,
                 squares: lhs.squares + rhs.squares, products: lhs.products + rhs.products)
        }
    }

    /// 1 for identical planes; nil when the planes differ in size or hold no complete window.
    static func structural(_ first: PicturePlane, _ second: PicturePlane) -> Double? {
        let columns = first.width / 4, rows = first.height / 4
        guard first.width == second.width, first.height == second.height, columns > 1, rows > 1,
              first.samples.count == first.width * first.height,
              second.samples.count == first.samples.count else { return nil }
        let total = first.samples.withUnsafeBufferPointer { a in
            second.samples.withUnsafeBufferPointer { b in
                sumOfWindows(a, b, width: first.width, columns: columns, rows: rows)
            }
        }
        let value = total / Double((columns - 1) * (rows - 1))
        return value.isFinite ? min(1, value) : nil
    }

    private static func sumOfWindows(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>,
                                     width: Int, columns: Int, rows: Int) -> Double {
        var total = 0.0
        var above = blocks(a, b, row: 0, width: width, columns: columns)
        for row in 1..<rows {
            let current = blocks(a, b, row: row, width: width, columns: columns)
            for column in 0..<(columns - 1) {
                total += similarity(above[column] + above[column + 1] + current[column] + current[column + 1])
            }
            above = current
        }
        return total
    }

    private static func blocks(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>,
                               row: Int, width: Int, columns: Int) -> [Sums] {
        var result = [Sums](repeating: Sums(), count: columns)
        for column in 0..<columns {
            var sums = Sums()
            for y in (row * 4)..<(row * 4 + 4) {
                let start = y * width + column * 4
                for index in start..<(start + 4) {
                    let p = Int(a[index]), q = Int(b[index])
                    sums.first += p
                    sums.second += q
                    sums.squares += p * p + q * q
                    sums.products += p * q
                }
            }
            result[column] = sums
        }
        return result
    }

    private static func similarity(_ window: Sums) -> Double {
        let squaredMeans = window.first * window.first + window.second * window.second
        let productOfMeans = window.first * window.second
        let variances = window.squares * 64 - squaredMeans
        let covariance = window.products * 64 - productOfMeans
        return (Double(2 * productOfMeans) + luminanceConstant) * (Double(2 * covariance) + structureConstant)
            / ((Double(squaredMeans) + luminanceConstant) * (Double(variances) + structureConstant))
    }
}
