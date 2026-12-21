import PencilKit
import SwiftUI

struct TutorStyle: View {
    let key: String
    let selection: PKDrawing?
    @State var style: TutorNotebookStyle
    let update: (TutorNotebookStyle) -> Void
    @State private var sample = ""
    @State private var problem = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("本笔记的学习目标") {
                    TextField("课程、考试范围或希望重点讲解的内容",text:$style.course,axis:.vertical).lineLimit(2...6)
                    Text("开启个人记忆时随提问发送，最多 400 字。", tableName: "Assistant").font(.caption).foregroundStyle(.secondary)
                }
                Section("批注颜色") {
                    HStack {
                        ForEach(["#D33232","#0068D1","#088658","#8742BF","#202020"],id:\.self) { code in
                            Button {
                                style.accent = code
                            } label: {
                                Circle().fill(Color(uiColor:code.tutorColor ?? .label)).frame(width:34,height:34)
                                    .overlay { if style.accent == code { Image(systemName:"checkmark").foregroundStyle(.white) } }
                                    .frame(width:44,height:44)
                            }.buttonStyle(.plain).accessibilityLabel(code)
                        }
                    }
                }
                Section("我的手写样本") {
                    Text("用套索圈选一个字符，输入对应文字后保存。样本只在本机使用。", tableName: "Assistant").font(.footnote)
                    if let selection {
                        HStack {
                            TextField("单个字符",text:$sample)
                            Button("记住字形") {
                                do { try style.learn(sample,selection); sample = ""; problem = "" }
                                catch { problem = error.localizedDescription }
                            }
                        }
                    }
                    ForEach(style.alphabet.keys.sorted(),id:\.self) { key in
                        HStack {
                            Text(verbatim:key)
                            Spacer()
                            Button("删除",role:.destructive) { style.alphabet[key] = nil }
                        }
                    }
                }
                if !problem.isEmpty { Text(verbatim:problem).foregroundStyle(.red) }
            }
            .navigationTitle("助教偏好")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("保存") {
                        do { try style.save(key); update(style); dismiss() }
                        catch { problem = error.localizedDescription }
                    }
                }
            }
        }
    }
}
