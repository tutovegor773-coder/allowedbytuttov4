import SwiftUI
import WidgetKit
import UserNotifications

@main
struct SchoolPlannerApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(model.data.theme.colorScheme)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Notifier.reschedule(model.data)
                        WidgetCenter.shared.reloadAllTimelines()
                    }
                }
        }
    }
}

/// Результат разбора расписания на один день — показывается пользователю на подтверждение.
struct DayDraft: Identifiable {
    let id = UUID()
    var lessons: [Lesson]
    var weekday: Int          // 1 = понедельник … 7 = воскресенье
    var date: Date
    var detected: Bool        // день недели / дата найдены в документе автоматически
}

enum DayScope: Int, CaseIterable, Identifiable {
    case everyWeek = 0        // повторять на всех неделях
    case singleDate = 1       // только на выбранную дату
    var id: Int { rawValue }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var data: PlannerData { didSet { scheduleSave() } }
    @Published var importing = false
    @Published var importMessage: String?
    @Published var dayDraft: DayDraft?
    private var saveTask: Task<Void, Never>?

    init() { data = Store.load() }

    var engine: ScheduleEngine { ScheduleEngine(data: data) }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            Store.save(self.data)
            Notifier.reschedule(self.data)
        }
    }

    func setClass(_ name: String) {
        let changed = name != data.className
        data.className = name
        guard changed, let src = Store.sourceURL else { return }
        Task {
            importing = true
            defer { importing = false }
            do {
                let found = try await ScheduleImporter.lessons(from: src, className: name)
                data.lessons = found
                data.manualMode = false
            } catch {
                importMessage = error.localizedDescription
            }
        }
    }

    // MARK: Расписание на всю неделю

    func importDocument(from url: URL) async {
        importing = true
        defer { importing = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let staged = try Store.stageSource(from: url)
            try await finishImport(staged, displayName: url.lastPathComponent)
        } catch {
            importMessage = error.localizedDescription
        }
    }

    func importPhoto(_ photo: Data) async {
        importing = true
        defer { importing = false }
        do {
            let staged = try Store.stageSource(data: photo, ext: "jpg")
            try await finishImport(staged, displayName: "Фото расписания")
        } catch {
            importMessage = error.localizedDescription
        }
    }

    private func finishImport(_ staged: URL, displayName: String) async throws {
        do {
            let found = try await ScheduleImporter.lessons(from: staged, className: data.className)
            Store.promoteSource(staged)
            data.lessons = found
            data.manualMode = false
            data.sourceFileName = displayName
        } catch {
            Store.discardStaged(staged)
            throw error
        }
    }

    // MARK: Расписание на один день

    func importDay(from url: URL) async {
        importing = true
        defer { importing = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let staged = try Store.stageSource(from: url)
            try await finishDayImport(staged)
        } catch {
            importMessage = error.localizedDescription
        }
    }

    func importDayPhoto(_ photo: Data) async {
        importing = true
        defer { importing = false }
        do {
            let staged = try Store.stageSource(data: photo, ext: "jpg")
            try await finishDayImport(staged)
        } catch {
            importMessage = error.localizedDescription
        }
    }

    private func finishDayImport(_ staged: URL) async throws {
        defer { Store.discardStaged(staged) }
        let parsed = try await ScheduleImporter.dayLessons(from: staged)
        let e = engine
        let date = parsed.date ?? nextDate(forWeekday: parsed.weekday ?? e.weekday(of: Date()))
        let weekday = parsed.weekday ?? e.weekday(of: date)
        dayDraft = DayDraft(lessons: parsed.lessons, weekday: weekday, date: date,
                            detected: parsed.weekday != nil || parsed.date != nil)
    }

    /// Ближайшая (включая сегодня) дата с нужным днём недели.
    func nextDate(forWeekday wd: Int, from ref: Date = Date()) -> Date {
        let e = engine
        let start = e.cal.startOfDay(for: ref)
        for i in 0..<7 {
            if let d = e.cal.date(byAdding: .day, value: i, to: start), e.weekday(of: d) == wd { return d }
        }
        return start
    }

    /// Сохраняет расписание дня: на все недели или только на одну дату.
    func applyDay(_ draft: DayDraft, scope: DayScope) {
        var items: [Lesson] = []
        for l in draft.lessons {
            var x = l
            x.subject = x.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            if !x.subject.isEmpty { items.append(x) }
        }
        var d = data
        switch scope {
        case .everyWeek:
            d.lessons.removeAll { $0.weekday == draft.weekday }
            for var l in items {
                l.weekday = draft.weekday
                l.week = .both
                d.lessons.append(l)
            }
        case .singleDate:
            let cal = engine.cal
            let day = cal.startOfDay(for: draft.date)
            d.replacements.removeAll { cal.isDate($0.date, inSameDayAs: day) }
            let base = ScheduleEngine(data: d).lessons(on: day)
            var seen = Set<Int>()
            for l in items where !seen.contains(l.number) {
                seen.insert(l.number)
                if let b = base.first(where: { $0.number == l.number }),
                   b.subject == l.subject,
                   l.teacher.isEmpty || b.teacher == l.teacher,
                   l.room.isEmpty || b.room == l.room {
                    continue      // совпадает с обычным расписанием — замена не нужна
                }
                d.replacements.append(Replacement(date: day, number: l.number, cancelled: false,
                                                  subject: l.subject,
                                                  teacher: l.teacher.isEmpty ? nil : l.teacher,
                                                  room: l.room.isEmpty ? nil : l.room))
            }
            for b in base where !seen.contains(b.number) {
                d.replacements.append(Replacement(date: day, number: b.number, cancelled: true))
            }
        }
        d.manualMode = true
        data = d
    }

    func restore(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: url),
              let v = try? JSONDecoder().decode(PlannerData.self, from: d) else {
            importMessage = "Не удалось прочитать файл резервной копии."
            return
        }
        data = v
    }
}

// MARK: - Уведомления «скоро урок»

enum Notifier {
    static func requestAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    /// iOS хранит не более 64 запланированных уведомлений — планируем ближайшие 60.
    static func reschedule(_ data: PlannerData) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        guard data.notificationsEnabled, !data.lessons.isEmpty else { return }

        let engine = ScheduleEngine(data: data)
        let cal = engine.cal
        let now = Date()
        var count = 0
        for offset in 0..<21 {
            guard let day = cal.date(byAdding: .day, value: offset, to: cal.startOfDay(for: now)) else { continue }
            for l in engine.lessons(on: day) {
                let fire = l.start.addingTimeInterval(-Double(data.notifyMinutes) * 60)
                if fire <= now { continue }
                let content = UNMutableNotificationContent()
                content.title = "\(l.number) урок: " + titled(l.subject, emoji: data.showEmoji)
                let parts = [l.room.isEmpty ? "" : "каб. \(l.room)", l.teacher].filter { !$0.isEmpty }
                content.body = "Начало в \(l.start.hm)" + (parts.isEmpty ? "" : " · " + parts.joined(separator: " · "))
                content.sound = .default
                let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                center.add(UNNotificationRequest(identifier: "lesson-\(Int(l.start.timeIntervalSince1970))",
                                                 content: content, trigger: trigger))
                count += 1
                if count >= 60 { return }
            }
        }
    }
}
