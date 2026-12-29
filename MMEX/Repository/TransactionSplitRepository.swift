//
//  TransactionSplitRepository.swift
//  MMEX
//
//  Created 2024-09-25 by George Ef (george.a.ef@gmail.com)
//

import Foundation
import SQLite

struct TransactionSplitRepository: RepositoryProtocol {
    typealias RepositoryData = TransactionSplitData

    let db: Connection

    static let repositoryName = "SPLITTRANSACTIONS_V1"
    static let table = SQLite.Table(repositoryName)

    // column           | type    | other
    // -----------------+---------+------
    // SPLITTRANSID     | INTEGER | PRIMARY KEY
    // TRANSID          | INTEGER | NOT NULL
    // CATEGID          | INTEGER |
    // SPLITTRANSAMOUNT | NUMERIC |
    // NOTES            | TEXT    |

    // column expressions
    static let col_id      = SQLite.Expression<Int64>("SPLITTRANSID")
    static let col_transId = SQLite.Expression<Int64>("TRANSID")
    static let col_categId = SQLite.Expression<Int64?>("CATEGID")
    static let col_amount  = SQLite.Expression<Double?>("SPLITTRANSAMOUNT")
    static let col_notes   = SQLite.Expression<String?>("NOTES")

    // cast NUMERIC to REAL
    static let cast_amount = cast(col_amount) as SQLite.Expression<Double?>

    static func selectData(from table: SQLite.Table) -> SQLite.Table {
        return table.select(
            col_id,
            col_transId,
            col_categId,
            cast_amount,
            col_notes
        )
    }

    static func fetchData(_ row: SQLite.Row) -> TransactionSplitData {
        return TransactionSplitData(
            id      : DataId(row[col_id]),
            transId : DataId(row[col_transId]),
            categId : DataId(row[col_categId] ?? -1),
            amount  : row[cast_amount] ?? 0,
            notes   : row[col_notes] ?? ""
        )
    }

    static func itemSetters(_ data: TransactionSplitData) -> [SQLite.Setter] {
        return [
            col_transId <- Int64(data.transId),
            col_categId <- Int64(data.categId),
            col_amount  <- data.amount,
            col_notes   <- data.notes
        ]
    }

    static func filterDeps(_ table: SQLite.Table) -> SQLite.Table {
        typealias GL = TagLinkRepository
        let cond = "EXISTS (" + (GL.table.select(1).where(
            GL.table[GL.col_refType] == RefType.transactionSplit.rawValue &&
            GL.table[GL.col_refId] == Self.table[Self.col_id]
        ) ).expression.description + ")"
        return table.filter(SQLite.Expression<Bool>(literal: cond))
    }
}

extension TransactionSplitRepository {
    // load all splits
    func load() -> [TransactionSplitData]? {
        return select(from: Self.table
            .order(Self.col_transId, Self.col_id)
        )
    }

    // load splits of a transaction
    func load(forTransactionId transId: DataId) -> [TransactionSplitData]? {
        return select(from: Self.table
            .filter(Self.col_transId == Int64(transId))
            .order(Self.col_id)
        )
    }
    func load(for trans: TransactionData) -> [TransactionSplitData]? {
        return load(forTransactionId: trans.id)
    }

    /// PR6.2: load split rows whose TRANSID is in `transIds`.
    ///
    /// The id list is embedded as integer literals (ids come from the
    /// database, so there is no injection risk) in bounded chunks to stay far
    /// below SQLite's host-parameter limit — this avoids per-transaction N+1
    /// queries while keeping the SQL small. Each chunk is a single query that
    /// can use IDX_SPLITTRANSACTIONS_TRANSID.
    static let transIdLoadChunkSize = 500

    func load(transIds: [Int64]) -> [TransactionSplitData]? {
        guard !transIds.isEmpty else { return [] }
        var result: [TransactionSplitData] = []
        var offset = 0
        while offset < transIds.count {
            let upper = Swift.min(offset + Self.transIdLoadChunkSize, transIds.count)
            let idList = transIds[offset..<upper].map(String.init).joined(separator: ", ")
            guard let chunk: [TransactionSplitData] = select(
                from: Self.table.filter(
                    SQLite.Expression<Bool>(literal: "TRANSID IN (\(idList))")
                )
            ) else { return nil }
            result.append(contentsOf: chunk)
            offset = upper
        }
        return result
    }


    func delete(_ trans: TransactionData) -> Bool {
        let splits = load(for: trans)
        guard let splits else { return false }
        var success = true
        splits.forEach { split in
            success = success && delete(split)
        }
        return success
    }

    // FIXME: delete all old splits for the given transaction and then re-create all splits
    func update(_ trans: inout TransactionData) -> Bool {
        let splits = load(for: trans)
        guard let splits else { return false }
        var success = true

        // TODO: distintish to add/update/delete
        splits.forEach { split in
            success = success && delete(split)
        }

        for i in trans.splits.indices {
            trans.splits[i].transId = trans.id
            success = success && insert(&trans.splits[i])
        }
        return success
    }
}
