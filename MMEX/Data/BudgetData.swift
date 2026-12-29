//
//  BudgetData.swift
//  MMEX
//
//  2024-09-26: Created by George Ef (george.a.ef@gmail.com)
//

import Foundation
import SQLite

enum BudgetFrequency: String, ChoiceProtocol {
    case none       = "None"
    case weekly     = "Weekly"
    case biweekly   = "Fortnightly"
    case monthly    = "Monthly"
    case bimonthly  = "Every 2 Months"
    case quarterly  = "Quarterly"
    case halfyearly = "Half-Yearly"
    case yearly     = "Yearly"
    case daily      = "Daily"
    static let defaultValue = Self.none

    var timesPerYear: Int {
        switch self {
        case .none       : 0
        case .weekly     : 52
        case .biweekly   : 26
        case .monthly    : 12
        case .bimonthly  : 6
        case .quarterly  : 4
        case .halfyearly : 2
        case .yearly     : 1
        case .daily      : 365
        }
    }
    
    var suffix: String {
        switch self {
        case .none       : " (N/A)"
        case .weekly     : " / week"
        case .biweekly   : " / 2 weeks"
        case .monthly    : " / month"
        case .bimonthly  : " / 2 months"
        case .quarterly  : " / 3 months"
        case .halfyearly : " / 6 months"
        case .yearly     : " / year"
        case .daily      : " / day"
        }
    }
}

// PR6.1: value equality lets BudgetViewModel.applyConfiguration detect
// unchanged configuration (repository reloads create new instances with
// equal values) and skip a redundant recalculation.
struct BudgetData: DataProtocol, Equatable {
    var id         : DataId          = .void
    var periodId   : DataId          = .void
    var categoryId : DataId          = .void
    var frequency  : BudgetFrequency = .defaultValue
    var flow       : Double          = 0.0
    var notes      : String          = ""
    var active     : Bool            = false
}

extension BudgetData {
    /// MMEX native sign semantics (Desktop BudgetEntryDialog): expense budget
    /// AMOUNT is stored negative; income budget AMOUNT is stored positive.
    var isExpenseFlow: Bool { flow < 0 }

    /// Form presentation helper: the user always enters a positive magnitude.
    /// Applies native sign semantics on save (expense => negative, income => positive).
    /// A zero magnitude stays zero, so the zero-amount / PERIOD None behavior is unchanged.
    mutating func setFlowMagnitude(_ magnitude: Double, isExpense: Bool) {
        flow = isExpense ? -abs(magnitude) : abs(magnitude)
    }

    /// Keeps the entry's existing sign, replacing only the magnitude.
    mutating func setFlowMagnitude(_ magnitude: Double) {
        setFlowMagnitude(magnitude, isExpense: isExpenseFlow)
    }
}

extension BudgetData {
    static let dataName = ("Budget", "Budgets")

    func shortDesc() -> String {
        "#\(self.id.value)"
    }

    mutating func copy() {
        id = .void
    }

    mutating func resolveConstraint(conflictingWith existing: BudgetData? = nil) -> Bool {
        /// TODO column level
        return false
    }
}

extension BudgetData {
    static let sampleData: [BudgetData] = [
        BudgetData(
            id: 1, periodId: 2, categoryId: 8, frequency: .monthly,
            flow: -450, notes: "Groceries", active: true
        ),
        BudgetData(
            id: 2, periodId: 2, categoryId: 5, frequency: .monthly,
            flow: -180, notes: "Utilities", active: true
        ),
    ]
}
