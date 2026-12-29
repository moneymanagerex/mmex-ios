//
//  InsightsViewModel+Extended.swift
//  MMEX
//
//  Created by Lisheng Guan on 2026/10/21.
//

import Foundation
import SwiftUI

// MARK: - Forecast Models

struct CashFlowForecastDay: Identifiable {
    var id: Date { date }
    let date: Date
    let inflow: Double
    let outflow: Double
    var net: Double { inflow - outflow }
}

struct CashFlowForecastItem: Identifiable {
    let id: String
    let scheduledId: DataId
    let date: Date
    let amount: Double
    let isInflow: Bool
    let payeeName: String
    let categoryPath: String
}

struct CashFlowForecastSummary {
    let windowStart: Date
    let windowEnd: Date
    let days: [CashFlowForecastDay]
    let items: [CashFlowForecastItem]
    let totalInflow: Double
    let totalOutflow: Double
    let startingBalance: Double
    var netChange: Double { totalInflow - totalOutflow }
    var projectedBalance: Double { startingBalance + netChange }
}

// MARK: - Forecast Extension

@MainActor
extension InsightsViewModel {
    func loadForecast(from appModel: ViewModel, days: Int = 30, accountId: DataId? = nil) {
        guard
            let scheduledData = appModel.scheduledList.data.readyValue,
            let scheduledOrder = appModel.scheduledList.order.readyValue,
            let accountData = appModel.accountList.data.readyValue,
            let payeeData = appModel.payeeList.data.readyValue,
            let categoryPath = appModel.categoryList.evalPath.readyValue,
            let db = appModel.db
        else { self.forecastSummary = nil; return }

        self.forecastIsLoading = true

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let windowStart = today
        let windowEnd = calendar.date(byAdding: .day, value: days, to: today)!

        let filterAccountId: DataId? = (accountId?.isVoid ?? true) ? nil : accountId
        var scheduled: [ScheduledData] = []
        for id in scheduledOrder {
            guard let s = scheduledData[id], s.status != .void else { continue }
            if let acc = filterAccountId,
               s.accountId != acc && s.toAccountId != acc { continue }
            scheduled.append(s)
        }

        let flow = AccountRepository(db)?.dictFlowByStatus(
            from: AccountRepository.table,
            supDate: DateString(today).string + "z"
        ) ?? [:]
        let startingBalance: Double = {
            let accounts = filterAccountId.flatMap { accountData[$0].map { [$0] } }
                ?? accountData.values.filter { $0.status == .open }
            return accounts.reduce(0.0) { sum, acc in
                let f = flow[acc.id]?.values.reduce(0.0) { $0 + $1.inflow - $1.outflow } ?? 0
                return sum + acc.initialBal + f
            }
        }()

        var items: [CashFlowForecastItem] = []
        for s in scheduled {
            let isTransfer = s.transCode == .transfer
            let payeeName = isTransfer
                ? "\(accountData[s.accountId]?.name ?? "Account") → \(accountData[s.toAccountId]?.name ?? "Account")"
                : (payeeData[s.payeeId]?.name ?? "(unknown)")
            let catPath = categoryPath[s.categId] ?? ""
            for date in Self.forecastOccurrences(of: s, from: windowStart, to: windowEnd) {
                if isTransfer {
                    // A transfer is an outflow in its source account and an
                    // inflow in its target account. Keep both sides in the
                    // all-account forecast so they cancel in the total.
                    if filterAccountId == nil || filterAccountId == s.accountId {
                        items.append(CashFlowForecastItem(
                            id: "\(s.id.value)-\(Int(date.timeIntervalSince1970))-out",
                            scheduledId: s.id, date: date, amount: s.transAmount,
                            isInflow: false, payeeName: payeeName, categoryPath: catPath
                        ))
                    }
                    if filterAccountId == nil || filterAccountId == s.toAccountId {
                        items.append(CashFlowForecastItem(
                            id: "\(s.id.value)-\(Int(date.timeIntervalSince1970))-in",
                            scheduledId: s.id, date: date,
                            amount: s.toTransAmount > 0 ? s.toTransAmount : s.transAmount,
                            isInflow: true, payeeName: payeeName, categoryPath: catPath
                        ))
                    }
                } else {
                    items.append(CashFlowForecastItem(
                        id: "\(s.id.value)-\(Int(date.timeIntervalSince1970))",
                        scheduledId: s.id, date: date, amount: s.transAmount,
                        isInflow: s.transCode == .deposit,
                        payeeName: payeeName, categoryPath: catPath
                    ))
                }
            }
        }
        items.sort { $0.date < $1.date }

        var daysMap: [Date: (Double, Double)] = [:]
        for i in 0...days {
            let d = calendar.date(byAdding: .day, value: i, to: windowStart)!
            daysMap[calendar.startOfDay(for: d)] = (0, 0)
        }
        for item in items {
            let key = calendar.startOfDay(for: item.date)
            var v = daysMap[key] ?? (0, 0)
            if item.isInflow { v.0 += item.amount } else { v.1 += item.amount }
            daysMap[key] = v
        }
        let dailyPoints = daysMap.keys.sorted().map { key -> CashFlowForecastDay in
            let v = daysMap[key]!
            return CashFlowForecastDay(date: key, inflow: v.0, outflow: v.1)
        }

        self.forecastSummary = CashFlowForecastSummary(
            windowStart: windowStart, windowEnd: windowEnd,
            days: dailyPoints, items: items,
            totalInflow: dailyPoints.reduce(0.0) { $0 + $1.inflow },
            totalOutflow: dailyPoints.reduce(0.0) { $0 + $1.outflow },
            startingBalance: startingBalance
        )
        self.forecastIsLoading = false
    }

    /// 在 [start, end] 内展开 scheduled 的发生日
    /// `repeatNum` 语义为"剩余次数"（见 `markAsPaid` 的递减），`.times` 需逐次递减
    private static func forecastOccurrences(
        of scheduled: ScheduledData, from start: Date, to end: Date
    ) -> [Date] {
        var result: [Date] = []
        guard let dueDate = scheduled.dueDate.optDate else { return result }

        guard var typeNum = scheduled.repeatTypeNum else {
            if dueDate >= start && dueDate <= end { result.append(dueDate) }
            return result
        }

        var current = dueDate
        var iterations = 0
        let maxIterations = 1000

        while iterations < maxIterations {
            iterations += 1
            if current >= start && current <= end { result.append(current) }
            if current > end { break }
            guard let next = typeNum.nextDate(current) else { break }
            current = next
            if case .times(let t, let remaining) = typeNum {
                if let dec = remaining.dec { typeNum = .times(t, dec) } else { break }
            }
        }
        return result
    }
}
