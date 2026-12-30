import Charts
import SwiftUI

struct ReadingStatsView: View {
    @EnvironmentObject var library: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var period = 0
    @Environment(\.dynamicTypeSize) private var size
    @State private var selected: String?
    @State private var appeared = false
    @State private var reading: ReaderRoute?
    private struct Bar: Identifiable {
        var id: String
        var minutes: Int
        var label: String
    }

    private var data: [Bar] {
        let cal = Calendar.current
        let unit: Calendar.Component = [.day, .weekOfYear, .month][period]
        return (0..<(period == 0 ? 7 : 6)).reversed().compactMap { i in
            guard let date = cal.date(byAdding: unit, value: -i, to: Date()),
                  let interval = cal.dateInterval(of: unit, for: date) else { return nil }
            let seconds = library.archive.readingEvents.filter { $0.startedAt >= interval.start && $0.startedAt < interval.end }.reduce(0) { $0 + $1.duration }
            let label = interval.start.formatted(.dateTime.month(.twoDigits).day(.twoDigits).locale(Locale(identifier: "zh_CN")))
            let id = period == 0 ? "\(cal.component(.day, from: date))日" : period == 1 ? "\(cal.component(.month, from: interval.start))/\(cal.component(.day, from: interval.start))" : "\(cal.component(.month, from: date))月"
            return Bar(id: id, minutes: Int(seconds / 60), label: period == 2 ? id : label + (period == 1 ? " 当周" : ""))
        }
    }

    var body: some View {
        let today = library.minutesRead(on: Date())
        let goal = library.archive.dailyGoalMinutes
        let bars = data
        let active = bars.first { $0.id == selected } ?? bars.last
        let ticks = size.isAccessibilitySize ? [0, bars.count / 2, bars.count - 1].compactMap { bars[safe: $0]?.id } : bars.map(\.id)
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("阅读足迹").readingTitle(31)
                    Spacer()
                    Text(Date(), format: .dateTime.month().day()).font(.subheadline).foregroundStyle(.secondary)
                }
                RiverBanner {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("今日阅读").font(.subheadline.weight(.medium))
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(today)").font(.system(size: 43, weight: .semibold, design: .rounded)).contentTransition(.numericText())
                            Text("/ \(goal) 分钟").font(.footnote)
                        }
                        ProgressView(value: appeared ? min(1, Double(today) / Double(max(1, goal))) : 0)
                            .tint(Color(red: 0.08, green: 0.32, blue: 0.27)).frame(width: 134)
                    }
                }
                HStack {
                    metric("\(library.currentStreak)", "连续天数")
                    Divider().frame(height: 30)
                    metric("\(library.totalReadingMinutes)", "累计分钟")
                    Divider().frame(height: 30)
                    metric("\(library.books.filter { $0.finishedAt != nil }.count)", "读完本数")
                }
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("阅读时长").readingTitle(21)
                        Spacer()
                        Picker("单位", selection: $period) {
                            Text("日").tag(0)
                            Text("周").tag(1)
                            Text("月").tag(2)
                        }.pickerStyle(.segmented).frame(width: 144)
                    }
                    Text("\(active?.label ?? "")  ·  \(active?.minutes ?? 0) 分钟")
                        .font(.subheadline).foregroundStyle(.secondary).contentTransition(.numericText())
                    Chart(bars) { item in
                        BarMark(x: .value("日期", item.id), y: .value("分钟", appeared ? item.minutes : 0), width: .ratio(0.54))
                            .cornerRadius(5).foregroundStyle(item.id == active?.id ? Color.seal : Color.pine.opacity(0.76))
                    }
                    .chartYScale(domain: 0...max(30, bars.map(\.minutes).max() ?? 0))
                    .chartXAxis {
                        AxisMarks(values: ticks) { tick in
                            AxisGridLine()
                            if let date = tick.as(String.self), ticks.contains(date) {
                                AxisValueLabel { Text(date).fixedSize() }
                            }
                        }
                    }
                    .chartXSelection(value: $selected)
                    .frame(height: 165)
                }
                .padding(19).background(.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 22))
                Text("最近阅读").readingTitle(22)
                let books = library.books.filter { $0.lastReadAt != nil }.sorted { ($0.lastReadAt ?? .distantPast) > ($1.lastReadAt ?? .distantPast) }
                if books.isEmpty {
                    Text("翻开第一本书后，阅读记录会显示在这里。").font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(books.prefix(12)) { book in
                    Button { reading = ReaderRoute(id: "stats", book: book.id) } label: { BookListRow(book: book) }.buttonStyle(PressBook())
                }
            }.padding(.horizontal, 20).padding(.top, 15).padding(.bottom, 30).readingSurface()
        }
        .background(Color.paper)
        .animation(reduced ? nil : .snappy, value: period)
        .onChange(of: period) { _, _ in selected = nil }
        .onAppear { withAnimation(reduced ? nil : .easeOut(duration: 0.56)) { appeared = true } }
        .readerPresentation($reading, closeParent: false) { ReaderView(bookID: $0.book) }
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(spacing: 5) {
            Text(value).font(.system(.title2, design: .rounded, weight: .semibold)).contentTransition(.numericText())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}
