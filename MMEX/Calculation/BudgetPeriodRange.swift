//
//  BudgetPeriodRange.swift
//  MMEX
//
//  PR3: Pure period resolution for the Budget Calculator.
//  No database access, no SwiftUI: deterministic functions only.
//
//  Desktop reference:
//  - src/panel/BudgetPanel.cpp:344-368  (year window Jan 1 .. Dec 31 23:59:59.999;
//    month window via SetBudgetMonth; end-of-day extension)
//  - src/report/budget.cpp:60-75       (SetBudgetMonth: start = month first day,
//    end = +1 month - 1 day; strict `yyyy-MM` name format)
//

import Foundation

/// Inclusive calendar window for a canonical MMEX budget period name.
///
/// Supported names (Desktop canonical format only):
/// - `yyyy`     — calendar year
/// - `yyyy-MM`  — calendar month (MM in 01...12)
///
/// Anything else (e.g. `yyyy-MM-dd`, quarter names, empty strings) is rejected
/// by `parse(name:)` and must surface as an unsupported period.
struct BudgetPeriodRange: Equatable {
    /// True for `yyyy-MM` names (Desktop: `m_is_monthly = name.length() > 5`).
    let isMonthly: Bool
    /// First included calendar day, `yyyy-MM-dd` (inclusive, 00:00:00).
    let startDate: String
    /// Last included calendar day, `yyyy-MM-dd` (inclusive, up to 23:59:59.999).
    let endDate: String

    /// First day AFTER the window (`endDate` + 1 day), `yyyy-MM-dd`.
    ///
    /// PR6.2: enables half-open SQL date windows —
    /// `TRANSDATE >= startDate AND TRANSDATE < endDateExcluding` — which is
    /// exactly equivalent to the inclusive `contains(dateString:)` window for
    /// zero-padded ISO-8601 date strings (lexicographic comparison is
    /// chronological; a full-day timestamp like `2025-03-31T23:59:59` is
    /// `< 2025-04-01`).
    var endDateExcluding: String {
        guard let year = Int(startDate.prefix(4)) else { return endDate }
        if isMonthly {
            guard let month = Int(startDate.dropFirst(5).prefix(2)) else {
                return endDate
            }
            if month < 12 {
                return String(format: "%04d-%02d-01", year, month + 1)
            }
            return String(format: "%04d-01-01", year + 1)
        }
        return String(format: "%04d-01-01", year + 1)
    }

    // MARK: - Parsing

    private static let yearPattern = "^([0-9]{4})$"
    private static let monthPattern = "^([0-9]{4})-([0-9]{2})$"
    private static let dayPattern = "^([0-9]{4})-([0-9]{2})-([0-9]{2})$"

    /// Matches the whole string against an anchored pattern; returns capture groups.
    private static func match(_ string: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(string.startIndex..., in: string)
        guard let match = regex.firstMatch(in: string, range: range),
              match.numberOfRanges >= 2 else { return nil }
        var groups: [String] = []
        for index in 1..<match.numberOfRanges {
            guard let groupRange = Range(match.range(at: index), in: string) else {
                return nil
            }
            groups.append(String(string[groupRange]))
        }
        return groups
    }

    /// Parses a canonical Desktop budget period name.
    /// Returns nil for any unsupported format; callers must not guess.
    static func parse(name: String) -> BudgetPeriodRange? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let groups = Self.match(trimmed, pattern: Self.yearPattern) {
            let year = Int(groups[0]) ?? 0
            return BudgetPeriodRange(
                isMonthly: false,
                startDate: String(format: "%04d-01-01", year),
                endDate: String(format: "%04d-12-31", year)
            )
        }
        if let groups = Self.match(trimmed, pattern: Self.monthPattern) {
            let year = Int(groups[0]) ?? 0
            let month = Int(groups[1]) ?? 0
            guard (1...12).contains(month) else { return nil }
            let lastDay = daysInMonth(year: year, month: month)
            return BudgetPeriodRange(
                isMonthly: true,
                startDate: String(format: "%04d-%02d-01", year, month),
                endDate: String(format: "%04d-%02d-%02d", year, month, lastDay)
            )
        }
        return nil
    }

    /// Days in a Gregorian month (leap-year aware). Pure.
    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let isLeap = (year % 4 == 0) && (year % 100 != 0 || year % 400 == 0)
            return isLeap ? 29 : 28
        default: return 0
        }
    }

    // MARK: - Containment

    /// True when a transaction date string falls inside the inclusive window.
    ///
    /// Comparison is date-granular and lexicographic on normalized
    /// `yyyy-MM-dd` prefixes, which is exact for ISO-style dates and matches
    /// Desktop's day-resolution window (start of day .. 23:59:59.999).
    /// Unparseable / empty dates are excluded (Desktop's SQL range filter
    /// also excludes them).
    func contains(dateString: String) -> Bool {
        guard let day = Self.dayPrefix(dateString) else { return false }
        return day >= startDate && day <= endDate
    }

    /// Normalizes a transaction timestamp to its `yyyy-MM-dd` prefix.
    /// Accepts `yyyy-MM-dd`, `yyyy-MM-dd HH:mm:ss`, and `yyyy-MM-dd'T'HH:mm:ss`.
    static func dayPrefix(_ dateString: String) -> String? {
        let trimmed = dateString.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 10 else { return nil }
        let day = String(trimmed.prefix(10))
        guard Self.match(day, pattern: Self.dayPattern) != nil else {
            return nil
        }
        return day
    }
}

// MARK: - Planned amount math (pure)

/// Desktop-compatible planned-amount calculation.
///
/// Desktop reference:
/// - src/panel/BudgetPanel.cpp:520-534 `BudgetPanel::getEstimate`:
///   `m_is_monthly ? amount * freq.times_per_month() : amount * freq.times_per_year()`
/// - src/data/_DataEnum.h:253-258: `times_per_month() = double(times_per_year) / 12.0`
///
/// Arithmetic order is preserved deliberately (`flow * (timesPerYear / 12.0)`)
/// so iOS matches Desktop's floating-point results bit-for-bit.
enum BudgetPlannedAmount {
    /// Planned amount for one budget entry in the given view.
    /// - Parameters:
    ///   - flow: native signed budget AMOUNT (expense negative, income positive).
    ///   - frequency: entry frequency; multipliers live on `BudgetFrequency.timesPerYear`.
    ///   - isMonthlyView: true for `yyyy-MM` period names.
    static func compute(flow: Double, timesPerYear: Int, isMonthlyView: Bool) -> Double {
        if isMonthlyView {
            return flow * (Double(timesPerYear) / 12.0)
        }
        return flow * Double(timesPerYear)
    }
}
