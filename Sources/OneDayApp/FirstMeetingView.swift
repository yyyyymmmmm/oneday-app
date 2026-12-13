import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// A single decision after sign-in. Only an explicit start with a configured
/// model requests a greeting. An unreadable model catalog never blocks entry.
struct FirstMeetingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @AppStorage(AppearanceStorageKeys.showTopBarAvatar) private var showAvatar = true

    let hasDefaultModel: Bool?
    let showIntroduction: Bool
    let configure: () -> Void

    @State private var avatarFrame = CGRect.zero
    @State private var opened = false
    @State private var revealed = false
    @State private var leaving = false
    @State private var readyToEnter = false

    private var staticIntro: Bool { reduceMotion || !showIntroduction || typeSize.isAccessibilitySize }
    private var showFace: Bool { staticIntro || revealed || leaving }
    private var diameter: CGFloat { verticalSize == .compact || typeSize.isAccessibilitySize ? 88 : 120 }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: OneDayMetrics.spacingXL) {
                    TiantianPreviewButton(enabled: appState.agentCharacterPresetID != nil) {
                        introduction
                    }
                    .accessibilityIdentifier("firstMeeting.spin")
                    VStack(spacing: OneDayMetrics.spacingSM) {
                        Text(L10n.format("你好，我是%@", appState.agentDisplayName))
                            .font(.largeTitle.bold())
                            .foregroundStyle(DesignTokens.pageText)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("firstMeeting.title")
                        Text(subtitle)
                            .font(.body)
                            .foregroundStyle(DesignTokens.pageHint)
                            .lineSpacing(4)
                            .frame(maxWidth: 320)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(showFace && !leaving ? 1 : 0)
                    .offset(y: showFace ? 0 : 8)
                }
                .padding(.horizontal, OneDayMetrics.pageGutter)
                .padding(.vertical, OneDayMetrics.spacingXL)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
                .frame(maxWidth: 460)
                .padding(.horizontal, OneDayMetrics.spacingL)
                .padding(.top, OneDayMetrics.spacingS)
                .padding(.bottom, OneDayMetrics.spacingXL)
                .opacity(leaving ? 0 : 1)
        }
        .disabled(leaving)
        .background(DesignTokens.pageBackground.ignoresSafeArea())
        .task { await appState.refreshIdentitySurfaces(force: true) }
        .task {
            guard showIntroduction else { return }
            if !staticIntro {
                withAnimation(.spring(duration: 0.48, bounce: 0.12)) { opened = true }
                do { try await Task.sleep(for: .milliseconds(395)) } catch { return }
                guard !leaving else { return }
                withAnimation(.easeInOut(duration: 0.46)) { revealed = true }
            }
            Haptics.success()
        }
        .task(id: leaving) {
            guard leaving else { return }
            if !reduceMotion {
                do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
            }
            guard !Task.isCancelled, let config = appState.config else { return }
            if !appState.isDemo {
                FirstRunOnboardingPersistence.markCompleted(for: config.baseString)
            }
            appState.router.firstMeeting.begin(
                owner: appState.accountGeneration, greet: readyToEnter,
                source: showAvatar && !reduceMotion && !typeSize.isAccessibilitySize ? avatarFrame : nil
            )
            appState.activatePreparedConnection()
        }
    }

    private var subtitle: String {
        switch hasDefaultModel {
        case .some(true): L10n.string("聊聊天，整理文件，或者一起完成今天的计划。")
        case .some(false): L10n.string("选择一个模型，就能开始第一段对话。")
        case nil: L10n.string("已连接。暂时无法确认默认模型，你可以稍后再设置。")
        }
    }

    private var introduction: some View {
        ZStack {
            if !staticIntro {
                SwallowMark()
                    .fill(DesignTokens.linkText.gradient)
                    .rotation3DEffect(.degrees(opened ? 0 : -62), axis: (x: 1, y: 0.4, z: 0))
                    .scaleEffect(opened ? 1 : 0.65)
                    .offset(y: revealed ? -20 : 0)
                    .opacity(showFace ? 0 : 1)
            }
            MeetingAvatar(diameter: diameter)
                .scaleEffect(showFace ? 1 : 0.62)
                .opacity(showFace ? 1 : 0)
        }
        .frame(width: diameter, height: diameter)
        .background(MeetingFrameReader { avatarFrame = $0 })
        .accessibilityHidden(true)
    }

    private var actions: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            if hasDefaultModel == true {
                Button(L10n.string("开始对话")) { enter(greet: true) }
                    .buttonStyle(.odPrimary)
                    .accessibilityIdentifier("firstMeeting.start")
            } else {
                Button(L10n.string("配置模型")) {
                    Haptics.selection()
                    configure()
                }
                .buttonStyle(.odPrimary)
                .accessibilityIdentifier("firstMeeting.configure")
                Button(L10n.string("稍后设置")) { enter(greet: false) }
                    .foregroundStyle(DesignTokens.linkText)
                    .frame(minHeight: OneDayMetrics.minTapTarget)
                    .accessibilityIdentifier("firstMeeting.skip")
            }
        }
    }

    private func enter(greet: Bool) {
        guard !leaving else { return }
        Haptics.light()
        readyToEnter = greet
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { leaving = true }
    }
}

struct MeetingAvatar: View {
    @Environment(AppState.self) private var appState
    let diameter: CGFloat
    var flying = false

    var body: some View {
        AgentLiveAvatarView(
            presetID: appState.agentCharacterPresetID, fallback: appState.agentAvatarImage,
            diameter: diameter, motion: flying ? .connecting : .idle
        )
        .id(appState.agentProfileStore.revision)
        .frame(width: diameter, height: diameter)
    }
}
