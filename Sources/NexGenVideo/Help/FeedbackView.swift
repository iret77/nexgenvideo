import AppKit
import SwiftUI

struct FeedbackView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var message: String = ""
    @State private var email: String = ""
    @State private var includeScreenshot: Bool = true
    @State private var mayContact: Bool = true
    @State private var isSending = false
    @State private var errorText: String?
    @State private var didSend = false

    let screenshot: Data?

    init(screenshot: Data?, prefill: String = "") {
        self.screenshot = screenshot
        _message = State(initialValue: prefill)
    }

    private static let maxMessageLen = 10_000

    private var trimmedMessage: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasReplyEmail: Bool {
        !trimmedEmail.isEmpty
    }

    private var canSubmit: Bool {
        !isSending
            && !trimmedMessage.isEmpty
            && message.count <= Self.maxMessageLen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lgXl) {
            if didSend {
                successBlock
            } else {
                formBlock
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xlXxl)
        .padding(.vertical, AppTheme.Spacing.xlXxl)
        .frame(width: AppTheme.ComponentSize.feedbackWindowWidth)
        // The form's height follows the interface text scale, so the window takes the content's own height.
        .fixedSize(horizontal: false, vertical: true)
        .background(AppTheme.Background.surfaceColor)
        .focusEffectDisabled()
    }

    // MARK: - Form

    private var formBlock: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            descriptionField

            emailField

            mayContactRow

            if screenshot != nil {
                screenshotRow
            }

            contextNote

            if let errorText {
                Text(errorText)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Status.errorColor)
            }

            footer
        }
    }

    private var descriptionField: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            fieldLabel("Describe the issue or feedback")
            TextEditor(text: $message)
                .accessibilityLabel("Describe the issue or feedback")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, AppTheme.Spacing.smMd)
                .padding(.vertical, AppTheme.Spacing.smMd)
                .frame(height: AppTheme.ComponentSize.feedbackTextHeight)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .fill(AppTheme.Background.surfaceColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .stroke(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
                )
        }
    }

    private var emailField: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            fieldLabel("Email (optional)")
            TextField("", text: $email, prompt: Text("you@example.com — so we can reply"))
                .textFieldStyle(.plain)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .padding(.horizontal, AppTheme.Spacing.mdLg)
                .padding(.vertical, AppTheme.Spacing.smMd)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .fill(AppTheme.Background.surfaceColor)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.sm)
                        .stroke(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
                )
        }
    }

    private var mayContactRow: some View {
        Toggle(isOn: $mayContact) {
            Text("We may email you for follow-up questions")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(hasReplyEmail ? AppTheme.Text.secondaryColor : AppTheme.Text.tertiaryColor)
        }
        .toggleStyle(.checkbox)
        .disabled(!hasReplyEmail)
        .help(hasReplyEmail ? "" : "Add an email above to enable a reply")
    }

    private var screenshotRow: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.mdLg) {
            Toggle(isOn: $includeScreenshot) {
                Text("Include screenshot")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            .toggleStyle(.checkbox)

            Spacer(minLength: 0)

            if let screenshot, let thumbnail = NSImage(data: screenshot) {
                Image(nsImage: thumbnail)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: AppTheme.ComponentSize.feedbackPreview.width, height: AppTheme.ComponentSize.feedbackPreview.height)
                    .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.xsSm))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.xsSm)
                            .stroke(AppTheme.Border.subtleColor, lineWidth: AppTheme.BorderWidth.hairline)
                    )
                    .opacity(includeScreenshot ? AppTheme.Opacity.opaque : AppTheme.Opacity.medium)
            }
        }
    }

    private var contextNote: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Image(systemName: "info.circle")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
            Text(contextNoteText)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var contextNoteText: String {
        "App version \(Self.appVersion) and macOS \(Self.osVersion) are included."
    }

    private var footer: some View {
        HStack(spacing: AppTheme.Spacing.smMd) {
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(.capsule(.secondary, size: .regular))
                .controlSize(.large)
                .disabled(isSending)
                .keyboardShortcut(.cancelAction)
            Button(action: submit) {
                HStack(spacing: AppTheme.Spacing.xs) {
                    if isSending {
                        ProgressView()
                            .controlSize(.small)
                            .tint(AppTheme.Text.primaryColor)
                    }
                    Text(isSending ? "Sending…" : "Send")
                }
            }
            .buttonStyle(.capsule(.prominent, size: .regular))
            .controlSize(.large)
            .disabled(!canSubmit)
            .keyboardShortcut(.return, modifiers: [.command])
            .reviewAcceptanceProbe("feedback.send", state: canSubmit)
        }
    }

    // MARK: - Success

    private var successBlock: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack(spacing: AppTheme.Spacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.Accent.primary)
                Text("Thanks for the feedback.")
                    .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                    .foregroundStyle(AppTheme.Text.primaryColor)
            }
            Text(successDetailText)
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.tertiaryColor)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var successDetailText: String {
        let replyAddr = trimmedEmail.isEmpty ? nil : trimmedEmail
        if let replyAddr, mayContact {
            return "Recorded locally with a reply address of \(replyAddr)."
        }
        if replyAddr != nil {
            return "Recorded locally. We won't email you, as requested."
        }
        return "Recorded locally. Add an email next time if you'd like a reply."
    }

    // MARK: - Helpers

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
            .foregroundStyle(AppTheme.Text.secondaryColor)
    }

    private func submit() {
        guard canSubmit else { return }
        errorText = nil
        isSending = true
        Task { @MainActor in
            defer { isSending = false }
            Log.app.notice(
                "feedback recorded app=\(Self.appVersion) os=\(Self.osVersion) "
                + "email=\(trimmedEmail.isEmpty ? "none" : trimmedEmail) "
                + "mayContact=\(hasReplyEmail ? mayContact : false)\n\(trimmedMessage)"
            )
            FeedbackWindowController.recordedSubmissions += 1
            didSend = true
        }
    }

    // MARK: - Environment info

    private static var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version) (\(build))"
    }

    private static var osVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }
}

@MainActor
final class FeedbackWindowController: NSWindowController {
    static let shared = FeedbackWindowController()
    static var recordedSubmissions = 0

    private var hosting: NSHostingController<AnyView>?

    private init() {
        let initialView = FeedbackView(screenshot: nil).interfaceStyle()
        let hosting = NSHostingController(rootView: AnyView(initialView.interfaceStyle()))
        // Each new form is fitted explicitly; content-derived limits would clamp it to the previous form.
        hosting.sizingOptions = []
        let window = NSWindow(contentViewController: hosting)
        window.title = "Send feedback"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = AppTheme.Background.surface
        window.isOpaque = true
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.styleMask.remove(.resizable)
        window.isReleasedWhenClosed = false
        self.hosting = hosting
        super.init(window: window)
    }

    private func fitToContent() {
        guard let hosting, let window else { return }
        window.setContentSize(hosting.sizeThatFits(in: NSSize(width: AppTheme.ComponentSize.feedbackWindowWidth,
                                                              height: .greatestFiniteMagnitude)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(prefill: String = "") {
        // Capture BEFORE the feedback window becomes key so it isn't in the shot.
        let screenshot = FeedbackScreenshot.captureMainWindow()
        hosting?.rootView = AnyView(
            FeedbackView(screenshot: screenshot, prefill: prefill)
                .id(UUID())
                .interfaceStyle()
        )
        fitToContent()
        window?.center()
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

#Preview {
    FeedbackView(screenshot: nil)
}
