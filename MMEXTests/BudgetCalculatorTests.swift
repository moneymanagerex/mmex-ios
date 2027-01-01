//
//  BudgetCalculatorTests.swift
//  MMEXTests
//
//  PR3: Golden-fixture tests for the production BudgetCalculator plus
//  focused unit tests for pure calculation helpers.
//  No calculation logic is duplicated here: every figure comes either from
//  the fixture's `expected` metadata (validated against the real calculator)
//  or from `BudgetPeriodRange` / `BudgetPlannedAmount` / the attributor.
//

import XCTest
import SQLite
@testable import MMEX

final class BudgetCalculatorTests: XCTestCase {

    private let tolerance = 1e-9

    // MARK: - Helpers

    private func seededDatabase(for fixture: BudgetFixture) throws -> Connection {
        let db = try BudgetTestDatabase.makeInMemory(bundle: Bundle(for: Self.self))
        try BudgetFixtureDatabase.seed(fixture, db: db)
        return db
    }

    private func calculate(
        _ fixture: BudgetFixture,
        periodNameOverride: String? = nil
    ) throws -> BudgetCalculation {
        let db = try seededDatabase(for: fixture)
        return try XCTUnwrap(BudgetCalculator.compute(
            db: db,
            periodId: fixture.period.id,
            periodName: periodNameOverride ?? fixture.period.name
        ))
    }

    private func categoryRow(
        for calculation: BudgetCalculation,
        categoryId: Int
    ) -> BudgetCategoryProgress? {
        calculation.expense.categories.first { $0.id == DataId(categoryId) }
            ?? calculation.income.categories.first { $0.id == DataId(categoryId) }
    }

    private func planned(of calculation: BudgetCalculation, categoryId: Int) -> Double? {
        categoryRow(for: calculation, categoryId: categoryId)?.planned
    }

    /// Actual for a category, treating "row absent" as zero (matches fixtures
    /// that express zero contributions as `{"900": 0.0}`).
    private func actual(of calculation: BudgetCalculation, categoryId: Int) -> Double {
        categoryRow(for: calculation, categoryId: categoryId)?.actual ?? 0.0
    }

    /// Golden-fixture convention (per P0-7 notes): each `expected` category
    /// entry is the category's OWN amount when it has one, otherwise the
    /// inherited subtree rollup. These helpers reproduce that lookup from the
    /// calculator output (no calculation, only selection).
    private func effectivePlanned(of calculation: BudgetCalculation, categoryId: Int) -> Double {
        let direct = calculation.directPlanned[DataId(categoryId)] ?? 0
        return direct != 0 ? direct : actualRowPlanned(calculation, categoryId)
    }

    private func effectiveActual(of calculation: BudgetCalculation, categoryId: Int) -> Double {
        let direct = calculation.directActual[DataId(categoryId)] ?? 0
        return direct != 0 ? direct : actual(of: calculation, categoryId: categoryId)
    }

    private func actualRowPlanned(_ calculation: BudgetCalculation, _ categoryId: Int) -> Double {
        categoryRow(for: calculation, categoryId: categoryId)?.planned ?? 0
    }

    /// Minimal fixture builder for focused tests (no boilerplate duplication).
    private func makeFixture(
        id: String,
        period: BudgetFixturePeriod,
        categories: [BudgetFixtureCategory] = [],
        budgets: [BudgetFixtureBudget] = [],
        currencies: [BudgetFixtureCurrency] = [],
        accounts: [BudgetFixtureAccount] = [],
        infotable: [BudgetFixtureInfotableEntry] = [],
        currencyHistory: [BudgetFixtureCurrencyHistory] = [],
        transactions: [BudgetFixtureTransaction] = [],
        splits: [BudgetFixtureSplit] = []
    ) -> BudgetFixture {
        BudgetFixture(
            id: id,
            priority: .p0,
            scenario: "unit-test",
            verification: .sourceVerified,
            sources: [],
            notes: "Programmatic fixture for focused calculator tests.",
            period: period,
            infotable: infotable.isEmpty ? nil : infotable,
            currencies: currencies.isEmpty ? nil : currencies,
            accounts: accounts.isEmpty ? nil : accounts,
            categories: categories.isEmpty ? nil : categories,
            budgets: budgets.isEmpty ? nil : budgets,
            transactions: transactions.isEmpty ? nil : transactions,
            splits: splits.isEmpty ? nil : splits,
            currencyHistory: currencyHistory.isEmpty ? nil : currencyHistory,
            expected: BudgetFixtureExpectation(
                plannedYear: nil, plannedMonth: nil, actual: nil,
                rollups: nil, includedTransactionDates: nil,
                splitConservationTotal: nil
            )
        )
    }

    private func makeTransaction(
        id: Int,
        account: Int = 1,
        toAccount: Int? = nil,
        transCode: TransactionType = .withdrawal,
        amount: Double,
        status: String = "",
        date: String = "2025-06-15",
        categoryId: Int? = 900
    ) -> BudgetFixtureTransaction {
        BudgetFixtureTransaction(
            id: id,
            accountId: account,
            toAccountId: toAccount,
            transcoding: transCode.rawValue,
            amount: amount,
            status: status,
            date: date,
            categoryId: categoryId,
            deletedTime: nil,
            followupId: nil,
            toAmount: nil
        )
    }

    // MARK: - Golden fixture: all 12 P0 scenarios

    func testAllP0FixturesMatchGoldenExpectations() throws {
        let fixtures = try BudgetFixtureStore.loadAll(bundle: Bundle(for: Self.self))
        XCTAssertEqual(fixtures.count, 12, "Expected the full P0 fixture set")

        for fixture in fixtures {
            let calculation = try calculate(fixture)
            XCTAssertEqual(calculation.periodName, fixture.period.name)

            // Per-category actuals: own amount when present, else rollup
            // (golden-fixture convention; see effectiveActual).
            for (key, expected) in fixture.expected.actual ?? [:] {
                let categoryId = Int(key) ?? -1
                XCTAssertEqual(
                    effectiveActual(of: calculation, categoryId: categoryId),
                    expected,
                    accuracy: tolerance,
                    "\(fixture.id): actual mismatch for category \(key)"
                )
            }

            // Per-category planned amounts (year-view fixtures only).
            for (key, expected) in fixture.expected.plannedYear ?? [:] {
                let categoryId = Int(key) ?? -1
                XCTAssertEqual(
                    effectivePlanned(of: calculation, categoryId: categoryId),
                    expected,
                    accuracy: tolerance,
                    "\(fixture.id): planned mismatch for category \(key)"
                )
            }

            // Parent rollups.
            for (key, rollup) in fixture.expected.rollups ?? [:] {
                let categoryId = Int(key) ?? -1
                XCTAssertEqual(
                    planned(of: calculation, categoryId: categoryId) ?? 0,
                    rollup.planned,
                    accuracy: tolerance,
                    "\(fixture.id): rollup planned mismatch for category \(key)"
                )
                XCTAssertEqual(
                    actual(of: calculation, categoryId: categoryId),
                    rollup.actual,
                    accuracy: tolerance,
                    "\(fixture.id): rollup actual mismatch for category \(key)"
                )
            }
        }
    }

    func testP01MonthlyExpenseGoldenValues() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        // Year view: -450 * 12 = -5400 planned.
        let yearly = try calculate(fixture)
        XCTAssertEqual(planned(of: yearly, categoryId: 900) ?? 0, -5400, accuracy: tolerance)
        XCTAssertEqual(actual(of: yearly, categoryId: 900), -100, accuracy: tolerance)
        XCTAssertEqual(yearly.expense.planned, -5400, accuracy: tolerance)
        XCTAssertEqual(yearly.expense.actual, -100, accuracy: tolerance)
        XCTAssertEqual(yearly.income.planned, 0, accuracy: tolerance)

        // Month view of the same data (March contains the fixture txn):
        // -450 * (12/12) = -450.
        let monthly = try calculate(fixture, periodNameOverride: "2025-03")
        XCTAssertEqual(planned(of: monthly, categoryId: 900) ?? 0, -450, accuracy: tolerance)
        XCTAssertEqual(actual(of: monthly, categoryId: 900), -100, accuracy: tolerance)
    }

    func testP02MonthlyIncomeGoldenValues() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-2", bundle: Bundle(for: Self.self))
        let yearly = try calculate(fixture)
        XCTAssertEqual(planned(of: yearly, categoryId: 900) ?? 0, 14400, accuracy: tolerance)
        XCTAssertEqual(actual(of: yearly, categoryId: 900), 500, accuracy: tolerance)
        XCTAssertEqual(yearly.income.planned, 14400, accuracy: tolerance)
        XCTAssertEqual(yearly.income.actual, 500, accuracy: tolerance)
        XCTAssertEqual(yearly.expense.planned, 0, accuracy: tolerance)

        let monthly = try calculate(fixture, periodNameOverride: "2025-01")
        XCTAssertEqual(planned(of: monthly, categoryId: 900) ?? 0, 1200, accuracy: tolerance)
    }

    func testP03ZeroAmountStaysZero() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-3", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        XCTAssertEqual(planned(of: calculation, categoryId: 900) ?? -1, 0, accuracy: tolerance)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), 0, accuracy: tolerance)
        XCTAssertEqual(calculation.expense.planned, 0, accuracy: tolerance)
        XCTAssertEqual(calculation.income.planned, 0, accuracy: tolerance)
    }

    func testP04RefundReducesExpenseWithoutExtraInversion() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-4", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        // Withdrawal 100 + deposit 30 in an expense category = -70 (signed sum).
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -70, accuracy: tolerance)
    }

    func testP05VoidAndDeletedTransactionsExcluded() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-5", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), 0, accuracy: tolerance)
    }

    func testP06ReconciledAndFollowUpIncluded() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-6", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        // Reconciled (40) + follow-up (60) withdrawals = -100.
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -100, accuracy: tolerance)
    }

    func testP07ParentChildGrandchildRollup() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-7", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        // Golden-fixture convention: own amount when present, else rollup.
        XCTAssertEqual(effectivePlanned(of: calculation, categoryId: 900), -1800, accuracy: tolerance)
        XCTAssertEqual(effectivePlanned(of: calculation, categoryId: 901), -1200, accuracy: tolerance)
        XCTAssertEqual(effectivePlanned(of: calculation, categoryId: 902), -600, accuracy: tolerance)
        XCTAssertEqual(effectiveActual(of: calculation, categoryId: 900), -60, accuracy: tolerance)
        XCTAssertEqual(effectiveActual(of: calculation, categoryId: 901), -40, accuracy: tolerance)
        XCTAssertEqual(effectiveActual(of: calculation, categoryId: 902), -20, accuracy: tolerance)
        // Direct maps: budgets sit on 901/902 only; 900 has no own entry.
        XCTAssertNil(calculation.directPlanned[DataId(900)])
        XCTAssertEqual(calculation.directPlanned[DataId(901)] ?? 0, -1200, accuracy: tolerance)
        XCTAssertEqual(calculation.directPlanned[DataId(902)] ?? 0, -600, accuracy: tolerance)
        // Desktop display rows are subtree totals: the 900 row aggregates
        // its whole subtree (-1200 + -600 planned; -40 + -20 actual).
        XCTAssertEqual(planned(of: calculation, categoryId: 900) ?? 0, -1800, accuracy: tolerance)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -60, accuracy: tolerance)
        // Flow totals sum DIRECT entries once (Desktop totals-row parity):
        // -1200 + -600 = -1800, not double-counted through the parent.
        XCTAssertEqual(calculation.expense.planned, -1800, accuracy: tolerance)
        XCTAssertEqual(calculation.expense.actual, -60, accuracy: tolerance)
    }

    func testP08SplitExpenseIgnoresParentCategory() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-8", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        // Splits attribute to their own CATEGIDs only.
        XCTAssertEqual(effectiveActual(of: calculation, categoryId: 900), -60, accuracy: tolerance)
        XCTAssertEqual(effectiveActual(of: calculation, categoryId: 901), -40, accuracy: tolerance)
        // Parent CATEGID 902 must receive nothing (no double-count).
        XCTAssertEqual(effectiveActual(of: calculation, categoryId: 902), 0, accuracy: tolerance)
        XCTAssertNil(calculation.directActual[DataId(902)])
        // Display row for parent 900 is the subtree total (-60 + -40), which
        // must not leak back into direct attribution.
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -100, accuracy: tolerance)
        // Split amounts conserved: -60 + -40 == fixture conservation total.
        let attributedTotal = calculation.expense.actual + calculation.income.actual
        XCTAssertEqual(
            attributedTotal,
            fixture.expected.splitConservationTotal ?? 0,
            accuracy: tolerance
        )
    }

    func testP09OrdinaryTransferExcluded() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-9", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), 0, accuracy: tolerance)
        XCTAssertEqual(calculation.expense.actual, 0, accuracy: tolerance)
    }

    func testP010BaseConvRateFallbackWhenNoHistoryRows() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-10", bundle: Bundle(for: Self.self))
        // EUR (BASECONVRATE 1.1) with zero history rows: Desktop falls back to
        // BASECONVRATE even with USECURRENCYHISTORY on.
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -110, accuracy: tolerance)
    }

    func testP011MonthBoundaryInclusivity() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-11", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -50, accuracy: tolerance)

        // Boundary dates declared by the fixture must fall inside the window,
        // others outside — checked against the pure range parser.
        guard let range = BudgetPeriodRange.parse(name: fixture.period.name) else {
            return XCTFail("fixture period name must parse")
        }
        let included = Set(fixture.expected.includedTransactionDates ?? [])
        for trx in fixture.transactions ?? [] {
            XCTAssertEqual(
                range.contains(dateString: trx.date),
                included.contains(trx.date),
                "\(trx.date) inclusion mismatch"
            )
        }
    }

    func testP012YearBoundaryExclusivity() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-12", bundle: Bundle(for: Self.self))
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), 0, accuracy: tolerance)
        guard let range = BudgetPeriodRange.parse(name: fixture.period.name) else {
            return XCTFail("fixture period name must parse")
        }
        for trx in fixture.transactions ?? [] {
            XCTAssertFalse(range.contains(dateString: trx.date))
        }
    }

    // MARK: - Unsupported currency history (explicit refusal, no silent zeros)

    func testCurrencyHistoryRequiredIsRefusedNotApproximated() throws {
        let fixture = makeFixture(
            id: "unit-hist",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [
                BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0),
                BudgetFixtureCurrency(id: 2, name: "EUR", symbol: "€", baseConvRate: 1.1)
            ],
            accounts: [
                BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1),
                BudgetFixtureAccount(id: 2, name: "Euro acct", currencyId: 2)
            ],
            infotable: [BudgetFixtureInfotableEntry(name: "USECURRENCYHISTORY", value: "TRUE")],
            currencyHistory: [
                BudgetFixtureCurrencyHistory(id: 1, currencyId: 2, date: "2025-06-14", value: 1.2)
            ],
            transactions: [makeTransaction(id: 1, account: 2, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")) { error in
            guard case BudgetCalculationFailure.unsupportedCurrencyHistory(let currencies) = error else {
                return XCTFail("expected .unsupportedCurrencyHistory, got \(error)")
            }
            XCTAssertEqual(currencies, ["EUR"])
        }
    }

    func testCurrencyHistoryDisabledUsesBaseConvRate() throws {
        let fixture = makeFixture(
            id: "unit-hist-off",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [
                BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0),
                BudgetFixtureCurrency(id: 2, name: "EUR", symbol: "€", baseConvRate: 1.1)
            ],
            accounts: [
                BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1),
                BudgetFixtureAccount(id: 2, name: "Euro acct", currencyId: 2)
            ],
            infotable: [BudgetFixtureInfotableEntry(name: "USECURRENCYHISTORY", value: "FALSE")],
            currencyHistory: [
                BudgetFixtureCurrencyHistory(id: 1, currencyId: 2, date: "2025-06-14", value: 1.2)
            ],
            transactions: [makeTransaction(id: 1, account: 2, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        // History off: Desktop uses BASECONVRATE (1.1), not the 1.2 history row.
        let calculation = try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")
        XCTAssertEqual(actual(of: calculation!, categoryId: 900), -110, accuracy: tolerance)
    }

    // MARK: - PR4: USECURRENCYHISTORY scope (INFOTABLE_V1, Desktop default true)

    func testUseCurrencyHistoryMissingDefaultsToTrueAndRefusesHistoryCurrencies() throws {
        // No USECURRENCYHISTORY key in INFOTABLE_V1: PrefModel default is true
        // (PrefModel.cpp:268-270), so a foreign currency WITH history rows must
        // be refused, never approximated with BASECONVRATE.
        let fixture = makeFixture(
            id: "unit-hist-default",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [
                BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0),
                BudgetFixtureCurrency(id: 2, name: "EUR", symbol: "€", baseConvRate: 1.1)
            ],
            accounts: [
                BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1),
                BudgetFixtureAccount(id: 2, name: "Euro acct", currencyId: 2)
            ],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            currencyHistory: [
                BudgetFixtureCurrencyHistory(id: 1, currencyId: 2, date: "2025-06-14", value: 1.2)
            ],
            transactions: [makeTransaction(id: 1, account: 2, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")) { error in
            guard case BudgetCalculationFailure.unsupportedCurrencyHistory(let currencies) = error else {
                return XCTFail("expected .unsupportedCurrencyHistory with default TRUE, got \(error)")
            }
            XCTAssertEqual(currencies, ["EUR"])
        }
    }

    func testUseCurrencyHistoryTrueWithNoHistoryRowsUsesBaseConvRate() throws {
        // Explicit TRUE + zero history rows for the foreign currency:
        // Desktop falls back to BASECONVRATE (CurrencyHistoryModel.cpp:122-127).
        let fixture = makeFixture(
            id: "unit-hist-true-no-rows",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [
                BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0),
                BudgetFixtureCurrency(id: 2, name: "EUR", symbol: "€", baseConvRate: 1.1)
            ],
            accounts: [
                BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1),
                BudgetFixtureAccount(id: 2, name: "Euro acct", currencyId: 2)
            ],
            infotable: [
                BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1"),
                BudgetFixtureInfotableEntry(name: "USECURRENCYHISTORY", value: "TRUE")
            ],
            transactions: [makeTransaction(id: 1, account: 2, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        let calculation = try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")
        XCTAssertEqual(actual(of: calculation!, categoryId: 900), -110, accuracy: tolerance)
    }

    func testBaseCurrencyWithHistoryRowsStaysRateOne() throws {
        // History rows for the BASE currency itself never trigger the refusal
        // and never change the rate: base always converts at 1.0
        // (CurrencyHistoryModel.cpp:103-108).
        let fixture = makeFixture(
            id: "unit-hist-base",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            infotable: [
                BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1"),
                BudgetFixtureInfotableEntry(name: "USECURRENCYHISTORY", value: "TRUE")
            ],
            currencyHistory: [
                BudgetFixtureCurrencyHistory(id: 1, currencyId: 1, date: "2025-06-14", value: 9.9)
            ],
            transactions: [makeTransaction(id: 1, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        let calculation = try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")
        XCTAssertEqual(actual(of: calculation!, categoryId: 900), -100, accuracy: tolerance)
    }

    // MARK: - Invalid / unsupported periods

    func testInvalidPeriodNamesAreRejected() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        let db = try seededDatabase(for: fixture)
        for name in ["", "202", "2025-13", "2025-00", "2025-03-01", "2025-3", "Q1 2025", "2025/03", "budget2025"] {
            XCTAssertThrowsError(
                try BudgetCalculator.compute(db: db, periodId: 1, periodName: name),
                "'\(name)' must be rejected"
            ) { error in
                guard case BudgetCalculationFailure.invalidPeriod(let rejected) = error else {
                    return XCTFail("expected .invalidPeriod for '\(name)', got \(error)")
                }
                XCTAssertEqual(rejected, name)
            }
        }
    }

    func testMissingBudgetPeriodIsReportedNotSilentZero() throws {
        let fixture = try BudgetFixtureStore.load(id: "P0-1", bundle: Bundle(for: Self.self))
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(
            try BudgetCalculator.compute(db: db, periodId: 999, periodName: "2025")
        ) { error in
            guard case BudgetCalculationFailure.missingData = error else {
                return XCTFail("expected .missingData, got \(error)")
            }
        }
    }

    // MARK: - Period range (pure)

    func testPeriodRangeBoundaries() throws {
        let year = try XCTUnwrap(BudgetPeriodRange.parse(name: "2024"))
        XCTAssertEqual(year.startDate, "2024-01-01")
        XCTAssertEqual(year.endDate, "2024-12-31")
        XCTAssertFalse(year.isMonthly)
        XCTAssertTrue(year.contains(dateString: "2024-01-01 00:00:00"))
        XCTAssertTrue(year.contains(dateString: "2024-12-31 23:59:59.999"))
        XCTAssertFalse(year.contains(dateString: "2023-12-31"))
        XCTAssertFalse(year.contains(dateString: "2025-01-01"))
        XCTAssertFalse(year.contains(dateString: ""))
        XCTAssertFalse(year.contains(dateString: "garbage"))

        let leap = try XCTUnwrap(BudgetPeriodRange.parse(name: "2024-02"))
        XCTAssertTrue(leap.isMonthly)
        XCTAssertEqual(leap.endDate, "2024-02-29")
        let nonLeap = try XCTUnwrap(BudgetPeriodRange.parse(name: "2025-02"))
        XCTAssertEqual(nonLeap.endDate, "2025-02-28")

        // 'T'-separated timestamps (MMEX storage format) normalize correctly.
        XCTAssertTrue(year.contains(dateString: "2024-06-15T10:30:00"))
        XCTAssertTrue(year.contains(dateString: "2024-06-15"))
    }

    // MARK: - Planned amounts (pure): every frequency multiplier

    func testAllFrequencyMultipliersMatchDesktop() throws {
        // Desktop BudgetFrequency table (src/data/_DataEnum.h).
        let expectedTimesPerYear: [(BudgetFrequency, Int)] = [
            (.none, 0), (.weekly, 52), (.biweekly, 26), (.monthly, 12),
            (.bimonthly, 6), (.quarterly, 4), (.halfyearly, 2),
            (.yearly, 1), (.daily, 365)
        ]
        for (frequency, times) in expectedTimesPerYear {
            XCTAssertEqual(frequency.timesPerYear, times, "timesPerYear for \(frequency)")
            // Year view: amount * timesPerYear
            XCTAssertEqual(
                BudgetPlannedAmount.compute(flow: -50, timesPerYear: frequency.timesPerYear, isMonthlyView: false),
                -50.0 * Double(times),
                accuracy: tolerance,
                "year view for \(frequency)"
            )
            // Month view: amount * (timesPerYear / 12.0) — Desktop arithmetic order.
            XCTAssertEqual(
                BudgetPlannedAmount.compute(flow: -50, timesPerYear: frequency.timesPerYear, isMonthlyView: true),
                -50.0 * (Double(times) / 12.0),
                accuracy: tolerance,
                "month view for \(frequency)"
            )
        }
        // Weekly month-view precision pinned: -50 * 52/12 = -216.666...
        XCTAssertEqual(
            BudgetPlannedAmount.compute(flow: -50, timesPerYear: 52, isMonthlyView: true),
            -216.66666666666666,
            accuracy: 1e-9
        )
    }

    // MARK: - Focused scenarios (programmatic fixtures)

    func testEmptyTransactionSetYieldsPlannedOnly() throws {
        let fixture = makeFixture(
            id: "unit-empty",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            budgets: [BudgetFixtureBudget(
                id: 1, budgetYearId: 1, categoryId: 900,
                period: "Monthly", amount: -100, notes: nil, active: 1
            )]
        )
        let calculation = try calculate(fixture)
        XCTAssertEqual(planned(of: calculation, categoryId: 900) ?? -1, -1200, accuracy: tolerance)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), 0, accuracy: tolerance)
    }

    func testCategoriesWithoutBudgetsShowActualsOnly() throws {
        let fixture = makeFixture(
            id: "unit-nobudget",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            transactions: [makeTransaction(id: 1, amount: 25)]
        )
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 900), -25, accuracy: tolerance)
        // No budget entry: planned resolves to 0 (row shows Desktop-style zero).
        XCTAssertEqual(effectivePlanned(of: calculation, categoryId: 900), 0, accuracy: tolerance)
        XCTAssertNil(calculation.directPlanned[DataId(900)])
    }

    func testParentAndChildBudgetsAreNotDoubleCounted() throws {
        let fixture = makeFixture(
            id: "unit-bothbudget",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [
                BudgetFixtureCategory(id: 900, name: "Food", parentId: -1),
                BudgetFixtureCategory(id: 901, name: "Groceries", parentId: 900)
            ],
            budgets: [
                BudgetFixtureBudget(id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly", amount: -100, notes: nil, active: 1),
                BudgetFixtureBudget(id: 2, budgetYearId: 1, categoryId: 901, period: "Monthly", amount: -50, notes: nil, active: 1)
            ]
        )
        let calculation = try calculate(fixture)
        // Rollup row 900 = subtree: -1200 + -600.
        XCTAssertEqual(planned(of: calculation, categoryId: 900) ?? 0, -1800, accuracy: tolerance)
        XCTAssertEqual(planned(of: calculation, categoryId: 901) ?? 0, -600, accuracy: tolerance)
        // Flow total sums DIRECT entries once: -1800, not -2400.
        XCTAssertEqual(calculation.expense.planned, -1800, accuracy: tolerance)
    }

    func testMultipleSplitsAttributeIndependently() throws {
        let fixture = makeFixture(
            id: "unit-multisplit",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [
                BudgetFixtureCategory(id: 900, name: "Food", parentId: -1),
                BudgetFixtureCategory(id: 901, name: "Groceries", parentId: 900),
                BudgetFixtureCategory(id: 902, name: "Dining out", parentId: 900),
                BudgetFixtureCategory(id: 903, name: "Transport", parentId: 900)
            ],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            transactions: [BudgetFixtureTransaction(
                id: 1, accountId: 1, toAccountId: nil, transcoding: "Withdrawal",
                amount: 100, status: "", date: "2025-06-15", categoryId: 902,
                deletedTime: nil, followupId: nil, toAmount: nil
            )],
            splits: [
                BudgetFixtureSplit(id: 1, transId: 1, categoryId: 901, amount: 40, notes: nil),
                BudgetFixtureSplit(id: 2, transId: 1, categoryId: 902, amount: 35, notes: nil),
                BudgetFixtureSplit(id: 3, transId: 1, categoryId: 903, amount: 25, notes: nil)
            ]
        )
        let calculation = try calculate(fixture)
        XCTAssertEqual(actual(of: calculation, categoryId: 901), -40, accuracy: tolerance)
        XCTAssertEqual(actual(of: calculation, categoryId: 902), -35, accuracy: tolerance)
        XCTAssertEqual(actual(of: calculation, categoryId: 903), -25, accuracy: tolerance)
        XCTAssertEqual(calculation.expense.actual + calculation.income.actual, -100, accuracy: tolerance)
    }

    func testZeroAmountTransactionAttributesZero() throws {
        let fixture = makeFixture(
            id: "unit-zero",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            transactions: [makeTransaction(id: 1, amount: 0)]
        )
        let calculation = try calculate(fixture)
        XCTAssertEqual(calculation.expense.actual + calculation.income.actual, 0, accuracy: tolerance)
    }

    // MARK: - Pure attributor tests

    private func makeTrx(
        transCode: TransactionType,
        amount: Double,
        toAccountId: Int = -1,
        status: TransactionStatus = .none,
        deleted: String = ""
    ) -> TransactionData {
        TransactionData(
            id: DataId(1),
            accountId: DataId(1),
            toAccountId: DataId(toAccountId),
            transCode: transCode,
            transAmount: amount,
            status: status,
            categId: DataId(900),
            transDate: DateTimeString("2025-06-15"),
            deletedTime: DateTimeString(deleted)
        )
    }

    func testForeignAssetTransferIsExcluded() throws {
        // AS_TRANSFER sentinel (32702) on a non-transfer row: foreign transfer.
        let trx = makeTrx(transCode: .withdrawal, amount: 500, toAccountId: 32702)
        XCTAssertTrue(BudgetTransactionAttributor.isForeignAsTransfer(trx))
        XCTAssertEqual(BudgetTransactionAttributor.attribute(trx, splits: [], rate: 1.0, investmentIds: []), [])
        // Self-referencing to-account is also a foreign transfer per Desktop.
        let selfRef = makeTrx(transCode: .deposit, amount: 500, toAccountId: 1)
        XCTAssertTrue(BudgetTransactionAttributor.isForeignAsTransfer(selfRef))
    }

    func testOrdinaryTransferIsExcluded() throws {
        let trx = makeTrx(transCode: .transfer, amount: 200)
        XCTAssertEqual(BudgetTransactionAttributor.attribute(trx, splits: [], rate: 1.0, investmentIds: []), [])
    }

    func testTransferWithSplitsReplicatesDesktopQuirk() throws {
        // KNOWN COMPATIBILITY GAP (P1-4): Desktop's split branch has no
        // transfer check, so transfer splits are attributed as positive
        // amounts. We replicate Desktop verbatim instead of inventing
        // behavior; this test pins the current behavior.
        let trx = makeTrx(transCode: .transfer, amount: 200)
        let splits = [TransactionSplitData(
            id: DataId(1), transId: DataId(1),
            categId: DataId(900), amount: 200, notes: ""
        )]
        let attributed = BudgetTransactionAttributor.attribute(trx, splits: splits, rate: 1.0, investmentIds: [])
        XCTAssertEqual(attributed, [BudgetTransactionAttribution(categoryId: 900, amount: 200)])
    }

    // MARK: - PR3.1 correctness regressions

    func testDepositAndWithdrawalSplitsProduceOppositeSigns() throws {
        // Split amounts are stored unsigned; the parent direction supplies the
        // sign exactly once (Desktop CategoryModel.cpp:358-366).
        let split = TransactionSplitData(
            id: DataId(1), transId: DataId(1), categId: DataId(900), amount: 40, notes: ""
        )
        let withdrawal = BudgetTransactionAttributor.attribute(
            makeTrx(transCode: .withdrawal, amount: 40), splits: [split], rate: 1.0,
            investmentIds: []
        )
        let deposit = BudgetTransactionAttributor.attribute(
            makeTrx(transCode: .deposit, amount: 40), splits: [split], rate: 1.0,
            investmentIds: []
        )
        XCTAssertEqual(withdrawal, [BudgetTransactionAttribution(categoryId: 900, amount: -40)])
        XCTAssertEqual(deposit, [BudgetTransactionAttribution(categoryId: 900, amount: 40)])
        // Conversion applied exactly once, on the signed split amount.
        let converted = BudgetTransactionAttributor.attribute(
            makeTrx(transCode: .withdrawal, amount: 40), splits: [split], rate: 1.1,
            investmentIds: []
        )
        XCTAssertEqual(converted.first?.amount ?? 0, -44, accuracy: 1e-9)
    }

    func testLinkedParentSkipsSplitsAndOrdinary() {
        // Desktop D6 / P2 Q8 parity: a stock/asset-linked parent leaves
        // category actuals entirely, split children included.
        let linked = DataId(1)
        let split = TransactionSplitData(
            id: DataId(1), transId: DataId(1), categId: DataId(900), amount: 40, notes: ""
        )
        XCTAssertEqual(BudgetTransactionAttributor.attribute(
            makeTrx(transCode: .withdrawal, amount: 40), splits: [split], rate: 1.0,
            investmentIds: [linked]), [])
        XCTAssertEqual(BudgetTransactionAttributor.attribute(
            makeTrx(transCode: .withdrawal, amount: 40), splits: [], rate: 1.0,
            investmentIds: [linked]), [])
        // Unlinked rows are unaffected by the same investmentIds set.
        XCTAssertFalse(
            BudgetTransactionAttributor.attribute(
                makeTrx(transCode: .withdrawal, amount: 40), splits: [], rate: 1.0,
                investmentIds: [DataId(2)]).isEmpty
        )
    }

    func testUnknownCurrencyIsRefusedNotTreatedAsBase() throws {
        let fixture = makeFixture(
            id: "unit-unknown-currency",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 99)],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            transactions: [makeTransaction(id: 1, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")) { error in
            guard case BudgetCalculationFailure.missingData(let detail) = error else {
                return XCTFail("expected .missingData, got \(error)")
            }
            XCTAssertTrue(detail.contains("CURRENCYFORMATS"), "detail should name the missing table: \(detail)")
        }
    }

    func testAccountWithoutValidCurrencyIsRefused() throws {
        let fixture = makeFixture(
            id: "unit-no-currency",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: -1)],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            transactions: [makeTransaction(id: 1, amount: 100)]
        )
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")) { error in
            guard case BudgetCalculationFailure.missingData = error else {
                return XCTFail("expected .missingData, got \(error)")
            }
        }
    }

    func testTransactionWithUnknownAccountIsRefused() throws {
        let fixture = makeFixture(
            id: "unit-no-account",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            currencies: [BudgetFixtureCurrency(id: 1, name: "USD", symbol: "US$", baseConvRate: 1.0)],
            accounts: [BudgetFixtureAccount(id: 1, name: "Checking", currencyId: 1)],
            infotable: [BudgetFixtureInfotableEntry(name: "BASECURRENCYID", value: "1")],
            transactions: [BudgetFixtureTransaction(
                id: 1, accountId: 99, toAccountId: nil, transcoding: "Withdrawal",
                amount: 100, status: "", date: "2025-06-15", categoryId: 900,
                deletedTime: nil, followupId: nil, toAmount: nil
            )]
        )
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")) { error in
            guard case BudgetCalculationFailure.missingData(let detail) = error else {
                return XCTFail("expected .missingData, got \(error)")
            }
            XCTAssertTrue(detail.contains("account"), "detail should name the missing account: \(detail)")
        }
    }

    func testDuplicateBudgetEntriesAreRefusedNotArbitrarilyPicked() throws {
        let fixture = makeFixture(
            id: "unit-duplicate-budget",
            period: BudgetFixturePeriod(id: 1, name: "2025"),
            categories: [BudgetFixtureCategory(id: 900, name: "Groceries", parentId: -1)],
            budgets: [
                BudgetFixtureBudget(id: 1, budgetYearId: 1, categoryId: 900, period: "Monthly", amount: -100, notes: nil, active: 1),
                BudgetFixtureBudget(id: 2, budgetYearId: 1, categoryId: 900, period: "Weekly", amount: -25, notes: nil, active: 1)
            ]
        )
        let db = try seededDatabase(for: fixture)
        XCTAssertThrowsError(try BudgetCalculator.compute(db: db, periodId: 1, periodName: "2025")) { error in
            guard case BudgetCalculationFailure.duplicateBudgetEntries(let categories) = error else {
                return XCTFail("expected .duplicateBudgetEntries, got \(error)")
            }
            XCTAssertEqual(categories, [900])
        }
    }

    func testVoidAndDeletedRowsAreAlwaysExcluded() throws {
        let voided = makeTrx(transCode: .withdrawal, amount: 50, status: .void)
        let deleted = makeTrx(transCode: .withdrawal, amount: 50, deleted: "2025-06-16 10:00:00")
        XCTAssertEqual(BudgetTransactionAttributor.attribute(voided, splits: [], rate: 1.0, investmentIds: []), [])
        XCTAssertEqual(BudgetTransactionAttributor.attribute(deleted, splits: [], rate: 1.0, investmentIds: []), [])
        // Even split rows on void/deleted parents are excluded (WHERE filter runs first).
        let splits = [TransactionSplitData(
            id: DataId(1), transId: DataId(1), categId: DataId(900), amount: 50, notes: ""
        )]
        XCTAssertEqual(BudgetTransactionAttributor.attribute(voided, splits: splits, rate: 1.0, investmentIds: []), [])
    }
}
