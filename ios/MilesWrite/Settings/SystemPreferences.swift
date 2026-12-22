import SwiftUI

struct SystemPreferences: View {
    let book: Notebook
    @ObservedObject private var access = StudyAccess.shared
    @AppStorage("studySpotlight") private var spotlight = false
    @AppStorage("studyRecent") private var recent = false
    @AppStorage("studyHandoff") private var handoff = false
    var body: some View {
        Toggle("在 Spotlight 搜索画板标题", isOn: $spotlight)
        if spotlight {
            let key = StudyAccess.contentKey(book)
            Toggle("允许 Spotlight 搜索本画板正文", isOn: Binding(get: {
                access.contentKeys.contains(key)
            }, set: { enabled in
                if enabled { access.contentKeys.insert(key) } else { access.contentKeys.remove(key) }
            }))
            Text("点按系统搜索结果会打开整本笔记。要找具体位置，可在打开后点「在本笔记中查找」。", tableName: "Settings")
                .font(.footnote).foregroundStyle(.secondary)
            Text("仅将本画板的部分文字和已识别笔迹加入系统搜索，不含录音。系统搜索可能显示这些内容。", tableName: "Settings")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Toggle("小组件显示最近画板标题", isOn: $recent)
        if recent && FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: StudyAccess.group) == nil {
            Text("当前签名未启用共享容器，小组件只能打开画板库。", tableName: "Settings").font(.footnote).foregroundStyle(.secondary)
        }
        Toggle("接力打开已同步的画板", isOn: $handoff)
        Text("接力只传递画板标识和查看位置。两台设备需先同步同一画板。", tableName: "Settings")
            .font(.footnote).foregroundStyle(.secondary)
    }
}
