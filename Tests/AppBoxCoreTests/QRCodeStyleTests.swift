import Testing

@testable import AppBoxCore

@Suite("二维码颜色：hex 互转")
struct QRColorHexTests {
    @Test("六位 hex：带不带 # 都能解析")
    func sixDigit() {
        let expected = QRColor(
            red: Double(0x12) / 255,
            green: Double(0xAB) / 255,
            blue: Double(0x34) / 255
        )
        #expect(QRColor(hex: "#12AB34") == expected)
        #expect(QRColor(hex: "12ab34") == expected)
    }

    @Test("三位 hex 按位展开")
    func threeDigit() {
        #expect(QRColor(hex: "#abc")?.hexString == "#AABBCC")
        #expect(QRColor(hex: "0f0")?.hexString == "#00FF00")
    }

    @Test("八位 hex 丢弃 alpha")
    func eightDigit() {
        #expect(QRColor(hex: "#000000FF")?.hexString == "#000000")
        #expect(QRColor(hex: "#FF000080")?.hexString == "#FF0000")
    }

    @Test("忽略首尾空白")
    func whitespace() {
        #expect(QRColor(hex: "  #12ab34  ")?.hexString == "#12AB34")
    }

    @Test("非法输入返回 nil")
    func invalid() {
        for text in ["", "#", "GGGGGG", "#12345", "#1234567", "0x123456", "12 34 56"] {
            #expect(QRColor(hex: text) == nil, "「\(text)」不该被当成合法颜色")
        }
    }

    @Test("hexString 与 rgbValue 往返一致")
    func roundTrip() {
        for rgb in [0x000000, 0xFFFFFF, 0x12AB34, 0x00FF80] {
            let color = QRColor(rgb: rgb)
            #expect(QRColor(hex: color.hexString) == color)
        }
    }
}