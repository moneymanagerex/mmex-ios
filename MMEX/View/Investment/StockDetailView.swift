//
//  StockDetailView.swift
//  MMEX
//
//  Detail view for a single stock position.
//  Shows holdings, valuation, trade history, and stock info.
//

import SwiftUI

struct StockDetailView: View {
    let position: StockPosition
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    private var gainValue: Double { position.unrealizedGain ?? 0 }
    
    var body: some View {
        List {
            // Position Overview Header
            Section {
                StockDetailHeader(position: position, pref: pref)
            }
            
            // Valuation
            Section(header: Text("Valuation")) {
                if position.priceAvailable {
                    LabeledContent("Current Price") {
                        Text(formattedMoney(position.currentPrice))
                    }
                    LabeledContent("Market Value") {
                        Text(formattedMoney(position.displayMarketValue))
                            .fontWeight(.medium)
                    }
                    LabeledContent("Unrealized Gain/Loss") {
                        Text((gainValue >= 0 ? "+" : "") + formattedMoney(gainValue))
                            .foregroundColor(pref.theme.changeColor(for: gainValue))
                    }
                    if let pct = position.gainPercentage {
                        LabeledContent("Return") {
                            Text(String(format: "%+.2f%%", pct))
                                .foregroundColor(pref.theme.changeColor(for: gainValue))
                        }
                    }
                } else {
                    Text("Market price not available")
                        .foregroundColor(.orange)
                }
                
                if position.latestPriceDate != nil {
                    LabeledContent("Last Price Update") {
                        Text(position.latestPriceDate!.string)
                    }
                }
                if position.priceHistoryCount > 0 {
                    LabeledContent("Price Entries") {
                        Text("\(position.priceHistoryCount)")
                    }
                }
            }
            
            // Cost Basis
            Section(header: Text("Cost Basis")) {
                LabeledContent("Quantity Held") {
                    Text(formatQty(position.quantity))
                }
                LabeledContent("Average Cost") {
                    Text(formattedMoney(position.averageCost))
                }
                LabeledContent("Total Acquisition Cost") {
                    Text(formattedMoney(position.costBasis))
                }
                LabeledContent("Source") {
                    Text(position.hasLinkedTrades ? "Trade Linked" : "Legacy Position")
                        .foregroundColor(position.hasLinkedTrades ? .accentColor : .secondary)
                }
            }
            
            // Trade History
            Section(header: Text("Trade History (\(position.trades.count))")) {
                if position.trades.isEmpty {
                    Text("No linked trades")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(position.trades.reversed()) { trade in
                        StockTradeDetailRow(trade: trade, pref: pref)
                    }
                }
            }
            
            // Stock Info
            Section(header: Text("Information")) {
                LabeledContent("Name") {
                    Text(position.stock.name)
                }
                if !position.stock.symbol.isEmpty {
                    LabeledContent("Symbol") {
                        Text(position.stock.symbol)
                    }
                }
                LabeledContent("Purchase Date") {
                    Text(position.stock.purchaseDate.string)
                }
                LabeledContent("Account") {
                    Text(position.accountName)
                }
                if !position.stock.notes.isEmpty {
                    Text(position.stock.notes)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(position.stock.name)
        .navigationBarTitleDisplayMode(.inline)
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? "$0.00"
    }
    
    private func formatQty(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.4f", v)
    }
}

// MARK: - Detail Header

struct StockDetailHeader: View {
    let position: StockPosition
    @ObservedObject var pref: Preference
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(position.stock.name)
                        .font(.title3)
                        .fontWeight(.semibold)
                    if !position.stock.symbol.isEmpty {
                        Text(position.stock.symbol)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                Text(position.accountName)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 4) {
                Text(formatQty(position.quantity))
                    .font(.title3)
                    .fontWeight(.bold)
                Text("shares")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
        
        if position.priceAvailable, let gain = position.unrealizedGain {
            Divider()
            HStack {
                Image(systemName: gain >= 0 ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .foregroundColor(pref.theme.changeColor(for: gain))
                Text("Unrealized \(gain >= 0 ? "Gain" : "Loss")")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Text((gain >= 0 ? "+" : "") + formattedMoney(gain))
                    .font(.headline)
                    .foregroundColor(pref.theme.changeColor(for: gain))
            }
        }
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? "$0.00"
    }
    
    private func formatQty(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.4f", v)
    }
}

// MARK: - Trade Detail Row

struct StockTradeDetailRow: View {
    let trade: TradeRecord
    @ObservedObject var pref: Preference
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(trade.action.rawValue)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(actionColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(actionColor.opacity(0.1))
                    .cornerRadius(4)
                Spacer()
                Text(trade.date.string)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            HStack {
                Text("\(formatQty(abs(trade.quantity))) sh @ \(formattedMoney(trade.price))")
                    .font(.subheadline)
                Spacer()
                Text(formattedMoney(trade.totalAmount))
                    .font(.subheadline)
                    .foregroundColor(actionColor)
            }
            
            if trade.commission > 0 {
                Text("Commission: \(formattedMoney(trade.commission))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            if !trade.transaction.notes.isEmpty {
                Text(trade.transaction.notes)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 3)
    }
    
    private var actionColor: Color {
        switch trade.action {
        case .buy: pref.theme.expenseColor
        case .sell: pref.theme.incomeColor
        case .adjust: .orange
        }
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? "$0.00"
    }
    
    private func formatQty(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.4f", v)
    }
}