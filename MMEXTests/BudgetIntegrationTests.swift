//
//  BudgetIntegrationTests.swift
//  MMEXTests
//
//  PR4 + PR5 integration tests: production BudgetCalculator wired through
//  `BudgetViewModel` (the same seam the production views use), presentation
//  magnitude/remaining conventions, error states, and CRUD refresh.
//
//  Calculation correctness itself is NOT re-tested here: expected values come
//  from the Golden Fixtures (PR2) or are asserted as presentation mappings
//  (magnitudes) of calculator output. No budget algorithm is duplicated.
//

import XCTest
import SQLite
@testable import MMEX

// MARK: - Stubs for error-state tests

@MainActor
final class ThrowingBudgetCalculator: BudgetCalculating {
    let failure: any Error
    init(failure: any Error) { self.failure = failure }
    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation? {
        throw failure
    }
}

@MainActor
final class FixedBudgetCalculator: BudgetCalculating {
    let result: BudgetCalculation?
    init(result: BudgetCalculation?) { self.result = result }
    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation? {
        result
    }
}

// MARK: - PR6.1 stubs: invocation counting and gating

/// Counts calculation invocations so tests can observe redundant work.
@MainActor
final class CountingBudgetCalculator: BudgetCalculating {
    private(set) var invocationCount = 0
    private(set) var requestedPeriodIds: [DataId] = []
    let result: BudgetCalculation?
    init(result: BudgetCalculation? = nil) { self.result = result }
    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation? {
        invocationCount += 1
        requestedPeriodIds.append(periodId)
        return result
    }
}

/// First invocation blocks until `releaseFirstCall()` and ignores
/// cancellation afterwards, so a test can prove an obsolete calculation
/// returning late cannot overwrite a newer result.
@MainActor
final class GatedBudgetCalculator: BudgetCalculating {
    private(set) var invocationCount = 0
    private var firstCallGate: CheckedContinuation<Void, Never>?
    private let results: [BudgetCalculation]
    init(results: [BudgetCalculation]) { self.results = results }
    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation? {
        let index = invocationCount
        invocationCount += 1
        if index == 0 {
            // Deliberately NOT checking cancellation: the stale calculation
            // must still produce its result late.
            await withCheckedContinuation { continuation in
                firstCallGate = continuation
            }
        }
        return results[min(index, results.count - 1)]
    }
    /// Blocks until the first calculation has actually started.
    func waitUntilFirstCallStarted() async {
        while firstCallGate == nil {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    func releaseFirstCall() {
        firstCallGate?.resume()
        firstCallGate = nil
    }
}

// MARK: - Tests

@MainActor
final class BudgetIntegrationTests: XCTestCase {

    private let tolerance = 1e-9

    // MARK: Helpers

    private func makeDatabase(_ fixture: BudgetFixture) throws -> Connection {
        let db = try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
        try BudgetFixtureDatabase.seed(fixture, db: db)
        return db
    }

    private func makeViewModel(
        period: BudgetFixturePeriod,
        calculator: any BudgetCalculating
    ) -> BudgetViewModel {
        let vm = BudgetViewModel()
        vm.calculator = calculator
        vm.applyConfiguration(
            periods: [BudgetPeriodData(id: DataId(period.id), name: period.name)],
            entries: [:]
        )
        return vm
    }

    /// Waits for the VM's async calculation task to settle (anything but
    /// `.loading`).
    private func settledAvailability(_ vm: BudgetViewModel) async -> BudgetCalculationAvailability {
        for _ in 0..<200 {
            if vm.calculationAvailability != .loading {
                return vm.calculationAvailability
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return vm.calculationAvailability
    }

    private func row(
        _ calculation: BudgetCalculation,
        categoryId: Int
    ) -> BudgetCategoryProgress? {
        calculation.expense.categories.first { $0.id == DataId(categoryId) }
            ?? calculation.income.categories.first { $0.id == DataId(categoryId) }
    }

    // MARK: 1. Production calculator injection

    func testProductionCalculatorInjectionProducesReadyCalculation() async throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        let availability = await settledAvailability(vm)
        guard case .ready(let calculation) = availability else {
            return XCTFail("expected .ready with production calculator, got \(availability)")
        }
        // Golden value from the fixture's own expected metadata (no duplicated
        // algorithm): direct planned for 900 on the year period.
        let expectedPlanned = try XCTUnwrap((fixture.expected.plannedYear ?? [:])["900"])
        XCTAssertEqual(
            calculation.directPlanned[DataId(900)] ?? 0,
            expectedPlanned,
            accuracy: tolerance
        )
    }

    // MARK: 2. Budget Overview displaying calculated values

    func testBudgetOverviewDisplaysCalculatedValues() async throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let calculation) = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        let expectedActual = try XCTUnwrap((fixture.expected.actual ?? [:])["900"])
        XCTAssertEqual(calculation.expense.actual, expectedActual, accuracy: tolerance)
        XCTAssertEqual(calculation.periodName, fixture.period.name)
        XCTAssertEqual(calculation.periodId, DataId(fixture.period.id))
    }

    // MARK: 3. Expense and income presentation signs

    func testExpenseAndIncomePresentationSigns() {
        // Native signs (expense negative) are mapped to positive magnitudes;
        // direction lives in the section label, never in a raw negative figure.
        let expense = BudgetFlowProgress(
            planned: -450, actual: -500,
            categories: [BudgetCategoryProgress(id: 10, planned: -450, actual: -500, status: .over)]
        )
        let income = BudgetFlowProgress(
            planned: 1200, actual: 1200, categories: []
        )
        XCTAssertEqual(expense.plannedMagnitude, 450)
        XCTAssertEqual(expense.actualMagnitude, 500)
        XCTAssertEqual(income.plannedMagnitude, 1200)
        XCTAssertEqual(income.actualMagnitude, 1200)
        let category = expense.categories[0]
        XCTAssertEqual(category.plannedMagnitude, 450)
        XCTAssertEqual(category.actualMagnitude, 500)
    }

    // MARK: 4. Expense remaining calculation

    func testExpenseRemainingCalculation() {
        // Remaining = planned magnitude − actual spending magnitude.
        let over = BudgetFlowProgress(planned: -450, actual: -500, categories: [])
        XCTAssertEqual(over.remainingMagnitude, -50, accuracy: tolerance) // overspent
        let under = BudgetFlowProgress(planned: -450, actual: -300, categories: [])
        XCTAssertEqual(under.remainingMagnitude, 150, accuracy: tolerance) // room left
        // Refunds reduce spending: net actual −300 includes a refund.
        let withRefund = BudgetFlowProgress(planned: -450, actual: -300, categories: [])
        XCTAssertEqual(withRefund.remainingMagnitude, 150, accuracy: tolerance)
    }

    // MARK: 5. Income remaining calculation

    func testIncomeRemainingCalculation() {
        let partial = BudgetFlowProgress(planned: 1200, actual: 800, categories: [])
        XCTAssertEqual(partial.remainingMagnitude, 400, accuracy: tolerance)
        let exceeded = BudgetFlowProgress(planned: 1200, actual: 1300, categories: [])
        XCTAssertEqual(exceeded.remainingMagnitude, -100, accuracy: tolerance)
    }

    // MARK: 6. Category subtree presentation

    func testCategorySubtreePresentation() async throws {
        // P0-7: parent 900 with children 901/902; the parent row carries the
        // subtree rollup while children carry their own totals.
        let fixture = try BudgetFixtureStore.load(id: "P0-7", bundle: Bundle(for: Self.self))
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let calculation) = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        let expectedRollup = try XCTUnwrap(fixture.expected.rollups?["900"])
        let parent = try XCTUnwrap(row(calculation, categoryId: 900))
        XCTAssertEqual(parent.planned, expectedRollup.planned, accuracy: tolerance)
        XCTAssertEqual(parent.actual, expectedRollup.actual, accuracy: tolerance)
        let child = try XCTUnwrap(row(calculation, categoryId: 902))
        let expectedChildActual = try XCTUnwrap((fixture.expected.actual ?? [:])["902"])
        XCTAssertEqual(child.actual, expectedChildActual, accuracy: tolerance)
        // Own (direct) amount stays distinct from the inherited rollup.
        let childPlanned = try XCTUnwrap(calculation.directPlanned[DataId(901)])
        XCTAssertEqual(childPlanned, -1200, accuracy: tolerance)
        XCTAssertNil(calculation.directPlanned[DataId(900)])
    }

    // MARK: 7. No budget configured state

    func testNoBudgetConfiguredState() async throws {
        let db = try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
        let vm = BudgetViewModel()
        vm.attachCalculator(db: db)
        vm.applyConfiguration(periods: [], entries: [:])
        XCTAssertNil(vm.selectedPeriodId)
        let availability = await settledAvailability(vm)
        guard case .noData = availability else {
            return XCTFail("expected .noData with no periods, got \(availability)")
        }
    }

    // MARK: 8. Unsupported currency history state

    func testUnsupportedCurrencyHistoryState() async throws {
        let vm = BudgetViewModel()
        vm.calculator = ThrowingBudgetCalculator(
            failure: BudgetCalculationFailure.unsupportedCurrencyHistory(currencies: ["EUR"])
        )
        vm.applyConfiguration(
            periods: [BudgetPeriodData(id: 1, name: "2025")],
            entries: [:]
        )
        let availability = await settledAvailability(vm)
        guard case .unsupported(let reason) = availability else {
            return XCTFail("expected .unsupported, got \(availability)")
        }
        XCTAssertTrue(
            reason.localizedCaseInsensitiveContains("historical exchange rates"),
            "reason should explain historical rates are unsupported: \(reason)"
        )
        XCTAssertTrue(reason.contains("EUR"))
    }

    // MARK: 9. Duplicate budget entries error state

    func testDuplicateBudgetEntriesErrorState() async throws {
        let db = try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
        try db.execute("INSERT INTO BUDGETYEAR_V1 (BUDGETYEARID, BUDGETYEARNAME) VALUES (1, '2025')")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (900, 'Groceries', 1, -1)")
        try db.execute("""
            INSERT INTO BUDGETTABLE_V1 (BUDGETENTRYID, BUDGETYEARID, CATEGID, PERIOD, AMOUNT, NOTES, ACTIVE)
            VALUES (1, 1, 900, 'Monthly', -100, '', 1), (2, 1, 900, 'Weekly', -25, '', 1)
            """)
        let vm = makeViewModel(
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            calculator: BudgetCalculator(db: db)
        )
        let availability = await settledAvailability(vm)
        guard case .failed(let reason) = availability else {
            return XCTFail("expected .failed for duplicate entries, got \(availability)")
        }
        XCTAssertTrue(reason.localizedCaseInsensitiveContains("duplicate"), reason)
    }

    // MARK: 10. Budget CRUD returning to a refreshed Overview

    func testCrudRefreshUpdatesOverview() async throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let before) = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        XCTAssertNil(before.directPlanned[DataId(901)])

        // Simulate the CRUD flow: create a new budget entry through the
        // repository (the same path BudgetFormView uses), then re-sync the
        // presentation layer exactly like BudgetView.onChange does after
        // reloadBudget -> loadBudgetList.
        var newEntry = BudgetData(
            periodId: DataId(fixture.period.id),
            categoryId: DataId(901),
            frequency: .monthly,
            flow: -50,
            active: true
        )
        let repo = BudgetRepository(db: db)
        XCTAssertTrue(repo.insert(&newEntry))

        let stored: [BudgetData]? = repo.select(
            from: BudgetRepository.table.filter(
                BudgetRepository.col_yearId == Int64(fixture.period.id)
            )
        )
        vm.applyConfiguration(
            periods: [BudgetPeriodData(id: DataId(fixture.period.id), name: fixture.period.name)],
            entries: [DataId(fixture.period.id): stored ?? []]
        )
        guard case .ready(let after) = await settledAvailability(vm) else {
            return XCTFail("expected .ready after CRUD refresh")
        }
        let newPlanned = try XCTUnwrap(after.directPlanned[DataId(901)])
        XCTAssertEqual(newPlanned, -600, accuracy: tolerance)
        // Original entry survived the refresh.
        let oldPlanned = try XCTUnwrap(after.directPlanned[DataId(900)])
        XCTAssertEqual(
            oldPlanned,
            try XCTUnwrap((fixture.expected.plannedYear ?? [:])["900"]),
            accuracy: tolerance
        )
    }

    // MARK: 11. Overview card summary wiring

    func testOverviewCardCalculatorWiring() async throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        let db = try makeDatabase(fixture)

        // Production path: attachCalculator(db:) constructs BudgetCalculator
        // against the shared connection (no override).
        let vm = BudgetViewModel()
        vm.attachCalculator(db: db)
        XCTAssertTrue(vm.calculator is BudgetCalculator, "production wiring must build BudgetCalculator")
        vm.applyConfiguration(
            periods: [BudgetPeriodData(id: DataId(fixture.period.id), name: fixture.period.name)],
            entries: [:]
        )
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready through attachCalculator(db:)")
        }

        // Test path: override wins and is never replaced by production wiring.
        let mock = FixedBudgetCalculator(result: nil)
        let vm2 = BudgetViewModel()
        vm2.attachCalculator(db: db, override: mock)
        XCTAssertTrue(vm2.calculator === mock)
        vm2.attachCalculator(db: db) // no override: existing calculator kept
        XCTAssertTrue(vm2.calculator === mock)
    }

    // MARK: 12. Missing transaction data / empty actuals

    func testMissingTransactionsEmptyActuals() async throws {
        // Budget configured, but no transactions at all: a valid empty-actuals
        // result, not a failure or a fabricated figure.
        let fixture = BudgetFixture(
            id: "integration-empty-actuals",
            priority: .p0,
            scenario: "unit-test",
            verification: .sourceVerified,
            sources: [],
            notes: nil,
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            budgets: [BudgetFixtureBudget(id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly", amount: -450, notes: nil, active: 1)],
            transactions: [],
            splits: nil,
            currencyHistory: nil,
            expected: BudgetFixtureExpectation(
                plannedYear: nil, plannedMonth: nil, actual: nil,
                rollups: nil, includedTransactionDates: nil,
                splitConservationTotal: nil
            )
        )
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let calculation) = await settledAvailability(vm) else {
            return XCTFail("expected .ready for empty actuals")
        }
        XCTAssertEqual(calculation.expense.actual, 0, accuracy: tolerance)
        XCTAssertEqual(calculation.expense.planned, -5400, accuracy: tolerance)
        let groceries = try XCTUnwrap(row(calculation, categoryId: 900))
        XCTAssertEqual(groceries.actualMagnitude, 0)
        XCTAssertEqual(groceries.remainingMagnitude, 5400, accuracy: tolerance)
    }

    // MARK: - Boundary review: net actuals crossing zero

    private func makeFixture(
        id: String,
        budgets: [BudgetFixtureBudget],
        transactions: [BudgetFixtureTransaction]
    ) -> BudgetFixture {
        BudgetFixture(
            id: id,
            priority: .p0,
            scenario: "unit-test",
            verification: .sourceVerified,
            sources: [],
            notes: nil,
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            categories: [
                BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1),
                BudgetFixtureCategory(id: 901, name: "Salary", parentId: -1)
            ],
            budgets: budgets,
            transactions: transactions,
            splits: nil,
            currencyHistory: nil,
            expected: BudgetFixtureExpectation(
                plannedYear: nil, plannedMonth: nil, actual: nil,
                rollups: nil, includedTransactionDates: nil,
                splitConservationTotal: nil
            )
        )
    }

    private func trx(
        _ id: Int,
        transcoding: String,
        amount: Double,
        categoryId: Int
    ) -> BudgetFixtureTransaction {
        BudgetFixtureTransaction(
            id: id, accountId: 1, toAccountId: nil, transcoding: transcoding,
            amount: amount, status: "", date: "2025-06-15", categoryId: categoryId,
            deletedTime: nil, followupId: nil, toAmount: nil
        )
    }

    /// Boundary case 1: refunds EXCEED spending (expense −100, refund +150 →
    /// net actual +50). The expense row must never display this as spending.
    func testExpenseRefundExceedingSpendingIsNotShownAsSpending() async throws {
        let fixture = makeFixture(
            id: "boundary-refund-exceeds",
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly",
                amount: -450, notes: nil, active: 1
            )],
            transactions: [
                trx(1, transcoding: "Withdrawal", amount: 100, categoryId: 900),
                trx(2, transcoding: "Deposit", amount: 150, categoryId: 900)
            ]
        )
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let calculation) = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        // Calculator keeps the signed net (+50); Desktop semantics unchanged.
        let netActual = try XCTUnwrap(calculation.directActual[DataId(900)])
        XCTAssertEqual(netActual, 50, accuracy: tolerance)
        let groceries = try XCTUnwrap(row(calculation, categoryId: 900))
        XCTAssertEqual(groceries.planned, -5400, accuracy: tolerance)
        XCTAssertEqual(groceries.actual, 50, accuracy: tolerance)
        // Display: a net receipt is NOT shown as positive expense spending.
        XCTAssertEqual(groceries.actualMagnitude, 0, accuracy: tolerance)
        XCTAssertEqual(groceries.remainingMagnitude, 5400, accuracy: tolerance)
        XCTAssertEqual(groceries.status, .onTrack)
        // Flow totals follow Desktop's sign bucketing: the +50 net receipt is
        // accounted in the income totals, never in the expense actual total.
        XCTAssertEqual(calculation.expense.actual, 0, accuracy: tolerance)
        XCTAssertEqual(calculation.income.actual, 50, accuracy: tolerance)
    }

    /// Boundary case 2: withdrawals EXCEED income (income +100, adjustment
    /// −150 → net actual −50). The income row must not present this as
    /// positive income.
    func testIncomeNetWithdrawalIsNotShownAsPositiveIncome() async throws {
        let fixture = makeFixture(
            id: "boundary-income-withdrawal",
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 901, period: "Monthly",
                amount: 1200, notes: nil, active: 1
            )],
            transactions: [
                trx(1, transcoding: "Deposit", amount: 100, categoryId: 901),
                trx(2, transcoding: "Withdrawal", amount: 150, categoryId: 901)
            ]
        )
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let calculation) = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        let netActual = try XCTUnwrap(calculation.directActual[DataId(901)])
        XCTAssertEqual(netActual, -50, accuracy: tolerance)
        let salary = try XCTUnwrap(row(calculation, categoryId: 901))
        XCTAssertEqual(salary.planned, 14400, accuracy: tolerance)
        XCTAssertEqual(salary.actual, -50, accuracy: tolerance)
        // Display: a net loss is NOT shown as positive income.
        XCTAssertEqual(salary.actualMagnitude, 0, accuracy: tolerance)
        XCTAssertEqual(salary.remainingMagnitude, 14400, accuracy: tolerance)
        XCTAssertEqual(salary.status, .onTrack)
        // Flow totals: the −50 net is accounted in the expense actual total.
        XCTAssertEqual(calculation.income.actual, 0, accuracy: tolerance)
        XCTAssertEqual(calculation.expense.actual, -50, accuracy: tolerance)
    }

    /// Boundary case 3: normal expense/income stay intuitive, and a partial
    /// refund reduces spending (−100 spent, +20 refunded → net −80).
    func testNormalExpenseAndIncomeMagnitudesAndPartialRefund() async throws {
        let fixture = makeFixture(
            id: "boundary-normal",
            budgets: [
                BudgetFixtureBudget(
                    id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly",
                    amount: -100, notes: nil, active: 1
                ),
                BudgetFixtureBudget(
                    id: 2, budgetYearId: 1, categoryId: 901, period: "Monthly",
                    amount: 50, notes: nil, active: 1
                )
            ],
            transactions: [
                trx(1, transcoding: "Withdrawal", amount: 100, categoryId: 900),
                trx(2, transcoding: "Deposit", amount: 20, categoryId: 900),
                trx(3, transcoding: "Deposit", amount: 50, categoryId: 901)
            ]
        )
        let db = try makeDatabase(fixture)
        let vm = makeViewModel(
            period: fixture.period,
            calculator: BudgetCalculator(db: db)
        )
        guard case .ready(let calculation) = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        let groceries = try XCTUnwrap(row(calculation, categoryId: 900))
        // Partial refund reduces spending: net −80 displays as 80 spent.
        XCTAssertEqual(groceries.actual, -80, accuracy: tolerance)
        XCTAssertEqual(groceries.actualMagnitude, 80, accuracy: tolerance)
        XCTAssertEqual(groceries.plannedMagnitude, 1200, accuracy: tolerance)
        XCTAssertEqual(groceries.remainingMagnitude, 1120, accuracy: tolerance)
        XCTAssertEqual(groceries.status, .onTrack)
        let salary = try XCTUnwrap(row(calculation, categoryId: 901))
        XCTAssertEqual(salary.actual, 50, accuracy: tolerance)
        XCTAssertEqual(salary.actualMagnitude, 50, accuracy: tolerance)
        XCTAssertEqual(salary.remainingMagnitude, 550, accuracy: tolerance)
        // Flow totals: expense actual −80, income actual +50.
        XCTAssertEqual(calculation.expense.actual, -80, accuracy: tolerance)
        XCTAssertEqual(calculation.income.actual, 50, accuracy: tolerance)
        // Flow-summary magnitudes remain intuitive and never negative.
        XCTAssertEqual(calculation.expense.actualMagnitude, 80, accuracy: tolerance)
        XCTAssertEqual(calculation.income.actualMagnitude, 50, accuracy: tolerance)
        XCTAssertGreaterThanOrEqual(calculation.expense.remainingMagnitude, 0)
        XCTAssertGreaterThanOrEqual(calculation.income.remainingMagnitude, 0)
    }

    // MARK: - PR6.1 helpers: redundant-calculation elimination

    private func stubCalculation(periodId: Int, name: String) -> BudgetCalculation {
        BudgetCalculation(
            periodId: DataId(periodId),
            periodName: name,
            expense: BudgetFlowProgress(planned: 0, actual: 0, categories: []),
            income: BudgetFlowProgress(planned: 0, actual: 0, categories: []),
            directPlanned: [:],
            directActual: [:]
        )
    }

    /// PR6.1 regression 1+3: applying an unchanged configuration (the
    /// duplicate sync a view's `.task` and `.onChange` can both deliver for
    /// the same loaded state) must not recalculate or flip to `.loading`.
    func testUnchangedConfigurationDoesNotRecalculate() async throws {
        let result = stubCalculation(periodId: 1, name: "2025")
        let calc = CountingBudgetCalculator(result: result)
        let vm = BudgetViewModel()
        vm.calculator = calc
        let periods = [BudgetPeriodData(id: DataId(1), name: "2025")]
        let entries: [DataId: [BudgetData]] = [:]

        vm.applyConfiguration(periods: periods, entries: entries)
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        XCTAssertEqual(calc.invocationCount, 1)

        // Same configuration applied again (redundant sync path):
        vm.applyConfiguration(periods: periods, entries: entries)
        // No loading-state transition for unchanged effective inputs:
        XCTAssertEqual(vm.calculationAvailability, .ready(result))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(calc.invocationCount, 1)
    }

    /// PR6.1 regression 2: a Category Detail screen syncs the same
    /// configuration the parent Budget screen already applied; that must not
    /// trigger a redundant full calculation.
    func testCategoryDetailSyncDoesNotTriggerRedundantCalculation() async throws {
        let result = stubCalculation(periodId: 1, name: "2025")
        let calc = CountingBudgetCalculator(result: result)
        let vm = BudgetViewModel()
        vm.calculator = calc
        let periods = [BudgetPeriodData(id: DataId(1), name: "2025")]
        let entry = BudgetData(
            periodId: DataId(1), categoryId: DataId(900),
            frequency: .monthly, flow: -450, active: true
        )
        let entries: [DataId: [BudgetData]] = [DataId(1): [entry]]

        vm.applyConfiguration(periods: periods, entries: entries)
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        XCTAssertEqual(calc.invocationCount, 1)

        // Simulate pushing a category detail: its `.task`/`.onChange` re-sync
        // the identical loaded configuration.
        vm.applyConfiguration(periods: periods, entries: entries)
        XCTAssertEqual(vm.calculationAvailability, .ready(result))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(calc.invocationCount, 1)
    }

    /// PR6.1 regression 4: a real budget-entry change still recalculates.
    func testChangedBudgetEntryTriggersRecalculation() async throws {
        let calc = CountingBudgetCalculator(result: stubCalculation(periodId: 1, name: "2025"))
        let vm = BudgetViewModel()
        vm.calculator = calc
        let periods = [BudgetPeriodData(id: DataId(1), name: "2025")]
        let entryV1 = BudgetData(
            periodId: DataId(1), categoryId: DataId(900),
            frequency: .monthly, flow: -450, active: true
        )
        let entryV2 = BudgetData(
            periodId: DataId(1), categoryId: DataId(900),
            frequency: .monthly, flow: -500, active: true
        )

        vm.applyConfiguration(periods: periods, entries: [DataId(1): [entryV1]])
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        XCTAssertEqual(calc.invocationCount, 1)

        vm.applyConfiguration(periods: periods, entries: [DataId(1): [entryV2]])
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready after entry change")
        }
        XCTAssertEqual(calc.invocationCount, 2)
        XCTAssertEqual(calc.requestedPeriodIds, [DataId(1), DataId(1)])
    }

    /// PR6.1 regression 5: switching periods recalculates for the new period.
    func testPeriodSwitchTriggersRecalculationForSelectedPeriod() async throws {
        let calc = CountingBudgetCalculator(result: stubCalculation(periodId: 1, name: "x"))
        let vm = BudgetViewModel()
        vm.calculator = calc
        let periods = [
            BudgetPeriodData(id: DataId(1), name: "2024"),
            BudgetPeriodData(id: DataId(2), name: "2025")
        ]

        vm.applyConfiguration(periods: periods, entries: [:])
        // Initial selection is the most recent period (2025).
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready")
        }
        XCTAssertEqual(calc.requestedPeriodIds, [DataId(2)])

        vm.select(periodId: DataId(1))
        guard case .ready = await settledAvailability(vm) else {
            return XCTFail("expected .ready after switch")
        }
        XCTAssertEqual(calc.requestedPeriodIds, [DataId(2), DataId(1)])
    }

    /// PR6.1 regression 7: an obsolete calculation returning late (even one
    /// that ignores cancellation entirely) must not overwrite a newer result.
    func testStaleCalculationCannotOverwriteNewerResult() async throws {
        let stale = stubCalculation(periodId: 2, name: "stale-result")
        let fresh = stubCalculation(periodId: 1, name: "fresh-result")
        let calc = GatedBudgetCalculator(results: [stale, fresh])
        let vm = BudgetViewModel()
        vm.calculator = calc
        let periods = [
            BudgetPeriodData(id: DataId(1), name: "2024"),
            BudgetPeriodData(id: DataId(2), name: "2025")
        ]

        // Initial selection 2025 -> first (gated) calculation starts.
        vm.applyConfiguration(periods: periods, entries: [:])
        await calc.waitUntilFirstCallStarted()
        XCTAssertEqual(calc.invocationCount, 1)

        // Switch period: the view model cancels the gated task; the mock
        // ignores cancellation but a second calculation runs immediately.
        vm.select(periodId: DataId(1))
        guard case .ready(let settled) = await settledAvailability(vm) else {
            return XCTFail("expected .ready after switch")
        }
        XCTAssertEqual(settled.periodName, "fresh-result")

        // The obsolete calculation finishes late with its stale result.
        calc.releaseFirstCall()
        try? await Task.sleep(nanoseconds: 100_000_000)
        guard case .ready(let final) = vm.calculationAvailability else {
            return XCTFail("expected .ready to survive the stale result")
        }
        XCTAssertEqual(final.periodName, "fresh-result")
        XCTAssertEqual(calc.invocationCount, 2)
    }

    // MARK: - PR6.2 helpers: SQL-side date window

    private func makeDatedFixture(
        id: String,
        periodName: String,
        budgets: [BudgetFixtureBudget],
        transactions: [BudgetFixtureTransaction],
        splits: [BudgetFixtureSplit]? = nil
    ) -> BudgetFixture {
        BudgetFixture(
            id: id,
            priority: .p0,
            scenario: "unit-test",
            verification: .sourceVerified,
            sources: [],
            notes: nil,
            period: BudgetFixturePeriod(id: 1, name: periodName),
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            categories: [
                BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1),
                BudgetFixtureCategory(id: 901, name: "Salary", parentId: -1)
            ],
            budgets: budgets,
            transactions: transactions,
            splits: splits,
            currencyHistory: nil,
            expected: BudgetFixtureExpectation(
                plannedYear: nil, plannedMonth: nil, actual: nil,
                rollups: nil, includedTransactionDates: nil,
                splitConservationTotal: nil
            )
        )
    }

    private func datedTrx(
        _ id: Int,
        date: String,
        amount: Double,
        categoryId: Int
    ) -> BudgetFixtureTransaction {
        BudgetFixtureTransaction(
            id: id, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
            amount: amount, status: "", date: date, categoryId: categoryId,
            deletedTime: nil, followupId: nil, toAmount: nil
        )
    }

    /// PR6.2 regressions 1-4: the SQL-side half-open window
    /// [startDate, day-after-endDate) matches the inclusive period window
    /// exactly: before/after days excluded, first/last day included.
    func testSqlDateWindowMatchesPeriodBoundaries() async throws {
        let fixture = makeDatedFixture(
            id: "pr62-boundaries",
            periodName: "2025-03",
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly",
                amount: -100, notes: nil, active: 1
            )],
            transactions: [
                datedTrx(1, date: "2025-02-28", amount: 10, categoryId: 900), // before
                datedTrx(2, date: "2025-03-01", amount: 20, categoryId: 900), // first day
                datedTrx(3, date: "2025-03-31", amount: 30, categoryId: 900), // last day
                datedTrx(4, date: "2025-04-01", amount: 40, categoryId: 900)  // after
            ]
        )
        let db = try makeDatabase(fixture)
        guard let calculation = try await BudgetCalculator(db: db).calculation(
            for: DataId(1), periodName: "2025-03"
        ) else {
            return XCTFail("expected a calculation for 2025-03")
        }
        // Only the two in-window transactions are attributed: −20 − 30.
        XCTAssertEqual(
            calculation.directActual[DataId(900)] ?? 0,
            -50,
            accuracy: tolerance
        )
    }

    /// PR6.2 regressions 5-6: splits of excluded transactions are not
    /// attributed; in-window splits are attributed once each (parent sign
    /// applied exactly once; parent CATEGID ignored when splits exist).
    func testSplitsOutsidePeriodAreNotAttributed() async throws {
        let fixture = makeDatedFixture(
            id: "pr62-splits",
            periodName: "2025-03",
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly",
                amount: -100, notes: nil, active: 1
            )],
            transactions: [
                // In-window withdrawal with two splits (900: −10, 901: −15).
                datedTrx(1, date: "2025-03-15", amount: 25, categoryId: 900),
                // Out-of-window withdrawal with a split (would be −15 on 901).
                datedTrx(2, date: "2025-04-15", amount: 15, categoryId: 901)
            ],
            splits: [
                BudgetFixtureSplit(id: 1, transId: 1, categoryId: 900, amount: 10, notes: nil),
                BudgetFixtureSplit(id: 2, transId: 1, categoryId: 901, amount: 15, notes: nil),
                BudgetFixtureSplit(id: 3, transId: 2, categoryId: 901, amount: 15, notes: nil)
            ]
        )
        let db = try makeDatabase(fixture)
        guard let calculation = try await BudgetCalculator(db: db).calculation(
            for: DataId(1), periodName: "2025-03"
        ) else {
            return XCTFail("expected a calculation for 2025-03")
        }
        // In-window splits attributed once each; out-of-window split ignored.
        XCTAssertEqual(calculation.directActual[DataId(900)] ?? 0, -10, accuracy: tolerance)
        XCTAssertEqual(calculation.directActual[DataId(901)] ?? 0, -15, accuracy: tolerance)
        // Split conservation: total attribution equals the in-window splits
        // (−25), never double-counting the parent transaction.
        let total = calculation.directActual.values.reduce(0, +)
        XCTAssertEqual(total, -25, accuracy: tolerance)
    }

    /// PR6.2: refunds (in-window deposits), transfers (excluded), and the
    /// yearly-period boundary all keep their pre-change semantics with the
    /// SQL-side window: the window matches the inclusive yearly range exactly.
    func testSqlWindowHandlesRefundsTransfersAndYearlyBoundary() async throws {
        let fixture = makeDatedFixture(
            id: "pr62-yearly",
            periodName: "2025",
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 900, period: "Yearly",
                amount: -200, notes: nil, active: 1
            )],
            transactions: [
                // Out of the yearly window on both sides.
                BudgetFixtureTransaction(
                    id: 1, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 50, status: "", date: "2024-12-31", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                BudgetFixtureTransaction(
                    id: 2, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 60, status: "", date: "2026-01-01", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                // In-window spending on the first and last day.
                datedTrx(3, date: "2025-01-01", amount: 20, categoryId: 900),
                datedTrx(4, date: "2025-12-31", amount: 20, categoryId: 900),
                // In-window refund (deposit) partially offsetting the spending.
                BudgetFixtureTransaction(
                    id: 5, accountId: 1, toAccountId: nil, transcoding: "Deposit",
                    amount: 5, status: "", date: "2025-06-15", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                // In-window transfer: excluded from category actuals.
                BudgetFixtureTransaction(
                    id: 6, accountId: 1, toAccountId: 1, transcoding: "Transfer",
                    amount: 30, status: "", date: "2025-06-16", categoryId: 901,
                    deletedTime: nil, followupId: nil, toAmount: 30
                )
            ]
        )
        let db = try makeDatabase(fixture)
        guard let calculation = try await BudgetCalculator(db: db).calculation(
            for: DataId(1), periodName: "2025"
        ) else {
            return XCTFail("expected a calculation for 2025")
        }
        // −20 − 20 + 5 = −35; transfers excluded; boundary years excluded.
        XCTAssertEqual(
            calculation.directActual[DataId(900)] ?? 0,
            -35,
            accuracy: tolerance
        )
        XCTAssertNil(calculation.directActual[DataId(901)])
    }

    /// PR6.2 equivalence matrix: the SQL half-open window plus the retained
    /// Swift `range.contains` guard must reproduce the old Swift-only window
    /// for timestamp formats, NULL/empty dates, and malformed values.
    ///
    /// - `2025-03-31 23:59:59` (last day, with time): included by both.
    /// - `2025-03-01 00:00:01` (first day, with time): included by both.
    /// - `2025-04-01 00:00:00` (midnight after period): excluded by both
    ///   (a longer string sharing the prefix sorts AFTER `2025-04-01`).
    /// - `2025-02-28 23:59:59` (day before period): excluded by both.
    /// - NULL and empty TRANSDATE: excluded (SQL NULL comparison / empty
    ///   string sorts before any window start; old path rejected short
    ///   strings in `dayPrefix`).
    /// - `2025-03-5` (non-zero-padded, 9 chars): the SQL predicate admits
    ///   it, but the retained Swift guard rejects it — net behavior matches
    ///   the old Swift-only exclusion.
    func testSqlWindowMatchesOldContainmentForEdgeDateFormats() async throws {
        let fixture = makeDatedFixture(
            id: "pr62-formats",
            periodName: "2025-03",
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly",
                amount: -100, notes: nil, active: 1
            )],
            transactions: [
                // Included (10 + 20 + 5 control = −35).
                BudgetFixtureTransaction(
                    id: 1, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 10, status: "", date: "2025-03-31 23:59:59", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                BudgetFixtureTransaction(
                    id: 2, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 20, status: "", date: "2025-03-01 00:00:01", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                datedTrx(3, date: "2025-03-15", amount: 5, categoryId: 900),
                // Excluded by both implementations.
                BudgetFixtureTransaction(
                    id: 4, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 40, status: "", date: "2025-04-01 00:00:00", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                BudgetFixtureTransaction(
                    id: 5, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 30, status: "", date: "2025-02-28 23:59:59", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                ),
                // Malformed: admitted by SQL, rejected by the Swift guard.
                BudgetFixtureTransaction(
                    id: 6, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                    amount: 70, status: "", date: "2025-03-5", categoryId: 900,
                    deletedTime: nil, followupId: nil, toAmount: nil
                )
            ]
        )
        let db = try makeDatabase(fixture)
        // NULL and empty TRANSDATE cannot flow through the fixture model
        // (non-optional date); seed them directly.
        for (transId, date) in [(100, nil), (101, "")] {
            try db.run(
                "INSERT INTO CHECKINGACCOUNT_V1 " +
                "(TRANSID, ACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, CATEGID, TRANSDATE) " +
                "VALUES (?, 1, 1, 'Withdrawal', 90, 900, ?)",
                Int64(transId), date
            )
        }
        guard let calculation = try await BudgetCalculator(db: db).calculation(
            for: DataId(1), periodName: "2025-03"
        ) else {
            return XCTFail("expected a calculation for 2025-03")
        }
        XCTAssertEqual(
            calculation.directActual[DataId(900)] ?? 0,
            -35,
            accuracy: tolerance
        )
    }

    /// PR6.2: the split loader returns rows for the given transaction ids in
    /// bounded chunks (above the chunk size) and handles empty/unknown ids.
    func testSplitRepositoryLoadChunksLargeIdLists() throws {
        let db = try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
        // 1,200 split rows across 1,200 distinct transactions (3 chunks).
        for splitId in 1...1200 {
            try db.run(
                "INSERT INTO SPLITTRANSACTIONS_V1 " +
                "(SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES) " +
                "VALUES (?, ?, 900, -1.5, '')",
                Int64(splitId), Int64(splitId)
            )
        }
        let repo = TransactionSplitRepository(db: db)
        let all = try XCTUnwrap(repo.load(transIds: Array(1...1200)))
        XCTAssertEqual(all.count, 1200)
        XCTAssertEqual(Set(all.map { $0.transId.value }).count, 1200)
        // Empty id list: no query, empty result.
        XCTAssertEqual(try XCTUnwrap(repo.load(transIds: [])).count, 0)
        // Unknown ids: empty result, no rows from other transactions.
        XCTAssertEqual(try XCTUnwrap(repo.load(transIds: [999_999])).count, 0)
        // Duplicate ids behave like the deduplicated list (IN semantics).
        let withDuplicates = try XCTUnwrap(repo.load(transIds: [7, 7, 7]))
        let single = try XCTUnwrap(repo.load(transIds: [7]))
        XCTAssertEqual(withDuplicates.count, single.count)
        XCTAssertEqual(withDuplicates.map { $0.id.value }, single.map { $0.id.value })
    }

    /// PR6.2 query-level verification: the transaction-window predicate is
    /// applied in SQL and SQLite's planner uses IDX_CHECKINGACCOUNT_TRANSDATE
    /// (verified via EXPLAIN QUERY PLAN on a realistically sized table).
    func testTransactionWindowQueryUsesDatePredicateAndIndex() throws {
        let db = try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
        // Seed 4,000 transactions spread over 2020-2029 so the planner has a
        // reason to prefer the TRANSDATE index for a one-month window.
        var values: [String] = []
        var seed = 12345
        func nextRand(_ bound: Int) -> Int {
            seed = (seed * 1103515245 + 12345) & 0x7fffffff
            return seed % bound
        }
        for transId in 1...4000 {
            let year = 2020 + nextRand(10)
            let month = 1 + nextRand(12)
            let day = 1 + nextRand(28)
            values.append(
                "(\(transId), 1, NULL, 1, 'Withdrawal', 10.0, '', NULL, NULL, NULL, '" +
                String(format: "%04d-%02d-%02d 12:00:00", year, month, day) +
                "', NULL, NULL, NULL, NULL)"
            )
        }
        try db.run(
            "INSERT INTO CHECKINGACCOUNT_V1 " +
            "(TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, " +
            "STATUS, TRANSACTIONNUMBER, NOTES, CATEGID, TRANSDATE, LASTUPDATEDTIME, " +
            "DELETEDTIME, FOLLOWUPID, TOTRANSAMOUNT) VALUES " +
            values.joined(separator: ",")
        )

        // The same predicate the repository applies, verbatim.
        let query = TransactionRepository.selectData(
            from: TransactionRepository.table
                .filter(TransactionRepository.col_transDate >= "2025-03-01")
                .filter(TransactionRepository.col_transDate < "2025-04-01")
        )
        let sql = query.expression.description
        XCTAssertTrue(sql.contains("\"TRANSDATE\" >="))
        XCTAssertTrue(sql.contains("\"TRANSDATE\" <"))

        var details: [String] = []
        for row in try db.prepare("EXPLAIN QUERY PLAN " + sql) {
            if let detail = row[3] as? String {
                details.append(detail)
            }
        }
        let planText = details.joined(separator: " | ")
        XCTAssertTrue(
            planText.contains("IDX_CHECKINGACCOUNT_TRANSDATE"),
            "expected the TRANSDATE index in the query plan, got: \(planText)"
        )

        // Behavior cross-check: only the in-window rows come back.
        let inWindow = try XCTUnwrap(
            TransactionRepository(db: db).load(
                transDateFrom: "2025-03-01",
                transDateBefore: "2025-04-01"
            )
        )
        let expectedCount = values.reduce(0) { count, value in
            value.contains("2025-03-") ? count + 1 : count
        }
        XCTAssertEqual(inWindow.count, expectedCount)
    }
}