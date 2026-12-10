//
//  ImportSheet.swift
//  QuestionBank
//
//  导入流程：选择文件 → 识别/转换 → 切分复核 → 入库。
//

import SwiftUI
import SwiftData

@MainActor
struct ImportSheet: View {
    let request: ImportRequest
    var onImported: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Bank.createdAt) private var banks: [Bank]

    @State private var bankID: UUID?
    @State private var isWorking = false
    @State private var drafts: [QuestionDraft] = []
    @State private var progress: Double = 0
    @State private var statusText = "准备中…"
    @State private var errorMessage: String?
    @State private var workTask: Task<Void, Never>?

    private var selectedCount: Int {
        drafts.filter(\.selected).count
    }

    private var needsReviewCount: Int {
        drafts.filter { !$0.warnings.isEmpty }.count
    }

    private var selectedBank: Bank? {
        banks.first { $0.id == bankID } ?? banks.first
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            Group {
                if isWorking {
                    workingView
                } else if drafts.isEmpty {
                    if let errorMessage {
                        failureView(message: errorMessage)
                    } else {
                        readyView
                    }
                } else {
                    reviewView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            footer
        }
        .frame(width: 840, height: 640)
        .onAppear {
            if bankID == nil {
                bankID = request.initialBankID ?? banks.first?.id
            }
        }
        .onDisappear {
            workTask?.cancel()
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.and.arrow.down")
                .font(.title2)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("导入题目")
                    .font(.headline)
                Text("\(request.urls.count) 个文件 · 支持 PDF、图片、Word、RTF、纯文本")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                workTask?.cancel()
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var readyView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("待导入文件")
                        .font(.subheadline.weight(.semibold))
                    ForEach(request.urls, id: \.self) { url in
                        HStack(spacing: 8) {
                            Image(systemName: iconName(for: url))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            Text(url.lastPathComponent)
                                .lineLimit(1)
                            Spacer()
                            Text(url.pathExtension.uppercased())
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .font(.system(size: 13))
                        .padding(.vertical, 3)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("识别方式")
                        .font(.subheadline.weight(.semibold))
                    Text("PDF 与图片使用 Vision 本地 OCR，逐页识别；Word 文档优先解析正文与自动编号。识别结果会按题号、选项和答案标记自动切分，导入前可以在复核界面合并、拆分或删除。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if LLMSettings.current.isReady {
                        Label("已启用大模型识别，页面图片会发送到设置中的接口。", systemImage: "network")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Divider()

                bankSelection
            }
            .padding(20)
        }
    }

    private var workingView: some View {
        VStack(spacing: 18) {
            ProgressView(value: progress)
                .frame(width: 420)
            Text(statusText)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text("识别完成后会进入复核界面，不会直接写入题库。")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Button("取消识别") {
                workTask?.cancel()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failureView(message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 34))
                .foregroundStyle(.orange)
            Text("没有识别出题目")
                .font(.headline)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 560)
            HStack {
                Button("返回") {
                    errorMessage = nil
                    drafts = []
                }
                Button("重新识别") {
                    errorMessage = nil
                    startRecognition()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    private var reviewView: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("识别出 \(drafts.count) 道题，请核对切分结果")
                    .font(.subheadline.weight(.semibold))
                if needsReviewCount > 0 {
                    Label("\(needsReviewCount) 道需人工校正", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help("这些题目的公式排版在文字层被打散，导入后请逐条核对题干、选项与答案")
                }
                Spacer()
                Toggle("全选", isOn: selectAllBinding)
                    .toggleStyle(.checkbox)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }

            List {
                ForEach(Array(drafts.enumerated()), id: \.element.id) { index, _ in
                    DraftRow(
                        draft: $drafts[index],
                        canMergeUp: index > 0,
                        onMergeUp: { mergeUp(at: index) },
                        onDelete: { delete(at: index) }
                    )
                }
            }
            .listStyle(.inset)
        }
    }

    private var bankSelection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("导入到题库")
                .font(.subheadline.weight(.semibold))
            if banks.isEmpty {
                HStack {
                    Text("还没有题库。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("新建题库") {
                        createBank()
                    }
                }
            } else {
                Picker("导入到题库", selection: $bankID) {
                    ForEach(banks) { bank in
                        Text("\(bank.name)（\(bank.questions.count) 题）")
                            .tag(Optional(bank.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 320)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if drafts.isEmpty {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("开始识别") {
                    startRecognition()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(isWorking || request.urls.isEmpty)
            } else {
                Toggle("全选", isOn: selectAllBinding)
                    .toggleStyle(.checkbox)
                Text("已选 \(selectedCount) / \(drafts.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if banks.isEmpty {
                    Button("新建题库") { createBank() }
                } else {
                    Picker("导入到题库", selection: $bankID) {
                        ForEach(banks) { bank in
                            Text(bank.name).tag(Optional(bank.id))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }
                Button("重新识别") {
                    drafts = []
                    errorMessage = nil
                    startRecognition()
                }
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("导入 \(selectedCount) 道题") {
                    commit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(selectedCount == 0 || selectedBank == nil)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var selectAllBinding: Binding<Bool> {
        Binding(
            get: { !drafts.isEmpty && drafts.allSatisfy(\.selected) },
            set: { value in
                for index in drafts.indices {
                    drafts[index].selected = value
                }
            }
        )
    }

    private func iconName(for url: URL) -> String {
        switch ImportFileKind(url: url) {
        case .pdf:
            return "doc.richtext"
        case .image:
            return "photo"
        case .document:
            return "doc.text"
        case .plainText:
            return "text.alignleft"
        case nil:
            return "doc"
        }
    }

    // MARK: - 动作

    private func createBank() {
        let bank = Bank(name: "默认题库")
        context.insert(bank)
        try? context.save()
        bankID = bank.id
    }

    private func startRecognition() {
        guard !isWorking else { return }
        isWorking = true
        progress = 0
        statusText = "准备中…"
        errorMessage = nil
        drafts = []

        let urls = request.urls
        workTask = Task {
            var collected: [QuestionDraft] = []
            var failures: [String] = []

            for (index, url) in urls.enumerated() {
                if Task.isCancelled { break }
                do {
                    let text = try await DocumentTextExtractor.extract(from: url) { pageProgress, message in
                        Task { @MainActor in
                            let base = Double(index) / Double(max(urls.count, 1))
                            let span = 1.0 / Double(max(urls.count, 1))
                            progress = base + pageProgress * span
                            statusText = message
                        }
                    }
                    let source = url.deletingPathExtension().lastPathComponent
                    let parsed = QuestionSplitter.split(text: text, source: source)
                    if parsed.isEmpty {
                        failures.append("\(url.lastPathComponent)：没有切分出题目")
                    } else {
                        collected.append(contentsOf: parsed)
                    }
                } catch is CancellationError {
                    break
                } catch {
                    failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }

            if Task.isCancelled {
                isWorking = false
                workTask = nil
                return
            }

            drafts = collected
            isWorking = false
            workTask = nil

            if !failures.isEmpty {
                errorMessage = (collected.isEmpty ? "" : "部分文件未导入：\n")
                    + failures.joined(separator: "\n")
            }
            if collected.isEmpty && failures.isEmpty {
                errorMessage = "没有识别到可用的文字。"
            }
        }
    }

    private func mergeUp(at index: Int) {
        guard index > 0, drafts.indices.contains(index) else { return }
        let current = drafts.remove(at: index)
        var previous = drafts[index - 1]

        if !current.stem.isEmpty {
            previous.stem += (previous.stem.isEmpty ? "" : "\n") + current.stem
        }
        if !current.options.isEmpty {
            if previous.options.isEmpty {
                previous.options = current.options
                previous.type = current.type
            } else {
                previous.options.append(contentsOf: current.options)
            }
        }
        if !current.answer.isEmpty {
            previous.answer += (previous.answer.isEmpty ? "" : "\n") + current.answer
        }
        if !current.solution.isEmpty {
            previous.solution += (previous.solution.isEmpty ? "" : "\n") + current.solution
        }
        if !current.warnings.isEmpty {
            for warning in current.warnings where !previous.warnings.contains(warning) {
                previous.warnings.append(warning)
            }
        }
        drafts[index - 1] = previous
    }

    private func delete(at index: Int) {
        guard drafts.indices.contains(index) else { return }
        drafts.remove(at: index)
    }

    private func commit() {
        guard let bank = selectedBank else { return }
        let selected = drafts.filter(\.selected)
        guard !selected.isEmpty else { return }

        var order = bank.questions.map(\.orderIndex).max() ?? 0
        for draft in selected {
            order += 1
            let question = Question(
                type: draft.type,
                stem: draft.stem,
                options: draft.options,
                answer: draft.answer,
                solution: draft.solution,
                tags: [],
                difficulty: 0,
                source: draft.source,
                orderIndex: order,
                bank: bank
            )
            context.insert(question)
        }
        try? context.save()
        onImported(bank.id)
        dismiss()
    }
}

private struct DraftRow: View {
    @Binding var draft: QuestionDraft
    let canMergeUp: Bool
    let onMergeUp: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: $draft.selected)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Picker("题型", selection: $draft.type) {
                        ForEach(QuestionType.allCases) { type in
                            Text(type.title).tag(type)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)

                    Text(draft.source)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Spacer()

                    Button("合并到上一题", action: onMergeUp)
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .disabled(!canMergeUp)

                    Button(action: onDelete) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("删除这道题")
                }

                Text(draft.preview)
                    .font(.system(size: 12.5))
                    .lineLimit(3)
                    .foregroundStyle(.primary)

                HStack(spacing: 8) {
                    if !draft.options.isEmpty {
                        Text("\(draft.options.count) 个选项")
                    }
                    if !draft.answer.isEmpty {
                        Text("有答案")
                    }
                    if !draft.solution.isEmpty {
                        Text("有解析")
                    }
                    if !draft.warnings.isEmpty {
                        Label("需校正", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .help(draft.warnings.joined(separator: "\n"))
                    }
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 5)
    }
}
