#ifndef SNOW_SHOT_PRESENTATION_SCREENSHOTSELECTOROHOS_H
#define SNOW_SHOT_PRESENTATION_SCREENSHOTSELECTOROHOS_H

#include "snow_shot/presentation/screenshottypes.h"

#include <QRect>
#include <QVector>

#include <algorithm>
#include <optional>

namespace snow_shot::presentation::ohos_selector_detail {

inline QVector<qint64> displayIdsForLookup(const QVector<CapturedDisplayModel>& displays,
                                           std::optional<qint64> defaultDisplayId) {
    QVector<qint64> displayIds;
    if (displays.isEmpty()) {
        if (defaultDisplayId)
            displayIds.push_back(*defaultDisplayId);
        return displayIds;
    }
    displayIds.reserve(displays.size());
    for (const CapturedDisplayModel& display : displays)
        displayIds.push_back(static_cast<qint64>(display.nativeDisplayId));
    return displayIds;
}

inline bool sameRect(const QRect& left, const QRect& right) {
    return !left.isEmpty() && !right.isEmpty() && qAbs(left.x() - right.x()) <= 2 &&
           qAbs(left.y() - right.y()) <= 2 && qAbs(left.width() - right.width()) <= 2 &&
           qAbs(left.height() - right.height()) <= 2;
}

inline QVector<QRect> withoutOwnWindows(const QVector<QRect>& candidates,
                                        const QVector<QRect>& own) {
    QVector<bool> used(own.size(), false);
    QVector<QRect> rects;
    rects.reserve(candidates.size());
    for (const QRect& candidate : candidates) {
        qsizetype matched = -1;
        for (qsizetype index = 0; index < own.size(); ++index) {
            if (!used.at(index) && sameRect(own.at(index), candidate)) {
                matched = index;
                break;
            }
        }
        if (matched >= 0) {
            used[matched] = true;
            continue;
        }
        rects.push_back(candidate);
    }
    return rects;
}

inline std::optional<QRect> windowAtPoint(const QPoint& point, const QVector<QRect>& candidates) {
    for (const QRect& candidate : candidates) {
        if (candidate.contains(point))
            return candidate;
    }
    return std::nullopt;
}

inline std::optional<QRect> displayAtPoint(const QPoint& point,
                                           const QVector<CapturedDisplayModel>& displays) {
    for (const CapturedDisplayModel& display : displays) {
        if (!display.physicalRect.isEmpty() && display.physicalRect.contains(point))
            return display.physicalRect;
    }
    for (const CapturedDisplayModel& display : displays) {
        if (!display.physicalRect.isEmpty())
            return display.physicalRect;
    }
    return std::nullopt;
}

inline QVector<QRect> subElementsAtPoint(const QPoint& point, const QRect& windowRect,
                                         const QVector<QRect>& regions) {
    QVector<QRect> hits;
    for (const QRect& region : regions) {
        if (region.isEmpty() || !region.contains(point))
            continue;
        const QRect clipped = region.intersected(windowRect);
        if (clipped.isEmpty() || !clipped.contains(point) || sameRect(clipped, windowRect))
            continue;
        hits.push_back(clipped);
    }
    std::stable_sort(hits.begin(), hits.end(), [](const QRect& a, const QRect& b) {
        const qint64 areaA = static_cast<qint64>(a.width()) * a.height();
        const qint64 areaB = static_cast<qint64>(b.width()) * b.height();
        return areaA < areaB;
    });
    QVector<QRect> path;
    path.reserve(hits.size() + 1);
    for (const QRect& hit : hits) {
        if (path.isEmpty() || !sameRect(path.last(), hit))
            path.push_back(hit);
    }
    if (!windowRect.isEmpty())
        path.push_back(windowRect);
    return path;
}

} // namespace snow_shot::presentation::ohos_selector_detail

#endif // SNOW_SHOT_PRESENTATION_SCREENSHOTSELECTOROHOS_H
