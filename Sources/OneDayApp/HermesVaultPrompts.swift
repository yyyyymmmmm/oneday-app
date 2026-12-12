import Foundation
import OneDayCore
import OneDayDesign
import SwiftUI

/// Only live request metadata survives here, never responses, secrets or history entries.
@MainActor @Observable
final class HermesVaultPrompts {
    private struct Pending {
        let token = UUID()
        let request: HermesVaultRequest
        var storedID: String
        let deadline: ContinuousClock.Instant
    }
    /// A receipt only certifies transport submission. No login data or destination is retained.
    struct Receipt: Identifiable, Equatable {
        enum Kind: String {
            case login = "vault.save_login"
            case unlock = "vault.unlock_prompt"
            case code = "vault.code"
        }
        let id: UUID
        let kind: Kind
        fileprivate let storedID: String
    }

    private struct Submission {
        let requestID: String
        let runtimeID: String
        let deadline: ContinuousClock.Instant
        let receipt: Receipt
    }
    @ObservationIgnored private var submissions: [String: Submission] = [:]
    private var receipts: [String: Receipt] = [:]

    func receipt(_ storedID: String?) -> Receipt? {
        guard let storedID, current(storedID) == nil else { return nil }
        return receipts[storedID]
    }

    func dismissReceipt(_ receipt: Receipt) {
        guard receipts[receipt.storedID]?.id == receipt.id else { return }
        receipts[receipt.storedID] = nil
    }

    private var queue: [Pending] = []
    @ObservationIgnored private var finished: [String] = []
    @ObservationIgnored private var expiry: Task<Void, Never>?

    func offer(_ request: HermesVaultRequest, storedID: String) {
        if let i = queue.firstIndex(where: { $0.request == request }) {
            if queue[i].storedID == request.sessionID { queue[i].storedID = storedID }
            return
        }
        guard !storedID.isEmpty, !finished.contains(request.id),
              !queue.contains(where: { $0.request.id == request.id }), queue.count < 32 else { return }
        receipts[storedID] = nil
        submissions[storedID] = nil
        let lifetime: Duration = request.method == "vault.unlock_prompt" ? .seconds(120) : .seconds(180)
        queue.append(Pending(request: request, storedID: storedID, deadline: .now + lifetime))
        armExpiry()
    }

    func current(_ storedID: String?) -> HermesVaultRequest? {
        queue.first { $0.storedID == storedID && $0.deadline > .now }?.request
    }

    func token(storedID: String?) -> UUID? {
        queue.first { $0.storedID == storedID && $0.deadline > .now }?.token
    }

    func tokens(storedID: String) -> Set<UUID> {
        Set(queue.filter { $0.storedID == storedID }.map(\.token))
    }

    func isCurrent(token: UUID, request: HermesVaultRequest, storedID: String) -> Bool {
        self.token(storedID: storedID) == token && current(storedID) == request
    }

    func reconcile(prior: Set<UUID>, with requests: [HermesVaultRequest], storedID: String) {
        for item in queue where item.storedID == storedID && prior.contains(item.token)
                && !requests.contains(item.request) {
            close(item.request.id)
        }
    }

    func take(_ request: HermesVaultRequest, storedID: String, submitting token: UUID? = nil) -> Bool {
        guard current(storedID) == request else { return false }
        if let token {
            guard let item = queue.first(where: { $0.token == token && $0.storedID == storedID }),
                  item.request == request, item.deadline > .now,
                  let kind = Receipt.Kind(rawValue: request.method) else { return false }
            submissions[storedID] = Submission(
                requestID: request.id, runtimeID: request.sessionID, deadline: item.deadline,
                receipt: Receipt(id: token, kind: kind, storedID: storedID))
        }
        close(request.id)
        return true
    }

    /// Called once after the issuing socket finishes sending a nonempty response.
    func completeSubmission(token: UUID, storedID: String, sent: Bool,
                            now: ContinuousClock.Instant = .now) {
        guard let submission = submissions[storedID], submission.receipt.id == token else { return }
        submissions[storedID] = nil
        guard sent, now < submission.deadline, current(storedID) == nil else { return }
        let receipt = submission.receipt
        receipts[storedID] = receipt
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.dismissReceipt(receipt)
        }
    }

    func withdraw(id: String, method: String, sessionID: String) {
        if let submission = submissions.values.first(where: { $0.requestID == id }) {
            guard submission.receipt.kind.rawValue == method,
                  submission.receipt.storedID == sessionID || submission.runtimeID == sessionID else { return }
            submissions[submission.receipt.storedID] = nil
        }
        if let item = queue.first(where: { $0.request.id == id }) {
            guard item.request.method == method, item.storedID == sessionID
                    || item.request.sessionID == sessionID else { return }
        }
        close(id)
    }

    func invalidate(storedID: String) {
        receipts[storedID] = nil
        submissions[storedID] = nil
        queue.removeAll { $0.storedID == storedID }
        armExpiry()
    }

    func reset() {
        expiry?.cancel()
        expiry = nil
        queue = []
        submissions = [:]
        receipts = [:]
        finished = []
    }

    private func close(_ id: String) {
        queue.removeAll { $0.request.id == id }
        if !finished.contains(id) { finished.append(id) }
        if finished.count > 512 { finished.removeFirst(finished.count - 512) }
        armExpiry()
    }

    private func armExpiry() {
        expiry?.cancel()
        guard let next = queue.min(by: { $0.deadline < $1.deadline }) else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: next.deadline, clock: .continuous) } catch { return }
            if !Task.isCancelled { self?.close(next.request.id) }
        }
    }
}

struct HermesVaultPresenter: ViewModifier {
    let gateway: GatewaySyncClient
    let storedID: String?
    struct Selection: Identifiable {
        let id: UUID
        let request: HermesVaultRequest
    }
    @Binding var selected: Selection?
    @State private var failed = false

    func body(content: Content) -> some View {
        content
            .onChange(of: gateway.vaultPrompts.token(storedID: storedID)) { _, current in
                if selected?.id != current { selected = nil }
            }
            .sheet(item: $selected) { choice in
                let request = choice.request
                if let storedID, gateway.vaultPrompts.isCurrent(token: choice.id, request: request, storedID: storedID) {
                    if gateway.canSubmitVaultSecret {
                        HermesVaultPromptView(request: request) { answer in
                            respond(request, storedID: storedID, token: choice.id, value: answer)
                        }
                    } else {
                        VStack(spacing: 16) {
                            Label("需要加密连接", systemImage: "lock.shield")
                                .font(.headline)
                            Text("当前连接无法安全提交登录信息。请通过 HTTPS 连接服务器后重新发起登录。")
                            Button("取消请求") { respond(request, storedID: storedID, token: choice.id, value: "") }
                        }
                        .padding()
                        .presentationDetents([.medium])
                    }
                }
            }
            .alert("未能提交，请重新发起登录", isPresented: $failed) {
                Button("好", role: .cancel) {}
            }
    }

    private func respond(_ request: HermesVaultRequest, storedID: String, token: UUID, value: String) {
        selected = nil
        Task { @MainActor in
            let sent = await gateway.answerVault(request, storedID: storedID, token: token, value: value)
            if !sent && !value.isEmpty { failed = true }
        }
    }
}

/// The banner lives in the measured composer stack. Only the form and errors are presented by the page.
struct HermesVaultBanner: View {
    let request: HermesVaultRequest
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield.fill")
                    .font(.title2).frame(width: 44, height: 44)
                    .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("安全存储").font(.body.weight(.semibold))
                    Text(label(request)).font(.subheadline).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("查看").font(.subheadline.weight(.medium)).foregroundStyle(.black)
                    .lineLimit(1).fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 16).frame(minHeight: 36)
                    .background(.white, in: Capsule())
            }
            .padding(12)
            .foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(hex: 0x1F6157), Color(hex: 0x144742)],
                startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chat.vault.open")
    }

    private func label(_ request: HermesVaultRequest) -> String {
        switch request.method {
        case "vault.unlock_prompt": return L10n.string("解锁密码库")
        case "vault.save_login": return L10n.string("确认登录") + " · " + (request.site ?? "")
        default: return L10n.string("填写验证码")
        }
    }
}
