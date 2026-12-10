//
//  QuestionSplitter.swift
//  QuestionBank
//
//  把 OCR / 文档提取出来的纯文本按题号、选项、答案标记切分成题目草稿。
//  规则是启发式的，导入后仍需要在复核界面里人工确认。
//

import Foundation

struct QuestionDraft: Identifiable, Equatable {
    let id: UUID
    var type: QuestionType
    var stem: String
    var options: [String]
    var answer: String
    var solution: String
    var source: String
    var selected: Bool
    /// 识别结果的可疑点，例如公式排版被打散、答案混入残留文本。
    var warnings: [String]

    init(
        id: UUID = UUID(),
        type: QuestionType,
        stem: String,
        options: [String] = [],
        answer: String = "",
        solution: String = "",
        source: String,
        selected: Bool = true,
        warnings: [String] = []
    ) {
        self.id = id
        self.type = type
        self.stem = stem
        self.options = options
        self.answer = answer
        self.solution = solution
        self.source = source
        self.selected = selected
        self.warnings = warnings
    }

    var preview: String {
        let text = PlainTextPreview.make(from: stem, limit: 180)
        return text.isEmpty ? "（空题干）" : text
    }
}

enum QuestionSplitter {
    // MARK: - 对外入口

    static func split(text: String, source: String) -> [QuestionDraft] {
        var lines = normalize(text)
        lines = dropFigureLabels(in: lines)
        lines = lines.filter { !isNoiseLine($0) }
        guard !lines.isEmpty else { return [] }

        let strongStarts = questionStartIndices(
            in: lines,
            regexes: strongStartRegexes,
            strictBody: true,
            sequenceFiltered: true
        )
        let weakStarts = questionStartIndices(
            in: lines,
            regexes: weakStartRegexes,
            strictBody: false,
            sequenceFiltered: false
        )
        let starts: [Int]
        if !strongStarts.isEmpty {
            starts = strongStarts
        } else if !weakStarts.isEmpty {
            starts = weakStarts
        } else {
            let whole = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !whole.isEmpty else { return [] }
            return [makeDraft(from: whole, source: source)].compactMap { $0 }
        }

        var drafts: [QuestionDraft] = []
        for (offset, start) in starts.enumerated() {
            let end = offset + 1 < starts.count ? starts[offset + 1] : lines.count
            guard start < end else { continue }
            let block = lines[start..<end].joined(separator: "\n")
            if let draft = makeDraft(from: block, source: source) {
                drafts.append(draft)
            }
        }
        return drafts
    }

    // MARK: - 行级清洗

    private static func normalize(_ text: String) -> [String] {
        text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isNoiseLine(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return false }

        if regexMatches(text, pattern: #"^第\s*\d+\s*页(\s*[，,]?\s*共\s*\d+\s*页)?$"#) {
            return true
        }
        // 注意：不能再把「只有一个数字」的行当页码丢弃。
        // 文字层里的分式、根号会被拆成独立短行（如 √11 与 6 分两行），
        // 一丢就把答案截断成 √11，看起来像「答案只识别了一半」。
        // 页码已经由「第 N 页」「…卷 N」两类规则清掉。
        if regexMatches(text, pattern: #"^\d{1,3}\s*/\s*\d{1,3}$"#) {
            return true
        }
        if text.count <= 20, regexMatches(text, pattern: #"^第\s*\d+\s*题?\s*图\s*\d*$"#) {
            return true
        }
        if regexMatches(text, pattern: #"^\s*\d{4}\s*年.*卷\s*\d{1,3}\s*$"#) {
            return true
        }
        if text.count <= 30, regexMatches(text, pattern: #"^\s*\d{4}\s*年.*卷"#) {
            return true
        }
        if regexMatches(text, pattern: #"^.*[试卷]\s*第\s*\d+\s*页\s*$"#) {
            return true
        }
        if text.count <= 40,
           regexMatches(text, pattern: #"^[一二三四五六七八九十]+\s*[、.．]\s*.*(单选题|多选题|选择题|填空题|解答题|判断题|计算题|简答题|综合题|证明题)"#) {
            return true
        }
        return false
    }

    /// 题图里的字母标注（C1、A1 B1、E、C、A B D）在文字层里是一行行独立的短文本，
    /// 混进题干后只剩噪音。只在「第 N 题图」标题附近才当作图注丢弃，
    /// 避免误伤答案里的 BC 这类纯字母短行。
    private static func dropFigureLabels(in lines: [String]) -> [String] {
        let captionIndices = lines.indices.filter { index in
            let text = lines[index].trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.count <= 24 else { return false }
            return regexMatches(text, pattern: #"^第\s*\d+\s*题?\s*图"#)
        }
        guard !captionIndices.isEmpty else { return lines }

        var drop = Set<Int>()
        for caption in captionIndices {
            let lower = max(0, caption - 8)
            let upper = min(lines.count - 1, caption + 4)
            for index in lower...upper where index != caption {
                if isFigureLabelLine(lines[index]) {
                    drop.insert(index)
                }
            }
        }
        guard !drop.isEmpty else { return lines }
        return lines.enumerated().filter { !drop.contains($0.offset) }.map(\.element)
    }

    private static func isFigureLabelLine(_ line: String) -> Bool {
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 14 else { return false }
        let tokens = text.split(separator: " ")
        guard (1...4).contains(tokens.count) else { return false }
        for token in tokens {
            var letters = 0
            var digits = 0
            for character in token {
                if character.isLetter { letters += 1 }
                else if character.isNumber { digits += 1 }
                else { return false }
            }
            guard (1...3).contains(letters), digits <= 2 else { return false }
        }
        return true
    }

    // MARK: - 题号检测

    private static let strongStartRegexes: [NSRegularExpression] = {
        [
            #"^\s*\d{1,3}\s*[.．、)）](?!\d)"#,
            #"^\s*第\s*[一二三四五六七八九十百零\d]{1,4}\s*[题小]"#,
            #"^\s*例(?:题)?\s*\d+"#
        ].compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private static let weakStartRegexes: [NSRegularExpression] = {
        [
            #"^\s*[（(]\s*\d{1,3}\s*[)）]"#,
            #"^\s*[一二三四五六七八九十]{1,3}\s*[、.．]"#,
            #"^\s*\d{1,3}\s*[.．、)）]"#
        ].compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    private struct StartCandidate {
        let index: Int
        let number: Int?
        let strongBody: Bool
    }

    private static func questionStartIndices(
        in lines: [String],
        regexes: [NSRegularExpression],
        strictBody: Bool,
        sequenceFiltered: Bool
    ) -> [Int] {
        var candidates: [StartCandidate] = []

        for (index, line) in lines.enumerated() {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            for regex in regexes {
                let range = NSRange(text.startIndex..., in: text)
                guard let match = regex.firstMatch(in: text, range: range) else { continue }
                guard let matchRange = Range(match.range, in: text) else { continue }
                let remainder = String(text[matchRange.upperBound...])
                    .trimmingCharacters(in: .whitespaces)

                if strictBody {
                    guard isPlausibleStrongStart(remainder) else { continue }
                } else {
                    guard !remainder.isEmpty else { continue }
                }

                let hasMarker = remainder.contains("（") || remainder.contains("(")
                    || remainder.contains("_") || remainder.contains("＿")
                let letters = remainder.filter { $0.isLetter }.count
                let strongBody = remainder.count >= 12 && (letters >= 6 || hasMarker)

                candidates.append(
                    StartCandidate(
                        index: index,
                        number: questionNumber(from: text),
                        strongBody: strongBody
                    )
                )
                break
            }
        }

        if sequenceFiltered, candidates.compactMap(\.number).count >= 2 {
            candidates = filterBySequence(candidates)
        }
        return candidates.map(\.index)
    }

    private static func isPlausibleStrongStart(_ remainder: String) -> Bool {
        let text = remainder.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 4 else { return false }
        let letters = text.filter { $0.isLetter }.count
        let hasMarker = text.contains("（") || text.contains("(")
            || text.contains("_") || text.contains("＿")
        return letters >= 3 || hasMarker
    }

    private static func filterBySequence(_ candidates: [StartCandidate]) -> [StartCandidate] {
        var result: [StartCandidate] = []
        var last = 0

        for candidate in candidates {
            guard let number = candidate.number, number > 0 else {
                result.append(candidate)
                continue
            }

            if last == 0 {
                result.append(candidate)
                last = number
                continue
            }

            if number == last + 1 {
                result.append(candidate)
                last = number
            } else if number > last + 1, number <= last + 3, candidate.strongBody {
                result.append(candidate)
                last = number
            }
        }
        return result
    }

    private static let questionNumberRegexes: [(regex: NSRegularExpression, chinese: Bool)] = [
        (try! NSRegularExpression(pattern: #"^\s*(\d{1,3})\s*[.．、)）](?!\d)"#), false),
        (try! NSRegularExpression(pattern: #"^\s*[（(]\s*(\d{1,3})\s*[)）]"#), false),
        (try! NSRegularExpression(pattern: #"^\s*第\s*([一二三四五六七八九十百零\d]{1,4})\s*[题小]"#), true),
        (try! NSRegularExpression(pattern: #"^\s*例(?:题)?\s*(\d+)"#), false),
        (try! NSRegularExpression(pattern: #"^\s*([一二三四五六七八九十]{1,3})\s*[、.．]"#), true)
    ]

    private static func questionNumber(from line: String) -> Int? {
        for entry in questionNumberRegexes {
            let range = NSRange(line.startIndex..., in: line)
            guard let match = entry.regex.firstMatch(in: line, range: range),
                  let numberRange = Range(match.range(at: 1), in: line) else { continue }
            let raw = String(line[numberRange])
            if entry.chinese {
                return chineseNumber(raw)
            }
            return Int(raw)
        }
        return nil
    }

    private static func chineseNumber(_ raw: String) -> Int? {
        if let value = Int(raw) {
            return value
        }
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        var result = 0
        var current = 0
        for character in raw {
            if let digit = digits[character] {
                current = digit
            } else if character == "十" {
                if current == 0 { current = 1 }
                result += current * 10
                current = 0
            } else if character == "百" {
                result += current * 100
                current = 0
            } else {
                return nil
            }
        }
        return result + current
    }

    // MARK: - 单题解析

    private static func makeDraft(from block: String, source: String) -> QuestionDraft? {
        let markers = parseMarkers(in: block)
        let questionText = markers.question

        let optionResult = parseOptions(in: questionText)
        let stem = stripLeadingQuestionNumber(optionResult.stem)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let options = optionResult.options

        var answer = markers.answer
            .trimmingCharacters(in: CharacterSet(charactersIn: "：: \n\t"))
        answer = cleanAnswer(answer)
        let solution = markers.solution
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if stem.isEmpty && options.isEmpty && answer.isEmpty && solution.isEmpty {
            return nil
        }

        let type = inferType(stem: stem, options: options, answer: answer)
        answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)

        return QuestionDraft(
            type: type,
            stem: stem,
            options: options,
            answer: answer,
            solution: solution,
            source: source,
            warnings: warningsFor(stem: stem, options: options, answer: answer)
        )
    }

    // MARK: - 可疑点标记

    private static let stackedMathGlyphs = Set<Character>(
        "⎧⎨⎩⎫⎬⎭⎛⎜⎝⎞⎟⎠⋮⋱"
    )

    private static func hasStackedMathJunk(_ text: String) -> Bool {
        text.contains { stackedMathGlyphs.contains($0) }
    }

    private static func warningsFor(stem: String, options: [String], answer: String) -> [String] {
        var warnings: [String] = []

        if hasStackedMathJunk(stem) || options.contains(where: hasStackedMathJunk) {
            warnings.append("公式里的大括号、矩阵类排版在文字层被打散，题干与选项需要手工校订")
        }
        if hasStackedMathJunk(answer) {
            warnings.append("答案里混入了公式碎片")
        }
        if answer.count > 60 {
            warnings.append("答案偏长，可能混入了后续内容")
        }
        if options.count >= 2, options.contains(where: \.isEmpty) {
            warnings.append("有选项内容为空，可能是切分错位")
        }
        return warnings
    }

    // MARK: - 答案清洗

    /// 选择题答案有时会把解析里的公式碎片带到下一行（如 “BC” 后面跟一段 “1 √3”）。
    /// 只在答案首行本身就是纯选项字母时，才丢掉后面不含任何文字的残行。
    private static func cleanAnswer(_ raw: String) -> String {
        var lines = raw.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let firstIndex = lines.firstIndex(where: { !$0.isEmpty }) else { return "" }

        let first = lines[firstIndex]
        if regexMatches(first, pattern: #"^[（(]?\s*[A-HＡ-Ｈ]{1,4}\s*[)）]?$"#) {
            lines = lines.enumerated()
                .filter { index, line in
                    guard index > firstIndex else { return true }
                    return line.contains(where: \.isLetter)
                }
                .map(\.element)
        }

        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private struct MarkerResult {
        var question: String
        var answer: String
        var solution: String
    }

    private enum MarkerKind {
        case answer
        case solution
    }

    private struct MarkerHit {
        let kind: MarkerKind
        let start: String.Index
        let end: String.Index
    }

    private static let answerMarkerRegex = try! NSRegularExpression(
        pattern: #"(?:【\s*(?:参考)?答案\s*】|(?:参考)?答案\s*[:：]|^\s*(?:参考)?答案\s+)"#,
        options: [.anchorsMatchLines]
    )

    private static let solutionMarkerRegex = try! NSRegularExpression(
        pattern: #"(?:【\s*(?:解析|详解|分析|解答|点睛|点评|思路)\s*】|(?:解析|详解|分析|解答|点睛|点评|思路)\s*[:：]|^\s*(?:解析|详解|分析|解答)\s+|^\s*解\s*[:：])"#,
        options: [.anchorsMatchLines]
    )

    private static func parseMarkers(in text: String) -> MarkerResult {
        var hits: [MarkerHit] = []

        for (regex, kind) in [(answerMarkerRegex, MarkerKind.answer), (solutionMarkerRegex, MarkerKind.solution)] {
            let range = NSRange(text.startIndex..., in: text)
            regex.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match,
                      let fullRange = Range(match.range, in: text) else { return }
                hits.append(MarkerHit(kind: kind, start: fullRange.lowerBound, end: fullRange.upperBound))
            }
        }

        hits.sort { $0.start < $1.start }
        guard let first = hits.first else {
            return MarkerResult(question: text, answer: "", solution: "")
        }

        var answer = ""
        var solution = ""
        for (index, hit) in hits.enumerated() {
            let contentEnd = index + 1 < hits.count ? hits[index + 1].start : text.endIndex
            guard hit.end <= contentEnd else { continue }
            let content = String(text[hit.end..<contentEnd])
            switch hit.kind {
            case .answer:
                answer += (answer.isEmpty ? "" : "\n") + content
            case .solution:
                solution += (solution.isEmpty ? "" : "\n") + content
            }
        }

        let question = String(text[..<first.start])
        return MarkerResult(question: question, answer: answer, solution: solution)
    }

    // MARK: - 选项解析

    private struct OptionResult {
        var stem: String
        var options: [String]
    }

    private struct OptionMark {
        let label: Character
        let markerStart: String.Index
        let contentStart: String.Index
    }

    private static let optionRegex = try! NSRegularExpression(
        pattern: #"(^|[\s。；;：:}）\]】])[（(]?([A-HＡ-Ｈ])[)）]?\s*[.．、)）]\s*"#
    )

    private static func parseOptions(in text: String) -> OptionResult {
        let marks = optionMarks(in: text)
        guard marks.count >= 2 else {
            return OptionResult(stem: text.trimmingCharacters(in: .whitespacesAndNewlines), options: [])
        }

        var firstMark: [Character: OptionMark] = [:]
        for mark in marks where firstMark[mark.label] == nil {
            firstMark[mark.label] = mark
        }
        guard let aMark = firstMark["A"] else {
            return OptionResult(stem: text.trimmingCharacters(in: .whitespacesAndNewlines), options: [])
        }

        var labels: [Character] = []
        var labelIndex = 0
        while let label = expectedLetter(for: labelIndex), firstMark[label] != nil {
            labels.append(label)
            labelIndex += 1
        }
        guard labels.count >= 2 else {
            return OptionResult(stem: text.trimmingCharacters(in: .whitespacesAndNewlines), options: [])
        }

        let sorted = marks.sorted { $0.markerStart < $1.markerStart }
        var contents: [Character: String] = [:]
        for (index, mark) in sorted.enumerated() {
            let end = index + 1 < sorted.count ? sorted[index + 1].markerStart : text.endIndex
            guard mark.contentStart <= end else { continue }
            let content = String(text[mark.contentStart..<end])
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { continue }
            if let existing = contents[mark.label] {
                contents[mark.label] = existing + " " + content
            } else {
                contents[mark.label] = content
            }
        }

        let options = labels.map { contents[$0] ?? "" }
        guard options.filter({ !$0.isEmpty }).count >= 2 else {
            return OptionResult(stem: text.trimmingCharacters(in: .whitespacesAndNewlines), options: [])
        }

        let stem = String(text[..<aMark.markerStart]).trimmingCharacters(in: .whitespacesAndNewlines)
        return OptionResult(stem: stem, options: options)
    }

    private static func optionMarks(in line: String) -> [OptionMark] {
        let range = NSRange(line.startIndex..., in: line)
        var marks: [OptionMark] = []
        optionRegex.enumerateMatches(in: line, range: range) { match, _, _ in
            guard let match,
                  let prefixRange = Range(match.range(at: 1), in: line),
                  let labelRange = Range(match.range(at: 2), in: line),
                  let fullRange = Range(match.range, in: line),
                  let label = normalizeLabel(String(line[labelRange])) else { return }

            marks.append(
                OptionMark(
                    label: label,
                    markerStart: prefixRange.upperBound,
                    contentStart: fullRange.upperBound
                )
            )
        }
        return marks
    }

    private static func normalizeLabel(_ raw: String) -> Character? {
        guard let character = raw.first else { return nil }
        if character >= "A", character <= "H" {
            return character
        }
        if let scalar = character.unicodeScalars.first,
           scalar.value >= 0xFF21, scalar.value <= 0xFF28 {
            if let ascii = UnicodeScalar(scalar.value - 0xFEE0) {
                return Character(String(ascii))
            }
        }
        return nil
    }

    private static func expectedLetter(for index: Int) -> Character? {
        guard index >= 0, index < 8 else { return nil }
        return Character(UnicodeScalar(UInt8(65 + index)))
    }

    // MARK: - 其他清洗

    private static let stripNumberRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:\d{1,3}\s*[.．、)）](?!\d)|[（(]\s*\d{1,3}\s*[)）]|第\s*[一二三四五六七八九十百零\d]{1,4}\s*[题小]\s*[.．、:：]?|例(?:题)?\s*\d+\s*[.．、:：]?)\s*"#
    )

    private static func stripLeadingQuestionNumber(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = stripNumberRegex.firstMatch(in: text, range: range),
              let matchRange = Range(match.range, in: text),
              matchRange.lowerBound == text.startIndex else {
            return text
        }
        return String(text[matchRange.upperBound...])
    }

    private static func inferType(stem: String, options: [String], answer: String) -> QuestionType {
        if options.count >= 2 {
            let letters = leadingChoiceLetters(answer)
            return letters.count > 1 ? .multipleChoice : .singleChoice
        }
        if regexMatches(stem, pattern: #"_{2,}|＿{2,}|[（(]\s*[)）]"#) {
            return .fillBlank
        }
        let hasShortAnswer = !answer.isEmpty && answer.count <= 40
        if hasShortAnswer,
           regexMatches(stem, pattern: #"(?:为|是|[=＝])\s*[．。_＿]"#) {
            return .fillBlank
        }
        return .solution
    }

    private static func leadingChoiceLetters(_ answer: String) -> [Character] {
        var result: [Character] = []
        for character in answer.uppercased() {
            if character >= "A", character <= "H" {
                result.append(character)
            } else if character.isWhitespace || character == "," || character == "，" || character == "、" || character == ";" || character == "；" {
                continue
            } else if character.isNumber {
                if result.isEmpty { continue } else { break }
            } else {
                if result.isEmpty { return [] }
                break
            }
        }
        return result
    }

    private static func regexMatches(_ text: String, pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
}
