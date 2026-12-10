//
//  QuestionBankApp.swift
//  QuestionBank
//
//  Created by lizhiyong on 2026/12/10.
//

import SwiftUI
import SwiftData

@main
struct QuestionBankApp: App {
    var sharedModelContainer: ModelContainer = {
        let schema = Schema([
            Bank.self,
            Question.self,
        ])
        let modelConfiguration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        do {
            return try ModelContainer(for: schema, configurations: [modelConfiguration])
        } catch {
            fatalError("Could not create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(sharedModelContainer)
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建题目") {
                    NotificationCenter.default.post(name: .newQuestionRequested, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
        }
    }
}

extension Notification.Name {
    static let newQuestionRequested = Notification.Name("QuestionBank.newQuestionRequested")
}
