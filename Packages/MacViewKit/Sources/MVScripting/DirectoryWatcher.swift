import Darwin
import Foundation
import Synchronization

/// 监视目录及其直接子项的变更，按防抖窗口在指定队列上触发回调。
package final class DirectoryWatcher: Sendable {
    private struct State {
        var rootMonitor: (any DispatchSourceFileSystemObject)?
        var childMonitors: [any DispatchSourceFileSystemObject] = []
        var generation: UInt64 = 0
    }

    private let queue: DispatchQueue
    private let debounce: DispatchTimeInterval
    private let onChange: @Sendable () -> Void
    private let state = Mutex(State())

    package init(
        queue: DispatchQueue,
        debounce: DispatchTimeInterval = .milliseconds(150),
        onChange: @escaping @Sendable () -> Void
    ) {
        self.queue = queue
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit {
        cancel()
    }

    package func watchRoot(_ url: URL) {
        let monitor = makeMonitor(url: url, eventMask: [.write, .delete, .rename])
        state.withLock { state in
            state.rootMonitor?.cancel()
            state.rootMonitor = monitor
        }
        monitor?.resume()
    }

    package func watchChildren(_ urls: [URL]) {
        let monitors = urls.compactMap { makeMonitor(url: $0, eventMask: [.write, .delete, .rename, .attrib]) }
        state.withLock { state in
            for monitor in state.childMonitors { monitor.cancel() }
            state.childMonitors = monitors
        }
        for monitor in monitors { monitor.resume() }
    }

    package func cancel() {
        state.withLock { state in
            state.rootMonitor?.cancel()
            state.rootMonitor = nil
            for monitor in state.childMonitors { monitor.cancel() }
            state.childMonitors.removeAll()
            state.generation &+= 1
        }
    }

    private func makeMonitor(url: URL, eventMask: DispatchSource.FileSystemEvent) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let monitor = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: eventMask, queue: queue)
        monitor.setEventHandler { [weak self] in self?.schedule() }
        monitor.setCancelHandler { close(descriptor) }
        return monitor
    }

    private func schedule() {
        let generation = state.withLock { state -> UInt64 in
            state.generation &+= 1
            return state.generation
        }
        queue.asyncAfter(deadline: .now() + debounce) { [weak self] in
            guard let self, self.state.withLock({ $0.generation == generation }) else { return }
            self.onChange()
        }
    }
}
