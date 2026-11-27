import AppKit
import SwiftUI

/// 스킨에 이미지를 넣는 칸. 기본 3칸(유휴, 작업, 대기)과 추가 5칸으로 이뤄진다.
enum SkinSlot: String, CaseIterable, Codable, Hashable, Sendable {
    case idle
    case working
    case waiting
    case permission
    case answer
    case subagent
    case done
    case usage

    /// 기본 3칸.
    static let basic: [SkinSlot] = [.idle, .working, .waiting]
    /// "더 많은 상태" 영역에 두는 칸.
    static let extra: [SkinSlot] = [.permission, .answer, .subagent, .done, .usage]

    init(_ state: SessionState) {
        switch state {
        case .idle: self = .idle
        case .working: self = .working
        case .waiting: self = .waiting
        }
    }

    init?(key: String) {
        let k = key.lowercased()
        if let s = SkinSlot(rawValue: k) { self = s; return }
        switch k {
        case "input": self = .answer
        case "subagents", "agent": self = .subagent
        case "complete", "finished": self = .done
        case "limit", "usage-alert": self = .usage
        default: return nil
        }
    }

    var key: String { rawValue }

    var label: String {
        switch self {
        case .idle: return "유휴"
        case .working: return "작업"
        case .waiting: return "대기"
        case .permission: return "권한 요청"
        case .answer: return "답 기다림"
        case .subagent: return "서브에이전트"
        case .done: return "완료 직후"
        case .usage: return "사용량 경고"
        }
    }

    /// 칸 아래에 보이는 짧은 설명.
    var hint: String {
        switch self {
        case .idle: return "할 일이 없을 때"
        case .working: return "Claude가 일하는 중"
        case .waiting: return "입력을 기다릴 때"
        case .permission: return "도구 실행 허락을 기다릴 때"
        case .answer: return "질문에 답을 기다릴 때"
        case .subagent: return "서브에이전트가 도는 중"
        case .done: return "작업이 끝난 순간 3초"
        case .usage: return "5시간 사용량 90% 이상"
        }
    }

    /// 비어 있을 때 대신 쓸 칸. nil이면 이 칸을 쓰지 않고 다음 순위 상태를 보여 준다.
    var fallback: SkinSlot? {
        switch self {
        case .permission, .answer: return .waiting
        case .subagent: return .working
        case .idle, .working, .waiting, .done, .usage: return nil
        }
    }

    /// 비어 있으면 건너뛰는 반응 칸인지.
    var isReaction: Bool { self == .done || self == .usage }

    /// 기본 캐릭터를 그릴 때 쓰는 세션 상태.
    var baseState: SessionState {
        switch self {
        case .idle, .done: return .idle
        case .working, .subagent, .usage: return .working
        case .waiting, .permission, .answer: return .waiting
        }
    }

    var defaultMotion: SkinMotion {
        switch self {
        case .idle: return .breathe
        case .working, .subagent: return .bounce
        case .waiting, .permission, .answer: return .sway
        case .done: return .pop
        case .usage: return .blink
        }
    }

    var defaultHalo: Bool { self == .waiting || self == .permission || self == .answer }
}

/// 이미지에 입히는 움직임.
enum SkinMotion: String, CaseIterable, Codable, Hashable, Sendable {
    case none
    case breathe
    case bounce
    case sway
    case float
    case rock
    case blink
    case pop

    var label: String {
        switch self {
        case .none: return "없음"
        case .breathe: return "숨쉬기"
        case .bounce: return "통통"
        case .sway: return "흔들기"
        case .float: return "둥둥"
        case .rock: return "회전 흔들기"
        case .blink: return "깜빡임"
        case .pop: return "팝"
        }
    }

    /// 속도 1배일 때 한 주기(초).
    var period: Double {
        switch self {
        case .none: return 2.0
        case .breathe: return 4.0
        case .bounce: return 2.7
        case .sway: return 2.0
        case .float: return 3.2
        case .rock: return 2.4
        case .blink: return 1.6
        case .pop: return 1.5
        }
    }

    var fps: Double { self == .breathe ? 15 : 24 }
}

/// 배경 제거 강도.
enum BackgroundMode: String, CaseIterable, Codable, Hashable, Sendable {
    case off
    case auto
    case strong

    var label: String {
        switch self {
        case .off: return "끔"
        case .auto: return "자동"
        case .strong: return "강하게"
        }
    }
}

/// 한 칸에 이미지가 여러 장일 때 보여 주는 방식.
enum SkinPlayback: String, CaseIterable, Codable, Hashable, Sendable {
    case alternate
    case frames

    var label: String {
        switch self {
        case .alternate: return "번갈아 보기"
        case .frames: return "프레임 애니메이션"
        }
    }
}

/// 대기 수 배지 위치.
enum BadgePosition: String, CaseIterable, Codable, Hashable, Sendable {
    case topRight
    case topLeft
    case hidden

    var label: String {
        switch self {
        case .topRight: return "오른쪽 위"
        case .topLeft: return "왼쪽 위"
        case .hidden: return "숨김"
        }
    }
}

/// 칸 하나(또는 스킨 전체 기본값)의 움직임과 이미지 조정. 모든 값은 선택이고, 비어 있으면 상위 값이나 기본값을 쓴다.
struct SlotStyle: Codable, Equatable, Hashable, Sendable {
    var motion: SkinMotion?
    /// 0.5~2배.
    var speed: Double?
    /// 0~2배.
    var strength: Double?
    var halo: Bool?
    /// `#RRGGBB`.
    var haloColor: String?
    var shadow: Bool?
    /// 50~150(%).
    var size: Double?
    /// 80pt 기준 가로 이동. 오른쪽이 +. -40~40.
    var offsetX: Double?
    /// 80pt 기준 세로 이동. 위쪽이 +. -40~40.
    var offsetY: Double?
    /// -180~180도. 시계 방향이 +.
    var rotation: Double?
    var flip: Bool?
    var background: BackgroundMode?
    /// 배경 제거 허용 오차. 5~120.
    var tolerance: Int?
    var playback: SkinPlayback?
    /// 프레임 애니메이션 속도. 1~30.
    var fps: Double?
    /// 표시할 때 알파 가장자리를 부드럽게 하는 강도(0~3픽셀). 0이면 끔. 비어 있으면 설정 창의 전체 강도를 따른다. 원본 파일은 바꾸지 않는다.
    var smoothEdges: SmoothRadius?

    var isEmpty: Bool { self == SlotStyle() }

    /// `self`에 값이 있으면 그것을, 없으면 `base` 값을 쓴다.
    func over(_ base: SlotStyle) -> SlotStyle {
        SlotStyle(
            motion: motion ?? base.motion, speed: speed ?? base.speed, strength: strength ?? base.strength,
            halo: halo ?? base.halo, haloColor: haloColor ?? base.haloColor, shadow: shadow ?? base.shadow,
            size: size ?? base.size, offsetX: offsetX ?? base.offsetX, offsetY: offsetY ?? base.offsetY,
            rotation: rotation ?? base.rotation, flip: flip ?? base.flip, background: background ?? base.background,
            tolerance: tolerance ?? base.tolerance, playback: playback ?? base.playback, fps: fps ?? base.fps,
            smoothEdges: smoothEdges ?? base.smoothEdges)
    }
}

/// 기본값까지 채운 최종 스타일.
struct ResolvedStyle: Equatable, Hashable {
    var motion: SkinMotion
    var speed: Double
    var strength: Double
    var halo: Bool
    var haloColor: RGBColor
    var shadow: Bool
    var size: Double
    var offsetX: Double
    var offsetY: Double
    var rotation: Double
    var flip: Bool
    var background: BackgroundMode
    var tolerance: Int
    var playback: SkinPlayback
    var fps: Double
    /// 가장자리를 부드럽게 하는 강도(0~3픽셀). 0이면 원본 그대로.
    var smoothRadius: Double

    static let defaultHaloColor = RGBColor(r: 1, g: 0.55, b: 0.2)

    /// `animated`는 원본이 GIF·APNG이거나 프레임 애니메이션 재생일 때 true다. 이때 움직임, 후광, 그림자의 기본값은 끔이다.
    /// `smoothGlobal`이 0이면 스킨별 설정과 무관하게 가장자리를 다듬지 않는다. 0보다 크면 스킨별 강도를 쓰고, 스킨에 값이 없으면 `smoothGlobal`을 쓴다. 기본값은 설정 창의 전체 강도다.
    init(slot: SkinSlot, manifest: SkinManifest, animated: Bool, smoothGlobal: Double = EdgeSmoothing.radius) {
        let own = manifest.slots?[slot.key] ?? SlotStyle()
        let merged = own.over(manifest.style ?? SlotStyle())
        motion = animated ? (own.motion ?? .none) : (merged.motion ?? slot.defaultMotion)
        speed = min(2, max(0.5, merged.speed ?? 1))
        strength = min(2, max(0, merged.strength ?? 1))
        halo = animated ? (own.halo ?? false) : (merged.halo ?? slot.defaultHalo)
        haloColor = merged.haloColor.flatMap(RGBColor.init(hex:)) ?? Self.defaultHaloColor
        shadow = animated ? (own.shadow ?? false) : (merged.shadow ?? true)
        size = min(150, max(50, merged.size ?? 100))
        offsetX = min(40, max(-40, merged.offsetX ?? 0))
        offsetY = min(40, max(-40, merged.offsetY ?? 0))
        rotation = min(180, max(-180, merged.rotation ?? 0))
        flip = (merged.flip ?? false) != (manifest.flip ?? false)
        background = merged.background ?? .auto
        tolerance = min(120, max(5, merged.tolerance ?? 30))
        playback = merged.playback ?? .alternate
        fps = min(30, max(1, merged.fps ?? 8))
        smoothRadius = EdgeSmoothing.resolve(global: smoothGlobal, skin: merged.smoothEdges?.radius)
    }

    /// 크기·위치·회전·반전이 모두 기본값이면 true.
    var isPlainPlacement: Bool { size == 100 && offsetX == 0 && offsetY == 0 && rotation == 0 }
}

/// 가장자리 부드럽게의 강도. skin.json에서는 숫자(0~3)로 쓰고, 0은 `false`로 써서 숫자를 모르는 구버전 앱도 끔으로 읽게 한다.
/// 읽을 때는 숫자와 구버전 Bool(`true`는 기본 강도 1, `false`는 0)을 모두 받는다.
struct SmoothRadius: Codable, Hashable {
    var radius: Double

    init(_ radius: Double) {
        self.radius = EdgeSmoothing.clamp(radius)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let flag = try? c.decode(Bool.self) {
            self.init(flag ? EdgeSmoother.defaultRadius : 0)
        } else {
            let value = try c.decode(Double.self)
            guard value.isFinite else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "유한한 숫자가 아님") }
            self.init(value)
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if radius <= 0 { try c.encode(false) } else { try c.encode(radius) }
    }
}

/// 가장자리 부드럽게의 전체 강도(0~3픽셀). 설정 창에서 바꾸고 저장 값이 없으면 1이다.
/// 0이면 모든 스킨을 원본 그대로 그린다. 0보다 크면 스킨별 강도(`SlotStyle.smoothEdges`)를 쓰고, 스킨에 값이 없으면 이 값을 쓴다.
/// 저장 키 `smoothEdgesAll`은 종전에 Bool이었다. 종전 값은 `true`가 1, `false`가 0으로 읽힌다.
enum EdgeSmoothing {
    static let defaultsKey = "smoothEdgesAll"
    static let step = 0.5

    static func clamp(_ value: Double) -> Double {
        min(EdgeSmoother.maxRadius, max(0, value))
    }

    static func resolve(global: Double, skin: Double?) -> Double {
        let g = clamp(global)
        guard g > 0 else { return 0 }
        return clamp(skin ?? g)
    }

    static func stored(_ raw: Any?) -> Double {
        guard let number = raw as? NSNumber else { return EdgeSmoother.defaultRadius }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? EdgeSmoother.defaultRadius : 0 }
        let value = number.doubleValue
        return value.isFinite ? clamp(value) : EdgeSmoother.defaultRadius
    }

    static var radius: Double {
        get {
            let raw = UserDefaults.standard.object(forKey: defaultsKey)
            let value = stored(raw)
            if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
                UserDefaults.standard.set(value, forKey: defaultsKey)
            }
            return value
        }
        set { UserDefaults.standard.set(clamp(newValue), forKey: defaultsKey) }
    }

    static func label(_ value: Double) -> String {
        value <= 0 ? "끔" : String(format: "%.1fpx", value)
    }
}

/// sRGB 색 한 개. skin.json에는 `#RRGGBB`로 쓴다.
struct RGBColor: Equatable, Hashable, Sendable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        r = Double((v >> 16) & 0xFF) / 255
        g = Double((v >> 8) & 0xFF) / 255
        b = Double(v & 0xFF) / 255
    }

    init(_ color: Color) {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .orange
        r = Double(ns.redComponent)
        g = Double(ns.greenComponent)
        b = Double(ns.blueComponent)
    }

    var hex: String {
        String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    func cgColor(_ alpha: Double) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: alpha) }
}

extension KeyedDecodingContainer {
    /// 값이 없거나, 형식이 다르거나, 앱이 모르는 열거값이면 nil을 돌려준다. 그 항목만 기본값으로 읽고 나머지는 그대로 읽게 한다.
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

extension SlotStyle {
    /// 항목마다 따로 읽는다. 모르는 움직임 종류 같은 값은 그 항목만 비워 기본값을 쓴다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            motion: c.lenient(SkinMotion.self, forKey: .motion), speed: c.lenient(Double.self, forKey: .speed),
            strength: c.lenient(Double.self, forKey: .strength), halo: c.lenient(Bool.self, forKey: .halo),
            haloColor: c.lenient(String.self, forKey: .haloColor), shadow: c.lenient(Bool.self, forKey: .shadow),
            size: c.lenient(Double.self, forKey: .size), offsetX: c.lenient(Double.self, forKey: .offsetX),
            offsetY: c.lenient(Double.self, forKey: .offsetY), rotation: c.lenient(Double.self, forKey: .rotation),
            flip: c.lenient(Bool.self, forKey: .flip), background: c.lenient(BackgroundMode.self, forKey: .background),
            tolerance: c.lenient(Int.self, forKey: .tolerance), playback: c.lenient(SkinPlayback.self, forKey: .playback),
            fps: c.lenient(Double.self, forKey: .fps), smoothEdges: c.lenient(SmoothRadius.self, forKey: .smoothEdges))
    }
}

/// 스킨 위에 얹는 소품 여섯 가지. 그림은 코드로 그린다.
enum SkinProp: String, CaseIterable, Codable, Hashable, Sendable {
    case ribbon
    case crown
    case sunglasses
    case heartPin
    case santaHat
    case flower

    var label: String {
        switch self {
        case .ribbon: return "리본"
        case .crown: return "왕관"
        case .sunglasses: return "선글라스"
        case .heartPin: return "하트 머리핀"
        case .santaHat: return "산타 모자"
        case .flower: return "꽃"
        }
    }
}

/// 소품을 놓는 높이. 스킨 이미지의 불투명 영역(알파 경계 상자) 위쪽 가운데를 기준으로 한다.
enum PropPlacement: String, CaseIterable, Codable, Hashable, Sendable {
    case headTop
    case forehead
    case faceCenter

    var label: String {
        switch self {
        case .headTop: return "머리 위"
        case .forehead: return "이마"
        case .faceCenter: return "얼굴 가운데"
        }
    }

    /// 경계 상자 위 가장자리에서 아래로 잰 소품 가운데의 위치(경계 상자 높이 비율). 머리 위는 소품 아랫부분이 가장자리에 걸치므로 0이다.
    var depth: Double {
        switch self {
        case .headTop: return 0
        case .forehead: return 0.2
        case .faceCenter: return 0.4
        }
    }
}

/// 소품 크기. 스킨 이미지의 불투명 영역 가로 폭에 대한 비율이다.
enum PropSize: String, CaseIterable, Codable, Hashable, Sendable {
    case small
    case normal
    case large

    var label: String {
        switch self {
        case .small: return "작게"
        case .normal: return "보통"
        case .large: return "크게"
        }
    }

    var widthFraction: Double {
        switch self {
        case .small: return 0.3
        case .normal: return 0.4
        case .large: return 0.52
        }
    }
}

/// 스킨 하나에 얹는 소품 설정. 내 컴퓨터의 skin.json에만 두고 내보내기와 상점 올리기에는 넣지 않는다.
struct AccessorySetting: Codable, Equatable, Hashable, Sendable {
    var prop: SkinProp?
    var placement: PropPlacement?
    var size: PropSize?

    init(prop: SkinProp? = nil, placement: PropPlacement? = nil, size: PropSize? = nil) {
        self.prop = prop
        self.placement = placement
        self.size = size
    }

    /// 항목마다 따로 읽는다. 모르는 값은 그 항목만 비운다.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(prop: c.lenient(SkinProp.self, forKey: .prop), placement: c.lenient(PropPlacement.self, forKey: .placement),
                  size: c.lenient(PropSize.self, forKey: .size))
    }

    /// 소품이 없으면 true. 위치와 크기만 남아 있어도 그릴 것이 없다.
    var isEmpty: Bool { prop == nil }
}
