import Foundation

struct ResolvedLesson: Identifiable, Hashable {
    var number: Int
    var subject: String
    var teacher: String
    var room: String
    var start: Date
    var end: Date
    var changed: Bool
    var baseID: UUID?
    var id: Int { number }
    var minutes: Int { Int(end.timeIntervalSince(start) / 60) }
}

struct DayPlan {
    var date: Date
    var title: String
    var lessons: [ResolvedLesson]
}

enum Phase {
    case lesson(current: ResolvedLesson, next: ResolvedLesson?)
    case breakTime(next: ResolvedLesson, beforeSchool: Bool)
    case finished
    case noLessons(reason: String)
}

struct Snapshot {
    var phase: Phase
    var today: [ResolvedLesson]
    var upcoming: DayPlan?      // ближайший учебный день после сегодняшнего
}

struct ScheduleEngine {
    let data: PlannerData

    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .current
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4      // нумерация недель по ISO
        return c
    }

    /// 1 = понедельник … 7 = воскресенье
    func weekday(of date: Date) -> Int {
        let w = cal.component(.weekday, from: date)
        return (w + 5) % 7 + 1
    }

    func weekStart(of date: Date) -> Date {
        let day = cal.startOfDay(for: date)
        return cal.date(byAdding: .day, value: -(weekday(of: day) - 1), to: day) ?? day
    }

    func isOddWeek(_ date: Date) -> Bool {
        var odd = cal.component(.weekOfYear, from: date) % 2 == 1
        if data.swapParity { odd.toggle() }
        return odd
    }

    func dayOff(on date: Date) -> DayOff? {
        let d = cal.startOfDay(for: date)
        return data.daysOff.first { cal.startOfDay(for: $0.start) <= d && d <= cal.startOfDay(for: $0.end) }
    }

    /// Уроки на дату с учётом чётной/нечётной недели, замен, отмен и каникул.
    func lessons(on date: Date) -> [ResolvedLesson] {
        let day = cal.startOfDay(for: date)
        if dayOff(on: day) != nil { return [] }
        let wd = weekday(of: day)
        let odd = isOddWeek(day)
        let base = data.lessons.filter { l in
            l.weekday == wd && (!data.alternatingWeeks || l.week == .both || (l.week == .odd) == odd)
        }
        let reps = data.replacements.filter { cal.isDate($0.date, inSameDayAs: day) }
        var numbers = Set(base.map { $0.number })
        numbers.formUnion(reps.map { $0.number })

        var result: [ResolvedLesson] = []
        for n in numbers.sorted() {
            guard let bell = data.bells.first(where: { $0.number == n }) else { continue }
            var subject = "", teacher = "", room = ""
            var changed = false
            let b = base.first(where: { $0.number == n })
            if let b {
                subject = b.subject; teacher = b.teacher; room = b.room
            }
            if let r = reps.first(where: { $0.number == n }) {
                if r.cancelled { continue }
                if let s = r.subject, !s.isEmpty { subject = s }
                if let t = r.teacher, !t.isEmpty { teacher = t }
                if let rm = r.room, !rm.isEmpty { room = rm }
                changed = true
            }
            guard !subject.isEmpty,
                  let s = cal.date(byAdding: .minute, value: bell.startMinutes, to: day),
                  let e = cal.date(byAdding: .minute, value: bell.endMinutes, to: day) else { continue }
            result.append(ResolvedLesson(number: n, subject: subject, teacher: teacher, room: room,
                                         start: s, end: e, changed: changed, baseID: b?.id))
        }
        return result.sorted { $0.start < $1.start }
    }

    func phase(at now: Date) -> Phase {
        let today = lessons(on: now)
        guard let first = today.first else { return .noLessons(reason: reason(for: now)) }
        if let cur = today.first(where: { $0.start <= now && now < $0.end }) {
            let next = today.first(where: { $0.start >= cur.end })
            return .lesson(current: cur, next: next)
        }
        if let next = today.first(where: { $0.start > now }) {
            return .breakTime(next: next, beforeSchool: now < first.start)
        }
        return .finished
    }

    func upcoming(after date: Date) -> DayPlan? {
        let start = cal.startOfDay(for: date)
        for offset in 1...21 {
            guard let d = cal.date(byAdding: .day, value: offset, to: start) else { continue }
            let ls = lessons(on: d)
            if !ls.isEmpty {
                return DayPlan(date: d, title: offset == 1 ? "Завтра" : Self.dayTitle(d), lessons: ls)
            }
        }
        return nil
    }

    func snapshot(at now: Date) -> Snapshot {
        Snapshot(phase: phase(at: now), today: lessons(on: now), upcoming: upcoming(after: now))
    }

    /// Моменты, в которые виджету нужно сменить состояние (начало/конец уроков, полночь).
    func boundaries(from now: Date, days: Int) -> [Date] {
        var set = Set<Date>()
        let start = cal.startOfDay(for: now)
        for offset in 0..<days {
            guard let day = cal.date(byAdding: .day, value: offset, to: start) else { continue }
            if offset > 0 { set.insert(day) }
            for l in lessons(on: day) { set.insert(l.start); set.insert(l.end) }
        }
        return set.filter { $0 > now }.sorted()
    }

    private func reason(for date: Date) -> String {
        if let off = dayOff(on: date) { return off.title.isEmpty ? "Выходной" : off.title }
        let wd = weekday(of: date)
        if wd >= 6 && data.lessons.allSatisfy({ $0.weekday != wd }) { return "Выходной" }
        return "Сегодня уроков нет"
    }

    static func dayTitle(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM"
        return f.string(from: d).capitalizedFirst
    }
}
