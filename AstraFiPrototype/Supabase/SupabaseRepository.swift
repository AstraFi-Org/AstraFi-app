import Supabase
import Foundation
import UIKit

@Observable @MainActor
final class SupabaseRepository {
    static let shared = SupabaseRepository()
    private let fmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()
    private let fractionalFmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // For Supabase `date` columns (returned as "yyyy-MM-dd", not a full ISO8601 timestamp)
    private let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    // Parses either a plain date ("yyyy-MM-dd") or a full ISO8601 timestamp (with or without fractional seconds)
    private func parseDate(_ str: String) -> Date? {
        return dateFmt.date(from: str) ?? fractionalFmt.date(from: str) ?? fmt.date(from: str)
    }

    // Formats a Date for a Supabase `date` column
    private func formatDate(_ date: Date) -> String {
        return dateFmt.string(from: date)
    }

    /// Decodes an optional JSON/JSONB column (or stringified JSON) without failing the parent row if its shape drifts.
    private struct LenientOptional<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                value = nil
            } else if let direct = try? container.decode(T.self) {
                value = direct
            } else if let jsonString = try? container.decode(String.self),
                      let data = jsonString.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode(T.self, from: data) {
                value = decoded
            } else {
                value = nil
            }
        }
    }

    private struct LenientInt: Decodable {
        let value: Int?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                value = nil
            } else if let intVal = try? container.decode(Int.self) {
                value = intVal
            } else if let doubleVal = try? container.decode(Double.self), doubleVal.isFinite {
                value = Int(doubleVal)
            } else if let strVal = try? container.decode(String.self) {
                let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
                value = Int(trimmed) ?? Double(trimmed).flatMap { $0.isFinite ? Int($0) : nil }
            } else {
                value = nil
            }
        }
    }

    private struct LenientDouble: Decodable {
        let value: Double?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                value = nil
            } else if let doubleVal = try? container.decode(Double.self) {
                value = doubleVal.isFinite ? doubleVal : nil
            } else if let intVal = try? container.decode(Int.self) {
                value = Double(intVal)
            } else if let strVal = try? container.decode(String.self) {
                let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
                if let parsed = Double(trimmed), parsed.isFinite {
                    value = parsed
                } else {
                    value = nil
                }
            } else {
                value = nil
            }
        }
    }

    private struct LenientBool: Decodable {
        let value: Bool?
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                value = nil
            } else if let boolVal = try? container.decode(Bool.self) {
                value = boolVal
            } else if let intVal = try? container.decode(Int.self) {
                value = intVal != 0
            } else if let strVal = try? container.decode(String.self) {
                switch strVal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true", "1", "yes": value = true
                case "false", "0", "no": value = false
                default: value = nil
                }
            } else {
                value = nil
            }
        }
    }

    private func userIdCandidates(for userId: UUID) -> [String] {
        let lower = userId.uuidString.lowercased()
        let upper = userId.uuidString.uppercased()
        return lower == upper ? [lower] : [lower, upper]
    }

    private func upsertUserScopedRow<Row: Encodable>(_ row: Row, table: String, userId: UUID) async throws {
        do {
            try await supabase.from(table).upsert(row, onConflict: "user_id").execute()
        } catch {
            let candidates = userIdCandidates(for: userId)
            do {
                let check = try await supabase
                    .from(table)
                    .select("user_id")
                    .in("user_id", values: candidates)
                    .limit(1)
                    .execute()
                let rows = (try? JSONSerialization.jsonObject(with: check.data) as? [[String: Any]]) ?? []
                if rows.isEmpty {
                    try await supabase.from(table).insert(row).execute()
                } else {
                    try await supabase.from(table).update(row).in("user_id", values: candidates).execute()
                }
            } catch {
                throw error
            }
        }
    }

    // MARK: - Codable Row Types for Upsert

    private struct UserProfileRow: Encodable {
        let user_id: String
        let signUpName: String
        let name: String
        let age: Int
        let gender: String
        let maritalStatus: String
        let adultDependents: Int
        let childDependents: Int
        let phoneNumber: String?
        let incomeType: String
        let monthlyIncome: Double
        let monthlyIncomeAfterTax: Double
        let monthlyExpenses: Double
        let emergencyFundAmount: Double
        let activeInvestment: Bool
        let riskTolerance: String
        let investmentHorizon: String
        let isSetuConnected: Bool
        let planningJourney: FinancialPlanningJourney?

        enum CodingKeys: String, CodingKey {
            case user_id
            case signUpName = "signUpName"
            case name, age, gender
            case maritalStatus = "maritalStatus"
            case adultDependents = "adultDependents"
            case childDependents = "childDependents"
            case phoneNumber = "phoneNumber"
            case incomeType = "incomeType"
            case monthlyIncome = "monthlyIncome"
            case monthlyIncomeAfterTax = "monthlyIncomeAfterTax"
            case monthlyExpenses = "monthlyExpenses"
            case emergencyFundAmount = "emergencyFundAmount"
            case activeInvestment = "activeInvestment"
            case riskTolerance = "riskTolerance"
            case investmentHorizon = "investmentHorizon"
            case isSetuConnected = "isSetuConnected"
            case planningJourney = "planningJourney"
        }
    }

    private struct UserProfileCoreRow: Encodable {
        let user_id: String
        let signUpName: String
        let name: String
        let age: Int
        let gender: String
        let maritalStatus: String
        let adultDependents: Int
        let childDependents: Int
        let phoneNumber: String?
        let incomeType: String
        let monthlyIncome: Double
        let monthlyIncomeAfterTax: Double
        let monthlyExpenses: Double
        let emergencyFundAmount: Double
        let activeInvestment: Bool
        let riskTolerance: String
        let investmentHorizon: String
        let isSetuConnected: Bool

        enum CodingKeys: String, CodingKey {
            case user_id
            case signUpName = "signUpName"
            case name, age, gender
            case maritalStatus = "maritalStatus"
            case adultDependents = "adultDependents"
            case childDependents = "childDependents"
            case phoneNumber = "phoneNumber"
            case incomeType = "incomeType"
            case monthlyIncome = "monthlyIncome"
            case monthlyIncomeAfterTax = "monthlyIncomeAfterTax"
            case monthlyExpenses = "monthlyExpenses"
            case emergencyFundAmount = "emergencyFundAmount"
            case activeInvestment = "activeInvestment"
            case riskTolerance = "riskTolerance"
            case investmentHorizon = "investmentHorizon"
            case isSetuConnected = "isSetuConnected"
        }
    }

    private struct AssetsRow: Encodable {
        let user_id: String
        let savingsAccountAmount: Double
        let currentAccountAmount: Double
        let stocksHoldingAmount: Double
        let mutualFundHoldingAmount: Double
        let otherInvestmentAmount: Double
        let propertyAmount: Double
        let vehiclesAmount: Double
        let depositsAmount: Double
        let jewelleryAmount: Double
        let luxuryBelongingsAmount: Double
        let otherAssetsAmount: Double

        enum CodingKeys: String, CodingKey {
            case user_id
            case savingsAccountAmount = "savingsAccountAmount"
            case currentAccountAmount = "currentAccountAmount"
            case stocksHoldingAmount = "stocksHoldingAmount"
            case mutualFundHoldingAmount = "mutualFundHoldingAmount"
            case otherInvestmentAmount = "otherInvestmentAmount"
            case propertyAmount = "propertyAmount"
            case vehiclesAmount = "vehiclesAmount"
            case depositsAmount = "depositsAmount"
            case jewelleryAmount = "jewelleryAmount"
            case luxuryBelongingsAmount = "luxuryBelongingsAmount"
            case otherAssetsAmount = "otherAssetsAmount"
        }
    }

    private struct LiabilitiesRow: Encodable {
        let user_id: String
        let homeLoanAmount: Double
        let vehicleLoanAmount: Double
        let creditCardBills: Double
        let educationLoanAmount: Double
        let otherLoanAmount: Double
        let otherDebtAmount: Double

        enum CodingKeys: String, CodingKey {
            case user_id
            case homeLoanAmount = "homeLoanAmount"
            case vehicleLoanAmount = "vehicleLoanAmount"
            case creditCardBills = "creditCardBills"
            case educationLoanAmount = "educationLoanAmount"
            case otherLoanAmount = "otherLoanAmount"
            case otherDebtAmount = "otherDebtAmount"
        }
    }

    private struct GoalRow: Encodable {
        let id: String
        let user_id: String
        let goalName: String
        let targetAmount: Double
        let currentAmount: Double
        let manualSavingsContribution: Double
        let startDate: String
        let targetDate: String
        let planningData: GoalPlanningMetadata?

        enum CodingKeys: String, CodingKey {
            case id, user_id
            case goalName = "goalName"
            case targetAmount = "targetAmount"
            case currentAmount = "currentAmount"
            case manualSavingsContribution = "manualSavingsContribution"
            case startDate = "startDate"
            case targetDate = "targetDate"
            case planningData = "planningData"
        }
    }

    private struct GoalCoreRow: Encodable {
        let id: String
        let user_id: String
        let goalName: String
        let targetAmount: Double
        let currentAmount: Double
        let manualSavingsContribution: Double
        let startDate: String
        let targetDate: String

        enum CodingKeys: String, CodingKey {
            case id, user_id
            case goalName = "goalName"
            case targetAmount = "targetAmount"
            case currentAmount = "currentAmount"
            case manualSavingsContribution = "manualSavingsContribution"
            case startDate = "startDate"
            case targetDate = "targetDate"
        }
    }

    private struct InvestmentRow: Encodable {
        let id: String
        let user_id: String
        let associatedGoalID: String?
        let investmentType: String
        let subtype: String?
        let investmentName: String
        let investmentAmount: Double
        let mode: String
        let startDate: String
        let schemeCode: String?
        let isin: String?
        let lastNAV: Double?
        let units: Double?
        let purchaseNAV: Double?
        let symbol: String?
        let quantity: Double?
        let priceChange: Double?
        let priceChangePercentage: Double?
        let createdAt: String
        let brokerSource: String?
        let brokerInstrumentID: String?

        enum CodingKeys: String, CodingKey {
            case id, user_id, subtype, symbol, quantity, isin, units
            case associatedGoalID = "associatedGoalID"
            case investmentType = "investmentType"
            case investmentName = "investmentName"
            case investmentAmount = "investmentAmount"
            case mode, startDate = "startDate"
            case schemeCode = "schemeCode"
            case lastNAV = "lastNAV"
            case purchaseNAV = "purchaseNAV"
            case priceChange = "priceChange"
            case priceChangePercentage = "priceChangePercentage"
            case createdAt = "createdAt"
            case brokerSource = "brokerSource"
            case brokerInstrumentID = "brokerInstrumentID"
        }
    }

    private struct InvestmentTransactionRow: Encodable {
        let id: String
        let investment_id: String
        let user_id: String
        let date: String
        let type: String
        let amount: Double
        let nav: Double
        let units: Double
    }

    private struct LoanRow: Encodable {
        let id: String
        let user_id: String
        let loanName: String
        let loanType: String
        let lender: String
        let loanAmount: Double
        let interestRate: Double
        let interestType: String
        let compoundingFrequency: String
        let emiAmount: Double?
        let emiFrequency: String
        let loanStartDate: String
        let firstEMIDate: String?
        let loanTenureMonths: Int
        let installmentsPaid: Int
        let prepaymentPenaltyPercentage: Double
        let isFloatingRate: Bool
        let processingFee: Double
        let insurancePremium: Double
        let latePaymentPenalty: Double
        let otherCharges: Double
        let moratoriumMonths: Int
        let interestAccrualDuringMoratorium: Bool
        let trackTaxBenefits: Bool
        let interestRateHistory: String

        enum CodingKeys: String, CodingKey {
            case id, user_id, lender
            case loanName = "loanName"
            case loanType = "loanType"
            case loanAmount = "loanAmount"
            case interestRate = "interestRate"
            case interestType = "interestType"
            case compoundingFrequency = "compoundingFrequency"
            case emiAmount = "emiAmount"
            case emiFrequency = "emiFrequency"
            case loanStartDate = "loanStartDate"
            case firstEMIDate = "firstEMIDate"
            case loanTenureMonths = "loanTenureMonths"
            case installmentsPaid = "installmentsPaid"
            case prepaymentPenaltyPercentage = "prepaymentPenaltyPercentage"
            case isFloatingRate = "isFloatingRate"
            case processingFee = "processingFee"
            case insurancePremium = "insurancePremium"
            case latePaymentPenalty = "latePaymentPenalty"
            case otherCharges = "otherCharges"
            case moratoriumMonths = "moratoriumMonths"
            case interestAccrualDuringMoratorium = "interestAccrualDuringMoratorium"
            case trackTaxBenefits = "trackTaxBenefits"
            case interestRateHistory = "interestRateHistory"
        }
    }

    private struct LoanPaymentRow: Encodable {
        let id: String
        let loan_id: String
        let user_id: String
        let emiNumber: Int
        let date: String
        let amountPaid: Double
        let interestComponent: Double
        let principalComponent: Double
        let remainingBalance: Double
        let status: String
        let penalty: Double

        enum CodingKeys: String, CodingKey {
            case id, loan_id, user_id, date, status, penalty
            case emiNumber = "emiNumber"
            case amountPaid = "amountPaid"
            case interestComponent = "interestComponent"
            case principalComponent = "principalComponent"
            case remainingBalance = "remainingBalance"
        }
    }

    private struct LoanPrepaymentRow: Encodable {
        let id: String
        let loan_id: String
        let user_id: String
        let amount: Double
        let date: String
    }

    private struct InsuranceRow: Encodable {
        let id: String
        let user_id: String
        let insuranceType: String
        let provider: String
        let policyNumber: String
        let sumAssured: Double
        let annualPremium: Double
        let basePremium: Double
        let taxesGST: Double
        let addOnCost: Double
        let premiumFrequency: String
        let startDate: String
        let expiryDate: String?
        let surrenderValue: Double?
        let lockInPeriodMonths: Int?
        let maturityDate: String?
        let expectedMaturityAmount: Double?
        let lifeDetails: String?
        let healthDetails: String?
        let motorDetails: String?
        let riders: String

        enum CodingKeys: String, CodingKey {
            case id, user_id, provider, riders
            case insuranceType = "insuranceType"
            case policyNumber = "policyNumber"
            case sumAssured = "sumAssured"
            case annualPremium = "annualPremium"
            case basePremium = "basePremium"
            case taxesGST = "taxesGST"
            case addOnCost = "addOnCost"
            case premiumFrequency = "premiumFrequency"
            case startDate = "startDate"
            case expiryDate = "expiryDate"
            case surrenderValue = "surrenderValue"
            case lockInPeriodMonths = "lockInPeriodMonths"
            case maturityDate = "maturityDate"
            case expectedMaturityAmount = "expectedMaturityAmount"
            case lifeDetails = "lifeDetails"
            case healthDetails = "healthDetails"
            case motorDetails = "motorDetails"
        }
    }

    private struct InsuranceClaimRow: Encodable {
        let id: String
        let insurance_id: String
        let user_id: String
        let date: String
        let amount: Double
        let status: String
        let description: String?
    }

    private struct InsurancePaymentRow: Encodable {
        let id: String
        let insurance_id: String
        let user_id: String
        let date: String
        let amount: Double
        let status: String
    }

    private struct CashflowSnapshotRow: Encodable {
        let user_id: String
        let monthKey: String
        let rent: Double
        let groceries: Double
        let utilities: Double
        let dining: Double
        let transport: Double
        let shopping: Double
        let entertainment: Double
        let misc: Double
        let incomeSources: [CashflowEntry.DetailedItem]
        let expenseSources: [CashflowEntry.DetailedItem]

        enum CodingKeys: String, CodingKey {
            case user_id, rent, groceries, utilities, dining, transport, shopping, entertainment, misc
            case monthKey = "monthKey"
            case incomeSources = "incomeSources"
            case expenseSources = "expenseSources"
        }
    }

    private struct HealthAssessmentRow: Encodable {
        let id: String
        let user_id: String
        let date: String
        let score: Int
        let status: String
        let keyInsights: String
        let insights: String?

        enum CodingKeys: String, CodingKey {
            case id, user_id, date, score, status, insights
            case keyInsights = "keyInsights"
        }
    }

    private struct EmergencyFundRow: Encodable {
        let user_id: String
        let treasuryBills: Double
        let commercialPapers: Double
        let savingsAccount: Double
        let sweepInFD: Double
        let isAllocatedByUser: Bool

        enum CodingKeys: String, CodingKey {
            case user_id
            case treasuryBills = "treasuryBills"
            case commercialPapers = "commercialPapers"
            case savingsAccount = "savingsAccount"
            case sweepInFD = "sweepInFD"
            case isAllocatedByUser = "isAllocatedByUser"
        }
    }

    private struct SavedPlanRow: Encodable {
        let id: String
        let user_id: String
        let name: String
        let dateSaved: String
        let targetGoal: String
        let input: String
        let isFollowed: Bool

        enum CodingKeys: String, CodingKey {
            case id, user_id, name, input
            case dateSaved = "dateSaved"
            case targetGoal = "targetGoal"
            case isFollowed = "isFollowed"
        }
    }

    // MARK: - Users Table Guarantee

    func ensureUserRecord(userId: UUID, email: String?) async {
        let uid = userId.uuidString.lowercased()
        let cleanEmail = (email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await supabase.from("users").upsert([
                "id": uid,
                "email": cleanEmail
            ], onConflict: "id").execute()
        } catch {
            print("⚠️ [SUPABASE] users upsert (with email) failed: \(error) — retrying with id only")
            do {
                try await supabase.from("users").upsert([
                    "id": uid
                ], onConflict: "id").execute()
            } catch {
                print("⚠️ [SUPABASE] users upsert (id only) failed: \(error)")
            }
        }
    }

    // MARK: - User Profile

    func saveUserProfile(_ profile: AstraUserProfile, userId: UUID) async throws {
        await ensureUserRecord(userId: userId, email: profile.signUp.email)

        let uid = userId.uuidString.lowercased()
        var persistedJourney = profile.planningJourney
        if let freshness = profile.financialDataFreshness {
            var journey = persistedJourney ?? FinancialPlanningJourney()
            journey.profileDataFreshness = freshness
            persistedJourney = journey
        }

        do {
            try await upsertUserScopedRow(UserProfileRow(
                user_id: uid,
                signUpName: profile.signUp.signUpName,
                name: profile.basicDetails.name,
                age: profile.basicDetails.age,
                gender: profile.basicDetails.gender.rawValue,
                maritalStatus: profile.basicDetails.maritalStatus.rawValue,
                adultDependents: profile.basicDetails.adultDependents,
                childDependents: profile.basicDetails.childDependents,
                phoneNumber: profile.basicDetails.phoneNumber,
                incomeType: profile.basicDetails.incomeType.rawValue,
                monthlyIncome: profile.basicDetails.monthlyIncome.safeFinite,
                monthlyIncomeAfterTax: profile.basicDetails.monthlyIncomeAfterTax.safeFinite,
                monthlyExpenses: profile.basicDetails.monthlyExpenses.safeFinite,
                emergencyFundAmount: profile.basicDetails.emergencyFundAmount.safeFinite,
                activeInvestment: profile.basicDetails.activeInvestment,
                riskTolerance: profile.basicDetails.riskTolerance.rawValue,
                investmentHorizon: profile.basicDetails.investmentHorizon.rawValue,
                isSetuConnected: profile.isSetuConnected,
                planningJourney: persistedJourney
            ), table: "user_profiles", userId: userId)
        } catch {
            print("⚠️ [SUPABASE] user_profiles upsert with planningJourney failed: \(error) — retrying core fields")
            try await upsertUserScopedRow(UserProfileCoreRow(
                user_id: uid,
                signUpName: profile.signUp.signUpName,
                name: profile.basicDetails.name,
                age: profile.basicDetails.age,
                gender: profile.basicDetails.gender.rawValue,
                maritalStatus: profile.basicDetails.maritalStatus.rawValue,
                adultDependents: profile.basicDetails.adultDependents,
                childDependents: profile.basicDetails.childDependents,
                phoneNumber: profile.basicDetails.phoneNumber,
                incomeType: profile.basicDetails.incomeType.rawValue,
                monthlyIncome: profile.basicDetails.monthlyIncome.safeFinite,
                monthlyIncomeAfterTax: profile.basicDetails.monthlyIncomeAfterTax.safeFinite,
                monthlyExpenses: profile.basicDetails.monthlyExpenses.safeFinite,
                emergencyFundAmount: profile.basicDetails.emergencyFundAmount.safeFinite,
                activeInvestment: profile.basicDetails.activeInvestment,
                riskTolerance: profile.basicDetails.riskTolerance.rawValue,
                investmentHorizon: profile.basicDetails.investmentHorizon.rawValue,
                isSetuConnected: profile.isSetuConnected
            ), table: "user_profiles", userId: userId)
        }

        try await upsertUserScopedRow(AssetsRow(
            user_id: uid,
            savingsAccountAmount: profile.assets.savingsAccountAmount.safeFinite,
            currentAccountAmount: profile.assets.currentAccountAmount.safeFinite,
            stocksHoldingAmount: profile.assets.stocksHoldingAmount.safeFinite,
            mutualFundHoldingAmount: profile.assets.mutualFundHoldingAmount.safeFinite,
            otherInvestmentAmount: profile.assets.otherInvestmentAmount.safeFinite,
            propertyAmount: profile.assets.propertyAmount.safeFinite,
            vehiclesAmount: profile.assets.vehiclesAmount.safeFinite,
            depositsAmount: profile.assets.depositsAmount.safeFinite,
            jewelleryAmount: profile.assets.jewelleryAmount.safeFinite,
            luxuryBelongingsAmount: profile.assets.luxuryBelongingsAmount.safeFinite,
            otherAssetsAmount: profile.assets.otherAssetsAmount.safeFinite
        ), table: "assets", userId: userId)

        try await upsertUserScopedRow(LiabilitiesRow(
            user_id: uid,
            homeLoanAmount: profile.liabilities.homeLoanAmount.safeFinite,
            vehicleLoanAmount: profile.liabilities.vehicleLoanAmount.safeFinite,
            creditCardBills: profile.liabilities.creditCardBills.safeFinite,
            educationLoanAmount: profile.liabilities.educationLoanAmount.safeFinite,
            otherLoanAmount: profile.liabilities.otherLoanAmount.safeFinite,
            otherDebtAmount: profile.liabilities.otherDebtAmount.safeFinite
        ), table: "liabilities", userId: userId)
    }

    // MARK: - Goals

    func saveGoal(_ goal: AstraGoal, userId: UUID) async throws {
        let uid = userId.uuidString.lowercased()
        do {
            try await supabase.from("goals").upsert(GoalRow(
                id: goal.id.uuidString,
                user_id: uid,
                goalName: goal.goalName,
                targetAmount: goal.targetAmount.safeFinite,
                currentAmount: goal.currentAmount.safeFinite,
                manualSavingsContribution: goal.manualSavingsContribution.safeFinite,
                startDate: formatDate(goal.startDate),
                targetDate: formatDate(goal.targetDate),
                planningData: goal.planning
            )).execute()
        } catch {
            print("⚠️ [SUPABASE] goal upsert with planningData failed: \(error) — retrying core goal fields")
            try await supabase.from("goals").upsert(GoalCoreRow(
                id: goal.id.uuidString,
                user_id: uid,
                goalName: goal.goalName,
                targetAmount: goal.targetAmount.safeFinite,
                currentAmount: goal.currentAmount.safeFinite,
                manualSavingsContribution: goal.manualSavingsContribution.safeFinite,
                startDate: formatDate(goal.startDate),
                targetDate: formatDate(goal.targetDate)
            )).execute()
        }
    }

    func fetchGoals(userId: UUID) async throws -> [AstraGoal] {
        struct FetchRow: Decodable {
            let id: UUID
            let goalName: String
            let targetAmount: Double
            let currentAmount: Double
            let manualSavingsContribution: Double
            let startDate: String
            let targetDate: String
            let planningData: LenientOptional<GoalPlanningMetadata>?
        }
        let rows: [FetchRow] = try await supabase
            .from("goals").select()
            .in("user_id", values: userIdCandidates(for: userId))
            .execute().value

        return rows.map { row in
            AstraGoal(
                id: row.id,
                goalName: row.goalName,
                targetAmount: row.targetAmount,
                currentAmount: row.currentAmount,
                manualSavingsContribution: row.manualSavingsContribution,
                startDate: parseDate(row.startDate) ?? Date(),
                targetDate: parseDate(row.targetDate) ?? Date(),
                planning: row.planningData?.value
            )
        }
    }

    func deleteGoal(_ goalId: UUID) async throws {
        try await supabase.from("goals")
            .delete().eq("id", value: goalId.uuidString).execute()
    }

    // MARK: - Investments

    func saveInvestment(_ inv: AstraInvestment, userId: UUID) async throws {
        let uid = userId.uuidString.lowercased()
        try await supabase.from("investments").upsert(InvestmentRow(
            id: inv.id.uuidString,
            user_id: uid,
            associatedGoalID: inv.associatedGoalID?.uuidString,
            investmentType: inv.investmentType.rawValue,
            subtype: inv.subtype?.rawValue,
            investmentName: inv.investmentName,
            investmentAmount: inv.investmentAmount,
            mode: inv.mode.rawValue,
            startDate: formatDate(inv.startDate),
            schemeCode: inv.schemeCode,
            isin: inv.isin,
            lastNAV: inv.lastNAV,
            units: inv.units,
            purchaseNAV: inv.purchaseNAV,
            symbol: inv.symbol,
            quantity: inv.quantity,
            priceChange: inv.priceChange,
            priceChangePercentage: inv.priceChangePercentage,
            createdAt: fmt.string(from: inv.createdAt),
            brokerSource: inv.brokerSource,
            brokerInstrumentID: inv.brokerInstrumentID
        )).execute()

        for tx in inv.installments {
            try await supabase.from("investment_transactions").upsert(InvestmentTransactionRow(
                id: tx.id.uuidString,
                investment_id: inv.id.uuidString,
                user_id: uid,
                date: formatDate(tx.date),
                type: tx.type.rawValue,
                amount: tx.amount,
                nav: tx.nav,
                units: tx.units
            )).execute()
        }
    }

    func fetchInvestments(userId: UUID) async throws -> [AstraInvestment] {
        struct InvRow: Decodable {
            let id: UUID
            let associatedGoalID: UUID?
            let investmentType: String?
            let subtype: String?
            let investmentName: String?
            let investmentAmount: LenientDouble?
            let mode: String?
            let startDate: String?
            let schemeCode: String?
            let isin: String?
            let lastNAV: LenientDouble?
            let units: LenientDouble?
            let purchaseNAV: LenientDouble?
            let symbol: String?
            let quantity: LenientDouble?
            let priceChange: LenientDouble?
            let priceChangePercentage: LenientDouble?
            let createdAt: String?
            let brokerSource: String?
            let brokerInstrumentID: String?
        }
        struct TxRow: Decodable {
            let id: UUID
            let investment_id: UUID
            let date: String
            let type: String
            let amount: Double
            let nav: Double
            let units: Double
        }

        let uidValues = userIdCandidates(for: userId)
        let invRows: [InvRow] = try await supabase
            .from("investments").select()
            .in("user_id", values: uidValues)
            .execute().value

        let txRows: [TxRow] = (try? await supabase
            .from("investment_transactions").select()
            .in("user_id", values: uidValues)
            .execute().value) ?? []

        return invRows.map { row in
            let txs = txRows.filter { $0.investment_id == row.id }.map { tx in
                AstraInvestmentTransaction(
                    id: tx.id,
                    date: parseDate(tx.date) ?? Date(),
                    type: tx.type.lowercased() == "sell" ? .sell : .buy,
                    amount: tx.amount,
                    nav: tx.nav,
                    units: tx.units
                )
            }
            var inv = AstraInvestment(
                id: row.id,
                investmentType: AstraInvestmentType(rawValue: row.investmentType ?? "Other") ?? .other,
                subtype: row.subtype.flatMap { AstraInvestmentSubtype(rawValue: $0) },
                investmentName: row.investmentName ?? "",
                investmentAmount: row.investmentAmount?.value ?? 0,
                startDate: row.startDate.flatMap { parseDate($0) } ?? Date(),
                associatedGoalID: row.associatedGoalID,
                mode: AstraInvestmentMode(rawValue: row.mode ?? "Lump Sum") ?? .lumpsum,
                schemeCode: row.schemeCode,
                isin: row.isin,
                units: row.units?.value,
                purchaseNAV: row.purchaseNAV?.value,
                symbol: row.symbol,
                quantity: row.quantity?.value,
                priceChange: row.priceChange?.value,
                priceChangePercentage: row.priceChangePercentage?.value,
                createdAt: row.createdAt.flatMap { parseDate($0) } ?? Date()
            )
            inv.lastNAV = row.lastNAV?.value
            inv.installments = txs
            inv.brokerSource = row.brokerSource
            inv.brokerInstrumentID = row.brokerInstrumentID
            return inv
        }
    }

    func deleteInvestment(_ investmentId: UUID) async throws {
        try await supabase.from("investments")
            .delete().eq("id", value: investmentId.uuidString).execute()
    }

    // MARK: - Loans

    func saveLoan(_ loan: AstraLoan, userId: UUID) async throws {
        let uid = userId.uuidString.lowercased()
        let rateHistoryJSON = (try? String(data: encoder.encode(loan.interestRateHistory), encoding: .utf8)) ?? "[]"

        try await supabase.from("loans").upsert(LoanRow(
            id: loan.id.uuidString,
            user_id: uid,
            loanName: loan.loanName,
            loanType: loan.loanType.rawValue,
            lender: loan.lender.rawValue,
            loanAmount: loan.loanAmount,
            interestRate: loan.interestRate,
            interestType: loan.interestType.rawValue,
            compoundingFrequency: loan.compoundingFrequency.rawValue,
            emiAmount: loan.emiAmount,
            emiFrequency: loan.emiFrequency.rawValue,
loanStartDate: formatDate(loan.loanStartDate),
firstEMIDate: loan.firstEMIDate.map { formatDate($0) },
            loanTenureMonths: loan.loanTenureMonths,
            installmentsPaid: loan.installmentsPaid,
            prepaymentPenaltyPercentage: loan.prepaymentPenaltyPercentage,
            isFloatingRate: loan.isFloatingRate,
            processingFee: loan.processingFee,
            insurancePremium: loan.insurancePremium,
            latePaymentPenalty: loan.latePaymentPenalty,
            otherCharges: loan.otherCharges,
            moratoriumMonths: loan.moratoriumMonths,
            interestAccrualDuringMoratorium: loan.interestAccrualDuringMoratorium,
            trackTaxBenefits: loan.trackTaxBenefits,
            interestRateHistory: rateHistoryJSON
        )).execute()

        for payment in loan.payments {
            try await supabase.from("loan_payments").upsert(LoanPaymentRow(
                id: payment.id.uuidString,
                loan_id: loan.id.uuidString,
                user_id: uid,
                emiNumber: payment.emiNumber,
                date: formatDate(payment.date),
                amountPaid: payment.amountPaid,
                interestComponent: payment.interestComponent,
                principalComponent: payment.principalComponent,
                remainingBalance: payment.remainingBalance,
                status: payment.status.rawValue,
                penalty: payment.penalty
            )).execute()
        }

        for prepayment in loan.prepayments {
            try await supabase.from("loan_prepayments").upsert(LoanPrepaymentRow(
                id: prepayment.id.uuidString,
                loan_id: loan.id.uuidString,
                user_id: uid,
                amount: prepayment.amount,
                date: formatDate(prepayment.date)
            )).execute()
        }
    }

    func fetchLoans(userId: UUID) async throws -> [AstraLoan] {
        struct LoanFetchRow: Decodable {
            let id: UUID
            let loanName: String?
            let loanType: String?
            let lender: String?
            let loanAmount: LenientDouble?
            let interestRate: LenientDouble?
            let interestType: String?
            let compoundingFrequency: String?
            let emiAmount: LenientDouble?
            let emiFrequency: String?
            let loanStartDate: String?
            let firstEMIDate: String?
            let loanTenureMonths: LenientInt?
            let installmentsPaid: LenientInt?
            let prepaymentPenaltyPercentage: LenientDouble?
            let isFloatingRate: LenientBool?
            let processingFee: LenientDouble?
            let insurancePremium: LenientDouble?
            let latePaymentPenalty: LenientDouble?
            let otherCharges: LenientDouble?
            let moratoriumMonths: LenientInt?
            let interestAccrualDuringMoratorium: LenientBool?
            let trackTaxBenefits: LenientBool?
            let interestRateHistory: LenientOptional<[AstraRateChange]>?
        }
        struct PaymentFetchRow: Decodable {
            let id: UUID; let loan_id: UUID
            let emiNumber: Int; let date: String
            let amountPaid: Double; let interestComponent: Double
            let principalComponent: Double; let remainingBalance: Double
            let status: String; let penalty: Double
        }
        struct PrepayFetchRow: Decodable {
            let id: UUID; let loan_id: UUID
            let amount: Double; let date: String
        }

        let uidValues = userIdCandidates(for: userId)
        let loanRows: [LoanFetchRow] = try await supabase
            .from("loans").select()
            .in("user_id", values: uidValues).execute().value
        let payRows: [PaymentFetchRow] = (try? await supabase
            .from("loan_payments").select()
            .in("user_id", values: uidValues).execute().value) ?? []
        let prepRows: [PrepayFetchRow] = (try? await supabase
            .from("loan_prepayments").select()
            .in("user_id", values: uidValues).execute().value) ?? []

        return loanRows.map { row in
            let payments = payRows.filter { $0.loan_id == row.id }.map { p in
                AstraLoanPayment(id: p.id, emiNumber: p.emiNumber,
                    date: parseDate(p.date) ?? Date(),
                    amountPaid: p.amountPaid, interestComponent: p.interestComponent,
                    principalComponent: p.principalComponent, remainingBalance: p.remainingBalance,
                    status: AstraPaymentStatus(rawValue: p.status) ?? .pending, penalty: p.penalty)
            }
            let prepayments = prepRows.filter { $0.loan_id == row.id }.map { p in
AstraPrepayment(id: p.id, amount: p.amount, date: parseDate(p.date) ?? Date())
            }
            let rateHistory: [AstraRateChange] = row.interestRateHistory?.value ?? []

            var loan = AstraLoan(
                id: row.id,
                loanType: AstraLoanType(rawValue: row.loanType ?? "Other") ?? .other,
                lender: AstraLoanLender(rawValue: row.lender ?? "Other") ?? .other,
                loanAmount: row.loanAmount?.value ?? 0, interestRate: row.interestRate?.value ?? 0,
                interestType: AstraInterestType(rawValue: row.interestType ?? "Compound") ?? .compound,
                compoundingFrequency: AstraCompoundingFrequency(rawValue: row.compoundingFrequency ?? "Monthly") ?? .monthly,
loanStartDate: row.loanStartDate.flatMap { parseDate($0) } ?? Date(),
                loanTenureMonths: row.loanTenureMonths?.value ?? 0
            )
            loan.loanName = row.loanName ?? ""
            loan.emiAmount = row.emiAmount?.value
            loan.emiFrequency = AstraEMIFrequency(rawValue: row.emiFrequency ?? "Monthly") ?? .monthly
loan.firstEMIDate = row.firstEMIDate.flatMap { parseDate($0) }
            loan.installmentsPaid = row.installmentsPaid?.value ?? 0
            loan.prepaymentPenaltyPercentage = row.prepaymentPenaltyPercentage?.value ?? 0
            loan.isFloatingRate = row.isFloatingRate?.value ?? false
            loan.processingFee = row.processingFee?.value ?? 0
            loan.insurancePremium = row.insurancePremium?.value ?? 0
            loan.latePaymentPenalty = row.latePaymentPenalty?.value ?? 0
            loan.otherCharges = row.otherCharges?.value ?? 0
            loan.moratoriumMonths = row.moratoriumMonths?.value ?? 0
            loan.interestAccrualDuringMoratorium = row.interestAccrualDuringMoratorium?.value ?? false
            loan.trackTaxBenefits = row.trackTaxBenefits?.value ?? false
            loan.interestRateHistory = rateHistory
            loan.payments = payments
            loan.prepayments = prepayments
            return loan
        }
    }

    func deleteLoan(_ loanId: UUID) async throws {
        try await supabase.from("loans")
            .delete().eq("id", value: loanId.uuidString).execute()
    }
 

    // MARK: - Insurance

    func saveInsurance(_ ins: AstraInsurance, userId: UUID) async throws {
        let uid = userId.uuidString.lowercased()
        let lifeJSON   = ins.lifeDetails.flatMap   { try? String(data: encoder.encode($0), encoding: .utf8) }
        let healthJSON = ins.healthDetails.flatMap  { try? String(data: encoder.encode($0), encoding: .utf8) }
        let motorJSON  = ins.motorDetails.flatMap   { try? String(data: encoder.encode($0), encoding: .utf8) }
        let ridersJSON = (try? String(data: encoder.encode(ins.riders), encoding: .utf8)) ?? "[]"

        try await supabase.from("insurances").upsert(InsuranceRow(
            id: ins.id.uuidString,
            user_id: uid,
            insuranceType: ins.insuranceType.rawValue,
            provider: ins.provider,
            policyNumber: ins.policyNumber,
            sumAssured: ins.sumAssured,
            annualPremium: ins.annualPremium,
            basePremium: ins.basePremium,
            taxesGST: ins.taxesGST,
            addOnCost: ins.addOnCost,
            premiumFrequency: ins.premiumFrequency.rawValue,
startDate: formatDate(ins.startDate),
expiryDate: ins.expiryDate.map { formatDate($0) },
            surrenderValue: ins.surrenderValue,
            lockInPeriodMonths: ins.lockInPeriodMonths,
maturityDate: ins.maturityDate.map { formatDate($0) },
            expectedMaturityAmount: ins.expectedMaturityAmount,
            lifeDetails: lifeJSON,
            healthDetails: healthJSON,
            motorDetails: motorJSON,
            riders: ridersJSON
        )).execute()

        for claim in ins.claims {
            try await supabase.from("insurance_claims").upsert(InsuranceClaimRow(
                id: claim.id.uuidString,
                insurance_id: ins.id.uuidString,
                user_id: uid,
date: formatDate(claim.date),
                amount: claim.amount,
                status: claim.status.rawValue,
                description: claim.description
            )).execute()
        }

        for payment in ins.payments {
            try await supabase.from("insurance_payments").upsert(InsurancePaymentRow(
                id: payment.id.uuidString,
                insurance_id: ins.id.uuidString,
                user_id: uid,
                date: formatDate(payment.date),
                amount: payment.amount,
                status: payment.status.rawValue
            )).execute()
        }
        
    }
    func deleteInsurance(_ insuranceId: UUID) async throws {
        try await supabase.from("insurances")
            .delete().eq("id", value: insuranceId.uuidString).execute()
    }

    func fetchInsurances(userId: UUID) async throws -> [AstraInsurance] {
        struct InsFetchRow: Decodable {
            let id: UUID; let insuranceType: String?; let provider: String?
            let policyNumber: String?; let sumAssured: LenientDouble?; let annualPremium: LenientDouble?
            let basePremium: LenientDouble?; let taxesGST: LenientDouble?; let addOnCost: LenientDouble?
            let premiumFrequency: String?; let startDate: String?; let expiryDate: String?
            let surrenderValue: LenientDouble?; let lockInPeriodMonths: LenientInt?
            let maturityDate: String?; let expectedMaturityAmount: LenientDouble?
            let lifeDetails: LenientOptional<AstraLifeInsuranceDetails>?
            let healthDetails: LenientOptional<AstraHealthInsuranceDetails>?
            let motorDetails: LenientOptional<AstraMotorInsuranceDetails>?
            let riders: LenientOptional<[AstraRider]>?
        }
        struct ClaimFetchRow: Decodable {
            let id: UUID; let insurance_id: UUID; let date: String
            let amount: Double; let status: String; let description: String?
        }
        struct PayFetchRow: Decodable {
            let id: UUID; let insurance_id: UUID
            let date: String; let amount: Double; let status: String
        }

        let uidValues = userIdCandidates(for: userId)
        let insRows: [InsFetchRow] = try await supabase
            .from("insurances").select()
            .in("user_id", values: uidValues).execute().value
        let claimRows: [ClaimFetchRow] = (try? await supabase
            .from("insurance_claims").select()
            .in("user_id", values: uidValues).execute().value) ?? []
        let payRows: [PayFetchRow] = (try? await supabase
            .from("insurance_payments").select()
            .in("user_id", values: uidValues).execute().value) ?? []

        return insRows.map { row in
            let claims = claimRows.filter { $0.insurance_id == row.id }.map { c in
AstraClaim(id: c.id, date: parseDate(c.date) ?? Date(),
                    amount: c.amount, status: AstraClaimStatus(rawValue: c.status) ?? .pending,
                    description: c.description)
            }
            let payments = payRows.filter { $0.insurance_id == row.id }.map { p in
AstraInsurancePayment(id: p.id, date: parseDate(p.date) ?? Date(),
                    amount: p.amount, status: AstraPaymentStatus(rawValue: p.status) ?? .pending)
            }
            var ins = AstraInsurance(
                id: row.id,
                insuranceType: AstraInsuranceType(rawValue: row.insuranceType ?? "Other") ?? .other,
                provider: row.provider ?? "", policyNumber: row.policyNumber ?? "",
                sumAssured: row.sumAssured?.value ?? 0, annualPremium: row.annualPremium?.value ?? 0,
                startDate: row.startDate.flatMap { parseDate($0) } ?? Date(),
                expiryDate: row.expiryDate.flatMap { parseDate($0) }
            )
            ins.basePremium = row.basePremium?.value ?? 0
            ins.taxesGST = row.taxesGST?.value ?? 0
            ins.addOnCost = row.addOnCost?.value ?? 0
            ins.premiumFrequency = AstraPremiumFrequency(rawValue: row.premiumFrequency ?? "Yearly") ?? .yearly
            ins.surrenderValue = row.surrenderValue?.value
            ins.lockInPeriodMonths = row.lockInPeriodMonths?.value
ins.maturityDate = row.maturityDate.flatMap { parseDate($0) }
            ins.expectedMaturityAmount = row.expectedMaturityAmount?.value
            ins.lifeDetails   = row.lifeDetails?.value
            ins.healthDetails = row.healthDetails?.value
            ins.motorDetails  = row.motorDetails?.value
            ins.riders   = row.riders?.value ?? []
            ins.claims   = claims
            ins.payments = payments
            return ins
        }
    }

//    func deleteInsurance(_ insuranceId: UUID) async throws {
//        try await supabase.from("insurances")
//            .delete().eq("id", value: insuranceId.uuidString).execute()
//    }
    func updatePlanFollowStatus(planId: UUID, isFollowed: Bool) async throws {
        try await supabase.from("saved_plans")
            .update(["isFollowed": isFollowed])
            .eq("id", value: planId.uuidString)
            .execute()
    }
    
    func fetchSavedPlans(userId: UUID) async throws -> [InvestmentPlanModel] {
        struct PlanFetchRow: Decodable {
            let id: UUID
            let name: String?
            let dateSaved: String?
            let targetGoal: String?
            let input: LenientOptional<InvestmentPlanInputModel>?
            let isFollowed: LenientBool?
        }

        let rows: [PlanFetchRow] = try await supabase
            .from("saved_plans").select()
            .in("user_id", values: userIdCandidates(for: userId))
            .execute().value

        return rows.compactMap { row in
            guard let input = row.input?.value else { return nil }

            var plan = InvestmentPlanModel(
                name: row.name ?? "",
                dateSaved: row.dateSaved ?? "",
                targetGoal: row.targetGoal ?? "",
                input: input,
                isFollowed: row.isFollowed?.value ?? false,
                selectedScenario: input.followedScenario,
                linkedInvestmentNames: input.followedLinkedInvestmentNames ?? [],
                linkedLoanNames: input.followedLinkedLoanNames ?? []
            )
            plan.id = row.id
            return plan
        }
    }

    // MARK: - Cashflow Snapshots

    func saveCashflowSnapshot(_ entry: CashflowEntry, monthKey: String, userId: UUID) async throws {
        try await supabase.from("cashflow_snapshots").upsert(CashflowSnapshotRow(
            user_id: userId.uuidString.lowercased(), monthKey: monthKey,
            rent: entry.rent, groceries: entry.groceries, utilities: entry.utilities,
            dining: entry.dining, transport: entry.transport, shopping: entry.shopping,
            entertainment: entry.entertainment, misc: entry.misc,
            incomeSources: entry.incomeSources, expenseSources: entry.expenseSources
        ), onConflict: "user_id, \"monthKey\"").execute()
    }

    func fetchCashflowSnapshots(userId: UUID) async throws -> [String: CashflowEntry] {
        struct SnapFetchRow: Decodable {
            let monthKey: String; let rent: Double?; let groceries: Double?
            let utilities: Double?; let dining: Double?; let transport: Double?
            let shopping: Double?; let entertainment: Double?; let misc: Double?
            let incomeSources: [CashflowEntry.DetailedItem]?
            let expenseSources: [CashflowEntry.DetailedItem]?
            
            enum CodingKeys: String, CodingKey {
                case rent, groceries, utilities, dining, transport, shopping, entertainment, misc
                case monthKey = "monthKey"
                case incomeSources = "incomeSources"
                case expenseSources = "expenseSources"
            }
        }
        let rows: [SnapFetchRow] = (try? await supabase
            .from("cashflow_snapshots").select()
            .in("user_id", values: userIdCandidates(for: userId)).execute().value) ?? []

        var result: [String: CashflowEntry] = [:]
        for row in rows {
            var entry = CashflowEntry(rent: row.rent ?? 0, groceries: row.groceries ?? 0,
                utilities: row.utilities ?? 0, dining: row.dining ?? 0, transport: row.transport ?? 0,
                shopping: row.shopping ?? 0, entertainment: row.entertainment ?? 0, misc: row.misc ?? 0)
            entry.incomeSources  = row.incomeSources ?? []
            entry.expenseSources = row.expenseSources ?? []
            result[row.monthKey] = entry
        }
        return result
    }

    // MARK: - Health Assessments

    func saveHealthAssessment(_ assessment: AstraHealthAssessment, userId: UUID) async throws {
        let insightsJSON    = assessment.insights.flatMap { try? String(data: encoder.encode($0), encoding: .utf8) }
        let keyInsightsJSON = (try? String(data: encoder.encode(assessment.keyInsights), encoding: .utf8)) ?? "[]"

        try await supabase.from("health_assessments").upsert(HealthAssessmentRow(
            id: assessment.id.uuidString,
            user_id: userId.uuidString.lowercased(),
            date: fmt.string(from: assessment.date),
            score: assessment.score,
            status: assessment.status,
            keyInsights: keyInsightsJSON,
            insights: insightsJSON
        )).execute()
    }

    func fetchHealthAssessments(userId: UUID) async throws -> [AstraHealthAssessment] {
        struct AssessFetchRow: Decodable {
            let id: UUID; let date: String?; let score: LenientInt?
            let status: String?
            let keyInsights: LenientOptional<[String]>?
            let insights: LenientOptional<FinancialAssessmentInsights>?
        }
        let rows: [AssessFetchRow] = try await supabase
            .from("health_assessments").select()
            .in("user_id", values: userIdCandidates(for: userId)).execute().value

        return rows.map { row in
            AstraHealthAssessment(
                id: row.id,
                date: row.date.flatMap { parseDate($0) } ?? Date(),
                score: row.score?.value ?? 0,
                status: row.status ?? "Needs Attention",
                keyInsights: row.keyInsights?.value ?? [],
                insights: row.insights?.value
            )
        }
    }

    func deleteHealthAssessment(_ assessmentId: UUID) async throws {
        try await supabase
            .from("health_assessments")
            .delete()
            .eq("id", value: assessmentId.uuidString)
            .execute()
    }

    // MARK: - Emergency Fund Allocation

    func saveEmergencyFundAllocation(_ allocation: AstraEmergencyFundAllocation, userId: UUID) async throws {
        try await upsertUserScopedRow(EmergencyFundRow(
            user_id: userId.uuidString.lowercased(),
            treasuryBills: allocation.treasuryBills,
            commercialPapers: allocation.commercialPapers,
            savingsAccount: allocation.savingsAccount,
            sweepInFD: allocation.sweepInFD,
            isAllocatedByUser: allocation.isAllocatedByUser
        ), table: "emergency_fund_allocations", userId: userId)
    }

    // MARK: - Saved Plans

    func savePlan(_ plan: InvestmentPlanModel, userId: UUID) async throws {
        let inputJSON = (try? String(data: encoder.encode(plan.input), encoding: .utf8)) ?? "{}"
        try await supabase.from("saved_plans").upsert(SavedPlanRow(
            id: plan.id.uuidString,
            user_id: userId.uuidString.lowercased(),
            name: plan.name,
            dateSaved: fmt.string(from: Date()),
            targetGoal: plan.targetGoal,
            input: inputJSON,
            isFollowed: plan.isFollowed
        )).execute()
    }

    // MARK: - Full Sync

    func syncFullProfile(_ profile: AstraUserProfile, userId: UUID) async throws {
        let deduplicatedGoals = profile.goals.deduplicated()
        let deduplicatedInvestments = profile.investments.deduplicated()
        let deduplicatedLoans = profile.loans.deduplicated()
        let deduplicatedInsurances = profile.insurances.deduplicated()

        var firstError: Error?

        do {
            try await saveUserProfile(profile, userId: userId)
        } catch {
            print("❌ [SUPABASE] saveUserProfile failed: \(error)")
            firstError = firstError ?? error
        }

        var goalsSavedCleanly = true
        for goal in deduplicatedGoals {
            do {
                try await saveGoal(goal, userId: userId)
            } catch {
                goalsSavedCleanly = false
                print("❌ [SUPABASE] saveGoal(\(goal.id)) failed: \(error)")
                firstError = firstError ?? error
            }
        }

        var investmentsSavedCleanly = true
        for inv in deduplicatedInvestments {
            do {
                try await saveInvestment(inv, userId: userId)
            } catch {
                investmentsSavedCleanly = false
                print("❌ [SUPABASE] saveInvestment(\(inv.id)) failed: \(error)")
                firstError = firstError ?? error
            }
        }

        var loansSavedCleanly = true
        for loan in deduplicatedLoans {
            do {
                try await saveLoan(loan, userId: userId)
            } catch {
                loansSavedCleanly = false
                print("❌ [SUPABASE] saveLoan(\(loan.id)) failed: \(error)")
                firstError = firstError ?? error
            }
        }

        var insurancesSavedCleanly = true
        for ins in deduplicatedInsurances {
            do {
                try await saveInsurance(ins, userId: userId)
            } catch {
                insurancesSavedCleanly = false
                print("❌ [SUPABASE] saveInsurance(\(ins.id)) failed: \(error)")
                firstError = firstError ?? error
            }
        }

        for (key, entry) in profile.monthlyCashflowSnapshots {
            do {
                try await saveCashflowSnapshot(entry, monthKey: key, userId: userId)
            } catch {
                print("❌ [SUPABASE] saveCashflowSnapshot(\(key)) failed: \(error)")
                firstError = firstError ?? error
            }
        }

        for assessment in profile.monthlyHealthAssessments.deduplicatedByMonth() {
            do {
                try await saveHealthAssessment(assessment, userId: userId)
            } catch {
                print("❌ [SUPABASE] saveHealthAssessment(\(assessment.id)) failed: \(error)")
                firstError = firstError ?? error
            }
        }

        if let allocation = profile.emergencyFundAllocation {
            do {
                try await saveEmergencyFundAllocation(allocation, userId: userId)
            } catch {
                print("❌ [SUPABASE] saveEmergencyFundAllocation failed: \(error)")
                firstError = firstError ?? error
            }
        }

        // Reconcile and remove stale/duplicate rows sequentially after all upserts finish
        if goalsSavedCleanly, let existingGoals = try? await fetchGoals(userId: userId) {
            let activeIDs = Set(deduplicatedGoals.map(\.id))
            for g in existingGoals where !activeIDs.contains(g.id) {
                _ = try? await deleteGoal(g.id)
            }
        }
        if investmentsSavedCleanly, let existingInvestments = try? await fetchInvestments(userId: userId) {
            let activeIDs = Set(deduplicatedInvestments.map(\.id))
            for inv in existingInvestments where !activeIDs.contains(inv.id) {
                _ = try? await deleteInvestment(inv.id)
            }
        }
        if loansSavedCleanly, let existingLoans = try? await fetchLoans(userId: userId) {
            let activeIDs = Set(deduplicatedLoans.map(\.id))
            for l in existingLoans where !activeIDs.contains(l.id) {
                _ = try? await deleteLoan(l.id)
            }
        }
        if insurancesSavedCleanly, let existingInsurances = try? await fetchInsurances(userId: userId) {
            let activeIDs = Set(deduplicatedInsurances.map(\.id))
            for ins in existingInsurances where !activeIDs.contains(ins.id) {
                _ = try? await deleteInsurance(ins.id)
            }
        }

        if let firstError {
            throw firstError
        }
    }

    func fetchFullProfile(userId: UUID) async throws -> AstraUserProfile? {
        struct ProfileFetchRow: Decodable {
            let signUpName: String?; let name: String?; let age: LenientInt?
            let gender: String?; let maritalStatus: String?
            let adultDependents: LenientInt?; let childDependents: LenientInt?
            let phoneNumber: String?
            let incomeType: String?; let monthlyIncome: LenientDouble?
            let monthlyIncomeAfterTax: LenientDouble?; let monthlyExpenses: LenientDouble?
            let emergencyFundAmount: LenientDouble?; let activeInvestment: LenientBool?
            let riskTolerance: String?; let investmentHorizon: String?
            let isSetuConnected: LenientBool?
            let planningJourney: LenientOptional<FinancialPlanningJourney>?
        }
        struct AssetsFetchRow: Decodable {
            let savingsAccountAmount: LenientDouble?; let currentAccountAmount: LenientDouble?
            let stocksHoldingAmount: LenientDouble?; let mutualFundHoldingAmount: LenientDouble?
            let otherInvestmentAmount: LenientDouble?; let propertyAmount: LenientDouble?
            let vehiclesAmount: LenientDouble?; let depositsAmount: LenientDouble?
            let jewelleryAmount: LenientDouble?; let luxuryBelongingsAmount: LenientDouble?
            let otherAssetsAmount: LenientDouble?
        }
        struct LiabilitiesFetchRow: Decodable {
            let homeLoanAmount: LenientDouble?; let vehicleLoanAmount: LenientDouble?
            let creditCardBills: LenientDouble?; let educationLoanAmount: LenientDouble?
            let otherLoanAmount: LenientDouble?; let otherDebtAmount: LenientDouble?
        }

        let uidValues = userIdCandidates(for: userId)
        var profileError: Error?
        var profileRow: ProfileFetchRow?

        do {
            let response = try await supabase
                .from("user_profiles").select()
                .in("user_id", values: uidValues)
                .limit(1)
                .execute()
            profileRow = try JSONDecoder().decode([ProfileFetchRow].self, from: response.data).first
        } catch {
            profileError = error
            print("⚠️ [SUPABASE] user_profiles fetch/decode failed: \(error)")
        }

        // Fetch related profile entities concurrently over the dedicated HTTP/2 session
        async let assetsTask: [AssetsFetchRow]? = try? await supabase.from("assets").select().in("user_id", values: uidValues).limit(1).execute().value
        async let liabilitiesTask: [LiabilitiesFetchRow]? = try? await supabase.from("liabilities").select().in("user_id", values: uidValues).limit(1).execute().value
        async let goalsTask = try? await fetchGoals(userId: userId)
        async let investmentsTask = try? await fetchInvestments(userId: userId)
        async let loansTask = try? await fetchLoans(userId: userId)
        async let insurancesTask = try? await fetchInsurances(userId: userId)
        async let snapshotsTask = try? await fetchCashflowSnapshots(userId: userId)
        async let assessmentsTask = try? await fetchHealthAssessments(userId: userId)

        let assetsRow      = (await assetsTask)?.first
        let liabilitiesRow = (await liabilitiesTask)?.first
        let rawGoals       = (await goalsTask) ?? []
        let rawInvestments = (await investmentsTask) ?? []
        let rawLoans       = (await loansTask) ?? []
        let rawInsurances  = (await insurancesTask) ?? []
        let snapshots      = (await snapshotsTask) ?? [:]
        let rawAssessments = (await assessmentsTask) ?? []

        let hasAnyChildData = assetsRow != nil
            || liabilitiesRow != nil
            || !rawGoals.isEmpty
            || !rawInvestments.isEmpty
            || !rawLoans.isEmpty
            || !rawInsurances.isEmpty
            || !snapshots.isEmpty
            || !rawAssessments.isEmpty

        if profileRow == nil && !hasAnyChildData {
            if let profileError {
                throw profileError
            }
            return nil
        }

        // Apply entity deduplication
        let goals       = rawGoals.deduplicated()
        let investments = rawInvestments.deduplicated()
        let loans       = rawLoans.deduplicated()
        let insurances  = rawInsurances.deduplicated()
        let assessments = rawAssessments.deduplicatedByMonth()

        // Clean up redundant database rows if duplicates were found
        let redundantGoalIDs = Set(rawGoals.map(\.id)).subtracting(Set(goals.map(\.id)))
        let redundantInvIDs = Set(rawInvestments.map(\.id)).subtracting(Set(investments.map(\.id)))
        let redundantLoanIDs = Set(rawLoans.map(\.id)).subtracting(Set(loans.map(\.id)))
        let redundantInsIDs = Set(rawInsurances.map(\.id)).subtracting(Set(insurances.map(\.id)))
        let redundantAssessmentIDs = Set(rawAssessments.map(\.id)).subtracting(Set(assessments.map(\.id)))

        if !redundantGoalIDs.isEmpty || !redundantInvIDs.isEmpty || !redundantLoanIDs.isEmpty || !redundantInsIDs.isEmpty || !redundantAssessmentIDs.isEmpty {
            Task {
                for gid in redundantGoalIDs { _ = try? await self.deleteGoal(gid) }
                for iid in redundantInvIDs { _ = try? await self.deleteInvestment(iid) }
                for lid in redundantLoanIDs { _ = try? await self.deleteLoan(lid) }
                for inId in redundantInsIDs { _ = try? await self.deleteInsurance(inId) }
                for aid in redundantAssessmentIDs { _ = try? await self.deleteHealthAssessment(aid) }
            }
        }

        let signUp = AstraSignUp(signUpName: profileRow?.signUpName ?? "", email: "", password: "")
        let basicDetails = AstraBasicDetails(
            name: profileRow?.name ?? "",
            age: profileRow?.age?.value ?? 0,
            gender: AstraGender(rawValue: profileRow?.gender ?? "male") ?? .male,
            maritalStatus: AstraMaritalStatus(rawValue: profileRow?.maritalStatus ?? "single") ?? .single,
            adultDependents: profileRow?.adultDependents?.value ?? 0,
            childDependents: profileRow?.childDependents?.value ?? 0,
            incomeType: AstraIncomeType(rawValue: profileRow?.incomeType ?? "fixed") ?? .fixed,
            monthlyIncome: profileRow?.monthlyIncome?.value ?? 0,
            monthlyIncomeAfterTax: profileRow?.monthlyIncomeAfterTax?.value ?? 0,
            monthlyExpenses: profileRow?.monthlyExpenses?.value ?? 0,
            emergencyFundAmount: profileRow?.emergencyFundAmount?.value ?? 0,
            activeInvestment: profileRow?.activeInvestment?.value ?? !investments.isEmpty,
            riskTolerance: AstraRiskTolerance(rawValue: profileRow?.riskTolerance ?? "Medium") ?? .medium,
            investmentHorizon: AstraInvestmentHorizon(rawValue: profileRow?.investmentHorizon ?? "Medium Term (3-7 yrs)") ?? .mediumTerm,
            phoneNumber: profileRow?.phoneNumber
        )
        let assets = AstraAssets(
            savingsAccountAmount: assetsRow?.savingsAccountAmount?.value ?? 0,
            currentAccountAmount: assetsRow?.currentAccountAmount?.value ?? 0,
            stocksHoldingAmount: assetsRow?.stocksHoldingAmount?.value ?? 0,
            mutualFundHoldingAmount: assetsRow?.mutualFundHoldingAmount?.value ?? 0,
            otherInvestmentAmount: assetsRow?.otherInvestmentAmount?.value ?? 0,
            propertyAmount: assetsRow?.propertyAmount?.value ?? 0,
            vehiclesAmount: assetsRow?.vehiclesAmount?.value ?? 0,
            depositsAmount: assetsRow?.depositsAmount?.value ?? 0,
            jewelleryAmount: assetsRow?.jewelleryAmount?.value ?? 0,
            luxuryBelongingsAmount: assetsRow?.luxuryBelongingsAmount?.value ?? 0,
            otherAssetsAmount: assetsRow?.otherAssetsAmount?.value ?? 0
        )
        let liabilities = AstraLiabilities(
            homeLoanAmount: liabilitiesRow?.homeLoanAmount?.value ?? 0,
            vehicleLoanAmount: liabilitiesRow?.vehicleLoanAmount?.value ?? 0,
            creditCardBills: liabilitiesRow?.creditCardBills?.value ?? 0,
            educationLoanAmount: liabilitiesRow?.educationLoanAmount?.value ?? 0,
            otherLoanAmount: liabilitiesRow?.otherLoanAmount?.value ?? 0,
            otherDebtAmount: liabilitiesRow?.otherDebtAmount?.value ?? 0
        )

        let decodedJourney = profileRow?.planningJourney?.value
        var profile = AstraUserProfile(
            signUp: signUp, basicDetails: basicDetails,
            assets: assets, liabilities: liabilities,
            investments: investments, loans: loans,
            insurances: insurances, goals: goals,
            financialHealthReport: nil,
            cashflowData: snapshots.keys.sorted().last.flatMap { snapshots[$0] },
            monthlyHealthAssessments: assessments,
            isSetuConnected: profileRow?.isSetuConnected?.value ?? false,
            planningJourney: decodedJourney
        )
        profile.financialDataFreshness = decodedJourney?.profileDataFreshness
        profile.monthlyCashflowSnapshots = snapshots
        return profile
    }
    func deleteSavedPlan(_ planId: UUID) async throws {
        try await supabase.from("saved_plans")
            .delete().eq("id", value: planId.uuidString).execute()
    }

    // MARK: - Avatar Upload & Sync

    /// Uploads the user avatar to Supabase Storage ('avatars' bucket) and stores only a lightweight URL in user metadata.
    @discardableResult
    func uploadAvatar(data: Data, userId: UUID) async throws -> URL? {
        guard let uiImage = UIImage(data: data),
              let jpegData = compactAvatarJPEG(from: uiImage) else {
            return nil
        }

        let filePath = "\(userId.uuidString.lowercased())/avatar.jpg"
        try await supabase.storage
            .from("avatars")
            .upload(
                filePath,
                data: jpegData,
                options: FileOptions(contentType: "image/jpeg", upsert: true)
            )

        let avatarURLString = try? supabase.storage
            .from("avatars")
            .getPublicURL(path: filePath)
            .absoluteString
        print("SupabaseRepository: avatar uploaded successfully to storage: \(filePath)")

        // Never embed base64 image bytes into Auth user_metadata: user_metadata is
        // copied into every JWT access token and bloats Authorization headers (>16KB),
        // causing Cloudflare/Kong HTTP 520 errors across devices.
        var metadata: [String: AnyJSON] = [:]
        if let avatarURLString {
            metadata["avatar_url"] = .string(avatarURLString)
        }
        if let currentMetadata = supabase.auth.currentUser?.userMetadata,
           let legacyValue = currentMetadata["avatar_base64"],
           legacyValue != .null {
            metadata["avatar_base64"] = .null
        }
        if !metadata.isEmpty {
            do {
                _ = try await supabase.auth.update(user: UserAttributes(data: metadata))
                print("SupabaseRepository: updated user metadata with avatar URL")
            } catch {
                print("SupabaseRepository: user metadata update note: \(error)")
            }
        }

        return avatarURLString.flatMap { URL(string: $0) }
    }

    /// Removes legacy oversized `avatar_base64` from Auth user_metadata and refreshes the JWT
    /// so subsequent REST requests do not exceed HTTP header size limits.
    func clearLegacyAvatarMetadataIfNeeded(session: Session) async -> (session: Session, legacyAvatarData: Data?) {
        guard let rawValue = session.user.userMetadata["avatar_base64"],
              rawValue != .null else {
            return (session, nil)
        }

        let decodedData: Data? = {
            guard let base64 = rawValue.stringValue,
                  let data = Data(base64Encoded: base64),
                  UIImage(data: data) != nil else {
                return nil
            }
            return data
        }()

        do {
            _ = try await supabase.auth.update(user: UserAttributes(data: ["avatar_base64": .null]))
            let refreshed = try await supabase.auth.refreshSession()
            print("SupabaseRepository: cleared legacy avatar_base64 from user metadata")
            return (refreshed, decodedData)
        } catch {
            print("⚠️ [AUTH] Failed to strip legacy avatar_base64 from user_metadata: \(error)")
            return (session, decodedData)
        }
    }

    private func compactAvatarJPEG(from image: UIImage) -> Data? {
        let sourceSize = image.size
        let longestSide = max(sourceSize.width, sourceSize.height)
        guard longestSide > 0 else { return nil }

        let scale = min(1, 512 / longestSide)
        let targetSize = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let thumbnail = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        for quality in [0.75, 0.6, 0.45, 0.3] {
            if let data = thumbnail.jpegData(compressionQuality: quality), data.count <= 80_000 {
                return data
            }
        }

        let smallSize = CGSize(width: 256, height: 256)
        let smallImage = UIGraphicsImageRenderer(size: smallSize).image { _ in
            let aspectScale = min(smallSize.width / sourceSize.width, smallSize.height / sourceSize.height)
            let drawSize = CGSize(width: sourceSize.width * aspectScale, height: sourceSize.height * aspectScale)
            let origin = CGPoint(x: (smallSize.width - drawSize.width) / 2, y: (smallSize.height - drawSize.height) / 2)
            image.draw(in: CGRect(origin: origin, size: drawSize))
        }
        return smallImage.jpegData(compressionQuality: 0.3)
    }

    /// Fetches the user avatar from Supabase Storage or user metadata.
    func fetchAvatar(userId: UUID) async -> Data? {
        let filePath = "\(userId.uuidString.lowercased())/avatar.jpg"

        // 1. Try downloading from storage bucket
        if let data = try? await supabase.storage.from("avatars").download(path: filePath),
           UIImage(data: data) != nil {
            return data
        }

        // 2. Try fetching from user metadata
        if let session = try? await supabase.auth.session {
            if let base64 = session.user.userMetadata["avatar_base64"]?.stringValue,
               let data = Data(base64Encoded: base64),
               UIImage(data: data) != nil {
                return data
            }
            if let urlString = session.user.userMetadata["avatar_url"]?.stringValue,
               let url = URL(string: urlString),
               let (data, _) = try? await URLSession.shared.data(from: url),
               UIImage(data: data) != nil {
                return data
            }
        }

        return nil
    }
}
