import SwiftUI
import WidgetKit

struct Recent: TimelineEntry, Sendable {
    let date = Date()
    let books: [Book]

    init(books: [Book] = []) {
        self.books = books
    }

    struct Book: Identifiable, Decodable, Sendable {
        let id: UUID
        let title: String
        var link: URL { URL(string: "mileswrite://recent/" + id.uuidString)! }
    }
}

struct RecentProvider: TimelineProvider {
    func placeholder(in context: Context) -> Recent { Recent() }
    func getSnapshot(in context: Context, completion: @escaping @Sendable (Recent) -> Void) {
        completion(context.isPreview ? Recent() : read())
    }
    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<Recent>) -> Void) {
        completion(Timeline(entries: [read()], policy: .after(Date().addingTimeInterval(1800))))
    }
    private func read() -> Recent {
        guard let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.bar.miles.MilesWrite"),
              let data = try? Data(contentsOf: directory.appending(path: "Recent.json")),
              let books = try? JSONDecoder().decode([Recent.Book].self, from: data) else { return Recent() }
        return Recent(books: books)
    }
}

struct RecentView: View {
    let entry: Recent
    @Environment(\.widgetFamily) private var family

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Goodnotebility", systemImage: "pencil.tip")
                .font(.caption.bold()).foregroundStyle(.blue).minimumScaleFactor(0.7)
            Spacer(minLength: 0)
            if family == .systemMedium && !entry.books.isEmpty {
                ForEach(entry.books) { book in
                    Link(destination: book.link) {
                        Label(book.title, systemImage: "book.closed").font(.subheadline.weight(.medium))
                            .lineLimit(1).privacySensitive().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else if let first = entry.books.first {
                Text(first.title).font(.headline).lineLimit(3).privacySensitive()
            } else {
                Label("打开画板库", systemImage: "books.vertical").font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(entry.books.first?.link ?? URL(string: "mileswrite://library"))
        .containerBackground(.background, for: .widget)
    }
}

@main
struct StudyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "StudyWidget", provider: RecentProvider()) { entry in
            RecentView(entry: entry)
        }
        .configurationDisplayName("最近画板")
        .description("轻点继续书写。在画板设置中开启最近画板标题。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
