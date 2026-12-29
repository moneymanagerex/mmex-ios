//
//  BudgetGoldenFixtureTests.swift
//  MMEXTests
//
//  PR2: Golden Fixture integrity tests.
//  These tests validate the fixture infrastructure and datasets only —
//  they assert that fixtures decode, seed the native schema correctly,
//  preserve amounts and relationships, and carry complete metadata.
//  They intentionally do NOT evaluate budget calculations.
//

import XCTest
import SQLite
@testable import MMEX

final class BudgetGoldenFixtureTests: XCTestCase {

    /// The complete expected P0 fixture set (PR2 scope).
    private static let expectedP0IDs: Set<String> = [
        "P0-1", "P0-2", "P0-3", "P0-4", "P0-5", "P0-6",
        "P0-7", "P0-8", "P0-9", "P0-10", "P0-11", "P0-12",
    ]

    private var fixtures: [BudgetFixture] = []

    override func setUpWithError() throws {
        fixtures = try BudgetFixtureStore.loadAll()
    }

    // MARK: - Loading & uniqueness

    func testAllFixtureFilesLoadSuccessfully() throws {
        XCTAssertFalse(fixtures.isEmpty, "no fixture resources found in test bundle")
        let ids = fixtures.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "fixture IDs must be unique: \(ids)")
        XCTAssertEqual(Set(ids), Self.expectedP0IDs, "P0 fixture set mismatch")
    }

    func testFixtureFileNamesMatchIDs() throws {
        for fixture in fixtures {
            let name = BudgetFixtureStore.fileName(for: fixture.id)
            let url = try XCTUnwrap(
                Bundle(for: BudgetGoldenFixtureTests.self).url(forResource: name, withExtension: "json")
                    ?? Bundle(for: BudgetGoldenFixtureTests.self).url(forResource: name, withExtension: nil),
                "missing resource file for fixture \(fixture.id)"
            )
            XCTAssertTrue(url.lastPathComponent == name)
        }
    }

    // MARK: - Metadata completeness

    func testFixtureMetadataIsComplete() throws {
        for fixture in fixtures {
            XCTAssertFalse(fixture.scenario.isEmpty, "\(fixture.id): scenario missing")
            XCTAssertFalse(fixture.sources.isEmpty, "\(fixture.id): Desktop source references missing")
            XCTAssertTrue(
                BudgetFixturePriority.allCases.contains(fixture.priority),
                "\(fixture.id): unknown priority"
            )
            XCTAssertTrue(
                BudgetFixtureVerification.allCases.contains(fixture.verification),
                "\(fixture.id): unknown verification status"
            )
            XCTAssertEqual(fixture.priority, .p0, "\(fixture.id): PR2 ships P0 fixtures only")
            // No fixture may claim execution verification without an actual Desktop run.
            XCTAssertNotEqual(
                fixture.verification, .desktopExecutionVerified,
                "\(fixture.id): Desktop was never executed; status must not claim execution verification"
            )
            XCTAssertFalse(fixture.period.name.isEmpty, "\(fixture.id): period name missing")
            XCTAssertTrue(
                fixture.period.name == fixture.period.name.uppercased()
                    || fixture.period.name.range(of: #"^\d{4}(-\d{2})?$"#, options: .regularExpression) != nil,
                "\(fixture.id): period name must be yyyy or yyyy-MM"
            )
        }
    }

    // MARK: - Database seeding & integrity

    func testFixturesSeedNativeSchemaWithExpectedRows() throws {
        for fixture in fixtures {
            let db = try BudgetTestDatabase.makeInMemory()
            try BudgetFixtureDatabase.seed(fixture, db: db)

            XCTAssertEqual(
                try BudgetFixtureQuery.int(db, "SELECT COUNT(*) FROM BUDGETYEAR_V1"), 1,
                "\(fixture.id): budget year row missing"
            )
            let violations = try BudgetFixtureIntegrity.violations(fixture, db: db)
            XCTAssertTrue(violations.isEmpty, "\(fixture.id): \(violations.joined(separator: "; "))")
        }
    }

    func testFixtureReferentialIntegrityCatchesBrokenRelations() throws {
        // Sanity check that the integrity checker actually detects problems:
        // load P0-1, corrupt an account's currency reference in the JSON,
        // re-seed, and expect a violation to be reported.
        let url = try XCTUnwrap(Bundle(for: BudgetGoldenFixtureTests.self)
            .url(forResource: "BudgetFixture-P0-1", withExtension: "json"))
        var json = try JSONSerialization.jsonObject(
            with: Data(contentsOf: url)
        ) as? [String: Any]
        XCTAssertNotNil(json)
        json?["accounts"] = [["id": 1, "name": "Cash", "currencyId": 98]]
        let brokenData = try JSONSerialization.data(withJSONObject: try XCTUnwrap(json))
        let broken = try JSONDecoder().decode(BudgetFixture.self, from: brokenData)
        XCTAssertEqual(broken.accounts?.first?.currencyId, 98)

        let db = try BudgetTestDatabase.makeInMemory()
        try BudgetFixtureDatabase.seed(broken, db: db)
        let violations = try BudgetFixtureIntegrity.violations(broken, db: db)
        XCTAssertTrue(violations.contains { $0.contains("unknown currency") },
                      "integrity checker failed to flag dangling currency reference")
    }

    func testSplitAmountsArePreservedVerbatim() throws {
        let fixture = try XCTUnwrap(fixtures.first { $0.id == "P0-8" })
        let db = try BudgetTestDatabase.makeInMemory()
        try BudgetFixtureDatabase.seed(fixture, db: db)

        let stored: [(Int, Double)] = try db.prepare(
            "SELECT SPLITTRANSID, SPLITTRANSAMOUNT FROM SPLITTRANSACTIONS_V1 ORDER BY SPLITTRANSID"
        ).map { row -> (Int, Double) in
            let id = (row[0] as? Int) ?? (row[0] as? Int64).map { Int($0) } ?? -1
            let amount = (row[1] as? Double) ?? (row[1] as? Int64).map { Double($0) } ?? -1
            return (id, amount)
        }

        XCTAssertEqual(stored.count, 2)
        XCTAssertEqual(stored[0].1, 60.0, accuracy: 1e-9)
        XCTAssertEqual(stored[1].1, 40.0, accuracy: 1e-9)
        // Split rows still reference the parent transaction.
        let transIds: [Int] = try db.prepare(
            "SELECT DISTINCT TRANSID FROM SPLITTRANSACTIONS_V1"
        ).map { row in
            (row[0] as? Int) ?? (row[0] as? Int64).map { Int($0) } ?? -1
        }
        XCTAssertEqual(transIds, [1])
    }

    // MARK: - Expected-value decodability & internal consistency

    func testExpectedValuesDecodeAndReferenceKnownCategories() throws {
        let categoryIndex = Dictionary(
            uniqueKeysWithValues: fixtures.map { ($0.id, Set($0.categories?.map { String($0.id) } ?? [])) }
        )
        for fixture in fixtures {
            let known = categoryIndex[fixture.id] ?? []
            func checkKeys(_ map: [String: Double]?, _ label: String) {
                guard let map else { return }
                for key in map.keys {
                    XCTAssertTrue(known.contains(key),
                        "\(fixture.id): expected \(label) references unknown category \(key)")
                }
            }
            checkKeys(fixture.expected.plannedYear, "plannedYear")
            checkKeys(fixture.expected.plannedMonth, "plannedMonth")
            checkKeys(fixture.expected.actual, "actual")
            for (key, _) in fixture.expected.rollups ?? [:] {
                XCTAssertTrue(known.contains(key),
                    "\(fixture.id): rollup references unknown category \(key)")
            }
        }
    }

    func testFixtureExpectedValuesMatchAuditWorkedExamples() throws {
        // Spot-check the numeric expectations against the Golden Fixture audit's
        // worked examples (W1..W6). These are metadata assertions, not calculations.
        let p01 = try BudgetFixtureStore.load(id: "P0-1")
        XCTAssertEqual(p01.expected.plannedYear?["900"], -5400.0)
        XCTAssertEqual(p01.expected.plannedMonth?["900"], -450.0)
        XCTAssertEqual(p01.expected.actual?["900"], -100.0)

        let p04 = try BudgetFixtureStore.load(id: "P0-4")
        XCTAssertEqual(p04.expected.actual?["900"], -70.0)

        let p07 = try BudgetFixtureStore.load(id: "P0-7")
        XCTAssertEqual(p07.expected.rollups?["900"]?.planned, -1800.0)
        XCTAssertEqual(p07.expected.rollups?["900"]?.actual, -60.0)

        let p08 = try BudgetFixtureStore.load(id: "P0-8")
        XCTAssertEqual(p08.expected.splitConservationTotal, -100.0)

        let p10 = try BudgetFixtureStore.load(id: "P0-10")
        XCTAssertEqual(p10.expected.actual?["900"], -110.0)
    }

    func testBoundaryFixturesDeclareIncludedDates() throws {
        let march = try BudgetFixtureStore.load(id: "P0-11")
        XCTAssertEqual(march.expected.includedTransactionDates, ["2025-03-01", "2025-03-31"])
        let year = try BudgetFixtureStore.load(id: "P0-12")
        XCTAssertEqual(year.expected.includedTransactionDates, [])
    }
}
