import Foundation

/// 文件真发送拼装：待发文件先上传到托管根
/// attachments/，再经官方 file.attach 暂存进
/// 会话、@file: 引用随 submit 的 api_text 走
/// （结构化 attachments 只认图片暂存路径，
/// 文件直带吃 4001，2026-12-12 NAS 实测）。
/// 本枚举只管落点相对路径、目录引用与 data_url；
/// 网络动作在 App 层。
public enum FileSendAssembly {
    /// 服务端落点目录（托管根下；网关缓存挂载清单
    /// 内，沙盒/远程后端可达——契约报告正道口径）
    public static let uploadDirectory = "attachments"

    /// 上传相对路径：attachments/<文件名>（重名由
    /// overwrite=true 覆盖语义承接，契约实测口径）。
    /// 文件名取基名、去首尾空白；含路径分隔的输入
    /// 只取末段，防把目录结构带进落点
    public static func uploadPath(fileName: String) -> String {
        let base = (fileName as NSString).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(uploadDirectory)/\(base)"
    }

    /// Older dashboards ignore the chat upload purpose. Give each outbox slot its
    /// own stable path there so retries work and equal filenames cannot overwrite each other.
    public static func uploadPath(fileName: String, entryID: UUID, index: Int) -> String {
        let name = (uploadPath(fileName: fileName) as NSString).lastPathComponent
        return "\(uploadDirectory)/\(entryID.uuidString)/\(index)/\(name)"
    }

    /// Rebuild the immutable catalog reference from a persisted @file alias after reinstall.
    public static func catalogPart(for path: String, size: Int64? = nil) -> FilePart? {
        let components = (path as NSString).pathComponents.suffix(4)
        guard components.count == 4 else { return nil }
        let parts = Array(components)
        let id = parts[2]
        guard parts[0] == uploadDirectory, parts[1] == "by-sha256",
              id.utf8.count == 64, id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !parts[3].isEmpty else { return nil }
        return FilePart(fileID: id, fileName: parts[3], fileSize: size, sha256: id, isCatalogFile: true)
    }

    /// 上传请求 data_url（MIME 按扩展名推断，与文件
    /// 页上传同走 FileBrowserLogic 单点，不另起口径）
    public static func dataURL(fileName: String, data: Data) -> String {
        FileBrowserLogic.makeDataURL(data: data, fileName: fileName)
    }

}

/// POST /api/files/upload 回执（契约实测形态）：
/// {"ok":true,"entry":{…WorkspaceFileEntry…},
///  "path":"/opt/data/attachments/<文件名>",…}
/// 发送拼装只认 entry.path（绝对路径）；entry 缺失
/// 时以顶层 path 兜底，两处皆无即回执不合格
public struct ManagedFileUploadReceipt: Decodable, Sendable {
    public let ok: Bool?
    public let entry: WorkspaceFileEntry?
    public let path: String?
    public let filePart: FilePart?

    private enum CodingKeys: String, CodingKey {
        case ok, entry, path
        case filePart = "file_part"
    }

    /// 演示态/拼装用直构（解码路径外）
    public init(
        ok: Bool?, entry: WorkspaceFileEntry?, path: String?
    ) {
        self.ok = ok
        self.entry = entry
        self.path = path
        self.filePart = nil
    }

    /// 拼装用绝对路径（entry 优先、顶层兜底）
    public var serverPath: String? {
        entry?.path ?? path
    }
}
