//
//  AssetActivityFormView.swift
//  MMEX
//
//  Form for asset acquisition/disposal activities.
//

import SwiftUI

struct AssetActivityFormView: View {
    @EnvironmentObject var vm: ViewModel
    @Environment(\.dismiss) var dismiss
    
    let asset: AssetData?
    
    @State private var assetId: DataId
    @State private var accountId: DataId = .void
    @State private var amount: String = ""
    @State private var activityDate = Date()
    @State private var notes: String = ""
    @State private var activityType: ActivityType = .acquisition
    @State private var showError = false
    @State private var errorMessage = ""
    @State private var isSaved = false
    
    enum ActivityType: String, CaseIterable {
        case acquisition = "Acquire"
        case disposal    = "Dispose"
    }
    
    init(asset: AssetData? = nil) {
        self.asset = asset
        _assetId = State(initialValue: asset?.id ?? DataId())
    }
    
    private var availableAssets: [AssetData] {
        vm.assetList.data.readyValue?.values.filter {
            $0.status == .open
        }.flatMap { $0 } ?? []
    }
    
    private var checkingAccounts: [AccountData] {
        vm.accountList.data.readyValue?.values.filter {
            $0.type == .checking || $0.type == .cash || $0.type == .asset
        }.flatMap { $0 } ?? []
    }
    
    private var parsedAmount: Double {
        Double(amount.replacingOccurrences(of: ",", with: "")) ?? 0
    }
    
    private var isValid: Bool {
        !assetId.isVoid && !accountId.isVoid && parsedAmount > 0
    }
    
    var body: some View {
        Form {
            // Activity Type
            Section(header: Text("Activity Type")) {
                Picker("Action", selection: $activityType) {
                    ForEach(ActivityType.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .pickerStyle(.segmented)
            }
            
            // Asset Selection
            Section(header: Text("Asset")) {
                if asset != nil {
                    HStack {
                        Text("Asset:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(asset?.name ?? "")
                            .fontWeight(.medium)
                    }
                } else {
                    Picker("Asset", selection: $assetId) {
                        Text("Select an asset").tag(DataId())
                        ForEach(availableAssets, id: \.id) { a in
                            Text("\(a.name) (\(a.type.rawValue))").tag(a.id)
                        }
                    }
                }
            }
            
            // Activity Details
            Section(header: Text("Details")) {
                TextField("Amount", text: $amount)
                    .keyboardType(.decimalPad)
                
                DatePicker("Date", selection: $activityDate, displayedComponents: .date)
            }
            
            // Account
            Section(header: Text("Account")) {
                Picker("Account", selection: $accountId) {
                    Text("Select account").tag(DataId())
                    ForEach(checkingAccounts, id: \.id) { account in
                        Text("\(account.name)").tag(account.id)
                    }
                }
            }
            
            // Notes
            Section(header: Text("Notes")) {
                TextField("Notes (optional)", text: $notes, axis: .vertical)
                    .lineLimit(3)
            }
            
            // Summary
            Section(header: Text("Summary")) {
                HStack {
                    Text(activityType == .acquisition ? "Cash Outflow:" : "Cash Inflow:")
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(formatMoney(parsedAmount))
                        .font(.headline)
                        .foregroundColor(activityType == .acquisition ? .red : .green)
                }
                
                if let selectedAsset = availableAssets.first(where: { $0.id == assetId }) {
                    let newValue = activityType == .acquisition
                        ? selectedAsset.value + parsedAmount
                        : max(0, selectedAsset.value - parsedAmount)
                    HStack {
                        Text("New Asset Value:")
                            .foregroundColor(.secondary)
                        Spacer()
                        Text(formatMoney(newValue))
                    }
                }
            }
            
            // Submit
            Section {
                Button(action: executeActivity) {
                    HStack {
                        Spacer()
                        Text(activityType == .acquisition ? "Acquire Asset" : "Dispose Asset")
                            .fontWeight(.bold)
                        Spacer()
                    }
                }
                .disabled(!isValid)
                .listRowBackground(activityType == .acquisition ? Color.red.opacity(0.1) : Color.green.opacity(0.1))
            }
        }
        .navigationTitle(asset != nil ? "Asset Activity" : "Asset Activity")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Error", isPresented: $showError) {
            Button("OK") { }
        } message: {
            Text(errorMessage)
        }
        .onChange(of: isSaved) { saved in
            if saved { dismiss() }
        }
    }
    
    private func executeActivity() {
        guard let db = vm.db else {
            errorMessage = "Database not connected"
            showError = true
            return
        }
        
        let result: DataId?
        
        switch activityType {
        case .acquisition:
            result = InvestmentOperations.acquireAsset(
                assetId: assetId,
                accountId: accountId,
                amount: parsedAmount,
                date: DateString(activityDate),
                notes: notes,
                db: db
            )
        case .disposal:
            result = InvestmentOperations.disposeAsset(
                assetId: assetId,
                accountId: accountId,
                amount: parsedAmount,
                date: DateString(activityDate),
                notes: notes,
                db: db
            )
        }
        
        if result != nil {
            vm.notifyDataReloaded()
            isSaved = true
        } else {
            errorMessage = "Failed to record asset activity. Please check inputs."
            showError = true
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

#Preview {
    NavigationStack {
        AssetActivityFormView()
            .environmentObject(ViewModel.withSampleData)
    }
}