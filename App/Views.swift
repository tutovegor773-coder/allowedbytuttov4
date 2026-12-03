import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Корневой экран

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.data.className.isEmpty {
                ClassPickerView(isOnboarding: true)
            } else if model.data.lessons.isEmpty && !model.data.manualMode {
                WelcomeImportView()
            } else {
                MainTabs()
            }
        }
        .animation(.smooth, value: model.data.className.isEmpty)
        .animation(.smooth, value: model.data.lessons.isEmpty)
        .overlay {
            if model.importing {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    ProgressView("Распознаю расписание…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
        .sheet(item: $model.dayDraft) { DayImportSheet(draft: $0) }
        .task {
            await Notifier.requestAuthorization()
            Notifier.reschedule(model.data)
        }
        .alert("Не получилось", isPresented: Binding(
            get: { model.importMessage != nil },
            set: { if !$0 { model.importMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.importMessage ?? "")
        }
    }
}

struct MainTabs: View {
    var body: some View {
        TabView {
            TodayView().tabItem { Label("Сегодня", systemImage: "clock") }
            WeekView().tabItem { Label("Неделя", systemImage: "calendar") }
            ChangesView().tabItem { Label("Замены", systemImage: "arrow.triangle.2.circlepath") }
            SettingsView().tabItem { Label("Настройки", systemImage: "gearshape") }
        }
    }
}

// MARK: - Выбор класса

struct ClassPickerView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var isOnboarding = false
    @State private var grade = 10
    @State private var letter = "А"
    @State private var custom = ""
    private let letters = ["А", "Б", "В", "Г", "Д", "Е", "Ж"]

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if isOnboarding {
                    Image(systemName: "graduationcap.fill").font(.system(size: 56)).foregroundStyle(.tint)
                    Text("В каком вы классе?").font(.largeTitle.bold())
                }
                HStack(spacing: 0) {
                    Picker("Класс", selection: $grade) {
                        ForEach(1...11, id: \.self) { Text("\($0)").tag($0) }
                    }.pickerStyle(.wheel)
                    Picker("Буква", selection: $letter) {
                        ForEach(letters, id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.wheel)
                }
                .frame(height: 150)
                TextField("Или впишите свой вариант", text: $custom)
                    .textFieldStyle(.roundedBorder)
                Button {
                    let c = custom.trimmingCharacters(in: .whitespaces)
                    model.setClass(c.isEmpty ? "\(grade)\(letter)" : c)
                    dismiss()
                } label: {
                    Text("Продолжить").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                Spacer()
            }
            .padding()
            .navigationTitle(isOnboarding ? "" : "Класс")
            .toolbar {
                if !isOnboarding {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                }
            }
        }
    }
}

// MARK: - Загрузка расписания

struct ImportButtons: View {
    @EnvironmentObject var model: AppModel
    @State private var showImporter = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Group {
            Button { showImporter = true } label: {
                Label("Файл: PDF, Excel, Word, фото", systemImage: "doc.badge.plus")
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Фото из галереи", systemImage: "photo")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await model.importDocument(from: url) }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                if let d = try? await item.loadTransferable(type: Data.self) { await model.importPhoto(d) }
                photo = nil
            }
        }
    }
}

struct WelcomeImportView: View {
    @EnvironmentObject var model: AppModel
    @State private var showClass = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "doc.text.viewfinder").font(.system(size: 60)).foregroundStyle(.tint)
            Text("Загрузите расписание школы").font(.title.bold()).multilineTextAlignment(.center)
            Text("Класс \(model.data.className). Приложение найдёт ваш класс в документе и соберёт расписание.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(spacing: 12) { ImportButtons() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            Button("Добавить уроки вручную") { model.data.manualMode = true }
            Button("Сменить класс") { showClass = true }.font(.footnote)
            Spacer()
        }
        .padding(24)
        .sheet(isPresented: $showClass) { ClassPickerView() }
    }
}

// MARK: - Сегодня

struct TodayView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: Date(), by: 1)) { ctx in
                let snap = model.engine.snapshot(at: ctx.date)
                ScrollView {
                    VStack(spacing: 14) {
                        StatusCard(snap: snap, now: ctx.date)
                        if !snap.today.isEmpty {
                            ForEach(snap.today) { l in
                                LessonCard(lesson: l, now: ctx.date)
                            }
                        } else if let up = snap.upcoming {
                            Text(up.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                            ForEach(up.lessons) { l in LessonCard(lesson: l, now: ctx.date) }
                        }
                    }
                    .padding()
                }
                .animation(.smooth, value: snap.today.count)
            }
            .navigationTitle("Класс \(model.data.className)")
        }
    }
}

struct StatusCard: View {
    @EnvironmentObject var model: AppModel
    let snap: Snapshot
    let now: Date

    private func detail(_ l: ResolvedLesson) -> String {
        [l.teacher, l.room.isEmpty ? "" : "каб. \(l.room)"].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func title(_ s: String) -> String { titled(s, emoji: model.data.showEmoji) }

    /// Живой таймер: тикает каждую секунду, до часа показывает «мм:сс», дольше — «ч:мм:сс».
    private func timerText(until end: Date) -> some View {
        Text(timerInterval: min(now, end)...end, countsDown: true, showsHours: end.timeIntervalSince(now) >= 3600)
            .font(.system(size: 46, weight: .bold, design: .rounded))
            .monospacedDigit()
    }

    var body: some View {
        let accent = snap.phase.accentColor
        VStack(alignment: .leading, spacing: 8) {
            switch snap.phase {
            case .lesson(let cur, let next):
                Text("\(cur.number) урок · до \(cur.end.hm)").font(.subheadline.weight(.medium)).opacity(0.85)
                Text(title(cur.subject)).font(.title.bold())
                if !detail(cur).isEmpty { Text(detail(cur)).opacity(0.9) }
                Text("До перемены").font(.caption.weight(.semibold)).textCase(.uppercase).opacity(0.8)
                timerText(until: cur.end)
                ProgressView(timerInterval: cur.start...cur.end, countsDown: false,
                             label: { EmptyView() }, currentValueLabel: { EmptyView() })
                    .tint(.white)
                Text(next.map { "Далее: " + title($0.subject) + " в \($0.start.hm)" } ?? "Это последний урок")
                    .font(.subheadline).opacity(0.9)

            case .breakTime(let next, let before):
                Text(before ? "До начала уроков" : "Перемена").font(.subheadline.weight(.medium)).opacity(0.9)
                Text(before ? "До первого урока" : "До начала урока")
                    .font(.caption.weight(.semibold)).textCase(.uppercase).opacity(0.8)
                timerText(until: next.start)
                Text("\(next.number) урок · " + title(next.subject)).font(.title3.bold())
                if !detail(next).isEmpty { Text(detail(next)).opacity(0.9) }
                Text("Начало в \(next.start.hm)").font(.subheadline).opacity(0.9)

            case .finished:
                Text("Уроки закончились").font(.title.bold())
                if let up = snap.upcoming, let f = up.lessons.first {
                    Text("\(up.title): первый урок в \(f.start.hm) — " + title(f.subject)).opacity(0.9)
                }

            case .noLessons(let reason):
                Text(reason).font(.title.bold())
                if let up = snap.upcoming, let f = up.lessons.first {
                    Text("\(up.title): первый урок в \(f.start.hm) — " + title(f.subject)).opacity(0.9)
                }
            }
        }
        .foregroundStyle(Color.white)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [accent, accent.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing))
        )
    }
}

struct LessonCard: View {
    @EnvironmentObject var model: AppModel
    let lesson: ResolvedLesson
    let now: Date

    var body: some View {
        let isCurrent = lesson.start <= now && now < lesson.end
        let isPast = lesson.end <= now
        let color = Palette.color(for: lesson.subject)
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 6)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("\(lesson.number). " + titled(lesson.subject, emoji: model.data.showEmoji)).font(.headline).lineLimit(1)
                    if lesson.changed {
                        Text("замена").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.orange.opacity(0.25), in: Capsule())
                    }
                }
                let d = [lesson.teacher, lesson.room.isEmpty ? "" : "каб. \(lesson.room)"].filter { !$0.isEmpty }.joined(separator: " · ")
                if !d.isEmpty { Text(d).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(lesson.start.hm).font(.subheadline.weight(.semibold)).monospacedDigit()
                Text(lesson.end.hm).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .padding(12)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(isCurrent ? color : .clear, lineWidth: 2))
        .opacity(isPast ? 0.5 : 1)
    }
}

// MARK: - Неделя

struct WeekView: View {
    @EnvironmentObject var model: AppModel
    @State private var offset = 0
    @State private var editing: Lesson?
    @State private var replacing: Replacement?

    private var days: [Date] {
        let e = model.engine
        let ref = e.cal.date(byAdding: .day, value: offset * 7, to: Date()) ?? Date()
        let start = e.weekStart(of: ref)
        return (0..<7).compactMap { e.cal.date(byAdding: .day, value: $0, to: start) }
    }

    private var weekTitle: String {
        switch offset {
        case 0: return "Эта неделя"
        case 1: return "Следующая неделя"
        case -1: return "Прошлая неделя"
        default:
            guard let first = days.first, let last = days.last else { return "" }
            let f = DateFormatter()
            f.locale = Locale(identifier: "ru_RU")
            f.dateFormat = "d MMM"
            return "\(f.string(from: first)) – \(f.string(from: last))"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button { withAnimation { offset -= 1 } } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(.borderless)
                        Spacer()
                        VStack(spacing: 2) {
                            Text(weekTitle).font(.headline)
                            if model.data.alternatingWeeks, let d = days.first {
                                Text(model.engine.isOddWeek(d) ? "Нечётная неделя" : "Чётная неделя")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button { withAnimation { offset += 1 } } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.borderless)
                    }
                }
                ForEach(days, id: \.self) { day in
                    let e = model.engine
                    let ls = e.lessons(on: day)
                    let off = e.dayOff(on: day)
                    if e.weekday(of: day) <= 5 || !ls.isEmpty || off != nil {
                        Section(ScheduleEngine.dayTitle(day)) {
                            if let off {
                                Label(off.title.isEmpty ? "Выходной" : off.title, systemImage: "sun.max").foregroundStyle(.secondary)
                            } else if ls.isEmpty {
                                Text("Нет уроков").foregroundStyle(.secondary)
                            }
                            ForEach(ls) { l in
                                Button {
                                    if let id = l.baseID, let base = model.data.lessons.first(where: { $0.id == id }) { editing = base }
                                } label: { WeekRow(lesson: l) }
                                .buttonStyle(.plain)
                                .swipeActions {
                                    Button("Замена") { replacing = Replacement(date: day, number: l.number) }.tint(.orange)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Неделя")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button { editing = Lesson(weekday: 1, number: 1, subject: "") } label: { Image(systemName: "plus") }
                }
            }
            .sheet(item: $editing) { LessonEditor(lesson: $0) }
            .sheet(item: $replacing) { ReplacementEditor(item: $0) }
        }
    }
}

struct WeekRow: View {
    @EnvironmentObject var model: AppModel
    let lesson: ResolvedLesson
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Palette.color(for: lesson.subject)).frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text("\(lesson.number). " + titled(lesson.subject, emoji: model.data.showEmoji)).font(.body)
                    if lesson.changed { Image(systemName: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.orange) }
                }
                let d = [lesson.teacher, lesson.room.isEmpty ? "" : "каб. \(lesson.room)"].filter { !$0.isEmpty }.joined(separator: " · ")
                if !d.isEmpty { Text(d).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text("\(lesson.start.hm)–\(lesson.end.hm)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Редактирование урока

struct LessonEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var lesson: Lesson
    private static let days = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]

    private var isNew: Bool { !model.data.lessons.contains { $0.id == lesson.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Предмет", text: $lesson.subject)
                    TextField("Преподаватель", text: $lesson.teacher)
                    TextField("Кабинет", text: $lesson.room)
                }
                Section {
                    Picker("День", selection: $lesson.weekday) {
                        ForEach(1...7, id: \.self) { Text(Self.days[$0 - 1]).tag($0) }
                    }
                    Stepper("Урок № \(lesson.number)", value: $lesson.number, in: 1...12)
                    if model.data.alternatingWeeks {
                        Picker("Неделя", selection: $lesson.week) {
                            ForEach(WeekParity.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                }
                if !isNew {
                    Section {
                        Button("Удалить урок", role: .destructive) {
                            model.data.lessons.removeAll { $0.id == lesson.id }
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Новый урок" : "Урок")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        var l = lesson
                        l.subject = l.subject.trimmingCharacters(in: .whitespaces)
                        guard !l.subject.isEmpty else { return }
                        if let i = model.data.lessons.firstIndex(where: { $0.id == l.id }) {
                            model.data.lessons[i] = l
                        } else {
                            model.data.lessons.append(l)
                        }
                        model.data.manualMode = true
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Замены, отмены, каникулы

struct ChangesView: View {
    @EnvironmentObject var model: AppModel
    @State private var replacing: Replacement?
    @State private var dayOff: DayOff?

    private let df: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEE, d MMM"
        return f
    }()

    var body: some View {
        NavigationStack {
            List {
                Section("Замены и отмены") {
                    if model.data.replacements.isEmpty { Text("Пока нет").foregroundStyle(.secondary) }
                    ForEach(model.data.replacements.sorted { $0.date < $1.date }) { r in
                        Button { replacing = r } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(df.string(from: r.date)) · \(r.number) урок").font(.headline)
                                Text(summary(r)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { idx in
                        let sorted = model.data.replacements.sorted { $0.date < $1.date }
                        let ids = Set(idx.map { sorted[$0].id })
                        model.data.replacements.removeAll { ids.contains($0.id) }
                    }
                }
                Section("Каникулы и выходные") {
                    if model.data.daysOff.isEmpty { Text("Пока нет").foregroundStyle(.secondary) }
                    ForEach(model.data.daysOff.sorted { $0.start < $1.start }) { d in
                        Button { dayOff = d } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(d.title.isEmpty ? "Выходной" : d.title).font(.headline)
                                Text("\(df.string(from: d.start)) — \(df.string(from: d.end))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { idx in
                        let sorted = model.data.daysOff.sorted { $0.start < $1.start }
                        let ids = Set(idx.map { sorted[$0].id })
                        model.data.daysOff.removeAll { ids.contains($0.id) }
                    }
                }
            }
            .navigationTitle("Замены")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Замена или отмена урока", systemImage: "arrow.triangle.2.circlepath") {
                            replacing = Replacement(date: Date(), number: 1)
                        }
                        Button("Каникулы / выходные", systemImage: "sun.max") {
                            dayOff = DayOff(start: Date(), end: Date(), title: "")
                        }
                    } label: { Image(systemName: "plus") }
                }
            }
            .sheet(item: $replacing) { ReplacementEditor(item: $0) }
            .sheet(item: $dayOff) { DayOffEditor(item: $0) }
        }
    }

    private func summary(_ r: Replacement) -> String {
        if r.cancelled { return "Урок отменён" }
        let parts = [r.subject, r.teacher, r.room.map { "каб. \($0)" }].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Без изменений" : parts.joined(separator: " · ")
    }
}

struct ReplacementEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var item: Replacement

    private func text(_ kp: WritableKeyPath<Replacement, String?>) -> Binding<String> {
        Binding(get: { item[keyPath: kp] ?? "" }, set: { item[keyPath: kp] = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Дата", selection: $item.date, displayedComponents: .date)
                    Stepper("Урок № \(item.number)", value: $item.number, in: 1...12)
                    Toggle("Урок отменён", isOn: $item.cancelled)
                }
                if !item.cancelled {
                    Section {
                        TextField("Новый предмет", text: text(\.subject))
                        TextField("Другой преподаватель", text: text(\.teacher))
                        TextField("Другой кабинет", text: text(\.room))
                    } footer: {
                        Text("Оставьте пустым то, что не меняется.")
                    }
                }
            }
            .navigationTitle("Замена")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        var r = item
                        let cal = Calendar.current
                        r.date = cal.startOfDay(for: r.date)
                        model.data.replacements.removeAll {
                            $0.id == r.id || (cal.isDate($0.date, inSameDayAs: r.date) && $0.number == r.number)
                        }
                        model.data.replacements.append(r)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct DayOffEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var item: DayOff

    var body: some View {
        NavigationStack {
            Form {
                TextField("Название (например, Каникулы)", text: $item.title)
                DatePicker("С", selection: $item.start, displayedComponents: .date)
                DatePicker("По", selection: $item.end, in: item.start..., displayedComponents: .date)
            }
            .navigationTitle("Выходные")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        model.data.daysOff.removeAll { $0.id == item.id }
                        model.data.daysOff.append(item)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Настройки

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showClass = false
    @State private var showRestore = false
    @State private var exportURL: URL?

    private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Calendar.current.date(bySettingHour: minutes.wrappedValue / 60, minute: minutes.wrappedValue % 60, second: 0, of: Date()) ?? Date() },
            set: {
                let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
                minutes.wrappedValue = (c.hour ?? 0) * 60 + (c.minute ?? 0)
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Класс") {
                    HStack {
                        Text(model.data.className).font(.headline)
                        Spacer()
                        Button("Сменить") { showClass = true }
                    }
                }
                Section("Оформление") {
                    Picker("Тема", selection: $model.data.theme) {
                        ForEach(AppTheme.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Смайлики у предметов", isOn: $model.data.showEmoji)
                }
                Section {
                    ImportButtons()
                    if let name = model.data.sourceFileName {
                        Text("Загружено: \(name)").font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text("Расписание") } footer: {
                    Text("Новая загрузка заменяет уроки. Замены и каникулы сохраняются.")
                }
                Section {
                    DayImportButtons()
                } header: { Text("Расписание на один день") } footer: {
                    Text("Загрузите фото или файл с уроками одного дня. День недели и дату приложение определит само, а потом вы выберете: оставить на все недели или только на этот день.")
                }
                Section {
                    Toggle("Чётная и нечётная недели", isOn: $model.data.alternatingWeeks)
                    if model.data.alternatingWeeks {
                        Toggle("Поменять чётность местами", isOn: $model.data.swapParity)
                        Text("Сейчас: \(model.engine.isOddWeek(Date()) ? "нечётная" : "чётная") неделя")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } footer: {
                    if model.data.alternatingWeeks {
                        Text("Для каждого урока можно выбрать неделю: нажмите на него во вкладке «Неделя».")
                    }
                }
                Section("Звонки") {
                    ForEach($model.data.bells) { $bell in
                        HStack {
                            Text("\(bell.number)").frame(width: 24, alignment: .leading).foregroundStyle(.secondary)
                            DatePicker("", selection: timeBinding($bell.startMinutes), displayedComponents: .hourAndMinute).labelsHidden()
                            Text("—")
                            DatePicker("", selection: timeBinding($bell.endMinutes), displayedComponents: .hourAndMinute).labelsHidden()
                        }
                    }
                    .onDelete { model.data.bells.remove(atOffsets: $0) }
                    Button("Добавить урок в звонки") {
                        let last = model.data.bells.max(by: { $0.number < $1.number })
                        let start = (last?.endMinutes ?? 475) + 10
                        model.data.bells.append(Bell(number: (last?.number ?? 0) + 1, startMinutes: start, endMinutes: start + 45))
                    }
                }
                Section("Уведомления") {
                    Toggle("Напоминать об уроке", isOn: $model.data.notificationsEnabled)
                    if model.data.notificationsEnabled {
                        Stepper("За \(model.data.notifyMinutes) мин", value: $model.data.notifyMinutes, in: 1...30)
                    }
                }
                Section {
                    Label(Store.sharedAvailable ? "Виджет видит данные приложения" : "Виджет не видит данные (нет App Group)",
                          systemImage: Store.sharedAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(Store.sharedAvailable ? Color.green : Color.orange)
                } header: { Text("Виджет") } footer: {
                    Text("Если здесь предупреждение, переустановите приложение через Sideloadly или AltStore с включённой поддержкой App Groups.")
                }
                Section {
                    if let url = exportURL {
                        ShareLink(item: url) { Label("Сохранить резервную копию", systemImage: "square.and.arrow.up") }
                    }
                    Button { showRestore = true } label: { Label("Восстановить из копии", systemImage: "arrow.counterclockwise") }
                } header: { Text("Резервная копия") } footer: {
                    Text("Данные хранятся только на устройстве, интернет не нужен. Предыдущая версия сохраняется автоматически.")
                }
            }
            .navigationTitle("Настройки")
            .onAppear { exportURL = Store.exportBackup(model.data) }
            .onChange(of: model.data) { _, new in exportURL = Store.exportBackup(new) }
            .sheet(isPresented: $showClass) { ClassPickerView() }
            .fileImporter(isPresented: $showRestore, allowedContentTypes: [.json]) { result in
                if case .success(let url) = result { model.restore(from: url) }
            }
        }
    }
}

// MARK: - Расписание на один день

struct DayImportButtons: View {
    @EnvironmentObject var model: AppModel
    @State private var showImporter = false
    @State private var photo: PhotosPickerItem?

    var body: some View {
        Group {
            Button { showImporter = true } label: {
                Label("Файл с расписанием дня", systemImage: "doc.badge.plus")
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task { await model.importDay(from: url) }
                }
            }
            PhotosPicker(selection: $photo, matching: .images) {
                Label("Фото расписания дня", systemImage: "photo")
            }
            .onChange(of: photo) { _, item in
                guard let item else { return }
                Task {
                    if let d = try? await item.loadTransferable(type: Data.self) { await model.importDayPhoto(d) }
                    photo = nil
                }
            }
        }
    }
}

struct DayImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var draft: DayDraft
    @State private var scope: DayScope = .everyWeek
    private static let days = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if draft.lessons.isEmpty {
                        Text("Уроков не осталось").foregroundStyle(.secondary)
                    }
                    ForEach($draft.lessons) { $l in
                        VStack(alignment: .leading, spacing: 6) {
                            TextField("Предмет", text: $l.subject)
                            HStack {
                                TextField("Преподаватель", text: $l.teacher)
                                TextField("Каб.", text: $l.room).frame(width: 64)
                            }
                            .font(.subheadline)
                            Stepper("Урок № \(l.number)", value: $l.number, in: 1...12)
                                .font(.subheadline)
                        }
                    }
                    .onDelete { draft.lessons.remove(atOffsets: $0) }
                } header: { Text("Найденные уроки") } footer: {
                    Text("Можно поправить текст или удалить строку свайпом влево.")
                }

                Section {
                    Picker("День недели", selection: $draft.weekday) {
                        ForEach(1...7, id: \.self) { Text(Self.days[$0 - 1]).tag($0) }
                    }
                } header: { Text("День") } footer: {
                    Text(draft.detected ? "День определён по документу — проверьте, что он верный."
                                        : "В документе день не найден — выберите его вручную.")
                }

                Section {
                    Picker("Сохранить", selection: $scope) {
                        Text("На каждую неделю").tag(DayScope.everyWeek)
                        Text("Только на один день").tag(DayScope.singleDate)
                    }
                    .pickerStyle(.segmented)
                    if scope == .singleDate {
                        DatePicker("Дата", selection: $draft.date, displayedComponents: .date)
                    }
                } header: { Text("Как сохранить") } footer: {
                    Text(scope == .everyWeek
                         ? "Уроки этого дня недели на всех неделях заменятся этим расписанием."
                         : "Изменится только выбранная дата, остальные недели останутся как были.")
                }
            }
            .navigationTitle("Расписание дня")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: draft.date) { _, new in
                let wd = model.engine.weekday(of: new)
                if draft.weekday != wd { draft.weekday = wd }
            }
            .onChange(of: draft.weekday) { _, new in
                if scope == .singleDate, model.engine.weekday(of: draft.date) != new {
                    draft.date = model.nextDate(forWeekday: new)
                }
            }
            .onChange(of: scope) { _, new in
                if new == .singleDate, model.engine.weekday(of: draft.date) != draft.weekday {
                    draft.date = model.nextDate(forWeekday: draft.weekday)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        model.applyDay(draft, scope: scope)
                        dismiss()
                    }
                    .disabled(draft.lessons.isEmpty)
                }
            }
        }
    }
}
