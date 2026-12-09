import SwiftUI
import Supabase
import AuthenticationServices
import CryptoKit

@Observable @MainActor
final class AppStateManager {

    // MARK: - Financial Constants
    static let defaultTaxRate: Double = 0.0

    private var isSyncing = false
    private var profileSyncTask: Task<Void, Never>?
    private var activeUserID: UUID?
    private var isHydratingAccountState = false
    private var hasPendingRemoteSync = false
    private var hasConfirmedRemoteProfileRow = false

    private struct UserAccountCache: Codable {
        var profile: AstraUserProfile?
        var savedPlans: [InvestmentPlanModel]
        var completedPlanActionIDs: [String]
        var isAssessmentSkipped: Bool
        var pendingRemoteSync: Bool
        var updatedAt: Date
    }

    private func accountCacheURL(for userID: UUID) -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = appSupport.appendingPathComponent("AstraFiUserCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(userID.uuidString).json")
    }

    private func loadUserAccountCache(for userID: UUID) -> UserAccountCache? {
        guard let url = accountCacheURL(for: userID),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(UserAccountCache.self, from: data)
    }

    private func persistLocalAccountCache(pendingRemoteSync overridePending: Bool? = nil) {
        guard !isHydratingAccountState, let userID = activeUserID else { return }
        if let overridePending {
            hasPendingRemoteSync = overridePending
        } else {
            hasPendingRemoteSync = true
        }
        guard let url = accountCacheURL(for: userID) else { return }
        let payload = UserAccountCache(
            profile: currentProfile,
            savedPlans: savedPlans,
            completedPlanActionIDs: Array(completedPlanActionIDs).sorted(),
            isAssessmentSkipped: isAssessmentSkipped,
            pendingRemoteSync: hasPendingRemoteSync,
            updatedAt: Date()
        )
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private struct AuthHydrationResult {
        let hadSavedProfile: Bool
        let remoteFetchFailed: Bool
        let errorMessage: String?
    }

    private func ensureAuthenticatedProfile(emailHint: String = "", nameHint: String = "User") {
        guard currentProfile == nil, isAuthenticated else { return }
        let existingCache = activeUserID.flatMap { loadUserAccountCache(for: $0) }
        if let cached = existingCache?.profile {
            currentProfile = cached
        } else {
            setupEmptyProfile(name: nameHint, email: emailHint)
        }
    }

    func markDashboardExplored() {
        isAssessmentSkipped = true
        ensureAuthenticatedProfile()
        if !hasConfirmedRemoteProfileRow || hasPendingRemoteSync {
            syncProfile()
        }
    }

    private func persistMutationToSupabase(_ operation: @escaping @MainActor (UUID, AstraUserProfile) async throws -> Void) {
        guard let profile = currentProfile else { return }
        persistLocalAccountCache(pendingRemoteSync: true)
        Task {
            do {
                let session = try await supabase.auth.session
                if !hasConfirmedRemoteProfileRow {
                    try await SupabaseRepository.shared.saveUserProfile(profile, userId: session.user.id)
                    hasConfirmedRemoteProfileRow = true
                }
                try await operation(session.user.id, profile)
                hasPendingRemoteSync = false
                persistLocalAccountCache(pendingRemoteSync: false)
            } catch {
                print("⚠️ [SUPABASE] mutation sync failed: \(error) — scheduling full sync")
                syncProfile()
            }
        }
    }

    // The current Supabase profile schema stores the emergency-fund total but not
    // its composition. Keep the composition per signed-in user so a profile reload
    // cannot turn linked investments into manual cash.
    private struct EmergencyFundComposition: Codable {
        let manualAmount: Double
        let linkedInvestmentIDs: [UUID]
    }

    private func emergencyFundCompositionKey(for userID: UUID) -> String {
        "emergencyFundComposition.\(userID.uuidString)"
    }

    private func saveEmergencyFundComposition(_ composition: EmergencyFundComposition, userID: UUID) {
        guard let data = try? JSONEncoder().encode(composition) else { return }
        UserDefaults.standard.set(data, forKey: emergencyFundCompositionKey(for: userID))
    }

    private func applySavedEmergencyFundComposition(to profile: inout AstraUserProfile, userID: UUID) {
        guard
            let data = UserDefaults.standard.data(forKey: emergencyFundCompositionKey(for: userID)),
            let composition = try? JSONDecoder().decode(EmergencyFundComposition.self, from: data)
        else { return }

        let validIDs = Set(profile.investments.map(\.id))
        profile.emergencyFundManualAmount = composition.manualAmount
        profile.emergencyFundLinkedInvestmentIDs = composition.linkedInvestmentIDs.filter { validIDs.contains($0) }
    }
    
    var isLoading: Bool = true
    var isAssessmentSkipped: Bool = false {
        didSet {
            persistLocalAccountCache()
        }
    }
    var isLockedByBiometric: Bool = false
    
    struct PendingGuestAssessment {
        let data: CompleteAssessmentData
        let score: Int
        let status: String
        let insights: [String]
        let assessmentInsights: FinancialAssessmentInsights
    }
    
    var isGuest: Bool = false
    var pendingGuestAssessment: PendingGuestAssessment?
    
    static func withSampleData() -> AppStateManager {
        let mgr = AppStateManager()
        let cal = Calendar.current
        func monthsAgo(_ n: Int) -> Date {
            cal.date(byAdding: .month, value: -n, to: Date()) ?? Date()
        }
        func yearsFromNow(_ n: Int) -> Date {
            cal.date(byAdding: .year, value: n, to: Date()) ?? Date()
        }
        
        let goalHome = AstraGoal(goalName: "Home Purchase", targetAmount: 7200000, currentAmount: 5500000, targetDate: yearsFromNow(3))
        let goalCar  = AstraGoal(goalName: "Car",       targetAmount: 2200000, currentAmount: 1800000, targetDate: yearsFromNow(1))
        let goalEdu  = AstraGoal(goalName: "Education", targetAmount: 1200000, currentAmount: 400000,  targetDate: yearsFromNow(6))
        
        mgr.currentProfile = AstraUserProfile(
            signUp: AstraSignUp(signUpName: "Akash Kashyap", email: "akash@example.com", password: ""),
            basicDetails: AstraBasicDetails(
                name: "Akash", age: 30, gender: .male, maritalStatus: .single,
                adultDependents: 1, childDependents: 1,
                incomeType: .fixed,
                monthlyIncome: 120000, monthlyIncomeAfterTax: 95000,
                monthlyExpenses: 52000, emergencyFundAmount: 300000,
                activeInvestment: true,
                riskTolerance: .high,
                investmentHorizon: .longTerm
            ),
            assets: AstraAssets(
                savingsAccountAmount: 250000,
                stocksHoldingAmount: 480000,
                mutualFundHoldingAmount: 800000,
                otherInvestmentAmount: 0,
                propertyAmount: 8500000,
                vehiclesAmount: 900000,
                depositsAmount: 200000,
                jewelleryAmount: 0
            ),
            liabilities: AstraLiabilities(
                homeLoanAmount: 0,
                vehicleLoanAmount: 0,
                creditCardBills: 0,
                educationLoanAmount: 0,
                otherLoanAmount: 0,
                otherDebtAmount: 0
            ),
            investments: [
                AstraInvestment(investmentType: .mutualFund, subtype: .equityFund,
                                investmentName: "Axis Bluechip MF", investmentAmount: 34000,
                                startDate: Date(), associatedGoalID: goalHome.id, mode: .sip,
                                schemeCode: "120465", units: 500.0, purchaseNAV: 60.0),
                AstraInvestment(investmentType: .stocks, subtype: .smallCap,
                                investmentName: "Parang TVF", investmentAmount: 24000,
                                startDate: Date(), associatedGoalID: goalHome.id, mode: .lumpsum),
                AstraInvestment(investmentType: .mutualFund, subtype: .debtFund,
                                investmentName: "ICICI Prudential MF", investmentAmount: 480000,
                                startDate: monthsAgo(12), associatedGoalID: goalCar.id, mode: .sip,
                                schemeCode: "105703", units: 4500.0, purchaseNAV: 10.0),
                AstraInvestment(investmentType: .stocks, subtype: .largeCap,
                                investmentName: "Reliance Industries", investmentAmount: 180000,
                                startDate: monthsAgo(24), mode: .lumpsum),
                AstraInvestment(investmentType: .goldETF,
                                investmentName: "SBI Gold ETF", investmentAmount: 75000,
                                startDate: monthsAgo(6), mode: .lumpsum),
                AstraInvestment(investmentType: .deposits,
                                investmentName: "HDFC Fixed Deposit", investmentAmount: 200000,
                                startDate: monthsAgo(8), mode: .lumpsum),
            ],
            loans: [],
            insurances: [
                AstraInsurance(insuranceType: .health, provider: "Star Health",
                               policyNumber: "SH-2024-00123", sumAssured: 500000,
                               annualPremium: 12000, startDate: monthsAgo(24),
                               expiryDate: yearsFromNow(1),
                               healthDetails: AstraHealthInsuranceDetails(planType: "Family Floater", roomRentLimit: 5000, daycareProcedures: true),
                               claims: [AstraClaim(date: monthsAgo(6), amount: 15000, status: .approved, description: "Fever hospitalization")]),
                AstraInsurance(insuranceType: .termLifeInsurance, provider: "HDFC Life",
                               policyNumber: "HDFC-TL-98765", sumAssured: 10000000,
                               annualPremium: 18500, startDate: monthsAgo(36),
                               expiryDate: yearsFromNow(15),
                               lifeDetails: AstraLifeInsuranceDetails(nomineeName: "Anjali Kashyap", maturityBenefit: 0, deathBenefit: 10000000, lifeInsuranceType: "Term")),
                AstraInsurance(insuranceType: .motor, provider: "Bajaj Allianz",
                               policyNumber: "BA-CAR-55432", sumAssured: 500000,
                               annualPremium: 9000, startDate: monthsAgo(12),
                               expiryDate: monthsAgo(-1),
                               motorDetails: AstraMotorInsuranceDetails(vehicleModel: "Honda City", idv: 450000, zeroDep: true, roadsideAssistance: true))
            ],
            goals: [goalHome, goalCar, goalEdu],
            financialHealthReport: AstraFinancialHealthReport(
                netWorth: 2030000, savingsRate: 42, debtToIncomeRatio: 0.35,
                investmentScore: 72, emergencyFundMonths: 5.5
            ),
            cashflowData: CashflowEntry(rent: 20000, groceries: 8000, utilities: 4000, dining: 6000, transport: 5000, shopping: 7000, entertainment: 3000, misc: 2000),
            monthlyHealthAssessments: [
                AstraHealthAssessment(
                    date: Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 1)) ?? Date(),
                    score: 61,
                    status: "Needs Work",
                    keyInsights: ["Emergency fund covered only 1.5 months", "High debt-to-income ratio (45%)"]
                ),
                AstraHealthAssessment(
                    date: Calendar.current.date(from: DateComponents(year: 2026, month: 7, day: 1)) ?? Date(),
                    score: 65,
                    status: "Needs Work",
                    keyInsights: ["Started emergency fund SIP", "Reduced credit card balance"]
                ),
                AstraHealthAssessment(
                    date: Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 1)) ?? Date(),
                    score: 69,
                    status: "Good",
                    keyInsights: ["Emergency fund reached 3.5 months", "Savings rate increased to 35%"]
                ),
                AstraHealthAssessment(
                    date: Calendar.current.date(from: DateComponents(year: 2026, month: 9, day: 1)) ?? Date(),
                    score: 74,
                    status: "Good",
                    keyInsights: ["Health & term life insurance secured", "Emergency reserve reached 5.5 months"]
                )
            ],
            isSetuConnected: false
        )

        let draftMarriage = FinancialPlanningGoalDraft(
            name: "Marriage / Wedding",
            category: "Wedding",
            targetDate: yearsFromNow(2),
            targetAmount: 2_500_000,
            priority: 1
        )
        let draftHome = FinancialPlanningGoalDraft(
            name: "Home Purchase",
            category: "Home Purchase",
            targetDate: yearsFromNow(4),
            targetAmount: 7_500_000,
            priority: 2
        )
        let draftCar = FinancialPlanningGoalDraft(
            name: "Car Purchase",
            category: "Vehicle",
            targetDate: yearsFromNow(3),
            targetAmount: 1_800_000,
            priority: 3
        )
        mgr.currentProfile?.planningJourney = FinancialPlanningJourney(
            currentPhase: .actions,
            goalDrafts: [draftMarriage, draftHome, draftCar],
            events: [],
            goalPriorityIDs: [draftMarriage.id, draftHome.id, draftCar.id],
            assumptions: FinancialPlanningAssumptions(
                version: 1,
                enteredAt: Date(),
                inflationRate: 0.06,
                incomeGrowthRate: 0.08,
                expenseGrowthRate: 0.05,
                investmentReturnRate: 0.12,
                source: "Preset"
            )
        )

        mgr.isAuthenticated = true
        mgr.hasCompletedOnboarding = true
        mgr.showDashboard = true
        mgr.selectedTab = 1
        return mgr
    }
    
    func setupEmptyProfile(name: String = "User", email: String = "", createdAt: Date? = nil) {
        let cleanName = (name.contains("@") || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) ? "User" : name
        let signUp = AstraSignUp(signUpName: cleanName, email: email, password: "")
        
        let basic = AstraBasicDetails(
            name: cleanName, age: 0, gender: .male, maritalStatus: .single,
            adultDependents: 0, childDependents: 0,
            incomeType: .fixed,
            monthlyIncome: 0, monthlyIncomeAfterTax: 0,
            monthlyExpenses: 0, emergencyFundAmount: 0,
            activeInvestment: false,
            riskTolerance: .low, investmentHorizon: .shortTerm
        )
        
        let assets = AstraAssets(
            savingsAccountAmount: 0, stocksHoldingAmount: 0,
            mutualFundHoldingAmount: 0, otherInvestmentAmount: 0,
            propertyAmount: 0, vehiclesAmount: 0,
            depositsAmount: 0, jewelleryAmount: 0
        )
        
        let liabilities = AstraLiabilities(
            homeLoanAmount: 0, vehicleLoanAmount: 0,
            creditCardBills: 0, educationLoanAmount: 0,
            otherLoanAmount: 0, otherDebtAmount: 0
        )
        
        self.currentProfile = AstraUserProfile(
            createdAt: createdAt,
            signUp: signUp,
            basicDetails: basic,
            assets: assets,
            liabilities: liabilities,
            investments: [],
            loans: [],
            insurances: [],
            goals: [],
            financialHealthReport: nil,
            cashflowData: nil,
            monthlyHealthAssessments: [],
            isSetuConnected: false
        )
    }

    var hasCompletedOnboarding: Bool = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding") {
        didSet {
            UserDefaults.standard.set(hasCompletedOnboarding, forKey: "hasCompletedOnboarding")
        }
    }
    
    var isAuthenticated: Bool = false
    var authError: String? = nil
    var authNotice: String? = nil
    var isAuthLoading: Bool = false
    
    var showDashboard: Bool = false
    var selectedTab: Int = 0
    var showPostAuthOnboarding: Bool = false

    var showPersonalizedHealthPlan: Bool = false
    var completedPlanActionIDs: Set<String> = [] {
        didSet {
            persistLocalAccountCache()
        }
    }
    
    var requiresMFAChallenge: Bool = false
    var mfaFactorId: String? = nil
    
    var tempName: String = ""
    var tempEmail: String = ""
    var tempPassword: String = ""
    var forgotPasswordEmail: String = ""
    
    var currentProfile: AstraUserProfile? {
        didSet {
            persistLocalAccountCache()
        }
    }
    var savedPlans: [InvestmentPlanModel] = [] {
        didSet {
            persistLocalAccountCache()
        }
    }

    func hasCompletedMonthlyAssessment(asOf date: Date = Date()) -> Bool {
        guard let profile = currentProfile else { return false }
        let calendar = Calendar.current
        return profile.monthlyHealthAssessments.contains {
            calendar.isDate($0.date, equalTo: date, toGranularity: .month)
        }
    }

    func isMonthlyAssessmentDue(asOf date: Date = Date()) -> Bool {
        currentProfile != nil && !hasCompletedMonthlyAssessment(asOf: date)
    }

    func shouldPresentMonthlyAssessmentOnLaunch(asOf date: Date = Date()) -> Bool {
        Calendar.current.component(.day, from: date) == 1 && isMonthlyAssessmentDue(asOf: date)
    }
    
    func savePlan(_ plan: InvestmentPlanModel) {
        if let index = savedPlans.firstIndex(where: { $0.id == plan.id || $0.name == plan.name }) {
            savedPlans[index] = plan
        } else {
            savedPlans.append(plan)
        }
        persistLocalAccountCache(pendingRemoteSync: true)
        Task {
            do {
                let session = try await supabase.auth.session
                await SupabaseRepository.shared.ensureUserRecord(userId: session.user.id, email: session.user.email)
                try await SupabaseRepository.shared.savePlan(plan, userId: session.user.id)
                persistLocalAccountCache(pendingRemoteSync: false)
            } catch {
                print("⚠️ [SUPABASE] savePlan failed: \(error)")
            }
        }
    }
    
    func followPlan(_ plan: InvestmentPlanModel) {
        if let index = savedPlans.firstIndex(where: { $0.id == plan.id || $0.name == plan.name }) {
            savedPlans[index].isFollowed = true
            let updatedPlan = savedPlans[index]
            persistLocalAccountCache(pendingRemoteSync: true)
            Task {
                do {
                    let session = try await supabase.auth.session
                    try await SupabaseRepository.shared.savePlan(updatedPlan, userId: session.user.id)
                    persistLocalAccountCache(pendingRemoteSync: false)
                } catch {
                    print("⚠️ [SUPABASE] followPlan failed: \(error)")
                }
            }
        } else {
            var newPlan = plan
            newPlan.isFollowed = true
            savePlan(newPlan)
        }
    }

    func unfollowPlan(_ plan: InvestmentPlanModel) {
        if let index = savedPlans.firstIndex(where: { $0.id == plan.id }) {
            savedPlans[index].isFollowed = false
            let updatedPlan = savedPlans[index]
            persistLocalAccountCache(pendingRemoteSync: true)
            Task {
                do {
                    let session = try await supabase.auth.session
                    try await SupabaseRepository.shared.savePlan(updatedPlan, userId: session.user.id)
                    persistLocalAccountCache(pendingRemoteSync: false)
                } catch {
                    print("⚠️ [SUPABASE] unfollowPlan failed: \(error)")
                }
            }
        }
    }

    func updatePlan(_ plan: InvestmentPlanModel) {
        if let index = savedPlans.firstIndex(where: { $0.id == plan.id }) {
            savedPlans[index] = plan
        } else {
            savedPlans.append(plan)
        }

        persistLocalAccountCache(pendingRemoteSync: true)
        Task {
            do {
                let session = try await supabase.auth.session
                try await SupabaseRepository.shared.savePlan(plan, userId: session.user.id)
                persistLocalAccountCache(pendingRemoteSync: false)
            } catch {
                print("⚠️ [SUPABASE] updatePlan failed: \(error)")
            }
        }
    }
    
    func activatePersonalizedPlanFromAssessment() {
        showPersonalizedHealthPlan = true
        selectedTab = 1
    }

    func togglePlanActionCompleted(_ id: String) {
        if completedPlanActionIDs.contains(id) {
            completedPlanActionIDs.remove(id)
        } else {
            completedPlanActionIDs.insert(id)
        }
    }

    func saveAssessmentToHistory(score: Int, status: String, insights: [String], assessmentInsights: FinancialAssessmentInsights? = nil) {
        ensureAuthenticatedProfile()
        guard var profile = currentProfile else { return }
        let now = Date()
        let cal = Calendar.current
        let sameMonthIndices = profile.monthlyHealthAssessments.indices.filter {
            cal.isDate(profile.monthlyHealthAssessments[$0].date, equalTo: now, toGranularity: .month)
        }

        let savedAssessment: AstraHealthAssessment
        var duplicateIDsToDelete: [UUID] = []

        if let canonicalIndex = sameMonthIndices.first {
            var updated = profile.monthlyHealthAssessments[canonicalIndex]
            updated.date = now
            updated.score = score
            updated.status = status
            updated.keyInsights = insights
            updated.insights = assessmentInsights
            profile.monthlyHealthAssessments[canonicalIndex] = updated
            savedAssessment = updated

            let extraIndices = Set(sameMonthIndices.dropFirst())
            duplicateIDsToDelete = extraIndices.map { profile.monthlyHealthAssessments[$0].id }
            profile.monthlyHealthAssessments = profile.monthlyHealthAssessments.enumerated()
                .filter { !extraIndices.contains($0.offset) }
                .map(\.element)
        } else {
            let newAssessment = AstraHealthAssessment(
                date: now,
                score: score,
                status: status,
                keyInsights: insights,
                insights: assessmentInsights
            )
            profile.monthlyHealthAssessments.append(newAssessment)
            savedAssessment = newAssessment
        }

        currentProfile = profile
        persistMutationToSupabase { userID, _ in
            for dupID in duplicateIDsToDelete {
                _ = try? await SupabaseRepository.shared.deleteHealthAssessment(dupID)
            }
            try await SupabaseRepository.shared.saveHealthAssessment(savedAssessment, userId: userID)
        }
    }

    func linkGuestAssessmentAndSave(data: CompleteAssessmentData, score: Int, status: String, insights: [String], assessmentInsights: FinancialAssessmentInsights) {
        updateProfile(from: data)
        saveAssessmentToHistory(score: score, status: status, insights: insights, assessmentInsights: assessmentInsights)
        isAssessmentSkipped = false
        isGuest = false
        showDashboard = true
    }

    func syncProfile() {
        persistLocalAccountCache(pendingRemoteSync: true)
        profileSyncTask?.cancel()
        profileSyncTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                return
            }

            guard !Task.isCancelled, let self else { return }
            await self.flushPendingSyncToSupabase(force: true)
        }
    }

    func flushPendingSyncToSupabase(force: Bool = false) async {
        guard force || hasPendingRemoteSync else { return }
        guard let profile = currentProfile else { return }
        do {
            let session = try await supabase.auth.session
            activeUserID = session.user.id
            try await SupabaseRepository.shared.syncFullProfile(profile, userId: session.user.id)
            for plan in savedPlans {
                try? await SupabaseRepository.shared.savePlan(plan, userId: session.user.id)
            }
            hasConfirmedRemoteProfileRow = true
            hasPendingRemoteSync = false
            persistLocalAccountCache(pendingRemoteSync: false)
        } catch {
            print("Supabase profile sync failed: \(error)")
        }
    }

    /// Confirms one existing profile domain without reopening the full assessment.
    func confirmFinancialData(_ domain: FinancialDataDomain, at date: Date = Date()) {
        guard var profile = currentProfile else { return }
        var records = profile.financialDataFreshness ?? []
        let record = FinancialDataFreshnessRecord(
            domain: domain,
            source: .userConfirmed,
            lastUpdatedAt: records.first(where: { $0.domain == domain })?.lastUpdatedAt ?? date,
            lastVerifiedAt: date,
            confidence: 1
        )
        records.removeAll { $0.domain == domain }
        records.append(record)
        profile.financialDataFreshness = records
        currentProfile = profile
        syncProfile()
    }

    func deleteAssessmentFromHistory(_ assessment: AstraHealthAssessment) {
        guard var profile = currentProfile else { return }
        profile.monthlyHealthAssessments.removeAll { $0.id == assessment.id }
        currentProfile = profile

        Task {
            if (try? await supabase.auth.session) != nil {
                _ = try? await SupabaseRepository.shared.deleteHealthAssessment(assessment.id)
            }
        }
    }
    
    init() {
        Task {
            await restoreSession()
        }
        // AMFI NAV sync runs entirely in the background — never on the critical path
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000) // 3 s after launch
            await syncMutualFundNAVs()
        }
    }

    // MARK: - Startup timeout helper
    /// Runs `operation` and cancels it after `seconds` seconds, throwing `CancellationError` on timeout.
    private func withStartupTimeout<T: Sendable>(seconds: Double, operation: @Sendable @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw CancellationError()
            }
            let result = try await group.next()!
            group.cancelAll()
            return result
        }
    }

    private func keepLaunchSplashVisible(from startTime: Date) async {
        let minimumDuration: TimeInterval = 1.0
        let remaining = minimumDuration - Date().timeIntervalSince(startTime)
        guard remaining > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
    }

    func restoreSession() async {
        print("⏱️ [STARTUP] restoreSession begin")
        let startTime = Date()
        await MainActor.run { isLoading = true }

        // Read biometric prefs synchronously from UserDefaults — no network needed
        let biometricEnabled = UserDefaults.standard.bool(forKey: "securityBiometricUnlockEnabled")
        let requireOnLaunch = UserDefaults.standard.object(forKey: "securityRequireUnlockOnLaunch") as? Bool ?? true

        do {
            // ── Step 1: Resolve auth session — hard 8-second timeout ─────────
            // supabase.auth.session performs a local token check and may trigger
            // a token refresh over the network. If the network is slow the SDK
            // can block for up to 60 s.  We cap this at 8 s; anything longer
            // is treated the same as an unauthenticated launch.
            let session = try await withStartupTimeout(seconds: 8) {
                try await supabase.auth.session
            }
            print("⏱️ [STARTUP] session resolved in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s — user: \(session.user.id)")

            // ── Step 2: Check MFA requirement (non-blocking, best-effort) ─────
            // This is a lightweight local SDK call in most versions; allow 4 s.
            let aal = try? await withStartupTimeout(seconds: 4) {
                try await supabase.auth.mfa.getAuthenticatorAssuranceLevel()
            }

            let needsMFA: Bool
            var mfaFactor: Factor? = nil
            if aal?.nextLevel == "aal2" && aal?.currentLevel == "aal1" {
                let factors = try? await withStartupTimeout(seconds: 4) {
                    try await supabase.auth.mfa.listFactors()
                }
                mfaFactor = factors?.all.first(where: { $0.status == FactorStatus.verified })
                needsMFA = mfaFactor != nil
            } else {
                needsMFA = false
            }

            // ── Step 3: Dismiss splash with cached user state if available ────
            let localCache = loadUserAccountCache(for: session.user.id)
            await keepLaunchSplashVisible(from: startTime)
            await MainActor.run {
                self.isHydratingAccountState = true
                self.activeUserID = session.user.id
                if let localCache {
                    if let cachedProfile = localCache.profile {
                        self.currentProfile = cachedProfile
                    }
                    self.savedPlans = localCache.savedPlans
                    self.completedPlanActionIDs = Set(localCache.completedPlanActionIDs)
                    self.isAssessmentSkipped = localCache.isAssessmentSkipped
                    self.hasPendingRemoteSync = localCache.pendingRemoteSync
                }
                self.isAuthenticated = true
                self.hasCompletedOnboarding = true
                self.showDashboard = true
                self.isGuest = false
                if needsMFA, let factor = mfaFactor {
                    self.mfaFactorId = factor.id
                    self.requiresMFAChallenge = true
                }
                if biometricEnabled && requireOnLaunch {
                    self.isLockedByBiometric = true
                }
                self.isHydratingAccountState = false
                self.isLoading = false  // ← splash dismissed here
            }
            if localCache?.profile != nil {
                recalculateFinancials()
            }
            print("⏱️ [STARTUP] splash dismissed in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s")

            // ── Step 4: Reconcile profile + plans with Supabase in background ─
            Task {
                _ = await self.hydrateAuthenticatedSession(session: session)
                await self.syncProfilePhotoIfNeeded(for: session.user.id)
                print("⏱️ [STARTUP] background profile load done in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s")
            }

        } catch {
            // Session unavailable (not signed in, token expired beyond refresh, or network timeout)
            print("⏱️ [STARTUP] no valid session (\(error)) — routing to onboarding in \(String(format: "%.2f", Date().timeIntervalSince(startTime)))s")
            await keepLaunchSplashVisible(from: startTime)
            await MainActor.run {
                self.hasCompletedOnboarding = false
                self.isLoading = false
            }
        }
    }
    
    func unlockApp() {
        isLockedByBiometric = false
    }

    private static let profileImageDataKey = "profileImageData"
    private static let profileImageOwnerKey = "profileImageOwnerUserID"
    private static let profileImagePendingUploadKey = "profileImagePendingUploadUserID"

    private func hasLegacyAvatarMetadata(_ session: Session) -> Bool {
        guard let value = session.user.userMetadata["avatar_base64"] else { return false }
        return value != .null
    }

    private func friendlyAuthErrorMessage(for error: Error, hasOversizedMetadata: Bool = false) -> String {
        let raw = "\(error.localizedDescription) \(String(describing: error))"
        if raw.contains("520") || raw.localizedCaseInsensitiveContains("cloudflare") {
            if hasOversizedMetadata {
                return "Unable to sign in because this account's saved session metadata is too large (Error 520). Clean up legacy avatar metadata in Supabase or contact support, then try again."
            }
            return "Our server returned a temporary error (Error 520). Please wait a moment and try again."
        }
        if raw.contains("Status Code: 5") {
            return "Our server is temporarily unavailable. Please try again in a moment."
        }
        return error.localizedDescription
    }

    private func clearUnfinishedSignInSession() async {
        try? await supabase.auth.signOut(scope: .local)
        activeUserID = nil
        hasConfirmedRemoteProfileRow = false
        hasPendingRemoteSync = false
    }

    func uploadProfilePhoto(_ data: Data) {
        UserDefaults.standard.set(data, forKey: Self.profileImageDataKey)
        if let activeID = activeUserID?.uuidString.lowercased() {
            UserDefaults.standard.set(activeID, forKey: Self.profileImageOwnerKey)
            UserDefaults.standard.set(activeID, forKey: Self.profileImagePendingUploadKey)
        }
        Task {
            guard let session = try? await supabase.auth.session else { return }
            let uid = session.user.id.uuidString.lowercased()
            UserDefaults.standard.set(uid, forKey: Self.profileImageOwnerKey)
            UserDefaults.standard.set(uid, forKey: Self.profileImagePendingUploadKey)
            do {
                _ = try await SupabaseRepository.shared.uploadAvatar(data: data, userId: session.user.id)
                if UserDefaults.standard.string(forKey: Self.profileImagePendingUploadKey) == uid {
                    UserDefaults.standard.removeObject(forKey: Self.profileImagePendingUploadKey)
                }
            } catch {
                print("⚠️ [SUPABASE] uploadProfilePhoto failed: \(error)")
            }
        }
    }

    func syncProfilePhotoToSupabaseIfNeeded() {
        Task {
            guard let session = try? await supabase.auth.session else { return }
            await syncProfilePhotoIfNeeded(for: session.user.id)
        }
    }

    private func syncProfilePhotoIfNeeded(for userId: UUID) async {
        let uid = userId.uuidString.lowercased()
        let defaults = UserDefaults.standard
        let owner = defaults.string(forKey: Self.profileImageOwnerKey)
        let pendingOwner = defaults.string(forKey: Self.profileImagePendingUploadKey)

        if pendingOwner == uid, let localData = defaults.data(forKey: Self.profileImageDataKey) {
            do {
                _ = try await SupabaseRepository.shared.uploadAvatar(data: localData, userId: userId)
                if defaults.string(forKey: Self.profileImagePendingUploadKey) == uid {
                    defaults.removeObject(forKey: Self.profileImagePendingUploadKey)
                }
            } catch {
                print("⚠️ [SUPABASE] pending avatar upload failed: \(error)")
            }
            return
        }

        if let owner, owner != uid {
            defaults.removeObject(forKey: Self.profileImageDataKey)
            defaults.removeObject(forKey: Self.profileImageOwnerKey)
        }

        // Always check remote Storage so profile photo changes made on another device sync down.
        if let remoteData = await SupabaseRepository.shared.fetchAvatar(userId: userId) {
            if defaults.data(forKey: Self.profileImageDataKey) != remoteData {
                defaults.set(remoteData, forKey: Self.profileImageDataKey)
            }
            defaults.set(uid, forKey: Self.profileImageOwnerKey)
        } else if let localData = defaults.data(forKey: Self.profileImageDataKey),
                  owner == nil || owner == uid {
            // Remote has no avatar yet; upload the local photo once so other devices can fetch it.
            defaults.set(uid, forKey: Self.profileImageOwnerKey)
            do {
                _ = try await SupabaseRepository.shared.uploadAvatar(data: localData, userId: userId)
                if defaults.string(forKey: Self.profileImagePendingUploadKey) == uid {
                    defaults.removeObject(forKey: Self.profileImagePendingUploadKey)
                }
            } catch {
                defaults.set(uid, forKey: Self.profileImagePendingUploadKey)
                print("⚠️ [SUPABASE] avatar migration upload failed: \(error)")
            }
        }
    }

    func signUp(name: String, email: String, password: String) async -> Bool {
        isAuthLoading = true
        authError = nil
        authNotice = nil
        do {
            let response = try await supabase.auth.signUp(
                email: email,
                password: password,
                data: [
                    "name": .string(name),
                    "full_name": .string(name)
                ]
            )
            guard let session = response.session else {
                authNotice = "Your account was created. Check \(email) for the confirmation link, then sign in."
                isAuthLoading = false
                return false
            }
            tempName = name
            tempEmail = email
            tempPassword = password
            _ = await hydrateAuthenticatedSession(session: session, preferredDisplayName: name)
            
            isAuthLoading = false
            return true
            
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
            isAuthLoading = false
            return false
        }
    }
    
    func completeSignUp() {
        isAuthenticated = true
        hasCompletedOnboarding = true
        isGuest = false
        
        if let pending = pendingGuestAssessment {
            linkGuestAssessmentAndSave(
                data: pending.data,
                score: pending.score,
                status: pending.status,
                insights: pending.insights,
                assessmentInsights: pending.assessmentInsights
            )
            pendingGuestAssessment = nil
        } else {
            showPostAuthOnboarding = true
        }
    }
    
    // MARK: - Sign in with Apple
    
    /// A random nonce used to verify the Apple ID token.
    private var currentNonce: String?
    
    /// Generates a cryptographically-secure random nonce string.
    private static func randomNonce(length: Int = 32) throws -> String {
        precondition(length > 0)
        var randomBytes = [UInt8](repeating: 0, count: length)
        let errorCode = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        guard errorCode == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(errorCode),
                userInfo: [NSLocalizedDescriptionKey: "Apple sign in could not be started. Please try again."]
            )
        }
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        return String(randomBytes.map { charset[Int($0) % charset.count] })
    }
    
    /// Returns the SHA256 hash of the input string.
    private static func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashed = SHA256.hash(data: inputData)
        return hashed.compactMap { String(format: "%02x", $0) }.joined()
    }
    
    /// Initiates the Sign in with Apple flow.
    func signInWithApple() {
        print("AppStateManager: signInWithApple() triggered")
        let nonce: String
        do {
            nonce = try Self.randomNonce()
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
            return
        }
        currentNonce = nonce
        
        let appleIDProvider = ASAuthorizationAppleIDProvider()
        let request = appleIDProvider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = Self.sha256(nonce)
        
        let delegate = AppleSignInDelegate { result in
            Task { @MainActor in
                print("AppStateManager: delegate callback received with result: \(result)")
                await self.handleAppleSignInResult(result)
            }
        }
        // Retain the delegate for the duration of the request
        self.appleSignInDelegate = delegate
        
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = delegate
        controller.presentationContextProvider = delegate
        controller.performRequests()
        print("AppStateManager: controller.performRequests() executed")
    }
    
    /// Stored reference to the delegate so it isn't deallocated.
    private var appleSignInDelegate: AppleSignInDelegate?
    
    /// Handles the result from Apple Sign-In and authenticates with Supabase.
    private func handleAppleSignInResult(_ result: Result<ASAuthorization, Error>) async {
        print("AppStateManager: handleAppleSignInResult starting")
        isAuthLoading = true
        authError = nil
        
        switch result {
        case .success(let authorization):
            print("AppStateManager: Apple authorization succeeded, extracting token")
            guard let appleIDCredential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let identityTokenData = appleIDCredential.identityToken,
                  let identityToken = String(data: identityTokenData, encoding: .utf8),
                  let nonce = currentNonce else {
                print("AppStateManager: Error - Failed to get Apple ID credentials or missing nonce")
                authError = "Failed to get Apple ID credentials."
                isAuthLoading = false
                return
            }
            
            do {
                print("AppStateManager: Attempting Supabase signInWithIdToken")
                let session = try await supabase.auth.signInWithIdToken(
                    credentials: .init(
                        provider: .apple,
                        idToken: identityToken,
                        nonce: nonce
                    )
                )
                print("AppStateManager: Supabase sign in succeeded for user: \(session.user.id)")
                
                let accountAge = Date().timeIntervalSince(session.user.createdAt)
                let isNewAppleAccount = abs(accountAge) < 120
                let fullName = [appleIDCredential.fullName?.givenName, appleIDCredential.fullName?.familyName]
                    .compactMap { $0 }
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let preferredName = (fullName.isEmpty || fullName.contains("@")) ? nil : fullName

                let hydration = await hydrateAuthenticatedSession(
                    session: session,
                    preferredDisplayName: preferredName
                )
                if hydration.remoteFetchFailed && !hydration.hadSavedProfile {
                    await clearUnfinishedSignInSession()
                    authError = hydration.errorMessage ?? "Unable to fetch your account data. Please check your connection and try again."
                    isAuthLoading = false
                    appleSignInDelegate = nil
                    currentNonce = nil
                    return
                }

                isAuthenticated = true
                hasCompletedOnboarding = true
                isGuest = false
                syncProfilePhotoToSupabaseIfNeeded()

                if let pending = self.pendingGuestAssessment {
                    self.linkGuestAssessmentAndSave(
                        data: pending.data,
                        score: pending.score,
                        status: pending.status,
                        insights: pending.insights,
                        assessmentInsights: pending.assessmentInsights
                    )
                    self.pendingGuestAssessment = nil
                } else if hydration.hadSavedProfile || !isNewAppleAccount {
                    showPostAuthOnboarding = false
                    showDashboard = true
                } else {
                    showPostAuthOnboarding = true
                    showDashboard = false
                }
                
            } catch {
                print("AppStateManager: Supabase auth error: \(error.localizedDescription)")
                authError = friendlyAuthErrorMessage(for: error)
            }
            
        case .failure(let error):
            print("AppStateManager: Apple authorization failed with error: \(error.localizedDescription) (code: \((error as NSError).code))")
            // User cancelled — don't show an error
            if (error as NSError).code == ASAuthorizationError.canceled.rawValue {
                // Do nothing
            } else {
                authError = friendlyAuthErrorMessage(for: error)
            }
        }
        
        isAuthLoading = false
        appleSignInDelegate = nil
        currentNonce = nil
    }

    func signIn(email: String, password: String) async {
        isAuthLoading = true
        authError = nil
        do {
            let session = try await supabase.auth.signIn(
                email: email,
                password: password
            )
            
            let aal = try? await supabase.auth.mfa.getAuthenticatorAssuranceLevel()
            if aal?.nextLevel == "aal2" && aal?.currentLevel == "aal1" {
                if let factors = try? await supabase.auth.mfa.listFactors(), let factor = factors.all.first(where: { $0.status == FactorStatus.verified }) {
                    await MainActor.run {
                        self.mfaFactorId = factor.id
                        self.requiresMFAChallenge = true
                        self.isAuthLoading = false
                    }
                    return
                }
            }
            
            let hydration = await hydrateAuthenticatedSession(session: session)
            if hydration.remoteFetchFailed && !hydration.hadSavedProfile {
                await clearUnfinishedSignInSession()
                authError = hydration.errorMessage ?? "Unable to fetch your account data. Please check your connection and try again."
                isAuthLoading = false
                return
            }

            isAuthenticated = true
            hasCompletedOnboarding = true
            isGuest = false
            syncProfilePhotoToSupabaseIfNeeded()

            let isNewAccount = abs(Date().timeIntervalSince(session.user.createdAt)) < 120

            if let pending = pendingGuestAssessment {
                linkGuestAssessmentAndSave(
                    data: pending.data,
                    score: pending.score,
                    status: pending.status,
                    insights: pending.insights,
                    assessmentInsights: pending.assessmentInsights
                )
                pendingGuestAssessment = nil
            } else if hydration.hadSavedProfile || !isNewAccount {
                showPostAuthOnboarding = false
                showDashboard = true
            } else {
                showPostAuthOnboarding = true
                showDashboard = false
            }
            
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
        }
        isAuthLoading = false
    }
    
    func completeMFA(code: String) async -> Bool {
        guard let factorId = mfaFactorId else { return false }
        isAuthLoading = true
        authError = nil
        do {
            let challenge = try await supabase.auth.mfa.challenge(params: MFAChallengeParams(factorId: factorId))
            _ = try await supabase.auth.mfa.verify(params: MFAVerifyParams(factorId: factorId, challengeId: challenge.id, code: code))
            
            let session = try await supabase.auth.session
            let hydration = await hydrateAuthenticatedSession(session: session)
            if hydration.remoteFetchFailed && !hydration.hadSavedProfile {
                await clearUnfinishedSignInSession()
                authError = hydration.errorMessage ?? "Unable to fetch your account data. Please check your connection and try again."
                isAuthLoading = false
                return false
            }

            isAuthenticated = true
            hasCompletedOnboarding = true
            isGuest = false
            syncProfilePhotoToSupabaseIfNeeded()

            let isNewAccount = abs(Date().timeIntervalSince(session.user.createdAt)) < 120

            if let pending = pendingGuestAssessment {
                linkGuestAssessmentAndSave(
                    data: pending.data,
                    score: pending.score,
                    status: pending.status,
                    insights: pending.insights,
                    assessmentInsights: pending.assessmentInsights
                )
                pendingGuestAssessment = nil
            } else if hydration.hadSavedProfile || !isNewAccount {
                showPostAuthOnboarding = false
                showDashboard = true
            } else {
                showPostAuthOnboarding = true
                showDashboard = false
            }
            requiresMFAChallenge = false
            mfaFactorId = nil
            isAuthLoading = false
            return true
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
            isAuthLoading = false
            return false
        }
    }
    // MARK: - Password Recovery
    func sendPasswordResetOTP(email: String) async -> Bool {
        isAuthLoading = true
        authError = nil
        do {
            try await supabase.auth.resetPasswordForEmail(email)
            forgotPasswordEmail = email
            isAuthLoading = false
            return true
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
            isAuthLoading = false
            return false
        }
    }
    
    func verifyPasswordResetOTP(otp: String) async -> Bool {
        isAuthLoading = true
        authError = nil
        do {
            _ = try await supabase.auth.verifyOTP(email: forgotPasswordEmail, token: otp, type: .recovery)
            isAuthLoading = false
            return true
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
            isAuthLoading = false
            return false
        }
    }
    
    func updatePassword(newPassword: String) async -> Bool {
        isAuthLoading = true
        authError = nil
        do {
            _ = try await supabase.auth.update(user: UserAttributes(password: newPassword))
            
            let session = try await supabase.auth.session
            let hydration = await hydrateAuthenticatedSession(session: session)
            if hydration.remoteFetchFailed && !hydration.hadSavedProfile {
                authError = hydration.errorMessage ?? "Unable to fetch your account data. Please check your connection and try again."
                isAuthLoading = false
                return false
            }

            isAuthenticated = true
            hasCompletedOnboarding = true
            isGuest = false
            syncProfilePhotoToSupabaseIfNeeded()

            let isNewAccount = abs(Date().timeIntervalSince(session.user.createdAt)) < 120

            if let pending = pendingGuestAssessment {
                linkGuestAssessmentAndSave(
                    data: pending.data,
                    score: pending.score,
                    status: pending.status,
                    insights: pending.insights,
                    assessmentInsights: pending.assessmentInsights
                )
                pendingGuestAssessment = nil
            } else if hydration.hadSavedProfile || !isNewAccount {
                showPostAuthOnboarding = false
                showDashboard = true
            } else {
                showPostAuthOnboarding = true
                showDashboard = false
            }
            isAuthLoading = false
            return true
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
            isAuthLoading = false
            return false
        }
    }

    /// Ensures `public.users` and `user_profiles` exist for the authenticated user,
    /// reconciles remote Supabase data with any unsynced local cache, and returns
    /// whether the account already had a persisted profile on Supabase or locally.
    @discardableResult
    private func hydrateAuthenticatedSession(
        session rawSession: Session,
        preferredDisplayName: String? = nil
    ) async -> AuthHydrationResult {
        let cleanup = await SupabaseRepository.shared.clearLegacyAvatarMetadataIfNeeded(session: rawSession)
        let session = cleanup.session
        let stillHasLegacyAvatarMetadata = hasLegacyAvatarMetadata(session)
        if let legacyAvatarData = cleanup.legacyAvatarData {
            let uid = session.user.id.uuidString.lowercased()
            let defaults = UserDefaults.standard
            if defaults.data(forKey: Self.profileImageDataKey) == nil
                || defaults.string(forKey: Self.profileImageOwnerKey) != uid {
                defaults.set(legacyAvatarData, forKey: Self.profileImageDataKey)
                defaults.set(uid, forKey: Self.profileImageOwnerKey)
            }
            if !stillHasLegacyAvatarMetadata {
                Task {
                    _ = try? await SupabaseRepository.shared.uploadAvatar(data: legacyAvatarData, userId: session.user.id)
                }
            }
        }

        activeUserID = session.user.id
        let localCache = loadUserAccountCache(for: session.user.id)
        await SupabaseRepository.shared.ensureUserRecord(userId: session.user.id, email: session.user.email)

        var remoteProfile: AstraUserProfile?
        var remoteFetchError: Error?
        do {
            remoteProfile = try await SupabaseRepository.shared.fetchFullProfile(userId: session.user.id)
        } catch {
            print("⚠️ [AUTH] fetchFullProfile attempt 1 failed: \(error) — retrying")
            try? await Task.sleep(for: .milliseconds(350))
            do {
                remoteProfile = try await SupabaseRepository.shared.fetchFullProfile(userId: session.user.id)
            } catch {
                remoteFetchError = error
                print("⚠️ [AUTH] fetchFullProfile failed: \(error)")
            }
        }

        let remotePlans = try? await SupabaseRepository.shared.fetchSavedPlans(userId: session.user.id)
        let hasRemoteOrCachedPlans = !(remotePlans?.isEmpty ?? true) || !(localCache?.savedPlans.isEmpty ?? true)

        var resolvedProfile: AstraUserProfile?
        var shouldPushToRemote = false
        var shouldPushFullSync = false
        var hadExistingSavedProfile = false

        if var remote = remoteProfile {
            hadExistingSavedProfile = true
            hasConfirmedRemoteProfileRow = true
            remote.createdAt = session.user.createdAt
            if remote.signUp.email.isEmpty, let email = session.user.email, !email.isEmpty {
                remote.signUp.email = email
            }
            remote.goals = remote.goals.deduplicated()
            remote.investments = remote.investments.deduplicated()
            remote.loans = remote.loans.deduplicated()
            remote.insurances = remote.insurances.deduplicated()
            remote.monthlyHealthAssessments = remote.monthlyHealthAssessments.deduplicatedByMonth()
            applySavedEmergencyFundComposition(to: &remote, userID: session.user.id)

            if let localProfile = localCache?.profile,
               (localCache?.pendingRemoteSync == true || (!remote.hasFinancialData && localProfile.hasFinancialData)) {
                if !remote.hasFinancialData && localProfile.hasFinancialData {
                    resolvedProfile = localProfile
                    shouldPushToRemote = true
                    shouldPushFullSync = true
                } else {
                    if (remote.basicDetails.name.isEmpty || remote.basicDetails.name == "User"),
                       !localProfile.basicDetails.name.isEmpty,
                       localProfile.basicDetails.name != "User" {
                        remote.basicDetails.name = localProfile.basicDetails.name
                        remote.signUp.signUpName = localProfile.basicDetails.name
                        shouldPushToRemote = true
                    }
                    resolvedProfile = remote
                }
            } else {
                resolvedProfile = remote
            }

            if let preferredDisplayName,
               !preferredDisplayName.isEmpty,
               (resolvedProfile?.basicDetails.name.isEmpty == true || resolvedProfile?.basicDetails.name == "User") {
                resolvedProfile?.basicDetails.name = preferredDisplayName
                resolvedProfile?.signUp.signUpName = preferredDisplayName
                shouldPushToRemote = true
            }
        } else if remoteFetchError == nil {
            hasConfirmedRemoteProfileRow = false
            if let localProfile = localCache?.profile {
                hadExistingSavedProfile = localProfile.hasFinancialData || hasRemoteOrCachedPlans
                resolvedProfile = localProfile
                shouldPushToRemote = localProfile.hasFinancialData || (localCache?.pendingRemoteSync == true)
                shouldPushFullSync = localProfile.hasFinancialData
            } else {
                hadExistingSavedProfile = hasRemoteOrCachedPlans
                let resolvedName = preferredDisplayName ?? resolveUserName(from: session.user)
                isHydratingAccountState = true
                setupEmptyProfile(
                    name: resolvedName,
                    email: session.user.email ?? "",
                    createdAt: session.user.createdAt
                )
                isHydratingAccountState = false
                resolvedProfile = currentProfile
                // Persist only the non-destructive profile header row; never run destructive child-row deletion for an empty fallback.
                shouldPushToRemote = true
                shouldPushFullSync = false
            }
        } else {
            // Remote fetch failed — never erase existing data or push a blank profile over remote state.
            if let existing = currentProfile {
                resolvedProfile = existing
                hadExistingSavedProfile = existing.hasFinancialData || hasRemoteOrCachedPlans
            } else if let localProfile = localCache?.profile {
                resolvedProfile = localProfile
                hadExistingSavedProfile = localProfile.hasFinancialData || hasRemoteOrCachedPlans
            } else {
                if let remotePlans, !remotePlans.isEmpty {
                    isHydratingAccountState = true
                    savedPlans = remotePlans
                    isHydratingAccountState = false
                }
                return AuthHydrationResult(
                    hadSavedProfile: hasRemoteOrCachedPlans,
                    remoteFetchFailed: !hasRemoteOrCachedPlans,
                    errorMessage: remoteFetchError.map {
                        friendlyAuthErrorMessage(for: $0, hasOversizedMetadata: stillHasLegacyAvatarMetadata)
                    }
                )
            }
        }

        isHydratingAccountState = true
        if let resolvedProfile {
            currentProfile = resolvedProfile
        }
        if let remotePlans, !remotePlans.isEmpty {
            savedPlans = remotePlans
        } else if let cachedPlans = localCache?.savedPlans, !cachedPlans.isEmpty {
            savedPlans = cachedPlans
            if remoteFetchError == nil { shouldPushToRemote = true }
        }
        if let cachedActionIDs = localCache?.completedPlanActionIDs, !cachedActionIDs.isEmpty {
            completedPlanActionIDs.formUnion(cachedActionIDs)
        }
        if let cachedSkipped = localCache?.isAssessmentSkipped {
            isAssessmentSkipped = cachedSkipped
        }
        isHydratingAccountState = false

        if resolvedProfile != nil {
            isHydratingAccountState = true
            recalculateFinancials()
            isHydratingAccountState = false
        }

        if shouldPushToRemote, pendingGuestAssessment == nil, let profileToSync = currentProfile {
            do {
                if shouldPushFullSync {
                    try await SupabaseRepository.shared.syncFullProfile(profileToSync, userId: session.user.id)
                } else {
                    try await SupabaseRepository.shared.saveUserProfile(profileToSync, userId: session.user.id)
                }
                for plan in savedPlans {
                    try? await SupabaseRepository.shared.savePlan(plan, userId: session.user.id)
                }
                hasConfirmedRemoteProfileRow = true
                persistLocalAccountCache(pendingRemoteSync: false)
            } catch {
                print("⚠️ [AUTH] initial profile sync failed: \(error)")
                persistLocalAccountCache(pendingRemoteSync: true)
            }
        } else {
            persistLocalAccountCache(pendingRemoteSync: remoteFetchError != nil ? (localCache?.pendingRemoteSync ?? false) : false)
        }

        return AuthHydrationResult(
            hadSavedProfile: hadExistingSavedProfile,
            remoteFetchFailed: remoteFetchError != nil,
            errorMessage: remoteFetchError.map {
                friendlyAuthErrorMessage(for: $0, hasOversizedMetadata: stillHasLegacyAvatarMetadata)
            }
        )
    }

    private func resolveUserName(from user: User) -> String {
        let metadata = user.userMetadata
        if let val = metadata["full_name"]?.stringValue,
           !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !val.contains("@") {
            return val.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let val = metadata["name"]?.stringValue,
           !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !val.contains("@") {
            return val.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "User"
    }

    func signOut() async {
        await flushPendingSyncToSupabase()
        do {
            try await supabase.auth.signOut(scope: .local)
            profileSyncTask?.cancel()
            activeUserID = nil
            hasConfirmedRemoteProfileRow = false
            hasPendingRemoteSync = false
            isAuthenticated = false
            isGuest = false
            isAssessmentSkipped = false
            pendingGuestAssessment = nil
            UserDefaults.standard.removeObject(forKey: Self.profileImageDataKey)
            UserDefaults.standard.removeObject(forKey: Self.profileImageOwnerKey)
            UserDefaults.standard.removeObject(forKey: Self.profileImagePendingUploadKey)
            
            showDashboard = false
            showPostAuthOnboarding = false
            showPersonalizedHealthPlan = false
            completedPlanActionIDs = []
            tempName = ""
            tempEmail = ""
            tempPassword = ""
            currentProfile = nil
            savedPlans = []
        } catch {
            authError = friendlyAuthErrorMessage(for: error)
        }
    }
    
    var mfService = MFService.shared
    
    func updateProfile(from assessmentData: CompleteAssessmentData) {
        let signUp = AstraSignUp(
            signUpName: assessmentData.name,
            email: assessmentData.email.isEmpty ? "user@example.com" : assessmentData.email,
            password: assessmentData.password
        )
        
        let rawIncome = Double(assessmentData.income) ?? 0
        let incomeValue = rawIncome.isFinite ? rawIncome : 0
        let incomeAfterTaxValue = incomeValue // Removed 20% default tax estimate
        
        let rawExpenses = Double(assessmentData.expenditure) ?? 0
        let expensesValue = rawExpenses.isFinite ? rawExpenses : 0
        
        let rawEmergency = Double(assessmentData.emergencyFundAmount) ?? 0
        let emergencyValue = rawEmergency.isFinite ? rawEmergency : 0
        
        let basic = AstraBasicDetails(
            name: assessmentData.name,
            age: Int(assessmentData.age.trimmingCharacters(in: .whitespaces)) ?? 0,
            gender: assessmentData.gender == .male ? .male : .female,
            maritalStatus: .single,
            adultDependents: self.currentProfile?.basicDetails.adultDependents ?? Int(assessmentData.numberOfDependents) ?? 1,
            childDependents: 0,
            incomeType: assessmentData.incomeType == .fixed ? .fixed : .variable,
            monthlyIncome: incomeValue,
            monthlyIncomeAfterTax: incomeValue, // Removed 20% default tax estimate
            monthlyExpenses: expensesValue,
            emergencyFundAmount: emergencyValue,
            activeInvestment: !assessmentData.investmentEntries.isEmpty,
            riskTolerance: Self.deriveRiskTolerance(
                savingsRate: incomeAfterTaxValue > 0 ? (incomeAfterTaxValue - expensesValue) / incomeAfterTaxValue : 0,
                investmentCount: assessmentData.investmentEntries.count
            ),
            investmentHorizon: Self.deriveInvestmentHorizon(
                age: Int(assessmentData.age.trimmingCharacters(in: .whitespaces)) ?? 30,
                dependents: Int(assessmentData.numberOfDependents) ?? 0
            )
        )
        
        let profileInvestments = assessmentData.investmentEntries.map { entry in
            let rawAmt = Double(entry.amount) ?? 0
            var inv = AstraInvestment(
                id: entry.id,
                investmentType: mapInvestmentType(entry.type),
                investmentName: entry.fundName,
                investmentAmount: rawAmt.isFinite ? rawAmt : 0,
                startDate: entry.startDate,
                mode: entry.mode == .sip ? .sip : .lumpsum,
                schemeCode: entry.schemeCode,
                isin: entry.isin,
                symbol: entry.symbol,
                quantity: Double(entry.quantity),
                livePrice: entry.livePrice
            )
            
            // Map transaction history
            inv.installments = entry.transactions.map { tx in
                AstraInvestmentTransaction(
                    id: tx.id,
                    date: tx.date,
                    type: tx.type.lowercased() == "sell" ? .sell : .buy,
                    amount: tx.amount,
                    nav: tx.nav,
                    units: tx.units
                )
            }
            return inv
        }
        
        let profileLoans = assessmentData.loanEntries.map { entry in
            let rawAmt  = Double(entry.sanctionedAmount.isEmpty ? entry.amount : entry.sanctionedAmount) ?? 0
            let rawRate = Double(entry.interestRate) ?? 0
            let totalPeriod = Int(entry.totalLoanPeriodMonths.isEmpty ? entry.tenure : entry.totalLoanPeriodMonths) ?? 0
            let moraPeriod  = Int(entry.moratoriumPeriodMonths.isEmpty ? entry.moratorium : entry.moratoriumPeriodMonths) ?? 0

            var loan = AstraLoan(
                id: entry.id,
                loanType: mapLoanType(entry.type),
                lender: mapLender(entry.lenderName),
                loanAmount: rawAmt.isFinite  ? rawAmt  : 0,
                interestRate: rawRate.isFinite ? rawRate : 0,
                interestType: entry.interestType,
                compoundingFrequency: entry.frequency,
                loanStartDate: entry.sanctionDate,
                loanTenureMonths: totalPeriod
            )
            loan.loanName = entry.loanName.trimmingCharacters(in: .whitespacesAndNewlines)
            loan.insurancePremium = Double(entry.insurancePremium) ?? 0
            loan.moratoriumMonths = moraPeriod
            
            if let emiVal = Double(entry.emiAmount), emiVal > 0 {
                loan.emiAmount = emiVal
            }
            return loan
        }
        
        let profileInsurances = assessmentData.insuranceEntries.map { entry in
            var ins = AstraInsurance(
                id: entry.id,
                insuranceType: mapInsuranceType(entry.currentType),
                provider: entry.insurer,
                policyNumber: entry.policyNumber,
                sumAssured: Double(entry.coverAmount) ?? 0,
                annualPremium: Double(entry.annualPremium) ?? 0,
                startDate: entry.startDate,
                expiryDate: entry.expiryDate
            )
            
            ins.basePremium = Double(entry.basePremium) ?? (ins.annualPremium * 0.8)
            ins.taxesGST = Double(entry.taxesGST) ?? (ins.annualPremium * 0.18)
            ins.premiumFrequency = entry.premiumFrequency
            
            switch entry.details {
            case .life(let d):
                ins.lifeDetails = AstraLifeInsuranceDetails(
                    nomineeName: d.nomineeName,
                    maturityBenefit: Double(d.maturityBenefit),
                    deathBenefit: Double(d.deathBenefit),
                    lifeInsuranceType: d.lifeInsuranceType
                )
            case .term(let d):
                ins.lifeDetails = AstraLifeInsuranceDetails(
                    nomineeName: d.nomineeName,
                    maturityBenefit: 0,
                    deathBenefit: Double(d.deathBenefit),
                    lifeInsuranceType: "Term"
                )
            case .ulip(let d):
                ins.lifeDetails = AstraLifeInsuranceDetails(
                    nomineeName: d.nomineeName,
                    maturityBenefit: 0,
                    deathBenefit: 0,
                    lifeInsuranceType: "ULIP"
                )
                ins.surrenderValue = Double(d.surrenderValue)
                ins.expectedMaturityAmount = Double(d.expectedMaturityAmount)
            case .health(let d):
                ins.healthDetails = AstraHealthInsuranceDetails(
                    planType: d.planType,
                    roomRentLimit: Double(d.roomRentLimit),
                    daycareProcedures: d.daycareProcedures,
                    networkHospitalsCount: Int(d.networkHospitalsCount)
                )
            case .criticalIllness(_):
                ins.healthDetails = AstraHealthInsuranceDetails(
                    planType: "N/A",
                    roomRentLimit: 0,
                    daycareProcedures: true,
                    networkHospitalsCount: 0
                )
                
            case .motor(let d):
                ins.motorDetails = AstraMotorInsuranceDetails(
                    vehicleModel: d.vehicleModel,
                    idv: Double(d.idv),
                    zeroDep: d.zeroDep,
                    roadsideAssistance: d.roadsideAssistance
                )
            case .travel(_):
                
                break
            }
            
            return ins
        }
        
        let assets = AstraAssets(
            stocksHoldingAmount: profileInvestments.filter { $0.investmentType == .stocks }.map { $0.investmentAmount }.reduce(0, +),
            mutualFundHoldingAmount: profileInvestments.filter { $0.investmentType == .mutualFund }.map { $0.investmentAmount }.reduce(0, +),
            otherInvestmentAmount: profileInvestments.filter { [.cryptocurrency, .other, .nps, .ppf, .bonds, .cashSavings, .emergencyFund, .goldETF].contains($0.investmentType) }.map { $0.investmentAmount }.reduce(0, +),
            propertyAmount: profileInvestments.filter { $0.investmentType == .realEstate }.map { $0.investmentAmount }.reduce(0, +),
            vehiclesAmount: 0,
            depositsAmount: profileInvestments.filter { $0.investmentType == .deposits }.map { $0.investmentAmount }.reduce(0, +),
            jewelleryAmount: profileInvestments.filter { $0.investmentType == .physicalGold }.map { $0.investmentAmount }.reduce(0, +)
        )
        
        let liabilities = AstraLiabilities(
            homeLoanAmount: profileLoans.filter { $0.loanType == .homeLoan }.map { $0.loanAmount }.reduce(0, +),
            vehicleLoanAmount: profileLoans.filter { $0.loanType == .carLoan }.map { $0.loanAmount }.reduce(0, +),
            creditCardBills: profileLoans.filter { $0.loanType == .creditCard }.map { $0.loanAmount }.reduce(0, +),
            educationLoanAmount: profileLoans.filter { $0.loanType == .educationLoan }.map { $0.loanAmount }.reduce(0, +),
            otherLoanAmount: profileLoans.filter { ![.homeLoan, .carLoan, .educationLoan, .creditCard].contains($0.loanType) }.map { $0.loanAmount }.reduce(0, +)
        )
        
        let totalAs = assets.totalAssets
        let totalLi = liabilities.totalLiabilities
        let netWorth = totalAs - totalLi
        
        let newInvestments = profileInvestments
        let newLoans = profileLoans
        let newInsurances = profileInsurances
        
        if var existingProfile = self.currentProfile {
            existingProfile.signUp.email = assessmentData.email.isEmpty
                    ? existingProfile.signUp.email : assessmentData.email
            
            // ─── Investment Upsert (NON-DESTRUCTIVE) ───────────────────────────────
            // All linked/broker investments AND previously saved manual investments must
            // survive assessment re-runs, monthly reviews, and app rebuilds.
            // Strategy:
            //   1. Retain every existing investment that is NOT being replaced by an
            //      equivalent entry from the new assessment.
            //   2. Upsert assessment-sourced investments by matching equivalents.
            // This means: adding cash / changing allocation NEVER clears investments.
            var updatedInvestments: [AstraInvestment] = []
            var replacedExistingIDs = Set<UUID>()
            for inv in newInvestments {
                if let existingIdx = existingProfile.investments.firstIndex(where: { $0.isEquivalent(to: inv) }) {
                    let merged = existingProfile.investments[existingIdx].merged(with: inv)
                    updatedInvestments.append(merged)
                    replacedExistingIDs.insert(existingProfile.investments[existingIdx].id)
                } else {
                    updatedInvestments.append(inv)
                }
            }
            // Retain ALL existing investments not replaced by the assessment upsert
            let retained = existingProfile.investments.filter { !replacedExistingIDs.contains($0.id) }
            existingProfile.investments = (retained + updatedInvestments).deduplicated()
            
            // Upsert loans (preserving existing tracking progress, payments, and installments paid)
            var updatedLoans: [AstraLoan] = []
            for loan in newLoans {
                if let existingIdx = existingProfile.loans.firstIndex(where: { $0.isEquivalent(to: loan) }) {
                    updatedLoans.append(existingProfile.loans[existingIdx].merged(with: loan))
                } else {
                    updatedLoans.append(loan)
                }
            }
            existingProfile.loans = updatedLoans.deduplicated()
            
            // Update insurances with latest assessment insurance entries
            if assessmentData.hasCompletedInsuranceStep && !assessmentData.isInsured && !assessmentData.areDependentsInsured {
                existingProfile.insurances.removeAll()
            } else {
                var updatedInsurances: [AstraInsurance] = []
                for ins in newInsurances {
                    if let existingIdx = existingProfile.insurances.firstIndex(where: { $0.isEquivalent(to: ins) }) {
                        updatedInsurances.append(existingProfile.insurances[existingIdx].merged(with: ins))
                    } else {
                        updatedInsurances.append(ins)
                    }
                }
                existingProfile.insurances = updatedInsurances.deduplicated()
            }
            
            existingProfile.goals = existingProfile.goals.deduplicated()
            
            if !assessmentData.income.isEmpty {
                existingProfile.basicDetails.monthlyIncome = incomeValue
                existingProfile.basicDetails.monthlyIncomeAfterTax = incomeValue
            }
            if !assessmentData.expenditure.isEmpty {
                existingProfile.basicDetails.monthlyExpenses = expensesValue
            }
            if !assessmentData.emergencyFundAmount.isEmpty {
                existingProfile.basicDetails.emergencyFundAmount = emergencyValue
            }
            if !assessmentData.name.trimmingCharacters(in: .whitespaces).isEmpty {
                existingProfile.basicDetails.name = assessmentData.name
            }
            let parsedAge = Int(assessmentData.age.trimmingCharacters(in: .whitespaces)) ?? 0
            if parsedAge > 0 {
                existingProfile.basicDetails.age = parsedAge
            }
            existingProfile.basicDetails.gender = assessmentData.gender == .male ? .male : .female
            existingProfile.basicDetails.incomeType = assessmentData.incomeType == .fixed ? .fixed : .variable
            
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM"
            let monthKey = df.string(from: Date())
            
            var cf = existingProfile.cashflowData ?? CashflowEntry()
            if cf.incomeSources.isEmpty && incomeValue > 0 {
                cf.incomeSources = [.init(name: "Salary/Income", amount: incomeValue)]
            }
            if cf.expenseSources.isEmpty && expensesValue > 0 {
                cf.expenseSources = [.init(name: "Total Expenses", amount: expensesValue)]
            }
            existingProfile.cashflowData = cf
            existingProfile.monthlyCashflowSnapshots[monthKey] = cf
            
            self.currentProfile = existingProfile
        } else {
            // NEW PROFILE
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM"
            let monthKey = df.string(from: Date())
            
            var cf = CashflowEntry()
            if incomeValue > 0 {
                cf.incomeSources = [.init(name: "Salary/Income", amount: incomeValue)]
            }
            if expensesValue > 0 {
                cf.expenseSources = [.init(name: "Total Expenses", amount: expensesValue)]
            }
            
            var newProfile = AstraUserProfile(
                signUp: signUp,
                basicDetails: basic,
                assets: assets,
                liabilities: liabilities,
                investments: profileInvestments,
                loans: profileLoans,
                insurances: profileInsurances,
                goals: [],
                financialHealthReport: nil,
                cashflowData: cf,
                monthlyHealthAssessments: [],
                isSetuConnected: false
            )
            newProfile.monthlyCashflowSnapshots[monthKey] = cf
            self.currentProfile = newProfile
        }
        
        // Ensure any already-connected Upstox holdings stay attached to the profile
        // even when assessment runs on a fresh or guest-linked profile.
        if UpstoxViewModel.shared.isConnected,
           var profile = self.currentProfile,
           !profile.investments.contains(where: { $0.brokerSource == "Upstox" }) {
            let cachedLinked = Self.makeConnectedUpstoxInvestments(
                from: UpstoxViewModel.shared.holdings,
                mutualFunds: UpstoxViewModel.shared.mutualFundHoldings
            )
            if !cachedLinked.isEmpty {
                profile.investments = (profile.investments + cachedLinked).deduplicated()
                self.currentProfile = profile
            }
        }

        recalculateFinancials() // Ensure all scores are updated with merged data
        
        Task {
            await syncMutualFundNAVs()
        }
        Task {
            await syncConnectedUpstoxInvestmentsIfNeeded()
        }
        Task {
            if let session = try? await supabase.auth.session,
               let profile = currentProfile {
                do {
                    try await SupabaseRepository.shared.syncFullProfile(profile, userId: session.user.id)
                    hasConfirmedRemoteProfileRow = true
                    persistLocalAccountCache(pendingRemoteSync: false)
                    print("Supabase sync successful for user: \(session.user.id)")
                } catch {
                    print("Supabase sync failed: \(error)")
                }
            }
        }
    }
    
    private func mapInvestmentType(_ type: AssessmentInvestmentEntry.InvestmentType) -> AstraInvestmentType {
        switch type {
        case .mutualFund: return .mutualFund
        case .stocks: return .stocks
        case .bonds: return .bonds
        case .realEstate: return .realEstate
        case .gold: return .physicalGold
        case .crypto: return .cryptocurrency
        case .ppf: return .ppf
        case .nps: return .nps
        }
    }
    
    private func mapLoanType(_ type: AssessmentLoanEntry.LoanType) -> AstraLoanType {
        switch type {
        case .homeLoan: return .homeLoan
        case .carLoan: return .carLoan
        case .educationLoan: return .educationLoan
        case .businessLoan: return .businessLoan
        case .personalLoan: return .personalLoan
        case .creditCard: return .creditCard
        }
    }
    
    private func mapLender(_ name: String) -> AstraLoanLender {
        switch name {
        case "SBI": return .stateBankOfIndia
        case "HDFC Bank": return .hdfcBank
        case "ICICI Bank": return .iciciBank
        case "Axis Bank": return .axisBank
        case "Kotak Mahindra": return .kotakMahindra
        case "Other": return .other
        default: return .other
        }
    }
    
    private func mapInsuranceType(_ type: AssessmentInsuranceEntry.InsuranceType) -> AstraInsuranceType {
        switch type {
        case .health: return .health
        case .life: return .life
        case .criticalIllness: return .criticalIllness
        case .term: return .termLifeInsurance
        case .motor: return .motor
        case .travel: return .travel
        case .ulip: return .ulip
        }
    }
    
    // MARK: - Derived profile attributes from assessment data

    /// Derives risk tolerance from savings behaviour and investment activity.
    /// No hardcoded "medium" default — inferred from real data.
    private static func deriveRiskTolerance(savingsRate: Double, investmentCount: Int) -> AstraRiskTolerance {
        switch (savingsRate, investmentCount) {
        case (let s, let c) where s >= 0.35 && c >= 3: return .high
        case (let s, _)     where s >= 0.20:            return .medium
        default:                                         return .low
        }
    }

    /// Derives investment horizon from age and number of dependents.
    /// Younger users with few dependents → long-term; older or more dependents → shorter.
    private static func deriveInvestmentHorizon(age: Int, dependents: Int) -> AstraInvestmentHorizon {
        switch (age, dependents) {
        case (let a, _) where a < 35: return .longTerm
        case (let a, let d) where a < 50 && d <= 2: return .mediumTerm
        default: return .shortTerm
        }
    }

    func recalculateFinancials() {
        guard var profile = currentProfile else { return }

        // Linked investments retain their own values and automatically update the
        // emergency-fund balance whenever holdings are refreshed.
        if let linkedIDs = profile.emergencyFundLinkedInvestmentIDs {
            let linkedIDSet = Set(linkedIDs)
            let linkedValue = profile.investments
                .filter { linkedIDSet.contains($0.id) }
                .reduce(0.0) { $0 + $1.currentValue.safeFinite }
            let manualAmount = profile.emergencyFundManualAmount
                ?? profile.basicDetails.emergencyFundAmount
            profile.emergencyFundManualAmount = manualAmount
            profile.basicDetails.emergencyFundAmount = (manualAmount + linkedValue).safeFinite
        }
        
        var newAssets = profile.assets
        newAssets.stocksHoldingAmount = profile.investments.filter { $0.investmentType == .stocks }.map { $0.currentValue.safeFinite }.reduce(0, +)
        newAssets.mutualFundHoldingAmount = profile.investments.filter { $0.investmentType == .mutualFund }.map { $0.currentValue.safeFinite }.reduce(0, +)
        newAssets.depositsAmount = profile.investments.filter { $0.investmentType == .deposits }.map { $0.currentValue.safeFinite }.reduce(0, +)
        newAssets.propertyAmount = profile.investments.filter { $0.investmentType == .realEstate }.map { $0.currentValue.safeFinite }.reduce(0, +)
        newAssets.jewelleryAmount = profile.investments.filter { $0.investmentType == .physicalGold }.map { $0.currentValue.safeFinite }.reduce(0, +)
        newAssets.otherInvestmentAmount = profile.investments.filter { [.cryptocurrency, .other, .nps, .ppf, .bonds, .cashSavings, .emergencyFund, .goldETF].contains($0.investmentType) }.map { $0.currentValue.safeFinite }.reduce(0, +)
        profile.assets = newAssets
        
        var newLiabilities = profile.liabilities
        newLiabilities.homeLoanAmount = profile.loans.filter { $0.loanType == .homeLoan }.map { $0.loanAmount }.reduce(0, +)
        newLiabilities.vehicleLoanAmount = profile.loans.filter { $0.loanType == .carLoan }.map { $0.loanAmount }.reduce(0, +)
        newLiabilities.educationLoanAmount = profile.loans.filter { $0.loanType == .educationLoan }.map { $0.loanAmount }.reduce(0, +)
        newLiabilities.creditCardBills = profile.loans.filter { $0.loanType == .creditCard }.map { $0.loanAmount }.reduce(0, +)
        newLiabilities.otherLoanAmount = profile.loans.filter { ![.homeLoan, .carLoan, .educationLoan, .creditCard].contains($0.loanType) }.map { $0.loanAmount }.reduce(0, +)
        profile.liabilities = newLiabilities
        
        let totalAs = profile.assets.totalAssets
        let totalLi = profile.liabilities.totalLiabilities
        let netWorth = totalAs - totalLi
        
        let incomeAfterTax = profile.basicDetails.monthlyIncomeAfterTax
        let expenses = profile.basicDetails.monthlyExpenses
        let savingsRate = incomeAfterTax > 0 ? (((incomeAfterTax - expenses) / incomeAfterTax) * 100).safeFinite : 0
        
        let totalEMIs = profile.loans.reduce(0.0) { $0 + $1.calculatedEMI }
        let dti = profile.basicDetails.monthlyIncome > 0 ? (totalEMIs / profile.basicDetails.monthlyIncome).safeFinite : 0
        
        let efTarget = profile.basicDetails.monthlyIncome * 6.0
        let efMonths = efTarget > 0 ? ((profile.basicDetails.emergencyFundAmount / efTarget) * 6.0).safeFinite : 0
        if profile.hasFinancialData {
            let currentInsights = FinancialAssessmentInsights.build(profile: profile, data: nil)
            let healthScore = currentInsights.overallScore.safeInt

            profile.financialHealthReport = AstraFinancialHealthReport(
                netWorth: netWorth,
                savingsRate: savingsRate,
                debtToIncomeRatio: dti,
                investmentScore: healthScore,
                emergencyFundMonths: efMonths
            )

            profile.monthlyHealthAssessments = profile.monthlyHealthAssessments.deduplicatedByMonth()
            let cal = Calendar.current
            if let idx = profile.monthlyHealthAssessments.firstIndex(where: { cal.isDate($0.date, equalTo: Date(), toGranularity: .month) }) {
                profile.monthlyHealthAssessments[idx].score = healthScore
                profile.monthlyHealthAssessments[idx].status = FinancialAssessmentInsights.statusTitle(for: healthScore)
                profile.monthlyHealthAssessments[idx].insights = currentInsights
                let concerns = currentInsights.activeConcerns.map(\.title)
                if !concerns.isEmpty {
                    profile.monthlyHealthAssessments[idx].keyInsights = concerns
                }
            }
        } else {
            profile.financialHealthReport = nil
        }
        
        // Sync goal currentAmount with dynamic total and detect goal achievement
        for i in 0..<profile.goals.count {
            let gid = profile.goals[i].id
            let linked = profile.investments.filter { $0.associatedGoalID == gid }
            let linkedTotal = linked.reduce(0.0) { $0 + $1.currentValue }
            if profile.goals[i].manualSavingsContribution == 0 && profile.goals[i].currentAmount > linkedTotal {
                profile.goals[i].manualSavingsContribution = profile.goals[i].currentAmount - linkedTotal
            }
            let newAmount = linkedTotal + profile.goals[i].manualSavingsContribution
            profile.goals[i].currentAmount = newAmount

            // Goal Achievement Detection — transition to goalAchieved + Protection Mode
            let target = profile.goals[i].targetAmount
            let currentStatus = profile.goals[i].status
            let notAlreadyAchieved = currentStatus != .goalAchieved && currentStatus != .protection
                && currentStatus != .completed && currentStatus != .cancelled
            if target > 0 && newAmount >= target && notAlreadyAchieved {
                profile.goals[i].status = .goalAchieved
                profile.goals[i].isProtectionModeEnabled = true
            }
        }
        
        var freshness = profile.financialDataFreshness ?? []
        let verifiedAt = Date()
        for domain in FinancialDataDomain.allCases {
            freshness.removeAll { $0.domain == domain }
            freshness.append(FinancialDataFreshnessRecord(
                domain: domain, source: .assessment, lastUpdatedAt: verifiedAt,
                lastVerifiedAt: verifiedAt, confidence: 0.9
            ))
        }
        profile.financialDataFreshness = freshness
        self.currentProfile = profile
    }
    
    func updateCashflow(_ cashflow: CashflowEntry) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile {
            profile.cashflowData = cashflow
            
            // Sync totals with basic details
            profile.basicDetails.monthlyExpenses = cashflow.totalExpenses
            
            let detailedIncome = cashflow.totalIncome
            if detailedIncome > 0 {
                profile.basicDetails.monthlyIncome = detailedIncome
                profile.basicDetails.monthlyIncomeAfterTax = detailedIncome
            }

            var freshness = profile.financialDataFreshness ?? []
            let updatedAt = Date()
            let updatedDomains: [FinancialDataDomain] = detailedIncome > 0 ? [.income, .expenses] : [.expenses]
            for domain in updatedDomains {
                freshness.removeAll { $0.domain == domain }
                freshness.append(FinancialDataFreshnessRecord(
                    domain: domain, source: .cashFlowUpdate, lastUpdatedAt: updatedAt,
                    lastVerifiedAt: updatedAt, confidence: 0.9
                ))
            }
            profile.financialDataFreshness = freshness
            
            let df = DateFormatter()
            df.dateFormat = "yyyy-MM"
            let monthKey = df.string(from: Date())
            profile.monthlyCashflowSnapshots[monthKey] = cashflow
            
            currentProfile = profile
            recalculateFinancials()
            Task {
                if let session = try? await supabase.auth.session {
                    do {
                        try await SupabaseRepository.shared.saveCashflowSnapshot(
                            cashflow,
                            monthKey: monthKey,
                            userId: session.user.id
                        )
                        try await SupabaseRepository.shared.saveUserProfile(
                            profile,
                            userId: session.user.id
                        )
                        print("Cashflow and UserProfile saved to Supabase")
                    } catch {
                        print("Cashflow/UserProfile save failed: \(error)")
                    }
                }
            }
        }
    }

    func updateFinancialPlanningJourney(_ journey: FinancialPlanningJourney) {
        ensureAuthenticatedProfile()
        guard var profile = currentProfile else { return }
        profile.planningJourney = journey
        currentProfile = profile
        syncProfile()
    }

    func updateMasterFinancialPlan(_ plan: MasterFinancialPlan) {
        ensureAuthenticatedProfile()
        guard var profile = currentProfile else { return }
        profile.masterFinancialPlan = plan
        currentProfile = profile
        syncProfile()
    }

    /// Completely deletes the current financial planning journey, all active/planned goals,
    /// and resets the financial roadmap so the user can start completely fresh.
    func deleteFinancialPlanAndJourney() {
        guard var profile = currentProfile else { return }
        let goalsToDelete = profile.goals
        let plansToDelete = savedPlans
        profile.goals.removeAll()
        profile.planningJourney = FinancialPlanningJourney()
        profile.masterFinancialPlan = nil
        currentProfile = profile
        savedPlans.removeAll()
        recalculateFinancials()
        syncProfile()
        Task {
            for goal in goalsToDelete {
                _ = try? await SupabaseRepository.shared.deleteGoal(goal.id)
            }
            for plan in plansToDelete {
                _ = try? await SupabaseRepository.shared.deleteSavedPlan(plan.id)
            }
        }
    }
    
    func addGoal(_ goal: AstraGoal) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile {
            let targetGoal: AstraGoal
            if let index = profile.goals.firstIndex(where: { $0.isEquivalent(to: goal) }) {
                let merged = profile.goals[index].merged(with: goal)
                profile.goals[index] = merged
                targetGoal = merged
            } else {
                profile.goals.append(goal)
                targetGoal = goal
            }
            profile.goals = profile.goals.deduplicated()
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                try await SupabaseRepository.shared.saveGoal(targetGoal, userId: userID)
            }
        }
    }
    
    func updateGoal(_ goal: AstraGoal) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile,
           let index = profile.goals.firstIndex(where: { $0.id == goal.id }) {
            profile.goals[index] = goal
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                try await SupabaseRepository.shared.saveGoal(goal, userId: userID)
            }
        }
    }
    
    func deleteGoal(at indexSet: IndexSet) {
        if var profile = currentProfile {
            let toDelete = indexSet.map { profile.goals[$0] }
            profile.goals.remove(atOffsets: indexSet)
            currentProfile = profile
            recalculateFinancials()
            Task {
                for goal in toDelete {
                    _ = try? await SupabaseRepository.shared.deleteGoal(goal.id)
                }
            }
        }
    }
    
    func deleteGoal(_ goal: AstraGoal) {
        if var profile = currentProfile,
           let index = profile.goals.firstIndex(where: { $0.id == goal.id }) {
            profile.goals.remove(at: index)
            currentProfile = profile
            recalculateFinancials()
            Task {
                _ = try? await SupabaseRepository.shared.deleteGoal(goal.id)
            }
        }
    }

    // MARK: - Goal Lifecycle

    /// Update a goal's status/protection fields and persist.
    func updateGoalStatus(_ updatedGoal: AstraGoal) {
        guard var profile = currentProfile,
              let index = profile.goals.firstIndex(where: { $0.id == updatedGoal.id }) else { return }
        profile.goals[index] = updatedGoal
        currentProfile = profile
        recalculateFinancials()
        Task {
            if let session = try? await supabase.auth.session {
                _ = try? await SupabaseRepository.shared.saveGoal(updatedGoal, userId: session.user.id)
            }
        }
    }

    /// Dismiss goal achievement notification. Preserves goalAchieved status but marks banner dismissed.
    func dismissGoalAchievementMessage(goalId: UUID) {
        guard var profile = currentProfile,
              let index = profile.goals.firstIndex(where: { $0.id == goalId }) else { return }
        profile.goals[index].achievementMessageDismissed = true
        currentProfile = profile
        Task {
            if let session = try? await supabase.auth.session {
                _ = try? await SupabaseRepository.shared.saveGoal(profile.goals[index], userId: session.user.id)
            }
        }
    }

    // MARK: - Atomic Financial Transfers

    /// Atomically transfer an amount FROM an investment TO cash (savings account).
    /// Updates both source and destination in the same profile mutation and appends a TransferRecord.
    /// Prevents double-counting — the same rupee cannot appear in both investment and cash.
    func executeGoalWithdrawal(
        goalId: UUID,
        investmentId: UUID?,
        amount: Double,
        note: String? = nil
    ) {
        guard var profile = currentProfile, amount > 0 else { return }

        // 1. Reduce the investment value (mark as withdrawn / reduce amount)
        let goalName = profile.goals.first(where: { $0.id == goalId })?.goalName ?? "Goal"
        if let investId = investmentId,
           let invIdx = profile.investments.firstIndex(where: { $0.id == investId }) {
            let currentVal = profile.investments[invIdx].currentValue
            let remaining = max(0, currentVal - amount)
            // Reflect the reduction via investmentAmount (for non-broker manual investments)
            if !profile.investments[invIdx].isLinked {
                profile.investments[invIdx].investmentAmount = max(0, profile.investments[invIdx].investmentAmount - amount)
            }
            profile.investments[invIdx].status = remaining <= 0 ? .withdrawn : .active
        }

        // 2. Increase cash (savings account)
        profile.assets.savingsAccountAmount += amount

        // 3. Update goal: mark as protection / completed and record protected cash
        if let gIdx = profile.goals.firstIndex(where: { $0.id == goalId }) {
            profile.goals[gIdx].protectedCashAmount += amount
            profile.goals[gIdx].status = .protection
        }

        // 4. Append transfer record (audit trail, prevents double-count queries)
        let transfer = FinancialTransferRecord(
            fromEntity: "\(goalName) Investment",
            toEntity: "Cash / Savings",
            amount: amount,
            transferType: .goalAchievementWithdrawal,
            note: note
        )
        profile.safeTransferHistory.append(transfer)

        currentProfile = profile
        recalculateFinancials()

        Task {
            if let session = try? await supabase.auth.session {
                _ = try? await SupabaseRepository.shared.syncFullProfile(profile, userId: session.user.id)
            }
        }
    }

    // MARK: - Monthly Performance Records

    /// Record a monthly performance entry for an investment / goal without treating the return as a new contribution.
    func recordMonthlyPerformance(
        goalId: UUID? = nil,
        investmentId: UUID? = nil,
        period: String,
        openingValue: Double,
        closingValue: Double
    ) {
        guard var profile = currentProfile else { return }
        let returnAmount = closingValue - openingValue
        let returnPct = openingValue > 0 ? (returnAmount / openingValue) * 100 : 0
        let record = InvestmentPerformanceRecord(
            investmentId: investmentId,
            goalId: goalId,
            period: period,
            openingValue: openingValue,
            closingValue: closingValue,
            returnAmount: returnAmount,
            returnPercentage: returnPct
        )
        profile.safePerformanceRecords.append(record)
        currentProfile = profile
        // Sync async — performance records are non-critical path
        Task {
            if let session = try? await supabase.auth.session {
                _ = try? await SupabaseRepository.shared.syncFullProfile(profile, userId: session.user.id)
            }
        }
    }

    /// Move a realized return FROM an investment TO cash atomically (no double-counting).
    func realizeReturnToCash(recordId: UUID, investmentId: UUID, amount: Double) {
        guard var profile = currentProfile, amount > 0 else { return }
        let invName = profile.investments.first(where: { $0.id == investmentId })?.investmentName ?? "Investment"

        // Reduce investment amount by realized return
        if let invIdx = profile.investments.firstIndex(where: { $0.id == investmentId }),
           !profile.investments[invIdx].isLinked {
            profile.investments[invIdx].investmentAmount = max(0, profile.investments[invIdx].investmentAmount - amount)
        }

        // Increase cash (savings account)
        profile.assets.savingsAccountAmount += amount

        // Append transfer record
        let transfer = FinancialTransferRecord(
            fromEntity: invName,
            toEntity: "Cash / Savings",
            amount: amount,
            transferType: .returnRealization
        )
        profile.safeTransferHistory.append(transfer)

        currentProfile = profile
        recalculateFinancials()
        Task {
            if let session = try? await supabase.auth.session {
                _ = try? await SupabaseRepository.shared.syncFullProfile(profile, userId: session.user.id)
            }
        }
    }

    func addInvestment(_ investment: AstraInvestment) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile {
            let targetInv: AstraInvestment
            if let index = profile.investments.firstIndex(where: { $0.isEquivalent(to: investment) }) {
                let merged = profile.investments[index].merged(with: investment)
                profile.investments[index] = merged
                targetInv = merged
            } else {
                profile.investments.append(investment)
                targetInv = investment
            }
            profile.investments = profile.investments.deduplicated()
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                await self.syncMutualFundNAVs()
                let latestInv = self.currentProfile?.investments.first(where: { $0.id == targetInv.id }) ?? targetInv
                try await SupabaseRepository.shared.saveInvestment(latestInv, userId: userID)
            }
        }
    }
    
    func updateInvestment(_ investment: AstraInvestment) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile,
           let index = profile.investments.firstIndex(where: { $0.id == investment.id }) {
            profile.investments[index] = investment
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                await self.syncMutualFundNAVs(force: true)
                let latestInv = self.currentProfile?.investments.first(where: { $0.id == investment.id }) ?? investment
                try await SupabaseRepository.shared.saveInvestment(latestInv, userId: userID)
            }
        }
    }

    func syncConnectedUpstoxInvestmentsIfNeeded() async {
        guard UpstoxViewModel.shared.isConnected, currentProfile != nil else { return }
        let snapshot = await UpstoxViewModel.shared.fetchConnectedInvestments()
        guard !snapshot.equity.isEmpty || !snapshot.mutualFunds.isEmpty || UpstoxViewModel.shared.errorMessage == nil else {
            return
        }
        syncUpstoxHoldings(
            snapshot.equity,
            mutualFunds: snapshot.mutualFunds,
            mutualFundOrders: snapshot.mutualFundOrders,
            mutualFundSIPs: snapshot.mutualFundSIPs
        )
    }

    static func makeConnectedUpstoxInvestments(
        from holdings: [UpstoxHolding],
        mutualFunds: [UpstoxMutualFundHolding],
        mutualFundOrders: [UpstoxMutualFundOrder] = [],
        mutualFundSIPs: [UpstoxMutualFundSIP] = [],
        existingByInstrumentID: [String: AstraInvestment] = [:]
    ) -> [AstraInvestment] {
        let connectedStockInvestments = holdings
            .filter { $0.quantity > 0 }
            .map { holding in
                AstraInvestment(
                    id: existingByInstrumentID[holding.id]?.id ?? UUID(),
                    investmentType: .stocks,
                    subtype: .largeCap,
                    investmentName: holding.displayName,
                    investmentAmount: holding.investedAmount.safeFinite,
                    startDate: existingByInstrumentID[holding.id]?.startDate ?? Date(),
                    associatedGoalID: existingByInstrumentID[holding.id]?.associatedGoalID,
                    mode: .lumpsum,
                    isin: holding.isin,
                    symbol: holding.tradingSymbol,
                    quantity: holding.quantity.safeFinite,
                    livePrice: holding.currentPrice.safeFinite,
                    priceChange: holding.dayChange.safeFinite,
                    priceChangePercentage: holding.dayChangePercentage.safeFinite,
                    brokerSource: "Upstox",
                    brokerInstrumentID: holding.id
                )
            }

        let connectedMutualFundInvestments = mutualFunds
            .filter { $0.quantity > 0 }
            .map { holding in
                let matchedOrders = mutualFundOrders
                    .filter { order in
                        order.isCompleted && mutualFundRecord(
                            instrumentKey: order.instrumentKey,
                            folio: order.folio,
                            matches: holding
                        )
                    }
                    .sorted { ($0.transactionDate ?? .distantPast) < ($1.transactionDate ?? .distantPast) }
                let matchedSIP = mutualFundSIPs.first { sip in
                    normalizedUpstoxKey(sip.instrumentKey) == normalizedUpstoxKey(holding.instrumentKey)
                }
                let isSIP = matchedSIP != nil || matchedOrders.contains(where: \.isSIP)
                let installments = matchedOrders.compactMap { order -> AstraInvestmentTransaction? in
                    guard let date = order.transactionDate else { return nil }
                    let nav = order.executedNAV.safeFinite
                    let amount = order.amount > 0 ? order.amount.safeFinite : (order.quantity * nav).safeFinite
                    return AstraInvestmentTransaction(
                        date: date,
                        type: order.transactionType?.uppercased() == "SELL" ? .sell : .buy,
                        amount: amount,
                        nav: nav,
                        units: order.quantity.safeFinite
                    )
                }
                let startDate = matchedSIP?.createdDate
                    ?? installments.first?.date
                    ?? existingByInstrumentID[holding.id]?.startDate
                    ?? Date()
                let recurringAmount = matchedSIP?.instalmentAmount
                    ?? matchedOrders.last(where: { $0.isSIP && $0.transactionType?.uppercased() == "BUY" })?.amount

                return AstraInvestment(
                    id: existingByInstrumentID[holding.id]?.id ?? UUID(),
                    investmentType: .mutualFund,
                    subtype: .equityFund,
                    investmentName: holding.displayName,
                    investmentAmount: (isSIP ? (recurringAmount ?? holding.investedAmount) : holding.investedAmount).safeFinite,
                    startDate: startDate,
                    associatedGoalID: existingByInstrumentID[holding.id]?.associatedGoalID,
                    mode: isSIP ? .sip : .lumpsum,
                    isin: holding.instrumentKey,
                    lastNAV: holding.lastPrice.safeFinite,
                    lastUpdated: Date(),
                    units: holding.quantity.safeFinite,
                    purchaseNAV: holding.averagePrice.safeFinite,
                    livePrice: holding.lastPrice.safeFinite,
                    priceChange: holding.pnl.safeFinite,
                    brokerSource: "Upstox",
                    brokerInstrumentID: holding.id,
                    installments: installments
                )
            }

        return connectedStockInvestments + connectedMutualFundInvestments
    }

    func syncUpstoxHoldings(
        _ holdings: [UpstoxHolding],
        mutualFunds: [UpstoxMutualFundHolding] = [],
        mutualFundOrders: [UpstoxMutualFundOrder] = [],
        mutualFundSIPs: [UpstoxMutualFundSIP] = []
    ) {
        guard var profile = currentProfile else { return }

        let manualInvestments = profile.investments.filter { $0.brokerSource != "Upstox" }
        let existingUpstoxInvestments = Dictionary(
            profile.investments
                .filter { $0.brokerSource == "Upstox" }
                .compactMap { investment in
                    investment.brokerInstrumentID.map { ($0, investment) }
                },
            uniquingKeysWith: { first, _ in first }
        )
        let connectedInvestments = Self.makeConnectedUpstoxInvestments(
            from: holdings,
            mutualFunds: mutualFunds,
            mutualFundOrders: mutualFundOrders,
            mutualFundSIPs: mutualFundSIPs,
            existingByInstrumentID: existingUpstoxInvestments
        )

        profile.investments = (manualInvestments + connectedInvestments).deduplicated()
        currentProfile = profile
        recalculateFinancials()
        syncProfile()
    }

    private static func normalizedUpstoxKey(_ value: String?) -> String {
        value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased() ?? ""
    }

    private static func mutualFundRecord(
        instrumentKey: String?,
        folio: String?,
        matches holding: UpstoxMutualFundHolding
    ) -> Bool {
        guard normalizedUpstoxKey(instrumentKey) == normalizedUpstoxKey(holding.instrumentKey) else {
            return false
        }

        let orderFolio = normalizedUpstoxKey(folio)
        let holdingFolio = normalizedUpstoxKey(holding.folio)
        return orderFolio.isEmpty || holdingFolio.isEmpty || orderFolio == holdingFolio
    }

    func removeUpstoxHoldings() {
        guard var profile = currentProfile else { return }
        profile.investments.removeAll { $0.brokerSource == "Upstox" }
        currentProfile = profile
        recalculateFinancials()
        syncProfile()
    }
    
    func deleteInvestment(at indexSet: IndexSet) {
        if var profile = currentProfile {
            let toDelete = indexSet.map { profile.investments[$0] }
            profile.investments.remove(atOffsets: indexSet)
            currentProfile = profile
            recalculateFinancials()
            Task {
                for inv in toDelete {
                    _ = try? await SupabaseRepository.shared.deleteInvestment(inv.id)
                }
            }
        }
    }
    
    func deleteInvestment(_ investment: AstraInvestment) {
        if var profile = currentProfile,
           let index = profile.investments.firstIndex(where: { $0.id == investment.id }) {
            profile.investments.remove(at: index)
            currentProfile = profile
            recalculateFinancials()
            Task {
                _ = try? await SupabaseRepository.shared.deleteInvestment(investment.id)
            }
        }
    }
    
    func updateEmergencyFundAllocation(_ allocation: AstraEmergencyFundAllocation) {
        if var profile = currentProfile {
            profile.emergencyFundAllocation = allocation
            currentProfile = profile
            Task {
                if let session = try? await supabase.auth.session {
                    _ = try? await SupabaseRepository.shared.saveEmergencyFundAllocation(allocation, userId: session.user.id)
                }
            }
        }
    }

    func updateEmergencyFund(manualAmount: Double, linkedInvestmentIDs: [UUID]) {
        ensureAuthenticatedProfile()
        guard var profile = currentProfile else { return }

        let uniqueLinkedIDs = Array(Set(linkedInvestmentIDs))
        let linkedIDSet = Set(uniqueLinkedIDs)
        let linkedValue = profile.investments
            .filter { linkedIDSet.contains($0.id) }
            .reduce(0.0) { $0 + $1.currentValue.safeFinite }

        profile.emergencyFundManualAmount = max(0, manualAmount).safeFinite
        profile.emergencyFundLinkedInvestmentIDs = uniqueLinkedIDs
        profile.basicDetails.emergencyFundAmount = (max(0, manualAmount) + linkedValue).safeFinite
        currentProfile = profile
        recalculateFinancials()

        Task {
            if let session = try? await supabase.auth.session,
               let profile = currentProfile {
                self.saveEmergencyFundComposition(
                    EmergencyFundComposition(manualAmount: max(0, manualAmount).safeFinite, linkedInvestmentIDs: uniqueLinkedIDs),
                    userID: session.user.id
                )
                try? await SupabaseRepository.shared.syncFullProfile(profile, userId: session.user.id)
            }
        }
    }
    func addLoan(_ loan: AstraLoan) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile {
            // Upsert: merge if an equivalent loan already exists, otherwise append
            let targetLoan: AstraLoan
            if let existingIndex = profile.loans.firstIndex(where: { $0.isEquivalent(to: loan) }) {
                targetLoan = profile.loans[existingIndex].merged(with: loan)
                profile.loans[existingIndex] = targetLoan
            } else {
                targetLoan = loan
                profile.loans.append(targetLoan)
            }
            profile.loans = profile.loans.deduplicated()
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                try await SupabaseRepository.shared.saveLoan(targetLoan, userId: userID)
            }
        }
    }
    
    func updateLoan(_ loan: AstraLoan) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile,
           let index = profile.loans.firstIndex(where: { $0.id == loan.id }) {
            profile.loans[index] = loan
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                try await SupabaseRepository.shared.saveLoan(loan, userId: userID)
            }
        }
    }
    
    func deleteLoan(at indexSet: IndexSet) {
        if var profile = currentProfile {
            let toDelete = indexSet.map { profile.loans[$0] }
            profile.loans.remove(atOffsets: indexSet)
            currentProfile = profile
            recalculateFinancials()
            Task {
                for loan in toDelete {
                    _ = try? await SupabaseRepository.shared.deleteLoan(loan.id)
                }
            }
        }
    }
    
    func deleteLoan(_ loan: AstraLoan) {
        if var profile = currentProfile,
           let index = profile.loans.firstIndex(where: { $0.id == loan.id }) {
            profile.loans.remove(at: index)
            currentProfile = profile
            recalculateFinancials()
            Task {
                _ = try? await SupabaseRepository.shared.deleteLoan(loan.id)
            }
        }
    }
    
    
    func addInsurance(_ insurance: AstraInsurance) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile {
            // Upsert: merge if an equivalent policy already exists, otherwise append
            let targetInsurance: AstraInsurance
            if let existingIndex = profile.insurances.firstIndex(where: { $0.isEquivalent(to: insurance) }) {
                targetInsurance = profile.insurances[existingIndex].merged(with: insurance)
                profile.insurances[existingIndex] = targetInsurance
            } else {
                targetInsurance = insurance
                profile.insurances.append(targetInsurance)
            }
            profile.insurances = profile.insurances.deduplicated()
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                try await SupabaseRepository.shared.saveInsurance(targetInsurance, userId: userID)
            }
        }
    }
    
    func updateInsurance(_ insurance: AstraInsurance) {
        ensureAuthenticatedProfile()
        if var profile = currentProfile,
           let index = profile.insurances.firstIndex(where: { $0.id == insurance.id }) {
            profile.insurances[index] = insurance
            currentProfile = profile
            recalculateFinancials()
            persistMutationToSupabase { userID, _ in
                try await SupabaseRepository.shared.saveInsurance(insurance, userId: userID)
            }
        }
    }
    
    func deleteInsurance(at indexSet: IndexSet) {
        if var profile = currentProfile {
            let toDelete = indexSet.map { profile.insurances[$0] }
            profile.insurances.remove(atOffsets: indexSet)
            currentProfile = profile
            recalculateFinancials()
            Task {
                for ins in toDelete {
                    _ = try? await SupabaseRepository.shared.deleteInsurance(ins.id)
                }
            }
        }
    }
    func investments(for goalID: UUID) -> [AstraInvestment] {
        currentProfile?.investments.filter { $0.associatedGoalID == goalID } ?? []
    }
    
    func totalCollected(for goalID: UUID) -> Double {
        guard let goal = currentProfile?.goals.first(where: { $0.id == goalID }) else { return 0 }
        let linked = investments(for: goalID)
        let linkedTotal = linked.reduce(0.0) { $0 + $1.currentValue }
        return linkedTotal + goal.manualSavingsContribution
    }
    
    func syncMutualFundNAVs(force: Bool = false) async {
        guard !isSyncing else { return }
        isSyncing = true
        
        defer { isSyncing = false }
        
        await mfService.fetchMFData(force: force)
        
        guard var profile = currentProfile else { return }
        var updated = false
        
        // Update Stock Prices
        let marketTypes: Set<AstraInvestmentType> = [.stocks, .goldETF, .cryptocurrency]
        let stockSymbols = profile.investments.compactMap { marketTypes.contains($0.investmentType) ? $0.symbol : nil }
        if !stockSymbols.isEmpty {
            let stockPrices = await StockService.shared.fetchLivePrices(symbols: stockSymbols)
            for i in 0..<profile.investments.count {
                if marketTypes.contains(profile.investments[i].investmentType),
                   let symbol = profile.investments[i].symbol,
                   let price = stockPrices[symbol] {
                    profile.investments[i].livePrice = price
                    profile.investments[i].lastNAV = price
                    profile.investments[i].lastUpdated = Date()
                    updated = true
                }
            }
        }
        
        for i in 0..<profile.investments.count {
            let inv = profile.investments[i]
            
            // 1. Update Market Price/NAV
            if inv.investmentType == .mutualFund {
                // Older tracker entries used the invested amount as a fake
                // NAV when no quote was available. Clear that sentinel so a
                // failed quote cannot keep valuing units at the SIP amount.
                if inv.mode == .sip,
                   inv.investmentAmount > 0,
                   inv.lastNAV == inv.investmentAmount,
                   inv.livePrice == inv.investmentAmount {
                    profile.investments[i].lastNAV = nil
                    profile.investments[i].livePrice = nil
                    updated = true
                }

                if inv.schemeCode == nil {
                    if let code = mfService.findSchemeCode(for: inv.investmentName) {
                        profile.investments[i].schemeCode = code
                    }
                }
                
                guard let code = profile.investments[i].schemeCode else { continue }
                
                if let liveScheme = mfService.getScheme(by: code) {
                    profile.investments[i].lastNAV = liveScheme.nav
                    profile.investments[i].lastUpdated = Date()
                    updated = true
                }
                
                let expectedCount: Int = {
                    let cal = Calendar.current
                    var count = 0
                    var d = inv.startDate
                    let today = Date()
                    while d <= today {
                        count += 1
                        guard let next = cal.date(byAdding: .month, value: 1, to: d) else { break }
                        d = next
                    }
                    return count
                }()
                let actualCount = profile.investments[i].installments.count
                let needsRecalc = profile.investments[i].installments.isEmpty || (inv.mode == .sip && actualCount < expectedCount)

                if needsRecalc {
                    if inv.mode == .sip {
                        let (sipUnits, _, simulatedInstallments) = await mfService.calculateHistoricalSIPUnits(
                            schemeCode: code,
                            monthlyAmount: inv.investmentAmount,
                            startDate: inv.startDate
                        )
                        profile.investments[i].installments = simulatedInstallments
                        profile.investments[i].units = sipUnits
                        // Recalculate weighted-average purchase NAV
                        let totalPaid = simulatedInstallments.reduce(0.0) { $0 + $1.amount }
                        let totalUnits2 = simulatedInstallments.reduce(0.0) { $0 + $1.units }
                        if totalUnits2 > 0 {
                            profile.investments[i].purchaseNAV = totalPaid / totalUnits2
                        }
                        updated = true
                    } else {
                        // Lumpsum
                        if let histNAV = await mfService.fetchHistoricalNAV(schemeCode: code, date: inv.startDate) {
                            let units = inv.investmentAmount / histNAV
                            profile.investments[i].installments = [
                                AstraInvestmentTransaction(date: inv.startDate, type: .buy, amount: inv.investmentAmount, nav: histNAV, units: units)
                            ]
                            profile.investments[i].units = units
                            profile.investments[i].purchaseNAV = histNAV
                            updated = true
                        }
                    }
                }
            } else if marketTypes.contains(inv.investmentType) {
                guard let symbol = inv.symbol else { continue }

                let expectedCount: Int = {
                    guard inv.mode == .sip else { return 1 }
                    let cal = Calendar.current
                    var count = 0
                    var d = inv.startDate
                    let today = Date()
                    while d <= today {
                        count += 1
                        guard let next = cal.date(byAdding: .month, value: 1, to: d) else { break }
                        d = next
                    }
                    return max(count, 1)
                }()
                let needsRecalc = profile.investments[i].installments.isEmpty || (inv.mode == .sip && profile.investments[i].installments.count < expectedCount)

                // Populate Missing Installments for Stocks, Gold ETFs, and Crypto
                if needsRecalc {
                    if inv.mode == .sip {
                        let (sipUnits, _, simulatedInstallments) = await StockService.shared.calculateHistoricalSIPUnits(
                            symbol: symbol,
                            monthlyAmount: inv.investmentAmount,
                            startDate: inv.startDate
                        )
                        profile.investments[i].installments = simulatedInstallments
                        profile.investments[i].quantity = sipUnits

                        let totalPaid = simulatedInstallments.reduce(0.0) { $0 + $1.amount }
                        let totalUnits = simulatedInstallments.reduce(0.0) { $0 + $1.units }
                        if totalUnits > 0 {
                            profile.investments[i].purchaseNAV = totalPaid / totalUnits
                        }
                        updated = true
                    } else {
                        // Lumpsum
                        let (units, _, simulatedInstallments) = await StockService.shared.calculateLumpsumUnits(
                            symbol: symbol,
                            amount: inv.investmentAmount,
                            startDate: inv.startDate
                        )
                        profile.investments[i].installments = simulatedInstallments
                        profile.investments[i].quantity = units

                        if let tx = simulatedInstallments.first {
                            profile.investments[i].purchaseNAV = tx.nav
                        }
                        updated = true
                    }
                }
            }
        }
    
            if updated {
                await MainActor.run {
                    self.currentProfile = profile
                    self.recalculateFinancials()
                }
            }
        }
    
}
