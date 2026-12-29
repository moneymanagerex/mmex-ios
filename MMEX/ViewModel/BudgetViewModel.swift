//
//  BudgetViewModel.swift
//  MMEX
//
//  PR-UI1: Budget Overview presentation layer.
//
//  IMPORTANT: this file intentionally contains NO budget calculation logic.
//  Planned / actual / remaining figures must come from a Desktop-compatible
//  BudgetCalculator (Phase 0 PR3/PR4) injected via `BudgetCalculating`.
//  Until such an implementation exists, views render an explicit
//  "unavailable" state and only display budget entries as configuration data.
//

import Foundation
import SwiftUI
@preconcurrency import SQLite

// MARK: - Presentation interface for the future BudgetCalculator

/// Progress status derived from *verified* calculation data only.
enum BudgetProgressStatus: Equatable {
    case onTrack
    case nearLimit
    case over
}

/// Progress for a single category within a budget period.
/// All amounts are in the database base currency; magnitudes are non-negative.
struct BudgetCategoryProgress: Identifiable, Equatable {
    let id: DataId            // CATEGORY_V1.CATEGID
    let planned: Double
    let actual: Double
    let status: BudgetProgressStatus

    var remaining: Double { planned - actual }
}

/// Progress for one flow direction (expense or income) within a period.
struct BudgetFlowProgress: Equatable {
    let planned: Double
    let actual: Double
    let categories: [BudgetCategoryProgress]

    var remaining: Double { planned - actual }
}

/// Desktop-compatible budget calculation result for one budget period.
struct BudgetCalculation: Equatable {
    let periodId: DataId
    let periodName: String
    let expense: BudgetFlowProgress
    let income: BudgetFlowProgress
    /// Per-category DIRECT planned amounts (own budget entries with the
    /// Desktop multiplier applied; no rollup). Parent rows inside
    /// `expense`/`income` show subtree totals; these maps keep each
    /// category's own amount so callers can tell own funding from inherited
    /// rollup (and so golden fixtures can verify both).
    var directPlanned: [DataId: Double] = [:]
    /// Per-category DIRECT actual amounts (signed transaction/split
    /// attribution in base currency; no rollup).
    var directActual: [DataId: Double] = [:]
}

// MARK: - Presentation magnitudes (display convention only — no calculation)
//
// Budget v1 display convention:
// - Amounts are shown as positive magnitudes; the Expense/Income section
//   label carries the direction. Native DB signs are never shown as-is.
// - Remaining = planned magnitude − actual magnitude. Negative means the
//   plan is exceeded: overspending for Expense, over-delivery for Income.
// - Refunds naturally reduce expense spending because `actual` is the net
//   signed attribution sum from the calculator.

extension BudgetFlowProgress {
    var plannedMagnitude: Double { abs(planned) }
    var actualMagnitude: Double { abs(actual) }
    var remainingMagnitude: Double { plannedMagnitude - actualMagnitude }
}

extension BudgetCategoryProgress {
    var plannedMagnitude: Double { abs(planned) }

    /// Direction-aware actual display mapping (presentation only).
    ///
    /// A tracked row's magnitude shows consumption in the row's OWN budget
    /// direction (the sign of `planned`), mirroring Desktop's sign-bucketed
    /// totals row (BudgetPanel.cpp:390-394, replicated by the calculator):
    /// - planned < 0 (expense): only a negative net actual is spending. A
    ///   positive net actual (refunds exceeding spending) displays as 0 here;
    ///   it is accounted in the Income flow totals instead — never as expense.
    /// - planned > 0 (income): symmetric. A net negative actual (withdrawals /
    ///   adjustments exceeding income) is never displayed as positive income.
    /// - planned == 0: untracked activity row; show the raw magnitude.
    var actualMagnitude: Double {
        Self.displayActualMagnitude(planned: planned, actual: actual)
    }

    var remainingMagnitude: Double { plannedMagnitude - actualMagnitude }

    /// Shared mapping so callers rendering own/direct amounts (which carry
    /// their own planned sign) stay consistent with row display.
    static func displayActualMagnitude(planned: Double, actual: Double) -> Double {
        if planned == 0 { return abs(actual) }
        return planned < 0 ? max(-actual, 0) : max(actual, 0)
    }
}

/// On-screen availability of calculated budget progress.
/// `.unavailable` means no Desktop-compatible calculation engine is wired up;
/// views must render an unavailable state instead of inventing figures.
enum BudgetCalculationAvailability: Equatable {
    case unavailable
    case loading
    case ready(BudgetCalculation)
    case noData(periodName: String)
    /// The calculator explicitly refuses this scope (e.g. currency-history
    /// conversion required). Never render figures for this state.
    case unsupported(reason: String)
    /// Missing data or an unexpected calculation failure. Never render zeros.
    case failed(reason: String)
}

/// Structured failures surfaced by a `BudgetCalculating` implementation.
/// These distinguish deliberate refusals from unexpected errors so the UI can
/// explain *why* no figures are shown, instead of falling back to silent zeros.
enum BudgetCalculationFailure: Error, Equatable {
    /// Period name is not a canonical Desktop `yyyy` / `yyyy-MM` name.
    case invalidPeriod(String)
    /// Desktop would require dated currency-history rates, which v1 does not
    /// implement. `currencies` are display names affected.
    case unsupportedCurrencyHistory(currencies: [String])
    /// Required rows (period, categories, transactions) are missing/unreadable.
    case missingData(String)
    /// More than one budget entry exists for the same (BUDGETYEARID, CATEGID).
    /// The schema has no uniqueness constraint, so refusing beats picking an
    /// arbitrary row. `categories` are the affected category ids.
    case duplicateBudgetEntries(categories: [Int])
}

/// Presentation-facing calculation interface, implemented by the
/// Desktop-compatible `BudgetCalculator` (PR3).
/// Throwing failures are modeled by `BudgetCalculationFailure`.
@MainActor
protocol BudgetCalculating: AnyObject {
    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation?
}

// MARK: - Category subtree helpers (presentation of the native hierarchy)

extension CategoryListTree {
    /// Direct child category ids of `id`, preserving tree order.
    func directChildrenIds(of id: DataId) -> [DataId] {
        childrenById[id] ?? []
    }

    /// All descendant category ids of `id` (excluding itself), pre-order.
    func descendantIds(of id: DataId) -> [DataId] {
        guard let index = indexById[id] else { return [] }
        let next = order[index].next
        guard index + 1 < next else { return [] }
        return Array(order[(index + 1) ..< next].map { $0.dataId })
    }

    /// `id` plus all of its descendants.
    func subtreeIds(underId id: DataId) -> Set<DataId> {
        var ids = descendantIds(of: id)
        ids.append(id)
        return Set(ids)
    }
}

// MARK: - Budget page view model

@MainActor
final class BudgetViewModel: ObservableObject {

    // MARK: Configuration data (mirrors ViewModel caches; no derived figures)

    /// Budget periods, in repository name order (ascending by name).
    @Published private(set) var periods: [BudgetPeriodData] = []
    /// Budget entries grouped by BUDGETYEARID.
    @Published private(set) var entriesByPeriod: [DataId: [BudgetData]] = [:]
    @Published private(set) var selectedPeriodId: DataId?

    // MARK: Calculation slot (filled by a future BudgetCalculator)

    @Published var calculator: (any BudgetCalculating)? {
        didSet { reloadCalculation() }
    }
    @Published private(set) var calculationAvailability: BudgetCalculationAvailability = .unavailable

    // MARK: Related transactions for category detail

    @Published private(set) var relatedTransactions: [TransactionData] = []
    @Published private(set) var isLoadingRelatedTransactions = false

    // MARK: Data sync

    /// Pull configuration data out of the app-wide `ViewModel` caches.
    /// Call after `await vm.loadBudgetList(pref)` (or `loadInsightsList`).
    func sync(with vm: ViewModel) {
        guard
            let periodData  = vm.budgetPeriodList.data.readyValue,
            let periodOrder = vm.budgetPeriodList.order.readyValue
        else { return }
        var entries: [DataId: [BudgetData]] = [:]
        if
            let budgetData  = vm.budgetList.data.readyValue,
            let budgetOrder = vm.budgetList.order.readyValue
        {
            for id in budgetOrder {
                guard let budget = budgetData[id] else { continue }
                entries[budget.periodId, default: []].append(budget)
            }
        }
        applyConfiguration(periods: periodOrder.compactMap { periodData[$0] }, entries: entries)
    }

    /// Pure configuration update (also used by tests).
    ///
    /// PR6.1 change-aware sync: repository reloads create new instances with
    /// equal values, and both a view's `.task` and its `.onChange` handlers
    /// can call `sync` for the same loaded state. Re-applying identical
    /// configuration must not publish state, flip the slot to `.loading`, or
    /// re-run a full calculation. When any effective input (periods, entries,
    /// or the resulting selection) changes, behavior is exactly as before.
    func applyConfiguration(periods: [BudgetPeriodData], entries: [DataId: [BudgetData]]) {
        // Keep the current selection while it still exists; otherwise select
        // the most recent period (last in name order). No date parsing here:
        // period-name semantics belong to the calculator, not to this PR.
        let newSelection: DataId?
        if let selectedPeriodId,
           periods.contains(where: { $0.id == selectedPeriodId }) {
            newSelection = selectedPeriodId
        } else {
            newSelection = periods.last?.id
        }
        let configurationUnchanged =
            periods == self.periods && entries == self.entriesByPeriod
        let selectionUnchanged = newSelection == self.selectedPeriodId
        guard !(configurationUnchanged && selectionUnchanged) else { return }
        self.periods = periods
        self.entriesByPeriod = entries
        self.selectedPeriodId = newSelection
        reloadCalculation()
    }

    func select(periodId: DataId) {
        guard selectedPeriodId != periodId,
              periods.contains(where: { $0.id == periodId })
        else { return }
        selectedPeriodId = periodId
        reloadCalculation()
    }

    var selectedPeriod: BudgetPeriodData? {
        periods.first(where: { $0.id == selectedPeriodId })
    }

    /// Periods newest-first, for the selector.
    var periodsReversed: [BudgetPeriodData] { periods.reversed() }

    /// Entries for a period, split by native MMEX sign semantics
    /// (negative AMOUNT = expense / outflow, non-negative = income / inflow).
    func entries(for periodId: DataId?) -> (expense: [BudgetData], income: [BudgetData]) {
        guard let periodId, let entries = entriesByPeriod[periodId] else {
            return ([], [])
        }
        var expense: [BudgetData] = []
        var income: [BudgetData] = []
        for entry in entries {
            if entry.flow < 0 { expense.append(entry) } else { income.append(entry) }
        }
        return (expense, income)
    }

    /// The single budget entry for a (period, category) pair, if any.
    func entry(periodId: DataId, categoryId: DataId) -> BudgetData? {
        entriesByPeriod[periodId]?.first(where: { $0.categoryId == categoryId })
    }

    // MARK: Calculator wiring

    /// Wire a calculator without duplicating database connections: production
    /// wiring passes the app's shared `ViewModel.db` connection; tests (and
    /// previews) pass a mock via `override`. An already-set calculator is
    /// never replaced by a production instance.
    func attachCalculator(db: Connection?, override: (any BudgetCalculating)? = nil) {
        if let override {
            calculator = override
            return
        }
        if calculator == nil, let db {
            calculator = BudgetCalculator(db: db)
        }
    }

    // MARK: Calculation slot handling

    private var calculationTask: Task<Void, Never>?

    private func reloadCalculation() {
        calculationTask?.cancel()
        guard let calculator else {
            calculationAvailability = .unavailable
            return
        }
        guard let period = selectedPeriod else {
            calculationAvailability = .noData(periodName: "")
            return
        }
        calculationAvailability = .loading
        calculationTask = Task { [weak self] in
            do {
                let result = try await calculator.calculation(
                    for: period.id, periodName: period.name
                )
                guard !Task.isCancelled, let self else { return }
                self.calculationAvailability = result.map { BudgetCalculationAvailability.ready($0) }
                    ?? .noData(periodName: period.name)
            } catch let failure as BudgetCalculationFailure {
                guard !Task.isCancelled, let self else { return }
                switch failure {
                case .invalidPeriod(let name):
                    self.calculationAvailability = .failed(
                        reason: "Unsupported budget period '\(name)'."
                    )
                case .unsupportedCurrencyHistory(let currencies):
                    self.calculationAvailability = .unsupported(
                        reason: "Budget cannot be calculated accurately: historical " +
                            "exchange rates are required for " +
                            "\(currencies.joined(separator: ", ")) but are not " +
                            "supported yet."
                    )
                case .missingData(let detail):
                    self.calculationAvailability = .failed(reason: detail)
                case .duplicateBudgetEntries(let categories):
                    self.calculationAvailability = .failed(
                        reason: "Duplicate budget entries for categories \(categories.map(String.init).joined(separator: ", "))."
                    )
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.calculationAvailability = .failed(reason: error.localizedDescription)
            }
        }
    }

    // MARK: Related transactions (category detail listing only — no math)

    /// List transactions related to a set of categories for the detail screen.
    /// A transaction belongs to the list when its own CATEGID is in the set
    /// OR any of its split rows lands in the set (a split parent's CATEGID
    /// may be unset or point elsewhere). Each transaction appears exactly
    /// once — split rows are never double-counted with their parent. This is
    /// listing hygiene only: no amounts are computed here.
    func loadRelatedTransactions(categoryIds: Set<DataId>, from db: SQLite.Connection?) async {
        isLoadingRelatedTransactions = true
        let loaded: ([TransactionData], [TransactionSplitData]) =
            await Task.detached(priority: .userInitiated) {
                guard let db else { return (transactions: [], splits: []) }
                let transactions: [TransactionData] = TransactionRepository(db).load() ?? []
                let splits: [TransactionSplitData] = TransactionSplitRepository(db)
                    .select(from: TransactionSplitRepository.table) ?? []
                return (transactions, splits)
            }.value
        guard !Task.isCancelled else { return }
        let splitCategoriesByTransId = Dictionary(
            grouping: loaded.1,
            by: { $0.transId.value }
        )
        relatedTransactions = loaded.0
            .filter { trx in
                // list hygiene only: hide voided/deleted rows (no budget math)
                guard trx.status != .void, trx.deletedTime.string.isEmpty else { return false }
                if categoryIds.contains(trx.categId) { return true }
                return splitCategoriesByTransId[trx.id.value]?.contains {
                    categoryIds.contains($0.categId)
                } ?? false
            }
        isLoadingRelatedTransactions = false
    }
}
