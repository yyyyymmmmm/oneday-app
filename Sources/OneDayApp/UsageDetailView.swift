import Charts
import OneDayCore
import OneDayDesign
import SwiftUI

/// 每个登录作用域单独保留各周期最近一次成功读数，切页不会清掉已显示的图表。
@MainActor @Observable
final class UsageSnapshots {
    struct Period {
        let usage: UsageAnalytics
        let models: ModelAnalytics?
        let refreshed: Date?
    }
    var periods: [Int: Period] = [:]
}

/// 用量详情（照参照 App 用量页 server-usage-screen 构成：内容区 LargeTitle
/// （caption＝服务器名＋大标题「用量」）→ 机器 → 限额 → 周期切换 → 报告
/// （日期行 → 总量双卡 → 每日折线 → 活动 → Token 明细 → 按模型分布 → 口径脚注）；
/// 数据仍走 Hermes 现行 analytics / status 接口，拿不到的字段如实缺席）
struct UsageDetailView: View {
    @Environment(AppState.self) private var appState

    /// 周期预设照参照：7 / 30 / 90 / 365 天＋自定义，默认近 30 天；0 = 自定义
    @State private var days: Int = 30
    private var cache: UsageSnapshots { appState.sessionScope.usageSnapshots }
    @State private var startDate = Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date()
    @State private var endDate = Date()
    private var earliestDate: Date {
        Calendar.current.date(byAdding: .day, value: -363, to: Calendar.current.startOfDay(for: Date()))!
    }
    private var queryDays: Int {
        guard days == 0 else { return days }
        let calendar = Calendar.current
        let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: startDate), to: calendar.startOfDay(for: Date())).day ?? 0
        return min(365, max(2, age + 2))
    }
    private var usage: UsageAnalytics? {
        guard let raw = cache.periods[queryDays]?.usage else { return nil }
        return days == 0 ? raw.restricted(to: UsageAnalytics.dayKey(startDate)...UsageAnalytics.dayKey(endDate)) : raw
    }
    @State private var latestRequest: UUID?
    private enum Metric: String, CaseIterable { case tokens = "Token", cost = "估算费用" }
    @State private var metric: Metric = .tokens
    @State private var selectedDay: String?

    private var models: ModelAnalytics? { days == 0 ? nil : cache.periods[days]?.models }
    @State private var errorMessage: String?

    // MARK: 服务器状态（GET /api/status，免登录直读）

    @State private var serverStatus: ServerStatus?
    @State private var serverStatusFailed = false

    /// 行高口径（间距三修：以参照渲染实测倒推——系统字阶的行高比参照
    /// HeroUI 字阶紧，卡高差全在文本行盒里，用定高行盒补齐渲染总和；
    /// 随动态字号同比例缩放）
    @ScaledMetric(relativeTo: .body) private var machinePercentLineHeight: CGFloat = 28
    @ScaledMetric(relativeTo: .caption) private var machineLabelLineHeight: CGFloat = 21
    @ScaledMetric(relativeTo: .largeTitle) private var usageTotalFontSize: CGFloat = 34

    /// caption＝服务器名（参照 LargeTitle 的 caption；客户端没有服务器别名，
    /// 以当前连接的 host 为名）
    private var serverCaption: String? {
        guard let base = appState.config?.baseString,
              let host = URLComponents(string: base)?.host, !host.isEmpty else { return nil }
        return host
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                pickerBlock
                if days == 0 {
                    customDateBlock
                }

                if let errorMessage {
                    errorCard(errorMessage)
                }

                if let usage {
                    reportStack(usage)
                } else {
                    if errorMessage == nil {
                        loadingCard
                    }
                    planSection
                }
                serverStatusSection
                if let serverCaption { Text(verbatim: serverCaption).font(.footnote).foregroundStyle(DesignTokens.secondaryText) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OneDayMetrics.spacingM)
            .padding(.top, OneDayMetrics.spacingS)
            .padding(.bottom, 24)
        }
        .background(DesignTokens.pageBackground)
        .navigationTitle("用量")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load(force: true); await loadServerStatus() }
        .task(id: "\(days)-\(queryDays)") { await load() }
        .task(id: appState.config?.baseString ?? "") { await loadServerStatus() }
        .onChange(of: days) { selectedDay = nil }
        .onChange(of: endDate) { selectedDay = nil }
        .onChange(of: metric) { selectedDay = nil }
    }

    // MARK: - 页头与分段骨架（照参照 LargeTitle / SettingsSection）

    private func usageSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 周期切换（参照 UsageSegments：轨道高 38.3，系统分段实测 32 上下补 3）

    private var pickerBlock: some View {
        Picker(L10n.string("周期"), selection: $days) {
            Text("7 天").tag(7)
            Text("30 天").tag(30)
            Text("90 天").tag(90)
            Text("1 年").tag(365)
            Text("自定义").tag(0)
        }
        .pickerStyle(.segmented)
        .onChange(of: days) { _, _ in Haptics.selection() }
        .padding(.vertical, 4)
    }

    /// 自定义日期（参照 UsageRangePicker 的自定义段：无题卡内两行日期＋卡下脚注）
    private var customDateBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(spacing: 0) {
                DatePicker(L10n.string("开始日期"), selection: Binding(get: { startDate }, set: { date in
                    startDate = date
                    if endDate < date { endDate = date }
                    selectedDay = nil
                }), in: earliestDate...Date.now, displayedComponents: .date)
                .accessibilityIdentifier("usage.startDate")
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                Divider().padding(.leading, 16)
                DatePicker(L10n.string("结束日期"), selection: $endDate, in: startDate...max(startDate, Date.now), displayedComponents: .date)
                    .accessibilityIdentifier("usage.endDate")
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
            }
            .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            Text("按服务端每日记录汇总，起止日期均计入。")
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                .padding(.leading, 16)
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            InlineError(message)
            Button("重试") { Task { await load(force: true) } }
                .foregroundStyle(DesignTokens.accent)
            .contentShape(Rectangle())
            .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var loadingCard: some View {
        HStack(spacing: OneDayMetrics.spacingS) {
            ProgressView()
            Text("正在读取用量…")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 服务器状态（参照 MachineUsageSummary：36pt 环＋14pt 图标＋百分比＋名称）

    private var serverStatusSection: some View {
        usageSection(L10n.string("机器")) {
            Group {
                if appState.config == nil {
                    Text("还没连上服务器，连上后这里会显示服务器状态。")
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                } else if let status = serverStatus {
                    // 参照 MachineUsageSummary：段内只有一行——每项 flex-1 居中，
                    // 36pt 环＋右侧百分比/名称；无读数的项不出、不留空位
                    let memoryPercent = status.memory?.resolvedUsedPercent
                    let diskPercent = status.disk?.resolvedUsedPercent
                    if memoryPercent != nil || diskPercent != nil {
                        HStack(spacing: 8) {
                            if let memoryPercent, let memory = status.memory {
                                metricItem(
                                    percent: memoryPercent, label: L10n.string("内存"), icon: "memorychip",
                                    detail: sizeDetail(memory)
                                )
                            }
                            if let diskPercent, let disk = status.disk {
                                metricItem(
                                    percent: diskPercent, label: L10n.string("磁盘"), icon: "internaldrive",
                                    detail: sizeDetail(disk)
                                )
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 12)
                    } else {
                        Text("服务器没返回内存 / 磁盘读数。")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                    }
                } else if serverStatusFailed {
                    HStack {
                        Text("服务器状态没读出来")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                        Spacer()
                        Button("重试") { Task { await loadServerStatus() } }
                            .foregroundStyle(DesignTokens.accent)
                        .contentShape(Rectangle())
                        .frame(minWidth: OneDayMetrics.minTapTarget, minHeight: OneDayMetrics.minTapTarget)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
                } else {
                    HStack(spacing: OneDayMetrics.spacingS) {
                        ProgressView()
                        Text("正在读取服务器状态…")
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: OneDayMetrics.settingsRowHeight)
                }
            }
        }
    }

    /// 环色口径照 OpenBot 合同包原文 machineMetricTone
    /// （packages/contracts/src/ipc-machine-resources.ts:36-62）：
    /// 默认警戒线 level 磁盘/内存各 90；percent < level 常态，
    /// percent >= max(95, level + 10) 危险（level=90 代入即 ≥100），其余警告
    private func metricTone(_ percent: Double) -> (ring: Color, text: Color) {
        let level = 90.0
        if percent >= max(95, level + 10) { return (DesignTokens.danger, DesignTokens.danger) }
        if percent >= level { return (DesignTokens.warning, DesignTokens.warningText) }
        return (DesignTokens.secondaryText, DesignTokens.primaryText)
    }

    private func metricItem(percent: Double, label: String, icon: String, detail: String?) -> some View {
        let tone = metricTone(percent)
        let percentText = String(format: "%.0f%%", percent)
        return HStack(spacing: 8) {
            ZStack {
                Circle()
                    .stroke(DesignTokens.primaryText.opacity(0.15), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: CGFloat(min(max(percent, 0), 100)) / 100)
                    .stroke(tone.ring, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: icon)
                    .font(DesignTokens.listRowDetail)
                    .foregroundStyle(tone.ring)
            }
            .frame(width: 36, height: 36)
            // 文本列照参照渲染总和：百分比行盒 28＋名称行盒 21＝49
            // （卡高＝12＋49＋12＝73，参照实测 72.7）
            VStack(alignment: .leading, spacing: 0) {
                Text(percentText)
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(tone.text)
                    .lineLimit(1)
                    .frame(height: machinePercentLineHeight)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(DesignTokens.secondaryText)
                    .lineLimit(1)
                    .frame(height: machineLabelLineHeight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([label, percentText, detail].compactMap { $0 }.joined(separator: "，"))
    }

    /// 已用/总量尺寸行（磁盘走 total_mb/free_mb、内存走 system_total/available）
    private func sizeDetail(_ info: ServerStatus.PressureInfo) -> String? {
        let totalMB = info.totalMB ?? info.systemTotalMB
        let freeMB = info.freeMB ?? info.systemAvailableMB
        guard let totalMB, let freeMB, totalMB > 0 else { return nil }
        let used = max(0, totalMB - freeMB)
        let format = { (mb: Double) in
            ByteCountFormatter.string(fromByteCount: Int64(mb * 1_048_576), countStyle: .file)
        }
        return L10n.format("已用 %@ / 共 %@", format(used), format(totalMB))
    }

    private func loadServerStatus() async {
        guard let config = appState.config else { return }
        do {
            serverStatus = try await appState.client.status(config: config)
            serverStatusFailed = false
        } catch {
            serverStatusFailed = true
        }
    }

    // MARK: - 限额（参照 PlanLimitsSummary 段；卡形态由预算组件的 rendersAsCard 出）

    private var planSection: some View {
        usageSection(L10n.string("限额")) {
            MonthlyTokenBudgetSection(
                server: appState.config?.baseString,
                scope: TokenBudgetPolicy.scope(appState),
                rendersAsCard: true
            )
        }
    }

    // MARK: - 报告（参照 AgentUsageReport：根栈 gap-5＝20）

    private func reportStack(_ usage: UsageAnalytics) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(rangeCaption)
                .font(.caption)
                .foregroundStyle(DesignTokens.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
            totalsRow(usage)
            dailySection(usage)
            planSection
            activitySection(usage)
            breakdownSection(usage)
            if let models, !models.models.isEmpty {
                modelsSection(models)
            }
            notesBlock
        }
    }

    /// 日期行照参照：居中、带年份＋时区（如「2026年11月6日 – 2026年12月5日 · Asia/Shanghai」）
    private var rangeCaption: String {
        let end = days == 0 ? endDate : Date()
        let start = days == 0 ? startDate
            : Calendar.current.date(byAdding: .day, value: -(days - 1), to: end) ?? end
        let day = { (date: Date) in
            date.formatted(.dateTime.year().month().day().locale(AppLocale.uiLocale))
        }
        return day(start) + " – " + day(end) + " · " + TimeZone.current.identifier
    }

    /// 费用格式照参照 money()：US$ 前缀、固定 4 位小数、不分组（US$3.0731 / US$0.0000）
    private func money(_ value: Double) -> String {
        "US$" + value.formatted(
            .number.precision(.fractionLength(4)).grouping(.never).locale(Locale(identifier: "en_US"))
        )
    }

    private func totalsRow(_ usage: UsageAnalytics) -> some View {
        let totals = usage.totals
        let tokensText = totals.totalInput == nil && totals.totalOutput == nil
            ? "—" : AdminFormat.count(totals.tokens)
        let costText = totals.totalEstimatedCost.map(money) ?? "—"
        return VStack(alignment: .leading, spacing: 8) {
            Text("不含缓存读取的 Token")
                .font(.subheadline)
                .foregroundStyle(DesignTokens.secondaryText)
            UsageDrumCounter(value: tokensText, fontSize: usageTotalFontSize)
            Divider()
            LabeledContent("估算费用", value: costText)
                .font(.subheadline.monospacedDigit())
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.settingsSurface, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - 每日（参照：指标分段＋折线图＋选中日汇总行，同卡）

    private func amount(_ day: UsageAnalytics.Day) -> Double? {
        if metric == .cost { return day.estimatedCost }
        return day.inputTokens == nil && day.outputTokens == nil ? nil : day.tokens
    }

    private func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        return metric == .cost ? money(value) : AdminFormat.count(value)
    }

    /// 纵轴刻度照参照 axisValue：Token 紧凑计数（最多 1 位小数）、
    /// 费用美元最多 2 位有效数字
    private static let axisCostFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.usesSignificantDigits = true
        formatter.minimumSignificantDigits = 1
        formatter.maximumSignificantDigits = 2
        return formatter
    }()

    private func axisFormatted(_ value: Double) -> String {
        if metric == .cost { return Self.axisCostFormatter.string(from: value as NSNumber) ?? "—" }
        return value.formatted(
            .number.notation(.compactName).precision(.significantDigits(1...2)).locale(AppLocale.uiLocale)
        )
    }

    /// 纵轴刻度照参照 usage-chart 的 scale()：粗步长取 1/2/2.5/5/10 档，
    /// 顶格 = 步长 × 3，共 4 档（0 / step / 2step / 3step）
    private func yAxisTicks(for series: [UsageAnalytics.Day]) -> [Double] {
        let maxValue = series.compactMap(amount).max() ?? 0
        guard maxValue > 0 else { return [0] }
        let rough = maxValue / 3
        let magnitude = pow(10, floor(log10(rough)))
        let step = [1.0, 2.0, 2.5, 5.0, 10.0].first { $0 * magnitude >= rough }.map { $0 * magnitude } ?? 10 * magnitude
        return [0, step, step * 2, step * 3]
    }

    private func daySummary(_ day: UsageAnalytics.Day) -> String {
        let tokens = day.inputTokens == nil && day.outputTokens == nil
            ? "—" : AdminFormat.count(day.tokens)
        let cost = day.estimatedCost.map(money) ?? "—"
        let sessions = day.sessions.map(AdminFormat.count) ?? "—"
        return L10n.format("%@：Token %@ · 估算费用 %@ · 会话 %@", AdminFormat.usageDay(day.day), tokens, cost, sessions)
    }

    private func dailySection(_ usage: UsageAnalytics) -> some View {
        let series = usage.daily.filter { amount($0) != nil }.sorted { $0.day < $1.day }
        let selected = series.first { $0.day == selectedDay }
        let labels = series.enumerated().compactMap { index, day in
            index.isMultiple(of: max(1, Int(ceil(Double(series.count) / 5)))) ? day.day : nil
        }
        return usageSection(L10n.string("每日用量")) {
            VStack(alignment: .leading, spacing: 16) {
                Picker(L10n.string("统计指标"), selection: $metric) {
                    Text("Token").tag(Metric.tokens)
                        .accessibilityIdentifier("usage.metric.tokens")
                    Text("估算费用").tag(Metric.cost)
                        .accessibilityIdentifier("usage.metric.cost")
                }
                .pickerStyle(.segmented)
                .onChange(of: metric) { _, _ in Haptics.selection() }
                .accessibilityLabel("统计指标")
                .padding(.vertical, 4)

                if series.isEmpty {
                    Text(metric == .cost ? L10n.string("当前周期暂无每日费用记录") : L10n.string("当前周期暂无每日记录"))
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText)
                } else {
                    // 折线照参照 usage-chart：单调平滑曲线＋面积填充、
                    // 右轴 4 档紧凑刻度、选中日竖线＋圆点
                    let ticks = yAxisTicks(for: series)
                    Chart(series) { day in
                        let value = amount(day) ?? 0
                        AreaMark(x: .value(L10n.string("日期"), day.day), y: .value(L10n.string(metric.rawValue), value))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(DesignTokens.accent.opacity(0.10))
                        LineMark(x: .value(L10n.string("日期"), day.day), y: .value(L10n.string(metric.rawValue), value))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(DesignTokens.accent)
                            .lineStyle(StrokeStyle(lineWidth: 2))
                            .accessibilityLabel(AdminFormat.usageDay(day.day))
                            .accessibilityValue(formatted(amount(day)))
                        if selectedDay == day.day {
                            RuleMark(x: .value(L10n.string("日期"), day.day))
                                .foregroundStyle(DesignTokens.secondaryText.opacity(0.35))
                                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            PointMark(x: .value(L10n.string("日期"), day.day), y: .value(L10n.string(metric.rawValue), value))
                                .foregroundStyle(DesignTokens.accent)
                                .symbolSize(36)
                        }
                    }
                    .chartYScale(domain: 0...max(1, ticks.last ?? 1))
                    .chartXAxis {
                        AxisMarks(values: labels) { tick in
                            AxisValueLabel {
                                if let value = tick.as(String.self) { Text(AdminFormat.usageDayShort(value)) }
                            }
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .trailing, values: ticks) { tick in
                            AxisGridLine().foregroundStyle(DesignTokens.separator)
                            AxisValueLabel {
                                if let value = tick.as(Double.self) { Text(axisFormatted(value)) }
                            }
                        }
                    }
                    .chartXSelection(value: $selectedDay)
                    .frame(height: 160)
                }

                // 汇总行照参照：选中日出合计，未选给提示行，无数据提示换周期
                Text(selected.map(daySummary) ?? (series.isEmpty ? L10n.string("换个周期试试。") : L10n.string("选择某一天即可查看其合计。")))
                    .font(.footnote)
                    .foregroundStyle(DesignTokens.secondaryText)
            }
            .padding(12)
        }
    }

    // MARK: - 行式分段（参照 SettingsRow：min-h-12＝48、px-4、行间 ml-4 发丝线）

    private func labeledRows(_ rows: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    Divider().padding(.leading, 16)
                }
                LabeledContent(row.0, value: row.1)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
            }
        }
        .monospacedDigit()
    }

    // MARK: - 活动（参照行式：会话/请求＋既有洞察均值并入同组）

    private func activitySection(_ usage: UsageAnalytics) -> some View {
        var rows: [(String, String)] = [
            (L10n.string("会话数"), usage.totals.totalSessions.map(AdminFormat.count) ?? "—"),
            (L10n.string("请求次数"), usage.totals.totalAPICalls.map(AdminFormat.count) ?? "—"),
        ]
        if let calls = usage.totals.totalAPICalls, let sessions = usage.totals.totalSessions, sessions > 0 {
            rows.append((L10n.string("每会话平均请求"), (Double(calls) / Double(sessions)).formatted(.number.precision(.fractionLength(1)))))
        }
        if let calls = usage.totals.totalAPICalls, calls > 0,
           usage.totals.totalInput != nil || usage.totals.totalOutput != nil {
            rows.append((L10n.string("每次请求平均 Token"), AdminFormat.count(usage.totals.tokens / Double(calls))))
        }
        if let peak = usage.daily.filter({ $0.inputTokens != nil || $0.outputTokens != nil }).max(by: { $0.tokens < $1.tokens }) {
            rows.append((L10n.string("用量最高的一天"), "\(AdminFormat.usageDay(peak.day)) · \(AdminFormat.count(peak.tokens))"))
        }
        return usageSection(L10n.string("活动")) {
            labeledRows(rows)
        }
    }

    // MARK: - Token 明细（Hermes analytics 只给输入/输出；缓存分项无数据源，缺席）

    private func breakdownSection(_ usage: UsageAnalytics) -> some View {
        usageSection(L10n.string("Token 明细")) {
            labeledRows([
                (L10n.string("输入 Token"), usage.totals.totalInput.map(AdminFormat.count) ?? "—"),
                (L10n.string("输出 Token"), usage.totals.totalOutput.map(AdminFormat.count) ?? "—"),
            ])
        }
    }

    // MARK: - 按模型分布（参照：名＋提供方·Token·费用副行＋4pt 占比条＋占比行）

    private func modelsSection(_ models: ModelAnalytics) -> some View {
        let dedupedModels = models.deduplicated.sorted { $0.tokens > $1.tokens }
        let total = max(dedupedModels.map(\.tokens).reduce(0, +), 1)
        return usageSection(L10n.string("按模型分布")) {
            VStack(spacing: 0) {
                ForEach(Array(dedupedModels.enumerated()), id: \.offset) { index, model in
                    if index > 0 {
                        Divider().padding(.leading, 16)
                    }
                    let ratio = min(max(model.tokens / total, 0), 1)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.model)
                            .font(.callout)
                            .foregroundStyle(DesignTokens.primaryText)
                            .lineLimit(1)
                        Text(modelSubline(model))
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                            .lineLimit(1)
                        shareBar(ratio)
                        Text("占比 \(ratio.formatted(.percent.precision(.fractionLength(1))))")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.secondaryText)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func modelSubline(_ model: ModelAnalytics.ModelUsage) -> String {
        var parts: [String] = []
        if let provider = model.provider, !provider.isEmpty { parts.append(provider) }
        parts.append("\(AdminFormat.count(model.tokens)) Token")
        if let cost = model.estimatedCost { parts.append(money(cost)) }
        return parts.joined(separator: " · ")
    }

    /// 占比条照参照 UsageBar：4pt 高、宽度变化 240ms 同款贝塞尔
    private func shareBar(_ ratio: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(DesignTokens.usageTrack)
                Capsule()
                    .fill(DesignTokens.accent)
                    .frame(width: geo.size.width * CGFloat(ratio))
                    .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.24), value: ratio)
            }
        }
        .frame(height: 4)
    }

    // MARK: - 口径脚注（参照页脚注组：gap-2、左右再缩进 4）

    private var notesBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Token 按输入＋输出计，缓存读不并入。")
            Text("月用量为插件估算口径（读会话聚合，辅助用量可能漏计），不是精确账；活动账为近似口径。估算费用按价格表折算，仅供参考。")
            if let refreshed = cache.periods[queryDays]?.refreshed {
                Text("数据更新于 \(refreshed.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        .font(.footnote)
        .foregroundStyle(DesignTokens.secondaryText)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func load(force: Bool = false) async {
        let requestedDays = queryDays
        let custom = days == 0
        let scope = cache
        let request = UUID()
        latestRequest = request
        errorMessage = nil
        if !force, (custom || scope.periods[requestedDays]?.models != nil), let stamp = scope.periods[requestedDays]?.refreshed,
           (0..<FreshnessGate.standardListTTL).contains(Date().timeIntervalSince(stamp)), Calendar.current.isDateInToday(stamp) { return }
        func current() -> Bool {
            !Task.isCancelled && latestRequest == request && scope === cache && queryDays == requestedDays && custom == (days == 0)
        }
        do {
            let usage = try await appState.performAdmin { client, config in
                try await client.usageAnalytics(config: config, days: requestedDays)
            }
            guard current() else { return }
            let previous = scope.periods[requestedDays]?.models
            scope.periods[requestedDays] = .init(usage: usage, models: previous, refreshed: nil)
            if custom {
                scope.periods[requestedDays] = .init(usage: usage, models: previous, refreshed: Date())
                return
            }
            let breakdown = try? await appState.performAdmin { client, config in
                try await client.modelAnalytics(config: config, days: requestedDays)
            }
            guard current() else { return }
            scope.periods[requestedDays] = .init(usage: usage, models: breakdown ?? previous,
                                                 refreshed: breakdown == nil ? nil : Date())
        } catch {
            guard current() else { return }
            errorMessage = (error as? HermesError)?.userMessage ?? L10n.string("用量没读出来，可能是网络或服务暂时没响应")
        }
    }
}
/// Large usage totals use the reference's per-digit 3D drum roll.
struct UsageDrumCounter: View {
    let value: String
    let fontSize: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var positions: [Int: Double]

    init(value: String, fontSize: CGFloat) {
        self.value = value
        self.fontSize = fontSize
        _positions = State(initialValue: Self.initialPositions(for: value, offset: -1))
    }

    private var cell: CGSize {
        CGSize(width: fontSize * 0.64, height: fontSize * 1.34)
    }

    private var slots: [Slot] {
        let characters = Array(value)
        return characters.enumerated().map { index, character in
            Slot(
                id: characters.count - index - 1,
                character: character,
                digit: character.wholeNumberValue,
                order: index
            )
        }
    }

    var body: some View {
        Group {
            if reduceMotion || dynamicTypeSize.isAccessibilitySize {
                Text(value)
                    .font(.system(size: fontSize, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            } else {
                HStack(spacing: 0) {
                    ForEach(slots) { slot in
                        if let digit = slot.digit {
                            let position = positions[slot.id] ?? Double(digit)
                            DrumDigit(value: position, fontSize: fontSize, cell: cell)
                                .animation(rollAnimation(order: slot.order), value: position)
                        } else {
                            Text(String(slot.character))
                                .font(.system(size: fontSize * 0.82, weight: .medium, design: .rounded))
                                .foregroundStyle(DesignTokens.primaryText)
                                .frame(height: cell.height)
                        }
                    }
                }
                .frame(height: cell.height)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(value)
            }
        }
        .onAppear {
            positions = Self.initialPositions(for: value)
        }
        .onChange(of: value) { _, newValue in
            positions = Self.advancedPositions(positions, to: newValue)
        }
    }

    private func rollAnimation(order: Int) -> Animation {
        .spring(response: 0.66, dampingFraction: 0.58).delay(Double(order) * 0.045)
    }

    private static func initialPositions(for value: String, offset: Double = 0) -> [Int: Double] {
        let characters = Array(value)
        return Dictionary(uniqueKeysWithValues: characters.enumerated().compactMap { index, character in
            guard let digit = character.wholeNumberValue else { return nil }
            return (characters.count - index - 1, Double(digit) + offset)
        })
    }

    private static func advancedPositions(_ positions: [Int: Double], to value: String) -> [Int: Double] {
        let characters = Array(value)
        var result = positions
        for (index, character) in characters.enumerated() {
            guard let digit = character.wholeNumberValue else { continue }
            let key = characters.count - index - 1
            let current = (result[key] ?? (positions.isEmpty ? Double(digit) - 1 : Double(digit))).rounded()
            let currentDigit = ((Int(current) % 10) + 10) % 10
            var step = (digit - currentDigit + 10) % 10
            if step > 5 { step -= 10 }
            result[key] = current + Double(step)
        }
        return result
    }
}

private struct Slot: Identifiable {
    let id: Int
    let character: Character
    let digit: Int?
    let order: Int
}

private struct DrumDigit: View, Animatable {
    nonisolated var value: Double
    let fontSize: CGFloat
    let cell: CGSize

    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    private static let faceStep = 80.0 * Double.pi / 180.0

    var body: some View {
        let base = Int(floor(value))
        ZStack {
            ForEach((base - 1)...(base + 2), id: \.self) { number in
                face(number)
            }
        }
        .frame(width: cell.width, height: cell.height)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.24),
                    .init(color: .black, location: 0.76),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    private func face(_ number: Int) -> some View {
        let delta = Double(number) - value
        let theta = delta * Self.faceStep
        let visible = abs(delta) < 1.12
        let front = max(cos(theta), 0)
        let digit = ((number % 10) + 10) % 10

        return Text("\(digit)")
            .font(.system(size: fontSize, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(DesignTokens.primaryText)
            .rotation3DEffect(.radians(-theta), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .scaleEffect(0.86 + 0.14 * front)
            .offset(y: CGFloat(sin(theta) * Double(cell.height) * 0.60))
            .opacity(visible ? pow(front, 1.6) : 0)
    }
}
