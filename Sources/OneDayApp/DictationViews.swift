import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 听写录音条和转写结果操作。丢弃与确认分别交给听写控制器处理。

/// 录音条（0.36.17 形态）：垃圾桶废弃（丢本次段与
/// 已得文本）／波形＋计时／■ 停（落稿进输入框）／
/// ↑ 发送（落定直发）。准备中中部换模型进度、整理
/// 中换「正在整理…」；三钮可用性走 Core 的
/// DictationBarPolicy 单点表，视图不自判
struct DictationBar: View {
    var controller: DictationController
    var reduceMotion: Bool

    private var controls: DictationBarPolicy.Controls {
        DictationBarPolicy.controls(for: controller.phase)
    }

    var body: some View {
        VStack(spacing: OneDayMetrics.spacingS) {
            HStack(alignment: .center) {
                discardButton
                Spacer(minLength: OneDayMetrics.spacingM)
                centerCluster
                Spacer(minLength: OneDayMetrics.spacingM)
                stopButton
                sendButton
            }
            if controller.showSilenceHint,
               controller.phase == .recording {
                Text("还没听到声音，把手机拿近一点试试")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .padding(.horizontal, OneDayMetrics.spacingSM)
        .padding(.vertical, OneDayMetrics.spacingS)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var discardButton: some View {
        Button {
            controller.cancel()
        } label: {
            Image(systemName: "trash")
                .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                .background(DesignTokens.fieldFill, in: Circle())
                // 第 83 条（命中域收口）：视觉盘 30 不变、
                // 命中域外扩 44（外层矩形取代旧 30 圆命中
                // 形）；负内边距抵消外扩、录音条布局仍按
                // 30 走
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget
                        - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .disabled(!controls.discardEnabled)
        .opacity(controls.discardEnabled ? 1 : 0.4)
        .accessibilityLabel("丢弃本次录音")
    }

    private var stopButton: some View {
        Button {
            controller.stopAndCommit()
        } label: {
            Image(systemName: "stop.fill")
                .font(.system(size: FrameworkIcon.miniGlyphSize, weight: .semibold))
                .foregroundStyle(DesignTokens.primaryText)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                .background(DesignTokens.fieldFill, in: Circle())
                // 第 83 条（命中域收口）：视觉盘 30 不变、
                // 命中域外扩 44（外层矩形取代旧 30 圆命中
                // 形）；负内边距抵消外扩、录音条布局仍按
                // 30 走
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget
                        - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .disabled(!controls.stopEnabled)
        .opacity(controls.stopEnabled ? 1 : 0.4)
        .accessibilityLabel("停止录音，把文字填入输入框")
    }

    private var sendButton: some View {
        Button {
            controller.stopAndSend()
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: FrameworkIcon.smallGlyphSize, weight: .bold))
                .foregroundStyle(DesignTokens.onAccent)
                .frame(
                    width: ComposerLayout.buttonHeight,
                    height: ComposerLayout.buttonHeight
                )
                .background(DesignTokens.cardSurface, in: Circle())
                // 第 83 条（命中域收口）：视觉盘 30 不变、
                // 命中域外扩 44（外层矩形取代旧 30 圆命中
                // 形）；负内边距抵消外扩、录音条布局仍按
                // 30 走
                .frame(
                    width: OneDayMetrics.minTapTarget,
                    height: OneDayMetrics.minTapTarget
                )
                .contentShape(Rectangle())
                .padding(
                    -(OneDayMetrics.minTapTarget
                        - ComposerLayout.buttonHeight) / 2
                )
        }
        .buttonStyle(.odPressable)
        .disabled(!controls.sendEnabled)
        .opacity(controls.sendEnabled ? 1 : 0.4)
        .accessibilityLabel("停止录音并发送")
    }

    @ViewBuilder
    private var centerCluster: some View {
        if controller.phase == .preparing {
            HStack(spacing: OneDayMetrics.spacingS) {
                ProgressView()
                Text(controller.assetProgress > 0
                    ? "正在准备语音模型 "
                        + "\(Int(controller.assetProgress * 100))%"
                    : "正在准备语音模型…")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } else if controller.phase == .finishing {
            // 整理中（0.36.17）：停/发送已按下、终稿
            // 未落定——final 交付可达数秒，条上必须
            // 有明确在办的信号，不许假死无反馈
            HStack(spacing: OneDayMetrics.spacingS) {
                ProgressView()
                Text("正在整理…")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        } else {
            HStack(spacing: OneDayMetrics.spacingSM) {
                if reduceMotion {
                    levelBar
                } else {
                    waveform
                }
                NumberText(DictationTiming.format(
                    elapsedSeconds: controller.elapsedSeconds), font: .subheadline)
                    .foregroundStyle(controller.isTimingWarning
                        ? DesignTokens.warningText : DesignTokens.secondaryText)
            }
        }
    }

    /// 9 根竖条：高度只由真实电平采样决定（Core 波
    /// 形环），无电平即平线——不许假动画
    private var waveform: some View {
        HStack(alignment: .center, spacing: OneDayMetrics.stackGap) {
            ForEach(
                Array(controller.waveformBars.enumerated()),
                id: \.offset
            ) { _, value in
                Capsule()
                    .fill(DesignTokens.primaryText)
                    .frame(width: 3, height: 4 + value * 14)
            }
        }
        .frame(height: 18)
        .animation(.linear(duration: 0.12), value: controller.waveformBars)
        .accessibilityHidden(true)
    }

    /// Reduce Motion 降级：单条横向电平尺（规格 §3.2）
    private var levelBar: some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(DesignTokens.fieldFill)
                .frame(width: 72, height: 4)
            Capsule()
                .fill(DesignTokens.primaryText)
                .frame(width: 72 * controller.level, height: 4)
        }
        .accessibilityHidden(true)
    }
}

/// 权限预备页（续编 S1–S4：问前先讲用途、语言同页
/// 选）：点「开始使用」才触发系统弹窗；被拒后的降
/// 级路（键盘听写）同页明示。0.36.8：权限只剩麦克
/// 风一件——SpeechAnalyzer 路线官方口径不需要语音
/// 识别授权，原「语音识别」行整行删除
struct DictationPrepSheet: View {
    @Bindable var controller: DictationController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OneDayMetrics.spacingM) {
                VStack(spacing: OneDayMetrics.spacingSM) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: FrameworkIcon.largeGlyphSize, weight: .regular))
                        .foregroundStyle(DesignTokens.onAccent)
                        .frame(width: 64, height: 64)
                        .background(DesignTokens.cardSurface, in: Circle())
                    Text("用说话来输入")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                }
                .frame(maxWidth: .infinity, alignment: .center)

                Text("点一下麦克风，说完点「停」，文字会填进输入框，"
                    + "改完再发；点「发送」则停录后直接发出去。")
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText)

                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    Label {
                        Text("识别在你的 iPhone 本机完成，录音不会上传服务器")
                    } icon: {
                        Image(systemName: "iphone")
                    }
                    Label {
                        Text("需要开麦克风：把你说的话录下来")
                    } icon: {
                        Image(systemName: "mic")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)

                VStack(alignment: .leading, spacing: OneDayMetrics.spacingS) {
                    Text("识别语言")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.primaryText)
                    ForEach(DictationLanguage.allCases, id: \.rawValue) {
                        language in
                        Button {
                            controller.language = language
                        } label: {
                            HStack {
                                Text(language.displayName)
                                    .foregroundStyle(DesignTokens.primaryText)
                                Spacer()
                                if controller.language == language {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(DesignTokens.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.odPressable)
                    }
                }

                Button("开始使用") {
                    controller.prepConfirmStart()
                }
                .buttonStyle(.odPrimary)
                .padding(.top, OneDayMetrics.spacingS)

                Button("用键盘听写") {
                    controller.prepUseKeyboard()
                }
                .buttonStyle(.odPressable)
                .frame(maxWidth: .infinity, alignment: .center)
                .foregroundStyle(DesignTokens.secondaryText)

                Text("键盘听写：点输入框后，用键盘上的麦克风按钮也能说话输入，不需要这里的权限。")
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .padding(.horizontal, OneDayMetrics.spacingM)
            .padding(.vertical, OneDayMetrics.spacingM)
        }
        .presentationDragIndicator(.visible)
        .onDisappear { controller.prepDismissed() }
    }
}

/// 失败文案（三段式，续编 S10：发生了什么＋影响＋
/// 怎么办；零行话、零外文漏出）
func dictationFailureMessage(_ failure: DictationFailure) -> String {
    switch failure {
    case .permissionDenied:
        return "语音输入没开权限，暂时用不了。去设置里打开麦克风，或者直接打字、用键盘自带的听写。"
    case .nothingHeard:
        return "没有听清，请再试一次。靠近麦克风、说慢一点会更清楚。"
    case .interrupted:
        return "录音被打断了。识别到的内容已经保留在输入框里，可以接着说或直接改。"
    case .engineUnavailable:
        return "这台手机暂时用不了语音输入。用键盘自带的听写也能说话输入。"
    case .assetDownloadFailed:
        return "语音模型没下载成功，检查网络后再点麦克风重试。"
    case .engineError:
        return "识别中途出错了。已经识别出的内容保留在输入框里，可以再试一次。"
    }
}
