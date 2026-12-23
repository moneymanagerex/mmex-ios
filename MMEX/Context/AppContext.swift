//
//  AppContext.swift
//  MMEX
//
//  Created by Lisheng Guan on 2026/6/22.
//

import SwiftUI
import Combine

enum DateRangePreset: String, ChoiceProtocol {
    case today     = "Today"
    case thisWeek  = "This Week"
    case thisMonth = "This Month"
    case thisYear  = "This Year"
    case all       = "All"
    case custom    = "Custom"
    static let defaultValue = Self.thisMonth
}

class AppContext: ObservableObject {
    static let shared = AppContext()

    @StoredPreference(key: "app.selectedAccountId", wrappedValue: .void) private var _selectedAccountId: DataId
    @StoredPreference(key: "app.dateRangePreset", wrappedValue: .thisMonth) private var _dateRangePreset: DateRangePreset
    @StoredPreference(key: "app.customStartDate", wrappedValue: "") private var _customStartDate: String
    @StoredPreference(key: "app.customEndDate", wrappedValue: "") private var _customEndDate: String
    @StoredPreference(key: "app.dateRangeOffset", wrappedValue: 0) private var _dateRangeOffset: Int

    var selectedAccountId: DataId {
        get { _selectedAccountId }
        set {
            if _selectedAccountId != newValue {
                _selectedAccountId = newValue
                objectWillChange.send()
            }
        }
    }

    var dateRangePreset: DateRangePreset {
        get { _dateRangePreset }
        set {
            if _dateRangePreset != newValue {
                _dateRangePreset = newValue
                _dateRangeOffset = 0
                objectWillChange.send()
            }
        }
    }

    var dateRangeOffset: Int {
        get { _dateRangeOffset }
        set {
            guard _dateRangeOffset != newValue else { return }
            _dateRangeOffset = newValue
            objectWillChange.send()
        }
    }

    var customStartDate: String {
        get { _customStartDate }
        set {
            if _customStartDate != newValue {
                _customStartDate = newValue
                objectWillChange.send()
            }
        }
    }

    var customEndDate: String {
        get { _customEndDate }
        set {
            if _customEndDate != newValue {
                _customEndDate = newValue
                objectWillChange.send()
            }
        }
    }

    var effectiveStartDate: Date? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        switch dateRangePreset {
        case .today:
            return calendar.date(byAdding: .day, value: dateRangeOffset, to: today)
        case .thisWeek:
            guard let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start else { return nil }
            return calendar.date(byAdding: .weekOfYear, value: dateRangeOffset, to: weekStart)
        case .thisMonth:
            guard let monthStart = calendar.dateInterval(of: .month, for: today)?.start else { return nil }
            return calendar.date(byAdding: .month, value: dateRangeOffset, to: monthStart)
        case .thisYear:
            guard let yearStart = calendar.dateInterval(of: .year, for: today)?.start else { return nil }
            return calendar.date(byAdding: .year, value: dateRangeOffset, to: yearStart)
        case .all:        return nil
        case .custom:     return DateString(customStartDate).optDate
        }
    }

    var effectiveEndDate: Date? {
        guard let start = effectiveStartDate else {
            return dateRangePreset == .custom ? DateString(customEndDate).optDate : nil
        }
        let calendar = Calendar.current
        switch dateRangePreset {
        case .today: return start
        case .thisWeek:
            let weekEnd = calendar.date(byAdding: .day, value: 6, to: start) ?? start
            return min(weekEnd, Date())
        case .thisMonth:
            let nextMonth = calendar.date(byAdding: .month, value: 1, to: start) ?? start
            let monthEnd = calendar.date(byAdding: .day, value: -1, to: nextMonth) ?? start
            return min(monthEnd, Date())
        case .thisYear:
            let nextYear = calendar.date(byAdding: .year, value: 1, to: start) ?? start
            let yearEnd = calendar.date(byAdding: .day, value: -1, to: nextYear) ?? start
            return min(yearEnd, Date())
        case .all:        return nil
        case .custom:     return DateString(customEndDate).optDate
        }
    }

    func selectDateRange(_ preset: DateRangePreset) {
        dateRangeOffset = 0
        dateRangePreset = preset
    }

    func canStepDateRange(by offset: Int) -> Bool {
        guard dateRangePreset != .all,
              let currentStart = effectiveStartDate,
              let currentEnd = effectiveEndDate else { return false }
        if dateRangePreset != .custom {
            return dateRangeOffset + offset <= 0
        }
        let calendar = Calendar.current
        let span = max(1, (calendar.dateComponents([.day], from: currentStart, to: currentEnd).day ?? 0) + 1)
        guard let nextStart = calendar.date(byAdding: .day, value: offset * span, to: currentStart) else { return false }
        guard let nextEnd = calendar.date(byAdding: .day, value: offset * span, to: currentEnd) else { return false }
        let today = calendar.startOfDay(for: Date())
        return nextStart <= today && nextEnd <= today
    }

    func stepDateRange(by offset: Int) {
        guard canStepDateRange(by: offset) else { return }
        if dateRangePreset != .custom {
            dateRangeOffset += offset
            return
        }
        guard let start = effectiveStartDate, let end = effectiveEndDate else { return }
        let calendar = Calendar.current
        let span = max(1, (calendar.dateComponents([.day], from: start, to: end).day ?? 0) + 1)
        guard let newStart = calendar.date(byAdding: .day, value: offset * span, to: start),
              let newEnd = calendar.date(byAdding: .day, value: offset * span, to: end) else { return }
        customStartDate = DateString(newStart).string
        customEndDate = DateString(newEnd).string
    }

    var isAllAccounts: Bool { selectedAccountId.isVoid }

    var previousPeriodStart: Date? {
        guard let start = effectiveStartDate else { return nil }
        if dateRangePreset == .custom, let end = effectiveEndDate {
            let days = (Calendar.current.dateComponents([.day], from: start, to: end).day ?? 0) + 1
            return Calendar.current.date(byAdding: .day, value: -max(days, 1), to: start)
        }
        switch dateRangePreset {
        case .today:
            return Calendar.current.date(byAdding: .day, value: -1, to: start)
        case .thisWeek:
            return Calendar.current.date(byAdding: .weekOfYear, value: -1, to: start)
        case .thisMonth:
            return Calendar.current.date(byAdding: .month, value: -1, to: start)
        case .thisYear:
            return Calendar.current.date(byAdding: .year, value: -1, to: start)
        default:
            return nil
        }
    }

    var previousPeriodEnd: Date? {
        guard let start = effectiveStartDate else { return nil }
        return Calendar.current.date(byAdding: .day, value: -1, to: start)
    }
}
