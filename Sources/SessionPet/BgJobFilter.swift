import Foundation

/// Claude Code 백그라운드(bg) 세션 중 목록에서 숨길 행을 가린다.
///
/// 데몬은 bg job이 끝나도 프로세스를 오래 살려 두고, 다음 job용 spare 프로세스를 미리 띄운다.
/// 프로세스 생존만으로는 둘을 구별하지 못하므로 `~/.claude/jobs/<jobId>/state.json`의 `state`를 함께 본다.
/// 숨기는 경우는 둘이다.
/// 1. `state`가 `done`이다.
/// 2. 대화 기록 스냅샷이 없다(아직 쓰이지 않은 spare).
///
/// 파일이 없거나 읽기·해석에 실패하면 숨기지 않는다. `state`가 다시 바뀌면 다음 스캔에서 새 값을 읽는다.
/// 스캔 주기마다 `stat` 한 번만 하고, 수정 시각이나 크기가 바뀐 때만 파일을 읽는다. 스캔 스레드에서만 호출한다.
final class BgJobFilter: @unchecked Sendable {
    private struct Entry {
        var mtime: timespec
        var size: Int64
        var state: String?
    }

    private let jobsDir: String
    private var cache: [String: Entry] = [:]
    private(set) var readCount = 0

    init(home: String = NSHomeDirectory()) {
        jobsDir = "\(home)/.claude/jobs"
    }

    /// 이 행을 숨길지.
    func shouldHide(kind: String?, jobId: String?, hasSnapshot: Bool) -> Bool {
        guard kind == "bg" else { return false }
        if !hasSnapshot { return true }
        guard let jobId, Self.isSafe(jobId) else { return false }
        return state(of: jobId) == "done"
    }

    /// `state.json`의 `state` 값. 파일이 없거나 읽기·해석에 실패하면 nil.
    func state(of jobId: String) -> String? {
        let path = "\(jobsDir)/\(jobId)/state.json"
        var st = stat()
        guard stat(path, &st) == 0 else {
            cache[jobId] = nil
            return nil
        }
        let size = Int64(st.st_size)
        if let e = cache[jobId], e.size == size, e.mtime.tv_sec == st.st_mtimespec.tv_sec, e.mtime.tv_nsec == st.st_mtimespec.tv_nsec {
            return e.state
        }
        readCount += 1
        var value: String?
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            value = o["state"] as? String
        }
        cache[jobId] = Entry(mtime: st.st_mtimespec, size: size, state: value)
        return value
    }

    /// 끝난 행의 캐시를 비운다. 현재 목록에 있는 job만 남긴다.
    func prune(keeping jobIds: Set<String>) {
        cache = cache.filter { jobIds.contains($0.key) }
    }

    private static func isSafe(_ jobId: String) -> Bool {
        !jobId.isEmpty && !jobId.contains("/") && !jobId.contains("\0") && jobId != "." && jobId != ".."
    }
}
