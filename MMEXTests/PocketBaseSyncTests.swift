import Foundation
import SQLite
import XCTest
@testable import MMEX

final class PocketBaseSyncTests: XCTestCase {
    @MainActor
    func testRealPocketBaseCreateAndRemoteUpdate() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["POCKETBASE_TEST_URL"],
              let identity = environment["POCKETBASE_TEST_IDENTITY"],
              let password = environment["POCKETBASE_TEST_PASSWORD"] else {
            throw XCTSkip("Set POCKETBASE_TEST_URL, POCKETBASE_TEST_IDENTITY and POCKETBASE_TEST_PASSWORD for an isolated local instance.")
        }
        guard let base = URL(string: server), base.scheme == "http", base.host == "127.0.0.1" else {
            XCTFail("The integration test requires an isolated localhost instance.")
            return
        }
        let db = try makeDatabase()
        let id = Int64.random(in: 1_000_000_000...2_000_000_000)
        try db.execute("""
            INSERT INTO CURRENCYFORMATS_V1
                (CURRENCYID, CURRENCYNAME, PFX_SYMBOL, SFX_SYMBOL, DECIMAL_POINT, GROUP_SEPARATOR,
                 UNIT_NAME, CENT_NAME, SCALE, BASECONVRATE, CURRENCY_SYMBOL, CURRENCY_TYPE)
            VALUES (\(id), 'Test currency \(id)', '$', '', '.', ',', 'Dollar', 'Cent', 100, 1, 'T\(id)', 'Fiat')
            """)
        try db.execute("""
            INSERT INTO ACCOUNTLIST_V1
                (ACCOUNTID, ACCOUNTNAME, ACCOUNTTYPE, ACCOUNTNUM, STATUS, NOTES, HELDAT, WEBSITE,
                 CONTACTINFO, ACCESSINFO, INITIALBAL, INITIALDATE, FAVORITEACCT, CURRENCYID,
                 STATEMENTLOCKED, STATEMENTDATE, MINIMUMBALANCE, CREDITLIMIT, INTERESTRATE,
                 PAYMENTDUEDATE, MINIMUMPAYMENT)
            VALUES (\(id), 'Test account \(id)', 'Checking', '', 'Open', '', '', '', '', '', 0,
                    '2026-01-01', 'FALSE', \(id), 0, '', 0, 0, 0, '', 0)
            """)
        try db.execute("""
            INSERT INTO PAYEE_V1 (PAYEEID, PAYEENAME, CATEGID, NUMBER, WEBSITE, NOTES, ACTIVE, PATTERN)
            VALUES (\(id), 'Test payee \(id)', -1, '', '', '', 1, '')
            """)
        try db.execute("""
            INSERT INTO CHECKINGACCOUNT_V1
                (TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, STATUS,
                 TRANSACTIONNUMBER, NOTES, CATEGID, TRANSDATE, LASTUPDATEDTIME, DELETEDTIME,
                 FOLLOWUPID, TOTRANSAMOUNT, COLOR)
            VALUES (\(id), \(id), -1, \(id), 'Withdrawal', 12.34, NULL, NULL, NULL, -1,
                    '2026-01-02', NULL, NULL, 0, 0, 0)
            """)
        try db.execute("""
            INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID)
            VALUES (\(id), 'Test category \(id)', 1, -1)
            """)
        try db.execute("""
            INSERT INTO CHECKINGACCOUNT_V1
                (TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, STATUS,
                 TRANSACTIONNUMBER, NOTES, CATEGID, TRANSDATE, LASTUPDATEDTIME, DELETEDTIME,
                 FOLLOWUPID, TOTRANSAMOUNT, COLOR)
            VALUES (\(id + 2), \(id), -1, \(id), 'Withdrawal', 12.34, '', '', '', -1,
                    '2026-01-02', '', '', 0, 0, 0)
            """)
        try db.execute("""
            INSERT INTO SPLITTRANSACTIONS_V1 (SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES)
            VALUES (\(id + 2), \(id + 2), \(id), 5, ''), (\(id + 3), \(id + 2), \(id), 7.34, '')
            """)
        let sessionID = UUID()
        let service = try PocketBaseSyncService(
            db: db,
            credentials: .init(server: server, identity: identity, password: password),
            databaseSessionID: sessionID,
            sessionGuard: PocketBaseSyncSessionGuard(sessionID: sessionID)
        )

        let first = try await service.synchronize()
        XCTAssertEqual(first.createdOnServer, 8)

        func request(_ path: String, method: String, body: [String: Any]? = nil, token: String? = nil) async throws -> [String: Any] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: server + path)))
            request.httpMethod = method
            if let body {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            if let token { request.setValue(token, forHTTPHeaderField: "Authorization") }
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try XCTUnwrap(response as? HTTPURLResponse)
            guard (200..<300).contains(http.statusCode) else {
                XCTFail("PocketBase returned HTTP \(http.statusCode): \(String(decoding: data, as: UTF8.self))")
                throw URLError(.badServerResponse)
            }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let auth = try await request("/api/collections/users/auth-with-password", method: "POST",
                                     body: ["identity": identity, "password": password])
        let token = try XCTUnwrap(auth["token"] as? String)
        let splitPage = try await request("/api/collections/SPLITTRANSACTIONS_V1/records?filter=TRANSID%3D\(id + 2)",
                                          method: "GET", token: token)
        XCTAssertEqual((splitPage["items"] as? [[String: Any]])?.count, 2)
        let page = try await request("/api/collections/CURRENCYFORMATS_V1/records?filter=CURRENCYID%3D\(id)",
                                     method: "GET", token: token)
        let items = try XCTUnwrap(page["items"] as? [[String: Any]])
        let recordID = try XCTUnwrap(items.first?["id"] as? String)
        let transactionPage = try await request("/api/collections/CHECKINGACCOUNT_V1/records?filter=TRANSID%3D\(id)",
                                                method: "GET", token: token)
        let transactions = try XCTUnwrap(transactionPage["items"] as? [[String: Any]])
        let transaction = try XCTUnwrap(transactions.first)
        let transactionID = try XCTUnwrap(transaction["id"] as? String)
        for field in ["STATUS", "TRANSACTIONNUMBER", "NOTES", "LASTUPDATEDTIME", "DELETEDTIME"] {
            XCTAssertEqual(transaction[field] as? String, "")
        }
        _ = try await request("/api/collections/CURRENCYFORMATS_V1/records/\(recordID)", method: "PATCH",
                              body: ["CURRENCYNAME": "Updated currency \(id)"], token: token)
        _ = try await request("/api/collections/CHECKINGACCOUNT_V1/records/\(transactionID)", method: "PATCH",
                              body: ["TRANSAMOUNT": 23.45], token: token)
        _ = try await request("/api/collections/CURRENCYFORMATS_V1/records", method: "POST", body: [
            "CURRENCYID": id + 1, "CURRENCYNAME": "Remote currency \(id)", "PFX_SYMBOL": "$",
            "SFX_SYMBOL": "", "DECIMAL_POINT": ".", "GROUP_SEPARATOR": ",", "UNIT_NAME": "Dollar",
            "CENT_NAME": "Cent", "SCALE": 100, "BASECONVRATE": 1, "CURRENCY_SYMBOL": "R\(id)",
            "CURRENCY_TYPE": "Fiat"
        ], token: token)

        let second = try await service.synchronize()
        XCTAssertEqual(second.updatedLocally, 2)
        XCTAssertEqual(second.insertedLocally, 1)
        XCTAssertEqual(try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = \(id)") as? String,
                       "Updated currency \(id)")
        XCTAssertEqual(try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = \(id + 1)") as? String,
                       "Remote currency \(id)")
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id) AND STATUS IS NULL AND TRANSACTIONNUMBER IS NULL AND NOTES IS NULL AND LASTUPDATEDTIME IS NULL AND DELETEDTIME IS NULL AND TRANSAMOUNT = 23.45") as? Int64, 1)

        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYNAME = 'Local edit \(id)' WHERE CURRENCYID = \(id)")
        let third = try await service.synchronize()
        XCTAssertEqual(third.updatedOnServer, 1)
        let updated = try await request("/api/collections/CURRENCYFORMATS_V1/records/\(recordID)",
                                        method: "GET", token: token)
        XCTAssertEqual(updated["CURRENCYNAME"] as? String, "Local edit \(id)")
        let fourth = try await service.synchronize()
        XCTAssertEqual(fourth.updatedOnServer, 0)
        XCTAssertEqual(fourth.updatedLocally, 0)

        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYNAME = 'Local conflict' WHERE CURRENCYID = \(id)")
        _ = try await request("/api/collections/CURRENCYFORMATS_V1/records/\(recordID)", method: "PATCH",
                              body: ["CURRENCYNAME": "Remote conflict"], token: token)
        let reviewRemote = try await service.synchronize()
        let remoteConflict = try XCTUnwrap(reviewRemote.reviewConflicts.first { $0.collection == "CURRENCYFORMATS_V1" && $0.businessId == String(id) })
        let remoteResolution = try await service.synchronize(resolutions: [.init(conflict: remoteConflict, choice: .remote)])
        XCTAssertEqual(remoteResolution.updatedLocally, 1)
        XCTAssertEqual(try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = \(id)") as? String, "Remote conflict")

        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYNAME = 'Chosen locally' WHERE CURRENCYID = \(id)")
        _ = try await request("/api/collections/CURRENCYFORMATS_V1/records/\(recordID)", method: "PATCH",
                              body: ["CURRENCYNAME": "Other remote edit"], token: token)
        let reviewLocal = try await service.synchronize()
        let localConflict = try XCTUnwrap(reviewLocal.reviewConflicts.first { $0.collection == "CURRENCYFORMATS_V1" && $0.businessId == String(id) })
        let localResolution = try await service.synchronize(resolutions: [.init(conflict: localConflict, choice: .local)])
        XCTAssertEqual(localResolution.updatedOnServer, 1)
        let chosen = try await request("/api/collections/CURRENCYFORMATS_V1/records/\(recordID)", method: "GET", token: token)
        XCTAssertEqual(chosen["CURRENCYNAME"] as? String, "Chosen locally")

        let splitItems = try XCTUnwrap(splitPage["items"] as? [[String: Any]])
        let splitRecord = try XCTUnwrap(splitItems.first { ($0["SPLITTRANSID"] as? Int64) == id + 2 })
        let splitRecordID = try XCTUnwrap(splitRecord["id"] as? String)
        let parentPage = try await request("/api/collections/CHECKINGACCOUNT_V1/records?filter=TRANSID%3D\(id + 2)",
                                           method: "GET", token: token)
        let parentRecord = try XCTUnwrap((parentPage["items"] as? [[String: Any]])?.first)
        let parentRecordID = try XCTUnwrap(parentRecord["id"] as? String)
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET TRANSAMOUNT = 15 WHERE TRANSID = \(id + 2)")
        try db.execute("UPDATE SPLITTRANSACTIONS_V1 SET SPLITTRANSAMOUNT = 7.66 WHERE SPLITTRANSID = \(id + 2)")
        let pushedGroup = try await service.synchronize()
        XCTAssertEqual(pushedGroup.updatedOnServer, 2)
        let pushedParent = try await request("/api/collections/CHECKINGACCOUNT_V1/records/\(parentRecordID)",
                                             method: "GET", token: token)
        let pushedSplit = try await request("/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)",
                                            method: "GET", token: token)
        XCTAssertEqual(pushedParent["TRANSAMOUNT"] as? Double, 15)
        XCTAssertEqual(pushedSplit["SPLITTRANSAMOUNT"] as? Double, 7.66)

        _ = try await request("/api/collections/CHECKINGACCOUNT_V1/records/\(parentRecordID)", method: "PATCH",
                              body: ["TRANSAMOUNT": 16], token: token)
        _ = try await request("/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)", method: "PATCH",
                              body: ["SPLITTRANSAMOUNT": 8.66], token: token)
        try db.execute("""
            CREATE TRIGGER reject_test_split_update BEFORE UPDATE ON SPLITTRANSACTIONS_V1
            WHEN NEW.SPLITTRANSID = \(id + 2)
            BEGIN SELECT RAISE(ABORT, 'Injected split update failure'); END
            """)
        do {
            _ = try await service.synchronize()
            XCTFail("Expected the local split update to fail")
        } catch let error as PocketBaseSyncError {
            XCTAssertEqual(error.partialReport?.updatedLocally, 0)
        }
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2) AND TRANSAMOUNT = 15") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM SPLITTRANSACTIONS_V1 WHERE SPLITTRANSID = \(id + 2) AND SPLITTRANSAMOUNT = 7.66") as? Int64, 1)
        try db.execute("DROP TRIGGER reject_test_split_update")
        let pulledGroup = try await service.synchronize()
        XCTAssertEqual(pulledGroup.updatedLocally, 2)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2) AND TRANSAMOUNT = 16") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM SPLITTRANSACTIONS_V1 WHERE SPLITTRANSID = \(id + 2) AND SPLITTRANSAMOUNT = 8.66") as? Int64, 1)
        let unchangedGroup = try await service.synchronize()
        XCTAssertEqual(unchangedGroup.updatedOnServer, 0)
        XCTAssertEqual(unchangedGroup.updatedLocally, 0)

        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET NOTES = 'Local group edit' WHERE TRANSID = \(id + 2)")
        _ = try await request("/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)", method: "PATCH",
                              body: ["NOTES": "Remote group edit"], token: token)
        let conflict = try await service.synchronize()
        XCTAssertEqual(conflict.conflicts, 1)
        XCTAssertEqual(conflict.updatedOnServer, 0)
        XCTAssertEqual(conflict.updatedLocally, 0)
        XCTAssertEqual(try db.scalar("SELECT NOTES FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2)") as? String, "Local group edit")
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET NOTES = '' WHERE TRANSID = \(id + 2)")
        _ = try await request("/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)", method: "PATCH",
                              body: ["NOTES": ""], token: token)

        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET TRANSAMOUNT = 17 WHERE TRANSID = \(id + 2)")
        try db.execute("UPDATE SPLITTRANSACTIONS_V1 SET SPLITTRANSAMOUNT = 9.66 WHERE SPLITTRANSID = \(id + 2)")
        let failingUpdateService = try PocketBaseSyncService(
            db: db, credentials: .init(server: server, identity: identity, password: password),
            databaseSessionID: sessionID, sessionGuard: PocketBaseSyncSessionGuard(sessionID: sessionID),
            transport: { request in
                var modified = request
                if request.url?.path == "/api/batch" {
                    let body = try XCTUnwrap(request.httpBody)
                    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    var requests = try XCTUnwrap(object["requests"] as? [[String: Any]])
                    var last = try XCTUnwrap(requests.last)
                    var fields = try XCTUnwrap(last["body"] as? [String: Any])
                    fields["TRANSID"] = 0
                    last["body"] = fields
                    requests[requests.count - 1] = last
                    object["requests"] = requests
                    modified.httpBody = try JSONSerialization.data(withJSONObject: object)
                }
                let (data, response) = try await URLSession.shared.data(for: modified)
                return (data, try XCTUnwrap(response as? HTTPURLResponse))
            }
        )
        do {
            _ = try await failingUpdateService.synchronize()
            XCTFail("Expected the invalid update batch to fail")
        } catch let error as PocketBaseSyncError {
            XCTAssertEqual(error.partialReport?.updatedOnServer, 0)
        }
        let parentAfterFailedUpdate = try await request("/api/collections/CHECKINGACCOUNT_V1/records/\(parentRecordID)",
                                                        method: "GET", token: token)
        let splitAfterFailedUpdate = try await request("/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)",
                                                       method: "GET", token: token)
        XCTAssertEqual(parentAfterFailedUpdate["TRANSAMOUNT"] as? Double, 16)
        XCTAssertEqual(splitAfterFailedUpdate["SPLITTRANSAMOUNT"] as? Double, 8.66)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2) AND TRANSAMOUNT = 17") as? Int64, 1)
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET TRANSAMOUNT = 16 WHERE TRANSID = \(id + 2)")
        try db.execute("UPDATE SPLITTRANSACTIONS_V1 SET SPLITTRANSAMOUNT = 8.66 WHERE SPLITTRANSID = \(id + 2)")

        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET NOTES = 'Local pending edit' WHERE TRANSID = \(id + 2)")
        let race = SplitFetchCounter()
        let racingService = try PocketBaseSyncService(
            db: db, credentials: .init(server: server, identity: identity, password: password),
            databaseSessionID: sessionID, sessionGuard: PocketBaseSyncSessionGuard(sessionID: sessionID),
            transport: { request in
                if request.httpMethod == "GET", request.url?.path == "/api/collections/SPLITTRANSACTIONS_V1/records",
                   request.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })?
                    .queryItems?.contains(where: { $0.name == "page" && $0.value == "1" }) == true,
                   await race.isSecondFetch() {
                    var concurrent = URLRequest(url: try XCTUnwrap(URL(string: server + "/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)")))
                    concurrent.httpMethod = "PATCH"
                    concurrent.setValue(request.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
                    concurrent.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    concurrent.httpBody = try JSONSerialization.data(withJSONObject: ["NOTES": "Concurrent edit"])
                    let (_, response) = try await URLSession.shared.data(for: concurrent)
                    XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
                }
                let (data, response) = try await URLSession.shared.data(for: request)
                return (data, try XCTUnwrap(response as? HTTPURLResponse))
            }
        )
        do {
            _ = try await racingService.synchronize()
            XCTFail("Expected a concurrent server change to stop the group update")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("split transaction or its details changed"))
            XCTAssertEqual(error.partialReport?.updatedOnServer, 0)
        }
        let parentAfterRace = try await request("/api/collections/CHECKINGACCOUNT_V1/records/\(parentRecordID)",
                                                method: "GET", token: token)
        XCTAssertEqual(parentAfterRace["NOTES"] as? String, "")
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET NOTES = '' WHERE TRANSID = \(id + 2)")
        _ = try await request("/api/collections/SPLITTRANSACTIONS_V1/records/\(splitRecordID)", method: "PATCH",
                              body: ["NOTES": ""], token: token)

        try db.execute("""
            DELETE FROM _POCKETBASE_SYNC_BASELINE
            WHERE COLLECTION = 'SPLITTRANSACTIONS_V1' AND BUSINESS_ID = '\(id + 2)'
            """)
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET NOTES = 'No baseline' WHERE TRANSID = \(id + 2)")
        let noBaseline = try await service.synchronize()
        XCTAssertEqual(noBaseline.protectedSplitTransactions, 1)
        XCTAssertEqual(noBaseline.updatedOnServer, 0)
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET NOTES = '' WHERE TRANSID = \(id + 2)")
        _ = try await service.synchronize()

        try db.execute("DELETE FROM SPLITTRANSACTIONS_V1 WHERE SPLITTRANSID = \(id + 2)")
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET TRANSAMOUNT = 7.34 WHERE TRANSID = \(id + 2)")
        let changedMembership = try await service.synchronize()
        XCTAssertEqual(changedMembership.protectedSplitTransactions, 1)
        XCTAssertEqual(changedMembership.updatedOnServer, 0)
        try db.execute("""
            INSERT INTO SPLITTRANSACTIONS_V1 (SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES)
            VALUES (\(id + 2), \(id + 2), \(id), 8.66, '')
            """)
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET TRANSAMOUNT = 16 WHERE TRANSID = \(id + 2)")

        let pullDB = try makeDatabase()
        let pullID = UUID()
        let pullService = try PocketBaseSyncService(
            db: pullDB, credentials: .init(server: server, identity: identity, password: password),
            databaseSessionID: pullID, sessionGuard: PocketBaseSyncSessionGuard(sessionID: pullID)
        )
        _ = try await pullService.synchronize()
        XCTAssertEqual(try pullDB.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2)") as? Int64, 1)
        XCTAssertEqual(try pullDB.scalar("SELECT count(*) FROM SPLITTRANSACTIONS_V1 WHERE TRANSID = \(id + 2)") as? Int64, 2)

        try pullDB.execute("""
            DELETE FROM _POCKETBASE_SYNC_BASELINE
            WHERE (COLLECTION = 'CHECKINGACCOUNT_V1' AND BUSINESS_ID = '\(id + 2)')
               OR (COLLECTION = 'SPLITTRANSACTIONS_V1' AND BUSINESS_ID IN ('\(id + 2)', '\(id + 3)'))
            """)
        _ = try await pullService.synchronize()
        XCTAssertEqual(try pullDB.scalar("""
            SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE
            WHERE (COLLECTION = 'CHECKINGACCOUNT_V1' AND BUSINESS_ID = '\(id + 2)')
               OR (COLLECTION = 'SPLITTRANSACTIONS_V1' AND BUSINESS_ID IN ('\(id + 2)', '\(id + 3)'))
            """) as? Int64, 3)
        try pullDB.execute("DELETE FROM SPLITTRANSACTIONS_V1 WHERE TRANSID = \(id + 2)")
        try pullDB.execute("DELETE FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2)")
        let deletionReport = try await pullService.synchronize()
        XCTAssertGreaterThan(deletionReport.unsupportedDeletions, 0)
        XCTAssertEqual(try pullDB.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2)") as? Int64, 0)

        let tagLink = try await request("/api/collections/TAGLINK_V1/records", method: "POST", body: [
            "TAGLINKID": id, "REFTYPE": "TransactionSplit", "REFID": id + 2, "TAGID": id
        ], token: token)
        let tagLinkID = try XCTUnwrap(tagLink["id"] as? String)
        let partialDB = try makeDatabase()
        let partialID = UUID()
        let partialService = try PocketBaseSyncService(
            db: partialDB, credentials: .init(server: server, identity: identity, password: password),
            databaseSessionID: partialID, sessionGuard: PocketBaseSyncSessionGuard(sessionID: partialID)
        )
        let partial = try await partialService.synchronize()
        XCTAssertGreaterThanOrEqual(partial.protectedSplitTransactions, 1)
        XCTAssertEqual(try partialDB.scalar("SELECT count(*) FROM ACCOUNTLIST_V1 WHERE ACCOUNTID = \(id)") as? Int64, 1)
        XCTAssertEqual(try partialDB.scalar("SELECT count(*) FROM PAYEE_V1 WHERE PAYEEID = \(id)") as? Int64, 1)
        XCTAssertEqual(try partialDB.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = \(id + 2)") as? Int64, 0)
        XCTAssertEqual(try partialDB.scalar("SELECT count(*) FROM SPLITTRANSACTIONS_V1 WHERE TRANSID = \(id + 2)") as? Int64, 0)
        var deleteTag = URLRequest(url: try XCTUnwrap(URL(string: server + "/api/collections/TAGLINK_V1/records/\(tagLinkID)")))
        deleteTag.httpMethod = "DELETE"
        deleteTag.setValue(token, forHTTPHeaderField: "Authorization")
        let (_, deleteResponse) = try await URLSession.shared.data(for: deleteTag)
        XCTAssertEqual((deleteResponse as? HTTPURLResponse)?.statusCode, 204)

        try db.execute("""
            INSERT INTO CHECKINGACCOUNT_V1
                (TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, STATUS,
                 TRANSACTIONNUMBER, NOTES, CATEGID, TRANSDATE, LASTUPDATEDTIME, DELETEDTIME,
                 FOLLOWUPID, TOTRANSAMOUNT, COLOR)
            VALUES (\(id + 4), \(id), -1, \(id), 'Withdrawal', 12.34, '', '', '', -1,
                    '2026-01-02', '', '', 0, 0, 0)
            """)
        try db.execute("""
            INSERT INTO SPLITTRANSACTIONS_V1 (SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES)
            VALUES (\(id + 4), \(id + 4), \(id), 5, ''), (\(id + 5), \(id + 4), \(id), 7.34, '')
            """)
        let failingService = try PocketBaseSyncService(
            db: db, credentials: .init(server: server, identity: identity, password: password),
            databaseSessionID: sessionID, sessionGuard: PocketBaseSyncSessionGuard(sessionID: sessionID),
            transport: { request in
                var modified = request
                if request.url?.path == "/api/batch" {
                    let body = try XCTUnwrap(request.httpBody)
                    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
                    var requests = try XCTUnwrap(object["requests"] as? [[String: Any]])
                    var last = try XCTUnwrap(requests.last)
                    var fields = try XCTUnwrap(last["body"] as? [String: Any])
                    fields["SPLITTRANSID"] = 0
                    last["body"] = fields
                    requests[requests.count - 1] = last
                    object["requests"] = requests
                    modified.httpBody = try JSONSerialization.data(withJSONObject: object)
                }
                let (data, response) = try await URLSession.shared.data(for: modified)
                return (data, try XCTUnwrap(response as? HTTPURLResponse))
            }
        )
        do {
            _ = try await failingService.synchronize()
            XCTFail("Expected the invalid batch to fail")
        } catch let error as PocketBaseSyncError {
            XCTAssertEqual(error.partialReport?.createdOnServer, 0)
        }
        let missingParent = try await request("/api/collections/CHECKINGACCOUNT_V1/records?filter=TRANSID%3D\(id + 4)",
                                              method: "GET", token: token)
        let missingSplits = try await request("/api/collections/SPLITTRANSACTIONS_V1/records?filter=TRANSID%3D\(id + 4)",
                                              method: "GET", token: token)
        XCTAssertEqual((missingParent["items"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual((missingSplits["items"] as? [[String: Any]])?.count, 0)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pocketbase-sync-\(UUID().uuidString).mmb")
        addTeardownBlock { try FileManager.default.removeItem(at: file) }
        let uiDB = try makeDatabase(path: file.path)
        let vm = ViewModel()
        vm.db = uiDB
        vm.databaseURL = file
        vm.isDatabaseConnected = true
        vm.beginDatabaseSession()
        let preference = Preference()
        await vm.loadCurrencyList(preference)
        XCTAssertTrue(vm.currencyList.data.readyValue?.isEmpty == true)
        let revision = vm.dataRevision
        let uiSync = Task {
            await vm.synchronizePocketBase(.init(server: server, identity: identity, password: password),
                                           preference: preference)
        }
        await Task.yield()
        XCTAssertTrue(vm.pocketBaseSyncInProgress)
        await uiSync.value
        XCTAssertFalse(vm.pocketBaseSyncInProgress)
        XCTAssertNil(vm.pocketBaseSyncError)
        XCTAssertGreaterThan(vm.pocketBaseSyncReport?.insertedLocally ?? 0, 0)
        XCTAssertNotEqual(vm.dataRevision, revision)
        XCTAssertNotNil(vm.currencyList.data.readyValue?[DataId(id)])
    }

    func testExistingBusinessKeyWithDifferentDataIsReportedAsConflict() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Local dollar")
        let remoteCurrency = currencyRecord(name: "Remote dollar")
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([remoteCurrency])]
        )
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()

        XCTAssertEqual(report.conflicts, 1)
        let creates = await mock.creates()
        XCTAssertEqual(creates.count, 0)
        XCTAssertEqual(
            try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = 1") as? String,
            "Local dollar"
        )
    }

    func testConflictChoicesUseSelectedVersionAndSaveBaseline() async throws {
        for choice in [PocketBaseConflictChoice.local, .remote] {
            let db = try makeDatabase()
            try insertCurrency(into: db, name: "Local dollar")
            let mock = PocketBaseHTTPMock(remoteItems: [
                "CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Remote dollar")])
            ])
            let (service, _) = try makeService(db: db, mock: mock)
            let review = try await service.synchronize()
            let conflict = try XCTUnwrap(review.reviewConflicts.first)
            XCTAssertEqual(review.blockingConflicts, 1)

            let report = try await service.synchronize(resolutions: [.init(conflict: conflict, choice: choice)])
            XCTAssertTrue(report.reviewConflicts.isEmpty)
            XCTAssertEqual(report.updatedOnServer, choice == .local ? 1 : 0)
            XCTAssertEqual(report.updatedLocally, choice == .remote ? 1 : 0)
            XCTAssertEqual(try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = 1") as? String,
                           choice == .local ? "Local dollar" : "Remote dollar")
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE") as? Int64, 1)
            let unchanged = try await service.synchronize()
            XCTAssertEqual(unchanged.conflicts, 0)
        }
    }

    func testConflictChoiceIsRejectedIfLocalOrRemoteChanged() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Local dollar")
        let mock = PocketBaseHTTPMock(remoteItems: [
            "CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Remote dollar")])
        ])
        let (service, _) = try makeService(db: db, mock: mock)
        let review = try await service.synchronize()
        let conflict = try XCTUnwrap(review.reviewConflicts.first)
        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYNAME = 'Changed locally' WHERE CURRENCYID = 1")
        do {
            _ = try await service.synchronize(resolutions: [.init(conflict: conflict, choice: .remote)])
            XCTFail("Expected stale choice to be rejected")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("reviewed conflict"))
            XCTAssertEqual(error.partialReport?.updatedLocally, 0)
            XCTAssertEqual(error.partialReport?.updatedOnServer, 0)
        }
        XCTAssertEqual(try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = 1") as? String,
                       "Changed locally")
    }

    func testReviewedServerRecordIsRecheckedBeforeWrites() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Local dollar")
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Remote dollar")])],
            changeBeforeRecordGet: true
        )
        let (service, _) = try makeService(db: db, mock: mock)
        let review = try await service.synchronize()
        let conflict = try XCTUnwrap(review.reviewConflicts.first)
        do {
            _ = try await service.synchronize(resolutions: [.init(conflict: conflict, choice: .remote)])
            XCTFail("Expected changed server record to be rejected")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("changed while resolving"))
            XCTAssertEqual(error.partialReport?.updatedLocally, 0)
            XCTAssertEqual(error.partialReport?.updatedOnServer, 0)
        }
        XCTAssertEqual(try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = 1") as? String, "Local dollar")
    }

    func testSkippedConflictAlsoSkipsDependentAccount() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Local dollar")
        let mock = PocketBaseHTTPMock(remoteItems: [
            "CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Remote dollar")]),
            "ACCOUNTLIST_V1": try jsonData([accountRecord(id: 30, name: "Checking")]),
            "PAYEE_V1": try jsonData([payeeRecord(id: 20)])
        ])
        let (service, _) = try makeService(db: db, mock: mock)
        let review = try await service.synchronize()
        let conflict = try XCTUnwrap(review.reviewConflicts.first)
        let report = try await service.synchronize(resolutions: [.init(conflict: conflict, choice: .skip)])

        XCTAssertEqual(report.blockingConflicts, 0)
        XCTAssertGreaterThanOrEqual(report.skippedRecords, 2)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM ACCOUNTLIST_V1") as? Int64, 0)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM PAYEE_V1") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE WHERE COLLECTION IN ('CURRENCYFORMATS_V1', 'ACCOUNTLIST_V1')") as? Int64, 0)
    }

    func testDifferentAccountIDsWithSameNameAndDependentsAreSkipped() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("""
            INSERT INTO ACCOUNTLIST_V1 (ACCOUNTID, ACCOUNTNAME, ACCOUNTTYPE, STATUS, FAVORITEACCT, CURRENCYID)
            VALUES (30, 'Checking', 'Checking', 'Open', 'FALSE', 1)
            """)
        let transaction: [String: Any] = [
            "id": "transaction", "TRANSID": 40, "ACCOUNTID": 31, "TOACCOUNTID": -1, "PAYEEID": 20,
            "TRANSCODE": "Withdrawal", "TRANSAMOUNT": 12, "STATUS": "", "TRANSACTIONNUMBER": "", "NOTES": "",
            "CATEGID": -1, "TRANSDATE": "2026-01-02", "LASTUPDATEDTIME": "", "DELETEDTIME": "",
            "FOLLOWUPID": 0, "TOTRANSAMOUNT": 0, "COLOR": 0
        ]
        let mock = PocketBaseHTTPMock(remoteItems: [
            "ACCOUNTLIST_V1": try jsonData([accountRecord(id: 31, name: "checking")]),
            "PAYEE_V1": try jsonData([payeeRecord(id: 20)]),
            "CHECKINGACCOUNT_V1": try jsonData([transaction])
        ])
        let (service, _) = try makeService(db: db, mock: mock)
        let report = try await service.synchronize()

        XCTAssertEqual(report.blockingConflicts, 0)
        XCTAssertGreaterThanOrEqual(report.skippedRecords, 3)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM ACCOUNTLIST_V1 WHERE ACCOUNTID = 31") as? Int64, 0)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM PAYEE_V1 WHERE PAYEEID = 20") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1") as? Int64, 0)
        let creates = await mock.creates()
        XCTAssertFalse(creates.contains { $0.collection == "ACCOUNTLIST_V1" })
    }

    func testSkippedCategorySkipsEntireDependentSplitGroup() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Local', 1, -1)")
        let category: [String: Any] = ["id": "category", "CATEGID": 10, "CATEGNAME": "Remote", "ACTIVE": 1, "PARENTID": -1]
        let parent: [String: Any] = [
            "id": "transaction", "TRANSID": 40, "ACCOUNTID": 30, "TOACCOUNTID": -1, "PAYEEID": 20,
            "TRANSCODE": "Withdrawal", "TRANSAMOUNT": 12, "STATUS": "", "TRANSACTIONNUMBER": "", "NOTES": "",
            "CATEGID": -1, "TRANSDATE": "2026-01-02", "LASTUPDATEDTIME": "", "DELETEDTIME": "",
            "FOLLOWUPID": 0, "TOTRANSAMOUNT": 0, "COLOR": 0
        ]
        let split: [String: Any] = [
            "id": "split", "SPLITTRANSID": 50, "TRANSID": 40, "CATEGID": 10, "SPLITTRANSAMOUNT": 12, "NOTES": ""
        ]
        let mock = PocketBaseHTTPMock(remoteItems: [
            "CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Test dollar")]),
            "CATEGORY_V1": try jsonData([category]), "ACCOUNTLIST_V1": try jsonData([accountRecord(id: 30, name: "Checking")]),
            "PAYEE_V1": try jsonData([payeeRecord(id: 20)]), "CHECKINGACCOUNT_V1": try jsonData([parent]),
            "SPLITTRANSACTIONS_V1": try jsonData([split])
        ])
        let (service, _) = try makeService(db: db, mock: mock)
        let review = try await service.synchronize()
        let conflict = try XCTUnwrap(review.reviewConflicts.first)
        let report = try await service.synchronize(resolutions: [.init(conflict: conflict, choice: .skip)])

        XCTAssertGreaterThanOrEqual(report.skippedRecords, 3)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM ACCOUNTLIST_V1") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1") as? Int64, 0)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM SPLITTRANSACTIONS_V1") as? Int64, 0)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE WHERE COLLECTION IN ('CATEGORY_V1', 'CHECKINGACCOUNT_V1', 'SPLITTRANSACTIONS_V1')") as? Int64, 0)
    }

    func testDatabaseMetadataIsNotSynchronizedByRecordID() async throws {
        let db = try makeDatabase()
        try db.execute("INSERT INTO INFOTABLE_V1 (INFOID, INFONAME, INFOVALUE) VALUES (6, 'UID', 'local-identity')")
        let mock = PocketBaseHTTPMock(remoteItems: ["INFOTABLE_V1": try jsonData([[
            "id": "remote-info", "INFOID": 6, "INFONAME": "UID", "INFOVALUE": "remote-identity"
        ]])])
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.conflicts, 0)
        XCTAssertTrue(report.unsupportedCollections.contains("INFOTABLE_V1"))
        XCTAssertEqual(try db.scalar("SELECT INFOVALUE FROM INFOTABLE_V1 WHERE INFOID = 6") as? String,
                       "local-identity")
        let creates = await mock.creates()
        XCTAssertTrue(creates.isEmpty)
    }

    func testInvalidSplitTotalIsSkipped() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try makeSplitFixtureDependenciesSyncable(db)
        try db.execute("UPDATE SPLITTRANSACTIONS_V1 SET SPLITTRANSAMOUNT = 9 WHERE SPLITTRANSID = 50")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.protectedSplitTransactions, 1)
        XCTAssertTrue(report.issues.contains { $0.message.contains("split amounts") })
        let creates = await mock.creates()
        XCTAssertEqual(creates.map(\.collection), ["CURRENCYFORMATS_V1", "CATEGORY_V1", "PAYEE_V1", "ACCOUNTLIST_V1"])
    }

    func testShareCommissionSplitIsNotTreatedAsTransaction() async throws {
        let db = try makeDatabase()
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Category', 1, -1)")
        try db.execute("INSERT INTO SHAREINFO_V1 (SHAREINFOID, CHECKINGACCOUNTID) VALUES (40, 100)")
        try db.execute("""
            INSERT INTO SPLITTRANSACTIONS_V1 (SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES)
            VALUES (50, 40, 10, 5, '')
            """)
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.protectedSplitTransactions, 1)
        let creates = await mock.creates()
        XCTAssertEqual(creates.map(\.collection), ["CATEGORY_V1"])
    }

    func testSplitParentIDCollidingWithShareIsProtected() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try makeSplitFixtureDependenciesSyncable(db)
        try db.execute("INSERT INTO SHAREINFO_V1 (SHAREINFOID, CHECKINGACCOUNTID) VALUES (40, 100)")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.protectedSplitTransactions, 1)
        let creates = await mock.creates()
        XCTAssertFalse(creates.contains { $0.collection == "CHECKINGACCOUNT_V1" || $0.collection == "SPLITTRANSACTIONS_V1" })
    }

    func testSplitWithMissingParentBlocksWrites() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try db.execute("DELETE FROM CHECKINGACCOUNT_V1 WHERE TRANSID = 40")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected orphan split to be rejected")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("references a missing transaction"))
        }
        let creates = await mock.creates()
        XCTAssertTrue(creates.isEmpty)
    }

    func testSplitAttachmentIsNotSynced() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try makeSplitFixtureDependenciesSyncable(db)
        try db.execute("""
            INSERT INTO ATTACHMENT_V1 (ATTACHMENTID, REFTYPE, REFID, FILENAME)
            VALUES (1, 'TransactionSplit', 50, 'receipt.pdf')
            """)
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.protectedSplitTransactions, 1)
        let creates = await mock.creates()
        XCTAssertEqual(creates.map(\.collection), ["CURRENCYFORMATS_V1", "CATEGORY_V1", "PAYEE_V1", "ACCOUNTLIST_V1"])
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE WHERE COLLECTION IN ('CHECKINGACCOUNT_V1', 'SPLITTRANSACTIONS_V1')") as? Int64, 0)
    }

    func testSplitTagIsNotSynced() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try makeSplitFixtureDependenciesSyncable(db)
        try db.execute("INSERT INTO TAG_V1 (TAGID, TAGNAME) VALUES (1, 'Tag')")
        try db.execute("""
            INSERT INTO TAGLINK_V1 (TAGLINKID, REFTYPE, REFID, TAGID)
            VALUES (1, 'TransactionSplit', 50, 1)
            """)
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.protectedSplitTransactions, 1)
        let creates = await mock.creates()
        XCTAssertFalse(creates.contains { $0.collection == "CHECKINGACCOUNT_V1" || $0.collection == "SPLITTRANSACTIONS_V1" })
    }

    @MainActor
    func testRemoteLinkedTransactionsDoNotBlockAccountAndPayeeImport() async throws {
        let db = try makeDatabase()
        let currency = currencyRecord(name: "Test dollar")
        let category: [String: Any] = [
            "id": "category", "CATEGID": 10, "CATEGNAME": "Category", "ACTIVE": 1, "PARENTID": -1
        ]
        let payee: [String: Any] = [
            "id": "payee", "PAYEEID": 20, "PAYEENAME": "Shop", "CATEGID": 10,
            "NUMBER": "", "WEBSITE": "", "NOTES": "", "ACTIVE": 1, "PATTERN": ""
        ]
        let account: [String: Any] = [
            "id": "account", "ACCOUNTID": 30, "ACCOUNTNAME": "Checking", "ACCOUNTTYPE": "Checking",
            "ACCOUNTNUM": "", "STATUS": "Open", "NOTES": "", "HELDAT": "", "WEBSITE": "",
            "CONTACTINFO": "", "ACCESSINFO": "", "INITIALBAL": 0, "INITIALDATE": "",
            "FAVORITEACCT": "FALSE", "CURRENCYID": 1, "STATEMENTLOCKED": 0, "STATEMENTDATE": "",
            "MINIMUMBALANCE": 0, "CREDITLIMIT": 0, "INTERESTRATE": 0, "PAYMENTDUEDATE": "", "MINIMUMPAYMENT": 0
        ]
        func transaction(_ id: Int) -> [String: Any] {
            [
                "id": "transaction\(id)", "TRANSID": id, "ACCOUNTID": 30, "TOACCOUNTID": -1, "PAYEEID": 20,
                "TRANSCODE": "Withdrawal", "TRANSAMOUNT": 12, "STATUS": "", "TRANSACTIONNUMBER": "", "NOTES": "",
                "CATEGID": 10, "TRANSDATE": "2026-01-02", "LASTUPDATEDTIME": "", "DELETEDTIME": "",
                "FOLLOWUPID": 0, "TOTRANSAMOUNT": 0, "COLOR": 0
            ]
        }
        let split: [String: Any] = [
            "id": "split", "SPLITTRANSID": 50, "TRANSID": 40, "CATEGID": 10,
            "SPLITTRANSAMOUNT": 12, "NOTES": ""
        ]
        let links: [[String: Any]] = [
            ["id": "split-tag", "TAGLINKID": 1, "REFTYPE": "TransactionSplit", "REFID": 50, "TAGID": 1],
            ["id": "transaction-tag", "TAGLINKID": 2, "REFTYPE": "Transaction", "REFID": 41, "TAGID": 1]
        ]
        let mock = PocketBaseHTTPMock(remoteItems: [
            "CURRENCYFORMATS_V1": try jsonData([currency]), "CATEGORY_V1": try jsonData([category]),
            "PAYEE_V1": try jsonData([payee]), "ACCOUNTLIST_V1": try jsonData([account]),
            "CHECKINGACCOUNT_V1": try jsonData([transaction(40), transaction(41), transaction(42)]),
            "SPLITTRANSACTIONS_V1": try jsonData([split]), "TAGLINK_V1": try jsonData(links)
        ])
        var updates: [PocketBaseSyncProgress] = []
        let (service, _) = try makeService(db: db, mock: mock, onProgress: { updates.append($0) })

        let report = try await service.synchronize()
        XCTAssertEqual(report.protectedSplitTransactions, 1)
        XCTAssertEqual(report.protectedTransactions, 1)
        XCTAssertEqual(report.insertedLocally, 5)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM ACCOUNTLIST_V1 WHERE ACCOUNTID = 30") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM PAYEE_V1 WHERE PAYEEID = 20") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID IN (40, 41)") as? Int64, 0)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM CHECKINGACCOUNT_V1 WHERE TRANSID = 42") as? Int64, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM SPLITTRANSACTIONS_V1") as? Int64, 0)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE WHERE COLLECTION = 'CHECKINGACCOUNT_V1' AND BUSINESS_ID IN ('40', '41')") as? Int64, 0)
        XCTAssertTrue(updates.contains { $0.stage == .importing && $0.collection == "PAYEE_V1" && $0.completed == 1 && $0.total == 1 })
    }

    func testRemoteChangeBeforeUpdateStopsWithoutOverwriting() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Test dollar")])],
            changeBeforeRecordGet: true
        )
        let (service, _) = try makeService(db: db, mock: mock)
        _ = try await service.synchronize()
        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYNAME = 'Local edit' WHERE CURRENCYID = 1")

        do {
            _ = try await service.synchronize()
            XCTFail("Expected a concurrent server edit to stop the update")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("changed on the server"))
            XCTAssertEqual(error.partialReport?.updatedOnServer, 0)
        }
    }

    func testServicesCannotSynchronizeConcurrentlyAcrossSessions() async throws {
        let db = try makeDatabase()
        let mock = PocketBaseHTTPMock()
        let sessionID = UUID()
        let guardToken = PocketBaseSyncSessionGuard(sessionID: sessionID)
        let pause = SyncRequestPause()
        let first = try PocketBaseSyncService(
            db: db, credentials: .init(server: "https://pocketbase.test", identity: "sync@example.test", password: "test-password"),
            databaseSessionID: sessionID, sessionGuard: guardToken,
            transport: { request in
                if request.url?.path == "/api/collections/users/auth-with-password" {
                    await pause.suspend()
                }
                return try await mock.send(request)
            }
        )
        let (second, _) = try makeService(db: db, mock: mock, sessionID: sessionID, sessionGuard: guardToken)
        let (otherSession, _) = try makeService(db: db, mock: mock)
        let firstRun = Task { try await first.synchronize() }
        await pause.waitUntilSuspended()

        for service in [second, otherSession] {
            do {
                _ = try await service.synchronize()
                XCTFail("Expected a concurrent sync to be rejected")
            } catch let error as PocketBaseSyncError {
                switch error {
                case .alreadyRunning: break
                default: XCTFail("Unexpected error: \(error)")
                }
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        await pause.resume()
        _ = try await firstRun.value
        _ = try await second.synchronize()
    }

    @MainActor
    func testReloadIgnoresInFlightListResults() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let vm = ViewModel()
        vm.db = db
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        vm.currencyList.name = .init(table: CurrencyRepository.table) { row in
            started.signal()
            release.wait()
            return CurrencyRepository.fetchData(row).localizedName()
        }
        let load = Task { await vm.loadCurrencyList(Preference()) }
        let didStart = await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: started.wait(timeout: .now() + 10) == .success)
            }
        }
        guard didStart else {
            release.signal()
            await load.value
            XCTFail("The initial currency load did not start")
            return
        }
        vm.invalidateLoadedData()
        vm.currencyList.state = .loading
        vm.currencyList.name.state = .loading
        release.signal()
        await load.value

        XCTAssertEqual(vm.currencyList.state, .loading)
        XCTAssertEqual(vm.currencyList.name.state, .loading)
        XCTAssertTrue(vm.currencyList.name.value.isEmpty)
        vm.invalidateLoadedData()
        await vm.loadCurrencyList(Preference())
        XCTAssertEqual(vm.currencyList.name.readyValue?.count, 1)
    }

    func testNullUpdateIsRejectedBeforeAnyServerWrites() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Test dollar")])]
        )
        let (service, _) = try makeService(db: db, mock: mock)
        _ = try await service.synchronize()
        try db.execute("UPDATE CURRENCYFORMATS_V1 SET PFX_SYMBOL = NULL WHERE CURRENCYID = 1")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Category', 1, -1)")

        do {
            _ = try await service.synchronize()
            XCTFail("Expected an unrepresentable null update")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("null update"))
            XCTAssertEqual(error.partialReport?.createdOnServer, 0)
            XCTAssertEqual(error.partialReport?.updatedOnServer, 0)
            let creates = await mock.creates()
            XCTAssertTrue(creates.isEmpty)
        }
    }

    func testConflictPreventsCreatingDependentRecords() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Local dollar")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Category', 1, -1)")
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([currencyRecord(name: "Remote dollar")])]
        )
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()

        XCTAssertEqual(report.conflicts, 1)
        let creates = await mock.creates()
        XCTAssertTrue(creates.isEmpty)
    }

    func testServerNormalizationDoesNotCommitBaseline() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let mock = PocketBaseHTTPMock(normalizePrefix: true)
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected a server round-trip mismatch")
        } catch let error as PocketBaseSyncError {
            let report = try XCTUnwrap(error.partialReport)
            XCTAssertEqual(report.createdOnServer, 1)
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE") as? Int64, 0)
        }
    }

    func testNullCreateIsRejectedBeforeAnyServerWrites() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Category', 1, NULL)")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected an unrepresentable NULL create")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("CATEGORY_V1 record 10 contains NULL in PARENTID"))
            XCTAssertEqual(error.partialReport?.createdOnServer, 0)
            let creates = await mock.creates()
            XCTAssertTrue(creates.isEmpty)
        }
    }

    func testUnsafeIntegerIsRejectedBeforeAnyServerWrites() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYID = 9007199254740993 WHERE CURRENCYID = 1")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected an unsafe integer to be rejected")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("outside PocketBase's safe range"))
            XCTAssertEqual(error.partialReport?.createdOnServer, 0)
            let creates = await mock.creates()
            XCTAssertTrue(creates.isEmpty)
        }
    }

    func testMaximumSafeIntegerCanBeUploaded() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("UPDATE CURRENCYFORMATS_V1 SET CURRENCYID = 9007199254740991 WHERE CURRENCYID = 1")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.createdOnServer, 1)
    }

    func testNumericTextFieldFromServerIsRejected() async throws {
        let db = try makeDatabase()
        var remoteCurrency = currencyRecord(name: "Test dollar")
        remoteCurrency["CURRENCYNAME"] = 123
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([remoteCurrency])]
        )
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected invalid remote field type")
        } catch let error as PocketBaseSyncError {
            XCTAssertNotNil(error.partialReport)
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM CURRENCYFORMATS_V1") as? Int64, 0)
        }
    }

    func testFailedImportRollsBackAllLocalChangesAndBaselines() async throws {
        let db = try makeDatabase()
        var first = currencyRecord(name: "First")
        var second = currencyRecord(name: "Second")
        first["id"] = "remote-first"
        second["id"] = "remote-second"
        second["CURRENCYID"] = 2
        let mock = PocketBaseHTTPMock(
            remoteItems: ["CURRENCYFORMATS_V1": try jsonData([first, second])]
        )
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected a duplicate currency symbol to fail the import")
        } catch let error as PocketBaseSyncError {
            XCTAssertEqual(error.partialReport?.insertedLocally, 0)
            XCTAssertTrue(error.localizedDescription.contains("Processing CURRENCYFORMATS_V1 record 2"))
            XCTAssertTrue(error.localizedDescription.contains("SQLite error 19"))
            XCTAssertTrue(error.localizedDescription.contains("UNIQUE constraint failed"))
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM CURRENCYFORMATS_V1") as? Int64, 0)
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE") as? Int64, 0)
        }
    }

    func testSQLiteImportErrorReportsContextAfterServerCreate() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("""
            CREATE TRIGGER reject_test_category BEFORE INSERT ON CATEGORY_V1
            BEGIN SELECT RAISE(ABORT, 'test import failure'); END
            """)
        let category: [String: Any] = [
            "id": "category", "CATEGID": 10, "CATEGNAME": "Category", "ACTIVE": 1, "PARENTID": -1
        ]
        let mock = PocketBaseHTTPMock(remoteItems: ["CATEGORY_V1": try jsonData([category])])
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected the injected local import failure")
        } catch let error as PocketBaseSyncError {
            XCTAssertEqual(error.partialReport?.createdOnServer, 1)
            XCTAssertEqual(error.partialReport?.insertedLocally, 0)
            XCTAssertTrue(error.localizedDescription.contains("Processing CATEGORY_V1 record 10"))
            XCTAssertTrue(error.localizedDescription.contains("SQLite error 19: test import failure"))
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM CATEGORY_V1") as? Int64, 0)
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE") as? Int64, 0)
        }
    }

    @MainActor
    func testCreatesFollowCurrencyCategoryAccountTransactionDependencies() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("""
            INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Root', 1, -1);
            """)
        try db.execute("""
            INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (11, 'Child', 1, 10);
            """)
        try db.execute("""
            INSERT INTO PAYEE_V1 (PAYEEID, PAYEENAME, CATEGID, ACTIVE) VALUES (20, 'Shop', 11, 1);
            """)
        try db.execute("""
            INSERT INTO ACCOUNTLIST_V1
                (ACCOUNTID, ACCOUNTNAME, ACCOUNTTYPE, STATUS, FAVORITEACCT, CURRENCYID)
            VALUES (30, 'Checking', 'Checking', 'Open', 'FALSE', 1);
            """)
        try db.execute("""
            INSERT INTO CHECKINGACCOUNT_V1
                (TRANSID, ACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT)
            VALUES (40, 30, 20, 'Withdrawal', 12.34);
            """)
        try db.execute("UPDATE PAYEE_V1 SET NUMBER = '', WEBSITE = '', NOTES = '', PATTERN = ''")
        try db.execute("""
            UPDATE ACCOUNTLIST_V1 SET ACCOUNTNUM = '', NOTES = '', HELDAT = '', WEBSITE = '',
                CONTACTINFO = '', ACCESSINFO = '', INITIALBAL = 0, INITIALDATE = '', STATEMENTLOCKED = 0,
                STATEMENTDATE = '', MINIMUMBALANCE = 0, CREDITLIMIT = 0, INTERESTRATE = 0,
                PAYMENTDUEDATE = '', MINIMUMPAYMENT = 0
            """)
        try db.execute("""
            UPDATE CHECKINGACCOUNT_V1 SET TOACCOUNTID = 999, STATUS = '', TRANSACTIONNUMBER = '',
                NOTES = '', CATEGID = 0, TRANSDATE = '', LASTUPDATEDTIME = '', DELETEDTIME = '',
                FOLLOWUPID = 0, TOTRANSAMOUNT = 0, COLOR = 0
            """)
        let mock = PocketBaseHTTPMock()
        var updates: [PocketBaseSyncProgress] = []
        let (service, _) = try makeService(db: db, mock: mock, onProgress: { updates.append($0) })

        _ = try await service.synchronize()

        let creates = await mock.creates()
        let collections = creates.map(\.collection)
        XCTAssertEqual(
            collections,
            ["CURRENCYFORMATS_V1", "CATEGORY_V1", "CATEGORY_V1", "PAYEE_V1", "ACCOUNTLIST_V1", "CHECKINGACCOUNT_V1"]
        )
        XCTAssertEqual(creates.filter { $0.collection == "CATEGORY_V1" }.map(\.businessId), ["10", "11"])
        XCTAssertEqual(try db.scalar("SELECT TOACCOUNTID FROM CHECKINGACCOUNT_V1 WHERE TRANSID = 40") as? Int64, 999)
        XCTAssertTrue(updates.contains { $0.stage == .readingServer && $0.collection == "ACCOUNTLIST_V1" &&
            $0.completed == 0 && $0.total == 0 && $0.tablesCompleted == 4 && $0.tableCount == 15 })
        XCTAssertTrue(updates.contains { $0.stage == .creatingServer && $0.collection == "CATEGORY_V1" &&
            $0.completed == 2 && $0.total == 2 && $0.tablesCompleted == 2 && $0.tableCount == 5 })
        XCTAssertTrue(updates.contains { $0.stage == .importing && $0.collection == "ACCOUNTLIST_V1" &&
            $0.completed == 1 && $0.total == 1 && $0.tablesCompleted == 4 && $0.tableCount == 5 })
        XCTAssertEqual(updates.last?.stage, .importing)
    }

    func testMissingTransferDestinationStopsBeforeWrites() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try db.execute("DELETE FROM SPLITTRANSACTIONS_V1")
        try db.execute("UPDATE CHECKINGACCOUNT_V1 SET TRANSCODE = 'Transfer', TOACCOUNTID = 999 WHERE TRANSID = 40")
        let mock = PocketBaseHTTPMock()
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected the missing transfer destination to be rejected")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("Transaction 40"))
            XCTAssertTrue(error.localizedDescription.contains("destination account 999"))
        }
        let creates = await mock.creates()
        XCTAssertTrue(creates.isEmpty)
    }

    func testTransferDestinationCanExistOnlyOnServer() async throws {
        let db = try makeDatabase()
        try insertSplitFixture(into: db)
        try db.execute("DELETE FROM SPLITTRANSACTIONS_V1")
        try db.execute("UPDATE PAYEE_V1 SET NUMBER = '', WEBSITE = '', NOTES = '', PATTERN = ''")
        try db.execute("""
            UPDATE ACCOUNTLIST_V1 SET ACCOUNTNUM = '', NOTES = '', HELDAT = '', WEBSITE = '',
                CONTACTINFO = '', ACCESSINFO = '', INITIALBAL = 0, INITIALDATE = '', STATEMENTLOCKED = 0,
                STATEMENTDATE = '', MINIMUMBALANCE = 0, CREDITLIMIT = 0, INTERESTRATE = 0,
                PAYMENTDUEDATE = '', MINIMUMPAYMENT = 0
            """)
        try db.execute("""
            UPDATE CHECKINGACCOUNT_V1 SET TRANSCODE = 'Transfer', TOACCOUNTID = 31, TRANSACTIONNUMBER = '',
                NOTES = '', CATEGID = 10, FOLLOWUPID = 0, TOTRANSAMOUNT = 12, COLOR = 0 WHERE TRANSID = 40
            """)
        let account: [String: Any] = [
            "id": "remote-account", "ACCOUNTID": 31, "ACCOUNTNAME": "Destination",
            "ACCOUNTTYPE": "Checking", "ACCOUNTNUM": "", "STATUS": "Open", "NOTES": "",
            "HELDAT": "", "WEBSITE": "", "CONTACTINFO": "", "ACCESSINFO": "", "INITIALBAL": 0,
            "INITIALDATE": "", "FAVORITEACCT": "FALSE", "CURRENCYID": 1, "STATEMENTLOCKED": 0,
            "STATEMENTDATE": "", "MINIMUMBALANCE": 0, "CREDITLIMIT": 0, "INTERESTRATE": 0,
            "PAYMENTDUEDATE": "", "MINIMUMPAYMENT": 0
        ]
        let mock = PocketBaseHTTPMock(remoteItems: ["ACCOUNTLIST_V1": try jsonData([account])])
        let (service, _) = try makeService(db: db, mock: mock)

        let report = try await service.synchronize()
        XCTAssertEqual(report.insertedLocally, 1)
        XCTAssertEqual(try db.scalar("SELECT count(*) FROM ACCOUNTLIST_V1 WHERE ACCOUNTID = 31") as? Int64, 1)
        let creates = await mock.creates()
        let collections = creates.map(\.collection)
        XCTAssertLessThan(try XCTUnwrap(collections.firstIndex(of: "ACCOUNTLIST_V1")),
                          try XCTUnwrap(collections.firstIndex(of: "CHECKINGACCOUNT_V1")))
    }

    func testTransportFailureOnCreateReportsPossibleServerWrite() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let mock = PocketBaseHTTPMock(failFirstCreate: true)
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected an uncertain write failure")
        } catch let error as PocketBaseSyncError {
            let report = try XCTUnwrap(error.partialReport)
            XCTAssertTrue(report.mayHaveUnconfirmedServerWrite)
            XCTAssertEqual(report.createdOnServer, 0)
            XCTAssertEqual(
                try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = 1") as? String,
                "Test dollar"
            )
        }
        let (retry, _) = try makeService(db: db, mock: mock)
        let retryReport = try await retry.synchronize()
        XCTAssertEqual(retryReport.createdOnServer, 1)
    }

    func testSessionInvalidatedAfterServerCreatePreventsLocalBaselineCommit() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let sessionID = UUID()
        let guardToken = PocketBaseSyncSessionGuard(sessionID: sessionID)
        let mock = PocketBaseHTTPMock(onCreate: { guardToken.invalidate() })
        let (service, _) = try makeService(
            db: db,
            mock: mock,
            sessionID: sessionID,
            sessionGuard: guardToken
        )

        do {
            _ = try await service.synchronize()
            XCTFail("Expected the invalidated database session to stop synchronization")
        } catch let error as PocketBaseSyncError {
            let report = try XCTUnwrap(error.partialReport)
            XCTAssertEqual(report.createdOnServer, 1)
            XCTAssertEqual(report.insertedLocally, 0)
            XCTAssertEqual(
                try db.scalar("SELECT CURRENCYNAME FROM CURRENCYFORMATS_V1 WHERE CURRENCYID = 1") as? String,
                "Test dollar"
            )
            XCTAssertEqual(
                try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE") as? Int64,
                0
            )
        }
    }

    func testConcurrentBaselineChangeStopsSyncAfterServerWrite() async throws {
        let db = try makeDatabase()
        try insertCurrency(into: db, name: "Test dollar")
        let mock = PocketBaseHTTPMock(onCreate: {
            do {
                try db.execute("""
                    INSERT INTO _POCKETBASE_SYNC_BASELINE (INSTANCE_KEY, COLLECTION, BUSINESS_ID, SNAPSHOT)
                    VALUES ('https://pocketbase.test|sync@example.test', 'CATEGORY_V1', '99', '{}')
                    """)
            } catch {
                XCTFail("Could not simulate concurrent sync history change: \(error)")
            }
        })
        let (service, _) = try makeService(db: db, mock: mock)

        do {
            _ = try await service.synchronize()
            XCTFail("Expected a concurrent sync history change to stop synchronization")
        } catch let error as PocketBaseSyncError {
            XCTAssertTrue(error.localizedDescription.contains("sync history changed"))
            XCTAssertEqual(error.partialReport?.createdOnServer, 1)
            XCTAssertEqual(try db.scalar("SELECT count(*) FROM _POCKETBASE_SYNC_BASELINE") as? Int64, 1)
        }
    }

    @MainActor
    func testClosingOrReplacingDatabaseInvalidatesSyncSession() async throws {
        let vm = ViewModel()
        XCTAssertTrue(vm.openDatabase(at: nil, isNew: true))
        let firstDB = try XCTUnwrap(vm.db)
        let firstGuard = try XCTUnwrap(vm.pocketBaseSyncSessionGuard)
        let firstID = vm.databaseSessionID
        let mock = PocketBaseHTTPMock()
        let (firstService, _) = try makeService(db: firstDB, mock: mock, sessionID: firstID, sessionGuard: firstGuard)

        XCTAssertTrue(vm.openDatabase(at: nil, isNew: true))
        let secondDB = try XCTUnwrap(vm.db)
        let secondGuard = try XCTUnwrap(vm.pocketBaseSyncSessionGuard)
        XCTAssertNotEqual(vm.databaseSessionID, firstID)
        let (secondService, _) = try makeService(db: secondDB, mock: mock, sessionID: vm.databaseSessionID,
                                                 sessionGuard: secondGuard)
        vm.closeDatabase()
        XCTAssertNil(vm.pocketBaseSyncSessionGuard)

        for service in [firstService, secondService] {
            do {
                _ = try await service.synchronize()
                XCTFail("Expected an invalidated database session")
            } catch let error as PocketBaseSyncError {
                XCTAssertTrue(error.localizedDescription.contains("active database changed"))
                XCTAssertEqual(error.partialReport?.createdOnServer, 0)
            }
        }
    }

    private func makeDatabase(path: String? = nil) throws -> Connection {
        let db = try path.map { try Connection($0) } ?? Connection()
        let bundle = Bundle(for: Self.self)
        let schemaURL = try XCTUnwrap(bundle.url(forResource: "tables", withExtension: "sql"))
        XCTAssertTrue(Repository(db).execute(url: schemaURL))
        let tables = [
            "SPLITTRANSACTIONS_V1", "TRANSLINK_V1", "SHAREINFO_V1", "ATTACHMENT_V1",
            "TAGLINK_V1", "CUSTOMFIELDDATA_V1", "CUSTOMFIELD_V1", "STOCK_V1",
            "ASSETS_V1", "CURRENCYHISTORY_V1", "CHECKINGACCOUNT_V1", "PAYEE_V1",
            "ACCOUNTLIST_V1", "CATEGORY_V1", "CURRENCYFORMATS_V1", "INFOTABLE_V1"
        ]
        for table in tables {
            try db.execute("DELETE FROM \"\(table)\"")
        }
        return db
    }

    private func makeService(
        db: Connection,
        mock: PocketBaseHTTPMock,
        sessionID: UUID = UUID(),
        sessionGuard: PocketBaseSyncSessionGuard? = nil,
        onProgress: @escaping @MainActor @Sendable (PocketBaseSyncProgress) -> Void = { _ in }
    ) throws -> (PocketBaseSyncService, PocketBaseSyncSessionGuard) {
        let guardToken = sessionGuard ?? PocketBaseSyncSessionGuard(sessionID: sessionID)
        let service = try PocketBaseSyncService(
            db: db,
            credentials: PocketBaseCredentials(
                server: "https://pocketbase.test",
                identity: "sync@example.test",
                password: "test-password"
            ),
            databaseSessionID: sessionID,
            sessionGuard: guardToken,
            onProgress: onProgress,
            transport: { request in try await mock.send(request) }
        )
        return (service, guardToken)
    }

    private func insertCurrency(into db: Connection, name: String) throws {
        try db.execute("""
            INSERT INTO CURRENCYFORMATS_V1
                (CURRENCYID, CURRENCYNAME, PFX_SYMBOL, SFX_SYMBOL, DECIMAL_POINT, GROUP_SEPARATOR,
                 UNIT_NAME, CENT_NAME, SCALE, BASECONVRATE, CURRENCY_SYMBOL, CURRENCY_TYPE)
            VALUES (1, '\(name)', '$', '', '.', ',', 'Dollar', 'Cent', 100, 1, 'TST', 'Fiat');
            """)
    }

    private func insertSplitFixture(into db: Connection) throws {
        try insertCurrency(into: db, name: "Test dollar")
        try db.execute("INSERT INTO CATEGORY_V1 (CATEGID, CATEGNAME, ACTIVE, PARENTID) VALUES (10, 'Category', 1, -1)")
        try db.execute("INSERT INTO PAYEE_V1 (PAYEEID, PAYEENAME, CATEGID, ACTIVE) VALUES (20, 'Shop', 10, 1)")
        try db.execute("""
            INSERT INTO ACCOUNTLIST_V1 (ACCOUNTID, ACCOUNTNAME, ACCOUNTTYPE, STATUS, FAVORITEACCT, CURRENCYID)
            VALUES (30, 'Checking', 'Checking', 'Open', 'FALSE', 1)
            """)
        try db.execute("""
            INSERT INTO CHECKINGACCOUNT_V1
                (TRANSID, ACCOUNTID, TOACCOUNTID, PAYEEID, TRANSCODE, TRANSAMOUNT, STATUS,
                 TRANSDATE, LASTUPDATEDTIME, DELETEDTIME)
            VALUES (40, 30, -1, 20, 'Withdrawal', 12, '', '2026-01-02', '', '')
            """)
        try db.execute("""
            INSERT INTO SPLITTRANSACTIONS_V1 (SPLITTRANSID, TRANSID, CATEGID, SPLITTRANSAMOUNT, NOTES)
            VALUES (50, 40, 10, 5, ''), (51, 40, 10, 7, '')
            """)
    }

    private func makeSplitFixtureDependenciesSyncable(_ db: Connection) throws {
        try db.execute("UPDATE PAYEE_V1 SET NUMBER = '', WEBSITE = '', NOTES = '', PATTERN = ''")
        try db.execute("""
            UPDATE ACCOUNTLIST_V1 SET ACCOUNTNUM = '', NOTES = '', HELDAT = '', WEBSITE = '',
                CONTACTINFO = '', ACCESSINFO = '', INITIALBAL = 0, INITIALDATE = '', STATEMENTLOCKED = 0,
                STATEMENTDATE = '', MINIMUMBALANCE = 0, CREDITLIMIT = 0, INTERESTRATE = 0,
                PAYMENTDUEDATE = '', MINIMUMPAYMENT = 0
            """)
    }

    private func currencyRecord(name: String) -> [String: Any] {
        [
            "id": "pocketbase-currency-1",
            "CURRENCYID": 1,
            "CURRENCYNAME": name,
            "PFX_SYMBOL": "$",
            "SFX_SYMBOL": "",
            "DECIMAL_POINT": ".",
            "GROUP_SEPARATOR": ",",
            "UNIT_NAME": "Dollar",
            "CENT_NAME": "Cent",
            "SCALE": 100,
            "BASECONVRATE": 1,
            "CURRENCY_SYMBOL": "TST",
            "CURRENCY_TYPE": "Fiat"
        ]
    }

    private func accountRecord(id: Int, name: String) -> [String: Any] {
        [
            "id": "account-\(id)", "ACCOUNTID": id, "ACCOUNTNAME": name, "ACCOUNTTYPE": "Checking",
            "ACCOUNTNUM": "", "STATUS": "Open", "NOTES": "", "HELDAT": "", "WEBSITE": "",
            "CONTACTINFO": "", "ACCESSINFO": "", "INITIALBAL": 0, "INITIALDATE": "", "FAVORITEACCT": "FALSE",
            "CURRENCYID": 1, "STATEMENTLOCKED": 0, "STATEMENTDATE": "", "MINIMUMBALANCE": 0,
            "CREDITLIMIT": 0, "INTERESTRATE": 0, "PAYMENTDUEDATE": "", "MINIMUMPAYMENT": 0
        ]
    }

    private func payeeRecord(id: Int) -> [String: Any] {
        [
            "id": "payee-\(id)", "PAYEEID": id, "PAYEENAME": "Shop", "CATEGID": -1,
            "NUMBER": "", "WEBSITE": "", "NOTES": "", "ACTIVE": 1, "PATTERN": ""
        ]
    }

    private func jsonData(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
    }
}

private actor SyncRequestPause {
    private var suspended = false
    private var startWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func suspend() async {
        suspended = true
        startWaiter?.resume()
        startWaiter = nil
        await withCheckedContinuation { releaseWaiter = $0 }
    }

    func waitUntilSuspended() async {
        if suspended { return }
        await withCheckedContinuation { startWaiter = $0 }
    }

    func resume() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private actor SplitFetchCounter {
    private var count = 0

    func isSecondFetch() -> Bool {
        count += 1
        return count == 2
    }
}

private actor PocketBaseHTTPMock {
    struct Create: Sendable {
        let collection: String
        let businessId: String
    }

    private var remoteItems: [String: Data]
    private let failFirstCreate: Bool
    private let normalizePrefix: Bool
    private let changeBeforeRecordGet: Bool
    private let onCreate: (@Sendable () -> Void)?
    private var didFailCreate = false
    private var createsMade: [Create] = []

    init(
        remoteItems: [String: Data] = [:],
        failFirstCreate: Bool = false,
        normalizePrefix: Bool = false,
        changeBeforeRecordGet: Bool = false,
        onCreate: (@Sendable () -> Void)? = nil
    ) {
        self.remoteItems = remoteItems
        self.failFirstCreate = failFirstCreate
        self.normalizePrefix = normalizePrefix
        self.changeBeforeRecordGet = changeBeforeRecordGet
        self.onCreate = onCreate
    }

    func creates() -> [Create] {
        createsMade
    }

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = components?.path ?? ""
        if path == "/api/collections/users/auth-with-password" {
            return try response(["token": "mock-auth-token"], for: request)
        }
        if path == "/api/collections/dbInfo/records" {
            return try response(page(items: [[
                "id": "mock-schema-version",
                "KEY": "MMEX_SCHEMA_VERSION",
                "VALUE": "21"
            ]]), for: request)
        }

        let segments = path.split(separator: "/").map(String.init)
        if segments.count == 5, segments[0] == "api", segments[1] == "collections",
           segments[3] == "records", let data = remoteItems[segments[2]],
           var items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           let index = items.firstIndex(where: { $0["id"] as? String == segments[4] }) {
            var item = items[index]
            if request.httpMethod == "GET" {
                if changeBeforeRecordGet { item["CURRENCYNAME"] = "Concurrent edit" }
                return try response(item, for: request)
            }
            if request.httpMethod == "PATCH", let body = request.httpBody,
               let fields = try JSONSerialization.jsonObject(with: body) as? [String: Any] {
                item.merge(fields) { _, new in new }
                items[index] = item
                remoteItems[segments[2]] = try JSONSerialization.data(withJSONObject: items)
                return try response(item, for: request)
            }
        }
        guard segments.count == 4, segments[0] == "api",
              segments[1] == "collections", segments[3] == "records" else {
            throw URLError(.unsupportedURL)
        }
        let collection = segments[2]
        if request.httpMethod == "GET" {
            let data = remoteItems[collection] ?? Data("[]".utf8)
            let items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
            return try response(page(items: items), for: request)
        }
        guard request.httpMethod == "POST", let body = request.httpBody,
              var fields = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            throw URLError(.unsupportedURL)
        }
        if failFirstCreate && !didFailCreate {
            didFailCreate = true
            throw URLError(.timedOut)
        }
        onCreate?()
        let businessKey = [
            "CURRENCYFORMATS_V1": "CURRENCYID",
            "CATEGORY_V1": "CATEGID",
            "PAYEE_V1": "PAYEEID",
            "ACCOUNTLIST_V1": "ACCOUNTID",
            "CHECKINGACCOUNT_V1": "TRANSID"
        ][collection] ?? "id"
        let businessId = String(describing: fields[businessKey] ?? "unknown")
        createsMade.append(.init(collection: collection, businessId: businessId))
        fields["id"] = "mock-created-\(createsMade.count)"
        if normalizePrefix, collection == "CURRENCYFORMATS_V1" {
            fields["PFX_SYMBOL"] = ""
        }
        return try response(fields, status: 201, for: request)
    }

    private func page(items: [[String: Any]]) -> [String: Any] {
        [
            "page": 1,
            "perPage": 200,
            "totalItems": items.count,
            "totalPages": items.isEmpty ? 0 : 1,
            "items": items
        ]
    }

    private func response(
        _ object: [String: Any],
        status: Int = 200,
        for request: URLRequest
    ) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else { throw URLError(.badServerResponse) }
        return (data, response)
    }
}
