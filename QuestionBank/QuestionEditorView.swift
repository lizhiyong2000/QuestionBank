//
//  QuestionEditorView.swift
//  QuestionBank
//
//  题目编辑区：左侧字段编辑，右侧 LaTeX 实时预览。
//

import SwiftUI
import SwiftData
import AppKit

struct QuestionEditorView: View {
    @Bindable var question: Question
    @Environment(\.modelContext) private var context

    @State private var showPreview = true
    @State private var copied = false

    var body: some View {
        HSplitView {
            editorPane
                .frame(minWidth: 360, idealWidth: 460)

            if showPreview {
                QuestionPreviewPanel(question: question)
                    .frame(minWidth: 300, idealWidth: 420)
            }
        }
        .navigationTitle(question.bank?.name ?? "题目")
        .toolbar {
            ToolbarItemGroup {
                Button(action: copyLaTeX) {
                    Label(copied ? "已拷贝" : "拷贝 LaTeX", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .help("把这道题复制为 LaTeX 片段")

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showPreview.toggle()
                    }
                } label: {
                    Label(showPreview ? "隐藏预览" : "显示预览", systemImage: showPreview ? "eye.slash" : "eye")
                }
                .help(showPreview ? "隐藏 LaTeX 预览" : "显示 LaTeX 预览")
            }
        }
        .onDisappear {
            question.touch()
            try? context.save()
        }
    }

    private var editorPane: some View {
        Form {
            Section("题目信息") {
                Picker("题型", selection: $question.type) {
                    ForEach(QuestionType.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }

                LabeledContent("难度") {
                    Stepper(value: $question.difficulty, in: 0...5) {
                        Text(question.difficulty == 0 ? "未设置" : "\(question.difficulty) / 5")
                            .monospacedDigit()
                    }
                }

                LabeledContent("标签") {
                    TextField("用逗号分隔，如 函数, 单调性", text: tagBinding)
                        .labelsHidden()
                }

                LabeledContent("来源") {
                    TextField("如 2024 上海高考", text: $question.source)
                        .labelsHidden()
                }
            }

            Section {
                LaTeXTextEditor(
                    text: $question.stem,
                    placeholder: "输入题干，行内公式用 $...$，独立公式用 $$...$$",
                    minHeight: 150
                )
            } header: {
                Text("题干")
            } footer: {
                Text("支持标准 LaTeX 数学写法，例如 $\\frac{1}{2}$、$\\sqrt{x}$、$\\angle ABC$。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if question.type.isChoice {
                Section("选项") {
                    optionsEditor
                }
            }

            Section("答案") {
                LaTeXTextEditor(
                    text: $question.answer,
                    placeholder: question.type.isChoice ? "单选填 A，多选填 ABD" : "参考答案，可留空",
                    minHeight: 64
                )
            }

            Section("解析 / 解题步骤") {
                LaTeXTextEditor(
                    text: $question.solution,
                    placeholder: "解题步骤、关键推导或点评",
                    minHeight: 140
                )
            }
        }
        .formStyle(.grouped)
        .onChange(of: question.type) { _, newType in
            if newType.isChoice, question.options.isEmpty {
                question.options = ["", "", "", ""]
                question.touch()
            }
        }
    }

    private var tagBinding: Binding<String> {
        Binding(
            get: { question.tags.joined(separator: ", ") },
            set: { newValue in
                question.tags = newValue
                    .split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "、" })
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                question.touch()
            }
        )
    }

    private var optionsEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(question.options.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Text(Question.optionLabel(for: index))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, alignment: .leading)

                    TextField("选项内容", text: Binding(
                        get: {
                            question.options.indices.contains(index) ? question.options[index] : ""
                        },
                        set: { newValue in
                            guard question.options.indices.contains(index) else { return }
                            question.options[index] = newValue
                            question.touch()
                        }
                    ))

                    Button {
                        guard question.options.indices.contains(index) else { return }
                        question.options.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("删除这个选项")
                }
            }

            HStack {
                Button {
                    question.options.append("")
                } label: {
                    Label("添加选项", systemImage: "plus")
                }
                .buttonStyle(.borderless)

                Spacer()

                Text("答案用字母表示")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
    }

    private func copyLaTeX() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(LaTeXExporter.snippet(for: question), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }
}

struct LaTeXTextEditor: View {
    @Binding var text: String
    var placeholder: String
    var minHeight: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced))
                .lineSpacing(3)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: minHeight)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color(nsColor: .separatorColor), lineWidth: 0.8)
                )

            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 13)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct QuestionPreviewPanel: View {
    let question: Question
    @State private var html = ""

    private var signature: String {
        [
            question.typeRaw,
            question.stem,
            question.options.joined(separator: "\u{1F}"),
            question.answer,
            question.solution,
            String(question.difficulty),
            question.tags.joined(separator: ","),
            question.source
        ].joined(separator: "\u{1E}")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Label("预览", systemImage: "eye")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("MathJax 离线渲染")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            LaTeXPreviewView(html: html)
        }
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: signature) {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            html = LaTeXRenderer.html(for: LaTeXRenderer.Snapshot(question: question))
        }
    }
}
