//
//  QuestionSplitterTests.swift
//  QuestionBankTests
//

import Testing
import Foundation
@testable import QuestionBank

struct QuestionSplitterTests {
    @Test func splitsChoiceQuestionsWithAnswers() {
        let text = """
        2024 学年数学试卷
        姓名：____ 班级：____

        1. 已知函数 $f(x)=x^2$，则 $f(2)=$（  ）
        A．2  B．4  C．6  D．8
        【答案】B
        【解析】$f(2)=4$。

        2. 下列说法正确的是（  ）
        A. 甲
        B. 乙
        C. 丙
        D. 丁
        答案：AC
        解析：略
        """

        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 2)
        #expect(drafts[0].type == .singleChoice)
        #expect(drafts[0].options == ["2", "4", "6", "8"])
        #expect(drafts[0].answer == "B")
        #expect(drafts[0].solution.contains("f(2)=4"))
        #expect(drafts[1].type == .multipleChoice)
        #expect(drafts[1].options == ["甲", "乙", "丙", "丁"])
        #expect(drafts[1].answer == "AC")
    }

    @Test func keepsSubQuestionsInsideOneQuestion() {
        let text = """
        17. 已知函数 $f(x)=x^2-2x$。
        （1）求 $f(x)$ 的最小值；
        （2）若 $f(x)=0$，求 $x$。

        18. 另一道题。
        """

        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 2)
        #expect(drafts[0].stem.contains("（1）"))
        #expect(drafts[0].stem.contains("（2）"))
        #expect(drafts[0].type == .solution)
    }

    @Test func detectsFillBlankAndDropsSectionHeaders() {
        let text = """
        一、选择题
        1. 下列说法正确的是（  ）
        A．甲  B．乙  C．丙  D．丁

        二、填空题
        2. 中国的首都是____。
        答案：北京
        """

        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 2)
        #expect(drafts[0].type == .singleChoice)
        #expect(drafts[1].type == .fillBlank)
        #expect(drafts[1].answer == "北京")
    }

    @Test func supportsInlineOptions() {
        let text = """
        3. 下列各数中最大的是（  ）
        A．1  B．2  C．3  D．4
        答案：D
        """

        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(drafts[0].options == ["1", "2", "3", "4"])
        #expect(drafts[0].answer == "D")
    }

    @Test func fallsBackToSingleDraftWithoutNumbering() {
        let text = "求函数 $y=x^2$ 在区间 $[0,1]$ 上的最大值。"
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(drafts[0].type == .solution)
        #expect(drafts[0].source == "测试")
    }
}

struct LaTeXRendererTests {
    @Test func escapesTextAndRendersMath() {
        let snapshot = LaTeXRenderer.Snapshot(
            type: .singleChoice,
            stem: "设 $x<1$，则 \\textbf{正确} 的是（  ）",
            options: ["$1$", "2"],
            answer: "A",
            solution: "因为 $x<1$。",
            difficulty: 2,
            tags: ["函数"],
            source: "测试"
        )
        let html = LaTeXRenderer.html(for: snapshot)
        #expect(html.contains("$x&lt;1$"))
        #expect(html.contains("<strong>正确</strong>"))
        #expect(html.contains("q-choice"))
        #expect(html.contains("函数"))
        #expect(html.contains("答案"))
        #expect(html.contains("解析"))
    }
}

struct LaTeXExporterTests {
    @Test func makesSnippetWithMetadataAndEnvironments() {
        let question = Question(
            type: .multipleChoice,
            stem: "题干 $x^2$",
            options: ["A 项", "B 项"],
            answer: "AB",
            solution: "解析内容",
            tags: ["代数", "方程"],
            difficulty: 3,
            source: "模拟",
            orderIndex: 1
        )

        let tex = LaTeXExporter.snippet(for: question)
        #expect(tex.contains("% @type multiple-choice"))
        #expect(tex.contains("% @tags 代数, 方程"))
        #expect(tex.contains("\\begin{question}"))
        #expect(tex.contains("\\begin{choices}"))
        #expect(tex.contains("\\begin{answer}"))
        #expect(tex.contains("\\begin{solution}"))
    }

    @Test func exportsCompilableProjectToFolder() throws {
        let question = Question(
            type: .singleChoice,
            stem: "题干",
            options: ["甲", "乙"],
            answer: "A",
            orderIndex: 1
        )
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuestionBankExportTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }

        let result = try LaTeXExporter.export(questions: [question], name: "测试题库", to: parent)
        let main = result.folder.appendingPathComponent("main.tex")
        let preamble = result.folder.appendingPathComponent("preamble.tex")
        let questionFile = result.folder.appendingPathComponent("questions/q001.tex")
        #expect(FileManager.default.fileExists(atPath: main.path))
        #expect(FileManager.default.fileExists(atPath: preamble.path))
        #expect(FileManager.default.fileExists(atPath: questionFile.path))
        #expect(result.count == 1)
        let mainText = try String(contentsOf: main, encoding: .utf8)
        #expect(mainText.contains("ctexart"))
        #expect(mainText.contains("\\input{questions/q001}"))
    }
}

struct DocxTextExtractorTests {
    @Test func reconstructsNumberedParagraphs() throws {
        let documentXML = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>第一题</w:t></w:r></w:p>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>第二题</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let numberingXML = """
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="0">
            <w:lvl w:ilvl="0">
              <w:start w:val="1"/>
              <w:numFmt w:val="decimal"/>
              <w:lvlText w:val="%1."/>
            </w:lvl>
          </w:abstractNum>
          <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
        </w:numbering>
        """

        let text = DocxTextExtractor.parse(
            documentXML: Data(documentXML.utf8),
            numberingXML: Data(numberingXML.utf8)
        )
        #expect(text == "1. 第一题\n2. 第二题")
    }
}

struct DocumentImportPipelineTests {
    @Test func importsDocxArchiveEndToEnd() async throws {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory
            .appendingPathComponent("QuestionBankDocxTest-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        let word = work.appendingPathComponent("word", isDirectory: true)
        try fileManager.createDirectory(at: word, withIntermediateDirectories: true)

        let documentXML = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>第一题</w:t></w:r></w:p>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>第二题</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let numberingXML = """
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="0">
            <w:lvl w:ilvl="0">
              <w:start w:val="1"/>
              <w:numFmt w:val="decimal"/>
              <w:lvlText w:val="%1."/>
            </w:lvl>
          </w:abstractNum>
          <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
        </w:numbering>
        """
        try Data(documentXML.utf8).write(to: word.appendingPathComponent("document.xml"))
        try Data(numberingXML.utf8).write(to: word.appendingPathComponent("numbering.xml"))

        let archive = work.appendingPathComponent("fixture.docx")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-q", "-r", archive.path, "word"]
        zip.currentDirectoryURL = work
        try zip.run()
        zip.waitUntilExit()
        #expect(zip.terminationStatus == 0)

        let text = try await DocumentTextExtractor.extract(from: archive) { _, _ in }
        #expect(text.contains("1. 第一题"))
        #expect(text.contains("2. 第二题"))
    }
}

struct OptionParsingRegressionTests {
    @Test func parsesOptionsSplitAcrossLines() {
        let text = """
        6. 已知函数（ ）
        A. 1 2 B. 1 C. 3
        2 D. 2
        【答案】B
        """
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(drafts[0].options == ["1 2", "1", "3 2", "2"])
        #expect(drafts[0].answer == "B")
        #expect(drafts[0].type == .singleChoice)
    }
}

struct AnswerAndNoiseRegressionTests {
    @Test func keepsFractionLineOfFillAnswer() {
        // 文字层把 √11/6 拆成两行，过去「单独数字行」被当页码丢掉，答案只剩 √11。
        let text = """
        12. 双曲线 5x2-6y2=1 的离心率为 ．
        【答案】 √ 11
        6
        【解析】 化为标准方程后可得结果.
        """
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(drafts[0].answer.contains("6"))
        #expect(drafts[0].type == .fillBlank)
    }

    @Test func dropsMathFragmentBelowChoiceAnswer() {
        let text = """
        10. 在空间中，动点 C 到直线 AB 的距离为 2，则（ ）
        A. 甲 B. 乙 C. 丙 D. 丁
        【答案】 BC
        1 √3
        【解析】 取直线 AB 为 z 轴.
        """
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(drafts[0].answer == "BC")
        #expect(drafts[0].type == .multipleChoice)
    }

    @Test func removesFigureLabelsAroundCaption() {
        let text = """
        15. 如图，在直三棱柱中，求直线 DE 到平面的距离．
        𝐶1
        𝐴1 𝐵1
        𝐸
        𝐶
        𝐴 𝐵 𝐷
        第 15 题图
        【解析】 建立空间直角坐标系.
        """
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(!drafts[0].stem.contains("𝐶1"))
        #expect(!drafts[0].stem.contains("第 15 题图"))
        #expect(drafts[0].stem.contains("求直线 DE 到平面的距离"))
    }

    @Test func flagsStackedMathAsNeedsReview() {
        let text = """
        3. 已知集合 A = {sin 7π 6 , cos 5π 3 , tan 5π 4 }，则 A ∩ B = （ ）
        A. ⎧ { ⎨ { ⎩ − √3 1 ⎫ } ⎬ } ⎭ B. ⎧ { ⎨ { ⎩ − √3 ⎫ } ⎬ } ⎭
        2 , − 2 2 , 1
        【答案】 C
        【解析】 略.
        """
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(!drafts[0].warnings.isEmpty)
    }
}

struct FillBlankInferenceTests {
    @Test func infersFillFromShortAnswerAndBlankPeriod() {
        let text = """
        12. 双曲线 5x2-6y2=1 的离心率为 ．
        答案：√11/6
        """
        let drafts = QuestionSplitter.split(text: text, source: "测试")
        #expect(drafts.count == 1)
        #expect(drafts[0].type == .fillBlank)
        #expect(drafts[0].answer.contains("√11"))
    }
}
