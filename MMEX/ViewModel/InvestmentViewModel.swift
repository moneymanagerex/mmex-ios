//
//  InvestmentViewModel.swift
//  MMEX
//
//  Investment section state management and operations.
//

import SwiftUI
import SQLite

@MainActor
final class InvestmentViewModel: ObservableObject {
    
    // MARK: - Published State
    
    @Published var stockPositions: [StockPosition] = []
    @Published var assetPositions: [AssetPosition] = []
    @Published var portfolioSummary: PortfolioSummary = .empty
    @Published var investmentAccounts: [InvestmentAccountSummary] = []
    @Published var investmentTransactions: [InvestmentTransactionEntry] = []
    
    @Published var isLoading = false
    @Published var loadError: String? = nil
    @Published private(set) var hasLoadedData = false
    
    // Filters
    @Published var searchText: String = ""
    @Published var accountFilterId: DataId? = nil
    @Published var transactionTypeFilter: InvestmentTransactionType? = nil
    
    // MARK: - Private Data (raw loaded from DB)
    
    private var rawStocks: [DataId: StockData] = [:]
    private var rawAssets: [DataId: AssetData] = [:]
    private var rawAccounts: [DataId: AccountData] = [:]
    private var rawTransactions: [DataId: TransactionData] = [:]
    private var rawLinks: [TransactionLinkData] = []
    private var rawShareInfo: [DataId: TransactionShareData] = [:]
    
    // MARK: - Load All Investment Data
    
    func loadAll(from vm: ViewModel) {
        isLoading = true
        loadError = nil
        
        guard let db = vm.db else {
            loadError = "No database connection is available."
            isLoading = false
            return
        }
        
        // Read every source before replacing the current snapshot. A failed query
        // must not look like a valid empty investment portfolio.
        let stockRepo = StockRepository(db: db)
        let assetRepo = AssetRepository(db: db)
        let accountRepo = AccountRepository(db: db)
        let transRepo = TransactionRepository(db: db)
        let stockResult: [StockData]? = stockRepo.select(from: StockRepository.table)
        let assetResult: [AssetData]? = assetRepo.select(from: AssetRepository.table)
        let accountResult: [AccountData]? = accountRepo.select(from: AccountRepository.table)
        let transactionResult: [TransactionData]? = transRepo.select(
            from: TransactionRepository.table.filter(
                TransactionRepository.col_deletedTime == nil || TransactionRepository.col_deletedTime == ""
            )
        )
        let linkResult: [TransactionLinkData]? = TransactionLinkRepository(db: db).load()
        let shareResult: [TransactionShareData]? = TransactionShareRepository(db: db).load()
        let historyResult: [StockHistoryData]? = StockHistoryRepository(db: db).select(from: StockHistoryRepository.table)
        guard
            let stocks = stockResult,
            let assets = assetResult,
            let accounts = accountResult,
            let transactions = transactionResult,
            let links = linkResult,
            let shares = shareResult,
            let history = historyResult
        else {
            loadError = "Investment data could not be read. Pull to refresh and try again."
            isLoading = false
            return
        }

        rawStocks = Dictionary(uniqueKeysWithValues: stocks.map { ($0.id, $0) })
        rawAssets = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        rawAccounts = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        rawTransactions = Dictionary(uniqueKeysWithValues: transactions.map { ($0.id, $0) })
        rawLinks = links
        rawShareInfo = Dictionary(uniqueKeysWithValues: shares.map { ($0.transId, $0) })
        rawStockHistoryArray = history

        computePositions()
        hasLoadedData = true
        isLoading = false
    }
    
    private var rawStockHistoryArray: [StockHistoryData] = []
    
    // MARK: - Compute Positions
    
    private func computePositions() {
        // Build link indexes
        let stockLinkIndex = InvestmentCalculator.buildStockLinkIndex(
            transactions: rawTransactions,
            links: rawLinks
        )
        let assetLinkIndex = InvestmentCalculator.buildAssetLinkIndex(
            transactions: rawTransactions,
            links: rawLinks
        )
        
        // Compute stock positions
        stockPositions = rawStocks.values.map { stock in
            let stockLinks = stockLinkIndex[stock.id] ?? []
            return InvestmentCalculator.computeStockPosition(
                stock: stock,
                links: stockLinks,
                transactions: rawTransactions,
                shareInfo: rawShareInfo,
                accountById: rawAccounts,
                stockHistory: rawStockHistoryArray
            )
        }.sorted { $0.stock.name < $1.stock.name }
        
        // Compute asset positions
        assetPositions = rawAssets.values.map { asset in
            InvestmentCalculator.computeAssetPosition(
                asset: asset,
                accounts: rawAccounts,
                transactions: rawTransactions,
                linkIndex: assetLinkIndex
            )
        }.sorted { $0.asset.name < $1.asset.name }
        
        // Compute portfolio summary (include both stocks and assets)
        portfolioSummary = InvestmentCalculator.computePortfolioSummary(
            stockPositions: stockPositions,
            assetPositions: assetPositions
        )
        
        // Compute investment account summaries
        investmentAccounts = InvestmentCalculator.computeInvestmentAccountSummaries(
            accounts: rawAccounts,
            stockPositions: stockPositions,
            assetPositions: assetPositions,
            transactionLinks: rawLinks,
            transactions: rawTransactions
        )
        
        // Build investment transaction list
        investmentTransactions = InvestmentCalculator.buildInvestmentTransactionList(
            transactions: rawTransactions,
            links: rawLinks,
            transactionsById: rawTransactions,
            stocksById: rawStocks,
            assetsById: rawAssets,
            shareInfo: rawShareInfo
        )
    }
    
    // MARK: - Account Type Separation
    
    var brokerageAccounts: [InvestmentAccountSummary] {
        investmentAccounts.filter { $0.account.type == .investment || $0.account.type == .shares }
    }
    
    var assetAccounts: [InvestmentAccountSummary] {
        investmentAccounts.filter { $0.account.type == .asset }
    }
    
    // MARK: - Filtered Results
    
    var filteredPositions: [StockPosition] {
        var result = stockPositions
        
        if let accountId = accountFilterId {
            result = result.filter { $0.accountId == accountId }
        }
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { pos in
                pos.stock.name.lowercased().contains(query) ||
                pos.stock.symbol.lowercased().contains(query) ||
                pos.accountName.lowercased().contains(query)
            }
        }
        
        return result
    }
    
    var filteredAssets: [AssetPosition] {
        var result = assetPositions
        
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { pos in
                pos.asset.name.lowercased().contains(query) ||
                pos.asset.type.rawValue.lowercased().contains(query) ||
                (pos.accountName?.lowercased().contains(query) ?? false)
            }
        }
        
        return result
    }
    
    var filteredTransactions: [InvestmentTransactionEntry] {
        var result = investmentTransactions
        
        if let type = transactionTypeFilter {
            result = result.filter { $0.transType == type }
        }
        if !searchText.isEmpty {
            let query = searchText.lowercased()
            result = result.filter { entry in
                entry.displayName.lowercased().contains(query) ||
                (entry.stockName?.lowercased().contains(query) ?? false) ||
                (entry.assetName?.lowercased().contains(query) ?? false)
            }
        }
        
        return result
    }
    
    // MARK: - Detail Views
    
    func positionForStock(_ stockId: DataId) -> StockPosition? {
        stockPositions.first { $0.id == stockId }
    }
    
    func positionForAsset(_ assetId: DataId) -> AssetPosition? {
        assetPositions.first { $0.id == assetId }
    }
    
    func transactionsForStock(_ stockId: DataId) -> [TradeRecord] {
        positionForStock(stockId)?.trades ?? []
    }
    
    func transactionsForAsset(_ assetId: DataId) -> [AssetActivity] {
        positionForAsset(assetId)?.activities ?? []
    }
    
    func accountByName(_ name: String) -> AccountData? {
        rawAccounts.values.first { $0.name == name }
    }
}
