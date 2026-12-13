// 메뉴 막대 앱의 끌어 놓기·실행 파일 규칙 시험 (tests/run_tests.sh [28]이 컴파일해서 실행)
// 실제 ~/VMShare는 건드리지 않고, 인자로 받은 임시 폴더 안에서만 만듭니다.
import Foundation

@main struct RulesTest {
    static func main() {
        let base = URL(fileURLWithPath: CommandLine.arguments[1])
        let fm = FileManager.default
        try? fm.removeItem(at: base)
        let home = base.appendingPathComponent("home")
        let root = home.appendingPathComponent("VMShare")
        let out = root.appendingPathComponent("윈도우로 보내기")
        try! fm.createDirectory(at: out, withIntermediateDirectories: true)
        let doc = home.appendingPathComponent("가계부.xlsx"); fm.createFile(atPath: doc.path, contents: Data("x".utf8))
        let inside = out.appendingPathComponent("a.txt"); fm.createFile(atPath: inside.path, contents: Data())
        let viaLink = home.appendingPathComponent("링크폴더")
        try! fm.createSymbolicLink(at: viaLink, withDestinationURL: root)
        let fileLink = home.appendingPathComponent("파일링크")
        try! fm.createSymbolicLink(at: fileLink, withDestinationURL: doc)
        var fails: [String] = []
        func expect(_ name: String, _ u: URL, refused: Bool) {
            let r = Model.refusal(for: u, root: root)
            if (r != nil) != refused { fails.append("\(name): \(r ?? "받음")") }
        }
        expect("보통 파일", doc, refused: false)
        expect("VMShare 폴더 자체", root, refused: true)
        expect("VMShare 폴더 안", inside, refused: true)
        expect("홈 폴더(VMShare를 품은 위쪽)", home, refused: true)
        expect("루트(/)", URL(fileURLWithPath: "/"), refused: true)
        expect("링크를 거친 VMShare 안 경로", viaLink.appendingPathComponent("윈도우로 보내기/a.txt"), refused: true)
        expect("대소문자만 다른 VMShare 경로", home.appendingPathComponent("vmshare/윈도우로 보내기/a.txt"), refused: true)
        expect("바로가기 파일", fileLink, refused: true)
        for n in [".env", "~$가계부.xlsx", "Thumbs.db", "다운.crdownload", "임시.tmp", "임시.TMP"] {
            expect("엔진이 보내지 않는 이름 \(n)", home.appendingPathComponent(n), refused: true)
        }
        expect("비슷하지만 보통 이름", home.appendingPathComponent("tmp자료.hwp"), refused: false)
        if Model.numbered("가.hwp", 2) != "가 (2).hwp" || Model.numbered("폴더", 3) != "폴더 (3)" { fails.append("이름 번호") }
        for n in ["설치.command", "x.app", "a.sh", "b.pkg"] where !Model.isRunnable(home.appendingPathComponent(n)) {
            fails.append("실행 파일로 보지 않음: \(n)")
        }
        if Model.isRunnable(doc) { fails.append("문서를 실행 파일로 봄") }
        try? fm.removeItem(at: base)
        if fails.isEmpty { print("OK") } else { print("실패:\n" + fails.joined(separator: "\n")); exit(1) }
    }
}
