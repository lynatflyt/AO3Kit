import Foundation

/// In-memory TTL cache with in-flight request deduplication for AO3 tag autocomplete queries.
internal actor AO3AutocompleteCache {
    static let shared = AO3AutocompleteCache()

    private struct Entry {
        let results: [String]
        let storedAt: Date
    }

    private let ttl: TimeInterval
    private let maxEntries: Int
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<[String], Error>] = [:]

    init(ttl: TimeInterval = 900, maxEntries: Int = 250) {
        self.ttl = ttl
        self.maxEntries = maxEntries
    }

    func fetch(
        type: AO3AutocompleteType,
        term: String,
        loader: @Sendable @escaping () async throws -> [String]
    ) async throws -> [String] {
        let normalizedTerm = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = "\(type.rawValue):\(normalizedTerm)"

        if let entry = entries[key] {
            if Date().timeIntervalSince(entry.storedAt) < ttl {
                return entry.results
            }
            entries.removeValue(forKey: key)
        }

        if let existingTask = inFlight[key] {
            return try await existingTask.value
        }

        let task = Task<[String], Error> {
            try await loader()
        }
        inFlight[key] = task

        do {
            let results = try await task.value
            if inFlight[key] == task {
                inFlight.removeValue(forKey: key)
                store(results, forKey: key)
            }
            return results
        } catch {
            if inFlight[key] == task {
                inFlight.removeValue(forKey: key)
            }
            throw error
        }
    }

    func clear() {
        entries.removeAll()
        inFlight.removeAll()
    }

    private func store(_ results: [String], forKey key: String) {
        entries[key] = Entry(results: results, storedAt: Date())
        evictIfNeeded()
    }

    private func evictIfNeeded() {
        guard entries.count > maxEntries else { return }
        let overflow = entries.count - maxEntries
        let oldestKeys = entries
            .sorted { $0.value.storedAt < $1.value.storedAt }
            .prefix(overflow)
            .map(\.key)
        for key in oldestKeys {
            entries.removeValue(forKey: key)
        }
    }
}

/// In-memory TTL cache with in-flight request deduplication for AO3 work search pages.
internal actor AO3SearchCache {
    static let shared = AO3SearchCache()

    private struct Entry {
        let result: AO3WorksResult
        let storedAt: Date
    }

    private let ttl: TimeInterval
    private let maxEntries: Int
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<AO3WorksResult, Error>] = [:]

    init(ttl: TimeInterval = 120, maxEntries: Int = 50) {
        self.ttl = ttl
        self.maxEntries = maxEntries
    }

    func fetch(
        key: String,
        bypassCache: Bool,
        loader: @Sendable @escaping () async throws -> AO3WorksResult
    ) async throws -> AO3WorksResult {
        if bypassCache {
            let result = try await loader()
            store(result, forKey: key)
            return result
        }

        if let entry = entries[key] {
            if Date().timeIntervalSince(entry.storedAt) < ttl {
                return entry.result
            }
            entries.removeValue(forKey: key)
        }

        if let existingTask = inFlight[key] {
            return try await existingTask.value
        }

        let task = Task<AO3WorksResult, Error> {
            try await loader()
        }
        inFlight[key] = task

        do {
            let result = try await task.value
            if inFlight[key] == task {
                inFlight.removeValue(forKey: key)
                store(result, forKey: key)
            }
            return result
        } catch {
            if inFlight[key] == task {
                inFlight.removeValue(forKey: key)
            }
            throw error
        }
    }

    func clear() {
        entries.removeAll()
        inFlight.removeAll()
    }

    private func store(_ result: AO3WorksResult, forKey key: String) {
        entries[key] = Entry(result: result, storedAt: Date())
        evictIfNeeded()
    }

    private func evictIfNeeded() {
        guard entries.count > maxEntries else { return }
        let overflow = entries.count - maxEntries
        let oldestKeys = entries
            .sorted { $0.value.storedAt < $1.value.storedAt }
            .prefix(overflow)
            .map(\.key)
        for key in oldestKeys {
            entries.removeValue(forKey: key)
        }
    }
}
