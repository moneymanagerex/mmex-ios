import Foundation
import SQLite
import CoreFoundation

struct PocketBaseSyncProgress: Equatable, Sendable {
    enum Stage: Sendable {
        case preparing, authenticating, readingServer, checking, creatingServer, updatingServer, importing, reloading
    }

    let stage: Stage
    var collection: String?
    var completed: Int?
    var total: Int?
    var tablesCompleted: Int?
    var tableCount: Int?
}

struct PocketBaseSyncIssue: Sendable {
    let collection: String
    let businessId: String?
    let message: String
}

struct PocketBaseRecordConflict: Identifiable, Equatable, Sendable {
    let collection: String
    let businessId: String
    let localSnapshot: String
    let remoteSnapshot: String
    let baselineSnapshot: String?
    let remoteRecordId: String
    let sessionID: UUID
    let instanceKey: String

    var id: String { "\(collection)#\(businessId)" }
    
    /// Extracts a human-friendly name from the local snapshot for display purposes.
    var displayName: String {
        // Try common name fields in order of preference
        let nameFields = ["ACCOUNTNAME", "STOCKNAME", "ASSETNAME", "CATEGNAME",
                          "PAYEENAME", "CURRENCYNAME", "TRANSCODE", "SYMBOL", "NOTES"]
        guard let data = localSnapshot.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ""
        }
        for field in nameFields {
            if let value = json[field] as? String, !value.isEmpty {
                return value
            }
        }
        return ""
    }
}

enum PocketBaseConflictChoice: String, Sendable {
    case local, remote, skip
}

struct PocketBaseConflictResolution: Sendable {
    let conflict: PocketBaseRecordConflict
    let choice: PocketBaseConflictChoice
}

struct PocketBaseSyncReport: Sendable {
    fileprivate(set) var createdOnServer = 0
    fileprivate(set) var updatedOnServer = 0
    fileprivate(set) var insertedLocally = 0
    fileprivate(set) var updatedLocally = 0
    fileprivate(set) var conflicts = 0
    fileprivate(set) var blockingConflicts = 0
    fileprivate(set) var unsupportedDeletions = 0
    fileprivate(set) var protectedTransactions = 0
    fileprivate(set) var protectedSplitTransactions = 0
    fileprivate(set) var skippedRecords = 0
    fileprivate(set) var reviewConflicts: [PocketBaseRecordConflict] = []
    fileprivate(set) var unsupportedCollections = [
        "BILLSDEPOSITS_V1", "BUDGETYEAR_V1", "BUDGETTABLE_V1", "BUDGETSPLITTRANSACTIONS_V1",
        "TAG_V1", "TAGLINK_V1", "ATTACHMENT_V1", "CUSTOMFIELD_V1", "CUSTOMFIELDDATA_V1",
        "REPORT_V1", "SETTING_V1", "USAGE_V1",
        "INFOTABLE_V1"
    ]
    fileprivate(set) var issues: [PocketBaseSyncIssue] = []
    fileprivate(set) var mayHaveUnconfirmedServerWrite = false

    var hasUnresolvedChanges: Bool {
        conflicts > 0 || unsupportedDeletions > 0 ||
            protectedTransactions > 0 || protectedSplitTransactions > 0 || skippedRecords > 0 ||
            mayHaveUnconfirmedServerWrite || !unsupportedCollections.isEmpty
    }

    fileprivate mutating func addIssue(
        _ message: String,
        collection: String,
        businessId: String? = nil
    ) {
        issues.append(.init(collection: collection, businessId: businessId, message: message))
    }
}

enum PocketBaseSyncError: LocalizedError {
    case invalidServerURL
    case invalidResponse(String)
    case http(status: Int, message: String)
    case incompatibleSchema(String)
    case staleDatabase(String)
    case invalidLocalDatabase(String)
    case partialFailure(String, PocketBaseSyncReport)
    case alreadyRunning

    var partialReport: PocketBaseSyncReport? {
        guard case .partialFailure(_, let report) = self else { return nil }
        return report
    }

    var errorDescription: String? {
        switch self {
        case .invalidServerURL:
            return "PocketBase server URL must be an http(s) URL without credentials, query, or fragment."
        case .invalidResponse(let message):
            return "Invalid PocketBase response: \(message)"
        case .http(let status, let message):
            return "PocketBase returned HTTP \(status): \(message)"
        case .incompatibleSchema(let message):
            return message
        case .staleDatabase(let message):
            return message
        case .invalidLocalDatabase(let message):
            return message
        case .partialFailure(let message, let report):
            let confirmed = report.createdOnServer
            let uncertain = report.mayHaveUnconfirmedServerWrite
                ? " A server write may also have succeeded without a response."
                : ""
            return "Synchronization stopped: \(message) Confirmed server creates: \(confirmed); server updates: \(report.updatedOnServer); local inserts: \(report.insertedLocally); local updates: \(report.updatedLocally). No cross-server/local rollback is possible.\(uncertain)"
        case .alreadyRunning:
            return "A PocketBase synchronization is already running for this service."
        }
    }
}

/// Keep one guard with the active database and invalidate it before replacing that database.
final class PocketBaseSyncSessionGuard: @unchecked Sendable {
    let sessionID: UUID
    private let lock = NSRecursiveLock()
    private var active = true

    init(sessionID: UUID) {
        self.sessionID = sessionID
    }

    func invalidate() {
        lock.lock()
        active = false
        lock.unlock()
    }

    fileprivate func isCurrent(_ expected: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active && sessionID == expected
    }

    fileprivate func withCurrentSession<T>(
        _ expected: UUID,
        _ operation: () throws -> T
    ) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard active && sessionID == expected else {
            throw PocketBaseSyncError.staleDatabase(
                "The active database changed during synchronization. No local changes were applied."
            )
        }
        return try operation()
    }
}

private actor PBRunGate {
    private var running = false

    func enter() throws {
        guard !running else { throw PocketBaseSyncError.alreadyRunning }
        running = true
    }

    func leave() {
        running = false
    }
}

private indirect enum PBJSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Decimal)
    case string(String)
    case array([PBJSONValue])
    case object([String: PBJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Decimal.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([PBJSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: PBJSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var integerValue: Int64? {
        guard case .number(let value) = self, !value.isNaN else {
            return nil
        }
        let result = NSDecimalNumber(decimal: value).int64Value
        guard Decimal(result) == value else { return nil }
        return result
    }

    fileprivate var sqlLiteral: String {
        switch self {
        case .null:
            return "NULL"
        case .bool(let value):
            return value ? "1" : "0"
        case .number(let value):
            return NSDecimalNumber(decimal: value).stringValue
        case .string(let value):
            return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        case .array, .object:
            return "NULL"
        }
    }

    fileprivate static func fromSQLite(_ value: Any?) throws -> PBJSONValue {
        guard let value else { return .null }
        if value is NSNull { return .null }
        if let value = value as? String { return .string(value) }
        if let value = value as? NSNumber {
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                return .bool(value.boolValue)
            }
            let numericType = String(cString: value.objCType)
            let literal = numericType == "d" || numericType == "f"
                ? value.stringValue
                : String(value.int64Value)
            guard let decimal = Decimal(string: literal, locale: Locale(identifier: "en_US_POSIX")),
                  !decimal.isNaN else {
                throw PocketBaseSyncError.invalidLocalDatabase("A synced numeric field cannot be represented exactly.")
            }
            return .number(decimal)
        }
        throw PocketBaseSyncError.invalidLocalDatabase("Unsupported SQLite value type \(type(of: value)).")
    }
}

private struct PBRecordPage: Decodable {
    let page: Int
    let totalPages: Int
    let totalItems: Int
    let items: [[String: PBJSONValue]]
}

private struct PBRemoteRecord: Equatable, Sendable {
    let recordId: String
    let fields: [String: PBJSONValue]
}

private struct PBCollection: Sendable {
    let name: String
    let primaryKey: String
    let fields: [String]
    let integerFields: Set<String>
    let stringFields: Set<String>
    let dependencies: [String]

    func businessId(in record: [String: PBJSONValue]) throws -> String {
        guard let value = record[primaryKey]?.integerValue, value > 0 else {
            throw PocketBaseSyncError.invalidResponse("\(name).\(primaryKey) must be a positive integer.")
        }
        return String(value)
    }

    func validate(_ record: [String: PBJSONValue]) throws {
        for field in fields {
            guard let value = record[field] else {
                throw PocketBaseSyncError.invalidResponse("\(name).\(field) is missing; it may be hidden or absent from the server schema.")
            }
            switch value {
            case .null:
                continue
            case .number(let number):
                guard !stringFields.contains(field), !number.isNaN else {
                    throw PocketBaseSyncError.invalidResponse("\(name).\(field) has the wrong type or is not a finite number.")
                }
                if integerFields.contains(field) {
                    let integer = NSDecimalNumber(decimal: number).int64Value
                    guard Decimal(integer) == number else {
                        throw PocketBaseSyncError.invalidResponse("\(name).\(field) must be an integer.")
                    }
                }
            case .string:
                guard stringFields.contains(field) else {
                    throw PocketBaseSyncError.invalidResponse("\(name).\(field) has the wrong type.")
                }
            case .bool, .array, .object:
                throw PocketBaseSyncError.invalidResponse("\(name).\(field) has the wrong type.")
            }
        }
        _ = try businessId(in: record)
    }
}

private enum PBFinanceSchema {
    static let collections: [PBCollection] = [
        .init(name: "CURRENCYFORMATS_V1", primaryKey: "CURRENCYID",
              fields: ["CURRENCYID", "CURRENCYNAME", "PFX_SYMBOL", "SFX_SYMBOL", "DECIMAL_POINT", "GROUP_SEPARATOR", "UNIT_NAME", "CENT_NAME", "SCALE", "BASECONVRATE", "CURRENCY_SYMBOL", "CURRENCY_TYPE"],
              integerFields: ["CURRENCYID", "SCALE"], stringFields: ["CURRENCYNAME", "PFX_SYMBOL", "SFX_SYMBOL", "DECIMAL_POINT", "GROUP_SEPARATOR", "UNIT_NAME", "CENT_NAME", "CURRENCY_SYMBOL", "CURRENCY_TYPE"], dependencies: []),
        .init(name: "CATEGORY_V1", primaryKey: "CATEGID",
              fields: ["CATEGID", "CATEGNAME", "ACTIVE", "PARENTID"],
              integerFields: ["CATEGID", "ACTIVE", "PARENTID"], stringFields: ["CATEGNAME"], dependencies: []),
        .init(name: "PAYEE_V1", primaryKey: "PAYEEID",
              fields: ["PAYEEID", "PAYEENAME", "CATEGID", "NUMBER", "WEBSITE", "NOTES", "ACTIVE", "PATTERN"],
              integerFields: ["PAYEEID", "CATEGID", "ACTIVE"], stringFields: ["PAYEENAME", "NUMBER", "WEBSITE", "NOTES", "PATTERN"], dependencies: ["CATEGORY_V1"]),
        .init(name: "ACCOUNTLIST_V1", primaryKey: "ACCOUNTID",
              fields: ["ACCOUNTID", "ACCOUNTNAME", "ACCOUNTTYPE", "ACCOUNTNUM", "STATUS", "NOTES", "HELDAT", "WEBSITE", "CONTACTINFO", "ACCESSINFO", "INITIALBAL", "INITIALDATE", "FAVORITEACCT", "CURRENCYID", "STATEMENTLOCKED", "STATEMENTDATE", "MINIMUMBALANCE", "CREDITLIMIT", "INTERESTRATE", "PAYMENTDUEDATE", "MINIMUMPAYMENT"],
              integerFields: ["ACCOUNTID", "CURRENCYID", "STATEMENTLOCKED"], stringFields: ["ACCOUNTNAME", "ACCOUNTTYPE", "ACCOUNTNUM", "STATUS", "NOTES", "HELDAT", "WEBSITE", "CONTACTINFO", "ACCESSINFO", "INITIALDATE", "FAVORITEACCT", "STATEMENTDATE", "PAYMENTDUEDATE"], dependencies: ["CURRENCYFORMATS_V1"]),
        .init(name: "ASSETS_V1", primaryKey: "ASSETID",
              fields: ["ASSETID", "STARTDATE", "ASSETNAME", "ASSETSTATUS", "CURRENCYID", "VALUECHANGEMODE", "VALUE", "VALUECHANGE", "NOTES", "VALUECHANGERATE", "ASSETTYPE"],
              integerFields: ["ASSETID", "CURRENCYID"], stringFields: ["STARTDATE", "ASSETNAME", "ASSETSTATUS", "VALUECHANGEMODE", "VALUECHANGE", "NOTES", "ASSETTYPE"], dependencies: ["CURRENCYFORMATS_V1"]),
        .init(name: "STOCK_V1", primaryKey: "STOCKID",
              fields: ["STOCKID", "HELDAT", "PURCHASEDATE", "STOCKNAME", "SYMBOL", "NUMSHARES", "PURCHASEPRICE", "NOTES", "CURRENTPRICE", "VALUE", "COMMISSION"],
              integerFields: ["STOCKID", "HELDAT"], stringFields: ["PURCHASEDATE", "STOCKNAME", "SYMBOL", "NOTES"], dependencies: ["ACCOUNTLIST_V1"]),
        .init(name: "CURRENCYHISTORY_V1", primaryKey: "CURRHISTID",
              fields: ["CURRHISTID", "CURRENCYID", "CURRDATE", "CURRVALUE", "CURRUPDTYPE"],
              integerFields: ["CURRHISTID", "CURRENCYID", "CURRUPDTYPE"], stringFields: ["CURRDATE"], dependencies: ["CURRENCYFORMATS_V1"]),
        .init(name: "CHECKINGACCOUNT_V1", primaryKey: "TRANSID",
              fields: ["TRANSID", "ACCOUNTID", "TOACCOUNTID", "PAYEEID", "TRANSCODE", "TRANSAMOUNT", "STATUS", "TRANSACTIONNUMBER", "NOTES", "CATEGID", "TRANSDATE", "LASTUPDATEDTIME", "DELETEDTIME", "FOLLOWUPID", "TOTRANSAMOUNT", "COLOR"],
              integerFields: ["TRANSID", "ACCOUNTID", "TOACCOUNTID", "PAYEEID", "CATEGID", "FOLLOWUPID", "COLOR"], stringFields: ["TRANSCODE", "STATUS", "TRANSACTIONNUMBER", "NOTES", "TRANSDATE", "LASTUPDATEDTIME", "DELETEDTIME"], dependencies: ["ACCOUNTLIST_V1", "PAYEE_V1", "CATEGORY_V1"]),
        .init(name: "SPLITTRANSACTIONS_V1", primaryKey: "SPLITTRANSID",
              fields: ["SPLITTRANSID", "TRANSID", "CATEGID", "SPLITTRANSAMOUNT", "NOTES"],
              integerFields: ["SPLITTRANSID", "TRANSID", "CATEGID"], stringFields: ["NOTES"], dependencies: ["CHECKINGACCOUNT_V1", "CATEGORY_V1"]),
        .init(name: "TRANSLINK_V1", primaryKey: "TRANSLINKID",
              fields: ["TRANSLINKID", "CHECKINGACCOUNTID", "LINKTYPE", "LINKRECORDID"],
              integerFields: ["TRANSLINKID", "CHECKINGACCOUNTID", "LINKRECORDID"], stringFields: ["LINKTYPE"], dependencies: []),
        .init(name: "SHAREINFO_V1", primaryKey: "SHAREINFOID",
              fields: ["SHAREINFOID", "CHECKINGACCOUNTID", "SHARENUMBER", "SHAREPRICE", "SHARECOMMISSION", "SHARELOT"],
              integerFields: ["SHAREINFOID", "CHECKINGACCOUNTID"], stringFields: ["SHARELOT"], dependencies: ["CHECKINGACCOUNT_V1"]),
        .init(name: "STOCKHISTORY_V1", primaryKey: "HISTID",
              fields: ["HISTID", "SYMBOL", "DATE", "VALUE", "UPDTYPE"],
              integerFields: ["HISTID", "UPDTYPE"], stringFields: ["SYMBOL", "DATE"], dependencies: [])
    ]

    static let protectedCollections: [PBCollection] = [
        .init(name: "ATTACHMENT_V1", primaryKey: "ATTACHMENTID",
              fields: ["ATTACHMENTID", "REFTYPE", "REFID", "DESCRIPTION", "FILENAME"],
              integerFields: ["ATTACHMENTID", "REFID"], stringFields: ["REFTYPE", "DESCRIPTION", "FILENAME"], dependencies: []),
        .init(name: "TAGLINK_V1", primaryKey: "TAGLINKID",
              fields: ["TAGLINKID", "REFTYPE", "REFID", "TAGID"],
              integerFields: ["TAGLINKID", "REFID", "TAGID"], stringFields: ["REFTYPE"], dependencies: []),
        .init(name: "CUSTOMFIELD_V1", primaryKey: "FIELDID",
              fields: ["FIELDID", "REFTYPE", "DESCRIPTION", "TYPE", "PROPERTIES"],
              integerFields: ["FIELDID"], stringFields: ["REFTYPE", "DESCRIPTION", "TYPE", "PROPERTIES"], dependencies: []),
        .init(name: "CUSTOMFIELDDATA_V1", primaryKey: "FIELDATADID",
              fields: ["FIELDATADID", "FIELDID", "REFID", "CONTENT"],
              integerFields: ["FIELDATADID", "FIELDID", "REFID"], stringFields: ["CONTENT"], dependencies: [])
    ]

    static let allCollections = collections + protectedCollections
    static let byName = Dictionary(uniqueKeysWithValues: collections.map { ($0.name, $0) })
    static let schemaVersion = "21"
    static let pageSize = 200

    static func canonicalLocalRecords(_ records: PBRecordMap) -> PBRecordMap {
        var result = records
        result["CHECKINGACCOUNT_V1"] = records["CHECKINGACCOUNT_V1"]?.mapValues { record in
            var normalized = record
            for field in ["STATUS", "TRANSACTIONNUMBER", "NOTES", "LASTUPDATEDTIME", "DELETEDTIME"] {
                if normalized[field] == .null { normalized[field] = .string("") }
            }
            return normalized
        }
        return result
    }
}

private typealias PBRecordMap = [String: [String: [String: PBJSONValue]]]
private typealias PBRemoteMap = [String: [String: PBRemoteRecord]]

private struct PBLocalSnapshot: Sendable {
    let records: PBRecordMap
    let baseline: [String: [String: [String: PBJSONValue]]]
}

private final class PBProgress {
    var report = PocketBaseSyncReport()
}

private enum PBServerWrite {
    case create
    case update
    case batch
}

final class PocketBaseSyncService {
    typealias HTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    private static let runGate = PBRunGate()

    private let db: Connection
    private let credentials: PocketBaseCredentials
    private let databaseSessionID: UUID
    private let sessionGuard: PocketBaseSyncSessionGuard
    private let transport: HTTPTransport
    private let databaseQueue = DispatchQueue(label: "com.guangong.mmex.pocketbase-sync", qos: .utility)
    private let instanceKey: String
    private let onProgress: @MainActor @Sendable (PocketBaseSyncProgress) -> Void

    init(
        db: Connection,
        credentials: PocketBaseCredentials,
        databaseSessionID: UUID,
        sessionGuard: PocketBaseSyncSessionGuard,
        onProgress: @escaping @MainActor @Sendable (PocketBaseSyncProgress) -> Void = { _ in },
        transport: @escaping HTTPTransport = { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw PocketBaseSyncError.invalidResponse("The server did not return an HTTP response.")
            }
            return (data, http)
        }
    ) throws {
        self.db = db
        self.credentials = credentials
        self.databaseSessionID = databaseSessionID
        self.sessionGuard = sessionGuard
        self.transport = transport
        self.onProgress = onProgress
        guard sessionGuard.sessionID == databaseSessionID else {
            throw PocketBaseSyncError.staleDatabase("The session guard does not match the captured database session.")
        }
        guard let url = URLComponents(string: credentials.server.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              !credentials.identity.isEmpty, !credentials.password.isEmpty else {
            throw PocketBaseSyncError.invalidServerURL
        }
        var normalized = url
        while normalized.path.hasSuffix("/") {
            normalized.path.removeLast()
        }
        guard let normalizedURL = normalized.url else { throw PocketBaseSyncError.invalidServerURL }
        self.instanceKey = "\(normalizedURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))|\(credentials.identity.lowercased())"
    }

    func synchronize(resolutions: [PocketBaseConflictResolution] = []) async throws -> PocketBaseSyncReport {
        try await Self.runGate.enter()
        do {
            let report = try await performSynchronization(resolutions: resolutions)
            await Self.runGate.leave()
            return report
        } catch {
            await Self.runGate.leave()
            throw error
        }
    }

    private func performSynchronization(resolutions: [PocketBaseConflictResolution]) async throws -> PocketBaseSyncReport {
        let progress = PBProgress()
        do {
            await onProgress(.init(stage: .preparing))
            try checkSession()
            try await onDatabase {
                try self.sessionGuard.withCurrentSession(self.databaseSessionID) {
                    try self.createBaselineTable()
                    try self.checkLocalSchema()
                }
            }
            let initial = try await localSnapshot()
            await onProgress(.init(stage: .authenticating))
            let token = try await authenticate(expected: initial, progress: progress)
            try await checkSchemaVersion(token: token, expected: initial, progress: progress)
            try await ensureBatchEnabled(token: token, expected: initial, progress: progress)

            var remote: PBRemoteMap = [:]
            for (index, collection) in PBFinanceSchema.allCollections.enumerated() {
                await onProgress(.init(stage: .readingServer, collection: collection.name,
                                       tablesCompleted: index, tableCount: PBFinanceSchema.allCollections.count))
                remote[collection.name] = try await fetchAll(
                    collection: collection, token: token, expected: initial, progress: progress,
                    tableIndex: index + 1
                )
            }
            await onProgress(.init(stage: .checking))
            try validateReferences(local: initial.records, remote: remote)

            let plans = try makePlans(local: PBFinanceSchema.canonicalLocalRecords(initial.records), remote: remote,
                                      baselines: initial.baseline, resolutions: resolutions, progress: progress)
            if progress.report.blockingConflicts > 0 || progress.report.unsupportedDeletions > 0 {
                return progress.report
            }
            progress.report.reviewConflicts.removeAll()
            var mergedRemote = remote
            for plan in plans {
                mergedRemote[plan.collection.name, default: [:]][plan.businessId] = PBRemoteRecord(
                    recordId: plan.remote?.recordId ?? "", fields: plan.merged
                )
                if plan.pushCreate, let field = plan.collection.fields.first(where: { plan.merged[$0] == .null }) {
                    throw PocketBaseSyncError.invalidLocalDatabase(
                        "\(plan.collection.name) record \(plan.businessId) contains NULL in \(field), which PocketBase cannot preserve. No server writes were started."
                    )
                }
                if let record = plan.remote, changedFields(from: record.fields, to: plan.merged).values.contains(.null) {
                    throw PocketBaseSyncError.invalidLocalDatabase(
                        "\(plan.collection.name) record \(plan.businessId) contains a null update that PocketBase cannot preserve."
                    )
                }
                let serverValues = plan.pushCreate ? plan.merged :
                    plan.remote.map { changedFields(from: $0.fields, to: plan.merged) } ?? [:]
                for field in plan.collection.integerFields {
                    if case .number(let value) = serverValues[field],
                       value > Decimal(9_007_199_254_740_991) || value < Decimal(-9_007_199_254_740_991) {
                        throw PocketBaseSyncError.invalidLocalDatabase(
                            "\(plan.collection.name) record \(plan.businessId) has an integer outside PocketBase's safe range in \(field). No server writes were started."
                        )
                    }
                }
            }
            try validateReferences(local: initial.records, remote: mergedRemote)
            try await verifyReviewedConflicts(resolutions, remote: remote, token: token,
                                              expected: initial, progress: progress)
            await onProgress(.init(stage: .creatingServer))
            try await createMissingServerRecords(plans: plans, token: token, expected: initial, progress: progress)
            await onProgress(.init(stage: .updatingServer))
            try await updateServerRecords(plans: plans, token: token, expected: initial, progress: progress)
            await onProgress(.init(stage: .importing))
            try await applyLocalChanges(plans: plans, original: initial, progress: progress)
            return progress.report
        } catch let error as PocketBaseSyncError {
            if case .partialFailure(_, _) = error { throw error }
            throw PocketBaseSyncError.partialFailure(error.localizedDescription, progress.report)
        } catch {
            throw PocketBaseSyncError.partialFailure(Self.describeError(error), progress.report)
        }
    }

    private func checkSession() throws {
        guard sessionGuard.isCurrent(databaseSessionID) else {
            throw PocketBaseSyncError.staleDatabase(
                "The active database changed during synchronization. An in-flight server write may have completed; review the report before retrying."
            )
        }
    }

    private func onDatabase<T>(_ operation: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            databaseQueue.async {
                do {
                    continuation.resume(returning: try operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func createBaselineTable() throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS _POCKETBASE_SYNC_BASELINE (
                INSTANCE_KEY TEXT NOT NULL,
                COLLECTION TEXT NOT NULL,
                BUSINESS_ID TEXT NOT NULL,
                SNAPSHOT TEXT NOT NULL,
                PRIMARY KEY (INSTANCE_KEY, COLLECTION, BUSINESS_ID)
            )
            """)
    }

    private func checkLocalSchema() throws {
        for collection in PBFinanceSchema.allCollections {
            let columns = collection.fields.map(Self.quoteIdentifier).joined(separator: ", ")
            do {
                _ = try db.prepare("SELECT \(columns) FROM \(Self.quoteIdentifier(collection.name)) LIMIT 0")
            } catch {
                throw PocketBaseSyncError.invalidLocalDatabase(
                    "Local table \(collection.name) does not match the PocketBase sync schema: \(Self.describeError(error))"
                )
            }
        }
    }

    private func localSnapshot() async throws -> PBLocalSnapshot {
        try await onDatabase {
            try self.sessionGuard.withCurrentSession(self.databaseSessionID) {
                var snapshot: PBLocalSnapshot?
                do {
                    try self.db.transaction {
                        snapshot = try self.readLocalSnapshot()
                    }
                } catch let error as SQLite.Result {
                    throw PocketBaseSyncError.invalidLocalDatabase(
                        "Reading the local snapshot failed: \(Self.describeError(error))"
                    )
                }
                guard let snapshot else {
                    throw PocketBaseSyncError.invalidLocalDatabase("Could not read the database snapshot.")
                }
                return snapshot
            }
        }
    }

    private func readLocalSnapshot() throws -> PBLocalSnapshot {
        var records: PBRecordMap = [:]
        for collection in PBFinanceSchema.allCollections {
            let sql = "SELECT \(collection.fields.map(Self.quoteIdentifier).joined(separator: ", ")) FROM \(Self.quoteIdentifier(collection.name))"
            var rows: [String: [String: PBJSONValue]] = [:]
            do {
                let statement = try db.prepare(sql)
                while let row = try statement.failableNext() {
                    var record: [String: PBJSONValue] = [:]
                    for (index, value) in row.enumerated() {
                        record[collection.fields[index]] = try PBJSONValue.fromSQLite(value)
                    }
                    try collection.validate(record)
                    let id = try collection.businessId(in: record)
                    guard rows[id] == nil else {
                        throw PocketBaseSyncError.invalidLocalDatabase("Duplicate \(collection.name) business key \(id).")
                    }
                    rows[id] = record
                }
            } catch let error as SQLite.Result {
                throw PocketBaseSyncError.invalidLocalDatabase(
                    "Reading local table \(collection.name) failed: \(Self.describeError(error))"
                )
            }
            records[collection.name] = rows
        }
        return PBLocalSnapshot(records: records, baseline: try readBaselines())
    }

    private func readBaselines() throws -> [String: [String: [String: PBJSONValue]]] {
        var result: [String: [String: [String: PBJSONValue]]] = [:]
        let statement = try db.prepare("""
            SELECT COLLECTION, BUSINESS_ID, SNAPSHOT
            FROM _POCKETBASE_SYNC_BASELINE
            WHERE INSTANCE_KEY = \(Self.sqlString(instanceKey))
            """)
        while let row = try statement.failableNext() {
            guard let collection = row[0] as? String,
                  let id = row[1] as? String,
                  let snapshot = row[2] as? String,
                  let data = snapshot.data(using: .utf8) else {
                throw PocketBaseSyncError.invalidLocalDatabase("PocketBase sync baseline contains invalid data.")
            }
            let record = try JSONDecoder().decode([String: PBJSONValue].self, from: data)
            result[collection, default: [:]][id] = record
        }
        return result
    }

    private func validateUnchanged(_ initial: PBLocalSnapshot, context: String) async throws {
        try checkSession()
        let current: PBLocalSnapshot
        do {
            current = try await localSnapshot()
        } catch let error as PocketBaseSyncError {
            if case .invalidLocalDatabase(let message) = error {
                throw PocketBaseSyncError.invalidLocalDatabase("\(context): \(message)")
            }
            throw error
        }
        guard current.records == initial.records, current.baseline == initial.baseline else {
            throw PocketBaseSyncError.staleDatabase(
                "Local financial data or sync history changed while PocketBase was being accessed. The sync stopped without applying its local snapshot; confirmed server writes are listed in the failure report."
            )
        }
        try checkSession()
    }

    private func authenticate(expected: PBLocalSnapshot, progress: PBProgress) async throws -> String {
        let body = try JSONEncoder().encode([
            "identity": credentials.identity,
            "password": credentials.password
        ])
        let data = try await request(
            path: "/api/collections/users/auth-with-password",
            method: "POST",
            body: body,
            token: nil,
            expected: expected,
            progress: progress
        )
        let object = try Self.decodeObject(data)
        guard let token = object["token"]?.stringValue, !token.isEmpty else {
            throw PocketBaseSyncError.invalidResponse("Authentication response did not contain a token.")
        }
        return token
    }

    private func checkSchemaVersion(
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        var components = URLComponents()
        components.path = "/api/collections/dbInfo/records"
        components.queryItems = [
            URLQueryItem(name: "perPage", value: "2"),
            URLQueryItem(name: "filter", value: "KEY = \"MMEX_SCHEMA_VERSION\"")
        ]
        let data = try await request(
            path: components.string ?? "/api/collections/dbInfo/records?perPage=2",
            method: "GET",
            body: nil,
            token: token,
            expected: expected,
            progress: progress
        )
        let page = try JSONDecoder().decode(PBRecordPage.self, from: data)
        guard page.totalItems == 1, page.items.count == 1,
              page.items[0]["VALUE"]?.stringValue == PBFinanceSchema.schemaVersion else {
            throw PocketBaseSyncError.incompatibleSchema(
                "PocketBase MMEX schema version must be \(PBFinanceSchema.schemaVersion). No server schema was created or changed."
            )
        }
    }

    private func ensureBatchEnabled(
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        let data = try await request(path: "/api/settings", method: "GET", body: nil, token: token, expected: expected, progress: progress)
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let batch = json["batch"] as? [String: Any] else {
            // If we can't inspect settings, proceed anyway — the fallback will handle 403
            return
        }
        guard batch["enabled"] as? Bool != true else {
            return // Already enabled
        }
        // Try to enable batch
        let enableBody = try JSONSerialization.data(withJSONObject: ["batch": batch])
        _ = try? await request(path: "/api/settings", method: "PATCH", body: enableBody, token: token, expected: expected, progress: progress)
        // Verify
        let verifyData = try? await request(path: "/api/settings", method: "GET", body: nil, token: token, expected: expected, progress: progress)
        if let verifyJson = (try? JSONSerialization.jsonObject(with: verifyData ?? Data())) as? [String: Any],
           let verifyBatch = verifyJson["batch"] as? [String: Any],
           verifyBatch["enabled"] as? Bool == true {
            return
        }
        // If verification fails, proceed anyway — the 403 fallback handles it
    }

    private func fetchAll(
        collection: PBCollection,
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress,
        tableIndex: Int? = nil
    ) async throws -> [String: PBRemoteRecord] {
        var pageNumber = 1
        var firstTotalPages: Int?
        var expectedTotal = 0
        var records: [String: PBRemoteRecord] = [:]

        repeat {
            let path = "/api/collections/\(collection.name)/records?perPage=\(PBFinanceSchema.pageSize)&page=\(pageNumber)&sort=\(collection.primaryKey)"
            let data = try await request(
                path: path,
                method: "GET",
                body: nil,
                token: token,
                expected: expected,
                progress: progress
            )
            let page = try JSONDecoder().decode(PBRecordPage.self, from: data)
            guard page.page == pageNumber, page.totalPages >= 0, page.totalItems >= 0,
                  page.items.count <= PBFinanceSchema.pageSize,
                  page.totalPages == page.totalItems / PBFinanceSchema.pageSize +
                    (page.totalItems % PBFinanceSchema.pageSize == 0 ? 0 : 1) else {
                throw PocketBaseSyncError.invalidResponse("Invalid pagination metadata for \(collection.name).")
            }
            if let firstTotalPages {
                guard page.totalPages == firstTotalPages, page.totalItems == expectedTotal else {
                    throw PocketBaseSyncError.invalidResponse("\(collection.name) changed while pages were being read; retry after activity stops.")
                }
            } else {
                firstTotalPages = page.totalPages
                expectedTotal = page.totalItems
            }

            for item in page.items {
                var fields: [String: PBJSONValue] = [:]
                for field in collection.fields {
                    guard let value = item[field] else {
                        throw PocketBaseSyncError.invalidResponse("\(collection.name).\(field) is absent from a record.")
                    }
                    fields[field] = value
                }
                try collection.validate(fields)
                guard let recordId = item["id"]?.stringValue, !recordId.isEmpty else {
                    throw PocketBaseSyncError.invalidResponse("\(collection.name) record has no PocketBase system id.")
                }
                let id = try collection.businessId(in: fields)
                guard records[id] == nil else {
                    throw PocketBaseSyncError.invalidResponse("Duplicate \(collection.name) business key \(id) across pages.")
                }
                records[id] = PBRemoteRecord(recordId: recordId, fields: fields)
            }
            if let tableIndex {
                await onProgress(.init(stage: .readingServer, collection: collection.name,
                                       completed: records.count, total: expectedTotal,
                                       tablesCompleted: tableIndex - (records.count == expectedTotal ? 0 : 1),
                                       tableCount: PBFinanceSchema.allCollections.count))
            }
            pageNumber += 1
        } while pageNumber <= (firstTotalPages ?? 0)

        guard records.count == expectedTotal else {
            throw PocketBaseSyncError.invalidResponse("\(collection.name) returned \(records.count) records but reported \(expectedTotal).")
        }
        return records
    }

    private func request(
        path: String,
        method: String,
        body: Data?,
        token: String?,
        expected: PBLocalSnapshot,
        progress: PBProgress,
        serverWrite: PBServerWrite? = nil
    ) async throws -> Data {
        try await validateUnchanged(expected, context: "Before \(method) \(path)")
        guard let url = URL(string: credentials.server.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + path) else {
            throw PocketBaseSyncError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token {
            request.setValue(token, forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            if serverWrite != nil {
                progress.report.mayHaveUnconfirmedServerWrite = true
            }
            try await validateUnchanged(expected, context: "After failed \(method) \(path)")
            throw error
        }
        if (200..<300).contains(response.statusCode), let serverWrite {
            switch serverWrite {
            case .create: progress.report.createdOnServer += 1
            case .update: progress.report.updatedOnServer += 1
            case .batch: progress.report.mayHaveUnconfirmedServerWrite = true
            }
        }
        if response.statusCode >= 500, serverWrite != nil {
            progress.report.mayHaveUnconfirmedServerWrite = true
        }
        try await validateUnchanged(expected, context: "After \(method) \(path)")
        guard (200..<300).contains(response.statusCode) else {
            throw Self.httpError(status: response.statusCode, data: data)
        }
        return data
    }

    private func makePlans(
        local: PBRecordMap,
        remote: PBRemoteMap,
        baselines: [String: [String: [String: PBJSONValue]]],
        resolutions: [PocketBaseConflictResolution],
        progress: PBProgress
    ) throws -> [PBPlannedRecord] {
        var workingReport = progress.report
        var choices: [String: PocketBaseConflictResolution] = [:]
        for resolution in resolutions {
            let conflict = resolution.conflict
            guard choices[conflict.id] == nil,
                  let localRecord = local[conflict.collection]?[conflict.businessId],
                  let remoteRecord = remote[conflict.collection]?[conflict.businessId],
                  try makeConflict(collection: conflict.collection, id: conflict.businessId,
                                   local: localRecord, remote: remoteRecord,
                                   baseline: baselines[conflict.collection]?[conflict.businessId]) == conflict else {
                throw PocketBaseSyncError.staleDatabase(
                    "A reviewed conflict or its database/server changed. Review the current records and synchronize again."
                )
            }
            choices[conflict.id] = resolution
        }
        var blocked: [String: Set<String>] = [:]
        for (collection, field) in [("ACCOUNTLIST_V1", "ACCOUNTNAME"), ("PAYEE_V1", "PAYEENAME")] {
            var names: [String: Set<String>] = [:]
            for records in [local[collection] ?? [:], (remote[collection] ?? [:]).mapValues(\.fields)] {
                for (id, record) in records {
                    if let name = record[field]?.stringValue {
                        names[Self.sqliteNoCase(name), default: []].insert(id)
                    }
                }
            }
            for ids in names.values where ids.count > 1 {
                for id in ids.sorted() where blocked[collection, default: []].insert(id).inserted {
                    workingReport.skippedRecords += 1
                    let others = ids.subtracting([id]).sorted().joined(separator: ", ")
                    workingReport.addIssue(
                        "Different record IDs share the same \(field) (other IDs: \(others)). Neither record was changed; rename one before syncing.",
                        collection: collection, businessId: id
                    )
                }
            }
        }
        let splitTransactionIDs = Set(
            (local["SPLITTRANSACTIONS_V1"] ?? [:]).values.compactMap { $0["TRANSID"]?.integerValue }
        ).union(
            (remote["SPLITTRANSACTIONS_V1"] ?? [:]).values.compactMap { $0.fields["TRANSID"]?.integerValue }
        )
        let linkedTransactionIDs = Set(
            (local["ATTACHMENT_V1"] ?? [:]).values.compactMap {
                $0["REFTYPE"]?.stringValue == "Transaction" ? $0["REFID"]?.integerValue : nil
            }
        ).union((remote["ATTACHMENT_V1"] ?? [:]).values.compactMap {
            $0.fields["REFTYPE"]?.stringValue == "Transaction" ? $0.fields["REFID"]?.integerValue : nil
        })
            .union((local["TAGLINK_V1"] ?? [:]).values.compactMap {
                $0["REFTYPE"]?.stringValue == RefType.transaction.rawValue ? $0["REFID"]?.integerValue : nil
            })
            .union((remote["TAGLINK_V1"] ?? [:]).values.compactMap {
                $0.fields["REFTYPE"]?.stringValue == RefType.transaction.rawValue ? $0.fields["REFID"]?.integerValue : nil
            })
        let transactionFieldIDs = Set(
            (local["CUSTOMFIELD_V1"] ?? [:]).values.compactMap {
                $0["REFTYPE"]?.stringValue == RefType.transaction.rawValue ? $0["FIELDID"]?.integerValue : nil
            }
        ).union((remote["CUSTOMFIELD_V1"] ?? [:]).values.compactMap {
            $0.fields["REFTYPE"]?.stringValue == RefType.transaction.rawValue ? $0.fields["FIELDID"]?.integerValue : nil
        })
        let customFieldTransactionIDs = Set<Int64>(
            (local["CUSTOMFIELDDATA_V1"] ?? [:]).values.compactMap {
                guard let fieldId = $0["FIELDID"]?.integerValue, transactionFieldIDs.contains(fieldId) else {
                    return nil
                }
                return $0["REFID"]?.integerValue
            }
        ).union((remote["CUSTOMFIELDDATA_V1"] ?? [:]).values.compactMap {
            guard let fieldId = $0.fields["FIELDID"]?.integerValue, transactionFieldIDs.contains(fieldId) else {
                return nil
            }
            return $0.fields["REFID"]?.integerValue
        })
        let protectedTransactionIDs = linkedTransactionIDs.union(customFieldTransactionIDs)

        var plans: [PBPlannedRecord] = []
        let localSplits = local["SPLITTRANSACTIONS_V1"] ?? [:]
        let remoteSplits = remote["SPLITTRANSACTIONS_V1"] ?? [:]
        let localParents = local["CHECKINGACCOUNT_V1"] ?? [:]
        let remoteParents = remote["CHECKINGACCOUNT_V1"] ?? [:]
        let splitFieldIDs = Set((local["CUSTOMFIELD_V1"] ?? [:]).values.compactMap {
            $0["REFTYPE"]?.stringValue == RefType.transactionSplit.rawValue ? $0["FIELDID"]?.integerValue : nil
        }).union((remote["CUSTOMFIELD_V1"] ?? [:]).values.compactMap {
            $0.fields["REFTYPE"]?.stringValue == RefType.transactionSplit.rawValue ? $0.fields["FIELDID"]?.integerValue : nil
        })
        var linkedSplitIDs = Set<Int64>()
        for collection in ["ATTACHMENT_V1", "TAGLINK_V1"] {
            for record in (local[collection] ?? [:]).values where record["REFTYPE"]?.stringValue == RefType.transactionSplit.rawValue {
                if let id = record["REFID"]?.integerValue { linkedSplitIDs.insert(id) }
            }
            for record in (remote[collection] ?? [:]).values where record.fields["REFTYPE"]?.stringValue == RefType.transactionSplit.rawValue {
                if let id = record.fields["REFID"]?.integerValue { linkedSplitIDs.insert(id) }
            }
        }
        for record in (local["CUSTOMFIELDDATA_V1"] ?? [:]).values {
            if let field = record["FIELDID"]?.integerValue, splitFieldIDs.contains(field),
               let id = record["REFID"]?.integerValue { linkedSplitIDs.insert(id) }
        }
        for record in (remote["CUSTOMFIELDDATA_V1"] ?? [:]).values {
            if let field = record.fields["FIELDID"]?.integerValue, splitFieldIDs.contains(field),
               let id = record.fields["REFID"]?.integerValue { linkedSplitIDs.insert(id) }
        }
        let parentCollection = PBFinanceSchema.byName["CHECKINGACCOUNT_V1"]!
        let splitCollection = PBFinanceSchema.byName["SPLITTRANSACTIONS_V1"]!
        for parentID in splitTransactionIDs.sorted() {
            let id = String(parentID)
            let localGroup = localSplits.filter { $0.value["TRANSID"]?.integerValue == parentID }
            let remoteGroup = remoteSplits.filter { $0.value.fields["TRANSID"]?.integerValue == parentID }
            let localParent = localParents[id]
            let remoteParent = remoteParents[id]
            let splitIDs = Set(localGroup.keys).union(remoteGroup.keys).compactMap(Int64.init)
            func protect(_ reason: String) {
                workingReport.protectedSplitTransactions += 1
                workingReport.addIssue(reason, collection: "CHECKINGACCOUNT_V1", businessId: id)
            }
            if parentID <= 0 || protectedTransactionIDs.contains(parentID) ||
                splitIDs.contains(where: linkedSplitIDs.contains) {
                protect("Split group has attachment, tag or custom-field links and cannot be synchronized independently.")
                continue
            }
            if (!localGroup.isEmpty && localParent == nil) || (!remoteGroup.isEmpty && remoteParent == nil) {
                protect("Split rows have no parent transaction on the same side.")
                continue
            }
            if let localParent, !localGroup.isEmpty,
               !validSplitGroup(parent: localParent, splits: Array(localGroup.values)) {
                protect("The local split group has invalid fields or its split amounts do not match the transaction.")
                continue
            }
            if let remoteParent, !remoteGroup.isEmpty,
               !validSplitGroup(parent: remoteParent.fields, splits: remoteGroup.values.map(\.fields)) {
                protect("The server split group has invalid fields or its split amounts do not match the transaction.")
                continue
            }
            if let localParent, let remoteParent {
                if localParent == remoteParent.fields &&
                    localGroup == remoteGroup.mapValues(\.fields) && !localGroup.isEmpty {
                    plans.append(.init(collection: parentCollection, businessId: id, local: localParent,
                                       remote: remoteParent, merged: localParent, pushCreate: false,
                                       applyLocal: false, saveBaseline: true))
                    for (splitID, record) in localGroup {
                        plans.append(.init(collection: splitCollection, businessId: splitID, local: record,
                                           remote: remoteGroup[splitID], merged: record, pushCreate: false,
                                           applyLocal: false, saveBaseline: true))
                    }
                    continue
                }
                let baselineGroup = (baselines["SPLITTRANSACTIONS_V1"] ?? [:]).filter {
                    $0.value["TRANSID"]?.integerValue == parentID
                }
                guard !localGroup.isEmpty, Set(localGroup.keys) == Set(remoteGroup.keys),
                      Set(localGroup.keys) == Set(baselineGroup.keys),
                      let baselineParent = baselines["CHECKINGACCOUNT_V1"]?[id] else {
                    protect("The split group has no complete common baseline or its membership changed; it cannot be synchronized automatically.")
                    continue
                }
                let remoteFields = remoteGroup.mapValues(\.fields)
                let localChanged = localParent != baselineParent || localGroup != baselineGroup
                let remoteChanged = remoteParent.fields != baselineParent || remoteFields != baselineGroup
                if localChanged && remoteChanged {
                    workingReport.conflicts += 1
                    workingReport.blockingConflicts += 1
                    workingReport.addIssue("Both sides changed the split group differently. Neither side was changed.",
                                           collection: "CHECKINGACCOUNT_V1", businessId: id)
                    continue
                }
                let mergedParent = localChanged ? localParent : remoteParent.fields
                let mergedGroup = localChanged ? localGroup : remoteFields
                plans.append(.init(collection: parentCollection, businessId: id, local: localParent,
                                   remote: remoteParent, merged: mergedParent, pushCreate: false,
                                   applyLocal: localParent != mergedParent, saveBaseline: true))
                for (splitID, record) in localGroup {
                    guard let merged = mergedGroup[splitID], let remoteSplit = remoteGroup[splitID] else {
                        protect("The split group membership changed during planning.")
                        break
                    }
                    plans.append(.init(collection: splitCollection, businessId: splitID, local: record,
                                       remote: remoteSplit, merged: merged, pushCreate: false,
                                       applyLocal: record != merged, saveBaseline: true))
                }
                continue
            }
            let groupIDs = Set(localGroup.keys).union(remoteGroup.keys)
            let hasBaseline = baselines["CHECKINGACCOUNT_V1"]?[id] != nil ||
                groupIDs.contains { baselines["SPLITTRANSACTIONS_V1"]?[$0] != nil }
            if hasBaseline {
                workingReport.unsupportedDeletions += 1
                workingReport.addIssue("A previously synchronized split group is missing on one side; deletion or resurrection is disabled.",
                                       collection: "CHECKINGACCOUNT_V1", businessId: id)
                continue
            }
            if let localParent {
                guard remoteGroup.isEmpty, localGroup.keys.allSatisfy({ remoteSplits[$0] == nil }) else {
                    protect("A split ID already exists on the server.")
                    continue
                }
                plans.append(.init(collection: parentCollection, businessId: id, local: localParent, remote: nil,
                                   merged: localParent, pushCreate: true, applyLocal: false, saveBaseline: true))
                for (splitID, record) in localGroup {
                    plans.append(.init(collection: splitCollection, businessId: splitID, local: record, remote: nil,
                                       merged: record, pushCreate: true, applyLocal: false, saveBaseline: true))
                }
            } else if let remoteParent {
                guard localGroup.isEmpty, remoteGroup.keys.allSatisfy({ localSplits[$0] == nil }) else {
                    protect("A split ID already exists locally.")
                    continue
                }
                plans.append(.init(collection: parentCollection, businessId: id, local: nil, remote: remoteParent,
                                   merged: remoteParent.fields, pushCreate: false, applyLocal: true, saveBaseline: true))
                for (splitID, record) in remoteGroup {
                    plans.append(.init(collection: splitCollection, businessId: splitID, local: nil, remote: record,
                                       merged: record.fields, pushCreate: false, applyLocal: true, saveBaseline: true))
                }
            }
        }
        for collection in PBFinanceSchema.collections {
            let localRows = local[collection.name] ?? [:]
            let remoteRows = remote[collection.name] ?? [:]
            let baselineRows = baselines[collection.name] ?? [:]
            let allIDs = Set(localRows.keys).union(remoteRows.keys).union(baselineRows.keys)
            for id in allIDs.sorted() {
                let localRecord = localRows[id]
                let remoteRecord = remoteRows[id]
                let baseline = baselineRows[id]
                if blocked[collection.name]?.contains(id) == true { continue }

                if collection.name == "CHECKINGACCOUNT_V1",
                   let numericID = Int64(id), splitTransactionIDs.contains(numericID) {
                    continue
                }
                if collection.name == "CHECKINGACCOUNT_V1",
                   let numericID = Int64(id), protectedTransactionIDs.contains(numericID) {
                    workingReport.protectedTransactions += 1
                    workingReport.addIssue(
                        "Transaction has linked stock, attachment, tag or custom-field data that this sync does not modify; it was left untouched.",
                        collection: collection.name,
                        businessId: id
                    )
                    continue
                }
                if collection.name == "SPLITTRANSACTIONS_V1",
                   let parent = localRecord?["TRANSID"]?.integerValue ?? remoteRecord?.fields["TRANSID"]?.integerValue,
                   splitTransactionIDs.contains(parent) {
                    continue
                }

                guard let localRecord, let remoteRecord else {
                    if baseline != nil {
                        workingReport.unsupportedDeletions += 1
                        workingReport.addIssue(
                            "A record present in the last common snapshot is now missing on one side. Automatic deletion or resurrection is disabled.",
                            collection: collection.name,
                            businessId: id
                        )
                    } else if let localRecord {
                        plans.append(.init(collection: collection, businessId: id, local: localRecord, remote: nil, merged: localRecord, pushCreate: true, applyLocal: false, saveBaseline: true))
                    } else if let remoteRecord {
                        plans.append(.init(collection: collection, businessId: id, local: nil, remote: remoteRecord, merged: remoteRecord.fields, pushCreate: false, applyLocal: true, saveBaseline: true))
                    }
                    continue
                }

                if baseline == nil {
                    if localRecord == remoteRecord.fields {
                        plans.append(.init(collection: collection, businessId: id, local: localRecord, remote: remoteRecord, merged: localRecord, pushCreate: false, applyLocal: false, saveBaseline: true))
                    } else {
                        try resolveConflict(collection: collection, id: id, local: localRecord, remote: remoteRecord,
                                            baseline: nil, choices: choices, blocked: &blocked,
                                            plans: &plans, report: &workingReport)
                    }
                    continue
                }

                let localChanges = changedFields(from: baseline!, to: localRecord)
                let remoteChanges = changedFields(from: baseline!, to: remoteRecord.fields)
                let overlapping = Set(localChanges.keys).intersection(remoteChanges.keys)
                let conflicting = overlapping.filter { localChanges[$0] != remoteChanges[$0] }
                if !conflicting.isEmpty {
                    try resolveConflict(collection: collection, id: id, local: localRecord, remote: remoteRecord,
                                        baseline: baseline, choices: choices, blocked: &blocked,
                                        plans: &plans, report: &workingReport)
                    continue
                }

                var merged = baseline!
                for (field, value) in localChanges { merged[field] = value }
                for (field, value) in remoteChanges { merged[field] = value }
                let localNeedsUpdate = localRecord != merged
                plans.append(.init(collection: collection, businessId: id, local: localRecord, remote: remoteRecord,
                                   merged: merged, pushCreate: false, applyLocal: localNeedsUpdate, saveBaseline: true))
            }
        }
        plans = skipDependentPlans(plans, blocked: &blocked, report: &workingReport)
        progress.report = workingReport
        return orderPlans(plans)
    }

    private func makeConflict(
        collection: String, id: String, local: [String: PBJSONValue], remote: PBRemoteRecord,
        baseline: [String: PBJSONValue]?
    ) throws -> PocketBaseRecordConflict {
        try PocketBaseRecordConflict(
            collection: collection, businessId: id, localSnapshot: Self.encodeSnapshot(local),
            remoteSnapshot: Self.encodeSnapshot(remote.fields), baselineSnapshot: baseline.map(Self.encodeSnapshot),
            remoteRecordId: remote.recordId, sessionID: databaseSessionID, instanceKey: instanceKey
        )
    }

    private func resolveConflict(
        collection: PBCollection, id: String, local: [String: PBJSONValue], remote: PBRemoteRecord,
        baseline: [String: PBJSONValue]?, choices: [String: PocketBaseConflictResolution],
        blocked: inout [String: Set<String>], plans: inout [PBPlannedRecord], report: inout PocketBaseSyncReport
    ) throws {
        let conflict = try makeConflict(collection: collection.name, id: id, local: local, remote: remote, baseline: baseline)
        report.reviewConflicts.append(conflict)
        guard let choice = choices[conflict.id]?.choice else {
            report.conflicts += 1
            report.blockingConflicts += 1
            report.addIssue("The local and server records differ. Review both versions before choosing.",
                            collection: collection.name, businessId: id)
            return
        }
        if choice == .skip {
            blocked[collection.name, default: []].insert(id)
            report.conflicts += 1
            report.skippedRecords += 1
            report.addIssue("Conflict skipped; dependent records will also be skipped.",
                            collection: collection.name, businessId: id)
            return
        }
        let merged = choice == .local ? local : remote.fields
        plans.append(.init(collection: collection, businessId: id, local: local, remote: remote,
                           merged: merged, pushCreate: false, applyLocal: local != merged, saveBaseline: true))
    }

    private static func sqliteNoCase(_ value: String) -> String {
        String(decoding: value.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }

    private func skipDependentPlans(
        _ plans: [PBPlannedRecord], blocked: inout [String: Set<String>], report: inout PocketBaseSyncReport
    ) -> [PBPlannedRecord] {
        func references(_ plan: PBPlannedRecord, _ record: [String: PBJSONValue]) -> [(String, String)] {
            var result: [(String, String)] = []
            func add(_ field: String, _ collection: String) {
                if let id = record[field]?.integerValue, id > 0 { result.append((collection, String(id))) }
            }
            switch plan.collection.name {
            case "CATEGORY_V1": add("PARENTID", "CATEGORY_V1")
            case "PAYEE_V1": add("CATEGID", "CATEGORY_V1")
            case "ACCOUNTLIST_V1", "ASSETS_V1", "CURRENCYHISTORY_V1": add("CURRENCYID", "CURRENCYFORMATS_V1")
            case "STOCK_V1": add("HELDAT", "ACCOUNTLIST_V1")
            case "CHECKINGACCOUNT_V1":
                add("ACCOUNTID", "ACCOUNTLIST_V1")
                if record["TRANSCODE"]?.stringValue?.caseInsensitiveCompare("Transfer") == .orderedSame {
                    add("TOACCOUNTID", "ACCOUNTLIST_V1")
                }
                add("PAYEEID", "PAYEE_V1")
                add("CATEGID", "CATEGORY_V1")
            case "SPLITTRANSACTIONS_V1":
                add("TRANSID", "CHECKINGACCOUNT_V1")
                add("CATEGID", "CATEGORY_V1")
            case "TRANSLINK_V1":
                add("CHECKINGACCOUNTID", "CHECKINGACCOUNT_V1")
            case "SHAREINFO_V1":
                add("CHECKINGACCOUNTID", "CHECKINGACCOUNT_V1")
            default: break
            }
            return result
        }
        func mark(_ collection: String, _ id: String, _ reason: String) -> Bool {
            guard blocked[collection, default: []].insert(id).inserted else { return false }
            report.skippedRecords += 1
            report.addIssue(reason, collection: collection, businessId: id)
            return true
        }
        var changed = true
        while changed {
            changed = false
            for plan in plans {
                let collection = plan.collection.name
                let records = [plan.local, plan.remote?.fields, plan.merged].compactMap { $0 }
                if blocked[collection]?.contains(plan.businessId) != true,
                   records.flatMap({ references(plan, $0) }).contains(where: { blocked[$0.0]?.contains($0.1) == true }) {
                    if mark(collection, plan.businessId, "A referenced record was skipped; this record was also skipped.") {
                        changed = true
                    }
                }
                if collection == "SPLITTRANSACTIONS_V1",
                   blocked[collection]?.contains(plan.businessId) == true {
                    for record in records {
                        if let parent = record["TRANSID"]?.integerValue, parent > 0,
                           mark("CHECKINGACCOUNT_V1", String(parent),
                                "A split detail was skipped; the entire split group was skipped.") {
                            changed = true
                        }
                    }
                }
            }
        }
        return plans.filter { blocked[$0.collection.name]?.contains($0.businessId) != true }
    }

    private func validSplitGroup(
        parent: [String: PBJSONValue],
        splits: [[String: PBJSONValue]]
    ) -> Bool {
        guard !splits.isEmpty,
              let type = parent["TRANSCODE"]?.stringValue, ["Withdrawal", "Deposit", "Transfer"].contains(type),
              let status = parent["STATUS"]?.stringValue, ["", "R", "V", "F", "D"].contains(status),
              let account = parent["ACCOUNTID"]?.integerValue, account > 0,
              let date = parent["TRANSDATE"]?.stringValue, validSplitDate(date, optional: false, dateOnly: true),
              let updated = parent["LASTUPDATEDTIME"]?.stringValue, validSplitDate(updated, optional: true, dateOnly: false),
              let deleted = parent["DELETEDTIME"]?.stringValue, validSplitDate(deleted, optional: true, dateOnly: false),
              case .number(let decimalAmount) = parent["TRANSAMOUNT"] else {
            return false
        }
        if type == "Transfer" {
            guard let destination = parent["TOACCOUNTID"]?.integerValue,
                  destination > 0, destination != account else { return false }
        }
        let amount = NSDecimalNumber(decimal: decimalAmount).doubleValue
        guard amount.isFinite else { return false }
        var total = 0.0
        var magnitude = 0.0
        for split in splits {
            guard let category = split["CATEGID"]?.integerValue, category > 0,
                  split["NOTES"]?.stringValue != nil,
                  case .number(let decimal) = split["SPLITTRANSAMOUNT"] else { return false }
            let value = NSDecimalNumber(decimal: decimal).doubleValue
            guard value.isFinite else { return false }
            total += value
            magnitude += abs(value)
        }
        guard total.isFinite, magnitude.isFinite else { return false }
        return abs(total - amount) <= 1e-8 + Double.ulpOfOne * Double(splits.count + 1) * magnitude
    }

    private func validSplitDate(_ value: String, optional: Bool, dateOnly: Bool) -> Bool {
        if value.isEmpty { return optional }
        let format: String
        var normalized = value
        if value.count == 10 && dateOnly {
            format = "yyyy-MM-dd"
        } else if value.count == 19 {
            let separator = value.index(value.startIndex, offsetBy: 10)
            if normalized[separator] == " " { normalized.replaceSubrange(separator...separator, with: "T") }
            format = "yyyy-MM-dd'T'HH:mm:ss"
        } else {
            return false
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        formatter.dateFormat = format
        guard let date = formatter.date(from: normalized) else { return false }
        return formatter.string(from: date) == normalized
    }

    private func changedFields(
        from baseline: [String: PBJSONValue],
        to record: [String: PBJSONValue]
    ) -> [String: PBJSONValue] {
        record.filter { baseline[$0.key] != $0.value }
    }

    private func orderPlans(_ plans: [PBPlannedRecord]) -> [PBPlannedRecord] {
        let rank = Dictionary(uniqueKeysWithValues: PBFinanceSchema.collections.enumerated().map { ($1.name, $0) })
        let categoryParents = Dictionary(uniqueKeysWithValues: plans.compactMap { plan -> (String, Int64)? in
            guard plan.collection.name == "CATEGORY_V1",
                  let parent = plan.local?["PARENTID"]?.integerValue ?? plan.remote?.fields["PARENTID"]?.integerValue else {
                return nil
            }
            return (plan.businessId, parent)
        })
        func categoryDepth(_ id: String, visiting: Set<String> = []) -> Int {
            guard !visiting.contains(id), let parent = categoryParents[id], parent > 0 else { return 0 }
            let parentId = String(parent)
            guard categoryParents[parentId] != nil else { return 1 }
            return 1 + categoryDepth(parentId, visiting: visiting.union([id]))
        }
        return plans.sorted {
            let left = rank[$0.collection.name] ?? Int.max
            let right = rank[$1.collection.name] ?? Int.max
            if left != right { return left < right }
            if $0.collection.name == "CATEGORY_V1" {
                let ld = categoryDepth($0.businessId)
                let rd = categoryDepth($1.businessId)
                if ld != rd { return ld < rd }
            }
            return $0.businessId < $1.businessId
        }
    }

    private func createMissingServerRecords(
        plans: [PBPlannedRecord],
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        let splitCreates = plans.filter { $0.collection.name == "SPLITTRANSACTIONS_V1" && $0.pushCreate }
        let groupedSplits = Dictionary(grouping: splitCreates) { $0.merged["TRANSID"]?.integerValue }
        let totals = Dictionary(grouping: plans.filter(\.pushCreate), by: { $0.collection.name }).mapValues(\.count)
        var completed: [String: Int] = [:]
        func showProgress(_ collection: String) async {
            await onProgress(.init(stage: .creatingServer, collection: collection,
                                   completed: completed[collection, default: 0], total: totals[collection, default: 0],
                                   tablesCompleted: totals.filter { completed[$0.key, default: 0] == $0.value }.count,
                                   tableCount: totals.count))
        }
        for plan in plans where plan.pushCreate {
            if plan.collection.name == "SPLITTRANSACTIONS_V1" { continue }
            await showProgress(plan.collection.name)
            if plan.collection.name == "CHECKINGACCOUNT_V1",
               let id = Int64(plan.businessId), let splits = groupedSplits[id] {
                try await createSplitGroup(parent: plan, splits: splits, token: token, expected: expected, progress: progress)
                completed[plan.collection.name, default: 0] += 1
                completed["SPLITTRANSACTIONS_V1", default: 0] += splits.count
                await showProgress(plan.collection.name)
                await showProgress("SPLITTRANSACTIONS_V1")
                continue
            }
            let body = try JSONEncoder().encode(PBJSONValue.object(plan.merged))
            let data = try await request(
                path: "/api/collections/\(plan.collection.name)/records",
                method: "POST",
                body: body,
                token: token,
                expected: expected,
                progress: progress,
                serverWrite: .create
            )
            let result = try Self.decodeObject(data)
            guard plan.collection.fields.allSatisfy({ result[$0] == plan.merged[$0] }) else {
                throw PocketBaseSyncError.invalidResponse(
                    "Server create for \(plan.collection.name) did not preserve record \(plan.businessId). Review the server before retrying."
                )
            }
            completed[plan.collection.name, default: 0] += 1
            await showProgress(plan.collection.name)
        }
    }

    private func verifyReviewedConflicts(
        _ resolutions: [PocketBaseConflictResolution], remote: PBRemoteMap, token: String,
        expected: PBLocalSnapshot, progress: PBProgress
    ) async throws {
        for resolution in resolutions where resolution.choice != .skip {
            let conflict = resolution.conflict
            guard let collection = PBFinanceSchema.byName[conflict.collection],
                  let record = remote[conflict.collection]?[conflict.businessId],
                  let escapedID = record.recordId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                throw PocketBaseSyncError.staleDatabase("A reviewed server record is no longer available. Review it again.")
            }
            let path = "/api/collections/\(collection.name)/records/\(escapedID)"
            let current = try Self.decodeObject(await request(
                path: path, method: "GET", body: nil, token: token, expected: expected, progress: progress
            ))
            guard current["id"]?.stringValue == record.recordId,
                  collection.fields.allSatisfy({ current[$0] == record.fields[$0] }) else {
                throw PocketBaseSyncError.staleDatabase(
                    "\(collection.name) record \(conflict.businessId) changed while resolving the conflict. Review it again."
                )
            }
        }
    }

    private func createSplitGroup(
        parent: PBPlannedRecord,
        splits: [PBPlannedRecord],
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        let parents = try await fetchAll(collection: parent.collection, token: token, expected: expected, progress: progress)
        let remoteSplits = try await fetchAll(collection: splits[0].collection, token: token, expected: expected, progress: progress)
        guard parents[parent.businessId] == nil,
              splits.allSatisfy({ remoteSplits[$0.businessId] == nil }),
              !remoteSplits.values.contains(where: { $0.fields["TRANSID"]?.integerValue == Int64(parent.businessId) }) else {
            throw PocketBaseSyncError.invalidResponse(
                "The split transaction or one of its split IDs appeared on the server. Synchronize again."
            )
        }
        let group = [parent] + splits
        
        // Try batch API first, fall back to individual requests if not available
        do {
            let requests = group.map { plan in
                PBJSONValue.object([
                    "method": .string("POST"),
                    "url": .string("/api/collections/\(plan.collection.name)/records"),
                    "body": .object(plan.merged)
                ])
            }
            let body = try JSONEncoder().encode(PBJSONValue.object(["requests": .array(requests)]))
            let data = try await request(path: "/api/batch", method: "POST", body: body, token: token,
                                         expected: expected, progress: progress, serverWrite: .batch)
            let results = try JSONDecoder().decode([PBJSONValue].self, from: data)
            guard results.count == group.count,
                  results.allSatisfy({ result in
                      guard case .object(let item) = result, let status = item["status"]?.integerValue else { return false }
                      return (200..<300).contains(status)
                  }) else {
                throw PocketBaseSyncError.invalidResponse("The split transaction batch response is incomplete. Check the server before retrying.")
            }
            progress.report.createdOnServer += group.count
            progress.report.mayHaveUnconfirmedServerWrite = false
            for (plan, result) in zip(group, results) {
                guard case .object(let item) = result, case .object(let record) = item["body"],
                      let id = record["id"]?.stringValue, !id.isEmpty,
                      plan.collection.fields.allSatisfy({ record[$0] == plan.merged[$0] }) else {
                    throw PocketBaseSyncError.invalidResponse(
                        "The server did not preserve split group \(parent.businessId). Review the server before retrying."
                    )
                }
            }
        } catch let error as PocketBaseSyncError {
            if case .http(403, _) = error {
                // Batch not available — fall back to individual creates
                for plan in group {
                    let body = try JSONEncoder().encode(PBJSONValue.object(plan.merged))
                    let data = try await request(
                        path: "/api/collections/\(plan.collection.name)/records",
                        method: "POST", body: body, token: token,
                        expected: expected, progress: progress, serverWrite: .create
                    )
                    let result = try Self.decodeObject(data)
                    guard plan.collection.fields.allSatisfy({ result[$0] == plan.merged[$0] }) else {
                        throw PocketBaseSyncError.invalidResponse(
                            "The server did not preserve split group \(parent.businessId). Review the server before retrying."
                        )
                    }
                    progress.report.createdOnServer += 1
                }
                progress.report.mayHaveUnconfirmedServerWrite = false
            } else {
                throw error
            }
        }
    }

    private func updateServerRecords(
        plans: [PBPlannedRecord],
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        let splits = plans.filter {
            $0.collection.name == "SPLITTRANSACTIONS_V1" && $0.local != nil && $0.remote != nil
        }
        let groupedSplits = Dictionary(grouping: splits) { $0.merged["TRANSID"]?.integerValue }
        let changes = plans.filter { $0.remote != nil && $0.remote?.fields != $0.merged }
        let totals = Dictionary(grouping: changes, by: { $0.collection.name }).mapValues(\.count)
        var completed: [String: Int] = [:]
        func showProgress(_ collection: String) async {
            await onProgress(.init(stage: .updatingServer, collection: collection,
                                   completed: completed[collection, default: 0], total: totals[collection, default: 0],
                                   tablesCompleted: totals.filter { completed[$0.key, default: 0] == $0.value }.count,
                                   tableCount: totals.count))
        }
        for plan in plans {
            if plan.collection.name == "SPLITTRANSACTIONS_V1", plan.local != nil, plan.remote != nil {
                continue
            }
            if plan.collection.name == "CHECKINGACCOUNT_V1", plan.local != nil, plan.remote != nil,
               let id = Int64(plan.businessId), let group = groupedSplits[id] {
                if ([plan] + group).contains(where: { $0.applyLocal || $0.remote?.fields != $0.merged }) {
                    await showProgress(plan.collection.name)
                    try await updateSplitGroup(parent: plan, splits: group, token: token,
                                               expected: expected, progress: progress)
                    for changed in [plan] + group where changed.remote?.fields != changed.merged {
                        completed[changed.collection.name, default: 0] += 1
                    }
                    await showProgress(plan.collection.name)
                    if group.contains(where: { $0.remote?.fields != $0.merged }) {
                        await showProgress("SPLITTRANSACTIONS_V1")
                    }
                }
                continue
            }
            guard let remote = plan.remote, remote.fields != plan.merged else { continue }
            await showProgress(plan.collection.name)
            guard let escapedID = remote.recordId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                throw PocketBaseSyncError.invalidResponse("Invalid record ID for \(plan.collection.name).")
            }
            let path = "/api/collections/\(plan.collection.name)/records/\(escapedID)"
            let current = try Self.decodeObject(await request(
                path: path, method: "GET", body: nil, token: token, expected: expected, progress: progress
            ))
            guard current["id"]?.stringValue == remote.recordId,
                  plan.collection.fields.allSatisfy({ current[$0] == remote.fields[$0] }) else {
                throw PocketBaseSyncError.invalidResponse(
                    "\(plan.collection.name) record \(plan.businessId) changed on the server. Synchronize again."
                )
            }
            let changes = changedFields(from: remote.fields, to: plan.merged)
            let body = try JSONEncoder().encode(PBJSONValue.object(changes))
            let result = try Self.decodeObject(await request(
                path: path, method: "PATCH", body: body, token: token, expected: expected,
                progress: progress, serverWrite: .update
            ))
            guard result["id"]?.stringValue == remote.recordId,
                  plan.collection.fields.allSatisfy({ result[$0] == plan.merged[$0] }) else {
                throw PocketBaseSyncError.invalidResponse(
                    "Server update for \(plan.collection.name) did not preserve record \(plan.businessId). Review the server before retrying."
                )
            }
            completed[plan.collection.name, default: 0] += 1
            await showProgress(plan.collection.name)
        }
    }

    private func updateSplitGroup(
        parent: PBPlannedRecord,
        splits: [PBPlannedRecord],
        token: String,
        expected: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        let parents = try await fetchAll(collection: parent.collection, token: token, expected: expected, progress: progress)
        let allSplits = try await fetchAll(collection: splits[0].collection, token: token, expected: expected, progress: progress)
        let currentSplits = allSplits.filter { $0.value.fields["TRANSID"]?.integerValue == Int64(parent.businessId) }
        let originalSplits = Dictionary(uniqueKeysWithValues: splits.compactMap { plan in
            plan.remote.map { (plan.businessId, $0) }
        })
        guard parents[parent.businessId] == parent.remote, currentSplits == originalSplits else {
            throw PocketBaseSyncError.invalidResponse(
                "The split transaction or its details changed on the server. Synchronize again."
            )
        }
        let changed = ([parent] + splits).filter { $0.remote?.fields != $0.merged }
        guard !changed.isEmpty else { return }
        
        // Try batch API first, fall back to individual requests if not available
        do {
            let requests = try changed.map { plan -> PBJSONValue in
                guard let remote = plan.remote,
                      let id = remote.recordId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                    throw PocketBaseSyncError.invalidResponse("Invalid record ID for \(plan.collection.name).")
                }
                return .object([
                    "method": .string("PATCH"),
                    "url": .string("/api/collections/\(plan.collection.name)/records/\(id)"),
                    "body": .object(changedFields(from: remote.fields, to: plan.merged))
                ])
            }
            let body = try JSONEncoder().encode(PBJSONValue.object(["requests": .array(requests)]))
            let data = try await request(path: "/api/batch", method: "POST", body: body, token: token,
                                         expected: expected, progress: progress, serverWrite: .batch)
            let results = try JSONDecoder().decode([PBJSONValue].self, from: data)
            guard results.count == changed.count, results.allSatisfy({ result in
                guard case .object(let item) = result, let status = item["status"]?.integerValue else { return false }
                return (200..<300).contains(status)
            }) else {
                throw PocketBaseSyncError.invalidResponse("The split transaction batch response is incomplete. Check the server before retrying.")
            }
            progress.report.updatedOnServer += changed.count
            progress.report.mayHaveUnconfirmedServerWrite = false
            for (plan, result) in zip(changed, results) {
                guard case .object(let item) = result, case .object(let record) = item["body"],
                      record["id"]?.stringValue == plan.remote?.recordId,
                      plan.collection.fields.allSatisfy({ record[$0] == plan.merged[$0] }) else {
                    throw PocketBaseSyncError.invalidResponse(
                        "The server did not preserve split group \(parent.businessId). Review the server before retrying."
                    )
                }
            }
        } catch let error as PocketBaseSyncError {
            if case .http(403, _) = error {
                // Batch not available — fall back to individual updates
                for plan in changed {
                    guard let remote = plan.remote,
                          let id = remote.recordId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
                        throw PocketBaseSyncError.invalidResponse("Invalid record ID for \(plan.collection.name).")
                    }
                    let path = "/api/collections/\(plan.collection.name)/records/\(id)"
                    let changes = changedFields(from: remote.fields, to: plan.merged)
                    let body = try JSONEncoder().encode(PBJSONValue.object(changes))
                    let result = try Self.decodeObject(await request(
                        path: path, method: "PATCH", body: body, token: token,
                        expected: expected, progress: progress, serverWrite: .update
                    ))
                    guard record_check(result, plan) else {
                        throw PocketBaseSyncError.invalidResponse(
                            "The server did not preserve split group \(parent.businessId). Review the server before retrying."
                        )
                    }
                    progress.report.updatedOnServer += 1
                }
                progress.report.mayHaveUnconfirmedServerWrite = false
            } else {
                throw error
            }
        }
    }
    
    private func record_check(_ result: [String: PBJSONValue], _ plan: PBPlannedRecord) -> Bool {
        guard result["id"]?.stringValue == plan.remote?.recordId,
              plan.collection.fields.allSatisfy({ result[$0] == plan.merged[$0] }) else {
            return false
        }
        return true
    }

    private func applyLocalChanges(
        plans: [PBPlannedRecord],
        original: PBLocalSnapshot,
        progress: PBProgress
    ) async throws {
        try checkSession()
        let changedCounts: (Int, Int)
        do {
            changedCounts = try await onDatabase {
                try self.sessionGuard.withCurrentSession(self.databaseSessionID) {
                    var insertedLocally = 0
                    var updatedLocally = 0
                    let totals = Dictionary(grouping: plans, by: { $0.collection.name }).mapValues(\.count)
                    var completed: [String: Int] = [:]
                    var previousCollection: String?
                    var operation = "Starting the local transaction"
                    let notify = self.onProgress
                    func showProgress(_ collection: String, _ count: Int) {
                        let update = PocketBaseSyncProgress(stage: .importing, collection: collection,
                            completed: count, total: totals[collection],
                            tablesCompleted: totals.filter { completed[$0.key, default: 0] == $0.value }.count,
                            tableCount: totals.count)
                        DispatchQueue.main.async { notify(update) }
                    }
                    do { try self.db.transaction(.immediate) {
                        operation = "Checking the local snapshot before import"
                        let current = try self.readLocalSnapshot()
                        guard current.records == original.records, current.baseline == original.baseline else {
                            throw PocketBaseSyncError.staleDatabase(
                                "Local financial data or sync history changed before import. No local records were changed; confirmed server writes are listed in the failure report."
                            )
                        }
                        for plan in plans {
                            let collection = plan.collection.name
                            operation = "Processing \(collection) record \(plan.businessId)"
                            if previousCollection != collection {
                                showProgress(collection, completed[collection, default: 0])
                                previousCollection = collection
                            }
                            if plan.applyLocal, let existing = plan.local {
                                let values = plan.collection.fields.compactMap { field -> String? in
                                    guard existing[field] != plan.merged[field], let value = plan.merged[field] else { return nil }
                                    return "\(Self.quoteIdentifier(field)) = \(value.sqlLiteral)"
                                }
                                if !values.isEmpty {
                                    try self.db.execute("""
                                        UPDATE \(Self.quoteIdentifier(plan.collection.name))
                                        SET \(values.joined(separator: ", "))
                                        WHERE \(Self.quoteIdentifier(plan.collection.primaryKey)) = \(Self.sqlInteger(plan.businessId))
                                        """)
                                    updatedLocally += 1
                                }
                            } else if plan.applyLocal, plan.local == nil {
                                let columns = plan.collection.fields.map(Self.quoteIdentifier).joined(separator: ", ")
                                let values = plan.collection.fields.map { plan.merged[$0]?.sqlLiteral ?? "NULL" }.joined(separator: ", ")
                                try self.db.execute("""
                                    INSERT INTO \(Self.quoteIdentifier(plan.collection.name)) (\(columns))
                                    VALUES (\(values))
                                    """)
                                insertedLocally += 1
                            }

                            if plan.saveBaseline {
                                let encoded = try Self.encodeSnapshot(plan.merged)
                                try self.db.execute("""
                                    INSERT INTO _POCKETBASE_SYNC_BASELINE (INSTANCE_KEY, COLLECTION, BUSINESS_ID, SNAPSHOT)
                                    VALUES (\(Self.sqlString(self.instanceKey)), \(Self.sqlString(plan.collection.name)), \(Self.sqlString(plan.businessId)), \(Self.sqlString(encoded)))
                                    ON CONFLICT (INSTANCE_KEY, COLLECTION, BUSINESS_ID)
                                    DO UPDATE SET SNAPSHOT = excluded.SNAPSHOT
                                    """)
                            }
                            completed[collection, default: 0] += 1
                            let count = completed[collection, default: 0]
                            if count % 50 == 0 || count == totals[collection] {
                                showProgress(collection, count)
                            }
                        }
                        operation = "Committing the local transaction"
                    } } catch let error as SQLite.Result {
                        throw PocketBaseSyncError.invalidLocalDatabase("\(operation) failed: \(Self.describeError(error))")
                    }
                    return (insertedLocally, updatedLocally)
                }
            }
        } catch {
            await flushLocalProgress()
            throw error
        }
        await flushLocalProgress()
        progress.report.insertedLocally += changedCounts.0
        progress.report.updatedLocally += changedCounts.1
    }

    private func flushLocalProgress() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func validateReferences(local: PBRecordMap, remote: PBRemoteMap) throws {
        var rows: PBRecordMap = [:]
        for collection in PBFinanceSchema.collections {
            var merged = (remote[collection.name] ?? [:]).mapValues(\.fields)
            for (id, record) in local[collection.name] ?? [:] where merged[id] == nil {
                merged[id] = record
            }
            rows[collection.name] = merged
        }

        func contains(_ collection: String, _ id: Int64) -> Bool {
            id <= 0 || rows[collection]?[String(id)] != nil
        }
        for (id, record) in rows["ACCOUNTLIST_V1"] ?? [:] {
            guard let currency = record["CURRENCYID"]?.integerValue,
                  contains("CURRENCYFORMATS_V1", currency) else {
                throw PocketBaseSyncError.invalidResponse("Account \(id) references a missing currency.")
            }
        }
        for (id, record) in rows["PAYEE_V1"] ?? [:] {
            if let category = record["CATEGID"]?.integerValue, !contains("CATEGORY_V1", category) {
                throw PocketBaseSyncError.invalidResponse("Payee \(id) references a missing category.")
            }
        }
        for (id, record) in rows["CATEGORY_V1"] ?? [:] {
            if let parent = record["PARENTID"]?.integerValue, parent > 0,
               rows["CATEGORY_V1"]?[String(parent)] == nil {
                throw PocketBaseSyncError.invalidResponse("Category \(id) references a missing parent category.")
            }
        }
        var visitingCategories = Set<String>()
        var visitedCategories = Set<String>()
        func visitCategory(_ id: String) throws {
            if visitedCategories.contains(id) { return }
            guard visitingCategories.insert(id).inserted else {
                throw PocketBaseSyncError.invalidResponse("Category hierarchy contains a cycle at category \(id).")
            }
            if let parent = rows["CATEGORY_V1"]?[id]?["PARENTID"]?.integerValue, parent > 0 {
                try visitCategory(String(parent))
            }
            visitingCategories.remove(id)
            visitedCategories.insert(id)
        }
        for id in (rows["CATEGORY_V1"] ?? [:]).keys {
            try visitCategory(id)
        }
        for (id, record) in rows["ASSETS_V1"] ?? [:] {
            if let currency = record["CURRENCYID"]?.integerValue, !contains("CURRENCYFORMATS_V1", currency) {
                throw PocketBaseSyncError.invalidResponse("Asset \(id) references a missing currency.")
            }
        }
        for (id, record) in rows["STOCK_V1"] ?? [:] {
            if let account = record["HELDAT"]?.integerValue, !contains("ACCOUNTLIST_V1", account) {
                throw PocketBaseSyncError.invalidResponse("Stock \(id) references a missing account.")
            }
        }
        for (id, record) in rows["CURRENCYHISTORY_V1"] ?? [:] {
            guard let currency = record["CURRENCYID"]?.integerValue,
                  contains("CURRENCYFORMATS_V1", currency) else {
                throw PocketBaseSyncError.invalidResponse("Currency history \(id) references a missing currency.")
            }
        }
        for (id, record) in rows["CHECKINGACCOUNT_V1"] ?? [:] {
            guard let account = record["ACCOUNTID"]?.integerValue,
                  contains("ACCOUNTLIST_V1", account) else {
                throw PocketBaseSyncError.invalidResponse("Transaction \(id) references a missing account.")
            }
            if record["TRANSCODE"]?.stringValue?.caseInsensitiveCompare("Transfer") == .orderedSame {
                guard let destination = record["TOACCOUNTID"]?.integerValue, destination > 0,
                      contains("ACCOUNTLIST_V1", destination) else {
                    let destination = record["TOACCOUNTID"]?.integerValue.map(String.init) ?? "unset"
                    throw PocketBaseSyncError.invalidResponse(
                        "Transaction \(id) references a missing destination account \(destination). Check both the local database and PocketBase; no server writes were started."
                    )
                }
            }
            if let payee = record["PAYEEID"]?.integerValue, !contains("PAYEE_V1", payee) {
                throw PocketBaseSyncError.invalidResponse("Transaction \(id) references a missing payee.")
            }
            if let category = record["CATEGID"]?.integerValue, !contains("CATEGORY_V1", category) {
                throw PocketBaseSyncError.invalidResponse("Transaction \(id) references a missing category.")
            }
        }
        let shareIDs = Set((local["SHAREINFO_V1"] ?? [:]).values.compactMap { $0["SHAREINFOID"]?.integerValue })
            .union((remote["SHAREINFO_V1"] ?? [:]).values.compactMap { $0.fields["SHAREINFOID"]?.integerValue })
        for (id, record) in rows["SPLITTRANSACTIONS_V1"] ?? [:] {
            guard let transaction = record["TRANSID"]?.integerValue,
                  rows["CHECKINGACCOUNT_V1"]?[String(transaction)] != nil || shareIDs.contains(transaction) else {
                throw PocketBaseSyncError.invalidResponse("Split \(id) references a missing transaction.")
            }
            if let category = record["CATEGID"]?.integerValue, !contains("CATEGORY_V1", category) {
                throw PocketBaseSyncError.invalidResponse("Split \(id) references a missing category.")
            }
        }
    }

    private static func decodeObject(_ data: Data) throws -> [String: PBJSONValue] {
        do {
            return try JSONDecoder().decode([String: PBJSONValue].self, from: data)
        } catch {
            throw PocketBaseSyncError.invalidResponse(error.localizedDescription)
        }
    }

    private static func describeError(_ error: Error) -> String {
        switch error {
        case SQLite.Result.error(let message, let code, _):
            return "SQLite error \(code): \(message)"
        case SQLite.Result.extendedError(let message, let code, _):
            return "SQLite extended error \(code): \(message)"
        default:
            return error.localizedDescription
        }
    }

    private static func httpError(status: Int, data: Data) -> PocketBaseSyncError {
        let response = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let message = response?["message"] as? String ?? String(data: data, encoding: .utf8) ?? "Request failed"
        return .http(status: status, message: message)
    }

    private static func encodeSnapshot(_ record: [String: PBJSONValue]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(PBJSONValue.object(record))
        guard let result = String(data: data, encoding: .utf8) else {
            throw PocketBaseSyncError.invalidLocalDatabase("Could not encode synchronization baseline.")
        }
        return result
    }

    private static func quoteIdentifier(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func sqlString(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
    }

    private static func sqlInteger(_ value: String) -> String {
        Int64(value).map(String.init) ?? "0"
    }
}

private struct PBPlannedRecord: Sendable {
    let collection: PBCollection
    let businessId: String
    let local: [String: PBJSONValue]?
    let remote: PBRemoteRecord?
    let merged: [String: PBJSONValue]
    let pushCreate: Bool
    let applyLocal: Bool
    let saveBaseline: Bool
}
