import Foundation

/// 设置目录（设置页重塑，DESIGN §164）：设置首页分组
/// 与顶部搜索共用同一份条目清单——浏览态按组排、搜
/// 索态按本清单过滤，「搜得到的＝平时点得到的」只有
/// 一份真源，对账表（§164.2）逐项以本清单 id 为锚。
/// 条目只记标题／搜索副行／关键词／目的地；图标与呈
/// 现留 App 层。标题与副行是中文源串（App 侧经
/// SwiftUI 本地化键取词，三语词条与源串同字面）。

/// 设置分组（IA 顺序即声明序）：身份卡不在任何组内
/// （.top，浏览态以卡片形态居首、搜索态可命中）
/// prototype-2（DESIGN §164 升级）：连接组改服务与工作区
/// serverAndWorkspace、app 组改偏好与权限 preferences、
/// workspace 旧组退役（改为二级枢纽页）；结构归位
/// （2026-11-20）后枢纽页撤销、工作区子项并回本组尾段，
/// 组名与组集不变
public enum SettingsGroupID: String, CaseIterable, Sendable {
    case top
    case agent
    case serverAndWorkspace  // 原 connection 改组（服务与工作区）
    case preferences         // 原 app 改组（偏好与权限）
    case support
}

/// 组内分段（台账 198 收敛 S7）：只服务与工作区组用
/// ——15 行平铺一个 Section 是「没有归档」观感的正
/// 面，目录自述的四段（服务器本体→会话→工作区资源
/// →维护）自此落成类型化字段、根页按段渲染四个
/// Section，段序即声明序、段题是中文源串（App 侧经
/// L10n 取词）
public enum SettingsSegmentID: String, CaseIterable, Sendable {
    case server       // 服务器
    case sessions     // 会话
    case workspace    // 工作区
    case maintenance  // 维护

    /// 段题（中文源串）
    public var title: String {
        switch self {
        case .server: return "服务器"
        case .sessions: return "会话"
        case .workspace: return "工作区"
        case .maintenance: return "维护"
        }
    }
}

/// 条目目的地：与 App 层 SettingsRoute／管理 sheet
/// 一一对应（映射在 SettingsView.activate），Core 只
/// 记语义、不依赖 App 层类型
/// prototype-2（DESIGN §164 升级）：曾新增四个二级枢纽页
/// （agentConfig/serverManagement/sessionManagement/
/// workspaceHub）、主线会话（mainSession）、重启网关页
/// （restartGateway）
/// 结构归位（2026-11-20，结构纲要 D7-1／原则 8）：四个
/// 转接枢纽页撤销——叶子条目全部提回根组直达（层位降
/// 级、入口零丢失），枢纽目的地随之退役；断开连接是
/// 动作非页面，设专目的地（.disconnect，搜索可达、
/// 浏览态由根页服务器组末行手写呈现）
public enum SettingsDestination: Equatable, Sendable {
    case identity
    case profiles
    case memory
    case skills
    /// 工具集治理（台账 34，DESIGN §358）：手机会话
    /// （api_server 平台）工具集的启停与细调——与
    /// 「技能」（能力包启停）分工：技能管能力包、本
    /// 面管工具面；与命令授权（批 5）分工：那是命令
    /// 白名单、本面是工具可用集
    case toolsets
    /// 任务委派（H8，DESIGN §390；原名「委派路由」，§450 去黑话改名）：子智能体后端＋
    /// 模型路线＋档案路线——与工具集页同组并列
    case delegation
    case cron
    /// 服务端会话（台账 199，2026-11-21 用户裁）：
    /// 条目与目的地保留、去向改深链——名单正主是
    /// 全部对话一级面，App 层 activate 置 allCon-
    /// versationsRequested 直达，设置内不再有名单
    /// 页（旧 ServerSessionsView 已删）；§450 起目录
    /// 条目整条移出（状态类重复门），本目的地保留备查
    /// 2026-12-05 改判：抽屉行撤下后本条目恢复为
    /// 「全部对话」行（activate 置 showAllConversa-
    /// tions 本页呈现，见条目注），设置成唯一入口
    case serverSessions
    case models
    case envVars
    case usage
    case serverDetail
    case connectors
    case devicePermissions
    /// 审批规则（§244 曾归位设置页权限区；§493 改
    /// 判，D3，用户 2026-11-24 亲批）：整页迁中枢审
    /// 核段与账本/记录合家，本目的地保留备查、目录
    /// 条目已退役
    case approvalRules
    case gateway
    case logs
    // 总览目的地已撤（结构归位包，纲要 D5-1：总览撤
    // 独立页、入口摘除，待处理归聊天/枢纽记录、最近
    // 会话归抽屉）；状态详情页（StatusView）曾由本
    // 目的地经目录 status 条目直达——§493（D1）整
    // 页退役、三段内容各归正主，本目的地保留备查
    case status
    case computer
    case serverFiles
    case appearance
    /// 语言（§503）：原外观页语言节整节迁出独立叶
    /// 子页——语言是全局偏好、与聊天呈现分家（归位
    /// 依据见 §503）
    case language
    /// 互动（§503）：长按反应浮排与 AI 反应两开关的
    /// 家——原外观页「回复呈现」节随节退役、两开关
    /// 迁入本页（行为类偏好、与语音同族）
    case interaction
    // 侧边栏目的地已撤（归位合流 2026-11-20 对接
    // 点）：分区管理面整套退役——抽屉已断显隐账消
    // 费，管理面留着只是 phantom 开关（纲要原则 8）
    // 全部对话目的地已撤（同上）：入口升一级归抽屉
    // 名单收尾行独占（纲要 D2-1、原则 6 列表只住一
    // 级面），设置页不再设第二扇门、搜索亦不点达
    case help
    case about
    case privacy
    case terms
    // prototype-2 新增（结构归位后仅存叶子与动作）
    case mainSession        // 主线会话详情页
    // 重启网关页目的地已退役（台账 198 收敛 S4）：重
    // 启只走网关状态页控制组一条执行路径（确认＋执
    // 行＋回读），根行独立页与本目的地一并删除
    /// 体检面（H1-a，台账 158）：原服务器管理枢纽页
    /// 「维护」段子项，结构归位后提回根页服务器组——
    /// 自检＋安全审计＋结论留痕
    case healthCheck
    /// 连接自检面（H13，台账 33，DESIGN §357）：客
    /// 户端只读探活的驻留面——连接/服务状态/服务器
    /// 能力/扩展能力逐项实测结论＋留痕。与体检分工
    /// 写死：体检＝服务端深检（跑 action、分钟级），
    /// 自检＝客户端探活（全只读 GET、秒级）
    case connectionSelfCheck
    /// 断开连接（动作目的地）：原服务器管理页页底动
    /// 作，归位后落根页服务器组末行＋搜索点达，两路
    /// 都经 SettingsView 的确认框执行（口径不变）
    case disconnect
    /// 语音面（H2-a，台账 159）：回复朗读可用性/自
    /// 动朗读/音色（服务端语音能力）。落位沿革：原
    /// 服务器管理枢纽页「维护」段→结构归位提回服务
    /// 器组维护尾段→台账 198 收敛 S13 归组再裁：朗
    /// 读是回复呈现偏好（用户心智），与外观同族，
    /// 改归偏好与权限组（服务端合成只是实现细节）
    case voice
    /// 通知（总表 162/163，DESIGN §385）：分级提醒
    /// 四类开关＋实时活动总开关——提醒是呈现偏好、
    /// 与语音同族，归偏好与权限组、紧随语音行
    case notifications
    /// 平台用户配对（H5，台账 35，DESIGN §359）：
    /// 网关消息平台的用户白名单——待批批准／已批准
    /// 撤销／清待批：本面管「谁能跟网关说话」
    case pairingManagement
    /// 聊天诊断（台账 189/190）：本机聊天面探针的
    /// 可读面——卡顿探针汇总／量测台积压／诊断留
    /// 痕（ChatDiagTrace）／气泡解析值（台账 188
    /// 证据出口；浓淡键原文读口已随 188 单档定版
    /// 撤除）。探针此前只写不读、真机回读无门，
    /// 本面是其唯一消费方。台账 198 收敛 S13：内部
    /// 取证性质，入口自支持组根行迁入关于页「内部
    /// 实验」节（与三施工旗同置），目录仅搜索可达
    case chatDiagnostics
    /// 崩溃报告（总表 131 G-14，DESIGN §384）：本机
    /// 崩溃/卡死诊断的可读面——MetricKit 回传落盘、
    /// 已过隐私门的记录在此回读（采集端 §241.4 当
    /// 年只有 CI 侧、本面与运行时收集同包补齐）。
    /// 与聊天诊断同置：入口在关于页内部实验节，
    /// 目录仅搜索可达
    case crashReports
    /// 消息渠道：原抽屉频道区迁入——平台配对、连接
    /// 状态、服务器会话浏览；日常续聊仍走全部对话
    case messagingChannels
    /// 安全护栏策略
    case appLock
    case securityGuardrails
    /// AI 设置审计
    case aiSettingsAudit
    /// ACP 编辑器桥接审批
    case acpEditorBridge
    /// 宿主机 PTY 终端
    case hostPTY
    /// 多智能体协同与 Bot 名册
    case botRoster
    /// 快速部署配置包（一键安装中文技能、人格模板与定时任务）
    case quickDeploy
    /// 账号授权与 Nous Portal
    case providerOAuthPortal
    /// 频道向导配对与消息中继
    case messagingOnboardingRelay
    /// 工作区与宿主机文件直读写
    case workspaceFiles
    /// 原生桌面流与实时事件总线
    case nativeDisplayEvents
    /// 本地模型管理（GGUF 搜索与推理服务）
    case localModels
    /// Git 与 Worktree 评审工作台
    case gitWorkbench
    /// 自定义模型端点与多 Key 池
    case customEndpoints
    /// Agent 插件市场
    case plugins
    case cloudComputers, developerSettings
}

public struct SettingsCatalogEntry: Equatable, Sendable, Identifiable {
    /// 稳定 id（对账表与测试锚点，改名不改 id）
    public let id: String
    public let group: SettingsGroupID
    /// 行题（中文源串）
    public let title: String
    /// 搜索副行兼关键词主串（中文源串）
    public let summary: String
    /// 补充关键词（中英混排，搜索命中面）
    public let keywords: [String]
    public let destination: SettingsDestination
    /// 浏览态是否以行形态出现在所属组内：身份（卡片
    /// 形态单列）与隐私/协议（关于页内二级）为 false，
    /// 只进搜索索引
    public let showsInBrowse: Bool
    /// 组内分段（台账 198 收敛 S7）：只服务与工作区
    /// 组的浏览条目有值，其余组恒 nil（整组一个
    /// Section、不分段）
    public let segment: SettingsSegmentID?

    public init(
        id: String,
        group: SettingsGroupID,
        title: String,
        summary: String,
        keywords: [String],
        destination: SettingsDestination,
        showsInBrowse: Bool = true,
        segment: SettingsSegmentID? = nil
    ) {
        self.id = id
        self.group = group
        self.title = title
        self.summary = summary
        self.keywords = keywords
        self.destination = destination
        self.showsInBrowse = showsInBrowse
        self.segment = segment
    }
}

public enum SettingsCatalog {
    public static let entries: [SettingsCatalogEntry] = [
        // 身份（卡片单列，只进搜索）
        SettingsCatalogEntry(
            id: "identity", group: .top,
            title: "形象与名称",
            summary: "头像、显示名",
            keywords: ["头像", "名称", "显示名", "avatar", "name"],
            destination: .identity, showsInBrowse: false
        ),
        // 智能体（结构归位：智能体配置枢纽页撤销，原
        // 页内三项 profiles/memory/skills 提回根组直达，
        // 与 models/cron 同组并列——上下文同属智能体）
        SettingsCatalogEntry(
            id: "models", group: .agent,
            title: "模型与服务商",
            summary: "默认模型、服务商与辅助模型",
            keywords: ["默认模型", "服务商", "辅助模型", "model", "models"],
            destination: .models
        ),
        SettingsCatalogEntry(
            id: "profiles", group: .agent,
            title: "配置档案",
            summary: "决定 AI 的性格与做事方式",
            keywords: ["配置档案", "配置", "档案", "人设", "系统提示", "profile", "soul"],
            destination: .profiles
        ),
        SettingsCatalogEntry(
            id: "memory", group: .agent,
            title: "记忆",
            summary: "长期偏好与记忆条目",
            keywords: ["长期记忆", "用户档案", "偏好", "memory"],
            destination: .memory
        ),
        SettingsCatalogEntry(
            id: "skills", group: .agent,
            title: "技能",
            summary: "智能体可用的能力，可启停",
            keywords: ["技能商店", "能力", "skill", "skills"],
            destination: .skills
        ),
        SettingsCatalogEntry(
            id: "toolsets", group: .agent,
            title: "工具",
            summary: "手机会话能用的工具，可启停与细调",
            keywords: ["工具集", "工具", "启停", "服务商", "终端后端", "toolset", "toolsets"],
            destination: .toolsets
        ),
        SettingsCatalogEntry(
            id: "delegation", group: .agent,
            title: "子任务",
            summary: "子任务用什么模型、在哪台机器上跑",
            keywords: ["子任务", "任务委派", "委派路由", "委派", "子智能体", "后端", "路由", "delegation", "routing"],
            destination: .delegation
        ),
        SettingsCatalogEntry(
            id: "cron", group: .agent,
            title: "定时任务",
            summary: "按计划自动执行的任务",
            keywords: ["计划", "定时", "自动", "cron"],
            destination: .cron
        ),
        // 服务与工作区（结构归位：服务器管理／会话管
        // 理／工作区三张枢纽页撤销，全部子项提回根组
        // 直达。台账 198 收敛 S7：组内四段落成 segment
        // 字段、根页按段渲染——服务器段（当前服务器/
        // 添加设备/网关/日志/用量）→会话段（主线/服务
        // 端）→工作区段（状态/电脑/文件）→维护段（密
        // 钥/体检），断开连接动作行收维护段末（根页手
        // 写）。收敛连带：重启网关行退役（S4，重启归
        // 网关页控制组）、语音行归偏好与权限组（S13））
        SettingsCatalogEntry(
            id: "appLock", group: .serverAndWorkspace,
            title: "应用锁",
            summary: "打开有天时验证身份",
            keywords: ["面容", "密码", "锁定", "Face ID", "Touch ID", "app lock"],
            destination: .appLock
        ),
        SettingsCatalogEntry(
            id: "server", group: .serverAndWorkspace,
            title: "当前服务器",
            summary: "地址、登录凭据与网关状态",
            keywords: ["服务器地址", "密码", "登录", "连接", "网关", "server", "gateway"],
            destination: .serverDetail, segment: .server
        ),
        // 设备配对（原名「平台用户配对」，§450 去黑
        // 话改名；H5，台账 35，DESIGN §359）：与添加
        // 设备同属「准入」语义但管辖不同（设备入驻
        // vs 平台用户白名单），副行写明管辖对象防混；
        // §450 收纳：与添加设备同收进「当前服务器」
        // 页内，本条目仅搜索可达
        SettingsCatalogEntry(
            id: "pairing", group: .serverAndWorkspace,
            title: "设备配对",
            summary: "批准在消息平台上申请和网关对话的新用户",
            keywords: ["平台用户配对", "配对", "白名单", "批准", "用户", "pairing", "allowlist", "telegram", "whatsapp"],
            destination: .pairingManagement, showsInBrowse: false, segment: .server
        ),
        SettingsCatalogEntry(
            id: "gateway", group: .serverAndWorkspace,
            title: "网关运维",
            summary: "网关运行状态与重启",
            keywords: ["网关", "重启", "gateway"],
            destination: .gateway, showsInBrowse: false, segment: .server
        ),
        // 日志（§450 降级）：查看/导出是工具不是设
        // 置——移出根页浏览，仅搜索可达（功能不删）
        SettingsCatalogEntry(
            id: "logs", group: .serverAndWorkspace,
            title: "日志",
            summary: "服务端运行日志",
            keywords: ["运行日志", "log", "logs"],
            destination: .logs, showsInBrowse: false, segment: .server
        ),
        // 用量（§470，S5-11 打包改）：看数是工具不
        // 是设置——自根页服务器段移出，收进网关状态
        // 页内「用量」行直达（与 §450 配对收纳同式：
        // 入口收进相关页、目录仅搜索可达）；条目与
        // 目的地保留，UsageDetailView 本体不变
        SettingsCatalogEntry(
            id: "usage", group: .serverAndWorkspace,
            title: "用量",
            summary: "模型用量统计",
            keywords: ["统计", "消耗", "token", "usage"],
            destination: .usage, showsInBrowse: false, segment: .server
        ),
        // 连接自检（H13，台账 33，DESIGN §357）：连
        // 接语义归服务器段，与维护段的体检（服务端深
        // 检）同组分工、页内互链；§450 降级：排障工
        // 具非常驻设置，移出根页浏览、仅搜索可达
        SettingsCatalogEntry(
            id: "connectionSelfCheck", group: .serverAndWorkspace,
            title: "连接自检",
            summary: "逐项检查连接、服务状态与服务器能力",
            keywords: ["连接", "自检", "能力", "诊断", "检查", "capabilities", "self check", "health"],
            destination: .connectionSelfCheck, showsInBrowse: false, segment: .server
        ),
        // 主线对话（§470，S5-11 打包改）：会话语义
        // 属聊天面——根页行退役、改深链呈现（条目与
        // 目的地保留，搜索命中经 activate 直达详情
        // 页，与台账 199 服务端会话深链同式）；根页
        // 「会话」段随本行移出整段撤销（S5-06 独段
        // 问题同销）
        SettingsCatalogEntry(
            id: "mainSession", group: .serverAndWorkspace,
            title: "主线对话",
            summary: "主要对话、会话 ID",
            keywords: ["主线会话", "主线", "当前会话", "main session"],
            destination: .mainSession, showsInBrowse: false, segment: .sessions
        ),
        // 全部对话（2026-12-05 清理线，用户改判 §450
        // 与 D2-1 独占口径）：抽屉「全部对话」行整行
        // 撤下、侧栏不再展示，入口收口到设置本行独
        // 占——目的地沿 .serverSessions 深链（App 层
        // activate 置 showAllConversations 直达全部
        // 对话一级面本体，页面本体不新造）；根页会
        // 话段浏览可见（全量会话列表的唯一门）
        SettingsCatalogEntry(
            id: "serverSessions", group: .serverAndWorkspace,
            title: "全部对话",
            summary: "全部会话列表与管理",
            keywords: ["会话", "全部对话", "服务端会话", "网页端", "session", "sessions"],
            destination: .serverSessions, segment: .sessions
        ),
        // 服务端会话条目已退役（§450，设置 IA 先行
        // 包）：目的地本体就是全部对话一级面（名单正
        // 主），设置里的深链行属状态类重复门——按
        // 2026-11-24 用户裁定整条移出（根页与搜索都不
        // 留）；目的地枚举与 activate 深链保留备查
        // （台账 199 沿革见 SettingsDestination.
        // serverSessions 注）
        // 状态条目已退役（§493，D1，用户 2026-11-24
        // 12:23 亲批）：StatusView 整页退役——活动段
        // 归全部对话/日志、定时段归定时任务页、系统
        // 段（资源/版本与运行时/会话存储）整组收进网
        // 关状态页；目的地枚举保留备查、目录条目与页
        // 面本体一并删除（与 serverSessions 同式）
        // 电脑条目已退役（§493，D4 甲）：电脑面（桌
        // 面/文件/终端三段）整面并入中枢电脑格、归中
        // 枢当家，设置不再设第二扇门；目的地枚举保留
        // 备查
        // 服务器文件条目已退役（§493，D6）：资源库
        // ••• 菜单「系统文件」与本行同组件同根，纯重
        // 复门——设置行删除、全 App 统一名「系统文
        // 件」；目的地枚举保留备查
        SettingsCatalogEntry(
            id: "envVars", group: .serverAndWorkspace,
            title: "服务器密钥",
            summary: "保存在服务器上的密钥",
            keywords: ["服务器密钥", "密钥", "环境变量", "key", "env", "维护"],
            destination: .envVars, showsInBrowse: false, segment: .maintenance
        ),
        SettingsCatalogEntry(
            id: "healthCheck", group: .serverAndWorkspace,
            title: "体检与存档",
            summary: "自检、安全审计与备份存档",
            keywords: ["体检", "自检", "安全审计", "健康", "维护", "health", "doctor", "audit"],
            destination: .healthCheck, showsInBrowse: false, segment: .maintenance
        ),
        // 断开连接（动作条目，只进搜索：浏览态由根页
        // 服务器组末行手写呈现，点达经 activate 起确认框）
        SettingsCatalogEntry(
            id: "disconnect", group: .serverAndWorkspace,
            title: "断开连接",
            summary: "清除本机保存的服务器凭据与登录会话",
            keywords: ["断开", "退出登录", "disconnect"],
            destination: .disconnect, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "cloudComputers", group: .serverAndWorkspace, title: "云电脑",
            summary: "已登记主机", keywords: ["电脑", "主机", "SSH"], destination: .cloudComputers, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "developerSettings", group: .serverAndWorkspace, title: "开发者",
            summary: "诊断、运行、安全与工作台", keywords: ["高级", "运维", "developer"], destination: .developerSettings, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "devicePermissions", group: .preferences,
            title: "设备权限", summary: "管理定位、日历和提醒事项的访问权限",
            keywords: ["权限", "定位", "日历", "提醒事项", "permission"],
            destination: .devicePermissions, showsInBrowse: false
        ),
        // 偏好与权限（prototype-2 新组）
        SettingsCatalogEntry(
            id: "appearance", group: .preferences,
            title: "外观",
            summary: "聊天配色、形象大小与模式",
            keywords: ["主题", "配色", "形象大小", "深色", "浅色", "theme"],
            destination: .appearance
        ),
        // 语言（§503）：外观页语言节迁出独立页，紧
        // 随外观行（同为呈现偏好族、语言辖区全局）
        SettingsCatalogEntry(
            id: "language", group: .preferences,
            title: "语言",
            summary: "应用语言与回复语言",
            keywords: ["语言", "中文", "英文", "language", "locale"],
            destination: .language
        ),
        // 语音条目已随「不含语音」定案自搜索与浏览目录彻底下线
        // 聊天回复、分类提醒和实时活动共用通知设置。
        SettingsCatalogEntry(
            id: "notifications", group: .preferences,
            title: "通知",
            summary: "分类提醒与实时活动",
            keywords: [
                "通知", "提醒", "回复完成通知", "仅后台", "分级", "实时活动", "灵动岛",
                "notification", "alert", "reply", "background only"
            ],
            destination: .notifications
        ),
        // 互动（§503）：反应浮排＋AI 反应两开关迁入
        // ——行为类偏好，置通知后、连接器前
        SettingsCatalogEntry(
            id: "interaction", group: .preferences,
            title: "互动",
            summary: "长按反应与助手反应",
            keywords: ["反应", "表情", "长按", "互动", "reaction", "emoji"],
            destination: .interaction
        ),
        SettingsCatalogEntry(
            id: "connectors", group: .preferences,
            title: "连接器",
            summary: "管理外部服务连接",
            keywords: ["外部服务", "连接器", "mcp", "connector"],
            destination: .connectors
        ),
        // 消息渠道：根页「扩展」组手写行直达；目录只
        // 服务搜索（浏览态 showsInBrowse false，避免
        // 偏好组再出第二扇门——与根页扩展组同题）
        SettingsCatalogEntry(
            id: "messagingChannels", group: .preferences,
            title: "消息渠道",
            summary: "Telegram、飞书等平台配对与状态",
            keywords: [
                "消息渠道", "频道", "渠道", "配对", "Telegram",
                "飞书", "钉钉", "Discord", "Slack", "微信",
                "服务器会话", "messaging", "channel", "pairing",
            ],
            destination: .messagingChannels,
            showsInBrowse: false
        ),
        // 支持
        SettingsCatalogEntry(
            id: "help", group: .support,
            title: "支持",
            summary: "问题反馈、诊断与自助排查",
            keywords: ["反馈", "问题", "帮助", "支持", "诊断", "help", "support", "diagnostics"],
            destination: .help
        ),
        SettingsCatalogEntry(
            id: "about", group: .support,
            title: "关于 有天",
            summary: "版本、隐私与开源",
            keywords: ["版本", "隐私", "协议", "开源", "about"],
            destination: .about
        ),
        SettingsCatalogEntry(
            id: "privacy", group: .support,
            title: "隐私政策",
            summary: "我们如何处理你的数据",
            keywords: ["隐私", "政策", "privacy"],
            destination: .privacy, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "terms", group: .support,
            title: "用户协议",
            summary: "使用 有天 的条款",
            keywords: ["协议", "条款", "terms"],
            destination: .terms, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "chatDiagnostics", group: .support,
            title: "聊天诊断",
            summary: "卡顿探针、量测积压与诊断留痕",
            keywords: ["诊断", "卡顿", "探针", "量测", "diagnostics", "lag"],
            destination: .chatDiagnostics, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "securityGuardrails", group: .serverAndWorkspace,
            title: "安全护栏",
            summary: "工具执行风险分级与命令拦截护栏",
            keywords: ["安全护栏", "风控", "拦截", "审批", "guardrails", "security"],
            destination: .securityGuardrails, showsInBrowse: false, segment: .maintenance
        ),
        SettingsCatalogEntry(
            id: "aiSettingsAudit", group: .serverAndWorkspace,
            title: "AI 设置审计",
            summary: "核查高风险配置项与安全基线建议",
            keywords: ["设置审计", "安全基线", "audit", "settings"],
            destination: .aiSettingsAudit, showsInBrowse: false, segment: .maintenance
        ),
        SettingsCatalogEntry(
            id: "acpEditorBridge", group: .serverAndWorkspace,
            title: "ACP 编辑器审批",
            summary: "外部 IDE / 编辑器代理操作授权管理",
            keywords: ["ACP", "编辑器", "IDE", "审批", "editor", "bridge"],
            destination: .acpEditorBridge, showsInBrowse: false, segment: .maintenance
        ),
        SettingsCatalogEntry(
            id: "hostPTY", group: .serverAndWorkspace,
            title: "Hermes 终端会话",
            summary: "直连 Hermes 终端会话（TUI），在终端里与它交互",
            keywords: ["终端", "TUI", "PTY", "会话", "terminal"],
            destination: .hostPTY, showsInBrowse: false, segment: .workspace
        ),
        SettingsCatalogEntry(
            id: "botRoster", group: .agent,
            title: "多智能体协同",
            summary: "管理协同分身名册与多 Bot 协作模式",
            keywords: ["多智能体", "Bot", "协同", "名册", "roster", "collaboration"],
            destination: .botRoster, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "quickDeploy", group: .agent,
            title: "部署中心",
            summary: "安装有天插件、中文技能、提示词与可选定时任务",
            keywords: ["部署包", "快速部署", "部署", "配置包", "天天", "开箱", "技能包", "hermes-kit", "deploy", "kit"],
            destination: .quickDeploy, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "providerOAuthPortal", group: .agent,
            title: "账号授权与 Portal",
            summary: "服务商 OAuth 登录、Nous Portal 状态与密钥连通性校验",
            keywords: ["oauth", "portal", "nous", "授权", "登录", "校验", "api key"],
            destination: .providerOAuthPortal, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "messagingOnboardingRelay", group: .preferences,
            title: "频道配对与中继",
            summary: "Telegram / WhatsApp 扫码配对与多账号消息中继",
            keywords: ["配对", "中继", "relay", "onboarding", "telegram", "whatsapp", "二维码"],
            destination: .messagingOnboardingRelay, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "workspaceFiles", group: .serverAndWorkspace,
            title: "工作区文件",
            summary: "浏览宿主机项目目录并在线读写文本文件",
            keywords: ["工作区", "文件", "fs", "workspace", "目录", "编辑"],
            destination: .workspaceFiles, showsInBrowse: false, segment: .workspace
        ),
        SettingsCatalogEntry(
            id: "nativeDisplayEvents", group: .serverAndWorkspace,
            title: "桌面流与实时事件",
            summary: "直连 Hermes 原生桌面流 (/api/display/ws) 与事件总线",
            keywords: ["桌面", "屏幕流", "display", "vnc", "rfb", "实时事件", "events"],
            destination: .nativeDisplayEvents, showsInBrowse: false, segment: .workspace
        ),
        SettingsCatalogEntry(
            id: "localModels", group: .serverAndWorkspace,
            title: "本地模型",
            summary: "管理本机 GGUF 模型、在线检索与显存调度",
            keywords: ["本地模型", "gguf", "huggingface", "llama", "显存", "local models"],
            destination: .localModels, showsInBrowse: false, segment: .workspace
        ),
        SettingsCatalogEntry(
            id: "gitWorkbench", group: .serverAndWorkspace,
            title: "Git 工作台",
            summary: "查看仓库变更、Diff、分支与 Worktree",
            keywords: ["git", "diff", "worktree", "分支", "提交", "github"],
            destination: .gitWorkbench, showsInBrowse: false, segment: .workspace
        ),
        SettingsCatalogEntry(
            id: "customEndpoints", group: .agent,
            title: "自定义地址",
            summary: "管理自定义 OpenAI 兼容接口与多 Key 凭据池",
            keywords: ["地址", "endpoint", "pool", "多key", "自定义服务商"],
            destination: .customEndpoints, showsInBrowse: false
        ),
        SettingsCatalogEntry(
            id: "plugins", group: .agent,
            title: "插件",
            summary: "管理 Hermes Agent 插件与扩展模块",
            keywords: ["插件", "plugin", "plugins", "扩展"],
            destination: .plugins, showsInBrowse: false
        ),
    ]

    /// 某组在浏览态出现的行（清单序）
    public static func browseEntries(
        in group: SettingsGroupID
    ) -> [SettingsCatalogEntry] {
        entries.filter { $0.group == group && $0.showsInBrowse }
    }

    /// 某组的浏览行按段分组（台账 198 收敛 S7）：
    /// 段序按 SettingsSegmentID 声明序、段内保持清
    /// 单序，只返回非空段；无段字段的组返回空（消费
    /// 方对这类组整组一个 Section 渲染）
    public static func browseSegments(
        in group: SettingsGroupID
    ) -> [(segment: SettingsSegmentID, entries: [SettingsCatalogEntry])] {
        let browse = browseEntries(in: group)
        return SettingsSegmentID.allCases.compactMap { segment in
            let items = browse.filter { $0.segment == segment }
            return items.isEmpty ? nil : (segment: segment, entries: items)
        }
    }

    /// 搜索：查询去空白并折叠大小写后，对标题／副行／
    /// 关键词做包含匹配；标题命中排在副行／关键词命中
    /// 之前（按标题搜先达标题页，如搜「记忆」先达记忆
    /// 页、枢纽页「智能体配置」以副行含「记忆」随后），
    /// 同层内按清单序（清单序即 IA 序）；空查询返回
    /// 全部条目
    public static func search(
        _ query: String, locale: Locale = AppLocale.uiLocale
    ) -> [SettingsCatalogEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }

        func contains(_ value: String) -> Bool {
            value.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
        }

        func matches(_ key: String) -> Bool {
            contains(key) || contains(L10n.string(key, locale: locale))
        }

        var titleHits: [SettingsCatalogEntry] = []
        var otherHits: [SettingsCatalogEntry] = []
        for entry in entries {
            if matches(entry.title) {
                titleHits.append(entry)
            } else if matches(entry.summary) || entry.keywords.contains(where: contains) {
                otherHits.append(entry)
            }
        }
        return titleHits + otherHits
    }
}
