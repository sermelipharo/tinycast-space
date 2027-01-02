import FileIndexing
import Foundation
import Synchronization

@MainActor
@Observable
final class FileSearchSession {
    typealias SearchOperation = @Sendable (String, FileSearchFilter, String?) async -> [FileSearchResult]

    enum State: Equatable {
        case idle
        case searching
        case ready
    }

    private(set) var results: [FileSearchResult] = []
    private(set) var state: State = .idle
    /// The published search: the filter belongs to it, so narrowing re-runs the same words.
    @ObservationIgnored private var request: Request?
    private var revision = 0
    @ObservationIgnored private var pending: (request: Request, revision: Int)?
    @ObservationIgnored private var workerTask: Task<Void, Never>?
    @ObservationIgnored private var operationTask: Task<[FileSearchResult], Never>?
    @ObservationIgnored private var recentTask: Task<Void, Never>?
    @ObservationIgnored private let searchOperation: SearchOperation
    /// The folder File Search is narrowed to, read as each request is made, so every caller's
    /// search stays inside it without passing it along.
    @ObservationIgnored var folderScope: @MainActor () -> String? = { nil }
    /// Kept across closes, so the blank screen opens on its rows instead of on nothing.
    @ObservationIgnored private var recent: [FileSearchResult]?
    @ObservationIgnored private var recentStamp = 0

    private struct Request: Equatable {
        static let recent = Request(query: "", filter: .all, folder: nil)

        let query: String
        let filter: FileSearchFilter
        let folder: String?
    }

    /// No debounce: a search costs milliseconds, and the worker already runs only the newest.
    init(index: FileIndex) {
        searchOperation = { query, filter, folder in
            await Self.search(index: index, query: query, filter: filter, folder: folder)
        }
    }

    @concurrent
    private static func search(
        index: FileIndex, query: String, filter: FileSearchFilter, folder: String?
    ) async -> [FileSearchResult] {
        let cancelled = Mutex(false)
        return await withTaskCancellationHandler {
            guard !Task.isCancelled else { return [] }
            let isCancelled: @Sendable () -> Bool = { cancelled.withLock { $0 } }
            guard let prepared = FileSearchQuery.prepare(query) else {
                return index.recent(filter: filter, folder: folder, isCancelled: isCancelled)
            }
            return index.search(prepared, filter: filter, folder: folder, isCancelled: isCancelled)
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    init(searchOperation: @escaping SearchOperation) {
        self.searchOperation = searchOperation
    }

    /// An empty query is a request too: the blank screen lists what changed recently.
    @discardableResult
    func search(_ rawQuery: String, filter: FileSearchFilter = .all) -> Task<Void, Never>? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = Request(query: query, filter: filter, folder: folderScope())
        guard request != self.request else { return nil }
        let task = enqueue(request)
        if request == .recent, let recent {
            results = recent
            state = .ready
        }
        return task
    }

    func results(filter: FileSearchFilter = .all, folder: String? = nil) -> [FileSearchResult] {
        let results = results
        return request?.filter == filter && request?.folder == folder ? results : []
    }

    /// Re-runs the published request; Recent's kept rows follow even behind a typed query.
    @discardableResult
    func refresh(clearResults: Bool = false) -> Task<Void, Never> {
        if clearResults {
            recentStamp &+= 1
            recent = nil
            results = []
        }
        guard let request else { return refreshRecent() }
        let search = enqueue(request)
        guard request != .recent else { return search }
        let recents = refreshRecent()
        return Task {
            await search.value
            await recents.value
        }
    }

    /// Only the kept rows move, so a list on screen never shifts under the pointer.
    @discardableResult
    func refreshRecent() -> Task<Void, Never> {
        recentTask?.cancel()
        let task = Task { [weak self] in
            _ = await self?.run(.recent)
        }
        recentTask = task
        return task
    }

    func cancel() {
        guard request != nil else { return }
        revision &+= 1
        operationTask?.cancel()
        pending = nil
        request = nil
        results = []
        state = .idle
    }

    /// A trashed row names a file that is gone, so it leaves the published results with it.
    func remove(_ result: FileSearchResult) {
        results.removeAll { $0.id == result.id }
        recent?.removeAll { $0.id == result.id }
    }

    isolated deinit {
        workerTask?.cancel()
        operationTask?.cancel()
        recentTask?.cancel()
    }

    private func enqueue(_ request: Request) -> Task<Void, Never> {
        revision &+= 1
        operationTask?.cancel()
        if self.request?.filter != request.filter || self.request?.folder != request.folder { results = [] }
        self.request = request
        state = .searching
        pending = (request, revision)
        if let workerTask { return workerTask }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runWorker()
        }
        workerTask = task
        return task
    }

    private func runWorker() async {
        while let next = pending {
            pending = nil
            let operation = Task { [weak self] in
                guard !Task.isCancelled, let self else { return [FileSearchResult]() }
                return await run(next.request)
            }
            operationTask = operation
            let found = await operation.value
            operationTask = nil
            guard !operation.isCancelled, revision == next.revision, request == next.request else { continue }
            if results != found { results = found }
            state = .ready
        }
        workerTask = nil
    }

    /// Recent's rows are kept whoever asked; stamped, so a late finisher never replaces newer rows.
    private func run(_ request: Request) async -> [FileSearchResult] {
        guard request == .recent else {
            return await searchOperation(request.query, request.filter, request.folder)
        }
        recentStamp &+= 1
        let stamp = recentStamp
        let found = await searchOperation(request.query, request.filter, request.folder)
        if !Task.isCancelled, stamp == recentStamp { recent = found }
        return found
    }
}
