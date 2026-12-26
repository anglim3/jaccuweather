import Foundation
import UserNotifications

enum FreezeNotificationToggleResult {
    case on
    case off
    case denied
}

/// Local freeze notices from the in-app daily forecast. No push and no remote registration.
@MainActor
final class FreezeNotificationCoordinator {
    static let shared = FreezeNotificationCoordinator()

    weak var model: WeatherViewModel?
    private var pendingForecast = false
    private var permissionTask: Task<Bool, Never>?
    private var postingKeys = Set<String>()

    private init() {}

    func takePendingForecast() -> Bool {
        defer { pendingForecast = false }
        return pendingForecast
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    func setEnabled(_ enabled: Bool) async -> FreezeNotificationToggleResult {
        if !enabled {
            FreezeNotificationStore.setOn(false)
            await cancelPendingScheduled()
            return .off
        }
        switch await authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            FreezeNotificationStore.setOn(true)
            return .on
        case .notDetermined:
            let granted = await requestPermission()
            FreezeNotificationStore.setOn(granted)
            return granted ? .on : .denied
        case .denied:
            FreezeNotificationStore.setOn(false)
            return .denied
        @unknown default:
            FreezeNotificationStore.setOn(false)
            return .denied
        }
    }

    /// Posts at most one notice for the current overnight, and removes one that no longer applies.
    func handleForecast(
        days: [String],
        lows: [Double?],
        placeName: String,
        utcOffsetSeconds: Int,
        now: Date = Date()
    ) async {
        guard FreezeNotificationStore.isOn() else { return }
        await syncDeliveredKeys()
        let night = FreezeWarningCopy.nextOvernight(
            days: days,
            lows: lows,
            now: now,
            utcOffsetSeconds: utcOffsetSeconds
        )
        await prune(activeDay: night?.day, activeLowF: night?.lowF, now: now, utcOffsetSeconds: utcOffsetSeconds)
        await cancelPendingScheduled()
        guard await authorized() else { return }

        if let night, let title = FreezeWarningCopy.title(lowF: night.lowF) {
            let key = FreezeWarningCopy.dedupeKey(placeName: placeName, day: night.day)
            if FreezeWarningCopy.shouldPost(key: key, alreadyPosted: FreezeNotificationStore.postedKeys()),
               postingKeys.insert(key).inserted {
                let posted = await post(
                    title: title,
                    body: FreezeWarningCopy.body(lowF: night.lowF, placeName: placeName),
                    identifier: FreezeWarningCopy.notificationIdentifier(for: key),
                    userInfo: [
                        FreezeWarningCopy.routeKey: FreezeWarningCopy.routeValue,
                        "url": FreezeWarningCopy.forecastURL.absoluteString,
                        FreezeWarningCopy.dayKey: night.day,
                        FreezeWarningCopy.dedupeKeyName: key
                    ]
                )
                postingKeys.remove(key)
                if posted {
                    FreezeNotificationStore.remember(key)
                }
            }
        }

        let scheduled = FreezeWarningCopy.scheduledNights(
            days: days,
            lows: lows,
            placeName: placeName,
            utcOffsetSeconds: utcOffsetSeconds,
            now: now
        )
        let alreadyPosted = FreezeNotificationStore.postedKeys()
        for item in scheduled where FreezeWarningCopy.shouldPost(key: item.dedupeKey, alreadyPosted: alreadyPosted) {
            guard let title = FreezeWarningCopy.title(lowF: item.lowF) else { continue }
            let interval = item.fireDate.timeIntervalSinceNow
            guard interval > 60 else { continue }
            _ = await post(
                title: title,
                body: FreezeWarningCopy.body(lowF: item.lowF, placeName: placeName),
                identifier: item.identifier,
                userInfo: [
                    FreezeWarningCopy.routeKey: FreezeWarningCopy.routeValue,
                    "url": FreezeWarningCopy.forecastURL.absoluteString,
                    FreezeWarningCopy.dayKey: item.day,
                    FreezeWarningCopy.dedupeKeyName: item.dedupeKey
                ],
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, interval), repeats: false)
            )
        }
    }

    func openForecast() {
        if let model {
            model.openForecastTab()
        } else {
            pendingForecast = true
        }
        NotificationCenter.default.post(name: FreezeWarningCopy.openedForecast, object: nil)
    }

    #if DEBUG
    func postSample(placeName: String) async -> Bool {
        let place = FreezeWarningCopy.displayPlace(placeName)
        return await post(
            title: "Sample: Freeze warning tonight",
            body: "Low near 29° in \(place). This is not a live forecast.",
            identifier: "debug-sample-freeze-warning",
            userInfo: [
                FreezeWarningCopy.routeKey: FreezeWarningCopy.routeValue,
                "url": FreezeWarningCopy.forecastURL.absoluteString,
                FreezeWarningCopy.sampleKey: "1"
            ]
        )
    }
    #endif

    private func authorized() async -> Bool {
        switch await authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            return true
        default:
            return false
        }
    }

    private func prune(activeDay: String?, activeLowF: Double?, now: Date, utcOffsetSeconds: Int) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let pending = await center.pendingNotificationRequests()
        var identifiers: [String] = []
        func consider(_ request: UNNotificationRequest) {
            let info = request.content.userInfo
            guard FreezeWarningCopy.ownsNotice(info), !FreezeWarningCopy.isSample(info) else { return }
            let day = info[FreezeWarningCopy.dayKey] as? String ?? ""
            let remove = day.isEmpty || FreezeWarningCopy.shouldRemoveNotice(
                noticeDay: day,
                now: now,
                utcOffsetSeconds: utcOffsetSeconds,
                activeDay: activeDay,
                activeLowF: activeLowF
            )
            if remove { identifiers.append(request.identifier) }
        }
        delivered.forEach { consider($0.request) }
        pending.forEach(consider)
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func syncDeliveredKeys() async {
        let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
        for notification in delivered {
            let info = notification.request.content.userInfo
            guard FreezeWarningCopy.ownsNotice(info),
                  let key = info[FreezeWarningCopy.dedupeKeyName] as? String,
                  !key.isEmpty else { continue }
            FreezeNotificationStore.remember(key)
        }
    }

    private func cancelPendingScheduled() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending
            .map(\.identifier)
            .filter { $0.hasPrefix(FreezeWarningCopy.scheduledIdentifierPrefix) }
        guard !ids.isEmpty else { return }
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    private func post(
        title: String,
        body: String,
        identifier: String,
        userInfo: [String: String],
        trigger: UNNotificationTrigger? = nil
    ) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    private func requestPermission() async -> Bool {
        if let permissionTask {
            return await permissionTask.value
        }
        let task = Task { () -> Bool in
            do {
                return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                return false
            }
        }
        permissionTask = task
        let granted = await task.value
        permissionTask = nil
        return granted
    }
}
