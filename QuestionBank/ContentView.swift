//
//  ContentView.swift
//  QuestionBank
//
//  三栏主界面：题库/筛选侧栏、题目列表、题目编辑。
//

import SwiftUI
import SwiftData
import AppKit

enum SidebarFilter: Hashable {
    case all
    case bank(UUID)
    case type(QuestionType)
    case tag(String)
}

enum BankPrompt: Identifiable {
    case create
    case rename(Bank)

    var id: String {
        switch self {
        case .create: return "create"
        case .rename(let bank): return "rename-\(bank.id.uuidString)"
        }
    }
}

struct ExportBanner: Identifiable {
    let id = UUID()
    var message: String
    var folder: URL?
}

struct ContentView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Bank.createdAt)]) private var banks: [Bank]
    @Query(sort: [SortDescriptor(\Question.orderIndex), SortDescriptor(\Question.createdAt)])
    private var allQuestions: [Question]

    @State private var filter: SidebarFilter? = .all
    @State private var selectedQuestionID: UUID?
    @State private var searchText = ""
    @State private var importRequest: ImportRequest?
    @State private var bankPrompt: BankPrompt?
    @State private var bankToDelete: Bank?
    @State private var showDeleteQuestionAlert = false
    @State private var exportBanner: ExportBanner?

    private var selectedQuestion: Question? {
        guard let selectedQuestionID else { return nil }
        return allQuestions.first { $0.id == selectedQuestionID }
    }

    private var currentBank: Bank? {
        guard case .bank(let id)? = filter else { return nil }
        return banks.first { $0.id == id }
    }

    private var filterTitle: String {
        guard let filter else { return "题库" }
        switch filter {
        case .all:
            return "全部题目"
        case .bank(let id):
            return banks.first { $0.id == id }?.name ?? "题库"
        case .type(let type):
            return type.title
        case .tag(let tag):
            return "#\(tag)"
        }
    }

    private var filteredQuestions: [Question] {
        var result = allQuestions

        if let filter {
            switch filter {
            case .all:
                break
            case .bank(let id):
                result = result.filter { $0.bank?.id == id }
            case .type(let type):
                result = result.filter { $0.type == type }
            case .tag(let tag):
                result = result.filter { $0.tags.contains(tag) }
            }
        }

        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyword.isEmpty {
            result = result.filter { question in
                question.stem.localizedCaseInsensitiveContains(keyword)
                    || question.answer.localizedCaseInsensitiveContains(keyword)
                    || question.solution.localizedCaseInsensitiveContains(keyword)
                    || question.source.localizedCaseInsensitiveContains(keyword)
                    || question.tags.contains { $0.localizedCaseInsensitiveContains(keyword) }
                    || (question.bank?.name.localizedCaseInsensitiveContains(keyword) ?? false)
            }
        }
        return result
    }

    private var tagCounts: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for question in allQuestions {
            for tag in question.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { (tag: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                lhs.count == rhs.count ? lhs.tag < rhs.tag : lhs.count > rhs.count
            }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } content: {
            questionColumn
                .navigationSplitViewColumnWidth(min: 280, ideal: 350, max: 460)
        } detail: {
            detailColumn
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 1120, minHeight: 700)
        .task {
            ensureDefaultBank()
        }
        .onReceive(NotificationCenter.default.publisher(for: .newQuestionRequested)) { _ in
            addQuestion()
        }
        .onChange(of: filter) { _, _ in
            if let selectedQuestionID,
               !filteredQuestions.contains(where: { $0.id == selectedQuestionID }) {
                self.selectedQuestionID = nil
            }
        }
        .onChange(of: searchText) { _, _ in
            if let selectedQuestionID,
               !filteredQuestions.contains(where: { $0.id == selectedQuestionID }) {
                self.selectedQuestionID = nil
            }
        }
        .sheet(item: $importRequest) { request in
            ImportSheet(request: request) { bankID in
                filter = .bank(bankID)
                selectedQuestionID = nil
            }
            .modelContainer(context.container)
        }
        .sheet(item: $bankPrompt) { prompt in
            switch prompt {
            case .create:
                BankNameSheet(title: "新建题库", initialName: "新题库") { name in
                    let bank = Bank(name: name)
                    context.insert(bank)
                    try? context.save()
                    filter = .bank(bank.id)
                }
            case .rename(let bank):
                BankNameSheet(title: "重命名题库", initialName: bank.name) { name in
                    bank.name = name
                    try? context.save()
                }
            }
        }
        .alert(item: $exportBanner) { banner in
            if let folder = banner.folder {
                return Alert(
                    title: Text(banner.message),
                    message: Text(folder.path),
                    primaryButton: .default(Text("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    },
                    secondaryButton: .cancel(Text("好"))
                )
            }
            return Alert(title: Text(banner.message))
        }
    }

    // MARK: - 侧栏

    private var sidebar: some View {
        List(selection: $filter) {
            Section {
                sidebarRow(title: "全部题目", systemImage: "tray.full", count: allQuestions.count, tag: .all)

                ForEach(banks) { bank in
                    sidebarRow(
                        title: bank.name,
                        systemImage: "folder",
                        count: bank.questions.count,
                        tag: .bank(bank.id)
                    )
                    .contextMenu {
                        Button("重命名…") { bankPrompt = .rename(bank) }
                        Divider()
                        Button("删除题库…", role: .destructive) { bankToDelete = bank }
                    }
                }
            } header: {
                HStack {
                    Text("题库")
                    Spacer()
                    Button {
                        bankPrompt = .create
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("新建题库")
                }
            }

            Section("题型") {
                ForEach(QuestionType.allCases) { type in
                    sidebarRow(
                        title: type.title,
                        systemImage: type.systemImage,
                        count: count(for: .type(type)),
                        tag: .type(type)
                    )
                }
            }

            if !tagCounts.isEmpty {
                Section("标签") {
                    ForEach(tagCounts, id: \.tag) { entry in
                        sidebarRow(
                            title: entry.tag,
                            systemImage: "tag",
                            count: entry.count,
                            tag: .tag(entry.tag)
                        )
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("题库")
        .alert("删除题库？", isPresented: Binding(
            get: { bankToDelete != nil },
            set: { if !$0 { bankToDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let bank = bankToDelete {
                    if case .bank(let id)? = filter, id == bank.id {
                        filter = .all
                        selectedQuestionID = nil
                    }
                    context.delete(bank)
                    try? context.save()
                }
                bankToDelete = nil
            }
            Button("取消", role: .cancel) { bankToDelete = nil }
        } message: {
            if let bank = bankToDelete {
                Text("“\(bank.name)”中的 \(bank.questions.count) 道题会一并删除，且无法恢复。")
            }
        }
    }

    private func sidebarRow(title: String, systemImage: String, count: Int, tag: SidebarFilter) -> some View {
        HStack(spacing: 8) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .tag(tag)
    }

    private func count(for filter: SidebarFilter) -> Int {
        switch filter {
        case .all:
            return allQuestions.count
        case .bank(let id):
            return allQuestions.filter { $0.bank?.id == id }.count
        case .type(let type):
            return allQuestions.filter { $0.type == type }.count
        case .tag(let tag):
            return allQuestions.filter { $0.tags.contains(tag) }.count
        }
    }

    // MARK: - 中间列

    private var questionColumn: some View {
        Group {
            if filteredQuestions.isEmpty {
                ContentUnavailableView {
                    Label(searchText.isEmpty ? "这里还没有题目" : "没有找到匹配的题目", systemImage: "tray")
                } description: {
                    Text(searchText.isEmpty
                         ? "从 PDF、图片或 Word 文档导入，也可以手动新建一道题。"
                         : "换个关键词，或清空搜索条件试试。")
                } actions: {
                    if searchText.isEmpty {
                        Button("导入题目") { pickFiles() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else {
                List(selection: $selectedQuestionID) {
                    ForEach(filteredQuestions) { question in
                        QuestionRow(question: question)
                            .tag(question.id)
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle(filterTitle)
        .searchable(text: $searchText, placement: .toolbar, prompt: "搜索题干、标签、来源")
        .toolbar {
            ToolbarItemGroup {
                Button(action: pickFiles) {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .help("从 PDF、图片或 Word 文档导入题目（⌘I）")
                .keyboardShortcut("i", modifiers: .command)

                Button(action: addQuestion) {
                    Label("新建题目", systemImage: "plus")
                }
                .help("新建一道空白题目（⌘N）")
                .keyboardShortcut("n", modifiers: .command)

                Button {
                    showDeleteQuestionAlert = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(selectedQuestion == nil)
                .help("删除当前题目")

                Menu {
                    Button("导出当前题库…") {
                        if let bank = currentBank {
                            exportQuestions(bank.questions.sorted(by: { $0.orderIndex < $1.orderIndex }), name: bank.name)
                        }
                    }
                    .disabled(currentBank == nil || currentBank?.questions.isEmpty == true)

                    Button("导出筛选结果…") {
                        exportQuestions(filteredQuestions, name: filterTitle)
                    }
                    .disabled(filteredQuestions.isEmpty)

                    Divider()

                    Button("导出所选题目…") {
                        if let question = selectedQuestion {
                            exportQuestions([question], name: filterTitle)
                        }
                    }
                    .disabled(selectedQuestion == nil)
                } label: {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .help("导出为可编译的 LaTeX 工程")
            }
        }
        .alert("删除这道题？", isPresented: $showDeleteQuestionAlert) {
            Button("删除", role: .destructive) { deleteSelectedQuestion() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后无法从应用内恢复。")
        }
    }

    // MARK: - 详情列

    @ViewBuilder
    private var detailColumn: some View {
        if let question = selectedQuestion {
            QuestionEditorView(question: question)
                .id(question.id)
        } else {
            ContentUnavailableView {
                Label("选择一道题目", systemImage: "rectangle.and.pencil.and.ellipsis")
            } description: {
                Text("在中间列表中选择题目进行编辑；也可以导入一份试卷，自动识别多道题目。")
            }
        }
    }

    // MARK: - 操作

    private func ensureDefaultBank() {
        guard banks.isEmpty else { return }
        let bank = Bank(name: "默认题库")
        context.insert(bank)
        try? context.save()
    }

    private func addQuestion() {
        var bank = currentBank ?? banks.first
        if bank == nil {
            let created = Bank(name: "默认题库")
            context.insert(created)
            try? context.save()
            bank = created
        }
        guard let bank else { return }
        let nextOrder = (bank.questions.map(\.orderIndex).max() ?? 0) + 1
        let question = Question(type: .solution, stem: "", orderIndex: nextOrder, bank: bank)
        context.insert(question)
        try? context.save()
        filter = .bank(bank.id)
        selectedQuestionID = question.id
    }

    private func deleteSelectedQuestion() {
        guard let question = selectedQuestion else { return }
        context.delete(question)
        try? context.save()
        selectedQuestionID = nil
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.title = "选择要导入的试卷或图片"
        panel.message = "支持 PDF、扫描图片、Word 文档、RTF 和纯文本，可一次选择多个文件。"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = ImportRequest.supportedTypes
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importRequest = ImportRequest(
            urls: panel.urls,
            initialBankID: currentBank?.id ?? banks.first?.id
        )
    }

    private func exportQuestions(_ questions: [Question], name: String) {
        guard !questions.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "选择导出位置"
        panel.message = "会在所选文件夹中生成一个可直接编译的 LaTeX 工程文件夹。"
        panel.prompt = "导出到此文件夹"
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let parent = panel.url else { return }

        let didAccess = parent.startAccessingSecurityScopedResource()
        defer { if didAccess { parent.stopAccessingSecurityScopedResource() } }

        do {
            let result = try LaTeXExporter.export(questions: questions, name: name, to: parent)
            exportBanner = ExportBanner(message: "已导出 \(result.count) 道题", folder: result.folder)
        } catch {
            exportBanner = ExportBanner(message: "导出失败：\(error.localizedDescription)", folder: nil)
        }
    }
}

struct QuestionRow: View {
    let question: Question

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TypeBadge(type: question.type)
                if !question.source.isEmpty {
                    Text(question.source)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if question.difficulty > 0 {
                    DifficultyDots(value: question.difficulty)
                }
            }

            Text(question.plainStemPreview.isEmpty ? "（空题干）" : question.plainStemPreview)
                .font(.system(size: 13))
                .lineLimit(2)
                .foregroundStyle(question.plainStemPreview.isEmpty ? .secondary : .primary)

            if !question.tags.isEmpty {
                HStack(spacing: 5) {
                    ForEach(question.tags.prefix(3), id: \.self) { tag in
                        Text("#\(tag)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct TypeBadge: View {
    let type: QuestionType

    private var color: Color {
        switch type {
        case .singleChoice: return .blue
        case .multipleChoice: return .purple
        case .fillBlank: return .teal
        case .solution: return .orange
        }
    }

    var body: some View {
        Text(type.shortTitle)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.13)))
    }
}

struct DifficultyDots: View {
    let value: Int

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { index in
                Circle()
                    .fill(index < value ? Color.orange : Color.secondary.opacity(0.18))
                    .frame(width: 4, height: 4)
            }
        }
        .help("难度 \(value)/5")
    }
}

struct BankNameSheet: View {
    let title: String
    let initialName: String
    let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(title: String, initialName: String, onSave: @escaping (String) -> Void) {
        self.title = title
        self.initialName = initialName
        self.onSave = onSave
        _name = State(initialValue: initialName)
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.headline)
            TextField("题库名称", text: $name)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    onSave(trimmedName)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedName.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}
