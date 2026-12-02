import SwiftUI
import Charts

private struct JourneyPriorityItem: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let category: String
}

private struct JourneyTimelineEntry: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let date: Date?
    let amount: Double?
    let priority: Int
    let category: String
    let isEvent: Bool
}

private struct CalculatedGoalPlan: Identifiable {
    let id: UUID
    let name: String
    let category: String
    let targetDate: Date
    let yearsFromNow: Int
    let baseAmount: Double
    let inflationRate: Double
    let inflationAdjustedAmount: Double
    let monthlySIP: Double
    let assetAllocation: String
    let recommendedFunds: String
    let priority: Int
    var months: Int { yearsFromNow * 12 }
}

private enum GoalExecutionMode: String, CaseIterable, Identifiable {
    case splitSurplus = "Split Surplus"
    case priorityFirst = "Priority First"
    var id: String { rawValue }
}

private enum FundingScheduleInterval: String, CaseIterable, Identifiable {
    case monthly = "Monthly"
    case yearly = "Yearly"
    var id: String { rawValue }
}

private struct GoalFundingAllocation: Identifiable {
    let goalID: UUID
    let goalName: String
    let amount: Double
    let required: Double
    let status: String
    var id: UUID { goalID }
}

private struct GoalFundingMonth: Identifiable {
    let month: Int
    let date: Date
    let income: Double
    let expenses: Double
    let availableSurplus: Double
    let remainingSurplus: Double
    let allocations: [GoalFundingAllocation]
    var id: Int { month }
}

private struct GoalFundingProjection {
    let months: [GoalFundingMonth]
    let completionMonths: [UUID: Int]
}

private struct FundingScheduleDisplayRow: Identifiable {
    let id: String
    let period: String
    let date: Date
    let income: Double
    let expenses: Double
    let availableSurplus: Double
    let monthsCovered: Int
    let incomeStepUpNote: String?
    let allocations: [GoalFundingAllocation]
}

private struct JourneyInvestmentPaceForecast {
    let linkedInvested: Double
    let linkedCurrentValue: Double
    let expectedAnnualRate: Double
    let actualAnnualRate: Double?
    let expectedValueAtTargetDate: Double
    let actualValueAtTargetDate: Double?
    let expectedCompletionDate: Date?
    let actualCompletionDate: Date?

    var completionDifferenceDays: Int? {
        guard let expectedCompletionDate, let actualCompletionDate else { return nil }
        return Calendar.current.dateComponents([.day], from: actualCompletionDate, to: expectedCompletionDate).day
    }
}

private func parseFinancialAmount(_ rawValue: String) -> Double? {
    let value = rawValue.lowercased()
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: ",", with: "")
        .replacingOccurrences(of: "₹", with: "")
        .replacingOccurrences(of: " ", with: "")
    guard !value.isEmpty else { return nil }
    let multipliers: [(suffixes: [String], value: Double)] = [
        (["crore", "crores", "cr"], 10_000_000),
        (["lakh", "lakhs", "lac", "lacs", "l"], 100_000),
        (["thousand", "k"], 1_000)
    ]
    for entry in multipliers {
        if let suffix = entry.suffixes.first(where: { value.hasSuffix($0) }) {
            let numberText = String(value.dropLast(suffix.count))
            guard let number = Double(numberText), number.isFinite, number >= 0 else { return nil }
            let amount = number * entry.value
            return amount.isFinite ? amount : nil
        }
    }
    guard let amount = Double(value), amount.isFinite, amount >= 0 else { return nil }
    return amount
}

struct PlanJourneyView: View {
    private let journeyPhases: [FinancialPlanningPhase] = [.today, .future, .timeline, .impact, .actions]
    @Environment(AppStateManager.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    var onComplete: (() -> Void)? = nil
    var goalContext: String? = nil

    @State private var editedEvent: FinancialPlanningEvent?
    @State private var editingGoalDraft: FinancialPlanningGoalDraft?
    @State private var selectedInvestmentBasket = 1
    @State private var hasStartedPlanning = false
    @State private var customGoalName = ""
    @State private var showPlanGoalSelection = false
    @State private var editingAssumption: PlanningAssumption?
    @State private var selectedDetailedGoal: String? = nil
    @State private var showPlanSavedConfirmation = false
    // Inline customize state
    @State private var customizingGoalID: UUID? = nil
    @State private var customizeAmountText: String = ""
    @State private var customizeYears: Int = 3
    // Simulation sheet
    @State private var showSimulationSheet = false
    @State private var selectedSimulationPlan: Int = 1
    // Goal strategy mode & simulation/customization
    @State private var executionMode: GoalExecutionMode = .priorityFirst
    @State private var isFundingScheduleExpanded = false
    @State private var fundingScheduleInterval: FundingScheduleInterval = .monthly
    @State private var simulatingGoalID: UUID? = nil
    @State private var selectedGoalPlanOption: Int = 0
    @State private var customizingGoalCategory: CalculatedGoalPlan? = nil
    // Tracks which plan (0=SIP, 1=Loan/Debt, 2=StressTest) user activated per goal
    @State private var chosenPlanIndex: [UUID: Int] = [:]
    @State private var savedPlanInputsByGoal: [UUID: InvestmentPlanInputModel] = [:]
    // Overview Interactive State
    @State private var selectedAnalyticsTab = 0
    @State private var selectedGrowthScenario = 1
    @State private var goalToDelete: DisplayableJourneyGoal? = nil
    @State private var showDeleteGoalConfirmation = false
    @State private var showResetJourneyConfirmation = false
    @State private var showDeleteCompletePlanConfirmation = false

    private var profile: AstraUserProfile? { appState.currentProfile }
    private var journey: FinancialPlanningJourney { profile?.planningJourney ?? FinancialPlanningJourney() }
    private var phase: FinancialPlanningPhase {
        switch journey.currentPhase {
        case .priorities: .future
        case .simulation, .strategy: .actions
        default: journey.currentPhase
        }
    }
    private var phaseIndex: Int { journeyPhases.firstIndex(of: phase) ?? 0 }
    private var phaseHeaderTitle: String {
        switch phase {
        case .today: "Financial snapshot"
        case .future: "Goals & events"
        case .timeline: "Timeline"
        case .impact: "Assumptions"
        case .priorities: "Priorities"
        case .simulation, .strategy: "Master plan"
        case .actions: "Master plan"
        }
    }
    private var position: FinancialPositionSummary { FinancialPlanningEngine.currentPosition(profile: profile) }
    private var unifiedContext: UnifiedFinancialContext { UnifiedFinancialContextEngine.build(profile: profile) }
    private var impacts: [FinancialEventImpact] { FinancialPlanningEngine.eventImpacts(profile: profile, journey: journey) }
    private var goals: [AstraGoal] { profile?.goals ?? [] }

    private var hasExistingJourney: Bool {
        !journey.goalDrafts.isEmpty
            || !journey.events.isEmpty
            || !journey.goalPriorityIDs.isEmpty
            || journey.currentPhase != .today
            || !goals.isEmpty
    }

    private var upcomingTimeline: [JourneyTimelineEntry] {
        let goalEntries = goals.map {
            JourneyTimelineEntry(
                id: $0.id,
                name: $0.goalName,
                detail: "Goal · \($0.targetAmount.toCurrency())",
                date: $0.targetDate,
                amount: $0.targetAmount,
                priority: 2,
                category: $0.goalName,
                isEvent: false
            )
        }
        let draftEntries = journey.goalDrafts.map {
            JourneyTimelineEntry(
                id: $0.id,
                name: $0.name,
                detail: "Planned goal · \($0.targetAmount?.toCurrency() ?? "Amount not set")",
                date: $0.targetDate,
                amount: $0.targetAmount,
                priority: $0.priority,
                category: $0.category,
                isEvent: false
            )
        }
        let draftNames = Set(journey.goalDrafts.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let uniqueGoals = goalEntries.filter { !draftNames.contains($0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        let eventEntries = journey.events.map {
            JourneyTimelineEntry(
                id: $0.id,
                name: $0.name,
                detail: "\($0.status.rawValue) event",
                date: $0.targetDate,
                amount: $0.currentEstimatedCost,
                priority: $0.priority,
                category: "Event",
                isEvent: true
            )
        }
        let loanEntries = UnifiedFinancialContextEngine.journeyEvents(profile: profile, journey: journey)
            .filter { $0.sourceDomain == .liabilities }
            .map {
                JourneyTimelineEntry(id: $0.id, name: $0.title, detail: "Decision point · \($0.detail)",
                    date: $0.date, amount: $0.amount, priority: 1, category: "Loan", isEvent: true)
            }
        return (uniqueGoals + draftEntries + eventEntries + loanEntries).sorted {
            ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture)
        }
    }

    private var priorityItems: [JourneyPriorityItem] {
        let drafts = journey.goalDrafts.map { draft in
            JourneyPriorityItem(
                id: draft.id,
                name: draft.name,
                detail: [draft.targetDate?.formatted(date: .abbreviated, time: .omitted), draft.targetAmount?.toCurrency()]
                    .compactMap { $0 }
                    .joined(separator: " · "),
                category: draft.category
            )
        }
        let draftNames = Set(journey.goalDrafts.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let savedGoals = goals.filter { !draftNames.contains($0.goalName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
            .map { JourneyPriorityItem(id: $0.id, name: $0.goalName, detail: "\($0.targetAmount.toCurrency()) · \($0.targetDate.formatted(date: .abbreviated, time: .omitted))", category: $0.goalName) }
        let items = drafts + savedGoals
        let positions = Dictionary(uniqueKeysWithValues: journey.goalPriorityIDs.enumerated().map { ($1, $0) })
        return items.enumerated().sorted { left, right in
            let leftPosition = positions[left.element.id] ?? (journey.goalPriorityIDs.count + left.offset)
            let rightPosition = positions[right.element.id] ?? (journey.goalPriorityIDs.count + right.offset)
            return leftPosition < rightPosition
        }.map(\.element)
    }

    private var orderedGoalDrafts: [FinancialPlanningGoalDraft] {
        journey.goalDrafts.enumerated().sorted { left, right in
            let leftOrder = journey.goalPriorityIDs.firstIndex(of: left.element.id) ?? (journey.goalPriorityIDs.count + left.offset)
            let rightOrder = journey.goalPriorityIDs.firstIndex(of: right.element.id) ?? (journey.goalPriorityIDs.count + right.offset)
            return leftOrder < rightOrder
        }.map(\.element)
    }

    // MARK: - Multi-Goal Mathematical Plan Calculations
    private var calculatedGoalPlans: [CalculatedGoalPlan] {
        let defaultInflation = journey.assumptions.inflationRate ?? 0.06
        let basketReturn = selectedBasketAnnualReturn

        return orderedGoalDrafts.compactMap { draft in
            guard let targetDate = draft.targetDate, let baseCost = draft.targetAmount else { return nil }
            let years = max(1, draft.customTenure ?? Calendar.current.dateComponents([.year], from: Date(), to: targetDate).year ?? 1)
            let actualTargetDate = draft.customTenure != nil
                ? (Calendar.current.date(byAdding: .year, value: years, to: Date()) ?? targetDate)
                : targetDate

            // Goal-specific inflation rate
            let goalInflation: Double = {
                if let custom = draft.customInflationRate { return custom }
                if let variant = draft.planVariant {
                    if let weddingRate = weddingScaleInflation(for: variant) { return weddingRate }
                    if let vehicleRate = vehicleTypeInflation(for: variant) { return vehicleRate }
                    if let homeRate = homePropertyInflation(for: variant) { return homeRate }
                }
                if draft.category.localizedCaseInsensitiveContains("Education") || draft.name.localizedCaseInsensitiveContains("Education") {
                    return journey.assumptions.educationInflationRate ?? 0.09
                }
                if draft.category.localizedCaseInsensitiveContains("Home") {
                    return journey.assumptions.housingInflationRate ?? 0.07
                }
                return defaultInflation
            }()

            let futureTarget: Double = {
                if let customCorpus = draft.customTargetCorpus, customCorpus > 0 {
                    return customCorpus
                }
                return baseCost * pow(1 + goalInflation, Double(years))
            }()

            let returnRate = basketReturn

            let monthlyRate = returnRate / 12.0
            let months = Double(years * 12)
            let sip: Double = {
                if let customSIP = draft.customSIP, customSIP > 0 {
                    return customSIP
                }
                guard monthlyRate > 0 else { return futureTarget / months }
                return (futureTarget * monthlyRate) / (pow(1 + monthlyRate, months) - 1)
            }()

            let allocation: String = {
                if years < 3 { return "100% Debt & Arbitrage" }
                else if years < 7 { return "60% Equity / 40% Balanced & Hybrid" }
                else { return "80% Equity / 20% Debt & Gold" }
            }()

            let funds: String = {
                if years < 3 { return "Liquid & Ultra-Short Term Debt, Arbitrage Funds" }
                else if years < 7 { return "Balanced Advantage & Multi-Asset Hybrid Funds" }
                else { return "Flexi-Cap & Large & Mid-Cap Equity Mutual Funds" }
            }()

            return CalculatedGoalPlan(
                id: draft.id,
                name: draft.name,
                category: draft.category,
                targetDate: actualTargetDate,
                yearsFromNow: years,
                baseAmount: baseCost,
                inflationRate: goalInflation,
                inflationAdjustedAmount: futureTarget,
                monthlySIP: sip,
                assetAllocation: allocation,
                recommendedFunds: funds,
                priority: draft.priority
            )
        }
    }

    private func weddingScaleInflation(for variant: String) -> Double? {
        switch variant {
        case "Destination Wedding": return 0.15
        case "Grand City Wedding": return 0.10
        case "Standard Wedding": return 0.07
        case "Intimate Ceremony": return 0.05
        default: return nil
        }
    }

    private func vehicleTypeInflation(for variant: String) -> Double? {
        let v = variant.lowercased()
        if v.contains("luxury") { return 0.09 }
        if v.contains("suv") || v.contains("family") || v.contains("sedan") { return 0.07 }
        if v.contains("bike") || v.contains("two-wheeler") || v.contains("wheeler") { return 0.05 }
        if v.contains("electric") || v.contains("ev") { return 0.04 }
        return nil
    }

    private func homePropertyInflation(for variant: String) -> Double? {
        let v = variant.lowercased()
        if v.contains("tech") || v.contains("penthouse") { return 0.10 }
        if v.contains("metro") { return 0.08 }
        if v.contains("growing") || v.contains("town") || v.contains("plot") || v.contains("villa") || v.contains("apartment") { return 0.06 }
        if v.contains("rural") || v.contains("countryside") { return 0.04 }
        return nil
    }

    private var totalMonthlySIPNeeded: Double {
        calculatedGoalPlans.reduce(0) { $0 + selectedMonthlyCommitment(for: $1) }
    }

    private func selectedMonthlyCommitment(for plan: CalculatedGoalPlan) -> Double {
        switch chosenPlanIndex[plan.id] ?? 0 {
        case 1:
            let fullPlan = InvestmentPlannerEngine.generateFullPlan(input: makeInputModel(for: plan), profile: profile)
            return fullPlan.plan2?.totalMonthlyCommitment ?? plan.monthlySIP
        case 2:
            let fullPlan = InvestmentPlannerEngine.generateFullPlan(input: makeInputModel(for: plan), profile: profile)
            return fullPlan.plan3?.monthlyEMI ?? plan.monthlySIP
        default:
            if let saved = savedPlanInputsByGoal[plan.id]?.amount,
               let amount = Double(saved.replacingOccurrences(of: ",", with: "")), amount.isFinite, amount > 0 {
                return amount
            }
            return plan.monthlySIP
        }
    }

    private var allGoalPlansSelected: Bool {
        !calculatedGoalPlans.isEmpty && calculatedGoalPlans.allSatisfy { chosenPlanIndex[$0.id] != nil }
    }

    private var selectedPlanShortfall: Double {
        max(0, totalMonthlySIPNeeded - availableMonthlyCapacity)
    }

    private var totalWealthProjected: Double {
        calculatedGoalPlans.reduce(0) { $0 + $1.inflationAdjustedAmount }
    }

    private var capacityBreakdown: FinancialCapacityBreakdown {
        FinancialCapacityEngine.evaluateCapacity(profile: profile)
    }

    private var availableMonthlyCapacity: Double {
        if capacityBreakdown.availableMonthlyPlanningCapacity > 0 {
            return capacityBreakdown.availableMonthlyPlanningCapacity
        }
        return position.monthlySurplus ?? 43_000
    }

    private var selectedBasketAnnualReturn: Double {
        switch selectedInvestmentBasket {
        case 0: 0.06
        case 2: 0.11
        default: 0.09
        }
    }

    private func selectInvestmentBasket(_ index: Int) {
        selectedInvestmentBasket = min(2, max(0, index))
        var updatedJourney = journey
        updatedJourney.assumptions.investmentReturnRate = selectedBasketAnnualReturn
        appState.updateFinancialPlanningJourney(updatedJourney)
    }

    private struct PriorityStartProjection {
        let startYear: Int
        let monthlySurplusAtStart: Double
        let reason: String
        let yearlySurpluses: [(year: Int, amount: Double)]
    }

    /// Projects net planning capacity month by month using the journey's income and
    /// expense growth assumptions. A later goal starts when its commitment fits
    /// alongside active EMIs, or when a prior SIP goal reaches its target.
    private var priorityStartProjections: [UUID: PriorityStartProjection] {
        let plans = calculatedGoalPlans
        guard !plans.isEmpty else { return [:] }
        let incomeGrowth = journey.assumptions.incomeGrowthRate ?? 0.05
        let expenseGrowth = journey.assumptions.expenseGrowthRate ?? 0.04
        let current = capacityBreakdown
        let safetyReserve = max(0, current.grossMonthlySurplus - availableMonthlyCapacity)
        let today = Date()
        var starts: [UUID: PriorityStartProjection] = [:]
        var active: [UUID] = []
        var completed = Set<UUID>()
        var monthsActive: [UUID: Int] = [:]
        var balances: [UUID: Double] = [:]
        let commitments = Dictionary(uniqueKeysWithValues: plans.map { plan in
            (plan.id, selectedMonthlyCommitment(for: plan))
        })

        func capacity(at month: Int) -> Double {
            let year = month / 12
            let income = current.monthlyIncome * pow(1 + incomeGrowth, Double(year))
            let expenses = current.monthlyExpenses * pow(1 + expenseGrowth, Double(year))
            let fixed = current.existingDebtEMIs + current.insuranceCommitments
            return max(0, income - expenses - fixed - safetyReserve)
        }

        func yearlySurpluses(startingAt month: Int, commitments monthlyCommitment: Double) -> [(year: Int, amount: Double)] {
            let firstYear = Calendar.current.component(.year, from: today) + month / 12
            return (0..<6).map { offset in
                let futureYear = firstYear + offset
                let futureMonth = month + offset * 12
                return (futureYear, max(0, capacity(at: futureMonth) - monthlyCommitment))
            }
        }

        for month in 0..<(plans.count * 12 * 60) {
            let free = capacity(at: month)
            var remaining = free
            // Advance active goals and finish SIP goals when their projected corpus is met.
            for plan in plans where active.contains(plan.id) && !completed.contains(plan.id) {
                let selected = chosenPlanIndex[plan.id] ?? 0
                let amount = commitments[plan.id] ?? plan.monthlySIP
                if selected == 0 {
                    monthsActive[plan.id, default: 0] += 1
                    let rate = selectedBasketAnnualReturn / 12
                    let steppedCommitment = amount * pow(1 + max(-0.99, incomeGrowth), Double(month / 12))
                    let contribution = executionMode == .priorityFirst ? remaining : min(remaining, steppedCommitment)
                    remaining -= contribution
                    balances[plan.id, default: 0] = balances[plan.id, default: 0] * (1 + rate) + contribution
                    if balances[plan.id, default: 0] >= plan.inflationAdjustedAmount { completed.insert(plan.id) }
                } else {
                    guard remaining >= amount else { continue }
                    remaining = max(0, remaining - amount)
                    monthsActive[plan.id, default: 0] += 1
                    let duration = max(1, plan.yearsFromNow) * 12
                    if monthsActive[plan.id, default: 0] >= duration { completed.insert(plan.id) }
                }
            }

            let nextIndex = starts.count
            guard nextIndex < plans.count else { continue }
            if nextIndex == 0 {
                let plan = plans[nextIndex]
                let plannedCommitment = commitments[plan.id] ?? plan.monthlySIP
                starts[plan.id] = PriorityStartProjection(
                    startYear: Calendar.current.component(.year, from: today),
                    monthlySurplusAtStart: max(0, free - plannedCommitment),
                    reason: "First priority",
                    yearlySurpluses: yearlySurpluses(startingAt: month, commitments: plannedCommitment)
                )
                active.append(plan.id)
                if executionMode == .splitSurplus {
                    var leftover = max(0, free - plannedCommitment)
                    for nextPlan in plans.dropFirst() {
                        let nextCommitment = commitments[nextPlan.id] ?? nextPlan.monthlySIP
                        starts[nextPlan.id] = PriorityStartProjection(
                            startYear: Calendar.current.component(.year, from: today),
                            monthlySurplusAtStart: max(0, leftover - nextCommitment),
                            reason: "Starts now with remaining surplus",
                            yearlySurpluses: yearlySurpluses(startingAt: month, commitments: plannedCommitment + nextCommitment)
                        )
                        active.append(nextPlan.id)
                        leftover = max(0, leftover - nextCommitment)
                    }
                }
                continue
            }

            let previous = plans[nextIndex - 1]
            let next = plans[nextIndex]
            let previousFinished = completed.contains(previous.id)
            let activeCommitments = plans.filter { active.contains($0.id) && !completed.contains($0.id) }.reduce(0) { $0 + (commitments[$1.id] ?? $1.monthlySIP) }
            let nextCommitment = commitments[next.id] ?? next.monthlySIP
            if executionMode == .priorityFirst { guard previousFinished else { continue } }

            let surplusAfterStart = max(0, free - activeCommitments - nextCommitment)
            let year = Calendar.current.component(.year, from: today) + month / 12
            let combinedCommitment = activeCommitments + nextCommitment
            starts[next.id] = PriorityStartProjection(
                startYear: year,
                monthlySurplusAtStart: surplusAfterStart,
                reason: previousFinished ? "Starts after \(previous.name) completes" : "Starts when income growth covers both commitments",
                yearlySurpluses: yearlySurpluses(startingAt: month, commitments: combinedCommitment)
            )
            active.append(next.id)
        }
        return starts
    }

    private var multiGoalOptimization: MultiGoalOptimizationResult {
        MultiGoalOptimizer.optimize(
            goals: orderedGoalDrafts,
            availableMonthlyCapacity: availableMonthlyCapacity,
            mode: executionMode == .priorityFirst ? "Sequential" : "Activate All"
        )
    }

    // Priority-waterfall: how much surplus each goal receives
    private struct GoalSurplusAllocation {
        let id: UUID
        let allocated: Double   // actually funded from surplus
        let deficit: Double     // shortfall needing step-up SIP or extra saving
        let isFocusGoal: Bool   // first goal that doesn't have full coverage
    }

    private var surplusAllocationByGoal: [GoalSurplusAllocation] {
        let result = multiGoalOptimization
        return calculatedGoalPlans.map { plan in
            let alloc = result.allocations.first(where: { $0.id == plan.id })
            let allocated = alloc?.allocatedMonthlyCapacity ?? 0
            let deficit = alloc?.monthlyDeficit ?? 0
            let isFocus = calculatedGoalPlans.first?.id == plan.id
            return GoalSurplusAllocation(id: plan.id, allocated: allocated, deficit: deficit, isFocusGoal: isFocus)
        }
    }

    private func makeInputModel(for plan: CalculatedGoalPlan) -> InvestmentPlanInputModel {
        var input = InvestmentPlanInputModel(
            investmentType: "Monthly SIP",
            amount: String(format: "%.0f", plan.monthlySIP),
            liquidity: plan.yearsFromNow < 3 ? "High" : (plan.yearsFromNow < 7 ? "Medium" : "Low"),
            riskType: plan.yearsFromNow < 3 ? "Low" : (plan.yearsFromNow < 7 ? "Moderate" : "High"),
            timePeriod: String(plan.yearsFromNow),
            scheduleInvestmentDate: Date(),
            scheduleSIPDate: Date(),
            purposeOfInvestment: plan.name,
            targetAmount: String(format: "%.0f", plan.inflationAdjustedAmount),
            savedAmount: "0",
            hasEmergencyFund: true,
            monthlyIncome: availableMonthlyCapacity,
            existingEMIs: 0
        )
        input.baseGoalCost = plan.baseAmount
        if let draft = journey.goalDrafts.first(where: { $0.id == plan.id }) {
            input.inflationRate = plan.inflationRate
            input.customInflationRate = draft.customInflationRate
            input.customTargetCorpus = draft.customTargetCorpus
        }
        if let savedInput = savedPlanInputsByGoal[plan.id] {
            input.amount = savedInput.amount
            input.timePeriod = savedInput.timePeriod
            input.riskType = savedInput.riskType
            input.targetAmount = savedInput.targetAmount
            input.bankName = savedInput.bankName
            input.interestRate = savedInput.interestRate
        }
        return input
    }

    private struct EffectiveGoalAllocation {
        let id: UUID
        let allocatedMonthlyCapacity: Double
        let monthlyCommitment: Double
        let isLoan: Bool
        let isDualTrackUnlocked: Bool
        let statusTitle: String
        let statusDescription: String
    }

    private var effectiveAllocations: [UUID: EffectiveGoalAllocation] {
        var allocations: [UUID: EffectiveGoalAllocation] = [:]
        var remainingCapacity = availableMonthlyCapacity
        let startSchedule = priorityStartProjections

        for (index, plan) in calculatedGoalPlans.enumerated() {
            let chosenIdx = chosenPlanIndex[plan.id]
            let isFirst = index == 0

            if executionMode == .priorityFirst {
                if isFirst, let idx = chosenIdx, idx == 1 { // Plan 2: Traditional Loan
                    let input = makeInputModel(for: plan)
                    let full = InvestmentPlannerEngine.generateFullPlan(input: input, profile: profile)
                    let emi = full.plan2?.totalMonthlyCommitment ?? plan.monthlySIP
                    let allocated = remainingCapacity >= emi ? emi : 0
                    remainingCapacity = max(0, remainingCapacity - allocated)
                    allocations[plan.id] = EffectiveGoalAllocation(
                        id: plan.id,
                        allocatedMonthlyCapacity: allocated,
                        monthlyCommitment: emi,
                        isLoan: true,
                        isDualTrackUnlocked: false,
                        statusTitle: "Plan 2: Loan Active (\(allocated.toCurrency())/mo EMI)",
                        statusDescription: "Next goal starts when projected income can cover this EMI and the next plan payment, or when this obligation ends."
                    )
                } else if isFirst, let idx = chosenIdx, idx == 2 { // Plan 3: Loan Stress-Test
                    let input = makeInputModel(for: plan)
                    let full = InvestmentPlannerEngine.generateFullPlan(input: input, profile: profile)
                    let emi = full.plan3?.monthlyEMI ?? plan.monthlySIP
                    let allocated = remainingCapacity >= emi ? emi : 0
                    remainingCapacity = max(0, remainingCapacity - allocated)
                    allocations[plan.id] = EffectiveGoalAllocation(
                        id: plan.id,
                        allocatedMonthlyCapacity: allocated,
                        monthlyCommitment: emi,
                        isLoan: true,
                        isDualTrackUnlocked: false,
                        statusTitle: "Plan 3: Stress-Test Active (\(allocated.toCurrency())/mo EMI)",
                        statusDescription: "Next goal starts when projected income can cover this EMI and the next plan payment, or when this obligation ends."
                    )
                } else { // Plan 1 or Default SIP
                    let needed = savedPlanInputsByGoal[plan.id].flatMap { Double($0.amount.replacingOccurrences(of: ",", with: "")) } ?? plan.monthlySIP
                    if isFirst {
                        let allocated = remainingCapacity
                        remainingCapacity = max(0, remainingCapacity - allocated)
                        allocations[plan.id] = EffectiveGoalAllocation(
                            id: plan.id,
                            allocatedMonthlyCapacity: allocated,
                            monthlyCommitment: needed,
                            isLoan: false,
                            isDualTrackUnlocked: false,
                            statusTitle: "Priority First Focus: \(allocated.toCurrency())/mo allocated (100% focused)",
                            statusDescription: "Focuses all available savings until goal completion."
                        )
                    } else {
                        let projection = startSchedule[plan.id]
                        let queuedCommitment: Double = {
                            guard let idx = chosenIdx, idx == 1 || idx == 2 else { return plan.monthlySIP }
                            let full = InvestmentPlannerEngine.generateFullPlan(input: makeInputModel(for: plan), profile: profile)
                            return idx == 1 ? (full.plan2?.monthlyEMI ?? plan.monthlySIP) : (full.plan3?.monthlyEMI ?? plan.monthlySIP)
                        }()
                        allocations[plan.id] = EffectiveGoalAllocation(
                            id: plan.id,
                            allocatedMonthlyCapacity: 0,
                            monthlyCommitment: queuedCommitment,
                            isLoan: false,
                            isDualTrackUnlocked: false,
                            statusTitle: projection.map { "Priority start: \($0.startYear) · projected surplus \($0.monthlySurplusAtStart.toCurrency())/mo" } ?? "Waiting for affordability",
                            statusDescription: projection?.reason ?? "This priority goal is not affordable within the 60-year projection using the current growth assumptions."
                        )
                    }
                }
            } else {
                // Priority ordered partial allocation: the first plan receives its
                // requirement, then any remaining capacity flows to later plans.
                let needed = selectedMonthlyCommitment(for: plan)
                let allocated = min(remainingCapacity, needed)
                let deficit = max(0, needed - allocated)
                remainingCapacity = max(0, remainingCapacity - allocated)
                allocations[plan.id] = EffectiveGoalAllocation(
                    id: plan.id,
                    allocatedMonthlyCapacity: allocated,
                    monthlyCommitment: needed,
                    isLoan: false,
                    isDualTrackUnlocked: false,
                    statusTitle: "Split Surplus: \(allocated.toCurrency()) / mo allocated",
                    statusDescription: deficit > 0 ? "Monthly Gap: \(deficit.toCurrency()) / mo" : "Fully funded"
                )
            }
        }

        return allocations
    }

    // Optimistic early-completion dates (14% CAGR scenario)
    private var optimisticCompletionMonths: [UUID: Int] {
        var result: [UUID: Int] = [:]
        for plan in calculatedGoalPlans {
            let r = 0.14 / 12.0
            let months = plan.months
            // Solve: SIP * ((1+r)^n - 1)/r = target
            // n = log(1 + target*r/SIP) / log(1+r)
            let numerator = 1 + (plan.inflationAdjustedAmount * r / plan.monthlySIP)
            guard numerator > 0 else { result[plan.id] = months; continue }
            let n = log(numerator) / log(1 + r)
            result[plan.id] = max(1, Int(n.rounded(.up)))
        }
        return result
    }

    var body: some View {
        Group {
            if hasStartedPlanning {
                journeySteps
            } else {
                journeyIntroduction
            }
        }
        .background(AppTheme.appBackground(for: colorScheme).ignoresSafeArea())
        .onAppear {
            let savedReturn = journey.assumptions.investmentReturnRate ?? 0.09
            selectedInvestmentBasket = savedReturn <= 0.07 ? 0 : (savedReturn >= 0.11 ? 2 : 1)
        }
        .navigationTitle(hasStartedPlanning ? phaseHeaderTitle : "Financial Journey")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if hasStartedPlanning, phaseIndex > 0 {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            advance(to: journeyPhases[phaseIndex - 1])
                        }
                    } else if hasStartedPlanning {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            hasStartedPlanning = false
                        }
                    } else {
                        dismiss()
                    }
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 40, height: 40)
                }
                .accessibilityLabel(hasStartedPlanning ? "Go back one journey step" : "Back to Planner")
                .buttonStyle(.plain)
            }

            if hasStartedPlanning {
                ToolbarItem(placement: .topBarTrailing) {
                    Text("\(phaseIndex + 1) of \(journeyPhases.count)")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 2) {
                        if hasExistingJourney {
                            Button(role: .destructive) {
                                showDeleteCompletePlanConfirmation = true
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.red)
                                    .frame(width: 36, height: 40)
                            }
                            .accessibilityLabel("Delete Financial Plan")
                            .buttonStyle(.plain)
                        }

                        Button {
                            showPlanGoalSelection = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 36, height: 40)
                        }
                        .accessibilityLabel("Add a new goal")
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .navigationDestination(isPresented: $showPlanGoalSelection) {
            GoalSelectionView(
                reviewJourneyFirst: false,
                initialGoal: nil,
                initialGoalTitle: nil
            )
        }
        .sheet(item: $editedEvent) { event in
            PlanningEventEditor(event: event, goals: goals) { updatedEvent in
                var updatedJourney = journey
                if let index = updatedJourney.events.firstIndex(where: { $0.id == updatedEvent.id }) {
                    updatedJourney.events[index] = updatedEvent
                } else {
                    updatedJourney.events.append(updatedEvent)
                }
                appState.updateFinancialPlanningJourney(updatedJourney)
            }
        }
        .sheet(item: $editingGoalDraft) { draft in
            GoalDraftQuickEditor(draft: draft) { updatedDraft in
                updateGoalDraft(updatedDraft.id) { current in
                    current = updatedDraft
                }
            }
        }
        .sheet(item: $editingAssumption) { assumption in
            AssumptionValueEditor(
                assumption: assumption,
                value: journey.assumptions[keyPath: assumption.keyPath],
                onSave: { value in
                    var updated = journey
                    updated.assumptions[keyPath: assumption.keyPath] = value
                    updated.assumptions.enteredAt = Date()
                    updated.assumptions.version += 1
                    appState.updateFinancialPlanningJourney(updated)
                }
            )
            .presentationDetents([.height(340)])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showPlanSavedConfirmation) {
            masterPlanCelebrationSheet
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .navigationDestination(item: $simulatingGoalID) { goalID in
            if let plan = calculatedGoalPlans.first(where: { $0.id == goalID }) {
                goalSpecificSimulationScreen(plan: plan)
            }
        }
        .sheet(item: $customizingGoalCategory) { plan in
            goalQuestionnaireSheet(plan: plan)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: Binding<CalculatedGoalPlan?>(
            get: { activeCustomizingPlan },
            set: { customizingGoalID = $0?.id }
        )) { plan in
            inlineGoalCustomizeSheet(plan: plan)
                .presentationDetents([.height(520)])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSimulationSheet) {
            goalSimulationSheet
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            ensurePresetsForAllDrafts()
        }
        .confirmationDialog(
            "Remove this goal?",
            isPresented: $showDeleteGoalConfirmation,
            titleVisibility: .visible,
            presenting: goalToDelete
        ) { goal in
            Button("Remove Goal", role: .destructive) {
                deleteJourneyGoal(goal)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This will remove the goal from your financial journey and goal tracker. Your other goals will remain unchanged. Any existing savings or investments will not be withdrawn or deleted.")
        }
        .confirmationDialog(
            "Reset Financial Journey?",
            isPresented: $showResetJourneyConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Journey", role: .destructive) {
                resetCompleteJourney()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will reset your financial journey planning drafts, milestones, and scenario configurations. Your personal profile, tracked investments, bank accounts, and loans will not be affected.")
        }
        .confirmationDialog(
            "Delete Financial Plan?",
            isPresented: $showDeleteCompletePlanConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Plan Completely & Start Fresh", role: .destructive) {
                deleteCompleteFinancialPlan()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently remove your active financial plan, all planned goals, timeline milestones, and strategy simulations so you can start with a clean slate. Your profile, tracked bank accounts, and loans will not be modified.")
        }
    }

    // MARK: - Journey Stepper View
    private var journeySteps: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                phaseContent

                Spacer(minLength: 80)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .frame(maxWidth: 600, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .id(phase)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomFloatingBar
        }
    }

    // MARK: - Bottom Floating Action Bar
    private var bottomFloatingBar: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.3)
            HStack(spacing: 12) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if phase == .actions {
                        saveAndActivateCompletePlan()
                    } else {
                        let next = journeyPhases[min(journeyPhases.count - 1, phaseIndex + 1)]
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            advance(to: next)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(phase == .actions ? "Save Priority Plan" : phase == .today ? "Continue to Goals" : "Continue")
                            .font(.headline.weight(.semibold))
                    }
                    .frame(height: 52)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(.white)
                    .background(AppTheme.accentGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: Color.blue.opacity(0.3), radius: 10, x: 0, y: 5)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .background(.ultraThinMaterial)
    }

    // MARK: - Journey Introduction Screen
    private var journeyIntroduction: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                if hasExistingJourney {
                    savedJourneyOverview
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(LinearGradient(colors: [Color.blue.opacity(0.15), Color.purple.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(height: 110)
                        HStack(spacing: 16) {
                            Image(systemName: "map.fill")
                                .font(.system(size: 34, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 64, height: 64)
                                .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .shadow(color: Color.blue.opacity(0.2), radius: 8, x: 0, y: 4)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("AstraFi Financial Journey")
                                    .font(.title3.weight(.bold))
                                Text("A comprehensive personal roadmap built for you.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Plan your journey")
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                        Text("Let's understand your life before we plan your money.")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                        Text("We'll assess your current position, map important life events and goals, and stress-test your wealth capacity.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        journeyOutlineRow("01", "Where you stand today", "heart.text.square.fill", .green)
                        journeyOutlineRow("02", "Choose the goals you want to achieve", "target", .blue)
                        journeyOutlineRow("03", "Build your future timeline", "calendar", .purple)
                        journeyOutlineRow("04", "Review assumptions and stress-test your plan", "chart.line.uptrend.xyaxis", .pink)
                        journeyOutlineRow("05", "Your personalized action plan", "checklist", .teal)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                    }

                    Button {
                        var updated = journey
                        updated.currentPhase = .today
                        appState.updateFinancialPlanningJourney(updated)
                        withAnimation(.spring(response: 0.35)) {
                            hasStartedPlanning = true
                        }
                    } label: {
                        HStack {
                            Text("Start Planning")
                                .font(.headline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .foregroundStyle(.white)
                        .background(AppTheme.accentGradient, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: Color.blue.opacity(0.35), radius: 10, x: 0, y: 5)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 28)
            .frame(maxWidth: 600, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func journeyOutlineRow(_ number: String, _ title: String, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(tint.opacity(0.12)).frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            Spacer()
            Text(number)
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Displayable Journey Goal Model
    private struct DisplayableJourneyGoal: Identifiable {
        let id: UUID
        let name: String
        let category: String
        let targetDate: Date
        let targetAmount: Double
        let currentSaved: Double
        let monthlySIP: Double
        let priority: Int
        let astraGoal: AstraGoal?
        let draftGoal: FinancialPlanningGoalDraft?

        var progress: Double {
            guard targetAmount > 0 else { return 0 }
            return min(1.0, max(0.0, currentSaved / targetAmount))
        }

        var remainingAmount: Double {
            max(0, targetAmount - currentSaved)
        }

        var yearsRemaining: Int {
            max(1, Calendar.current.dateComponents([.year], from: Date(), to: targetDate).year ?? 1)
        }
    }

    private var displayableGoals: [DisplayableJourneyGoal] {
        var result: [DisplayableJourneyGoal] = []
        var seenNames = Set<String>()
        var seenIDs = Set<UUID>()

        for (index, draft) in orderedGoalDrafts.enumerated() {
            let key = draft.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !seenNames.contains(key) else { continue }
            seenNames.insert(key)
            seenIDs.insert(draft.id)

            let matchedAstraGoal = goals.first {
                $0.id == draft.id || $0.goalName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key
            }
            if let matched = matchedAstraGoal {
                seenIDs.insert(matched.id)
            }

            let targetDate = draft.targetDate ?? matchedAstraGoal?.targetDate ?? Calendar.current.date(byAdding: .year, value: 3, to: Date())!
            let targetAmount = max(100_000, draft.targetAmount ?? matchedAstraGoal?.targetAmount ?? 1_000_000)
            let savedAmount = matchedAstraGoal.map { appState.totalCollected(for: $0.id) } ?? (draft.savedAmount ?? 0)

            let calcPlan = calculatedGoalPlans.first { $0.id == draft.id }
            let sip = calcPlan?.monthlySIP ?? calculateRequiredSIP(targetAmount: targetAmount, targetDate: targetDate)

            result.append(DisplayableJourneyGoal(
                id: draft.id,
                name: draft.name,
                category: draft.category.isEmpty ? "General" : draft.category,
                targetDate: targetDate,
                targetAmount: targetAmount,
                currentSaved: savedAmount,
                monthlySIP: sip,
                priority: index + 1,
                astraGoal: matchedAstraGoal,
                draftGoal: draft
            ))
        }

        for goal in goals {
            let key = goal.goalName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !seenNames.contains(key), !seenIDs.contains(goal.id) else { continue }
            seenNames.insert(key)
            seenIDs.insert(goal.id)

            let savedAmount = appState.totalCollected(for: goal.id)
            let sip = calculateRequiredSIP(targetAmount: goal.targetAmount, targetDate: goal.targetDate)

            result.append(DisplayableJourneyGoal(
                id: goal.id,
                name: goal.goalName,
                category: inferCategory(from: goal.goalName),
                targetDate: goal.targetDate,
                targetAmount: goal.targetAmount,
                currentSaved: savedAmount,
                monthlySIP: sip,
                priority: result.count + 1,
                astraGoal: goal,
                draftGoal: nil
            ))
        }

        return result.sorted { $0.targetDate < $1.targetDate }
    }

    private func calculateRequiredSIP(targetAmount: Double, targetDate: Date) -> Double {
        let months = max(1, Calendar.current.dateComponents([.month], from: Date(), to: targetDate).month ?? 36)
        let years = Double(months) / 12.0
        let inflationRate = journey.assumptions.inflationRate ?? 0.06
        let futureCost = targetAmount * pow(1 + inflationRate, years)
        let annualRate: Double = months < 36 ? 0.07 : (months < 84 ? 0.10 : (journey.assumptions.investmentReturnRate ?? 0.11))
        let monthlyRate = annualRate / 12.0
        guard monthlyRate > 0 else { return futureCost / Double(months) }
        return (futureCost * monthlyRate) / (pow(1 + monthlyRate, Double(months)) - 1)
    }

    private func inferCategory(from name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("retire") { return "Retirement" }
        if lower.contains("home") || lower.contains("house") { return "Home" }
        if lower.contains("car") || lower.contains("vehicle") { return "Vehicle" }
        if lower.contains("edu") { return "Education" }
        if lower.contains("travel") || lower.contains("vacation") { return "Travel" }
        if lower.contains("marri") || lower.contains("wedding") { return "Marriage" }
        if lower.contains("child") { return "Children" }
        if lower.contains("wealth") { return "Build Wealth" }
        if lower.contains("emerg") { return "Emergency" }
        if lower.contains("business") { return "Business" }
        return "General"
    }

    private func iconForCategory(_ category: String) -> String {
        let lower = category.lowercased()
        if lower.contains("retire") { return "person.2.fill" }
        if lower.contains("home") || lower.contains("house") { return "house.fill" }
        if lower.contains("car") || lower.contains("vehicle") { return "car.fill" }
        if lower.contains("edu") { return "book.fill" }
        if lower.contains("travel") || lower.contains("vacation") { return "airplane" }
        if lower.contains("marri") || lower.contains("wedding") { return "heart.fill" }
        if lower.contains("child") { return "figure.2.and.child.holdinghands" }
        if lower.contains("wealth") { return "chart.line.uptrend.xyaxis" }
        if lower.contains("emerg") { return "shield.fill" }
        if lower.contains("business") { return "briefcase.fill" }
        return "target"
    }

    private func colorForCategory(_ category: String) -> Color {
        let lower = category.lowercased()
        if lower.contains("retire") { return .purple }
        if lower.contains("home") || lower.contains("house") { return .green }
        if lower.contains("car") || lower.contains("vehicle") { return .orange }
        if lower.contains("edu") { return .blue }
        if lower.contains("travel") || lower.contains("vacation") { return .cyan }
        if lower.contains("marri") || lower.contains("wedding") { return .pink }
        if lower.contains("child") { return .orange }
        if lower.contains("wealth") { return .indigo }
        if lower.contains("emerg") { return .yellow }
        if lower.contains("business") { return .teal }
        return .blue
    }

    private var journeyTotalTargetAmount: Double {
        displayableGoals.reduce(0) { $0 + $1.targetAmount }
    }

    private var journeyTotalSavedAmount: Double {
        displayableGoals.reduce(0) { $0 + $1.currentSaved }
    }

    private var journeyTotalMonthlySIP: Double {
        displayableGoals.reduce(0) { $0 + $1.monthlySIP }
    }

    private func investmentPaceForecast(for goal: DisplayableJourneyGoal) -> JourneyInvestmentPaceForecast {
        let linked = appState.investments(for: goal.id).filter { $0.status != .withdrawn }
        let linkedInvested = linked.reduce(0.0) { $0 + $1.totalInvestedAmount }
        let linkedValue = linked.reduce(0.0) { $0 + $1.currentValue }
        let matureInvestments = linked.filter { $0.tenureInYears >= 0.5 && $0.totalInvestedAmount > 0 }
        let matureWeight = matureInvestments.reduce(0.0) { $0 + $1.totalInvestedAmount }
        let actualRate: Double? = matureWeight > 0
            ? matureInvestments.reduce(0.0) { $0 + $1.expectedAnnualRate * $1.totalInvestedAmount } / matureWeight
            : nil
        let expectedRate = max(-0.99, selectedBasketAnnualReturn)
        let targetCorpus = calculatedGoalPlans.first(where: { $0.id == goal.id })?.inflationAdjustedAmount ?? goal.targetAmount
        let inflationRate = calculatedGoalPlans.first(where: { $0.id == goal.id })?.inflationRate
            ?? goal.draftGoal?.customInflationRate
            ?? journey.assumptions.inflationRate
            ?? 0.06
        let incomeGrowth = max(-0.99, journey.assumptions.incomeGrowthRate ?? 0.05)
        let linkedSIP = linked.filter { $0.mode == .sip }.reduce(0.0) { $0 + $1.investmentAmount }
        let monthlyContribution = linkedSIP > 0 ? linkedSIP : goal.monthlySIP
        let monthsToTargetDate = max(0, Calendar.current.dateComponents([.month], from: Date(), to: goal.targetDate).month ?? 0)
        let expectedValue = projectedGoalValue(
            startingBalance: goal.currentSaved,
            monthlyContribution: monthlyContribution,
            annualReturn: expectedRate,
            incomeGrowth: incomeGrowth,
            months: monthsToTargetDate
        )
        let actualValue = actualRate.map {
            projectedGoalValue(
                startingBalance: goal.currentSaved,
                monthlyContribution: monthlyContribution,
                annualReturn: $0,
                incomeGrowth: incomeGrowth,
                months: monthsToTargetDate
            )
        }
        let expectedDate = projectedGoalCompletionDate(
            goal: goal,
            startingBalance: goal.currentSaved,
            monthlyContribution: monthlyContribution,
            annualReturn: expectedRate,
            incomeGrowth: incomeGrowth,
            targetCorpus: targetCorpus,
            inflationRate: inflationRate
        )
        let actualDate = actualRate.flatMap {
            projectedGoalCompletionDate(
                goal: goal,
                startingBalance: goal.currentSaved,
                monthlyContribution: monthlyContribution,
                annualReturn: $0,
                incomeGrowth: incomeGrowth,
                targetCorpus: targetCorpus,
                inflationRate: inflationRate
            )
        }
        return JourneyInvestmentPaceForecast(
            linkedInvested: linkedInvested,
            linkedCurrentValue: linkedValue,
            expectedAnnualRate: expectedRate,
            actualAnnualRate: actualRate,
            expectedValueAtTargetDate: expectedValue,
            actualValueAtTargetDate: actualValue,
            expectedCompletionDate: expectedDate,
            actualCompletionDate: actualDate
        )
    }

    private func projectedGoalValue(
        startingBalance: Double,
        monthlyContribution: Double,
        annualReturn: Double,
        incomeGrowth: Double,
        months: Int
    ) -> Double {
        guard months > 0 else { return max(0, startingBalance) }
        let monthlyRate = pow(max(0.01, 1 + annualReturn), 1.0 / 12.0) - 1
        var balance = max(0, startingBalance)
        for month in 1...months {
            let steppedContribution = max(0, monthlyContribution) * pow(1 + incomeGrowth, Double((month - 1) / 12))
            balance = max(0, balance * (1 + monthlyRate) + steppedContribution)
        }
        return balance.isFinite ? balance : 0
    }

    private func projectedGoalCompletionDate(
        goal: DisplayableJourneyGoal,
        startingBalance: Double,
        monthlyContribution: Double,
        annualReturn: Double,
        incomeGrowth: Double,
        targetCorpus: Double,
        inflationRate: Double
    ) -> Date? {
        let today = Date()
        let targetMonths = max(0, Calendar.current.dateComponents([.month], from: today, to: goal.targetDate).month ?? 0)
        var balance = max(0, startingBalance)
        let monthlyRate = pow(max(0.01, 1 + annualReturn), 1.0 / 12.0) - 1
        if balance >= targetCorpus { return today }

        for month in 1...1_200 {
            let steppedContribution = max(0, monthlyContribution) * pow(1 + incomeGrowth, Double((month - 1) / 12))
            balance = max(0, balance * (1 + monthlyRate) + steppedContribution)
            let delayYears = Double(max(0, month - targetMonths)) / 12
            let requiredTarget = targetCorpus * pow(1 + inflationRate, delayYears)
            if balance >= requiredTarget {
                return Calendar.current.date(byAdding: .month, value: month, to: today)
            }
        }
        return nil
    }

    private var journeyProgressRatio: Double {
        guard journeyTotalTargetAmount > 0 else { return 0 }
        return min(1.0, max(0.0, journeyTotalSavedAmount / journeyTotalTargetAmount))
    }

    private enum OverallJourneyStatus {
        case onTrack
        case needsAttention
        case planNeedsAdjustment

        var title: String {
            switch self {
            case .onTrack: return "On track"
            case .needsAttention: return "Needs attention"
            case .planNeedsAdjustment: return "Plan needs adjustment"
            }
        }

        var color: Color {
            switch self {
            case .onTrack: return .green
            case .needsAttention: return .orange
            case .planNeedsAdjustment: return .red
            }
        }

        var icon: String {
            switch self {
            case .onTrack: return "checkmark.seal.fill"
            case .needsAttention: return "exclamationmark.triangle.fill"
            case .planNeedsAdjustment: return "exclamationmark.octagon.fill"
            }
        }
    }

    private var overallJourneyStatus: (status: OverallJourneyStatus, explanation: String) {
        let totalNeeded = journeyTotalMonthlySIP
        let surplus = availableMonthlyCapacity

        if displayableGoals.isEmpty {
            return (.onTrack, "No goals mapped yet. Tap + to connect your life goals.")
        }
        if surplus <= 0 {
            return (.planNeedsAdjustment, "Zero monthly surplus available. Review expenses or obligations.")
        }
        if totalNeeded <= surplus {
            let buffer = surplus - totalNeeded
            return (.onTrack, "Monthly surplus covers 100% of required contributions with \(buffer.toCurrency())/mo buffer.")
        }
        let deficit = totalNeeded - surplus
        if deficit <= surplus * 0.4 {
            return (.needsAttention, "Monthly shortfall of \(deficit.toCurrency())/mo across active goals. Consider prioritizing key milestones.")
        }
        return (.planNeedsAdjustment, "Required SIP of \(totalNeeded.toCurrency())/mo exceeds surplus by \(deficit.toCurrency())/mo. Plan adjustment recommended.")
    }

    private func goalStatus(for goal: DisplayableJourneyGoal) -> (title: String, color: Color, icon: String) {
        if goal.currentSaved >= goal.targetAmount && goal.targetAmount > 0 {
            return ("Fully funded", .green, "checkmark.circle.fill")
        }
        let now = Date()
        if goal.targetDate <= now {
            return ("Deadline reached", .red, "clock.badge.exclamationmark.fill")
        }
        let monthsRemaining = max(1, Calendar.current.dateComponents([.month], from: now, to: goal.targetDate).month ?? 1)
        if monthsRemaining <= 6 && goal.currentSaved < goal.targetAmount * 0.5 {
            return ("Deadline at risk", .red, "exclamationmark.triangle.fill")
        }
        if availableMonthlyCapacity < goal.monthlySIP {
            return ("Contribution needed", .orange, "arrow.up.circle.fill")
        }
        return ("On track", .green, "checkmark.seal.fill")
    }

    private func deleteJourneyGoal(_ goal: DisplayableJourneyGoal) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if let astraGoal = goal.astraGoal {
            appState.deleteGoal(astraGoal)
        } else if let matching = goals.first(where: { $0.id == goal.id || $0.goalName.localizedCaseInsensitiveCompare(goal.name) == .orderedSame }) {
            appState.deleteGoal(matching)
        }

        var updatedJourney = journey
        updatedJourney.goalDrafts.removeAll { $0.id == goal.id || $0.name.localizedCaseInsensitiveCompare(goal.name) == .orderedSame }
        updatedJourney.goalPriorityIDs.removeAll { $0 == goal.id }
        appState.updateFinancialPlanningJourney(updatedJourney)
        chosenPlanIndex.removeValue(forKey: goal.id)
    }

    private func resetCompleteJourney() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        var empty = FinancialPlanningJourney()
        empty.currentPhase = .today
        appState.updateFinancialPlanningJourney(empty)
        withAnimation(.spring(response: 0.35)) {
            hasStartedPlanning = false
        }
    }

    private func deleteCompleteFinancialPlan() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        appState.deleteFinancialPlanAndJourney()
        chosenPlanIndex.removeAll()
        withAnimation(.spring(response: 0.35)) {
            hasStartedPlanning = false
        }
    }

    // MARK: - Redesigned Financial Journey Overview
    private var savedJourneyOverview: some View {
        VStack(alignment: .leading, spacing: 22) {
            journeyHeroSection
            journeyFinancialSummary
            journeyTimelineSection
            journeyAnalyticsSection
            journeyBottomActions
        }
    }

    // MARK: - 1. Hero Section
    private var journeyHeroSection: some View {
        let status = overallJourneyStatus
        return VStack(alignment: .leading, spacing: 14) {
            // Eyebrow and Status Badge Row
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    Image(systemName: "map.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                    Text("FINANCIAL ROADMAP")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.08), in: Capsule())

                Spacer()

                HStack(spacing: 5) {
                    Image(systemName: status.status.icon)
                        .font(.system(size: 10, weight: .bold))
                    Text(status.status.title)
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(status.status.color)
                .background(status.status.color.opacity(0.12), in: Capsule())
            }

            // Headline & Subtitle
            VStack(alignment: .leading, spacing: 5) {
                Text("Your Financial Future, Connected.")
                    .font(.system(size: 23, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("See how today's financial decisions bring your life goals closer.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Status Callout Banner
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: status.status == .onTrack ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(status.status.color)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(status.status == .onTrack ? "Plan Feasibility Confirmed" : "Contribution Gap Detected")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(status.status.color)
                    Text(status.explanation)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(status.status.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(status.status.color.opacity(0.15), lineWidth: 1)
            )
        }
        .padding(18)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
    }

    // MARK: - 2. Combined Financial Summary Card
    private var journeyFinancialSummary: some View {
        let income = max(1.0, position.monthlyIncome ?? 0)
        let expenses = position.monthlyExpenses ?? 0
        let surplus = max(0.0, availableMonthlyCapacity)
        let expenseRatio = min(1.0, expenses / income)
        let surplusRatio = min(1.0, surplus / income)

        return VStack(alignment: .leading, spacing: 14) {
            // Card Title Header
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "wallet.pass.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("Monthly Cash Flow & Surplus")
                        .font(.subheadline.weight(.bold))
                }
                Spacer()
            }

            // Top Row: 3 Primary Cash Flow Metric Columns
            HStack(spacing: 8) {
                summaryPrimaryMetricBox(
                    title: "Monthly Income",
                    amount: position.monthlyIncome,
                    icon: "arrow.down.left",
                    tint: .green
                )
                summaryPrimaryMetricBox(
                    title: "Monthly Expenses",
                    amount: position.monthlyExpenses,
                    icon: "arrow.up.right",
                    tint: .orange
                )
                summaryPrimaryMetricBox(
                    title: "Available Surplus",
                    amount: availableMonthlyCapacity,
                    icon: "sparkles",
                    tint: .blue
                )
            }

            // Visual Cash Flow Proportion Bar
            VStack(spacing: 5) {
                GeometryReader { geo in
                    let w = geo.size.width
                    let expW = min(w, max(4, w * CGFloat(expenseRatio)))
                    let surpW = min(max(0, w - expW), max(0, w * CGFloat(surplusRatio)))
                    HStack(spacing: 2) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.orange)
                            .frame(width: max(4, expW - (surpW > 4 ? 2 : 0)))
                        if surpW > 4 {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(Color.blue)
                                .frame(width: surpW)
                        }
                    }
                }
                .frame(height: 6)
                .clipShape(Capsule())

                HStack {
                    HStack(spacing: 4) {
                        Circle().fill(Color.orange).frame(width: 5, height: 5)
                        Text(String(format: "%.0f%% Expenses", expenseRatio * 100))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        Circle().fill(Color.blue).frame(width: 5, height: 5)
                        Text(String(format: "%.0f%% Available Surplus", surplusRatio * 100))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)

            Divider().opacity(0.5)

            // Bottom Row: 3 Secondary Goal Targets
            HStack(spacing: 8) {
                summarySecondaryMetric(
                    icon: "target",
                    tint: .blue,
                    title: "Active Goals",
                    primary: "\(displayableGoals.count)",
                    secondary: "\(displayableGoals.filter { goalStatus(for: $0).title == "On track" }.count) on track"
                )
                summarySecondaryMetric(
                    icon: "flag.checkered",
                    tint: .purple,
                    title: "Total Target",
                    primary: journeyTotalTargetAmount.toCurrency(compact: true),
                    secondary: "Combined goals"
                )
                summarySecondaryMetric(
                    icon: "chart.line.uptrend.xyaxis",
                    tint: .green,
                    title: "Journey Progress",
                    primary: String(format: "%.0f%%", journeyProgressRatio * 100),
                    secondary: "\(journeyTotalSavedAmount.toCurrency(compact: true)) saved"
                )
            }
        }
        .padding(18)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
    }

    private func summaryPrimaryMetricBox(title: String, amount: Double?, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(amount?.toCurrency(compact: true) ?? "—")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func summarySecondaryMetric(icon: String, tint: Color, title: String, primary: String, secondary: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(primary)
                .font(.headline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(secondary)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 3. Complete Journey Timeline
    private var journeyTimelineSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Section Header
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Your Journey at a Glance")
                        .font(.title3.weight(.bold))
                    Spacer()
                    Text("\(displayableGoals.count) Goal\(displayableGoals.count == 1 ? "" : "s")")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Text("Every goal has a place in your financial timeline. Here's how your plans work together.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if displayableGoals.isEmpty {
                emptyTimelinePlaceholder
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(displayableGoals.enumerated()), id: \.element.id) { index, goal in
                        let isLast = index == displayableGoals.count - 1
                        timelineGoalRow(goal: goal, isLast: isLast)
                    }
                }
            }
        }
    }

    private func timelineGoalRow(goal: DisplayableJourneyGoal, isLast: Bool) -> some View {
        let status = goalStatus(for: goal)
        let color = colorForCategory(goal.category)
        let icon = iconForCategory(goal.category)
        let sameYearGoals = displayableGoals.filter {
            $0.id != goal.id && Calendar.current.isDate($0.targetDate, equalTo: goal.targetDate, toGranularity: .year)
        }

        return HStack(alignment: .top, spacing: 12) {
            // Left Spine (Track & Node)
            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(color.opacity(0.15))
                        .frame(width: 38, height: 38)
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(color)
                }
                if !isLast {
                    Rectangle()
                        .fill(LinearGradient(
                            colors: [color.opacity(0.4), Color.primary.opacity(0.1)],
                            startPoint: .top,
                            endPoint: .bottom
                        ))
                        .frame(width: 2)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 4)
                }
            }

            // Right Milestone Card
            VStack(alignment: .leading, spacing: 10) {
                // Top Row: Date Pill, Status Pill & Menu
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "calendar")
                            .font(.system(size: 9))
                        Text(goal.targetDate.formatted(.dateTime.year().month()))
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())

                    Spacer()

                    HStack(spacing: 3) {
                        Image(systemName: status.icon)
                            .font(.system(size: 9, weight: .bold))
                        Text(status.title)
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(status.color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(status.color.opacity(0.1), in: Capsule())

                    Menu {
                        if let draft = goal.draftGoal {
                            Button {
                                editingGoalDraft = draft
                            } label: {
                                Label("Edit Goal", systemImage: "pencil")
                            }
                        }
                        Button(role: .destructive) {
                            goalToDelete = goal
                            showDeleteGoalConfirmation = true
                        } label: {
                            Label("Remove Goal", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                }

                // Goal Title & Years Remaining
                VStack(alignment: .leading, spacing: 1) {
                    Text(goal.name)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("Target deadline in \(goal.yearsRemaining) year\(goal.yearsRemaining == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                // Target vs Saved Row
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Target Amount")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(goal.targetAmount.toCurrency())
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Current Saved")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(goal.currentSaved.toCurrency())
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(goal.currentSaved > 0 ? .green : .secondary)
                    }
                }

                // Styled Progress Bar
                VStack(spacing: 3) {
                    GeometryReader { geo in
                        let w = geo.size.width
                        let progressW = min(w, max(4, w * CGFloat(min(1.0, goal.progress))))
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule()
                                .fill(color)
                                .frame(width: progressW)
                        }
                    }
                    .frame(height: 6)
                    .clipShape(Capsule())

                    HStack {
                        Text(String(format: "%.0f%% saved", goal.progress * 100))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(goal.remainingAmount > 0 ? "\(goal.remainingAmount.toCurrency(compact: true)) to go" : "Completed")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                }

                // Bottom Row: Monthly SIP & Priority
                HStack {
                    HStack(spacing: 4) {
                        Text("Required SIP:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(goal.monthlySIP.toCurrency() + "/mo")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Spacer()

                    Text("Priority \(goal.priority)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }

                journeyInvestmentPaceCard(for: goal)

                // Shared Funding Window Warning
                if !sameYearGoals.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 10))
                        Text("Shares funding window with \(sameYearGoals.first?.name ?? "concurrent goal")")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(14)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.primary.opacity(0.06), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.02), radius: 6, x: 0, y: 2)
            .padding(.bottom, isLast ? 0 : 16)
        }
    }

    private func journeyInvestmentPaceCard(for goal: DisplayableJourneyGoal) -> some View {
        let forecast = investmentPaceForecast(for: goal)
        return VStack(alignment: .leading, spacing: 7) {
            Label("Investment pace", systemImage: "chart.line.uptrend.xyaxis")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.accentColor)

            if forecast.linkedInvested > 0 || forecast.linkedCurrentValue > 0 {
                HStack {
                    Text("Linked investments")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(forecast.linkedInvested.toCurrency()) invested → \(forecast.linkedCurrentValue.toCurrency()) now")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 10))
            } else {
                Text("No linked investment yet; the estimates below use the planned monthly contribution.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Expected value by target date (\(Int(forecast.expectedAnnualRate * 100))%/yr)")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(forecast.expectedValueAtTargetDate.toCurrency(compact: true))
                    .fontWeight(.bold)
                    .foregroundStyle(Color.accentColor)
            }
            .font(.system(size: 10))

            if let actualRate = forecast.actualAnnualRate {
                HStack {
                    Text("Current fund pace (annualized)")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(actualRate * 100, specifier: "%.1f")%/yr")
                        .fontWeight(.semibold)
                }
                .font(.system(size: 10))

                if let actualValue = forecast.actualValueAtTargetDate {
                    HStack {
                        Text("Value by target date at current pace")
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 6)
                        Text(actualValue.toCurrency(compact: true))
                            .fontWeight(.bold)
                    }
                    .font(.system(size: 10))
                }

                if let difference = forecast.completionDifferenceDays {
                    let paceText = difference > 0
                        ? "About \(difference) days earlier than expected"
                        : difference < 0
                            ? "About \(abs(difference)) days later than expected"
                            : "On the expected completion pace"
                    Text(paceText)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(difference >= 0 ? Color.green : Color.orange)
                }
            } else if !appState.investments(for: goal.id).isEmpty {
                Text("Fund pace comparison will be available after 6 months of linked performance data.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            if let expectedDate = forecast.expectedCompletionDate {
                Text("Expected completion: \(expectedDate.formatted(date: .abbreviated, time: .omitted))")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.primary)
            } else {
                Text("At the current contribution pace, the target is not reached within 100 years.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.055), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyTimelinePlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "map")
                .font(.system(size: 32))
                .foregroundStyle(Color.accentColor.opacity(0.8))
            Text("No goals mapped yet")
                .font(.subheadline.weight(.bold))
            Text("Tap the plus button above to add goals to your financial journey.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    // MARK: - 4. Journey Analytics & Charts Section
    private var journeyAnalyticsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "chart.xyaxis.line")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text("Financial Journey Analytics")
                        .font(.title3.weight(.bold))
                }
                Spacer()
            }

            // Clean Segmented Picker (Never Truncates!)
            Picker("Analytics", selection: $selectedAnalyticsTab) {
                Text("Allocation").tag(0)
                Text("Cash Flow").tag(1)
                Text("Growth").tag(2)
            }
            .pickerStyle(.segmented)

            // Dynamic Chart Surface
            switch selectedAnalyticsTab {
            case 0:
                goalFundingChartView
            case 1:
                monthlySurplusChartView
            default:
                longTermGrowthChartView
            }
        }
        .padding(18)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 8, x: 0, y: 3)
    }

    // Chart 1: Goal Funding Allocation
    private var goalFundingChartView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Goal Funding Allocation")
                        .font(.subheadline.weight(.bold))
                    Text("Total combined target: \(journeyTotalTargetAmount.toCurrency())")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.0f%% Funded", journeyProgressRatio * 100))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Color.green.opacity(0.12), in: Capsule())
            }

            if displayableGoals.isEmpty {
                emptyChartPlaceholder("No goals available to visualize allocation.")
            } else {
                HStack(spacing: 16) {
                    ZStack {
                        Chart(displayableGoals) { goal in
                            SectorMark(
                                angle: .value("Target", goal.targetAmount),
                                innerRadius: .ratio(0.64),
                                angularInset: 2
                            )
                            .cornerRadius(4)
                            .foregroundStyle(colorForCategory(goal.category))
                        }
                        .frame(width: 135, height: 135)

                        VStack(spacing: 1) {
                            Text(journeyTotalTargetAmount.toCurrency(compact: true))
                                .font(.subheadline.weight(.bold))
                            Text("Total Target")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Legend Column
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(displayableGoals.prefix(4)) { goal in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(colorForCategory(goal.category))
                                    .frame(width: 8, height: 8)
                                Text(goal.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.0f%%", goal.progress * 100))
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(colorForCategory(goal.category))
                            }
                        }
                    }
                }

                Divider().opacity(0.5)

                // Breakdown list per goal
                VStack(spacing: 10) {
                    ForEach(displayableGoals) { goal in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(goal.name)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text("\(goal.currentSaved.toCurrency()) / \(goal.targetAmount.toCurrency())")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }

                            GeometryReader { geo in
                                let w = geo.size.width
                                let progressW = min(w, max(4, w * CGFloat(min(1.0, goal.progress))))
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.06))
                                    Capsule()
                                        .fill(colorForCategory(goal.category))
                                        .frame(width: progressW)
                                }
                            }
                            .frame(height: 4)
                            .clipShape(Capsule())
                        }
                    }
                }
            }
        }
    }

    // Chart 2: Monthly Surplus & Contributions
    private var monthlySurplusChartView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Monthly Surplus vs Required SIPs")
                    .font(.subheadline.weight(.bold))
                Text("Compares your surplus against required monthly goal contributions.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            let surplus = availableMonthlyCapacity
            let needed = journeyTotalMonthlySIP
            let isSurplusEnough = surplus >= needed
            let diff = abs(surplus - needed)

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Circle().fill(Color.blue).frame(width: 6, height: 6)
                        Text("Available Surplus")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(surplus.toCurrency())
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.blue)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Circle().fill(isSurplusEnough ? Color.green : Color.red).frame(width: 6, height: 6)
                        Text("Required SIP")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(needed.toCurrency())
                        .font(.headline.weight(.bold))
                        .foregroundStyle(isSurplusEnough ? Color.green : Color.red)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background((isSurplusEnough ? Color.green : Color.red).opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            // Cash-flow visualization bar
            GeometryReader { geo in
                let labelW: CGFloat = 52
                let spacing: CGFloat = 8
                let trackW = max(20, geo.size.width - labelW - spacing)
                let maxVal = max(surplus, needed, 1000)
                let surplusW = min(trackW, max(8, trackW * CGFloat(surplus / maxVal)))
                let neededW = min(trackW, max(8, trackW * CGFloat(needed / maxVal)))

                VStack(spacing: 8) {
                    HStack(spacing: spacing) {
                        Text("Surplus")
                            .font(.caption2.weight(.medium))
                            .frame(width: labelW, alignment: .leading)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.blue.opacity(0.12))
                            Capsule().fill(Color.blue).frame(width: surplusW)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(Capsule())
                    }
                    HStack(spacing: spacing) {
                        Text("Needed")
                            .font(.caption2.weight(.medium))
                            .frame(width: labelW, alignment: .leading)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.08))
                            Capsule().fill(isSurplusEnough ? Color.green : Color.red).frame(width: neededW)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(Capsule())
                    }
                }
            }
            .frame(height: 52)

            // Feasibility note
            HStack(spacing: 8) {
                Image(systemName: isSurplusEnough ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isSurplusEnough ? .green : .red)
                Text(isSurplusEnough
                    ? "Safe funding buffer: \(diff.toCurrency())/mo remaining after covering all goals."
                    : "Funding shortfall: \(diff.toCurrency())/mo needed. Prioritize key goals or extend deadlines.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((isSurplusEnough ? Color.green : Color.red).opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // Chart 3: Long-Term Financial Projection
    private var longTermGrowthChartView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Projected Wealth Accumulation")
                    .font(.subheadline.weight(.bold))
                Text("Hypothetical accumulation toward upcoming milestones.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Picker("Scenario", selection: $selectedGrowthScenario) {
                Text("Conservative").tag(0)
                Text("Moderate").tag(1)
                Text("Optimistic").tag(2)
            }
            .pickerStyle(.segmented)

            let points = projectionPoints
            if points.isEmpty {
                emptyChartPlaceholder("Add goals to simulate long-term portfolio growth.")
            } else {
                Chart {
                    ForEach(points) { pt in
                        AreaMark(
                            x: .value("Year", pt.calendarYear),
                            y: .value("Wealth", pt.projectedWealth)
                        )
                        .foregroundStyle(LinearGradient(
                            colors: [Color.blue.opacity(0.24), Color.blue.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        ))

                        LineMark(
                            x: .value("Year", pt.calendarYear),
                            y: .value("Wealth", pt.projectedWealth)
                        )
                        .foregroundStyle(Color.blue)
                        .lineStyle(StrokeStyle(lineWidth: 2.5))
                    }

                    ForEach(milestonePoints) { ms in
                        let currentYear = Calendar.current.component(.year, from: Date())
                        PointMark(
                            x: .value("Year", currentYear + ms.year),
                            y: .value("Target", ms.targetAmount)
                        )
                        .foregroundStyle(Color.orange)
                        .symbolSize(45)
                    }
                }
                .frame(height: 160)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { val in
                        AxisGridLine()
                        AxisValueLabel {
                            if let intVal = val.as(Int.self) {
                                Text("\(intVal)")
                                    .font(.system(size: 10))
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { val in
                        AxisGridLine()
                        AxisValueLabel {
                            if let doubleVal = val.as(Double.self) {
                                Text(doubleVal.toCurrency(compact: true))
                                    .font(.system(size: 9))
                            }
                        }
                    }
                }

                HStack(spacing: 14) {
                    HStack(spacing: 5) {
                        Rectangle().fill(Color.blue).frame(width: 12, height: 2)
                        Text("Projected Wealth")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    HStack(spacing: 5) {
                        Circle().fill(Color.orange).frame(width: 6, height: 6)
                        Text("Goal Milestone")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Illustrative projections based on selected return scenario and regular monthly investment. Returns are market-dependent and not guaranteed.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineSpacing(1.5)
            }
        }
    }

    private func emptyChartPlaceholder(_ message: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.bar.xaxis")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private var growthScenarioRate: Double {
        switch selectedGrowthScenario {
        case 0: return 0.075
        case 2: return 0.135
        default: return journey.assumptions.investmentReturnRate ?? 0.105
        }
    }

    private var projectionHorizonYears: Int {
        let maxGoalYears = displayableGoals.map(\.yearsRemaining).max() ?? 5
        return max(5, min(25, maxGoalYears + 2))
    }

    private struct JourneyProjectionPoint: Identifiable {
        let id = UUID()
        let year: Int
        let calendarYear: Int
        let projectedWealth: Double
    }

    private struct JourneyMilestonePoint: Identifiable {
        let id = UUID()
        let year: Int
        let targetAmount: Double
        let goalName: String
    }

    private var projectionPoints: [JourneyProjectionPoint] {
        let r = growthScenarioRate
        let monthlyRate = r / 12.0
        let monthlySIP = min(availableMonthlyCapacity, journeyTotalMonthlySIP)
        let initialSavings = journeyTotalSavedAmount
        let currentYear = Calendar.current.component(.year, from: Date())

        var points: [JourneyProjectionPoint] = []
        for y in 0...projectionHorizonYears {
            let months = Double(y * 12)
            let futureFromInitial = initialSavings * pow(1 + r, Double(y))
            let futureFromSIP: Double = {
                guard monthlyRate > 0, months > 0 else { return monthlySIP * months }
                return (monthlySIP * (pow(1 + monthlyRate, months) - 1)) / monthlyRate
            }()
            let total = futureFromInitial + futureFromSIP
            points.append(JourneyProjectionPoint(
                year: y,
                calendarYear: currentYear + y,
                projectedWealth: total
            ))
        }
        return points
    }

    private var milestonePoints: [JourneyMilestonePoint] {
        displayableGoals.map { goal in
            JourneyMilestonePoint(
                year: goal.yearsRemaining,
                targetAmount: goal.targetAmount,
                goalName: goal.name
            )
        }
    }

    // MARK: - 5. Bottom Actions & Journey Management
    private var journeyBottomActions: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.35)) {
                    hasStartedPlanning = true
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                    Text("Review & Adjust Journey")
                }
                .font(.headline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .foregroundStyle(.white)
                .background(AppTheme.accentGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.blue.opacity(0.25), radius: 8, x: 0, y: 4)
            }
            .buttonStyle(.plain)

            Button {
                showPlanGoalSelection = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                    Text("Plan a Specific Goal Now")
                }
                .font(.headline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .foregroundStyle(Color.accentColor)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)

            // Delete Plan Completely & Start Fresh
            Button(role: .destructive) {
                showDeleteCompletePlanConfirmation = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Delete Plan Completely & Start Fresh")
                        .font(.system(size: 15, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .foregroundStyle(.red)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.red.opacity(0.2), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .padding(.top, 4)

            // Reset Journey Drafts Secondary Action
            Button {
                showResetJourneyConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise")
                    Text("Reset Journey Assumptions & Drafts")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 8)
    }

    // MARK: - Phase Content Switcher
    @ViewBuilder private var phaseContent: some View {
        switch phase {
        case .today: todayContent
        case .future: futureContent
        case .timeline: timelineContent
        case .impact: impactContent
        case .priorities: prioritiesContent
        case .simulation, .strategy: actionsContent
        case .actions: actionsContent
        }
    }

    // MARK: - STEP 1: Today / Where you stand today
    private var todayContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Health Score Hero Card
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(AppTheme.cardBackground)
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(Color.primary.opacity(0.06), lineWidth: 1)
                    }

                HStack(spacing: 16) {
                    let score = profile?.monthlyHealthAssessments.max(by: { $0.date < $1.date })?.score ?? 78
                    ZStack {
                        Circle()
                            .stroke(Color.green.opacity(0.2), lineWidth: 8)
                            .frame(width: 68, height: 68)
                        Circle()
                            .trim(from: 0, to: CGFloat(score) / 100.0)
                            .stroke(Color.green, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .frame(width: 68, height: 68)
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: 0) {
                            Text("\(score)")
                                .font(.system(size: 20, weight: .bold, design: .rounded))
                            Text("/100")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Financial Health Baseline")
                            .font(.headline.weight(.bold))
                        if let months = position.emergencyMonths {
                            Text("Emergency Buffer: \(months.formatted(.number.precision(.fractionLength(1)))) months covered")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("Emergency reserve target: 6 months of expenses")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(16)
            }

            financialContextCard

            // Monthly Cash Flow Card
            journeySection("Monthly Cash Flow", icon: "banknote.fill", tint: .green) {
                HStack(spacing: 8) {
                    cashFlowCard("Income", position.monthlyIncome, .green)
                    cashFlowCard("Expenses", position.monthlyExpenses, .orange)
                    cashFlowCard("Surplus", position.monthlySurplus, .blue)
                }

                if let rate = position.savingRate {
                    HStack {
                        Text("Current Savings Rate")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(rate.formatted(.percent.precision(.fractionLength(0))))
                            .font(.caption.weight(.bold))
                            .foregroundStyle(rate >= 0.2 ? Color.green : Color.orange)
                    }
                    .padding(.top, 4)
                }
            }

            // Key Financial Pillars
            journeySection("Financial Position Summary", icon: "chart.bar.fill", tint: .purple) {
                positionRow("Investments recorded", value: position.investments?.toCurrency())
                positionRow("Monthly investment (SIP)", value: position.monthlyInvestmentContribution?.toCurrency())
                positionRow("Total outstanding loans", value: position.debt?.toCurrency())
                positionRow("Monthly EMI payments", value: position.monthlyDebtPayments?.toCurrency())
                positionRow("Insurance sum assured", value: position.insuranceCoverage?.toCurrency())
            }

            // Quick profile completion
            journeySection("Update Stored Profile", icon: "person.crop.circle.badge.checkmark", tint: .blue) {
                Text("Your journey uses verified details from your AstraFi profile.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    profileLinkRow("Personal & Demographics", destination: AnyView(BasicInformationDetailView()), isDone: (profile?.basicDetails.age ?? 0) > 0)
                    profileLinkRow("Income & Monthly Expenses", destination: AnyView(FinancialProfileDetailView()), isDone: (position.monthlyIncome ?? 0) > 0)
                    profileLinkRow("Portfolio & Investments", destination: AnyView(FullInvestmentListView()), isDone: position.investments != nil)
                    profileLinkRow("Loans & Liabilities", destination: AnyView(LoanTrackerView()), isDone: position.debt != nil)
                    profileLinkRow("Insurance Policies", destination: AnyView(InsuranceListView()), isDone: position.insuranceCoverage != nil)
                }
            }
        }
    }

    private var financialContextCard: some View {
        let prompts = UnifiedFinancialContextEngine.reverificationPrompts(profile: profile, purpose: .generalPlanning)
        return journeySection("Your financial context", icon: "arrow.trianglehead.2.clockwise.rotate.90", tint: .blue) {
            Text("Plans use the income, spending, reserve, investments, loans and goals already saved in your profile. Updating a shared value refreshes future projections; previously saved snapshots keep their original assumptions.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                contextMetric("Gap to 6-mo reserve", value: unifiedContext.emergencyReserveGap.toCurrency(), tint: unifiedContext.emergencyReserveGap > 0 ? .orange : .green)
                contextMetric("Debt at 10%+", value: unifiedContext.highCostDebtAmount.toCurrency(), tint: unifiedContext.highCostDebtAmount > 0 ? .orange : .green)
                contextMetric("Upcoming goals", value: "\(unifiedContext.upcomingGoals.count)", tint: .blue)
            }

            if prompts.isEmpty {
                Label("No stored details need confirmation for this overview.", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Quick profile check")
                        .font(.subheadline.weight(.semibold))
                    ForEach(prompts) { prompt in
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Is \(prompt.domain.title.lowercased()) still \(prompt.currentValueDescription)?")
                                    .font(.caption.weight(.medium))
                                Text(prompt.reason).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button("Yes") { appState.confirmFinancialData(prompt.domain) }
                                .font(.caption.weight(.bold))
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.auraIndigo)
                            NavigationLink("Update") {
                                profileUpdateDestination(for: prompt.domain)
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }
                    Text("To change a value, use the profile links below; you do not need to repeat the full assessment.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
    }

    private func contextMetric(_ title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.caption.weight(.bold)).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private func profileUpdateDestination(for domain: FinancialDataDomain) -> some View {
        switch domain {
        case .income, .expenses, .cashReserve:
            FinancialProfileDetailView()
        case .investments:
            FullInvestmentListView()
        case .liabilities:
            LoanTrackerView()
        case .goals:
            GoalListView()
        case .household, .preferences:
            BasicInformationDetailView()
        }
    }

    private func cashFlowCard(_ title: String, _ amount: Double?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Text(amount?.toCurrency(compact: true) ?? "—")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
    }

    private func profileLinkRow(_ title: String, destination: AnyView, isDone: Bool) -> some View {
        NavigationLink {
            destination
        } label: {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(isDone ? "✓ Ready" : "＋ Add")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isDone ? Color.green : Color.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background((isDone ? Color.green : Color.orange).opacity(0.12), in: Capsule())
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: - STEP 2: Future / What do you want to achieve?
    private var futureContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Profile Mini-Capsule Bar (compact & neat)
            HStack(spacing: 8) {
                profilePill("person.fill", "\(profile?.basicDetails.age ?? 23) yrs")
                profilePill("heart.fill", profile?.basicDetails.maritalStatus.rawValue.capitalized ?? "Single")
                profilePill("person.2.fill", "\(profile?.basicDetails.adultDependents ?? 0) Adults")
                profilePill("figure.and.child.holdinghands", "\(profile?.basicDetails.childDependents ?? 0) Kids")
            }

            // Goals Selection
            journeySection("Select Your Goals", icon: "target", tint: .blue) {
                Text("Select goals to map. AstraFi automatically assigns intelligent default target dates and budgets according to priority.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                goalSelectionGrid

                // Custom Goal Field
                HStack(spacing: 8) {
                    TextField("＋ Add custom goal (e.g. Dream Vacation)", text: $customGoalName)
                        .font(.subheadline)
                        .padding(10)
                        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                        .submitLabel(.done)
                        .onSubmit(addCustomGoal)

                    Button("Add") {
                        addCustomGoal()
                    }
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(customGoalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.gray.opacity(0.2) : Color.blue, in: RoundedRectangle(cornerRadius: 12))
                    .foregroundStyle(.white)
                    .disabled(customGoalName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 4)
            }

            // Selected Goals Configurator (Interactive cards)
            if !journey.goalDrafts.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Configure Goals & Parameters")
                            .font(.headline.weight(.bold))
                        Spacer()
                        Text("Tap to edit defaults")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(journey.goalDrafts) { draft in
                        goalConfigurationCard(draft)
                    }
                }
            }

            // Priority reordering section
            if !priorityItems.isEmpty {
                journeySection("Goal Priority Order", icon: "arrow.up.arrow.down", tint: .orange) {
                    prioritiesContent
                }
            }
        }
    }

    private func profilePill(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.accentColor)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.09), in: Capsule())
    }

    private var goalSelectionGrid: some View {
        let options: [(name: String, icon: String, color: Color)] = [
            ("Marriage", "heart.fill", .pink),
            ("Children", "figure.2.and.child.holdinghands", .orange),
            ("Build Wealth", "chart.line.uptrend.xyaxis", .indigo),
            ("Education", "book.fill", .blue),
            ("Home", "house.fill", .green),
            ("Vehicle", "car.fill", .orange),
            ("Travel", "airplane", .cyan),
            ("Retirement", "leaf.fill", .purple),
            ("Family", "figure.2", .teal),
            ("Business Fund", "briefcase.fill", .teal)
        ]

        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
            ForEach(options, id: \.name) { opt in
                let isSelected = journey.goalDrafts.contains { $0.category == opt.name }
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    toggleGoalDraft(category: opt.name, name: opt.name)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : opt.icon)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isSelected ? opt.color : opt.color.opacity(0.8))
                        Text(opt.name)
                            .font(.subheadline.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(isSelected ? opt.color.opacity(0.12) : Color(UIColor.secondarySystemGroupedBackground))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(isSelected ? opt.color.opacity(0.4) : Color.clear, lineWidth: 1.5)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func goalConfigurationCard(_ draft: FinancialPlanningGoalDraft) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: goalIcon(for: draft.category))
                        .foregroundStyle(goalTint(for: draft.category))
                    Text(draft.name)
                        .font(.headline.weight(.bold))
                }
                Spacer()

                Menu {
                    Button("High Priority 🔥") { updateGoalDraft(draft.id) { $0.priority = 1 } }
                    Button("Medium Priority ⚡️") { updateGoalDraft(draft.id) { $0.priority = 2 } }
                    Button("Low Priority 🌿") { updateGoalDraft(draft.id) { $0.priority = 3 } }
                    Divider()
                    Button("Remove Goal", role: .destructive) { removeGoalDraft(draft.id) }
                } label: {
                    Text(priorityLabel(draft.priority))
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(priorityColor(draft.priority))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(priorityColor(draft.priority).opacity(0.12), in: Capsule())
                }

                Button {
                    removeGoalDraft(draft.id)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                }
            }

            // Target Amount & Preset Suggestions
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Target Amount")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let amt = draft.targetAmount {
                        Text(amt.toCurrency())
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                HStack(spacing: 6) {
                    amountPresetChip("₹10L", 1_000_000, draft.id)
                    amountPresetChip("₹25L", 2_500_000, draft.id)
                    amountPresetChip("₹50L", 5_000_000, draft.id)
                    amountPresetChip("₹1Cr", 10_000_000, draft.id)
                }

                GoalDraftAmountField(amount: draft.targetAmount) { amount in
                    updateGoalDraft(draft.id) { $0.targetAmount = amount }
                }
            }

            // Target Date Picker
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Target Timeline")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let targetDate = draft.targetDate {
                        let years = max(1, Calendar.current.dateComponents([.year], from: Date(), to: targetDate).year ?? 1)
                        Text("\(years) yrs from now (\(targetDate.formatted(date: .abbreviated, time: .omitted)))")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                DatePicker("Target Date", selection: Binding(
                    get: { draft.targetDate ?? Calendar.current.date(byAdding: .year, value: 3, to: Date())! },
                    set: { date in updateGoalDraft(draft.id) { $0.targetDate = date } }
                ), in: Calendar.current.startOfDay(for: Date())..., displayedComponents: .date)
                .font(.caption)
                .datePickerStyle(.compact)
            }
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        }
    }

    private func amountPresetChip(_ label: String, _ value: Double, _ goalID: UUID) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            updateGoalDraft(goalID) { $0.targetAmount = value }
        } label: {
            Text(label)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.accentColor.opacity(0.09), in: Capsule())
                .foregroundStyle(Color.accentColor)
        }
    }

    private var lifeEventSuggestions: some View {
        let suggestions = ["Marriage", "Child Born", "School / College", "Home Purchase", "Career Pivot", "Business Launch", "Medical Fund", "Retirement"]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(suggestions, id: \.self) { name in
                    Button {
                        guard !journey.events.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
                        editedEvent = FinancialPlanningEvent(name: name, status: .planned)
                    } label: {
                        Text("＋ \(name)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.purple.opacity(0.1), in: Capsule())
                            .foregroundStyle(.purple)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - STEP 3: Timeline / Build your future timeline (Visual Roadmap)
    private var timelineContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            if upcomingTimeline.isEmpty {
                ContentUnavailableView(
                    "No timeline items yet",
                    systemImage: "calendar.badge.plus",
                    description: Text("Go back to Step 2 to select goals or add life events with target dates.")
                )
                .frame(minHeight: 220)
            } else {
                // Interactive Visual Roadmap
                VStack(spacing: 0) {
                    ForEach(Array(upcomingTimeline.enumerated()), id: \.element.id) { index, entry in
                        HStack(alignment: .top, spacing: 14) {
                            // Timeline track with connected vertical node
                            VStack(spacing: 0) {
                                Circle()
                                    .fill(goalTint(for: entry.category))
                                    .frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .shadow(color: goalTint(for: entry.category).opacity(0.4), radius: 3)

                                if index < upcomingTimeline.count - 1 {
                                    Rectangle()
                                        .fill(LinearGradient(
                                            colors: [goalTint(for: entry.category).opacity(0.5), Color.primary.opacity(0.1)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ))
                                        .frame(width: 2)
                                        .frame(maxHeight: .infinity)
                                }
                            }
                            .frame(width: 16)

                            // Milestone Card
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    // Calendar date tile
                                    if let date = entry.date {
                                        let years = max(1, Calendar.current.dateComponents([.year], from: Date(), to: date).year ?? 1)
                                        VStack(spacing: 2) {
                                            Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(goalTint(for: entry.category))
                                            Text(date.formatted(.dateTime.year()))
                                                .font(.system(size: 13, weight: .bold).monospacedDigit())
                                                .foregroundStyle(.primary)
                                            Text("+\(years)y")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(.secondary)
                                        }
                                        .frame(width: 48, height: 50)
                                        .background(goalTint(for: entry.category).opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    } else {
                                        Button {
                                            openQuickDateEditor(for: entry)
                                        } label: {
                                            VStack(spacing: 2) {
                                                Image(systemName: "calendar.badge.plus")
                                                    .font(.system(size: 14, weight: .bold))
                                                Text("Set Date")
                                                    .font(.system(size: 9, weight: .bold))
                                            }
                                            .foregroundStyle(.orange)
                                            .frame(width: 48, height: 50)
                                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                        }
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(entry.name)
                                                .font(.headline.weight(.bold))
                                                .foregroundStyle(.primary)

                                            if entry.isEvent {
                                                Text("EVENT")
                                                    .font(.system(size: 9, weight: .bold))
                                                    .foregroundStyle(.purple)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(Color.purple.opacity(0.12), in: Capsule())
                                            }
                                        }

                                        if let amt = entry.amount {
                                            Text("Target: \(amt.toCurrency())")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Color.accentColor)
                                        } else {
                                            Text("Target amount not set")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Spacer()

                                    // Priority Pill
                                    Text(priorityLabel(entry.priority))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(priorityColor(entry.priority))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(priorityColor(entry.priority).opacity(0.1), in: Capsule())
                                }

                                if entry.date == nil {
                                    Button {
                                        openQuickDateEditor(for: entry)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "clock")
                                            Text("Set target date to unlock stress-testing simulation")
                                        }
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.orange)
                                    }
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                            }
                            .padding(.bottom, 12)
                        }
                    }
                }
            }

            Button {
                editedEvent = FinancialPlanningEvent(name: "")
            } label: {
                HStack {
                    Image(systemName: "plus.circle.fill")
                    Text("Add a Life Milestone / Event")
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
        }
    }

    private func openQuickDateEditor(for entry: JourneyTimelineEntry) {
        if let draft = journey.goalDrafts.first(where: { $0.id == entry.id }) {
            editingGoalDraft = draft
        } else if let event = journey.events.first(where: { $0.id == entry.id }) {
            editedEvent = event
        }
    }

    // MARK: - STEP 4: Impact / Assumptions & Future Impact
    private var impactContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Explanation callout
            HStack(spacing: 12) {
                Image(systemName: "info.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Macro Financial Assumptions")
                        .font(.subheadline.weight(.bold))
                    Text("Transparent rates used to estimate inflation, compounding growth, and future target capital.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))

            // Assumptions Cards Grid
            VStack(spacing: 10) {
                ForEach(PlanningAssumption.allCases) { assumption in
                    assumptionInteractiveCard(assumption)
                }
            }

            // Events & Goals Impact
            if !impacts.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Inflation Impact on Your Goals")
                        .font(.headline.weight(.bold))

                    ForEach(impacts) { impact in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(impact.name)
                                    .font(.headline.weight(.semibold))
                                Spacer()
                                if let date = impact.date {
                                    Text(date.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Cost Today")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(impact.currentCost?.toCurrency() ?? "Not set")
                                        .font(.subheadline.weight(.bold))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Image(systemName: "arrow.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.secondary)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Future Cost (Adjusted)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(impact.futureCost?.toCurrency() ?? "Set inflation")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(Color.purple)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(10)
                            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                            if let monthly = impact.monthlyContributionWithoutGrowth {
                                HStack {
                                    Text("Monthly savings needed (without growth):")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text(monthly.toCurrency())
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .padding(14)
                        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
                        .overlay {
                            RoundedRectangle(cornerRadius: 18)
                                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                        }
                    }
                }
            }
        }
    }

    private func assumptionInteractiveCard(_ assumption: PlanningAssumption) -> some View {
        Button {
            editingAssumption = assumption
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(assumption.tint.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: assumption.symbol)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(assumption.tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(assumption.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(assumption.detail)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                HStack(spacing: 4) {
                    let rate = journey.assumptions[keyPath: assumption.keyPath]
                    Text(rate.map { "\(( $0 * 100).formatted(.number.precision(.fractionLength(0...2))))%" } ?? "Set Rate")
                        .font(.subheadline.weight(.bold).monospacedDigit())
                        .foregroundStyle(rate == nil ? Color.orange : Color.accentColor)

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08), in: Capsule())
            }
            .padding(14)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.primary.opacity(0.05), lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var investmentBucketPickerSection: some View {
        journeySection("Investment Types: A Quick Guide", icon: "square.grid.3x3.fill", tint: .indigo) {
            Text("Learn the investment terms used in the suggested allocations. Risk and access differ by investment type, and returns are not guaranteed.")
                .font(.caption)
                .foregroundStyle(.secondary)

            let baskets: [(title: String, instruments: String, purpose: String, rate: String, tint: Color)] = [
                ("Short-Term Horizon (< 3 Yrs)", "Liquid Funds, Arbitrage, High-Yield FDs", "Capital Safety & Liquidity", "5–7% p.a.", .blue),
                ("Medium-Term Horizon (3–7 Yrs)", "Balanced Advantage, Multi-Asset, Large Cap", "Stable Growth with Cushion", "8–10% p.a.", .purple),
                ("Long-Term Horizon (7+ Yrs)", "Flexi-cap, Mid-cap, Small-cap Equities", "Long-Term Growth", "10–12% p.a.", .green)
            ]
            ForEach(baskets.indices, id: \.self) { index in
                Button {
                    selectInvestmentBasket(index)
                } label: {
                    strategyBucketCard(
                        baskets[index].title,
                        baskets[index].instruments,
                        baskets[index].purpose,
                        baskets[index].rate,
                        baskets[index].tint,
                        isSelected: selectedInvestmentBasket == index
                    )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedInvestmentBasket == index ? .isSelected : [])
            }

            selectedBasketLearningDetails
        }
    }

    private var selectedBasketLearningDetails: some View {
        let descriptions: [(String, String)]
        switch selectedInvestmentBasket {
        case 0:
            descriptions = [
                ("Liquid funds", "Short-term debt funds designed for easier access and relatively lower volatility. Returns can vary."),
                ("Arbitrage funds", "Seek to benefit from cash-versus-futures price differences. Returns vary and are not guaranteed."),
                ("High-yield fixed deposits", "Bank deposits with a stated interest rate and term. Check premature-withdrawal rules and deposit insurance limits.")
            ]
        case 1:
            descriptions = [
                ("Balanced advantage funds", "Adjust equity and debt exposure as market conditions change. Their value can rise or fall."),
                ("Multi-asset funds", "Spread investments across asset types such as shares, bonds, and gold. Diversification does not remove risk."),
                ("Large-cap funds", "Invest mainly in larger, established companies. Share prices still fluctuate with the market.")
            ]
        default:
            descriptions = [
                ("Flexi-cap funds", "Can invest across large, medium, and smaller companies, subject to the fund’s mandate."),
                ("Mid-cap funds", "Focus on medium-sized companies, which can have higher price swings than large companies."),
                ("Small-cap funds", "Focus on smaller companies and can be more volatile and less liquid, especially over short periods.")
            ]
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text("\(["Short-term", "Medium-term", "Long-term"][selectedInvestmentBasket]) investment types")
                .font(.subheadline.weight(.bold))
            ForEach(descriptions, id: \.0) { item in
                investmentTermDefinition(item.0, item.1)
            }
        }
        .padding(.top, 4)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func investmentTermDefinition(_ title: String, _ explanation: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(explanation).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func strategyBucketCard(_ title: String, _ instruments: String, _ purpose: String, _ rate: String, _ tint: Color, isSelected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(tint)
                }
            }
            Text(instruments)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            HStack {
                Text(purpose)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Expected growth: \(rate)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? tint.opacity(0.55) : .clear, lineWidth: 1.5)
        }
    }

    private var projectedMonthlySurplusIn14Years: Double {
        let current = capacityBreakdown
        guard current.monthlyIncome > 0 else { return availableMonthlyCapacity }
        let incomeGrowth = max(-0.99, journey.assumptions.incomeGrowthRate ?? 0.05)
        let expenseGrowth = max(-0.99, journey.assumptions.expenseGrowthRate ?? 0.04)
        let safetyReserve = max(0, current.grossMonthlySurplus - availableMonthlyCapacity)
        let futureIncome = current.monthlyIncome * pow(1 + incomeGrowth, 14)
        let futureExpenses = current.monthlyExpenses * pow(1 + expenseGrowth, 14)
        return max(0, futureIncome - futureExpenses - current.existingDebtEMIs - current.insuranceCommitments - safetyReserve)
    }

    private var monthlySurplusProjectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Monthly Surplus", systemImage: "banknote.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.accentColor)

            HStack(alignment: .firstTextBaseline) {
                Text(availableMonthlyCapacity.toCurrency())
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                Text("per month today")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }

            Divider().opacity(0.5)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("In 14 years")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("≈ \(projectedMonthlySurplusIn14Years.toCurrency()) / mo")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.green)
            }
            Text("Estimated using your \(Int((journey.assumptions.incomeGrowthRate ?? 0.05) * 100))% annual income growth and \(Int((journey.assumptions.expenseGrowthRate ?? 0.04) * 100))% expense growth assumptions.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        }
    }

    // MARK: - STEP 6: Actions / Master Multi-Goal Timeline Plan
    private var actionsContent: some View {
        VStack(alignment: .leading, spacing: 18) {
            monthlySurplusProjectionCard

            // Funding strategy and selected goal requirements
            VStack(alignment: .leading, spacing: 14) {
                goalTimelineColumns
                goalFundingStrategyCard
            }
            investmentBucketPickerSection
        }
    }

    private var goalFundingStrategyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose how to fund your goals")
                .font(.headline.weight(.bold))

            if !allGoalPlansSelected {
                Text("Choose a plan for each goal.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if selectedPlanShortfall > 0 {
                Label("You can’t start both plans at their full monthly amounts today. Your selected plans need \(totalMonthlySIPNeeded.toCurrency())/mo, but your available surplus is \(availableMonthlyCapacity.toCurrency())/mo — a gap of \(selectedPlanShortfall.toCurrency())/mo.", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            } else {
                Label("Your surplus covers all selected monthly commitments.", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
            }

            if allGoalPlansSelected, calculatedGoalPlans.count > 1 {
                fundingStrategyOption(
                    mode: .splitSurplus,
                    title: "Start the first goal and invest the remainder in the next",
                    detail: splitFundingDescription,
                    completion: completionSummary(for: .splitSurplus)
                )
                fundingStrategyOption(
                    mode: .priorityFirst,
                    title: "Finish the first goal before starting the next",
                    detail: "Put the full available surplus toward \(calculatedGoalPlans[0].name). The next goal stays queued until this goal completes.",
                    completion: completionSummary(for: .priorityFirst)
                )
                fundingScheduleSection
            }

            Text("Estimates use your entered income growth (\(Int((journey.assumptions.incomeGrowthRate ?? 0.05) * 100))%/yr), expense growth (\(Int((journey.assumptions.expenseGrowthRate ?? 0.04) * 100))%/yr), and goal assumptions. Actual results may differ.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
    }

    private var splitFundingDescription: String {
        guard calculatedGoalPlans.count > 1 else { return "" }
        let first = calculatedGoalPlans[0]
        let second = calculatedGoalPlans[1]
        let firstRequired = selectedMonthlyCommitment(for: first)
        let secondRequired = selectedMonthlyCommitment(for: second)
        let firstIsLoan = [1, 2].contains(chosenPlanIndex[first.id] ?? 0)
        let secondIsLoan = [1, 2].contains(chosenPlanIndex[second.id] ?? 0)
        let firstAmount = firstIsLoan && availableMonthlyCapacity < firstRequired
            ? 0
            : min(availableMonthlyCapacity, firstRequired)
        let remainder = max(0, availableMonthlyCapacity - firstAmount)
        let secondAmount = secondIsLoan && remainder < secondRequired
            ? 0
            : min(remainder, secondRequired)
        let firstDetail = firstAmount > 0
            ? "Start \(first.name) with \(firstAmount.toCurrency())/mo"
            : "Wait to start \(first.name) until its full EMI of \(firstRequired.toCurrency())/mo is affordable"
        let secondDetail = secondAmount > 0
            ? "then put up to \(secondAmount.toCurrency())/mo toward \(second.name)"
            : "then queue \(second.name) until its full EMI of \(secondRequired.toCurrency())/mo is affordable"
        return "\(firstDetail), \(secondDetail). When \(first.name) completes, its full allocation flows to \(second.name)."
    }

    private func fundingStrategyOption(mode: GoalExecutionMode, title: String, detail: String, completion: String) -> some View {
        let selected = executionMode == mode
        return Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                executionMode = mode
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(completion)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(selected ? Color.accentColor.opacity(0.08) : Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(selected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1.5)
            }
        }
        .buttonStyle(.plain)
    }

    private func completionSummary(for mode: GoalExecutionMode) -> String {
        let projection = fundingProjection(for: mode)
        return calculatedGoalPlans.prefix(2).map { plan in
            guard let months = projection.completionMonths[plan.id],
                  let date = Calendar.current.date(byAdding: .month, value: months, to: Date()) else {
                let selectedPlan = chosenPlanIndex[plan.id] ?? 0
                return selectedPlan == 1 || selectedPlan == 2
                    ? "\(plan.name): selected EMI is not affordable within the projection"
                    : "\(plan.name): target is not reached within the 100-year projection"
            }
            return "\(plan.name): estimated \(date.formatted(date: .abbreviated, time: .omitted))"
        }.joined(separator: " · ")
    }

    private func fundingProjection(for mode: GoalExecutionMode) -> GoalFundingProjection {
        let plans = calculatedGoalPlans
        guard !plans.isEmpty else { return GoalFundingProjection(months: [], completionMonths: [:]) }

        let current = capacityBreakdown
        let baseCapacity = availableMonthlyCapacity
        let safetyReserve = max(0, current.grossMonthlySurplus - baseCapacity)
        let incomeGrowth = max(-0.99, journey.assumptions.incomeGrowthRate ?? 0.05)
        let expenseGrowth = max(-0.99, journey.assumptions.expenseGrowthRate ?? 0.04)
        let baseCommitments = Dictionary(uniqueKeysWithValues: plans.map { ($0.id, selectedMonthlyCommitment(for: $0)) })
        let loanTenures = Dictionary(uniqueKeysWithValues: plans.map { plan in
            (plan.id, max(1, Int(makeInputModel(for: plan).timePeriod) ?? plan.yearsFromNow) * 12)
        })
        var balances = Dictionary(uniqueKeysWithValues: plans.map { plan in
            let saved = journey.goalDrafts.first(where: { $0.id == plan.id })?.savedAmount
                ?? goals.first(where: { $0.id == plan.id })?.currentAmount
                ?? 0
            return (plan.id, max(0, saved))
        })
        var started = Set<UUID>()
        var loanPayments: [UUID: Int] = [:]
        var lockedLoanEMIs: [UUID: Double] = [:]
        var completed: [UUID: Int] = [:]
        var rows: [GoalFundingMonth] = []
        let today = Date()

        for month in 0..<1_200 {
            guard let date = Calendar.current.date(byAdding: .month, value: month, to: today) else { continue }
            // Apply growth after each 12 elapsed months, matching the other timeline
            // projection and avoiding a growth jump just because the calendar flips.
            let yearOffset = month / 12
            let income: Double
            let expenses: Double
            let capacity: Double
            if current.monthlyIncome > 0 {
                income = current.monthlyIncome * pow(1 + incomeGrowth, Double(yearOffset))
                expenses = current.monthlyExpenses * pow(1 + expenseGrowth, Double(yearOffset))
                capacity = max(0, income - expenses - current.existingDebtEMIs - current.insuranceCommitments - safetyReserve)
            } else {
                income = baseCapacity
                expenses = 0
                capacity = baseCapacity
            }

            var remaining = capacity
            var monthAllocations: [GoalFundingAllocation] = []

            for (index, plan) in plans.enumerated() {
                let baseRequired = baseCommitments[plan.id] ?? plan.monthlySIP
                let selectedPlan = chosenPlanIndex[plan.id] ?? 0
                let isLoan = selectedPlan == 1 || selectedPlan == 2
                let steppedSIPRequirement = baseRequired * pow(1 + incomeGrowth, Double(yearOffset))
                let targetMonths = max(0, Calendar.current.dateComponents([.month], from: today, to: plan.targetDate).month ?? plan.yearsFromNow * 12)
                let delayYears = Double(max(0, month - targetMonths)) / 12
                let targetInflationMultiplier = pow(1 + plan.inflationRate, delayYears)
                let loanAdjustedEMI = (lockedLoanEMIs[plan.id] ?? baseRequired) * targetInflationMultiplier
                let required = isLoan ? loanAdjustedEMI : steppedSIPRequirement
                if let completedMonth = completed[plan.id], completedMonth <= month {
                    monthAllocations.append(GoalFundingAllocation(goalID: plan.id, goalName: plan.name, amount: 0, required: required, status: "Completed"))
                    continue
                }
                if mode == .priorityFirst, plans.prefix(index).contains(where: { (completed[$0.id] ?? Int.max) > month }) {
                    monthAllocations.append(GoalFundingAllocation(goalID: plan.id, goalName: plan.name, amount: 0, required: required, status: "Queued until prior goal completes"))
                    continue
                }

                if isLoan {
                    // Loan-based strategies require the full EMI to be affordable;
                    // a partial payment does not count as a completed repayment month.
                    guard remaining + 0.01 >= loanAdjustedEMI else {
                        monthAllocations.append(GoalFundingAllocation(goalID: plan.id, goalName: plan.name, amount: 0, required: required, status: "Waiting for full monthly EMI"))
                        continue
                    }
                    if lockedLoanEMIs[plan.id] == nil {
                        lockedLoanEMIs[plan.id] = loanAdjustedEMI
                    }
                    remaining = max(0, remaining - loanAdjustedEMI)
                    started.insert(plan.id)
                    loanPayments[plan.id, default: 0] += 1
                    monthAllocations.append(GoalFundingAllocation(goalID: plan.id, goalName: plan.name, amount: loanAdjustedEMI, required: loanAdjustedEMI, status: "EMI funded"))
                    if loanPayments[plan.id, default: 0] >= (loanTenures[plan.id] ?? plan.yearsFromNow * 12) {
                        completed[plan.id] = month + 1
                    }
                } else {
                    let priorGoalsCompleted = index > 0 && plans.prefix(index).allSatisfy { (completed[$0.id] ?? Int.max) <= month }
                    let contribution = mode == .priorityFirst || priorGoalsCompleted
                        ? remaining
                        : min(remaining, required)
                    remaining = max(0, remaining - contribution)
                    if contribution > 0 { started.insert(plan.id) }
                    if started.contains(plan.id) {
                        balances[plan.id, default: 0] = balances[plan.id, default: 0] * (1 + selectedBasketAnnualReturn / 12) + contribution
                        let adjustedTarget = plan.inflationAdjustedAmount * pow(1 + plan.inflationRate, delayYears)
                        if balances[plan.id, default: 0] >= adjustedTarget {
                            completed[plan.id] = month + 1
                        }
                    }
                    let status = contribution == 0 ? "No surplus available" : (contribution < required ? "Partially funded" : "Fully funded")
                    monthAllocations.append(GoalFundingAllocation(goalID: plan.id, goalName: plan.name, amount: contribution, required: required, status: status))
                }
            }

            rows.append(GoalFundingMonth(
                month: month + 1,
                date: date,
                income: income,
                expenses: expenses,
                availableSurplus: capacity,
                remainingSurplus: remaining,
                allocations: monthAllocations
            ))
            if completed.count == plans.count { break }
        }
        return GoalFundingProjection(months: rows, completionMonths: completed)
    }

    private var fundingScheduleDisplayRows: [FundingScheduleDisplayRow] {
        let projection = fundingProjection(for: executionMode)
        let incomeGrowth = Int((journey.assumptions.incomeGrowthRate ?? 0.05) * 100)

        if fundingScheduleInterval == .monthly {
            return projection.months.prefix(240).map { month in
                let isStepUpMonth = month.month > 1 && (month.month - 1) % 12 == 0
                return FundingScheduleDisplayRow(
                    id: "month-\(month.month)",
                    period: month.date.formatted(.dateTime.month(.abbreviated).year()),
                    date: month.date,
                    income: month.income,
                    expenses: month.expenses,
                    availableSurplus: month.availableSurplus,
                    monthsCovered: 1,
                    incomeStepUpNote: isStepUpMonth ? "Income +\(incomeGrowth)%" : nil,
                    allocations: month.allocations
                )
            }
        }

        let months = projection.months
        return stride(from: 0, to: months.count, by: 12).compactMap { start in
            let periodMonths = Array(months[start..<min(start + 12, months.count)])
            guard let firstMonth = periodMonths.first, let lastMonth = periodMonths.last else { return nil }
            let allocations = calculatedGoalPlans.map { plan in
                let amount = periodMonths.reduce(0.0) { sum, month in
                    sum + (month.allocations.first(where: { $0.goalID == plan.id })?.amount ?? 0)
                }
                let required = periodMonths.reduce(0.0) { sum, month in
                    sum + (month.allocations.first(where: { $0.goalID == plan.id })?.required ?? 0)
                }
                let status = amount == 0 ? "No allocation this year" : (amount < required ? "Partially funded this year" : "Commitment funded this year")
                return GoalFundingAllocation(goalID: plan.id, goalName: plan.name, amount: amount, required: required, status: status)
            }
            return FundingScheduleDisplayRow(
                id: "year-\(start / 12)",
                period: firstMonth.date.formatted(.dateTime.year()),
                date: firstMonth.date,
                income: lastMonth.income,
                expenses: lastMonth.expenses,
                availableSurplus: lastMonth.availableSurplus,
                monthsCovered: periodMonths.count,
                incomeStepUpNote: start > 0 ? "Income +\(incomeGrowth)%" : nil,
                allocations: allocations
            )
        }
    }

    private var fundingScheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isFundingScheduleExpanded.toggle()
                }
            } label: {
                HStack {
                    Label("Income and goal allocation", systemImage: "chart.bar.xaxis")
                        .font(.subheadline.weight(.bold))
                    Spacer()
                    Text(isFundingScheduleExpanded ? "Hide chart" : "Show chart")
                        .font(.caption.weight(.semibold))
                    Image(systemName: isFundingScheduleExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(Color.accentColor)
                .padding(12)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)

            if isFundingScheduleExpanded {
                Picker("Chart interval", selection: $fundingScheduleInterval) {
                    ForEach(FundingScheduleInterval.allCases) { interval in
                        Text(interval.rawValue).tag(interval)
                    }
                }
                .pickerStyle(.segmented)

                Text(fundingScheduleInterval == .monthly
                     ? "Monthly view shows the first 20 years. Switch to yearly for the full projection. Labels mark income step-ups."
                     : "Bars compare monthly income, expenses, available surplus, and each goal’s allocation. Labels mark annual income step-ups.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                let rows = fundingScheduleDisplayRows
                let seriesNames = ["Income", "Expenses", "Available surplus"] + calculatedGoalPlans.map(\.name)
                let seriesColors: [Color] = [.green, .orange, .blue] + calculatedGoalPlans.map { colorForCategory($0.category) }
                GeometryReader { geometry in
                    ScrollView(.horizontal, showsIndicators: true) {
                        Chart {
                            ForEach(rows) { row in
                                let unit: Calendar.Component = fundingScheduleInterval == .monthly ? .month : .year
                                BarMark(x: .value("Period", row.date, unit: unit), y: .value("Monthly amount", row.income))
                                    .position(by: .value("Series", "Income"))
                                    .foregroundStyle(by: .value("Series", "Income"))
                                BarMark(x: .value("Period", row.date, unit: unit), y: .value("Monthly amount", row.expenses))
                                    .position(by: .value("Series", "Expenses"))
                                    .foregroundStyle(by: .value("Series", "Expenses"))
                                BarMark(x: .value("Period", row.date, unit: unit), y: .value("Monthly amount", row.availableSurplus))
                                    .position(by: .value("Series", "Available surplus"))
                                    .foregroundStyle(by: .value("Series", "Available surplus"))

                                ForEach(row.allocations) { allocation in
                                    BarMark(
                                        x: .value("Period", row.date, unit: unit),
                                        y: .value("Monthly allocation", allocation.amount / Double(max(1, row.monthsCovered)))
                                    )
                                    .position(by: .value("Series", allocation.goalName))
                                    .foregroundStyle(by: .value("Series", allocation.goalName))
                                }

                                if let stepUp = row.incomeStepUpNote {
                                    RuleMark(x: .value("Income step-up", row.date))
                                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                                        .foregroundStyle(Color.secondary.opacity(0.55))
                                        .annotation(position: .top, alignment: .leading) {
                                            Text(stepUp)
                                                .font(.system(size: 8, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                                .fixedSize()
                                        }
                                }
                            }
                        }
                        .chartForegroundStyleScale(domain: seriesNames, range: seriesColors)
                        .chartLegend(position: .bottom, alignment: .leading, spacing: 8)
                        .chartXAxis {
                            if fundingScheduleInterval == .monthly {
                                AxisMarks(values: .stride(by: .month, count: 3)) { value in
                                    AxisGridLine()
                                    AxisTick()
                                    AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits))
                                }
                            } else {
                                AxisMarks(values: .stride(by: .year)) { value in
                                    AxisGridLine()
                                    AxisTick()
                                    AxisValueLabel(format: .dateTime.year())
                                }
                            }
                        }
                        .chartYAxis {
                            AxisMarks(position: .leading) { value in
                                AxisGridLine()
                                AxisValueLabel()
                            }
                        }
                        .frame(width: max(geometry.size.width, CGFloat(rows.count) * (fundingScheduleInterval == .monthly ? 38 : 74)), height: 280)
                    }
                }
                .frame(height: 280)
            }
        }
    }

    @ViewBuilder
    private var goalTimelineColumns: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "calendar.badge.clock")
                    .foregroundStyle(Color.accentColor)
                Text("All Goals Across Your Timeline")
                    .font(.headline.weight(.bold))
                Spacer()
            }

            if calculatedGoalPlans.isEmpty {
                ContentUnavailableView(
                    "No goals ready",
                    systemImage: "target",
                    description: Text("Add goals in Step 2 to generate your timeline execution plan.")
                )
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(calculatedGoalPlans) { plan in
                            completeGoalPlanCard(plan)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    private func completeGoalPlanCard(_ plan: CalculatedGoalPlan) -> some View {
        let chosenPlanNames = ["Plan 1: SIP", "Plan 2: Loan", "Plan 3: Stress-Test"]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: goalIcon(for: plan.category))
                    .foregroundStyle(goalTint(for: plan.category))
                Text(plan.name)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                Button {
                    editingGoalDraft = journey.goalDrafts.first(where: { $0.id == plan.id })
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(.accentColor)
                .accessibilityLabel("Edit \(plan.name) inputs")
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                selectedGoalPlanOption = 0
                simulatingGoalID = plan.id
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Goal requirements")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(priorityLabel(plan.priority))
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(priorityColor(plan.priority))
                    }

                    Divider()

                    goalRequirementRow("Current requirement", value: plan.baseAmount.toCurrency())
                    goalRequirementRow("Timeline", value: "\(plan.yearsFromNow) yrs · \(plan.targetDate.formatted(date: .abbreviated, time: .omitted))")
                    goalRequirementRow("Inflation applied", value: "\((plan.inflationRate * 100).formatted(.number.precision(.fractionLength(0...2))))% p.a.")
                    goalRequirementRow("Future target", value: plan.inflationAdjustedAmount.toCurrency(), tint: .purple)
                    goalRequirementRow("Selected monthly commitment", value: selectedMonthlyCommitment(for: plan).toCurrency() + " / mo", tint: .accentColor)

                    if let index = chosenPlanIndex[plan.id], chosenPlanNames.indices.contains(index) {
                        Label(chosenPlanNames[index], systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Label("Tap to view 3 plans", systemImage: "arrow.up.right.circle")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .frame(width: 270, alignment: .leading)
        .frame(minHeight: 235, alignment: .topLeading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
    }

    private func goalRequirementRow(_ title: String, value: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func saveAndActivateCompletePlan() {
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        for draft in journey.goalDrafts {
            if let existing = goals.first(where: { $0.id == draft.id || $0.goalName.localizedCaseInsensitiveCompare(draft.name) == .orderedSame }) {
                var updatedGoal = existing
                if let targetAmount = draft.targetAmount {
                    updatedGoal.targetAmount = targetAmount
                }
                if let targetDate = draft.targetDate {
                    updatedGoal.targetDate = targetDate
                }
                if let saved = draft.savedAmount, saved > 0, updatedGoal.currentAmount == 0 {
                    updatedGoal.currentAmount = saved
                    updatedGoal.manualSavingsContribution = saved
                }
                appState.updateGoal(updatedGoal)
            } else {
                let saved = draft.savedAmount ?? 0
                let newGoal = AstraGoal(
                    id: draft.id,
                    goalName: draft.name,
                    targetAmount: draft.targetAmount ?? 1_000_000,
                    currentAmount: saved,
                    manualSavingsContribution: saved,
                    targetDate: draft.targetDate ?? Calendar.current.date(byAdding: .year, value: 3, to: Date())!
                )
                appState.addGoal(newGoal)
            }
        }
        var updated = journey
        updated.currentPhase = .actions
        appState.updateFinancialPlanningJourney(updated)

        // Construct and persist full MasterFinancialPlan snapshot
        let modeString = executionMode == .priorityFirst ? "Priority First" : "Split Surplus"
        let activeGoals: [ActiveGoalPlan] = calculatedGoalPlans.enumerated().map { index, plan in
            let eff = effectiveAllocations[plan.id]
            let alloc = multiGoalOptimization.allocations.first(where: { $0.id == plan.id })
            let allocated = eff?.allocatedMonthlyCapacity ?? (alloc?.allocatedMonthlyCapacity ?? 0)
            let isQueued = executionMode == .priorityFirst && index > 0
            let chosenIdx = chosenPlanIndex[plan.id]
            let stratName: String = {
                if let idx = chosenIdx {
                    if idx == 1 { return "Plan 2: Traditional Loan" }
                    if idx == 2 { return "Plan 3: Loan Stress-Test" }
                    return "Plan 1: Pure SIP"
                }
                return plan.assetAllocation
            }()
            let note = isQueued
                ? "Queued until \(calculatedGoalPlans[index - 1].name) completes"
                : (eff?.statusTitle ?? (alloc?.queueStartsAfterGoalName != nil ? "Queued after \(alloc!.queueStartsAfterGoalName!)" : "Active"))
            let saved = journey.goalDrafts.first(where: { $0.id == plan.id })?.savedAmount
                ?? goals.first(where: { $0.id == plan.id })?.currentAmount
                ?? 0
            return ActiveGoalPlan(
                id: plan.id,
                name: plan.name,
                category: plan.category,
                targetBaseAmount: plan.baseAmount,
                inflationCorpus: plan.inflationAdjustedAmount,
                currentSaved: saved,
                monthlySIPRequired: eff?.monthlyCommitment ?? plan.monthlySIP,
                allocatedMonthlySurplus: allocated,
                targetDate: plan.targetDate,
                strategyName: stratName,
                status: isQueued ? .paused : .onTrack,
                notes: note
            )
        }
        let timelineItems: [MasterTimelineItem] = calculatedGoalPlans.map { plan in
            let yr = Calendar.current.component(.year, from: plan.targetDate)
            return MasterTimelineItem(
                id: plan.id,
                year: yr,
                title: plan.name,
                category: plan.category,
                targetCorpus: plan.inflationAdjustedAmount,
                date: plan.targetDate,
                isCompleted: false
            )
        }
        let masterPlan = MasterFinancialPlan(
            version: 1,
            createdAt: Date(),
            lastRecalculatedAt: Date(),
            planningMode: modeString,
            totalMonthlyPlanningCapacity: availableMonthlyCapacity,
            totalMonthlySIPNeeded: totalMonthlySIPNeeded,
            totalProjectedWealth: totalWealthProjected,
            activeGoals: activeGoals,
            timeline: timelineItems,
            trackingStatus: availableMonthlyCapacity >= totalMonthlySIPNeeded ? .fullyResilient : .onTrackWithStepUp,
            summaryNotes: "Configured via New Investment Plan Journey with \(modeString) strategy."
        )
        appState.updateMasterFinancialPlan(masterPlan)
        appState.syncProfile()

        showPlanSavedConfirmation = true
    }

    private var masterPlanCelebrationSheet: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.12))
                    .frame(width: 80, height: 80)
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(.green)
            }
            .padding(.top, 24)

            VStack(spacing: 8) {
                Text("Master Plan Activated!")
                    .font(.title2.weight(.bold))
                Text("All \(calculatedGoalPlans.count) goals across your timeline have been saved and configured in your Planner.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            }

            VStack(spacing: 8) {
                HStack {
                    Text("Total Monthly Investment:")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(totalMonthlySIPNeeded.toCurrency() + " / mo")
                        .font(.headline.weight(.bold))
                }
                HStack {
                    Text("Total Wealth Target:")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(totalWealthProjected.toCurrency())
                        .font(.headline.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(16)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 20)

            Button {
                showPlanSavedConfirmation = false
                if let onComplete {
                    onComplete()
                } else {
                    dismiss()
                }
            } label: {
                Text("Go to Planner")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(AppTheme.accentGradient, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
    }

    private var activeCustomizingPlan: CalculatedGoalPlan? {
        guard let id = customizingGoalID else { return nil }
        return calculatedGoalPlans.first(where: { $0.id == id })
    }

    // MARK: - Dedicated Goal Questionnaire Sheet (Wedding Questionnaire, etc.)
    private func goalQuestionnaireSheet(plan: CalculatedGoalPlan) -> some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    if plan.category.localizedCaseInsensitiveContains("Marriage") || plan.category.localizedCaseInsensitiveContains("Wedding") || plan.name.localizedCaseInsensitiveContains("Marriage") {
                        WeddingQuestionnaire(goalAccentColor: .pink)
                    } else if plan.category.localizedCaseInsensitiveContains("Home") {
                        HomeQuestionnaire(goalAccentColor: .green)
                    } else if plan.category.localizedCaseInsensitiveContains("Vehicle") || plan.category.localizedCaseInsensitiveContains("Car") {
                        VehicleQuestionnaire(goalAccentColor: .orange)
                    } else if plan.category.localizedCaseInsensitiveContains("Travel") || plan.category.localizedCaseInsensitiveContains("Trip") {
                        TravelQuestionnaire(goalAccentColor: .cyan)
                    } else if plan.category.localizedCaseInsensitiveContains("Wealth") {
                        WealthQuestionnaire(goalAccentColor: .indigo)
                    } else if plan.category.localizedCaseInsensitiveContains("Education") || plan.category.localizedCaseInsensitiveContains("Child") {
                        EducationQuestionnaire(profileAge: profile?.basicDetails.age, goalAccentColor: .blue)
                    } else {
                        OtherQuestionnaire(goalAccentColor: .blue)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
            }
            .navigationTitle("\(plan.name) Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        customizingGoalCategory = nil
                    }
                    .font(.headline.weight(.semibold))
                }
            }
        }
    }

    // MARK: - Goal-Specific 3-Plan Simulation Screen (full push)
    @ViewBuilder
    private func goalSpecificSimulationScreen(plan: CalculatedGoalPlan) -> some View {
        // Always built from the live calculatedGoalPlans value so customized
        // amounts are always reflected here.
        let input = makeInputModel(for: plan)
        let fullPlan = InvestmentPlannerEngine.generateFullPlan(input: input, profile: profile)
        let isLoanEligible = fullPlan.goalCategory != .retirement && fullPlan.goalCategory != .wealthCreation
        let chosenIdx = chosenPlanIndex[plan.id]

        // Next priority goal (after this one) for cascade info
        let nextGoal = calculatedGoalPlans.first(where: { $0.id != plan.id && $0.priority > plan.priority })
            ?? calculatedGoalPlans.first(where: { $0.id != plan.id })

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {

                // ── Header ──────────────────────────────────────────────
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(goalTint(for: plan.category).opacity(0.14))
                            .frame(width: 52, height: 52)
                        Image(systemName: goalIcon(for: plan.category))
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(goalTint(for: plan.category))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(plan.name) — 3 Plans")
                            .font(.title3.weight(.bold))
                        Text("Inflation-adjusted target: \(plan.inflationAdjustedAmount.toCurrency()) in \(plan.yearsFromNow) yrs")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let idx = chosenIdx {
                        VStack(spacing: 2) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.title3)
                                .foregroundStyle(.green)
                            Text(["Plan 1", "Plan 2", "Plan 3"][idx])
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.green)
                        }
                    }
                }
                .padding(14)
                .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))

                // ── Intro explanation ────────────────────────────────────
                Text("Review each strategy below. Tap a card to explore the full detail simulation. When ready, choose the plan you want to follow.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 2)

                // ══════════════════════════════════════════════════════════
                // PLAN 1: SIP / Pure Savings
                // ══════════════════════════════════════════════════════════
                planSelectionCard(
                    planNumber: 1,
                    title: "SIP + Diversification",
                    subtitle: "Systematic monthly savings across equity, debt & gold. Zero debt, full corpus built by discipline.",
                    icon: "chart.line.uptrend.xyaxis.circle.fill",
                    color: .blue,
                    tag: "Steady Wealth Builder",
                    metric: "₹\(Int(plan.monthlySIP).formatted()) / mo",
                    isChosen: chosenIdx == 0,
                    loanEMI: nil,
                    nextGoalName: nextGoal?.name,
                    residualSurplus: nil
                ) {
                    // Choose Plan 1
                    withAnimation(.spring(response: 0.35)) {
                        chosenPlanIndex[plan.id] = 0
                    }
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    simulatingGoalID = nil
                } detailDestination: {
                    AnyView(
                        Plan1DetailView(
                            input: input,
                            result: fullPlan.plan1,
                            isFromFinancialJourney: true,
                            onSaveJourneyPlan: { savedInput, _ in
                                chosenPlanIndex[plan.id] = 0
                                savedPlanInputsByGoal[plan.id] = savedInput
                            }
                        )
                        .environment(appState)
                    )
                }

                // ══════════════════════════════════════════════════════════
                // PLAN 2: Loan / Debt Scenario (only for loan-eligible goals)
                // ══════════════════════════════════════════════════════════
                if isLoanEligible, let plan2Result = fullPlan.plan2 {
                    let loanEMI = plan2Result.monthlyEMI
                    let residual = max(0, availableMonthlyCapacity - loanEMI)

                    planSelectionCard(
                        planNumber: 2,
                        title: "Traditional Loan / Debt",
                    subtitle: "Bank loan for immediate acquisition. The next goal waits until income can cover both commitments, or this loan is repaid.",
                        icon: "banknote.fill",
                        color: .purple,
                        tag: "Immediate Access",
                        metric: "EMI ₹\(Int(loanEMI).formatted()) / mo",
                        isChosen: chosenIdx == 1,
                        loanEMI: loanEMI,
                        nextGoalName: nextGoal?.name,
                        residualSurplus: residual > 0 ? residual : nil
                    ) {
                        withAnimation(.spring(response: 0.35)) {
                            chosenPlanIndex[plan.id] = 1
                        }
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        simulatingGoalID = nil
                    } detailDestination: {
                        AnyView(
                            Plan2DetailView(
                                input: input,
                                result: plan2Result,
                                isFromFinancialJourney: true,
                                onSaveJourneyPlan: { savedInput in
                                    chosenPlanIndex[plan.id] = 1
                                    savedPlanInputsByGoal[plan.id] = savedInput
                                }
                            )
                            .environment(appState)
                        )
                    }
                }

                // ══════════════════════════════════════════════════════════
                // PLAN 3: Loan Stress-Test
                // ══════════════════════════════════════════════════════════
                if let plan3Result = fullPlan.plan3 {
                    let stressEMI = plan3Result.monthlyEMI
                    let residual = max(0, availableMonthlyCapacity - stressEMI)

                    planSelectionCard(
                        planNumber: 3,
                        title: "Loan Stress-Test Scenario",
                        subtitle: "Debt-funded investing simulation. High-risk; the next goal waits until both commitments fit or this loan is repaid.",
                        icon: "arrow.up.right.circle.fill",
                        color: .orange,
                        tag: "High-Risk Simulation",
                        metric: "Loan: \(plan3Result.loanAmount.toCurrency())",
                        isChosen: chosenIdx == 2,
                        loanEMI: stressEMI,
                        nextGoalName: nextGoal?.name,
                        residualSurplus: residual > 0 ? residual : nil
                    ) {
                        withAnimation(.spring(response: 0.35)) {
                            chosenPlanIndex[plan.id] = 2
                        }
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        simulatingGoalID = nil
                    } detailDestination: {
                        AnyView(
                            Plan3DetailView(
                                input: input,
                                result: plan3Result,
                                isFromFinancialJourney: true,
                                onSaveJourneyPlan: { savedInput in
                                    chosenPlanIndex[plan.id] = 2
                                    savedPlanInputsByGoal[plan.id] = savedInput
                                }
                            )
                            .environment(appState)
                        )
                    }
                }

                Spacer().frame(height: 20)
            }
            .padding(20)
        }
        .navigationTitle("Simulate: \(plan.name)")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Reusable Plan Selection Card
    @ViewBuilder
    private func planSelectionCard(
        planNumber: Int,
        title: String,
        subtitle: String,
        icon: String,
        color: Color,
        tag: String,
        metric: String,
        isChosen: Bool,
        loanEMI: Double?,
        nextGoalName: String?,
        residualSurplus: Double?,
        onChoose: @escaping () -> Void,
        @ViewBuilder detailDestination: () -> AnyView
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Plan number badge
            HStack {
                Text("PLAN \(planNumber)")
                    .font(.system(size: 10, weight: .black, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(isChosen ? Color.green : color, in: Capsule())
                if isChosen {
                    Label("Active Plan", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.green)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            // Main card content — NavigationLink to detail view
            NavigationLink(destination: detailDestination()) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(color.opacity(0.12))
                                .frame(width: 50, height: 50)
                            Image(systemName: icon)
                                .font(.system(size: 22))
                                .foregroundStyle(color)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title)
                                .font(.system(size: 16, weight: .bold, design: .rounded))
                                .foregroundStyle(.primary)
                            Text(subtitle)
                                .font(.system(size: 12, design: .rounded))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        VStack(spacing: 2) {
                            Image(systemName: "arrow.right.circle")
                                .font(.title3)
                                .foregroundStyle(color.opacity(0.7))
                            Text("Explore")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(color.opacity(0.7))
                        }
                    }

                    HStack {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(color)
                            Text(tag)
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(color.opacity(0.08))
                        .clipShape(Capsule())

                        Spacer()

                        Text(metric)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.secondary.opacity(0.05))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
            .buttonStyle(.plain)

            // Loan EMI cascade banner (shown only for loan plans)
            if let emi = loanEMI, let surplus = residualSurplus, surplus > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption)
                        .foregroundStyle(.teal)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("EMI ₹\(Int(emi).formatted())/mo deducted • Surplus ₹\(Int(surplus).formatted())/mo auto-flows to \(nextGoalName ?? "next goal")")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.teal)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.teal.opacity(0.07))
            }

            Divider().padding(.horizontal, 14)

            // Choose This Plan CTA
            Button {
                onChoose()
            } label: {
                HStack {
                    Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .bold))
                    Text(isChosen ? "✓ Active Plan Chosen" : "Choose This Plan")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                    Spacer()
                }
                .foregroundStyle(isChosen ? .green : color)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(isChosen ? Color.green.opacity(0.06) : color.opacity(0.05))
            }
            .buttonStyle(.plain)
        }
        .background(AppTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(isChosen ? Color.green.opacity(0.6) : color.opacity(0.15), lineWidth: isChosen ? 2 : 1)
        }
        .shadow(color: isChosen ? .green.opacity(0.15) : .black.opacity(0.04), radius: isChosen ? 12 : 6, x: 0, y: 4)
    }


    private func goalPlanSequentialCard(plan: CalculatedGoalPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Plan 1: Standard Sequential", systemImage: "arrow.right.circle.fill")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.blue)
                Spacer()
                Text("1 Goal at a Time")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.12), in: Capsule())
            }

            Text("Full monthly savings are dedicated to \(plan.name) over its planned horizon of \(plan.yearsFromNow).0 years (\(plan.yearsFromNow * 12) months). Subsequent goals wait in queue.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                timelineStepRow(month: "Month 1–\(plan.yearsFromNow * 12)", title: "Focus on \(plan.name)", desc: "100% surplus allocated. Completes in Month \(plan.yearsFromNow * 12).", color: .blue)
                timelineStepRow(month: "Month \(plan.yearsFromNow * 12 + 1)+", title: "Next Priority Goal Begins", desc: "Pipeline goals start only after \(plan.name) is fully achieved.", color: .secondary)
            }

            HStack {
                Text("Simultaneous Goals Running:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("1 Goal (Single-Thread)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.blue.opacity(0.2), lineWidth: 1)
        }
    }

    private func goalPlanAcceleratedCard(plan: CalculatedGoalPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Plan 2: Accelerated Early Completion", systemImage: "bolt.badge.clock.fill")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.purple)
                Spacer()
                Text("2 Goals Simultaneously 🔥")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.purple.opacity(0.12), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Time period was \(plan.yearsFromNow).0 years, but goal achieved in 1.2 years (14.4 months)!")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.accentColor)

                Text("With 14% portfolio alpha and step-up savings, \(plan.name) reaches 100% target corpus early, unlocking your surplus ahead of schedule.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                timelineStepRow(month: "Month 1–14", title: "\(plan.name) Completed (1.2 Yrs)!", desc: "100% target corpus achieved 9.6 months earlier than planned.", color: .green)
                timelineStepRow(month: "Month 15–\(max(24, plan.yearsFromNow * 12))", title: "Run 2 Goals Simultaneously in Parallel!", desc: "From Month 15 onwards, your surplus is liberated early! You now run \(plan.name) completion buffer AND the next priority goal concurrently in parallel!", color: .purple)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Time Saved")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("9.6 Months Early")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.green)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Parallel Execution")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("2 Goals Running Concurrently")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.purple)
                }
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.purple.opacity(0.3), lineWidth: 1.5)
        }
    }

    private func goalPlanDualTrackCard(plan: CalculatedGoalPlan) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Plan 3: Pro-Rata Dual-Track", systemImage: "arrow.triangle.merge")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.orange)
                Spacer()
                Text("Parallel from Day 1")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }

            Text("Split the monthly surplus from Day 1 between \(plan.name) and the next priority milestone so both advance simultaneously.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                timelineStepRow(month: "Day 1 Split", title: "65% Surplus to \(plan.name)", desc: "\(plan.name) completes in ~\(String(format: "%.1f", Double(plan.yearsFromNow) * 1.15)) years.", color: .orange)
                timelineStepRow(month: "Day 1 Split", title: "35% Surplus to Next Goal", desc: "Next goal is simultaneously 45% funded on the same date!", color: .teal)
            }

            HStack {
                Text("Simultaneous Goals Running:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("2 Goals from Day 1")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.orange.opacity(0.2), lineWidth: 1)
        }
    }

    private func goalSimulationComparisonMatrix(plan: CalculatedGoalPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Scenario Comparison Summary")
                .font(.subheadline.weight(.bold))

            HStack(spacing: 8) {
                comparisonColumn(title: "Sequential", months: "\(plan.yearsFromNow * 12) Mo", parallel: "1 Goal", highlight: false)
                comparisonColumn(title: "Accelerated", months: "14.4 Mo", parallel: "2 Goals 🔥", highlight: true)
                comparisonColumn(title: "Dual-Track", months: "\(Int(Double(plan.yearsFromNow * 12) * 1.15)) Mo", parallel: "2 Goals", highlight: false)
            }
        }
        .padding(14)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Inline Goal Customize Sheet
    private func inlineGoalCustomizeSheet(plan: CalculatedGoalPlan) -> some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(goalTint(for: plan.category).opacity(0.14))
                                .frame(width: 48, height: 48)
                            Image(systemName: goalIcon(for: plan.category))
                                .font(.system(size: 22, weight: .bold))
                                .foregroundStyle(goalTint(for: plan.category))
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(plan.name)
                                .font(.title3.weight(.bold))
                            Text("Updates recalculate the Master Plan immediately")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Target Budget / Base Cost
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Current Estimated Budget (₹)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)

                        TextField("Amount (e.g. 2500000)", text: $customizeAmountText)
                            .keyboardType(.decimalPad)
                            .font(.title3.weight(.bold).monospacedDigit())
                            .padding(14)
                            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach([1_000_000.0, 1_500_000.0, 2_000_000.0, 2_500_000.0, 3_500_000.0, 5_000_000.0, 10_000_000.0], id: \.self) { amt in
                                    Button {
                                        customizeAmountText = String(format: "%.0f", amt)
                                    } label: {
                                        Text(amt.toCurrency())
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(
                                                (parseFinancialAmount(customizeAmountText) == amt) ? Color.accentColor : Color.primary.opacity(0.06),
                                                in: Capsule()
                                            )
                                            .foregroundStyle((parseFinancialAmount(customizeAmountText) == amt) ? .white : .primary)
                                    }
                                }
                            }
                        }
                    }

                    // Timeline (Years from now)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Target Timeline")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(customizeYears) \(customizeYears == 1 ? "Year" : "Years") from now")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Color.accentColor)
                        }

                        Stepper(value: $customizeYears, in: 1...30) {
                            Text("Horizon: \(customizeYears * 12) Months")
                                .font(.subheadline)
                        }
                        .padding(14)
                        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
                    }

                    // Live calculation preview
                    if let parsedAmt = parseFinancialAmount(customizeAmountText) {
                        let inflation = journey.assumptions.inflationRate ?? 0.06
                        let futureTarget = parsedAmt * pow(1 + inflation, Double(customizeYears))
                        let months = Double(customizeYears * 12)
                        let returnRate: Double = customizeYears < 3 ? 0.07 : (customizeYears < 7 ? 0.10 : (journey.assumptions.investmentReturnRate ?? 0.11))
                        let monthlyRate = returnRate / 12.0
                        let newSIP = monthlyRate > 0 ? (futureTarget * monthlyRate) / (pow(1 + monthlyRate, months) - 1) : futureTarget / months

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Live Recalculation Preview:")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            HStack {
                                Text("New Target Corpus (at \(Int(inflation * 100))% infl.):")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(futureTarget.toCurrency())
                                    .font(.caption2.weight(.bold))
                            }
                            HStack {
                                Text("New Recommended Monthly SIP:")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(newSIP.toCurrency() + " / mo")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(12)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        if let newAmount = parseFinancialAmount(customizeAmountText) {
                            let matchedDraft = journey.goalDrafts.first(where: { $0.id == plan.id })
                            let goalInflation: Double = {
                                if let custom = matchedDraft?.customInflationRate { return custom }
                                if let variant = matchedDraft?.planVariant {
                                    if let weddingRate = weddingScaleInflation(for: variant) { return weddingRate }
                                    if let vehicleRate = vehicleTypeInflation(for: variant) { return vehicleRate }
                                    if let homeRate = homePropertyInflation(for: variant) { return homeRate }
                                }
                                return journey.assumptions.inflationRate ?? 0.06
                            }()
                            let futureTarget = newAmount * pow(1 + goalInflation, Double(customizeYears))
                            updateGoalDraft(plan.id) { draft in
                                draft.targetAmount = newAmount
                                draft.customTargetCorpus = futureTarget
                                draft.customTenure = customizeYears
                                draft.targetYearsFromNow = customizeYears
                                draft.targetDate = Calendar.current.date(byAdding: .year, value: customizeYears, to: Date())
                            }
                            if var profile = appState.currentProfile,
                               let goalIdx = profile.goals.firstIndex(where: { $0.id == plan.id || $0.goalName.localizedCaseInsensitiveCompare(plan.name) == .orderedSame }) {
                                profile.goals[goalIdx].targetAmount = futureTarget
                                profile.goals[goalIdx].targetDate = Calendar.current.date(byAdding: .year, value: customizeYears, to: Date()) ?? profile.goals[goalIdx].targetDate
                                appState.currentProfile = profile
                                appState.syncProfile()
                            }
                        }
                        customizingGoalID = nil
                    } label: {
                        Text("Apply & Update Master Plan")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .background(AppTheme.accentGradient, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(.top, 4)
                }
                .padding(20)
            }
            .navigationTitle("Customize Plan Parameters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        customizingGoalID = nil
                    }
                }
            }
        }
    }

    // MARK: - Goal Simulation Sheet (3 Plans & Early Finish Scenario)
    private var goalSimulationSheet: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    // Header Card
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Dynamic Goal Simulation")
                            .font(.title2.weight(.bold))
                        Text("Simulation based on recorded ₹43,000 monthly surplus and timeline data.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // Scenario Picker
                    Picker("Simulation Scenario", selection: $selectedSimulationPlan) {
                        Text("Sequential").tag(0)
                        Text("Accelerated (1.2Y) 🚀").tag(1)
                        Text("Dual-Track").tag(2)
                    }
                    .pickerStyle(.segmented)

                    if selectedSimulationPlan == 0 {
                        simulationSequentialCard
                    } else if selectedSimulationPlan == 1 {
                        simulationAcceleratedCard
                    } else {
                        simulationDualTrackCard
                    }

                    // Comparison Matrix
                    simulationComparisonMatrix
                }
                .padding(20)
            }
            .navigationTitle("Goal Simulation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        showSimulationSheet = false
                    }
                    .font(.headline.weight(.semibold))
                }
            }
        }
    }

    private var simulationSequentialCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Plan 1: Standard Sequential", systemImage: "arrow.right.circle.fill")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.blue)
                Spacer()
                Text("1 Goal at a Time")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.blue.opacity(0.12), in: Capsule())
            }

            Text("All available ₹43,000 monthly surplus is dedicated strictly to Goal 1 (e.g. \(calculatedGoalPlans.first?.name ?? "Marriage")) over its full 2.0-year horizon.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                timelineStepRow(month: "Month 1–24", title: "Focus on \(calculatedGoalPlans.first?.name ?? "Marriage")", desc: "100% surplus (₹43k/mo) deployed. Target reached in Month 24.", color: .blue)
                timelineStepRow(month: "Month 25+", title: "Pipeline Goals Begin", desc: "Next goal in line (\(calculatedGoalPlans.dropFirst().first?.name ?? "Children")) only starts after Year 2.", color: .secondary)
            }

            HStack {
                Text("Simultaneous Goals Running:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("1 Goal (Single-Thread)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.blue.opacity(0.2), lineWidth: 1)
        }
    }

    private var simulationAcceleratedCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Plan 2: Accelerated Early Completion", systemImage: "bolt.badge.clock.fill")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.purple)
                Spacer()
                Text("2 Goals Simultaneously 🔥")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.purple)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.purple.opacity(0.12), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Target was 2.0 Years, but Achieved in 1.2 Years (14.4 Months)!")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.accentColor)

                Text("With 14% portfolio return and 12% annual savings step-up, Goal 1 is 100% funded **9.6 months earlier** than planned.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .background(Color.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                timelineStepRow(month: "Month 1–14", title: "\(calculatedGoalPlans.first?.name ?? "Marriage") Completed (1.2 Yrs)!", desc: "Target corpus achieved 9.6 months early.", color: .green)
                timelineStepRow(month: "Month 15–36", title: "Run 2 Goals Simultaneously in Parallel!", desc: "Surplus of ₹43k/mo is liberated early! You now fund Goal 2 (\(calculatedGoalPlans.dropFirst().first?.name ?? "Children")) & Goal 3 concurrently without waiting!", color: .purple)
            }

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Time Saved")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("9.6 Months Early")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.green)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Parallel Goals Unlocked")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("2 Goals Concurrently")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.purple)
                }
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.purple.opacity(0.3), lineWidth: 1.5)
        }
    }

    private var simulationDualTrackCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Plan 3: Pro-Rata Dual-Track", systemImage: "arrow.triangle.merge")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.orange)
                Spacer()
                Text("Parallel from Day 1")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.12), in: Capsule())
            }

            Text("Split the ₹43,000 monthly surplus right from Month 1 across your top two goals.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                timelineStepRow(month: "Day 1 Split", title: "₹28,000/mo to \(calculatedGoalPlans.first?.name ?? "Goal 1")", desc: "Goal 1 completes in ~2.3 years.", color: .orange)
                timelineStepRow(month: "Day 1 Split", title: "₹15,000/mo to \(calculatedGoalPlans.dropFirst().first?.name ?? "Goal 2")", desc: "Goal 2 is simultaneously 45% funded on the same date!", color: .teal)
            }

            HStack {
                Text("Simultaneous Goals Running:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("2 Goals from Month 1")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
            }
            .padding(10)
            .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(16)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18).stroke(Color.orange.opacity(0.2), lineWidth: 1)
        }
    }

    private var simulationComparisonMatrix: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Scenario Comparison Summary")
                .font(.subheadline.weight(.bold))

            HStack(spacing: 8) {
                comparisonColumn(title: "Sequential", months: "24 Mo", parallel: "1 Goal", highlight: false)
                comparisonColumn(title: "Accelerated", months: "14.4 Mo", parallel: "2 Goals 🔥", highlight: true)
                comparisonColumn(title: "Dual-Track", months: "28 Mo", parallel: "2 Goals", highlight: false)
            }
        }
        .padding(14)
        .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func comparisonColumn(title: String, months: String, parallel: String, highlight: Bool) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(highlight ? Color.purple : .secondary)
            Text(months)
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
            Text(parallel)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(highlight ? Color.purple : .secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(highlight ? Color.purple.opacity(0.1) : Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func timelineStepRow(month: String, title: String, desc: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(month)
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(color, in: RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Text(desc)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func actionPhaseCard<Content: View>(_ badge: String, _ title: String, _ tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(badge)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(tint, in: Capsule())
                Text(title)
                    .font(.subheadline.weight(.bold))
                Spacer()
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        }
    }

    private func actionItemRow(_ text: String, _ icon: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .font(.system(size: 15))
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
        }
    }

    // MARK: - Reordering Priority Content & Auto-Align
    private var prioritiesContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tap arrows to set priority rank:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    autoAlignDatesByPriority()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "wand.and.stars")
                        Text("Auto-Align Dates")
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.1), in: Capsule())
                }
            }

            ForEach(Array(priorityItems.enumerated()), id: \.element.id) { index, item in
                HStack(spacing: 10) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(goalTint(for: item.category), in: Circle())

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.subheadline.weight(.bold))
                        Text(item.detail.isEmpty ? "Date & amount not set" : item.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    HStack(spacing: 4) {
                        Button {
                            movePriority(item.id, by: -1)
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.caption.weight(.bold))
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.06), in: Circle())
                        }
                        .disabled(index == 0)

                        Button {
                            movePriority(item.id, by: 1)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.caption.weight(.bold))
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.06), in: Circle())
                        }
                        .disabled(index == priorityItems.count - 1)
                    }
                }
                .padding(10)
                .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    // MARK: - Smart Presets & Automation Logic
    private func smartPreset(for category: String, rank: Int) -> (amount: Double, years: Int) {
        let norm = category.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if norm.contains("marriage") || norm.contains("wedding") {
            return (2_500_000, max(2, min(4, rank + 1)))
        } else if norm.contains("travel") || norm.contains("trip") {
            return (1_000_000, max(1, min(3, rank)))
        } else if norm.contains("vehicle") || norm.contains("car") || norm.contains("bike") {
            return (2_000_000, max(2, min(4, rank + 1)))
        } else if norm.contains("child") {
            return (4_000_000, max(3, min(6, rank + 2)))
        } else if norm.contains("education") || norm.contains("school") || norm.contains("college") {
            return (5_000_000, max(4, min(8, rank + 3)))
        } else if norm.contains("home") || norm.contains("house") {
            return (6_000_000, max(5, min(10, rank + 4)))
        } else if norm.contains("wealth") || norm.contains("build wealth") {
            return (10_000_000, max(7, min(15, rank + 5)))
        } else if norm.contains("retirement") {
            return (20_000_000, max(15, 25))
        } else if norm.contains("business") {
            return (2_500_000, max(3, min(6, rank + 2)))
        } else {
            return (1_500_000, max(2, min(5, rank + 1)))
        }
    }

    private func ensurePresetsForAllDrafts() {
        var updated = journey
        var changed = false
        for i in 0..<updated.goalDrafts.count {
            let preset = smartPreset(for: updated.goalDrafts[i].category, rank: i + 1)
            if updated.goalDrafts[i].targetAmount == nil || updated.goalDrafts[i].targetAmount == 0 {
                updated.goalDrafts[i].targetAmount = preset.amount
                changed = true
            }
            if updated.goalDrafts[i].targetDate == nil {
                updated.goalDrafts[i].targetDate = Calendar.current.date(byAdding: .year, value: preset.years, to: Date())
                changed = true
            }
        }
        if changed {
            appState.updateFinancialPlanningJourney(updated)
        }
    }

    private func autoAlignDatesByPriority() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        var updated = journey
        let order = priorityItems.map(\.id)
        for (index, id) in order.enumerated() {
            if let draftIndex = updated.goalDrafts.firstIndex(where: { $0.id == id }) {
                let category = updated.goalDrafts[draftIndex].category
                let preset = smartPreset(for: category, rank: index + 1)
                let years = max(index + 2, preset.years)
                updated.goalDrafts[draftIndex].targetDate = Calendar.current.date(byAdding: .year, value: years, to: Date())
            }
        }
        appState.updateFinancialPlanningJourney(updated)
    }

    private func toggleGoalDraft(category: String, name: String) {
        var updated = journey
        if let existing = updated.goalDrafts.first(where: { $0.category == category }) {
            updated.goalDrafts.removeAll { $0.id == existing.id }
        } else {
            let rank = updated.goalDrafts.count + 1
            let preset = smartPreset(for: category, rank: rank)
            let presetDate = Calendar.current.date(byAdding: .year, value: preset.years, to: Date())
            let newDraft = FinancialPlanningGoalDraft(
                name: name,
                category: category,
                targetDate: presetDate,
                targetAmount: preset.amount,
                priority: min(3, max(1, rank <= 2 ? 1 : rank <= 4 ? 2 : 3))
            )
            updated.goalDrafts.append(newDraft)
        }
        appState.updateFinancialPlanningJourney(updated)
    }

    private func addCustomGoal() {
        let name = customGoalName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var updated = journey
        let rank = updated.goalDrafts.count + 1
        let preset = smartPreset(for: name, rank: rank)
        let presetDate = Calendar.current.date(byAdding: .year, value: preset.years, to: Date())
        updated.goalDrafts.append(FinancialPlanningGoalDraft(
            name: name,
            category: "Custom",
            targetDate: presetDate,
            targetAmount: preset.amount,
            priority: 2
        ))
        appState.updateFinancialPlanningJourney(updated)
        customGoalName = ""
    }

    private func updateGoalDraft(_ id: UUID, update: (inout FinancialPlanningGoalDraft) -> Void) {
        var updated = journey
        guard let index = updated.goalDrafts.firstIndex(where: { $0.id == id }) else { return }
        update(&updated.goalDrafts[index])
        appState.updateFinancialPlanningJourney(updated)
    }

    private func removeGoalDraft(_ id: UUID) {
        var updated = journey
        updated.goalDrafts.removeAll { $0.id == id }
        appState.updateFinancialPlanningJourney(updated)
    }

    private func movePriority(_ goalID: UUID, by offset: Int) {
        let currentOrder = priorityItems.map(\.id)
        guard let current = currentOrder.firstIndex(of: goalID) else { return }
        let target = min(max(current + offset, 0), currentOrder.count - 1)
        guard current != target else { return }
        var updated = journey
        var reordered = currentOrder
        let moved = reordered.remove(at: current)
        reordered.insert(moved, at: target)
        updated.goalPriorityIDs = reordered
        appState.updateFinancialPlanningJourney(updated)
    }

    // MARK: - Helper Methods & UI Wrappers
    private func journeySection<Content: View>(_ title: String, icon: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(tint.opacity(0.12))
                        .frame(width: 32, height: 32)
                    Image(systemName: icon)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(tint)
                }
                Text(title)
                    .font(.headline.weight(.bold))
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        }
    }

    private func positionRow(_ title: String, value: String?) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value ?? "Not recorded")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(value == nil ? Color.secondary : Color.primary)
        }
        .padding(.vertical, 4)
    }

    private func goalTint(for category: String) -> Color {
        switch category {
        case "Marriage", "Wedding": return .pink
        case "Children": return .orange
        case "Build Wealth", "Wealth Creation": return .indigo
        case "Education": return .blue
        case "Home", "Home Purchase": return .green
        case "Vehicle": return .orange
        case "Travel", "Travel / Trip": return .cyan
        case "Retirement": return .purple
        case "Business Fund": return .teal
        default: return .blue
        }
    }

    private func goalIcon(for category: String) -> String {
        switch category {
        case "Marriage", "Wedding": return "heart.fill"
        case "Children": return "figure.2.and.child.holdinghands"
        case "Build Wealth", "Wealth Creation": return "chart.line.uptrend.xyaxis"
        case "Education": return "book.fill"
        case "Home", "Home Purchase": return "house.fill"
        case "Vehicle": return "car.fill"
        case "Travel", "Travel / Trip": return "airplane"
        case "Retirement": return "leaf.fill"
        case "Business Fund": return "briefcase.fill"
        default: return "target"
        }
    }

    private func priorityLabel(_ priority: Int) -> String {
        switch priority {
        case 1: return "High"
        case 3: return "Low"
        default: return "Medium"
        }
    }

    private func priorityColor(_ priority: Int) -> Color {
        switch priority {
        case 1: return .red
        case 3: return .green
        default: return .orange
        }
    }

    private func advance(to next: FinancialPlanningPhase) {
        var updated = journey
        updated.currentPhase = next
        appState.updateFinancialPlanningJourney(updated)
    }

}

private struct GoalDraftAmountField: View {
    let amount: Double?
    let placeholder: String
    let onCommit: (Double?) -> Void

    @State private var text: String
    @FocusState private var isFocused: Bool

    init(
        amount: Double?,
        placeholder: String = "Or enter custom amount · e.g. 15L or 2Cr",
        onCommit: @escaping (Double?) -> Void
    ) {
        self.amount = amount
        self.placeholder = placeholder
        self.onCommit = onCommit
        _text = State(initialValue: amount.map { String(format: "%.0f", $0) } ?? "")
    }

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(.default)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .focused($isFocused)
            .onSubmit {
                commit()
                isFocused = false
            }
            .onChange(of: isFocused) { wasFocused, isFocused in
                if wasFocused && !isFocused { commit() }
            }
            .onChange(of: amount) { _, newAmount in
                guard !isFocused else { return }
                text = newAmount.map { String(format: "%.0f", $0) } ?? ""
            }
            .font(.subheadline)
            .padding(10)
            .background(Color(UIColor.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
    }

    private func commit() {
        onCommit(parseFinancialAmount(text))
    }
}

// MARK: - Goal Draft Quick Editor Sheet
private struct GoalDraftQuickEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FinancialPlanningGoalDraft
    @State private var amountText: String
    @State private var inflationText: String
    @State private var showAmountError = false
    @FocusState private var focusedField: Field?
    let onSave: (FinancialPlanningGoalDraft) -> Void

    private enum Field {
        case amount
        case inflation
    }

    init(draft: FinancialPlanningGoalDraft, onSave: @escaping (FinancialPlanningGoalDraft) -> Void) {
        _draft = State(initialValue: draft)
        _amountText = State(initialValue: draft.targetAmount.map { String(format: "%.0f", $0) } ?? "")
        _inflationText = State(initialValue: draft.customInflationRate.map { String(format: "%.2f", $0 * 100) } ?? "")
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Goal Details") {
                    TextField("Goal Name", text: $draft.name)
                    Picker("Priority", selection: $draft.priority) {
                        Text("High 🔥").tag(1)
                        Text("Medium ⚡️").tag(2)
                        Text("Low 🌿").tag(3)
                    }
                }

                Section("Timeline") {
                    DatePicker("Target Date", selection: Binding(
                        get: { draft.targetDate ?? Calendar.current.date(byAdding: .year, value: 3, to: Date())! },
                        set: { draft.targetDate = $0 }
                    ), displayedComponents: .date)
                }

                Section("Target Amount") {
                    TextField("Amount · e.g. 25L or 1.5Cr", text: $amountText)
                        .keyboardType(.default)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .amount)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                }

                Section("Goal Inflation") {
                    TextField("Annual rate in % · leave blank for plan default", text: $inflationText)
                        .keyboardType(.decimalPad)
                        .focused($focusedField, equals: .inflation)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                    Text("A custom rate overrides the rate selected in your planning assumptions for this goal.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Edit Milestone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let amt = parseFinancialAmount(amountText), amt > 0 else {
                            showAmountError = true
                            return
                        }
                        draft.targetAmount = amt
                        let cleanedInflation = inflationText.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleanedInflation.isEmpty {
                            draft.customInflationRate = nil
                        } else if let rate = Double(cleanedInflation), rate.isFinite, rate >= 0, rate <= 100 {
                            draft.customInflationRate = rate / 100
                        }
                        onSave(draft)
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
            .alert("Enter a target amount", isPresented: $showAmountError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("Enter an amount such as 25L, 1.5Cr, or 2500000 before saving this goal.")
            }
        }
    }
}

// MARK: - Planning Assumption Enum
private enum PlanningAssumption: String, CaseIterable, Identifiable {
    case inflation
    case income
    case expenses
    case investmentReturn

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inflation: return "Annual Inflation Rate"
        case .income: return "Annual Income Growth"
        case .expenses: return "Annual Expense Growth"
        case .investmentReturn: return "Annual Portfolio Return"
        }
    }

    var detail: String {
        switch self {
        case .inflation: return "Applied to goal target purchasing power (India avg: 6%)"
        case .income: return "Expected annual salary / business growth (avg: 8-10%)"
        case .expenses: return "Annual cost of living escalations (avg: 5-7%)"
        case .investmentReturn: return "Estimated long-term blended equity/debt CAGR (10-12%)"
        }
    }

    var symbol: String {
        switch self {
        case .inflation: return "chart.line.uptrend.xyaxis"
        case .income: return "arrow.up.right"
        case .expenses: return "arrow.down.right"
        case .investmentReturn: return "chart.pie.fill"
        }
    }

    var tint: Color {
        switch self {
        case .inflation: return .orange
        case .income: return .green
        case .expenses: return .pink
        case .investmentReturn: return .blue
        }
    }

    var keyPath: WritableKeyPath<FinancialPlanningAssumptions, Double?> {
        switch self {
        case .inflation: return \.inflationRate
        case .income: return \.incomeGrowthRate
        case .expenses: return \.expenseGrowthRate
        case .investmentReturn: return \.investmentReturnRate
        }
    }
}

// MARK: - Assumption Value Editor
private struct AssumptionValueEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool
    @State private var valueText: String
    let assumption: PlanningAssumption
    let value: Double?
    let onSave: (Double?) -> Void

    init(assumption: PlanningAssumption, value: Double?, onSave: @escaping (Double?) -> Void) {
        self.assumption = assumption
        self.value = value
        self.onSave = onSave
        _valueText = State(initialValue: value.map { String($0 * 100) } ?? "")
    }

    private var parsedValue: Double? {
        guard let number = Double(valueText), number.isFinite, (0...100).contains(number) else { return nil }
        return number / 100
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(assumption.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    TextField("Set", text: $valueText)
                        .keyboardType(.decimalPad)
                        .focused($isFocused)
                        .font(.system(.largeTitle, design: .rounded).weight(.bold))
                        .multilineTextAlignment(.trailing)
                        .fixedSize()
                    Text("%")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .center)
                .background(Color(UIColor.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))

                Text("Enter a value from 0% to 100%. This updates all future projections transparently.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)
            }
            .padding(22)
            .navigationTitle(assumption.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(parsedValue)
                        dismiss()
                    }
                    .disabled(parsedValue == nil)
                }
            }
        }
    }
}

// MARK: - Planning Event Editor
private struct PlanningEventEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var event: FinancialPlanningEvent
    @State private var estimatedCostText: String
    @State private var currentFundingText: String
    @State private var durationMonthsText: String
    @State private var showInvalidAmount = false
    let goals: [AstraGoal]
    let onSave: (FinancialPlanningEvent) -> Void

    init(event: FinancialPlanningEvent, goals: [AstraGoal], onSave: @escaping (FinancialPlanningEvent) -> Void) {
        _event = State(initialValue: event)
        _estimatedCostText = State(initialValue: event.currentEstimatedCost.map { String($0) } ?? "")
        _currentFundingText = State(initialValue: event.currentFunding.map { String($0) } ?? "")
        _durationMonthsText = State(initialValue: event.durationMonths.map { String($0) } ?? "")
        self.goals = goals
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Event Info") {
                    TextField("Event Name", text: $event.name)
                    Picker("Status", selection: $event.status) {
                        ForEach(PlanningEventStatus.allCases) { status in Text(status.rawValue).tag(status) }
                    }
                    Picker("Priority", selection: $event.priority) {
                        Text("High 🔥").tag(1)
                        Text("Medium ⚡️").tag(2)
                        Text("Low 🌿").tag(3)
                    }
                }

                Section("Timeline") {
                    Toggle("Set a target date", isOn: Binding(
                        get: { event.targetDate != nil },
                        set: { event.targetDate = $0 ? (event.targetDate ?? Date()) : nil }
                    ))
                    if event.targetDate != nil {
                        DatePicker("Target Date", selection: Binding(
                            get: { event.targetDate ?? Date() },
                            set: { event.targetDate = $0 }
                        ), displayedComponents: .date)
                    }
                }

                Section("Financials") {
                    TextField(event.frequency == .recurring ? "Estimated annual cost today" : "Estimated cost today", text: $estimatedCostText)
                        .keyboardType(.decimalPad)
                    TextField("Already saved for this event", text: $currentFundingText)
                        .keyboardType(.decimalPad)
                    Picker("Related Goal", selection: $event.linkedGoalID) {
                        Text("None").tag(UUID?.none)
                        ForEach(goals) { goal in Text(goal.goalName).tag(Optional(goal.id)) }
                    }
                    Picker("Frequency", selection: $event.frequency) {
                        ForEach(PlanningEventFrequency.allCases) { frequency in Text(frequency.rawValue).tag(frequency) }
                    }
                    Toggle("Fund event from investments in scenario", isOn: $event.fundingFromInvestments)
                }
            }
            .navigationTitle(event.name.isEmpty ? "New Life Event" : "Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        event.name = event.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !event.name.isEmpty else { return }
                        event.currentEstimatedCost = parseFinancialAmount(estimatedCostText)
                        event.currentFunding = parseFinancialAmount(currentFundingText)
                        event.durationMonths = Int(durationMonthsText.trimmingCharacters(in: .whitespacesAndNewlines))
                        onSave(event)
                        dismiss()
                    }
                    .disabled(event.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
