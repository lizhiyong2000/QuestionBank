//
//  LaTeXExporter.swift
//  QuestionBank
//
//  把数据库里的题目导出为可编译的 ctexart LaTeX 工程。
//

import Foundation

struct LaTeXExportResult {
    let folder: URL
    let count: Int
}

enum LaTeXExportError: LocalizedError {
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .writeFailed(let message):
            return message
        }
    }
}

enum LaTeXExporter {
    static func snippet(for question: Question) -> String {
        var lines: [String] = []
        lines.append("% @type \(question.type.latexTag)")

        if question.difficulty > 0 {
            lines.append("% @difficulty \(question.difficulty)")
        }
        let tags = question.tags.map(cleanMeta).filter { !$0.isEmpty }
        if !tags.isEmpty {
            lines.append("% @tags \(tags.joined(separator: ", "))")
        }
        let source = cleanMeta(question.source)
        if !source.isEmpty {
            lines.append("% @source \(source)")
        }

        lines.append("\\begin{question}")
        lines.append(question.stem.trimmingCharacters(in: .whitespacesAndNewlines))
        lines.append("\\end{question}")

        if question.type.isChoice, !question.options.isEmpty {
            lines.append("\\begin{choices}")
            for option in question.options {
                lines.append("  \\item \(option.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            lines.append("\\end{choices}")
        }

        let answer = question.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !answer.isEmpty {
            lines.append("\\begin{answer}")
            lines.append(answer)
            lines.append("\\end{answer}")
        }

        let solution = question.solution.trimmingCharacters(in: .whitespacesAndNewlines)
        if !solution.isEmpty {
            lines.append("\\begin{solution}")
            lines.append(solution)
            lines.append("\\end{solution}")
        }

        return lines.joined(separator: "\n")
    }

    static func export(questions: [Question], name: String, to parent: URL) throws -> LaTeXExportResult {
        guard !questions.isEmpty else {
            throw LaTeXExportError.writeFailed("没有可导出的题目。")
        }

        let fileManager = FileManager.default
        let base = sanitizeFolderName(name)
        let stamp = timestamp()
        var folder = parent.appendingPathComponent("\(base)-LaTeX-\(stamp)", isDirectory: true)
        var suffix = 2
        while fileManager.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(base)-LaTeX-\(stamp)-\(suffix)", isDirectory: true)
            suffix += 1
        }

        let questionFolder = folder.appendingPathComponent("questions", isDirectory: true)
        do {
            try fileManager.createDirectory(at: questionFolder, withIntermediateDirectories: true)
        } catch {
            throw LaTeXExportError.writeFailed("无法创建导出目录：\(error.localizedDescription)")
        }

        let sorted = questions.sorted {
            $0.orderIndex == $1.orderIndex ? $0.createdAt < $1.createdAt : $0.orderIndex < $1.orderIndex
        }

        var inputs: [String] = []
        for (index, question) in sorted.enumerated() {
            let fileName = String(format: "q%03d.tex", index + 1)
            let fileURL = questionFolder.appendingPathComponent(fileName)
            do {
                try snippet(for: question).write(to: fileURL, atomically: true, encoding: .utf8)
            } catch {
                throw LaTeXExportError.writeFailed("写入 \(fileName) 失败：\(error.localizedDescription)")
            }
            inputs.append("\\input{questions/\(String(format: "q%03d", index + 1))}")
        }

        let preamble = preambleText()
        let main = mainText(title: name, inputs: inputs)

        do {
            try preamble.write(to: folder.appendingPathComponent("preamble.tex"), atomically: true, encoding: .utf8)
            try main.write(to: folder.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        } catch {
            throw LaTeXExportError.writeFailed("写入工程文件失败：\(error.localizedDescription)")
        }

        return LaTeXExportResult(folder: folder, count: sorted.count)
    }

    // MARK: - 模板

    private static func preambleText() -> String {
        """
        % 由 QuestionBank 导出
        \\usepackage{amsmath,amssymb}
        \\usepackage[a4paper,margin=2.2cm]{geometry}
        \\usepackage{enumitem}
        \\usepackage{xcolor}
        \\usepackage[hidelinks]{hyperref}

        \\newenvironment{question}{\\par\\medskip\\noindent}{\\par}
        \\newenvironment{choices}{\\begin{enumerate}[label=\\Alph*.,leftmargin=2em,itemsep=2pt,topsep=2pt]}{\\end{enumerate}}
        \\newenvironment{answer}{\\par\\smallskip\\noindent\\textbf{答案：}\\ignorespaces}{\\par}
        \\newenvironment{solution}{\\par\\smallskip\\noindent\\textbf{解析：}\\ignorespaces}{\\par}
        """
    }

    private static func mainText(title: String, inputs: [String]) -> String {
        var lines: [String] = []
        lines.append("\\documentclass[11pt,a4paper]{ctexart}")
        lines.append("\\input{preamble}")
        lines.append("\\title{\(escapeLaTeX(title))}")
        lines.append("\\author{}")
        lines.append("\\date{}")
        lines.append("")
        lines.append("\\begin{document}")
        lines.append("\\maketitle")
        lines.append("")
        lines.append("\\section*{题目}")
        lines.append("")
        lines.append(contentsOf: inputs)
        lines.append("")
        lines.append("\\end{document}")
        return lines.joined(separator: "\n")
    }

    // MARK: - 工具

    private static func cleanMeta(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeFolderName(_ name: String) -> String {
        var cleaned = name
        for character in ["/", ":", "\\", "?", "%", "*", "|", "\"", "<", ">"] {
            cleaned = cleaned.replacingOccurrences(of: character, with: "-")
        }
        cleaned = cleaned.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty {
            cleaned = "题库"
        }
        if cleaned.hasPrefix(".") {
            cleaned = String(cleaned.dropFirst())
        }
        if cleaned.count > 40 {
            cleaned = String(cleaned.prefix(40))
        }
        return cleaned
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }

    private static func escapeLaTeX(_ text: String) -> String {
        let placeholder = "\u{0001}"
        var result = text.replacingOccurrences(of: "\\", with: placeholder)
        let replacements: [(String, String)] = [
            ("&", "\\&"), ("%", "\\%"), ("$", "\\$"), ("#", "\\#"),
            ("_", "\\_"), ("{", "\\{"), ("}", "\\}"),
            ("~", "\\textasciitilde{}"), ("^", "\\textasciicircum{}")
        ]
        for (source, target) in replacements {
            result = result.replacingOccurrences(of: source, with: target)
        }
        result = result.replacingOccurrences(of: placeholder, with: "\\textbackslash{}")
        return result
    }
}
