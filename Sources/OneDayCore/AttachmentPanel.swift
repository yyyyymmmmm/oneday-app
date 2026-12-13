import Foundation

/// 聊天附件面板的照片访问、媒体接入、选择顺序和贴合高度。
public enum AttachmentPanel {

    // MARK: - 相册授权政策

    /// App 层读取系统授权态；完整和有限授权允许显示最近照片。
    public enum PhotoAccess: Equatable, Sendable {
        case authorized
        case limited
        case denied
        case notDetermined
        case restricted
    }

    public static func showsLibrary(access: PhotoAccess) -> Bool {
        switch access {
        case .authorized, .limited:
            return true
        case .denied, .notDetermined, .restricted:
            return false
        }
    }

    // MARK: - 照片条拼装

    public static let stripPhotoLimit = 30

    /// 保持相册的排序，去重后截断到缩略图上限。
    public static func recentPhotoIDs(
        _ photoIDs: [String], limit: Int = stripPhotoLimit
    ) -> [String] {
        var seen = Set<String>()
        var recent: [String] = []
        for id in photoIDs {
            guard recent.count < limit else { break }
            guard seen.insert(id).inserted else { continue }
            recent.append(id)
        }
        return recent
    }

    // MARK: - 图片接入判定（选图器与照片条共用）

    /// 单张图片大小闸（字节）：图片走多模态册发
    /// 送、不经文件上传契约，故闸独立于 FileIntake
    /// 的 100MiB（0.36.23 立、0.36.31 文件闸抬升时
    /// 明示不牵动本闸）；自 ChatView 内联常量收编至
    /// 此，两条取图路（选图器/照片条点选）共用一闸
    public static let maxPhotoBytes = 20 * 1024 * 1024

    public static func photoFits(byteCount: Int) -> Bool {
        byteCount <= maxPhotoBytes
    }

    /// 超限汇总文案（与旧选图器路径逐字一致）：0 张
    /// 不出声（P-18 有声口径管的是有事才报）
    public static func oversizedPhotosNotice(count: Int) -> String? {
        guard count > 0 else { return nil }
        return L10n.format("有 %lld 张图片超过 20MB，未加入待发列表。", count)
    }

    /// 读取失败汇总文案：取图失败（iCloud 未下载等）
    /// 不许静默吞（P-18 所有出口有声）
    public static func failedPhotosNotice(count: Int) -> String? {
        guard count > 0 else { return nil }
        return L10n.format("有 %lld 张图片读取失败，未加入待发列表。", count)
    }

    /// 相机单张超限文案：相机路与相册路同走
    /// maxPhotoBytes 一闸（相机图此前无闸、原图直
    /// 入待发列表），超限明示不静默吞
    public static var cameraOversizedNotice: String {
        L10n.string("这张照片超过 20MB，未加入待发列表。")
    }

    // MARK: - 附件件数上限（对齐 HQ）

    /// 待发附件件数上限：图片/视频/文件/相机四路
    /// 共用一闸（此前无上限，多选可无限堆进发送
    /// 舱）；数值对齐 HQ 的 16 件
    public static let maxAttachments = 16

    /// 本批可入件数与被拒件数：已有件数占位先行，
    /// 本批按序入到上限为止、余下整批计数明示，
    /// 不许超限部分静默消失
    public static func intakeCapacity(
        existingCount: Int, incomingCount: Int
    ) -> (accepted: Int, rejected: Int) {
        let room = max(0, maxAttachments - max(0, existingCount))
        let accepted = min(room, max(0, incomingCount))
        return (accepted, max(0, incomingCount) - accepted)
    }

    /// 件数超限汇总文案：0 件不出声
    public static func overLimitNotice(rejectedCount: Int) -> String? {
        guard rejectedCount > 0 else { return nil }
        return L10n.format("一次最多带 %lld 个附件，有 %lld 个没加入待发列表，先发掉或移除一些再加。", maxAttachments, rejectedCount)
    }

    // MARK: - 照片条多选（§152 修订二）

    /// 照片条点选切换：已选再点取消、未选点之加入；
    /// 返回新选中集（相对入参的增删单点由调用方按集
    /// 合差自明）。顺序由 orderedSelection 另行收口，
    /// 本函数只管成员关系
    public static func toggledSelection(
        _ selected: Set<String>, id: String
    ) -> Set<String> {
        var next = selected
        if next.contains(id) {
            next.remove(id)
        } else {
            next.insert(id)
        }
        return next
    }

    /// 批量入条顺序：按照片条呈现序（新→旧，与条内
    /// 位置一致）过滤出选中者——入附件条的顺序与用
    /// 户在条里看到的从左到右一致，不按点选先后（点
    /// 选序无处回看、呈现序是唯一可预期序）
    public static func orderedSelection(
        selected: Set<String>, stripOrder: [String]
    ) -> [String] {
        stripOrder.filter { selected.contains($0) }
    }

    /// 确认按钮文案（§152 立、§461 改文案）：未选
    /// 任何照片回 nil（确认按钮不呈现、动作不可用
    /// 同源）；有选时逐字点数，文案随 §461 目标图
    /// 作「添加 N 个附件」
    public static func addSelectedTitle(
        count: Int, locale: Locale = AppLocale.uiLocale
    ) -> String? {
        guard count > 0 else { return nil }
        if count == 1 {
            return L10n.string("添加 1 个附件", locale: locale)
        }
        return L10n.format("添加 %lld 个附件", locale: locale, count)
    }

    // MARK: - 视频接入命名

    /// 选视频入条文件名：PhotosUI 载荷不带原名，以
    /// 「视频」为名＋系统给的首选扩展名（清洗后只留
    /// 字母数字、转小写）；无可用扩展名回落 mov
    public static func videoFileName(preferredExtension: String?) -> String {
        let cleaned = (preferredExtension ?? "")
            .lowercased()
            .filter { $0.isLetter || $0.isNumber }
        return L10n.format("视频.%@", cleaned.isEmpty ? "mov" : cleaned)
    }

    // MARK: - 面板尺寸

    public enum Layout {
        public static let verticalInset: CGFloat = 16
        public static let sectionSpacing: CGFloat = 16
        public static let titleRowHeight: CGFloat = 44
        public static let photoSpacing: CGFloat = 8
        public static let cellSize: CGFloat = 80
        public static let actionRowHeight: CGFloat = 50
        public static let actionDividerHeight: CGFloat = 1
        public static let confirmButtonHeight: CGFloat = 56
    }

    /// 标准字阶的贴合高度。宿主另计底部安全区。
    public static func fittedSheetHeight(hasSelection: Bool) -> CGFloat {
        let photos = Layout.titleRowHeight + Layout.photoSpacing + Layout.cellSize
        let actions = 2 * Layout.actionRowHeight + Layout.actionDividerHeight
        let confirmation = hasSelection ? Layout.sectionSpacing + Layout.confirmButtonHeight : 0
        return 2 * Layout.verticalInset + photos + Layout.sectionSpacing + actions + confirmation
    }
}
