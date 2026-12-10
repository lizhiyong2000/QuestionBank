//
//  Models.swift
//  QuestionBank
//
//  数据模型：题库与题目。数据库是唯一真源，LaTeX 是编辑语言与导出格式。
//

import Foundation
import SwiftData

enum QuestionType: String, CaseIterable, Codable, Identifiable {
    case singleChoice = "single"
    case multipleChoice = "multiple"
    case fillBlank = "fill"
    case solution = "solution"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .singleChoice: return "单选题"
        case .multipleChoice: return "多选题"
        case .fillBlank: return "填空题"
        case .solution: return "解答题"
        }
    }

    var shortTitle: String {
        switch self {
        case .singleChoice: return "单选"
        case .multipleChoice: return "多选"
        case .fillBlank: return "填空"
        case .solution: return "解答"
        }
    }

    var systemImage: String {
        switch self {
        case .singleChoice: return "list.bullet.circle"
        case .multipleChoice: return "checklist"
        case .fillBlank: return "rectangle.and.pencil.and.ellipsis"
        case .solution: return "function"
        }
    }

    var isChoice: Bool {
        self == .singleChoice || self == .multipleChoice
    }

    /// 写入 .tex 元数据时使用的标签
    var latexTag: String {
        switch self {
        case .singleChoice: return "single-choice"
        case .multipleChoice: return "multiple-choice"
        case .fillBlank: return "fill-in-blank"
        case .solution: return "solution"
        }
    }
}

@Model
final class Bank {
    @Attribute(.unique) var id: UUID
    var name: String
    var note: String
    var createdAt: Date

    @Relationship(deleteRule: .cascade, inverse: \Question.bank)
    var questions: [Question] = []

    init(name: String, note: String = "") {
        self.id = UUID()
        self.name = name
        self.note = note
        self.createdAt = Date()
    }

    var questionCount: Int { questions.count }
}

@Model
final class Question {
    @Attribute(.unique) var id: UUID
    var typeRaw: String
    var stem: String
    var options: [String]
    var answer: String
    var solution: String
    var tags: [String]
    var difficulty: Int
    var source: String
    var orderIndex: Int
    var createdAt: Date
    var updatedAt: Date
    var bank: Bank?

    init(
        type: QuestionType,
        stem: String,
        options: [String] = [],
        answer: String = "",
        solution: String = "",
        tags: [String] = [],
        difficulty: Int = 0,
        source: String = "",
        orderIndex: Int = 0,
        bank: Bank? = nil
    ) {
        self.id = UUID()
        self.typeRaw = type.rawValue
        self.stem = stem
        self.options = options
        self.answer = answer
        self.solution = solution
        self.tags = tags
        self.difficulty = max(0, min(5, difficulty))
        self.source = source
        self.orderIndex = orderIndex
        self.createdAt = Date()
        self.updatedAt = Date()
        self.bank = bank
    }

    var type: QuestionType {
        get { QuestionType(rawValue: typeRaw) ?? .solution }
        set {
            typeRaw = newValue.rawValue
            touch()
        }
    }

    var optionLabels: [String] {
        options.indices.map { Question.optionLabel(for: $0) }
    }

    func touch() {
        updatedAt = Date()
    }

    static func optionLabel(for index: Int) -> String {
        guard index >= 0 else { return "?" }
        if index < 26 {
            return String(UnicodeScalar(UInt8(65 + index)))
        }
        return "\(index + 1)"
    }

    /// 列表里展示的一句话题干：去掉常见 LaTeX 标记，压缩空白。
    var plainStemPreview: String {
        PlainTextPreview.make(from: stem, limit: 120)
    }

    var tagText: String {
        tags.joined(separator: ", ")
    }
}

enum PlainTextPreview {
    static func make(from latex: String, limit: Int = 120) -> String {
        var text = latex
        let patterns: [(String, String)] = [
            ("\\\\[a-zA-Z]+\\*?(\\[[^\\]]*\\])?", ""),   // 去掉命令名
            ("\\$\\$?", ""),                              // 去掉数学定界符
            ("\\\\[()\\[\\]]", ""),
            ("[{}]", ""),
            ("\\s+", " ")
        ]
        for (pattern, replacement) in patterns {
            text = text.replacingOccurrences(
                of: pattern,
                with: replacement,
                options: .regularExpression
            )
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > limit {
            text = String(text.prefix(limit)) + "…"
        }
        return text
    }
}
