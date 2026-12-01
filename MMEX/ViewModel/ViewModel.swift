//
//  ViewModel.swift
//  MMEX
//
//  2024-10-19: Created by George Ef (george.a.ef@gmail.com)
//

import SwiftUI
import SQLite

@MainActor
class ViewModel: ObservableObject {
    // for file database: db != nil && databaseURL != nil
    // for in-memmory database: db != nil && databaseURL == nil
    @Published var isDatabaseConnected = false
    @Published var recentDatabases = RecentDatabase.load()
    @Published var databaseSessionID = UUID()
    @Published private(set) var dataRevision = UUID()
    private(set) var cacheRevision = UUID()
    @Published var pocketBaseSyncInProgress = false
    @Published var pocketBaseSyncProgress = PocketBaseSyncProgress(stage: .preparing)
    @Published var pocketBaseSyncReport: PocketBaseSyncReport?
    @Published var pocketBaseSyncError: String?
    private(set) var pocketBaseSyncSessionGuard: PocketBaseSyncSessionGuard?
    var db: Connection?
    var databaseURL: URL?
    var securityScopedDatabaseURL: URL?

    @Published var journalList  : LoadState = .init()
    @Published var insightsList : LoadState = .init()
    @Published var enterList    : LoadState = .init()
    @Published var manageList   : LoadState = .init()
    @Published var settingsList : LoadState = .init()

    typealias I = InfotableRepository
    @Published var infotableList : InfotableList  = .init()

    typealias U = CurrencyRepository
    typealias UH = CurrencyHistoryRepository
    @Published var currencyList  : CurrencyList  = .init()
    @Published var currencyGroup : CurrencyGroup = .init()

    typealias A = AccountRepository
    @Published var accountList  : AccountList  = .init()
    @Published var accountGroup : AccountGroup = .init()

    typealias E = AssetRepository
    @Published var assetList  : AssetList  = .init()
    @Published var assetGroup : AssetGroup = .init()

    typealias S = StockRepository
    typealias SH = StockHistoryRepository
    @Published var stockList  : StockList  = .init()
    @Published var stockGroup : StockGroup = .init()

    typealias C = CategoryRepository
    @Published var categoryList  : CategoryList  = .init()
    @Published var categoryGroup : CategoryGroup = .init()

    typealias P = PayeeRepository
    @Published var payeeList  : PayeeList  = .init()
    @Published var payeeGroup : PayeeGroup = .init()

    typealias T = TransactionRepository
    typealias TP = TransactionSplitRepository
    typealias TL = TransactionLinkRepository
    typealias TS = TransactionShareRepository
    static let T_table: SQLite.Table = T.table.filter(T.col_deletedTime == "")
    @Published var transactionList  : TransactionList  = .init()
    //@Published var transactionGroup : TransactionGroup = .init()

    typealias Q = ScheduledRepository
    typealias QP = ScheduledSplitRepository
    @Published var scheduledList  : ScheduledList  = .init()
    @Published var scheduledGroup : ScheduledGroup = .init()

    typealias G = TagRepository
    typealias GL = TagLinkRepository
    @Published var tagList  : TagList  = .init()
    @Published var tagGroup : TagGroup = .init()

    typealias F = FieldRepository
    typealias FV = FieldValueRepository
    @Published var fieldList  : FieldList  = .init()
    @Published var fieldGroup : FieldGroup = .init()

    typealias D = AttachmentRepository
    @Published var attachmentList  : AttachmentList  = .init()
    @Published var attachmentGroup : AttachmentGroup = .init()

    typealias BP = BudgetPeriodRepository
    @Published var budgetPeriodList  : BudgetPeriodList  = .init()
    @Published var budgetPeriodGroup : BudgetPeriodGroup = .init()

    typealias B = BudgetRepository
    @Published var budgetList  : BudgetList  = .init()
    @Published var budgetGroup : BudgetGroup = .init()

    typealias R = ReportRepository
    @Published var reportList  : ReportList  = .init()
    @Published var reportGroup : ReportGroup = .init()
    
    init() {
    }

    init(withStoredDatabase: Void) {
        connectToStoredDatabase()
    }

    init(withSampleDatabaseInMemory: Void) {
        createDatabase(at: nil, sampleData: true)
    }

    func invalidatePocketBaseSession() {
        pocketBaseSyncSessionGuard?.invalidate()
        pocketBaseSyncSessionGuard = nil
        invalidateLoadedData()
        if !pocketBaseSyncInProgress {
            pocketBaseSyncReport = nil
            pocketBaseSyncError = nil
        }
    }

    func beginDatabaseSession() {
        let sessionID = UUID()
        pocketBaseSyncSessionGuard = PocketBaseSyncSessionGuard(sessionID: sessionID)
        databaseSessionID = sessionID
    }

    func invalidateLoadedData() {
        cacheRevision = UUID()
        unloadAllGroup()
        journalList = .init()
        insightsList = .init()
        enterList = .init()
        manageList = .init()
        settingsList = .init()
        infotableList = .init()
        currencyList = .init()
        accountList = .init()
        assetList = .init()
        stockList = .init()
        categoryList = .init()
        payeeList = .init()
        transactionList = .init()
        scheduledList = .init()
        tagList = .init()
        fieldList = .init()
        attachmentList = .init()
        budgetPeriodList = .init()
        budgetList = .init()
        reportList = .init()
    }

    func notifyDataReloaded() {
        dataRevision = UUID()
    }

    var hasDataReloadErrors: Bool {
        [
            infotableList.state, currencyList.state, accountList.state, assetList.state, stockList.state,
            categoryList.state, payeeList.state, transactionList.state, scheduledList.state, tagList.state,
            fieldList.state, attachmentList.state, budgetPeriodList.state, budgetList.state, reportList.state,
            manageList
        ].contains(.error)
    }
}

extension ViewModel {
    static var withoutData: ViewModel {
        ViewModel()
    }

    static var withSampleData: ViewModel {
        ViewModel(withSampleDatabaseInMemory: ())
    }
}
