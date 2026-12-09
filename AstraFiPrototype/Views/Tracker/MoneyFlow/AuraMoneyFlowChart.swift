import SwiftUI
import Charts

// MARK: - Chart View
struct AuraMoneyFlowChart: View {
    let profile: AstraUserProfile
    @State private var selectedMonth: String? = nil

    // Palette
    private let incomeGreen  = Color(hex: "#30D158")
    private let expenseRed   = Color(hex: "#FF453A")
    private let incomeSoft   = Color(hex: "#30D158").opacity(0.75)
    private let expenseSoft  = Color(hex: "#FF6B6B").opacity(0.75)

    // MARK: Data model
    struct ChartEntry: Identifiable, Equatable {
        var id: String { "\(dateKey)-\(category)" }
        let dateKey: String
        let category: String
        let amount: Double      // positive = income, negative = expense
        let isIncome: Bool
    }

    var chartData: [ChartEntry] {
        var data: [ChartEntry] = []
        let snapshots = profile.monthlyCashflowSnapshots
        let keys = visibleMonthKeys(snapshots: snapshots)

        for key in keys {
            let snap = cashflowSnapshot(for: key, in: snapshots)

            if snap.incomeSources.isEmpty {
                data.append(.init(dateKey: key,
                                  category: "Income",
                                  amount: snap.totalIncome.safeFinite, isIncome: true))
            } else {
                for item in snap.incomeSources {
                    data.append(.init(dateKey: key,
                                      category: item.name,
                                      amount: item.amount.safeFinite, isIncome: true))
                }
            }
            
            if snap.expenseSources.isEmpty {
                data.append(.init(dateKey: key,
                                  category: "Expenses",
                                  amount: -snap.totalExpenses.safeFinite, isIncome: false))
            } else {
                for item in snap.expenseSources {
                    data.append(.init(dateKey: key,
                                      category: item.name,
                                      amount: -item.amount.safeFinite, isIncome: false))
                }
            }
        }
        return data.filter { $0.amount.isFinite }
    }

    // MARK: Helpers
    private func barColor(for entry: ChartEntry) -> Color {
        entry.isIncome ? incomeGreen : expenseRed
    }

    private var uniqueMonths: [String] {
        Array(Set(chartData.map(\.dateKey))).sorted()
    }

    private func totalIncome(_ month: String) -> Double {
        chartData.filter { $0.dateKey == month && $0.isIncome }.map { $0.amount.safeFinite }.reduce(0, +)
    }
    private func totalExpense(_ month: String) -> Double {
        abs(chartData.filter { $0.dateKey == month && !$0.isIncome }.map { $0.amount.safeFinite }.reduce(0, +))
    }
    private func netSaving(_ month: String) -> Double {
        totalIncome(month) - totalExpense(month)
    }

    private func visibleMonthKeys(snapshots: [String: CashflowEntry]) -> [String] {
        let current = Calendar.current.dateComponents([.year, .month], from: Date())
        guard let year = current.year, let month = current.month else { return snapshots.keys.sorted() }
        let currentKey = monthKey(year: year, month: month)

        var keys = snapshots.keys.filter(isValidMonthKey).sorted()
        if (profile.cashflowData?.total ?? 0) > 0, !keys.contains(currentKey) {
            keys.append(currentKey)
            keys.sort()
        }
        return keys
    }

    private func isValidMonthKey(_ key: String) -> Bool {
        let parts = key.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]), year > 0,
              let month = Int(parts[1]) else { return false }
        return (1...12).contains(month)
    }

    private func cashflowSnapshot(for key: String, in snapshots: [String: CashflowEntry]) -> CashflowEntry {
        if let exact = snapshots[key] {
            return exact
        }
        return profile.cashflowData ?? CashflowEntry()
    }

    private func monthLabel(for key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]), (1...12).contains(month) else { return key }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMMM yyyy"
        let date = Calendar.current.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
        return formatter.string(from: date)
    }

    private func monthAxisLabel(for key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]), (1...12).contains(month) else { return key }
        let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(shortMonths[month - 1]) '\(String(year).suffix(2))"
    }

    static func calculateGrowth(profile: AstraUserProfile) -> (pct: Double, up: Bool)? {
        let snapshots = profile.monthlyCashflowSnapshots
        let sorted = snapshots.keys.sorted()
        guard sorted.count >= 2 else {
            return (pct: 0, up: true)
        }
        let lastKey = sorted[sorted.count - 1]
        let prevKey = sorted[sorted.count - 2]
        let lastI = snapshots[lastKey]?.totalIncome ?? profile.basicDetails.monthlyIncome
        let prevI = snapshots[prevKey]?.totalIncome ?? profile.basicDetails.monthlyIncome
        guard prevI > 0 else { return (pct: 0, up: true) }
        let diff = lastI - prevI
        return (pct: ((abs(diff) / prevI) * 100).safeFinite, up: diff >= 0)
    }

    private func monthKey(year: Int, month: Int) -> String {
        String(format: "%d-%02d", year, month)
    }

    // Month-over-month income growth
    private var growthInfo: (pct: Double, up: Bool)? {
        let sorted = Array(Set(chartData.map { $0.dateKey })).sorted()
        guard sorted.count >= 2 else { return nil }
        let last = sorted[sorted.count - 1]
        let prev = sorted[sorted.count - 2]
        let lastI = chartData.filter { $0.dateKey == last && $0.isIncome }.map { $0.amount.safeFinite }.reduce(0, +)
        let prevI = chartData.filter { $0.dateKey == prev && $0.isIncome }.map { $0.amount.safeFinite }.reduce(0, +)
        guard prevI > 0 else { return nil }
        let diff = lastI - prevI
        return (pct: ((abs(diff) / prevI) * 100).safeFinite, up: diff >= 0)
    }

    private var chartYDomain: ClosedRange<Double> {
        let largestMagnitude = chartData
            .map { abs($0.amount.safeFinite) }
            .max() ?? 0
        let bound = max(largestMagnitude * 1.15, 1)
        return (-bound)...bound
    }

    // MARK: Body
    var body: some View {
        VStack(spacing: 0) {
            // ── Chart
            GeometryReader { geometry in
                let contentWidth = max(geometry.size.width, CGFloat(uniqueMonths.count) * 116)
                ScrollView(.horizontal, showsIndicators: uniqueMonths.count > 3) {
                    chartView
                        .frame(width: contentWidth, height: 220)
                }
            }
            .frame(height: 220)
            .padding(.horizontal, 12)
            .padding(.top, 16)

            // ── Bottom: tooltip or legend
            Group {
                if let sel = selectedMonth {
                    selectionTooltip(for: sel)
                } else {
                    legendStrip
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .animation(.easeInOut(duration: 0.2), value: selectedMonth)
            
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(AppTheme.auraIndigo)
                Text("Press on any Month Bar to see income and expense of that month")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var chartView: some View {
        Chart {
            ForEach(chartData) { entry in
                BarMark(
                    x: .value("Month", entry.dateKey),
                    y: .value("Amount", entry.amount)
                )
                .foregroundStyle(barColor(for: entry))
                .opacity(selectedMonth == nil || selectedMonth == entry.dateKey ? 1 : 0.35)
                .cornerRadius(4)
            }

            // Zero baseline
            RuleMark(y: .value("Zero", 0))
                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                .foregroundStyle(Color.black)

            // Selection highlight
            if let sel = selectedMonth {
                RuleMark(x: .value("Sel", sel))
                    .foregroundStyle(Color.secondary.opacity(0.12))
                    .lineStyle(StrokeStyle(lineWidth: 24))
                    .zIndex(-1)
            }
        }
        .chartYScale(domain: chartYDomain)
        .chartXSelection(value: $selectedMonth)
        .chartXAxis {
            AxisMarks { val in
                    AxisValueLabel {
                        if let key = val.as(String.self) {
                            Text(monthAxisLabel(for: key))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.secondary)
                        }
                    }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading,
                      values: .automatic(desiredCount: 4)) { val in
                AxisGridLine()
                    .foregroundStyle(Color.secondary.opacity(0.12))
                AxisValueLabel {
                    if let v = val.as(Double.self), v != 0 {
                        Text(v.toCurrency(compact: true))
                            .font(.system(size: 10))
                            .foregroundStyle(Color.secondary)
                    }
                }
            }
        }
        .chartPlotStyle { plot in
            plot.background(Color.clear)
        }
    }

    private var legendStrip: some View {
        HStack(spacing: 20) {
            legendDot(color: incomeGreen, label: "Income")
            legendDot(color: expenseRed,  label: "Expenses")
            Spacer()
        }
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(Color.secondary)
        }
    }

    private func selectionTooltip(for month: String) -> some View {
        let inc = totalIncome(month)
        let exp = totalExpense(month)
        let net = netSaving(month)

        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(monthLabel(for: month))
                    .font(.system(size: 13, weight: .bold))
                Text("Net saved: \(net >= 0 ? "+" : "")\(shortAmount(net))")
                    .font(.system(size: 11))
                    .foregroundStyle(net >= 0 ? incomeGreen : expenseRed)
            }
            Spacer()
            HStack(spacing: 16) {
                VStack(spacing: 2) {
                    Text(shortAmount(inc))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(incomeGreen)
                    Text("In")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                VStack(spacing: 2) {
                    Text(shortAmount(exp))
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(expenseRed)
                    Text("Out")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
            Button {
                withAnimation { selectedMonth = nil }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.secondary.opacity(0.5))
            }
            .padding(.leading, 12)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
        )
    }

    private func shortAmount(_ v: Double) -> String {
        guard v.isFinite else { return "₹0" }
        let a = abs(v)
        let s = v < 0 ? "-" : ""
        if a >= 1_00_00_000 { return "\(s)₹\(String(format: "%.1f", a/1_00_00_000))Cr" }
        if a >= 1_00_000     { return "\(s)₹\(String(format: "%.1f", a/1_00_000))L"   }
        if a >= 1_000        { return "\(s)₹\(String(format: "%.0f", a/1_000))K"      }
        return "\(s)₹\(a.safeInt)"
    }
}
