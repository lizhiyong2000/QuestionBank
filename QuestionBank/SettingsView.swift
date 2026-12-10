//
//  SettingsView.swift
//  QuestionBank
//
//  设置：可选的大模型识别接口。默认只用本地 Vision。
//

import SwiftUI

struct SettingsView: View {
    @AppStorage(LLMSettings.enabledKey) private var llmEnabled = false
    @AppStorage(LLMSettings.endpointKey) private var endpoint = "https://api.openai.com/v1/chat/completions"
    @AppStorage(LLMSettings.modelKey) private var model = ""

    @State private var apiKey = ""
    @State private var keySaved = false

    var body: some View {
        Form {
            Section {
                Toggle("使用大模型识别扫描页", isOn: $llmEnabled)
                Text("默认关闭，所有识别都在本机完成。开启后，导入的页面图片会发送到下面配置的 OpenAI 兼容接口，公式识别通常更准确，但需要联网并可能产生费用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("题目识别")
            }

            Section {
                TextField("接口地址", text: $endpoint, prompt: Text("https://api.openai.com/v1/chat/completions"))
                TextField("模型名称", text: $model, prompt: Text("例如 gpt-4o-mini 或视觉模型名"))
                SecureField("API Key", text: $apiKey)
                HStack {
                    Button("保存 Key") {
                        KeychainStore.save(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))
                        keySaved = true
                    }
                    Button("清除 Key", role: .destructive) {
                        KeychainStore.save("")
                        apiKey = ""
                        keySaved = true
                    }
                    if keySaved {
                        Label("已保存", systemImage: "checkmark")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Key 保存在系统钥匙串中，不会写入题库文件或日志。接口地址填写到 /chat/completions 即可。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("接口设置")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 420)
        .onAppear {
            apiKey = KeychainStore.read() ?? ""
        }
    }
}
