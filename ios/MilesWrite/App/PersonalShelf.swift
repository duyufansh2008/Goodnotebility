import SwiftUI
import UniformTypeIdentifiers

struct PersonalShelf: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows
    @ObservedObject var library: Library
    @ObservedObject var account: CloudAccount
    let open: (Notebook) throws -> Void
    let create: (String?) throws -> Void
    let createPDF: (Board, String, String?, UInt64) throws -> Void
    let createWhiteboard: (String?) throws -> Void
    let remove: (Notebook) throws -> Void
    let intro: () -> Void
    let settings: (Bool) -> Void
    let search: () -> Void
    let questions: () -> Void
    @ObservedObject var routing = StudyAccess.shared
    @Environment(ShelfNavigation.self) private var navigation
    private var navigationScope: ShelfNavigation.Scope? {
        account.workspaceLocked ? nil : .init(workspace: library.workspace, generation: account.generation)
    }
    private var filter: String? {
        get { navigation.filter(in: navigationScope) }
        nonmutating set { navigation.select(newValue, in: navigationScope) }
    }
    private var creationCategory: String? { filter == "" ? nil : filter }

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

    @State private var pdfSession = ShelfPDFCreationSession()
    #if DEBUG && targetEnvironment(simulator)
    @State private var pdfReceiptFixtureSeeded = false
    #endif
    @State private var removing: RemovalRequest?
    @State private var removedShelf: RemovedShelfRoute?
    @State private var restoreFailure: String?
    @State private var renaming: Notebook?
    @State private var proposedName = ""
    @State private var categorizing: Notebook?
    @State private var choosingCategory: Notebook?
    private struct Grouping: Identifiable {
        let id = UUID()
        let context: RemovalContext
        let first: Notebook
        let items: [Notebook]
    }
    @State private var grouping: Grouping?
    @State private var moved: Notebook?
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
        pdfCreation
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

    // This identity does not become nil solely because a system Files
    // presentation makes the scene inactive. Commit always requires active.
    private var shelfPDFContext: ShelfPDFCreationSession.Context? {
        guard library.workspaceIsReadable, UIApplication.shared.isProtectedDataAvailable,
              let navigationScope, library.workspace == account.intendedWorkspaceKey else { return nil }
        if let category = creationCategory, !library.categories.contains(category) { return nil }
        let item = library.current
        return .init(scope: navigationScope, directory: item.directory, current: item.id,
                     filter: filter, category: creationCategory, navigationEpoch: navigation.epoch)
    }

    private var canStartPDF: Bool {
        shelfPhase == .active && shelfPDFContext != nil && routing.ready && !account.working &&
            pdfSession.canOpenPicker
    }

    private func startPDFCreation(retryID: UUID? = nil) {
        guard canStartPDF, let context = shelfPDFContext else { return }
        pdfSession.startPicker(context: context, retryID: retryID)
    }

    private var pdfCreation: some View {
        // Keep the presentation identity across nil-item dismissal.
        // Do not start another sheet until this callback has retired the old one.
        let presentationID = pdfSession.presentationID
        let preparationID = shelfPhase == .active ? pdfSession.preparationID : nil
        return editableShelf
            .safeAreaInset(edge: .top, spacing: 0) { shelfPDFRetryNotice }
            .disabled(pdfSession.selection != nil)
            .overlay {
                if pdfSession.selection != nil {
                    VStack(spacing: 14) {
                        ProgressView { Text("正在从 PDF 建笔记…", tableName: "Library") }
                            .accessibilityIdentifier("library-pdf-preparing")
                        Button("取消", role: .cancel) { pdfSession.invalidate() }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("library-pdf-cancel")
                    }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                }
            }
            .sheet(item: Binding(get: {
                // The nil-presentation binding cannot see a later picker.
                // The binding that presents a route must also capture its
                // exact identity for nil-setter and dismissal callbacks.
                pdfSession.presentedPicker(presentationID)
            }, set: { value in
                if value == nil, let id = presentationID { pdfSession.hidePicker(id) }
            }), onDismiss: {
                if let id = presentationID { pdfSession.pickerDismissed(id) }
            }) { request in
                // SwiftUI can ask for a sheet body after that particular
                // request was retired. Do not mount a stale native picker.
                if pdfSession.ownsPickerPresentation(request.id) {
                    BoardFilePicker(types: [.pdf], asCopy: false) { url in
                        _ = pdfSession.receive(url, pickerID: request.id, current: shelfPDFContext)
                    }
                    .onAppear { pdfSession.pickerAppeared(request.id) }
                }
            }
            .onChange(of: shelfPDFContext) { _, current in pdfSession.contextChanged(current) }
            .onReceive(library.$current) { item in
                if pdfSession.currentBookInvalidationRequired(item.id, directory: item.directory) {
                    pdfSession.currentBookChanged(item.id, directory: item.directory)
                }
            }
            .onChange(of: shelfPhase, initial: true) { _, phase in
                if phase == .active { pdfSession.sceneBecameActive(current: shelfPDFContext) }
                if phase == .inactive { pdfSession.sceneBecameInactive(current: shelfPDFContext) }
                if phase == .background { pdfSession.sceneEnteredBackground(current: shelfPDFContext) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                pdfSession.invalidate()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                // Also retire immediately for a whole-app transition, even
                // before a suspended view observes its next scene phase.
                if UIApplication.shared.applicationState == .background {
                    pdfSession.sceneEnteredBackground(current: shelfPDFContext)
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            .onChange(of: pdfReceiptFixtureContext, initial: true) { _, context in
                guard !pdfReceiptFixtureSeeded, let context else { return }
                pdfReceiptFixtureSeeded = true
                _ = pdfSession.installInterruptedReceiptForUITest(context)
            }
            #endif
            .task(id: preparationID) {
                // A canceled/restarted older task never adopts the ID of a
                // later selection merely by reading the current State.
                guard let id = preparationID, shelfPhase == .active, !Task.isCancelled,
                      pdfSession.preparationID == id else { return }
                // If the context became stale before this task starts, do
                // not keep a provider URL waiting for another workspace.
                pdfSession.contextChanged(shelfPDFContext)
                guard !Task.isCancelled, let request = pdfSession.beginPreparation(id, current: shelfPDFContext) else { return }
                do {
                    try checkPDFPreparation(request)
                    let (scene, name) = try await IncomingNotebookPDF.prepare(request.source)
                    try checkPDFPreparation(request)
                    // Retire the exact attempt before the existing synchronous
                    // saved-note transaction. Late tasks cannot create it again.
                    guard pdfSession.consumeCommit(request.id, current: shelfPDFContext) else { return }
                    do {
                        try createPDF(scene, name, request.context.category, request.context.scope.generation)
                    } catch {
                        // Neither an uncertain save nor an actual failure is
                        // an invitation to automatically replay that source.
                        if shelfPhase == .active && shelfPDFContext == request.context { failure = error.localizedDescription }
                    }
                } catch is CancellationError {
                    pdfSession.preparationCancelled(request.id, current: shelfPDFContext)
                } catch {
                    if Task.isCancelled {
                        pdfSession.preparationCancelled(request.id, current: shelfPDFContext)
                    } else if pdfSession.finishFailure(request.id, current: shelfPDFContext), shelfPhase == .active {
                        failure = error.localizedDescription
                    } else {
                        pdfSession.contextChanged(shelfPDFContext)
                    }
                }
            }
    }

    #if DEBUG && targetEnvironment(simulator)
    private var pdfReceiptFixtureContext: ShelfPDFCreationSession.Context? {
        // Real picker navigation only; no synthetic file is delivered to
        // the app. Never seed the banner in a real account/library, or give
        // the fixture a file path, a bookmark, a request or a write ticket.
        guard canStartPDF, navigation.epoch > 0, library.workspace.isEmpty,
              let fixture = OpeningUITestFixture.active, fixture.holdA,
              ProcessInfo.processInfo.environment["MW_UI_SHELF_PDF_RETRY_B"] == fixture.b.uuidString,
              library.current.id == fixture.b, fixture.matches(library.current.store, book: fixture.b) else { return nil }
        return shelfPDFContext
    }
    #endif

    private func checkPDFPreparation(_ request: ShelfPDFCreationSession.Selection) throws {
        try Task.checkCancellation()
        if UIApplication.shared.applicationState == .background {
            pdfSession.sceneEnteredBackground(current: shelfPDFContext)
            throw CancellationError()
        }
        guard shelfPhase == .active, pdfSession.ownsPreparation(request.id, current: shelfPDFContext),
              routing.ready, !account.working else { throw CloudFailure.identity }
    }

    @ViewBuilder private var shelfPDFRetryNotice: some View {
        if shelfPhase == .active, routing.ready, !account.working, failure == nil,
           let receipt = pdfSession.retryNotice(in: shelfPDFContext) {
            VStack(alignment: .leading, spacing: 6) {
                Text("上次从 PDF 建笔记未完成。请重新选择 PDF。", tableName: "Library")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("library-pdf-interrupted")
                HStack {
                    Button { startPDFCreation(retryID: receipt.id) } label: {
                        Text("重新选择 PDF", tableName: "Library")
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canStartPDF)
                    .accessibilityIdentifier("library-pdf-reselect")
                    Spacer(minLength: 8)
                    Button {
                        pdfSession.dismissRetry(receipt.id, current: shelfPDFContext)
                    } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("library-pdf-dismiss-retry")
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial)
        }
    }

    private var editableShelf: some View {
        shelfLayout
            .onChange(of: removalContext) { _, _ in
                clearRemovalPresentation()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                clearRemovalPresentation()
            }
            .sheet(item: $grouping) { request in
                if request.context == removalContext {
                    ShelfGroupSelection(books: request.items, first: request.first, categories: library.categories) { items, target in
                        guard grouping?.id == request.id, request.context == removalContext, !account.working else {
                            throw CloudFailure.identity
                        }
                        // Reading a category in a picker does not authorize recreating it
                        // after the last notebook in that category has been moved away.
                        try library.categorizeTogether(items, as: target.resolve(in: library.categories))
                        moved = library.books.first { $0.id == items.first?.id }
                        grouping = nil
                    }
                }
            }
            .sheet(item: $choosingCategory) { book in
                if let context = removalContext, currentRemovalItem(book, in: context, archived: false) == book {
                    ShelfCategoryPicker(categories: library.categories, title: Text(verbatim: book.name),
                                        selected: book.category) { target in
                        choosingCategory = nil
                        guard currentRemovalItem(book, in: context, archived: false) == book,
                              library.categories.contains(target) else { return }
                        assign(book, target)
                    }
                }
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
                    VStack(alignment: .leading, spacing: 16) {
                        if !showsSidebar { header(compact: width <= 570) }
                        shelfHeading(width: width, title: categoryLabels.caption(for: filter, defaultName: copy.boards))
                        if !account.workspaceLocked { TutorialShelfOffer() }
                        if !showsSidebar {
                            questionButton
                            if !inventory.categories.isEmpty { filters(inventory, labels: categoryLabels) }
                        }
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
                        shelf(visible: inventory.visible, categories: inventory.categories, compact: width <= 570,
                              singleColumn: width < 320 || typeSize.isAccessibilitySize)
                    }
                    .padding(.horizontal, width <= 570 ? 16 : 24)
                    .padding(.top, width <= 570 ? 12 : 20)
                    .padding(.bottom, 48)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollPosition(id: scrollTarget(ids: inventory.visibleIDs, first: inventory.visible.first?.id), anchor: .top)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let moved, let context = removalContext,
               currentRemovalItem(moved, in: context, archived: false) == moved,
               let target = moved.category, target != filter {
                HStack {
                    Button {
                        guard currentRemovalItem(moved, in: context, archived: false) == moved else { return }
                        filter = target
                        self.moved = nil
                    } label: {
                        Text("查看分类「\(target)」", tableName: "Library")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    Button { self.moved = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("关闭")
                }.padding(.horizontal).foregroundStyle(accent).background(.regularMaterial)
            }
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
            if let choosingCategory, !books.contains(choosingCategory) { self.choosingCategory = nil }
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
        grouping = nil
        choosingCategory = nil
        categorizing = nil
        moved = nil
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

    private func archivedForRecovery(_ route: RemovedShelfRoute) -> [Notebook] {
        // Never render a replacement workspace into a previously opened sheet.
        removalContext == route.context
            ? library.books.filter { $0.archived && $0.directory == route.context.directory } : []
    }

    private func removedNotebooks(_ route: RemovedShelfRoute) -> some View {
        let archived = archivedForRecovery(route)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return NavigationStack {
            List(archived) { item in
                if archived.count > 1 {
                    // Multiple restore actions are only useful when another
                    // archived entry actually remains. No select/multiselect
                    // mode or additional confirmation for the ordinary path.
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: item.name).fixedSize(horizontal: false, vertical: true)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) { recoveryActions(item, in: route) }.fixedSize()
                            VStack(alignment: .leading, spacing: 4) { recoveryActions(item, in: route) }
                        }
                    }
                } else {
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

    @ViewBuilder private func recoveryActions(_ item: Notebook, in route: RemovedShelfRoute) -> some View {
        Button {
            restoreRemoved(item, in: route)
        } label: {
            Text("恢复并返回书架", tableName: "Library")
                .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .accessibilityValue(Text(verbatim: item.name))
        .accessibilityIdentifier("library-restore-\(item.id)")

        Button {
            restoreRemoved(item, in: route, continueRestoring: true)
        } label: {
            Text("恢复并继续", tableName: "Library")
                .font(.subheadline)
                .foregroundStyle(accent)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(verbatim: item.name))
        .accessibilityIdentifier("library-restore-continue-\(item.id)")
    }

    private func restoreRemoved(_ shown: Notebook, in route: RemovedShelfRoute, continueRestoring: Bool = false) {
        guard removedShelf?.id == route.id,
              let item = currentRemovalItem(shown, in: route.context, archived: true) else { return }
        do {
            // Restore the shelf entry in one transaction, without entering the
            // editor, changing the filter or granting any access.
            try library.restoreToShelf(item)
            if !continueRestoring || archivedForRecovery(route).isEmpty { removedShelf = nil }
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: settingText("已恢复到画板列表"))
            }
        } catch { restoreFailure = error.localizedDescription }
    }

    private func shelfHeading(width: CGFloat, title: ShelfCategoryLabels.Caption) -> some View {
        let compact = width <= 570
        let layout = width < 400 || typeSize.isAccessibilitySize || (compact && typeSize >= .xxLarge)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 12))
        return VStack(alignment: .leading, spacing: 6) {
            layout {
                categoryCaption(title, lines: nil)
                    .font(compact ? .title.bold() : .largeTitle.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: title.spokenName))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                Button(action: newBook) {
                    HStack(spacing: 7) {
                        DeskIcon("plus", size: 20)
                        Text("新建笔记本", tableName: "Library").font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, compact ? 14 : 20).padding(.vertical, 6)
                    .frame(minHeight: 44).foregroundStyle(.white).background(buttonBlue, in: Capsule())
                }.layoutPriority(1).accessibilityIdentifier("library-create")
                    Menu {
                        Button(String(localized: "从 PDF 建笔记", table: "Library"), systemImage: "doc.badge.plus") {
                            startPDFCreation()
                        }
                        .disabled(!canStartPDF)
                        .accessibilityIdentifier("library-create-pdf")
                        Button("新建无限白板", systemImage: "rectangle.on.easel") {
                            do { try createWhiteboard(creationCategory) } catch { failure = error.localizedDescription }
                        }.accessibilityIdentifier("library-create-whiteboard")
                    } label: {
                        Image(systemName: "chevron.down").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).deskMaterial()
                    }.accessibilityLabel(Text("更多新建选项", tableName: "Library"))
                     .accessibilityIdentifier("library-create-more")
                }
            }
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
            if account.inAccountWorkspace && !account.workspaceLocked && localNotesAvailable {
                Button("查看本机笔记", systemImage: "iphone") {
                    do { try account.changeWorkspace(guest: true) }
                    catch { failure = error.localizedDescription }
                }.buttonStyle(.bordered).frame(minHeight: 44)
                 .accessibilityHint(Text("切换到本机笔记，不会上传", tableName: "Library"))
            }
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
        Button(action: questions) { Label("题目本", systemImage: "book.pages").frame(minHeight: 44) }
            .font(.headline)
            .accessibilityIdentifier("library-questions")
    }

    private func sidebar(_ inventory: ShelfInventory, labels: ShelfCategoryLabels) -> some View {
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                brandButton(compact: true)
                HStack(spacing: 8) { navigationButtons(compact: false) }
                questionButton
                Divider().padding(.vertical, 4)
                Text("画板分类").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                sidebarRow(nil, title: labels.caption(for: nil, defaultName: String(localized: "全部")), count: inventory.total)
                ForEach(inventory.categories, id: \.self) { category in
                    sidebarRow(category, title: labels.caption(for: category, defaultName: ""), count: inventory.counts[category] ?? 0)
                }
                if !inventory.categories.isEmpty, let count = inventory.counts[""] {
                    sidebarRow("", title: labels.caption(for: "", defaultName: ""), count: count)
                }
            }
            .padding(14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func sidebarRow(_ value: String?, title: ShelfCategoryLabels.Caption, count: Int) -> some View {
        Button { moved = nil; filter = value } label: {
            HStack(spacing: 8) {
                Image(systemName: value == nil ? "square.grid.2x2" : "folder")
                    .foregroundStyle(accent).accessibilityHidden(true)
                categoryCaption(title, lines: 2)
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
                filterButton(nil, labels.caption(for: nil, defaultName: String(localized: "全部")), inventory.total)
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
        Button { moved = nil; filter = value } label: {
            HStack(spacing: 6) {
                categoryCaption(title, lines: 1).font(.subheadline.weight(.medium))
                Text(count, format: .number).font(.footnote.monospacedDigit())
            }
            .padding(.horizontal, 14).padding(.vertical, 6).frame(minHeight: 36)
            .foregroundStyle(filter == value ? accent : muted)
            .background(filter == value ? accent.opacity(0.11) : .clear, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title.spokenName))
        .accessibilityValue(Text(count, format: .number))
        .accessibilityAddTraits(filter == value ? .isSelected : [])
    }

    private func assign(_ item: Notebook, _ label: String?) {
        do {
            guard let context = removalContext, currentRemovalItem(item, in: context, archived: false) == item else { return }
            try library.categorize(item, as: label)
            moved = library.books.first { $0.id == item.id && $0.category != item.category }
        } catch { failure = error.localizedDescription }
    }

    private var recentCategories: [String] {
        var result: [String] = []
        for book in library.books where !book.archived {
            if let label = book.category, !result.contains(label) { result.append(label) }
            if result.count == 3 { break }
        }
        return result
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
            if ShelfCategoryDestination.needsSearch(categories) {
                Button { choosingCategory = item } label: {
                    Label { Text("选择分类…", tableName: "Library") } icon: { Image(systemName: "folder") }
                }
            }
            ForEach(ShelfCategoryDestination.needsSearch(categories) ? recentCategories : categories, id: \.self) { label in
                Button { assign(item, label) } label: {
                    if item.category == label { Label(label, systemImage: "checkmark") }
                    else { Text(verbatim: label) }
                }
            }
            if library.books.count > 1 {
                Button(String(localized: "批量归类", table: "Library"), systemImage: "checklist") {
                    guard let context = removalContext,
                          currentRemovalItem(item, in: context, archived: false) == item else { return }
                    let items = ShelfInventory(library.books, selected: filter).visible
                    grouping = Grouping(context: context, first: item, items: items)
                }.accessibilityIdentifier("library-group-selection")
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
        do { try create(creationCategory) } catch { failure = error.localizedDescription }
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

    @ViewBuilder private func navigationButtons(compact: Bool) -> some View {
        Button(action: search) {
            HStack(spacing: 7) {
                DeskIcon("search", size: 21)
                if !compact && !typeSize.isAccessibilitySize { Text("搜索").font(.subheadline.weight(.medium)) }
            }.padding(.horizontal, compact ? 0 : 17)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()).deskMaterial()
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

    private func shelf(visible: [Notebook], categories: [String], compact: Bool, singleColumn: Bool) -> some View {
        let columns = singleColumn ? [GridItem(.flexible())] : compact
            ? [GridItem(.flexible(), spacing: 16), GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 192), spacing: 18)]
        let scope = PreviewScope(workspace: library.workspace, directory: library.current.directory,
                                 generation: account.generation, enabled: !account.workspaceLocked && shelfPhase == .active)
        return ShelfPreviewGrid(directory: scope.enabled ? scope.directory : nil) { worker, revision in
            LazyVGrid(columns: columns, alignment: .leading, spacing: compact ? 14 : 20) {
                ForEach(visible) { item in
                    shelfItem(item, categories: categories, narrowCard: compact && !singleColumn,
                              worker: worker, revision: revision, scope: scope)
                }
            }
            .scrollTargetLayout()
        }.id(scope)
    }

    private func shelfItem(_ item: Notebook, categories: [String], narrowCard: Bool, worker: ShelfThumbnailWorker,
                           revision: UInt, scope: PreviewScope) -> some View {
        let current = item.id == library.current.id
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return ZStack(alignment: .bottomTrailing) {
            Button {
                do { try open(item) } catch { failure = error.localizedDescription }
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Rectangle()
                        .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                        .aspectRatio(1.05, contentMode: .fit)
                        .overlay {
                            Image(systemName: "doc")
                                .font(.largeTitle.weight(.light)).foregroundStyle(.tertiary)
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
                    Divider()
                    // On two-column phone shelves put the menu next to the
                    // metadata so even a short title has the full row.
                    VStack(alignment: .leading, spacing: narrowCard ? 0 : 4) {
                        Text(verbatim: item.name).font(.headline)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 5) {
                            if current || item.category != nil {
                                if current { Image(systemName: "bookmark.fill").foregroundStyle(accent) }
                                Text(verbatim: item.category ?? String(localized: "当前画板")).lineLimit(1)
                            }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.trailing, narrowCard ? 36 : 0)
                        .frame(minHeight: narrowCard ? 44 : nil)
                    }
                    .padding(.leading, 12).padding(.trailing, narrowCard ? 12 : 48).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                }
                .multilineTextAlignment(.leading).contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: item.name))
            .accessibilityValue(Text(verbatim: item.category ?? ""))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("library-board-\(item.id)")
            categoryMenu(item, categories: categories).padding(4)
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(shape)
        .overlay { shape.strokeBorder(Color(uiColor: .separator).opacity(0.35), lineWidth: 0.5).allowsHitTesting(false) }
    }
}

// A picker selection and a deliberately typed new category have different
// meanings. Recheck the chosen existing category before the batch transaction.
struct ShelfCategoryDestination {
    private(set) var name = ""
    private(set) var existing: String?

    var target: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func needsSearch(_ categories: [String]) -> Bool { categories.count > 6 }
    static func matching(_ categories: [String], query: String) -> [String] {
        categories.filter { query.isEmpty || $0.localizedStandardContains(query) }
    }

    mutating func type(_ value: String) {
        guard value != name else { return }
        name = value
        existing = nil
    }

    mutating func choose(_ value: String) {
        name = value
        existing = value
    }

    func resolve(in categories: [String]) throws -> String {
        if let existing, !categories.contains(existing) {
            throw StaleCategory()
        }
        guard !target.isEmpty, target.count <= 32, !target.contains(where: \.isNewline) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        return target
    }

    private struct StaleCategory: LocalizedError {
        var errorDescription: String? {
            String(localized: "所选分类已不存在，请重新选择或输入新分类。", table: "Library")
        }
    }
}

private struct ShelfCategoryPicker: View {
    let categories: [String]
    let title: Text
    let selected: String?
    let choose: (String) -> Void
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(ShelfCategoryDestination.matching(categories, query: query), id: \.self) { name in
                Button { choose(name) } label: {
                    HStack {
                        Text(verbatim: name)
                        if name == selected { Image(systemName: "checkmark") }
                    }
                }
                .accessibilityAddTraits(name == selected ? .isSelected : [])
                .accessibilityIdentifier("shelf-category-choice")
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(title)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct ShelfGroupSelection: View {
    let books: [Notebook]
    let categories: [String]
    let apply: ([Notebook], ShelfCategoryDestination) throws -> Void
    @State private var selected: Set<UUID>
    @State private var target = ShelfCategoryDestination()
    @State private var choosingTarget = false
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    init(books: [Notebook], first: Notebook, categories: [String],
         apply: @escaping ([Notebook], ShelfCategoryDestination) throws -> Void) {
        self.books = books
        self.categories = categories
        self.apply = apply
        _selected = State(initialValue: [first.id])
    }

    var body: some View {
        let name = target.target
        let changed = books.filter { selected.contains($0.id) && $0.category != name }
        NavigationStack {
            List {
                Section {
                    TextField("输入学科或用途", text: Binding(get: { target.name }, set: {
                        target.type($0)
                        issue = nil
                    })).accessibilityIdentifier("shelf-group-target")
                    if ShelfCategoryDestination.needsSearch(categories) {
                        Button {
                            choosingTarget = true
                        } label: { Text("选择分类…", tableName: "Library") }
                        .accessibilityIdentifier("shelf-group-choose-category")
                    } else if !categories.isEmpty {
                        Menu {
                            ForEach(categories, id: \.self) { category in
                                Button { target.choose(category); issue = nil } label: {
                                    if target.target == category { Label(category, systemImage: "checkmark") }
                                    else { Text(verbatim: category) }
                                }
                            }
                        } label: { Text("选择分类…", tableName: "Library") }
                        .accessibilityIdentifier("shelf-group-choose-category")
                    }
                    if let issue { Text(verbatim: issue).foregroundStyle(.red).font(.footnote) }
                }
                Section {
                    ForEach(books) { book in
                        let marked = selected.contains(book.id)
                        Button {
                            if marked { selected.remove(book.id) } else { selected.insert(book.id) }
                        } label: {
                            HStack {
                                Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading) {
                                    Text(verbatim: book.name).foregroundStyle(.primary)
                                    if let label = book.category { Text(verbatim: label).font(.caption).foregroundStyle(.secondary) }
                                }
                            }.frame(minHeight: 44)
                        }.accessibilityAddTraits(marked ? .isSelected : [])
                        .accessibilityIdentifier("shelf-group-book-" + book.id.uuidString)
                    }
                } header: { Text("已选 \(selected.count) 本", tableName: "Library") }
            }
            .navigationTitle(Text("批量归类", tableName: "Library"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        do { try apply(changed, target) } catch { issue = error.localizedDescription }
                    } label: { Text("移动 \(changed.count) 本", tableName: "Library") }
                    .disabled(changed.isEmpty || name.isEmpty || name.count > 32 || name.contains(where: \.isNewline))
                    .accessibilityIdentifier("shelf-group-apply")
                }
            }
            .sheet(isPresented: $choosingTarget) {
                ShelfCategoryPicker(categories: categories, title: Text("选择分类…", tableName: "Library"),
                                    selected: target.target) { category in
                    target.choose(category)
                    issue = nil
                    choosingTarget = false
                }
            }
        }
    }
}
