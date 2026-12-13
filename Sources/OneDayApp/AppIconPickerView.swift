import OneDayCore
import OneDayDesign
import SwiftUI
import UIKit

/// 图标和聊天共用主题名称与次序，桌面主图标（信息蓝）置顶。
/// 轮播使用独立的缩略图，只有用户确认时才更换桌面图标。
struct AppIconOption: Identifiable {
    let id: String
    let iconName: String?
    let thumbAsset: String
    private let nameKey: String
    var displayName: String { L10n.string(nameKey) }

    private init(theme: ChatTheme) {
        id = theme.id
        nameKey = theme.displayName
        let primary = theme.id == "messageBlue"
        let suffix = theme.id.prefix(1).uppercased() + theme.id.dropFirst()
        iconName = primary ? nil : "AppIcon-\(suffix)"
        thumbAsset = primary ? "IconThumb-Default" : "IconThumb-\(suffix)"
    }

    static let all = ChatThemes.all.map(AppIconOption.init(theme:))
        .sorted { $0.iconName == nil && $1.iconName != nil }

    // 老版本的图标名仅用于定位最接近的预览，实际生效状态仍以 UIKit 为准。
    private static let legacyThemeIDs = [
        "AppIcon-SunriseOrange": "terracotta",
        "AppIcon-NightGold": "wheat",
        "AppIcon-InkBlack": "graphite",
        "AppIcon-PaperCream": "linenBlue",
        "AppIcon-ForestGreen": "pineInk",
        "AppIcon-DuskPurple": "midnightIndigo",
        "AppIcon-SakuraPink": "mauve"
    ]

    static func index(forIconName name: String?) -> Int {
        guard let name else { return 0 }
        if let legacyID = legacyThemeIDs[name] {
            return all.firstIndex { $0.id == legacyID } ?? 0
        }
        return all.firstIndex { $0.iconName == name } ?? 0
    }

    static func option(forIconName name: String?) -> AppIconOption {
        all[index(forIconName: name)]
    }
}

/// Read the installed icon at launch. During this process UIKit's successful
/// completion is authoritative, even if alternateIconName still reads its old value.
@MainActor @Observable
final class AppIconSelection {
    static let shared = AppIconSelection()
    private(set) var currentName = UIApplication.shared.alternateIconName
    private(set) var isApplying = false

    func apply(_ name: String?) async throws {
        guard !isApplying, name != currentName else { return }
        isApplying = true
        defer { isApplying = false }
        try await UIApplication.shared.setAlternateIconName(name)
        currentName = name
    }
}

/// 拖动或点按只更新轮播预览，和聊天主题的实际选择相互独立。
struct AppIconPickerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let selection = AppIconSelection.shared
    /// 轮播连续进度（源码 progress 同义：整数位＝当前
    /// 图标，拖拽期为小数）
    @State private var progress: Double = 0
    @State private var dragStart: Double?
    @State private var errorText: String?

    private static let last = Double(AppIconOption.all.count - 1)
    /// SNAP 弹簧（源码原值：duration 400ms、damping-
    /// Ratio 0.8 → SwiftUI spring(duration:bounce:)
    /// 的 bounce 0.2）
    private var snapAnimation: Animation {
        reduceMotion
            ? .easeOut(duration: 0.2)
            : .spring(response: 0.42, dampingFraction: 0.82)
    }


    private var index: Int {
        min(AppIconOption.all.count - 1, max(0, Int(progress.rounded())))
    }

    private var selectedOption: AppIconOption {
        AppIconOption.all[index]
    }

    private var isCurrentSelected: Bool {
        selectedOption.iconName == selection.currentName
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let size = min(width * 0.4, max(104, geo.size.height * 0.20), 168)
            let geometry = ArcFanGeometry(width: width, size: size)
            ScrollView {
                VStack(spacing: OneDayMetrics.spacingM) {
                    counter
                    carousel(width: width, size: size, geometry: geometry)
                        .frame(height: geometry.canvasHeight)
                    Text(selectedOption.displayName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(DesignTokens.pageText)
                        .id(index)
                        .transition(.opacity)
                        .multilineTextAlignment(.center)
                    thumbnails
                        .padding(.horizontal, OneDayMetrics.pageGutter)
                    applyButton
                        .frame(maxWidth: 360)
                        .padding(.horizontal, OneDayMetrics.pageGutter)
                    if let errorText {
                        Text(errorText)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.danger)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, OneDayMetrics.pageGutter)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, OneDayMetrics.spacingS)
                .padding(.bottom, OneDayMetrics.spacingL)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(DesignTokens.pageBackground)
        .navigationTitle("App 图标")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            progress = Double(AppIconOption.index(forIconName: selection.currentName))
        }
        .onChange(of: index) { _, _ in
            errorText = nil
            // 跨档即发 selection 震（源码 useAnimated-
            // Reaction → step 的 haptics.selection 同位）
            Haptics.selection()
        }
    }

    // MARK: 计数（滚动数字，DIGIT_SPRING 350ms/0.9）

    /// 计数器（参照源码 Counter 原形态：两位滚动数字
    /// ＋小字后缀——后缀 13pt medium、次级色、底对齐
    /// 并下沉 4pt、左距 4pt；旧版把后缀做成与数字同
    /// 号的 28pt，形态不对，一并正掉）
    private var counter: some View {
        HStack(alignment: .bottom, spacing: 0) {
            RollingDigit(digit: (index + 1) / 10)
            RollingDigit(digit: (index + 1) % 10)
            Text(verbatim: String(format: "/ %02d", AppIconOption.all.count))
                .font(DesignTokens.meta.weight(.medium))
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.leading, 4)
                .padding(.bottom, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.format("第 %lld 个，共 %lld 个", Int64(index + 1), Int64(AppIconOption.all.count)))
    }

    // MARK: 轮播

    /// 弧形扇面（2026-12-06 取代直线轮播，形态照参考
    /// Arc Card Deck Fan Picker）：全部图标排在一段大圆弧上，
    /// 当前档位在弧顶并弹起，两侧邻卡自然分开让出缺口。
    /// 每张卡的弹起由 ArcFanGeometry.placement 逐帧驱动，松手
    /// 后按速度投射落点并弹性吸附。
    private func carousel(
        width: CGFloat, size: CGFloat, geometry: ArcFanGeometry
    ) -> some View {
        ZStack {
            ForEach(Array(AppIconOption.all.enumerated()), id: \.element.id) { offset, option in
                let pos = ArcFanGeometry.placement(
                    index: offset, progress: progress, geometry: geometry
                )
                Image(option.thumbAsset)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size, height: size)
                    .clipShape(
                        RoundedRectangle(
                            cornerRadius: size * 0.225,
                            style: .continuous
                        )
                    )
                    .shadow(color: DesignTokens.shadowBase.opacity(0.14), radius: 10, y: 5)
                    .scaleEffect(pos.scale)
                    .rotationEffect(.radians(reduceMotion ? 0 : pos.angle))
                    .position(x: pos.center.x, y: pos.center.y)
                    .opacity(pos.opacity)
                    .zIndex(pos.z)
            }
        }
        .frame(width: width, height: geometry.canvasHeight)
        // 画布自裁：邻卡下半身允许延出画布，但不许压到上方计数
        .clipped()
        .contentShape(Rectangle())
        .gesture(dragGesture(spacing: geometry.stepWidth))
        .simultaneousGesture(tapGesture(geometry: geometry))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("App 图标")
        .accessibilityValue(L10n.format(
            "%@，第 %lld 个，共 %lld 个", selectedOption.displayName,
            Int64(index + 1), Int64(AppIconOption.all.count)
        ))
        .accessibilityIdentifier("appearance.iconCarousel")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: moveTo(index + 1)
            case .decrement: moveTo(index - 1)
            @unknown default: break
            }
        }
    }

    /// 点按：命中哪张卡就把该档吸附到弧顶
    private func tapGesture(geometry: ArcFanGeometry) -> some Gesture {
        SpatialTapGesture()
            .onEnded { value in
                guard let hit = ArcFanGeometry.hitIndex(
                    at: value.location, progress: progress,
                    geometry: geometry, cardCount: AppIconOption.all.count, reduceMotion: reduceMotion
                ) else { return }
                moveTo(hit)
            }
    }

    /// 档位吸附（点按与无障碍增减共用）
    private func moveTo(_ target: Int) {
        let clamped = min(AppIconOption.all.count - 1, max(0, target))
        withAnimation(snapAnimation) {
            progress = Double(clamped)
        }
    }

    private func dragGesture(spacing: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil { dragStart = progress }
                let raw = (dragStart ?? progress)
                    - Double(value.translation.width) / spacing
                progress = rubberBand(raw)
            }
            .onEnded { value in
                dragStart = nil
                // 参考：松手沿预测甩动投射（×0.75）后取整到最近档
                let extra = Double(value.predictedEndTranslation.width - value.translation.width) / spacing
                let proj = progress - extra * ArcFanMotion.projectionFactor
                let target = min(Self.last, max(0, proj.rounded()))
                withAnimation(snapAnimation) {
                    progress = target
                }
            }
    }

    /// 橡皮筋（参考 rubber：越界段 1.6 曲线）
    private func rubberBand(_ value: Double) -> Double {
        // 参考 rubber(x) = 1.6(1 − 1/(x·0.55/1.6 + 1))，越界才作用
        func rubber(_ x: Double) -> Double { 1.6 * (1 - 1 / (x * 0.55 / 1.6 + 1)) }
        if value < 0 { return -rubber(-value) }
        if value > Self.last { return Self.last + rubber(value - Self.last) }
        return value
    }

    /// Jump straight to a theme without changing the installed home screen icon.
    private var thumbnails: some View {
        let column = GridItem(.flexible(minimum: OneDayMetrics.minTapTarget), spacing: OneDayMetrics.spacingSM)
        return LazyVGrid(columns: Array(repeating: column, count: 5), spacing: OneDayMetrics.spacingS) {
            ForEach(Array(AppIconOption.all.enumerated()), id: \.element.id) { offset, option in
                let highlighted = offset == index
                Button {
                    moveTo(offset)
                } label: {
                    Image(option.thumbAsset)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard))
                        .shadow(color: DesignTokens.shadowBase.opacity(0.12), radius: 3, y: 1)
                        .padding(OneDayMetrics.spacingXS)
                        .overlay {
                            if highlighted {
                                RoundedRectangle(cornerRadius: OneDayMetrics.radiusCard + OneDayMetrics.spacingXS)
                                    .strokeBorder(DesignTokens.accent, lineWidth: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.displayName)
                .accessibilityAddTraits(highlighted ? .isSelected : [])
                .accessibilityIdentifier("appearance.icon." + option.id)
            }
        }
        .frame(maxWidth: 340)
    }

    // MARK: 生效按钮

    private var applyButton: some View {
        Button {
            applySelected()
        } label: {
            Text(L10n.string(isCurrentSelected ? "当前图标" : "使用此图标"))
        }
        .primaryAction(isLoading: selection.isApplying, compact: true)
        .disabled(isCurrentSelected || !UIApplication.shared.supportsAlternateIcons)
        .accessibilityIdentifier("appearance.applyIcon")
        .animation(
            .timingCurve(0.23, 1, 0.32, 1, duration: 0.2),
            value: isCurrentSelected
        )
        .accessibilityLabel(
            isCurrentSelected ? L10n.string("当前图标") : L10n.format("使用 %@ 图标", selectedOption.displayName)
        )
    }

    private func applySelected() {
        let option = selectedOption
        guard UIApplication.shared.supportsAlternateIcons,
              !selection.isApplying, option.iconName != selection.currentName
        else { return }
        errorText = nil
        Haptics.impact(.soft)
        Task { @MainActor in
            do {
                try await selection.apply(option.iconName)
            } catch {
                Haptics.error()
                errorText = L10n.string("更换失败，请稍后再试。")
            }
        }
    }
}

/// 滚动数字（源码 Counter 的 DIGIT_SPRING 原值：
/// duration 350ms、dampingRatio 0.9 → bounce 0.1；
/// 位高 DIGIT_HEIGHT 34）
/// 修复（2026-12-05 真机报障）：旧写法先 offset 再
/// 以默认 center 对齐套 frame(height: 34)——340 高的
/// 数字列被居中进 34 高的窗，可见窗恒落在当前数字
/// 之外约 4.5 位处，露出上下两个半截数字的残影。
/// 正掉：frame 先以 .top 对齐把数字列顶锚定在窗顶
/// （布局高 34、内容向下溢出），再 offset 上移、
/// 最后 clipped 裁窗，与源码「固定高窗＋内列平移」
/// 的结构逐项同构。
private struct RollingDigit: View {
    let digit: Int

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0...9, id: \.self) { value in
                Text("\(value)")
                    .font(DesignTokens.titleText.weight(.medium))
                    .monospacedDigit()
                    .frame(height: 34)
            }
        }
        .frame(height: 34, alignment: .top)
        .offset(y: -CGFloat(digit) * 34)
        .clipped()
        .animation(.spring(duration: 0.35, bounce: 0.1), value: digit)
    }
}
