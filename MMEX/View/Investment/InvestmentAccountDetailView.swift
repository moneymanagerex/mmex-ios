//
//  InvestmentAccountDetailView.swift
//  MMEX
//
//  Dedicated detail view for investment-type accounts showing
//  holdings, activity, and portfolio performance.
//

import SwiftUI

struct InvestmentAccountDetailView: View {
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    let accountId: DataId
    @StateObject private var invVM = InvestmentViewModel()
    
    @State private var selectedSection = 0
    
    private var account: AccountData? {
        vm.accountList.data.readyValue?[accountId]
    }
    
    private var formatter: CurrencyFormatter? {
        guard let account else { return nil }
        return vm.currencyList.info.readyValue?[account.currencyId]?.formatter
    }
    
    var body: some View {
        List {
            if let account {
                accountHeaderSection(account)
                
                Picker("Section", selection: $selectedSection) {
                    Text("Holdings").tag(0)
                    Text("Activity").tag(1)
                    Text("Overview").tag(2)
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                
                switch selectedSection {
                case 0: holdingsSection
                case 1: activitySection
                case 2: overviewSection
                default: EmptyView()
                }
            } else {
                Text("Account not found")
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle(account?.name ?? "Investment Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            invVM.loadAll(from: vm)
        }
    }
    
    // MARK: - Account Header
    
    @ViewBuilder
    private func accountHeaderSection(_ account: AccountData) -> some View {
        let positions = invVM.stockPositions.filter { $0.accountId == accountId }
        let totalMarketValue = positions.reduce(0.0) { $0 + $1.displayMarketValue }
        let totalCostBasis = positions.reduce(0.0) { $0 + $1.costBasis }
        let unrealizedGain = totalMarketValue - totalCostBasis
        
        Section {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: account.type.symbolName)
                        .font(.title2)
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                            .font(.headline)
                        Text(account.type.rawValue)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Cash Balance")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(account.initialBal.formatted(by: formatter))
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                }
                
                Divider()
                
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        Text("Market Value")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(totalMarketValue.formatted(by: formatter))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 4) {
                        Text("Cost Basis")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(totalCostBasis.formatted(by: formatter))
                            .font(.subheadline)
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 4) {
                        Text("Gain/Loss")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text((unrealizedGain >= 0 ? "+" : "") + unrealizedGain.formatted(by: formatter))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(pref.theme.changeColor(for: unrealizedGain))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 4)
        }
    }
    
    // MARK: - Holdings Section
    
    @ViewBuilder
    private var holdingsSection: some View {
        let isAssetAccount = account?.type == .asset
        let positions = invVM.stockPositions.filter { $0.accountId == accountId }
        let assets = invVM.assetPositions.filter { $0.accountName == account?.name }
        
        // Only show Securities section for non-asset accounts
        if !isAssetAccount {
            Section(header: Text("Securities (\(positions.count))")) {
                if positions.isEmpty {
                    Text("No securities in this account")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(positions) { position in
                        NavigationLink(destination: StockDetailView(position: position, invVM: invVM)) {
                            InvestmentHoldingsStockRow(position: position, pref: pref)
                        }
                    }
                }
            }
        }
        
        if !assets.isEmpty {
            Section(header: Text("Assets (\(assets.count))")) {
                ForEach(assets) { position in
                    NavigationLink(destination: AssetDetailView(position: position, invVM: invVM)) {
                        InvestmentHoldingsAssetRow(position: position, pref: pref)
                    }
                }
            }
        }
    }
    
    // MARK: - Activity Section
    
    @ViewBuilder
    private var activitySection: some View {
        let accountTransactions = invVM.investmentTransactions.filter {
            $0.transaction.accountId == accountId
        }
        
        Section(header: Text("Recent Activity (\(accountTransactions.count))")) {
            if accountTransactions.isEmpty {
                Text("No investment activity")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(accountTransactions.prefix(30)) { entry in
                    InvestmentTransactionEntryRow(entry: entry, pref: pref, vm: vm)
                }
            }
        }
    }
    
    // MARK: - Overview Section
    
    @ViewBuilder
    private var overviewSection: some View {
        let positions = invVM.stockPositions.filter { $0.accountId == accountId }
        let totalMarketValue = positions.reduce(0.0) { $0 + $1.displayMarketValue }
        let totalCostBasis = positions.reduce(0.0) { $0 + $1.costBasis }
        let unrealizedGain = totalMarketValue - totalCostBasis
        let gainPct = totalCostBasis > 0 ? (unrealizedGain / totalCostBasis) * 100 : 0
        let positionsWithPrice = positions.filter { $0.priceAvailable }.count
        
        Section(header: Text("Portfolio Performance")) {
            LabeledContent("Initial Balance") {
                Text(account?.initialBal.formatted(by: formatter) ?? "$0.00")
            }
            LabeledContent("Cash from Transactions") {
                // Net cash flow from checking transactions
                Text(cashFromTransactions.formatted(by: formatter))
            }
            LabeledContent("Market Value") {
                Text(totalMarketValue.formatted(by: formatter))
                    .fontWeight(.medium)
            }
            LabeledContent("Cost Basis") {
                Text(totalCostBasis.formatted(by: formatter))
            }
            LabeledContent("Unrealized Gain/Loss") {
                Text((unrealizedGain >= 0 ? "+" : "") + unrealizedGain.formatted(by: formatter))
                    .foregroundColor(pref.theme.changeColor(for: unrealizedGain))
            }
            LabeledContent("Gain %") {
                Text(String(format: "%+.2f%%", gainPct))
                    .foregroundColor(pref.theme.changeColor(for: unrealizedGain))
            }
        }
        
        Section(header: Text("Statistics")) {
            LabeledContent("Total Securities") {
                Text("\(positions.count)")
            }
            LabeledContent("With Current Prices") {
                Text("\(positionsWithPrice) of \(positions.count)")
            }
            LabeledContent("Linked Trades") {
                Text("\(positions.reduce(0) { $0 + $1.trades.count })")
            }
            LabeledContent("Account Type") {
                Text(account?.type.rawValue ?? "")
            }
        }
        
        if let notes = account?.notes, !notes.isEmpty {
            Section(header: Text("Notes")) {
                Text(notes)
                    .font(.subheadline)
            }
        }
    }
    
    private var cashFromTransactions: Double {
        let trans = vm.transactionList.data.readyValue?.values.filter {
            $0.accountId == accountId && $0.deletedTime.string.isEmpty
        } ?? []
        
        return trans.reduce(0.0) { sum, t in
            switch t.transCode {
            case .deposit:    return sum + t.transAmount
            case .withdrawal: return sum - t.transAmount
            case .transfer:   return sum + (t.toAccountId == accountId ? t.transAmount : -t.transAmount)
            }
        }
    }
}