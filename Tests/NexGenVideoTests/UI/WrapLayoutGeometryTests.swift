import CoreGraphics
import Testing
@testable import NexGenVideo

@Suite("Wrap layout geometry")
struct WrapLayoutGeometryTests {
    @Test func emptyInputHasZeroGeometry() {
        let result = WrapLayoutGeometry.arrange(
            sizes: [],
            maxWidth: 100,
            spacing: 6
        )

        #expect(result.origins.isEmpty)
        #expect(result.size == .zero)
    }

    @Test func wrapsAtFiniteWidthDeterministically() {
        let result = WrapLayoutGeometry.arrange(
            sizes: [
                CGSize(width: 40, height: 10),
                CGSize(width: 50, height: 12),
                CGSize(width: 30, height: 8),
            ],
            maxWidth: 100,
            spacing: 6
        )

        #expect(result.origins == [
            CGPoint(x: 0, y: 1),
            CGPoint(x: 46, y: 0),
            CGPoint(x: 0, y: 18),
        ])
        #expect(result.size == CGSize(width: 96, height: 26))
    }

    @Test func unspecifiedWidthKeepsOneNaturalRow() {
        let result = WrapLayoutGeometry.arrange(
            sizes: [
                CGSize(width: 40, height: 10),
                CGSize(width: 50, height: 12),
            ],
            maxWidth: nil,
            spacing: 6
        )

        #expect(result.origins == [
            CGPoint(x: 0, y: 1),
            CGPoint(x: 46, y: 0),
        ])
        #expect(result.size == CGSize(width: 96, height: 12))
    }

    @Test func reportedWidthPreservesTheMeasuredWrapping() {
        let sizes = [
            CGSize(width: 40, height: 10),
            CGSize(width: 50, height: 12),
            CGSize(width: 30, height: 8),
        ]
        let measured = WrapLayoutGeometry.arrange(
            sizes: sizes,
            maxWidth: 100,
            spacing: 6
        )
        let placed = WrapLayoutGeometry.arrange(
            sizes: sizes,
            maxWidth: measured.size.width,
            spacing: 6
        )

        #expect(placed.origins == measured.origins)
        #expect(placed.size == measured.size)
    }

    @Test func rejectsNonFiniteGeometry() {
        let result = WrapLayoutGeometry.arrange(
            sizes: [
                CGSize(width: CGFloat.infinity, height: 10),
                CGSize(width: 20, height: CGFloat.nan),
            ],
            maxWidth: CGFloat.infinity,
            spacing: CGFloat.nan
        )

        #expect(result.origins == [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0, y: 10),
        ])
        #expect(result.subviewSizes == [
            CGSize(width: AppTheme.Layout.safeDimensionCeiling, height: 10),
            CGSize(width: 20, height: 0),
        ])
        #expect(result.size == CGSize(
            width: AppTheme.Layout.safeDimensionCeiling,
            height: 10
        ))
    }

    @Test func negativeSpacingIsClampedToZero() {
        let result = WrapLayoutGeometry.arrange(
            sizes: [
                CGSize(width: 40, height: 10),
                CGSize(width: 50, height: 12),
            ],
            maxWidth: 100,
            spacing: -6
        )

        #expect(result.origins == [
            CGPoint(x: 0, y: 1),
            CGPoint(x: 40, y: 0),
        ])
        #expect(result.size == CGSize(width: 90, height: 12))
    }

    @Test func finiteInputsCannotOverflowReportedGeometry() {
        let result = WrapLayoutGeometry.arrange(
            sizes: [
                CGSize(width: CGFloat.greatestFiniteMagnitude, height: 10),
                CGSize(width: CGFloat.greatestFiniteMagnitude, height: 10),
            ],
            maxWidth: nil,
            spacing: CGFloat.greatestFiniteMagnitude
        )

        #expect(result.origins.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        #expect(result.size.width <= AppTheme.Layout.safeDimensionCeiling)
        #expect(result.size.height <= AppTheme.Layout.safeDimensionCeiling)
    }
    @Test("A lone primary action keeps its trailing place when the text before it goes away")
    func loneTrailingItemStaysTrailing() {
        let withHint = WrapLayoutGeometry.arrange(sizes: [CGSize(width: 90, height: 12), CGSize(width: 60, height: 28)],
                                                  maxWidth: 300, spacing: 6, trailingLastItem: true)
        let alone = WrapLayoutGeometry.arrange(sizes: [CGSize(width: 60, height: 28)],
                                               maxWidth: 300, spacing: 6, trailingLastItem: true)
        #expect(withHint.origins.last?.x == 240)
        #expect(alone.origins == [CGPoint(x: 240, y: 0)])
        #expect(alone.size.width == 300)
    }

    @Test("Items of a line share its centre, pictures their top edge")
    func linesAlignTheirItems() {
        let sizes = [CGSize(width: 60, height: 28), CGSize(width: 40, height: 18),
                     CGSize(width: 60, height: 20), CGSize(width: 40, height: 28)]
        let centred = WrapLayoutGeometry.arrange(sizes: sizes, maxWidth: 110, spacing: 6, trailingLastItem: true)
        let top = WrapLayoutGeometry.arrange(sizes: sizes, maxWidth: 110, spacing: 6, topAligned: true)
        #expect(centred.origins.map(\.y) == [0, 5, 38, 34])
        #expect(centred.origins.map(\.x) == [0, 66, 0, 70])
        #expect(top.origins.map(\.y) == [0, 0, 34, 34])
        #expect(centred.size == CGSize(width: 110, height: top.size.height))
    }

    @Test("A primary action that wraps to a row of its own stays on the trailing edge")
    func wrappedTrailingItemStaysTrailing() {
        let wrapped = WrapLayoutGeometry.arrange(sizes: [CGSize(width: 280, height: 12), CGSize(width: 60, height: 28)],
                                                 maxWidth: 300, spacing: 6, trailingLastItem: true)
        #expect(wrapped.origins == [CGPoint(x: 0, y: 0), CGPoint(x: 240, y: 18)])
        #expect(wrapped.size == CGSize(width: 300, height: 46))
    }

    @Test func toolbarKeepsEveryGroupInsideNarrowAndWidePanes() {
        let sizes = [68.0, 108, 108, 150, 164].map { CGSize(width: $0, height: 28) }
        for width in [CGFloat(400), 600, 1000] {
            let result = WrapLayoutGeometry.arrange(
                sizes: sizes, maxWidth: width, spacing: AppTheme.Spacing.xl, trailingLastItem: true
            )
            let frames = zip(result.origins, result.subviewSizes).map { CGRect(origin: $0.0, size: $0.1) }
            #expect(frames.allSatisfy { $0.minX >= 0 && $0.maxX <= width && $0.maxY <= result.size.height })
            for first in frames.indices {
                for second in frames.indices where second > first {
                    #expect(!frames[first].intersects(frames[second]))
                }
            }
            if width == 1000 {
                #expect(frames.last?.maxX == width)
                #expect(result.size.height == 28)
            } else {
                #expect(result.size.height > 28)
            }
        }
    }

}
