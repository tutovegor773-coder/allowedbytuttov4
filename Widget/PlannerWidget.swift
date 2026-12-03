import WidgetKit
import SwiftUI

struct PlannerEntry: TimelineEntry {
    let date: Date
    let snap: Snapshot
    let className: String
    let showEmoji: Bool
    let theme: AppTheme
}

// MARK: - Provider
// Для каждой границы (начало/конец урока) создаётся отдельная запись таймлайна,
// а обратный отсчёт рисуется системой через Text(timerInterval:) — он тикает сам, без перезагрузки виджета.

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> PlannerEntry { Self.sample(Store.load()) }

    func getSnapshot(in context: Context, completion: @escaping (PlannerEntry) -> Void) {
        let data = Store.load()
        if context.isPreview || (data.lessons.isEmpty && data.replacements.isEmpty) {
            completion(Self.sample(data))
        } else {
            completion(Self.entry(ScheduleEngine(data: data), Date(), data))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlannerEntry>) -> Void) {
        let data = Store.load()
        let now = Date()

        // Виджет не видит данные приложения (нет общей App Group) — говорим об этом прямо.
        if !Store.sharedAvailable {
            let e = Self.message("Нет доступа к данным приложения. Переустановите его с поддержкой App Groups.", data)
            completion(Timeline(entries: [e], policy: .after(now.addingTimeInterval(15 * 60))))
            return
        }
        if data.lessons.isEmpty && data.replacements.isEmpty {
            let e = Self.message("Откройте приложение и загрузите расписание", data)
            completion(Timeline(entries: [e], policy: .after(now.addingTimeInterval(15 * 60))))
            return
        }

        let engine = ScheduleEngine(data: data)
        let dates = [now] + Array(engine.boundaries(from: now, days: 3).prefix(60))
        let entries = dates.map { Self.entry(engine, $0, data) }
        let cal = Calendar.current
        let nextMidnight = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now.addingTimeInterval(3600)
        let refresh = (dates.count > 1 ? dates.last! : nextMidnight).addingTimeInterval(60)
        completion(Timeline(entries: entries, policy: .after(refresh)))
    }

    static func entry(_ engine: ScheduleEngine, _ date: Date, _ data: PlannerData) -> PlannerEntry {
        PlannerEntry(date: date, snap: engine.snapshot(at: date), className: data.className,
                     showEmoji: data.showEmoji, theme: data.theme)
    }

    static func message(_ text: String, _ data: PlannerData) -> PlannerEntry {
        PlannerEntry(date: Date(),
                     snap: Snapshot(phase: .noLessons(reason: text), today: [], upcoming: nil),
                     className: data.className, showEmoji: data.showEmoji, theme: data.theme)
    }

    static func sample(_ data: PlannerData) -> PlannerEntry {
        let now = Date()
        let cur = ResolvedLesson(number: 3, subject: "Математика", teacher: "Иванова И.И.", room: "215",
                                 start: now.addingTimeInterval(-20 * 60), end: now.addingTimeInterval(25 * 60),
                                 changed: false, baseID: nil)
        let next = ResolvedLesson(number: 4, subject: "Физика", teacher: "Петров П.П.", room: "301",
                                  start: now.addingTimeInterval(35 * 60), end: now.addingTimeInterval(80 * 60),
                                  changed: false, baseID: nil)
        return PlannerEntry(date: now,
                            snap: Snapshot(phase: .lesson(current: cur, next: next), today: [cur, next], upcoming: nil),
                            className: data.className.isEmpty ? "10А" : data.className,
                            showEmoji: data.showEmoji, theme: data.theme)
    }
}

// MARK: - Виджет

@main
struct PlannerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PlannerWidget", provider: Provider()) { entry in
            PlannerWidgetView(entry: entry)
        }
        .configurationDisplayName("Расписание")
        .description("Текущий и следующий урок, кабинет, преподаватель и таймер до конца урока или перемены.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

extension View {
    @ViewBuilder
    func forcedScheme(_ scheme: ColorScheme?) -> some View {
        if let scheme {
            self.environment(\.colorScheme, scheme)
        } else {
            self
        }
    }
}

struct PlannerWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PlannerEntry

    private var isLarge: Bool { family == .systemLarge }

    var body: some View {
        Group {
            switch family {
            case .systemSmall: SmallView(entry: entry)
            case .systemMedium: MediumView(entry: entry)
            default: LargeView(entry: entry)
            }
        }
        .foregroundStyle(isLarge ? Color.primary : Color.white)
        .forcedScheme(isLarge ? entry.theme.colorScheme : nil)
        .containerBackground(for: .widget) {
            if isLarge {
                entry.theme.widgetBackground
            } else {
                let c = entry.snap.phase.accentColor
                LinearGradient(colors: [c, c.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
}

// MARK: - Общие элементы

/// Обратный отсчёт: система сама обновляет его каждую секунду.
struct Countdown: View {
    let from: Date
    let to: Date
    var size: CGFloat = 30
    var body: some View {
        Text(timerInterval: min(from, to)...to, countsDown: true, showsHours: to.timeIntervalSince(from) >= 3600)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

func detailLine(_ l: ResolvedLesson) -> String {
    [l.room.isEmpty ? "" : "каб. \(l.room)", l.teacher].filter { !$0.isEmpty }.joined(separator: " · ")
}

// MARK: - Маленький (и левая часть среднего)

struct SmallView: View {
    let entry: PlannerEntry

    private func title(_ s: String) -> String { titled(s, emoji: entry.showEmoji) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            switch entry.snap.phase {
            case .lesson(let cur, let next):
                HStack {
                    Text("\(cur.number) урок")
                    Spacer()
                    if !cur.room.isEmpty { Text("каб. \(cur.room)") }
                }
                .font(.caption2.weight(.semibold)).opacity(0.85)
                Text(title(cur.subject)).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                Text("До перемены").font(.system(size: 10, weight: .semibold)).textCase(.uppercase).opacity(0.8)
                Countdown(from: entry.date, to: cur.end, size: 32)
                ProgressView(timerInterval: cur.start...cur.end, countsDown: false,
                             label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .tint(.white)
                Text(next.map { "Далее: " + title($0.subject) + " · \($0.start.hm)" } ?? "Последний урок")
                    .font(.caption2).lineLimit(1).opacity(0.85)

            case .breakTime(let next, let before):
                Text(before ? "До уроков" : "Перемена").font(.caption.weight(.semibold)).opacity(0.9)
                Text(before ? "До первого урока" : "До начала урока")
                    .font(.system(size: 10, weight: .semibold)).textCase(.uppercase).opacity(0.8)
                Countdown(from: entry.date, to: next.start, size: 32)
                Spacer(minLength: 0)
                Text("\(next.number) урок · \(next.start.hm)").font(.caption2).opacity(0.85)
                Text(title(next.subject)).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
                if !detailLine(next).isEmpty {
                    Text(detailLine(next)).font(.caption2).opacity(0.85).lineLimit(1)
                }

            case .finished:
                Text("Уроки закончились").font(.headline)
                Spacer(minLength: 0)
                UpcomingLine(plan: entry.snap.upcoming, showEmoji: entry.showEmoji)

            case .noLessons(let reason):
                Text(reason).font(.headline).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                UpcomingLine(plan: entry.snap.upcoming, showEmoji: entry.showEmoji)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct UpcomingLine: View {
    let plan: DayPlan?
    let showEmoji: Bool
    var body: some View {
        if let plan, let f = plan.lessons.first {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(plan.title) · с \(f.start.hm)").font(.caption2).opacity(0.85).lineLimit(1)
                Text(titled(f.subject, emoji: showEmoji)).font(.subheadline.weight(.semibold)).lineLimit(2)
            }
        }
    }
}

// MARK: - Средний (как на макете: слева текущий урок и таймер, справа «Далее»)

struct MediumView: View {
    let entry: PlannerEntry

    private var listing: (title: String, lessons: [ResolvedLesson]) {
        let s = entry.snap
        switch s.phase {
        case .lesson(let cur, _): return ("Далее", s.today.filter { $0.start >= cur.end })
        case .breakTime(let n, _): return ("Далее", s.today.filter { $0.start >= n.start })
        default: return (s.upcoming?.title ?? "", s.upcoming?.lessons ?? [])
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            SmallView(entry: entry).frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 5) {
                Text(listing.title).font(.caption.weight(.semibold)).opacity(0.75)
                if listing.lessons.isEmpty {
                    Text("Больше уроков нет").font(.subheadline).opacity(0.75)
                }
                ForEach(listing.lessons.prefix(3)) { l in
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(l.start.hm) · " + titled(l.subject, emoji: entry.showEmoji))
                            .font(.subheadline.weight(.semibold)).lineLimit(1)
                        if !detailLine(l).isEmpty {
                            Text(detailLine(l)).font(.caption2).opacity(0.8).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Большой

struct LessonRowView: View {
    let l: ResolvedLesson
    let now: Date
    let showEmoji: Bool

    var body: some View {
        let isCurrent = l.start <= now && now < l.end
        let isPast = l.end <= now
        let color = Palette.color(for: l.subject)
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4)
            VStack(alignment: .leading, spacing: 0) {
                Text("\(l.number). " + titled(l.subject, emoji: showEmoji)).font(.subheadline.weight(.semibold)).lineLimit(1)
                if !detailLine(l).isEmpty {
                    Text(detailLine(l)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Text("\(l.start.hm)–\(l.end.hm)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 6)
        .background(isCurrent ? color.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .opacity(isPast ? 0.45 : 1)
    }
}

struct LargeView: View {
    let entry: PlannerEntry

    private var header: String {
        switch entry.snap.phase {
        case .lesson, .breakTime: return "Сегодня"
        case .finished: return "Уроки закончились"
        case .noLessons(let reason): return reason
        }
    }

    private var plan: (subtitle: String?, lessons: [ResolvedLesson]) {
        switch entry.snap.phase {
        case .lesson, .breakTime: return (nil, entry.snap.today)
        default: return (entry.snap.upcoming?.title, entry.snap.upcoming?.lessons ?? [])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(header).font(.headline)
                Spacer()
                Text(entry.className).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            }
            if let sub = plan.subtitle {
                Text(sub).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            if plan.lessons.isEmpty {
                Spacer()
                Text("Расписание на ближайшие дни пусто").font(.subheadline).foregroundStyle(.secondary)
            }
            ForEach(plan.lessons.prefix(9)) { l in
                LessonRowView(l: l, now: entry.date, showEmoji: entry.showEmoji)
            }
            Spacer(minLength: 0)
        }
    }
}
