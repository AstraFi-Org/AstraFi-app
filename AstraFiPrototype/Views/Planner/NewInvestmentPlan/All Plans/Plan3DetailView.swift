import SwiftUI
import Charts

struct Plan3DetailView: View {
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.dismiss) var dismiss
    @Environment(AppStateManager.self) var appState
    @Environment(TrackerViewModel.self) var trackerVM

    var input: InvestmentPlanInputModel
    var result: Plan3Result
    var isFromTracker: Bool = false
    var isFromFinancialJourney: Bool = false
    var onSaveJourneyPlan: ((InvestmentPlanInputModel) -> Void)? = nil

    @State private var selectedScenario: String = "Moderate"
    @State private var investmentMode: String = "Lumpsum"
    @State private var lumpsumPhases: Int = 5
    @State private var isEMIDeductionOn: Bool = false
    @State private var showingSaveAlert = false
    @State private var alertMessage = ""
    @State private var showAssumptionsAlert = false
    @State private var journeyPlanSaved = false

    @State private var currentResult: Plan3Result? = nil
    @State private var loanOverride: Double = 0
    @State private var tenureOverride: Int = 5
    @State private var bankName: String = ""
    @State private var interestRate: Double = 10.5
    @State private var emiFrequency: EMIFrequency = .monthly
    @State private var interestType: InterestType = .compounded
    @State private var historicalPeriodYears: Int = 10
    @State private var selectedYearIndex: Int = 0
    @State private var expandedMonth: String? = "Jan"
    @State private var showingAllAssetsInfo = false

    private var activeResult: Plan3Result { currentResult ?? result }

    private var currentStrategy: LeveragedStrategyResult {
        switch selectedScenario {
        case "Conservative": return activeResult.conservative
        case "Moderate": return activeResult.moderate
        case "Aggressive": return activeResult.aggressive
        default: return activeResult.moderate
        }
    }

    private var totalInvested: Double {
        let lumpsum = activeResult.loanAmount 
        let totalEMIs = isEMIDeductionOn ? 0 : currentStrategy.totalEMIPaid
        return lumpsum + totalEMIs
    }

    private var currentPortfolio: PortfolioBlueprint? {
        switch selectedScenario {
        case "Conservative":
            return activeResult.conservativePortfolio ?? activeResult.portfolio
        case "Aggressive":
            return activeResult.aggressivePortfolio ?? activeResult.portfolio
        default:
            return activeResult.moderatePortfolio ?? activeResult.portfolio
        }
    }

    private var planAssets: [PortfolioAsset] {
        guard let p = currentPortfolio else { return [] }
        let loanAmt = activeResult.loanAmount
        return p.allocations.map { allocation in
            let invested = loanAmt * (allocation.percentage / 100)
            // Growth is proportional across assets in this simple model
            let growthRatio = currentStrategy.finalValue / Swift.max(1, loanAmt)
            let expectedVal = invested * growthRatio
            
            return PortfolioAsset(
                id: allocation.id,
                name: allocation.name,
                monthlyInvestment: invested,
                expectedValue: expectedVal,
                riskLevel: allocation.riskLevel,
                role: allocation.role,
                description: allocation.description,
                fundExamples: allocation.fundExamples,
                howItWorks: allocation.howItWorks,
                whyIncluded: allocation.whyIncluded,
                returns5Y: allocation.returns5Y,
                returns10Y: allocation.returns10Y,
                returns15Y: allocation.returns15Y,
                benchmarkIndex: allocation.benchmarkIndex,
                sourceName: allocation.sourceName,
                sourceURL: allocation.sourceURL
            )
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(spacing: 16) {
                    targetVsEstimatedCard
                    assumptionsWarningSection
                    leveragedGraphCard
                    interactiveAdjusters
                    riskTypeSection
                    totalInvestmentCard
                    scenarioTable
                    repaymentStrategyCard
                    
                    emiBreakdownCard
                    bankDetailsCard
                    
                    strategyBuilderCard
                    yearlyBreakdownCard
                    monthlyPerformanceTable
                    
                    recommendationCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, (!isFromTracker && !isFromFinancialJourney) ? 120 : 36)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollDismissesKeyboard(.interactively)
            .background(AppTheme.appBackground(for: colorScheme))

            if !isFromTracker && !isFromFinancialJourney {
                savePlanFooter
            }
        }
        .ignoresSafeArea(.keyboard)
        .onAppear {
            loanOverride = InvestmentPlannerEngine.parseAmount(input.targetAmount)
            tenureOverride = Int(input.timePeriod) ?? 5
            bankName = input.bankName ?? ""
            interestRate = input.interestRate ?? 10.5
            recalculate()
        }
        .navigationTitle("Loan Stress Test")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isFromFinancialJourney {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        var savedInput = input
                        savedInput.targetAmount = String(Int(loanOverride))
                        savedInput.timePeriod = String(tenureOverride)
                        savedInput.bankName = bankName
                        savedInput.interestRate = interestRate
                        onSaveJourneyPlan?(savedInput)
                        journeyPlanSaved = true
                    } label: {
                        Text(journeyPlanSaved ? "Saved" : "Save")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(journeyPlanSaved ? Color.green : Color.accentColor)
                    }
                }
            }
        }
        .alert("Action Successful", isPresented: $showingSaveAlert) {
             Button("View in Tracker") { 
                 appState.selectedTab = 2
                 dismiss()
             }
             Button("OK", role: .cancel) { }
        } message: {
            Text(alertMessage)
        }
        .alert("Plan Assumptions", isPresented: $showAssumptionsAlert) {
            Button("Got It", role: .cancel) { }
        } message: {
            Text("The selected historical period sets a compounded annual benchmark-proxy rate for this illustration. It does not replay the exact order of past market returns, and future results can differ.")
        }
        .sheet(isPresented: $showingAllAssetsInfo) {
            AllAssetsInfoSheet(assets: planAssets, selectedHistoricalYears: historicalPeriodYears)
        }
    }

    private var savePlanFooter: some View {
        let purpose = input.purposeOfInvestment.isEmpty ? "General" : input.purposeOfInvestment
        let planName = "Loan Stress Test - \(purpose)"
        let isSaved = trackerVM.savedPlanNames.contains(planName)
        let isFollowed = trackerVM.followedPlanNames.contains(planName)

        return HStack(spacing: 12) {
            Button(action: {
                if isSaved {
                    trackerVM.unsavePlan(planName: planName)
                    alertMessage = "Plan removed."
                } else {
                    var inputToSave = input
                    inputToSave.targetAmount = String(Int(loanOverride))
                    inputToSave.timePeriod = String(tenureOverride)
                    inputToSave.bankName = bankName
                    inputToSave.interestRate = interestRate
                    trackerVM.savePlan(planName: planName, input: inputToSave)
                    alertMessage = "Plan saved to 'Saved Illustrations'."
                }
                showingSaveAlert = true
            }) {
                HStack {
                    Text(isSaved ? "Saved" : "Save")
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(isSaved ? Color.gray.opacity(0.1) : Color.blue.opacity(0.1))
                .foregroundColor(isSaved ? .gray : .blue)
                .cornerRadius(12)
            }

            Button(action: {
                if isFollowed {
                    trackerVM.unfollowPlan(planName: planName)
                    alertMessage = "You stopped following this plan."
                } else {
                    var inputToFollow = input
                    inputToFollow.targetAmount = String(Int(loanOverride))
                    inputToFollow.timePeriod = String(tenureOverride)
                    inputToFollow.bankName = bankName
                    inputToFollow.interestRate = interestRate
                    trackerVM.followPlan(planName: planName, input: inputToFollow)
                    alertMessage = "Plan added to Followed Plans."
                }
                showingSaveAlert = true
            }) {
                HStack {
                    Text(isFollowed ? "Following" : "Follow")
                }
                .font(.headline).fontWeight(.bold)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(isFollowed ? Color.green : Color.blue)
                .foregroundColor(.white)
                .cornerRadius(12)
                .shadow(color: Color.blue.opacity(0.3), radius: 8, x: 0, y: 4)
            }
        }
        .padding(20)
        .background(
            ZStack {
                BlurView(style: .systemUltraThinMaterial)
                LinearGradient(colors: [Color(UIColor.systemBackground).opacity(0.6), Color(UIColor.systemBackground)], startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
            .frame(height: 100)
        )
    }

    private var targetVsEstimatedCard: some View {
        let target = InvestmentPlannerEngine.parseAmount(input.targetAmount)
        let strat = currentStrategy
        // Net Wealth (In-Hand) = finalValue if deduction (already subtracted), or finalValue - totalEMI if pocket
        let netWealth = isEMIDeductionOn ? strat.finalValue : strat.netProfit
        let grossValue = strat.finalValue + (isEMIDeductionOn ? strat.totalEMIPaid : 0)
        
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Target Amount")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Text("₹\(formatL(target))")
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundColor(.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(AppTheme.cardBackground)
            .cornerRadius(16)
            .shadow(color: AppTheme.adaptiveShadow.opacity(0.3), radius: 6)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text("In-Hand (Net)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                Text("₹\(formatL(netWealth))")
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundColor(netWealth >= 0 ? .blue : .red)
                
                Text("Overall: ₹\(formatL(grossValue))")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(AppTheme.cardBackground)
            .cornerRadius(16)
            .shadow(color: AppTheme.adaptiveShadow.opacity(0.3), radius: 6)
        }
    }

    private var riskTypeSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Investment risk level")
                .font(.headline)
            
            Picker("Investment risk level", selection: $selectedScenario) {
                Text("Low").tag("Conservative")
                Text("Medium").tag("Moderate")
                Text("High").tag("Aggressive")
            }
            .pickerStyle(.segmented)
            .onChange(of: selectedScenario) { _, _ in recalculate() }
        }
        .padding(20)                          // ← add this
            .background(AppTheme.cardBackground)  // ← add this
            .cornerRadius(20)
    }

    private var totalInvestmentCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "indianrupeesign.circle.fill")
                    .foregroundColor(.blue)
                    .font(.title3)
                HStack {
                    Text("Overall Growth Summary")
                        .font(.subheadline)
                        .fontWeight(.bold)
                    Spacer()
                    Text("₹\(formatL(totalInvested))")
                        .font(.subheadline)
                        .fontWeight(.bold)
                    Text("Invested")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(spacing: 8) {
                ScenarioHeaderRow()
                ForEach(activeResult.scenarios) { scenario in
                    ScenarioDataRow(
                        scenario: scenario.name,
                        gainLoss: "\(scenario.gainLoss >= 0 ? "+" : "")₹\(formatL(scenario.gainLoss))",
                        finalValue: "₹\(formatL(scenario.finalValue))",
                        isNegative: scenario.gainLoss < 0
                    )
                }
            }
        }
        .padding(20)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.3), radius: 8)
    }

    private var scenarioTable: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Section Title
            HStack(spacing: 8) {
                Image(systemName: "safari.fill")
                    .foregroundColor(.blue)
                    .font(.title3)
                Text("Illustrative Allocation")
                    .font(.title3)
                    .fontWeight(.black)
                Spacer()
                Button(action: { showingAllAssetsInfo = true }) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.blue.opacity(0.8))
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                // Table Headers
                HStack(spacing: 4) {
                    Text("Asset Category").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Allocation").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary).frame(width: 70, alignment: .trailing)
                    Text("Proxy CAGR (\(historicalPeriodYears)Y)").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary).frame(width: 80, alignment: .trailing)
                    Text("Risk").font(.system(size: 10, weight: .bold)).foregroundColor(.secondary).frame(width: 50, alignment: .trailing)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color.secondary.opacity(0.03))

                // Table Content
                VStack(spacing: 0) {
                    ForEach(planAssets) { asset in
                        let growthVal = InvestmentPlannerEngine.historicalProxyCAGR(for: asset.name, years: historicalPeriodYears)
                        NavigationLink {
                            AllocationFundIntelligenceView(asset: asset, historicalYears: historicalPeriodYears)
                        } label: {
                            InvestmentTableRow(
                                asset: asset,
                                invested: "₹\(formatL(asset.monthlyInvestment))",
                                expected: "₹\(formatL(asset.expectedValue))",
                                growthText: "~\(String(format: "%.1f", growthVal))%",
                                sourceURL: nil
                            )
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        
                        if asset.id != planAssets.last?.id {
                            Divider().padding(.horizontal, 16)
                        }
                    }
                    Divider()
                    
                    // Clarify the benchmark proxy and link the category row to actual fund NAV data.
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(.blue)
                            .font(.system(size: 11))
                        Text("Illustrative \(historicalPeriodYears)Y benchmark proxy; tap a category for matched fund NAV returns.")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("Based on selected proxy period")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.blue.opacity(0.03))
                    
                    Divider()
                    
                    // Strategy Insight Card (Footer)
                    HStack(spacing: 12) {
                        Image(systemName: "lightbulb.fill")
                            .foregroundColor(.orange)
                            .font(.system(size: 14))
                        
                        let riskLevel = AstraRiskLevel(rawValue: selectedScenario.lowercased()) ?? .mid
                        Text(riskLevel.insightText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.05))
                }
                .background(AppTheme.cardBackground)
                .cornerRadius(20)
                .shadow(color: AppTheme.adaptiveShadow.opacity(0.1), radius: 10)
            }
        }
        .padding(20)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
    }

    private var repaymentStrategyCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Repayment Strategy")
                .font(.headline)
            
            Text("How would you like to handle your loan EMIs? This selection changes your net wealth outcome.")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                // Option 1: Automated
                StrategyOptionButton(
                    title: "Automated",
                    subtitle: "Pay from Growth",
                    description: "EMIs are deducted from returns.",
                    isSelected: isEMIDeductionOn,
                    action: { 
                        isEMIDeductionOn = true
                        recalculate()
                    }
                )
                
                // Option 2: Manual
                StrategyOptionButton(
                    title: "Manual",
                    subtitle: "Pay from Pocket",
                    description: "Pay EMIs from monthly savings.",
                    isSelected: !isEMIDeductionOn,
                    action: { 
                        isEMIDeductionOn = false
                        recalculate()
                    }
                )
            }
        }
        .padding(20)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.3), radius: 8)
    }

    private var assumptionsWarningSection: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Important Notice")
                        .font(.subheadline)
                        .fontWeight(.bold)
                    
                    Spacer()
                    
                    Button(action: {
                        showAssumptionsAlert = true
                    }) {
                        Image(systemName: "info.circle")
                            .foregroundColor(.blue)
                            .font(.caption)
                    }
                }
                Text("Educational stress test only. Borrowing to invest can amplify losses and EMI pressure; actual results may be materially different.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Monthly values use the selected period’s compounded annual benchmark-proxy rate, applied evenly for illustration.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(16)
        .background(Color.orange.opacity(0.1))
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.orange.opacity(0.3), lineWidth: 1)
        )
    }

    private var roiSummaryCard: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Expected Market ROI")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("\(String(format: "%.1f", currentPortfolio?.blendedCAGR ?? activeResult.portfolio?.blendedCAGR ?? 0))%")
                    .font(.headline)
                    .foregroundColor(.blue)
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 4) {
                Text("Arb. Strategy Spread")
                    .font(.caption)
                    .foregroundColor(.secondary)
                let spread = (currentStrategy.netProfit / (activeResult.loanAmount > 0 ? activeResult.loanAmount : 1)) * 100
                Text("\(String(format: "%.1f", spread))%")
                    .font(.headline)
                    .foregroundColor(spread >= 0 ? .green : .red)
            }
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.2), radius: 4)
    }

    private func recalculate() {
        let newResult = InvestmentPlannerEngine.recalculatePlan3(
            input: input,
            overridenLoan: loanOverride,
            overridenTenure: tenureOverride,
            overridenBank: bankName.isEmpty ? nil : bankName,
            overridenRate: interestRate > 0 ? interestRate : nil,
            overridenReturn: nil,
            emiFrequency: emiFrequency,
            interestType: interestType,
            investmentMode: investmentMode,
            lumpsumPhases: lumpsumPhases,
            emiFromPocket: !isEMIDeductionOn,
            historicalPeriodYears: historicalPeriodYears
        )
        currentResult = newResult
    }



    private var scenarioComparisonCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Strategy Selection")
                .font(.headline)

            Picker("Strategy Selection", selection: $selectedScenario) {
                ForEach(["Conservative", "Moderate", "Aggressive"], id: \.self) { scenario in
                    Text(scenario).tag(scenario)
                }
            }
            .pickerStyle(.segmented)

            let strat = currentStrategy
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Projected Final Value").font(.caption).foregroundColor(.secondary)
                    Text("₹\(formatL(strat.finalValue))").font(.title3).bold()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("Risk Profile").font(.caption).foregroundColor(.secondary)
                    Text(strat.riskLevel).foregroundColor(strat.riskLevel == "High" ? .red : (strat.riskLevel == "Low" ? .green : .orange)).bold()
                }
            }
            .padding(.top, 4)
        }
        .padding(20)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.3), radius: 8)
    }

    private var leveragedGraphCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Growth Projection")
                .font(.headline)

            Chart {
                ForEach(currentStrategy.yearlyBreakdown) { year in
                    LineMark(
                        x: .value("Year", year.year),
                        y: .value("Value", year.monthlySteps.last?.endValue ?? 0)
                    )
                    .foregroundStyle(Color.blue.gradient)
                    .interpolationMethod(.catmullRom)

                    AreaMark(
                        x: .value("Year", year.year),
                        y: .value("Value", year.monthlySteps.last?.endValue ?? 0)
                    )
                    .foregroundStyle(Color.blue.opacity(0.1).gradient)
                    .interpolationMethod(.catmullRom)
                }

                RuleMark(y: .value("Loan Principal", activeResult.loanAmount))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(.gray.opacity(0.5))
            }
            .frame(height: 180)
            .chartScrollableAxes([])
            .allowsHitTesting(false)
            .chartXScale(domain: 1...Swift.max(2, activeResult.tenure))
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel {
                        if let doubleValue = value.as(Double.self) {
                            Text(doubleValue.toCurrency(compact: true))
                                .font(.system(size: 10))
                        } else if let intValue = value.as(Int.self) {
                            Text(Double(intValue).toCurrency(compact: true))
                                .font(.system(size: 10))
                        }
                    }
                }
            }

            HStack {
                HStack(spacing: 4) {
                    Circle().fill(Color.blue).frame(width: 8, height: 8)
                    Text("Portfolio Value").font(.caption2).foregroundColor(.secondary)
                }
                HStack(spacing: 4) {
                    Rectangle().fill(Color.gray.opacity(0.5)).frame(width: 12, height: 1)
                    Text("Loan Principal").font(.caption2).foregroundColor(.secondary)
                }
                Spacer()
            }
        }
        .padding(20)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.3), radius: 8)
    }

    private var interactiveAdjusters: some View {
        VStack(spacing: 20) {
            Text("Loan Adjustment")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Loan Amount").font(.footnote).foregroundColor(.secondary)
                    Spacer()
                    Text("₹\(Int(loanOverride).formatted())").font(.subheadline).bold()
                }
                Slider(value: $loanOverride, in: 50000...10000000, step: 50000)
                    .onChange(of: loanOverride) { _, _ in recalculate() }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Duration (Years)").font(.footnote).foregroundColor(.secondary)
                    Spacer()
                    Text("\(tenureOverride)").font(.subheadline).bold()
                }
                Slider(value: Binding(get: { Double(tenureOverride) }, set: { tenureOverride = Int($0) }), in: 1...25, step: 1)
                    .onChange(of: tenureOverride) { _, _ in recalculate() }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Historical Period").font(.footnote).foregroundColor(.secondary)
                Picker("Historical Period", selection: $historicalPeriodYears) {
                    Text("5Y").tag(5)
                    Text("10Y").tag(10)
                    Text("15Y").tag(15)
                }
                .pickerStyle(.segmented)
                .onChange(of: historicalPeriodYears) { _, _ in recalculate() }
            }
        }
        .padding(20)
        .background(AppTheme.cardBackground)
        .cornerRadius(20)
    }

    private var bankDetailsCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 8) {
                Image(systemName: "building.columns.fill")
                    .foregroundColor(.blue)
                Text("Loan Configuration")
                    .font(.headline)
            }
            
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bank Name").font(.caption).foregroundColor(.secondary)
                        TextField("e.g. HDFC", text: $bankName)
                            .textFieldStyle(.plain)
                            .padding(12)
                            .background(Color.secondary.opacity(0.1))
                            .cornerRadius(10)
                    }
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Interest Rate").font(.caption).foregroundColor(.secondary)
                        HStack {
                            TextField("ROI", value: $interestRate, format: .number)
                                .keyboardType(.decimalPad)
                                .textFieldStyle(.plain)
                            Text("%").font(.subheadline).foregroundColor(.secondary)
                        }
                        .padding(12)
                        .background(Color.secondary.opacity(0.1))
                        .cornerRadius(10)
                        .frame(width: 100)
                    }
                }
                .onChange(of: interestRate) { _, _ in recalculate() }
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Payment Frequency").font(.caption).foregroundColor(.secondary)
                    Picker("EMI Type", selection: $emiFrequency) {
                        Text("Monthly").tag(EMIFrequency.monthly)
                        Text("Quarterly").tag(EMIFrequency.quarterly)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: emiFrequency) { _, _ in recalculate() }
                }
            }
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.15), radius: 8)
    }

    private var emiBreakdownCard: some View {
        let monthlyEMI = activeResult.monthlyEMI
        let totalInterest = currentStrategy.totalEMIPaid - activeResult.loanAmount
        
        return VStack(spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Monthly EMI")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text("₹\(Int(monthlyEMI).formatted())")
                        .font(.title2)
                        .fontWeight(.black)
                        .foregroundColor(.primary)
                }
                Spacer()
                ZStack {
                    Circle()
                        .fill(AppTheme.accentGradient.opacity(0.1))
                        .frame(width: 50, height: 50)
                    Image(systemName: "calendar.badge.clock")
                        .foregroundColor(.blue)
                }
            }

            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Monthly Cash-out from Savings")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Text("₹\(Int(isEMIDeductionOn ? 0 : monthlyEMI).formatted())")
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundColor(isEMIDeductionOn ? .green : .primary)
                    Text(isEMIDeductionOn ? "EMI paid from investment returns" : "EMI paid manually from monthly savings")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }
            
            Divider()
            
            HStack(spacing: 24) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Loan Principal")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("₹\(formatL(activeResult.loanAmount))")
                        .font(.subheadline)
                        .fontWeight(.bold)
                }
                
                VStack(alignment: .leading, spacing: 4) {
                    Text("Total Interest")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("₹\(formatL(totalInterest))")
                        .font(.subheadline)
                        .fontWeight(.bold)
                        .foregroundColor(.red)
                }
                
                Spacer()
            }
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.15), radius: 8)
    }

    private var yearlyBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Yearly Breakdown")
                    .font(.title3)
                    .fontWeight(.bold)
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Historical basis")
                    Text("\(historicalPeriodYears) years")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.blue)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.blue.opacity(0.1))
                    .cornerRadius(10)
            }
            
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 16) {
                    let yearlyData = currentStrategy.yearlyBreakdown
                    ForEach(yearlyData.indices, id: \.self) { index in
                        let year = yearlyData[index]
                        let isSelected = selectedYearIndex == index
                        
                        VStack(spacing: 8) {
                            let corpusValue = year.monthlySteps.last?.endValue ?? 0
                            Text("₹\(formatL(corpusValue))")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.green)
                            
                            let maxVal = max(1, activeResult.moderate.finalValue)
                            let barHeight = min(140, (corpusValue / maxVal) * 140)
                            
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isSelected ? Color.blue : Color.blue.opacity(0.15))
                                .frame(width: 45, height: max(10, CGFloat(barHeight)))
                                .onTapGesture {
                                    selectedYearIndex = index
                                    expandedMonth = year.monthlySteps.first?.month
                                }
                            
                            Text("\(Calendar.current.component(.year, from: Date()) + index)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(isSelected ? .primary : .secondary)
                            
                            Text("₹\(formatL(year.monthlySteps.last?.loanOutstanding ?? 0))")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.15), radius: 8)
    }

    private var monthlyPerformanceTable: some View {
        let selectedYear = currentStrategy.yearlyBreakdown.indices.contains(selectedYearIndex)
            ? currentStrategy.yearlyBreakdown[selectedYearIndex]
            : nil

        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Monthly Performance")
                    .font(.title2)
                    .fontWeight(.bold)
                Text("Returns use a compounded annual benchmark-proxy rate from the selected \(historicalPeriodYears)-year period.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if let year = selectedYear {
                monthlyYearCharts(year)

                VStack(spacing: 10) {
                    ForEach(Array(year.monthlySteps.enumerated()), id: \.offset) { _, step in
                        monthlyPerformanceRow(step, year: year)
                    }
                }
                .animation(nil, value: expandedMonth)
            }
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.15), radius: 8)
    }

    private func monthlyYearCharts(_ year: Plan3YearlyDetail) -> some View {
        let steps = year.monthlySteps
        let peakValue = max(steps.map(\.endValue).max() ?? 1, 1)
        let peakReturn = max(abs(steps.map(\.historicalReturnPercent).max() ?? 1), abs(steps.map(\.historicalReturnPercent).min() ?? 1), 0.5)

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Portfolio value")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("₹\(formatL(steps.last?.endValue ?? 0)) year-end")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
            }

            Chart {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    AreaMark(
                        x: .value("Month", index),
                        y: .value("Value", step.endValue)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(red: 0.15, green: 0.39, blue: 0.92).opacity(0.28), Color(red: 0.15, green: 0.39, blue: 0.92).opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Month", index),
                        y: .value("Value", step.endValue)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                    .lineStyle(StrokeStyle(lineWidth: 2.5))

                    if step.month == expandedMonth {
                        PointMark(
                            x: .value("Month", index),
                            y: .value("Value", step.endValue)
                        )
                        .foregroundStyle(Color(red: 0.15, green: 0.39, blue: 0.92))
                        .symbolSize(48)
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: Array(steps.indices)) { value in
                    AxisValueLabel {
                        if let index = value.as(Int.self), steps.indices.contains(index) {
                            Text(String(steps[index].month.prefix(1)))
                                .font(.system(size: 9, weight: .medium))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.12))
                    AxisValueLabel {
                        if let amount = value.as(Double.self) {
                            Text("₹\(formatL(amount))")
                                .font(.system(size: 9))
                        }
                    }
                }
            }
            .chartYScale(domain: 0...peakValue * 1.08)
            .chartScrollableAxes([])
            .allowsHitTesting(false)
            .frame(height: 132)

            HStack {
                Text("Monthly return")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 10) {
                    legendDot(Color(red: 0.07, green: 0.72, blue: 0.47), "Gain")
                    legendDot(Color(red: 0.94, green: 0.27, blue: 0.32), "Loss")
                }
            }

            Chart {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    let positive = step.historicalReturnPercent >= 0
                    BarMark(
                        x: .value("Month", index),
                        y: .value("Return", step.historicalReturnPercent)
                    )
                    .foregroundStyle(
                        step.month == expandedMonth
                            ? (positive ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32))
                            : (positive ? Color(red: 0.07, green: 0.72, blue: 0.47).opacity(0.38) : Color(red: 0.94, green: 0.27, blue: 0.32).opacity(0.38))
                    )
                    .cornerRadius(4)
                }
                RuleMark(y: .value("Zero", 0))
                    .foregroundStyle(.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
            .chartXAxis {
                AxisMarks(values: Array(steps.indices)) { value in
                    AxisValueLabel {
                        if let index = value.as(Int.self), steps.indices.contains(index) {
                            Text(String(steps[index].month.prefix(1)))
                                .font(.system(size: 9, weight: .medium))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.12))
                    AxisValueLabel {
                        if let pct = value.as(Double.self) {
                            Text(String(format: "%.1f%%", pct))
                                .font(.system(size: 9))
                        }
                    }
                }
            }
            .chartYScale(domain: -peakReturn...peakReturn)
            .chartScrollableAxes([])
            .allowsHitTesting(false)
            .frame(height: 96)
        }
        .padding(14)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func monthlyPerformanceRow(_ step: Plan3MonthlyStep, year: Plan3YearlyDetail) -> some View {
        let isExpanded = expandedMonth == step.month
        let returnPositive = step.historicalReturnPercent >= 0
        let emiAmount = isEMIDeductionOn ? (step.emiFromPocket > 0 ? step.emiFromPocket : activeResult.monthlyEMI) : 0

        return VStack(spacing: 0) {
            Button {
                expandedMonth = isExpanded ? nil : step.month
            } label: {
                HStack(spacing: 12) {
                    Circle()
                        .fill(returnPositive ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32))
                        .frame(width: 8, height: 8)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.month)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(returnPositive ? "+" : "")\(String(format: "%.2f", step.historicalReturnPercent))% return")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(returnPositive ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32))
                    }

                    Spacer()

                    Text("₹\(formatL(step.endValue))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                monthlyExpandedDetail(step, year: year, emiAmount: emiAmount)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isExpanded ? Color.secondary.opacity(0.06) : Color.clear)
        )
    }

    private func monthlyExpandedDetail(_ step: Plan3MonthlyStep, year: Plan3YearlyDetail, emiAmount: Double) -> some View {
        let gainPositive = step.growth >= 0
        let flowRows: [(String, Double, Color, String)] = {
            var rows: [(String, Double, Color, String)] = [
                ("Starting", step.startValue, Color.secondary, "circle"),
                ("Contribution", step.investment, Color(red: 0.15, green: 0.39, blue: 0.92), "plus.circle.fill"),
                ("Market gain", step.growth, gainPositive ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32), gainPositive ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
            ]
            if isEMIDeductionOn && emiAmount > 0 {
                rows.append(("EMI deducted", -emiAmount, Color(red: 0.96, green: 0.52, blue: 0.16), "minus.circle.fill"))
            }
            rows.append(("Month-end", step.endValue, Color(red: 0.35, green: 0.34, blue: 0.84), "checkmark.circle.fill"))
            return rows
        }()
        let maxFlow = max(flowRows.map { abs($0.1) }.max() ?? 1, 1)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Month-end portfolio")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("₹\(formatL(step.endValue))")
                        .font(.title3.weight(.bold))
                }
                Spacer()
                Text("\(step.netChange >= 0 ? "+" : "−")₹\(formatL(abs(step.netChange)))")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(step.netChange >= 0 ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        (step.netChange >= 0 ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32)).opacity(0.12),
                        in: Capsule()
                    )
            }

            Chart {
                ForEach(Array(year.monthlySteps.enumerated()), id: \.offset) { index, monthStep in
                    BarMark(
                        x: .value("Month", index),
                        y: .value("Return", monthStep.historicalReturnPercent)
                    )
                    .foregroundStyle(
                        monthStep.month == step.month
                            ? (monthStep.historicalReturnPercent >= 0 ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32))
                            : Color.secondary.opacity(0.18)
                    )
                    .cornerRadius(3)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartScrollableAxes([])
            .allowsHitTesting(false)
            .frame(height: 44)
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                ForEach(flowRows, id: \.0) { row in
                    HStack(spacing: 10) {
                        Image(systemName: row.3)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(row.2)
                            .frame(width: 18)

                        Text(row.0)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        GeometryReader { geo in
                            let width = max(6, geo.size.width * CGFloat(abs(row.1) / maxFlow))
                            Capsule()
                                .fill(row.2.opacity(0.85))
                                .frame(width: width, height: 7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 7)

                        Text("\(row.1 < 0 ? "−" : "")₹\(formatL(abs(row.1)))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(row.2)
                            .frame(width: 62, alignment: .trailing)
                    }
                }
            }

            HStack(spacing: 8) {
                monthlyMetric(title: "Starting", value: "₹\(formatL(step.startValue))", tint: Color.secondary)
                monthlyMetric(
                    title: "Return",
                    value: "\(String(format: "%.2f", step.historicalReturnPercent))%",
                    tint: returnPositiveColor(step.historicalReturnPercent)
                )
                monthlyMetric(
                    title: "Gain",
                    value: "\(step.growth >= 0 ? "+" : "−")₹\(formatL(abs(step.growth)))",
                    tint: step.growth >= 0 ? Color(red: 0.07, green: 0.72, blue: 0.47) : Color(red: 0.94, green: 0.27, blue: 0.32)
                )
            }
        }
        .padding(.top, 4)
        .accessibilityLabel("Monthly cash flows: contribution ₹\(formatL(step.investment)), investment gain ₹\(formatL(step.growth))\(isEMIDeductionOn ? ", EMI ₹\(formatL(emiAmount))" : "")")
    }

    private func returnPositiveColor(_ value: Double) -> Color {
        value >= 0 ? Color(red: 0.35, green: 0.34, blue: 0.84) : Color(red: 0.94, green: 0.27, blue: 0.32)
    }

    private func legendDot(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func monthlyMetric(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .tracking(0.5)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var recommendationCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Scenario Note").font(.headline)
            }
            Text(activeResult.recommendationReason)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineSpacing(4)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZStack {
                AppTheme.cardBackground
                LinearGradient(colors: [.purple.opacity(0.05), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        )
        .cornerRadius(20)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.2), radius: 10)
    }

    private var strategyBuilderCard: some View {
        VStack(spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Strategy Builder").font(.headline)
                    Text("\(lumpsumPhases) equal investments across 12 months")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Stepper("", value: $lumpsumPhases, in: 1...12)
                    .labelsHidden()
                    .accessibilityLabel("Number of investment phases")
                    .onChange(of: lumpsumPhases) { _, _ in recalculate() }
            }

            StrategyCircularChart(total: activeResult.loanAmount, phases: lumpsumPhases, mode: "Lumpsum")

            HStack(spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.caption)
                    .foregroundColor(.blue)
                Text(isEMIDeductionOn ? "EMI is automatically withdrawn from the investment." : "EMI is paid from your surplus monthly.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .italic()
            }
        }
        .padding(16)
        .background(AppTheme.cardBackground)
        .cornerRadius(16)
        .shadow(color: AppTheme.adaptiveShadow.opacity(0.15), radius: 8)
    }

    private func formatL(_ v: Double) -> String {
        let absV = abs(v)
        if absV >= 10000000 { return String(format: "%.1fCr", v / 10000000) }
        if absV >= 100000 { return String(format: "%.1fL", v / 100000) }
        if absV >= 1000 { return String(format: "%.1fK", v / 1000) }
        return String(format: "%.0f", v)
    }

    private func monthLabel(for i: Int) -> String {
        ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][i % 12]
    }
}

struct StrategyCircularChart: View {
    let total: Double
    let phases: Int
    let mode: String

    var body: some View {
        ZStack {
            Chart {
                ForEach(0..<12, id: \.self) { i in
                    let interval = max(1, 12 / max(1, phases))
                    let isHighlighted = mode == "Lumpsum" && (i % interval == 0) && (i / interval < phases)

                    SectorMark(
                        angle: .value("Phase", 1),
                        innerRadius: .ratio(0.78),
                        angularInset: 2
                    )
                    .foregroundStyle(isHighlighted ? Color.blue : Color.secondary.opacity(0.15))
                    .cornerRadius(8)
                }
            }
            .chartLegend(.hidden)
            .chartScrollableAxes([])
            .allowsHitTesting(false)
            .frame(width: 170, height: 170)
            .rotationEffect(.degrees(-90))

            VStack(spacing: 4) {
                Text("₹\(InvestmentPlannerEngine.formatL_Internal(total))")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("\(phases) Injection phases")
                    .font(.caption2).foregroundColor(.secondary)
            }
        }
        .frame(height: 200)
    }
}

struct StrategyOptionButton: View {
    let title: String
    let subtitle: String
    let description: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(title).font(.subheadline).bold()
                    Spacer()
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                }
                Text(description).font(.system(size: 10)).foregroundColor(.secondary).multilineTextAlignment(.leading)
            }
            .padding(12)
            .background(isSelected ? Color.blue.opacity(0.1) : Color.gray.opacity(0.05))
            .cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(isSelected ? Color.blue : Color.clear, lineWidth: 1))
        }
    }
}

private struct AllocationFundHistory: Identifiable {
    var asset: InvestmentSummaryAsset
    let displayName: String
    let planLabel: String
    let isExactMatch: Bool
    var annualizedReturn: Double?
    var periodLabel: String?
    var isLoadingReturn: Bool
    var id: String { asset.id }
}

struct AllocationFundIntelligenceView: View {
    let asset: PortfolioAsset
    let historicalYears: Int

    @Environment(\.colorScheme) private var colorScheme
    @State private var fundHistory: [AllocationFundHistory] = []
    @State private var isLoading = true

    private var availableReturns: [Double] {
        fundHistory.compactMap(\.annualizedReturn)
    }

    private var averageReturn: Double? {
        guard !availableReturns.isEmpty else { return nil }
        return availableReturns.reduce(0, +) / Double(availableReturns.count)
    }

    private var hasOnlyShorterHistory: Bool {
        let periods = Set(fundHistory.compactMap(\.periodLabel))
        return !periods.isEmpty && !periods.contains("\(historicalYears)Y CAGR")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(asset.name)
                        .font(.title2.weight(.bold))
                    Text("AMFI funds in this allocation category")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Average historical return (\(historicalYears)Y)")
                        .font(.subheadline.weight(.semibold))
                    if let averageReturn {
                        Text("\(averageReturn >= 0 ? "+" : "")\(averageReturn, specifier: "%.1f")% p.a.")
                            .font(.largeTitle.weight(.bold))
                            .foregroundStyle(averageReturn >= 0 ? AppTheme.auraGreen : AppTheme.vibrantRed)
                        Text(hasOnlyShorterHistory
                             ? "Simple average of available annualized NAV returns (shorter than \(historicalYears)Y for some funds)."
                             : "Simple average of the matched funds’ annualized NAV returns.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if isLoading {
                        ProgressView("Loading AMFI NAV history…")
                    } else {
                        Text("Annualized NAV history was not available for the matched funds.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                VStack(alignment: .leading, spacing: 12) {
                    Text("Related funds in Investment Intelligence")
                        .font(.headline)
                    if fundHistory.isEmpty && !isLoading {
                        Text("No related schemes were found in the current AMFI list. Allocation examples are illustrative, not recommendations.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(fundHistory) { entry in
                        NavigationLink {
                            InvestmentIntelligenceDetailView(asset: entry.asset)
                        } label: {
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(entry.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    HStack(spacing: 6) {
                                        Text(entry.planLabel)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(AppTheme.auraIndigo)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(AppTheme.auraIndigo.opacity(0.12), in: Capsule())

                                        if let nav = entry.asset.currentValue, nav > 0 {
                                            Text("NAV ₹\(nav, specifier: "%.2f")")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                HStack(spacing: 6) {
                                    if let rate = entry.annualizedReturn {
                                        VStack(alignment: .trailing, spacing: 2) {
                                            Text("\(rate >= 0 ? "+" : "")\(rate, specifier: "%.1f")%")
                                                .font(.subheadline.weight(.bold))
                                                .foregroundStyle(rate >= 0 ? AppTheme.auraGreen : AppTheme.vibrantRed)
                                            if let period = entry.periodLabel {
                                                Text(period)
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    } else if entry.isLoadingReturn {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Text("< 1Y history")
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }

                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .padding(12)
                            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    if isLoading && !fundHistory.isEmpty {
                        ProgressView("Calculating annualized growth rates…")
                            .font(.caption)
                    }
                }
                .padding(16)
                .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                Text("AMFI scheme names are matched by category. Where available, the return is calculated from NAV history over the selected period. Historical results do not predict future returns.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .padding(16)
        }
        .background(AppTheme.appBackground(for: colorScheme))
        .navigationTitle("Allocation Funds")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(asset.id)-\(historicalYears)") { await loadHistory() }
    }

    @MainActor
    private func loadHistory() async {
        isLoading = true
        fundHistory = []
        let service = AMFIService.shared
        let schemes = await service.schemes()

        var exactExamples: [MFScheme] = []
        for example in asset.fundExamples {
            let key = normalizedFundName(example)
            guard key.count >= 6 else { continue }
            let exampleMatches = schemes.filter { scheme in
                let candidate = normalizedFundName(scheme.name)
                return candidate.contains(key) || key.contains(candidate)
            }
            for match in Self.prioritizedGrowthSchemes(exampleMatches) where !exactExamples.contains(where: { $0.schemeCode == match.schemeCode }) {
                exactExamples.append(match)
            }
        }

        let categoryKeywords = relatedCategoryKeywords
        let relatedSchemes = schemes.filter { scheme in
            let category = SearchService.fundAsset(from: scheme).sector.lowercased()
            return categoryKeywords.contains { category.contains($0) }
        }

        let exactCodeSet = Set(exactExamples.map(\.schemeCode))
        let combined = exactExamples + Self.prioritizedGrowthSchemes(relatedSchemes)

        // Deduplicate by cleaned fund family name so IDCW/Regular variants never repeat.
        var seenBaseNames = Set<String>()
        var selectedSchemes: [MFScheme] = []
        for scheme in combined {
            let cleaned = Self.cleanFundDisplay(for: scheme)
            let baseKey = normalizedFundName(cleaned.title)
            guard !baseKey.isEmpty, seenBaseNames.insert(baseKey).inserted else { continue }
            selectedSchemes.append(scheme)
            if selectedSchemes.count >= 15 { break }
        }

        fundHistory = selectedSchemes.map { scheme in
            let cleaned = Self.cleanFundDisplay(for: scheme)
            var fundAsset = SearchService.fundAsset(from: scheme)
            fundAsset = InvestmentSummaryAsset(
                id: fundAsset.id,
                kind: fundAsset.kind,
                symbol: fundAsset.symbol,
                name: cleaned.title,
                sector: fundAsset.sector,
                currentValue: fundAsset.currentValue,
                dailyChange: fundAsset.dailyChange,
                oneYearReturn: MutualFundIntelligenceStore.shared.profile(for: scheme.schemeCode)?.return1Y,
                riskLevel: fundAsset.riskLevel,
                sparkline: fundAsset.sparkline,
                metadata: fundAsset.metadata
            )
            return AllocationFundHistory(
                asset: fundAsset,
                displayName: cleaned.title,
                planLabel: cleaned.planLabel,
                isExactMatch: exactCodeSet.contains(scheme.schemeCode),
                annualizedReturn: nil,
                periodLabel: nil,
                isLoadingReturn: true
            )
        }

        let maxConcurrent = 5
        var nextIndex = 0
        await withTaskGroup(of: (String, Double?, String?, Double?).self) { group in
            func enqueue(_ scheme: MFScheme) {
                group.addTask {
                    let metrics = await Self.computeGrowthMetrics(
                        schemeCode: scheme.schemeCode,
                        requestedYears: historicalYears,
                        service: service
                    )
                    return (scheme.schemeCode, metrics.annualizedReturn, metrics.periodLabel, metrics.oneYearReturn)
                }
            }

            while nextIndex < min(maxConcurrent, selectedSchemes.count) {
                enqueue(selectedSchemes[nextIndex])
                nextIndex += 1
            }

            for await (code, rate, periodLabel, oneYearReturn) in group {
                guard !Task.isCancelled else { return }
                if let idx = fundHistory.firstIndex(where: { $0.asset.symbol == code }) {
                    fundHistory[idx].annualizedReturn = rate
                    fundHistory[idx].periodLabel = periodLabel
                    fundHistory[idx].isLoadingReturn = false
                    if let oneYearReturn {
                        fundHistory[idx].asset.oneYearReturn = oneYearReturn
                    }
                }
                if nextIndex < selectedSchemes.count {
                    enqueue(selectedSchemes[nextIndex])
                    nextIndex += 1
                }
            }
        }

        fundHistory.sort { lhs, rhs in
            if lhs.isExactMatch != rhs.isExactMatch { return lhs.isExactMatch }
            switch (lhs.annualizedReturn, rhs.annualizedReturn) {
            case let (l?, r?): return l > r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return lhs.displayName < rhs.displayName
            }
        }
        isLoading = false
    }

    private static func computeGrowthMetrics(
        schemeCode: String,
        requestedYears: Int,
        service: AMFIService
    ) async -> (annualizedReturn: Double?, periodLabel: String?, oneYearReturn: Double?) {
        let points = (await service.navHistory(schemeCode: schemeCode, years: max(1, requestedYears)))
            .sorted { $0.date < $1.date }

        var oneYearReturn: Double?
        if let last = points.last, last.value > 0,
           let oneYearTarget = Calendar.current.date(byAdding: .year, value: -1, to: last.date),
           let oneYearAnchor = points.first(where: { $0.date >= oneYearTarget }),
           oneYearAnchor.value > 0,
           last.date.timeIntervalSince(oneYearAnchor.date) >= 300 * 86400 {
            oneYearReturn = ((last.value / oneYearAnchor.value) - 1) * 100
        }

        if let first = points.first, let last = points.last, first.value > 0, last.value > 0 {
            let elapsedYears = last.date.timeIntervalSince(first.date) / (365.25 * 24 * 60 * 60)
            if elapsedYears >= 0.9 {
                let cagr = (pow(last.value / first.value, 1 / elapsedYears) - 1) * 100
                let displayYears: Int
                if elapsedYears >= Double(requestedYears) * 0.9 {
                    displayYears = requestedYears
                } else {
                    displayYears = max(1, Int(elapsedYears.rounded()))
                }
                return (cagr, "\(displayYears)Y CAGR", oneYearReturn ?? (displayYears == 1 ? cagr : nil))
            }
        }

        if let verified = MutualFundIntelligenceStore.shared.profile(for: schemeCode) {
            if requestedYears >= 5, let r5 = verified.return5Y {
                return (r5, "5Y CAGR", verified.return1Y)
            }
            if requestedYears >= 3, let r3 = verified.return3Y {
                return (r3, "3Y CAGR", verified.return1Y)
            }
            if let r1 = verified.return1Y {
                return (r1, "1Y CAGR", r1)
            }
        }

        return (nil, nil, oneYearReturn)
    }

    private static func prioritizedGrowthSchemes(_ schemes: [MFScheme]) -> [MFScheme] {
        let growthOnly = schemes.filter { scheme in
            let lower = scheme.name.lowercased()
            let isDistribution = lower.contains("idcw")
                || lower.contains("dividend")
                || lower.contains("payout")
                || lower.contains("reinvestment")
                || lower.contains("bonus")
            return lower.contains("growth") && !isDistribution
        }
        let pool = growthOnly.isEmpty ? schemes : growthOnly
        return pool.sorted { lhs, rhs in
            let lDirect = lhs.name.localizedCaseInsensitiveContains("direct")
            let rDirect = rhs.name.localizedCaseInsensitiveContains("direct")
            if lDirect != rDirect { return lDirect }
            return lhs.name.count < rhs.name.count
        }
    }

    private static func cleanFundDisplay(for scheme: MFScheme) -> (title: String, planLabel: String) {
        let lower = scheme.name.lowercased()
        let isDirect = lower.contains("direct")
        let isIDCW = lower.contains("idcw") || lower.contains("dividend")
        let planLabel: String
        if isDirect && isIDCW {
            planLabel = "Direct IDCW"
        } else if isDirect {
            planLabel = "Direct Growth"
        } else if isIDCW {
            planLabel = "Regular IDCW"
        } else {
            planLabel = "Regular Growth"
        }

        if let shortName = MutualFundIntelligenceStore.shared.profile(for: scheme.schemeCode)?.shortName,
           !shortName.isEmpty {
            return (shortName, planLabel)
        }

        var cleaned = scheme.name
        // Strip parenthetical historical notes like "(Formerly Known as ...)"
        cleaned = cleaned.replacingOccurrences(
            of: #"\s*\((?:formerly|erstwhile|earlier|advisor)[^)]*\)"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        // Strip trailing plan/option descriptors
        let suffixes = [
            #"\s*-\s*direct\s*plan.*$"#,
            #"\s*-\s*regular\s*plan.*$"#,
            #"\s*-\s*direct\s*option.*$"#,
            #"\s*-\s*regular\s*option.*$"#,
            #"\s*-\s*growth\s*(?:option|plan)?\s*$"#,
            #"\s*-\s*idcw.*$"#,
            #"\s+direct\s+plan.*$"#,
            #"\s+regular\s+plan.*$"#,
            #"\s+growth\s+option\s*$"#,
            #"\s+growth\s*$"#
        ]
        for pattern in suffixes {
            cleaned = cleaned.replacingOccurrences(
                of: pattern,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        cleaned = cleaned
            .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–")))

        return (cleaned.isEmpty ? scheme.name : cleaned, planLabel)
    }

    private func normalizedFundName(_ value: String) -> String {
        let ignored: Set<String> = ["fund", "mutual", "direct", "growth", "plan", "regular", "option", "idcw"]
        return value.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { !ignored.contains(String($0)) }
            .joined()
    }

    private var relatedCategoryKeywords: [String] {
        let text = (asset.name + " " + asset.fundExamples.joined(separator: " ")).lowercased()
        if text.contains("small cap") || text.contains("small-cap") { return ["small cap"] }
        if text.contains("large & mid") || text.contains("large and mid") { return ["large & mid cap"] }
        if text.contains("mid cap") || text.contains("mid-cap") { return ["mid cap"] }
        if text.contains("multi cap") || text.contains("multi-cap") { return ["multi cap"] }
        if text.contains("flexi cap") || text.contains("flexi-cap") { return ["flexi cap"] }
        if text.contains("large cap") || text.contains("large-cap") || text.contains("bluechip") { return ["large cap", "index fund"] }
        if text.contains("focused") || text.contains("value") || text.contains("elss") { return ["multi cap", "flexi cap", "large cap"] }
        if text.contains("liquid") || text.contains("overnight") { return ["liquid", "overnight"] }
        if text.contains("arbitrage") { return ["arbitrage"] }
        if text.contains("corporate bond") { return ["corporate bond"] }
        if text.contains("debt") || text.contains("bond") || text.contains("gilt") { return ["debt", "corporate bond"] }
        if text.contains("gold") { return ["gold fund"] }
        if text.contains("index") || text.contains("nifty") { return ["index fund"] }
        return []
    }
}

#Preview {
    Plan3PreviewWrapper()
}

struct Plan3PreviewWrapper: View {
    var body: some View {
        let sampleInput = InvestmentPlanInputModel(investmentType: "Lumpsum", amount: "5,00,000", liquidity: "Moderate", riskType: "Moderate", timePeriod: "5", scheduleInvestmentDate: Date(), scheduleSIPDate: Date(), purposeOfInvestment: "Wealth Creation", targetAmount: "15,00,000", savedAmount: "50,000", hasEmergencyFund: true)
        let plan3 = InvestmentPlannerEngine.generateFullPlan(input: sampleInput).plan3 ?? Plan3Result.empty()
        Plan3DetailView(input: sampleInput, result: plan3)
            .environment(AppStateManager.withSampleData())
    }
}
