//
//  OverviewHeader.swift
//  MMEX
//
//  Created by Lisheng Guan on 2026/6/22.
//

import SwiftUI

struct OverviewHeader: View {
    @EnvironmentObject var pref: Preference
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var context: AppContext
    
    @State private var showingCustomDatePicker = false
    @State private var customStartDraft = Date()
    @State private var customEndDraft = Date()
    let formatter: CurrencyFormatter?
    let accountBalances: [DataId: Double]
    
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                // 账户菜单
                accountMenu
                
                Spacer()
                
                // 日期标题菜单
                dateMenu
                
                Spacer()
                
                // 左右导航
                HStack(spacing: 8) {
                    Button(action: { context.stepDateRange(by: -1) }) {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                    }
                    .buttonStyle(.plain)
                    .disabled(!context.canStepDateRange(by: -1))
                    
                    Button(action: { context.stepDateRange(by: 1) }) {
                        Image(systemName: "chevron.right")
                            .font(.headline)
                    }
                    .buttonStyle(.plain)
                    .disabled(!context.canStepDateRange(by: 1))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            
            // 快速预设标签
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DateRangePreset.allCases, id: \.self) { preset in
                        if preset != .custom && preset != .all {
                            Button(preset.rawValue) {
                                withAnimation {
                                context.selectDateRange(preset)
                                }
                            }
                            .font(.caption)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(context.dateRangePreset == preset ? Color.accentColor : Color.gray.opacity(0.1))
                            .foregroundColor(context.dateRangePreset == preset ? .white : .primary)
                            .clipShape(Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
            }
        }
        .background(Color(.systemBackground))
        .sheet(isPresented: $showingCustomDatePicker) {
            customDatePickerSheet
        }
    }
    
    // MARK: - Subviews
    
    private var accountMenu: some View {
        Menu {
            Button("All Accounts") {
                context.selectedAccountId = .void
            }
            Divider()
            if let accounts = vm.accountList.data.readyValue {
                ForEach(vm.accountList.order.readyValue ?? [], id: \.self) { id in
                    if let account = accounts[id], account.status.isOpen {
                        Button {
                            context.selectedAccountId = id
                        } label: {
                            HStack {
                                Image(systemName: account.type.symbolName)
                                    .frame(width: 20, alignment: .leading)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundColor(.blue)
                                
                                Text(account.name)
                                
                                Spacer()
                                
                                if let balance = accountBalances[id] {
                                    Text(balance.formatted(by: formatter))
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                
                                if context.selectedAccountId == id {
                                    Image(systemName: "checkmark")
                                        .font(.caption)
                                        .foregroundColor(.accentColor)
                                }
                            }
                        }
                    }
                }
            } else {
                HStack {
                    Text("Loading accounts...")
                    Spacer()
                    ProgressView()
                }
                .disabled(true)
            }
        } label: {
            HStack(spacing: 4) {
                if let account = vm.accountList.data.readyValue?[context.selectedAccountId] {
                    Image(systemName: account.type.symbolName)
                        .font(.subheadline)
                        .foregroundColor(.blue)
                } else {
                    Image(systemName: "folder")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                
                Text(accountDisplayName)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.gray.opacity(0.08))
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.gray.opacity(0.15), lineWidth: 0.5)
            )
        }
    }
    
    private var accountDisplayName: String {
        if context.selectedAccountId.isVoid {
            return "All"
        } else if let account = vm.accountList.data.readyValue?[context.selectedAccountId] {
            return account.name
        } else {
            return "Unknown"
        }
    }
    
    private var dateMenu: some View {
        Menu {
            ForEach(DateRangePreset.allCases, id: \.self) { preset in
                if preset == .custom {
                    Button("Custom Range") {
                        openCustomDatePicker()
                    }
                } else {
                    Button(preset.rawValue) {
                        withAnimation { context.selectDateRange(preset) }
                    }
                }
            }
        } label: {
            HStack {
                Text(dateRangeDisplayString)
                    .font(.headline)
                    .fontWeight(.semibold)
                Image(systemName: "chevron.down")
                    .font(.caption)
            }
        }
        .buttonStyle(.plain)
    }
    
    private var dateRangeDisplayString: String {
        let start = context.effectiveStartDate
        let end = context.effectiveEndDate
        switch context.dateRangePreset {
        case .today:
            guard context.dateRangeOffset != 0, let start else { return "Today" }
            return DateFormatter.shortDate.string(from: start)
        case .thisWeek:
            guard let start, let end else { return "This Week" }
            return "\(DateFormatter.shortDate.string(from: start)) – \(DateFormatter.shortDate.string(from: end))"
        case .thisMonth: return start.map { DateFormatter.monthYear.string(from: $0) } ?? "This Month"
        case .thisYear:  return start.map { DateFormatter.year.string(from: $0) } ?? "This Year"
        case .all:       return "All Time"
        case .custom:
            guard let start, let end else { return "Choose Dates" }
            return "\(DateFormatter.shortDate.string(from: start)) – \(DateFormatter.shortDate.string(from: end))"
        }
    }
    
    // MARK: - Actions

    private func openCustomDatePicker() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        customStartDraft = context.effectiveStartDate ?? calendar.date(byAdding: .day, value: -29, to: today) ?? today
        customEndDraft = context.effectiveEndDate ?? today
        showingCustomDatePicker = true
    }
    
    // MARK: - Custom Date Picker Sheet
    
    private var customDatePickerSheet: some View {
        NavigationView {
            VStack {
                DatePicker("Start Date", selection: Binding(
                    get: { customStartDraft },
                    set: {
                        customStartDraft = $0
                        if Calendar.current.startOfDay(for: $0) > customEndDraft {
                            customEndDraft = $0
                        }
                    }
                ), in: ...Date(), displayedComponents: .date)
                DatePicker("End Date", selection: Binding(
                    get: { customEndDraft },
                    set: {
                        customEndDraft = $0
                        if Calendar.current.startOfDay(for: $0) < customStartDraft {
                            customStartDraft = $0
                        }
                    }
                ), in: ...Date(), displayedComponents: .date)
                Spacer()
            }
            .padding()
            .navigationTitle("Custom Range")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingCustomDatePicker = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        context.customStartDate = DateString(customStartDraft).string
                        context.customEndDate = DateString(customEndDraft).string
                        context.selectDateRange(.custom)
                        showingCustomDatePicker = false
                    }
                }
            }
        }
    }
}

// 扩展 DateFormatter
extension DateFormatter {
    static let monthYear: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM yyyy"
        return formatter
    }()
    
    static let year: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy"
        return formatter
    }()

    static let shortDate: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}
