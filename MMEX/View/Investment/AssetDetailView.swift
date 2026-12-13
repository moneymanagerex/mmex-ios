//
//  AssetDetailView.swift
//  MMEX
//
//  Detail view for a single asset showing value and activity history.
//

import SwiftUI

struct AssetDetailView: View {
    let position: AssetPosition
    @ObservedObject var invVM: InvestmentViewModel
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var pref: Preference
    
    var body: some View {
        List {
            // Value Overview
            Section(header: Text("Value Overview")) {
                VStack(spacing: 8) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(position.asset.name)
                                .font(.title3)
                                .fontWeight(.semibold)
                            Text(position.asset.type.rawValue)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text(formatMoney(position.storedValue))
                                .font(.title3)
                                .fontWeight(.bold)
                            Text("Stored Value")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    if let cv = position.currentValue {
                        HStack {
                            Text("Current Value:")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(formatMoney(cv))
                                .fontWeight(.medium)
                            if cv != position.storedValue {
                                let diff = cv - position.storedValue
                                Image(systemName: diff > 0 ? "arrow.up" : "arrow.down")
                                    .foregroundColor(diff > 0 ? .green : .red)
                                    .font(.caption)
                            }
                        }
                    }
                    
                    if position.asset.status == .closed {
                        Text("Asset Closed")
                            .font(.caption)
                            .foregroundColor(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.1))
                            .cornerRadius(4)
                    }
                }
                .padding(.vertical, 4)
            }
            
            // Value Change Settings
            Section(header: Text("Value Change")) {
                LabeledContent("Change Mode") {
                    Text(position.valueChange.rawValue)
                }
                if position.valueChange != .none {
                    LabeledContent("Rate") {
                        let unit = position.changeMode == .linear ? "/yr" : "%/yr"
                        Text(String(format: "%.2f%@", position.changeRate, unit))
                    }
                    LabeledContent("Calculation") {
                        Text(position.changeMode.rawValue)
                    }
                }
            }
            
            // Asset Info
            Section(header: Text("Asset Information")) {
                LabeledContent("Start Date") {
                    Text(position.asset.startDate.string)
                }
                LabeledContent("Status") {
                    Text(position.asset.status.rawValue)
                }
                if let accountName = position.accountName {
                    LabeledContent("Linked Account") {
                        Text(accountName)
                    }
                }
                if !position.asset.notes.isEmpty {
                    LabeledContent("Notes") {
                        Text(position.asset.notes)
                    }
                }
            }
            
            // Activity History
            Section(header: Text("Activity History (\(displayAssetTransactions.count))")) {
                if displayAssetTransactions.isEmpty {
                    Text("No linked transactions")
                        .foregroundColor(.secondary)
                        .italic()
                } else {
                    ForEach(displayAssetTransactions) { entry in
                        InvestmentTransactionEntryRow(entry: entry, pref: pref, vm: vm)
                    }
                }
            }
            
            // Cost Summary
            if position.netCostBasis > 0 {
                Section(header: Text("Cost Summary")) {
                    LabeledContent("Net Acquisition Cost") {
                        Text(formatMoney(position.netCostBasis))
                    }
                    if let gain = position.gain {
                        LabeledContent("Gain vs Stored Value") {
                            Text((gain >= 0 ? "+" : "") + formatMoney(gain))
                                .foregroundColor(gain >= 0 ? .green : .red)
                        }
                    }
                }
            }
        }
        .navigationTitle(position.asset.name)
        .navigationBarTitleDisplayMode(.inline)
    }
    
    /// Transactions linked to this asset via TRANSLINK, or fallback to all
    /// transactions in the associated asset account.
    private var displayAssetTransactions: [InvestmentTransactionEntry] {
        let assetLinked = invVM.investmentTransactions.filter {
            $0.assetId == position.asset.id
        }
        if !assetLinked.isEmpty {
            return assetLinked
        }
        // Fallback: show all transactions in the associated asset account
        if let accountName = position.accountName,
           let acct = invVM.accountByName(accountName) {
            return invVM.investmentTransactions.filter {
                $0.transaction.accountId == acct.id
            }
        }
        return []
    }
    
    private func formatMoney(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return "$" + (formatter.string(from: NSNumber(value: value)) ?? "0.00")
    }
}

// MARK: - Asset Activity Row

struct AssetActivityRow: View {
    let activity: AssetActivity
    
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: activityIcon)
                    .foregroundColor(activityColor)
                    .font(.caption)
                Text(activity.activityType.rawValue)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(activityColor)
                Spacer()
                Text(activity.date.string)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            
            HStack {
                Text(formatMoney(activity.amount))
                    .font(.headline)
                Spacer()
                if !activity.transaction.notes.isEmpty {
                    Text(activity.transaction.notes)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
    }
    
    private var activityIcon: String {
        switch activity.activityType {
        case .acquisition:  "plus.circle.fill"
        case .disposal:     "minus.circle.fill"
        case .revaluation: "arrow.triangle.2.circlepath"
        case .other:        "doc.fill"
        }
    }
    
    private var activityColor: Color {
        switch activity.activityType {
        case .acquisition:  .red
        case .disposal:     .green
        case .revaluation: .blue
        case .other:        .secondary
        }
    }
    
    private func formatMoney(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        return "$" + (formatter.string(from: NSNumber(value: value)) ?? "0.00")
    }
}