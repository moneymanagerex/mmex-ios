//
//  InvestmentCalculator.swift
//  MMEX
//
//  Centralized investment calculation engine.
//  Ports business logic from PocketBaseWebApp/src/investments.mjs and assets.mjs.
//

import Foundation

struct InvestmentCalculator {
    
    // MARK: - Stock Position Calculation
    
    /// Computes a stock position from raw data, following MMEX moving-average cost method.
    /// - Parameters:
    ///   - stock: The stock record from STOCK_V1
    ///   - links: All transaction links pointing to this stock (LINKTYPE == "Stock", LINKRECORDID == stock.id)
    ///   - transactions: All transactions indexed by TRANSID
    ///   - shareInfo: All share records indexed by CHECKINGACCOUNTID (== TRANSID)
    ///   - accountById: All accounts indexed by ACCOUNTID
    ///   - stockHistory: Price history for this symbol
    /// - Returns: Computed StockPosition
    static func computeStockPosition(
        stock: StockData,
        links: [TransactionLinkData],
        transactions: [DataId: TransactionData],
        shareInfo: [DataId: TransactionShareData],
        accountById: [DataId: AccountData],
        stockHistory: [StockHistoryData]
    ) -> StockPosition {
        let accountId = stock.accountId
        let account = accountById[accountId]
        let accountName = account?.name ?? ""
        let currencyId = account?.currencyId ?? DataId(1)
        
        // Find linked trades sorted by date
        let stockLinks = links.filter { link in
            link.refType == .stock && link.refId == stock.id
        }
        
        let trades: [TradeRecord] = stockLinks.compactMap { link in
            guard let trx = transactions[link.transId] else { return nil }
            let share = shareInfo[link.transId]
            guard let share = share else { return nil }
            return TradeRecord(transaction: trx, shareInfo: share)
        }.sorted { a, b in
            let dateA = a.transaction.transDate.string
            let dateB = b.transaction.transDate.string
            if dateA == dateB {
                return a.transaction.id.value < b.transaction.id.value
            }
            return dateA < dateB
        }
        
        let validTrades = trades.filter { $0.isValid }
        
        // Compute quantity and cost basis using moving average method
        var quantity: Double
        var basis: Double
        
        if !stockLinks.isEmpty && !validTrades.isEmpty {
            // Use linked trades to compute holdings
            quantity = 0
            basis = 0
            
            for trade in validTrades {
                let sharesMoved = trade.quantity
                let price = trade.price
                let fee = trade.commission
                let average = quantity > 0 ? basis / quantity : 0
                
                if sharesMoved > 0 {
                    // Buy: add to cost basis
                    basis += sharesMoved * price + fee
                } else {
                    // Sell: reduce cost basis at average
                    basis += sharesMoved * average
                }
                
                quantity = max(0, quantity + sharesMoved)
                if basis < 0 { basis = 0 }
            }
        } else {
            // Legacy position (no linked trades or no valid share info): use stored values
            quantity = stock.numShares
            if stock.purchaseValue > 0 {
                basis = stock.purchaseValue
            } else {
                basis = quantity * stock.purchasePrice
            }
        }
        
        // Determine current price
        let storedPrice = stock.currentPrice
        let priceFromHistory = stockHistory
            .filter { $0.symbol == stock.symbol }
            .sorted { $0.date.string > $1.date.string }
            .first(where: { $0.date.string <= todayString() })?
            .price
        
        let price: Double
        
        // A zero CURRENTPRICE is MMEX's usual unset value. Use an explicit
        // positive quote first, then the latest valid history quote.
        if storedPrice > 0 && storedPrice.isFinite {
            price = storedPrice
        } else if let histPrice = priceFromHistory, histPrice > 0, histPrice.isFinite {
            price = histPrice
        } else {
            price = -1
        }
        let priceAvailable = price.isFinite && price > 0
        
        let marketValue = priceAvailable ? quantity * price : nil
        let averageCost = quantity > 0 ? basis / quantity : 0
        let unrealizedGain = (marketValue != nil) ? marketValue! - basis : nil
        
        // Price history
        let symbolHistory = stockHistory.filter { $0.symbol == stock.symbol }
        let latestHistory = symbolHistory
            .filter { $0.date.string <= todayString() }
            .sorted { $0.date.string > $1.date.string }
            .first
        
        return StockPosition(
            stock: stock,
            accountId: accountId,
            accountName: accountName,
            currencyId: currencyId,
            quantity: quantity,
            costBasis: basis,
            averageCost: averageCost,
            currentPrice: price,
            priceAvailable: priceAvailable,
            marketValue: marketValue,
            unrealizedGain: unrealizedGain,
            trades: trades,
            linked: !stockLinks.isEmpty,
            latestPriceDate: latestHistory?.date,
            priceHistoryCount: symbolHistory.count
        )
    }
    
    // MARK: - Asset Position Calculation
    
    /// Computes asset current value following MMEX AssetModel::get_data_value_date() logic.
    static func computeAssetCurrentValue(
        asset: AssetData,
        linkIndex: [DataId: [TransactionData]]
    ) -> Double? {
        let startStr = asset.startDate.string
        guard startStr.count >= 10 else { return nil }
        
        let storedValue = asset.value
        guard storedValue.isFinite else { return nil }
        
        let sign: Double
        switch asset.change {
        case .appreciates: sign = 1
        case .depreciates: sign = -1
        case .none:        sign = 0
        }
        
        let rate = asset.changeRate
        let dailyRate = rate / 36500.0  // rate is percentage per year
        let isLinear = asset.changeMode == .linear
        
        func applyChange(value: Double, fromDate: String, toDate: String) -> Double {
            if sign == 0 || !value.isFinite || value == 0 { return value }
            let days = daysBetween(from: fromDate, to: toDate)
            if days <= 0 { return value }
            if isLinear {
                return value + sign * rate * (Double(days) / 365.0)
            } else {
                return value * exp(sign * dailyRate * Double(days))
            }
        }
        
        let today = todayString()
        let trxRows = linkIndex[asset.id] ?? []
        
        if trxRows.isEmpty {
            return applyChange(value: storedValue, fromDate: startStr, toDate: today)
        }
        
        // Full simulation following MMEX AssetModel::get_data_value_date():
        // When transactions exist, balance starts at 0 (storedValue is NOT used as base
        // because MMEX update_asset_value() keeps VALUE synced with linked transactions).
        // Value change only applies from the first transaction date forward.
        var costBasis = 0.0
        var marketValue = 0.0
        var lastDate: String? = nil
        
        for trx in trxRows {
            let trxDate = String(trx.transDate.string.prefix(10)) // date part only
            guard trxDate.count >= 10 else { continue }
            
            if let last = lastDate {
                if trxDate > last {
                    marketValue = applyChange(value: marketValue, fromDate: last, toDate: trxDate)
                    lastDate = trxDate
                }
            } else {
                lastDate = trxDate
            }
            
            let isSelfTransfer = trx.transCode == .transfer && trx.accountId == trx.toAccountId
            if isSelfTransfer {
                // Revaluation: use TOTRANSAMOUNT as new value
                if trx.toTransAmount.isFinite {
                    marketValue = trx.toTransAmount
                }
            } else if trx.transCode == .withdrawal {
                // Withdrawal from checking → money flows into asset
                costBasis += trx.transAmount
                marketValue += trx.transAmount
            } else if trx.transCode == .deposit {
                // Deposit to checking → money flows out of asset
                costBasis -= trx.transAmount
                marketValue -= trx.transAmount
            }
        }
        
        if let last = lastDate {
            marketValue = applyChange(value: marketValue, fromDate: last, toDate: today)
        }
        return max(0, marketValue)
    }
    
    /// Computes a full asset position with activities
    static func computeAssetPosition(
        asset: AssetData,
        accounts: [DataId: AccountData],
        transactions: [DataId: TransactionData],
        linkIndex: [DataId: [TransactionData]]
    ) -> AssetPosition {
        // Find associated asset account
        let assetAccount = accounts.values.first { account in
            account.type == .asset &&
            account.name.localizedCaseInsensitiveCompare(asset.name) == .orderedSame
        }
        
        let currencyId = asset.currencyId.isVoid
            ? (assetAccount?.currencyId ?? DataId(1))
            : asset.currencyId
        
        let currentValue = computeAssetCurrentValue(asset: asset, linkIndex: linkIndex)
        
        // Build activity list from linked transactions
        let trxList = linkIndex[asset.id] ?? []
        let activities = trxList
            .filter { $0.deletedTime.string.isEmpty && $0.status != .void }
            .map { trx in
                AssetActivity(
                    transaction: trx,
                    activityType: AssetActivity.classify(trx),
                    amount: trx.transAmount,
                    date: DateString(trx.transDate.string)
                )
            }
            .sorted { $0.transaction.transDate.string > $1.transaction.transDate.string }
        
        let netCostBasis = activities
            .filter { $0.activityType == .acquisition }
            .reduce(0.0) { $0 + $1.amount }
            - activities
                .filter { $0.activityType == .disposal }
                .reduce(0.0) { $0 + $1.amount }
        
        return AssetPosition(
            asset: asset,
            accountName: assetAccount?.name,
            currencyId: currencyId,
            storedValue: asset.value,
            currentValue: currentValue,
            valueChange: asset.change,
            changeMode: asset.changeMode,
            changeRate: asset.changeRate,
            activities: activities,
            netCostBasis: max(0, netCostBasis)
        )
    }
    
    // MARK: - Portfolio Summary Computation
    
    static func computePortfolioSummary(
        stockPositions: [StockPosition],
        assetPositions: [AssetPosition]
    ) -> PortfolioSummary {
        let openPositions = stockPositions.filter { $0.quantity > 0 }.count + assetPositions.count
        let pricedStocks = stockPositions.filter(\.priceAvailable)
        let valuedAssets = assetPositions.filter { $0.currentValue != nil }
        let stockMarketValue = pricedStocks.reduce(0.0) { $0 + ($1.marketValue ?? 0) }
        let assetMarketValue = valuedAssets.reduce(0.0) { $0 + ($1.currentValue ?? 0) }
        let totalMarketValue = stockMarketValue + assetMarketValue
        
        let stockCostBasis = pricedStocks.reduce(0.0) { $0 + $1.costBasis }
        let assetCostBasis = valuedAssets.reduce(0.0) { $0 + $1.netCostBasis }
        let totalCostBasis = stockCostBasis + assetCostBasis
        
        let stockGain = pricedStocks.reduce(0.0) { $0 + ($1.unrealizedGain ?? 0) }
        let assetGain = valuedAssets.reduce(0.0) { $0 + ($1.gain ?? 0) }
        let totalUnrealizedGain = stockGain + assetGain
        
        let withPrices = pricedStocks.count + valuedAssets.count
        let totalPositions = stockPositions.count + assetPositions.count
        
        return PortfolioSummary(
            totalPositions: totalPositions,
            openPositions: openPositions,
            totalMarketValue: totalMarketValue,
            totalCostBasis: totalCostBasis,
            totalUnrealizedGain: totalUnrealizedGain,
            positionsWithPrices: withPrices,
            positionsWithoutPrices: totalPositions - withPrices
        )
    }
    
    // MARK: - Investment Account Summary
    
    static func computeInvestmentAccountSummaries(
        accounts: [DataId: AccountData],
        stockPositions: [StockPosition],
        assetPositions: [AssetPosition],
        transactionLinks: [TransactionLinkData],
        transactions: [DataId: TransactionData]
    ) -> [InvestmentAccountSummary] {
        let investmentAccounts = accounts.values.filter {
            $0.type == .investment || $0.type == .shares || $0.type == .asset
        }
        
        return investmentAccounts.map { account in
            let accountStockPositions = stockPositions.filter { $0.accountId == account.id }
            let accountAssetPositions = assetPositions.filter { $0.accountName == account.name }
            let accountLinks = transactionLinks.filter { link in
                transactions[link.transId]?.accountId == account.id
            }
            
            let pricedStocks = accountStockPositions.filter(\.priceAvailable)
            let valuedAssets = accountAssetPositions.filter { $0.currentValue != nil }
            let stockValue = pricedStocks.reduce(0.0) { $0 + ($1.marketValue ?? 0) }
            let stockBasis = pricedStocks.reduce(0.0) { $0 + $1.costBasis }
            let stockGain = pricedStocks.reduce(0.0) { $0 + ($1.unrealizedGain ?? 0) }
            
            let assetValue = valuedAssets.reduce(0.0) { $0 + ($1.currentValue ?? 0) }
            let assetBasis = valuedAssets.reduce(0.0) { $0 + $1.netCostBasis }
            let assetGain = valuedAssets.reduce(0.0) { $0 + ($1.gain ?? 0) }

            var currencyTotals: [DataId: (value: Double, cost: Double, gain: Double)] = [:]
            for position in pricedStocks {
                var totals = currencyTotals[position.currencyId, default: (0, 0, 0)]
                totals.value += position.marketValue ?? 0
                totals.cost += position.costBasis
                totals.gain += position.unrealizedGain ?? 0
                currencyTotals[position.currencyId] = totals
            }
            for position in valuedAssets {
                var totals = currencyTotals[position.currencyId, default: (0, 0, 0)]
                totals.value += position.currentValue ?? 0
                totals.cost += position.netCostBasis
                totals.gain += position.gain ?? 0
                currencyTotals[position.currencyId] = totals
            }
            
            return InvestmentAccountSummary(
                account: account,
                stockCount: accountStockPositions.count,
                assetCount: accountAssetPositions.count,
                totalMarketValue: stockValue + assetValue,
                totalCostBasis: stockBasis + assetBasis,
                transactionCount: accountLinks.count,
                unrealizedGain: stockGain + assetGain,
                currencyTotals: currencyTotals.map { id, totals in
                    InvestmentCurrencyTotals(currencyId: id, marketValue: totals.value, costBasis: totals.cost, gain: totals.gain)
                }.sorted { $0.currencyId.value < $1.currencyId.value }
            )
        }
        .sorted { $0.account.name < $1.account.name }
    }
    
    // MARK: - Investment Transaction List
    
    static func buildInvestmentTransactionList(
        transactions: [DataId: TransactionData],
        links: [TransactionLinkData],
        transactionsById: [DataId: TransactionData],
        stocksById: [DataId: StockData],
        assetsById: [DataId: AssetData],
        shareInfo: [DataId: TransactionShareData]
    ) -> [InvestmentTransactionEntry] {
        let entries = links.compactMap { link -> InvestmentTransactionEntry? in
            guard let trx = transactionsById[link.transId] else { return nil }
            guard trx.deletedTime.string.isEmpty && trx.status != .void else { return nil }
            
            var stockId: DataId? = nil
            var stockName: String? = nil
            var assetId: DataId? = nil
            var assetName: String? = nil
            var shareInfoRecord: TransactionShareData? = nil
            var transType: InvestmentTransactionType = .linked
            
            switch link.refType {
            case .stock:
                stockId = link.refId
                stockName = stocksById[link.refId]?.name
                shareInfoRecord = shareInfo[link.transId]
                if let share = shareInfoRecord {
                    transType = share.number > 0 ? .stockBuy : .stockSell
                }
            case .asset:
                assetId = link.refId
                assetName = assetsById[link.refId]?.name
                let activityType = AssetActivity.classify(trx)
                switch activityType {
                case .acquisition: transType = .assetBuy
                case .disposal:    transType = .assetSell
                case .revaluation: transType = .revaluation
                case .other:       transType = .linked
                }
            default:
                break
            }
            
            return InvestmentTransactionEntry(
                transaction: trx,
                transType: transType,
                stockId: stockId,
                stockName: stockName,
                assetId: assetId,
                assetName: assetName,
                shareInfo: shareInfoRecord
            )
        }
        
        return entries.sorted { $0.transaction.transDate.string > $1.transaction.transDate.string }
    }
    
    // MARK: - Build Link Index for Assets
    
    /// Build asset ID -> sorted transaction list index
    static func buildAssetLinkIndex(
        transactions: [DataId: TransactionData],
        links: [TransactionLinkData]
    ) -> [DataId: [TransactionData]] {
        var index: [DataId: [TransactionData]] = [:]
        
        let today = todayString()
        var skippedNoTrx = 0
        var skippedDeleted = 0
        var skippedFuture = 0
        var added = 0
        for link in links where link.refType == .asset {
            let key = link.refId
            if index[key] == nil { index[key] = [] }
            guard let trx = transactions[link.transId] else {
                skippedNoTrx += 1
                NSLog("[Investment] buildAssetLinkIndex: SKIP noTrx linkId=%d transId=%d refId=%d",
                      link.id.value, link.transId.value, link.refId.value)
                continue
            }
            if !trx.deletedTime.string.isEmpty || trx.status == .void {
                skippedDeleted += 1
                NSLog("[Investment] buildAssetLinkIndex: SKIP deleted linkId=%d transId=%d deletedTime='%@' status=%d",
                      link.id.value, link.transId.value, trx.deletedTime.string, trx.status.rawValue)
                continue
            }
            if trx.transDate.string.prefix(10) > today {
                skippedFuture += 1
                NSLog("[Investment] buildAssetLinkIndex: SKIP future linkId=%d transId=%d date='%@' today='%@'",
                      link.id.value, link.transId.value, String(trx.transDate.string.prefix(10)), today)
                continue
            }
            index[key]?.append(trx)
            added += 1
            NSLog("[Investment] buildAssetLinkIndex: ADD linkId=%d transId=%d refId=%d date='%@'",
                  link.id.value, link.transId.value, link.refId.value, String(trx.transDate.string.prefix(10)))
        }
        NSLog("[Investment] buildAssetLinkIndex SUMMARY: added=%d skippedNoTrx=%d skippedDeleted=%d skippedFuture=%d totalAssetLinks=%d",
              added, skippedNoTrx, skippedDeleted, skippedFuture, links.filter { $0.refType == .asset }.count)
        
        // Sort each asset's transactions by date
        for key in index.keys {
            index[key]?.sort { a, b in
                let dateA = a.transDate.string
                let dateB = b.transDate.string
                if dateA == dateB {
                    return a.id.value < b.id.value
                }
                return dateA < dateB
            }
        }
        
        return index
    }
    
    // MARK: - Build Stock Link Index
    
    static func buildStockLinkIndex(
        transactions: [DataId: TransactionData],
        links: [TransactionLinkData]
    ) -> [DataId: [TransactionLinkData]] {
        var index: [DataId: [TransactionLinkData]] = [:]
        
        for link in links where link.refType == .stock {
            let key = link.refId
            if index[key] == nil { index[key] = [] }
            if transactions[link.transId] != nil {
                index[key]?.append(link)
            }
        }
        
        return index
    }
    
    // MARK: - Helpers
    
    private static func todayString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
    
    private static func daysBetween(from: String, to: String) -> Int {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        guard let fromDate = formatter.date(from: String(from.prefix(10))),
              let toDate = formatter.date(from: String(to.prefix(10))) else {
            return 0
        }
        let components = Calendar.current.dateComponents([.day], from: fromDate, to: toDate)
        return components.day ?? 0
    }
}
