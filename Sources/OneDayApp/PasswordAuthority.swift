import OneDayCore

/// Authentication and chat transport are independent. Only a rejected
/// dashboard session requires the user to sign in again.
enum PasswordAuthority {
    enum IssueKind {
        case adminSessionExpired
        case adminTransient
    }

    static func sessionAccountLabel(username: String, signedIn: Bool) -> String {
        if signedIn {
            return username.isEmpty ? L10n.string("已登录") : L10n.format("已登录 · %@", username)
        }
        return username.isEmpty
            ? L10n.string("需重新登录")
            : L10n.format("已记住账号 %@ · 需重新登录", username)
    }
}
