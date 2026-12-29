//
//  BudgetOverviewCard.swift
//  MMEX
//
//  PR-UI1: compact Budget entry card on the Overview dashboard.
//  Shows configuration-level state only (periods exist / not yet set up).
//  It never displays calculated budget figures: those require the
//  Desktop-compatible BudgetCalculator and live inside BudgetView.
//

import SwiftUI

struct BudgetOverviewCard: View {
    @EnvironmentObject var pref: Preference
    @EnvironmentObject var vm: ViewModel

    private var periodCount: Int? {
        vm.budgetPeriodList.data.readyValue?.count
    }

    var body: some View {
        NavigationLink(destination: BudgetView()) {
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
    }

    private var statusText: String {
        switch vm.budgetPeriodList.state {
        case .idle, .loading:
            return "Loading..."
        case .error:
            return "Tap to open budgets"
        case .ready:
            if let periodCount, periodCount > 0 {
                return periodCount == 1
                    ? "1 budget period"
                    : "\(periodCount) budget periods"
            }
            return "Not set up yet — tap to set up"
        }
    }
}

#Preview {
    MMEXPreview.tab("Overview") { pref, vm in
        ScrollView {
            BudgetOverviewCard()
        }
    }
}
