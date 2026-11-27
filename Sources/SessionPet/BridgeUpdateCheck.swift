import CryptoKit
import Foundation

/// 다리 버전 점검(`--check-update-bridge`). `SESSIONPET_TEST_HOOKS=1`이 있어야 한다.
/// 피드 주소, 분산 알림 이름, 업데이트 파일의 번들 ID 허용 범위, 교체 스크립트의 LaunchAgent 라벨 교체와 되돌림을 확인한다.
/// 교체 스크립트는 임시 폴더를 HOME으로 두고 `launchctl`, `open`, `codesign`을 가짜 명령으로 바꿔 돌린다. 실제 `~/Applications`, LaunchAgent, 설정은 건드리지 않는다.
enum BridgeUpdateCheck {
    private static let oldId = AppIdentity.legacyBundleId
    private static let newId = AppIdentity.bundleId

    static func run() -> Int32 {
        var failures = 0
        func expect(_ name: String, _ ok: Bool) {
            if !ok {
                failures += 1
                print("실패: \(name)")
            }
        }

        checkFeed(expect)
        checkAliases(expect)

        let root = NSTemporaryDirectory() + "sessionpet-bridge-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        checkBundleIds(root: root + "/verify", expect)
        checkInstaller(root: root + "/apply", expect)

        print(failures == 0 ? "다리 버전 점검 통과" : "다리 버전 점검 실패 \(failures)건")
        return failures == 0 ? 0 : 1
    }

    private static func checkFeed(_ expect: (String, Bool) -> Void) {
        let base = URL(string: OnlineUpdate.defaultFeed)!
        let releases = "https://github.com/week-ends/session-pet-releases/releases/"
        expect("피드 파일 이름은 latest-v2.json", OnlineUpdate.feedName == "latest-v2.json")
        expect("피드 주소는 latest/download/latest-v2.json",
               OnlineUpdate.feedURL(base).absoluteString == releases + "latest/download/latest-v2.json")
        expect("서명 주소는 태그 폴더의 latest-v2.json.sig",
               OnlineUpdate.sigURL(base, version: "2.4.5")?.absoluteString == releases + "download/v2.4.5/latest-v2.json.sig")
        expect("태그 방식에서 version 형식이 틀리면 서명 주소 없음", OnlineUpdate.sigURL(base, version: "2.4") == nil)
        let local = URL(string: "http://127.0.0.1:8123/feed/")!
        expect("태그 방식이 아니면 같은 폴더의 latest-v2.json.sig",
               OnlineUpdate.sigURL(local, version: nil)?.absoluteString == "http://127.0.0.1:8123/feed/latest-v2.json.sig")
        if OnlineUpdate.feedBase == base {
            let r = OnlineRelease(version: "2.4.5", minVersion: nil, zipName: "SessionPet-2.4.5.zip", zipSha256: "", zipSize: 0, notes: "", publishedAt: "")
            expect("zip 주소는 태그 고정 주소",
                   OnlineUpdate.downloadURL(r)?.absoluteString == releases + "download/v2.4.5/SessionPet-2.4.5.zip")
        } else {
            print("건너뜀: SESSIONPET_UPDATE_FEED가 있어 zip 주소 확인을 하지 않음")
        }
    }

    private static func checkAliases(_ expect: (String, Bool) -> Void) {
        let both = [oldId + ".reveal", newId + ".reveal"].sorted()
        expect("옛 접두어 알림은 옛·새 이름 둘 다 받음", UpdateKit.notificationAliases(oldId + ".reveal").sorted() == both)
        expect("새 접두어 알림도 옛·새 이름 둘 다 받음", UpdateKit.notificationAliases(newId + ".reveal").sorted() == both)
        expect("접두어가 다른 이름은 그대로", UpdateKit.notificationAliases("com.example.other.reveal") == ["com.example.other.reveal"])
        expect("번들 ID와 이름만 겹치는 접두어는 그대로", UpdateKit.notificationAliases(oldId + "x.reveal") == [oldId + "x.reveal"])
    }

    private static func checkBundleIds(root: String, _ expect: (String, Bool) -> Void) {
        let key = Curve25519.Signing.PrivateKey()
        let other = Curve25519.Signing.PrivateKey()
        func verdict(_ name: String, manifestId: String, plistId: String, signer: Curve25519.Signing.PrivateKey? = nil) -> Error? {
            let dir = "\(root)/\(name)"
            guard let pkg = makePackage(dir: dir, manifestId: manifestId, plistId: plistId, version: "99.0.0", key: signer ?? key) else {
                return UpdateError.badArchive
            }
            do {
                _ = try UpdateKit.verify(pkg.file, key: key.publicKey)
                return nil
            } catch {
                return error
            }
        }
        func isWrongBundle(_ e: Error?) -> Bool {
            if case UpdateError.wrongBundle = e as? UpdateError ?? .badArchive { return true }
            return false
        }
        expect("옛 ID 업데이트 허용", verdict("old", manifestId: oldId, plistId: oldId) == nil)
        expect("새 ID 업데이트 허용", verdict("new", manifestId: newId, plistId: newId) == nil)
        expect("모르는 ID 거부", isWrongBundle(verdict("unknown", manifestId: "com.example.other", plistId: "com.example.other")))
        expect("manifest는 새 ID, Info.plist는 옛 ID면 거부", isWrongBundle(verdict("mixed1", manifestId: newId, plistId: oldId)))
        expect("manifest는 옛 ID, Info.plist는 모르는 ID면 거부", isWrongBundle(verdict("mixed2", manifestId: oldId, plistId: "com.example.other")))
        let forged = verdict("forged", manifestId: newId, plistId: newId, signer: other)
        if case UpdateError.badSignature = forged as? UpdateError ?? .badArchive {
            expect("다른 키로 서명한 새 ID 업데이트 거부", true)
        } else {
            expect("다른 키로 서명한 새 ID 업데이트 거부", false)
        }
    }

    private struct Package {
        let file: URL
        let appSha256: String
        let fileSha256: String
    }

    static func writePlist(_ dict: [String: Any], to path: String) {
        guard let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
    }

    static func makeApp(at app: String, id: String, version: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: "\(app)/Contents/MacOS", withIntermediateDirectories: true)
        writePlist(["CFBundleIdentifier": id, "CFBundleShortVersionString": version], to: "\(app)/Contents/Info.plist")
        let bin = "\(app)/Contents/MacOS/SessionPet"
        try? Data("#!/bin/sh\nexit 0\n".utf8).write(to: URL(fileURLWithPath: bin))
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin)
    }

    /// manifest와 앱 Info.plist의 번들 ID를 따로 정한 업데이트 파일을 만든다.
    private static func makePackage(dir: String, manifestId: String, plistId: String, version: String,
                                    key: Curve25519.Signing.PrivateKey) -> Package? {
        let stage = "\(dir)/stage"
        makeApp(at: "\(stage)/SessionPet.app", id: plistId, version: version)
        guard let appSha = try? UpdateKit.appHash(URL(fileURLWithPath: "\(stage)/SessionPet.app", isDirectory: true)) else { return nil }
        let manifest = UpdateManifest(bundleId: manifestId, version: version, minVersion: nil, notes: "", appSha256: appSha)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? enc.encode(manifest), let sig = try? key.signature(for: data) else { return nil }
        try? data.write(to: URL(fileURLWithPath: "\(stage)/manifest.json"))
        try? Data((sig.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: "\(stage)/manifest.sig"))
        let out = "\(dir)/update.sessionpet-update"
        guard run("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", stage, out]) == 0,
              let file = FileManager.default.contents(atPath: out) else { return nil }
        let fileSha = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()
        return Package(file: URL(fileURLWithPath: out), appSha256: appSha, fileSha256: fileSha)
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String], env: [String: String]? = nil) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let env { p.environment = env }
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    static let launchctlStub = #"""
#!/bin/bash
S="$STUB_STATE"
echo "launchctl $*" >> "$S/calls.log"
case "$1" in
print)
    l="${2##*/}"
    [ -f "$S/loaded-$l" ] || exit 113
    if [ "$l" = "${STUB_DEAD_LABEL:-}" ]; then printf '\tstate = not running\n'; else printf '\tstate = running\n\tpid = 4242\n'; fi
    ;;
bootout)
    l="${2##*/}"
    [ -f "$S/loaded-$l" ] || exit 3
    /bin/rm -f "$S/loaded-$l"
    ;;
bootstrap)
    l="$(/usr/bin/plutil -extract Label raw -o - "$3")" || exit 5
    : > "$S/loaded-$l"
    ;;
kickstart)
    l="${3##*/}"
    [ -f "$S/loaded-$l" ] || exit 113
    ;;
esac
exit 0
"""#

    /// 교체 스크립트 한 번의 결과.
    private struct Outcome {
        let home: String
        let state: String
        func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: "\(home)/\(rel)") }
        func loaded(_ label: String) -> Bool { FileManager.default.fileExists(atPath: "\(state)/loaded-\(label)") }
        func plistString(_ rel: String, _ key: String) -> String? {
            NSDictionary(contentsOfFile: "\(home)/\(rel)")?[key] as? String
        }
        var appId: String? { plistString("Applications/SessionPet.app/Contents/Info.plist", "CFBundleIdentifier") }
        var result: String? {
            guard let data = FileManager.default.contents(atPath: "\(home)/Library/Application Support/SessionPet/update-result.json"),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return obj["result"] as? String
        }
        var log: String {
            (try? String(contentsOfFile: "\(home)/Library/Logs/SessionPet-update.log", encoding: .utf8)) ?? ""
        }
    }

    /// `fromId` 앱과 같은 라벨 LaunchAgent가 있는 HOME을 만들고 `newAppId` 앱으로 교체 스크립트를 돌린다.
    /// 라벨 인자는 앱이 실제로 넘기는 값(`AppIdentity.activeLaunchAgentLabel`)을 쓴다.
    private static func applyInSandbox(_ dir: String, fromId: String, fromVersion: String, newAppId: String, newVersion: String,
                                       deadLabel: String?) -> Outcome? {
        let fm = FileManager.default
        let home = "\(dir)/home"
        let stub = "\(dir)/bin"
        let state = "\(dir)/state"
        for d in [home + "/Applications", home + "/Library/LaunchAgents", stub, state] {
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
        }
        makeApp(at: "\(home)/Applications/SessionPet.app", id: fromId, version: fromVersion)
        writePlist([
            "Label": fromId,
            "ProgramArguments": ["\(home)/Applications/SessionPet.app/Contents/MacOS/SessionPet"],
            "RunAtLoad": true,
        ], to: "\(home)/Library/LaunchAgents/\(fromId).plist")
        fm.createFile(atPath: "\(state)/loaded-\(fromId)", contents: Data())
        let stubs = [
            "launchctl": launchctlStub,
            "open": "#!/bin/bash\necho \"open $*\" >> \"$STUB_STATE/calls.log\"\nexit 0\n",
            "codesign": "#!/bin/bash\nexit 0\n",
        ]
        for (name, body) in stubs {
            fm.createFile(atPath: "\(stub)/\(name)", contents: Data(body.utf8), attributes: [.posixPermissions: 0o755])
        }
        guard let pkg = makePackage(dir: "\(dir)/pkg", manifestId: newAppId, plistId: newAppId, version: newVersion,
                                    key: Curve25519.Signing.PrivateKey()),
              let hasher = Bundle.main.executableURL?.resolvingSymlinksInPath().path else { return nil }
        var env = ["HOME": home, "PATH": "\(stub):/usr/bin:/bin:/usr/sbin:/sbin", "STUB_STATE": state]
        if let deadLabel { env["STUB_DEAD_LABEL"] = deadLabel }
        run("/bin/bash", ["-c", UpdateKit.installerScript, "sessionpet-apply", "0", pkg.file.path, "", pkg.fileSha256,
                          pkg.appSha256, fromVersion, newVersion, hasher, AppIdentity.activeLaunchAgentLabel(home: home), newAppId], env: env)
        return Outcome(home: home, state: state)
    }

    private static func checkInstaller(root: String, _ expect: (String, Bool) -> Void) {
        let oldPlist = "Library/LaunchAgents/\(oldId).plist"
        let newPlist = "Library/LaunchAgents/\(newId).plist"
        let agentBackup = "Library/Application Support/SessionPet/backup/\(oldId).plist"

        if let o = applyInSandbox("\(root)/same", fromId: newId, fromVersion: "2.5.0", newAppId: newId, newVersion: "2.5.1", deadLabel: nil) {
            expect("같은 ID: 결과 updated", o.result == "updated")
            expect("같은 ID: 새 라벨 plist 유지", o.exists(newPlist) && !o.exists(oldPlist))
            expect("같은 ID: 새 라벨로 실행", o.loaded(newId) && !o.loaded(oldId))
        } else {
            expect("같은 ID: 시험 준비", false)
        }

        if let o = applyInSandbox("\(root)/switch", fromId: oldId, fromVersion: "2.4.5", newAppId: newId, newVersion: "2.5.0", deadLabel: nil) {
            expect("새 ID: 결과 updated", o.result == "updated")
            expect("새 ID: 앱이 새 ID", o.appId == newId)
            expect("새 ID: 새 라벨 plist 생성", o.plistString(newPlist, "Label") == newId)
            expect("새 ID: 새 plist의 실행 경로 유지",
                   (NSDictionary(contentsOfFile: "\(o.home)/\(newPlist)")?["ProgramArguments"] as? [String])?.first
                       == "\(o.home)/Applications/SessionPet.app/Contents/MacOS/SessionPet")
            expect("새 ID: 옛 라벨 plist는 LaunchAgents에서 빠지고 백업에 있음", !o.exists(oldPlist) && o.exists(agentBackup))
            expect("새 ID: 새 라벨만 실행", o.loaded(newId) && !o.loaded(oldId))
            expect("새 ID: 새 라벨로 건강 검사 성공 기록", o.log.contains("성공: 2.5.0 running (pid 4242, 라벨 \(newId))"))
        } else {
            expect("새 ID: 시험 준비", false)
        }

        if let o = applyInSandbox("\(root)/rollback", fromId: oldId, fromVersion: "2.4.5", newAppId: newId, newVersion: "2.5.0", deadLabel: newId) {
            expect("새 ID 실패: 결과 rolledBack", o.result == "rolledBack")
            expect("새 ID 실패: 옛 앱으로 되돌림", o.appId == oldId)
            expect("새 ID 실패: 옛 라벨 plist 복원", o.plistString(oldPlist, "Label") == oldId)
            expect("새 ID 실패: 새 라벨 plist 지움", !o.exists(newPlist))
            expect("새 ID 실패: 옛 라벨만 실행", o.loaded(oldId) && !o.loaded(newId))
            expect("새 ID 실패: 되돌린 앱 건강 검사 성공 기록", o.log.contains("되돌림 완료: 2.4.5 running"))
        } else {
            expect("새 ID 실패: 시험 준비", false)
        }
    }
}
