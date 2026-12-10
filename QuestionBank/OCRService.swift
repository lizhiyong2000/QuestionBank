//
//  OCRService.swift
//  QuestionBank
//
//  本地 Vision 文字识别为默认方案；可在设置里启用 OpenAI 兼容接口的大模型识别。
//

import Foundation
import Vision
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Security

enum OCRError: LocalizedError {
    case invalidImage
    case remoteFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取这张图片。"
        case .remoteFailed(let message):
            return "大模型识别失败：\(message)。可在设置中关闭大模型识别，改用本地识别。"
        }
    }
}

enum OCRService {
    static func recognizeText(in image: CGImage) async throws -> String {
        let config = LLMSettings.current
        if config.isReady {
            do {
                return try await RemoteOCR.recognize(image: image, config: config)
            } catch {
                throw OCRError.remoteFailed(error.localizedDescription)
            }
        }
        return try recognizeLocally(image)
    }

    static func recognizeLocally(_ image: CGImage) throws -> String {
        layoutText(from: try recognizeLocalLines(image))
    }

    static func recognizeLocalLines(_ image: CGImage) throws -> [OCRTextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        request.revision = VNRecognizeTextRequestRevision3

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        return (request.results ?? []).compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return OCRTextLine(text: text, box: observation.boundingBox)
        }
    }

    // MARK: - 版面整理

    static func layoutText(from lines: [OCRTextLine]) -> String {
        orderedLineGroups(lines)
            .map { $0.map(\.text).joined(separator: " ") }
            .joined(separator: "\n")
    }

    /// 按阅读顺序返回行分组；每组内的行已按横坐标排序。
    static func orderedLineGroups(_ lines: [OCRTextLine]) -> [[OCRTextLine]] {
        guard !lines.isEmpty else { return [] }
        if let columns = splitColumns(lines) {
            return orderedRows(columns.left) + orderedRows(columns.right)
        }
        return orderedRows(lines)
    }

    /// 只处理典型双栏：所有文本块都在中线两侧，且两侧都有足够内容。
    private static func splitColumns(_ lines: [OCRTextLine]) -> (left: [OCRTextLine], right: [OCRTextLine])? {
        guard lines.count >= 8 else { return nil }
        let left = lines.filter { $0.box.maxX <= 0.53 }
        let right = lines.filter { $0.box.minX >= 0.47 }
        guard left.count + right.count == lines.count else { return nil }
        guard left.count >= max(3, lines.count / 4), right.count >= max(3, lines.count / 4) else { return nil }
        guard let leftMax = left.map(\.box.maxX).max(),
              let rightMin = right.map(\.box.minX).min(),
              leftMax < rightMin - 0.015 else { return nil }
        return (left, right)
    }

    private static func orderedRows(_ lines: [OCRTextLine]) -> [[OCRTextLine]] {
        let sorted = lines.sorted { $0.box.midY > $1.box.midY }
        var rows: [[OCRTextLine]] = []

        for line in sorted {
            if let last = rows.last, let first = last.first, abs(first.box.midY - line.box.midY) < 0.012 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }

        return rows.map { row in
            row.sorted { $0.box.minX < $1.box.minX }
        }
    }
}

struct OCRTextLine {
    let text: String
    let box: CGRect
}

// MARK: - 大模型识别

struct LLMConfig {
    var enabled: Bool
    var endpoint: String
    var model: String
    var apiKey: String

    var isReady: Bool {
        enabled
            && !endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.isEmpty
    }
}

enum LLMSettings {
    static let enabledKey = "llm.enabled"
    static let endpointKey = "llm.endpoint"
    static let modelKey = "llm.model"

    static var current: LLMConfig {
        let defaults = UserDefaults.standard
        return LLMConfig(
            enabled: defaults.bool(forKey: enabledKey),
            endpoint: defaults.string(forKey: endpointKey) ?? "https://api.openai.com/v1/chat/completions",
            model: defaults.string(forKey: modelKey) ?? "",
            apiKey: KeychainStore.read() ?? ""
        )
    }
}

enum RemoteOCR {
    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            struct ContentPart: Encodable {
                let type: String
                let text: String?
                let image_url: ImageURL?
            }
            struct ImageURL: Encodable {
                let url: String
            }
            let role: String
            let content: [ContentPart]
        }
        let model: String
        let messages: [Message]
        let temperature: Double
        let max_tokens: Int
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]
    }

    static func recognize(image: CGImage, config: LLMConfig) async throws -> String {
        guard let jpeg = encodeJPEG(image) else { throw OCRError.invalidImage }
        let base64 = jpeg.base64EncodedString()
        let prompt = """
        请把这张试卷图片完整转写为纯文本，尽量保持原有阅读顺序：
        1. 保留题号、选项 A/B/C/D、答案、解析等标记；
        2. 数学公式用 LaTeX 写在 $...$ 中，不要用图片或 Markdown 表格；
        3. 不要添加额外解释，不要使用代码围栏。
        如果一页里有多道题，请连续输出，不要漏题。
        """

        let body = ChatRequest(
            model: config.model,
            messages: [
                .init(
                    role: "user",
                    content: [
                        .init(type: "text", text: prompt, image_url: nil),
                        .init(type: "image_url", text: nil, image_url: .init(url: "data:image/jpeg;base64,\(base64)"))
                    ]
                )
            ],
            temperature: 0,
            max_tokens: 4096
        )

        var endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !endpoint.lowercased().hasSuffix("/chat/completions") {
            endpoint = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
        }
        guard let url = URL(string: endpoint) else {
            throw NSError(domain: "QuestionBank.RemoteOCR", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "接口地址无效"
            ])
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 180
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "QuestionBank.RemoteOCR", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "未收到服务器响应"
            ])
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String(data: data.prefix(300), encoding: .utf8) ?? ""
            throw NSError(domain: "QuestionBank.RemoteOCR", code: Int(http.statusCode), userInfo: [
                NSLocalizedDescriptionKey: "HTTP \(http.statusCode) \(detail)"
            ])
        }

        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        let content = decoded.choices.first?.message.content ?? ""
        let cleaned = stripCodeFences(content).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw NSError(domain: "QuestionBank.RemoteOCR", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "返回内容为空"
            ])
        }
        return cleaned
    }

    private static func encodeJPEG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.85]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func stripCodeFences(_ text: String) -> String {
        var result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("```") {
            if let firstNewline = result.firstIndex(of: "\n") {
                result = String(result[result.index(after: firstNewline)...])
            }
            if result.hasSuffix("```") {
                result = String(result.dropLast(3))
            }
        }
        return result
    }
}

// MARK: - Keychain

enum KeychainStore {
    private static let service = "com.qb.QuestionBank.llm"
    private static let account = "api-key"

    static func save(_ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
