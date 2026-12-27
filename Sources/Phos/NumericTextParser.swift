import Foundation

/// 数值文本解析：统一参数输入框与滑杆读数的合法性与夹紧规则。
/// 独立成文件，使 WorkspaceTokens 的 `ParameterInputPolicy` 可在不拉起整个
/// Models.swift 依赖图（EditParams / ToneCurve / …）的情况下被编译测试。
enum NumericTextParser {
    /// 只把明确等价的字符规范成 ASCII：数学/全角负号 → `-`，全角数字 → 0–9，全角小数点/逗号 → `.`/`,`。
    /// 不做模糊匹配（例如单位、科学计数、分隔符混用仍交给下面的校验拒绝）。
    static func normalizeEquivalentCharacters(_ input: String) -> String {
        let map: [Character: Character] = [
            "\u{2212}": "-", "\u{FF0D}": "-", "\u{FE63}": "-",
            "\u{FF0B}": "+", "\u{FF0E}": ".", "\u{FF0C}": ",", "\u{3000}": " ",
            "０": "0", "１": "1", "２": "2", "３": "3", "４": "4",
            "５": "5", "６": "6", "７": "7", "８": "8", "９": "9"
        ]
        return String(input.map { map[$0] ?? $0 })
    }

    /// 支持小数点或本地逗号小数的有限浮点数解析（拒绝同时含 `.` 与 `,` 及非有限值）。
    /// E04：数学负号（−）、全角负号、全角数字与全角小数点按等价写法接受。
    static func parseFiniteDouble(_ draft: String) -> Double? {
        var raw = normalizeEquivalentCharacters(draft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.contains(",") {
            guard !raw.contains(".") else { return nil }
            raw = raw.replacingOccurrences(of: ",", with: ".")
        }
        guard let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    /// 解析为保留两位小数并夹紧到范围的值，同时报告是否发生截断。
    static func parseClamped(_ draft: String, in range: ClosedRange<Double>) -> (value: Double, clamped: Bool)? {
        guard let rawValue = parseFiniteDouble(draft) else { return nil }
        let rounded = (rawValue * 100).rounded() / 100
        let clamped = rounded < range.lowerBound || rounded > range.upperBound
        return (min(max(rounded, range.lowerBound), range.upperBound), clamped)
    }
}
