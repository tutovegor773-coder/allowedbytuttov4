import Foundation
import SwiftUI
import WidgetKit

enum AppGroup {
    /// Должен совпадать с App Group в обоих таргетах (см. project.yml).
    static let id = "group.com.tutovegor773-coder.schoolplanner"

    /// Группа, которая реально доступна в этой сборке.
    /// При установке через Sideloadly / AltStore подписывающий инструмент переписывает
    /// идентификатор группы, поэтому «жёсткий» id может не работать, и виджет не видит
    /// данные приложения. Здесь перебираем все варианты и берём первый рабочий.
    static let resolved: String? = {
        var candidates: [String] = [id]
        candidates += fromProvisioningProfile()
        if let alt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates += alt
        }
        var seen = Set<String>()
        for c in candidates where !c.isEmpty && !seen.contains(c) {
            seen.insert(c)
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: c) != nil {
                return c
            }
        }
        return nil
    }()

    /// Список App Groups из профиля, которым подписано приложение (embedded.mobileprovision).
    private static func fromProvisioningProfile() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return [] }
        let startMarker = Data("<?xml".utf8)
        let endMarker = Data("</plist>".utf8)
        guard let s = data.range(of: startMarker),
              let e = data.range(of: endMarker, options: [], in: s.lowerBound..<data.endIndex) else { return [] }
        let plistData = data.subdata(in: s.lowerBound..<e.upperBound)
        guard let obj = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = obj as? [String: Any],
              let ent = dict["Entitlements"] as? [String: Any],
              let groups = ent["com.apple.security.application-groups"] as? [String] else { return [] }
        return groups
    }
}

enum WeekParity: Int, Codable, CaseIterable, Hashable {
    case both = 0, odd = 1, even = 2
    var title: String {
        switch self {
        case .both: return "Каждую неделю"
        case .odd: return "Нечётная"
        case .even: return "Чётная"
        }
    }
}

enum AppTheme: Int, Codable, CaseIterable, Hashable {
    case system = 0, light = 1, dark = 2

    var title: String {
        switch self {
        case .system: return "Как в системе"
        case .light: return "Светлая"
        case .dark: return "Тёмная"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Фон большого виджета.
    var widgetBackground: Color {
        switch self {
        case .system: return Color(uiColor: .systemBackground)
        case .light: return Color.white
        case .dark: return Color(white: 0.11)
        }
    }
}

struct Lesson: Codable, Identifiable, Hashable {
    var id = UUID()
    var weekday: Int          // 1 = понедельник … 7 = воскресенье
    var number: Int           // номер урока
    var subject: String
    var teacher: String = ""
    var room: String = ""
    var week: WeekParity = .both
}

struct Bell: Codable, Identifiable, Hashable {
    var number: Int
    var startMinutes: Int     // минут от полуночи
    var endMinutes: Int
    var id: Int { number }

    static var defaults: [Bell] {
        (0..<8).map { Bell(number: $0 + 1, startMinutes: 510 + $0 * 55, endMinutes: 555 + $0 * 55) }
    }
}

/// Замена или отмена конкретного урока в конкретный день.
struct Replacement: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var number: Int
    var cancelled = false
    var subject: String?
    var teacher: String?
    var room: String?
}

/// Каникулы, праздники, выходные (диапазон дат включительно).
struct DayOff: Codable, Identifiable, Hashable {
    var id = UUID()
    var start: Date
    var end: Date
    var title: String
}

struct PlannerData: Codable, Equatable {
    var className = ""
    var lessons: [Lesson] = []
    var bells: [Bell] = Bell.defaults
    var replacements: [Replacement] = []
    var daysOff: [DayOff] = []
    var alternatingWeeks = false
    var swapParity = false
    var notificationsEnabled = true
    var notifyMinutes = 5
    var manualMode = false
    var theme: AppTheme = .system
    var showEmoji = true
    var sourceFileName: String?

    init() {}

    // Старые сохранения не содержат новых полей — читаем их «мягко», чтобы ничего не потерять.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        className = try c.decodeIfPresent(String.self, forKey: .className) ?? ""
        lessons = try c.decodeIfPresent([Lesson].self, forKey: .lessons) ?? []
        bells = try c.decodeIfPresent([Bell].self, forKey: .bells) ?? Bell.defaults
        replacements = try c.decodeIfPresent([Replacement].self, forKey: .replacements) ?? []
        daysOff = try c.decodeIfPresent([DayOff].self, forKey: .daysOff) ?? []
        alternatingWeeks = try c.decodeIfPresent(Bool.self, forKey: .alternatingWeeks) ?? false
        swapParity = try c.decodeIfPresent(Bool.self, forKey: .swapParity) ?? false
        notificationsEnabled = try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
        notifyMinutes = try c.decodeIfPresent(Int.self, forKey: .notifyMinutes) ?? 5
        manualMode = try c.decodeIfPresent(Bool.self, forKey: .manualMode) ?? false
        theme = try c.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .system
        showEmoji = try c.decodeIfPresent(Bool.self, forKey: .showEmoji) ?? true
        sourceFileName = try c.decodeIfPresent(String.self, forKey: .sourceFileName)
    }
}

// MARK: - Хранилище в App Group (общее для приложения и виджета)

enum Store {
    /// true, если общее хранилище доступно (иначе виджет не увидит данные приложения).
    static var sharedAvailable: Bool { AppGroup.resolved != nil }

    private static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var folder: URL {
        if let g = AppGroup.resolved,
           let u = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: g) {
            return u
        }
        return documents
    }
    static var dataURL: URL { folder.appendingPathComponent("planner.json") }
    static var backupURL: URL { folder.appendingPathComponent("planner.backup.json") }

    /// Если раньше данные лежали в обычной папке приложения — переносим их в общую.
    private static func migrateIfNeeded() {
        let fm = FileManager.default
        guard folder != documents, !fm.fileExists(atPath: dataURL.path) else { return }
        let old = documents.appendingPathComponent("planner.json")
        if fm.fileExists(atPath: old.path) { try? fm.copyItem(at: old, to: dataURL) }
    }

    static func load() -> PlannerData {
        migrateIfNeeded()
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: dataURL), let v = try? dec.decode(PlannerData.self, from: d) { return v }
        if let d = try? Data(contentsOf: backupURL), let v = try? dec.decode(PlannerData.self, from: d) { return v }
        return PlannerData()
    }

    static func save(_ data: PlannerData) {
        let fm = FileManager.default
        if fm.fileExists(atPath: dataURL.path) {          // автоматическая копия предыдущей версии
            try? fm.removeItem(at: backupURL)
            try? fm.copyItem(at: dataURL, to: backupURL)
        }
        if let d = try? JSONEncoder().encode(data) { try? d.write(to: dataURL, options: .atomic) }
        WidgetCenter.shared.reloadAllTimelines()
    }

    // Исходный документ хранится, чтобы можно было пересобрать расписание при смене класса.
    static var sourceURL: URL? {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .first { $0.lastPathComponent.hasPrefix("source.") }
    }

    static func stageSource(from url: URL) throws -> URL {
        let ext = url.pathExtension.isEmpty ? "dat" : url.pathExtension.lowercased()
        let dest = folder.appendingPathComponent("incoming." + ext)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.copyItem(at: url, to: dest)
        return dest
    }

    static func stageSource(data: Data, ext: String) throws -> URL {
        let dest = folder.appendingPathComponent("incoming." + ext)
        try data.write(to: dest, options: .atomic)
        return dest
    }

    static func promoteSource(_ staged: URL) {
        let fm = FileManager.default
        if let old = sourceURL { try? fm.removeItem(at: old) }
        let dest = folder.appendingPathComponent("source." + staged.pathExtension)
        try? fm.moveItem(at: staged, to: dest)
    }

    static func discardStaged(_ staged: URL) { try? FileManager.default.removeItem(at: staged) }

    static func exportBackup(_ data: PlannerData) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SchoolPlanner-backup.json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(data) else { return nil }
        try? d.write(to: url, options: .atomic)
        return url
    }
}

// MARK: - Цвета предметов (стабильные между запусками и между приложением и виджетом)

enum Palette {
    static let colors: [Color] = [
        Color(red: 0.20, green: 0.45, blue: 0.95), Color(red: 0.95, green: 0.55, blue: 0.15),
        Color(red: 0.20, green: 0.68, blue: 0.40), Color(red: 0.60, green: 0.35, blue: 0.85),
        Color(red: 0.92, green: 0.30, blue: 0.50), Color(red: 0.10, green: 0.62, blue: 0.68),
        Color(red: 0.38, green: 0.36, blue: 0.85), Color(red: 0.85, green: 0.28, blue: 0.25),
        Color(red: 0.45, green: 0.62, blue: 0.20), Color(red: 0.60, green: 0.45, blue: 0.30)
    ]
    static func color(for subject: String) -> Color {
        var h: UInt32 = 5381
        for u in subject.lowercased().unicodeScalars { h = h &* 33 &+ u.value }
        return colors[Int(h % UInt32(colors.count))]
    }
}

extension Phase {
    /// Цвет карточки статуса (в приложении и в виджете).
    var accentColor: Color {
        switch self {
        case .lesson(let cur, _):
            return Palette.color(for: cur.subject)
        case .breakTime(_, let beforeSchool):
            return beforeSchool ? Color(red: 0.35, green: 0.34, blue: 0.84) : Color(red: 0.10, green: 0.62, blue: 0.55)
        case .finished, .noLessons:
            return Color(red: 0.36, green: 0.40, blue: 0.48)
        }
    }
}

// MARK: - Смайлики предметов

enum SubjectIcon {
    // Порядок важен: более специфичные названия идут раньше («физкультура» раньше «физики»).
    private static let table: [(String, [String])] = [
        ("🏃", ["физкульт", "физ-ра", "физра", "физическая культура", "физ.культ", "физ. культ", "спорт"]),
        ("📐", ["геометр"]),
        ("➗", ["математ", "алгебр", "матан"]),
        ("📊", ["статист", "вероятн"]),
        ("📖", ["литератур", "чтени"]),
        ("✏️", ["русск", "родной яз", "родная лит"]),
        ("🇬🇧", ["англ", "english"]),
        ("🇩🇪", ["немец"]),
        ("🇫🇷", ["француз"]),
        ("🇪🇸", ["испанск"]),
        ("🇨🇳", ["китайск"]),
        ("🌍", ["иностр"]),
        ("⚛️", ["физик"]),
        ("🧪", ["хими"]),
        ("🧬", ["биолог"]),
        ("🗺️", ["географ"]),
        ("🏛️", ["истори"]),
        ("👥", ["обществ"]),
        ("⚖️", ["право", "правов"]),
        ("💰", ["экономик", "финанс"]),
        ("💻", ["информат", "икт", "программир"]),
        ("🎨", ["изо", "изобраз", "рисован", "искусств", "мхк"]),
        ("🎵", ["музык", "пение"]),
        ("🛠️", ["технолог", "труд"]),
        ("🛡️", ["обж", "обзр", "безопасност"]),
        ("🔭", ["астроном"]),
        ("♟️", ["шахмат"]),
        ("🏫", ["классный час", "кл. час", "кл.час", "разговоры о важном", "внеурочн"])
    ]

    static func emoji(for subject: String) -> String {
        let s = subject.lowercased()
        for (emoji, keys) in table {
            for k in keys where s.contains(k) { return emoji }
        }
        return "📘"
    }
}

/// Название предмета со смайликом (если включено).
func titled(_ subject: String, emoji: Bool) -> String {
    emoji ? SubjectIcon.emoji(for: subject) + " " + subject : subject
}

extension Date {
    private static let hmFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    var hm: String { Date.hmFormatter.string(from: self) }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
