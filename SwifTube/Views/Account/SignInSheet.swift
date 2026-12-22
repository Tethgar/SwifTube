import AppKit
import SwiftUI

/// Modal flow for YouTube's TV device sign-in: opens youtube.com/activate in
/// the browser with the code filled in, shows the code, and waits until the
/// user approves it on their Google account.
struct SignInSheet: View {
    private enum Mode {
        case choose
        case deviceCode
        case browser
    }

    @Environment(AppState.self) private var app
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .choose
    @State private var copied = false

    private var account: AccountManager { app.account }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                if mode == .deviceCode {
                    Button {
                        account.cancelSignInAttempt()
                        mode = .choose
                    } label: {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                    }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 6, verticalPadding: 6))
                    .foregroundStyle(theme.textSecondary)
                    .help("Back to sign-in options")
                }
                Image(systemName: "person.crop.circle.fill")
                    .font(.system(size: 30, weight: .regular))
                    .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sign in to YouTube")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    close()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                }
                .buttonStyle(HoverButtonStyle(theme: theme, radius: 8, horizontalPadding: 6, verticalPadding: 6))
                .foregroundStyle(theme.textSecondary)
                .keyboardShortcut(.cancelAction)
                .help("Cancel sign-in")
            }
            .padding(20)
            DividerLine()

            switch mode {
            case .choose:
                chooseOptions
                    .padding(20)
            case .deviceCode:
                deviceContent
                    .padding(20)
            case .browser:
                BrowserLoginPanel(onBack: { mode = .choose })
            }

            DividerLine()
            Text(footerNote)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: mode == .browser ? 860 : 470)
        .background(theme.card)
        .onDisappear {
            if account.isSignInPresented { account.dismissSignIn() }
        }
    }

    private var subtitle: String {
        switch mode {
        case .choose: return "Choose how to sign in with your Google account."
        case .deviceCode: return "SwifTube uses YouTube's TV sign-in with your Google account."
        case .browser: return "Sign in on Google's page; the YouTube session stays on this Mac."
        }
    }

    private var footerNote: String {
        switch mode {
        case .browser:
            return "Your password is entered only into Google's sign-in form. SwifTube keeps the resulting YouTube session locally on this Mac and removes it when you sign out."
        case .choose, .deviceCode:
            return "SwifTube never sees your password. Your sign-in is stored locally on this Mac and is removed when you sign out."
        }
    }

    private var chooseOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            signInOption(
                symbol: "safari.fill",
                title: "Sign in in a browser window",
                detail: "Sign in to Google on YouTube's page right inside a window. The session is saved on this Mac, so you stay signed in after restarting SwifTube.",
                actionTitle: "Open Browser Sign-In"
            ) {
                mode = .browser
            }
            signInOption(
                symbol: "tv.fill",
                title: "Use a TV activation code",
                detail: "Open youtube.com/activate in your default browser and enter the code shown here.",
                actionTitle: "Get Code"
            ) {
                mode = .deviceCode
                account.startSignIn()
            }
        }
    }

    private func signInOption(symbol: String, title: String, detail: String, actionTitle: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 28, height: 28)
                    .background(theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(actionTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.accent)
                        .padding(.top, 2)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.border, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var deviceContent: some View {
        if account.isStartingSignIn {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(theme.accent)
                Text("Requesting a sign-in code from YouTube…")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
        } else if let code = account.deviceCode {
            VStack(alignment: .leading, spacing: 14) {
                Text("A browser window opened at \(DeviceCode.manualURLText). Pick the Google account you want to use and allow access.")
                    .font(.system(size: 13))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("ACTIVATION CODE")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(theme.textTertiary)
                        Text(code.userCode)
                            .font(.system(size: 24, weight: .heavy, design: .monospaced))
                            .foregroundStyle(theme.textPrimary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button {
                        copyCode(code.userCode)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 12, weight: .semibold))
                            Text(copied ? "Copied" : "Copy Code").font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(theme.chip))
                        .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(theme.border, lineWidth: 1))

                HStack(spacing: 8) {
                    Button {
                        account.reopenActivationPage()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "safari").font(.system(size: 12.5, weight: .semibold))
                            Text("Open Browser Again").font(.system(size: 13, weight: .semibold))
                        }
                    }
                    .buttonStyle(AccentButtonStyle(theme: theme, radius: 10))

                    Button {
                        copyCode(code.userCode)
                    } label: {
                        Text("Copy Code").font(.system(size: 13, weight: .semibold))
                    }
                    .buttonStyle(HoverButtonStyle(theme: theme, radius: 10, horizontalPadding: 12, verticalPadding: 8))
                    .foregroundStyle(theme.textPrimary)
                    Spacer()
                }

                if let error = account.signInError {
                    errorView(error)
                } else if account.isWaitingForApproval {
                    HStack(alignment: .top, spacing: 8) {
                        ProgressView().controlSize(.mini).tint(theme.textSecondary)
                            .padding(.top, 1)
                        Text("Waiting for you to approve… You can also enter the code by hand at \(DeviceCode.manualURLText).")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else if let error = account.signInError {
            errorView(error)
        } else {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(theme.accent)
                Text("Preparing sign-in…").font(.system(size: 13)).foregroundStyle(theme.textSecondary)
            }
            .padding(.vertical, 14)
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.danger)
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Try Again") { account.startSignIn() }
                .buttonStyle(HoverButtonStyle(theme: theme, radius: 9, horizontalPadding: 12, verticalPadding: 7))
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.textPrimary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.danger.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func copyCode(_ code: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            copied = false
        }
    }

    private func close() {
        account.dismissSignIn()
        dismiss()
    }
}
