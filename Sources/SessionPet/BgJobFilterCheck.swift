import Foundation

/// 끝난 bg 세션 숨김 점검(`--check-bg-jobs`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 임시 폴더에 `.claude/jobs/<jobId>/state.json` fixture를 만들어 쓰고, 실제 `~/.claude`는 읽지 않는다.
enum BgJobFilterCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }

        let home = NSTemporaryDirectory() + "sessionpet-bg-jobs-\(UUID().uuidString)"
        let jobs = "\(home)/.claude/jobs"
        try? FileManager.default.createDirectory(atPath: jobs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }

        func write(_ job: String, _ text: String) {
            try? FileManager.default.createDirectory(atPath: "\(jobs)/\(job)", withIntermediateDirectories: true)
            try? text.write(toFile: "\(jobs)/\(job)/state.json", atomically: true, encoding: .utf8)
        }
        func touch(_ job: String, seconds: TimeInterval) {
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(seconds)], ofItemAtPath: "\(jobs)/\(job)/state.json")
        }

        write("done1", #"{"state":"done","detail":"끝"}"#)
        write("work1", #"{"state":"working","detail":"진행"}"#)
        write("blocked1", #"{"state":"blocked"}"#)
        write("broken1", "{ 깨진 JSON")
        write("nostate1", #"{"detail":"state 키 없음"}"#)
        try? FileManager.default.createDirectory(atPath: "\(jobs)/emptyfolder1", withIntermediateDirectories: true)

        let f = BgJobFilter(home: home)
        expect("done이고 스냅샷이 있으면 숨김", f.shouldHide(kind: "bg", jobId: "done1", hasSnapshot: true))
        expect("working이고 스냅샷이 있으면 보임", !f.shouldHide(kind: "bg", jobId: "work1", hasSnapshot: true))
        expect("blocked이고 스냅샷이 있으면 보임", !f.shouldHide(kind: "bg", jobId: "blocked1", hasSnapshot: true))
        expect("state.json이 없으면 보임", !f.shouldHide(kind: "bg", jobId: "nofile1", hasSnapshot: true))
        expect("state.json이 없는 폴더도 보임", !f.shouldHide(kind: "bg", jobId: "emptyfolder1", hasSnapshot: true))
        expect("깨진 JSON이면 보임", !f.shouldHide(kind: "bg", jobId: "broken1", hasSnapshot: true))
        expect("state 키가 없으면 보임", !f.shouldHide(kind: "bg", jobId: "nostate1", hasSnapshot: true))
        expect("jobId가 없으면 보임", !f.shouldHide(kind: "bg", jobId: nil, hasSnapshot: true))
        expect("스냅샷 없는 bg는 working이어도 숨김", f.shouldHide(kind: "bg", jobId: "work1", hasSnapshot: false))
        expect("스냅샷 없는 bg는 파일이 없어도 숨김", f.shouldHide(kind: "bg", jobId: "nofile1", hasSnapshot: false))
        expect("스냅샷 없는 bg는 jobId가 없어도 숨김", f.shouldHide(kind: "bg", jobId: nil, hasSnapshot: false))
        expect("bg가 아니면 done이어도 숨기지 않음", !f.shouldHide(kind: "interactive", jobId: "done1", hasSnapshot: true))
        expect("kind가 없으면 숨기지 않음", !f.shouldHide(kind: nil, jobId: "done1", hasSnapshot: false))
        expect("경로를 벗어나는 jobId는 읽지 않음", !f.shouldHide(kind: "bg", jobId: "../jobs/done1", hasSnapshot: true))

        let before = f.readCount
        for _ in 0..<50 { _ = f.shouldHide(kind: "bg", jobId: "done1", hasSnapshot: true) }
        expect("파일이 그대로면 다시 읽지 않음", f.readCount == before)

        write("done1", #"{"state":"working","detail":"재개"}"#)
        touch("done1", seconds: 5)
        expect("done이 working으로 바뀌면 다음 스캔에서 다시 보임", !f.shouldHide(kind: "bg", jobId: "done1", hasSnapshot: true))
        expect("바뀐 뒤에는 한 번만 더 읽음", f.readCount == before + 1)

        write("done1", #"{"state":"done","detail":"다시 끝"}"#)
        touch("done1", seconds: 10)
        expect("working이 done으로 바뀌면 다시 숨김", f.shouldHide(kind: "bg", jobId: "done1", hasSnapshot: true))

        try? FileManager.default.removeItem(atPath: "\(jobs)/done1/state.json")
        expect("state.json이 사라지면 보임", !f.shouldHide(kind: "bg", jobId: "done1", hasSnapshot: true))

        f.prune(keeping: ["work1"])
        let afterPrune = f.readCount
        _ = f.shouldHide(kind: "bg", jobId: "blocked1", hasSnapshot: true)
        expect("정리된 job은 다시 읽음", f.readCount == afterPrune + 1)

        print(failures == 0 ? "bg job 숨김 점검 통과" : "bg job 숨김 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
