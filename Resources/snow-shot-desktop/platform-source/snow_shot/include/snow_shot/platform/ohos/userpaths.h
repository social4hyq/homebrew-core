#ifndef SNOW_SHOT_PLATFORM_OHOS_USERPATHS_H
#define SNOW_SHOT_PLATFORM_OHOS_USERPATHS_H

#include <QDir>
#include <QFileInfo>
#include <QStandardPaths>
#include <QString>

namespace snow_shot::platform::ohos {

// OHOS QStandardPaths reports the user documents/download/desktop directories
// through OH_Environment, while pictures and videos are unsupported. Derive the
// user's home directory from the documents location so weak-sandbox builds can
// address the host-visible Images/Videos folders without hard-coding a path.
[[nodiscard]] inline QString userHomeDirectory() {
    const QString documents = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    if (!documents.isEmpty()) {
        const QString home = QFileInfo(documents).absolutePath();
        if (!home.isEmpty() && home != QStringLiteral("/"))
            return home;
    }
    if (QFileInfo(QStringLiteral("/storage/Users/currentUser")).isDir())
        return QStringLiteral("/storage/Users/currentUser");
    return {};
}

[[nodiscard]] inline QString userPicturesDirectory() {
    const QString home = userHomeDirectory();
    return home.isEmpty() ? QString() : QDir(home).filePath(QStringLiteral("Images"));
}

[[nodiscard]] inline QString userMoviesDirectory() {
    const QString home = userHomeDirectory();
    return home.isEmpty() ? QString() : QDir(home).filePath(QStringLiteral("Videos"));
}

[[nodiscard]] inline QString mcpRuntimeDirectory() {
    const QString home = userHomeDirectory();
    return home.isEmpty() ? QString()
                          : QDir(home).filePath(QStringLiteral(".local/share/SnowShot/mcp"));
}

} // namespace snow_shot::platform::ohos

#endif
