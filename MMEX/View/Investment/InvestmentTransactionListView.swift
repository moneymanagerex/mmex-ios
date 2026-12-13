//
//  InvestmentTransactionListView.swift
//  MMEX
//
//  Unified investment transaction history with type filtering.
//

import SwiftUI

struct InvestmentTransactionListView: View {
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    var body: some View {
        List {
            // Filter Bar
            Section {
                filterBar
            }
            
            // Transaction List
            Section(header: Text("Transactions (\(invVM.filteredTransactions.count))")) {
                if invVM.filteredTransactions.isEmpty {
                    InvestmentEmptyRow(
                        message: "No investment transactions found.\nExecute trades or asset activities to build history."
                    )
                } else {
                    ForEach(invVM.filteredTransactions) { entry in
                        InvestmentTransactionEntryRow(entry: entry, pref: pref, vm: vm)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $invVM.searchText, prompt: "Search transactions")
        .navigationTitle("Investment History")
        .navigationBarTitleDisplayMode(.inline)
    }
    
    @ViewBuilder
    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterChip(
                    label: "All",
                    isSelected: invVM.transactionTypeFilter == nil
                ) {
                    invVM.transactionTypeFilter = nil
                }
                
                ForEach(allTypes, id: \.self) { type in
                    FilterChip(
                        label: type.shortLabel,
                        isSelected: invVM.transactionTypeFilter == type
                    ) {
                        invVM.transactionTypeFilter = (invVM.transactionTypeFilter == type) ? nil : type
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }
    
    private var allTypes: [InvestmentTransactionType] {
        [.stockBuy, .stockSell, .assetBuy, .assetSell, .revaluation]
    }
}

// MARK: - Filter Chip

struct FilterChip: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isSelected ? Color.accentColor : Color(.systemGray5))
                .foregroundColor(isSelected ? .white : .primary)
                .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Transaction Entry Row

struct InvestmentTransactionEntryRow: View {
    let entry: InvestmentTransactionEntry
    @ObservedObject var pref: Preference
    @ObservedObject var vm: ViewModel
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.transType.shortLabel)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(typeColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(typeColor.opacity(0.1))
                        .cornerRadius(4)
                    
                    Text(entry.date.string)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Text(entry.displayName)
                    .font(.subheadline)
                
                if !entry.transaction.notes.isEmpty {
                    Text(entry.transaction.notes)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 3) {
                if let share = entry.shareInfo {
                    Text(formattedMoney(abs(share.number * share.price + share.commission)))
                        .font(.subheadline)
                        .foregroundColor(amountColor(share.number > 0))
                    if abs(share.number) != share.number.rounded() || share.number != 0 {
                        Text("\(String(format: "%.4g", abs(share.number))) sh @ \(formattedMoney(share.price))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text(formattedMoney(entry.transaction.transAmount))
                        .font(.subheadline)
                        .foregroundColor(amountColor(entry.transaction.transCode == .deposit))
                }
            }
        }
        .padding(.vertical, 2)
    }
    
    private func typeColor(for type: InvestmentTransactionType) -> Color {
        switch type {
        case .stockBuy, .assetBuy: pref.theme.expenseColor
        case .stockSell, .assetSell: pref.theme.incomeColor
        case .revaluation: .blue
        case .dividend, .capitalGain: .purple
        case .linked: .secondary
        }
    }
    
    private var typeColor: Color {
        typeColor(for: entry.transType)
    }
    
    private func amountColor(_ isPositive: Bool) -> Color {
        isPositive ? pref.theme.incomeColor : pref.theme.expenseColor
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? "$0.00"
    }
}

// MARK: - Short Labels Extension

extension InvestmentTransactionType {
    var shortLabel: String {
        switch self {
        case .stockBuy:    "Buy"
        case .stockSell:   "Sell"
        case .assetBuy:    "Acquire"
        case .assetSell:   "Dispose"
        case .dividend:    "Dividend"
        case .capitalGain: "Cap Gain"
        case .revaluation: "Reval"
        case .linked:      "Linked"
        }
    }
}