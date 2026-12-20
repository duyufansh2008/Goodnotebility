import XCTest
import SwiftUI
@testable import MilesWrite

final class SettingsTests: XCTestCase {
    @MainActor
    func testExplicitWebRejectionReplacesLastSuccessWithoutGrantingPermissionOrErasingChatSettings() async throws {
        typealias Evidence = TutorModelSettings.WebEvidence
        let profile = try TutorProfile(endpoint: "https://setup.example.com/v1", key: "synthetic-search-key",
                                       assistant: "test-tutor", naming: "test-tutor")
        // Round-trip through the actual vault representation, but never touch a real keychain or origin.
        var stored = Data()
        let store: (TutorProfile) throws -> Void = { stored = try JSONEncoder().encode($0.checked()) }
        XCTAssertTrue(try Evidence.record(.responses, for: profile, persist: store))
        let off = try JSONDecoder().decode(TutorProfile.self, from: stored)
        XCTAssertEqual(Evidence(access: off.searchAccess, allowed: false), .verifiedButOff)
        let result = try await Self.definitiveWebRejection(for: off)
        XCTAssertEqual(result, .unsupported)
        XCTAssertFalse(try Evidence.record(result, for: off, persist: store))
        let reopened = try JSONDecoder().decode(TutorProfile.self, from: stored)
        XCTAssertEqual(Evidence(access: reopened.searchAccess, allowed: false), .unsupported)
        XCTAssertFalse(TutorRelayWeb.ready(reopened))
        XCTAssertEqual(reopened.id, profile.id)
        XCTAssertEqual(reopened.assistant, profile.assistant)
        XCTAssertEqual(reopened.base, profile.base)
        let prior = stored
        XCTAssertFalse(try Evidence.record(.unverified, for: off, persist: store))
        XCTAssertEqual(stored, prior)
    }

    /// Build the fake transport where the nonisolated verifier consumes it, rather than
    /// sending an implicitly main-actor-isolated test closure across the isolation boundary.
    private nonisolated static func definitiveWebRejection(for profile: TutorProfile) async throws -> TutorRelayWeb.Verification {
        let rejection = Data(#"{"error":{"code":"unsupported_value","param":"tools[0].type","message":"web_search not supported"}}"#.utf8)
        return try await TutorRelayWeb.verify(profile, exchange: { _ in .init(status: 400, content: rejection) })
    }

    @MainActor
    func testSavedSearchStatusSeparatesKnownCapabilityFromUserPermission() {
        typealias Evidence = TutorModelSettings.WebEvidence
        XCTAssertEqual(Evidence(access: nil, allowed: true), .unverified)
        XCTAssertEqual(Evidence(access: .init(enabled: true, verification: .unverified), allowed: true), .unverified)
        XCTAssertEqual(Evidence(access: .init(enabled: false, verification: .unsupported), allowed: false), .unsupported)
        for verified: TutorRelayWeb.Verification in [.responses, .preview] {
            XCTAssertEqual(Evidence(access: .init(enabled: false, verification: verified), allowed: true), .verifiedButOff)
            XCTAssertEqual(Evidence(access: .init(enabled: true, verification: verified), allowed: false), .verifiedButOff)
            XCTAssertEqual(Evidence(access: .init(enabled: true, verification: verified), allowed: true), .enabled)
        }
    }

    @MainActor
    func testTutorModelSetupRequiresAnActualPlainTextReplyAndOnlySendsTheFixedSample() async throws {
        let profile = try TutorProfile(endpoint: "https://setup.invalid/v1", key: "synthetic-setup-key",
                                       assistant: "test-tutor", naming: "test-tutor")
        let revision = UUID()
        var checks = 0, exchanges = 0
        let proof = try await TutorModelSettings.TextProof.check(profile, revision: revision, validate: { checks += 1 }) { sample in
            exchanges += 1
            // Inspect the real wire envelope, then feed a synthetic provider response through the real parser.
            let wire = try TutorProvider.payload(profile, naming: false, body: sample)
            XCTAssertEqual(Set(wire.keys), ["model", "messages", "stream"])
            XCTAssertEqual(wire["model"] as? String, "test-tutor")
            let messages = try XCTUnwrap(wire["messages"] as? [TutorJSON])
            XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["system", "user"])
            XCTAssertEqual(messages.last?["content"] as? String, "Reply with only OK.")
            let reply = Data(#"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"OK"}}]}"#.utf8)
            return try TutorProvider.parse(reply, naming: false, catalogEnabled: false)
        }
        let verified = try XCTUnwrap(proof)
        XCTAssertEqual(verified.revision, revision)
        XCTAssertEqual(verified.receiver, profile.base)
        XCTAssertEqual(verified.model, profile.assistant)
        XCTAssertEqual(verified.keyDigest, TutorModelSettings.TextProof.digest(profile.token))
        XCTAssertNil(profile.searchAccess, "A plain-text check cannot grant web search.")
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(exchanges, 1)

        let toolOnly = try await TutorModelSettings.TextProof.check(profile, revision: revision, validate: {}) { _ in
            try TutorStream.external(text: "a tool was proposed", proposal: ["kind": "inspect"])
        }
        XCTAssertNil(toolOnly, "Never publish a proposed tool call as proof of ordinary chat.")
    }

    @MainActor
    func testTutorModelSetupDiscardsAnOtherwiseValidReplyAfterRevocation() async throws {
        let profile = try TutorProfile(endpoint: "https://setup.invalid/v1", key: "synthetic-setup-key",
                                       assistant: "test-tutor", naming: "test-tutor")
        var permitted = true, calls = 0
        let validate: @MainActor () throws -> Void = {
            if !permitted { throw CancellationError() }
        }
        do {
            _ = try await TutorModelSettings.TextProof.check(profile, revision: UUID(), validate: validate) { _ in
                calls += 1
                permitted = false
                return try TutorStream.external(text: "OK")
            }
            XCTFail("A response arriving after the settings context changed must not change its status.")
        } catch is CancellationError {}
        XCTAssertEqual(calls, 1)
        do {
            _ = try await TutorModelSettings.TextProof.check(profile, revision: UUID(), validate: validate) { _ in
                calls += 1
                return try TutorStream.external(text: "OK")
            }
            XCTFail("A revoked context must never dispatch the probe.")
        } catch is CancellationError {}
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testShelfReturnUsesNotebookIdentityAndNeverCrossesWorkspaceOrLock() {
        let place = ShelfNavigation()
        let guest = ShelfNavigation.Scope(workspace: "local", generation: 1)
        let other = ShelfNavigation.Scope(workspace: "account", generation: 2)
        let first = UUID(), saved = UUID()
        let visible: Set<UUID> = [first, saved]
        place.select("Science", in: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: "Science", in: guest, epoch: place.epoch)
        place.scrolled(to: nil, first: first, visible: visible, filter: "Science", in: guest, epoch: place.epoch)
        XCTAssertEqual(place.filter(in: guest), "Science")
        XCTAssertEqual(place.anchor(in: guest, visible: visible), saved)
        XCTAssertNil(place.anchor(in: guest, visible: [first])) // archived/moved while closed
        XCTAssertNil(place.filter(in: other))
        XCTAssertNil(place.anchor(in: nil, visible: visible))
        let scienceEpoch = place.epoch
        place.select("", in: guest) // Unfiled is distinct from All.
        XCTAssertEqual(place.filter(in: guest), "")
        place.select("Science", in: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: "Science", in: guest, epoch: scienceEpoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible)) // old layout after A → B → A
        place.select("", in: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: "Science", in: guest, epoch: place.epoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible))
        place.scrolled(to: saved, first: first, visible: visible, filter: "", in: guest, epoch: place.epoch)
        place.scrolled(to: first, first: first, visible: visible, filter: "", in: guest, epoch: place.epoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible)) // preserve header at top
        let staleEpoch = place.epoch
        place.transition(to: nil)
        place.transition(to: guest)
        place.scrolled(to: saved, first: first, visible: visible, filter: nil, in: guest, epoch: staleEpoch)
        XCTAssertNil(place.anchor(in: guest, visible: visible))
        XCTAssertNil(place.filter(in: guest))
        place.select("Science", in: guest)
        place.transition(to: other)
        XCTAssertNil(place.filter(in: guest))
        XCTAssertNil(place.filter(in: other))
    }

    @MainActor
    func testShelfInventoryMatchesBookOrderCountsAndFilterValidityAfterEdits() {
        let notes2 = Notebook(id: UUID(), name: "同名笔记", filename: "first.mwpk", category: "课2")
        let unfiled = Notebook(id: UUID(), name: "同名笔记", filename: "second.mwpk")
        let notes10 = Notebook(id: UUID(), name: "课件", filename: "third.mwpk", category: "课10")
        let archived = Notebook(id: UUID(), name: "旧笔记", filename: "archive.mwpk", archived: true, category: "已归档")
        let legacyEmpty = Notebook(id: UUID(), name: "旧格式未分类", filename: "legacy.mwpk", category: "")
        var renamed = notes2
        renamed.name = "新标题"
        renamed.category = "课10"
        var moved = unfiled
        moved.category = "课2"

        let versions: [[Notebook]] = [
            [notes2, unfiled, notes10, archived], [archived, renamed, moved, notes10],
            [notes10, archived], [archived, unfiled], [legacyEmpty, archived, unfiled], [],
        ]
        let selections: [String?] = [nil, "", "课2", "课10", "已归档", "不存在"]
        for books in versions {
            let active = books.filter { !$0.archived }
            let categories = Set(active.compactMap(\.category)).sorted {
                $0.localizedStandardCompare($1) == .orderedAscending
            }
            for selection in selections {
                let inventory = ShelfInventory(books, selected: selection)
                let visible = active.filter { selection == nil || selection == ($0.category ?? "") }
                XCTAssertEqual(inventory.categories, categories)
                XCTAssertEqual(inventory.counts, Dictionary(grouping: active, by: { $0.category ?? "" }).mapValues { $0.count })
                XCTAssertEqual(inventory.total, active.count)
                XCTAssertEqual(inventory.visible, visible)
                XCTAssertEqual(inventory.visibleIDs, Set(visible.map(\.id)))
                if let selection {
                    XCTAssertEqual(ShelfInventory.canSelect(selection, in: books), !categories.isEmpty && !visible.isEmpty)
                }
            }
        }
    }

    func testLegacyPapersAndAllPatternToneCombinations() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let names = ["白纸", "横线", "方格", "点阵", "护眼纸", "深色纸"]
        for (name, paper) in zip(names, Paper.allCases) {
            let data = try encoder.encode(name)
            XCTAssertEqual(try decoder.decode(Paper.self, from: data), paper)
            XCTAssertEqual(try decoder.decode(String.self, from: encoder.encode(paper)), name)
        }
        for pattern in Paper.Pattern.allCases {
            for tone in Paper.Tone.allCases {
                let value = Paper(pattern: pattern, tone: tone)
                XCTAssertEqual(try decoder.decode(Paper.self, from: encoder.encode(value)), value)
            }
        }
        XCTAssertThrowsError(try decoder.decode(Paper.self, from: Data(#"{"pattern":"unknown","tone":"白色"}"#.utf8)))
    }

    @MainActor
    func testPagedPatternsMatchOriginalPixelsAcrossZoomPanAndAppearance() throws {
        for pattern in [Paper.Pattern.dots, .lines, .grid] {
            try XCTContext.runActivity(named: "Paper \(pattern)") { _ in
                try assertPagedPatternMatchesOriginalPixels(pattern)
            }
        }
    }

    @MainActor
    private func assertPagedPatternMatchesOriginalPixels(_ pattern: Paper.Pattern) throws {
        // A fixed device-pixel window keeps even the 8× zoom case small.
        func pixels(_ draw: (CGContext) -> Void) throws -> Data {
            let width = 320, height = 320
            let g = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                                            bitsPerComponent: 8, bytesPerRow: width * 4,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            g.setFillColor(gray: 0.35, alpha: 1)
            g.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            draw(g)
            return Data(bytes: try XCTUnwrap(g.data), count: g.bytesPerRow * height)
        }

        let cases: [(CGPoint, CGFloat, CGFloat, UIUserInterfaceStyle, Paper.Tone)] = [
            (CGPoint(x: 3.25, y: 5.5), 0.25, 1, .light, .cream), // Entire page + margins, like a thumbnail
            (CGPoint(x: -420.375, y: -642.625), 0.713, 2, .dark, .auto), // Last row and right edge
            (CGPoint(x: -12.25, y: -46.375), 1, 3, .light, .auto),
            (CGPoint(x: -175.5, y: -183.125), 8, 3, .dark, .black)
        ]
        for (origin, zoom, displayScale, style, tone) in cases {
            let rect = CGRect(origin: origin, size: CGSize(width: NotePages.size.width * zoom,
                                                           height: NotePages.size.height * zoom))
            let paper = Paper(pattern: pattern, tone: tone)
            let traits = UITraitCollection(userInterfaceStyle: style)
            let actual = try pixels { g in
                g.scaleBy(x: displayScale, y: displayScale)
                NotePages.paint(paper, in: rect, context: g, traits: traits)
            }
            // Independent reference: append each mark to the transformed context directly.
            let expected = try pixels { g in
                g.scaleBy(x: displayScale, y: displayScale)
                g.setFillColor(paper.background.resolvedColor(with: traits).cgColor)
                g.fill(rect)
                g.clip(to: rect)
                g.translateBy(x: rect.minX, y: rect.minY)
                let scale = rect.width / NotePages.size.width
                g.scaleBy(x: scale, y: scale)
                if pattern == .dots {
                    g.setFillColor(paper.marks.resolvedColor(with: traits).cgColor)
                    for y in stride(from: CGFloat(24), to: NotePages.size.height, by: 24) {
                        for x in stride(from: CGFloat(24), to: NotePages.size.width, by: 24) {
                            g.addEllipse(in: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2))
                        }
                    }
                    g.fillPath()
                } else {
                    g.setStrokeColor(paper.marks.resolvedColor(with: traits).cgColor)
                    g.setLineWidth(0.85)
                    for y in stride(from: CGFloat(24), to: NotePages.size.height, by: 24) {
                        g.move(to: CGPoint(x: 0, y: y))
                        g.addLine(to: CGPoint(x: NotePages.size.width, y: y))
                    }
                    if pattern == .grid {
                        for x in stride(from: CGFloat(24), to: NotePages.size.width, by: 24) {
                            g.move(to: CGPoint(x: x, y: 0))
                            g.addLine(to: CGPoint(x: x, y: NotePages.size.height))
                        }
                    }
                    g.strokePath()
                }
            }
            XCTAssertEqual(actual, expected, "pattern=\(pattern), zoom=\(zoom), scale=\(displayScale), tone=\(tone)")
        }
    }

    func testAppearanceAndBrushSettings() throws {
        XCTAssertNil(Paper.appearanceScheme("system"))
        XCTAssertEqual(Paper.appearanceScheme("dark"), .dark)
        XCTAssertEqual(Paper.appearanceScheme("light"), .light)
        let tools = ToolSettings()
        XCTAssertEqual(tools.width(.pen), 3)
        XCTAssertEqual(tools.width(.marker), 15)
        XCTAssertEqual(tools.width(.eraser), 26)
        XCTAssertEqual(tools.width(.text), 20)
        XCTAssertEqual(tools.penColor, "#000000")
        XCTAssertEqual(tools.markerColor, "#f1d53c")
        XCTAssertEqual(tools.angle, 35)
        XCTAssertTrue(tools.valid)
        let old = ##"{"pen":2.5,"marker":18,"eraser":26,"angle":30,"style":"钢笔","byStroke":false,"penColor":"#151716","markerColor":"#f4cb37"}"##
        let legacy = try JSONDecoder().decode(ToolSettings.self, from: Data(old.utf8))
        XCTAssertTrue(legacy.valid)
        XCTAssertEqual(legacy.width(.text), 20)
    }

    func testRefreshMeasuresDisplayIntervals() {
        XCTAssertEqual(SettingsSample([]).frames, 0)
        let sample = SettingsSample([.infinity, .nan, -5, 0] + Array(repeating: 1.0 / 60, count: 20) + [0.08])
        XCTAssertEqual(sample.frames, 21)
        XCTAssertEqual(sample.p95, 1.0 / 60, accuracy: 0.00001)
        XCTAssertEqual(sample.fps, 51)
        XCTAssertEqual(sample.p99, 0.08, accuracy: 0.00001)
    }

    func testPDFSelectionAndViewportFit() {
        let pdf = BoardBlock(kind: .pdf, title: "First", frame: CGRect(x: 0, y: 0, width: 600, height: 800))
        let second = BoardBlock(kind: .pdf, title: "Second")
        let image = BoardBlock(kind: .image)
        let documents = [pdf, second, image]
        XCTAssertNil(FilePanelLayout.selected([image], preferred: image.id))
        XCTAssertEqual(FilePanelLayout.selected(documents, preferred: pdf.id)?.id, pdf.id)
        XCTAssertEqual(FilePanelLayout.selected(documents, preferred: image.id)?.id, second.id)
        let viewport = CGSize(width: 412, height: 464)
        let target = FilePanelLayout.destination(item: pdf, viewport: viewport)
        XCTAssertEqual(target.scale, 0.5, accuracy: 0.001)
        XCTAssertEqual(target.center, CGPoint(x: 300, y: 400))
        var rotated = pdf
        rotated.rotation = .pi / 2
        let turned = FilePanelLayout.destination(item: rotated, viewport: viewport)
        XCTAssertEqual(turned.scale, 0.375, accuracy: 0.001)
        XCTAssertEqual(turned.center, target.center)
    }

    func testSettingsLanguageBundles() throws {
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"))
            let locale = try XCTUnwrap(Bundle(path: path))
            XCTAssertNotEqual(locale.localizedString(forKey: "导出整个画布", value: "NOT_TRANSLATED", table: "FilePanel"), "NOT_TRANSLATED")
            for key in ["纸张", "性能", "搜索", "账户", "奶黄护眼色", "写下第一笔"] {
                XCTAssertNotEqual(locale.localizedString(forKey: key, value: "NOT_TRANSLATED", table: "Settings"), "NOT_TRANSLATED")
            }
        }
    }
}

extension SettingsTests {
    func testTutorDockUsesOnlyWindowGeometry() {
        for edge in ToolbarEdge.allCases {
            for size in [CGSize(width:390,height:750),CGSize(width:1194,height:834),CGSize(width:1024,height:1366)] {
                let desk = DeskLayout(size:size,insets:EdgeInsets(),edge:edge)
                let normal = desk.tutorPanel(wide:false)
                let wide = desk.tutorPanel(wide:true)
                XCTAssertTrue(desk.work.contains(normal))
                XCTAssertTrue(desk.work.contains(wide))
                XCTAssertFalse(desk.dock.intersects(normal))
                if edge == .right { XCTAssertEqual(desk.dock.minX-normal.maxX,10,accuracy:0.001) }
                if size.width > 900 {
                    XCTAssertGreaterThan(normal.width,448)
                    XCTAssertGreaterThan(normal.height,500)
                    XCTAssertGreaterThan(wide.width,normal.width)
                }
            }
        }
    }
}

extension SettingsTests {
    func testDeskFitsSmallWindowsAndLandscapeSafeAreas() {
        let windows: [(CGSize, EdgeInsets)] = [
            (CGSize(width: 320, height: 568), EdgeInsets()),
            (CGSize(width: 375, height: 667), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
            (CGSize(width: 844, height: 390), EdgeInsets(top: 0, leading: 47, bottom: 21, trailing: 47)),
            (CGSize(width: 320, height: 380), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)),
            (CGSize(width: 1024, height: 768), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            let layout = DeskLayout(size: size, insets: insets)
            XCTAssertTrue(layout.safe.contains(layout.dock))
            XCTAssertGreaterThanOrEqual(layout.step, 44)
            XCTAssertLessThanOrEqual(layout.step, 48)
            XCTAssertEqual(layout.scrolls, layout.safe.height < 624)
            XCTAssertGreaterThanOrEqual(layout.dock.minX - 10 - layout.panelWidth, layout.safe.minX)
            XCTAssertLessThanOrEqual(layout.boardPickerWidth + 52, layout.workWidth)
            let focused = DeskLayout(size: size, insets: insets, focused: true)
            XCTAssertLessThanOrEqual(focused.navigation.width, layout.workWidth)
            XCTAssertGreaterThanOrEqual(layout.footerWidth, 44)
        }
    }
}

extension SettingsTests {
    func testNavigationRemainsInSafeCornerWithEveryToolbarEdge() {
        // Split view, portrait phone, notched landscape phone, and full-screen iPad.
        let windows: [(CGSize, EdgeInsets)] = [
            (.init(width: 320, height: 380), .init(top: 24, leading: 0, bottom: 20, trailing: 0)),
            (.init(width: 390, height: 844), .init(top: 47, leading: 0, bottom: 34, trailing: 0)),
            (.init(width: 844, height: 390), .init(top: 0, leading: 47, bottom: 21, trailing: 47)),
            (.init(width: 1024, height: 1366), .init(top: 24, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            for (paged, focused) in [(true, false), (false, false), (true, true)] {
                let initial = DeskLayout(size: size, insets: insets, paged: paged, focused: focused)
                XCTAssertEqual(initial.navigation.origin, CGPoint(x: max(14, insets.leading), y: max(12, insets.top)))
                for edge in ToolbarEdge.allCases {
                    let moved = DeskLayout(size: size, insets: insets, edge: edge, paged: paged, focused: focused)
                    XCTAssertEqual(moved.navigation, initial.navigation)
                    XCTAssertEqual(moved.boardPickerWidth, initial.boardPickerWidth)
                    XCTAssertFalse(moved.dock.intersects(moved.navigation))
                    XCTAssertTrue(moved.safe.contains(moved.navigation))
                    XCTAssertTrue(moved.safe.contains(moved.dock))
                    XCTAssertFalse(moved.dock.intersects(moved.work))
                    if !edge.horizontal {
                        let width = min(228, moved.panelWidth)
                        let origin = moved.panelOrigin(width: width, slot: 0)
                        let palette = CGRect(origin: origin, size: .init(width: width, height: moved.work.maxY - origin.y))
                        XCTAssertFalse(palette.intersects(moved.navigation))
                    }
                }
            }
        }
    }

    func testToolbarEdgesPreserveSpaceForControlsAndFlyouts() {
        let windows: [(CGSize, EdgeInsets)] = [
            (CGSize(width: 320, height: 568), EdgeInsets()),
            (CGSize(width: 568, height: 320), EdgeInsets()),
            (CGSize(width: 844, height: 390), EdgeInsets(top: 0, leading: 47, bottom: 21, trailing: 47)),
            (CGSize(width: 320, height: 380), EdgeInsets(top: 20, leading: 0, bottom: 20, trailing: 0)),
            (CGSize(width: 1024, height: 1366), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0))
        ]
        for (size, insets) in windows {
            for edge in ToolbarEdge.allCases {
                let layout = DeskLayout(size: size, insets: insets, edge: edge)
                let frame = layout.dock, work = layout.work
                XCTAssertTrue(layout.safe.contains(frame))
                XCTAssertTrue(layout.safe.contains(work))
                XCTAssertFalse(work.intersects(frame))
                XCTAssertEqual(layout.nearest(to: CGPoint(x: frame.midX, y: frame.midY)), edge)
                XCTAssertGreaterThanOrEqual(layout.step, 44)
                XCTAssertGreaterThanOrEqual(layout.footerCenter - layout.footerWidth / 2, work.minX + 100)
                XCTAssertLessThanOrEqual(layout.footerCenter + layout.footerWidth / 2, work.maxX)
                for slot in Instrument.allCases.indices {
                    let origin = layout.panelOrigin(width: layout.panelWidth, slot: slot)
                    XCTAssertGreaterThanOrEqual(origin.x, work.minX)
                    XCTAssertLessThanOrEqual(origin.x + layout.panelWidth, work.maxX)
                    XCTAssertTrue((work.minY...work.maxY).contains(origin.y))
                }
            }
        }
    }

    @MainActor
    func testFrameHistoryWrapsInTimeOrderAndInputSamplingIsOptIn() {
        XCTAssertTrue(FrameMonitor.tail([], next: 0).isEmpty)
        XCTAssertEqual(FrameMonitor.tail([1, 2, 3], next: 0), [1, 2, 3])
        let ring = (0..<1200).map { Double($0) }
        XCTAssertEqual(FrameMonitor.tail(ring, next: 10), Array(ring.suffix(50)) + Array(ring.prefix(10)))
        let monitor = FrameMonitor()
        monitor.recordInput(0.005)
        XCTAssertTrue(monitor.inputSamples.isEmpty)
        monitor.enabled = true
        for _ in 0..<1250 { monitor.recordInput(0.001) }
        monitor.recordInput(.infinity)
        XCTAssertEqual(monitor.inputSamples.count, 1200)
        XCTAssertEqual(SettingsSample(monitor.inputSamples).p95, 0.001, accuracy: 0.00001)
        monitor.reset()
        XCTAssertTrue(monitor.inputSamples.isEmpty)
    }

    func testAutomaticIndexPriorityCapsInteractiveWorkWithoutRaisingBackgroundWork() {
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .userInitiated), .utility)
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .medium), .utility)
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .utility), .utility)
        XCTAssertEqual(LocalWorkScheduler.automaticIndexPriority(inheriting: .background), .background)
    }

    @MainActor
    func testSpeculativeWorkYieldsWithoutDisablingVisibleRefinement() {
        typealias Load = LocalWorkScheduler.Load
        let constraints: [WritableKeyPath<Load, Bool>] = [
            \.writing, \.capturing, \.speech, \.warm, \.hot, \.lowPower, \.recovering
        ]
        for pressure in constraints {
            var state = Load()
            state[keyPath: pressure] = true
            XCTAssertTrue(state.shouldWait(.prefetch))
            state[keyPath: pressure] = false
            XCTAssertFalse(state.shouldWait(.prefetch))
        }
        for pressure in [\Load.warm, \Load.lowPower, \Load.capturing, \Load.speech] {
            var state = Load()
            state[keyPath: pressure] = true
            XCTAssertFalse(state.shouldWait(.thumbnail))
        }
        XCTAssertLessThan(LocalWorkScheduler.delay(for: .indexing), LocalWorkScheduler.delay(for: .prefetch))
    }

    @MainActor
    func testAutomaticNotebookBudgetDoesNotReleaseItsOwnerWhenAWaiterCancels() async throws {
        let scheduler = LocalWorkScheduler()
        let entered = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        var order = [String]()
        let first = Task {
            try await scheduler.withAutomaticNotebook {
                order.append("first")
                entered.continuation.finish()
                for await _ in finish.stream {}
                order.append("finished")
            }
        }
        for await _ in entered.stream {}
        let queued = AsyncStream<Void>.makeStream()
        let second = Task {
            queued.continuation.finish()
            try await scheduler.withAutomaticNotebook { order.append("cancelled") }
        }
        for await _ in queued.stream {}
        let lastQueued = AsyncStream<Void>.makeStream()
        let last = Task {
            lastQueued.continuation.finish()
            try await scheduler.withAutomaticNotebook { order.append("last") }
        }
        for await _ in lastQueued.stream {}
        second.cancel()
        do { try await second.value; XCTFail("Cancelled optional extraction must not run") }
        catch is CancellationError {}
        XCTAssertEqual(order, ["first"])
        finish.continuation.finish()
        try await first.value
        try await last.value
        XCTAssertEqual(order, ["first", "finished", "last"])
    }

    @MainActor
    func testFailedAutomaticNotebookReturnsTheBudget() async throws {
        let scheduler = LocalWorkScheduler()
        enum Expected: Error { case failure }
        do {
            try await scheduler.withAutomaticNotebook { throw Expected.failure }
            XCTFail("Must preserve the failure")
        } catch Expected.failure {}
        var admitted = false
        try await scheduler.withAutomaticNotebook { admitted = true }
        XCTAssertTrue(admitted)
    }

    @MainActor
    func testCooperativeWorkPriorities() async throws {
        var state = LocalWorkScheduler.Load()
        XCTAssertFalse(state.shouldWait(.recognition))
        state.writing = true
        XCTAssertTrue(state.shouldWait(.shelf))
        XCTAssertTrue(state.shouldWait(.thumbnail))
        XCTAssertTrue(state.shouldWait(.recordedSpeech))
        XCTAssertTrue(state.shouldWait(.indexing))
        XCTAssertTrue(state.shouldWait(.practice))
        XCTAssertTrue(state.shouldWait(.summary))
        XCTAssertTrue(state.shouldWait(.recognition))
        state.writing = false
        state.speech = true
        XCTAssertTrue(state.suspendOCR)
        XCTAssertFalse(state.shouldWait(.recordedSpeech))
        state.speech = false
        state.capturing = true
        XCTAssertTrue(state.shouldWait(.indexing))
        state.capturing = false
        state.lowPower = true
        XCTAssertTrue(state.suspendOCR)
        state.lowPower = false
        state.hot = true
        XCTAssertTrue(state.shouldWait(.shelf))
        XCTAssertTrue(state.shouldWait(.recordedSpeech))
        XCTAssertTrue(state.shouldWait(.summary))
        XCTAssertTrue(state.suspendOCR)
        state.hot = false
        state.recovering = true
        XCTAssertTrue(state.shouldWait(.recordedSpeech))
        let scheduler = LocalWorkScheduler()
        try await scheduler.beginSpeech(live: true)
        defer { scheduler.endSpeech() }
        do {
            try await scheduler.checkpoint(.recognition)
            XCTFail("Recognition must release the model during speech")
        } catch is CancellationError {}
        let waiting = Task { try await scheduler.checkpoint(.summary) }
        waiting.cancel()
        do { try await waiting.value; XCTFail("A cancelled summary must not start") }
        catch is CancellationError {}
    }
}

extension SettingsTests {
    func testCoreMLOnlyAcceptsExistingShortLinePadding() {
        XCTAssertFalse(PaddleSearch.canUseCoreML(width: 0))
        XCTAssertTrue(PaddleSearch.canUseCoreML(width: 1))
        XCTAssertTrue(PaddleSearch.canUseCoreML(width: 320))
        XCTAssertFalse(PaddleSearch.canUseCoreML(width: 321))
        XCTAssertFalse(PaddleSearch.canUseCoreML(width: 1280))
    }

    @MainActor
    func testResumePriorityAndDelayedPresentationAfterReset() {
        XCTAssertLessThan(LocalWorkScheduler.delay(for: .thumbnail), LocalWorkScheduler.delay(for: .indexing))
        XCTAssertLessThan(LocalWorkScheduler.delay(for: .recognition), LocalWorkScheduler.delay(for: .practice))
        let monitor = FrameMonitor()
        monitor.enabled = true
        let epoch = monitor.sampleEpoch
        monitor.presentedMetalFrame(after: 0.012, epoch: epoch)
        XCTAssertEqual(monitor.presentationSamples, [0.012])
        monitor.reset()
        monitor.presentedMetalFrame(after: 0.020, epoch: epoch)
        XCTAssertTrue(monitor.presentationSamples.isEmpty)
    }
}

extension SettingsTests {
    func testTutorialDistinguishesNewInstallFromAnUpgradeWithoutReadingNotes() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let suite = "TutorialTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? fm.removeItem(at: root) }

        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .pending)
        // The first library and launch marker can appear before the sheet is visible.
        try Data().write(to: root.appending(path: "Library.json"))
        defaults.set(["launch"], forKey: "deviceEvents.v1")
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .pending)
        TutorialLaunch.didShow(defaults: defaults)
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .seen)

        defaults.removePersistentDomain(forName: suite)
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
        try fm.removeItem(at: root.appending(path: "Library.json"))
        XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
        for name in ["Notebook.mwpk", "Workspaces"] {
            defaults.removePersistentDomain(forName: suite)
            let evidence = root.appending(path: name)
            try Data().write(to: evidence)
            XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
            try fm.removeItem(at: evidence)
        }
        let markers: [(String, Any)] = [("nativePrivacyNoticeSeen", true), ("deviceEvents.v1", ["launch"])]
        for (key, value) in markers {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(value, forKey: key)
            XCTAssertEqual(TutorialLaunch.prepare(defaults: defaults, root: root), .established)
        }
    }

    func testFirstPhoneInputHonorsDeviceInstallEvidenceAndExplicitPreferences() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "FirstPhoneInput." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        func apply(_ offer: TutorialLaunch.State, phone: Bool = true) {
            TutorialLaunch.configureInitialInput(offer: offer, isPhone: phone, defaults: defaults, root: root, domain: suite)
        }
        func stored(_ key: String) -> Bool? { defaults.persistentDomain(forName: suite)?[key] as? Bool }

        apply(.seen)
        apply(.established)
        apply(.pending, phone: false)
        XCTAssertNil(stored("fingerDrawing"))
        XCTAssertNil(stored("practiceFinger"))

        // A persisted pending offer is not sufficient evidence of a new phone.
        for marker in ["Library.json", "Notebook.mwpk", "Workspaces"] {
            let url = root.appending(path: marker)
            try Data().write(to: url)
            apply(.pending)
            XCTAssertNil(stored("fingerDrawing"))
            XCTAssertNil(stored("practiceFinger"))
            try FileManager.default.removeItem(at: url)
        }
        defaults.set(false, forKey: "fingerDrawing")
        apply(.pending)
        XCTAssertEqual(stored("fingerDrawing"), false)
        XCTAssertEqual(stored("practiceFinger"), true)
        defaults.removeObject(forKey: "fingerDrawing")
        defaults.set(false, forKey: "practiceFinger")
        apply(.pending)
        XCTAssertEqual(stored("fingerDrawing"), true)
        XCTAssertEqual(stored("practiceFinger"), false)
    }

    func testTutorialBookmarkResumesWithoutChangingTheFirstOffer() throws {
        let suite = "TutorialBookmarkTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .write)
        defaults.set(TutorialLaunch.State.seen.rawValue, forKey: TutorialLaunch.key)
        for chapter in TutorialChapter.allCases {
            TutorialBookmark.save(chapter, defaults: defaults)
            XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), chapter)
            XCTAssertEqual(TutorialBookmark.start(firstVisit: true, defaults: defaults), .write)
        }
        // Merely visiting the last lesson is not the same as tapping Done.
        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .keep)
        TutorialBookmark.clear(defaults: defaults)
        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .write)
        XCTAssertNil(defaults.object(forKey: TutorialBookmark.key))
        XCTAssertEqual(defaults.string(forKey: TutorialLaunch.key), TutorialLaunch.State.seen.rawValue)

        defaults.set(999, forKey: TutorialBookmark.key)
        XCTAssertEqual(TutorialBookmark.start(firstVisit: false, defaults: defaults), .write)
    }

    func testNotebookPDFScopeNeverGuessesFromViewport() throws {
        let selectedPDF = BoardBlock(kind: .pdf, title: "Handout")
        let selectedImage = BoardBlock(kind: .image, title: "Photo")
        let pages = NotePages(sheets: [.init(), .init()])
        if case .notebook(let scope) = try NotebookPDFExport.scope(pages: pages, selected: selectedPDF) {
            XCTAssertEqual(scope, pages)
        } else {
            XCTFail("A paged notebook must export the whole notebook even when an attachment is selected")
        }
        if case .attachment(let scope) = try NotebookPDFExport.scope(pages: nil, selected: selectedPDF) {
            XCTAssertEqual(scope.id, selectedPDF.id)
        } else {
            XCTFail("Only the explicitly selected document may be exported from an infinite board")
        }
        XCTAssertThrowsError(try NotebookPDFExport.scope(pages: nil, selected: nil))
        XCTAssertThrowsError(try NotebookPDFExport.scope(pages: nil, selected: selectedImage))
    }

    @MainActor
    func testRecentWidgetReusesOnlyUnchangedProtectedPublication() throws {
        let access = StudyAccess()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = ["科学", "Chemistry", "歷史", "Fourth"].map { StudyAccess.Item(id: UUID(), title: $0) }
        var reloads = 0
        func publish(_ books: [StudyAccess.Item], _ workspace: String = "local", reuse: Bool = true) {
            access.publishRecent(books, enabled: true, workspace: workspace, file: file,
                                 allowReuse: reuse) { reloads += 1 }
        }
        // Probe independently. A product regression must never turn into a capability skip.
        let probe = file.appendingPathExtension("probe")
        defer { try? FileManager.default.removeItem(at: probe) }
        try Data([1]).write(to: probe, options: [.atomic, .completeFileProtection])
        func complete(_ url: URL) throws -> Bool {
            let raw = try FileManager.default.attributesOfItem(atPath: url.path)[.protectionKey]
            return raw as? FileProtectionType == .complete || raw as? String == FileProtectionType.complete.rawValue
        }
        try XCTSkipUnless(try complete(probe), "Independent volume probe lacks complete file protection")
        publish(rows, reuse: false)
        XCTAssertTrue(try complete(file))
        let unchanged = try Data(contentsOf: file)
        publish(Array(rows.prefix(3)) + [StudyAccess.Item(id: UUID(), title: "Changed fourth")])
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try Data(contentsOf: file), unchanged)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                              ofItemAtPath: file.path)
        publish(rows) // readable but downgraded protection must be repaired
        XCTAssertEqual(reloads, 2)
        let repaired = try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey]
        XCTAssertTrue(repaired as? FileProtectionType == .complete ||
                      repaired as? String == FileProtectionType.complete.rawValue)
        publish(rows, "another-workspace")
        XCTAssertEqual(reloads, 3)
        publish(rows, "another-workspace", reuse: false) // initial delivery from another scene
        XCTAssertEqual(reloads, 4)
        publish([rows[1], rows[0], rows[2]], "another-workspace")
        XCTAssertEqual(reloads, 5)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)),
                       [rows[1], rows[0], rows[2]])
    }

    @MainActor
    func testRecentWidgetRepairsMissingOrCorruptFileAndAlwaysRevokes() throws {
        let access = StudyAccess()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = [StudyAccess.Item(id: UUID(), title: "Test notebook")]
        var reloads = 0
        func publish(_ list: [StudyAccess.Item], enabled: Bool = true) {
            access.publishRecent(list, enabled: enabled, workspace: "local", file: file,
                                 allowReuse: true) { reloads += 1 }
        }
        publish(rows)
        let first = try Data(contentsOf: file)
        try Data(repeating: 0x20, count: first.count).write(to: file, options: [.atomic, .completeFileProtection])
        publish(rows)
        XCTAssertEqual(reloads, 2)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)), rows)
        try FileManager.default.removeItem(at: file)
        publish(rows)
        XCTAssertEqual(reloads, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        publish(rows, enabled: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        publish(rows)
        publish([]) // workspace lock or an empty authorized shelf
        XCTAssertEqual(reloads, 6)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testStudyRequestsWaitForSaveAndDispatchInOrderExactlyOnce() throws {
        let access = StudyAccess()
        access.send(.create("Revision"))
        access.send(.search("quadratic"))
        let first = try XCTUnwrap(access.request?.id)
        XCTAssertFalse(access.canDispatchRequest(id: first, workspace: "account", boardSaved: false))
        access.activateRequests(in: "account")

        var events: [String] = []
        let route: (StudyAccess.Action) -> Void = { action in
            switch action {
            case .create(let title): events.append("create:" + title)
            case .search(let term): events.append("search:" + term)
            default: XCTFail("Unexpected request")
            }
        }
        access.dispatchRequest(id: first, workspace: "account", boardSaved: false, save: {
            events.append("save failed")
            return false
        }, route: route)
        XCTAssertEqual(events, ["save failed"])
        XCTAssertEqual(access.request?.id, first)
        XCTAssertFalse(access.canDispatchRequest(id: first, workspace: "account", boardSaved: false))
        XCTAssertTrue(access.canDispatchRequest(id: first, workspace: "account", boardSaved: true))

        let save = { events.append("saved"); return true }
        access.dispatchRequest(id: first, workspace: "account", boardSaved: true, save: save, route: route)
        access.dispatchRequest(id: first, workspace: "account", boardSaved: true, save: save, route: route)
        let next = try XCTUnwrap(access.request?.id)
        XCTAssertNotEqual(first, next)
        access.dispatchRequest(id: next, workspace: "account", boardSaved: true, save: save, route: route)
        XCTAssertEqual(events, ["save failed", "saved", "create:Revision", "saved", "search:quadratic"])
        XCTAssertNil(access.request)
    }

    @MainActor
    func testStudyRequestCannotRouteAcrossWorkspaces() throws {
        let access = StudyAccess()
        access.activateRequests(in: "guest")
        access.send(.search("private query"))
        let request = try XCTUnwrap(access.request?.id)
        access.dispatchRequest(id: request, workspace: "guest", boardSaved: false, save: {
            access.updateRequestWorkspace("account")
            access.send(.questions)
            return true
        }, route: { _ in XCTFail("Old request crossed a workspace boundary") })
        let next = try XCTUnwrap(access.request?.id)
        XCTAssertNotEqual(next, request)
        XCTAssertFalse(access.canDispatchRequest(id: next, workspace: "guest", boardSaved: true))
        XCTAssertTrue(access.canDispatchRequest(id: next, workspace: "account", boardSaved: true))
    }
    @MainActor
    func testSelectedNotebookShortcutIsRevocableAndNeverRoutesByTitle() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = Library(root: root)
        let account = CloudAccount(configuration: .ephemeral, stateDirectory: root)
        @MainActor final class Availability {
            var ready = true
            var unlocked = true
        }
        let state = Availability()
        let access = NotebookShortcutAccess(defaults: defaults, routingReady: { state.ready },
                                            protectedDataAvailable: { state.unlocked }, refreshParameters: {})
        access.bind(library: shelf, account: account)
        let book = shelf.current.id
        @MainActor func share(_ enabled: Bool) {
            access.setShared(enabled, book: book, workspace: "", library: shelf, account: account)
        }

        XCTAssertTrue(access.choices(matching: "", limit: 20).isEmpty)
        share(true)
        let handle = try XCTUnwrap(access.choices(matching: "", limit: 20).first?.id)
        XCTAssertNotEqual(handle, book)
        try shelf.rename("New private title")
        XCTAssertEqual(access.choices(matching: "private", limit: 20).first?.id, handle)
        state.ready = false
        XCTAssertTrue(access.choices(matching: "", limit: 20).isEmpty)
        XCTAssertNil(try XCTUnwrap(access.entities(for: [handle]).first).name)
        XCTAssertTrue(access.entities(for: [book]).isEmpty)
        state.unlocked = false
        XCTAssertFalse(access.canRequest(handle))
        state.unlocked = true
        state.ready = true

        try shelf.activate(subject: "another-account")
        XCTAssertNil(access.notebook(for: handle, library: shelf, account: account))
        XCTAssertTrue(access.entities(for: [handle]).isEmpty)
        try shelf.activate(subject: "")
        XCTAssertEqual(access.notebook(for: handle, library: shelf, account: account)?.id, book)
        share(false)
        share(true)
        XCTAssertFalse(access.canRequest(handle))
        let replacement = try XCTUnwrap(access.choices(matching: "", limit: 20).first?.id)
        XCTAssertNotEqual(replacement, handle)
        try shelf.archive(shelf.current)
        XCTAssertNil(access.notebook(for: replacement, library: shelf, account: account))
        XCTAssertTrue(access.entities(for: [replacement]).isEmpty)
    }


    @MainActor
    func testTutorCaptureRejectsTransientViewportAndAllowsSignedCoordinates() {
        XCTAssertFalse(CanvasController.canCapture(.zero))
        XCTAssertFalse(CanvasController.canCapture(.null))
        XCTAssertFalse(CanvasController.canCapture(.infinite))
        XCTAssertFalse(CanvasController.canCapture(CGRect(x: CGFloat.nan, y: 0, width: 400, height: 500)))
        XCTAssertTrue(CanvasController.canCapture(CGRect(x: -1400, y: -800, width: 400, height: 500)))
    }

    func testTutorLocalizedActionsAndConfirmation() throws {
        let controls = ["画板预览", "将修改红框内的原稿", "确认修改原稿？", "确认修改", "取消",
                        "应用到画板", "应用到这一步", "上一步", "下一步", "放弃", "定位", "朗读这一步",
                        "助教偏好", "撤销助教操作", "加宽助教", "收起助教", "恢复宽度",
                        "本机语音输入", "数学与经济学作图", "AI 整理草图"]
        let keys = controls + TutorStep.Action.allCases.map(\.titleKey)
        for code in ["en", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource:code,ofType:"lproj"))
            let locale = try XCTUnwrap(Bundle(path:path))
            for key in keys {
                let value = locale.localizedString(forKey:key,value:"NOT_TRANSLATED",table:nil)
                XCTAssertNotEqual(value,"NOT_TRANSLATED","\(code) missing \(key)")
                XCTAssertFalse(value.isEmpty)
            }
        }
        var turn = TutorTurn(question:"",answer:"",sources:[],output:nil)
        turn.nativeReport = "old language"
        XCTAssertEqual(turn.localizedReport,"old language")
        turn.nativeSteps = [TutorStep(action:.highlight,target:"selection")]
        XCTAssertEqual(turn.localizedReport,TutorStep.Action.highlight.title)
    }
}

extension SettingsTests {
    @MainActor
    func testSpotlightResultNeverResolvesAgainstAnotherWorkspaceOrLegacyUUID() throws {
        let book = Notebook(id: UUID(), name: "Sample", filename: "sample.mwpk")
        let guest = StudyAccess.SpotlightLink(owner: StudyAccess.SpotlightLink.ownerKey(""), bookID: book.id)
        let link = try XCTUnwrap(StudyAccess.SpotlightLink(identifier: guest.identifier))
        XCTAssertEqual(link, guest)
        XCTAssertEqual(link.resolve(in: [book], workspace: "", enabled: true, locked: false)?.id, book.id)
        XCTAssertNil(link.resolve(in: [book], workspace: "another", enabled: true, locked: false))
        XCTAssertNil(link.resolve(in: [book], workspace: "", enabled: false, locked: false))
        XCTAssertNil(link.resolve(in: [book], workspace: "", enabled: true, locked: true))
        var archived = book
        archived.archived = true
        XCTAssertNil(link.resolve(in: [archived], workspace: "", enabled: true, locked: false))
        XCTAssertNil(link.resolve(in: [], workspace: "", enabled: true, locked: false))
        XCTAssertNil(StudyAccess.SpotlightLink(identifier: book.id.uuidString))
        let malformed = "board-v2." + String(repeating: "g", count: 64) + "." + book.id.uuidString
        XCTAssertNil(StudyAccess.SpotlightLink(identifier: malformed))
    }

    @MainActor
    func testSpotlightBookLookupIsSingleUseAndNeverCrossesAChangedOwnerOrCanvas() throws {
        let access = StudyAccess(), book = Notebook(id: UUID(), name: "Synthetic", filename: "sample.mwpk")
        let other = Notebook(id: UUID(), name: "Other", filename: "other.mwpk")
        let scope = "synthetic-student", canvas = "first"
        let link = StudyAccess.SpotlightLink(owner: StudyAccess.SpotlightLink.ownerKey(scope), bookID: book.id)
        access.activateRequests(in: scope)
        func issue() throws -> StudyAccess.SpotlightLanding {
            access.rememberOpenedSpotlightItem(link, workspace: scope, canvas: canvas, generation: 3)
            return try XCTUnwrap(access.spotlightLanding)
        }
        let first = try issue()
        func matches(_ book: Notebook, workspace: String = "synthetic-student", canvas: String = "first",
                     generation: UInt64 = 3, enabled: Bool = true, locked: Bool = false) -> Bool {
            first.matches(book, workspace: workspace, canvas: canvas, generation: generation, enabled: enabled, locked: locked)
        }
        XCTAssertTrue(matches(book))
        XCTAssertFalse(matches(other))
        XCTAssertFalse(matches(book, workspace: "other"))
        XCTAssertFalse(matches(book, canvas: "reloaded"))
        XCTAssertFalse(matches(book, generation: 4))
        XCTAssertFalse(matches(book, enabled: false))
        XCTAssertFalse(matches(book, locked: true))
        var archived = book; archived.archived = true
        XCTAssertFalse(matches(archived))
        let second = try issue()
        access.clearLanding(first.id)
        XCTAssertEqual(access.spotlightLanding?.id, second.id)
        access.clearLanding(second.id)
        XCTAssertNil(access.spotlightLanding)
        _ = try issue()
        access.send(.library)
        XCTAssertNil(access.spotlightLanding)
        _ = try issue()
        access.updateRequestWorkspace("another-owner")
        XCTAssertNil(access.spotlightLanding)
        access.rememberOpenedSpotlightItem(link, workspace: "another-owner", canvas: canvas, generation: 3)
        XCTAssertNil(access.spotlightLanding)
    }

    @MainActor
    func testSpotlightContinuationUsesOnlyABoundedNonemptySearchTerm() {
        XCTAssertNil(StudyAccess.continuationText("  \n "))
        XCTAssertEqual(StudyAccess.continuationText("  機會成本 opportunity cost\n"), "機會成本 opportunity cost")
        let long = String(repeating: "問", count: 150)
        XCTAssertEqual(StudyAccess.continuationText(long), String(long.prefix(96)))
    }
}

extension SettingsTests {
    @MainActor
    func testWidgetReuseRechecksScopeProtectionAndCurrentFileEvenOnSimulator() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let rows = ["A", "B", "C", "D"].map { StudyAccess.Item(id: UUID(), title: $0) }
        let access = StudyAccess()
        var reloads = 0
        func publish(_ books: [StudyAccess.Item], _ scope: String = "one",
                     protection: FileProtectionType? = .complete, enabled: Bool = true) {
            access.publishRecent(books, enabled: enabled, workspace: scope, file: file, allowReuse: true,
                attributesAt: { path in
                    guard let protection else { throw CocoaError(.fileReadNoPermission) }
                    var attrs = try FileManager.default.attributesOfItem(atPath: path)
                    attrs[.protectionKey] = protection
                    return attrs
                }) { reloads += 1 }
        }
        publish(rows)
        publish(Array(rows.prefix(3)) + [.init(id: UUID(), title: "Other fourth")])
        XCTAssertEqual(reloads, 1)
        let bytes = try Data(contentsOf: file)
        publish(rows, protection: nil)
        XCTAssertEqual(reloads, 2)
        publish(rows, protection: .completeUntilFirstUserAuthentication)
        XCTAssertEqual(reloads, 3)
        try Data(repeating: 32, count: bytes.count).write(to: file, options: .atomic)
        publish(rows)
        XCTAssertEqual(reloads, 4)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)), Array(rows.prefix(3)))
        publish(rows, "two")
        XCTAssertEqual(reloads, 5)
        publish([rows[1], rows[0]], "two")
        XCTAssertEqual(reloads, 6)
        XCTAssertEqual(try JSONDecoder().decode([StudyAccess.Item].self, from: Data(contentsOf: file)), [rows[1], rows[0]])
        publish(rows, "two", enabled: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        publish(rows, "two")
        XCTAssertEqual(reloads, 8)
    }
}

extension SettingsTests {
    @MainActor
    func testRemovalUndoBelongsToOneSceneWorkspaceAndExactRemoval() throws {
        let scene = ShelfNavigation(), secondWindow = ShelfNavigation()
        let a = ShelfNavigation.Scope(workspace: "fixture", generation: 1)
        let b = ShelfNavigation.Scope(workspace: "fixture", generation: 2)
        let dir = URL(fileURLWithPath: "/synthetic-notebook-shelf")
        let old = Notebook(id: UUID(), name: "A", filename: "a.mwpk", archived: true, directory: dir)
        let newer = Notebook(id: UUID(), name: "B", filename: "b.mwpk", archived: true, directory: dir)
        let shelf = [old, newer]
        scene.transition(to: a); secondWindow.transition(to: a)
        scene.recordRemoval(old, in: a)
        let stale = try XCTUnwrap(scene.recentRemoval)
        scene.recordRemoval(newer, in: a)
        let current = try XCTUnwrap(scene.recentRemoval)
        XCTAssertNil(scene.archivedItem(for: stale, in: a, directory: dir, books: shelf))
        XCTAssertNil(secondWindow.archivedItem(for: current, in: a, directory: dir, books: shelf))
        XCTAssertNil(scene.archivedItem(for: current, in: b, directory: dir, books: shelf))
        XCTAssertNil(scene.archivedItem(for: current, in: a, directory: dir.appendingPathComponent("Other"), books: shelf))
        XCTAssertEqual(scene.archivedItem(for: current, in: a, directory: dir, books: shelf)?.id, newer.id)
        var unarchived = newer
        unarchived.archived = false
        scene.invalidateRemoval(ifMissingFrom: [old, unarchived])
        scene.invalidateRemoval(ifMissingFrom: shelf)
        XCTAssertNil(scene.archivedItem(for: current, in: a, directory: dir, books: shelf))
        scene.recordRemoval(old, in: a)
        let beforeLock = try XCTUnwrap(scene.recentRemoval)
        scene.transition(to: nil); scene.transition(to: a)
        XCTAssertNil(scene.archivedItem(for: beforeLock, in: a, directory: dir, books: shelf))
    }
}

extension SettingsTests {
    @MainActor
    func testANewDurableEditionNeverShowsAPreviousEditionsLateConfirmation() {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let book = Library(root: root).current, generation = UUID(), cloudRevision = UUID()
        let owner = ICloudBackupOwner(id: "fixture")
        // The canvas has published B; SwiftUI has not yet delivered the backup manager's
        // onChange notification, so scope/owner/cloudRevision are deliberately identical.
        let a = DeskReceiptTicket(book: book, savedEdition: 10, identity: generation, owner: owner,
                                  revision: cloudRevision, working: false)
        let b = DeskReceiptTicket(book: book, savedEdition: 11, identity: generation, owner: owner,
                                  revision: cloudRevision, working: false)
        let late: (DeskReceiptTicket, ICloudAutoBackup.LocalReceipt) = (a, .confirmed(.distantPast))
        XCTAssertEqual(a.receipt(from: late), .confirmed(.distantPast))
        XCTAssertEqual(b.receipt(from: late), .unavailable)
        XCTAssertEqual(b.receipt(from: (b, .unconfirmed)), .unconfirmed)
    }

    func testDriveEditorActivityNeverTreatsAnEnabledOrIdleQueueAsCurrentVersionConfirmation() {
        XCTAssertEqual(DeskDriveFeedback(conflict: false, paused: false, syncing: false), .enabled)
        XCTAssertEqual(DeskDriveFeedback(conflict: false, paused: false, syncing: true), .syncing)
        XCTAssertEqual(DeskDriveFeedback(conflict: false, paused: true, syncing: true), .paused)
        XCTAssertEqual(DeskDriveFeedback(conflict: true, paused: true, syncing: true), .attention)
    }

    func testInstalledReleaseComparisonRequiresARealReleaseNotMainActivity() {
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.6", released: nil), .unknown)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "dev", released: "1.8.6"), .unknown)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.6", released: "main"), .unknown)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.6", released: "1.8.6"), .current)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.8.9", released: "1.8.10"), .available)
        XCTAssertEqual(InstalledReleaseComparison.compare(installed: "1.9.0", released: "1.8.99"), .ahead)
    }

    @MainActor
    func testPrivateInstallDoesNotOpenUpdateTransportOrExposeCachedRepositoryData() async throws {
        let suite = "SettingsTests.PrivateUpdates.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = String(repeating: "a", count: 40), head = String(repeating: "b", count: 40)
        let info = ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128",
                    "GoodnotebilitySourceRevision": source]
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let identity = "1.8.5/128/\(source)"
        let releasedKey = "Goodnotebility.iOSUpdateNotice.v2"
        let repositoryKey = "Goodnotebility.iOSUpdateNotice.main.v1"
        var transportsOpened = 0
        let makeFeed: () -> ReleaseNoticeFeed = {
            transportsOpened += 1
            return ReleaseNoticeFeed { _, _ in throw ReleaseNoticeFeed.Failure.incomplete }
        }
        let fresh = UpdateNotice(info: info, defaults: defaults, makeFeed: makeFeed)
        await fresh.check(manual: false)
        await fresh.check(manual: true)
        XCTAssertEqual(fresh.version, "1.8.5")
        XCTAssertEqual(fresh.build, "128")
        XCTAssertFalse(fresh.canCheckReleases)
        XCTAssertFalse(fresh.canCompareRepository)
        XCTAssertNil(fresh.result)
        XCTAssertNil(fresh.currentCount)
        XCTAssertNil(fresh.issue)
        let count = ReleaseNoticeFeed.VerifiedCount(
            provenance: .init(releaseID: 1, revision: head,
                              packageDigest: "sha256:" + String(repeating: "c", count: 64)),
            value: 1, verifiedAt: at)
        let release = UpdateNotice.Snapshot(identity: identity, version: "1.8.6", releaseCheckedAt: at, verified: count)
        let row = ReleaseNoticeFeed.Row(number: 1, title: "Synthetic private history", mergeSHA: head)
        let gap = ReleaseNoticeFeed.MainGap(source: source, head: head, relation: .ahead, rows: [row], verifiedAt: at)
        XCTAssertTrue(gap.valid(for: source))
        let releaseBytes = try JSONEncoder().encode(release)
        let mainBytes = try JSONEncoder().encode(UpdateNotice.MainSnapshot(identity: identity, gap: gap, checkedAt: at))
        defaults.set(releaseBytes, forKey: releasedKey)
        defaults.set(mainBytes, forKey: repositoryKey)

        let reopened = UpdateNotice(info: info, defaults: defaults, makeFeed: makeFeed)
        await reopened.check(manual: true, includeRelease: false)
        await reopened.check(manual: false)
        XCTAssertEqual(reopened.result?.version, "1.8.6")
        XCTAssertEqual(reopened.result?.releaseCheckedAt, at)
        XCTAssertNil(reopened.result?.verified)
        XCTAssertNil(reopened.mainGap)
        XCTAssertNil(reopened.currentCount)
        XCTAssertNil(reopened.repositoryComparison)
        XCTAssertNil(reopened.releaseNotesURL)
        XCTAssertEqual(transportsOpened, 0)
        XCTAssertEqual(defaults.data(forKey: releasedKey), releaseBytes)
        XCTAssertEqual(defaults.data(forKey: repositoryKey), mainBytes)
    }

    @MainActor
    func testReleaseOnlyChannelChecksTheReleaseWithoutLookingUpPrivatePRs() async throws {
        let suite = "SettingsTests.ReleaseOnly.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let site = ReleaseNoticeFeed.site
        let fakePage = Data("""
        [{"id":7,"tag_name":"ios-v1.8.6","draft":false,"prerelease":false,
          "published_at":"2026-01-01T00:00:00Z",
          "assets":[{"name":"Example.ipa","state":"uploaded","size":8,
                     "browser_download_url":"\(site)/releases/download/ios-v1.8.6/Example.ipa"}]}]
        """.utf8)
        let model = UpdateNotice(
            info: ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128",
                   "GoodnotebilitySourceRevision": String(repeating: "a", count: 40)],
            defaults: defaults, channel: .publicReleases) {
                ReleaseNoticeFeed { path, _ in
                    XCTAssertEqual(path, "/releases?per_page=50&page=1")
                    return ReleaseNoticeFeed.Page(data: fakePage, more: false)
                }
            }
        let started = Date()
        await model.check(manual: true)
        XCTAssertTrue(model.canCheckReleases)
        XCTAssertFalse(model.canCompareRepository)
        XCTAssertEqual(model.result?.version, "1.8.6")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(model.result?.releaseCheckedAt), started)
        XCTAssertNil(model.issue)
        XCTAssertNil(model.result?.verified)
        XCTAssertNil(model.currentCount)
        XCTAssertNil(model.repositoryComparison)
        XCTAssertNil(model.releaseNotesURL)
    }

    @MainActor
    func testVersionCheckSeparatesUnavailableAccessOfflineAndRateLimits() async throws {
        let suite = "SettingsTests.UpdateProblems.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let info = ["CFBundleShortVersionString": "1.8.5", "CFBundleVersion": "128"]
        let retryAt = Date().addingTimeInterval(600)
        let states: [(any Error, String)] = [
            (ReleaseNoticeFeed.Failure.notFound, "无法访问更新来源，暂不能核实最新版本。"),
            (ReleaseNoticeFeed.Failure.unauthorized, "无法访问更新来源，暂不能核实最新版本。"),
            (URLError(.notConnectedToInternet), "当前没有网络连接，恢复联网后可再检查。"),
            (ReleaseNoticeFeed.Failure.rateLimited(retryAt), "GitHub 暂时限制请求，请稍后刷新。")
        ]
        for (failure, message) in states {
            let model = UpdateNotice(info: info, defaults: defaults, channel: .publicReleases) {
                ReleaseNoticeFeed { _, _ in throw failure }
            }
            await model.check(manual: true)
            XCTAssertEqual(model.issue, message)
            XCTAssertNil(model.result)
            XCTAssertNil(model.currentCount)
        }
        XCTAssertEqual(defaults.object(forKey: "Goodnotebility.iOSUpdateNotice.retry") as? Date, retryAt)
    }
}
