//
//  InvestmentAccountListView.swift
//  MMEX
//
//  Shows investment-type accounts with portfolio summaries.
//  Follows existing account list patterns from MMEX iOS.
//

import SwiftUI

struct InvestmentAccountListView: View {
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    var body: some View {
        List {
            if invVM.investmentAccounts.isEmpty {
                Section {
                    InvestmentEmptyRow(
                        message: "No investment accounts found.\nCreate an account with type 'Investment' or 'Shares' to see it here."
                    )
                }
            } else {
                Section(header: Text("Investment Accounts (\(invVM.investmentAccounts.count))")) {
                    ForEach(invVM.investmentAccounts) { summary in
                        NavigationLink(destination: InvestmentAccountDetailView(accountId: summary.account.id)) {
                            InvestmentAccountRowView(summary: summary, pref: pref, vm: vm)
                        }
                    }
                }
                
                Section(header: Text("Aggregate")) {
                    aggregateSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Investment Accounts")
        .navigationBarTitleDisplayMode(.inline)
    }
    
    @ViewBuilder
    private var aggregateSection: some View {
        let totalValue = invVM.investmentAccounts.reduce(0.0) { $0 + $1.totalMarketValue }
        let totalCost = invVM.investmentAccounts.reduce(0.0) { $0 + $1.totalCostBasis }
        let totalGain = totalValue - totalCost
        
        LabeledContent("Accounts") {
            Text("\(invVM.investmentAccounts.count)")
        }
        LabeledContent("Market Value") {
            Text(formattedMoney(totalValue))
                .fontWeight(.semibold)
        }
        LabeledContent("Cost Basis") {
            Text(formattedMoney(totalCost))
        }
        LabeledContent("Unrealized Gain/Loss") {
            Text((totalGain >= 0 ? "+" : "") + formattedMoney(totalGain))
                .foregroundColor(pref.theme.changeColor(for: totalGain))
        }
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? "$0.00"
    }
}

// MARK: - Investment Account Row

struct InvestmentAccountRowView: View {
    let summary: InvestmentAccountSummary
    @ObservedObject var pref: Preference
    @ObservedObject var vm: ViewModel
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: summary.account.type.symbolName)
                        .font(.caption)
                        .foregroundColor(.accentColor)
                    Text(summary.account.name)
                        .font(.body)
                        .fontWeight(.medium)
                }
                
                HStack(spacing: 8) {
                    Text("\(summary.holdingCount) \(summary.holdingLabel)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("·")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("\(summary.transactionCount) txns")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 4) {
                Text(formattedMoney(summary.totalMarketValue))
                    .font(.subheadline)
                    .fontWeight(.medium)
                let gain = summary.unrealizedGain
                Text((gain >= 0 ? "+" : "") + formattedMoney(gain))
                    .font(.caption)
                    .foregroundColor(pref.theme.changeColor(for: gain))
            }
        }
        .padding(.vertical, 2)
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? "$0.00"
    }
}