import Core
import DesignSystem
import SwiftUI

/// X1 Report or block (plan 10.10).
public struct ReportSheet: View {
    let target: ContentRef
    let thing: String
    let handle: String?
    let blockUser: UserID?
    let safety: any SafetyService
    @Environment(\.dismiss) private var dismiss
    @State private var reason: ContentReportReason?
    @State private var note = ""
    @State private var alsoBlock = false
    @State private var sending = false
    @State private var error: String?
    @State private var done = false
    /// The report went through; a retry after a failed block does not file it twice.
    @State private var reported = false
    @State private var failed = 0

    /// `blockUser` is the author to offer blocking; `nil` hides the switch.
    public init(target: ContentRef, thing: String, handle: String? = nil, blockUser: UserID? = nil, safety: any SafetyService) {
        self.target = target; self.thing = thing; self.handle = handle; self.blockUser = blockUser; self.safety = safety
    }

    private static let reasons: [(ContentReportReason, LocalizedStringKey)] = [
        (.spam, "Spam"), (.harassment, "Harassment"), (.nudity, "Nudity"),
        (.dangerousDriving, "Dangerous driving"), (.scam, "Scam"), (.other, "Something else"),
    ]

    public var body: some View {
        Sheet(Text("Report \(thing)", bundle: .module)) {
            ScrollView {
                VStack(spacing: 0) {
                    if done {
                        Text("Reported. We review reports within 24 hours.", bundle: .module)
                            .typeStyle(.body).foregroundStyle(Color.chalk)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Space.margin)
                        PrimaryButton("Done", bundle: .module) { dismiss() }.padding(.horizontal, Space.margin)
                    } else {
                        ForEach(Self.reasons, id: \.0) { value, title in
                            Button {
                                reason = value
                                if value == .harassment, blockUser != nil { alsoBlock = true }
                            } label: {
                                Row(Text(title, bundle: .module), leading: {
                                    Image(systemName: reason == value ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(reason == value ? Color.sodium : Color.gravel)
                                        .accessibilityHidden(true)
                                })
                            }
                            .buttonStyle(RowButtonStyle())
                            .accessibilityAddTraits(reason == value ? .isSelected : [])
                        }
                        Field("Note", text: $note, prompt: "Optional", bundle: .module, limit: 300)
                            .padding(.horizontal, Space.margin).padding(.top, Space.s16)
                        if blockUser != nil {
                            Row(handle.map { Text("Also block @\($0)", bundle: .module) } ?? Text("Also block this person", bundle: .module), showsDivider: false, trailing: {
                                Toggle(isOn: $alsoBlock) { Text("Also block", bundle: .module) }.labelsHidden().tint(.sodium)
                            })
                        }
                    }
                }
                .padding(.bottom, Space.s16)
            }
            // Pinned, so "Send report" is on screen at the medium detent without scrolling.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !done {
                    VStack(spacing: Space.s8) {
                        PrimaryButton("Send report", bundle: .module, isLoading: sending) { send() }
                            .disabled(reason == nil)
                        if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Space.s12)
                    .background(Color.tarmac)
                    .overlay(alignment: .top) { Hairline() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .haptic(.fail, trigger: failed)
    }

    private func send() {
        guard let reason else { return }
        sending = true
        error = nil
        Task {
            let result = await Self.submit(safety, target: target, reason: reason, note: note,
                                           block: alsoBlock ? blockUser : nil, alreadyReported: reported)
            reported = result.reported
            if let message = result.error {
                error = message
                failed += 1
            } else {
                done = true
            }
            sending = false
        }
    }

    /// Files the report unless a previous try already did, then the optional block. Returns
    /// whether the report is filed and the error to show, if any.
    static func submit(_ safety: any SafetyService, target: ContentRef, reason: ContentReportReason, note: String,
                       block: UserID?, alreadyReported: Bool) async -> (reported: Bool, error: String?) {
        var reported = alreadyReported
        do {
            if !reported {
                try await safety.report(target, reason: reason, note: note.isEmpty ? nil : note)
                reported = true
            }
            if let block { try await safety.block(block) }
            return (reported, nil)
        } catch WaypointsError.rateLimited {
            return (reported, String(localized: "You're doing that a lot. Try again in a few minutes.", bundle: .module))
        } catch WaypointsError.suspended {
            return (reported, String(localized: "This account is suspended. Write to support@waypoints.app.", bundle: .module))
        } catch {
            return (reported, String(localized: "Couldn't send the report. Check your connection and try again.", bundle: .module))
        }
    }
}

/// X2 Terms gate: six plain lines and "Agree".
public struct TermsGate: View {
    let safety: any SafetyService
    let onAgree: @MainActor () -> Void
    @State private var sending = false
    @State private var error: String?

    public init(safety: any SafetyService, onAgree: @escaping @MainActor () -> Void) {
        self.safety = safety; self.onAgree = onAgree
    }

    private static let rules: [LocalizedStringKey] = [
        "No harassment.",
        "No nudity.",
        "No street racing content.",
        "No scams.",
        "Report what you see.",
        "We remove people who break these.",
    ]

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.s16) {
            Text("The rules", bundle: .module).typeStyle(.display).foregroundStyle(Color.chalk).padding(.top, Space.s48)
            ForEach(Array(Self.rules.enumerated()), id: \.offset) { _, rule in
                Text(rule, bundle: .module).typeStyle(.body).foregroundStyle(Color.chalk)
            }
            Link(destination: URL(string: "https://\(AppConfig.siteHost)/terms")!) {
                Text("Read the full Terms", bundle: .module).typeStyle(.sub).foregroundStyle(Color.xenon)
                    .frame(minHeight: Size.hitTarget).contentShape(Rectangle())
            }
            Spacer()
            if let error { Text(verbatim: error).typeStyle(.foot).foregroundStyle(Color.brake) }
            PrimaryButton("Agree", bundle: .module, isLoading: sending) {
                sending = true
                error = nil
                Task {
                    error = await Self.agree(safety)
                    if error == nil { onAgree() }
                    sending = false
                }
            }
        }
        .padding(.horizontal, Space.margin)
        .padding(.bottom, Space.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.asphalt.ignoresSafeArea())
    }

    /// Records the acceptance; the error to show, or nil.
    static func agree(_ safety: any SafetyService) async -> String? {
        do {
            try await safety.acceptTerms()
            return nil
        } catch {
            return String(localized: "Couldn't save. Check your connection and try again.", bundle: .module)
        }
    }
}
