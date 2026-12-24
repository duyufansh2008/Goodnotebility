import SwiftUI

struct PersonalShelf: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let open: (Notebook) throws -> Void
    let create: () throws -> Void
    let createWhiteboard: () throws -> Void
    let remove: (Notebook) throws -> Void
    let intro: () -> Void
    let settings: (Bool) -> Void
    let search: () -> Void
    let questions: () -> Void
    @Environment(ShelfNavigation.self) private var navigation
    private var navigationScope: ShelfNavigation.Scope? {
        account.workspaceLocked ? nil : .init(workspace: library.workspace, generation: account.generation)
    }
    private var filter: String? {
        get { navigation.filter(in: navigationScope) }
        nonmutating set { navigation.select(newValue, in: navigationScope) }
    }
    private struct RemovalContext: Equatable {
        let scope: ShelfNavigation.Scope
        let directory: URL
    }
    private struct RemovalRequest {
        let context: RemovalContext
        let item: Notebook
    }
    private struct RemovedShelfRoute: Identifiable {
        let context: RemovalContext
        let id = UUID()
    }

    @State private var removing: RemovalRequest?
    @State private var removedShelf: RemovedShelfRoute?
    @State private var restoreFailure: String?
    @State private var renaming: Notebook?
    @State private var proposedName = ""
    @State private var categorizing: Notebook?
    @State private var categoryName = ""
    @State private var failure: String?
    @State private var localNotesAvailable = false
    private let copy = HomeCopy.active
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var shelfPhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.locale) private var shelfLocale
    private let buttonBlue = Color(UIColor(inkHex: "#155fc5"))
    private var accent: Color { adaptive("#155fc5", "#9ec3ff") }
    private var muted: Color { adaptive("#54647b", "#afbed3") }
    private func adaptive(_ light: String, _ dark: String) -> Color {
        Color(UIColor(inkHex: scheme == .dark ? dark : light))
    }

    var body: some View {
        editableShelf
            .alert("画板分类", isPresented: Binding(get: { categorizing != nil }, set: { if !$0 { categorizing = nil } }),
                   presenting: categorizing) { item in
                TextField("输入学科或用途", text: $categoryName)
                Button("保存") { assign(item, categoryName) }
                    .disabled(categoryName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || categoryName.count > 32)
                Button("取消", role: .cancel) {}
            }
            .alert("Goodnotebility", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("好") { failure = nil }
            } message: { Text(failure ?? "") }
    }

    private var editableShelf: some View {
        shelfLayout
            .onChange(of: removalContext) { _, _ in
                clearRemovalPresentation()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                clearRemovalPresentation()
            }
            .sheet(item: $removedShelf, onDismiss: { restoreFailure = nil }) { route in
                removedNotebooks(route)
            }
            .alert("移除", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                   presenting: removing) { request in
                Button("移除", role: .destructive) {
                    guard let item = currentRemovalItem(request.item, in: request.context, archived: false) else { return }
                    do {
                        try remove(item)
                        if let archived = currentRemovalItem(item, in: request.context, archived: true) {
                            navigation.recordRemoval(archived, in: request.context.scope)
                            if UIAccessibility.isVoiceOverRunning {
                                UIAccessibility.post(notification: .announcement, argument: undoTitle(for: archived))
                            }
                        }
                    } catch { failure = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { request in
                Text(verbatim: request.item.name + "\n" + settingText("可以在「最近移除」中恢复。"))
            }
            .alert("重命名画板", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { item in
                TextField("名称", text: $proposedName)
                Button("保存") {
                    do { try library.rename(item, to: proposedName) }
                    catch { failure = error.localizedDescription }
                }.disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || proposedName.count > 100)
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("画板名称最多 100 个字符")
            }
    }

    private var shelfLayout: some View {
        GeometryReader { frame in
            let width = frame.size.width
            let compact = width <= 570
            let rows = width < 420 || typeSize.isAccessibilitySize || (compact && typeSize >= .xxLarge)
            let inventory = ShelfInventory(library.books, selected: filter)
            let categoryLabels = ShelfCategoryLabels(inventory, copy: copy, locale: shelfLocale)
            // Long labels and narrow iPad windows use the same single-pane
            // navigation as iPhone. Selection is shared across both layouts.
            let showsSidebar = width >= 800 && !typeSize.isAccessibilitySize
            HStack(spacing: 0) {
                if showsSidebar {
                    sidebar(inventory, labels: categoryLabels)
                        .frame(width: min(270, max(216, width * 0.26)))
                    Divider()
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 10 : 16) {
                        if !showsSidebar { header(compact: compact) }
                        shelfHeading(compact: compact, title: categoryLabels.caption(for: filter, defaultName: copy.boards))
                        if !showsSidebar { shelfShortcuts }
                        if !account.workspaceLocked { TutorialShelfOffer() }
                        if !showsSidebar {
                            recentlyRemovedButton
                            if !inventory.categories.isEmpty { filters(inventory, labels: categoryLabels) }
                        }
                        shelf(visible: inventory.visible, categories: inventory.categories, compact: compact, rows: rows)
                    }
                    .padding(.horizontal, compact ? 16 : 24)
                    .padding(.top, compact ? 12 : 20)
                    .padding(.bottom, 48)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollPosition(id: scrollTarget(ids: inventory.visibleIDs, first: inventory.visible.first?.id), anchor: .top)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let receipt = navigation.recentRemoval, let context = removalContext,
               let archived = navigation.archivedItem(for: receipt, in: context.scope,
                                                       directory: context.directory, books: library.books) {
                Button {
                    undoRemoval(receipt)
                } label: {
                    Label {
                        Text(verbatim: undoTitle(for: archived))
                            .multilineTextAlignment(.leading)
                    } icon: { Image(systemName: "arrow.uturn.backward") }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal).contentShape(Rectangle())
                }
                .foregroundStyle(accent)
                .background(.regularMaterial)
                .accessibilityIdentifier("library-undo-removal-\(archived.id)")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .task(id: library.workspace) {
            localNotesAvailable = account.inAccountWorkspace && (try? library.guestCandidates().isEmpty) == false
        }
        .onReceive(library.$books) { books in
            // Observe each publication, not just the final array in a render:
            // restore followed by a new removal must not revive the old undo.
            navigation.invalidateRemoval(ifMissingFrom: books)
        }
        .onChange(of: library.books, initial: true) { _, books in
            if let filter, !ShelfInventory.canSelect(filter, in: books) {
                self.filter = nil
            }
        }
    }

    private var removalContext: RemovalContext? {
        guard shelfPhase == .active, library.workspaceIsReadable,
              UIApplication.shared.isProtectedDataAvailable, let navigationScope else { return nil }
        return RemovalContext(scope: navigationScope, directory: library.current.directory)
    }

    private func clearRemovalPresentation() {
        removing = nil
        removedShelf = nil
        restoreFailure = nil
    }

    private func currentRemovalItem(_ shown: Notebook, in context: RemovalContext, archived: Bool) -> Notebook? {
        guard removalContext == context, shown.directory == context.directory else { return nil }
        return library.books.first {
            $0.id == shown.id && $0.filename == shown.filename && $0.directory == context.directory && $0.archived == archived
        }
    }

    private func undoTitle(for item: Notebook) -> String {
        String(format: settingText("撤销移除「%@」"), locale: .current,
               item.name.isEmpty ? settingText("未命名笔记") : item.name)
    }

    private func undoRemoval(_ receipt: ShelfNavigation.RemovalReceipt) {
        guard let context = removalContext,
              let item = navigation.archivedItem(for: receipt, in: context.scope,
                                                  directory: context.directory, books: library.books) else { return }
        do {
            try library.restoreToShelf(item)
            navigation.discardRemoval()
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: settingText("已恢复到画板列表"))
            }
        } catch { failure = error.localizedDescription }
    }

    private func removedNotebooks(_ route: RemovedShelfRoute) -> some View {
        // Never render a replacement workspace into a previously opened sheet.
        let archived = removalContext == route.context
            ? library.books.filter { $0.archived && $0.directory == route.context.directory } : []
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return NavigationStack {
            List(archived) { item in
                Button {
                    restoreRemoved(item, in: route)
                } label: {
                    layout {
                        Text(verbatim: item.name).frame(maxWidth: .infinity, alignment: .leading)
                        Text("恢复").foregroundStyle(accent)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("恢复")
                .accessibilityValue(Text(verbatim: item.name))
                .accessibilityIdentifier("library-restore-\(item.id)")
            }
            .navigationTitle(settingText("最近移除"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { removedShelf = nil }
                        .accessibilityIdentifier("library-recovery-close")
                }
            }
            .alert("Goodnotebility", isPresented: Binding(get: { restoreFailure != nil }, set: { if !$0 { restoreFailure = nil } })) {
                Button("好") { restoreFailure = nil }
            } message: { Text(restoreFailure ?? "") }
        }
    }

    private func restoreRemoved(_ shown: Notebook, in route: RemovedShelfRoute) {
        guard removedShelf?.id == route.id,
              let item = currentRemovalItem(shown, in: route.context, archived: true) else { return }
        do {
            // Restore the shelf entry in one transaction, without entering the
            // editor, changing the filter or granting any access.
            try library.restoreToShelf(item)
            removedShelf = nil
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: settingText("已恢复到画板列表"))
            }
        } catch { restoreFailure = error.localizedDescription }
    }

    private func shelfHeading(compact: Bool, title: ShelfCategoryLabels.Caption) -> some View {
        let heading = categoryCaption(title, lines: nil)
            .font(compact ? .title.bold() : .largeTitle.bold())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: title.spokenName))
            .accessibilityIdentifier("library-heading")
            .accessibilityAddTraits(.isHeader)
        // Measure the actual category and localized actions together. Neither a
        // long class name nor a wider font should squeeze the primary action.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                heading.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 12)
                creationButtons(compact: compact).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 10) {
                heading
                creationButtons(compact: compact)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func creationButtons(compact: Bool) -> some View {
        HStack(spacing: 0) {
            Button(action: newBook) {
                HStack(spacing: 7) {
                    DeskIcon("plus", size: 20)
                    Text("新建笔记本", tableName: "Library").font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, compact ? 14 : 20).padding(.trailing, compact ? 10 : 16)
                .padding(.vertical, 6).frame(minHeight: 44).foregroundStyle(.white).contentShape(Rectangle())
            }
            .accessibilityIdentifier("library-create")
            Color.white.opacity(0.45).frame(width: 1, height: 22).accessibilityHidden(true)
            Menu {
                Button("新建无限白板", systemImage: "rectangle.on.easel") {
                    do { try createWhiteboard() } catch { failure = error.localizedDescription }
                }.accessibilityIdentifier("library-create-whiteboard")
            } label: {
                Image(systemName: "chevron.down").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .fixedSize()
            .accessibilityLabel(Text("更多新建选项", tableName: "Library"))
            .accessibilityHint("新建无限白板")
            .accessibilityIdentifier("library-create-more")
            .help("新建无限白板")
        }
        .background(buttonBlue, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private var shelfShortcuts: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    accountButton.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 12)
                    questionButton.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 6) {
                    accountButton
                    questionButton
                }
            }
            localNotesButton
        }
    }

    private var accountButton: some View {
        Button { settings(true) } label: {
            HStack(spacing: 7) {
                Image(systemName: account.subject.isEmpty ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                VStack(alignment: .leading, spacing: 3) {
                    Text(workspaceLabel)
                    if !account.backupMessage.isEmpty {
                        Text(account.backupMessage).font(.footnote)
                    }
                }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.right").font(.caption2)
            }
            .font(.subheadline).foregroundStyle(muted)
            .frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("library-account")
    }

    @ViewBuilder private var localNotesButton: some View {
        if account.inAccountWorkspace && !account.workspaceLocked && localNotesAvailable {
            Button("查看本机笔记", systemImage: "iphone") {
                do { try account.changeWorkspace(guest: true) }
                catch { failure = error.localizedDescription }
            }.buttonStyle(.bordered).frame(minHeight: 44)
             .accessibilityHint(Text("切换到本机笔记，不会上传", tableName: "Library"))
        }
    }

    @ViewBuilder private var recentlyRemovedButton: some View {
        if let context = removalContext,
           library.books.contains(where: { $0.archived && $0.directory == context.directory }) {
            Button {
                removedShelf = RemovedShelfRoute(context: context)
            } label: {
                Label(settingText("最近移除"), systemImage: "archivebox")
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .foregroundStyle(accent)
            .accessibilityIdentifier("library-recently-removed")
        }
    }

    private func categoryCaption(_ caption: ShelfCategoryLabels.Caption, lines: Int?) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: caption.name).lineLimit(lines)
            if let source = caption.source {
                Text(verbatim: source)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var questionButton: some View {
        Button(action: questions) {
            Label("题目本", systemImage: "book.pages").frame(minHeight: 44).contentShape(Rectangle())
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(accent)
        .accessibilityIdentifier("library-questions")
    }

    private func sidebar(_ inventory: ShelfInventory, labels: ShelfCategoryLabels) -> some View {
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                brandButton(compact: true)
                HStack(spacing: 8) { navigationButtons(compact: false, fillSearch: true) }
                accountButton
                localNotesButton
                Divider()
                questionButton
                recentlyRemovedButton
                Divider().padding(.vertical, 4)
                Text("画板分类").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                sidebarRow(nil, title: labels.caption(for: nil, defaultName: copy.shelfAll), count: inventory.total)
                ForEach(inventory.categories, id: \.self) { category in
                    sidebarRow(category, title: labels.caption(for: category, defaultName: ""), count: inventory.counts[category] ?? 0)
                }
                if !inventory.categories.isEmpty, let count = inventory.counts[""] {
                    sidebarRow("", title: labels.caption(for: "", defaultName: ""), count: count)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 20)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func sidebarRow(_ value: String?, title: ShelfCategoryLabels.Caption, count: Int) -> some View {
        Button { filter = value } label: {
            HStack(spacing: 8) {
                Image(systemName: value == nil ? "square.grid.2x2" : "folder")
                    .symbolVariant(filter == value ? .fill : .none)
                    .foregroundStyle(accent).accessibilityHidden(true)
                categoryCaption(title, lines: 2).fontWeight(filter == value ? .semibold : .regular)
                Spacer(minLength: 4)
                Text(count, format: .number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(minHeight: 44)
            .background(filter == value ? accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title.spokenName))
        .accessibilityValue(Text(count, format: .number))
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    private func filters(_ inventory: ShelfInventory, labels: ShelfCategoryLabels) -> some View {
        return ScrollView(.horizontal) {
            HStack(spacing: 8) {
                filterButton(nil, labels.caption(for: nil, defaultName: copy.shelfAll), inventory.total)
                ForEach(inventory.categories, id: \.self) { value in
                    filterButton(value, labels.caption(for: value, defaultName: ""), inventory.counts[value] ?? 0)
                }
                if let count = inventory.counts[""] {
                    filterButton("", labels.caption(for: "", defaultName: ""), count)
                }
            }.padding(.horizontal, 2)
        }.scrollIndicators(.hidden)
    }

    private func filterButton(_ value: String?, _ title: ShelfCategoryLabels.Caption, _ count: Int) -> some View {
        Button { filter = value } label: {
            HStack(spacing: 6) {
                categoryCaption(title, lines: 1).font(.subheadline.weight(.medium))
                Text(count, format: .number).font(.footnote.monospacedDigit())
            }
            .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 36)
            .foregroundStyle(filter == value ? Color.white : muted)
            .background(filter == value ? buttonBlue : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title.spokenName))
        .accessibilityValue(Text(count, format: .number))
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    private func assign(_ item: Notebook, _ label: String?) {
        do {
            try library.categorize(item, as: label)
            if filter != nil { filter = label?.trimmingCharacters(in: .whitespacesAndNewlines) }
        } catch { failure = error.localizedDescription }
    }

    private func categoryMenu(_ item: Notebook, categories: [String]) -> some View {
        Menu {
            if supportsMultipleWindows && UIDevice.current.userInterfaceIdiom == .pad {
                Button("在新窗口只读对照", systemImage: "rectangle.on.rectangle") {
                    let route = NotebookReferenceRoute(item.id, library: library, account: account)
                    guard route.resolve(in: library, account: account) != nil else { return }
                    openWindow(id: NotebookReferenceRoute.group, value: route)
                }
                .disabled(account.workspaceLocked)
            }
            Button("重命名", systemImage: "pencil") { proposedName = item.name; renaming = item }
            Divider()
            ForEach(categories, id: \.self) { label in
                Button { assign(item, label) } label: {
                    if item.category == label { Label(label, systemImage: "checkmark") }
                    else { Text(verbatim: label) }
                }
            }
            Button("新建分类", systemImage: "folder.badge.plus") { categoryName = ""; categorizing = item }
            if item.category != nil {
                Button("移出分类", systemImage: "folder.badge.minus") { assign(item, nil) }
            }
            Divider()
            Button("移除", systemImage: "archivebox", role: .destructive) {
                guard let context = removalContext,
                      let active = currentRemovalItem(item, in: context, archived: false) else { return }
                removing = RemovalRequest(context: context, item: active)
            }
            .disabled(removalContext == nil)
            .accessibilityIdentifier("library-delete-\(item.id)")
        } label: {
            Image(systemName: "ellipsis").font(.headline).foregroundStyle(muted)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("更多操作")
        .accessibilityValue(Text(verbatim: item.name))
        .accessibilityIdentifier("library-category-\(item.id)")
    }

    private func newBook() {
        do { try create() } catch { failure = error.localizedDescription }
    }

    private var workspaceLabel: String {
        if account.subject.isEmpty { return copy.local }
        if account.usesApple && !account.visitingGuest { return String(localized: "Apple 账户") }
        return account.visitingGuest ? copy.guest : copy.cloud
    }

    private func header(compact: Bool) -> some View {
        HStack(spacing: 10) {
            brandButton(compact: compact)
            Spacer()
            navigationButtons(compact: compact)
        }
    }

    private func brandButton(compact: Bool) -> some View {
        Button(action: intro) { HomeBrand(personal: true, compact: compact) }
            .accessibilityIdentifier("library-intro").accessibilityLabel(copy.introMenu)
    }

    @ViewBuilder private func navigationButtons(compact: Bool, fillSearch: Bool = false) -> some View {
        Button(action: search) {
            HStack(spacing: 7) {
                DeskIcon("search", size: 21)
                if !compact && !typeSize.isAccessibilitySize { Text("搜索").font(.subheadline.weight(.medium)) }
            }.padding(.horizontal, compact ? 0 : 17)
                .frame(minWidth: 44, maxWidth: fillSearch ? .infinity : nil, minHeight: 44)
                .contentShape(Rectangle()).deskMaterial()
        }.accessibilityLabel("搜索").accessibilityIdentifier("library-search")
        Button { settings(false) } label: {
            DeskIcon("settings", size: 21).frame(width: 44, height: 44).contentShape(Rectangle()).deskMaterial()
        }.accessibilityLabel("设置").accessibilityIdentifier("library-settings")
    }

    private struct PreviewScope: Hashable {
        let workspace: String
        let directory: URL
        let generation: UInt64
        let enabled: Bool
    }

    // Capture the slice for this layout. Old callbacks cannot record a position
    // into another category/account, or resurrect it after the device locks.
    private func scrollTarget(ids: Set<UUID>, first: UUID?) -> Binding<UUID?> {
        let scope = navigationScope
        let category = filter
        let epoch = navigation.epoch
        return Binding {
            guard scope == navigationScope, epoch == navigation.epoch else { return nil }
            return navigation.anchor(in: scope, visible: ids)
        } set: { id in
            guard scope == navigationScope, shelfPhase == .active,
                  UIApplication.shared.isProtectedDataAvailable else { return }
            navigation.scrolled(to: id, first: first, visible: ids, filter: category, in: scope, epoch: epoch)
        }
    }

    private func shelf(visible: [Notebook], categories: [String], compact: Bool, rows: Bool) -> some View {
        let columns = rows ? [GridItem(.flexible())] : compact
            ? [GridItem(.flexible(), spacing: 16), GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 192), spacing: 18)]
        let scope = PreviewScope(workspace: library.workspace, directory: library.current.directory,
                                 generation: account.generation, enabled: !account.workspaceLocked && shelfPhase == .active)
        return ShelfPreviewGrid(directory: scope.enabled ? scope.directory : nil) { worker, revision in
            LazyVGrid(columns: columns, alignment: .leading, spacing: rows ? 10 : 18) {
                ForEach(visible) { item in
                    shelfItem(item, categories: categories, row: rows,
                              worker: worker, revision: revision, scope: scope)
                }
            }
            .scrollTargetLayout()
        }.id(scope)
    }

    private func shelfItem(_ item: Notebook, categories: [String], row: Bool, worker: ShelfThumbnailWorker,
                           revision: UInt, scope: PreviewScope) -> some View {
        let current = item.id == library.current.id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let layout = row ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(ZStackLayout(alignment: .bottomTrailing))
        let title = item.name.isEmpty ? settingText("未命名笔记") : item.name
        let cover = shelfCover(item, row: row, worker: worker, revision: revision, scope: scope)
        let caption = shelfCaption(title: title, category: item.category, current: current)
        return layout {
            Button {
                do { try open(item) } catch { failure = error.localizedDescription }
            } label: {
                Group {
                    if row {
                        // The title belongs alongside the cover, never below a
                        // screen-wide thumbnail at accessibility text sizes.
                        HStack(spacing: 12) {
                            cover.frame(width: 56, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                                        .allowsHitTesting(false)
                                }
                            caption
                        }
                        .padding(.leading, 10).padding(.vertical, 10)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            // Preserve the full cover width and show further down
                            // the first page without requesting a larger bitmap.
                            cover.aspectRatio(0.92, contentMode: .fit)
                            Divider()
                            caption
                                .padding(.leading, 12).padding(.trailing, 52)
                                .padding(.vertical, 8).frame(minHeight: 64)
                        }
                    }
                }
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(Text(verbatim: item.category ?? ""))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("library-board-\(item.id)")
            categoryMenu(item, categories: categories).fixedSize().padding(4)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(current ? accent : Color(uiColor: .separator).opacity(0.5),
                               lineWidth: current ? 1.5 : 0.5).allowsHitTesting(false)
        }
    }

    private func shelfCaption(title: String, category: String?, current: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title).font(.headline)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            if current || category != nil {
                HStack(spacing: 5) {
                    Image(systemName: current ? "bookmark.fill" : "folder")
                    Text(verbatim: category ?? String(localized: "当前画板"))
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.footnote.weight(.medium)).foregroundStyle(current ? accent : muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func shelfCover(_ item: Notebook, row: Bool, worker: ShelfThumbnailWorker,
                            revision: UInt, scope: PreviewScope) -> some View {
        Rectangle()
            .fill(Color(uiColor: .tertiarySystemGroupedBackground))
            .overlay {
                Image(systemName: "doc")
                    .font(row ? .title2.weight(.light) : .largeTitle.weight(.light)).foregroundStyle(.tertiary)
            }
            .overlay {
                if scope.enabled {
                    ShelfThumbnailTile(book: item, dark: scheme == .dark, worker: worker, revision: revision) {
                        !account.workspaceLocked && account.generation == scope.generation &&
                        library.workspace == scope.workspace && library.current.directory == item.directory &&
                        library.books.contains { $0.id == item.id && !$0.archived }
                    }.id(scheme == .dark)
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}
