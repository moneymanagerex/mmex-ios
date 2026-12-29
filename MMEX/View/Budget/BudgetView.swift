//
//  BudgetView.swift
//  MMEX
//
//  PR-UI1: full-screen Budget Overview, pushed from the Overview dashboard.
//
//  Calculated figures (planned / actual / remaining) are only rendered when a
//  Desktop-compatible BudgetCalculator has been injected into
//  `BudgetViewModel`. Until then the page shows an explicit unavailable state
//  and lists budget entries purely as configuration data.
//

import SwiftUI

struct BudgetView: View {
    @EnvironmentObject var pref: Preference
    @EnvironmentObject var vm: ViewModel
    @StateObject private var viewModel = BudgetViewModel()

    @State private var budgetsIsPresented = false
    @State private var budgetPeriodsIsPresented = false

    var body: some View {
        List {
            if viewModel.periods.isEmpty && vm.budgetPeriodList.state == .ready {
                noPeriods
            } else if vm.budgetPeriodList.state == .idle || vm.budgetPeriodList.state == .loading {
                loading
            } else {
                periodSelector
                progressSection
                entriesSection(
                    title: "Expenses",
                    entries: viewModel.entries(for: viewModel.selectedPeriodId).expense,
                    isExpense: true
                )
                entriesSection(
                    title: "Income",
                    entries: viewModel.entries(for: viewModel.selectedPeriodId).income,
                    isExpense: false
                )
            }
        }
        .navigationTitle("Budget")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Budget entries") { budgetsIsPresented = true }
                    Button("Budget periods") { budgetPeriodsIsPresented = true }
                } label: {
                    Label("Manage", systemImage: "slider.horizontal.3")
                }
            }
        }
        .navigationDestination(isPresented: $budgetsIsPresented) {
            BudgetListView()
        }
        .navigationDestination(isPresented: $budgetPeriodsIsPresented) {
            BudgetPeriodListView()
        }
        .task(id: vm.dataRevision) {
            await vm.loadBudgetList(pref)
            guard !Task.isCancelled else { return }
            viewModel.sync(with: vm)
        }
        .onChange(of: vm.budgetList.state) { _, state in
            if state == .ready { viewModel.sync(with: vm) }
        }
        .onChange(of: vm.budgetPeriodList.state) { _, state in
            if state == .ready { viewModel.sync(with: vm) }
        }
    }

    // MARK: - Period selector

    private var periodSelector: some View {
        Section {
            Picker("Period", selection: Binding(
                get: { viewModel.selectedPeriodId ?? DataId.void },
                set: { viewModel.select(periodId: $0) }
            )) {
                ForEach(viewModel.periodsReversed, id: \.id) { period in
                    Text(period.name).tag(period.id)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Budget period")
        }
    }

    // MARK: - Calculation slot

    @ViewBuilder
    private var progressSection: some View {
        Section {
            switch viewModel.calculationAvailability {
            case .unavailable:
                VStack(alignment: .leading, spacing: 6) {
                    Label("Progress unavailable", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text("Planned vs. actual tracking requires the Desktop-compatible " +
                         "budget calculation engine, which is not wired up yet. " +
                         "Budget entries below are shown as configuration data only.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            case .loading:
                HStack {
                    ProgressView()
                    Text("Calculating budget progress...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            case .ready(let calculation):
                flowSummary("Expenses", calculation.expense, isExpense: true)
                flowSummary("Income", calculation.income, isExpense: false)
            case .noData(let periodName):
                Text("No calculated progress data for \(periodName.isEmpty ? "this period" : periodName).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            case .unsupported(let reason), .failed(let reason):
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
        } header: {
            Text("Progress")
        }
    }

    @ViewBuilder
    private func flowSummary(_ title: String, _ progress: BudgetFlowProgress, isExpense: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.medium)
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Planned").font(.caption2).foregroundStyle(.secondary)
                    Text(progress.planned.formatted(by: baseFormatter))
                        .font(.subheadline)
                }
                Spacer()
                VStack(alignment: .center, spacing: 2) {
                    Text("Actual").font(.caption2).foregroundStyle(.secondary)
                    Text(progress.actual.formatted(by: baseFormatter))
                        .font(.subheadline)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Remaining").font(.caption2).foregroundStyle(.secondary)
                    Text(progress.remaining.formatted(by: baseFormatter))
                        .font(.subheadline)
                        .foregroundStyle(isExpense && progress.remaining < 0
                                         ? pref.theme.expenseColor : .primary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Budget entries (configuration data)

    @ViewBuilder
    private func entriesSection(title: String, entries: [BudgetData], isExpense: Bool) -> some View {
        Section {
            if entries.isEmpty {
                HStack {
                    Text("No budget entries for this period.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    NavigationLink("Add") { BudgetListView() }
                        .font(.caption)
                }
                .padding(.vertical, 4)
            } else {
                ForEach(entries, id: \.id) { entry in
                    NavigationLink(destination: BudgetCategoryDetailView(
                        categoryId: entry.categoryId,
                        periodId: entry.periodId
                    )) {
                        entryRow(entry, isExpense: isExpense)
                    }
                }
            }
        } header: {
            Text(title)
        }
    }

    @ViewBuilder
    private func entryRow(_ entry: BudgetData, isExpense: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(vm.categoryList.evalPath.readyValue?[entry.categoryId] ?? "(unknown category)")
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(entry.flow.formatted(by: baseFormatter) + entry.frequency.suffix)
                    .font(.subheadline)
                    .foregroundStyle(isExpense ? pref.theme.expenseColor : pref.theme.incomeColor)
            }
            if !entry.active {
                Text("Inactive")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Empty / loading states

    @ViewBuilder
    private var noPeriods: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("No budget periods yet", systemImage: "target")
                .font(.headline)
            Text("A budget assigns an amount and frequency to a category " +
                 "for a period such as a year (2026) or a month (2026-10).")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                NavigationLink("Set up budget") { BudgetPeriodListView() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                NavigationLink("Budget entries") { BudgetListView() }
                    .font(.caption)
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var loading: some View {
        HStack {
            ProgressView()
            Text("Loading budgets...")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    // MARK: - Helpers

    private var baseFormatter: CurrencyFormatter? {
        guard let baseId = vm.infotableList.baseCurrencyId.readyValue else { return nil }
        return vm.currencyList.info.readyValue?[baseId]?.formatter
    }
}

#Preview {
    MMEXPreview.tab("Budget") { pref, vm in
        BudgetView()
    }
}
