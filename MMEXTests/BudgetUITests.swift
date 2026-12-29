//
//  BudgetUITests.swift
//  MMEXTests
//
//  PR-UI1 tests: Budget presentation layer (no calculation engine yet).
//  These tests verify navigation entry construction, empty/unavailable
//  states, configuration splitting, category-subtree helpers, related
//  transaction listing, and CRUD view construction.
//

import XCTest
import SQLite
@testable import MMEX

// MARK: - Test doubles

/// Test-only stand-in for the future Desktop-compatible BudgetCalculator.
/// It returns a fixed fixture; it implements no budget math.
@MainActor
final class MockBudgetCalculator: BudgetCalculating {
    var result: BudgetCalculation?

    func calculation(for periodId: DataId, periodName: String) async throws -> BudgetCalculation? {
        result
    }
}

@MainActor
final class BudgetUITests: XCTestCase {

    // MARK: Fixtures

    private func makePeriods() -> [BudgetPeriodData] {
        [
            BudgetPeriodData(id: 1, name: "2025"),
            BudgetPeriodData(id: 2, name: "2026-10"),
        ]
    }

    private func makeEntries() -> [DataId: [BudgetData]] {
        [
            DataId(2): [
                BudgetData(id: 1, periodId: 2, categoryId: 10, frequency: .monthly,
                           flow: -450, notes: "Groceries", active: true),
                BudgetData(id: 2, periodId: 2, categoryId: 11, frequency: .monthly,
                           flow: 1200, notes: "Salary", active: true),
                BudgetData(id: 3, periodId: 2, categoryId: 12, frequency: .none,
                           flow: 0, notes: "Inactive plan", active: false),
            ],
            DataId(1): [
                BudgetData(id: 4, periodId: 1, categoryId: 10, frequency: .yearly,
                           flow: -5000, active: true),
            ],
        ]
    }

    // MARK: - Presentation state when calculation data is unavailable

    @MainActor
    func testCalculationIsUnavailableByDefault() {
        let vm = BudgetViewModel()
        XCTAssertEqual(vm.calculationAvailability, .unavailable)
        XCTAssertNil(vm.selectedPeriodId)
        XCTAssertTrue(vm.periods.isEmpty)
    }

    @MainActor
    func testUnavailableStateSurvivesConfigurationSync() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())
        // No calculator injected → must stay unavailable; never fabricate figures.
        XCTAssertEqual(vm.calculationAvailability, .unavailable)
    }

    @MainActor
    func testCalculationBecomesReadyOnlyWithCalculator() async throws {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())

        let fixture = BudgetCalculation(
            periodId: 2, periodName: "2026-10",
            expense: BudgetFlowProgress(
                planned: 450, actual: 500,
                categories: [BudgetCategoryProgress(
                    id: 10, planned: 450, actual: 500, status: .over
                )]
            ),
            income: BudgetFlowProgress(planned: 1200, actual: 1200, categories: [])
        )
        let calculator = MockBudgetCalculator()
        calculator.result = fixture
        vm.calculator = calculator

        // Allow the async reload task to complete.
        for _ in 0..<100 {
            if case .ready = vm.calculationAvailability { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        guard case .ready(let calculation) = vm.calculationAvailability else {
            return XCTFail("Expected .ready after calculator injection")
        }
        XCTAssertEqual(calculation.periodId, 2)
        XCTAssertEqual(calculation.expense.remaining, -50)
        XCTAssertEqual(calculation.expense.categories.first?.status, .over)
    }

    // MARK: - Empty state

    @MainActor
    func testEmptyConfigurationSelectsNothing() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: [], entries: [:])
        XCTAssertNil(vm.selectedPeriodId)
        let (expense, income) = vm.entries(for: vm.selectedPeriodId)
        XCTAssertTrue(expense.isEmpty)
        XCTAssertTrue(income.isEmpty)
    }

    @MainActor
    func testEmptyPeriodSplitsToNoEntries() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())
        let (expense, income) = vm.entries(for: 1)
        // Period 1 exists but only has one expense entry; period 2 has all.
        XCTAssertEqual(expense.count, 1)
        XCTAssertTrue(income.isEmpty)
        let (expense2, income2) = vm.entries(for: 2)
        XCTAssertEqual(expense2.count, 1)
        XCTAssertEqual(income2.count, 2)
    }

    // MARK: - Period selection & sign semantics

    @MainActor
    func testDefaultSelectionIsMostRecentPeriod() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())
        XCTAssertEqual(vm.selectedPeriodId, 2) // "2026-10" is last in name order
        XCTAssertEqual(vm.selectedPeriod?.name, "2026-10")
    }

    @MainActor
    func testSelectPeriodRejectsUnknownPeriod() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())
        vm.select(periodId: 1)
        XCTAssertEqual(vm.selectedPeriodId, 1)
        vm.select(periodId: 999) // not in periods → ignored
        XCTAssertEqual(vm.selectedPeriodId, 1)
    }

    @MainActor
    func testEntriesSplitByNativeSignSemantics() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())
        let (expense, income) = vm.entries(for: 2)
        // negative flow → expense; non-negative flow (incl. 0) → income
        XCTAssertEqual(expense.map(\.id.value), [1])
        XCTAssertEqual(income.map(\.id.value), [2, 3])
        XCTAssertTrue(expense.allSatisfy { $0.flow < 0 })
        XCTAssertTrue(income.allSatisfy { $0.flow >= 0 })
    }

    @MainActor
    func testEntryLookupByPeriodAndCategory() {
        let vm = BudgetViewModel()
        vm.applyConfiguration(periods: makePeriods(), entries: makeEntries())
        XCTAssertNotNil(vm.entry(periodId: 2, categoryId: 10))
        XCTAssertNil(vm.entry(periodId: 1, categoryId: 11))
        XCTAssertNil(vm.entry(periodId: 9, categoryId: 10))
    }

    // MARK: - Category hierarchy helpers (native tree, no math)

    func testSubtreeHelpers() {
        let data: [DataId: CategoryData] = [
            1: CategoryData(id: 1, name: "Root A", active: true),
            2: CategoryData(id: 2, name: "Child A1", active: true, parentId: 1),
            3: CategoryData(id: 3, name: "Grandchild A1a", active: true, parentId: 2),
            4: CategoryData(id: 4, name: "Root B", active: true),
        ]
        let tree = ViewModel.withoutData.evalCategoryTree(data: data, order: [1, 2, 3, 4])
        XCTAssertEqual(Set(tree.directChildrenIds(of: 1)), [2])
        XCTAssertEqual(Set(tree.directChildrenIds(of: 2)), [3])
        XCTAssertTrue(tree.directChildrenIds(of: 4).isEmpty)
        XCTAssertEqual(Set(tree.descendantIds(of: 1)), [2, 3])
        XCTAssertEqual(tree.descendantIds(of: 3), [])
        XCTAssertEqual(tree.subtreeIds(underId: 2), [2, 3])
        XCTAssertEqual(tree.subtreeIds(underId: 4), [4])
        XCTAssertEqual(tree.subtreeIds(underId: 999), [999])
    }

    // MARK: - Related transactions (category detail listing)

    @MainActor
    func testRelatedTransactionsFilterSubtreeAndHideVoidDeleted() async throws {
        let db = try makeDatabase()
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (100, 'Parent', 1, -1)")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (101, 'Child', 1, 100)")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (102, 'Other', 1, -1)")

        func insert(_ transId: Int, status: String = "", categId: Int, date: String, deleted: String = "") {
            try! db.execute("""
                INSERT INTO CHECKINGACCOUNT_V1
                    (TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, STATUS,
                     TRANSACTIONNUMBER, NOTES, CATEGID, TRANSDATE, LASTUPDATEDTIME, DELETEDTIME,
                     FOLLOWUPID, TOTRANSAMOUNT, COLOR)
                VALUES (\(transId), 1, -1, -1, 'Withdrawal', 10, '\(status)', '', '', \(categId),
                        '\(date)', '', '\(deleted)', 0, 0, 0)
                """)
        }
        try insert(1, categId: 100, date: "2026-10-01")          // in subtree
        try insert(2, categId: 101, date: "2026-10-02")          // in subtree (child)
        try insert(3, status: "V", categId: 100, date: "2026-10-03")   // void → hidden
        try insert(4, categId: 100, date: "2026-10-04",
                   deleted: "2026-10-05 00:00:00")               // deleted → hidden
        try insert(5, categId: 102, date: "2026-10-05")          // other category → hidden

        let vm = BudgetViewModel()
        await vm.loadRelatedTransactions(categoryIds: [100, 101], from: db)
        XCTAssertEqual(vm.relatedTransactions.map { $0.id.value }, [2, 1]) // newest first
        XCTAssertFalse(vm.relatedTransactions.contains { $0.categId == 102 })
        XCTAssertFalse(vm.isLoadingRelatedTransactions)
    }

    // MARK: - Navigation entry construction (smoke)

    @MainActor
    func testBudgetNavigationViewsConstruct() {
        // Entry points + destination pages must at least construct cleanly.
        _ = BudgetOverviewCard()
        _ = BudgetView()
        _ = BudgetCategoryDetailView(categoryId: 10, periodId: 2)
        _ = BudgetProgressSection()
    }

    @MainActor
    func testExistingCrudViewsStillConstruct() {
        _ = BudgetListView()
        _ = BudgetPeriodListView()
        _ = BudgetFormView(focus: .constant(false), data: .constant(BudgetData()), edit: false)
        _ = BudgetPeriodFormView(focus: .constant(false), data: .constant(BudgetPeriodData()), edit: false)
    }

    // MARK: - Budget form flow (Expense/Income) sign conversion

    /// Create: Expense entered as positive magnitude must be stored negative (native AMOUNT semantics).
    func testCreateExpenseEntryStoresNegativeAmount() throws {
        let db = try makeDatabase()
        var entry = BudgetData(
            periodId: 1, categoryId: 10, frequency: .monthly,
            notes: "Groceries", active: true
        )
        entry.setFlowMagnitude(450, isExpense: true)
        XCTAssertEqual(entry.flow, -450)

        let repo = try XCTUnwrap(BudgetRepository(db))
        XCTAssertTrue(repo.insert(&entry))

        let stored = try XCTUnwrap(repo.select(from: BudgetRepository.table, with: BudgetRepository.fetchData)?.first { $0.id == entry.id })
        XCTAssertEqual(stored.flow, -450)
        XCTAssertEqual(stored.frequency, .monthly)
    }

    /// Create: Income entered as positive magnitude must be stored positive.
    func testCreateIncomeEntryStoresPositiveAmount() throws {
        let db = try makeDatabase()
        var entry = BudgetData(
            periodId: 1, categoryId: 11, frequency: .monthly,
            notes: "Salary", active: true
        )
        entry.setFlowMagnitude(1200, isExpense: false)
        XCTAssertEqual(entry.flow, 1200)

        let repo = try XCTUnwrap(BudgetRepository(db))
        XCTAssertTrue(repo.insert(&entry))

        let stored = try XCTUnwrap(repo.select(from: BudgetRepository.table, with: BudgetRepository.fetchData)?.first { $0.id == entry.id })
        XCTAssertEqual(stored.flow, 1200)
    }

    /// Edit: initial Expense/Income type is inferred from the stored AMOUNT sign;
    /// the displayed magnitude is the positive absolute value.
    func testEditInfersTypeAndMagnitudeFromStoredSign() throws {
        let expense = BudgetData(id: 1, periodId: 1, categoryId: 10, frequency: .monthly, flow: -450)
        let income  = BudgetData(id: 2, periodId: 1, categoryId: 11, frequency: .monthly, flow: 1200)

        XCTAssertTrue(expense.isExpenseFlow)
        XCTAssertEqual(abs(expense.flow), 450)
        XCTAssertFalse(income.isExpenseFlow)
        XCTAssertEqual(abs(income.flow), 1200)
    }

    /// Edit: switching type on save flips the stored sign while keeping the magnitude.
    func testEditSwitchingTypeFlipsStoredSign() throws {
        let db = try makeDatabase()
        var entry = BudgetData(
            periodId: 1, categoryId: 10, frequency: .monthly, flow: -450
        )
        let repo = try XCTUnwrap(BudgetRepository(db))
        XCTAssertTrue(repo.insert(&entry))

        // Simulate editing the expense entry and switching it to Income with a new magnitude.
        entry.setFlowMagnitude(500, isExpense: false)
        XCTAssertTrue(repo.update(entry))

        let stored = try XCTUnwrap(repo.select(from: BudgetRepository.table, with: BudgetRepository.fetchData)?.first { $0.id == entry.id })
        XCTAssertEqual(stored.flow, 500)
    }

    /// Zero amounts stay zero regardless of selected type, preserving
    /// the Desktop zero-amount / PERIOD None behavior.
    func testZeroAmountStaysZeroForBothTypes() {
        var expense = BudgetData(periodId: 1, categoryId: 10, frequency: .none)
        expense.setFlowMagnitude(0, isExpense: true)
        XCTAssertEqual(expense.flow, 0)

        var income = BudgetData(periodId: 1, categoryId: 10, frequency: .none)
        income.setFlowMagnitude(0, isExpense: false)
        XCTAssertEqual(income.flow, 0)
    }

    // MARK: - DB helper (same pattern as PocketBaseSyncTests)

    private func makeDatabase() throws -> Connection {
        // Shared in-memory schema helper (MMEXTests/Fixtures/BudgetFixture.swift).
        try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
    }
}
