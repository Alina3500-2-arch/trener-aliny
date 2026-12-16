import UIKit
import WebKit
import UserNotifications
import WidgetKit
import EventKit
import Speech
import AVFoundation
import AudioToolbox

// Общее хранилище приложения и виджетов (App Group).
// SideStore при установке переименовывает группу: добавляет к ней ID команды
// (group.com.aline456.treneraliny.ABCDE12345). Поэтому имя нельзя зашивать —
// берём реальное из профиля, который SideStore кладёт внутрь приложения.
// Копия этого кода лежит в TrenerAlinyWidget.swift — менять синхронно.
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

// WKWebView на весь экран, грузит веб-приложение с GitHub Pages.
// Единственный настоящий нативный мост — планирование локальных уведомлений
// через window.webkit.messageHandlers.notify.postMessage(...).
final class WebViewController: UIViewController {

    private static let mealCategory = "MEAL_DECISION"
    private static let mealRecordAction = "MEAL_RECORD"
    private static let mealSnoozeAction = "MEAL_SNOOZE"
    private static let mealSkipDayAction = "MEAL_SKIP_DAY"

    // URL веб-приложения (GitHub Pages). Правки UI/логики происходят в docs/index.html
    // и публикуются мгновенно через Pages — пересборка .ipa для этого не нужна.
    private let appURL = URL(string: "https://alina3500-2-arch.github.io/trener-aliny/")!

    private var webView: WKWebView!
    private let reminderStore = EKEventStore()
    private var skipNextActiveReload = false
    private var lastDeepLink: URL?
    private var lastDeepLinkAt = Date.distantPast
    private let dictation = SpeechDictation()
    private var applyingTaskCommands = false

    static func registerNotificationCategories() {
        let record = UNNotificationAction(
            identifier: mealRecordAction,
            title: "Записать",
            options: [.foreground]
        )
        let snooze = UNNotificationAction(
            identifier: mealSnoozeAction,
            title: "Ещё не ела",
            options: [.foreground]
        )
        let skip = UNNotificationAction(
            identifier: mealSkipDayAction,
            title: "Сегодня без контроля",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: mealCategory,
            actions: [record, snooze, skip],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    override func loadView() {
        let config = WKWebViewConfiguration()

        // Мост уведомлений: window.webkit.messageHandlers.notify.postMessage(payload)
        let controller = WKUserContentController()
        controller.add(self, name: "notify")
        controller.add(self, name: "widget")
        controller.add(self, name: "routine")
        controller.add(self, name: "tasks")
        controller.add(self, name: "projects")
        controller.add(self, name: "reminders")
        controller.add(self, name: "voice")
        config.userContentController = controller

        // Разрешить inline-воспроизведение и не требовать жеста пользователя для
        // старта медиа (для getUserMedia/MediaRecorder не обязательно, но не мешает).
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        self.webView = webView
        self.view = webView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        webView.load(URLRequest(url: appURL))

        // При возврате из фона перезагружаем страницу, чтобы подхватить свежую
        // версию HTML, опубликованную через GitHub Pages.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadIfNeeded),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func reloadIfNeeded() {
        if skipNextActiveReload {
            skipNextActiveReload = false
            return
        }
        // Если по какой-то причине страница не загружена — грузим заново,
        // иначе просто reload для получения последней версии.
        if webView.url == nil {
            webView.load(URLRequest(url: appURL))
        } else {
            webView.reload()
        }
    }

    func openWorkoutFromWidget() {
        openDeepLink("tab:workout")
    }

    func openTabFromWidget(_ tab: String, day: String? = nil, voice: Bool = false, showDay: Bool = false) {
        let target = ["today", "workout", "routine", "tasks", "goals", "projects", "notes", "result", "progress", "settings"].contains(tab) ? tab : "routine"
        openDeepLink("tab:\(target)", day: day, voice: voice, showDay: showDay)
    }

    // Planner dictation: tasks.html asks to start/stop, the text goes back into the tasks iframe.
    private func handleVoice(_ payload: [String: Any]) {
        let action = payload["action"] as? String ?? ""
        if action == "stop" { dictation.stop(); return }
        if action == "cancel" { dictation.cancel(); return }
        guard action == "start" else { return }
        dictation.onEvent = { [weak self] event in
            var message = event
            message["type"] = "voice"
            guard let self = self,
                  let data = try? JSONSerialization.data(withJSONObject: message),
                  let json = String(data: data, encoding: .utf8) else { return }
            let js = "var f=document.getElementById('tasks-frame');if(f&&f.contentWindow)f.contentWindow.postMessage(\(json),'*')"
            self.webView.evaluateJavaScript(js, completionHandler: nil)
        }
        dictation.start()
    }
}

// MARK: - Разрешения на камеру/микрофон внутри WKWebView (iOS 15+)
extension WebViewController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        // Контент наш собственный (GitHub Pages) — всегда разрешаем.
        decisionHandler(.grant)
    }
}

// MARK: - Мост уведомлений
extension WebViewController: WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let payload = message.body as? [String: Any] else { return }

        if message.name == "voice" {
            handleVoice(payload)
            return
        }

        if message.name == "widget" {
            updateWidget(payload)
            return
        }

        if message.name == "routine" {
            updateRoutine(payload)
            return
        }

        if message.name == "reminders" {
            if let id = payload["complete"] as? String {
                setReminderDone(id: id, done: payload["done"] as? Bool ?? true)
            } else {
                importAppleReminders(silent: payload["silent"] as? Bool ?? false)
            }
            return
        }
        if message.name == "projects" {
            updateProjects(payload)
            return
        }
        if message.name == "tasks" {
            var clean = payload
            if let token = clean.removeValue(forKey: "calendarRead") as? String,
               message.frameInfo.securityOrigin.host.lowercased() == "alina3500-2-arch.github.io" {
                SharedStore.defaults?.set(token, forKey: "calendarRead")
            }
            updateTasks(clean)
            return
        }

        guard message.name == "notify" else { return }

        let reminders = payload["reminders"] as? [[String: Any]] ?? []
        let workout = payload["workout"] as? [String: Any]
        let snooze = payload["snooze"] as? [String: Any]

        // Запросить разрешение (если ещё не дано) и перепланировать всё.
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return } // тихо ничего не планируем, если запрещено
            self.scheduleNotifications(reminders: reminders, workout: workout, snooze: snooze)
        }
    }


    // Marks the Apple reminder behind a planner task done (or not done again).
    private func setReminderDone(id: String, done: Bool) {
        let status = EKEventStore.authorizationStatus(for: .reminder)
        let allowed: Bool
        if #available(iOS 17.0, *) { allowed = status == .fullAccess } else { allowed = status == .authorized }
        guard allowed, let reminder = reminderStore.calendarItem(withIdentifier: id) as? EKReminder,
              reminder.isCompleted != done else { return }
        reminder.isCompleted = done
        try? reminderStore.save(reminder, commit: true)
    }

    // Siri reminders dated this week and the next three (Mon–Sun) go into the planner, with the time when one is set.
    // silent: the automatic import on app open — no alerts, no prompt after a refusal.
    private func importAppleReminders(silent: Bool) {
        let load: () -> Void = { [weak self] in
            guard let self = self else { return }
            let predicate = self.reminderStore.predicateForReminders(in: nil)
            self.reminderStore.fetchReminders(matching: predicate) { reminders in
                let cal = Calendar.current
                let start = cal.startOfDay(for: Date())
                let weekday = (cal.component(.weekday, from: start) + 5) % 7
                guard let monday = cal.date(byAdding: .day, value: -weekday, to: start),
                      let end = cal.date(byAdding: .day, value: 28, to: monday) else { return }
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd"
                formatter.locale = Locale(identifier: "en_US_POSIX")
                let items: [[String: Any]] = (reminders ?? []).compactMap { reminder in
                    // Siri often leaves the calendar empty, so DateComponents.date would be nil.
                    guard let comps = reminder.dueDateComponents,
                          let due = cal.date(from: comps),
                          due >= monday, due < end,
                          !reminder.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                    var item: [String: Any] = ["id": reminder.calendarItemIdentifier,
                                               "title": reminder.title,
                                               "date": formatter.string(from: due),
                                               "done": reminder.isCompleted]
                    if let hour = comps.hour {
                        item["time"] = String(format: "%02d:%02d", hour, comps.minute ?? 0)
                    }
                    return item
                }
                guard JSONSerialization.isValidJSONObject(items),
                      let data = try? JSONSerialization.data(withJSONObject: items),
                      let json = String(data: data, encoding: .utf8) else { return }
                let javascript = """
                if(typeof window.applyAppleReminders==='function'){window.applyAppleReminders(\(json),\(silent))}
                else{var f=document.getElementById('tasks-frame');if(f&&f.contentWindow)f.contentWindow.postMessage({type:'apple-reminders',items:\(json)},'*')}
                """
                DispatchQueue.main.async {
                    self.webView.evaluateJavaScript(javascript, completionHandler: nil)
                }
            }
        }
        let status = EKEventStore.authorizationStatus(for: .reminder)
        if silent && status != .notDetermined {
            let allowed: Bool
            if #available(iOS 17.0, *) { allowed = status == .fullAccess } else { allowed = status == .authorized }
            if allowed { load() }
            return
        }
        if #available(iOS 17.0, *) {
            reminderStore.requestFullAccessToReminders { granted, _ in if granted { load() } }
        } else {
            reminderStore.requestAccess(to: .reminder) { granted, _ in if granted { load() } }
        }
    }

    private func updateProjects(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload), let data = try? JSONSerialization.data(withJSONObject: payload), let json = String(data: data, encoding: .utf8), let defaults = SharedStore.defaults else { return }
        defaults.set(json, forKey: "projectsWidgetPayload")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyProjectsWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyGoalsWidget")
    }
    private func updateTasks(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8),
              let defaults = SharedStore.defaults else { return }
        // Tasks dictated to Siri and ticks made on the widget: write them into the
        // planner's storage once, then drop them from the queue. The planner re-syncs
        // right after, so this (possibly stale) payload is not stored.
        let toggles = defaults.data(forKey: "tasksPendingToggles")
            .flatMap { try? JSONDecoder().decode([String: [String: Bool]].self, from: $0) } ?? [:]
        let adds = defaults.array(forKey: "tasksPendingAdds") as? [[String: Any]] ?? []
        guard !applyingTaskCommands else { return }
        if !toggles.isEmpty || !adds.isEmpty {
            guard let commands = try? JSONSerialization.data(withJSONObject: ["toggles": toggles, "adds": adds]),
                  let commandString = String(data: commands, encoding: .utf8) else { return }
                    let javascript = """
                    (function(p){
                        if(!window.PlannerCore)return false;
                        var db=PlannerCore.load(), today=PlannerCore.key(new Date());
                        (p.adds||[]).forEach(function(a){
                            if(!a||!a.date||!a.id)return;
                            var list=db[a.date]=db[a.date]||[];
                            if(list.some(function(t){return String(t.id)===a.id}))return;
                            var t={id:a.id,title:String(a.title||''),done:!!a.done,source:'siri'};
                            if(a.time)t.time=a.time;
                            list.push(t);
                        });
                        Object.entries(p.toggles||{}).forEach(function(entry){
                            var day=entry[0];
                            Object.entries(entry[1]).forEach(function(toggle){
                                var task=PlannerCore.find(db,day,toggle[0]);
                                if(task&&!!task.done!==toggle[1])PlannerCore.setDone(db,day,toggle[0],toggle[1],today);
                            });
                        });
                        PlannerCore.save(db);
                        return true;
                    })(\(commandString));
                    """
            applyingTaskCommands = true
            DispatchQueue.main.async {
                self.webView.evaluateJavaScript(javascript) { result, _ in
                    self.applyingTaskCommands = false
                    guard (result as? Bool) == true else { return }
                    // Ticks on reminder-based tasks also close the reminder in Apple Reminders.
                    for values in toggles.values {
                        for (id, done) in values where id.hasPrefix("siri:") {
                            self.setReminderDone(id: String(id.dropFirst(5)), done: done)
                        }
                    }
                    // Remove only what was applied; taps made meanwhile stay queued.
                    var currentToggles = defaults.data(forKey: "tasksPendingToggles")
                        .flatMap { try? JSONDecoder().decode([String: [String: Bool]].self, from: $0) } ?? [:]
                    for (date, values) in toggles {
                        for (id, value) in values where currentToggles[date]?[id] == value {
                            currentToggles[date]?.removeValue(forKey: id)
                        }
                        if currentToggles[date]?.isEmpty == true { currentToggles.removeValue(forKey: date) }
                    }
                    if currentToggles.isEmpty {
                        defaults.removeObject(forKey: "tasksPendingToggles")
                    } else {
                        defaults.set(try? JSONEncoder().encode(currentToggles), forKey: "tasksPendingToggles")
                    }
                    let applied = Set(adds.compactMap { $0["id"] as? String })
                    let rest = (defaults.array(forKey: "tasksPendingAdds") as? [[String: Any]] ?? [])
                        .filter { !applied.contains($0["id"] as? String ?? "") }
                    if rest.isEmpty {
                        defaults.removeObject(forKey: "tasksPendingAdds")
                    } else {
                        defaults.set(rest, forKey: "tasksPendingAdds")
                    }
                    self.webView.evaluateJavaScript("if(typeof syncSavedTasksToWidget==='function')syncSavedTasksToWidget();", completionHandler: nil)
                }
            }
            return
        }
        defaults.set(json, forKey: "dailyTasksWidgetPayload")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyDailyTasksWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyNoteWidget")
    }

    private func updateWidget(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8),
              let defaults = SharedStore.defaults else { return }

        defaults.set(json, forKey: "widgetPayload")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyWorkoutWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyCaloriesWidget")
    }

    private func updateRoutine(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8),
              let defaults = SharedStore.defaults else { return }
        // Keep the affirmation list even when the habit sync below returns early.
        if let affirmations = payload["affirmations"] as? [String], !affirmations.isEmpty {
            defaults.set(affirmations, forKey: "affirmationsList")
            WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyAffirmationWidget")
        }
        // Reconcile edits made directly in the interactive weekly widget.
        if let pendingData = defaults.data(forKey: "routinePendingWeekChecks"),
           let pending = try? JSONDecoder().decode([String: [String: Bool]].self, from: pendingData),
           !pending.isEmpty {
            let week = payload["weekDays"] as? [[String: Any]] ?? []
            let matches = pending.allSatisfy { date, checks in
                guard let day = week.first(where: { $0["date"] as? String == date }),
                      let habits = day["habits"] as? [[String: Any]] else { return false }
                return checks.allSatisfy { id, value in
                    habits.first(where: { $0["id"] as? String == id })?["done"] as? Bool == value
                }
            }
            if !matches {
                if let commands = try? JSONSerialization.data(withJSONObject: ["batches": pending]),
                   let commandString = String(data: commands, encoding: .utf8) {
                    let javascript = """
                    (function() {
                        var frame=document.getElementById('routine-frame');
                        if(frame && frame.contentWindow) frame.contentWindow.postMessage(
                            {type:'alina-routine-apply-widget-v1',payload:\(commandString)},
                            location.origin
                        );
                    })();
                    """
                    DispatchQueue.main.async {
                        self.webView.evaluateJavaScript(javascript) { _, error in
                            if error == nil {
                                defaults.removeObject(forKey: "routinePendingWeekChecks")
                            }
                        }
                    }
                }
                return
            }
            defaults.removeObject(forKey: "routinePendingWeekChecks")
        }
        // A widget may have updated habits while the web view was closed.
        // Do not overwrite those taps with stale localStorage from the iframe.
        if let pendingDate = defaults.string(forKey: "routinePendingDate"),
           let payloadDate = payload["date"] as? String,
           pendingDate == payloadDate,
           let pendingData = defaults.data(forKey: "routinePendingChecks"),
           let pending = try? JSONDecoder().decode([String: Bool].self, from: pendingData),
           !pending.isEmpty {
            let habits = payload["habits"] as? [[String: Any]] ?? []
            let matches = pending.allSatisfy { key, value in
                habits.first(where: { $0["id"] as? String == key })?["done"] as? Bool == value
            }
            if !matches {
                if let commands = try? JSONSerialization.data(withJSONObject: ["date": pendingDate, "checks": pending]),
                   let commandString = String(data: commands, encoding: .utf8) {
                    let javascript = """
                    (function() {
                        var frame=document.getElementById('routine-frame');
                        if(frame && frame.contentWindow) frame.contentWindow.postMessage(
                            {type:'alina-routine-apply-widget-v1',payload:\(commandString)},
                            location.origin
                        );
                    })();
                    """
                    DispatchQueue.main.async { self.webView.evaluateJavaScript(javascript, completionHandler: nil) }
                }
                return
            }
            defaults.removeObject(forKey: "routinePendingChecks")
            defaults.removeObject(forKey: "routinePendingDate")
        }
        defaults.set(json, forKey: "routineWidgetPayload")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyRoutineWidget")
        WidgetCenter.shared.reloadTimelines(ofKind: "TrenerAlinyAffirmationWidget")
        // Напоминания отдельные, не затрагивают питание и тренировки.
        scheduleRoutineNotifications()
    }

    private func scheduleRoutineNotifications() {
        let center = UNUserNotificationCenter.current()
        let messages: [(String, String, String, Int, Int)] = [
            ("routine-goals", "🌷 Аффирмации и цели", "Начни день с целей и аффирмаций. Ты строишь свою новую привычку.", 6, 30),
            ("routine-reading", "📖 Время читать", "Твои 20 страниц ждут тебя. Полчаса только для себя.", 20, 0),
            ("routine-check", "🌸 Отметь привычки", "Открой «Мой режим» и поставь галочки за сегодня.", 21, 0)
        ]
        center.removePendingNotificationRequests(withIdentifiers: messages.map { $0.0 })
        for (id, title, body, hour, minute) in messages {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            var comps = DateComponents()
            comps.hour = hour
            comps.minute = minute
            center.add(UNNotificationRequest(
                identifier: id,
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            ))
        }
    }

    private func scheduleNotifications(reminders: [[String: Any]], workout: [String: Any]?, snooze: [String: Any]?) {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        // Обычные напоминания повторяются ежедневно. Напоминания о еде
        // планируем отдельными датами на неделю: так «Сегодня без контроля»
        // отключает только текущий день, а не все будущие.
        for r in reminders {
            let enabled = (r["enabled"] as? Bool) ?? false
            guard enabled else { continue }
            guard let time = r["time"] as? String,
                  let (h, m) = Self.parseTime(time) else { continue }

            let body = (r["body"] as? String) ?? ""
            let content = UNMutableNotificationContent()
            content.title = "Тренер Алины"
            content.body = body
            content.sound = .default

            let isMeal = (r["actions"] as? Bool) == true
            if isMeal, let mealKey = r["mealKey"] as? String {
                content.categoryIdentifier = Self.mealCategory
                content.userInfo = ["mealKey": mealKey]
                let skipToday = (r["skipToday"] as? Bool) ?? false
                let calendar = Calendar.current
                let now = Date()

                for dayOffset in 0..<8 {
                    guard let day = calendar.date(byAdding: .day, value: dayOffset, to: now) else { continue }
                    var comps = calendar.dateComponents([.year, .month, .day], from: day)
                    comps.hour = h
                    comps.minute = m
                    guard let fireDate = calendar.date(from: comps), fireDate > now else { continue }
                    if dayOffset == 0 && skipToday { continue }

                    let dateKey = Self.dateKey(day)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                    let id = "reminder-sm-\(mealKey)-\(dateKey)"
                    center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
                }
                continue
            }

            var comps = DateComponents()
            comps.hour = h
            comps.minute = m
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)

            let id = (r["id"].map { "\($0)" }) ?? UUID().uuidString
            center.add(UNNotificationRequest(identifier: "reminder-\(id)", content: content, trigger: trigger))
        }

        // Еженедельное напоминание за час до тренировки в выбранные дни.
        if let workout = workout,
           let days = workout["days"] as? [Int], !days.isEmpty {
            let timeStr = (workout["time"] as? String) ?? "18:00"
            if let (th, tm) = Self.parseTime(timeStr) {
                let rh = (th - 1 + 24) % 24 // за час до тренировки
                for gd in days {
                    let content = UNMutableNotificationContent()
                    content.title = "💪 Скоро тренировка"
                    content.body = "Через час тренировка! Собирайся: вода, полотенце, форма и протеин 💜"
                    content.sound = .default

                    var comps = DateComponents()
                    // JS getDay: 0=Вс..6=Сб; Apple weekday: 1=Вс..7=Сб → gd+1
                    comps.weekday = (gd % 7) + 1
                    comps.hour = rh
                    comps.minute = tm
                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
                    center.add(UNNotificationRequest(identifier: "workout-\(gd)", content: content, trigger: trigger))
                }
            }
        }

        if let snooze,
           let mealKey = snooze["mealKey"] as? String {
            let body = (snooze["body"] as? String) ?? "Пора записать приём пищи"
            scheduleMealSnooze(mealKey: mealKey, body: body)
        }
        // Re-add routine notifications after the trainer refresh clears pending requests.
        scheduleRoutineNotifications()
    }

    private static func parseTime(_ s: String) -> (Int, Int)? {
        let parts = s.split(separator: ":")
        guard parts.count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return (h, m)
    }

    private static func dateKey(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private func scheduleMealSnooze(mealKey: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = "Тренер Алины"
        content.body = body
        content.sound = .default
        content.categoryIdentifier = Self.mealCategory
        content.userInfo = ["mealKey": mealKey]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 60 * 60, repeats: false)
        let id = "reminder-sm-\(mealKey)-snooze-\(Int(Date().timeIntervalSince1970))"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    private func removeTodayMealNotifications() {
        let today = Self.dateKey(Date())
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter {
                $0.hasPrefix("reminder-sm-") && ($0.hasSuffix("-\(today)") || $0.contains("-snooze-"))
            }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
    }
}

// MARK: - Тап по уведомлению открывает конкретный экран приложения
// Грузим appURL с #open=meal:<type> или #open=tab:<name> — веб-часть
// (docs/index.html, функция applyDeepLink) сама переключает вкладку/окно при загрузке.
extension WebViewController: UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // Показывать уведомление баннером, даже если приложение открыто на экране.
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let request = response.notification.request
        let mealKey = request.content.userInfo["mealKey"] as? String

        switch response.actionIdentifier {
        case Self.mealRecordAction:
            if let mealKey { openDeepLink("meal:\(mealKey)") }
        case Self.mealSnoozeAction:
            if let mealKey {
                scheduleMealSnooze(mealKey: mealKey, body: request.content.body)
                openDeepLink("meal-snooze:\(mealKey)")
            }
        case Self.mealSkipDayAction:
            removeTodayMealNotifications()
            openDeepLink("meal-skip:today")
        default:
            if let mealKey {
                openDeepLink("meal:\(mealKey)")
            } else if let target = Self.deepLinkTarget(for: request.identifier) {
                openDeepLink(target)
            }
        }
        completionHandler()
    }

    private static func deepLinkTarget(for identifier: String) -> String? {
        switch identifier {
        case "reminder-weigh": return "tab:weight"
        case "reminder-workout": return "tab:workout"
        case "reminder-sm-summary": return "tab:today"
        case "routine-goals", "routine-reading", "routine-check": return "tab:routine"
        default:
            if identifier.hasPrefix("workout-") { return "tab:workout" }
            // Запасной разбор старых идентификаторов напоминаний о еде.
            if identifier.hasPrefix("reminder-sm-") {
                let rest = identifier.dropFirst("reminder-sm-".count)
                if let firstDash = rest.firstIndex(of: "-") { return "meal:\(rest[..<firstDash])" }
            }
            return nil
        }
    }

    private func openDeepLink(_ target: String, day: String? = nil, voice: Bool = false, showDay: Bool = false) {
        // query-параметр, не #fragment: переход, отличающийся только якорем,
        // WKWebView (как и большинство браузеров) может посчитать навигацией
        // внутри документа и не перезагрузить страницу — тогда JS отработавший
        // на предыдущей загрузке deep-link просто не увидит новое значение.
        guard var comps = URLComponents(url: appURL, resolvingAgainstBaseURL: false) else { return }
        comps.queryItems = [URLQueryItem(name: "open", value: target)]
        if target == "tab:tasks", let day = day, day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            comps.queryItems?.append(URLQueryItem(name: "day", value: day))
            if voice { comps.queryItems?.append(URLQueryItem(name: "voice", value: "1")) }
            if showDay { comps.queryItems?.append(URLQueryItem(name: "view", value: "day")) }
        }
        guard let url = comps.url else { return }
        // При холодном старте iOS отдаёт ссылку дважды (launchOptions и open url) —
        // вторая загрузка обрывала первую. Одну и ту же ссылку подряд не грузим.
        let now = Date()
        if url == lastDeepLink, now.timeIntervalSince(lastDeepLinkAt) < 2 { return }
        lastDeepLink = url
        lastDeepLinkAt = now
        skipNextActiveReload = true
        webView.load(URLRequest(url: url))
    }
}

// MARK: - Голосовой ввод дел (распознавание речи на телефоне, русский)
final class SpeechDictation {
    var onEvent: (([String: Any]) -> Void)?
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: DispatchWorkItem?
    private var running = false

    func start() {
        cancel()
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                guard status == .authorized else {
                    self.onEvent?(["event": "error", "message": "Разреши распознавание речи: Настройки → Планировщик"])
                    return
                }
                AVAudioSession.sharedInstance().requestRecordPermission { ok in
                    DispatchQueue.main.async {
                        guard ok else {
                            self.onEvent?(["event": "error", "message": "Разреши микрофон: Настройки → Планировщик"])
                            return
                        }
                        self.begin()
                    }
                }
            }
        }
    }

    private func begin() {
        guard let recognizer = recognizer, recognizer.isAvailable else {
            onEvent?(["event": "error", "message": "Распознавание речи сейчас недоступно"])
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            self.request = request
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            running = true
            beep(start: true)
            onEvent?(["event": "listening"])
            waitForSilence(after: 8)
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    guard let self = self, self.running else { return }
                    if let result = result {
                        self.onEvent?(["event": "text", "text": result.bestTranscription.formattedString, "final": result.isFinal])
                        if !result.isFinal { self.waitForSilence(after: 2) }
                    }
                    if error != nil || result?.isFinal == true { self.finish() }
                }
            }
        } catch {
            stopAudio()
            onEvent?(["event": "error", "message": "Не получилось включить микрофон"])
        }
    }

    // A pause in speech ends the recording by itself.
    private func waitForSilence(after seconds: Double) {
        silence?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.stop() }
        silence = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    func stop() {
        guard running else { return }
        silence?.cancel()
        beep(start: false)
        stopAudio()
        request?.endAudio()
        // The final result arrives through the task callback; make sure we end even if it doesn't.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.finish() }
    }

    func cancel() {
        task?.cancel()
        running = false
        silence?.cancel()
        stopAudio()
        request = nil
        task = nil
    }

    // Звук и вибрация: слышно, что запись началась и закончилась.
    private func beep(start: Bool) {
        AudioServicesPlaySystemSound(start ? 1113 : 1114)
        UIImpactFeedbackGenerator(style: start ? .medium : .light).impactOccurred()
    }

    private func stopAudio() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func finish() {
        guard running else { return }
        running = false
        silence?.cancel()
        stopAudio()
        request = nil
        task = nil
        onEvent?(["event": "end"])
    }
}
