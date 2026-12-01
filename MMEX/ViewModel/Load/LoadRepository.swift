//
//  LoadRepository.swift
//  MMEX
//
//  2024-10-19: Created by George Ef (george.a.ef@gmail.com)
//

import SwiftUI
import SQLite
import Combine

extension ViewModel {
    func load<RepositoryLoadType: LoadFetchProtocol>(
        _ pref: Preference,
        keyPath: ReferenceWritableKeyPath<ViewModel, RepositoryLoadType>
    ) async -> Bool {
        guard self[keyPath: keyPath].state.loading() else {
            return self[keyPath: keyPath].state == .ready
        }
        let loadName = self[keyPath: keyPath].loadName
        let revision = cacheRevision
        //log.trace("DEBUG: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        let value = await self[keyPath: keyPath].fetchValue(pref, self.db)
        guard revision == cacheRevision else { return false }
        if let value {
            self[keyPath: keyPath].value = value
        }
        let ok = value != nil
        self[keyPath: keyPath].state.loaded(ok: ok)
        if ok {
            log.info("INFO: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        } else {
            log.error("ERROR: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        }
        return ok
    }

    func load<RepositoryLoadType: LoadEvalProtocol>(
        _ pref: Preference,
        keyPath: ReferenceWritableKeyPath<ViewModel, RepositoryLoadType>
    ) async -> Bool {
        guard self[keyPath: keyPath].state.loading() else {
            return self[keyPath: keyPath].state == .ready
        }
        let loadName = self[keyPath: keyPath].loadName
        let revision = cacheRevision
        //log.trace("DEBUG: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        let value = await self[keyPath: keyPath].evalValue(pref, self)
        guard revision == cacheRevision else { return false }
        if let value {
            self[keyPath: keyPath].value = value
        }
        let ok = value != nil
        self[keyPath: keyPath].state.loaded(ok: ok)
        if ok {
            log.info("INFO: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        } else {
            log.error("ERROR: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        }
        return ok
    }

    func load<RepositoryLoadType: LoadFetchProtocol>(
        _ pref: Preference,
        _ taskGroup: inout TaskGroup<Bool>,
        keyPath: ReferenceWritableKeyPath<ViewModel, RepositoryLoadType>
    ) -> Bool {
        guard self[keyPath: keyPath].state.loading() else {
            return self[keyPath: keyPath].state == .ready
        }
        let loadName = self[keyPath: keyPath].loadName
        let revision = cacheRevision
        //log.trace("DEBUG: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        taskGroup.addTask(priority: .background) {
            let value = await self[keyPath: keyPath].fetchValue(pref, self.db)
            let result: Bool? = await MainActor.run {
                guard revision == self.cacheRevision else { return nil }
                if let value {
                    self[keyPath: keyPath].value = value
                }
                self[keyPath: keyPath].state.loaded(ok: value != nil)
                return value != nil
            }
            guard let ok = result else { return false }
            if ok {
                log.info("INFO: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
            } else {
                log.error("ERROR: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
            }
            return ok
        }
        return true
    }

    func load<RepositoryLoadType: LoadEvalProtocol>(
        _ pref: Preference,
        _ taskGroup: inout TaskGroup<Bool>,
        keyPath: ReferenceWritableKeyPath<ViewModel, RepositoryLoadType>
    ) -> Bool {
        guard self[keyPath: keyPath].state.loading() else {
            return self[keyPath: keyPath].state == .ready
        }
        let loadName = self[keyPath: keyPath].loadName
        let revision = cacheRevision
        //log.trace("DEBUG: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
        taskGroup.addTask(priority: .background) {
            let value = await self[keyPath: keyPath].evalValue(pref, self)
            let result: Bool? = await MainActor.run {
                guard revision == self.cacheRevision else { return nil }
                if let value {
                    self[keyPath: keyPath].value = value
                }
                self[keyPath: keyPath].state.loaded(ok: value != nil)
                return value != nil
            }
            guard let ok = result else { return false }
            if ok {
                log.info("INFO: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
            } else {
                log.error("ERROR: ViewModel.load(\(loadName), main=\(Thread.isMainThread))")
            }
            return ok
        }
        return true
    }

    func taskGroupOk(_ taskGroup: TaskGroup<Bool>, _ ok: Bool = true) async -> Bool {
        var ok = ok
        for await taskOk in taskGroup {
            if !taskOk { ok = false }
        }
        return ok
    }
}
