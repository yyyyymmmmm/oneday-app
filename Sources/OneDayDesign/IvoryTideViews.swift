import OneDayCore
import SwiftUI

/// 按压反馈使用透明度变化。
public struct IvoryPressButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? DesignTokens.pressedOpacity : 1)
    }
}

// MARK: - 浏览面页头／过滤词

/// 浏览面页头：32pt 衬线标题＋可选 SF meta 行。
public struct IvoryPageHeader: View {
    public let title: String
    public let meta: String?

    public init(title: String, meta: String? = nil) {
        self.title = title
        self.meta = meta
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(DesignTokens.largeTitleBase)
                .foregroundStyle(DesignTokens.primaryText)
            if let meta {
                Text(meta)
                    .font(DesignTokens.listRowDetail)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DesignTokens.pageMargin)
    }
}

/// 过滤行：素词横排 22pt 间距；选中＝semibold 墨色＋1.5pt 墨下划线，
/// 未选＝regular 次级灰。无药丸、无分段控件。
public struct IvoryFilterRow<Selection: Hashable>: View {
    public let options: [(title: String, value: Selection)]
    @Binding public var selection: Selection

    public init(
        options: [(title: String, value: Selection)],
        selection: Binding<Selection>
    ) {
        self.options = options
        self._selection = selection
    }

    public var body: some View {
        HStack(spacing: 22) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let active = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(DesignTokens.listRowDetail)
                        .fontWeight(active ? .semibold : .regular)
                        .foregroundStyle(
                            active ? DesignTokens.primaryText : DesignTokens.secondaryText
                        )
                        .overlay(alignment: .bottom) {
                            if active {
                                DesignTokens.primaryText
                                    .frame(height: 1.5)
                                    .offset(y: 4)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DesignTokens.pageMargin)
    }
}
