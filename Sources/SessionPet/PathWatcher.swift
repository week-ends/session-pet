import Foundation

/// 파일 또는 폴더 하나의 변경을 DispatchSource로 감시한다.
/// 파일이 교체돼 inode가 바뀌면 `rearmIfNeeded()`로 다시 붙는다.
final class PathWatcher {
    let path: String
    private let queue: DispatchQueue
    private let handler: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var inode: UInt64 = 0

    init(path: String, queue: DispatchQueue = DispatchQueue(label: "sessionpet.watch", qos: .utility), handler: @escaping () -> Void) {
        self.path = path
        self.queue = queue
        self.handler = handler
    }

    func start() {
        stop()
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            petLog("감시 시작 실패: \(path)")
            return
        }
        var st = stat()
        if fstat(fd, &st) == 0 { inode = UInt64(st.st_ino) }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .delete, .link],
            queue: queue
        )
        src.setEventHandler { [handler] in handler() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func rearmIfNeeded() {
        var st = stat()
        guard stat(path, &st) == 0 else { return }
        if source == nil || UInt64(st.st_ino) != inode {
            start()
        }
    }

    func stop() {
        source?.cancel()
        source = nil
    }

    deinit { stop() }
}
