import SwiftUI

enum PreferencePage: String, CaseIterable {
    case paper = "纸张", writing = "书写", search = "识别与搜索", voice = "录音"
    case boards = "画板与助教", account = "账户与备份", performance = "性能", about = "关于与帮助"

    // These identifiers also anchor the existing VoiceOver and UI test routes.
    var symbol: String {
        switch self {
        case .writing: return "pencil.tip"
        case .voice: return "waveform"
        case .about: return "info.circle"
        case .paper: return "circle.lefthalf.filled"
        case .performance: return "gauge.with.dots.needle.67percent"
        case .boards: return "book.closed"
        case .search: return "magnifyingglass"
        case .account: return "person"
        }
    }

    fileprivate var group: PreferenceGroup {
        switch self {
        case .paper, .writing, .search, .voice: .study
        case .boards, .account: .library
        case .performance, .about: .app
        }
    }
}

private enum PreferenceGroup: String, CaseIterable {
    case study = "学习工具", library = "笔记与数据", app = "应用"

    var pages: [PreferencePage] {
        PreferencePage.allCases.filter { $0.group == self }
    }
}

/// Keep direct taps on the strip. The index also reaches categories outside
/// the current window without requiring a horizontal swipe or a new screen.
struct SettingsCategoryMenu: View {
    let selection: PreferencePage
    let select: (PreferencePage) -> Void

    var body: some View {
        Menu {
            ForEach(PreferenceGroup.allCases, id: \.self) { group in
                Section(settingText(group.rawValue)) {
                    ForEach(group.pages, id: \.self) { page in
                        Button(settingText(page.rawValue), systemImage: page == selection ? "checkmark" : page.symbol) {
                            select(page)
                        }
                        .accessibilityIdentifier("settings-index-" + page.symbol)
                    }
                }
            }
        } label: {
            ViewThatFits(in: .horizontal) {
                Label(settingText("设置分类"), systemImage: "list.bullet").fixedSize()
                Image(systemName: "list.bullet")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.tint)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .accessibilityLabel(Text("设置分类", tableName: "Settings"))
        .accessibilityValue(settingText(selection.rawValue))
        .accessibilityIdentifier("settings-index")
    }
}

struct StudySettingsNavigation: View {
    let selection: PreferencePage
    let sidebar: Bool
    let availableWidth: CGFloat
    let accent: Color
    let ink: Color
    let lowPower: Bool
    let select: (PreferencePage) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { reader in
            if sidebar {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(PreferenceGroup.allCases, id: \.self) { group in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(settingText(group.rawValue))
                                    .font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 13)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(group.pages, id: \.self) { page in
                                    pageButton(page)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: typeSize.isAccessibilitySize ? 300 : 224)
                .onAppear { reader.scrollTo(selection) }
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        ForEach(PreferencePage.allCases, id: \.self) { page in
                            pageButton(page)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.hidden)
                .onChange(of: selection, initial: true) { previous, current in
                    let animate = previous != current && !reduceMotion && !lowPower
                    withAnimation(animate ? .easeOut(duration: 0.2) : nil) {
                        reader.scrollTo(current, anchor: .center)
                    }
                }
            }
        }
    }

    private func pageButton(_ page: PreferencePage) -> some View {
        let selected = page == selection
        return Button {
            select(page)
        } label: {
            HStack(spacing: 10) {
                if sidebar {
                    Image(systemName: page.symbol)
                        .frame(width: typeSize.isAccessibilitySize ? 32 : 22)
                        .accessibilityHidden(true)
                }
                Text(settingText(page.rawValue))
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if sidebar {
                    Spacer(minLength: 0)
                    // Reserve the checkmark slot to keep adjacent rows still
                    // when a long category name becomes selected.
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.bold))
                        .opacity(selected ? 1 : 0)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(minWidth: 44, maxWidth: sidebar ? .infinity : availableWidth, minHeight: 44)
            .foregroundStyle(selected ? accent : ink)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: sidebar ? 13 : 23, style: .continuous)
                        .fill(accent.opacity(scheme == .dark ? 0.19 : 0.11))
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("settings-page-" + page.symbol)
        .id(page)
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Constrain only the settings view of a disposable UI test notebook. This
/// does not emulate the system keyboard or a physical split-view window.
struct StudySettingsWindowFixture: ViewModifier {
    func body(content: Content) -> some View {
        if OpeningUITestFixture.active?.holdA == true,
           let size = ProcessInfo.processInfo.environment["MW_UI_SETTINGS_WINDOW"],
           size == "compact" || size == "accessible" {
            content
                .environment(\.horizontalSizeClass, .compact)
                .dynamicTypeSize(size == "compact" ? .large : .accessibility2)
                .frame(width: size == "compact" ? 320 : 375, height: 568)
                .clipped()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("settings-study-window")
        } else {
            content
        }
    }
}
#endif
