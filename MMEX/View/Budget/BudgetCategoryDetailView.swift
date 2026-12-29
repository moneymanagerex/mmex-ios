//
//  BudgetCategoryDetailView.swift
//  MMEX
//
//  PR-UI1: Budget category detail, pushed from BudgetView.
//
//  Displays the category, its budget entry for the selected period
//  (configuration data), the native child-category hierarchy, and recent
//  transactions for the category subtree. No calculation logic lives here:
//  planned/actual/remaining slots stay in an explicit unavailable state
//  until a Desktop-compatible BudgetCalculator is wired up.
//

import SwiftUI

struct BudgetCategoryDetailView: View {
    let categoryId: DataId
    let periodId: DataId

    @EnvironmentObject var pref: Preference
    @EnvironmentObject var vm: ViewModel
    @EnvironmentObject var context: AppContext

    @StateObject private var viewModel = BudgetViewModel()
    @State private var budgetsIsPresented = false

    var body: some View {
        List {
            budgetEntrySection
            progressSlotSection
            subcategorySection
            transactionsSection
        }
        .navigationTitle(categoryName)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Manage") { budgetsIsPresented = true }
            }
        }
        .navigationDestination(isPresented: $budgetsIsPresented) {
            BudgetListView()
        }
        .task(id: vm.dataRevision) {
            await vm.loadBudgetList(pref)
            guard !Task.isCancelled else { return }
            viewModel.sync(with: vm)
            await viewModel.loadRelatedTransactions(
                categoryIds: subtreeIds,
                from: vm.db
            )
        }
        .onChange(of: vm.budgetList.state) { _, state in
            if state == .ready { viewModel.sync(with: vm) }
        }
    }

    // MARK: - Category / hierarchy helpers

    private var categoryName: String {
        vm.categoryList.data.readyValue?[categoryId]?.name ?? "Category"
    }

    private var categoryPath: String {
        vm.categoryList.evalPath.readyValue?[categoryId] ?? categoryName
    }

    private var subtreeIds: Set<DataId> {
        vm.categoryList.evalTree.readyValue?.subtreeIds(underId: categoryId) ?? [categoryId]
    }

    private var directChildIds: [DataId] {
        vm.categoryList.evalTree.readyValue?.directChildrenIds(of: categoryId) ?? []
    }

    private var budgetEntry: BudgetData? {
        viewModel.entry(periodId: periodId, categoryId: categoryId)
    }

    private var periodName: String {
        vm.budgetPeriodList.data.readyValue?[periodId]?.name ?? "(unknown period)"
    }

    // MARK: - Sections

    @ViewBuilder
    private var budgetEntrySection: some View {
        Section {
            if let entry = budgetEntry {
                HStack {
                    Text("Amount")
                    Spacer()
                    Text(entry.flow.formatted(by: baseFormatter) + entry.frequency.suffix)
                        .foregroundStyle(entry.flow < 0 ? pref.theme.expenseColor
                                                        : pref.theme.incomeColor)
                }
                HStack {
                    Text("Frequency")
                    Spacer()
                    Text(entry.frequency.rawValue)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("Status")
                    Spacer()
                    Text(entry.active ? "Active" : "Inactive")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("No budget entry for \(periodName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Budget in \(periodName)")
        } footer: {
            Text(categoryPath)
                .font(.caption2)
        }
    }

    @ViewBuilder
    private var progressSlotSection: some View {
        Section("Planned / Actual / Remaining") {
            switch viewModel.calculationAvailability {
            case .unavailable:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Progress unavailable")
                        .font(.subheadline)
                    Text("This category's planned, actual and remaining amounts require " +
                         "the Desktop-compatible budget calculation engine, which is not " +
                         "wired up yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            case .loading:
                HStack {
                    ProgressView()
                    Text("Calculating...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .noData:
                Text("No calculated progress data for \(periodName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .unsupported(let reason), .failed(let reason):
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            case .ready(let calculation):
                // Render only from verified calculation data, matching the
                // entry's flow direction (negative AMOUNT = expense).
                let isExpense = (budgetEntry?.flow ?? 0) < 0
                let progress = calculation.expense.categories.first(where: { $0.id == categoryId })
                    ?? calculation.income.categories.first(where: { $0.id == categoryId })
                if let progress {
                    HStack {
                        Text("Planned"); Spacer()
                        Text(progress.planned.formatted(by: baseFormatter))
                    }
                    HStack {
                        Text("Actual"); Spacer()
                        Text(progress.actual.formatted(by: baseFormatter))
                    }
                    HStack {
                        Text("Remaining"); Spacer()
                        Text(progress.remaining.formatted(by: baseFormatter))
                            .foregroundStyle(isExpense && progress.remaining < 0
                                             ? pref.theme.expenseColor : .primary)
                    }
                    if progress.status == .over {
                        Label("Over budget", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(pref.theme.expenseColor)
                    }
                } else {                    Text("No progress data for this category.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var subcategorySection: some View {
        if !directChildIds.isEmpty {
            Section("Subcategories") {
                ForEach(directChildIds, id: \.self) { childId in
                    NavigationLink(destination: BudgetCategoryDetailView(
                        categoryId: childId,
                        periodId: periodId
                    )) {
                        HStack {
                            Text(vm.categoryList.data.readyValue?[childId]?.name ?? "(unknown)")
                                .font(.subheadline)
                            Spacer()
                            if let descendants =
                                vm.categoryList.evalTree.readyValue?.descendantIds(of: childId),
                               descendants.count > 1 {
                                Text("+\(descendants.count)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var transactionsSection: some View {
        Section("Recent transactions") {
            if viewModel.isLoadingRelatedTransactions {
                HStack {
                    ProgressView()
                    Text("Loading transactions...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if viewModel.relatedTransactions.isEmpty {
                Text("No transactions for this category.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(viewModel.relatedTransactions.prefix(25)) { txn in
                    let journal = JournalData(txn)
                    NavigationLink(destination: TransactionDetailView(journal: Binding(
                        get: { journal },
                        set: { _ in } // read-only from the budget screen
                    ))) {
                        TransactionRow(
                            journal: journal,
                            showAccountLabel: context.isAllAccounts,
                            selectedAccountId: context.selectedAccountId,
                            formatter: baseFormatter
                        )
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private var baseFormatter: CurrencyFormatter? {
        guard let baseId = vm.infotableList.baseCurrencyId.readyValue else { return nil }
        return vm.currencyList.info.readyValue?[baseId]?.formatter
    }
}

#Preview {
    MMEXPreview.tab("Budget") { pref, vm in
        BudgetCategoryDetailView(categoryId: 8, periodId: 2)
    }
}
