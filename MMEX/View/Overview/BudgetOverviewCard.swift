//
//  BudgetOverviewCard.swift
//  MMEX
//
//  Budget v1: compact Budget entry card on the Overview dashboard.
//  Shows a real summary from the production BudgetCalculator (via the shared
//  `BudgetCalculating` seam) when budget data exists, and a setup prompt
//  otherwise. The card owns one BudgetViewModel and hands it to BudgetView,
//  so opening the budget page never triggers a duplicate independent
//  calculation, and CRUD refreshes update both surfaces.
//

import SwiftUI

struct BudgetOverviewCard: View {
    @EnvironmentObject var pref: Preference
    @EnvironmentObject var vm: ViewModel

    @StateObject private var viewModel = BudgetViewModel()

    /// Test/preview injection; `nil` wires the production calculator against
    /// the app's shared DB connection.
    private let calculatorOverride: (any BudgetCalculating)?

    init(calculator: (any BudgetCalculating)? = nil) {
        self.calculatorOverride = calculator
    }

    var body: some View {
        NavigationLink(destination: BudgetView(budgetViewModel: viewModel)) {
            HStack(spacing: 12) {
                Image(systemName: "target")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.accentColor.opacity(0.85)))

                VStack(alignment: .leading, spacing: 2) {
                    Text("Budget")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.systemBackground))
                    .shadow(color: Color.black.opacity(0.06), radius: 8, x: 0, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.gray.opacity(0.1), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .task {
            // Production wiring: reuse the app's shared DB connection.
            viewModel.attachCalculator(db: vm.db, override: calculatorOverride)
            if viewModel.periods.isEmpty { viewModel.sync(with: vm) }
        }
        .onChange(of: vm.budgetPeriodList.state) { _, state in
            // Overview already loads budgetPeriodList; reuse it instead of
            // reloading the same database data here.
            if state == .ready { viewModel.sync(with: vm) }
        }
    }

    private var statusText: String {
        // Real calculated summary when available; never show figures for
        // unavailable/unsupported/failed states.
        switch viewModel.calculationAvailability {
        case .ready(let calculation):
            if calculation.expense.plannedMagnitude > 0 || calculation.expense.actualMagnitude > 0 {
                let remaining = calculation.expense.remainingMagnitude
                let suffix = remaining < 0 ? " (over budget)" : ""
                return "\(calculation.periodName): budgeted " +
                    format(calculation.expense.plannedMagnitude) +
                    " · spent " + format(calculation.expense.actualMagnitude) + suffix
            }
            if calculation.income.plannedMagnitude > 0 || calculation.income.actualMagnitude > 0 {
                return "\(calculation.periodName): income planned " +
                    format(calculation.income.plannedMagnitude) +
                    " · received " + format(calculation.income.actualMagnitude)
            }
            return "\(calculation.periodName): no budget activity yet"
        case .unsupported, .failed:
            return "Budget needs attention — tap to review"
        case .noData, .unavailable, .loading:
            switch vm.budgetPeriodList.state {
            case .idle, .loading:
                return "Loading..."
            case .error:
                return "Tap to open budgets"
            case .ready:
                if vm.budgetPeriodList.data.readyValue?.isEmpty != false {
                    return "Not set up yet — tap to set up"
                }
                return "Tap to view budget progress"
            }
        }
    }

    private func format(_ value: Double) -> String {
        guard let baseId = vm.infotableList.baseCurrencyId.readyValue,
              let formatter = vm.currencyList.info.readyValue?[baseId]?.formatter
        else { return String(format: "%.2f", value) }
        return value.formatted(by: formatter)
    }
}

#Preview {
    MMEXPreview.tab("Overview") { pref, vm in
        ScrollView {
            BudgetOverviewCard()
        }
    }
}