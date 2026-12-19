#include "screenshotselectorohos.h"

#include <cstdlib>
#include <iostream>

namespace {
using namespace snow_shot::presentation::ohos_selector_detail;

void require(bool condition, const char* message) {
    if (!condition) {
        std::cerr << message << '\n';
        std::exit(1);
    }
}

void zeroIsAValidDefaultDisplayId() {
    require(displayIdsForLookup({}, 0) == QVector<qint64>{0},
            "default display zero must still be enumerated");
}

void capturedDisplayZeroIsNotDiscarded() {
    CapturedDisplayModel display;
    display.nativeDisplayId = 0;
    require(displayIdsForLookup({display}, 7) == QVector<qint64>{0},
            "a captured display with native id zero must be enumerated");
}

void ownWindowsAreConsumedOnceInStackingOrder() {
    const QRect fullScreen(0, 0, 3120, 2080);
    const QRect toolbar(100, 100, 600, 80);
    const QRect browser(40, 60, 1200, 900);
    const auto filtered = withoutOwnWindows({fullScreen, fullScreen, toolbar, browser},
                                            {fullScreen, toolbar});
    require(filtered == QVector<QRect>({fullScreen, browser}),
            "only the overlay and toolbar instances may be removed, not a maximized app");
    const auto hit = windowAtPoint(QPoint(500, 500), filtered);
    require(hit == fullScreen, "the topmost remaining window under the pointer must be selected");
    require(windowAtPoint(QPoint(10, 10), {browser}) == std::nullopt,
            "a point outside every candidate must not produce a selection");
}

void independentSubwindowSurfaceIsSelectedBeforeItsParent() {
    // WindowManager's list is front-to-back. An independently surfaced dialog
    // or popup must be the hover target over its parent, while the exposed parent
    // remains selectable outside the subwindow bounds.
    const QRect parent(100, 100, 800, 600);
    const QRect popup(300, 250, 240, 180);
    const QVector<QRect> frontToBack{popup, parent};
    require(windowAtPoint(QPoint(320, 270), frontToBack) == popup,
            "the topmost independent subwindow must win within its bounds");
    require(windowAtPoint(QPoint(150, 150), frontToBack) == parent,
            "the parent window must remain selectable outside the subwindow");
}

void desktopDisplayFallbackAndSubElementHierarchy() {
    CapturedDisplayModel display;
    display.physicalRect = QRect(0, 0, 1920, 1080);
    require(displayAtPoint(QPoint(50, 50), {display}) == display.physicalRect,
            "empty desktop hover must fall back to the containing display");

    const QRect window(100, 100, 800, 600);
    const QRect outerBlock(150, 150, 400, 300);
    const QRect innerIcon(200, 200, 48, 48);
    const QRect unrelated(700, 500, 100, 100);
    const auto path =
        subElementsAtPoint(QPoint(220, 220), window, {outerBlock, innerIcon, unrelated});
    require(path == QVector<QRect>({innerIcon, outerBlock, window}),
            "sub-element path must be ordered from smallest hit element to enclosing window");
}
} // namespace

int main() {
    zeroIsAValidDefaultDisplayId();
    capturedDisplayZeroIsNotDiscarded();
    ownWindowsAreConsumedOnceInStackingOrder();
    independentSubwindowSurfaceIsSelectedBeforeItsParent();
    desktopDisplayFallbackAndSubElementHierarchy();
    std::cout << "OHOS selector tests passed\n";
    return 0;
}
