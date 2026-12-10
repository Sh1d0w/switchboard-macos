import Foundation
import Testing
@testable import Switchboard

/// The desktop's `hexColorRules` table, case for case.
@Suite struct HexColorTests {
    static let cases: [(String, [String])] = [
        ("#ff8800", ["0:#ff8800"]),
        ("#abc", []),
        ("#abcd", []),
        ("#ff8800cc", ["0:#ff8800cc"]),
        ("#1234567", []),
        ("issue #123 fixed", []),
        ("a#ff8800", []),
        ("path/#ff8800", []),
        ("&#123456;", []),
        ("##ff8800", []),
        ("#ff8800x", []),
        ("#ff8800_", []),
        ("color: #FF8800;", ["7:#ff8800"]),
        ("see https://x.dev/?c=#aabbcc", []),
        ("www.x.dev/#aabbcc", []),
        ("https://x.dev/#aabbcc #ff8800 www.x.dev/#aabbcc\twww.x.dev/#aabbcc\n#00ff00", ["22:#ff8800", "66:#00ff00"]),
        ("`#fff` and #fff", ["1:#ffffff"]),
        ("`#ff8800`", ["1:#ff8800"]),
        ("```\n#ff8800\n```\n#00ff00", ["16:#00ff00"]),
        ("~~~css\n#ff8800", []),
        ("``a ` #ff8800``", ["6:#ff8800"]),
        ("`unclosed #ff8800", ["10:#ff8800"]),
        ("(#ff8800)", ["1:#ff8800"]),
        ("#ff8800, #00ff00.", ["0:#ff8800", "9:#00ff00"]),
        ("[#ff0000](https://x.dev)", ["1:#ff0000"]),
        ("#ff8800\n#abc", ["0:#ff8800"]),
        ("    ```\n#ff8800", ["8:#ff8800"]),
        ("`#abcd` `#12345`", ["1:#aabbccdd"]),
    ]

    @Test(arguments: cases)
    func plainText(text: String, want: [String]) {
        #expect(HexColors.inPlainText(text).map { "\($0.start):\($0.color)" } == want)
    }

    @Test func longRunIsLinear() {
        let run = String(repeating: ",#ff8800", count: 40_000)
        let t = Date()
        #expect(HexColors.inPlainText(run).count == 40_000)
        #expect(Date().timeIntervalSince(t) < 1)
    }

    @Test func parse() {
        let typed: [(String, String)] = [
            ("#ABC", "#aabbcc"), ("abc", "#aabbcc"), ("ff8800", "#ff8800"), (" #ff8800 ", "#ff8800"), ("#ff88", "#ffff8888"),
            ("#ff8800cc", "#ff8800cc"), ("##fff", ""), ("#ggg", ""), ("", ""), ("#", ""), ("#12345", ""), ("#ff 88 00", ""),
        ]
        for (i, o) in typed { #expect(HexColors.parse(i) == o, "\(i)") }
        #expect(HexColors.css("#ff8800") == "rgb(255, 136, 0)")
        #expect(HexColors.css("#ff880080") == "rgba(255, 136, 0, 0.5)")
        #expect(HexColors.css("#00000000") == "rgba(0, 0, 0, 0)")
        #expect(HexColors.css("#fff") == "rgb(255, 255, 255)")
    }

    @Test func recent() {
        #expect(HexColors.remembered(["#111111", "#222222"], "#222222") == ["#222222", "#111111"])
        #expect(HexColors.remembered(["#1", "#ABC"], "#ff8800") == ["#ff8800", "#aabbcc"])
        let many = (0..<10).map { "#" + String(repeating: "\($0)", count: 6) }
        #expect(HexColors.remembered(many, "#abcdef").count == 8)
    }
}
