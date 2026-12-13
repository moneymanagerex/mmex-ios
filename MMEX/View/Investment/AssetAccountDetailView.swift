//
//  AssetAccountDetailView.swift
//  MMEX
//
//  Detail view for asset-type accounts.
//  Shows asset holdings and activity history.
//

import SwiftUI

struct AssetAccountDetailView: View {
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    let accountId: DataId
    @StateObject private var invVM = InvestmentViewModel()
    
    private var account: AccountData? {
        vm.accountList.data.readyValue?[accountId]
    }
    
    private var assets: [AssetPosition] {
        invVM.assetPositions.filter { $0.accountName == account?.name }
    }
    
    var body: some View {
        List {
            if let account {
                headerSection(account)
                
                // Assets
                Section(header: Text("Assets (\(assets.count))")) {
                    if assets.isEmpty {
                        Text("No assets in this account")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(assets) { position in
                            NavigationLink(destination: AssetDetailView(position: position, invVM: invVM)) {
                                InvestmentHoldingsAssetRow(position: position, pref: pref)
                            }
                        }
                    }
                }
                
                // Activity
                let accountTransactions = invVM.investmentTransactions.filter {
                    $0.transaction.accountId == accountId
                }
                Section(header: Text("Activity (\(accountTransactions.count))")) {
                    if accountTransactions.isEmpty {
                        Text("No activity")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(accountTransactions.prefix(30)) { entry in
                            InvestmentTransactionEntryRow(entry: entry, pref: pref, vm: vm)
                        }
                    }
                }
            } else {
                Text("Account not found")
                    .foregroundColor(.secondary)
            }
        }
        .navigationTitle(account?.name ?? "Asset Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            invVM.loadAll(from: vm)
        }
    }
    
    @ViewBuilder
    private func headerSection(_ account: AccountData) -> some View {
        let totalValue = assets.reduce(0.0) { $0 + ($1.currentValue ?? $1.storedValue) }
        let totalBasis = assets.reduce(0.0) { $0 + $1.netCostBasis }
        let totalGain = assets.reduce(0.0) { $0 + ($1.gain ?? 0) }
        
        Section {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "shippingbox")
                        .font(.title2)
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.name)
                            .font(.headline)
                        Text("Asset Account")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("Cash Balance")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(account.initialBal.formatted(by: currencyFormatter(account)))
                            .font(.subheadline)
                            .fontWeight(.medium)
                    }
                }
                
                Divider()
                
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        Text("Asset Value")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(totalValue.formatted(by: currencyFormatter(account)))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 4) {
                        Text("Cost Basis")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text(totalBasis.formatted(by: currencyFormatter(account)))
                            .font(.subheadline)
                    }
                    .frame(maxWidth: .infinity)
                    
                    VStack(spacing: 4) {
                        Text("Gain/Loss")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Text((totalGain >= 0 ? "+" : "") + totalGain.formatted(by: currencyFormatter(account)))
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(pref.theme.changeColor(for: totalGain))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 4)
        }
    }
    
    private func currencyFormatter(_ account: AccountData) -> CurrencyFormatter? {
        vm.currencyList.info.readyValue?[account.currencyId]?.formatter
    }
}