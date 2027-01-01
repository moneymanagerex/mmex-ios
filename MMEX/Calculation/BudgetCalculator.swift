//
//  BudgetCalculator.swift
//  MMEX
//
//  PR3: First production Budget Calculator (Desktop-compatible, v1 scope).
//
//  Scope and known limitations (documented, not silently papered over):
//  - Period names: canonical `yyyy` / `yyyy-MM` only (BudgetPeriodRange).
//  - No financial-year support, no BUDGET_OVERRIDE / month-year merge,
//    no BUDGET_DEDUCT_MONTH_FROM_YEAR, no budget period merge logic.
//  - Transfers: ordinary transfers are always excluded (BUDGET_INCLUDE_TRANSFERS
//    is not implemented in v1). Foreign asset/stock transfer rows
//    (TrxModel::is_foreignAsTransfer) are excluded, matching Desktop for
//    non-split rows.
//    KNOWN COMPATIBILITY GAP: Desktop attributes split rows even when the
//    parent is a transfer or a foreign transfer (CategoryModel.cpp:358-365
//    has no transfer check in the split branch). This calculator replicates
//    that Desktop behavior verbatim rather than inventing new semantics;
//    it is intentionally not covered by a P0 fixture yet (P1 scope).
//  - Currency: BASECONVRATE-only. Currency-history conversion is NOT
//    implemented. When Desktop would need a dated history rate
//    (USECURRENCYHISTORY on, currency has history rows, non-base currency),
//    the calculation is refused with BudgetCalculationFailure
//    .unsupportedCurrencyHistory instead of returning a number.
//    BASECONVRATE-only results must NOT be described as fully
//    Desktop-compatible: Desktop defaults USECURRENCYHISTORY to true.
//

import Foundation
@preconcurrency import SQLite

// MARK: - Transaction attribution (pure)

/// One attributed actual amount: a signed, base-currency-converted amount
/// landing on a category.
struct BudgetTransactionAttribution: Equatable {
    let categoryId: Int
    let amount: Double
}

enum BudgetTransactionAttributor {
    /// TrxLinkModel::AS_TRANSFER sentinel (src/model/TrxLinkModel.h:40-44).
    static let asTransferSentinel = 32702

    /// Desktop `TrxModel::is_foreignAsTransfer` (src/model/TrxModel.cpp:114-126):
    /// non-transfer rows whose to-account is the AS_TRANSFER sentinel or the
    /// transaction's own account. These are foreign asset/stock transfers.
    static func isForeignAsTransfer(_ trx: TransactionData) -> Bool {
        guard trx.transCode != .transfer else { return false }
        let toAccount = trx.toAccountId.value
        return toAccount > 0 && (toAccount == asTransferSentinel || toAccount == trx.accountId.value)
    }

    /// Desktop validity filter (src/model/TrxModel.cpp:63-87 WHERE_IS_VALID):
    /// void status or non-empty DELETEDTIME excludes the row entirely.
    static func isValid(_ trx: TransactionData) -> Bool {
        trx.status != .void && trx.deletedTime.string.isEmpty
    }

    /// Attributes one transaction's actual amount(s) to categories.
    ///
    /// Mirrors CategoryModel::getCategoryStats (src/model/CategoryModel.cpp:340-366):
    /// - invalid rows contribute nothing;
    /// - rows with split rows attribute each split to its own CATEGID with the
    ///   parent's withdrawal sign (`is_withdrawal ? -amt : +amt`) and the
    ///   parent's conversion rate; the parent CATEGID and amount are ignored;
    /// - splitless transfers are skipped (v1: no BUDGET_INCLUDE_TRANSFERS);
    /// - splitless foreign asset/stock transfers are skipped (Desktop parity);
    /// - rows linked to a stock/asset (TRANSLINK) are skipped entirely,
    ///   including their split parents (Desktop D6 / P2 Q8 parity);
    /// - otherwise withdrawal is negative and deposit positive (TrxData::account_flow).
    static func attribute(
        _ trx: TransactionData,
        splits: [TransactionSplitData],
        rate: Double,
        investmentIds: Set<DataId>
    ) -> [BudgetTransactionAttribution] {
        guard isValid(trx) else { return [] }
        if investmentIds.contains(trx.id) { return [] }

        if !splits.isEmpty {
            return splits.compactMap { split in
                guard split.categId.value > 0 else { return nil }
                // Desktop: (trx.is_withdrawal() ? -tp_d.m_amount : tp_d.m_amount) * convRate
                let signed = trx.transCode == .withdrawal ? -split.amount : split.amount
                return BudgetTransactionAttribution(
                    categoryId: split.categId.value,
                    amount: signed * rate
                )
            }
        }

        if trx.transCode == .transfer { return [] }
        if isForeignAsTransfer(trx) { return [] }
        guard trx.categId.value > 0 else { return [] }

        let signed: Double
        switch trx.transCode {
        case .withdrawal: signed = -trx.transAmount
        case .deposit:    signed =  trx.transAmount
        default:          return []
        }
        return [BudgetTransactionAttribution(
            categoryId: trx.categId.value,
            amount: signed * rate
        )]
    }
}

// MARK: - Category rollup (pure)

enum BudgetCategoryRollup {
    /// Sums each category's own value plus all descendant values.
    ///
    /// Desktop parity (src/panel/BudgetPanel.cpp:414-449): parent rows display
    /// the subtree total. Note Desktop's *totals row* sums direct entries;
    /// callers that need Desktop's totals should sum the direct maps instead.
    static func subtreeTotals(
        direct: [Int: Double],
        parentById: [Int: Int]
    ) -> [Int: Double] {
        // children map over all known categories
        var children: [Int: [Int]] = [:]
        for (id, parent) in parentById {
            guard parent > 0, parent != id else { continue }
            children[parent, default: []].append(id)
        }

        var totals: [Int: Double] = [:]
        // recursive accumulation with memoization and a cycle guard
        func accumulate(_ id: Int, depth: Int) -> Double {
            if depth > parentById.count + 1 { return direct[id] ?? 0 }
            if let cached = totals[id] { return cached }
            var sum = direct[id] ?? 0
            for child in children[id] ?? [] {
                sum += accumulate(child, depth: depth + 1)
            }
            totals[id] = sum
            return sum
        }
        for id in parentById.keys {
            _ = accumulate(id, depth: 0)
        }
        // categories missing from parentById but present in direct
        for (id, value) in direct where totals[id] == nil {
            totals[id] = value
        }
        return totals
    }

    /// Ancestor chain ids (exclusive of self) for each interesting category,
    /// so display sets can include parents of budgeted/active categories.
    static func ancestors(of id: Int, parentById: [Int: Int]) -> [Int] {
        var result: [Int] = []
        var current = parentById[id] ?? -1
        var guardCounter = 0
        while current > 0 && current != id && guardCounter < parentById.count + 1 {
            result.append(current)
            current = parentById[current] ?? -1
            guardCounter += 1
        }
        return result
    }
}

// MARK: - Currency context (v1: BASECONVRATE only, with unsupported detection)

/// Desktop reference: src/model/CurrencyHistoryModel.cpp:103-135
/// `get_id_date_rate`:
/// - base currency or -1 -> 1.0
/// - USECURRENCYHISTORY off -> BASECONVRATE
/// - on: exact-date rate; else if the currency has NO history rows -> BASECONVRATE;
///   else nearest previous/next (NOT implemented in v1 -> refused as unsupported)
struct BudgetCurrencyContext {
    let baseCurrencyId: Int
    let useCurrencyHistory: Bool
    /// currencyId -> CURRENCYFORMATS_V1.BASECONVRATE
    let baseConvRates: [Int: Double]
    /// currencyId -> number of CURRENCYHISTORY_V1 rows
    let historyRowCounts: [Int: Int]

    /// Rate this calculator can produce for a transaction in `currencyId`.
    /// Callers must validate the currency with `isKnown(currencyId:)` (or the
    /// base/sentinel cases) first; an unvalidated unknown id must never reach
    /// here and be silently treated as base.
    func rate(currencyId: Int) -> Double {
        if currencyId == baseCurrencyId || currencyId == -1 { return 1.0 }
        return baseConvRates[currencyId] ?? 1.0
    }

    /// True when Desktop would require a dated currency-history rate that this
    /// calculator cannot produce. Such calculations must be refused, never
    /// silently approximated with BASECONVRATE.
    func requiresUnsupportedHistory(currencyId: Int) -> Bool {
        if currencyId == baseCurrencyId || currencyId == -1 { return false }
        if !useCurrencyHistory { return false }
        return (historyRowCounts[currencyId] ?? 0) > 0
    }

    /// True when `currencyId` resolves to a CURRENCYFORMATS_V1 row.
    /// Desktop has no fallback for an unresolvable currency id
    /// (CurrencyHistoryModel.cpp:110 dereferences the currency record); the
    /// calculator must refuse such data instead of treating it as base.
    func isKnown(currencyId: Int) -> Bool {
        baseConvRates[currencyId] != nil
    }

    /// Lenient MMEX INFOTABLE boolean parse (src/model/InfoModel.cpp:119-127):
    /// "1" / case-insensitive "true" -> true; "0" / "false" -> false; else default.
    static func parseInfoBool(_ raw: String?, defaultValue: Bool) -> Bool {
        guard let raw else { return defaultValue }
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true": return true
        case "0", "false": return false
        default: return defaultValue
        }
    }
}

// MARK: - Calculator

/// Production Desktop-compatible budget calculator (v1 scope).
///
/// All calculation logic lives here and in the pure helpers above; views and
/// view models only consume `BudgetCalculation` results.
@MainActor
final class BudgetCalculator: BudgetCalculating {
    private let db: Connection

    init(db: Connection) {
        self.db = db
    }

    /// Presentation-protocol entry point (see BudgetCalculating).
    ///
    /// PR6.1: an unstructured detached task is NOT cancelled when the
    /// awaiting task is cancelled, so obsolete calculations would keep
    /// consuming database work after `BudgetViewModel.reloadCalculation`
    /// superseded them. The worker handle is wired through
    /// `withTaskCancellationHandler` so outer cancellation propagates, and
    /// `compute` checks `Task.checkCancellation()` in its attribution loop.
    /// Stale results still cannot overwrite newer state (the view model's
    /// `!Task.isCancelled` guards remain the final backstop).
    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation? {
        let database = db
        let work = Task.detached(priority: .userInitiated) {
            try Self.compute(
                db: database,
                periodId: periodId.value,
                periodName: periodName
            )
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Synchronous computation core (also used directly by tests).
    ///
    /// - Throws:
    ///   - `BudgetCalculationFailure.invalidPeriod` for non-canonical period names;
    ///   - `BudgetCalculationFailure.unsupportedCurrencyHistory` when Desktop
    ///     would need dated history rates;
    ///   - `BudgetCalculationFailure.missingData` when required rows are absent.
    nonisolated static func compute(
        db: Connection,
        periodId: Int,
        periodName: String
    ) throws -> BudgetCalculation? {
        // 1. Period resolution — canonical names only.
        guard let range = BudgetPeriodRange.parse(name: periodName) else {
            throw BudgetCalculationFailure.invalidPeriod(periodName)
        }

        // 2. Budget period must exist in BUDGETYEAR_V1.
        let periods: [BudgetPeriodData]?
        periods = BudgetPeriodRepository(db: db).select(from: BudgetPeriodRepository.table)
        guard let periods else {
            throw BudgetCalculationFailure.missingData("BUDGETYEAR_V1 unreadable")
        }
        guard periods.contains(where: { $0.id.value == periodId }) else {
            throw BudgetCalculationFailure.missingData(
                "budget period '\(periodName)' not found in database"
            )
        }

        // 3. Budget entries for this period (no ACTIVE filtering: Desktop's
        //    BudgetModel::getBudgetEntry does not filter; later rows for the
        //    same category overwrite earlier ones, mirroring its map assignment).
        var plannedByCategory: [Int: Double] = [:]
        let entries: [BudgetData]?
        entries = BudgetRepository(db: db).select(
            from: BudgetRepository.table.filter(
                BudgetRepository.col_yearId == Int64(periodId)
            )
        )
        if let entries {
            // Duplicate (BUDGETYEARID, CATEGID) entries are refused, not
            // resolved arbitrarily: the schema has no UNIQUE constraint
            // (tables.sql BUDGETTABLE_V1) and Desktop itself is inconsistent
            // here (BudgetModel.cpp:72-79 last-wins vs BudgetPanel.cpp:666-682
            // edits budget_a[0]). Silently picking one would depend on
            // undefined row order.
            var seenCategories: Set<Int> = []
            var duplicateCategories: Set<Int> = []
            for entry in entries {
                if !seenCategories.insert(entry.categoryId.value).inserted {
                    duplicateCategories.insert(entry.categoryId.value)
                }
            }
            if !duplicateCategories.isEmpty {
                throw BudgetCalculationFailure.duplicateBudgetEntries(
                    categories: duplicateCategories.sorted()
                )
            }
            for entry in entries {
                plannedByCategory[entry.categoryId.value] = BudgetPlannedAmount.compute(
                    flow: entry.flow,
                    timesPerYear: entry.frequency.timesPerYear,
                    isMonthlyView: range.isMonthly
                )
            }
        }

        // 4. Categories and hierarchy.
        let categories: [CategoryData]?
        categories = CategoryRepository(db: db).select(from: CategoryRepository.table)
        guard let categories else {
            throw BudgetCalculationFailure.missingData("CATEGORY_V1 unreadable")
        }
        var parentById: [Int: Int] = [:]
        var nameById: [Int: String] = [:]
        for category in categories {
            parentById[category.id.value] = category.parentId.value
            nameById[category.id.value] = category.name
        }

        // 5. Currency context.
        let currencyContext = try loadCurrencyContext(db: db)

        // 6. Actuals: transactions within the inclusive period window.
        // PR6.2: the window is applied in SQL (half-open
        // [startDate, day-after-endDate]) so cost scales with the period,
        // not the entire transaction history. The Swift-side
        // `range.contains` guard below remains as a consistency check (it
        // also rejects malformed date strings SQL would let through).
        let transactions: [TransactionData]?
        transactions = TransactionRepository(db: db).load(
            transDateFrom: range.startDate,
            transDateBefore: range.endDateExcluding
        )
        guard let transactions else {
            throw BudgetCalculationFailure.missingData("CHECKINGACCOUNT_V1 unreadable")
        }
        // Splits: only rows belonging to in-window transactions (chunked
        // TRANSID IN query, no N+1). Out-of-window split rows were never
        // referenced by the attribution loop before either, so results are
        // identical.
        let transIds: [Int64] = transactions.map { Int64($0.id.value) }
        let allSplits: [TransactionSplitData]?
        allSplits = TransactionSplitRepository(db: db).load(transIds: transIds)
        let splitsByTransId = Dictionary(
            grouping: allSplits ?? [],
            by: { $0.transId.value }
        )
        // Desktop D6 parity: stock/asset TRANSLINK rows leave category actuals
        // entirely (split parents included). Only typed links count; bogus
        // LINKTYPE values fall back to RefType.transaction and stay ordinary.
        let investmentIds = Set(
            (TransactionLinkRepository(db: db).load() ?? [])
                .filter { TransactionLinkData.refTypes.contains($0.refType) }
                .map(\.transId)
        )
        let accounts: [AccountData]?
        accounts = AccountRepository(db: db).select(from: AccountRepository.table)
        guard let accounts else {
            throw BudgetCalculationFailure.missingData("ACCOUNTLIST_V1 unreadable")
        }
        let accountById = Dictionary(
            uniqueKeysWithValues: accounts.map { ($0.id.value, $0) }
        )

        var actualByCategory: [Int: Double] = [:]
        for trx in transactions {
            // PR6.1: stop an obsolete calculation early instead of finishing
            // attribution over the whole window. No-op outside a task context
            // (direct synchronous `compute` callers in tests are unaffected).
            try Task.checkCancellation()
            guard range.contains(dateString: trx.transDate.string) else { continue }
            // Resolve the account currency explicitly. Desktop returns 1.0 only
            // for the base currency or the -1 sentinel (CurrencyHistoryModel.cpp:
            // 103-108); an unresolvable account/currency is broken data and must
            // fail loudly instead of silently computing at rate 1.0.
            guard let account = accountById[trx.accountId.value] else {
                throw BudgetCalculationFailure.missingData(
                    "account #\(trx.accountId.value) not found for transaction #\(trx.id.value)"
                )
            }
            let currencyId = account.currencyId.value
            guard currencyId > 0 else {
                throw BudgetCalculationFailure.missingData(
                    "account '#\(account.name)' has no valid currency (CURRENCYID #\(currencyId))"
                )
            }
            guard currencyContext.isKnown(currencyId: currencyId) else {
                throw BudgetCalculationFailure.missingData(
                    "currency #\(currencyId) not found in CURRENCYFORMATS_V1 " +
                    "(account '#\(account.name)')"
                )
            }
            if currencyContext.requiresUnsupportedHistory(currencyId: currencyId) {
                let name = currencyName(currencyId, db: db)
                throw BudgetCalculationFailure.unsupportedCurrencyHistory(currencies: [name])
            }
            let rate = currencyContext.rate(currencyId: currencyId)
            for attribution in BudgetTransactionAttributor.attribute(
                trx,
                splits: splitsByTransId[trx.id.value] ?? [],
                rate: rate,
                investmentIds: investmentIds
            ) {
                actualByCategory[attribution.categoryId, default: 0] += attribution.amount
            }
        }

        // 7. Rollups: subtree totals per category (Desktop display rows).
        let plannedRollup = BudgetCategoryRollup.subtreeTotals(
            direct: plannedByCategory, parentById: parentById
        )
        let actualRollup = BudgetCategoryRollup.subtreeTotals(
            direct: actualByCategory, parentById: parentById
        )

        // 8. Categories to report: every category with a budget entry (even a
        //    zero planned amount, mirroring Desktop's zero-initialized map),
        //    plus categories with non-zero actuals, plus all their ancestors
        //    (Desktop shows parent rows for context).
        var reportable: Set<Int> = Set(plannedByCategory.keys)
        for (id, value) in actualByCategory where value != 0 { reportable.insert(id) }
        var display: Set<Int> = reportable
        for id in reportable {
            for ancestor in BudgetCategoryRollup.ancestors(of: id, parentById: parentById) {
                display.insert(ancestor)
            }
        }

        // 9. Bucketing per Desktop rules (BudgetPanel.cpp:390-394):
        //    planned < 0 -> expense section; planned >= 0 -> income section.
        //    Totals follow Desktop's totals row: planned bucketed by planned
        //    sign, actual bucketed by actual sign (direct amounts only).
        var expenseRows: [BudgetCategoryProgress] = []
        var incomeRows: [BudgetCategoryProgress] = []
        for id in display.sorted(by: {
            (nameById[$0] ?? "") < (nameById[$1] ?? "")
        }) {
            let planned = plannedRollup[id] ?? 0
            let actual = actualRollup[id] ?? 0
            let row = BudgetCategoryProgress(
                id: DataId(id),
                planned: planned,
                actual: actual,
                status: progressStatus(planned: planned, actual: actual)
            )
            if planned < 0 {
                expenseRows.append(row)
            } else {
                incomeRows.append(row)
            }
        }

        let expensePlannedTotal = plannedByCategory.values.filter { $0 < 0 }.reduce(0, +)
        let incomePlannedTotal = plannedByCategory.values.filter { $0 >= 0 }.reduce(0, +)
        let expenseActualTotal = actualByCategory.values.filter { $0 < 0 }.reduce(0, +)
        let incomeActualTotal = actualByCategory.values.filter { $0 >= 0 }.reduce(0, +)

        return BudgetCalculation(
            periodId: DataId(periodId),
            periodName: periodName,
            expense: BudgetFlowProgress(
                planned: expensePlannedTotal,
                actual: expenseActualTotal,
                categories: expenseRows
            ),
            income: BudgetFlowProgress(
                planned: incomePlannedTotal,
                actual: incomeActualTotal,
                categories: incomeRows
            ),
            directPlanned: Dictionary(
                uniqueKeysWithValues: plannedByCategory.map { (DataId($0.key), $0.value) }
            ),
            directActual: Dictionary(
                uniqueKeysWithValues: actualByCategory.map { (DataId($0.key), $0.value) }
            )
        )
    }

    // MARK: - Loaders (private)

    private nonisolated static func loadCurrencyContext(db: Connection) throws -> BudgetCurrencyContext {
        let infotable = InfotableRepository(db: db)
        let baseCurrencyId = infotable.getValue(
            for: "BASECURRENCYID", default: -1
        ) ?? -1
        let rawUseHistory = infotable.getValue(for: "USECURRENCYHISTORY", as: String.self)
        // Desktop default: USECURRENCYHISTORY = true (PrefModel.cpp:268-270)
        let useCurrencyHistory = BudgetCurrencyContext.parseInfoBool(
            rawUseHistory, defaultValue: true
        )

        var baseConvRates: [Int: Double] = [:]
        let currencies: [CurrencyData]?
        currencies = CurrencyRepository(db: db).select(from: CurrencyRepository.table)
        for currency in currencies ?? [] {
            baseConvRates[currency.id.value] = currency.baseConvRate
        }

        var historyRowCounts: [Int: Int] = [:]
        let historyRows: [CurrencyHistoryData]?
        historyRows = CurrencyHistoryRepository(db: db).select(from: CurrencyHistoryRepository.table)
        for history in historyRows ?? [] {
            historyRowCounts[history.currencyId.value, default: 0] += 1
        }

        return BudgetCurrencyContext(
            baseCurrencyId: baseCurrencyId,
            useCurrencyHistory: useCurrencyHistory,
            baseConvRates: baseConvRates,
            historyRowCounts: historyRowCounts
        )
    }

    private nonisolated static func currencyName(_ currencyId: Int, db: Connection) -> String {
        let matches: [CurrencyData]?
        matches = CurrencyRepository(db: db)
            .select(from: CurrencyRepository.table.filter(
                CurrencyRepository.col_id == Int64(currencyId)
            ))
        if let currency = matches?.first {
            return currency.name
        }
        return "currency #\(currencyId)"
    }

    // MARK: - Progress status (iOS presentation heuristic, NOT Desktop semantics)

    /// Desktop has no progress-status concept. This is an iOS-only heuristic
    /// for the existing `BudgetProgressStatus` presentation type:
    /// - planned == 0: nothing tracked; overspending (negative actual) reads
    ///   as over, otherwise on track;
    /// - same-sign ratio actual/planned >= 1.0 -> over; >= 0.9 -> nearLimit;
    ///   anything else (including opposite signs) -> onTrack.
    nonisolated private static func progressStatus(planned: Double, actual: Double) -> BudgetProgressStatus {
        if planned == 0 {
            return actual < 0 ? .over : .onTrack
        }
        let ratio = actual / planned
        if ratio >= 1.0 { return .over }
        if ratio >= 0.9 { return .nearLimit }
        return .onTrack
    }
}
