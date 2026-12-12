import OneDayCore
import SwiftUI

/// 网格↔列表丝滑重排（Grid-to-List Layout Morph）
/// 参考实现：stringers.io E04《Deep Obsidian Gallery》（901 行，SwiftUI only，真机实录 540×540 / 5.39s 逐帧核对：
/// t=0.2s 为 2×2 网格，t=2.7s 为索引列表，封面/标题/副题/编号四件逐件飞位）。
/// 机制照搬参考，配色走项目 Palette（抄形不抄色）；程序化封面美术（陶罐/潮汐/山脊/金片）是参考演示内容，不搬——
/// 演示封面改用项目令牌渐变＋SF Symbol。
/// 资源库按可见文件错峰，在懒加载的双列行内复用相同的四个浮动元素。

// MARK: - Motion（参考 Motion 枚举逐值保留）

public enum GridListMorphMotion {
    /// 飞行弹簧：跨布局飞位
    public static let flight = Animation.spring(response: 0.62, dampingFraction: 0.74)
    /// 控制弹簧：模式切换、点按选中
    public static let control = Animation.spring(response: 0.40, dampingFraction: 0.80)
    /// 按压弹簧：手指按下
    public static let press = Animation.spring(response: 0.26, dampingFraction: 0.70)
    /// 逐件错峰：55ms
    public static let stagger: UInt64 = 55_000_000
    /// 半周期 2.6s（整循环 5.2s，仅自动轮播用）
    public static let halfCycle: TimeInterval = 2.6
    /// 用户触摸后暂停自动轮播 4.0s
    public static let userPause: TimeInterval = 4.0
    /// 滑动切模式阈值 36pt
    public static let swipeThreshold: CGFloat = 36
    /// 模式切换滑动阈值 8pt
    public static let switchSwipeThreshold: CGFloat = 8
}

// MARK: - Slot identity（参考 Slot 结构照搬）

public struct GridListMorphSlot<ItemID: Hashable>: Hashable {
    public enum Part: Int { case cover, title, detail, tag }
    public let part: Part
    public let item: ItemID
    public let list: Bool

    public init(part: Part, item: ItemID, list: Bool) {
        self.part = part
        self.item = item
        self.list = list
    }
}

// MARK: - ArcFlight（参考逐字保留：sin(πp) 峰值的侧摆/抬升/倾斜/胀大）

/// 把直线 MGE 路径弯成弧：侧摆、抬升、倾斜、胀大都在飞行中段达峰、两端归零。
@MainActor public struct GridListMorphArcFlight: ViewModifier {
    public var progress: CGFloat
    public let side: CGFloat
    public let lift: CGFloat
    public let tilt: Double
    public let swell: CGFloat

    public init(progress: CGFloat, side: CGFloat, lift: CGFloat, tilt: Double, swell: CGFloat) {
        self.progress = progress
        self.side = side
        self.lift = lift
        self.tilt = tilt
        self.swell = swell
    }

    public var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    public func body(content: Content) -> some View {
        let s: CGFloat = sin(.pi * progress)
        return content
            .scaleEffect(1 + swell * s)
            .rotationEffect(.degrees(tilt * Double(s)))
            .offset(x: side * s, y: lift * s)
    }
}

// Animatable 遵从须与 ViewModifier 同隔离（@MainActor），否则
// [#ConformanceIsolation]；witness animatableData 在类型本体，行为不变。
extension GridListMorphArcFlight: @MainActor Animatable {}

// MARK: - TypeMorph（参考逐字保留：字号/字距插值＋中段呼吸淡化模糊）

/// 字号与字距连续插值，中段一次呼吸（淡化＋模糊），字形重排不跳变。
@MainActor public struct GridListMorphTypeMorph: ViewModifier {
    public var progress: CGFloat
    public let from: CGFloat
    public let to: CGFloat
    public let weight: Font.Weight
    public let trackFrom: CGFloat
    public let trackTo: CGFloat

    public init(progress: CGFloat, from: CGFloat, to: CGFloat, weight: Font.Weight, trackFrom: CGFloat, trackTo: CGFloat) {
        self.progress = progress
        self.from = from
        self.to = to
        self.weight = weight
        self.trackFrom = trackFrom
        self.trackTo = trackTo
    }

    public var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    public func body(content: Content) -> some View {
        let size: CGFloat = from + (to - from) * progress
        let track: CGFloat = trackFrom + (trackTo - trackFrom) * progress
        let breath: CGFloat = abs(sin(.pi * progress))
        return content
            .font(.system(size: max(size, 6), weight: weight))
            .tracking(track)
            .opacity(Double(1 - 0.42 * breath))
            .blur(radius: 1.6 * breath)
    }
}

// Animatable 遵从须与 ViewModifier 同隔离（@MainActor），否则
// [#ConformanceIsolation]；witness animatableData 在类型本体，行为不变。
extension GridListMorphTypeMorph: @MainActor Animatable {}

// MARK: - Mode switch（参考 ModeSwitch 几何逐值保留：段 38×28，拇指滑动，左右滑 ±8 切模式）

/// 磨砂胶囊双段开关：左网格／右列表。配色走 Palette（参考为深底白字，本项目跟随深浅）。
public struct GridListModeSwitch: View {
    @Binding public var isList: Bool
    public var onSelect: ((Bool) -> Void)?

    private let segW: CGFloat = 38
    private let segH: CGFloat = 28

    public init(isList: Binding<Bool>, onSelect: ((Bool) -> Void)? = nil) {
        self._isList = isList
        self.onSelect = onSelect
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            thumb
            HStack(spacing: 0) {
                segment(list: false)
                segment(list: true)
            }
        }
        .padding(3)
        .background(track)
        .contentShape(Capsule())
        .simultaneousGesture(swipe)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("网格与列表切换"))
    }

    private var thumb: some View {
        Capsule(style: .continuous)
            .fill(DesignTokens.pageBackground)
            .overlay(Capsule(style: .continuous).strokeBorder(DesignTokens.separator, lineWidth: 0.5))
            .shadow(color: DesignTokens.shadowBase.opacity(0.25), radius: 4, x: 0, y: 2)
            .frame(width: segW, height: segH)
            .offset(x: isList ? segW : 0)
    }

    private var track: some View {
        Capsule(style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(Capsule(style: .continuous).fill(DesignTokens.separator.opacity(0.5)))
            .overlay(Capsule(style: .continuous).strokeBorder(DesignTokens.separator, lineWidth: 0.5))
            .shadow(color: DesignTokens.shadowBase.opacity(0.25), radius: 12, x: 0, y: 6)
    }

    private func segment(list: Bool) -> some View {
        let active: Bool = (list == isList)
        return Group {
            if list {
                GridListMorphListGlyph()
            } else {
                GridListMorphGridGlyph()
            }
        }
        .foregroundStyle(active ? DesignTokens.primaryText : DesignTokens.tertiaryText)
        .scaleEffect(active ? 1 : 0.9)
        .frame(width: segW, height: segH)
        .contentShape(Rectangle())
        .accessibilityLabel(L10n.string(list ? "列表视图" : "网格视图"))
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        .onTapGesture {
            if list != isList {
                onSelect?(list)
            }
        }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .onEnded { value in
                if value.translation.width > GridListMorphMotion.switchSwipeThreshold {
                    onSelect?(true)
                } else if value.translation.width < -GridListMorphMotion.switchSwipeThreshold {
                    onSelect?(false)
                }
            }
    }
}

public struct GridListMorphGridGlyph: View {
    public init() {}
    public var body: some View {
        VStack(spacing: 2.4) {
            HStack(spacing: 2.4) { dot; dot }
            HStack(spacing: 2.4) { dot; dot }
        }
    }

    private var dot: some View {
        RoundedRectangle(cornerRadius: 1.7, style: .continuous)
            .frame(width: 5.6, height: 5.6)
    }
}

public struct GridListMorphListGlyph: View {
    public init() {}
    public var body: some View {
        VStack(spacing: 2.6) {
            row; row; row
        }
    }

    private var row: some View {
        HStack(spacing: 2.2) {
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .frame(width: 2.8, height: 2.8)
            Capsule()
                .frame(width: 9, height: 2.8)
        }
    }
}

// MARK: - Generic morph stage（参考 GalleryMorphScreen 编舞照搬：双骨架＋浮动件＋逐件错峰＋滑动切＋点按选＋自动轮播）

/// 通用网格↔列表重排舞台：调用方只给四件内容（封面/标题/副题/编号），飞位、错峰、滑动、点按全由组件管。
/// 适用件数：参考原案 4 件；生产面建议 ≤40 件（双骨架＋浮动件常驻，件数再大改走同弹簧入场过渡，见 GridListMorphEntrance）。
public struct GridListMorphView<Item, Cover, Title, Detail, Tag>: View
where Item: Identifiable, Item.ID: Hashable, Cover: View, Title: View, Detail: View, Tag: View {
    public typealias CoverBuilder = (Item, Bool) -> Cover
    public typealias TitleBuilder = (Item, Bool) -> Title
    public typealias DetailBuilder = (Item, Bool) -> Detail
    public typealias TagBuilder = (Item, Bool) -> Tag

    private let items: [Item]
    @Binding private var isList: Bool
    private let showsHeader: Bool
    private let showsModeSwitch: Bool
    private let allowsSwipeToMorph: Bool
    private let autoLoop: Bool
    private let title: String
    private let gridOverline: String
    private let listOverline: String
    private let onSelect: (Item) -> Void
    private let cover: CoverBuilder
    private let titleView: TitleBuilder
    private let detail: DetailBuilder
    private let tag: TagBuilder

    @Namespace private var ns
    @State private var flags: [Item.ID: Bool] = [:]
    @State private var pressed: Item.ID?
    @State private var selected: Item.ID?
    @State private var nextFire = Date().addingTimeInterval(GridListMorphMotion.halfCycle)
    @State private var morphTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        items: [Item],
        isList: Binding<Bool>,
        title: String,
        gridOverline: String,
        listOverline: String,
        showsHeader: Bool = true,
        showsModeSwitch: Bool = true,
        allowsSwipeToMorph: Bool = true,
        autoLoop: Bool = false,
        onSelect: @escaping (Item) -> Void,
        @ViewBuilder cover: @escaping CoverBuilder,
        @ViewBuilder titleView: @escaping TitleBuilder,
        @ViewBuilder detail: @escaping DetailBuilder,
        @ViewBuilder tag: @escaping TagBuilder
    ) {
        self.items = items
        self._isList = isList
        self.title = title
        self.gridOverline = gridOverline
        self.listOverline = listOverline
        self.showsHeader = showsHeader
        self.showsModeSwitch = showsModeSwitch
        self.allowsSwipeToMorph = allowsSwipeToMorph
        self.autoLoop = autoLoop
        self.onSelect = onSelect
        self.cover = cover
        self.titleView = titleView
        self.detail = detail
        self.tag = tag
    }

    public var body: some View {
        GeometryReader { geo in
            let cellWidth = (geo.size.width - 12) / 2
            let cellHeight = cellWidth / 1.5 + 41
            let gridRows = max(1, (items.count + 1) / 2)
            let gridHeight = CGFloat(gridRows) * cellHeight + CGFloat(gridRows - 1) * 12
            let listHeight = CGFloat(max(items.count, 1)) * 64
            let stageHeight = isList ? listHeight : gridHeight
            let headerHeight: CGFloat = showsHeader ? 54 : 0
            VStack(spacing: 14) {
                if showsHeader {
                    header
                }
                ScrollView(.vertical, showsIndicators: false) {
                    ZStack {
                        gridSkeleton
                            .allowsHitTesting(!isList)
                        listSkeleton
                            .allowsHitTesting(isList)
                        floatingItems
                            .allowsHitTesting(false)
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                    .clipped()
                    .frame(height: stageHeight)
                    .animation(GridListMorphMotion.flight, value: isList)
                }
                .scrollDisabled(stageHeight + headerHeight <= geo.size.height)
            }
        }
        .task {
            if autoLoop { await autoLoopTick() }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                overline
                Text(title)
                    .font(DesignTokens.cardTitle.weight(.semibold))
                    .foregroundStyle(DesignTokens.primaryText)
            }
            Spacer(minLength: 0)
            if showsModeSwitch {
                GridListModeSwitch(isList: $isList) { target in
                    userTouched()
                    setMode(target)
                }
            }
        }
        .frame(height: 40)
    }

    private var overline: some View {
        ZStack(alignment: .leading) {
            overlineText(gridOverline)
                .opacity(isList ? 0 : 1)
                .offset(y: isList ? -4 : 0)
            overlineText(listOverline)
                .opacity(isList ? 1 : 0)
                .offset(y: isList ? 0 : 4)
        }
    }

    private func overlineText(_ s: String) -> some View {
        Text(s)
            .font(DesignTokens.captionSmall.weight(.semibold))
            .tracking(1.5)
            .foregroundStyle(DesignTokens.tertiaryText)
    }

    private var floatingItems: some View {
        ZStack {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                GridListMorphFloatingItem(
                    item: item,
                    index: index,
                    isList: flags[item.id] ?? false,
                    isPressed: pressed == item.id,
                    isSelected: selected == item.id,
                    ns: ns,
                    cover: cover,
                    titleView: titleView,
                    detail: detail,
                    tag: tag
                )
                .zIndex(pressed == item.id ? 2 : 1)
            }
        }
    }

    private var gridSkeleton: some View {
        VStack(spacing: 12) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { rowStart in
                HStack(spacing: 12) {
                    gridCell(rowStart)
                    if rowStart + 1 < items.count {
                        gridCell(rowStart + 1)
                    } else {
                        Color.clear
                    }
                }
            }
        }
    }

    private func gridCell(_ index: Int) -> some View {
        let item = items[index]
        return VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(1.5, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .matchedGeometryEffect(
                    id: GridListMorphSlot(part: .cover, item: item.id, list: false),
                    in: ns
                )
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Color.clear
                        .frame(height: 17)
                        .matchedGeometryEffect(
                            id: GridListMorphSlot(part: .title, item: item.id, list: false),
                            in: ns
                        )
                    Color.clear
                        .frame(height: 14)
                        .matchedGeometryEffect(
                            id: GridListMorphSlot(part: .detail, item: item.id, list: false),
                            in: ns
                        )
                }
                Color.clear
                    .frame(width: 38, height: 17)
                    .matchedGeometryEffect(
                        id: GridListMorphSlot(part: .tag, item: item.id, list: false),
                        in: ns
                    )
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .onTapGesture { itemTap(index) }
        .simultaneousGesture(itemGesture(index))
    }

    private var listSkeleton: some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                listRow(index, item: item)
            }
        }
    }

    private func listRow(_ index: Int, item: Item) -> some View {
        HStack(spacing: 13) {
            Color.clear
                .frame(width: 50, height: 50)
                .matchedGeometryEffect(
                    id: GridListMorphSlot(part: .cover, item: item.id, list: true),
                    in: ns
                )
            VStack(alignment: .leading, spacing: 3) {
                Color.clear
                    .frame(height: 20)
                    .matchedGeometryEffect(
                        id: GridListMorphSlot(part: .title, item: item.id, list: true),
                        in: ns
                    )
                Color.clear
                    .frame(height: 15)
                    .matchedGeometryEffect(
                        id: GridListMorphSlot(part: .detail, item: item.id, list: true),
                        in: ns
                    )
            }
            Color.clear
                .frame(width: 46, height: 16)
                .matchedGeometryEffect(
                    id: GridListMorphSlot(part: .tag, item: item.id, list: true),
                    in: ns
                )
            GridListMorphChevron()
                .stroke(DesignTokens.tertiaryText, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                .frame(width: 5, height: 10)
                .opacity((flags[item.id] ?? false) ? 1 : 0)
                .offset(x: (flags[item.id] ?? false) ? 0 : -6)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64)
        .overlay(alignment: .bottom) { rowDivider(index) }
        .contentShape(Rectangle())
        .onTapGesture { itemTap(index) }
        .simultaneousGesture(itemGesture(index))
    }

    private func rowDivider(_ index: Int) -> some View {
        Rectangle()
            .fill(DesignTokens.separator)
            .frame(height: 0.5)
            .padding(.leading, 65)
            .opacity((index < items.count - 1 && isList) ? 1 : 0)
    }

    // MARK: Gestures（参考逐值保留：点按选中、滑动 36pt 切模式；
    // 生产面舞台内带滚动：点按走 onTapGesture、滑动走 simultaneousGesture，不抢竖向滚动）

    private func itemGesture(_ index: Int) -> some Gesture {
        DragGesture(minimumDistance: 24)
            .onChanged { value in
                userTouched()
                let id = items[index].id
                if pressed != id, abs(value.translation.width) < 24, abs(value.translation.height) < 24 {
                    withAnimation(GridListMorphMotion.press) { pressed = id }
                }
            }
            .onEnded { value in
                userTouched()
                withAnimation(GridListMorphMotion.press) { pressed = nil }
                let dx: CGFloat = abs(value.translation.width)
                let dy: CGFloat = abs(value.translation.height)
                if allowsSwipeToMorph && (dx > GridListMorphMotion.swipeThreshold || dy > GridListMorphMotion.swipeThreshold) {
                    setMode(!isList)
                }
            }
    }

    private func itemTap(_ index: Int) {
        userTouched()
        let item = items[index]
        withAnimation(GridListMorphMotion.control) {
            selected = (selected == item.id) ? nil : item.id
        }
        onSelect(item)
    }

    // MARK: Choreography（参考编舞照搬：控制弹簧切模式＋55ms 逐件错峰飞行）

    private func userTouched() {
        nextFire = Date().addingTimeInterval(GridListMorphMotion.userPause)
    }

    private func setMode(_ list: Bool) {
        guard list != isList else { return }
        if reduceMotion {
            isList = list
            for item in items { flags[item.id] = list }
            return
        }
        withAnimation(GridListMorphMotion.flight) { isList = list }
        morphTask?.cancel()
        let order: [Int] = list ? Array(items.indices) : Array(items.indices.reversed())
        morphTask = Task { @MainActor in
            for i in order {
                if Task.isCancelled { return }
                withAnimation(GridListMorphMotion.flight) { flags[items[i].id] = list }
                try? await Task.sleep(nanoseconds: GridListMorphMotion.stagger)
            }
        }
    }

    @MainActor
    private func autoLoopTick() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 80_000_000)
            if Date() >= nextFire {
                nextFire = Date().addingTimeInterval(GridListMorphMotion.halfCycle)
                setMode(!isList)
            }
        }
    }
}

// MARK: - Floating item（参考 FloatingItem 照搬：四件各飞各的弧）

public struct GridListMorphFloatingItem<Item, Cover, Title, Detail, Tag>: View
where Item: Identifiable, Item.ID: Hashable, Cover: View, Title: View, Detail: View, Tag: View {
    let item: Item
    let index: Int
    let isList: Bool
    let isPressed: Bool
    let isSelected: Bool
    let ns: Namespace.ID
    let cover: (Item, Bool) -> Cover
    let titleView: (Item, Bool) -> Title
    let detail: (Item, Bool) -> Detail
    let tag: (Item, Bool) -> Tag

    let typeScale: CGFloat
    let titleLines: Int

    public init(
        item: Item, index: Int, isList: Bool, isPressed: Bool, isSelected: Bool,
        ns: Namespace.ID, typeScale: CGFloat = 1, titleLines: Int = 1,
        @ViewBuilder cover: @escaping (Item, Bool) -> Cover,
        @ViewBuilder titleView: @escaping (Item, Bool) -> Title,
        @ViewBuilder detail: @escaping (Item, Bool) -> Detail,
        @ViewBuilder tag: @escaping (Item, Bool) -> Tag
    ) {
        self.item = item
        self.index = index
        self.isList = isList
        self.isPressed = isPressed
        self.isSelected = isSelected
        self.ns = ns
        self.typeScale = typeScale
        self.titleLines = titleLines
        self.cover = cover
        self.titleView = titleView
        self.detail = detail
        self.tag = tag
    }

    private var p: CGFloat { isList ? 1 : 0 }
    private var dir: CGFloat { index % 2 == 0 ? 1 : -1 }

    public var body: some View {
        ZStack {
            coverPart
            titlePart
            detailPart
            tagPart
        }
    }

    private func slot(_ part: GridListMorphSlot<Item.ID>.Part) -> GridListMorphSlot<Item.ID> {
        GridListMorphSlot(part: part, item: item.id, list: isList)
    }

    private var coverPart: some View {
        let shape = RoundedRectangle(cornerRadius: isList ? 13 : 17, style: .continuous)
        return cover(item, isList)
            .clipShape(shape)
            .overlay(shape.strokeBorder(DesignTokens.separator, lineWidth: 0.5))
            .overlay(shape.strokeBorder(DesignTokens.accent.opacity(isSelected ? 0.95 : 0), lineWidth: 1.5))
            .shadow(color: DesignTokens.shadowBase.opacity(0.42), radius: isPressed ? 4 : 9, x: 0, y: isPressed ? 2 : 6)
            .scaleEffect(isPressed ? 0.94 : 1)
            .modifier(GridListMorphArcFlight(progress: p, side: dir * 15, lift: -7, tilt: dir * 3.2, swell: 0.05))
            .matchedGeometryEffect(id: slot(.cover), in: ns, isSource: false)
    }

    private var titlePart: some View {
        titleView(item, isList)
            .lineLimit(titleLines)
            .minimumScaleFactor(0.8)
            .foregroundStyle(DesignTokens.primaryText)
            .modifier(GridListMorphTypeMorph(progress: p, from: 13.5 * typeScale, to: 16 * typeScale, weight: .semibold, trackFrom: 0, trackTo: -0.2))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .opacity(isPressed ? 0.7 : 1)
            .modifier(GridListMorphArcFlight(progress: p, side: dir * 15, lift: -7, tilt: 0, swell: 0))
            .matchedGeometryEffect(id: slot(.title), in: ns, isSource: false)
    }

    private var detailPart: some View {
        detail(item, isList)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(DesignTokens.secondaryText)
            .modifier(GridListMorphTypeMorph(progress: p, from: 11 * typeScale, to: 12.5 * typeScale, weight: .regular, trackFrom: 0.1, trackTo: 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .opacity(isPressed ? 0.7 : 1)
            .modifier(GridListMorphArcFlight(progress: p, side: dir * 19, lift: -5, tilt: 0, swell: 0))
            .matchedGeometryEffect(id: slot(.detail), in: ns, isSource: false)
    }

    private var tagPart: some View {
        tag(item, isList)
            .lineLimit(1)
            .foregroundStyle(isSelected ? DesignTokens.accent : DesignTokens.tertiaryText)
            .modifier(GridListMorphTypeMorph(progress: p, from: 10.5 * typeScale, to: 11.5 * typeScale, weight: .medium, trackFrom: 0.3, trackTo: 0.5))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .modifier(GridListMorphArcFlight(progress: p, side: dir * 23, lift: -4, tilt: 0, swell: 0))
            .matchedGeometryEffect(id: slot(.tag), in: ns, isSource: false)
    }
}

private struct GridListMorphChevron: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        return path
    }
}

// MARK: - Production-list entrance（大列表不用全量 MGE 飞位时：同飞行弹簧＋同 55ms 错峰，前 8 件）

/// 资源库 1500 行这类懒加载大列表：切换布局时行/卡以飞行弹簧＋55ms 错峰入场（前 8 件），不用双骨架 MGE。
public struct GridListMorphEntrance: ViewModifier {
    public let index: Int
    public let isList: Bool

    public init(index: Int, isList: Bool) {
        self.index = index
        self.isList = isList
    }

    public func body(content: Content) -> some View {
        content
            .transition(.scale(0.96).combined(with: .opacity))
            .animation(
                GridListMorphMotion.flight.delay(Double(min(index, 8)) * 0.055),
                value: isList
            )
    }
}

public extension View {
    func gridListMorphEntrance(index: Int, isList: Bool) -> some View {
        modifier(GridListMorphEntrance(index: index, isList: isList))
    }
}
