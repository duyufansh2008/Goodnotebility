# 原生本地化

应用目录为 `ios/MilesWrite/`，各功能的字符串表放在该目录第一层。沿用简体中文键，并提供英语和繁体中文译文。小组件读取 `ios/StudyWidget/Localizable.xcstrings`，不能依靠应用包中的同名表。

| 表名 | 适用内容 |
| --- | --- |
| Library、Canvas | 书架和快捷指令，页面操作、笔迹、图形与辅助功能 |
| Recording、Questions | 录音、转写、回听，题卡、错因与订正 |
| Assistant | 助教会话、权限、模型和联网错误 |
| Documents、FilePanel | 导入、批注、阅读，已有文件面板标签 |
| Backup、Sync | 独立备份和恢复，账号、同步与云端提示 |
| Settings、Search | 设置与搜索，沿用现有专用表和取词函数 |
| Localizable | 多处共用的默认键和仍由系统控件、枚举或动态查找的旧键 |

新增文案优先在所属表显式取词。SwiftUI 的 `Text("学习资料", tableName: "Assistant")` 保留环境语言，读屏标签可以直接接收 `Text`。需要普通字符串时使用 `String(localized: "普通话", table: "Recording")`。传给 UIKit 或格式化工具的动态键用 `NSLocalizedString(key, tableName: "Canvas", comment: "")`。不可把已翻译的内容再次当作键。

迁移前搜索所有使用方，包括测试、辅助功能、拼接内容和动态枚举。只在确认所有调用方能指定相同表后移动整个键值对象。具有不同上下文的同名键可分别由原有专用表管理。保留参数位置、格式、复数分支、换行和前后空格。移动时保持原有译文，修改译文单独审查。

专用 Mac 上的原生规划作业运行 `ios/ci/catalogs.py`，检查重复字段、语言、格式参数、显式表名和可静态确定的字面量。迁出默认表的键会与 PR 基线比对，确认译文与显式使用位置。自动拼批还会检查合成树，避免一个分支迁移键后，另一个分支继续从旧表查询。Swift 字符串插值、封装取词和动态拼接需要额外的语言包或界面测试。设备编译检查每张表的打包结果，`LocalizationTests` 在实际应用语言包里核对专用表与格式化示例。发布、验收与真机检查沿用[测试指南](testing.md)。
