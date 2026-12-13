//
//  InvestmentOperations.swift
//  MMEX
//
//  Handles creation and management of investment transactions
//  (buy/sell trades, asset activities).
//

import Foundation
import SQLite

// MARK: - Trade Input

struct StockTradeInput {
    var stockId: DataId
    var accountId: DataId       // Investment account (where stock is held)
    var cashAccountId: DataId   // Cash account (checking) where money flows
    var quantity: Double        // Positive for buy, negative for sell
    var pricePerShare: Double
    var commission: Double
    var date: DateString
    var notes: String = ""
    var categoryId: DataId = .void
}

// MARK: - Trade Execution

struct InvestmentOperations {
    
    /// Execute a stock buy/sell transaction with proper linking.
    ///
    /// In MMEX database model:
    /// 1. A transaction in CHECKINGACCOUNT_V1 records the cash movement
    /// 2. SHAREINFO_V1 records the share details linked by TRANSID
    /// 3. TRANSLINK_V1 links the transaction to the stock/asset record
    ///
    /// For a BUY:
    ///   - Transaction: Withdrawal from cashAccountId (money leaves checking)
    ///   - ShareInfo: positive number (shares acquired), price, commission
    ///   - TransLink: links TRANSID to STOCK_V1 record
    ///   - The STOCK_V1 record's HELDAT field stores the investment account ID
    ///
    /// For a SELL:
    ///   - Transaction: Deposit to cashAccountId (money enters checking)
    ///   - ShareInfo: negative number (shares sold), price, commission
    ///   - TransLink: links TRANSID to STOCK_V1 record
    ///
    /// Returns the created transaction ID, or nil on failure.
    static func executeTrade(
        input: StockTradeInput,
        db: Connection
    ) -> DataId? {
        let transRepo = TransactionRepository(db: db)
        let shareRepo = TransactionShareRepository(db: db)
        let linkRepo = TransactionLinkRepository(db: db)
        let stockRepo = StockRepository(db: db)
        
        // Create the checking account transaction
        var transaction = TransactionData()
        let isBuy = input.quantity > 0
        let totalCashAmount = abs(input.quantity) * input.pricePerShare + input.commission
        
        if isBuy {
            // Buy: money leaves the checking account
            transaction.accountId = input.cashAccountId
            transaction.transCode = .withdrawal
            transaction.transAmount = totalCashAmount
        } else {
            // Sell: money enters the checking account
            transaction.accountId = input.cashAccountId
            transaction.transCode = .deposit
            transaction.transAmount = abs(input.quantity) * input.pricePerShare - input.commission
        }
        
        transaction.payeeId = DataId(0) // Payee will be set from stock name if needed
        transaction.categId = input.categoryId
        transaction.transDate = DateTimeString(input.date.string + " 00:00:00")
        transaction.notes = input.notes.isEmpty ? tradeNotes(input) : input.notes
        
        guard transRepo.insert(&transaction) else { return nil }
        let transId = transaction.id
        
        // Create share info linked to this transaction
        var shareData = TransactionShareData()
        shareData.transId = transId
        shareData.number = input.quantity
        shareData.price = input.pricePerShare
        shareData.commission = input.commission
        
        // Insert share info using raw SQL (since itemSetters need a valid id for update,
        // but we need insert)
        let shareOk = shareRepo.insert(&shareData)
        guard shareOk else { return nil }
        
        // Create transaction link to stock
        var linkData = TransactionLinkData()
        linkData.transId = transId
        linkData.refType = .stock
        linkData.refId = input.stockId
        
        guard linkRepo.insert(&linkData) else { return nil }
        
        // Update stock holdings
        let stockDict: [DataId: StockData]? = stockRepo.selectById(from: StockRepository.table.filter(
            StockRepository.col_id == Int64(input.stockId)
        ))
        if var stock = stockDict?.values.first {
            stock.numShares += input.quantity
            stock.purchaseValue += input.quantity * input.pricePerShare + input.commission
            if stock.purchaseValue < 0 { stock.purchaseValue = 0 }
            _ = stockRepo.update(stock)
        }
        
        return transId
    }
    
    /// Add value to an existing asset (acquisition)
    /// Creates a Withdrawal transaction linked to the asset
    static func acquireAsset(
        assetId: DataId,
        accountId: DataId,
        amount: Double,
        date: DateString,
        notes: String,
        categoryId: DataId = .void,
        db: Connection
    ) -> DataId? {
        let transRepo = TransactionRepository(db: db)
        let linkRepo = TransactionLinkRepository(db: db)
        let assetRepo = AssetRepository(db: db)
        
        var transaction = TransactionData()
        transaction.accountId = accountId
        transaction.transCode = .withdrawal
        transaction.transAmount = amount
        transaction.transDate = DateTimeString(date.string + " 00:00:00")
        transaction.notes = notes.isEmpty ? "Asset acquisition" : notes
        transaction.categId = categoryId
        
        guard transRepo.insert(&transaction) else { return nil }
        let transId = transaction.id
        
        var linkData = TransactionLinkData()
        linkData.transId = transId
        linkData.refType = .asset
        linkData.refId = assetId
        
        guard linkRepo.insert(&linkData) else { return nil }
        
        // Update asset value
        let assetDict: [DataId: AssetData]? = assetRepo.selectById(from: AssetRepository.table.filter(
            AssetRepository.col_id == Int64(assetId)
        ))
        if var asset = assetDict?.values.first {
            asset.value += amount
            _ = assetRepo.update(asset)
        }
        
        return transId
    }
    
    /// Remove value from an existing asset (disposal)
    /// Creates a Deposit transaction linked to the asset
    static func disposeAsset(
        assetId: DataId,
        accountId: DataId,
        amount: Double,
        date: DateString,
        notes: String,
        categoryId: DataId = .void,
        db: Connection
    ) -> DataId? {
        let transRepo = TransactionRepository(db: db)
        let linkRepo = TransactionLinkRepository(db: db)
        let assetRepo = AssetRepository(db: db)
        
        var transaction = TransactionData()
        transaction.accountId = accountId
        transaction.transCode = .deposit
        transaction.transAmount = amount
        transaction.transDate = DateTimeString(date.string + " 00:00:00")
        transaction.notes = notes.isEmpty ? "Asset disposal" : notes
        transaction.categId = categoryId
        
        guard transRepo.insert(&transaction) else { return nil }
        let transId = transaction.id
        
        var linkData = TransactionLinkData()
        linkData.transId = transId
        linkData.refType = .asset
        linkData.refId = assetId
        
        guard linkRepo.insert(&linkData) else { return nil }
        
        // Update asset value
        let assetDict2: [DataId: AssetData]? = assetRepo.selectById(from: AssetRepository.table.filter(
            AssetRepository.col_id == Int64(assetId)
        ))
        if var asset = assetDict2?.values.first {
            asset.value = max(0, asset.value - amount)
            _ = assetRepo.update(asset)
        }
        
        return transId
    }
    
    /// Delete a linked investment transaction and clean up links
    static func deleteInvestmentTransaction(
        transId: DataId,
        db: Connection,
        stockRepo: StockRepository? = nil,
        assetRepo: AssetRepository? = nil
    ) -> Bool {
        let transRepo = TransactionRepository(db: db)
        let linkRepo = TransactionLinkRepository(db: db)
        let shareRepo = TransactionShareRepository(db: db)
        
        // Find and clean up links
        let links = linkRepo.load(forTransactionId: transId) ?? []
        
        // Reverse stock/asset value updates
        for link in links {
            switch link.refType {
            case .stock:
                if let share = shareRepo.load(forTransactionId: transId)?.first,
                   let sRepo = stockRepo {
                    let stockDel: [DataId: StockData]? = sRepo.selectById(from: StockRepository.table.filter(
                        StockRepository.col_id == Int64(link.refId)
                    ))
                    if var stock = stockDel?.values.first {
                        stock.numShares -= share.number
                        stock.purchaseValue -= share.number * share.price + share.commission
                        if stock.purchaseValue < 0 { stock.purchaseValue = 0 }
                        _ = sRepo.update(stock)
                    }
                }
            case .asset:
                let transDel: [DataId: TransactionData]? = transRepo.selectById(from: TransactionRepository.table.filter(
                    TransactionRepository.col_id == Int64(transId)
                ))
                if let trans = transDel?.values.first,
                   let aRepo = assetRepo {
                    let assetDel: [DataId: AssetData]? = aRepo.selectById(from: AssetRepository.table.filter(
                        AssetRepository.col_id == Int64(link.refId)
                    ))
                    if var asset = assetDel?.values.first {
                        if trans.transCode == .withdrawal {
                            asset.value = max(0, asset.value - trans.transAmount)
                        } else if trans.transCode == .deposit {
                            asset.value += trans.transAmount
                        }
                        _ = aRepo.update(asset)
                    }
                }
            default:
                break
            }
        }
        
        // Delete share info
        for link in links {
            _ = try? db.run("DELETE FROM \(TransactionShareRepository.repositoryName) WHERE \(TransactionShareRepository.col_transId) = ?", [Int64(transId)])
            break // Only once since share info is per transaction
        }
        
        // Delete links
        _ = try? db.run("DELETE FROM \(TransactionLinkRepository.repositoryName) WHERE \(TransactionLinkRepository.col_transId) = ?", [Int64(transId)])
        
        // Delete transaction (soft delete)
        return transRepo.delete(transId)
    }
    
    // MARK: - Helpers
    
    private static func tradeNotes(_ input: StockTradeInput) -> String {
        let action = input.quantity > 0 ? "Buy" : "Sell"
        let qty = abs(input.quantity)
        let price = input.pricePerShare
        return "\(action) \(qty) shares @ \(String(format: "%.2f", price))"
    }
}

// MARK: - Repository delete helper

extension TransactionRepository {
    func delete(_ transId: DataId) -> Bool {
        do {
            let now = DateTimeString(Date()).string
            try db.run(
                Self.table.filter(Self.col_id == Int64(transId)).update(
                    Self.col_deletedTime <- now
                )
            )
            return true
        } catch {
            return false
        }
    }
}