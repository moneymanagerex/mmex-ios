//
//  InvestmentView.swift
//  MMEX
//
//  Dedicated Investment tab — portfolio-first information architecture.
//  Three sections: Overview, Holdings, Activity.
//

import SwiftUI

struct InvestmentView: View {
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    @StateObject private var invVM = InvestmentViewModel()
    @State private var selectedSection = 0
    
    var body: some View {
        Group {
            if vm.isDatabaseConnected {
                mainContent
            } else {
                disconnectedState
            }
        }

        .onAppear {
            invVM.loadAll(from: vm)
        }
    }
    
    @ViewBuilder
    private var mainContent: some View {
        VStack(spacing: 0) {
            // Section picker — compact
            Picker("Investment", selection: $selectedSection) {
                Text("Overview").tag(0)
                Text("Holdings").tag(1)
                Text("Activity").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.top, 6)
            .padding(.bottom, 4)
            
            switch selectedSection {
            case 0:
                InvestmentOverviewSection(invVM: invVM)
            case 1:
                InvestmentHoldingsSection(invVM: invVM)
            case 2:
                InvestmentActivitySection(invVM: invVM)
            default:
                EmptyView()
            }
        }
    }
    
    private var disconnectedState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            Text("No Database Connected")
                .font(.title3)
                .foregroundColor(.secondary)
            Text("Connect to a database to view investments.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
        .padding()
    }
}

// MARK: - Overview Section

struct InvestmentOverviewSection: View {
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    var body: some View {
        List {
            // Summary Card
            Section {
                PortfolioOverviewCard(summary: invVM.portfolioSummary, pref: pref)
            }
            
            // Investment Accounts
            if !invVM.brokerageAccounts.isEmpty {
                Section(header: Text("Investment Accounts")) {
                    ForEach(invVM.brokerageAccounts) { summary in
                        NavigationLink(destination: InvestmentAccountDetailView(accountId: summary.account.id)) {
                            InvestmentAccountSummaryRow(summary: summary, pref: pref)
                        }
                    }
                }
            }
            
            // Asset Accounts
            if !invVM.assetAccounts.isEmpty {
                Section(header: Text("Asset Accounts")) {
                    ForEach(invVM.assetAccounts) { summary in
                        NavigationLink(destination: InvestmentAccountDetailView(accountId: summary.account.id)) {
                            InvestmentAccountSummaryRow(summary: summary, pref: pref)
                        }
                    }
                }
            }
            
            // Recent Activity
            Section(header: Text("Recent Activity")) {
                if invVM.filteredTransactions.isEmpty {
                    InvestmentEmptyRow(message: "No investment activity yet.")
                } else {
                    ForEach(invVM.filteredTransactions.prefix(10)) { entry in
                        InvestmentTransactionEntryRow(entry: entry, pref: pref, vm: vm)
                    }
                }
            }
            
            // Quick Links
            Section(header: Text("Manage")) {
                NavigationLink(destination: InvestmentAccountListView(invVM: invVM)) {
                    Label("All Investment Accounts", systemImage: "list.bullet.rectangle")
                }
                NavigationLink(destination: InvestmentTransactionListView(invVM: invVM)) {
                    Label("Full Transaction History", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            invVM.loadAll(from: vm)
        }
    }
}

// MARK: - Holdings Section

struct InvestmentHoldingsSection: View {
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    var body: some View {
        List {
            if invVM.filteredPositions.isEmpty {
                Section {
                    InvestmentEmptyRow(
                        message: "No securities held.\nAdd stocks via Manage > Stocks."
                    )
                }
            } else {
                Section(header: Text("Securities (\(invVM.filteredPositions.count))")) {
                    ForEach(invVM.filteredPositions) { position in
                        NavigationLink(destination: StockDetailView(position: position, invVM: invVM)) {
                            InvestmentHoldingsStockRow(position: position, pref: pref)
                        }
                    }
                }
            }
            
            if !invVM.filteredAssets.isEmpty {
                Section(header: Text("Assets (\(invVM.filteredAssets.count))")) {
                    ForEach(invVM.filteredAssets) { position in
                        NavigationLink(destination: AssetDetailView(position: position, invVM: invVM)) {
                            InvestmentHoldingsAssetRow(position: position, pref: pref)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $invVM.searchText, prompt: "Search holdings")
        .refreshable {
            invVM.loadAll(from: vm)
        }
    }
}

// MARK: - Activity Section

struct InvestmentActivitySection: View {
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    var body: some View {
        List {
            // Filter
            Section {
                InvestmentTypeFilterBar(filter: $invVM.transactionTypeFilter)
            }
            
            // Transactions
            Section(header: Text("Transactions (\(invVM.filteredTransactions.count))")) {
                if invVM.filteredTransactions.isEmpty {
                    InvestmentEmptyRow(
                        message: "No investment transactions found."
                    )
                } else {
                    ForEach(invVM.filteredTransactions) { entry in
                        InvestmentTransactionEntryRow(entry: entry, pref: pref, vm: vm)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable {
            invVM.loadAll(from: vm)
        }
    }
}

// MARK: - Portfolio Overview Card

struct PortfolioOverviewCard: View {
    let summary: PortfolioSummary
    @ObservedObject var pref: Preference
    
    var body: some View {
        VStack(spacing: 14) {
            // Top: Total market value and P&L
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Market Value")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(formattedMoney(summary.totalMarketValue))
                        .font(.title2)
                        .fontWeight(.bold)
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Unrealized P&L")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text((summary.totalUnrealizedGain >= 0 ? "+" : "") + formattedMoney(summary.totalUnrealizedGain))
                        .font(.title3)
                        .fontWeight(.semibold)
                        .foregroundColor(pref.theme.changeColor(for: summary.totalUnrealizedGain))
                    if summary.totalCostBasis > 0 {
                        Text(String(format: "%+.1f%%", summary.totalUnrealizedGain / summary.totalCostBasis * 100))
                            .font(.caption)
                            .foregroundColor(pref.theme.changeColor(for: summary.totalUnrealizedGain))
                    }
                }
            }
            
            Divider()
            
            // Middle: Cost basis breakdown
            HStack(spacing: 0) {
                OverviewMetric(label: "Cost Basis", value: formattedMoney(summary.totalCostBasis))
                OverviewMetric(label: "Positions", value: "\(summary.totalPositions)")
                OverviewMetric(label: "Priced", value: "\(summary.positionsWithPrices)/\(summary.totalPositions)")
            }
            
            Divider()
            

        }
        .padding(.vertical, 2)
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: value)) ?? "$0"
    }
}

struct OverviewMetric: View {
    let label: String
    let value: String
    
    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline)
                .fontWeight(.medium)
            Text(label)
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Account Summary Row

struct InvestmentAccountSummaryRow: View {
    let summary: InvestmentAccountSummary
    @ObservedObject var pref: Preference
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: summary.account.type.symbolName)
                        .font(.caption)
                        .foregroundColor(.accentColor)
                    Text(summary.account.name)
                        .font(.body)
                        .fontWeight(.medium)
                }
                Text("\(summary.holdingCount) \(summary.holdingLabel) · \(summary.transactionCount) txn\(summary.transactionCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 2) {
                Text(formattedMoney(summary.totalMarketValue))
                    .font(.subheadline)
                    .fontWeight(.medium)
                let gain = summary.unrealizedGain
                if gain != 0 {
                    Text((gain >= 0 ? "+" : "") + formattedMoney(gain))
                        .font(.caption)
                        .foregroundColor(pref.theme.changeColor(for: gain))
                }
            }
        }
        .padding(.vertical, 2)
    }
    
    private func formattedMoney(_ value: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: value)) ?? "$0"
    }
}

// MARK: - Holdings Stock Row

struct InvestmentHoldingsStockRow: View {
    let position: StockPosition
    @ObservedObject var pref: Preference
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(position.stock.name)
                        .font(.body)
                        .fontWeight(.medium)
                    if !position.stock.symbol.isEmpty {
                        Text(position.stock.symbol)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color(.systemGray5))
                            .cornerRadius(3)
                    }
                }
                HStack(spacing: 6) {
                    Text("\(formatQty(position.quantity)) sh")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("·")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("avg \(formattedMoney(position.averageCost))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 3) {
                if position.priceAvailable {
                    Text(formattedMoney(position.displayMarketValue))
                        .font(.subheadline)
                        .fontWeight(.medium)
                    if let gain = position.unrealizedGain {
                        Text((gain >= 0 ? "+" : "") + formattedMoney(gain))
                            .font(.caption)
                            .foregroundColor(pref.theme.changeColor(for: gain))
                    }
                } else {
                    Text("—")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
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
    
    private func formatQty(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.4g", v)
    }
}

// MARK: - Holdings Asset Row

struct InvestmentHoldingsAssetRow: View {
    let position: AssetPosition
    @ObservedObject var pref: Preference
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(position.asset.name)
                    .font(.body)
                    .fontWeight(.medium)
                HStack(spacing: 6) {
                    Text(position.asset.type.rawValue)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if position.asset.status.isOpen {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 5))
                            .foregroundColor(.green)
                    } else {
                        Text("(closed)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            
            Spacer()
            
            VStack(alignment: .trailing, spacing: 3) {
                Text(formattedMoney(position.storedValue))
                    .font(.subheadline)
                    .fontWeight(.medium)
                if let cv = position.currentValue, abs(cv - position.storedValue) > 0.01 {
                    Text("now: " + formattedMoney(cv))
                        .font(.caption)
                        .foregroundColor(pref.theme.changeColor(for: cv - position.storedValue))
                }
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

// MARK: - Type Filter Bar

struct InvestmentTypeFilterBar: View {
    @Binding var filter: InvestmentTransactionType?
    
    private let types: [(InvestmentTransactionType?, String)] = [
        (nil, "All"),
        (.stockBuy, "Buy"),
        (.stockSell, "Sell"),
        (.assetBuy, "Acquire"),
        (.assetSell, "Dispose"),
        (.revaluation, "Reval")
    ]
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(types.enumerated()), id: \.offset) { _, item in
                    Button {
                        filter = item.0
                    } label: {
                        Text(item.1)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(filter == item.0 ? Color.accentColor : Color(.systemGray5))
                            .foregroundColor(filter == item.0 ? .white : .primary)
                            .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Empty Row

struct InvestmentEmptyRow: View {
    let message: String
    
    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.title3)
                .foregroundColor(.secondary)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

#Preview {
    MMEXPreview.tab("Investments") { pref, vm in
        InvestmentView()
    }
}
