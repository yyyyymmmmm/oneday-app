import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 浏览器面（P2 打通，0.9.0）：枢纽浏览器段与电脑面
/// （P9）桌面段共用同一面（施工图 §4.3）。三件事：
/// 状态读盒桥（不再读 9119 computer-use 错位源）、
/// 画面是盒桥回的云电脑真实截图、接管走盒桥一动作
/// 一回图。视觉按设计标准 §5.7/§7-P2：整屏预览
/// aspect 1.6、圆角 12；接管态顶条 ink 底白字。
struct BrowserFaceView: View {
    @Environment(AppState.self) private var appState
    @State private var store: BoxBridgeStore
    /// 轮询归属：独立面（枢纽浏览器段）自跑可见轮询；
    /// 电脑面（P9）由 ComputerView 统一驱动并注入同一
    /// store，这里关掉防双轮询
    private let managesLoop: Bool
    /// 状态卡归属：独立面自带状态卡；电脑面由其状态头
    /// 统一呈现（同一 store、同一口径），这里关掉防两套
    private let showsStatusCard: Bool
    @State private var viewerItem: ChatImageViewerItem?
    /// 全屏接管目标（实时流 + 免登直控）；点「接管操作」打开
    @State private var takeoverTarget: CloudComputerTarget?

    init(
        store: BoxBridgeStore? = nil,
        managesLoop: Bool = true,
        showsStatusCard: Bool = true
    ) {
        _store = State(initialValue: store ?? BoxBridgeStore())
        self.managesLoop = managesLoop
        self.showsStatusCard = showsStatusCard
    }

    private var hubStatusText: String {
        if case .ready(let status) = store.hubState {
            return L10n.format("云电脑%@", L10n.string(status.stateText))
        }
        return L10n.string(store.hubState.statusLine)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: OneDayMetrics.spacingM) {
                if showsStatusCard {
                    statusCard
                }
                screenCard
                controlArea
            }
            .padding(.horizontal, OneDayMetrics.pageGutter)
            .padding(.vertical, OneDayMetrics.spacingM)
        }
        .background(DesignTokens.pageBackground)
        .task(id: ConnectionsStore.account(appState)) {
            viewerItem = nil
            takeoverTarget = nil
            if managesLoop {
                await store.runVisibleLoop(appState: appState)
            }
        }
        .onChange(of: store.takeover) { _, newValue in
            appState.boxTakeoverActive = newValue
        }
        .fullScreenCover(item: $viewerItem) { item in
            // 0.36.4：截图查看并入统一查看器（单图集合）
            ImageViewerView(items: [item], initialIndex: 0)
        }
        .fullScreenCover(item: $takeoverTarget) { target in
            CloudComputerTakeoverSheet(
                target: target,
                store: store
            )
        }
    }

    // MARK: - 状态卡

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            HStack(spacing: OneDayMetrics.spacingS) {
                Circle()
                    .fill(
                        store.status?.isRunning == true
                            ? DesignTokens.success : DesignTokens.tertiaryText
                    )
                    .frame(width: 9, height: 9)
                Text(hubStatusText)
                    .font(.headline)
                    .foregroundStyle(DesignTokens.primaryText)
                Spacer()
                Button {
                    Task { await store.refreshStatus(appState: appState) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: FrameworkIcon.inlineGlyphSize, weight: .medium))
                        // 第 83 条（命中域收口）：字形不变、
                        // 命中域外扩 44；负内边距按字形名义
                        // 14 抵消（(44−14)/2），状态行高由同
                        // 排标题文本主导、布局不动
                        .frame(
                            width: OneDayMetrics.minTapTarget,
                            height: OneDayMetrics.minTapTarget
                        )
                        .contentShape(Rectangle())
                        .padding(-(OneDayMetrics.minTapTarget - 14) / 2)
                }
                .buttonStyle(.odPressable)
                .foregroundStyle(DesignTokens.secondaryText)
                .accessibilityLabel("刷新状态")
            }
            switch store.hubState {
            case .ready(let status):
                VStack(alignment: .leading, spacing: OneDayMetrics.spacingMicro) {
                    Text(status.pageTitleText)
                        .font(.body)
                        .foregroundStyle(DesignTokens.primaryText)
                        .lineLimit(1)
                    let meta = status.pageMetaText()
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(2)
                    }
                    if let creditsLine = status.creditsLine {
                        Text(creditsLine)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                }
            case .notConfigured:
                Text("还没在 Hermes 里配置云电脑：到「设置 → 云电脑与远程主机」里配置密钥。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            case .bridgeUnavailable:
                Text("云电脑钥匙被拒：到「设置 → 云电脑与远程主机」里重新配置凭据。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            case .failed:
                Button("重试") {
                    Task { await store.refreshStatus(appState: appState) }
                }
                .buttonStyle(.bordered)
            case .loading:
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(OneDayMetrics.cardPadding)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner,
                        style: .continuous)
        )
    }

    // MARK: - 画面卡

    private var screenCard: some View {
        VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
            screenPreview
            HStack(spacing: OneDayMetrics.spacingS) {
                if let captured = store.screenshot?.capturedAt {
                    Text(L10n.format("截于 %@", BoxTimeText.hhmmss(captured)))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
                Spacer()
                if store.screenshotLoading || store.acting {
                    ProgressView()
                        .controlSize(.small)
                }
                Button {
                    Task { await store.refreshScreenshot(appState: appState) }
                } label: {
                    Label("刷新画面", systemImage: "arrow.clockwise")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .disabled(store.screenshotLoading || store.acting)
            }
            if store.screenshotFailed, store.screenshot != nil {
                Text("画面刷新失败，显示的是上一张截图。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
        .padding(OneDayMetrics.cardPadding)
        .background(
            DesignTokens.pageBackground,
            in: RoundedRectangle(cornerRadius: OneDayMetrics.containerCorner,
                        style: .continuous)
        )
    }

    @ViewBuilder
    private var screenPreview: some View {
        let aspect = store.screenshot?.aspect ?? 1.6
        ZStack {
            RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous)
                .fill(DesignTokens.pageBackground)
            if let data = store.screenshot?.imageData,
               let image = UIImage(data: data) {
                GeometryReader { proxy in
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(
                            width: proxy.size.width,
                            height: proxy.size.height
                        )
                        .contentShape(Rectangle())
                        .gesture(
                            SpatialTapGesture().onEnded { value in
                                handleScreenTap(
                                    at: value.location, in: proxy.size
                                )
                            }
                        )
                }
            } else if store.screenshotLoading {
                VStack(spacing: OneDayMetrics.spacingS) {
                    ProgressView()
                    Text("正在取画面…")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                }
            } else if store.screenshot != nil {
                Text("画面数据无法显示，请刷新。")
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            } else if store.status?.isRunning == false {
                VStack(spacing: OneDayMetrics.spacingS) {
                    Image(systemName: "moon.zzz")
                        .font(.system(size: FrameworkIcon.tabGlyphSize))
                        .foregroundStyle(DesignTokens.tertiaryText)
                    Text("云电脑休眠中")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                    Button("唤醒并查看") {
                        Task {
                            await store.refreshScreenshot(
                                appState: appState
                            )
                        }
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                Button("获取最新画面") {
                    Task {
                        await store.refreshScreenshot(appState: appState)
                    }
                }
                .buttonStyle(.bordered)
            }
        }
        .aspectRatio(aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard, style: .continuous))
    }

    /// 预览点按＝打开大图；真正操作走全屏接管页
    private func handleScreenTap(at point: CGPoint, in size: CGSize) {
        guard let shot = store.screenshot,
              let data = shot.imageData else { return }
        _ = point
        _ = size
        viewerItem = ChatImageViewerItem(source: .data(data))
    }

    // MARK: - 控制区

    private var controlArea: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            Button {
                openTakeover()
            } label: {
                Label("接管操作", systemImage: "hand.tap")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(store.status == nil || store.acting)
            if let note = store.actNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.danger)
            }
        }
    }

    private func openTakeover() {
        let status = store.status
        takeoverTarget = CloudComputerTarget(
            id: status?.boxId ?? "live-box",
            boxID: status?.boxId,
            liveURL: status?.viewUrl ?? ""
        )
    }
}
