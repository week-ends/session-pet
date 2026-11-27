import AppKit
import CoreGraphics

/// 화면 하나의 식별자와 영역. 실제 화면은 `PetPlacement.liveScreens()`로, 시험은 가짜 값으로 만든다.
/// 목록의 첫 화면이 주 화면이다.
struct PlacementScreen: Equatable {
    let id: String
    let frame: NSRect
    let visibleFrame: NSRect
}

/// 한 화면 구성에서 펫이 있던 화면과 그 화면 안 상대 위치. `rx`, `ry`는 펫이 움직일 수 있는 범위 안의 0...1 비율이다.
struct PlacementRecord: Equatable {
    var screenID: String
    var rx: Double
    var ry: Double
    var updated: Double
}

/// 펫 위치를 화면 구성별로 기억하고, 화면이 바뀌었을 때 옮길 위치를 계산한다.
/// 계산은 화면 배열을 인자로 받는 순수 함수라 가짜 데이터로 시험할 수 있다.
enum PetPlacement {
    /// UserDefaults 내부 기록 키. 설정 창에는 노출하지 않는다.
    static let defaultsKey = "petPlacements"
    static let limit = 8
    static let defaultInset: CGFloat = 24

    /// 연결된 화면 식별자를 정렬해 이은 구성 키. 화면 순서와 연결 순서에 따라 달라지지 않는다.
    static func configurationKey(_ screens: [PlacementScreen]) -> String {
        screens.map(\.id).sorted().joined(separator: "|")
    }

    /// 화면 안에서 펫이 움직일 수 있는 범위 대비 위치 비율.
    static func ratio(origin: NSPoint, side: CGFloat, in vf: NSRect) -> (rx: Double, ry: Double) {
        func fraction(_ value: CGFloat, _ minimum: CGFloat, _ span: CGFloat) -> Double {
            span > 0 ? Double(min(max((value - minimum) / span, 0), 1)) : 0
        }
        return (fraction(origin.x, vf.minX, vf.width - side), fraction(origin.y, vf.minY, vf.height - side))
    }

    /// 비율로 저장한 위치를 화면 안 원점으로 바꾼다. 결과 펫 전체가 `vf` 안에 들어온다.
    static func origin(for record: PlacementRecord, side: CGFloat, in vf: NSRect) -> NSPoint {
        let raw = NSPoint(x: vf.minX + CGFloat(record.rx) * max(0, vf.width - side),
                          y: vf.minY + CGFloat(record.ry) * max(0, vf.height - side))
        return PetLayout.clampedOrigin(raw, side: side, in: vf)
    }

    /// 펫과 가장 넓게 겹치는 화면의 식별자. 겹치는 화면이 없으면 nil.
    static func screenID(containing pet: NSRect, in screens: [PlacementScreen]) -> String? {
        var best: (id: String, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(pet)
            guard !overlap.isNull else { continue }
            let area = overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (screen.id, area) }
        }
        return best?.id
    }

    /// 현재 구성의 기록을 갱신한다. 기록이 `limit`개를 넘으면 가장 오래된 것부터 지운다.
    static func remembering(_ records: [String: PlacementRecord], key: String, record: PlacementRecord) -> [String: PlacementRecord] {
        var next = records
        next[key] = record
        while next.count > limit, let oldest = next.min(by: { $0.value.updated < $1.value.updated })?.key {
            next.removeValue(forKey: oldest)
        }
        return next
    }

    /// 화면이 바뀐 뒤 펫을 둘 원점.
    /// 1) 현재 구성의 기록이 있고 그 화면이 연결돼 있으면 기록 위치
    /// 2) 펫이 있던 화면이 그대로면 그 화면 안으로 보정한 현재 위치
    /// 3) 주 화면에 남은 가장 최근 기록
    /// 4) 기존 `petX`, `petY`가 어느 화면에 걸치면 그 위치
    /// 5) 주 화면 오른쪽 아래 기본 위치
    static func resolve(screens: [PlacementScreen], pet: NSRect, previousScreenID: String?,
                        records: [String: PlacementRecord], legacyOrigin: NSPoint?) -> NSPoint {
        guard let main = screens.first else { return pet.origin }
        let side = pet.width
        if let record = records[configurationKey(screens)],
           let screen = screens.first(where: { $0.id == record.screenID }) {
            return origin(for: record, side: side, in: screen.visibleFrame)
        }
        let current: PlacementScreen?
        if let previousScreenID {
            current = screens.first { $0.id == previousScreenID }
        } else {
            current = screens.first { screen in
                let overlap = screen.visibleFrame.intersection(pet)
                return !overlap.isNull && overlap.width >= pet.width / 2 && overlap.height >= pet.height / 2
            }
        }
        if let current {
            return PetLayout.clampedOrigin(pet.origin, side: side, in: current.visibleFrame)
        }
        if let record = records.values.filter({ $0.screenID == main.id }).max(by: { $0.updated < $1.updated }) {
            return origin(for: record, side: side, in: main.visibleFrame)
        }
        if let legacyOrigin {
            let rect = NSRect(origin: legacyOrigin, size: pet.size)
            if let screen = screens.first(where: { $0.visibleFrame.intersects(rect) }) {
                return PetLayout.clampedOrigin(legacyOrigin, side: side, in: screen.visibleFrame)
            }
        }
        let vf = main.visibleFrame
        return PetLayout.clampedOrigin(NSPoint(x: vf.maxX - side - defaultInset, y: vf.minY + defaultInset), side: side, in: vf)
    }

    static func encode(_ records: [String: PlacementRecord]) -> [String: [String: Any]] {
        records.mapValues { ["screen": $0.screenID, "rx": $0.rx, "ry": $0.ry, "t": $0.updated] }
    }

    /// 저장된 사전을 읽는다. 형식이 맞지 않는 항목은 버린다.
    static func decode(_ raw: [String: Any]?) -> [String: PlacementRecord] {
        var result: [String: PlacementRecord] = [:]
        for (key, value) in raw ?? [:] {
            guard let dict = value as? [String: Any], let screen = dict["screen"] as? String,
                  let rx = dict["rx"] as? Double, let ry = dict["ry"] as? Double, let t = dict["t"] as? Double,
                  rx.isFinite, ry.isFinite, t.isFinite else { continue }
            result[key] = PlacementRecord(screenID: screen, rx: min(max(rx, 0), 1), ry: min(max(ry, 0), 1), updated: t)
        }
        return result
    }

    static func loadRecords() -> [String: PlacementRecord] {
        decode(UserDefaults.standard.dictionary(forKey: defaultsKey))
    }

    static func saveRecords(_ records: [String: PlacementRecord]) {
        UserDefaults.standard.set(encode(records), forKey: defaultsKey)
    }

    /// 연결된 화면 목록. 식별자는 연결을 뺐다 꽂아도 같은 CGDisplay UUID이고, 얻지 못하면 화면 번호를 쓴다.
    @MainActor
    static func liveScreens() -> [PlacementScreen] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let displayID = CGDirectDisplayID(number.uint32Value)
            var id = "display-\(displayID)"
            if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue(),
               let text = CFUUIDCreateString(nil, uuid) as String? {
                id = text
            }
            return PlacementScreen(id: id, frame: screen.frame, visibleFrame: screen.visibleFrame)
        }
    }
}

/// 펫 위치 기억 점검(`--check-placement`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 가짜 화면 배열로 계산만 확인하고 UserDefaults는 읽거나 쓰지 않는다.
enum PetPlacementCheck {
    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ actual: Bool) {
            if !actual {
                failures += 1
                print("실패: \(name)")
            }
        }
        func near(_ a: NSPoint, _ b: NSPoint) -> Bool { abs(a.x - b.x) < 0.5 && abs(a.y - b.y) < 0.5 }
        func inside(_ origin: NSPoint, side: CGFloat, screens: [PlacementScreen]) -> Bool {
            let rect = NSRect(origin: origin, size: NSSize(width: side, height: side))
            return screens.contains { s in
                rect.minX >= s.visibleFrame.minX - 0.01 && rect.maxX <= s.visibleFrame.maxX + 0.01
                    && rect.minY >= s.visibleFrame.minY - 0.01 && rect.maxY <= s.visibleFrame.maxY + 0.01
            }
        }

        let a = PlacementScreen(id: "AAAA-INTERNAL", frame: NSRect(x: 0, y: 0, width: 1440, height: 900),
                                visibleFrame: NSRect(x: 0, y: 0, width: 1440, height: 875))
        let b = PlacementScreen(id: "BBBB-EXTERNAL", frame: NSRect(x: 1440, y: -200, width: 2560, height: 1440),
                                visibleFrame: NSRect(x: 1440, y: -200, width: 2560, height: 1415))
        let both = [a, b]
        let side: CGFloat = 80
        func frame(_ o: NSPoint, _ s: CGFloat = side) -> NSRect { NSRect(origin: o, size: NSSize(width: s, height: s)) }
        func record(on screen: PlacementScreen, at o: NSPoint, t: Double, s: CGFloat = side) -> PlacementRecord {
            let r = PetPlacement.ratio(origin: o, side: s, in: screen.visibleFrame)
            return PlacementRecord(screenID: screen.id, rx: r.rx, ry: r.ry, updated: t)
        }

        expect("구성 키는 화면 순서와 무관", PetPlacement.configurationKey([a, b]) == PetPlacement.configurationKey([b, a]))
        expect("구성 키는 화면이 다르면 다름", PetPlacement.configurationKey([a, b]) != PetPlacement.configurationKey([a]))

        let onB = NSPoint(x: 3500, y: 200)
        let keyBoth = PetPlacement.configurationKey(both)
        let keyA = PetPlacement.configurationKey([a])
        let withExternal = PetPlacement.remembering([:], key: keyBoth, record: record(on: b, at: onB, t: 1))

        let afterUnplug = PetPlacement.resolve(screens: [a], pet: frame(onB), previousScreenID: b.id,
                                               records: withExternal, legacyOrigin: onB)
        let defaultOnA = NSPoint(x: 1440 - side - 24, y: 24)
        expect("외장 화면 제거 시 주 화면 안으로", inside(afterUnplug, side: side, screens: [a]))
        expect("기억도 기존 위치도 없으면 주 화면 오른쪽 아래", near(afterUnplug, defaultOnA))

        let withBoth = PetPlacement.remembering(withExternal, key: keyA, record: record(on: a, at: afterUnplug, t: 2))
        let afterReplug = PetPlacement.resolve(screens: both, pet: frame(afterUnplug), previousScreenID: a.id,
                                               records: withBoth, legacyOrigin: afterUnplug)
        expect("재연결 시 원래 위치 복귀", near(afterReplug, onB))

        let mainMemory = PetPlacement.remembering(withExternal, key: keyA, record: record(on: a, at: NSPoint(x: 100, y: 300), t: 3))
        let unplugWithMemory = PetPlacement.resolve(screens: [a], pet: frame(onB), previousScreenID: b.id,
                                                    records: mainMemory, legacyOrigin: onB)
        expect("주 화면 기억 위치 우선", near(unplugWithMemory, NSPoint(x: 100, y: 300)))

        let mainMemoryOtherKey = PetPlacement.remembering([:], key: "AAAA-INTERNAL|CCCC", record: record(on: a, at: NSPoint(x: 120, y: 340), t: 4))
        let unplugOtherKey = PetPlacement.resolve(screens: [a], pet: frame(onB), previousScreenID: b.id,
                                                  records: mainMemoryOtherKey, legacyOrigin: nil)
        expect("다른 구성에 남은 주 화면 기록 사용", near(unplugOtherKey, NSPoint(x: 120, y: 340)))

        let legacyOnly = PetPlacement.resolve(screens: [a], pet: frame(onB), previousScreenID: b.id,
                                              records: [:], legacyOrigin: NSPoint(x: 200, y: 300))
        expect("기억이 없으면 기존 petX, petY", near(legacyOnly, NSPoint(x: 200, y: 300)))

        let legacyOutside = PetPlacement.resolve(screens: [a], pet: frame(onB), previousScreenID: b.id,
                                                 records: [:], legacyOrigin: NSPoint(x: 5000, y: 5000))
        expect("기존 petX, petY도 화면 밖이면 기본 위치", near(legacyOutside, defaultOnA))

        let stays = PetPlacement.resolve(screens: both, pet: frame(NSPoint(x: 100, y: 100)), previousScreenID: a.id,
                                         records: [:], legacyOrigin: nil)
        expect("펫이 있던 화면이 그대로면 위치 유지", near(stays, NSPoint(x: 100, y: 100)))

        let bigA = PlacementScreen(id: a.id, frame: NSRect(x: 0, y: 0, width: 1920, height: 1080),
                                   visibleFrame: NSRect(x: 0, y: 0, width: 1920, height: 1055))
        let startRecord = record(on: a, at: NSPoint(x: 720, y: 437), t: 5)
        let resized = PetPlacement.resolve(screens: [bigA], pet: frame(NSPoint(x: 720, y: 437)), previousScreenID: a.id,
                                           records: [keyA: startRecord], legacyOrigin: nil)
        let expected = NSPoint(x: CGFloat(startRecord.rx) * (1920 - side), y: CGFloat(startRecord.ry) * (1055 - side))
        expect("해상도가 바뀌어도 상대 위치 유지", near(resized, expected))

        var many: [String: PlacementRecord] = [:]
        for i in 1...10 {
            many = PetPlacement.remembering(many, key: "k\(i)", record: PlacementRecord(screenID: a.id, rx: 0, ry: 0, updated: Double(i)))
        }
        expect("기록 8개 상한", many.count == PetPlacement.limit)
        expect("오래된 기록부터 삭제", many["k1"] == nil && many["k2"] == nil && many["k3"] != nil && many["k10"] != nil)
        many = PetPlacement.remembering(many, key: "k5", record: PlacementRecord(screenID: a.id, rx: 1, ry: 1, updated: 11))
        expect("같은 키는 개수를 늘리지 않고 갱신", many.count == PetPlacement.limit && many["k5"]?.rx == 1)
        many = PetPlacement.remembering(many, key: "k11", record: PlacementRecord(screenID: a.id, rx: 0, ry: 0, updated: 12))
        expect("갱신한 기록은 늦게 지워짐", many["k5"] != nil && many["k3"] == nil)

        let roundTrip = PetPlacement.decode(PetPlacement.encode(withBoth))
        expect("저장 형식 왕복", roundTrip == withBoth)
        let broken = PetPlacement.decode(["x": ["screen": "A"], "y": "text", "z": ["screen": "A", "rx": 2.0, "ry": -1.0, "t": 1.0]])
        expect("형식이 틀린 항목은 버리고 범위 밖 비율은 보정", broken.count == 1 && broken["z"]?.rx == 1 && broken["z"]?.ry == 0)

        let extremes: [NSPoint] = [NSPoint(x: -9000, y: -9000), NSPoint(x: 9000, y: 9000), NSPoint(x: 1430, y: 870),
                                   NSPoint(x: 3990, y: 1200), NSPoint(x: 0, y: 0)]
        let configs: [(String, [PlacementScreen])] = [("둘", both), ("내장", [a]), ("외장만", [b]), ("확대", [bigA])]
        var insideFailures = 0
        for s in [48, 80, 200, 640] {
            let sd = CGFloat(s)
            for (_, screens) in configs {
                for prev in [a.id, b.id, nil] as [String?] {
                    for o in extremes {
                        for legacy in [o, nil] as [NSPoint?] {
                            let records = PetPlacement.remembering([:], key: PetPlacement.configurationKey(screens),
                                                                   record: PlacementRecord(screenID: screens[0].id, rx: 1.4, ry: -0.3, updated: 1))
                            for rec in [records, [:]] {
                                let out = PetPlacement.resolve(screens: screens, pet: frame(o, sd), previousScreenID: prev,
                                                               records: rec, legacyOrigin: legacy)
                                if !inside(out, side: sd, screens: screens) { insideFailures += 1 }
                            }
                        }
                    }
                }
            }
        }
        expect("펫이 visibleFrame 밖으로 나가지 않음(\(insideFailures)건 벗어남)", insideFailures == 0)

        print(failures == 0 ? "위치 기억 점검 통과" : "위치 기억 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }
}
