import Foundation

/// Watches directories through DispatchSource and reports changes after a delay,
/// to avoid reacting to every temporary file.
///
/// `@unchecked Sendable`: mutable state is guarded by `lock`, and the dispatch
/// source handlers run on the private `queue`.
final class FolderWatcher: @unchecked Sendable {
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: [String: DispatchWorkItem] = [:]
    private let debounce: TimeInterval
    private let queue = DispatchQueue(label: "cedar.folder.watcher")
    private let lock = NSLock()
    private let handlerBox = LockedBox<((URL) -> Void)?>(nil)

    var onChange: ((URL) -> Void)? {
        get { handlerBox.current }
        set { handlerBox.withLock { $0 = newValue } }
    }

    init(debounce: TimeInterval = 1.5) {
        self.debounce = debounce
    }

    deinit {
        stopAll()
    }

    func watch(_ folders: [URL]) {
        let paths = Set(folders.map { $0.standardizedFileURL.path })

        var cancelledSources: [DispatchSourceFileSystemObject] = []
        var cancelledWork: [DispatchWorkItem] = []
        lock.lock()
        for (path, source) in sources where !paths.contains(path) {
            cancelledSources.append(source)
            sources[path] = nil
            if let work = pending.removeValue(forKey: path) { cancelledWork.append(work) }
        }
        lock.unlock()
        cancelledSources.forEach { $0.cancel() }
        cancelledWork.forEach { $0.cancel() }

        for path in paths {
            lock.lock()
            let alreadyWatched = sources[path] != nil
            lock.unlock()
            guard !alreadyWatched else { continue }

            let descriptor = open(path, O_EVTONLY)
            guard descriptor >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor,
                                                                   eventMask: [.write, .rename, .delete],
                                                                   queue: queue)
            source.setEventHandler { [weak self] in
                self?.scheduleChange(path)
            }
            source.setCancelHandler {
                close(descriptor)
            }
            lock.lock()
            sources[path] = source
            lock.unlock()
            source.resume()
        }
    }

    func stopAll() {
        lock.lock()
        let sourcesToCancel = sources.values
        sources.removeAll()
        let workToCancel = pending.values
        pending.removeAll()
        lock.unlock()
        sourcesToCancel.forEach { $0.cancel() }
        workToCancel.forEach { $0.cancel() }
    }

    private func scheduleChange(_ path: String) {
        lock.lock()
        pending[path]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let url = URL(fileURLWithPath: path)
            let handlerBox = self.handlerBox
            DispatchQueue.main.async { handlerBox.current?(url) }
        }
        pending[path] = work
        lock.unlock()
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }
}
