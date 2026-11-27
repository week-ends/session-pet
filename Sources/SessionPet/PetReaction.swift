import AppKit
import QuartzCore

/// 대표 상태가 바뀔 때 펫이 한 번 보이는 짧은 반응의 종류.
enum PetReactionKind: String, CaseIterable, Sendable {
    /// 작업 시작: 살짝 뛴다.
    case jump
    /// 완료: 기지개처럼 늘었다 준다.
    case stretch
    /// 확인 요청: 고개를 기울인다.
    case tilt
}

/// 한 시점의 자세. 길이는 pt, 각도는 도 단위이고 `dy`는 위쪽이 양수다.
struct PetReactionPose: Equatable, Sendable {
    var dy: CGFloat = 0
    var dw: CGFloat = 0
    var dh: CGFloat = 0
    var degrees: CGFloat = 0

    static let rest = PetReactionPose()

    /// 펫이 작을 때 움직임이 몸 크기에 비해 커 보이지 않도록 줄인 자세.
    func scaled(forSide side: CGFloat) -> PetReactionPose {
        let k = min(1, max(0, side) / PetReaction.fullAmplitudeSide)
        return PetReactionPose(dy: dy * k, dw: dw * k, dh: dh * k, degrees: degrees * k)
    }
}

/// 반응 한 박자의 길이, 진폭 상한, 합치기 기준과 키프레임.
enum PetReaction {
    /// 같은 상태로 되돌아온 것을 반응 한 번으로 합치는 시간(초).
    static let mergeSeconds: TimeInterval = 2
    /// 이동·늘어남 진폭 상한(pt).
    static let maxPoints: CGFloat = 4
    /// 회전 상한(도).
    static let maxDegrees: CGFloat = 6
    /// 진폭을 줄이지 않고 그대로 쓰는 펫 한 변의 최소 크기(pt).
    static let fullAmplitudeSide: CGFloat = 40

    /// 반응을 판단하는 대표 상태의 묶음.
    enum Mood: Hashable, Sendable {
        case work
        case done
        case ask
        case rest
    }

    /// 칸이 속한 묶음. 사용량 경고는 대표 상태가 아니므로 nil이다.
    static func mood(of slot: SkinSlot) -> Mood? {
        switch slot {
        case .working, .subagent: return .work
        case .done: return .done
        case .permission, .answer, .waiting: return .ask
        case .idle: return .rest
        case .usage: return nil
        }
    }

    /// 묶음에 들어올 때 보이는 반응. 유휴로 돌아올 때는 없다.
    static func kind(entering mood: Mood) -> PetReactionKind? {
        switch mood {
        case .work: return .jump
        case .done: return .stretch
        case .ask: return .tilt
        case .rest: return nil
        }
    }

    /// 반응 한 번의 길이(초).
    static func duration(_ kind: PetReactionKind) -> TimeInterval {
        switch kind {
        case .jump: return 0.5
        case .stretch: return 0.6
        case .tilt: return 0.5
        }
    }

    /// 시작과 끝이 제자리인 키프레임. 시간은 0에서 1 사이 비율이다.
    static func keyframes(_ kind: PetReactionKind) -> [(time: Double, pose: PetReactionPose)] {
        switch kind {
        case .jump:
            return [
                (0, .rest),
                (0.35, PetReactionPose(dy: 4)),
                (0.7, PetReactionPose(dw: 1.5, dh: -2)),
                (1, .rest)
            ]
        case .stretch:
            return [
                (0, .rest),
                (0.45, PetReactionPose(dw: -2, dh: 4)),
                (0.75, PetReactionPose(dw: 1, dh: -1.5)),
                (1, .rest)
            ]
        case .tilt:
            return [
                (0, .rest),
                (0.3, PetReactionPose(degrees: -6)),
                (0.65, PetReactionPose(degrees: 3)),
                (1, .rest)
            ]
        }
    }

    /// 자세를 레이어 변환으로 바꾼다. 펫 아래 가운데를 기준점으로 늘리고 기울인다.
    /// 레이어의 앵커 포인트와 뒤집힘 여부가 달라도 같은 위치에서 움직이도록 앵커를 보정한다.
    static func transform(_ pose: PetReactionPose, size: CGSize, anchor: CGPoint, flipped: Bool) -> CATransform3D {
        let w = max(1, size.width)
        let h = max(1, size.height)
        let up: CGFloat = flipped ? -1 : 1
        let pivot = CGPoint(x: w / 2, y: flipped ? h : 0)
        let a = CGPoint(x: anchor.x * w, y: anchor.y * h)
        var t = CGAffineTransform(translationX: a.x, y: a.y)
        t = t.concatenating(CGAffineTransform(translationX: -pivot.x, y: -pivot.y))
        t = t.concatenating(CGAffineTransform(scaleX: (w + pose.dw) / w, y: (h + pose.dh) / h))
        t = t.concatenating(CGAffineTransform(rotationAngle: pose.degrees * .pi / 180 * up))
        t = t.concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y + pose.dy * up))
        t = t.concatenating(CGAffineTransform(translationX: -a.x, y: -a.y))
        return CATransform3DMakeAffineTransform(t)
    }

    /// 한 번만 재생하는 레이어 애니메이션.
    static func animation(_ kind: PetReactionKind, size: CGSize, anchor: CGPoint, flipped: Bool) -> CAKeyframeAnimation {
        let frames = keyframes(kind)
        let side = min(size.width, size.height)
        let ca = CAKeyframeAnimation(keyPath: "transform")
        ca.values = frames.map {
            NSValue(caTransform3D: transform($0.pose.scaled(forSide: side), size: size, anchor: anchor, flipped: flipped))
        }
        ca.keyTimes = frames.map { NSNumber(value: $0.time) }
        ca.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: frames.count - 1)
        ca.duration = duration(kind)
        ca.repeatCount = 1
        ca.isRemovedOnCompletion = true
        return ca
    }
}

/// 대표 상태가 바뀐 순간을 받아 반응을 할지 정한다. 시간은 호출자가 초 단위로 준다.
/// 첫 입력은 기준 상태로만 쓰고 반응하지 않는다. 사용량 경고는 무시한다.
/// 같은 묶음에서 나간 지 2초 안에 다시 들어오면 반응하지 않는다. 완료에서 작업으로 넘어갈 때도 반응하지 않는다.
struct PetReactionGate {
    private var current: PetReaction.Mood?
    private var leftAt: [PetReaction.Mood: TimeInterval] = [:]

    /// `slot`이 대표 상태가 됐다. 보일 반응이 있으면 종류를 돌려준다.
    /// `reduced`가 true여도 기준 상태와 나간 시각은 갱신해, 켜진 뒤 지난 전환이 되살아나지 않게 한다.
    mutating func enter(_ slot: SkinSlot, at now: TimeInterval, reduced: Bool) -> PetReactionKind? {
        guard let mood = PetReaction.mood(of: slot), mood != current else { return nil }
        let previous = current
        current = mood
        guard let previous else { return nil }
        leftAt[previous] = now
        guard !reduced, let kind = PetReaction.kind(entering: mood) else { return nil }
        if previous == .done && mood == .work { return nil }
        if let left = leftAt[mood], now - left <= PetReaction.mergeSeconds { return nil }
        return kind
    }
}

/// 재생 요청 한 건. `id`가 바뀔 때만 새로 재생한다.
struct PetReactionPlay: Equatable {
    let id: Int
    let kind: PetReactionKind
}

/// 펫 반응 요청을 만든다. 실제 재생은 펫 레이어가 Core Animation으로 한 번 한다.
@MainActor
final class PetReactionEffect: ObservableObject {
    @Published private(set) var play: PetReactionPlay?
    private var gate = PetReactionGate()
    private var nextID = 0

    /// 대표 칸을 받는다. 새 반응을 요청했으면 true.
    @discardableResult
    func observe(_ slot: SkinSlot?, reduced: Bool) -> Bool {
        guard let slot else { return false }
        guard let kind = gate.enter(slot, at: ProcessInfo.processInfo.systemUptime, reduced: reduced) else { return false }
        nextID += 1
        play = PetReactionPlay(id: nextID, kind: kind)
        return true
    }

    /// 진행 중인 반응을 멈춘다. 쓰다듬기가 시작될 때 쓴다.
    func cancel() {
        guard play != nil else { return }
        play = nil
    }
}

/// 반응 한 박자 점검(`--check-react`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 인자로 `칸@초` 순서를 주면 그 전환에서 나온 반응을 출력한다. `--reduced`를 더하면 동작 줄이기 상태로 넣는다.
/// 예: `--check-react idle@0 working@1 idle@1.5 working@2.5`
enum PetReactionCheck {
    static func replay(_ steps: [(slot: SkinSlot, at: TimeInterval)], reduced: Bool = false) -> [PetReactionKind] {
        var gate = PetReactionGate()
        return steps.compactMap { gate.enter($0.slot, at: $0.at, reduced: reduced) }
    }

    private static func parse(_ args: [String]) -> [(slot: SkinSlot, at: TimeInterval)]? {
        var out: [(slot: SkinSlot, at: TimeInterval)] = []
        for raw in args where !raw.hasPrefix("--") {
            let parts = raw.split(separator: "@", maxSplits: 1).map(String.init)
            guard parts.count == 2, let slot = SkinSlot(key: parts[0]), let at = Double(parts[1]) else { return nil }
            out.append((slot, at))
        }
        return out
    }

    static func run(_ args: [String]) -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        func kinds(_ steps: [(SkinSlot, TimeInterval)], reduced: Bool = false) -> [PetReactionKind] {
            replay(steps.map { (slot: $0.0, at: $0.1) }, reduced: reduced)
        }

        if let i = args.firstIndex(of: "--check-react") {
            let rest = Array(args[(i + 1)...])
            if rest.contains(where: { !$0.hasPrefix("--") }) {
                guard let steps = parse(rest) else {
                    print("입력 형식 오류: 칸@초 (예: working@1.5)")
                    return 2
                }
                let result = replay(steps, reduced: rest.contains("--reduced"))
                let names = result.map(\.rawValue).joined(separator: ", ")
                print("입력 \(steps.count)건 → 반응 \(result.count)번\(result.isEmpty ? "" : "(\(names))")")
            }
        }

        expect("첫 입력은 기준 상태라 반응 없음", kinds([(.working, 0)]).isEmpty)
        expect("유휴에서 작업은 jump", kinds([(.idle, 0), (.working, 1)]) == [.jump])
        expect("작업에서 서브에이전트는 같은 묶음이라 반응 없음", kinds([(.idle, 0), (.working, 1), (.subagent, 5)]) == [.jump])
        expect("완료는 stretch", kinds([(.idle, 0), (.done, 1)]) == [.stretch])
        expect("권한 요청은 tilt", kinds([(.idle, 0), (.permission, 1)]) == [.tilt])
        expect("답 기다림은 tilt", kinds([(.idle, 0), (.answer, 1)]) == [.tilt])
        expect("대기는 tilt", kinds([(.idle, 0), (.waiting, 1)]) == [.tilt])
        expect("권한 요청에서 답 기다림은 같은 묶음이라 반응 없음", kinds([(.idle, 0), (.permission, 1), (.answer, 5)]) == [.tilt])
        expect("유휴로 돌아올 때는 반응 없음", kinds([(.working, 0), (.idle, 5)]).isEmpty)
        expect("사용량 경고는 무시", kinds([(.idle, 0), (.usage, 1), (.working, 2)]) == [.jump])
        expect("완료에서 작업으로 넘어갈 때는 반응 없음", kinds([(.working, 0), (.done, 1), (.working, 4)]) == [.stretch])

        expect("작업, 유휴, 작업이 2초 안이면 반응 1번", kinds([(.idle, 0), (.working, 1), (.idle, 1.5), (.working, 2.5)]) == [.jump])
        expect("흔들림이 이어져도 반응 1번", kinds([(.idle, 0), (.working, 1), (.idle, 1.5), (.working, 2.5), (.idle, 3), (.working, 4.5)]) == [.jump])
        expect("나간 지 정확히 2초면 합침", kinds([(.idle, 0), (.working, 1), (.idle, 3), (.working, 5)]) == [.jump])
        expect("나간 지 2초를 넘으면 다시 반응", kinds([(.idle, 0), (.working, 1), (.idle, 3), (.working, 5.1)]) == [.jump, .jump])
        expect("다른 묶음을 거쳐 2초 안에 돌아와도 합침", kinds([(.idle, 0), (.working, 1), (.permission, 1.5), (.working, 2.5)]) == [.jump, .tilt])

        expect("동작 줄이기면 반응 없음", kinds([(.idle, 0), (.working, 1), (.done, 5), (.permission, 9)], reduced: true).isEmpty)
        var gate = PetReactionGate()
        _ = gate.enter(.idle, at: 0, reduced: true)
        _ = gate.enter(.working, at: 1, reduced: true)
        expect("동작 줄이기 중 바뀐 상태는 기준으로 남아 켜진 뒤 같은 상태에 반응하지 않음", gate.enter(.working, at: 10, reduced: false) == nil)
        expect("켜진 뒤 새 전환은 반응", gate.enter(.permission, at: 11, reduced: false) == .tilt)

        var worstDegrees: CGFloat = 0
        var worstPoints: CGFloat = 0
        for side in [CGFloat(24), 40, 60, 80, 120, 200, 320] {
            for kind in PetReactionKind.allCases {
                for frame in PetReaction.keyframes(kind) {
                    let p = frame.pose.scaled(forSide: side)
                    worstPoints = max(worstPoints, abs(p.dy), abs(p.dw), abs(p.dh))
                    worstDegrees = max(worstDegrees, abs(p.degrees))
                }
            }
        }
        expect("이동·늘어남 진폭 4pt 이하(실측 \(worstPoints)pt)", worstPoints <= 4)
        expect("회전 6도 이하(실측 \(worstDegrees)도)", worstDegrees <= 6)
        expect("모든 키프레임이 제자리에서 시작하고 끝남", PetReactionKind.allCases.allSatisfy {
            let f = PetReaction.keyframes($0)
            return f.first?.pose == .rest && f.last?.pose == .rest && f.first?.time == 0 && f.last?.time == 1
        })

        let size = CGSize(width: 80, height: 80)
        for kind in PetReactionKind.allCases {
            let ca = PetReaction.animation(kind, size: size, anchor: CGPoint(x: 0.5, y: 0.5), flipped: false)
            expect("\(kind.rawValue)는 1회 재생", ca.repeatCount == 1 && ca.isRemovedOnCompletion)
            expect("\(kind.rawValue) 길이 0.4~0.6초", ca.duration >= 0.4 && ca.duration <= 0.6)
            expect("\(kind.rawValue)는 transform 애니메이션", ca.keyPath == "transform")
            expect("\(kind.rawValue) 값과 시간 개수 일치", ca.values?.count == ca.keyTimes?.count)
        }
        let restT = PetReaction.transform(.rest, size: size, anchor: CGPoint(x: 0.5, y: 0.5), flipped: false)
        expect("제자리 자세는 항등 변환", CATransform3DIsIdentity(restT))
        let restFlipped = PetReaction.transform(.rest, size: size, anchor: .zero, flipped: true)
        expect("앵커와 뒤집힘이 달라도 제자리 자세는 항등 변환", CATransform3DIsIdentity(restFlipped))
        let lift = PetReaction.transform(PetReactionPose(dy: 4), size: size, anchor: CGPoint(x: 0.5, y: 0.5), flipped: false)
        expect("뛰기는 위로 4pt 이동", abs(lift.m42 - 4) < 0.0001)
        let liftFlipped = PetReaction.transform(PetReactionPose(dy: 4), size: size, anchor: .zero, flipped: true)
        expect("뒤집힌 레이어에서도 위로 4pt 이동", abs(liftFlipped.m42 + 4) < 0.0001)

        print(failures == 0 ? "통과: 반응 한 박자" : "실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
