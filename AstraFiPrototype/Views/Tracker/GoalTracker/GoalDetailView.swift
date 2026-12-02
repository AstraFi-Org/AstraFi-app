import SwiftUI
import Charts

struct GoalDetailView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dismiss) var dismiss
    var appState: AppStateManager

    let goalID: UUID

    private var goal: AstraGoal? {
        appState.currentProfile?.goals.first(where: { $0.id == goalID })
    }

    private var goalName: String {
        goal?.goalName ?? "Goal Details"
    }

    private var targetAmount: Double {
        goal?.targetAmount ?? 0
    }

    private var currentAmount: Double {
        appState.totalCollected(for: goalID)
    }

    private var savingsContribution: Double {
        goal?.manualSavingsContribution ?? 0
    }

    private var linkedInvestmentsValue: Double {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        return linked.reduce(0) { $0 + $1.currentValue }
    }

    private var remainingAmount: Double {
        max(targetAmount - currentAmount, 0)
    }

    private var completionPercentage: Double {
        if targetAmount > 0 {
            return min(max((currentAmount / targetAmount).safeFinite, 0), 1.0)
        }
        return 0.0
    }

    private var timeLeftBinding: String {
        guard let endDate = goal?.targetDate else { return "N/A" }
        let calendar = Calendar.current
        let components = calendar.dateComponents([.year, .month], from: Date(), to: endDate)
        let y = max(components.year ?? 0, 0)
        let m = max(components.month ?? 0, 0)

        if y == 0 && m == 0 {
            return "Due"
        }
        return "\(y)Y \(m)M"
    }

    private var calendar: Calendar { Calendar.current }
    private var df: DateFormatter {
        let f = DateFormatter()
        f.dateStyle = .medium
        return f
    }

    private var firstDate: Date {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        let starts = linked.map { $0.startDate }
        if let earliest = starts.min() {
            return earliest
        }
        return goal?.startDate ?? Date()
    }

    private var lastInvestedText: String {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        let allTxDates = linked.flatMap { $0.installments.map(\.date) }
        if let maxTx = allTxDates.max() {
            return df.string(from: maxTx)
        }
        let pastStarts = linked.compactMap { $0.startDate <= Date() ? $0.startDate : nil }
        if let lastStart = pastStarts.max() {
            return df.string(from: lastStart)
        }
        if let start = goal?.startDate, start <= Date() {
            return df.string(from: start)
        }
        return "No investments yet"
    }

    private var nextDueDateText: String {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        let sips = linked.filter { $0.mode == .sip }
        guard let firstSip = sips.first else {
            return "N/A (Lump sum)"
        }
        let now = Date()
        let dayOfMonth = calendar.component(.day, from: firstSip.startDate)
        var components = calendar.dateComponents([.year, .month], from: now)
        components.day = dayOfMonth
        if let thisMonthDueDate = calendar.date(from: components) {
            if thisMonthDueDate >= now {
                return df.string(from: thisMonthDueDate)
            } else if let nextMonth = calendar.date(byAdding: .month, value: 1, to: thisMonthDueDate) {
                return df.string(from: nextMonth)
            }
        }
        return df.string(from: calendar.date(byAdding: .month, value: 1, to: now) ?? now)
    }

    private func investedAmountUpTo(date: Date, linked: [AstraInvestment]) -> Double {
        var total = 0.0
        for inv in linked {
            if !inv.installments.isEmpty {
                let pastTx = inv.installments.filter { $0.date <= date }
                total += pastTx.reduce(0.0) { res, tx in
                    tx.type == .buy ? res + tx.amount : res - tx.amount
                }
            } else if inv.startDate <= date {
                if inv.mode == .sip {
                    var count = 0
                    var checkDate = inv.startDate
                    while checkDate <= date {
                        count += 1
                        guard let next = calendar.date(byAdding: .month, value: 1, to: checkDate) else { break }
                        checkDate = next
                    }
                    total += (inv.investmentAmount * Double(count))
                } else {
                    total += inv.investmentAmount
                }
            }
        }
        return max(0, total)
    }

    private var progressData: [ProgressDataPoint] {
        var points: [ProgressDataPoint] = []
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        
        let totalInvestedNow = investedAmountUpTo(date: Date(), linked: linked)
        let manualSavings = goal?.manualSavingsContribution ?? 0
        let currentTotal = currentAmount
        let goalStart = goal?.startDate ?? Date()
        
        let startMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: goalStart)) ?? Date()
        let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        let monthsDiff = max(0, calendar.dateComponents([.month], from: startMonth, to: thisMonth).month ?? 0)
        let monthsPassed = min(11, monthsDiff)

        if monthsPassed == 0 {
            points.append(ProgressDataPoint(month: "Start", amount: 0))
            points.append(ProgressDataPoint(month: shortDF.string(from: Date()), amount: max(0, currentTotal)))
            return points
        }

        for i in (0...monthsPassed).reversed() {
            if let date = calendar.date(byAdding: .month, value: -i, to: Date()) {
                let monthName = shortDF.string(from: date)
                var amount: Double = 0
                
                let currentMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? Date()
                
                if currentMonth >= startMonth {
                    let investedUpToDate = investedAmountUpTo(date: date, linked: linked)
                    let fraction = monthsPassed > 0 ? Double(monthsPassed - i) / Double(monthsPassed) : 1.0
                    let savingsUpToDate = manualSavings * fraction
                    
                    let ratio = totalInvestedNow > 0 ? max(0, (currentTotal - manualSavings)) / totalInvestedNow : 1.0
                    amount = savingsUpToDate + (investedUpToDate * ratio)
                }
                
                points.append(ProgressDataPoint(month: monthName, amount: max(0, amount)))
            }
        }

        return Array(points.suffix(12))
    }

    private var dynamicSIPData: [SIPBarPoint] {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        let sipInvestments = linked.filter { $0.mode == .sip }
        guard !sipInvestments.isEmpty || linked.contains(where: { !$0.installments.isEmpty }) else {
            return []
        }

        var data: [SIPBarPoint] = []
        let allTxDates = linked.flatMap { $0.installments.map(\.date) }
        let earliestDate = (sipInvestments.map(\.startDate) + allTxDates).min() ?? (goal?.startDate ?? Date())
        
        let startMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: earliestDate)) ?? Date()
        let thisMonth = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? Date()
        
        let monthsPassed = max(0, calendar.dateComponents([.month], from: startMonth, to: thisMonth).month ?? 0)
        let displayMonths = min(11, monthsPassed)

        for i in (0...displayMonths).reversed() {
            if let date = calendar.date(byAdding: .month, value: -i, to: Date()) {
                let monthName = shortDF.string(from: date)
                var monthAmount = 0.0
                
                for inv in linked {
                    if !inv.installments.isEmpty {
                        let monthTx = inv.installments.filter { 
                            calendar.isDate($0.date, equalTo: date, toGranularity: .month) && 
                            calendar.isDate($0.date, equalTo: date, toGranularity: .year)
                        }
                        monthAmount += monthTx.reduce(0.0) { res, tx in
                            tx.type == .buy ? res + tx.amount : res - tx.amount
                        }
                    } else if inv.mode == .sip && inv.startDate <= date {
                        monthAmount += inv.investmentAmount
                    }
                }

                data.append(SIPBarPoint(month: monthName, amount: max(0, monthAmount)))
            }
        }

        return data
    }

    private var shortDF: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "MMM"
        return f
    }

    private var sipBaseAmount: Double {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        return linked.filter { $0.mode == .sip }.reduce(0.0) { $0 + $1.investmentAmount }
    }

    private var sipChartUpperBound: Double {
        let visibleMax = dynamicSIPData.map(\.amount).max() ?? 0
        let baseMax = max(sipBaseAmount, 1000)
        return max(visibleMax, baseMax) * 1.3
    }

    private var linkedFundName: String {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        if linked.isEmpty { return "" }
        if linked.count == 1 { return linked[0].investmentName }
        return "\(linked.count) Funds Attached"
    }

    private var gradient: [Color] {
        goal?.displayGradient ?? [.orange, .red]
    }

    @State private var showingEditSheet = false
    @State private var showingDeleteAlert = false
    @State private var showingWithdrawalSheet = false
    @State private var withdrawalAmountText = ""
    @State private var selectedPerformanceRecord: InvestmentPerformanceRecord? = nil
    @State private var conservativeRateText = ""
    @State private var moderateRateText = ""
    @State private var highRateText = ""

    private var isAchieved: Bool {
        (targetAmount > 0 && currentAmount >= targetAmount) ||
        goal?.status == .goalAchieved || goal?.status == .protection
    }

    private var isProtectionMode: Bool {
        goal?.isProtectionModeEnabled == true || goal?.status == .protection
    }

    private var queuedUntilGoal: ActiveGoalPlan? {
        guard let masterPlan = appState.currentProfile?.masterFinancialPlan,
              masterPlan.planningMode == "Priority First",
              let index = masterPlan.activeGoals.firstIndex(where: { $0.id == goalID }),
              index > 0 else { return nil }
        return masterPlan.activeGoals.prefix(index).first { earlierGoal in
            let trackerTarget = appState.currentProfile?.goals.first(where: { $0.id == earlierGoal.id })?.targetAmount
                ?? earlierGoal.inflationCorpus
            return appState.totalCollected(for: earlierGoal.id) < trackerTarget
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if isAchieved && !(goal?.achievementMessageDismissed ?? false) {
                    goalAchievedBanner
                }
                if isProtectionMode {
                    protectionModeCard
                }
                heroCard
                if let queuedGoal = queuedUntilGoal {
                    queuedGoalCard(until: queuedGoal)
                }
                progressChartCard
                savingsContributionCard
                sipContributionCard
                monthlyEarningsSection
                detailInfoCard
                goalPlanningCard
            }
            .padding()
            .padding(.bottom, 30)
        }
        .navigationTitle(goalName)
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .fontWeight(.semibold)
                        .foregroundColor(.accentColor)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button { showingEditSheet = true } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showingDeleteAlert = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .fontWeight(.semibold)
                        .foregroundColor(.accentColor)
                }
            }
        }
        .sheet(isPresented: $showingEditSheet) {
            if let goal = goal {
                EditGoalView(goal: goal)
            }
        }
        .sheet(isPresented: $showingWithdrawalSheet) {
            withdrawalSheetView
        }
        .sheet(item: $selectedPerformanceRecord) { record in
            PerformanceRecordDetailSheet(record: record)
        }
        .alert("Delete Goal", isPresented: $showingDeleteAlert) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) {
                if let g = goal {
                    appState.deleteGoal(g)
                    dismiss()
                }
            }
        } message: {
            Text("Are you sure you want to remove this goal?")
        }
        .background(AppTheme.appBackground(for: colorScheme))
    }

    private func queuedGoalCard(until earlierGoal: ActiveGoalPlan) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Goal queued")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Text("Planned contributions for \(goalName) are held until \(earlierGoal.name) reaches its target. This goal will unlock automatically when the priority goal is complete.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
    }

    private var goalPlanningCard: some View {
        let category = goal?.planning?.category ?? GoalPlanningCategory.infer(from: goalName)
        let assumptions = goal?.planning?.assumptions ?? .defaults(for: category)
        let years = GoalPlanningCalculator.years(until: goal?.targetDate ?? Date())
        let costs = GoalPlanningCalculator.costScenarios(current: targetAmount, years: years, assumptions: assumptions)
        let selectedCost = costs.first(where: { $0.name == "Moderate" })?.futureCost ?? targetAmount
        let gap = max(0, selectedCost - currentAmount)
        let months = max(0, Calendar.current.dateComponents([.month], from: Date(), to: goal?.targetDate ?? Date()).month ?? 0)
        let plans = GoalPlanningCalculator.investmentScenarios(target: selectedCost, months: months, existingSavings: currentAmount)

        return VStack(alignment: .leading, spacing: 14) {
            Label("Data Sources & Calculation", systemImage: "doc.text.magnifyingglass")
                .font(.headline)
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Current estimated cost").font(.caption).foregroundStyle(.secondary)
                    Text(targetAmount.toCurrency()).font(.title3.weight(.semibold))
                }
                Spacer()
                Text(goal?.planning?.source?.verification.rawValue ?? "User-provided estimate")
                    .font(.caption.weight(.medium)).padding(8)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }
            if let source = goal?.planning?.source {
                Text("\(source.name) · \(source.sourceType) · \(source.confidence) confidence")
                    .font(.caption).foregroundStyle(.secondary)
                if let url = source.validURL { Link("View Original Source", destination: url).font(.subheadline) }
                Text("Retrieved \(source.retrievedAt.formatted(date: .abbreviated, time: .shortened)) · \(source.calculationMethod)")
                    .font(.caption2).foregroundStyle(.secondary)
            } else {
                Text("No price source is attached. AstraFi has not verified this amount; confirm it with an official provider or enter a quotation.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()
            Text("Future cost scenarios").font(.subheadline.weight(.semibold))
            ForEach(costs) { scenario in
                HStack {
                    Text(scenario.name)
                    Spacer()
                    Text(scenario.futureCost.toCurrency()).fontWeight(.medium)
                    Text("\(scenario.rate * 100, specifier: "%.1f")%")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 45, alignment: .trailing)
                }
                .font(.subheadline)
            }
            Text(assumptions.rationale + " These are assumptions, not measured or guaranteed inflation.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                TextField("Low %", text: $conservativeRateText).keyboardType(.decimalPad)
                TextField("Moderate %", text: $moderateRateText).keyboardType(.decimalPad)
                TextField("High %", text: $highRateText).keyboardType(.decimalPad)
            }
            .textFieldStyle(.roundedBorder)
            .font(.caption)
            Button("Save cost assumptions") { saveGoalAssumptions(category: category, assumptions: assumptions) }
                .buttonStyle(.bordered)

            Divider()
            Text("Funding requirement").font(.subheadline.weight(.semibold))
            planningRow("Moderate future requirement", selectedCost)
            planningRow("Savings already arranged", currentAmount)
            planningRow("Remaining funding gap", gap)

            Text("Monthly investment illustrations · end-of-month contributions")
                .font(.caption.weight(.semibold))
            ForEach(plans) { plan in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(plan.name).font(.subheadline.weight(.medium))
                        Spacer()
                        Text("\(plan.monthlyContribution.toCurrency()) / month").font(.subheadline.weight(.semibold))
                    }
                    Text("Assumed return \(plan.annualReturn * 100, specifier: "%.0f")% · \(plan.risk) · projected value \(plan.projectedValue.toCurrency())")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Illustrations only, not investment recommendations or guarantees. Returns are nominal annual rates divided by 12; existing savings are assumed invested at the same rate. Check household affordability and avoid counting the same monthly surplus across goals.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        .onAppear {
            conservativeRateText = String(format: "%.1f", assumptions.conservativeRate * 100)
            moderateRateText = String(format: "%.1f", assumptions.moderateRate * 100)
            highRateText = String(format: "%.1f", assumptions.highRate * 100)
        }
    }

    private func planningRow(_ title: String, _ amount: Double) -> some View {
        HStack { Text(title).foregroundStyle(.secondary); Spacer(); Text(amount.toCurrency()).fontWeight(.medium) }
            .font(.subheadline)
    }

    private func saveGoalAssumptions(category: GoalPlanningCategory, assumptions: GoalCostAssumptions) {
        guard var updated = goal,
              let conservative = Double(conservativeRateText),
              let moderate = Double(moderateRateText),
              let high = Double(highRateText),
              [conservative, moderate, high].allSatisfy({ $0.isFinite && (0...100).contains($0) }) else { return }
        var metadata = updated.planning ?? GoalPlanningMetadata(category: category)
        metadata.assumptions = GoalCostAssumptions(conservativeRate: conservative / 100, moderateRate: moderate / 100,
                                                   highRate: high / 100, rationale: assumptions.rationale,
                                                   isUserCustomized: true)
        updated.planning = metadata
        appState.updateGoal(updated)
    }

    private var heroCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20)
                .fill(LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: gradient[0].opacity(0.4), radius: 16, x: 0, y: 8)

            VStack(spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Target Amount")
                            .font(.subheadline).foregroundColor(.white.opacity(0.8))
                        Text(targetAmount.toCurrency())
                            .font(.system(size: 32, weight: .bold)).foregroundColor(.white)
                        Text(linkedFundName)
                            .font(.caption).foregroundColor(.white.opacity(0.7))
                    }
                    Spacer()
                    ZStack {
                        Circle()
                            .stroke(Color.white.opacity(0.25), lineWidth: 8)
                            .frame(width: 70, height: 70)
                        Circle()
                            .trim(from: 0, to: CGFloat(completionPercentage))
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .frame(width: 70, height: 70)
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text("\((completionPercentage * 100).safeInt)%").font(.system(size: 15, weight: .bold)).foregroundColor(.white)
                            Text("done").font(.system(size: 9)).foregroundColor(.white.opacity(0.8))
                        }
                    }
                }

                Divider().background(Color.white.opacity(0.3))

                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Collected").font(.caption).foregroundColor(.white.opacity(0.75))
                        Text(currentAmount.toCurrency()).font(.subheadline).fontWeight(.bold).foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Rectangle().fill(Color.white.opacity(0.3)).frame(width: 1, height: 34)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Remaining").font(.caption).foregroundColor(.white.opacity(0.75))
                        Text(remainingAmount.toCurrency()).font(.subheadline).fontWeight(.bold).foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)

                    Rectangle().fill(Color.white.opacity(0.3)).frame(width: 1, height: 34)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Time Left").font(.caption).foregroundColor(.white.opacity(0.75))
                        Text(timeLeftBinding).font(.subheadline).fontWeight(.bold).foregroundColor(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                }
            }
            .padding(20)
        }
    }

    private var progressChartCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Collection Progress").font(.headline).fontWeight(.semibold)
                Spacer()
                Text(String(calendar.component(.year, from: Date())))
                    .font(.caption).foregroundColor(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color(uiColor: .secondarySystemGroupedBackground))
                    .cornerRadius(8)
            }

            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(targetAmount.toCurrency()).font(.caption2).foregroundColor(.secondary)
                    Spacer()
                    Text((targetAmount * 0.6).toCurrency()).font(.caption2).foregroundColor(.secondary)
                    Spacer()
                    Text((targetAmount * 0.3).toCurrency()).font(.caption2).foregroundColor(.secondary)
                    Spacer()
                    Text("0").font(.caption2).foregroundColor(.secondary)
                }
                .frame(width: 44, height: 150)

                Chart(progressData) { dp in
                    LineMark(x: .value("Month", dp.month), y: .value("Amount", dp.amount))
                        .foregroundStyle(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                        .symbol(Circle().strokeBorder(lineWidth: 2))
                        .symbolSize(30)
                    AreaMark(x: .value("Month", dp.month), y: .value("Amount", dp.amount))
                        .foregroundStyle(LinearGradient(
                            colors: [gradient[0].opacity(0.25), gradient[0].opacity(0.03)],
                            startPoint: .top, endPoint: .bottom))
                }
                .frame(height: 150)
                .chartYScale(domain: 0...(max(targetAmount, 1000)))
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: .automatic) { _ in
                        AxisValueLabel().font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(gradient[0]).frame(width: 20, height: 3)
                Text("Collected Amount").font(.caption2).foregroundColor(.secondary)
                Spacer()
                if remainingAmount > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right").font(.caption2).foregroundColor(.green)
                        Text("Almost there! \(remainingAmount.toCurrency()) to go").font(.caption2).foregroundColor(.green).fontWeight(.medium)
                    }
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill").font(.caption2).foregroundColor(.green)
                        Text("Target Reached!").font(.caption2).foregroundColor(.green).fontWeight(.medium)
                    }
                }
            }
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow, radius: 8, x: 0, y: 2)
    }

    private var savingsContributionCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Savings Contribution").font(.headline).fontWeight(.semibold)
                    Text("Manual non-tracked funds").font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Text(savingsContribution.toCurrency())
                    .font(.title3).fontWeight(.bold)
                    .foregroundColor(.accentColor)
            }
            
            Divider()
            
            HStack {
                Text("Linked Investments Value").font(.subheadline).foregroundColor(.secondary)
                Spacer()
                Text(linkedInvestmentsValue.toCurrency())
                    .font(.subheadline).fontWeight(.medium)
            }
            
            HStack {
                Text("Total Collected").font(.subheadline).foregroundColor(.secondary)
                Spacer()
                Text(currentAmount.toCurrency())
                    .font(.subheadline).fontWeight(.bold)
            }
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow, radius: 8, x: 0, y: 2)
    }

    private var sipContributionCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Monthly SIP Contributions").font(.headline).fontWeight(.semibold)
                Spacer()
                if sipBaseAmount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(gradient[0]).frame(width: 8, height: 8)
                        Text("\(sipBaseAmount.toCurrency()) base").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }

            if dynamicSIPData.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(gradient[0].opacity(0.7))
                    Text(sipBaseAmount > 0 ? "First Installment Scheduled" : "No Recurring SIP Linked")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(sipBaseAmount > 0
                         ? "Next SIP installment of \(sipBaseAmount.toCurrency()) is due on \(nextDueDateText)."
                         : "This goal is funded via lump sum or manual savings. Attach a Systematic Investment Plan to track monthly contributions.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
            } else {
                Chart(dynamicSIPData) { item in
                    BarMark(x: .value("Month", item.month), y: .value("Amount", item.amount))
                        .foregroundStyle(
                            item.amount > sipBaseAmount
                                ? LinearGradient(colors: gradient, startPoint: .bottom, endPoint: .top)
                                : LinearGradient(colors: [gradient[0].opacity(0.4), gradient[0].opacity(0.4)], startPoint: .bottom, endPoint: .top)
                        )
                        .cornerRadius(4)
                }
                .frame(height: 120)
                .chartYScale(domain: 0...sipChartUpperBound)
                .chartYAxis(.hidden)
                .chartXAxis {
                    AxisMarks(values: .automatic) { _ in
                        AxisValueLabel().font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .chartPlotStyle { plotArea in
                    plotArea
                        .padding(.top, 12)
                        .padding(.horizontal, 4)
                }

                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(gradient[0]).frame(width: 14, height: 10)
                        Text("Extra top-up").font(.caption2).foregroundColor(.secondary)
                    }
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(gradient[0].opacity(0.4)).frame(width: 14, height: 10)
                        Text("Regular SIP").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow, radius: 8, x: 0, y: 2)
    }

    private var detailInfoCard: some View {
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        let fundNames = linked.isEmpty ? "None Linked" : linked.map { $0.investmentName }.joined(separator: ", ")
        let totalSipAmount = linked.filter { $0.mode == .sip }.reduce(0.0) { $0 + $1.investmentAmount }

        return VStack(spacing: 14) {
            DetailInfoRow(label: "Goal Name",     value: goalName)
            Divider()
            DetailInfoRow(label: linked.count > 1 ? "Funds Attached" : "Primary Fund",  value: fundNames)
            Divider()
            DetailInfoRow(label: "Monthly SIP",   value: totalSipAmount.toCurrency())
            Divider()
            DetailInfoRow(label: "Started On",    value: df.string(from: firstDate))
            Divider()
            DetailInfoRow(label: "Last Invested", value: lastInvestedText)
            Divider()
            DetailInfoRow(label: "Next Due Date", value: nextDueDateText)
            Divider()
            HStack {
                Text("Status").font(.subheadline).foregroundColor(.secondary)
                Spacer()
                Text(currentAmount >= targetAmount ? "Achieved" : "In Progress")
                    .font(.subheadline).fontWeight(.medium)
                    .foregroundColor(.orange)
            }
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow, radius: 8, x: 0, y: 2)
    }

    // MARK: - Goal Achieved Celebratory Banner
    private var goalAchievedBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("🎉")
                    .font(.system(size: 26))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Goal Achieved!")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text("Target of \(targetAmount.toCurrency()) reached")
                        .font(.system(size: 13, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    withAnimation {
                        appState.dismissGoalAchievementMessage(goalId: goalID)
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary.opacity(0.7))
                }
                .buttonStyle(PlainButtonStyle())
            }

            Text("Your \"\(goalName)\" goal has reached \(currentAmount.toCurrency()). Your target has been successfully achieved.")
                .font(.system(size: 14, design: .rounded))
                .foregroundStyle(.primary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Recommended next step:")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(hex: "#FF9F0A"))
                Text("Consider moving the required goal amount out of high-risk investments and into a safer/liquid option until the money is needed.")
                    .font(.system(size: 13, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .background(Color(hex: "#FF9F0A").opacity(0.10))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(16)
        .background(Color(hex: "#30D158").opacity(0.12))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(hex: "#30D158").opacity(0.35), lineWidth: 1.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Protection Mode Recommendation Card
    private var protectionModeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color(hex: "#FF9F0A"))
                Text("Protection Mode")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                Spacer()
                Text("Active")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(hex: "#FF9F0A"))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(hex: "#FF9F0A").opacity(0.14))
                    .clipShape(Capsule())
            }

            Text("Recommended Action: Secure your achieved goal amount in a lower-risk/liquid option rather than continuing unnecessary high-risk exposure.")
                .font(.system(size: 13, design: .rounded))
                .foregroundStyle(.secondary)

            Button {
                withdrawalAmountText = String(targetAmount.safeInt)
                showingWithdrawalSheet = true
            } label: {
                HStack {
                    Image(systemName: "lock.shield.fill")
                    Text("Secure Goal / Move to Cash")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color(hex: "#FF9F0A"))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: AppTheme.adaptiveShadow, radius: 8, x: 0, y: 2)
    }

    // MARK: - Monthly Earnings & Activity
    private var monthlyEarningsSection: some View {
        let savedRecords = appState.currentProfile?.safePerformanceRecords.filter { $0.goalId == goalID } ?? []
        let linked = goal.map { appState.investments(for: $0.id) } ?? []
        let manualSavings = goal?.manualSavingsContribution ?? 0
        let totalInvested = linked.reduce(0.0) { $0 + $1.totalInvestedAmount } + manualSavings
        let growth = currentAmount - totalInvested
        let growthPercent = totalInvested > 0 ? (growth / totalInvested) * 100 : 0.0

        return VStack(alignment: .leading, spacing: 14) {
            Text("Monthly Earnings & Activity")
                .font(.headline)
                .foregroundStyle(.primary)

            if savedRecords.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: linked.isEmpty ? "chart.line.uptrend.xyaxis" : "calendar.badge.clock")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary.opacity(0.8))
                    Text(linked.isEmpty ? "No Investments Linked" : "No Closed Statements Yet")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                    Text(linked.isEmpty
                         ? "Attach an investment to this goal to track actual monthly performance."
                         : "Monthly statements will appear here once the first statement cycle closes.")
                        .font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .background(Color(uiColor: .tertiarySystemFill))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    ForEach(savedRecords) { record in
                        Button {
                            selectedPerformanceRecord = record
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.period)
                                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.primary)
                                    Text(record.recordType)
                                        .font(.system(size: 12, design: .rounded))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(record.returnAmount >= 0 ? "+ \(record.returnAmount.toCurrency())" : "- \(abs(record.returnAmount).toCurrency())")
                                        .font(.system(size: 14, weight: .bold, design: .rounded))
                                        .foregroundStyle(record.returnAmount >= 0 ? Color(hex: "#30D158") : Color(hex: "#FF453A"))
                                    Text(String(format: "%@%.1f%%", record.returnPercentage >= 0 ? "+" : "", record.returnPercentage))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary.opacity(0.5))
                            }
                            .padding(12)
                            .background(Color(uiColor: .tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }

            VStack(spacing: 8) {
                HStack {
                    Text("Total Contributions").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(totalInvested.toCurrency()).font(.caption.weight(.semibold))
                }
                HStack {
                    Text("Current Value").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text(currentAmount.toCurrency()).font(.caption.weight(.semibold))
                }
                HStack {
                    Text("Total Growth").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    let isPositive = growth >= 0
                    let signStr = isPositive ? "+" : "-"
                    Text("\(signStr)\(abs(growth).toCurrency()) (\(signStr)\(String(format: "%.1f", abs(growthPercent)))%)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isPositive ? Color(hex: "#30D158") : Color(hex: "#FF453A"))
                }
            }
            .padding(12)
            .background(Color(uiColor: .secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding()
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow, radius: 8, x: 0, y: 2)
    }

    // MARK: - Atomic Goal Withdrawal Sheet
    private var withdrawalSheetView: some View {
        NavigationStack {
            Form {
                Section("Goal Withdrawal Details") {
                    LabeledContent("Goal", value: goalName)
                    LabeledContent("Target Amount", value: targetAmount.toCurrency())
                    LabeledContent("Current Value", value: currentAmount.toCurrency())
                }

                Section("Withdrawal Amount") {
                    HStack {
                        Text("₹").foregroundStyle(.secondary)
                        TextField("Amount", text: $withdrawalAmountText)
                            .keyboardType(.decimalPad)
                    }
                }

                Section("Destination") {
                    LabeledContent("Transfer To", value: "Cash / Protected Goal Reserve")
                }

                Section("Accounting Protection") {
                    Text("The amount is moved atomically from your goal investment to liquid cash. Source and destination balances update together and will not be double-counted.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Secure Goal Amount")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingWithdrawalSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Confirm Transfer") {
                        let amount = Double(withdrawalAmountText) ?? targetAmount
                        let linked = goal.map { appState.investments(for: $0.id) } ?? []
                        appState.executeGoalWithdrawal(goalId: goalID, investmentId: linked.first?.id, amount: amount)
                        showingWithdrawalSheet = false
                    }
                    .fontWeight(.bold)
                }
            }
        }
    }
}

#Preview {
    let sampleState = AppStateManager.withSampleData()
    let goalID = sampleState.currentProfile?.goals.first?.id ?? UUID()
    NavigationStack {
        GoalDetailView(appState: sampleState, goalID: goalID)
    }
}
