import AppKit
import SwiftUI
import Testing
@testable import NexGenVideo

/// #1032: one label column and one control column, at the export sheet and the workspace sidebar widths.
@Suite("Export settings geometry", .serialized)
@MainActor
struct ExportSettingsLayoutTests {
    private let widths: [CGFloat] = [
        AppTheme.Layout.mediaPanelMin, AppTheme.ComponentSize.exportSidebarWidth, AppTheme.Layout.mediaPanelDefault,
    ]

    @Test func videoSettingsShareOneLeadingEdgeAndOnePickerColumn() throws {
        for width in widths {
            for scale in [1.0, 1.5] {
                let host = render(.video, width: width, scale: scale)
                try expectAligned(
                    labels: ["export.mode.label", "export.target.label", "export.codec.label",
                             "export.resolution.label", "export.fps.label"],
                    pickers: ["export.mode", "export.target", "export.codec", "export.resolution"],
                    fullWidth: ["export.require-sequence", "export.description", "export.artwork"],
                    in: host, width: width, scale: scale)
            }
        }
    }

    @Test func finalCutSettingsUseTheSameColumns() throws {
        for width in widths {
            for scale in [1.0, 1.5] {
                let host = render(.fcpxml, width: width, scale: scale)
                try expectAligned(
                    labels: ["export.mode.label", "export.fcpxml.version.label", "export.fcpxml.target.label"],
                    pickers: ["export.mode", "export.fcpxml.version", "export.fcpxml.target"],
                    fullWidth: ["export.description"],
                    in: host, width: width, scale: scale)
            }
        }
    }

    private func expectAligned(labels: [String], pickers: [String], fullWidth: [String],
                               in host: NSView, width: CGFloat, scale: Double) throws {
        let labelFrames = try labels.map { try frame($0, in: host) }
        let pickerFrames = try pickers.map { try frame($0, in: host) }
        let noteFrames = try fullWidth.map { try frame($0, in: host) }
        let leading = labelFrames[0].minX
        let context = "width=\(width), scale=\(scale)"
        for (name, item) in zip(labels + fullWidth, labelFrames + noteFrames) {
            #expect(abs(item.minX - leading) < 1, "\(name) leaves the leading edge: \(context)")
        }
        let reference = pickerFrames[0]
        #expect(reference.width > 0)
        for (name, picker) in zip(pickers, pickerFrames) {
            #expect(abs(picker.width - reference.width) < 1, "\(name) width differs: \(context)")
            #expect(abs(picker.minX - reference.minX) < 1, "\(name) starts elsewhere: \(context)")
            #expect(abs(picker.maxX - reference.maxX) < 1, "\(name) ends elsewhere: \(context)")
        }
        // The sheet and the default sidebar fit both columns at standard text size; the narrowest sidebar stacks.
        let contentWidth: CGFloat = width - AppTheme.Spacing.xl * 2
        let labelWidth: CGFloat = AppTheme.ComponentSize.exportSettingLabelWidth * CGFloat(scale)
        let minimumControlWidth: CGFloat = AppTheme.ComponentSize.exportSettingControlMinWidth * CGFloat(scale)
        let twoColumns = contentWidth >= labelWidth + AppTheme.Spacing.md + minimumControlWidth
        if scale == 1, width >= AppTheme.ComponentSize.exportSidebarWidth { #expect(twoColumns, "\(context)") }
        for (label, picker) in zip(labelFrames, pickerFrames) {
            if twoColumns {
                #expect(abs(picker.minX - (leading + labelWidth + AppTheme.Spacing.md)) < 1, "\(context)")
                #expect(abs(picker.midY - label.midY) < 1, "\(context)")
            } else {
                #expect(abs(picker.minX - leading) < 1, "\(context)")
                #expect(picker.minY >= label.maxY - 1, "\(context)")
            }
        }
    }

    private func render(_ mode: ExportMode, width: CGFloat, scale: Double) -> NSView {
        let editor = EditorViewModel()
        let height = AppTheme.Window.projectMin.height * 2
        let host = NSHostingView(rootView: ExportView(presentation: .workspaceSettings, mode: mode)
            .environment(editor)
            .environment(\.interfaceScale, scale)
            .environment(\.pipelineAcceptanceProbes, true)
            .frame(width: width, height: height))
        host.setFrameSize(.init(width: width, height: height))
        host.layoutSubtreeIfNeeded()
        _ = host.fittingSize
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func frame(_ identifier: String, in host: NSView) throws -> CGRect {
        let probe = try #require(WorkspaceUIAcceptance.findProbe(in: host, identifier: identifier),
            "missing \(identifier)")
        return probe.convert(probe.bounds, to: host)
    }
}
