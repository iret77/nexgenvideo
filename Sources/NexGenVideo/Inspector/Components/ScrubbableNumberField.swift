import AppKit
import SwiftUI

// Drag horizontally to scrub; click to type.
struct ScrubbableNumberField: View {
    let value: Double?
    let range: ClosedRange<Double>
    var displayMultiplier: Double = 1
    var format: String = "%.0f"
    var valueSuffix: String = ""
    var accessibilityName: String? = nil
    var acceptanceIdentifier: String? = nil
    /// Display units changed per pixel of horizontal drag.
    var dragSensitivity: Double = 1
    var fieldWidth: CGFloat = AppTheme.ComponentSize.scrubFieldStandard
    var trailingLabel: String? = nil
    var displayTextOverride: ((Double) -> String?)? = nil
    var onChanged: ((Double) -> Void)? = nil
    let onCommit: (Double) -> Void

    @State private var isEditing = false
    @State private var editText = ""
    @State private var hasError = false

    @State private var isDragging = false
    @State private var dragStartValue: Double = 0
    @State private var liveValue: Double = 0
    @Environment(\.projectPalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.interfaceScale) private var interfaceScale

    private var isMixed: Bool { value == nil && !isDragging }
    private var sourceValue: Double { isDragging ? liveValue : (value ?? liveValue) }
    private var displayValue: Double { sourceValue * displayMultiplier }

    private var displayText: String {
        if isMixed { return "—" }
        if let s = displayTextOverride?(sourceValue) { return s }
        return String(format: format, displayValue) + valueSuffix
    }
    private var editingText: String {
        isMixed ? "" : String(format: format, displayValue)
    }

    private var measuredFieldWidth: CGFloat {
        let font = NSFont.monospacedDigitSystemFont(
            ofSize: AppTheme.Typography.ui * interfaceScale, weight: AppTheme.AppKitFontWeight.medium
        )
        let samples = [displayText, editingText]
        let measured = samples.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(fieldWidth * interfaceScale, ceil(measured))
    }

    private var accessibilityLabelText: String {
        [accessibilityName ?? "Value", trailingLabel].compactMap { $0 }.joined(separator: " ")
    }

    private var accessibilityStep: Double {
        let digits = format.split(separator: ".").last.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        let mult = displayMultiplier == 0 ? 1 : displayMultiplier
        return pow(10, -Double(min(digits, 6))) / abs(mult)
    }

    private func step(by direction: Double) {
        guard isEnabled, !isMixed else { return }
        let next = (sourceValue + direction * accessibilityStep).clamped(to: range)
        guard next != sourceValue else { return }
        liveValue = next
        onCommit(next)
    }

    private var inputProbe: AppRelaunchClickProbe? {
        guard WorkspaceUIAcceptance.isRequested || MusicvideoHostFlowAcceptance.isRequested,
              let accessibilityName else { return nil }
        return AppRelaunchClickProbe(identifier: acceptanceIdentifier ?? "inspector.value." + accessibilityName,
            acceptanceState: isEnabled, acceptanceText: isEditing ? editText : editingText)
    }

    var body: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            ZStack {
                if isEditing {
                    ScrubEditField(text: $editText, fontSize: AppTheme.Typography.ui * interfaceScale,
                                   accessibilityLabel: accessibilityLabelText) { committed in
                        if let committed { commitEdit(committed) }
                        isEditing = false
                    }
                } else {
                    Text(displayText)
                        .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium).monospacedDigit()
                        .foregroundStyle(isMixed ? AppTheme.Text.tertiaryColor : palette.accent)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(1)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: measuredFieldWidth, alignment: .trailing)
            .padding(.horizontal, AppTheme.Spacing.sm)
            .padding(.vertical, AppTheme.Spacing.xxs)
            .inspectorControlChrome(focused: isEditing, mixed: isMixed, error: hasError)
            .overlay(scrubOverlay)
            .background {
                if isEditing, let inputProbe { inputProbe }
            }

            if let trailingLabel {
                Text(trailingLabel)
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .onAppear { liveValue = value ?? range.lowerBound }
        .onChange(of: value) { _, new in
            if !isDragging { liveValue = new ?? liveValue }
        }
    }

    @ViewBuilder
    private var scrubOverlay: some View {
        if isEditing {
            EmptyView()
        } else {
            ScrubMouseArea(
                canScrub: isEnabled && !isMixed,
                isEnabled: isEnabled,
                accessibilityName: accessibilityLabelText,
                accessibilityText: isMixed ? "Mixed values" : displayText,
                accessibilityHelpText: hasError ? "Enter a number" : "Drag to adjust or click to type",
                inputProbe: inputProbe,
                onStep: { step(by: $0) },
                onDragStart: {
                    dragStartValue = value ?? liveValue
                    isDragging = true
                },
                onDragChanged: { totalDx, modifiers in
                    var sens = dragSensitivity
                    if modifiers.contains(.shift) { sens *= 10 }
                    if modifiers.contains(.command) { sens *= 0.1 }
                    let mult = displayMultiplier == 0 ? 1 : displayMultiplier
                    let next = (dragStartValue + Double(totalDx) * sens / mult).clamped(to: range)
                    if next != liveValue {
                        liveValue = next
                        onChanged?(next)
                    }
                },
                onDragEnd: {
                    if isDragging {
                        onCommit(liveValue)
                        isDragging = false
                    }
                },
                onClick: {
                    guard isEnabled else { return }
                    hasError = false
                    editText = editingText
                    isEditing = true
                }
            )
        }
    }

    private func commitEdit(_ text: String) {
        editText = text
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let withoutSuffix: String = {
            guard !valueSuffix.isEmpty, trimmed.hasSuffix(valueSuffix) else { return trimmed }
            return String(trimmed.dropLast(valueSuffix.count))
        }()
        let cleaned = withoutSuffix
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        guard let parsed = Double(cleaned) else {
            hasError = true
            return
        }
        hasError = false
        let mult = displayMultiplier == 0 ? 1 : displayMultiplier
        let raw = (parsed / mult).clamped(to: range)
        liveValue = raw
        onCommit(raw)
    }
}

// Focuses itself once attached; a SwiftUI focus request in onAppear can precede the field's window.
private struct ScrubEditField: NSViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    let accessibilityLabel: String
    let onEnd: (_ committed: String?) -> Void

    func makeNSView(context: Context) -> EditField {
        let field = EditField()
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .right
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.textColor = AppTheme.Text.primary
        field.stringValue = text
        field.delegate = context.coordinator
        let coordinator = context.coordinator
        field.onFocusRefused = { [weak coordinator] in coordinator?.end(nil) }
        apply(to: field)
        return field
    }

    func updateNSView(_ field: EditField, context: Context) {
        context.coordinator.parent = self
        apply(to: field)
        if !context.environment.isEnabled {
            context.coordinator.cancel(field)
            return
        }
        if field.currentEditor() == nil, field.stringValue != text { field.stringValue = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EditField, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? max(intrinsic.width, 0), height: intrinsic.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    private func apply(to field: EditField) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: AppTheme.AppKitFontWeight.medium)
        if field.font != font { field.font = font }
        field.setAccessibilityLabel(accessibilityLabel)
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ScrubEditField
        private var ended = false

        init(parent: ScrubEditField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            end(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)): end(textView.string)
            case #selector(NSResponder.cancelOperation(_:)): end(nil)
            default: return false
            }
            control.window?.makeFirstResponder(nil)
            return true
        }

        func end(_ committed: String?) {
            guard !ended else { return }
            ended = true
            parent.onEnd(committed)
        }

        // Runs inside a SwiftUI update, so the edit is dropped now and the state change follows it.
        func cancel(_ field: NSTextField) {
            guard !ended else { return }
            ended = true
            field.abortEditing()
            field.isEnabled = false
            DispatchQueue.main.async { [weak self] in self?.parent.onEnd(nil) }
        }
    }

    final class EditField: NSTextField {
        var onFocusRefused: (() -> Void)?
        private var focusRequested = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !focusRequested else { return }
            focusRequested = true
            // Leave SwiftUI's insertion transaction before changing the responder.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.window?.makeFirstResponder(self) != true { self.onFocusRefused?() }
            }
        }
    }
}

/// AppKit mouse-tracking area for the scrubbable field.
private struct ScrubMouseArea: NSViewRepresentable {
    var canScrub: Bool
    var isEnabled: Bool
    var accessibilityName: String
    var accessibilityText: String
    var accessibilityHelpText: String
    let inputProbe: AppRelaunchClickProbe?
    var onStep: (Double) -> Void
    var onDragStart: () -> Void
    var onDragChanged: (CGFloat, NSEvent.ModifierFlags) -> Void
    var onDragEnd: () -> Void
    var onClick: () -> Void

    func makeNSView(context: Context) -> ScrubArea {
        let v = ScrubArea()
        apply(to: v)
        return v
    }

    func updateNSView(_ nsView: ScrubArea, context: Context) {
        apply(to: nsView)
    }

    private func apply(to v: ScrubArea) {
        if v.canScrub != canScrub { v.window?.invalidateCursorRects(for: v) }
        if let inputProbe {
            let marker = v.inputMarker ?? AppRelaunchClickProbeView(frame: v.bounds)
            if marker.superview == nil {
                marker.autoresizingMask = [.width, .height]
                v.addSubview(marker)
                v.inputMarker = marker
            }
            marker.identifier = NSUserInterfaceItemIdentifier(inputProbe.identifier)
            marker.acceptanceState = inputProbe.acceptanceState
            marker.acceptanceText = inputProbe.acceptanceText
        } else {
            v.inputMarker?.removeFromSuperview()
        }
        v.canScrub = canScrub
        v.isEnabled = isEnabled
        v.accessibilityName = accessibilityName
        v.accessibilityText = accessibilityText
        v.accessibilityHelpText = accessibilityHelpText
        v.onStep = onStep
        v.onDragStart = onDragStart
        v.onDragChanged = onDragChanged
        v.onDragEnd = onDragEnd
        v.onClick = onClick
    }

    final class ScrubArea: NSView {
        weak var inputMarker: AppRelaunchClickProbeView?
        var canScrub: Bool = true
        var isEnabled: Bool = true
        var accessibilityName = ""
        var accessibilityText = ""
        var accessibilityHelpText = ""
        var onStep: ((Double) -> Void)?
        var onDragStart: (() -> Void)?
        var onDragChanged: ((CGFloat, NSEvent.ModifierFlags) -> Void)?
        var onDragEnd: (() -> Void)?
        var onClick: (() -> Void)?

        private var dragStartWindowX: CGFloat = 0
        private var isDragging = false

        override var acceptsFirstResponder: Bool { false }

        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .slider }
        override func accessibilityLabel() -> String? { accessibilityName }
        override func accessibilityValue() -> Any? { accessibilityText }
        override func accessibilityHelp() -> String? { accessibilityHelpText }
        override func isAccessibilityEnabled() -> Bool { isEnabled }

        override func accessibilityPerformIncrement() -> Bool {
            guard canScrub else { return false }
            onStep?(1)
            return true
        }

        override func accessibilityPerformDecrement() -> Bool {
            guard canScrub else { return false }
            onStep?(-1)
            return true
        }

        override func accessibilityPerformPress() -> Bool {
            guard isEnabled else { return false }
            onClick?()
            return true
        }

        override func resetCursorRects() {
            if canScrub { addCursorRect(bounds, cursor: .resizeLeftRight) }
        }

        override func mouseDown(with event: NSEvent) {
            dragStartWindowX = event.locationInWindow.x
            isDragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard canScrub else { return }
            let dx = event.locationInWindow.x - dragStartWindowX
            if !isDragging && abs(dx) > 3 {
                isDragging = true
                onDragStart?()
            }
            if isDragging {
                onDragChanged?(dx, event.modifierFlags)
            }
        }

        override func mouseUp(with event: NSEvent) {
            if isDragging {
                onDragEnd?()
            } else {
                onClick?()
            }
            isDragging = false
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
