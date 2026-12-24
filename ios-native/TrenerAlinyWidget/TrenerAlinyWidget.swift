import SwiftUI
import WidgetKit
import AppIntents

private let widgetEndpoint = "https://trener-aliny-widget.alina-3500-2.workers.dev/widget/aline"

// Общее хранилище с приложением (App Group). SideStore переименовывает группу
// при установке (добавляет ID команды), поэтому берём реальное имя из профиля
// внутри расширения. Копия кода из WebViewController.swift — менять синхронно.
enum SharedStore {
    static let baseGroup = "group.com.aline456.treneraliny"
    static let groupID: String = resolveGroupID()
    static let defaults: UserDefaults? = UserDefaults(suiteName: groupID)

    private static func resolveGroupID() -> String {
        let candidates = (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [])
            + provisionedGroups()
        return candidates.first { $0 == baseGroup || $0.hasPrefix(baseGroup + ".") } ?? baseGroup
    }

    private static func provisionedGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any] else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}

private struct CalorieDay: Codable, Identifiable {
    let date: String
    let label: String
    let kcal: Int
    let actualKcal: Int
    let complete: Bool
    var id: String { date }
}

private struct WidgetPayload: Codable {
    let nextDate: TimeInterval?
    let title: String?
    let durationMinutes: Int?
    let workoutDays: [Int]?
    let calorieTarget: Int?
    let todayKcal: Int?
    let calorieDays: [CalorieDay]?
}

private struct WorkoutEntry: TimelineEntry {
    let date: Date
    let payload: WidgetPayload?
}

private struct WorkoutProvider: TimelineProvider {
    func placeholder(in context: Context) -> WorkoutEntry {
        WorkoutEntry(date: .now, payload: samplePayload)
    }

    func getSnapshot(in context: Context, completion: @escaping (WorkoutEntry) -> Void) {
        let payload = loadLocal() ?? loadFromCache()
        completion(WorkoutEntry(date: .now, payload: payload ?? (context.isPreview ? samplePayload : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WorkoutEntry>) -> Void) {
        let nextUpdate = Calendar.current.date(byAdding: .hour, value: 1, to: .now) ?? Date().addingTimeInterval(3600)
        // Главный источник — данные, которые приложение само положило в общее
        // хранилище (там есть и следующая тренировка, и калории).
        if let local = loadLocal() {
            completion(Timeline(entries: [WorkoutEntry(date: .now, payload: local)], policy: .after(nextUpdate)))
            return
        }
        // Запасной путь, если общее хранилище недоступно: копия на Worker'е.
        // Выдуманные цифры (samplePayload) на рабочем столе не показываем.
        fetchFromWorker { payload in
            if let payload = payload {
                cachePayload(payload)
            }
            let entry = WorkoutEntry(date: .now, payload: payload ?? loadFromCache())
            completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
        }
    }

    private func loadLocal() -> WidgetPayload? {
        guard let raw = SharedStore.defaults?.string(forKey: "widgetPayload"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WidgetPayload.self, from: data)
    }

    private func fetchFromWorker(completion: @escaping (WidgetPayload?) -> Void) {
        var request = URLRequest(url: URL(string: widgetEndpoint)!)
        request.timeoutInterval = 10 // у виджета мало времени на обновление
        request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { data, response, _ in
            guard let data = data, (response as? HTTPURLResponse)?.statusCode == 200 else {
                completion(nil)
                return
            }
            let payload = try? JSONDecoder().decode(WidgetPayload.self, from: data)
            completion(payload)
        }.resume()
    }

    private func loadFromCache() -> WidgetPayload? {
        guard let raw = SharedStore.defaults?.string(forKey: "widgetPayloadCache"),
              let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(WidgetPayload.self, from: data)
    }

    private var samplePayload: WidgetPayload {
        WidgetPayload(
            nextDate: Calendar.current.date(byAdding: .day, value: 1, to: .now)!.timeIntervalSince1970,
            title: "ПРОГРАММА ТРЕНИРОВКИ",
            durationMinutes: 50,
            workoutDays: [1, 3, 5],
            calorieTarget: 1700,
            todayKcal: 1240,
            calorieDays: [
                CalorieDay(date: "1", label: "Пн", kcal: 1640, actualKcal: 1640, complete: true),
                CalorieDay(date: "2", label: "Вт", kcal: 1820, actualKcal: 1820, complete: true),
                CalorieDay(date: "3", label: "Ср", kcal: 2000, actualKcal: 820, complete: false),
                CalorieDay(date: "4", label: "Чт", kcal: 1550, actualKcal: 1550, complete: true),
                CalorieDay(date: "5", label: "Пт", kcal: 1710, actualKcal: 1710, complete: true),
                CalorieDay(date: "6", label: "Сб", kcal: 1460, actualKcal: 1460, complete: true),
                CalorieDay(date: "7", label: "Вс", kcal: 1240, actualKcal: 1240, complete: true)
            ]
        )
    }
}

private func cachePayload(_ payload: WidgetPayload) {
    guard let data = try? JSONEncoder().encode(payload),
          let json = String(data: data, encoding: .utf8) else { return }
    SharedStore.defaults?.set(json, forKey: "widgetPayloadCache")
}

private struct WeekDay: Identifiable {
    let date: Date
    let jsWeekday: Int
    let label: String
    var id: Date { date }
}

private struct TrenerWidgetView: View {
    let entry: WorkoutEntry

    private let violet = Color(red: 0.94, green: 0.36, blue: 0.58) // rose accent, same as the other widgets
    private let muted = Color(red: 0.56, green: 0.56, blue: 0.60)

    private var payload: WidgetPayload? { entry.payload }
    private var nextDate: Date? { payload?.nextDate.map { Date(timeIntervalSince1970: $0) } }

    private var week: [WeekDay] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: entry.date)
        let weekday = cal.component(.weekday, from: today)
        let mondayOffset = (weekday + 5) % 7
        let monday = cal.date(byAdding: .day, value: -mondayOffset, to: today)!
        let labels = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
        return (0..<7).map { offset in
            let date = cal.date(byAdding: .day, value: offset, to: monday)!
            return WeekDay(date: date, jsWeekday: (offset + 1) % 7, label: labels[offset])
        }
    }

    var body: some View {
        content
            .widgetURL(URL(string: "treneraliny://open?tab=workout"))
            .containerBackground(for: .widget) { widgetBackground }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "figure.strengthtraining.traditional")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(violet)
                Text("ТРЕНЕР АЛИНЫ")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(muted)
                Spacer()
            }

            if let payload, let nextDate {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Следующая тренировка")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(muted)
                        Text(nextDate.formatted(.dateTime.weekday(.wide).day()))
                            .font(.system(size: 20, weight: .heavy, design: .rounded))
                            .textCase(.uppercase)
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text((payload.title ?? "ТРЕНИРОВКА").uppercased())
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                        Text("≈ \(payload.durationMinutes ?? 0) мин")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(violet)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Следующая тренировка")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(muted)
                        Text("—")
                            .font(.system(size: 20, weight: .heavy, design: .rounded))
                            .foregroundStyle(muted)
                    }
                    Spacer()
                }
            }

            HStack(spacing: 0) {
                ForEach(week) { day in
                    let isNext = nextDate.map { Calendar.current.isDate(day.date, inSameDayAs: $0) } ?? false
                    let hasWorkout = payload?.workoutDays?.contains(day.jsWeekday) ?? false
                    VStack(spacing: 3) {
                        Text(day.label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(muted)
                        Text("\(Calendar.current.component(.day, from: day.date))")
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .frame(width: 25, height: 25)
                            .foregroundStyle(isNext ? Color.white : Color(red: 0.11, green: 0.11, blue: 0.13))
                            .background(isNext ? violet : Color.clear, in: Circle())
                        Image(systemName: "dumbbell.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(violet)
                            .opacity(hasWorkout ? 1 : 0.2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.13))
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    private var widgetBackground: some View {
        ZStack {
            Color.white
            RadialGradient(
                colors: [violet.opacity(0.10), .clear],
                center: .topTrailing,
                startRadius: 0,
                endRadius: 190
            )
        }
    }
}

struct TrenerAlinyWidget: Widget {
    let kind = "TrenerAlinyWorkoutWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WorkoutProvider()) { entry in
            TrenerWidgetView(entry: entry)
        }
        .configurationDisplayName("Следующая тренировка")
        .description("Показывает ближайшую тренировку и расписание недели.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

private struct CalorieWidgetView: View {
    let entry: WorkoutEntry

    private let violet = Color(red: 0.94, green: 0.36, blue: 0.58) // rose accent, same as the other widgets
    private let muted = Color(red: 0.56, green: 0.56, blue: 0.60)
    private let danger = Color(red: 0.90, green: 0.28, blue: 0.30)
    private let incomplete = Color(red: 0.89, green: 0.60, blue: 0.18)

    private var target: Int { max(entry.payload?.calorieTarget ?? 1700, 1) }
    private var today: Int { max(entry.payload?.todayKcal ?? 0, 0) }
    private var days: [CalorieDay] { entry.payload?.calorieDays ?? [] }
    private var isOver: Bool { today > target }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: "fork.knife")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(violet)
                Text("КАЛОРИИ")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .tracking(1.2)
                    .foregroundStyle(muted)
                Spacer()
                Text("цель \(target)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(muted)
            }

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("\(today)")
                    .font(.system(size: 28, weight: .heavy, design: .rounded))
                    .foregroundStyle(isOver ? danger : Color(red: 0.11, green: 0.11, blue: 0.13))
                Text("ккал сегодня")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(muted)
                Spacer()
                Text(isOver ? "перебор \(today - target)" : "осталось \(target - today)")
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(isOver ? danger : violet)
            }

            GeometryReader { geometry in
                let maximum = max(max(Double(target) * 1.22, Double(days.map(\.kcal).max() ?? target)), 1)
                let chartHeight = max(geometry.size.height - 16, 1)
                ZStack(alignment: .bottomLeading) {
                    Rectangle()
                        .fill(Color.green.opacity(0.75))
                        .frame(height: 1)
                        .offset(y: -chartHeight * CGFloat(Double(target) / maximum))

                    HStack(alignment: .bottom, spacing: 7) {
                        ForEach(days) { day in
                            VStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(barColor(day))
                                    .frame(height: max(4, chartHeight * CGFloat(Double(day.kcal) / maximum)))
                                Text(day.label)
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .foregroundStyle(muted)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
            .frame(height: 60)

            HStack(spacing: 10) {
                legend(color: violet, text: "норма")
                legend(color: danger, text: "перебор")
                legend(color: incomplete, text: "неполный ≈2000")
            }
        }
        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.13))
        .padding(.horizontal, 15)
        .padding(.vertical, 11)
        .widgetURL(URL(string: "treneraliny://open?tab=today"))
        .containerBackground(for: .widget) { widgetBackground }
    }

    private func barColor(_ day: CalorieDay) -> Color {
        if !day.complete { return incomplete }
        return day.kcal > target ? danger : violet
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
            Text(text).font(.system(size: 8, weight: .semibold)).foregroundStyle(muted)
        }
    }

    private var widgetBackground: some View {
        ZStack {
            Color.white
            RadialGradient(
                colors: [violet.opacity(0.10), .clear],
                center: .topTrailing,
                startRadius: 0,
                endRadius: 190
            )
        }
    }
}

struct TrenerAlinyCaloriesWidget: Widget {
    let kind = "TrenerAlinyCaloriesWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WorkoutProvider()) { entry in
            CalorieWidgetView(entry: entry)
        }
        .configurationDisplayName("Калории за неделю")
        .description("Показывает калории за день, норму и перебор за неделю.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}


// iOS 17+ interactive widget action: toggles without launching the host app.
struct ToggleRoutineHabitIntent: AppIntent {
    static var title: LocalizedStringResource = "Отметить привычку"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Привычка") var habitId: String
    @Parameter(title: "Дата") var dateKey: String

    init() {}
    init(habitId: String, dateKey: String) {
        self.habitId = habitId
        self.dateKey = dateKey
    }

    func perform() async throws -> some IntentResult {
        let today = RoutineWeek.key(Date())
        guard dateKey >= "2026-11-09",
              dateKey <= "2026-11-30", dateKey == today, // finished days are frozen
              let defaults = SharedStore.defaults else { return .result() }

        var payload = defaults.string(forKey: "routineWidgetPayload")
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONDecoder().decode(RoutinePayload.self, from: $0) }
            ?? RoutinePayload(date: today, active: true, habits: [], done: 0, total: 0,
                              percent: 0, weekPercent: 0, weekDone: 0, weekTotal: 0, weekDays: nil)

        guard RoutineWeek.defs(payload).contains(where: { $0.id == habitId }) else { return .result() }
        var week = RoutineWeek.merged(payload, date: Date())
        let weekIndex = week.firstIndex(where: { $0.date == dateKey })
        guard let index = weekIndex,
              let habitIndex = week[index].habits.firstIndex(where: { $0.id == habitId }),
              week[index].habits[habitIndex].planned else { return .result() }

        let newValue = !week[index].habits[habitIndex].done
        week[index].habits[habitIndex].done = newValue
        payload.weekDays = week
        let weekHabits = week.flatMap { $0.habits }.filter { $0.planned }
        payload.weekTotal = weekHabits.count
        payload.weekDone = weekHabits.filter { $0.done }.count
        payload.weekPercent = payload.weekTotal > 0 ? Int((Double(payload.weekDone) * 100 / Double(payload.weekTotal)).rounded()) : 0

        if dateKey == today {
            payload.date = today
            payload.active = true
            let todayHabits = week[index].habits.filter { $0.planned }
            payload.total = todayHabits.count
            payload.done = todayHabits.filter { $0.done }.count
            payload.percent = payload.total > 0 ? Int((Double(payload.done) * 100 / Double(payload.total)).rounded()) : 0
            payload.habits = RoutineWeek.dailyIds(RoutineWeek.defs(payload)).map { id in
                RoutineHabit(id: id, done: week[index].habits.first(where: { $0.id == id })?.done ?? false)
            }
        }
        if let data = try? JSONEncoder().encode(payload),
           let json = String(data: data, encoding: .utf8) {
            defaults.set(json, forKey: "routineWidgetPayload")
        }
        var pending: [String: [String: Bool]] = [:]
        if let stored = defaults.data(forKey: "routinePendingWeekChecks"),
           let parsed = try? JSONDecoder().decode([String: [String: Bool]].self, from: stored) {
            pending = parsed
        }
        pending[dateKey, default: [:]][habitId] = newValue
        defaults.set(try? JSONEncoder().encode(pending), forKey: "routinePendingWeekChecks")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyRoutineWidget")
        return .result()
    }
}

private struct RoutineHabit: Codable {
    let id: String
    let done: Bool
}

private struct RoutinePayload: Codable {
    var date: String
    var active: Bool
    var habits: [RoutineHabit]
    var done: Int
    var total: Int
    var percent: Int
    var weekPercent: Int
    var weekDone: Int
    var weekTotal: Int
    var weekDays: [RoutineWeekDay]? = nil
    var fines: RoutineFines? = nil
    var habitDefs: [HabitDef]? = nil
}

// Fines as the tracker counts them: closed days only, plus what today still risks.
private struct RoutineFines: Codable {
    struct Missed: Codable { let date: String; let title: String; let amount: Int }
    let total: Int
    let week: Int
    let risk: Int
    let missed: [Missed]
    var rates: [String: Int]? = nil
}

private struct RoutineWeekHabit: Codable {
    let id: String
    let planned: Bool
    var done: Bool
}
private struct RoutineWeekDay: Codable {
    let date: String
    var habits: [RoutineWeekHabit]
}


// A habit as edited in the app («✎ Привычки»). days use JS weekdays: 0 = Sunday … 6 = Saturday.
private struct HabitDef: Codable {
    let id: String
    let title: String
    let time: String
    let icon: String
    let days: [Int]
}

// Shared schedule: renders checkboxes even before the web tracker has ever synced.
private enum RoutineWeek {
    // Mirrors DEFAULT_HABITS in docs/routine.html.
    static let defaultDefs: [HabitDef] = [
        HabitDef(id: "wake", title: "Подъём", time: "06:00", icon: "🌅", days: [1, 2, 3, 4, 5, 6]),
        HabitDef(id: "affirm", title: "Аффирмации", time: "06:10", icon: "🌷", days: [1, 2, 3, 4, 5, 6]),
        HabitDef(id: "gym", title: "Спортзал", time: "08:00", icon: "💪", days: [1, 3, 6]),
        HabitDef(id: "ai", title: "Обучение ИИ", time: "17:00", icon: "💻", days: [2, 4, 6]),
        HabitDef(id: "motivation", title: "Подкаст", time: "18:00", icon: "🎧", days: [1, 3, 5]),
        HabitDef(id: "money", title: "Шаг к доходу", time: "", icon: "💰", days: [2, 4, 6]),
        HabitDef(id: "read", title: "Книга 20 стр", time: "20:00", icon: "📖", days: [1, 2, 3, 4, 5, 6]),
        HabitDef(id: "food", title: "Питание", time: "21:00", icon: "📝", days: [1, 2, 3, 4, 5, 6])
    ]

    static func defs(_ payload: RoutinePayload?) -> [HabitDef] {
        let list = payload?.habitDefs ?? []
        return list.isEmpty ? defaultDefs : list
    }

    // Habits done every working day — shown in the medium and small widgets.
    static func dailyIds(_ defs: [HabitDef]) -> [String] {
        let daily = defs.filter { $0.days.count >= 6 }.map { $0.id }
        return Array((daily.isEmpty ? defs.map { $0.id } : daily).prefix(4))
    }

    static func key(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    static func days(around date: Date, defs: [HabitDef]) -> [RoutineWeekDay] {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: date)
        let monday = cal.startOfDay(for: cal.date(byAdding: .day, value: -((weekday + 5) % 7), to: date) ?? date)
        return (0..<7).map { offset in
            let day = cal.date(byAdding: .day, value: offset, to: monday) ?? monday
            let key = self.key(day)
            let jsDay = cal.component(.weekday, from: day) - 1
            let active = key >= "2026-11-09" && key <= "2026-11-30" && jsDay != 0
            return RoutineWeekDay(date: key, habits: defs.map { def in
                RoutineWeekHabit(id: def.id, planned: active && def.days.contains(jsDay), done: false)
            })
        }
    }

    // The app's own week (with pauses) wins; the schedule fills days it has not sent.
    static func merged(_ payload: RoutinePayload?, date: Date) -> [RoutineWeekDay] {
        var base = days(around: date, defs: defs(payload))
        let old = payload?.weekDays ?? []
        for index in base.indices {
            if let source = old.first(where: { $0.date == base[index].date }) {
                for j in base[index].habits.indices {
                    if let habit = source.habits.first(where: { $0.id == base[index].habits[j].id }) {
                        base[index].habits[j] = RoutineWeekHabit(id: habit.id, planned: habit.planned, done: habit.done)
                    }
                }
            } else if base[index].date == payload?.date {
                for j in base[index].habits.indices {
                    if let habit = payload?.habits.first(where: { $0.id == base[index].habits[j].id }) {
                        base[index].habits[j].done = habit.done
                    }
                }
            }
        }
        return base
    }
}

private struct RoutineEntry: TimelineEntry {
    let date: Date
    let payload: RoutinePayload?
}

private struct RoutineProvider: TimelineProvider {
    func placeholder(in context: Context) -> RoutineEntry {
        RoutineEntry(date: .now, payload: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (RoutineEntry) -> Void) {
        completion(RoutineEntry(date: .now, payload: load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<RoutineEntry>) -> Void) {
        // A fresh entry exactly at midnight, so yesterday freezes on time.
        let now = Date()
        let payload = load()
        let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(86400))
        let next = min(Calendar.current.date(byAdding: .minute, value: 20, to: now) ?? now.addingTimeInterval(1200), midnight)
        var entries = [RoutineEntry(date: now, payload: payload)]
        if next >= midnight { entries.append(RoutineEntry(date: midnight, payload: payload)) }
        completion(Timeline(entries: entries, policy: .after(next)))
    }

    private func load() -> RoutinePayload? {
        guard let json = SharedStore.defaults?
            .string(forKey: "routineWidgetPayload"),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(RoutinePayload.self, from: data)
    }
}

private struct RoutineWidgetView: View {
    let entry: RoutineEntry
    @Environment(\.widgetFamily) private var family
    // Planwoo-style palette: white card, soft grey dots, rose accent.
    private let rose = Color(red: 0.94, green: 0.36, blue: 0.58)
    private let ink = Color(red: 0.11, green: 0.11, blue: 0.13)
    private let faded = Color(red: 0.60, green: 0.60, blue: 0.64)
    private let dot = Color(red: 0.93, green: 0.93, blue: 0.94)
    // Same list, order, times and icons as the tracker in docs/routine.html.
    private var defs: [HabitDef] { RoutineWeek.defs(entry.payload) }
    private var allRows: [(id: String, time: String, icon: String, title: String)] {
        defs.map { (id: $0.id, time: $0.time, icon: $0.icon, title: $0.title) }
    }
    private var dailyIds: [String] { RoutineWeek.dailyIds(defs) }
    private var labels: [(id: String, time: String, icon: String, title: String)] {
        isLarge ? Array(allRows.prefix(10)) : allRows.filter { dailyIds.contains($0.id) }
    }
    private let days = ["п","в","с","ч","п","с","в"]

    private var today: String { RoutineWeek.key(entry.date) }
    private var week: [RoutineWeekDay] { RoutineWeek.merged(entry.payload, date: entry.date) }

    private var weekPlanned: [RoutineWeekHabit] { week.flatMap { $0.habits }.filter { $0.planned } }
    private var pct: Int {
        let total = weekPlanned.count
        return total == 0 ? 0 : Int((Double(weekPlanned.filter { $0.done }.count) * 100 / Double(total)).rounded())
    }

    private var isLarge: Bool { family == .systemLarge }
    private var rows: Int { labels.count }
    private var dotSize: CGFloat { isLarge ? 16 : 14 }
    private var colWidth: CGFloat { isLarge ? 19 : 18 }
    // Large widget: rows shrink so up to ten habits still fit.
    private var rowHeight: CGFloat { isLarge ? min(37, (hasFooter ? 256 : 290) / CGFloat(max(rows, 1))) : 24 }
    private var labelSize: CGFloat { isLarge ? 13 : 12 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if family == .systemSmall {
                todayList
            } else {
                weekTable
            }
            if isLarge { finesFooter }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, isLarge ? 18 : 16)
        .padding(.top, isLarge ? 18 : 14)
        .padding(.bottom, 12)
        .containerBackground(for: .widget) { Color.white }
        .widgetURL(URL(string: "treneraliny://open?tab=routine"))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.counterclockwise.circle.fill")
                .font(.system(size: isLarge ? 21 : 18, weight: .semibold))
                .foregroundStyle(rose)
            Text("Моя неделя")
                .font(.system(size: isLarge ? 16 : 14, weight: .medium))
                .foregroundStyle(ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let fines = entry.payload?.fines, fines.week > 0 {
                Text("−\(rubles(fines.week))")
                    .font(.system(size: isLarge ? 13 : 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(alarm))
            }
            Text("\(pct)%")
                .font(.system(size: isLarge ? 15 : 13, weight: .medium))
                .foregroundStyle(rose)
        }
        .padding(.bottom, isLarge ? 12 : 5)
    }

    private let alarm = Color(red: 0.90, green: 0.28, blue: 0.30)

    private func rubles(_ n: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = "\u{00a0}"
        return (f.string(from: NSNumber(value: n)) ?? String(n)) + "\u{00a0}₽"
    }

    // Large widget footer: what was missed this week and what today still risks.
    @ViewBuilder
    private var finesFooter: some View {
        if let fines = entry.payload?.fines, fines.week > 0 || todayRisk > 0 {
            VStack(alignment: .leading, spacing: 2) {
                if !fines.missed.isEmpty {
                    Text("Пропущено: " + Array(Set(fines.missed.map { $0.title })).sorted().joined(separator: ", "))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(alarm)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                if todayRisk > 0 {
                    Text("Не отмечено сегодня: −\(rubles(todayRisk)) в полночь")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color(red: 0.76, green: 0.25, blue: 0.05))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .padding(.top, 6)
        }
    }

    // What today's still-open habits cost at midnight; follows widget ticks at once.
    private var todayRisk: Int {
        guard let fines = entry.payload?.fines, let rates = fines.rates else { return entry.payload?.fines?.risk ?? 0 }
        let day = week.first(where: { $0.date == today })?.habits ?? []
        return day.filter { $0.planned && !$0.done }.reduce(0) { $0 + (rates[$1.id] ?? 50) }
    }

    private var hasFooter: Bool {
        guard let fines = entry.payload?.fines else { return false }
        return fines.week > 0 || todayRisk > 0
    }

    private var weekTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ForEach(0..<7, id: \.self) { i in
                    let isToday = week[i].date == today
                    Text(days[i])
                        .font(.system(size: isLarge ? 11 : 9, weight: isToday ? .bold : .regular))
                        .foregroundStyle(isToday ? rose : faded)
                        .frame(width: colWidth)
                }
            }
            .padding(.bottom, isLarge ? 4 : 2)

            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 0) {
                    rowLabel(labels[row], size: labelSize)
                    ForEach(0..<7, id: \.self) { col in
                        let day = week[col]
                        let habit = day.habits.first(where: { $0.id == labels[row].id })
                        cell(id: labels[row].id, date: day.date,
                             planned: habit?.planned ?? false,
                             done: habit?.done ?? false)
                            .frame(width: colWidth, height: rowHeight)
                    }
                }
                .frame(height: rowHeight)
            }
        }
    }

    private var todayList: some View {
        VStack(spacing: 0) {
            ForEach(0..<labels.count, id: \.self) { idx in
                let id = labels[idx].id
                let habit = week.first(where: { $0.date == today })?.habits.first(where: { $0.id == id })
                HStack(spacing: 6) {
                    rowLabel(labels[idx], size: 12)
                    cell(id: id, date: today, planned: habit?.planned ?? false, done: habit?.done ?? false)
                        .frame(width: 24, height: 26)
                }
                .frame(height: 26)
            }
        }
        .padding(.top, 4)
    }

    private func rowLabel(_ row: (id: String, time: String, icon: String, title: String), size: CGFloat) -> some View {
        HStack(spacing: 5) {
            Text(row.time)
                .font(.system(size: size - 3, weight: .regular).monospacedDigit())
                .foregroundStyle(faded)
                .frame(width: size * 2.4, alignment: .leading)
            Text(row.icon)
                .font(.system(size: size - 1))
            Text(row.title)
                .font(.system(size: size))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Three looks: tappable = white ring, done = rose with check,
    // anything not actionable (future or not scheduled) = solid grey.
    private enum DotState { case tappable, done, future, off }

    private func dotView(_ state: DotState) -> some View {
        ZStack {
            switch state {
            case .done:
                Circle().fill(rose)
                Image(systemName: "checkmark")
                    .font(.system(size: dotSize * 0.5, weight: .bold))
                    .foregroundStyle(.white)
            case .tappable:
                Circle().fill(Color.white)
                Circle().strokeBorder(Color(red: 0.76, green: 0.76, blue: 0.80), lineWidth: 1.5)
            case .future:
                Circle().fill(dot)
            case .off:
                Circle().fill(dot.opacity(0.5))
            }
        }
        .frame(width: dotSize, height: dotSize)
    }

    @ViewBuilder
    private func cell(id: String, date: String, planned: Bool, done: Bool) -> some View {
        // Only today can be ticked; finished days are frozen as they ended.
        if planned && date == today {
            Button(intent: ToggleRoutineHabitIntent(habitId: id, dateKey: date)) {
                dotView(done ? .done : .tappable)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            dotView(planned ? (done ? .done : .future) : .off)
        }
    }
}

struct TrenerAlinyRoutineWidget: Widget {
    let kind = "TrenerAlinyRoutineWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: RoutineProvider()) { entry in
            RoutineWidgetView(entry: entry)
        }
        .configurationDisplayName("Мой режим")
        .description("Ежедневные привычки, галочки и прогресс за неделю.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}


private struct DailyTaskItem: Codable, Identifiable {
    let id: String
    let title: String
    var done: Bool
    var overdue: Bool?
    var time: String?
    var moved: Bool? = nil
    // From docs/planner-core.js: open | done | overdue | missed, plus the task's own day.
    var state: String? = nil
    var note: String? = nil
    var day: String? = nil
    var tappable: Bool? = nil
    var recurring: Bool? = nil
    var schedule: String? = nil
    var publicationCode: String? = nil
    var manualDone: Bool? = nil
}
private struct DailyTaskDay: Codable, Identifiable {
    let date: String
    let label: String
    var tasks: [DailyTaskItem]
    var id: String { date }
}
private struct PinnedPlannerNote: Codable {
    let title: String
    let body: String
}
private struct DailyTaskPayload: Codable {
    var days: [DailyTaskDay]
    var pinnedNote: PinnedPlannerNote?

    static func load() -> Self? {
        guard let json = SharedStore.defaults?.string(forKey: "dailyTasksWidgetPayload"),
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
private enum PlannerWidgetDate {
    static func key(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
}
private let plannerSelectedDayKey = "dailyTasksWidgetSelectedDay"
private let plannerTaskPageKey = "dailyTasksWidgetPage"

private struct DailyTasksEntry: TimelineEntry {
    let date: Date
    let payload: DailyTaskPayload?
    var selectedDay: String? = nil
    var taskPage: Int = 0
}
private struct DailyTasksProvider: TimelineProvider {
    private func entry(_ date: Date, payload: DailyTaskPayload?) -> DailyTasksEntry {
        let today = PlannerWidgetDate.key(date)
        let defaults = SharedStore.defaults
        let selectedDay = defaults?.dictionary(forKey: plannerSelectedDayKey)?[today] as? String
        let dateKey = selectedDay ?? today
        let page = defaults?.dictionary(forKey: plannerTaskPageKey)?[today + "|" + dateKey] as? Int ?? 0
        return DailyTasksEntry(date: date, payload: payload, selectedDay: selectedDay, taskPage: page)
    }

    func placeholder(in context: Context) -> DailyTasksEntry { DailyTasksEntry(date: .now, payload: nil) }
    func getSnapshot(in context: Context, completion: @escaping (DailyTasksEntry) -> Void) {
        completion(entry(.now, payload: DailyTaskPayload.load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DailyTasksEntry>) -> Void) {
        let now = Date()
        guard let token = SharedStore.defaults?.string(forKey: "calendarRead"), !token.isEmpty,
              let url = URL(string: "https://mamaboss-smm.ru/publication-check.php") else {
            finish(now, nil, completion)
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.httpBody = Data(token.utf8)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            let report = (response as? HTTPURLResponse)?.statusCode == 200 &&
                SharedStore.defaults?.string(forKey: "calendarRead") == token
                ? data.flatMap { try? JSONDecoder().decode(Report.self, from: $0) } : nil
            self.finish(Date(), report, completion)
        }.resume()
    }
    private struct Row: Decodable { let ok, total: Int; let time: String; let failed: Bool }
    private struct Report: Decodable { let days: [String: [String: Row]]; let now: String }
    private func finish(_ now: Date, _ report: Report?, _ completion: @escaping (Timeline<DailyTasksEntry>) -> Void) {
        var payload = DailyTaskPayload.load()
        if let report = report, var latest = payload {
            let today = PlannerWidgetDate.key(now)
            let names = ["albina":"Альбина · Публикации", "dashu":"DASHU · Публикации",
                         "reel":"Q клиника · Рилс", "story":"Q клиника · Сторис",
                         "slots":"Q клиника · Окошки", "slotsAM":"Q клиника · Окошки утром"]
            for date in report.days.keys.sorted() where date >= today && !latest.days.contains(where: { $0.date == date }) {
                latest.days.append(DailyTaskDay(date: date, label: "", tasks: []))
            }
            for i in latest.days.indices {
                let date = latest.days[i].date
                let rows = report.days[date] ?? [:]
                var tasks = latest.days[i].tasks
                var positions: [String: Int] = [:]
                var unique: [DailyTaskItem] = []
                // Prefer the calendar record over a legacy reminder regardless of time order.
                let ordered = tasks.filter { $0.id == "repeat:publish-albina" } + tasks.filter { $0.id != "repeat:publish-albina" }
                for var task in ordered {
                    let prefix = "repeat:publish-"
                    let imported = task.id.hasPrefix(prefix)
                    let legacy = (task.day ?? date) == date && task.title.range(
                        of: #"(?i)^\s*альбин[ае]\s*[·:]?\s*(?:публикаци[ия]|(?:1\s*)?рилс\s*/\s*карусель)\s*$"#,
                        options: .regularExpression) != nil
                    if legacy && !imported && task.publicationCode == nil && rows["albina"] == nil {
                        if task.recurring == true && date >= today && task.title.lowercased().contains("карусель") { continue }
                        unique.append(task)
                        continue
                    }
                    if legacy && !imported && task.publicationCode == nil && task.done { task.manualDone = true }
                    let inferred = imported ? String(task.id.dropFirst(prefix.count)) : (legacy ? "albina" : nil)
                    guard let code = task.publicationCode ?? inferred, names[code] != nil else {
                        unique.append(task)
                        continue
                    }
                    guard rows[code] != nil else {
                        if !imported && task.recurring != true {
                            task.publicationCode = nil
                            unique.append(task)
                        }
                        continue
                    }
                    if let index = positions[code] {
                        if task.manualDone == true { unique[index].manualDone = true }
                        continue
                    }
                    task.publicationCode = code
                    positions[code] = unique.count
                    unique.append(task)
                }
                tasks = unique
                for code in rows.keys.sorted() {
                    let id = "repeat:publish-" + code
                    guard let title = names[code], !tasks.contains(where: { $0.publicationCode == code || $0.id == id }) else { continue }
                    let task = DailyTaskItem(id: id, title: title, done: false, overdue: false,
                        time: rows[code]?.time, day: date,
                        tappable: true, recurring: true, publicationCode: code)
                    tasks.append(task)
                }
                for j in tasks.indices {
                    guard let code = tasks[j].publicationCode, let row = rows[code] else { continue }
                    let verified = row.total > 0 && row.ok == row.total
                    let done = verified || tasks[j].manualDone == true
                    let late = row.failed || (!row.time.isEmpty && date + " " + row.time < report.now)
                    tasks[j].done = done
                    tasks[j].state = done ? "done" : (late ? "overdue" : "open")
                    tasks[j].overdue = !done && late
                    tasks[j].tappable = !verified
                    tasks[j].note = verified ? "Подтверждено" : (done ? "Вручную" : (late ? "Нет подтверждения" : "По плану"))
                    if done { tasks[j].time = nil }
                    else { tasks[j].time = row.time.isEmpty ? nil : row.time }
                }
                latest.days[i].tasks = tasks.filter { $0.publicationCode != nil } + tasks.filter { $0.publicationCode == nil }
            }
            payload = latest
            if let data = try? JSONEncoder().encode(latest), let json = String(data: data, encoding: .utf8) {
                SharedStore.defaults?.set(json, forKey: "dailyTasksWidgetPayload")
            }
        }
        let calendar = Calendar.current
        let midnight = calendar.dateInterval(of: .day, for: now)?.end ?? now.addingTimeInterval(86400)
        let next = min(now.addingTimeInterval(report == nil ? 900 : 1200), midnight)
        var entries = [entry(now, payload: payload)]
        if next >= midnight { entries.append(entry(midnight, payload: payload)) }
        completion(Timeline(entries: entries, policy: .after(next)))
    }
}

struct SelectPlannerDayIntent: AppIntent {
    static var title: LocalizedStringResource = "Показать дела на день"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Дата") var dateKey: String

    init() {}
    init(dateKey: String) { self.dateKey = dateKey }

    func perform() async throws -> some IntentResult {
        let defaults = SharedStore.defaults
        defaults?.set([PlannerWidgetDate.key(.now): dateKey], forKey: plannerSelectedDayKey)
        defaults?.removeObject(forKey: plannerTaskPageKey)
        return .result()
    }
}

struct SelectPlannerTaskPageIntent: AppIntent {
    static var title: LocalizedStringResource = "Листать список дел"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Дата") var dateKey: String
    @Parameter(title: "Страница") var page: Int

    init() {}
    init(dateKey: String, page: Int) {
        self.dateKey = dateKey
        self.page = page
    }

    func perform() async throws -> some IntentResult {
        let today = PlannerWidgetDate.key(.now)
        SharedStore.defaults?.set([today + "|" + dateKey: max(0, page)], forKey: plannerTaskPageKey)
        return .result()
    }
}

// Ticks a planner task right on the widget; the app applies it to its own storage on next open.
struct ToggleDailyTaskIntent: AppIntent {
    static var title: LocalizedStringResource = "Отметить дело"
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Дело") var taskId: String
    @Parameter(title: "Дата") var dateKey: String

    init() {}
    init(taskId: String, dateKey: String) {
        self.taskId = taskId
        self.dateKey = dateKey
    }

    func perform() async throws -> some IntentResult {
        guard let defaults = SharedStore.defaults,
              let json = defaults.string(forKey: "dailyTasksWidgetPayload"),
              let data = json.data(using: .utf8),
              var payload = try? JSONDecoder().decode(DailyTaskPayload.self, from: data) else { return .result() }

        // The same task can sit in two tiles (its own day as missed, today as overdue);
        // flip every live entry of it, never the frozen «missed» one.
        let today = PlannerWidgetDate.key(.now)
        func matches(_ t: DailyTaskItem, tile: String) -> Bool {
            t.id == taskId && (t.day ?? tile) == dateKey && t.state != "missed" && t.tappable != false
                && (t.recurring != true || dateKey >= today)
        }
        guard let current = payload.days.lazy.compactMap({ d in d.tasks.first(where: { matches($0, tile: d.date) }) }).first,
              current.tappable != false else { return .result() }
        let newValue = !current.done
        for i in payload.days.indices {
            for j in payload.days[i].tasks.indices where matches(payload.days[i].tasks[j], tile: payload.days[i].date) {
                payload.days[i].tasks[j].done = newValue
                payload.days[i].tasks[j].manualDone = newValue
                let fromPast = (payload.days[i].tasks[j].day ?? payload.days[i].date) < payload.days[i].date
                payload.days[i].tasks[j].state = newValue ? "done" : (fromPast ? "overdue" : "open")
                payload.days[i].tasks[j].overdue = !newValue && fromPast
            }
        }
        if let encoded = try? JSONEncoder().encode(payload),
           let string = String(data: encoded, encoding: .utf8) {
            defaults.set(string, forKey: "dailyTasksWidgetPayload")
        }
        var pending: [String: [String: Bool]] = [:]
        if let stored = defaults.data(forKey: "tasksPendingToggles"),
           let parsed = try? JSONDecoder().decode([String: [String: Bool]].self, from: stored) {
            pending = parsed
        }
        pending[dateKey, default: [:]][taskId] = newValue
        defaults.set(try? JSONEncoder().encode(pending), forKey: "tasksPendingToggles")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyDailyTasksWidget")
        return .result()
    }
}

private struct DailyTasksWidgetView: View {
    let entry: DailyTasksEntry
    @Environment(\.widgetFamily) private var family
    // Same palette as the planner tab in the app.
    private let rose = Color(red: 0.94, green: 0.36, blue: 0.58)
    private let ink = Color(red: 0.11, green: 0.11, blue: 0.13)
    private let faded = Color(red: 0.46, green: 0.42, blue: 0.46)
    private let ring = Color(red: 0.78, green: 0.78, blue: 0.82)
    private let late = Color(red: 0.90, green: 0.28, blue: 0.30)
    private let tile = Color(red: 0.995, green: 0.955, blue: 0.968)
    private let pastTile = Color(red: 0.98, green: 0.97, blue: 0.975)
    private let tileLine = Color(red: 0.96, green: 0.87, blue: 0.91)
    private let names = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    private var isLarge: Bool { family == .systemLarge }

    private var todayKey: String { PlannerWidgetDate.key(entry.date) }
    private var todayTitle: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "EEEE, d MMMM"
        let s = f.string(from: entry.date)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    private var monday: Date {
        let cal = Calendar.current
        let weekday = cal.component(.weekday, from: entry.date)
        let start = cal.startOfDay(for: entry.date)
        return cal.date(byAdding: .day, value: -((weekday + 5) % 7), to: start) ?? start
    }

    private var days: [DailyTaskDay] {
        let cal = Calendar.current
        let start = monday
        return (0..<7).map { i in
            let date = cal.date(byAdding: .day, value: i, to: start) ?? start
            let key = PlannerWidgetDate.key(date)
            var day = entry.payload?.days.first(where: { $0.date == key })
                ?? DailyTaskDay(date: key, label: names[i], tasks: [])
            if key < todayKey {
                for index in day.tasks.indices where day.tasks[index].recurring == true {
                    day.tasks[index].tappable = false
                    if !day.tasks[index].done { day.tasks[index].state = "missed" }
                }
            }
            return day
        }
    }

    // The medium widget keeps its three day tiles.
    private var shown: [DailyTaskDay] {
        let found = days.firstIndex(where: { $0.date >= todayKey }) ?? 0
        let start = min(found, days.count - 3)
        return Array(days[start...].prefix(3))
    }

    private func state(_ t: DailyTaskItem) -> String {
        if let s = t.state { return s }
        return t.done ? "done" : (t.overdue == true ? "overdue" : "open")
    }

    private var progress: (done: Int, total: Int) {
        let tasks = days.first(where: { $0.date == todayKey })?.tasks ?? []
        let active = tasks.filter { state($0) != "missed" }
        return (active.filter { state($0) == "done" }.count, active.count)
    }

    private var progressBar: some View {
        ProgressView(value: Double(progress.done), total: Double(max(1, progress.total)))
            .tint(rose)
            .accessibilityLabel("Выполнено \(progress.done) из \(progress.total)")
    }

    private let limit = 3
    private let tileHeight: CGFloat = 86

    private func addURL(_ date: String?) -> URL {
        URL(string: date.map { "treneraliny://open?tab=tasks&day=\($0)" } ?? "treneraliny://open?tab=tasks")!
    }

    // Widgets can't record sound: the mic opens the app on that day with dictation already on.
    private func voiceURL(_ date: String) -> URL {
        URL(string: "treneraliny://open?tab=tasks&day=\(date)&voice=1")!
    }

    private func micLink(_ date: String, size: CGFloat) -> some View {
        Link(destination: voiceURL(date)) {
            Image(systemName: "mic.fill")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(rose)
                .frame(width: size + 14, height: size + 10)
                .background(Circle().fill(rose.opacity(0.12)))
        }
    }

    var body: some View {
        if isLarge {
            GeometryReader { geometry in
                weekList(height: geometry.size.height)
            }
            .widgetURL(addURL(nil))
            .containerBackground(for: .widget) {
                LinearGradient(colors: [.white, plannerTint], startPoint: .top, endPoint: .bottom)
            }
        } else {
            mediumBody
        }
    }

    private var mediumBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "checklist")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(rose)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Планировщик")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ink)
                    Text(todayTitle)
                        .font(.system(size: 11))
                        .foregroundStyle(faded)
                }
                Spacer(minLength: 4)
                Text("\(progress.done)/\(progress.total)")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(faded)
                Link(destination: addURL(todayKey)) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(rose))
                }
            }
            progressBar.padding(.vertical, 6)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(shown) { day in dayTile(day) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 8)
        .widgetURL(addURL(nil))
        .containerBackground(for: .widget) {
            LinearGradient(colors: [.white, Color(red: 1.0, green: 0.968, blue: 0.98)], startPoint: .top, endPoint: .bottom)
        }
    }

    private var weekRange: String {
        let cal = Calendar.current
        let from = monday
        let to = cal.date(byAdding: .day, value: 6, to: from) ?? from
        let format = DateFormatter()
        format.locale = Locale(identifier: "ru_RU")
        // Same wording as the app: «9 нояб – 15 нояб».
        format.dateFormat = "d MMM"
        let short = { (d: Date) in format.string(from: d).replacingOccurrences(of: ".", with: "") }
        return short(from) + " – " + short(to)
    }

    private let plannerPink = Color(red: 0.94, green: 0.36, blue: 0.58)
    private let plannerBorder = Color(red: 0.93, green: 0.87, blue: 0.90)
    private let plannerTint = Color(red: 0.99, green: 0.94, blue: 0.96)

    private func weekList(height: CGFloat) -> some View {
        let week = days
        let day = week.first(where: { $0.date == entry.selectedDay }) ?? week.first(where: { $0.date == todayKey })
        let date = day?.date ?? todayKey
        // The app includes carried one-off tasks in today's list. Future tasks stay on their date.
        let tasks = day?.tasks ?? []
        let done = tasks.filter(\.done).count
        // No pages: every task of the day is on screen, rows get shorter when the day is busy.
        let pending = tasks.filter { !$0.done }
        let fit = fitTasks(pending, height: height)
        let rowHeight = fit.rowHeight
        let visibleTasks = fit.tasks
        let hidden = pending.count - visibleTasks.count

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "checklist").font(.system(size: 17, weight: .semibold)).foregroundStyle(plannerPink)
                Text("Планировщик").font(.system(size: 19, weight: .semibold)).foregroundStyle(ink)
                    .lineLimit(1).minimumScaleFactor(0.82)
                Text(weekRange).font(.system(size: 11, weight: .medium)).foregroundStyle(faded)
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 3)
                Link(destination: voiceURL(date)) {
                    Image(systemName: "mic.fill").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(plannerPink).frame(width: 26, height: 26)
                        .background(Circle().fill(plannerTint))
                }
                .accessibilityLabel("Надиктовать дело на выбранный день")
                Link(destination: addURL(date)) {
                    Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white).frame(width: 26, height: 26)
                        .background(Circle().fill(plannerPink))
                }
                .accessibilityLabel("Добавить дело")
            }
            HStack(spacing: 4) {
                ForEach(week) { day in weekDate(day, selected: day.date == date) }
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(date == todayKey ? "Сегодня" : (day?.label ?? "")).font(.system(size: 17, weight: .bold)).foregroundStyle(ink)
                    Text(dayMonth(date)).font(.system(size: 12, weight: .medium)).foregroundStyle(faded)
                    Spacer(minLength: 2)
                    Text("\(done) из \(tasks.count)").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(red: 0.58, green: 0.24, blue: 0.40)).lineLimit(1)
                }
                .frame(height: 21)
                GeometryReader { geometry in
                    Capsule().fill(plannerBorder)
                        .overlay(alignment: .leading) {
                            Capsule().fill(plannerPink)
                                .frame(width: geometry.size.width * CGFloat(done) / CGFloat(max(1, tasks.count)))
                        }
                }
                .frame(height: 5)
                .accessibilityLabel("Выполнено \(done) из \(tasks.count)")

                if visibleTasks.isEmpty {
                    Text(tasks.isEmpty ? "На этот день дел нет" : "Все дела выполнены").font(.system(size: 13)).foregroundStyle(faded)
                        .padding(.vertical, 8)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        if visibleTasks.contains(where: { $0.recurring == true }) {
                            plannerSection("По расписанию", tasks: visibleTasks.filter { $0.recurring == true }, date: date, rowHeight: rowHeight)
                        }
                        if visibleTasks.contains(where: { $0.recurring != true }) {
                            plannerSection("Отдельные задачи", tasks: visibleTasks.filter { $0.recurring != true }, date: date, rowHeight: rowHeight)
                        }
                    }
                }
                if hidden > 0 {
                    Text("ещё \(hidden) — открыть в приложении").font(.system(size: 11, weight: .medium))
                        .foregroundStyle(plannerPink).frame(maxWidth: .infinity).frame(height: 16)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(RoundedRectangle(cornerRadius: 17).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(plannerBorder))
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
    }

    private var dashedPlannerBorder: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(plannerPink.opacity(0.45), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    // Widgets can't scroll, so the whole day has to fit: rows shrink from 40 down to 24 pt.
    private func fitTasks(_ tasks: [DailyTaskItem], height: CGFloat) -> (tasks: [DailyTaskItem], rowHeight: CGFloat) {
        let ordered = tasks.filter { $0.recurring == true } + tasks.filter { $0.recurring != true }
        let sections = (ordered.contains { $0.recurring == true } ? 1 : 0) + (ordered.contains { $0.recurring != true } ? 1 : 0)
        // Header, small calendar, day line, progress bar and paddings.
        let available = height - 140 - CGFloat(sections) * 22
        guard !ordered.isEmpty else { return ([], 40) }
        let row = min(40, available / CGFloat(ordered.count) - 4)
        if row >= 24 { return (ordered, row) }
        let fits = max(1, Int((available - 16) / 28))
        return (Array(ordered.prefix(fits)), 24)
    }

    private func plannerSection(_ title: String, tasks: [DailyTaskItem], date: String, rowHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 15, weight: .bold)).foregroundStyle(ink).frame(height: 18)
            ForEach(tasks) { task in
                if date < todayKey || task.tappable == false {
                    weekTask(task, height: rowHeight)
                } else {
                    Button(intent: ToggleDailyTaskIntent(taskId: task.id, dateKey: task.day ?? date)) {
                        weekTask(task, height: rowHeight).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func dayMonth(_ key: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: key) else { return "" }
        formatter.dateFormat = "d MMMM"
        return formatter.string(from: date)
    }

    private func weekDate(_ day: DailyTaskDay, selected: Bool) -> some View {
        let done = day.tasks.filter(\.done).count
        let count = day.tasks.count
        let empty = count == 0
        return Button(intent: SelectPlannerDayIntent(dateKey: day.date)) {
            VStack(spacing: 0) {
                Text(day.label).font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(selected ? .white : empty ? faded : ink)
                Text(String(Int(day.date.suffix(2)) ?? 0)).font(.system(size: 12, weight: .bold))
                    .foregroundStyle(selected ? .white : empty ? faded : plannerPink)
            }
            .frame(maxWidth: .infinity, minHeight: 27, maxHeight: 27)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? plannerPink : empty ? Color(white: 0.96) : plannerTint))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.clear : plannerBorder))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel("\(day.label), \(Int(day.date.suffix(2)) ?? 0), выполнено \(done) из \(count)")
    }

    private func weekTask(_ task: DailyTaskItem, height: CGFloat) -> some View {
        let status = state(task)
        let inactive = task.done || status == "missed"
        let compact = height < 34
        return HStack(spacing: 9) {
            mark(status, size: compact ? 16 : 20, accent: plannerPink)
            VStack(alignment: .leading, spacing: 0) {
                if let time = task.time, !time.isEmpty, !compact {
                    Text(time).font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(inactive ? faded : plannerPink).lineLimit(1)
                }
                Text((compact ? task.time.map { $0.isEmpty ? "" : $0 + "  " } ?? "" : "") + task.title)
                    .font(.system(size: compact ? 12.5 : 14))
                    .foregroundStyle(inactive ? faded : status == "overdue" ? late : ink)
                    .lineLimit(compact ? 1 : 2).minimumScaleFactor(0.87)
            }
            .strikethrough(task.done)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 11).fill(.white))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(plannerBorder))
    }

    private func dayTile(_ day: DailyTaskDay) -> some View {
        let pending = day.tasks.filter { !$0.done }
        let isToday = day.date == todayKey
        let isPast = day.date < todayKey
        let number = String(Int(day.date.suffix(2)) ?? 0)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                HStack(spacing: 3) {
                    Text(day.label).font(.system(size: 12, weight: .semibold))
                    Text(number).font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(isToday ? Color.white : (isPast ? faded : ink))
                .padding(.horizontal, isToday ? 6 : 0)
                .padding(.vertical, isToday ? 2 : 0)
                .background(Capsule().fill(isToday ? rose : Color.clear))
                Spacer(minLength: 0)
                if !isPast {
                    micLink(day.date, size: 8)
                }
            }
            .padding(.bottom, 4)
            if pending.isEmpty {
                Spacer(minLength: 0)
                Text(isPast ? "—" : "пусто")
                    .font(.system(size: 10.5))
                    .foregroundStyle(faded.opacity(0.7))
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                ForEach(Array(pending.prefix(limit))) { task in
                    if task.tappable == false {
                        row(task)
                    } else {
                        Button(intent: ToggleDailyTaskIntent(taskId: task.id, dateKey: task.day ?? day.date)) {
                            row(task).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if pending.count > limit {
                    Text("ещё \(pending.count - limit)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(faded)
                        .padding(.leading, 17)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, minHeight: tileHeight, maxHeight: tileHeight, alignment: .topLeading)
        .background(isToday ? Color.white : (isPast ? pastTile : tile))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isToday ? rose.opacity(0.7) : tileLine, lineWidth: isToday ? 1.3 : 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func row(_ task: DailyTaskItem) -> some View {
        let st = state(task)
        let titleColor: Color = st == "overdue" ? late : (st == "done" || st == "missed" ? faded : ink)
        return HStack(alignment: .top, spacing: 4) {
            mark(st).padding(.top, 1)
            if task.recurring == true {
                Image(systemName: "repeat").font(.system(size: 8, weight: .semibold)).foregroundStyle(rose)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let time = task.time, !time.isEmpty {
                    Text(time)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(st == "open" ? rose : faded)
                }
                Text(task.title)
                    .font(.system(size: 10.5))
                    .foregroundColor(titleColor)
                    .strikethrough(st == "done" || st == "missed", color: st == "missed" ? late.opacity(0.5) : faded)
                    .lineLimit(st == "missed" ? 1 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = task.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: 8.5, weight: .medium))
                        .foregroundStyle(st == "done" ? faded : late)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1.5)
    }

    private func mark(_ st: String, size: CGFloat = 13, accent: Color? = nil) -> some View {
        ZStack {
            switch st {
            case "done":
                Circle().fill(accent ?? rose)
                Image(systemName: "checkmark").font(.system(size: size / 2, weight: .bold)).foregroundStyle(.white)
            case "missed":
                Circle().fill(Color.white)
                Circle().strokeBorder(late.opacity(0.35), lineWidth: 1)
                Image(systemName: "xmark").font(.system(size: 6, weight: .bold)).foregroundStyle(late)
            case "overdue":
                Circle().fill(Color.white)
                Circle().strokeBorder(late, lineWidth: 1.3)
                Text("!").font(.system(size: 8, weight: .heavy)).foregroundStyle(late)
            default:
                Circle().fill(Color.white)
                Circle().strokeBorder(ring, lineWidth: 1.3)
            }
        }
        .frame(width: size, height: size)
    }
}

struct TrenerAlinyDailyTasksWidget: Widget {
    let kind = "TrenerAlinyDailyTasksWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DailyTasksProvider()) { entry in
            DailyTasksWidgetView(entry: entry)
        }
        .configurationDisplayName("Мои дела на неделю")
        .description("Задачи с понедельника по воскресенье, отметки и переход прямо к делам.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}


struct TrenerAlinyNoteWidget: Widget {
    let kind = "TrenerAlinyNoteWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DailyTasksProvider()) { entry in
            VStack(alignment: .leading, spacing: 7) {
                Label("Заметка", systemImage: "note.text")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(red: 0.68, green: 0.21, blue: 0.39))
                if let note = entry.payload?.pinnedNote {
                    Text(note.title).font(.subheadline.bold()).lineLimit(2)
                    if !note.body.isEmpty && note.body != note.title {
                        Text(note.body).font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                    }
                } else {
                    Text("Закрепи заметку в приложении").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) { Color(red: 1, green: 0.96, blue: 0.98) }
            .widgetURL(URL(string: "treneraliny://open?tab=notes"))
        }
        .configurationDisplayName("Заметка")
        .description("Закреплённая заметка из Планировщика.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}


// Список аффирмаций и выбранная сейчас — одна логика и для виджета, и для стрелок.
private enum AffirmationStore {
    // Same defaults as docs/routine.html, so the widget is never stuck on one line.
    static let fallback = [
        "Я очень красивая, ценю свою особенную красоту, люблю и поддерживаю себя в любом ракурсе и любой ситуации!",
        "Я с лёгкостью зарабатываю миллионы рублей.",
        "Я смелая и уверенная, всегда добиваюсь своих целей.",
        "Я всегда управляю своими эмоциями, я осознанна в любой ситуации.",
        "Я открыта ко всему новому, активная и позитивная, легко меняюсь, вижу только лучшее в себе и в других.",
        "У меня красивый коммерческий вокал и крутые треки, которые занимают первые места в чарте ВК.",
        "Я легко нахожу способы заработка, деньги сами идут ко мне.",
        "Я всегда притягиваю всё прекрасное, мне всегда везёт.",
        "Я благодарна за то, что деньги приходят ко мне из множества источников в больших количествах и на постоянной основе.",
        "В этом году я покупаю себе Mercedes CLA."
    ]

    static func read() -> [String] {
        let defaults = SharedStore.defaults
        // The app stores the list on its own key first, so it survives skipped routine syncs.
        var arr = defaults?.stringArray(forKey: "affirmationsList")
        if arr == nil,
           let raw = defaults?.string(forKey: "routineWidgetPayload"),
           let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            arr = json["affirmations"] as? [String]
        }
        let list = (arr ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return list.isEmpty ? fallback : list
    }

    // Пока стрелки не трогали — аффирмация дня; после — та, что выбрана.
    static func index(count: Int, date: Date) -> Int {
        guard count > 0 else { return 0 }
        let saved = SharedStore.defaults?.object(forKey: "affirmationSelectedIndex") as? Int
            ?? (Calendar.current.ordinality(of: .day, in: .era, for: date) ?? 0)
        return ((saved % count) + count) % count
    }
}

private struct AffirmationEntry: TimelineEntry {
    let date: Date
    let affirmations: [String]
    let index: Int
}
private struct AffirmationProvider: TimelineProvider {
    private func entry(_ date: Date) -> AffirmationEntry {
        let list = AffirmationStore.read()
        return AffirmationEntry(date: date, affirmations: list, index: AffirmationStore.index(count: list.count, date: date))
    }
    func placeholder(in context: Context) -> AffirmationEntry {
        AffirmationEntry(date: .now, affirmations: AffirmationStore.fallback, index: 0)
    }
    func getSnapshot(in context: Context, completion: @escaping (AffirmationEntry) -> Void) {
        completion(entry(.now))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<AffirmationEntry>) -> Void) {
        let now = Date()
        let next = Calendar.current.date(byAdding: .hour, value: 6, to: now) ?? now.addingTimeInterval(21600)
        completion(Timeline(entries: [entry(now)], policy: .after(next)))
    }
}
struct ChangeAffirmationIntent: AppIntent {
    static var title: LocalizedStringResource = "Листать аффирмации"
    static var openAppWhenRun: Bool = false
    @Parameter(title: "Направление") var direction: Int
    init() {}
    init(direction: Int) { self.direction = direction }
    func perform() async throws -> some IntentResult {
        guard let defaults = SharedStore.defaults else { return .result() }
        let count = AffirmationStore.read().count
        let current = AffirmationStore.index(count: count, date: Date())
        defaults.set((current + direction + count) % count, forKey: "affirmationSelectedIndex")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyAffirmationWidget")
        return .result()
    }
}
private struct AffirmationWidgetView: View {
    let entry: AffirmationEntry
    @Environment(\.widgetFamily) private var family
    private let rose = Color(red: 0.94, green: 0.36, blue: 0.58)
    private let ink = Color(red: 0.13, green: 0.11, blue: 0.14)
    private let faded = Color(red: 0.60, green: 0.58, blue: 0.63)
    private var isLarge: Bool { family == .systemLarge }
    private var count: Int { max(1, entry.affirmations.count) }
    private var quote: String { entry.affirmations.indices.contains(entry.index) ? entry.affirmations[entry.index] : "Сегодня я выбираю действовать." }

    // The whole card flips to the next affirmation; only the small back arrow goes back.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(intent: ChangeAffirmationIntent(direction: 1)) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkle")
                            .font(.system(size: 10, weight: .bold))
                        Text("АФФИРМАЦИЯ ДНЯ")
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(1.2)
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                arrow("chevron.left", direction: -1)
                arrow("chevron.right", direction: 1)
            }
            .foregroundStyle(rose)
            .padding(.horizontal, 18)
            .padding(.top, 12)

            Button(intent: ChangeAffirmationIntent(direction: 1)) {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 6)
                    ZStack(alignment: .topLeading) {
                        Text("“")
                            .font(.system(size: isLarge ? 74 : 54, weight: .bold, design: .serif))
                            .foregroundStyle(rose.opacity(0.18))
                            .offset(x: -4, y: isLarge ? -26 : -20)
                        Text(quote)
                            .font(.system(size: isLarge ? 24 : 18, weight: .regular, design: .serif))
                            .foregroundStyle(ink)
                            .lineSpacing(2)
                            .lineLimit(isLarge ? 9 : 4)
                            .minimumScaleFactor(0.62)
                            .padding(.leading, isLarge ? 16 : 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Spacer(minLength: 6)
                    HStack(spacing: 4) {
                        ForEach(0..<min(count, 12), id: \.self) { i in
                            Capsule()
                                .fill(i == entry.index % 12 ? rose : Color(red: 0.88, green: 0.86, blue: 0.89))
                                .frame(width: i == entry.index % 12 ? 14 : 5, height: 5)
                        }
                        Spacer(minLength: 4)
                        Text("\(entry.index + 1) из \(count)")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(faded)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .containerBackground(for: .widget) {
            ZStack {
                Color.white
                RadialGradient(colors: [Color(red: 1.0, green: 0.86, blue: 0.91).opacity(0.75), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 230)
                RadialGradient(colors: [Color(red: 0.93, green: 0.90, blue: 1.0).opacity(0.7), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 190)
            }
        }
    }

    private func arrow(_ symbol: String, direction: Int) -> some View {
        Button(intent: ChangeAffirmationIntent(direction: direction)) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ink.opacity(0.65))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(0.85)))
                .overlay(Circle().strokeBorder(Color(red: 0.90, green: 0.88, blue: 0.91), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }
}

struct TrenerAlinyAffirmationWidget: Widget {
    let kind = "TrenerAlinyAffirmationWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AffirmationProvider()) { entry in
            AffirmationWidgetView(entry: entry)
        }
        .configurationDisplayName("Мои аффирмации ✿")
        .description("Твои собственные аффирмации, новая каждый день.")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct ProjectRow: Decodable, Identifiable {
    let id: String
    let name: String
    let icon: String
    let total: Int
    let done: Int
    let top: [String]
}
private struct ProjectPayload: Decodable { let projects: [ProjectRow] }
private struct ProjectsEntry: TimelineEntry {
    let date: Date
    let projects: [ProjectRow]
}
private struct ProjectsProvider: TimelineProvider {
    func read() -> [ProjectRow] {
        guard let json = SharedStore.defaults?.string(forKey: "projectsWidgetPayload"),
              let data = json.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(ProjectPayload.self, from: data) else { return [] }
        return parsed.projects
    }
    func placeholder(in context: Context) -> ProjectsEntry { ProjectsEntry(date: .now, projects: []) }
    func getSnapshot(in context: Context, completion: @escaping (ProjectsEntry) -> Void) {
        completion(ProjectsEntry(date: .now, projects: read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<ProjectsEntry>) -> Void) {
        completion(Timeline(entries: [ProjectsEntry(date: .now, projects: read())], policy: .after(Date().addingTimeInterval(1800))))
    }
}
private struct ProjectsWidgetView: View {
    let entry: ProjectsEntry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("📁 МОИ ПРОЕКТЫ").font(.system(size: 13, weight: .bold))
                Spacer()
                Text("20/80").font(.system(size: 12, weight: .bold)).foregroundStyle(.pink)
            }
            ForEach(Array(entry.projects.prefix(family == .systemLarge ? 4 : 3))) { p in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(p.icon)
                        Text(p.name).lineLimit(1)
                        Spacer(minLength: 2)
                        Text(String(p.done) + "/" + String(p.total)).foregroundStyle(.pink)
                    }.font(.system(size: 11, weight: .semibold))
                    ProgressView(value: Double(p.done), total: Double(max(1,p.total))).tint(.pink)
                    if family == .systemLarge, let task = p.top.first {
                        Text("→ " + task).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
                    }
                }
            }
            if entry.projects.isEmpty {
                Text("Открой раздел «Проекты»").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Text("Результат важнее идеала").font(.system(size: 10)).foregroundStyle(.pink)
        }
        .padding(13)
        .widgetURL(URL(string: "treneraliny://open?tab=projects"))
        .containerBackground(for: .widget) { Color(red: 0.99, green: 0.96, blue: 0.97) }
    }
}
struct TrenerAlinyProjectsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TrenerAlinyProjectsWidget", provider: ProjectsProvider()) { entry in
            ProjectsWidgetView(entry: entry)
        }
        .configurationDisplayName("Мои проекты · 20/80")
        .description("Проекты, задачи и прогресс")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

private struct GoalRow: Decodable, Identifiable {
    let id: String
    let name: String
    let period: String
    let done: Int
    let total: Int
}
private struct GoalsPayload: Decodable { let goals: [GoalRow] }
private struct GoalsEntry: TimelineEntry {
    let date: Date
    let goals: [GoalRow]
}
private struct GoalsProvider: TimelineProvider {
    func read() -> [GoalRow] {
        guard let json = SharedStore.defaults?.string(forKey: "projectsWidgetPayload"),
              let data = json.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GoalsPayload.self, from: data) else { return [] }
        return parsed.goals
    }
    func placeholder(in context: Context) -> GoalsEntry { GoalsEntry(date: .now, goals: []) }
    func getSnapshot(in context: Context, completion: @escaping (GoalsEntry) -> Void) {
        completion(GoalsEntry(date: .now, goals: read()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<GoalsEntry>) -> Void) {
        completion(Timeline(entries: [GoalsEntry(date: .now, goals: read())], policy: .after(Date().addingTimeInterval(1800))))
    }
}
private struct GoalsWidgetView: View {
    let entry: GoalsEntry
    @Environment(\.widgetFamily) private var family
    private let ink = Color(red: 0.11, green: 0.11, blue: 0.13)
    private let faded = Color(red: 0.60, green: 0.60, blue: 0.64)
    private let track = Color(red: 0.94, green: 0.93, blue: 0.95)
    private let palette = [
        Color(red: 0.94, green: 0.36, blue: 0.58),
        Color(red: 1.0, green: 0.62, blue: 0.48),
        Color(red: 0.66, green: 0.55, blue: 1.0),
        Color(red: 0.36, green: 0.74, blue: 0.67),
        Color(red: 0.98, green: 0.76, blue: 0.30),
        Color(red: 0.45, green: 0.62, blue: 0.95)
    ]
    private var isLarge: Bool { family == .systemLarge }
    private var shown: [GoalRow] { Array(entry.goals.prefix(isLarge ? 6 : 3)) }

    var body: some View {
        VStack(alignment: .leading, spacing: isLarge ? 16 : 10) {
            HStack(spacing: 8) {
                Image(systemName: "target")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette[0])
                Text("Мои цели")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(ink)
                Spacer()
                if let period = entry.goals.first?.period {
                    Text(period)
                        .font(.system(size: 12))
                        .foregroundStyle(faded)
                }
            }
            if entry.goals.isEmpty {
                Spacer(minLength: 0)
                Text("Добавь первую цель в Планировщике")
                    .font(.system(size: 13))
                    .foregroundStyle(faded)
                    .frame(maxWidth: .infinity)
                Spacer(minLength: 0)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                          alignment: .center, spacing: isLarge ? 18 : 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, goal in
                        goalCell(goal, color: palette[index % palette.count])
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
        .widgetURL(URL(string: "treneraliny://open?tab=goals"))
        .containerBackground(for: .widget) {
            LinearGradient(colors: [.white, Color(red: 1.0, green: 0.968, blue: 0.98)], startPoint: .top, endPoint: .bottom)
        }
    }

    private func goalCell(_ goal: GoalRow, color: Color) -> some View {
        let progress = goal.total > 0 ? Double(goal.done) / Double(goal.total) : 0
        return VStack(spacing: 6) {
            ZStack {
                Circle().stroke(track, lineWidth: 6)
                Circle()
                    .trim(from: 0, to: max(0.001, progress))
                    .stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .opacity(goal.total > 0 ? 1 : 0)
                Text(goal.total > 0 ? "\(goal.done)/\(goal.total)" : "0%")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .frame(width: 40)
            }
            .frame(width: 50, height: 50)
            Text(goal.name)
                .font(.system(size: 11))
                .foregroundStyle(ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
        }
    }
}
struct TrenerAlinyGoalsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TrenerAlinyGoalsWidget", provider: GoalsProvider()) { entry in
            GoalsWidgetView(entry: entry)
        }
        .configurationDisplayName("Мои цели 🎯")
        .description("Цели на месяц, квартал и год")
        .supportedFamilies([.systemMedium, .systemLarge])
        .contentMarginsDisabled()
    }
}

@main
struct TrenerAlinyWidgetBundle: WidgetBundle {
    var body: some Widget {
        TrenerAlinyWidget()
        TrenerAlinyCaloriesWidget()
        TrenerAlinyRoutineWidget()
        TrenerAlinyDailyTasksWidget()
        TrenerAlinyNoteWidget()
        TrenerAlinyAffirmationWidget()
        TrenerAlinyProjectsWidget()
        TrenerAlinyGoalsWidget()
    }
}
