import SwiftUI
import CryptoKit

/// A deliberately small, user-editable profile shared by boards of one workspace and model profile.
struct TutorMemory: Codable, Equatable {
    var background = ""
    var preferences = ""
    var enabled = true
    var recall = true
    var automatic: Bool?
    var learned: [String]?
    var ignored: [String]?
    var cleared: Date?

    static func location(_ key: String) -> URL {
        let id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return URL.applicationSupportDirectory.appending(path: "Tutor/Preferences/\(id).plist")
    }

    static func load(_ key: String) throws -> Self {
        do { return try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: location(key))) }
        catch CocoaError.fileReadNoSuchFile { return Self() }
    }

    func save(_ key: String) throws {
        guard TutorWorkspace.safe(background), TutorWorkspace.safe(preferences),
              background.utf16.count <= 500, preferences.utf16.count <= 500 else {
            throw TutorError("请先移除敏感信息", table: "Assistant")
        }
        let file = Self.location(key)
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try PropertyListEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtection])
    }

    var prompt: String {
        guard enabled else { return "" }
        return [background.tutorTrim.isEmpty ? "" : "学习背景 · " + background.tutorLimit(500),
                preferences.tutorTrim.isEmpty ? "" : "讲解偏好 · " + preferences.tutorLimit(500)]
            .filter { !$0.isEmpty && TutorWorkspace.safe($0) }.joined(separator: "\n")
    }
}

extension TutorRoute {
    var memoryKey: String { scope + "|" + providerID }
}

extension TutorThread {
    // Keep the initial conditions plus relevant corrections, without forwarding past files or a whole log.
    func recall(_ question: String, provider: String) -> String {
        let earlier = turns.reversed().prefix(while: { $0.providerID == provider }).dropFirst(3)
        guard let initial = earlier.last else { return "" }
        let terms = TutorWorkspace.terms(question)
        var fragments = [String]()
        for turn in earlier.prefix(32) {
            let q = turn.question.tutorTrim.tutorLimit(240)
            guard turn.isEdit != true, TutorWorkspace.safe(q), !q.isEmpty else { continue }
            let folded = BoardSearchIndex.fold(q)
            if terms.contains(where: { folded.contains($0) }) ||
                ["更正","改为","其实","改成","correction","actually","改為"].contains(where: { folded.contains($0) }) {
                fragments.append(q)
                if fragments.count == 3 { break }
            }
        }
        let first = initial.question.tutorLimit(320)
        if TutorWorkspace.safe(first), !fragments.contains(first) { fragments.append(first) }
        return fragments.isEmpty ? "" : "本题早期条件（最新更正优先）\n" + fragments.reversed().joined(separator: "\n")
    }
}

struct TutorMemoryEditor: View {
    let key: String
    let destination: String
    let workspace: String
    @State private var patterns: [LearningPattern] = []
    @Environment(\.dismiss) private var dismiss
    @State private var memory = TutorMemory()
    @State private var error = ""
    @State private var ready = false
    @State private var erase = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("使用个人记忆", isOn: $memory.enabled)
                    TextField("学习阶段、科目与目标", text: $memory.background, axis: .vertical).lineLimit(2...5)
                    TextField("例如先给思路，保留英文术语", text: $memory.preferences, axis: .vertical).lineLimit(2...5)
                } header: { Text("关于我", tableName: "Assistant") } footer: {
                    Text("每项最多 500 字。仅保存在本机当前账户和模型配置下，开启时随问题发送。请勿填写密码或身份信息。", tableName: "Assistant")
                    Text(verbatim: destination)
                }
                Section {
                    Toggle("自动总结学习记忆", isOn: Binding(get: { memory.automatic != false }, set: { memory.automatic = $0 }))
                    if memory.automatic != false {
                        ForEach(memory.learned ?? [], id: \.self) { label in
                            memoryRow(NSLocalizedString(label, comment: ""), key: label)
                        }
                        ForEach(patterns.filter { !(memory.ignored ?? []).contains($0.topic) }) { item in
                            memoryRow(item.display, key: item.topic)
                        }
                    }
                } footer: {
                    Text("从明确的讲解偏好和同一知识点的多道题中总结。只随相关问题发送摘要，手动偏好优先。", tableName: "Assistant")
                }.disabled(!memory.enabled)
                Section {
                    Toggle("延续本题早期条件", isOn: $memory.recall)
                } footer: {
                    Text("仅从本次对话选取最初题设和相关更正。新对话从头开始。", tableName: "Assistant")
                }
                if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
                Button("清除个人记忆", role: .destructive) { erase = true }
            }
            .navigationTitle("个人记忆").navigationBarTitleDisplayMode(.inline)
            .task(id: key) {
                do {
                    memory = try TutorMemory.load(key)
                    ready = true
                    if let provider = key.split(separator: "|").last {
                        patterns = try await TutorMistakeStore.shared.patterns(workspace, provider: String(provider), since: memory.cleared, includeBoard: true)
                    }
                }
                catch { self.error = error.localizedDescription }
            }
            .confirmationDialog("清除个人记忆？", isPresented: $erase) {
                Button("清除个人记忆", role: .destructive) {
                    memory = TutorMemory(enabled: false, recall: false, automatic: false, cleared: Date())
                    save()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(!ready || memory.background.utf16.count > 500 || memory.preferences.utf16.count > 500)
                }
            }
        }
    }

    private func memoryRow(_ text: String, key: String) -> some View {
        HStack {
            Text(verbatim: text)
            Spacer()
            Button("忘记") {
                memory.ignored = (memory.ignored ?? []) + [key]
                memory.learned?.removeAll { $0 == key }
            }.buttonStyle(.borderless)
        }
    }

    private func save() {
        do { try memory.save(key); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

// Immutable turns, small atomic index. An interrupted migration leaves the old single-file history readable.
enum TutorArchive {
    struct Record: Codable {
        var thread: TutorThread
        let ids: [UUID]
    }
    struct Index: Codable { let records: [Record] }
    static func load(_ url: URL) throws -> [TutorThread] {
        let bytes = try Data(contentsOf: url)
        let decoder = PropertyListDecoder()
        guard let index = try? decoder.decode(Index.self, from: bytes) else {
            return try decoder.decode([TutorThread].self, from: bytes)
        }
        return try index.records.map { record in
            var thread = record.thread
            thread.turns = try record.ids.map { id in
                let bytes = try Data(contentsOf: file(url, id))
                let item = try decoder.decode(TutorTurn.self, from: bytes)
                guard item.id == id else { throw TutorError() }
                return item
            }
            return thread
        }
    }
    static func file(_ url: URL, _ id: UUID) -> URL {
        url.appendingPathExtension("turns").appendingPathComponent(id.uuidString)
    }
    static func store(_ threads: [TutorThread], url: URL) throws {
        let folder = url.appendingPathExtension("turns")
        let fs = FileManager.default
        try fs.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        let flags: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
        var records = [Record]()
        var used = Set<UUID>()
        for item in threads {
            var meta = item
            meta.turns = []
            let ids = item.turns.map(\.id)
            records.append(Record(thread: meta, ids: ids))
            for turn in item.turns {
                let dest = file(url, turn.id)
                used.insert(turn.id)
                if !fs.fileExists(atPath: dest.path) { try encoder.encode(turn).write(to: dest, options: flags) }
            }
        }
        try encoder.encode(Index(records: records)).write(to: url, options: flags)
        if let names = try? fs.contentsOfDirectory(atPath: folder.path) {
            for name in names {
                if let id = UUID(uuidString: name), !used.contains(id) { try? fs.removeItem(at: file(url, id)) }
            }
        }
    }
}

struct TutorOfflineDesk: View {
    let initial: String
    let insert: (BoardBlock) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 126)
                        .onChange(of: text) { _, new in if new.utf16.count > 12000 { text = new.tutorLimit(12000) } }
                } header: { Text("粘贴一段笔记", tableName: "Assistant") } footer: { Text("只在本机提取原文重点，不调用云端模型。", tableName: "Assistant") }
                if !text.tutorTrim.isEmpty {
                    let result = RecordingHighlights.excerpt(text)
                    Section("原文摘录") {
                        Text(verbatim: result).textSelection(.enabled)
                        Button("加入画板") {
                            do { insert(try Tutor.textBlock(result)); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }
                        Button("制成翻卡") {
                            do {
                                let question = String(text.tutorTrim.prefix(32))
                                let data = try JSONEncoder().encode([question, result.tutorLimit(480)])
                                let args = String(decoding: data.dropFirst().dropLast(), as: UTF8.self)
                                let program = "root = Flashcard(" + args + ")"
                                guard TutorExercise.parse(program) != nil else { throw TutorError() }
                                var item = try Tutor.textBlock(question)
                                item.exerciseCode = program
                                item.frame.size = CGSize(width: 400, height: 300)
                                insert(item)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
                if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red) }
            }
            .onAppear { text = initial }
            .navigationTitle("本机学习").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
    }
}
