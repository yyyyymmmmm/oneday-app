import Foundation

/// 服务端文件部件（文件发送三段接线·协议层，2026-12-06）。
///
/// 大厂三共性①②：文件与文字是两条通道——文件先落对象
/// 存储，消息里只带一个引用（file_id＋元数据＋下载地址），
/// 卡片由客户端按引用元数据渲染，下载是独立的 HTTP 传输、
/// 与对话流无关。Hermes 旧路正好反着（图片 base64 内嵌、
/// 文件无处可去），本类型就是新通道的引用载体。
///
/// 字段名照 OpenAI Responses `input_file`（file_id）＋
/// Telegram `document`（file_name／file_size／mime_type）
/// 的通行拼法，不自创命名（对位清单 §2.2）。
public struct FilePart: Codable, Equatable, Sendable, Hashable {
    public let fileID: String
    public let fileName: String
    public let fileSize: Int64?
    public let mimeType: String?
    public let sha256: String?
    public let downloadURL: URL?
    public let isCatalogFile: Bool

    public init(
        fileID: String,
        fileName: String,
        fileSize: Int64? = nil,
        mimeType: String? = nil,
        sha256: String? = nil,
        downloadURL: URL? = nil,
        isCatalogFile: Bool = false
    ) {
        self.fileID = fileID
        self.fileName = fileName
        self.fileSize = fileSize
        self.mimeType = mimeType
        self.sha256 = sha256
        self.downloadURL = downloadURL
        self.isCatalogFile = isCatalogFile
    }

    enum CodingKeys: String, CodingKey {
        case fileID = "file_id"
        case fileName = "file_name"
        case fileSize = "file_size"
        case mimeType = "mime_type"
        case sha256
        case downloadURL = "download_url"
        case isCatalogFile = "catalog_file"
    }

    /// 宽容解码：服务端字段缺失/类型抖动（file_size
    /// 以 Double 到达、download_url 为空串）都不打死
    /// 整条流；缺件由 `isValid` 在呈现层裁决，不成卡、
    /// 不拼占位（与交付项「未确证不出卡」同口径）。
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        fileID = try container.decodeIfPresent(String.self, forKey: .fileID) ?? ""
        fileName = try container.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        if let size = try? container.decodeIfPresent(Int64.self, forKey: .fileSize) {
            fileSize = size
        } else if let size = try? container.decodeIfPresent(Double.self, forKey: .fileSize) {
            fileSize = Int64(size)
        } else {
            fileSize = nil
        }
        mimeType = try container.decodeIfPresent(String.self, forKey: .mimeType)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        isCatalogFile = try container.decodeIfPresent(Bool.self, forKey: .isCatalogFile) ?? false
        let urlString = try container.decodeIfPresent(String.self, forKey: .downloadURL)
        if let urlString, !urlString.isEmpty {
            downloadURL = URL(string: urlString)
        } else {
            downloadURL = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fileID, forKey: .fileID)
        try container.encode(fileName, forKey: .fileName)
        try container.encodeIfPresent(fileSize, forKey: .fileSize)
        try container.encodeIfPresent(mimeType, forKey: .mimeType)
        try container.encodeIfPresent(sha256, forKey: .sha256)
        try container.encodeIfPresent(downloadURL?.absoluteString, forKey: .downloadURL)
        if isCatalogFile { try container.encode(true, forKey: .isCatalogFile) }
    }

    public var isValid: Bool {
        !fileID.isEmpty && !fileName.isEmpty && (downloadURL != nil || isCatalogFile)
    }

    public var fileExtension: String {
        (fileName as NSString).pathExtension.lowercased()
    }

    /// 人话大小（微信文件卡口径的紧凑文案：42MB／
    /// 321KB，与 FileChip／兜底页同源 FileSizeText）
    public var humanSize: String? {
        fileSize.map(FileSizeText.compact)
    }

    /// 本服票据地址形态（对位清单 §2.2⑤）：路径是
    /// /api/files/download 或 /api/files/stream 且
    /// 带 ticket 查询项。Host 不在此判——开发容器
    /// 与现行服地址不同，App 只信任已配置的服务
    /// 器；非此形态的地址不成下载卡、只退文字链接
    /// 卡（点按走浏览器，不进后台下载器）。
    public var isFirstPartyTicketURL: Bool {
        guard let url = downloadURL else { return false }
        // 服务端 catalog 票据现行形态是相对地址
        // （/api/plugins/oneday/files/download?...），
        // 无 scheme 即相对本服地址；带 scheme 时只认
        // http/https，防其它 scheme 冒充票据
        if let scheme = url.scheme?.lowercased(),
           scheme != "http" && scheme != "https" {
            return false
        }
        let path = url.path
        guard path == "/api/files/download"
                || path == "/api/files/stream"
                || path == "/api/plugins/oneday/files/download"
        else { return false }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.contains { $0.name == "ticket" } == true
    }

    /// 按当前服务器配置解析出的绝对下载地址：已是
    /// 绝对地址原样；相对地址（服务端现行形态）走
    /// config 的网关面拼装；无地址或拼不出返回 nil
    /// ——呈现层据此不成下载卡、下载器据此置失败
    /// 态，不把相对地址直接喂 URLSession。
    public func resolvedDownloadURL(using config: ServerConfig) -> URL? {
        downloadURL.flatMap { config.absoluteFileURL(from: $0) }
    }

    /// 换上解析后绝对地址的部件副本（其余元数据原
    /// 样）：呈现层与下载器统一消费解析后的部件，
    /// meta 落盘与续传对账也以解析后地址为准。拼不
    /// 出返回 nil。
    public func resolvingDownloadURL(using config: ServerConfig) -> FilePart? {
        guard let url = resolvedDownloadURL(using: config) else { return nil }
        return FilePart(
            fileID: fileID, fileName: fileName, fileSize: fileSize,
            mimeType: mimeType, sha256: sha256, downloadURL: url, isCatalogFile: isCatalogFile
        )
    }
}
