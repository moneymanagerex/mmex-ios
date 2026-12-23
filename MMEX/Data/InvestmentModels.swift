//
//  InvestmentModels.swift
//  MMEX
//
//  Investment portfolio data models and types.
//

import Foundation

// MARK: - DateTimeString helper for checking deleted state

extension DateTimeString {
    var isVoid: Bool {
        string.isEmpty
    }
}

// MARK: - Trade Action

enum TradeAction: String {
    case buy    = "Buy"
    case sell   = "Sell"
    case adjust = "Adjust"
    
    var icon: String {
        switch self {
        case .buy:    "arrow.down.circle.fill"
        case .sell:   "arrow.up.circle.fill"
        case .adjust: "minus.plus.circle.fill"
        }
    }
    
    var color: String {
        switch self {
        case .buy:    "red"
        case .sell:   "green"
        case .adjust: "orange"
        }
    }
}

// MARK: - Trade Record (a linked transaction + share info)

struct TradeRecord: Identifiable {
    var id: DataId { transaction.id }
    let transaction: TransactionData
    let shareInfo: TransactionShareData
    
    var quantity: Double { shareInfo.number }
    var price: Double { shareInfo.price }
    var commission: Double { shareInfo.commission }
    var date: DateString { DateString(String(transaction.transDate.string.prefix(10))) }
    var action: TradeAction {
        if quantity > 0 { .buy }
        else if quantity < 0 { .sell }
        else { .adjust }
    }
    
    var totalAmount: Double {
        // For buys: qty * price + commission (cash outflow)
        // For sells: |qty| * price - commission (cash inflow)
        let absQty = abs(quantity)
        let grossAmount = absQty * price
        if quantity > 0 {
            return grossAmount + commission
        } else {
            return grossAmount - commission
        }
    }
    
    var isValid: Bool {
        transaction.deletedTime.string.isEmpty && transaction.status != .void
    }
}

// MARK: - Stock Position (computed)

struct StockPosition: Identifiable {
    var id: DataId { stock.id }
    let stock: StockData
    let accountId: DataId
    let accountName: String
    let currencyId: DataId
    
    // Computed holdings
    let quantity: Double
    let costBasis: Double
    let averageCost: Double
    let currentPrice: Double
    let priceAvailable: Bool
    let marketValue: Double?
    let unrealizedGain: Double?
    
    // Linked trades
    let trades: [TradeRecord]
    let linked: Bool
    
    // Price history
    let latestPriceDate: DateString?
    let priceHistoryCount: Int
    
    var hasLinkedTrades: Bool { linked && !trades.isEmpty }
    var usesLegacyPosition: Bool { !linked }
    
    var totalAcquisitionCost: Double { costBasis }
    
    var gainPercentage: Double? {
        guard let gain = unrealizedGain, costBasis > 0, priceAvailable else { return nil }
        return (gain / costBasis) * 100.0
    }
    
    var isProfit: Bool {
        guard let gain = unrealizedGain else { return false }
        return gain >= 0
    }
    
    var displayMarketValue: Double {
        marketValue ?? 0.0
    }
}

// MARK: - Asset Position (computed)

enum AssetActivityType: String {
    case acquisition  = "Acquisition"
    case disposal     = "Disposal"
    case revaluation  = "Revaluation"
    case other        = "Other"

    /// Short display label matching PocketMMEX web app
    var label: String {
        switch self {
        case .acquisition:  "Acquire"
        case .disposal:     "Dispose"
        case .revaluation:  "Reval"
        case .other:        "Transfer"
        }
    }
}

struct AssetActivity: Identifiable {
    var id: DataId { transaction.id }
    let transaction: TransactionData
    let activityType: AssetActivityType
    let amount: Double
    let date: DateString
    
    static func classify(_ transaction: TransactionData) -> AssetActivityType {
        // Self-transfer (ACCOUNTID == TOACCOUNTID) is revaluation
        if transaction.transCode == .transfer &&
           transaction.accountId == transaction.toAccountId {
            return .revaluation
        }
        switch transaction.transCode {
        case .withdrawal: return .acquisition
        case .deposit:    return .disposal
        case .transfer:   return .other
        }
    }
}

struct AssetPosition: Identifiable {
    var id: DataId { asset.id }
    let asset: AssetData
    let accountName: String?
    let currencyId: DataId
    
    let storedValue: Double
    let currentValue: Double?
    let valueChange: AssetChange
    let changeMode: AssetChangeMode
    let changeRate: Double
    
    let activities: [AssetActivity]
    let netCostBasis: Double
    
    /// True when no asset-type account matches this asset by name
    var isOrphan: Bool { accountName == nil }
    
    var hasLinkedActivity: Bool { !activities.isEmpty }
    
    var gain: Double? {
        guard let cv = currentValue else { return nil }
        return cv - storedValue
    }
}

// MARK: - Portfolio Summary

struct PortfolioSummary {
    let totalPositions: Int
    let openPositions: Int
    let totalMarketValue: Double
    let totalCostBasis: Double
    let totalUnrealizedGain: Double
    let positionsWithPrices: Int
    let positionsWithoutPrices: Int
    
    var gainPercentage: Double {
        guard totalCostBasis > 0 else { return 0 }
        return (totalUnrealizedGain / totalCostBasis) * 100.0
    }
    
    static let empty = PortfolioSummary(
        totalPositions: 0,
        openPositions: 0,
        totalMarketValue: 0,
        totalCostBasis: 0,
        totalUnrealizedGain: 0,
        positionsWithPrices: 0,
        positionsWithoutPrices: 0
    )
}

// Enriched summary for the overview card
struct InvestmentOverviewData {
    var summary: PortfolioSummary = .empty
    var investmentAccountCount: Int = 0
    var totalTransactionCount: Int = 0
}

// MARK: - Investment Account Summary

struct InvestmentCurrencyTotals: Identifiable {
    var id: DataId { currencyId }
    let currencyId: DataId
    let marketValue: Double
    let costBasis: Double
    let gain: Double
}

struct InvestmentAccountSummary: Identifiable {
    var id: DataId { account.id }
    let account: AccountData
    let stockCount: Int
    let assetCount: Int
    let totalMarketValue: Double
    let totalCostBasis: Double
    let transactionCount: Int
    let unrealizedGain: Double
    var currencyTotals: [InvestmentCurrencyTotals] = []
    
    var holdingCount: Int { stockCount + assetCount }
    var holdingLabel: String {
        if account.type == .asset {
            return assetCount == 1 ? "asset" : "assets"
        } else {
            return stockCount == 1 ? "stock" : "securities"
        }
    }
}

// MARK: - Investment Transaction (enriched)

enum InvestmentTransactionType: String {
    case stockBuy     = "Stock Buy"
    case stockSell    = "Stock Sell"
    case assetBuy     = "Asset Acquisition"
    case assetSell    = "Asset Disposal"
    case revaluation  = "Revaluation"
    case linked       = "Linked Transaction"
}

struct InvestmentTransactionEntry: Identifiable {
    var id: DataId { transaction.id }
    let transaction: TransactionData
    let transType: InvestmentTransactionType
    let stockId: DataId?
    let stockName: String?
    let assetId: DataId?
    let assetName: String?
    let shareInfo: TransactionShareData?
    
    var displayName: String {
        if let stockName { return stockName }
        if let assetName { return assetName }
        return transaction.notes.isEmpty ? "Transaction #\(id.value)" : transaction.notes
    }
    
    var date: DateString { DateString(String(transaction.transDate.string.prefix(10))) }
}
