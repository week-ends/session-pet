import AppKit
import Foundation

/// Cowork 세션의 현재 진행 상태. `audit.jsonl` 끝부분의 이벤트 종류만으로 정한다.
enum DesktopLive: String, Sendable, Equatable {
    case waitingPermission
    case working
    case done
}

/// `audit.jsonl` 끝부분에서 읽은 진행 단계.
enum CoworkPhase: Sendable, Equatable {
    /// 답을 받지 못한 `permission_request`가 있다.
    case awaitingPermission
    /// 마지막 `result` 이후에 다른 이벤트가 이어졌다.
    case inProgress
    /// 마지막 이벤트가 `result`다.
    case finished
}

/// Cowork 세션 폴더의 `audit.jsonl`을 읽어 진행 단계를 정한다.
///
/// 이벤트의 `type`, `subtype`, `uuid`만 본다. 도구 입력과 대화 내용은 값으로 남기지 않는다.
/// 판정 규칙은 아래와 같다.
/// 1. `system/permission_request`는 같은 `uuid`의 `system/permission_response`가 올 때까지 대기 목록에 둔다.
/// 2. `result` 이벤트가 오면 대기 목록을 비운다. 한 차례가 끝난 것이다.
/// 3. 끝에 대기 목록이 남아 있으면 `awaitingPermission`, 마지막 이벤트가 `result`면 `finished`, 아니면 `inProgress`다.
enum CoworkAudit {
    static let tailBytes: UInt64 = 256 * 1024
    /// 진행 중으로 보는 최대 무활동 시간(초). 이 시간을 넘기면 끊긴 세션으로 보고 완료로 취급한다.
    static let inProgressLimit: TimeInterval = 900

    /// 파일 끝 `tailBytes`만 읽어 판정한다. 파일이 없거나 이벤트가 없으면 nil.
    static func phase(atPath path: String) -> CoworkPhase? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > tailBytes ? size - tailBytes : 0
        guard (try? handle.seek(toOffset: start)) != nil,
              let data = try? handle.read(upToCount: Int(tailBytes)) else { return nil }
        return phase(ofTail: data, dropFirstPartial: start > 0)
    }

    static func phase(ofTail data: Data, dropFirstPartial: Bool) -> CoworkPhase? {
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        if dropFirstPartial, !lines.isEmpty { lines.removeFirst() }
        var pending = Set<String>()
        var last: String?
        for line in lines {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let type = obj["type"] as? String else { continue }
            let subtype = obj["subtype"] as? String
            switch (type, subtype) {
            case ("system", "permission_request"):
                pending.insert((obj["uuid"] as? String) ?? "-")
            case ("system", "permission_response"):
                pending.remove((obj["uuid"] as? String) ?? "-")
            case ("result", _):
                pending.removeAll()
            default:
                break
            }
            last = type
        }
        guard let last else { return nil }
        if !pending.isEmpty { return .awaitingPermission }
        return last == "result" ? .finished : .inProgress
    }

    /// 단계와 수정 시각, Claude 앱 실행 상태로 화면에 쓸 상태를 정한다.
    ///
    /// 대기와 진행 중은 Claude 앱이 켜져 있고 그 기록이 앱 실행 이후에 쓰인 경우에만 인정한다.
    /// 앱이 꺼지기 전에 남은 요청이나 중단된 작업은 현재 상태가 아니기 때문이다.
    static func live(phase: CoworkPhase, modified: Date, appLaunch: Date?, now: Date) -> DesktopLive {
        switch phase {
        case .finished:
            return .done
        case .awaitingPermission:
            guard let appLaunch, modified >= appLaunch.addingTimeInterval(-5) else { return .done }
            return .waitingPermission
        case .inProgress:
            guard let appLaunch, modified >= appLaunch.addingTimeInterval(-5),
                  now.timeIntervalSince(modified) <= inProgressLimit else { return .done }
            return .working
        }
    }
}
