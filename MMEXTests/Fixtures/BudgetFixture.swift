//
//  BudgetFixture.swift
//  MMEXTests
//
//  Golden Fixture infrastructure for Budget Calculator tests (PR2).
//  Loads JSON fixture datasets, seeds an in-memory SQLite database using
//  the existing MMEX schema (tables.sql), and validates fixture integrity.
//
//  This file contains NO budget calculation logic. Expected values inside
//  fixtures are metadata derived from MMEX Desktop source (see each
//  fixture's "sources" entries); they are consumed only by future
//  calculator tests, never by this helper.
//

import Foundation
import XCTest
import SQLite
@testable import MMEX

// MARK: - Metadata enums

enum BudgetFixturePriority: String, Codable, CaseIterable {
    case p0 = "P0"
    case p1 = "P1"
    case p2 = "P2"
}

enum BudgetFixtureVerification: String, Codable, CaseIterable {
    case sourceVerified           = "source-verified"
    case desktopExecutionVerified = "desktop-execution-verified"
    case ambiguous                = "ambiguous"
}

// MARK: - Fixture model (decoded from JSON)

struct BudgetFixtureRollup: Codable, Equatable {
    let planned: Double
    let actual: Double
}

struct BudgetFixtureExpectation: Codable, Equatable {
    /// Planned amounts per category id on a yearly budget period (yyyy).
    let plannedYear: [String: Double]?
    /// Planned amounts per category id on a monthly budget period (yyyy-MM).
    let plannedMonth: [String: Double]?
    /// Actual amounts per category id over the fixture's period.
    let actual: [String: Double]?
    /// Expected parent-category rollups, keyed by parent category id.
    let rollups: [String: BudgetFixtureRollup]?
    /// For date-boundary fixtures: transaction dates expected inside the period.
    let includedTransactionDates: [String]?
    /// For split fixtures: expected conservation total (sum of attributed splits).
    let splitConservationTotal: Double?
}

struct BudgetFixturePeriod: Codable, Equatable {
    let id: Int
    let name: String
}

struct BudgetFixtureCurrency: Codable, Equatable {
    let id: Int
    let name: String
    let symbol: String
    let baseConvRate: Double
}

struct BudgetFixtureAccount: Codable, Equatable {
    let id: Int
    let name: String
    let currencyId: Int
}

struct BudgetFixtureCategory: Codable, Equatable {
    let id: Int
    let name: String
    let parentId: Int
}

struct BudgetFixtureBudget: Codable, Equatable {
    let id: Int
    let budgetYearId: Int
    let categoryId: Int
    let period: String
    let amount: Double
    let notes: String?
    let active: Int
}

struct BudgetFixtureTransaction: Codable, Equatable {
    let id: Int
    let accountId: Int
    let toAccountId: Int?
    let transcoding: String      // Withdrawal | Deposit | Transfer
    let amount: Double
    let status: String           // "" | R | V | F | D (Desktop TrxStatus keys)
    let date: String
    let categoryId: Int?
    let deletedTime: String?
    let followupId: Int?
    let toAmount: Double?
}

struct BudgetFixtureSplit: Codable, Equatable {
    let id: Int
    let transId: Int
    let categoryId: Int
    let amount: Double
    let notes: String?
}

struct BudgetFixtureCurrencyHistory: Codable, Equatable {
    let id: Int
    let currencyId: Int
    let date: String
    let value: Double
}

struct BudgetFixtureInfotableEntry: Codable, Equatable {
    let name: String
    let value: String
}

struct BudgetFixture: Codable, Equatable {
    let id: String
    let priority: BudgetFixturePriority
    let scenario: String
    let verification: BudgetFixtureVerification
    let sources: [String]
    let notes: String?
    let period: BudgetFixturePeriod
    let infotable: [BudgetFixtureInfotableEntry]?
    let currencies: [BudgetFixtureCurrency]?
    let accounts: [BudgetFixtureAccount]?
    let categories: [BudgetFixtureCategory]?
    let budgets: [BudgetFixtureBudget]?
    let transactions: [BudgetFixtureTransaction]?
    let splits: [BudgetFixtureSplit]?
    let currencyHistory: [BudgetFixtureCurrencyHistory]?
    let expected: BudgetFixtureExpectation

    static let fileNamePrefix = "BudgetFixture-"
}

// MARK: - Loader

enum BudgetFixtureError: Error {
    case resourceNotFound(String)
    case decodingFailed(String, any Error)
    case noFixturesFound
}

struct BudgetFixtureStore {
    /// Decodes every `BudgetFixture-*.json` resource bundled with the test target.
    static func loadAll(bundle: Bundle = Bundle(for: BudgetGoldenFixtureTests.self)) throws -> [BudgetFixture] {
        let urls = bundle.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? []
        let fixtureURLs = urls
            .filter { $0.lastPathComponent.hasPrefix(BudgetFixture.fileNamePrefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !fixtureURLs.isEmpty else { throw BudgetFixtureError.noFixturesFound }

        let decoder = JSONDecoder()
        return try fixtureURLs.map { url in
            let data = try Data(contentsOf: url)
            do {
                return try decoder.decode(BudgetFixture.self, from: data)
            } catch {
                throw BudgetFixtureError.decodingFailed(url.lastPathComponent, error)
            }
        }
    }

    static func load(id: String, bundle: Bundle = Bundle(for: BudgetGoldenFixtureTests.self)) throws -> BudgetFixture {
        let fileName = fileName(for: id)
        let url = bundle.url(forResource: fileName, withExtension: "json")
            ?? bundle.url(forResource: fileName, withExtension: nil)
        guard let url else { throw BudgetFixtureError.resourceNotFound(fileName) }
        let data = try Data(contentsOf: url)
        do {
            return try JSONDecoder().decode(BudgetFixture.self, from: data)
        } catch {
            throw BudgetFixtureError.decodingFailed(fileName, error)
        }
    }

    static func fileName(for id: String) -> String {
        "\(BudgetFixture.fileNamePrefix)\(id).json"
    }
}

// MARK: - Shared in-memory database helper

/// Creates an empty in-memory database from tables.sql with all fixture
/// tables cleared of schema seed data. Shared by fixture tests to avoid
/// duplicating database setup.
enum BudgetTestDatabase {
    /// Tables seeded from fixtures; cleared after schema creation so that
    /// tables.sql seed rows cannot interfere with fixture ids.
    static let seedTables: [String] = [
        "CURRENCYFORMATS_V1", "ACCOUNTLIST_V1", "CATEGORY_V1",
        "BUDGETYEAR_V1", "BUDGETTABLE_V1", "CHECKINGACCOUNT_V1",
        "SPLITTRANSACTIONS_V1", "CURRENCYHISTORY_V1",
    ]

    static func makeInMemory(bundle: Bundle? = nil) throws -> Connection {
        let db = try Connection()
        let candidates: [Bundle] = [bundle].compactMap { $0 } + [.main, Bundle(for: BudgetGoldenFixtureTests.self)]
        var schemaURL: URL?
        for candidate in candidates {
            if let url = candidate.url(forResource: "tables", withExtension: "sql") {
                schemaURL = url
                break
            }
        }
        let url = try XCTUnwrap(schemaURL, "tables.sql missing from test bundle")
        XCTAssertTrue(Repository(db).execute(url: url), "schema execution failed")
        for table in seedTables {
            try db.run("DELETE FROM \(table)")
        }
        return db
    }
}

// MARK: - Query helpers

enum BudgetFixtureQuery {
    /// Raw-SQL scalar with dynamic casting (Connection.scalar returns `Binding?`,
    /// typically Int64 for COUNT and Double/Int64 for numeric columns).
    static func int(_ db: Connection, _ sql: String, _ bindings: [Int] = []) throws -> Int? {
        let raw = try db.scalar(sql, bindings.map { Optional($0 as any Binding) })
        if let i = raw as? Int { return i }
        if let i64 = raw as? Int64 { return Int(i64) }
        if let d = raw as? Double { return Int(d) }
        return nil
    }

    static func double(_ db: Connection, _ sql: String, _ bindings: [Int] = []) throws -> Double? {
        let raw = try db.scalar(sql, bindings.map { Optional($0 as any Binding) })
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let i64 = raw as? Int64 { return Double(i64) }
        return nil
    }
}

// MARK: - Fixture seeding

enum BudgetFixtureDatabase {
    /// Seeds an in-memory database (already created via BudgetTestDatabase)
    /// with the fixture rows. Insertion order respects logical dependencies.
    static func seed(_ fixture: BudgetFixture, db: Connection) throws {
        for c in fixture.currencies ?? [] {
            try db.run("""
                INSERT INTO CURRENCYFORMATS_V1
                    (CURRENCYID, CURRENCYNAME, CURRENCY_SYMBOL, CURRENCY_TYPE, BASECONVRATE)
                VALUES (?, ?, ?, 'Fiat', ?)
            """, c.id, c.name, c.symbol, c.baseConvRate)
        }
        for a in fixture.accounts ?? [] {
            try db.run("""
                INSERT INTO ACCOUNTLIST_V1
                    (ACCOUNTID, ACCOUNTNAME, ACCOUNTTYPE, STATUS, FAVORITEACCT, CURRENCYID, INITIALBAL)
                VALUES (?, ?, 'Checking', 'Open', '', ?, 0)
            """, a.id, a.name, a.currencyId)
        }
        for c in fixture.categories ?? [] {
            try db.run(
                "INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (?, ?, 1, ?)",
                c.id, c.name, c.parentId
            )
        }
        try db.run(
            "INSERT INTO BUDGETYEAR_V1 (BUDGETYEARID, BUDGETYEARNAME) VALUES (?, ?)",
            fixture.period.id, fixture.period.name
        )
        for b in fixture.budgets ?? [] {
            try db.run("""
                INSERT INTO BUDGETTABLE_V1
                    (BUDGETENTRYID, BUDGETYEARID, CATEGID, PERIOD, AMOUNT, NOTES, ACTIVE)
                VALUES (?, ?, ?, ?, ?, ?, ?)
            """, b.id, b.budgetYearId, b.categoryId, b.period, b.amount, b.notes ?? "", b.active)
        }
        for t in fixture.transactions ?? [] {
            try db.run("""
                INSERT INTO CHECKINGACCOUNT_V1
                    (TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT,
                     STATUS, CATEGID, TRANSDATE, DELETEDTIME, FOLLOWUPID, TOTRANSAMOUNT)
                VALUES (?, ?, ?, -1, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            t.id, t.accountId,
            t.toAccountId.map { $0 as any Binding } ?? nil,
            t.transcoding, t.amount,
            t.status,
            t.categoryId.map { $0 as any Binding } ?? nil,
            t.date,
            t.deletedTime.map { $0 as any Binding } ?? nil,
            t.followupId.map { $0 as any Binding } ?? nil,
            t.toAmount.map { $0 as any Binding } ?? nil)
        }
        for s in fixture.splits ?? [] {
            try db.run("""
                INSERT INTO SPLITTRANSACTIONS_V1
                    (SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES)
                VALUES (?, ?, ?, ?, ?)
            """, s.id, s.transId, s.categoryId, s.amount, s.notes ?? "")
        }
        for h in fixture.currencyHistory ?? [] {
            try db.run("""
                INSERT INTO CURRENCYHISTORY_V1
                    (CURRHISTID, CURRENCYID, CURRDATE, CURRVALUE, CURRUPDTYPE)
                VALUES (?, ?, ?, ?, 0)
            """, h.id, h.currencyId, h.date, h.value)
        }
        for (index, info) in (fixture.infotable ?? []).enumerated() {
            try db.run("""
                INSERT OR REPLACE INTO INFOTABLE_V1 (INFOID, INFONAME, INFOVALUE)
                VALUES ((SELECT COALESCE(MAX(INFOID), 900000) + ? FROM INFOTABLE_V1), ?, ?)
            """, index + 1, info.name, info.value)
        }
    }
}

// MARK: - Fixture integrity verification

enum BudgetFixtureIntegrity {
    /// Verifies that seeded rows match the fixture declarations and that
    /// fixture relationships are internally consistent. Returns violations
    /// (empty when the fixture is sound). Asserts nothing itself.
    static func violations(_ fixture: BudgetFixture, db: Connection) throws -> [String] {
        var problems: [String] = []

        func count(_ table: String) throws -> Int {
            try BudgetFixtureQuery.int(db, "SELECT COUNT(*) FROM \(table)") ?? -1
        }

        let currencyIds = Set((fixture.currencies ?? []).map { $0.id })
        let accountIds  = Set((fixture.accounts ?? []).map { $0.id })
        let categoryIds = Set((fixture.categories ?? []).map { $0.id })
        let transIds    = Set((fixture.transactions ?? []).map { $0.id })

        // Row counts match the fixture declarations.
        func expectCount(_ table: String, _ expected: Int, _ label: String) throws {
            let actual = try count(table)
            if actual != expected {
                problems.append("\(label): expected \(expected) rows in \(table), found \(actual)")
            }
        }
        try expectCount("CURRENCYFORMATS_V1", currencyIds.count, "currencies")
        try expectCount("ACCOUNTLIST_V1", accountIds.count, "accounts")
        try expectCount("CATEGORY_V1", categoryIds.count, "categories")
        try expectCount("BUDGETYEAR_V1", 1, "budget years")
        try expectCount("BUDGETTABLE_V1", (fixture.budgets ?? []).count, "budgets")
        try expectCount("CHECKINGACCOUNT_V1", (fixture.transactions ?? []).count, "transactions")
        try expectCount("SPLITTRANSACTIONS_V1", (fixture.splits ?? []).count, "splits")
        try expectCount("CURRENCYHISTORY_V1", (fixture.currencyHistory ?? []).count, "currency history")

        // Referential consistency of the seeded fixture data.
        for a in fixture.accounts ?? [] where !currencyIds.contains(a.currencyId) {
            problems.append("account \(a.id) references unknown currency \(a.currencyId)")
        }
        for c in fixture.categories ?? [] where c.parentId != -1 && !categoryIds.contains(c.parentId) {
            problems.append("category \(c.id) references unknown parent \(c.parentId)")
        }
        for b in fixture.budgets ?? [] {
            if b.budgetYearId != fixture.period.id {
                problems.append("budget \(b.id) references unknown budget year \(b.budgetYearId)")
            }
            if !categoryIds.contains(b.categoryId) {
                problems.append("budget \(b.id) references unknown category \(b.categoryId)")
            }
        }
        for t in fixture.transactions ?? [] {
            if !accountIds.contains(t.accountId) {
                problems.append("txn \(t.id) references unknown account \(t.accountId)")
            }
            if let to = t.toAccountId, !accountIds.contains(to) {
                problems.append("txn \(t.id) references unknown to-account \(to)")
            }
            if let cat = t.categoryId, !categoryIds.contains(cat) {
                problems.append("txn \(t.id) references unknown category \(cat)")
            }
        }
        for s in fixture.splits ?? [] {
            if !transIds.contains(s.transId) {
                problems.append("split \(s.id) references unknown transaction \(s.transId)")
            }
            if !categoryIds.contains(s.categoryId) {
                problems.append("split \(s.id) references unknown category \(s.categoryId)")
            }
        }
        for h in fixture.currencyHistory ?? [] where !currencyIds.contains(h.currencyId) {
            problems.append("currency history \(h.id) references unknown currency \(h.currencyId)")
        }

        // Stored values round-trip verbatim.
        for b in fixture.budgets ?? [] {
            let stored = try BudgetFixtureQuery.double(
                db, "SELECT AMOUNT FROM BUDGETTABLE_V1 WHERE BUDGETENTRYID = ?", [b.id]
            )
            if stored != b.amount {
                problems.append("budget \(b.id) amount changed on write (\(stored ?? -1)) != \(b.amount)")
            }
        }
        for s in fixture.splits ?? [] {
            let stored = try BudgetFixtureQuery.double(
                db, "SELECT SPLITTRANSAMOUNT FROM SPLITTRANSACTIONS_V1 WHERE SPLITTRANSID = ?", [s.id]
            )
            if stored != s.amount {
                problems.append("split \(s.id) amount changed on write (\(stored ?? -1)) != \(s.amount)")
            }
        }
        for t in fixture.transactions ?? [] {
            let stored = try BudgetFixtureQuery.double(
                db, "SELECT TRANSAMOUNT FROM CHECKINGACCOUNT_V1 WHERE TRANSID = ?", [t.id]
            )
            if stored != t.amount {
                problems.append("txn \(t.id) amount changed on write (\(stored ?? -1)) != \(t.amount)")
            }
        }

        return problems
    }
}
