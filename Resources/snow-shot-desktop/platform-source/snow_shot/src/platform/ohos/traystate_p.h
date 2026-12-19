#ifndef SNOW_SHOT_PLATFORM_OHOS_TRAYSTATE_P_H
#define SNOW_SHOT_PLATFORM_OHOS_TRAYSTATE_P_H

#include <QByteArray>
#include <QMutex>
#include <QMutexLocker>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QVector>

#include <atomic>
#include <cstdint>

namespace snow_shot::platform::ohos {
// ArkTS and the Qt event loop run on different threads. Keep the bridge state
// independent of QApplication construction and never block either event loop.
inline std::atomic_bool trayEnabled{true};
inline std::atomic_bool trayAvailable{false};

struct OhosTrayMenuItem {
    QString menuCode;
    QString title;
    bool needsForeground = false;
    bool isCapture = false;
};

struct OhosTraySnapshot {
    uint64_t menuVersion = 0;
    uint64_t iconVersion = 0;
    QString leftClickAction = QStringLiteral("screenshot");
    QString middleClickAction = QStringLiteral("screenshot_fixed");
    QVector<QVector<OhosTrayMenuItem>> menuGroups;
    QByteArray iconPngBytes;
};

inline QMutex traySnapshotMutex;
inline OhosTraySnapshot traySnapshotState;
inline QPointer<QObject> trayControllerObject;

inline void setOhosTrayController(QObject* controller) {
    const QMutexLocker lock(&traySnapshotMutex);
    trayControllerObject = controller;
}

inline QPointer<QObject> ohosTrayController() {
    const QMutexLocker lock(&traySnapshotMutex);
    return trayControllerObject;
}

inline void updateOhosTrayMenuSnapshot(const QVector<QVector<OhosTrayMenuItem>>& menuGroups,
                                       const QString& leftClickAction,
                                       const QString& middleClickAction) {
    const QMutexLocker lock(&traySnapshotMutex);
    traySnapshotState.menuGroups = menuGroups;
    traySnapshotState.leftClickAction = leftClickAction;
    traySnapshotState.middleClickAction = middleClickAction;
    ++traySnapshotState.menuVersion;
}

inline void updateOhosTrayClickActions(const QString& leftClickAction,
                                       const QString& middleClickAction) {
    const QMutexLocker lock(&traySnapshotMutex);
    traySnapshotState.leftClickAction = leftClickAction;
    traySnapshotState.middleClickAction = middleClickAction;
}

inline void updateOhosTrayIconSnapshot(const QByteArray& iconPngBytes) {
    const QMutexLocker lock(&traySnapshotMutex);
    if (traySnapshotState.iconPngBytes == iconPngBytes && traySnapshotState.iconVersion > 0) {
        return;
    }
    traySnapshotState.iconPngBytes = iconPngBytes;
    ++traySnapshotState.iconVersion;
}

inline OhosTraySnapshot readOhosTraySnapshot() {
    const QMutexLocker lock(&traySnapshotMutex);
    return traySnapshotState;
}

struct OhosTrayNotification {
    int32_t id = 0;
    QString title;
    QString body;
    QString severity;
};

inline QVector<OhosTrayNotification> pendingNotifications;
inline int32_t nextNotificationId = 1000;

inline void enqueueOhosNotification(const QString& title, const QString& body,
                                    const QString& severity) {
    const QMutexLocker lock(&traySnapshotMutex);
    pendingNotifications.push_back({++nextNotificationId, title, body, severity});
}

inline QVector<OhosTrayNotification> takePendingOhosNotifications() {
    const QMutexLocker lock(&traySnapshotMutex);
    QVector<OhosTrayNotification> result;
    result.swap(pendingNotifications);
    return result;
}
} // namespace snow_shot::platform::ohos

#endif
