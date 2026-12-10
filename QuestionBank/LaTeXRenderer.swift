//
//  LaTeXRenderer.swift
//  QuestionBank
//
//  把题目字段里的 LaTeX 文本转换为预览 HTML。数学部分交给内置的 MathJax 渲染，
//  文本部分处理常见的排版命令并做 HTML 转义。
//

import Foundation

enum LaTeXRenderer {
    struct Snapshot: Equatable {
        var type: QuestionType
        var stem: String
        var options: [String]
        var answer: String
        var solution: String
        var difficulty: Int
        var tags: [String]
        var source: String

        init(
            type: QuestionType,
            stem: String,
            options: [String],
            answer: String,
            solution: String,
            difficulty: Int = 0,
            tags: [String] = [],
            source: String = ""
        ) {
            self.type = type
            self.stem = stem
            self.options = options
            self.answer = answer
            self.solution = solution
            self.difficulty = difficulty
            self.tags = tags
            self.source = source
        }

        init(question: Question) {
            self.init(
                type: question.type,
                stem: question.stem,
                options: question.options,
                answer: question.answer,
                solution: question.solution,
                difficulty: question.difficulty,
                tags: question.tags,
                source: question.source
            )
        }
    }

    static func html(for snapshot: Snapshot) -> String {
        var parts: [String] = []

        var meta: [String] = ["<span class=\"q-type\">\(escapeHTML(snapshot.type.title))</span>"]
        if snapshot.difficulty > 0 {
            meta.append("<span class=\"q-diff\">难度 \(snapshot.difficulty)</span>")
        }
        for tag in snapshot.tags where !tag.isEmpty {
            meta.append("<span class=\"q-tag\">\(escapeHTML(tag))</span>")
        }
        if !snapshot.source.isEmpty {
            meta.append("<span class=\"q-source\">\(escapeHTML(snapshot.source))</span>")
        }
        parts.append("<div class=\"q-meta\">\(meta.joined())</div>")

        let stemHTML = LaTeXTextConverter.toHTML(snapshot.stem)
        if stemHTML.isEmpty {
            parts.append("<div class=\"q-stem\"><span class=\"q-placeholder\">在左侧输入题干，这里会实时显示预览。</span></div>")
        } else {
            parts.append("<div class=\"q-stem\">\(stemHTML)</div>")
        }

        if snapshot.type.isChoice, !snapshot.options.isEmpty {
            var rows: [String] = []
            for (index, option) in snapshot.options.enumerated() {
                let label = Question.optionLabel(for: index)
                rows.append(
                    "<div class=\"q-choice\"><span class=\"q-choice-label\">\(label)</span><span class=\"q-choice-body\">\(LaTeXTextConverter.toHTML(option))</span></div>"
                )
            }
            parts.append("<div class=\"q-choices\">\(rows.joined())</div>")
        }

        let answerHTML = LaTeXTextConverter.toHTML(snapshot.answer)
        if !answerHTML.isEmpty {
            let label = snapshot.type.isChoice ? "答案" : "参考答案"
            parts.append(
                "<div class=\"q-section\"><div class=\"q-section-label\">\(label)</div><div class=\"q-answer-body\">\(answerHTML)</div></div>"
            )
        }

        let solutionHTML = LaTeXTextConverter.toHTML(snapshot.solution)
        if !solutionHTML.isEmpty {
            parts.append(
                "<div class=\"q-section\"><div class=\"q-section-label\">解析</div><div class=\"q-solution-body\">\(solutionHTML)</div></div>"
            )
        }

        return parts.joined()
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

enum LaTeXTextConverter {
    private enum Segment {
        case text(String)
        case math(String)
    }

    static func toHTML(_ latex: String) -> String {
        let trimmed = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return segments(of: trimmed)
            .map { segment in
                switch segment {
                case .text(let text):
                    return renderText(text)
                case .math(let math):
                    return renderMath(math)
                }
            }
            .joined()
    }

    private static func segments(of input: String) -> [Segment] {
        let chars = Array(input)
        var result: [Segment] = []
        var buffer = ""
        var index = 0

        func flush() {
            if !buffer.isEmpty {
                result.append(.text(buffer))
                buffer = ""
            }
        }

        while index < chars.count {
            let char = chars[index]

            if char == "\\", index + 1 < chars.count,
               chars[index + 1] == "(" || chars[index + 1] == "[" {
                let opener = chars[index + 1]
                let closer: Character = opener == "(" ? ")" : "]"
                var cursor = index + 2
                var closingIndex: Int?
                while cursor + 1 < chars.count {
                    if chars[cursor] == "\\", chars[cursor + 1] == closer {
                        closingIndex = cursor
                        break
                    }
                    cursor += 1
                }
                if let closingIndex {
                    flush()
                    let end = closingIndex + 2
                    result.append(.math(String(chars[index..<end])))
                    index = end
                    continue
                }
            }

            if char == "$" {
                let isDisplay = index + 1 < chars.count && chars[index + 1] == "$"
                let delimiterLength = isDisplay ? 2 : 1
                var cursor = index + delimiterLength
                var closingIndex: Int?
                while cursor < chars.count {
                    if chars[cursor] == "$" {
                        if isDisplay {
                            if cursor + 1 < chars.count, chars[cursor + 1] == "$" {
                                closingIndex = cursor
                                break
                            }
                        } else {
                            closingIndex = cursor
                            break
                        }
                    }
                    cursor += 1
                }
                if let closingIndex {
                    flush()
                    let end = closingIndex + delimiterLength
                    result.append(.math(String(chars[index..<end])))
                    index = end
                    continue
                }
            }

            if char == "\\", index + 1 < chars.count {
                buffer.append(char)
                buffer.append(chars[index + 1])
                index += 2
                continue
            }

            buffer.append(char)
            index += 1
        }

        flush()
        return result
    }

    private static func renderMath(_ math: String) -> String {
        LaTeXRenderer.escapeHTML(math)
    }

    private static func renderText(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "\\$", with: "@@DOLLAR@@")
        text = text.replacingOccurrences(of: "\\%", with: "%")
        text = text.replacingOccurrences(of: "\\&", with: "&")
        text = text.replacingOccurrences(of: "\\_", with: "_")
        text = text.replacingOccurrences(of: "\\#", with: "#")
        text = LaTeXRenderer.escapeHTML(text)

        for _ in 0..<2 {
            text = replace(text, pattern: "\\\\textbf\\{([^{}]*)\\}", template: "<strong>$1</strong>")
            text = replace(text, pattern: "\\\\textit\\{([^{}]*)\\}", template: "<em>$1</em>")
            text = replace(text, pattern: "\\\\emph\\{([^{}]*)\\}", template: "<em>$1</em>")
            text = replace(text, pattern: "\\\\underline\\{([^{}]*)\\}", template: "<u>$1</u>")
            text = replace(text, pattern: "\\\\text\\{([^{}]*)\\}", template: "$1")
            text = replace(text, pattern: "\\\\mbox\\{([^{}]*)\\}", template: "$1")
        }

        text = text.replacingOccurrences(of: "\\{", with: "{")
        text = text.replacingOccurrences(of: "\\}", with: "}")
        text = text.replacingOccurrences(of: "@@DOLLAR@@", with: "&#36;")

        text = replace(text, pattern: "\\\\(?:noindent|indent|centering|smallskip|medskip|bigskip|quad|qquad|hfill|vfill|newpage|clearpage|newline)\\b", template: "")
        text = replace(text, pattern: "\\\\par\\b", template: "<br><br>")
        text = text.replacingOccurrences(of: "\\\\", with: "<br>")
        text = replace(text, pattern: "\\\\vspace\\{[^{}]*\\}", template: "")
        text = replace(text, pattern: "\\\\hspace\\{[^{}]*\\}", template: "")

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func replace(_ text: String, pattern: String, template: String) -> String {
        text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
}
