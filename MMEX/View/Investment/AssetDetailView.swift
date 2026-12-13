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
                            HStack(spacing: 6) {
                                Text(position.asset.name)
                                    .font(.title3)
                                    .fontWeight(.semibold)
                                if position.isOrphan {
                                    Text("Orphan")
                                        .font(.caption2)
                                        .foregroundColor(.orange)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.15))
                                        .cornerRadius(4)
                                }
                            }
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
            Section(header: Text("Activity History (\(enrichedActivities.count))")) {
                if enrichedActivities.isEmpty {
                    Text("No linked transactions")
                        .foregroundColor(.secondary)
                        .italic()
                } else {
                    ForEach(enrichedActivities) { activity in
                        AssetActivityRow(activity: activity, pref: pref, vm: vm)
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
    
    /// Build enriched activity list with running balance.
    private var enrichedActivities: [AssetActivity] {
        // Get transactions linked to this asset
        let linked = invVM.investmentTransactions.filter {
            $0.assetId == position.asset.id
        }.map { $0.transaction }
        
        // Fallback: all transactions in the associated asset account
        let transactions: [TransactionData]
        if !linked.isEmpty {
            transactions = linked
        } else if let accountName = position.accountName,
                  let acct = invVM.accountByName(accountName) {
            transactions = invVM.investmentTransactions
                .filter { $0.transaction.accountId == acct.id }
                .map { $0.transaction }
        } else {
            transactions = []
        }
        
        // Sort by date descending (newest first)
        let sorted = transactions.sorted { $0.transDate.string > $1.transDate.string }
        
        // Build activities with running balance
        var runningBalance = position.storedValue
        var activities: [AssetActivity] = []
        
        for trx in sorted {
            let activityType = AssetActivity.classify(trx)
            let amount: Double
            switch trx.transCode {
            case .withdrawal: amount = trx.transAmount  // money spent = acquisition
            case .deposit:    amount = trx.transAmount  // money received = disposal
            case .transfer:   amount = trx.transAmount
            default:          amount = trx.transAmount
            }
            
            activities.append(AssetActivity(
                transaction: trx,
                activityType: activityType,
                amount: amount,
                date: DateString(String(trx.transDate.string.prefix(10)))
            ))
        }
        
        return activities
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
    @ObservedObject var pref: Preference
    @ObservedObject var vm: ViewModel
    
    var body: some View {
        HStack {
            // Icon
            VStack {
                Image(systemName: activityIcon)
                    .font(.body)
                    .foregroundColor(activityColor)
                    .frame(width: 24)
            }
            
            // Details
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(activityTypeLabel)
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundColor(activityColor)
                    
                    Text(activity.date.string)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                // Payee or description
                if let payeeName = payeeName {
                    Text(payeeName)
                        .font(.subheadline)
                        .lineLimit(1)
                } else if !activity.transaction.notes.isEmpty {
                    Text(activity.transaction.notes)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                
                // Category
                if let categName = categName {
                    Text(categName)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            
            Spacer()
            
            // Amount
            VStack(alignment: .trailing, spacing: 2) {
                Text(formattedAmount)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(activityColor)
                
                Text(activity.transaction.transCode.rawValue)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
    
    // MARK: - Computed Properties
    
    private var activityTypeLabel: String {
        activity.activityType.label
    }
    
    private var activityIcon: String {
        switch activity.activityType {
        case .acquisition:  "arrow.down.circle.fill"
        case .disposal:     "arrow.up.circle.fill"
        case .revaluation: "arrow.triangle.2.circlepath.circle.fill"
        case .other:        "arrow.left.arrow.right.circle.fill"
        }
    }
    
    private var activityColor: Color {
        switch activity.activityType {
        case .acquisition:  pref.theme.expenseColor
        case .disposal:     pref.theme.incomeColor
        case .revaluation:  .blue
        case .other:        .secondary
        }
    }
    
    private var formattedAmount: String {
        let prefix: String
        switch activity.activityType {
        case .acquisition:  prefix = "-"
        case .disposal:     prefix = "+"
        default:            prefix = activity.amount >= 0 ? "+" : ""
        }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        let formatted = f.string(from: NSNumber(value: abs(activity.amount))) ?? "0.00"
        return prefix + "$" + formatted
    }
    
    private var payeeName: String? {
        guard activity.transaction.payeeId.value > 0 else { return nil }
        return vm.payeeList.data.readyValue?[activity.transaction.payeeId]?.name
    }
    
    private var categName: String? {
        guard activity.transaction.categId.value > 0 else { return nil }
        return vm.categoryList.data.readyValue?[activity.transaction.categId]?.name
    }
}