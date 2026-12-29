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
}