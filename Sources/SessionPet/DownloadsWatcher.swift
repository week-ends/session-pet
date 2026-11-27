import Foundation

/// 다운로드 폴더에 생긴 SessionPet 설치 zip, 업데이트 파일, 자동으로 풀린 폴더를 찾는다. 폴더 변경 이벤트(DispatchSource)와 30초 주기 확인을 함께 쓴다.
final class DownloadsWatcher {
    static let autoCheckKey = "updateAutoCheck"
    static let declinedKey = "updateDeclinedVersions"

    /// 업데이트 자동 확인 설정. 다운로드 폴더 감지와 온라인 확인을 함께 켜고 끈다. 값이 없으면 켬이다.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: autoCheckKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoCheckKey) }
    }

    /// 감시할 폴더. 환경변수 `SESSIONPET_DOWNLOADS_DIR`가 있으면 그 폴더를 쓴다.
    static var folder: URL {
        if let p = ProcessInfo.processInfo.environment["SESSIONPET_DOWNLOADS_DIR"], !p.isEmpty {
            return URL(fileURLWithPath: p, isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: "\(NSHomeDirectory())/Downloads", isDirectory: true)
    }

    /// 확인 창에서 사용자가 취소한 버전.
    static func declined() -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: declinedKey) ?? [])
    }

    static func decline(_ version: String) {
        var list = UserDefaults.standard.stringArray(forKey: declinedKey) ?? []
        if !list.contains(version) { list.append(version) }
        UserDefaults.standard.set(Array(list.suffix(20)), forKey: declinedKey)
    }

    /// 사용자가 다시 받기로 한 버전을 취소 목록에서 뺀다.
    static func undecline(_ version: String) {
        let list = (UserDefaults.standard.stringArray(forKey: declinedKey) ?? []).filter { $0 != version }
        UserDefaults.standard.set(list, forKey: declinedKey)
    }

    /// 새 버전을 찾으면 메인 큐에서 부른다. 인자는 열 파일과 버전.
    var onFound: ((URL, String) -> Void)?
    /// 폴더 접근이 거부되거나 폴더 열기가 제한 시간을 넘기면 메인 큐에서 부른다. 같은 거부가 이어지는 동안에는 한 번만 부른다.
    var onDenied: (() -> Void)?
    /// 감시를 시작하면 메인 큐에서 부른다.
    var onStarted: (() -> Void)?

    /// 폴더 열기를 기다리는 시간(초). 넘으면 거부와 같이 알리고, 열기가 늦게 끝나면 그때 감시를 시작한다.
    static let openTimeout: TimeInterval = 5
    /// 접근이 거부된 뒤 폴더 열기를 다시 해 보는 간격(초). 설정에서 허용하면 다음 시도에서 감시를 시작한다.
    static let retryInterval: TimeInterval = 60

    private let queue = DispatchQueue(label: "io.github.week-ends.sessionpet.downloads", qos: .utility)
    /// 폴더 접근 권한 확인을 기다리느라 `open()`이 끝나지 않을 수 있어 감시 큐와 따로 둔다.
    private let opener = DispatchQueue(label: "io.github.week-ends.sessionpet.downloads.open", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var timer: DispatchSourceTimer?
    private var pending: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var seen: Set<String> = []
    private var notified: Set<String> = []
    private var wanted = false
    private var opening = false
    private var openID = 0
    private var openStarted = Date.distantPast
    private var deniedReported = false

    func start() {
        queue.async {
            self.wanted = true
            self.attempt()
        }
    }

    func stop() { queue.async { self.stopOnQueue() } }

    /// 폴더 열기를 건다. 이미 열기가 진행 중이면 새로 걸지 않고 그 열기의 제한 시간만 다시 지켜본다.
    private func attempt() {
        guard wanted, source == nil else { return }
        retry?.cancel()
        retry = nil
        if !opening { beginOpen() }
        let id = openID
        let path = Self.folder.path
        let wait = max(0, Self.openTimeout - Date().timeIntervalSince(openStarted))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.wanted, self.opening, self.openID == id else { return }
            self.reportDenied("다운로드 폴더 열기가 \(Int(Self.openTimeout))초 안에 끝나지 않아 감시를 건너뜀(폴더 접근 권한 확인 대기 추정): \(path)")
        }
    }

    /// 폴더 열기와 첫 목록 읽기는 `opener` 큐에서 하고, 결과만 감시 큐로 가져온다.
    private func beginOpen() {
        opening = true
        openID += 1
        openStarted = Date()
        let dir = Self.folder
        opener.async { [weak self] in
            TestHooks.pause("SESSIONPET_TEST_OPEN_DELAY")
            let fd = open(dir.path, O_EVTONLY)
            let code = errno
            let readable = fd >= 0 && (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) != nil
            guard let self else {
                if fd >= 0 { close(fd) }
                return
            }
            self.queue.async { self.finishOpen(fd: fd, errno: code, readable: readable, dir: dir) }
        }
    }

    /// 열기 결과를 반영한다. 거부면 `retryInterval` 뒤에 다시 연다. 열기 중에 감시가 꺼졌으면 닫고 끝낸다.
    private func finishOpen(fd: Int32, errno code: Int32, readable: Bool, dir: URL) {
        opening = false
        let elapsed = Date().timeIntervalSince(openStarted)
        if elapsed >= Self.openTimeout {
            UpdateKit.log("다운로드 폴더 열기가 \(Int(elapsed))초 만에 끝남(\(fd >= 0 ? "열림" : "errno \(code)"))")
        }
        guard wanted, source == nil else {
            if fd >= 0 { close(fd) }
            return
        }
        guard fd >= 0 else {
            if code == EPERM || code == EACCES {
                reportDenied("다운로드 감시 시작 실패: \(dir.path) (errno \(code))")
                scheduleRetry()
            } else {
                UpdateKit.log("다운로드 감시 시작 실패: \(dir.path) (errno \(code))")
            }
            return
        }
        guard readable else {
            close(fd)
            reportDenied("다운로드 폴더 읽기 거부: \(dir.path)")
            scheduleRetry()
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .link], queue: queue)
        src.setEventHandler { [weak self] in self?.schedule(after: 2) }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 30, repeating: 30, leeway: .seconds(10))
        t.setEventHandler { [weak self] in self?.scan() }
        t.resume()
        timer = t
        deniedReported = false
        UpdateKit.log("다운로드 감시 시작: \(dir.path)")
        DispatchQueue.main.async { self.onStarted?() }
        schedule(after: 3)
    }

    private func stopOnQueue() {
        wanted = false
        deniedReported = false
        retry?.cancel()
        retry = nil
        pending?.cancel()
        pending = nil
        source?.cancel()
        source = nil
        timer?.cancel()
        timer = nil
    }

    /// 거부를 로그와 `onDenied`로 알린다. 다시 열기에 성공하거나 감시를 끌 때까지는 반복하지 않는다.
    private func reportDenied(_ message: String) {
        guard !deniedReported else { return }
        deniedReported = true
        UpdateKit.log(message)
        DispatchQueue.main.async { self.onDenied?() }
    }

    private func scheduleRetry() {
        retry?.cancel()
        let w = DispatchWorkItem { [weak self] in
            self?.retry = nil
            self?.attempt()
        }
        retry = w
        queue.asyncAfter(deadline: .now() + Self.retryInterval, execute: w)
    }

    private func schedule(after seconds: Double) {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.scan() }
        pending = w
        queue.asyncAfter(deadline: .now() + seconds, execute: w)
    }

    /// 이름이 SessionPet으로 시작하는 항목만 본다. 같은 파일(경로, 크기, 수정 시각)은 한 번만 검증한다.
    private func scan() {
        guard source != nil else { return }
        let fm = FileManager.default
        let dir = Self.folder
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix("SessionPet") {
            let url = dir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let ext = url.pathExtension.lowercased()
            let probe: URL
            if isDir.boolValue {
                probe = url.appendingPathComponent(UpdateKit.innerName)
                guard ext != "app", fm.fileExists(atPath: probe.path) else { continue }
            } else if ext == "zip" || ext == UpdateKit.fileExtension {
                probe = url
            } else {
                continue
            }
            let attrs = try? fm.attributesOfItem(atPath: probe.path)
            let size = attrs?[.size] as? UInt64 ?? 0
            let mtime = (attrs?[.modificationDate] as? Date) ?? .distantPast
            if Date().timeIntervalSince(mtime) < 2 {
                schedule(after: 3)
                continue
            }
            guard seen.insert("\(probe.path)|\(size)|\(Int(mtime.timeIntervalSince1970))").inserted else { continue }
            check(url, name: name)
        }
    }

    private func check(_ url: URL, name: String) {
        let c: UpdateCandidate
        do {
            c = try UpdateKit.verify(url)
        } catch {
            UpdateKit.log("다운로드 무시: \(name) (\(error.localizedDescription))")
            return
        }
        let v = c.manifest.version
        if c.relation <= 0 {
            UpdateKit.log("다운로드 무시: \(name) (\(v), 현재 \(c.current)보다 높지 않음)")
        } else if Self.declined().contains(v) {
            UpdateKit.log("다운로드 무시: \(name) (\(v), 사용자가 취소한 버전)")
        } else if !notified.insert(v).inserted {
            UpdateKit.log("다운로드 무시: \(name) (\(v), 이미 알린 버전)")
        } else {
            UpdateKit.log("다운로드 감지: \(name) -> 새 버전 \(v) 알림")
            DispatchQueue.main.async { self.onFound?(url, v) }
        }
    }
}
