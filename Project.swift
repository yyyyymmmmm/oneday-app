import ProjectDescription

let iOS26 = DeploymentTargets.iOS("26.0")

let project = Project(
    name: "OneDay",
    organizationName: "site.didichou",
    settings: .settings(base: [
        "SWIFT_VERSION": "6.0",
        "TARGETED_DEVICE_FAMILY": "1",
        "MARKETING_VERSION": "1.0.18",
        "CURRENT_PROJECT_VERSION": "353",
    ]),
    targets: [
        .target(
            name: "OneDayCore",
            destinations: .iOS,
            product: .framework,
            bundleId: "site.didichou.oneday.core",
            deploymentTargets: iOS26,
            infoPlist: .default,
            sources: ["Sources/OneDayCore/**"],
            // §417：swift-markdown 解析核（0.6.0）+ #22 RFC 8895 EventSource（1.6.0 动态库）
            dependencies: [
                .external(name: "Markdown"),
                .external(name: "EventSource"),
            ]
        ),
        .target(
            name: "OneDayDesign",
            destinations: .iOS,
            product: .framework,
            bundleId: "site.didichou.oneday.design",
            deploymentTargets: iOS26,
            infoPlist: .default,
            sources: ["Sources/OneDayDesign/**"],
            dependencies: [.target(name: "OneDayCore")]
        ),
        .target(
            name: "OneDayApp",
            destinations: .iOS,
            product: .app,
            bundleId: "site.didichou.oneday",
            deploymentTargets: iOS26,
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "Hodie",
                // 版本号直写 Info.plist（沿礼记 v4.4 实证口径）：Tuist 默认
                // 模板不把工程设置的 MARKETING_VERSION 展开进 plist，
                // 只写字面量才进包。
                "CFBundleShortVersionString": "1.0.18",
                "CFBundleVersion": "353",
                "ITSAppUsesNonExemptEncryption": false,
                // 2026-12-02：反馈端点改走自有域名（inkroot.cn 在 Cloudflare，
                // 自定义域直绑同一 Worker），改善国内可达性；提交与状态查询同源。
                "OneDayFeedbackEndpointURL": "https://feedback.inkroot.cn",
                "OneDayFeedbackEmail": "inkroot001@gmail.com",
                // 实时活动（总表 163，DESIGN §385.3）：
                // App 内发起的聊天运行进行态上锁屏/灵
                // 动岛；缺此键 Activity.request 必失败
                "NSSupportsLiveActivities": true,
                "OneDayAPNSEnvironment": "$(ONEDAY_APNS_ENVIRONMENT)",
                "UIRequiredDeviceCapabilities": ["arm64"],
                "UILaunchScreen": ["UIColorName": "LaunchBackground", "UIImageName": "LaunchMark"],
                // 自托管场景：允许连接局域网内的自建服务器（http）。
                // 公网服务器仍走 https；上架前如需收紧在此复核
                // （自托管取舍：局域网 http 放行，公网仍 https）。
                "NSAppTransportSecurity": [
                    "NSAllowsLocalNetworking": true,
                ],
                // 本机上下文按实际功能分别说明用途。
                "NSLocalNetworkUsageDescription": "Hodie 使用本地网络连接你填写的局域网 Hermes 服务器，以便聊天、读取工作区和管理任务。",
                "NSCalendarsFullAccessUsageDescription": "Hodie 读取日历来显示日程、回答日程问题，也可添加事件。授权后，日程摘要可同步到你配置的 Hermes 服务器。",
                "NSRemindersFullAccessUsageDescription": "Hodie 读取提醒事项来显示待办、回答待办问题，也可添加提醒。授权后，未完成提醒可同步到你配置的 Hermes 服务器。",
                "NSPhotoLibraryUsageDescription": "允许后，Hodie 会在附件面板显示最近照片，供你选择要发送的图片。",
                // 图片查看器保存（0.36.4）：只在用户在查
                // 看器里点「下载」时申请 addOnly、只保存
                // 用户选中的那一张；不读相册、不作其他用
                "NSPhotoLibraryAddUsageDescription": "Hodie 需要把图片存入你的相册：只在你在图片查看器里点「下载」时保存你选中的那一张图片，不会读取你的相册。",
                // 语音输入（0.36.6）：端上识别——只在用
                // 户点麦克风时申请；文案说清录音只在本
                // 机处理、不出手机（规格 §3.4 定版文案）
                "NSMicrophoneUsageDescription": "Hodie 使用麦克风在 iPhone 上将听写内容转成文字。",
                // 应用锁（设置 → 服务与安全 → 应用锁）：面容只在本地验证
                // 解锁，不上传面容信息；缺此键 evaluatePolicy 直接失败。
                "NSFaceIDUsageDescription": "Hodie 使用面容 ID 确认是你本人在打开 App：只在本地验证解锁，不会上传面容信息。",
                "NSSpeechRecognitionUsageDescription": "Hodie 使用语音识别把你的话转成文字；识别在你的 iPhone 本机完成，录音不会离开手机。",
                // 相机（设备扩容批三）：拍照与文档扫
                // 描都由用户当面取景完成，文案说清发
                // 起方与落点——图片只存进 OneDay 自
                // 己文件夹、不进系统相册；缺此键取景
                // 界面打不开
                "NSCameraUsageDescription": "Hodie 需要使用相机：只有你在对话中主动拍照或由你确认的拍照请求时才会打开取景框；拍到的图片只存进 Hodie 自己的文件夹，不自动写入系统相册。",
                // 定位（设备扩容批四）：只有「使用
                // 时」一档——文案钉死不做后台定位、
                // 不存位置副本；缺此键定位请求直接
                // 失败
                "NSLocationWhenInUseUsageDescription": "Hodie 需要在你使用 App 期间读取你的位置，仅在你询问当前位置、天气或附近地点时按需附带给你的自托管 AI 助手，不做后台定位，不保存历史轨迹。",
                // 快捷指令回执的 URL scheme（设备扩
                // 容批四）：x-callback-url 运行完一条
                // 快捷指令后，系统按 oneday://shortcut-
                // callback/<随机码>/<档> 回到 OneDay
                // 交回执；随机码一次性，外部链接打进
                // 来对不上就安静忽略
                "CFBundleURLTypes": [
                    [
                        "CFBundleURLName": "site.didichou.oneday.shortcut-callback",
                        "CFBundleURLSchemes": ["oneday"],
                    ],
                ],
                // 拉起白名单的「装没装」探测声明（设
                // 置页根地址＋四个登记应用的 scheme＋
                // 快捷指令；系统上限 50 条，本表只用
                // 6 条）
                "LSApplicationQueriesSchemes": ["weixin", "alipay", "iosamap", "maps", "shortcuts"],
            ]),
            sources: ["Sources/OneDayApp/**"],
            // 解压后的技能树只作打包素材。按文件名摊进 App 包会撞名
            // （大量 SKILL.md / README.md）。进包的是 hermes-kit-cn zip。
            resources: [
                .glob(
                    pattern: "App/Resources/**",
                    excluding: ["App/Resources/hermes-native-skills-cn/**"]
                ),
            ],
            dependencies: [
                .target(name: "OneDayCore"),
                .target(name: "OneDayDesign"),
                .target(name: "OneDayWidgets"),
                // §418：Nuke 核心＋NukeUI（13.2.3）
                .external(name: "Nuke"),
                .external(name: "NukeUI"),
                // 第 2 批成熟库真切流（#20–#23）
                .external(name: "KeychainAccess"),
                .external(name: "Highlightr"),
                .external(name: "EventSource"),
                .external(name: "MCP"),
            ],
            // 备用 App 图标（2026-12-05 第 2 问）：8 款
            // appiconset 与主图标同进资产目录编译，名字
            // 清单在此登记，外观页经 setAlternateIconName
            // 按同名切换（清单与资产目录、AppearanceView
            // 选项表三处同源同名，改一处须同步三处）
            settings: .settings(base: [
                "CODE_SIGN_ENTITLEMENTS": "$(ONEDAY_APNS_ENTITLEMENTS)",
                "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
                "ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES": "AppIcon-SunriseOrange AppIcon-NightGold AppIcon-InkBlack AppIcon-PaperCream AppIcon-ForestGreen AppIcon-DuskPurple AppIcon-SakuraPink",
                "ASSETCATALOG_COMPILER_INCLUDE_ALL_APPICON_ASSETS": "YES",
            ]),
        ),
        .target(
            // 实时活动呈现扩展（总表 163，DESIGN
            // §385.3）：只承载 RunLiveActivity 的锁屏
            // 面与灵动岛，无桌面小组件；属性型与 App
            // 共用 OneDayCore 的 RunLiveActivityAttributes
            name: "OneDayWidgets",
            destinations: .iOS,
            product: .appExtension,
            bundleId: "site.didichou.oneday.widgets",
            deploymentTargets: iOS26,
            infoPlist: .extendingDefault(with: [
                "CFBundleShortVersionString": "1.0.18",
                "CFBundleVersion": "353",
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.widgetkit-extension",
                ],
            ]),
            sources: ["Sources/OneDayWidgets/**"],
            dependencies: [.target(name: "OneDayCore"), .target(name: "OneDayDesign")]
        ),
        .target(
            name: "OneDayCoreTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "site.didichou.oneday.core.tests",
            deploymentTargets: iOS26,
            infoPlist: .default,
            sources: ["Tests/OneDayCoreTests/**"],
            dependencies: [
                .target(name: "OneDayCore"),
                .target(name: "OneDayDesign"),
            ]
        ),
        // App 宿主测试（抽屉热修诊断起）：控制器级
        // 行为只能在 App 模块内验（@testable 宿主
        // 测试），与 Core 纯逻辑测试分家
        .target(
            name: "OneDayAppTests",
            destinations: .iOS,
            product: .unitTests,
            bundleId: "site.didichou.oneday.app.tests",
            deploymentTargets: iOS26,
            infoPlist: .default,
            sources: ["Tests/OneDayAppTests/**"],
            dependencies: [
                .target(name: "OneDayApp"),
                .external(name: "Nuke"),
            ]
        ),
        // UI 测试（症二阶段二动作级验证起）：系统级
        // 真实点按只能走 XCUITest（宿主内自造 UIEvent
        // 投递两轮实证到不了 SwiftUI 按钮 machinery，
        // 见 TAP-DISPATCH-DATA 的仪表记录）；实验装配
        // 在 App 侧 DEBUG 启动参数门后（CapsuleTap-
        // Harness），发布构建恒不触发
        .target(
            name: "OneDayUITests",
            destinations: .iOS,
            product: .uiTests,
            bundleId: "site.didichou.oneday.app.uitests",
            deploymentTargets: iOS26,
            infoPlist: .default,
            sources: ["Tests/OneDayUITests/**"],
            dependencies: [
                .target(name: "OneDayApp"),
            ]
        ),
    ],
    schemes: [
        .scheme(
            name: "OneDayApp",
            shared: true,
            buildAction: .buildAction(targets: ["OneDayApp"]),
            testAction: .targets([
                "OneDayCoreTests", "OneDayAppTests", "OneDayUITests",
            ]),
            runAction: .runAction(executable: "OneDayApp")
        ),
        .scheme(
            name: "OneDayCore",
            shared: true,
            buildAction: .buildAction(targets: ["OneDayCore"]),
            testAction: .targets(["OneDayCoreTests"])
        ),
    ]
)
