//
//  BudgetProgressSection.swift
//  MMEX
//
//  PR-UI1: reduced to a lightweight pointer into the full Budget page.
//
//  The previous prototype calculation (planned/actual math in
//  InsightsViewModel) was removed: it is not Desktop-compatible and must
//  not be presented as real budget figures. Planned/actual progress will be
//  rendered inside BudgetView once the Desktop-compatible BudgetCalculator
//  (Phase 0 PR3/PR4) is wired up.
//

import SwiftUI

struct BudgetProgressSection: View {
    @EnvironmentObject var pref: Preference
    @EnvironmentObject var vm: ViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "target")
                    .foregroundStyle(.secondary)
                Text(vm.budgetPeriodList.data.readyValue?.isEmpty == false
                     ? "Budget entries are managed in the Budget page."
                     : "No budget set up yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Text("Planned vs. actual progress is not available in this build; " +
                 "it will appear here once the Desktop-compatible budget engine lands.")
                .font(.caption2)
                .foregroundStyle(.secondary)
            HStack {
                NavigationLink(destination: BudgetView()) {
                    Label("Open Budget", systemImage: "chart.pie")
                        .font(.subheadline)
                }
                Spacer()
            }
        }
        .padding(.vertical, 8)
    }
}
