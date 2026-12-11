import Foundation

/// 凭据请求卡覆盖层（0.51.2／服务端 2.17.2）：与
/// 选择框覆盖层（OptionsCardOverlay）同构的本机
/// 瞬态层，但一张线程可挂多张卡——按挂载行
/// serverRowID 索引。真源在消息行 display_
/// metadata 的 vault_request 块（终态 attach），
/// 本层只负责让已拉到/已落定的块在行管线里有
/// 同步可读的落点：渲染凭块直出、不发二次请求；
/// 正文标记兜底已删（2026-12-12），只认结构化块。
/// 播种两路：落定回读（RunTranscriptSettle 提
/// 取）与历史回填（导入消息全量按行播种）。
@MainActor
public final class VaultRequestOverlay {
    private var blocks: [UUID: [Int: MessageVaultRequest]] = [:]

    public init() {}

    public func block(
        threadID: UUID, serverRowID: Int
    ) -> MessageVaultRequest? {
        blocks[threadID]?[serverRowID]
    }

    /// 播种单块：同行重复播种以新块覆旧（状态推
    /// 进如 pending→submitted 靠服务端新投影，
    /// 旧块不许压新块）
    public func seed(
        threadID: UUID, serverRowID: Int,
        block: MessageVaultRequest
    ) {
        blocks[threadID, default: [:]][serverRowID] = block
    }

    /// 历史回填批量播种：拉到的消息里全部块按行
    /// 落位（与选择框「只尾位一张」不同——凭据卡
    /// 是行内历史构件，过期/已处理态照样呈现）
    public func seedAll(
        threadID: UUID,
        entries: [(serverRowID: Int, block: MessageVaultRequest)]
    ) {
        for entry in entries {
            seed(
                threadID: threadID,
                serverRowID: entry.serverRowID,
                block: entry.block
            )
        }
    }

    /// 修订摘要（行管线 baseRevision 折入用）：行
    /// 号＋状态＋字段数——块到达/状态推进即变，
    /// 行随之重建
    public func revisionDigest(threadID: UUID) -> String {
        guard let threadBlocks = blocks[threadID],
              !threadBlocks.isEmpty
        else { return "" }
        return threadBlocks.keys.sorted().map { rowID in
            let block = threadBlocks[rowID]!
            return "vreqb:\(rowID):\(block.status):\(block.fields.count)"
        }.joined(separator: ",")
    }

    public func clear(threadID: UUID) {
        blocks[threadID] = nil
    }
}

/// 凭据卡行高输入（App 行高合成器消费的值形）：
/// 字段数保留兼容旧调用方；pending 已改两段式精
/// 简卡，估高不再随字段数膨胀（表单在 sheet 里）
public struct VaultCardHeightInput: Equatable, Sendable {
    public let fieldCount: Int
    public let status: String

    public init(fieldCount: Int, status: String) {
        self.fieldCount = fieldCount
        self.status = status
    }

    /// 估高（与 VaultRequestCardView 版式同账）：
    /// - loading：读取中矮条 → 44；
    /// - pending：精简「安全存储」卡 → 130；
    /// - 终态：状态卡 → 64（回执卡带字段行 → 82）；
    /// - missing：查无/失败灰行 → 44（与 gone 卡同量）
    public var estimatedHeight: Double {
        switch status {
        case "missing", "failed":
            return 44
        case "loading":
            return 44
        case "pending":
            return 32 + 40 + 14 + 44
        default:
            // 回执卡（fulfilled/submitted）带字段行
            // （人话字段名一行）时多一行高，其余终态
            // 仍两行 64
            if status == "fulfilled" || status == "submitted" {
                return fieldCount > 0 ? 64 + 18 : 64
            }
            return 64
        }
    }
}
