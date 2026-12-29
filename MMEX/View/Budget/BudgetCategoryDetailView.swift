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

    @StateObject private var ownedViewModel = BudgetViewModel()
    /// Shared instance from BudgetView/Overview card; avoids duplicate,
    /// independent budget calculations.
    private let injectedViewModel: BudgetViewModel?

    private var viewModel: BudgetViewModel { injectedViewModel ?? ownedViewModel }

    @State private var budgetsIsPresented = false

    init(categoryId: DataId, periodId: DataId, budgetViewModel: BudgetViewModel? = nil) {
        self.categoryId = categoryId
        self.periodId = periodId
        self.injectedViewModel = budgetViewModel
    }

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
            // Production wiring: reuse the app's shared DB connection.
            viewModel.attachCalculator(db: vm.db)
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
                    // Positive magnitude with an explicit direction label; the
                    // native negative sign for expenses is never shown raw.
                    Text("\(entry.isExpenseFlow ? "Expense: " : "Income: ")"
                        + entry.flow.magnitude.formatted(by: baseFormatter)
                        + entry.frequency.suffix)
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
                    Text("Calculated progress requires an open database connection.")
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
                // Render only from verified calculation data. Rows carry subtree
                // rollups (parents include descendants); magnitudes are positive
                // and the direction comes from the matched flow section.
                let isExpense = calculation.expense.categories.contains { $0.id == categoryId }
                if let progress = calculation.expense.categories.first(where: { $0.id == categoryId })
                    ?? calculation.income.categories.first(where: { $0.id == categoryId }) {
                    // Subtree rollup (Desktop display rows): this category plus
                    // all descendant categories.
                    HStack {
                        Text("Planned (incl. subcategories)"); Spacer()
                        Text(progress.plannedMagnitude.formatted(by: baseFormatter))
                    }
                    HStack {
                        Text("Actual (incl. subcategories)"); Spacer()
                        Text(progress.actualMagnitude.formatted(by: baseFormatter))
                    }
                    HStack {
                        Text("Remaining"); Spacer()
                        Text(progress.remainingMagnitude.formatted(by: baseFormatter))
                            .foregroundStyle(isExpense && progress.remainingMagnitude < 0
                                             ? pref.theme.expenseColor : .primary)
                    }
                    // Own (direct) amounts, kept distinct from the rollup so
                    // inherited funding is never confused with own funding.
                    // Direction-aware mapping: a crossing net actual is never
                    // shown as positive spending/income.
                    let ownPlanned = calculation.directPlanned[categoryId]
                    let ownActual = calculation.directActual[categoryId]
                    if ownPlanned != nil || ownActual != nil {
                        let ownActualDisplay = BudgetCategoryProgress.displayActualMagnitude(
                            planned: ownPlanned ?? progress.planned,
                            actual: ownActual ?? 0
                        )
                        Text("Own only: planned \((ownPlanned ?? 0).magnitude.formatted(by: baseFormatter))" +
                             " · actual \(ownActualDisplay.formatted(by: baseFormatter))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if progress.status == .over {
                        Label("Over budget", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(pref.theme.expenseColor)
                    } else if progress.status == .nearLimit {
                        Label("Near limit", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("No calculated progress for this category.")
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
                        periodId: periodId,
                        budgetViewModel: viewModel
                    )) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vm.categoryList.data.readyValue?[childId]?.name ?? "(unknown)")
                                    .font(.subheadline)
                                if let descendants =
                                    vm.categoryList.evalTree.readyValue?.descendantIds(of: childId),
                                   descendants.count > 1 {
                                    Text("+\(descendants.count) more")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            // Child's own subtree totals from the shared
                            // calculation (no local math).
                            if case .ready(let calculation) = viewModel.calculationAvailability,
                               let row = calculation.expense.categories.first(where: { $0.id == childId })
                                ?? calculation.income.categories.first(where: { $0.id == childId }),
                               row.planned != 0 || row.actual != 0 {
                                Text("Planned \(row.plannedMagnitude.formatted(by: baseFormatter))" +
                                     " · Actual \(row.actualMagnitude.formatted(by: baseFormatter))")
                                    .font(.caption)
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
