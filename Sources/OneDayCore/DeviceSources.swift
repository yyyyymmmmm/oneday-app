import Foundation

/// 本机数据源名册（2026-12-02 收敛）：只留客户端
/// 上下文注入器真在用的三件——日历/提醒/定位。旧
/// 设备桥时代的其余 14 个数据源已连同执行器、插件
/// 与文案整批删除（桥服务端早已删除、无调用方）；
/// 历史沿革见 git 记录（0.34.0 批一起的名册扩张）。
/// 本文件只管静态名册、权限状态枚举与桥口径映射、
/// 注册载荷组装（双层开关语义）、目录行状态文案与
/// 搜索纯函数；框架读取（EventKit/CoreLocation）在
/// App 层，翻译成这里的枚举再渲染。
///
/// 数据源标识（名册序即目录呈现序；rawValue 与桥
/// permissions 字典的键逐字一致）
public enum DeviceSourceID: String, CaseIterable, Identifiable, Sendable, Codable {
    case calendar
    case reminders
    /// 定位：只有「使用时」一档真系统权限（CoreLocation）
    case location
    // 名册收敛（2026-12-02 用户亲令）：旧设备桥时代的
    // 其余 14 个数据源（通讯录/照片/步数/剪贴板/文件/
    // 闹钟/通知/打开目标/相机/本人确认/媒体库/拨号与
    // 撰写/快捷指令/设备信息）连同执行器与文案整批删
    // 除——桥服务端早已删除、无任何调用方；更早一批
    // （健康/家庭/识别/翻译/端上智能）已于 275 剔除。
    // 本名册只留客户端注入器真在用的三件。

    public var id: String { rawValue }

    /// 桥 permissions 字典键（桥按此键查权限档）
    public var bridgeKey: String { rawValue }
}

/// 系统权限状态（App 层把 EK/CN 授权状态翻译成本枚
/// 举；桥只认 granted 一档放行，其余档原样进错误人话）
public enum DevicePermissionState: String, Equatable, Sendable {
    case notDetermined
    case granted
    /// 通讯录 iOS 18+ 受限授权：只给勾选子集（真实状
    /// 态档，呈现必须明说「部分联系人」）
    case limited
    /// 日历只写档（只写不读；本设计不用它做主路，仅如实显）
    case writeOnly
    case denied
    case restricted
    /// 无系统权限概念的数据源（剪贴板/沙盒文件）：
    /// 不是「已授权」——iOS 压根没有这道门，App 内
    /// 「允许智能体调用」开关是唯一的门。桥侧放行口
    /// 径与 granted 同（bridgeValue 报 granted），但
    /// 呈现必须用本档专名，不许冒充系统已授权
    case notApplicable

    /// 上报给桥 permissions 字典的值。桥以精确等于
    /// "granted" 放行调用；limited 的子集在 App 内由
    /// 系统框架天然收敛（只搜得到被勾选的联系人），
    /// 故报 granted 放行、另以 contactsScope 注解标明
    /// 子集（见 DeviceRegistration），不许因桥口径把
    /// 已授权子集误报成 permission_denied
    public var bridgeValue: String {
        switch self {
        case .granted, .limited, .notApplicable: return "granted"
        case .notDetermined: return "notDetermined"
        case .writeOnly: return "writeOnly"
        case .denied: return "denied"
        case .restricted: return "restricted"
        }
    }

    /// 状态人话（目录行与详情页共用一处）
    public var label: String { label(locale: AppLocale.uiLocale) }

    /// 状态人话的目录取词形（0.42.1 国际化长尾包）
    public func label(locale: Locale) -> String {
        switch self {
        case .notDetermined: return L10n.string("未授权", locale: locale)
        case .granted: return L10n.string("已授权", locale: locale)
        case .limited: return L10n.string("已授权 · 部分联系人", locale: locale)
        case .writeOnly: return L10n.string("仅写入权限", locale: locale)
        case .denied: return L10n.string("被拒", locale: locale)
        case .restricted: return L10n.string("受限制", locale: locale)
        case .notApplicable: return L10n.string("无需系统权限", locale: locale)
        }
    }

    /// 权限是否足以执行该件工具（读或写）
    public var isUsable: Bool {
        switch self {
        case .granted, .limited, .notApplicable: return true
        case .notDetermined, .writeOnly, .denied, .restricted:
            return false
        }
    }
}

/// 数据源静态条目（Core 单一真源，视图只渲染）
public struct DeviceSourceDescriptor: Identifiable, Equatable, Sendable {
    public let sourceID: DeviceSourceID
    public let name: String
    /// 一句说明（列表行副题与详情共用）
    public let blurb: String
    /// 瓷砖字形：SF Symbol 名（六件有系统符号可用，
    /// 与云服务字母瓷砖分开——设计档 §6.1 定版）
    public let tileSymbol: String
    public let tileColorHex: UInt32
    /// 施工批次：1＝本版已接线（执行器＋工具），
    /// 2＝待签名权益（健康/家庭，行在但不可点入假页面）
    public let batch: Int
    /// 调用去向口径（详情页状态头用）：这件被智能体
    /// 调用时回什么粒度的数据
    public let agentNote: String
    /// 一行能力短文案（0.36.3）：详情页「允许智能体
    /// 调用」开关的副文——agentNote 的一行版，只说
    /// 能干什么、不成段（详情页语法重做口径）
    public let capabilityLine: String
    /// 口径脚注（详情页尾）：这件的数据边界一句人话
    public let footnote: String

    public var id: String { sourceID.rawValue }

    /// 本版是否已接线（批二两件为 false）
    public var isWired: Bool { batch == 1 }

    public init(
        sourceID: DeviceSourceID, name: String, blurb: String,
        tileSymbol: String, tileColorHex: UInt32, batch: Int,
        agentNote: String, capabilityLine: String, footnote: String
    ) {
        self.sourceID = sourceID
        self.name = name
        self.blurb = blurb
        self.tileSymbol = tileSymbol
        self.tileColorHex = tileColorHex
        self.batch = batch
        self.agentNote = agentNote
        self.capabilityLine = capabilityLine
        self.footnote = footnote
    }
}

public enum DeviceSourceDirectory {
    /// 「连接器 → 你的设备」面向用户展示的数据源白名单（3 项）：
    /// 日历 / 提醒事项 / 定位——即名册全集（2026-12-02 收敛后两者一致）。
    public static let connectorSourceIDs: [DeviceSourceID] = [
        .calendar,
        .reminders,
        .location,
    ]

    /// 连接器「你的设备」精简名册（当前界面语言版）
    public static var connectorRoster: [DeviceSourceDescriptor] {
        connectorRoster(locale: AppLocale.uiLocale)
    }

    public static func connectorRoster(
        locale: Locale
    ) -> [DeviceSourceDescriptor] {
        let all = roster(locale: locale)
        return connectorSourceIDs.compactMap { id in
            all.first { $0.sourceID == id }
        }
    }

    /// 名册全集（当前界面语言版，底层工具分发与权限查询使用）
    public static var roster: [DeviceSourceDescriptor] {
        roster(locale: AppLocale.uiLocale)
    }

    /// 名册的目录取词形（0.42.1 国际化长尾包）：
    /// 源表 rosterSource 存简体源串（目录键），按
    /// locale 在构造时解析五件文本字段；sourceID/
    /// 字形/颜色/批次是语言无关口径，原样保留
    public static func roster(
        locale: Locale
    ) -> [DeviceSourceDescriptor] {
        rosterSource.map { entry in
            DeviceSourceDescriptor(
                sourceID: entry.sourceID,
                name: L10n.string(entry.name, locale: locale),
                blurb: L10n.string(entry.blurb, locale: locale),
                tileSymbol: entry.tileSymbol,
                tileColorHex: entry.tileColorHex,
                batch: entry.batch,
                agentNote: L10n.string(entry.agentNote, locale: locale),
                capabilityLine: L10n.string(
                    entry.capabilityLine, locale: locale
                ),
                footnote: L10n.string(entry.footnote, locale: locale)
            )
        }
    }

    /// 名册源表（呈现序：日历→提醒→定位）；文本字段
    /// 存简体源串、经 roster(locale:) 解析后才上屏
    private static let rosterSource: [DeviceSourceDescriptor] = [
        DeviceSourceDescriptor(
            sourceID: .calendar,
            name: "日历",
            blurb: "查询日程，可单独授权创建和修改",
            tileSymbol: "calendar", tileColorHex: DeviceTileHex.calendar, batch: 1,
            agentNote: "每次可查询最多 14 天的日程。创建和修改需要单独授权，不支持删除。",
            capabilityLine: "每次可查询最多 14 天的日程",
            footnote: "查询时会将相关日程发送给你的 Hermes 服务。关闭读取会一并关闭修改权限。"
        ),
        DeviceSourceDescriptor(
            sourceID: .reminders,
            name: "提醒事项",
            blurb: "读取未完成的提醒，可单独授权创建和完成",
            tileSymbol: "list.bullet", tileColorHex: DeviceTileHex.reminders, batch: 1,
            agentNote: "读取未完成的提醒。创建和标记完成需要单独授权，不支持删除。",
            capabilityLine: "查看未完成的提醒",
            footnote: "查询时会将未完成的提醒和今天已完成的数量发给你的 Hermes 服务。"
        ),
        DeviceSourceDescriptor(
            sourceID: .location,
            name: "定位",
            blurb: "你现在在哪 · 现读当前位置，也可查附近地点与地址坐标",
            tileSymbol: "location.fill", tileColorHex: DeviceTileHex.location,
            batch: 1,
            agentNote: "有天在前台时可以获取位置、检索附近地点，以及转换地址与坐标。",
            capabilityLine: "现读位置 · 查附近地点",
            footnote: "不在后台定位。聊天中无法取得新定位时，最多可参考 15 分钟内的上次定位，并注明时间。"
        ),
    ]

    public static func descriptor(
        _ id: DeviceSourceID
    ) -> DeviceSourceDescriptor {
        descriptor(id, locale: AppLocale.uiLocale)
    }

    /// 单件取词形（0.42.1 国际化长尾包）
    public static func descriptor(
        _ id: DeviceSourceID, locale: Locale
    ) -> DeviceSourceDescriptor {
        // 名册恒含五件全集，查不到即编程错误——以首
        // 条兜底而非崩溃（呈现层宁可显错条不许闪退）
        let entries = roster(locale: locale)
        return entries.first { $0.sourceID == id } ?? entries[0]
    }
}

// MARK: - 工具名册（与 device-bridge TOOLS 逐字对齐）

/// 工具定义：name 与桥 TOOLS 表逐字一致；source 是
/// 门控该工具的权限件（device_status 由桥本地应答、
/// 无 source）。isWrite 的写动作全必带
/// idempotencyKey：改变系统状态的动作都要能安全
/// 重放回执。
public struct DeviceToolSpec: Equatable, Sendable {
    public let name: String
    public let source: DeviceSourceID?
    public let isWrite: Bool

    public init(name: String, source: DeviceSourceID?, isWrite: Bool) {
        self.name = name
        self.source = source
        self.isWrite = isWrite
    }
}

public enum DeviceToolRegistry {
    public static let all: [DeviceToolSpec] = [
        DeviceToolSpec(name: "device_status", source: nil, isWrite: false),
        DeviceToolSpec(name: "calendar_list_events", source: .calendar, isWrite: false),
        DeviceToolSpec(name: "calendar_create_event", source: .calendar, isWrite: true),
        DeviceToolSpec(name: "calendar_update_event", source: .calendar, isWrite: true),
        DeviceToolSpec(name: "reminders_list", source: .reminders, isWrite: false),
        DeviceToolSpec(name: "reminders_create", source: .reminders, isWrite: true),
        DeviceToolSpec(name: "reminders_complete", source: .reminders, isWrite: true),
        DeviceToolSpec(name: "location_current", source: .location, isWrite: false),
        DeviceToolSpec(name: "location_search_places", source: .location, isWrite: false),
        DeviceToolSpec(name: "location_geocode", source: .location, isWrite: false),
    ]

    public static func spec(_ name: String) -> DeviceToolSpec? {
        all.first { $0.name == name }
    }

    /// 本版 App 真能执行的工具（已接线数据源的工具；
    /// device_status 桥本地应答、不经手机，不在此列）
    public static let appExecutable: [DeviceToolSpec] = all.filter {
        guard let source = $0.source else { return false }
        return DeviceSourceDirectory.descriptor(source).isWired
    }
}

// MARK: - 注册载荷（双层开关语义的落点）

public enum DeviceRegistration {
    /// 组装 POST /device/session 的 permissions 与
    /// tools：permissions 报各件系统权限原态（桥据此
    /// 先行拦 permission_denied、不惊动手机）；tools
    /// 只列「已接线＋权限可用＋调用开关开」的工具
    /// ——开关关掉的件不列，桥回 tool_unavailable。
    public static func payload(
        permissions: [DeviceSourceID: DevicePermissionState],
        agentCallEnabled: [DeviceSourceID: Bool]
    ) -> (permissions: [String: String], tools: [String]) {
        var dict: [String: String] = [:]
        for id in DeviceSourceID.allCases {
            let state = permissions[id] ?? .notDetermined
            dict[id.bridgeKey] = state.bridgeValue
        }
        let tools = DeviceToolRegistry.appExecutable.filter { spec in
            guard let source = spec.source else { return false }
            let state = permissions[source] ?? .notDetermined
            return state.isUsable && (agentCallEnabled[source] ?? false)
        }.map(\.name)
        return (dict, tools)
    }
}

// MARK: - 目录行状态文案

public enum DeviceRowStatus {
    /// 目录行状态字（单一映射）：只由本地可验事实拼
    /// 成——系统权限＋调用开关＋设备会话是否在线＋
    /// 一句本地读数（有才拼，取不到不编）。批二两件
    /// 恒「待签名权益」——行在、状态如实、不点入假
    /// 页面。metric 例：「今天 3 个日程」。
    /// 0.36.10（真机判词 4 收口）：旧实现只凭权限＋
    /// 开关就拼「可调用」，把服务端未注册的半截说成
    /// 已通（详情页自家文案与之打架）。服务端注册状
    /// 态 App 验不了、不许写；「可调用」只许在会话
    /// 在线时出现——会话是 App 自家与桥的连接、在线
    /// 与否本地可验；开关开但会话离线如实降为「会话
    /// 未连接」。详情页与总览页共用本映射，不许两套
    /// 口径再打架
    public static func line(
        descriptor: DeviceSourceDescriptor,
        permission: DevicePermissionState,
        agentCallEnabled: Bool,
        sessionOnline: Bool,
        metric: String?,
        syncSegment: String? = nil,
        showsCallState: Bool = true,
        locale: Locale = AppLocale.uiLocale
    ) -> String {
        guard descriptor.isWired else {
            return L10n.string("待签名权益", locale: locale)
        }
        switch permission {
        case .notDetermined:
            return L10n.string("未授权", locale: locale)
        case .denied, .restricted:
            return L10n.string("被拒", locale: locale)
        case .writeOnly:
            return L10n.string("仅写入权限 · 不能读取", locale: locale)
        case .granted, .limited, .notApplicable:
            var parts = [permission.label(locale: locale)]
            // 无现调通道的数据集（showsCallState 为
            // 假）：不拼「可调用/调用已关」，其通道就
            // 是同步副本、由 syncSegment 说清
            if showsCallState {
                if !agentCallEnabled {
                    parts.append(L10n.string("调用已关", locale: locale))
                } else if sessionOnline {
                    parts.append(L10n.string("可调用", locale: locale))
                } else {
                    parts.append(L10n.string("会话未连接", locale: locale))
                }
            }
            if let syncSegment, !syncSegment.isEmpty {
                parts.append(syncSegment)
            }
            if let metric, !metric.isEmpty {
                parts.append(metric)
            }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: - 搜索（名称＋说明＋状态词，纯函数）

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func matches(
        _ descriptor: DeviceSourceDescriptor,
        statusLine: String, query: String
    ) -> Bool {
        let q = normalized(query)
        if q.isEmpty { return true }
        let fields = [
            descriptor.name, descriptor.blurb,
            descriptor.sourceID.rawValue, statusLine,
        ]
        return fields.contains { normalized($0).contains(q) }
    }

    /// 名册按搜索词过滤（保持名册序）；状态行由调用
    /// 方按当前状态逐件算好传入（映射只此一处）
    public static func filtered(
        statusLines: [DeviceSourceID: String], query: String,
        locale: Locale = AppLocale.uiLocale
    ) -> [DeviceSourceDescriptor] {
        DeviceSourceDirectory.roster(locale: locale).filter { descriptor in
            matches(
                descriptor,
                statusLine: statusLines[descriptor.sourceID] ?? "",
                query: query
            )
        }
    }
}
