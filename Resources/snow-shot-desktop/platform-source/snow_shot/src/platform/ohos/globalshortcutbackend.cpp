#include "snow_shot/presentation/globalshortcutmanager.h"
#include "snow_shot/platform/ohos/userfileexportqueue.h"

#include "traystate_p.h"
#include "windowregistry_p.h"

#include <QCoreApplication>
#include <QPointer>
#include <QVariant>
#include <QDebug>
#include <QKeySequence>
#include <QMetaObject>
#include <QThread>
#include <QTimer>
#include <QWidget>
#include <node_api.h>
#include <multimodalinput/oh_key_code.h>
#include <window_manager/oh_window.h>
#include <cstring>
#include <functional>
#include <map>
#include <mutex>
#include <limits>
#include <optional>
#include <utility>
#include <vector>

namespace snow_shot::presentation {
namespace {
std::mutex callbackMutex;
std::map<QString, std::pair<int, GlobalShortcutBackend::ActivationHandler>> registeredShortcuts;
std::map<QString, int> rejectedShortcutErrors;
GlobalShortcutBackend::AvailabilityChangedHandler availabilityChangedHandler;

napi_value takePendingUserFileExports(napi_env env, napi_callback_info) {
    const auto pending = platform::ohos::sharedUserFileExportQueue().takePending();
    napi_value array = nullptr;
    if (napi_create_array_with_length(env, pending.size(), &array) != napi_ok)
        return nullptr;
    for (size_t index = 0; index < pending.size(); ++index) {
        const auto& request = pending[index];
        const QByteArray source = request.sourcePath.toUtf8();
        const QByteArray uri = request.uri.toUtf8();
        napi_value item = nullptr;
        napi_value id = nullptr;
        napi_value sourcePath = nullptr;
        napi_value targetUri = nullptr;
        if (napi_create_object(env, &item) != napi_ok ||
            napi_create_double(env, static_cast<double>(request.id), &id) != napi_ok ||
            napi_create_string_utf8(env, source.constData(), static_cast<size_t>(source.size()),
                                    &sourcePath) != napi_ok ||
            napi_create_string_utf8(env, uri.constData(), static_cast<size_t>(uri.size()),
                                    &targetUri) != napi_ok ||
            napi_set_named_property(env, item, "id", id) != napi_ok ||
            napi_set_named_property(env, item, "sourcePath", sourcePath) != napi_ok ||
            napi_set_named_property(env, item, "uri", targetUri) != napi_ok ||
            napi_set_element(env, array, index, item) != napi_ok)
            return nullptr;
    }
    return array;
}

napi_value completeUserFileExport(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 2)
        return nullptr;
    double rawId = 0;
    bool succeeded = false;
    if (napi_get_value_double(env, argv[0], &rawId) != napi_ok || rawId <= 0 ||
        rawId > static_cast<double>(std::numeric_limits<quint64>::max()) ||
        napi_get_value_bool(env, argv[1], &succeeded) != napi_ok)
        return nullptr;
    QString error;
    if (argc >= 3) {
        size_t length = 0;
        if (napi_get_value_string_utf8(env, argv[2], nullptr, 0, &length) == napi_ok) {
            std::vector<char> buffer(length + 1);
            if (napi_get_value_string_utf8(env, argv[2], buffer.data(), buffer.size(), &length) ==
                napi_ok)
                error = QString::fromUtf8(buffer.data(), static_cast<qsizetype>(length));
        }
    }
    const bool completed = platform::ohos::sharedUserFileExportQueue().complete(
        static_cast<quint64>(rawId), succeeded, std::move(error));
    napi_value result = nullptr;
    if (napi_get_boolean(env, completed, &result) != napi_ok)
        return nullptr;
    return result;
}

napi_value takePendingUserFileSavePickers(napi_env env, napi_callback_info) {
    const auto pending = platform::ohos::sharedUserFileSavePickerQueue().takePending();
    napi_value array = nullptr;
    if (napi_create_array_with_length(env, pending.size(), &array) != napi_ok)
        return nullptr;
    for (size_t index = 0; index < pending.size(); ++index) {
        const auto& request = pending[index];
        const QByteArray name = request.suggestedName.toUtf8();
        napi_value item = nullptr;
        napi_value id = nullptr;
        napi_value nameValue = nullptr;
        napi_value suffixes = nullptr;
        if (napi_create_object(env, &item) != napi_ok ||
            napi_create_double(env, static_cast<double>(request.id), &id) != napi_ok ||
            napi_create_string_utf8(env, name.constData(), static_cast<size_t>(name.size()),
                                    &nameValue) != napi_ok ||
            napi_create_array_with_length(env, request.suffixChoices.size(), &suffixes) != napi_ok)
            return nullptr;
        for (qsizetype suffixIndex = 0; suffixIndex < request.suffixChoices.size(); ++suffixIndex) {
            const QByteArray suffix = request.suffixChoices[suffixIndex].toUtf8();
            napi_value suffixValue = nullptr;
            if (napi_create_string_utf8(env, suffix.constData(), static_cast<size_t>(suffix.size()),
                                        &suffixValue) != napi_ok ||
                napi_set_element(env, suffixes, static_cast<uint32_t>(suffixIndex), suffixValue) !=
                    napi_ok)
                return nullptr;
        }
        if (napi_set_named_property(env, item, "id", id) != napi_ok ||
            napi_set_named_property(env, item, "suggestedName", nameValue) != napi_ok ||
            napi_set_named_property(env, item, "suffixChoices", suffixes) != napi_ok ||
            napi_set_element(env, array, index, item) != napi_ok)
            return nullptr;
    }
    return array;
}

napi_value completeUserFileSavePicker(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value argv[4] = {nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 3)
        return nullptr;
    double rawId = 0;
    int32_t suffixIndex = -1;
    QString uri;
    QString error;
    if (napi_get_value_double(env, argv[0], &rawId) != napi_ok || rawId <= 0 ||
        napi_get_value_int32(env, argv[2], &suffixIndex) != napi_ok)
        return nullptr;
    size_t uriLength = 0;
    if (napi_get_value_string_utf8(env, argv[1], nullptr, 0, &uriLength) != napi_ok)
        return nullptr;
    std::vector<char> uriBuffer(uriLength + 1);
    if (napi_get_value_string_utf8(env, argv[1], uriBuffer.data(), uriBuffer.size(), &uriLength) !=
        napi_ok)
        return nullptr;
    uri = QString::fromUtf8(uriBuffer.data(), static_cast<qsizetype>(uriLength));
    if (argc >= 4) {
        size_t errorLength = 0;
        if (napi_get_value_string_utf8(env, argv[3], nullptr, 0, &errorLength) == napi_ok) {
            std::vector<char> errorBuffer(errorLength + 1);
            if (napi_get_value_string_utf8(env, argv[3], errorBuffer.data(), errorBuffer.size(),
                                           &errorLength) == napi_ok)
                error = QString::fromUtf8(errorBuffer.data(), static_cast<qsizetype>(errorLength));
        }
    }
    const bool completed = platform::ohos::sharedUserFileSavePickerQueue().complete(
        static_cast<quint64>(rawId), std::move(uri), suffixIndex, std::move(error));
    napi_value result = nullptr;
    if (napi_get_boolean(env, completed, &result) != napi_ok)
        return nullptr;
    return result;
}

std::optional<int32_t> nativeKey(Qt::Key key) {
    if (key >= Qt::Key_A && key <= Qt::Key_Z)
        return KEYCODE_A + static_cast<int>(key) - static_cast<int>(Qt::Key_A);
    if (key >= Qt::Key_0 && key <= Qt::Key_9)
        return KEYCODE_0 + static_cast<int>(key) - static_cast<int>(Qt::Key_0);
    if (key >= Qt::Key_F1 && key <= Qt::Key_F12)
        return KEYCODE_F1 + static_cast<int>(key) - static_cast<int>(Qt::Key_F1);
    switch (key) {
    case Qt::Key_Space:
        return KEYCODE_SPACE;
    case Qt::Key_Return:
    case Qt::Key_Enter:
        return KEYCODE_ENTER;
    case Qt::Key_Escape:
        return KEYCODE_ESCAPE;
    case Qt::Key_Tab:
        return KEYCODE_TAB;
    case Qt::Key_Backspace:
        return KEYCODE_DEL;
    case Qt::Key_Delete:
        return KEYCODE_FORWARD_DEL;
    case Qt::Key_Left:
        return KEYCODE_DPAD_LEFT;
    case Qt::Key_Right:
        return KEYCODE_DPAD_RIGHT;
    case Qt::Key_Up:
        return KEYCODE_DPAD_UP;
    case Qt::Key_Down:
        return KEYCODE_DPAD_DOWN;
    case Qt::Key_Home:
        return KEYCODE_MOVE_HOME;
    case Qt::Key_End:
        return KEYCODE_MOVE_END;
    case Qt::Key_PageUp:
        return KEYCODE_PAGE_UP;
    case Qt::Key_PageDown:
        return KEYCODE_PAGE_DOWN;
    case Qt::Key_Comma:
        return KEYCODE_COMMA;
    case Qt::Key_Period:
        return KEYCODE_PERIOD;
    case Qt::Key_Minus:
        return KEYCODE_MINUS;
    case Qt::Key_Equal:
        return KEYCODE_EQUALS;
    case Qt::Key_BracketLeft:
        return KEYCODE_LEFT_BRACKET;
    case Qt::Key_BracketRight:
        return KEYCODE_RIGHT_BRACKET;
    case Qt::Key_Backslash:
        return KEYCODE_BACKSLASH;
    case Qt::Key_Semicolon:
        return KEYCODE_SEMICOLON;
    case Qt::Key_Apostrophe:
        return KEYCODE_APOSTROPHE;
    case Qt::Key_Slash:
        return KEYCODE_SLASH;
    case Qt::Key_QuoteLeft:
        return KEYCODE_GRAVE;
    default:
        return std::nullopt;
    }
}

struct NativeBinding {
    int32_t key;
    std::vector<int32_t> modifiers;
};
std::optional<NativeBinding> parse(const shortcuts::ShortcutBinding& binding) {
    const QKeySequence sequence(binding.portableText);
    if (sequence.count() != 1)
        return std::nullopt;
    const QKeyCombination combo = sequence[0];
    const auto key = nativeKey(combo.key());
    if (!key)
        return std::nullopt;
    NativeBinding result{*key, {}};
    const auto modifiers = combo.keyboardModifiers();
    if (modifiers.testFlag(Qt::ControlModifier))
        result.modifiers.push_back(KEYCODE_CTRL_LEFT);
    if (modifiers.testFlag(Qt::AltModifier))
        result.modifiers.push_back(KEYCODE_ALT_LEFT);
    if (modifiers.testFlag(Qt::ShiftModifier))
        result.modifiers.push_back(KEYCODE_SHIFT_LEFT);
    if (modifiers.testFlag(Qt::MetaModifier) || result.modifiers.empty() ||
        result.modifiers.size() > 2)
        return std::nullopt;
    return result;
}

std::optional<NativeBinding> parsePortableTextForArkTs(const QString& portableText) {
    const auto parts = portableText.split(u'+', Qt::SkipEmptyParts);
    if (parts.size() < 2 || parts.size() > 3)
        return std::nullopt;

    Qt::KeyboardModifiers modifiers;
    for (qsizetype index = 0; index < parts.size() - 1; ++index) {
        const QString token = parts[index].trimmed().toLower();
        if (token == QStringLiteral("ctrl") || token == QStringLiteral("control")) {
            if (modifiers.testFlag(Qt::ControlModifier))
                return std::nullopt;
            modifiers |= Qt::ControlModifier;
        } else if (token == QStringLiteral("alt")) {
            if (modifiers.testFlag(Qt::AltModifier))
                return std::nullopt;
            modifiers |= Qt::AltModifier;
        } else if (token == QStringLiteral("shift")) {
            if (modifiers.testFlag(Qt::ShiftModifier))
                return std::nullopt;
            modifiers |= Qt::ShiftModifier;
        } else {
            return std::nullopt;
        }
    }

    const QString token = parts.back().trimmed();
    Qt::Key key = Qt::Key_unknown;
    if (token.size() == 1 && token.front().isLetter()) {
        const QChar upper = token.front().toUpper();
        if (upper >= u'A' && upper <= u'Z')
            key = static_cast<Qt::Key>(upper.unicode());
    } else if (token.size() == 1 && token.front().isDigit()) {
        key = static_cast<Qt::Key>(token.front().unicode());
    } else {
        const QString upper = token.toUpper();
        if (upper.size() >= 2 && upper.front() == u'F') {
            bool ok = false;
            const int number = upper.mid(1).toInt(&ok);
            if (ok && number >= 1 && number <= 12)
                key = static_cast<Qt::Key>(static_cast<int>(Qt::Key_F1) + number - 1);
        }
        if (key == Qt::Key_unknown) {
            const QString normalized = token.toLower();
            if (normalized == QStringLiteral("space"))
                key = Qt::Key_Space;
            else if (normalized == QStringLiteral("return"))
                key = Qt::Key_Return;
            else if (normalized == QStringLiteral("enter"))
                key = Qt::Key_Enter;
            else if (normalized == QStringLiteral("esc") || normalized == QStringLiteral("escape"))
                key = Qt::Key_Escape;
            else if (normalized == QStringLiteral("tab"))
                key = Qt::Key_Tab;
            else if (normalized == QStringLiteral("backspace"))
                key = Qt::Key_Backspace;
            else if (normalized == QStringLiteral("delete") || normalized == QStringLiteral("del"))
                key = Qt::Key_Delete;
            else if (normalized == QStringLiteral("left"))
                key = Qt::Key_Left;
            else if (normalized == QStringLiteral("right"))
                key = Qt::Key_Right;
            else if (normalized == QStringLiteral("up"))
                key = Qt::Key_Up;
            else if (normalized == QStringLiteral("down"))
                key = Qt::Key_Down;
            else if (normalized == QStringLiteral("home"))
                key = Qt::Key_Home;
            else if (normalized == QStringLiteral("end"))
                key = Qt::Key_End;
            else if (normalized == QStringLiteral("pgup") || normalized == QStringLiteral("pageup"))
                key = Qt::Key_PageUp;
            else if (normalized == QStringLiteral("pgdown") ||
                     normalized == QStringLiteral("pagedown"))
                key = Qt::Key_PageDown;
            else if (normalized == QStringLiteral("comma") || token == QStringLiteral(","))
                key = Qt::Key_Comma;
            else if (normalized == QStringLiteral("period") || token == QStringLiteral("."))
                key = Qt::Key_Period;
            else if (normalized == QStringLiteral("minus") || token == QStringLiteral("-"))
                key = Qt::Key_Minus;
            else if (normalized == QStringLiteral("equal") || token == QStringLiteral("="))
                key = Qt::Key_Equal;
            else if (normalized == QStringLiteral("bracketleft") || token == QStringLiteral("["))
                key = Qt::Key_BracketLeft;
            else if (normalized == QStringLiteral("bracketright") || token == QStringLiteral("]"))
                key = Qt::Key_BracketRight;
            else if (normalized == QStringLiteral("backslash") || token == QStringLiteral("\\"))
                key = Qt::Key_Backslash;
            else if (normalized == QStringLiteral("semicolon") || token == QStringLiteral(";"))
                key = Qt::Key_Semicolon;
            else if (normalized == QStringLiteral("apostrophe") || token == QStringLiteral("'"))
                key = Qt::Key_Apostrophe;
            else if (normalized == QStringLiteral("slash") || token == QStringLiteral("/"))
                key = Qt::Key_Slash;
            else if (normalized == QStringLiteral("quoteleft") || token == QStringLiteral("`"))
                key = Qt::Key_QuoteLeft;
        }
    }

    const auto finalKey = nativeKey(key);
    if (!finalKey)
        return std::nullopt;
    NativeBinding result{*finalKey, {}};
    if (modifiers.testFlag(Qt::ControlModifier))
        result.modifiers.push_back(KEYCODE_CTRL_LEFT);
    if (modifiers.testFlag(Qt::AltModifier))
        result.modifiers.push_back(KEYCODE_ALT_LEFT);
    if (modifiers.testFlag(Qt::ShiftModifier))
        result.modifiers.push_back(KEYCODE_SHIFT_LEFT);
    if (result.modifiers.empty() || result.modifiers.size() > 2)
        return std::nullopt;
    return result;
}

napi_value parseShortcutForArkTs(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1)
        return nullptr;
    size_t length = 0;
    if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) != napi_ok || length == 0)
        return nullptr;
    std::vector<char> buffer(length + 1);
    if (napi_get_value_string_utf8(env, argv[0], buffer.data(), buffer.size(), &length) != napi_ok)
        return nullptr;
    const QString portableText = QString::fromUtf8(buffer.data(), static_cast<qsizetype>(length));
    const auto native = parsePortableTextForArkTs(portableText);
    if (!native)
        return nullptr;

    napi_value item = nullptr;
    napi_value text = nullptr;
    napi_value preKeys = nullptr;
    napi_value finalKey = nullptr;
    napi_create_object(env, &item);
    const QByteArray utf8 = portableText.toUtf8();
    napi_create_string_utf8(env, utf8.constData(), static_cast<size_t>(utf8.size()), &text);
    napi_create_array_with_length(env, native->modifiers.size(), &preKeys);
    for (size_t index = 0; index < native->modifiers.size(); ++index) {
        napi_value key = nullptr;
        napi_create_int32(env, native->modifiers[index], &key);
        napi_set_element(env, preKeys, index, key);
    }
    napi_create_int32(env, native->key, &finalKey);
    napi_set_named_property(env, item, "portableText", text);
    napi_set_named_property(env, item, "preKeys", preKeys);
    napi_set_named_property(env, item, "finalKey", finalKey);
    return item;
}

napi_value rejectHotkeyRegistration(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 2)
        return nullptr;
    size_t length = 0;
    if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) != napi_ok || length == 0)
        return nullptr;
    std::vector<char> buffer(length + 1);
    if (napi_get_value_string_utf8(env, argv[0], buffer.data(), buffer.size(), &length) != napi_ok)
        return nullptr;
    int32_t errorCode = 0;
    if (napi_get_value_int32(env, argv[1], &errorCode) != napi_ok)
        return nullptr;
    const QString portableText = QString::fromUtf8(buffer.data(), static_cast<qsizetype>(length));
    int registrationId = 0;
    {
        const std::lock_guard lock(callbackMutex);
        rejectedShortcutErrors.insert_or_assign(portableText, errorCode);
        const auto found = registeredShortcuts.find(portableText);
        if (found != registeredShortcuts.end())
            registrationId = found->second.first;
    }
    auto* app = QCoreApplication::instance();
    if (registrationId != 0 && app != nullptr) {
        QMetaObject::invokeMethod(
            app,
            [registrationId] {
                GlobalShortcutBackend::AvailabilityChangedHandler handler;
                {
                    const std::lock_guard lock(callbackMutex);
                    handler = availabilityChangedHandler;
                }
                if (handler)
                    handler({registrationId});
            },
            Qt::QueuedConnection);
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    return undefined;
}

napi_value getRegisteredHotkeys(napi_env env, napi_callback_info) {
    std::vector<std::pair<QString, NativeBinding>> registrations;
    {
        const std::lock_guard lock(callbackMutex);
        registrations.reserve(registeredShortcuts.size());
        for (const auto& [text, registration] : registeredShortcuts) {
            Q_UNUSED(registration);
            if (const auto native = parse(shortcuts::ShortcutBinding(text)))
                registrations.emplace_back(text, *native);
        }
    }
    napi_value array = nullptr;
    if (napi_create_array_with_length(env, registrations.size(), &array) != napi_ok)
        return nullptr;
    for (size_t index = 0; index < registrations.size(); ++index) {
        napi_value item = nullptr;
        napi_value text = nullptr;
        napi_value preKeys = nullptr;
        napi_value finalKey = nullptr;
        napi_create_object(env, &item);
        const auto& [portableText, native] = registrations[index];
        const QByteArray utf8 = portableText.toUtf8();
        napi_create_string_utf8(env, utf8.constData(), static_cast<size_t>(utf8.size()), &text);
        napi_create_array_with_length(env, native.modifiers.size(), &preKeys);
        for (size_t keyIndex = 0; keyIndex < native.modifiers.size(); ++keyIndex) {
            napi_value key = nullptr;
            napi_create_int32(env, native.modifiers[keyIndex], &key);
            napi_set_element(env, preKeys, keyIndex, key);
        }
        napi_create_int32(env, native.key, &finalKey);
        napi_set_named_property(env, item, "portableText", text);
        napi_set_named_property(env, item, "preKeys", preKeys);
        napi_set_named_property(env, item, "finalKey", finalKey);
        napi_set_element(env, array, index, item);
    }
    return array;
}

napi_value registerNativeWindow(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    int32_t id = 0;
    bool present = false;
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 2 ||
        napi_get_value_int32(env, argv[0], &id) != napi_ok || id <= 0 ||
        napi_get_value_bool(env, argv[1], &present) != napi_ok) {
        napi_throw_type_error(env, nullptr, "registerNativeWindow expects a positive id and boolean");
        return nullptr;
    }
    platform::ohos::registerOwnedWindow(id, present);
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value setFocusedWindowForCapture(napi_env env, napi_callback_info info) {
    size_t argc = 6;
    napi_value argv[6] = {nullptr, nullptr, nullptr, nullptr, nullptr, nullptr};
    int32_t windowId = 0;
    int32_t x = 0;
    int32_t y = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    int64_t displayId = 0;
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 6 ||
        napi_get_value_int32(env, argv[0], &windowId) != napi_ok ||
        napi_get_value_int32(env, argv[1], &x) != napi_ok ||
        napi_get_value_int32(env, argv[2], &y) != napi_ok ||
        napi_get_value_uint32(env, argv[3], &width) != napi_ok ||
        napi_get_value_uint32(env, argv[4], &height) != napi_ok ||
        napi_get_value_int64(env, argv[5], &displayId) != napi_ok) {
        napi_throw_type_error(
            env, nullptr,
            "setFocusedWindowForCapture expects windowId, x, y, width, height and displayId");
        return nullptr;
    }
    platform::ohos::registerFocusedWindowForCapture(
        windowId, x, y, width, height,
        displayId > 0 ? static_cast<uint64_t>(displayId) : 0);
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value getTrayEnabled(napi_env env, napi_callback_info) {
    napi_value result = nullptr;
    napi_get_boolean(env, platform::ohos::trayEnabled.load(), &result);
    return result;
}

napi_value getTrayState(napi_env env, napi_callback_info) {
    const auto snapshot = platform::ohos::readOhosTraySnapshot();
    napi_value obj = nullptr;
    napi_create_object(env, &obj);

    napi_value enabled = nullptr;
    napi_get_boolean(env, platform::ohos::trayEnabled.load(), &enabled);
    napi_set_named_property(env, obj, "enabled", enabled);

    const QByteArray leftBytes = snapshot.leftClickAction.toUtf8();
    napi_value leftVal = nullptr;
    napi_create_string_utf8(env, leftBytes.constData(), leftBytes.size(), &leftVal);
    napi_set_named_property(env, obj, "leftClickAction", leftVal);

    const QByteArray midBytes = snapshot.middleClickAction.toUtf8();
    napi_value midVal = nullptr;
    napi_create_string_utf8(env, midBytes.constData(), midBytes.size(), &midVal);
    napi_set_named_property(env, obj, "middleClickAction", midVal);

    napi_value menuVer = nullptr;
    napi_create_int64(env, static_cast<int64_t>(snapshot.menuVersion), &menuVer);
    napi_set_named_property(env, obj, "menuVersion", menuVer);

    napi_value iconVer = nullptr;
    napi_create_int64(env, static_cast<int64_t>(snapshot.iconVersion), &iconVer);
    napi_set_named_property(env, obj, "iconVersion", iconVer);
    return obj;
}

napi_value getTrayMenu(napi_env env, napi_callback_info) {
    const auto snapshot = platform::ohos::readOhosTraySnapshot();
    napi_value groupsArray = nullptr;
    napi_create_array_with_length(env, static_cast<size_t>(snapshot.menuGroups.size()), &groupsArray);
    for (qsizetype g = 0; g < snapshot.menuGroups.size(); ++g) {
        const auto& group = snapshot.menuGroups.at(g);
        napi_value groupArray = nullptr;
        napi_create_array_with_length(env, static_cast<size_t>(group.size()), &groupArray);
        for (qsizetype i = 0; i < group.size(); ++i) {
            const auto& item = group.at(i);
            napi_value entry = nullptr;
            napi_create_object(env, &entry);
            const QByteArray codeBytes = item.menuCode.toUtf8();
            const QByteArray titleBytes = item.title.toUtf8();
            napi_value codeVal = nullptr;
            napi_value titleVal = nullptr;
            napi_value fgVal = nullptr;
            napi_value capVal = nullptr;
            napi_create_string_utf8(env, codeBytes.constData(), codeBytes.size(), &codeVal);
            napi_create_string_utf8(env, titleBytes.constData(), titleBytes.size(), &titleVal);
            napi_get_boolean(env, item.needsForeground, &fgVal);
            napi_get_boolean(env, item.isCapture, &capVal);
            napi_set_named_property(env, entry, "menuCode", codeVal);
            napi_set_named_property(env, entry, "title", titleVal);
            napi_set_named_property(env, entry, "needsForeground", fgVal);
            napi_set_named_property(env, entry, "isCapture", capVal);
            napi_set_element(env, groupArray, static_cast<uint32_t>(i), entry);
        }
        napi_set_element(env, groupsArray, static_cast<uint32_t>(g), groupArray);
    }
    return groupsArray;
}

napi_value getTrayIconPng(napi_env env, napi_callback_info) {
    const auto snapshot = platform::ohos::readOhosTraySnapshot();
    if (snapshot.iconPngBytes.isEmpty()) {
        napi_value undef = nullptr;
        napi_get_undefined(env, &undef);
        return undef;
    }
    void* data = nullptr;
    napi_value buffer = nullptr;
    if (napi_create_arraybuffer(env, static_cast<size_t>(snapshot.iconPngBytes.size()), &data,
                                &buffer) != napi_ok ||
        data == nullptr) {
        napi_value undef = nullptr;
        napi_get_undefined(env, &undef);
        return undef;
    }
    std::memcpy(data, snapshot.iconPngBytes.constData(),
                static_cast<size_t>(snapshot.iconPngBytes.size()));
    return buffer;
}

void runTrayCaptureAfterHide(QCoreApplication* app, int32_t windowId,
                             std::function<void()> action, int retries = 30) {
    if (!app->property("snowOhosTrayHidden").toBool())
        return;

    bool shown = false;
    if (windowId > 0 && OH_WindowManager_IsWindowShown(windowId, &shown) == 0 && shown) {
        if (retries == 0) {
            qWarning() << "SNOW_OHOS_TRAY_CAPTURE_WINDOW_STILL_SHOWN";
            app->setProperty("snowOhosTrayHidden", false);
            return;
        }
        QTimer::singleShot(16, app, [app, windowId, action = std::move(action), retries]() mutable {
            runTrayCaptureAfterHide(app, windowId, std::move(action), retries - 1);
        });
        return;
    }

    // The native visibility change can precede the compositor's next frame.
    QTimer::singleShot(300, app, [app, action = std::move(action)] {
        if (app->property("snowOhosTrayHidden").toBool())
            action();
    });
}

void dispatchTrayAction(QCoreApplication* app, bool capture, std::function<void()> action) {
    if (!capture) {
        action();
        return;
    }
    const auto object = app->property("snowOhosMainWindow").value<QPointer<QObject>>();
    auto* window = qobject_cast<QWidget*>(object.data());
    app->setProperty("snowOhosTrayHidden", true);
    if (window != nullptr) {
        QMetaObject::invokeMethod(window, "setOhosCaptureHidden", Qt::DirectConnection,
                                  Q_ARG(bool, true));
    }
    runTrayCaptureAfterHide(app, 0, std::move(action));
}

napi_value activateTrayClick(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    QString clickType = QStringLiteral("leftClick");
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) == napi_ok && argc >= 1) {
        size_t length = 0;
        if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) == napi_ok && length > 0) {
            std::vector<char> buffer(length + 1);
            if (napi_get_value_string_utf8(env, argv[0], buffer.data(), buffer.size(), &length) ==
                napi_ok) {
                clickType = QString::fromUtf8(buffer.data(), static_cast<qsizetype>(length));
            }
        }
    }
    bool capture = false;
    if (argc > 1 && argv[1] != nullptr)
        napi_get_value_bool(env, argv[1], &capture);
    if (auto* app = QCoreApplication::instance()) {
        QMetaObject::invokeMethod(
            app,
            [app, clickType, capture] {
                dispatchTrayAction(app, capture, [clickType] {
                    if (const auto controller = platform::ohos::ohosTrayController()) {
                        QMetaObject::invokeMethod(controller.data(), "triggerOhosClick",
                                                  Qt::DirectConnection, Q_ARG(QString, clickType));
                    }
                });
            },
            Qt::QueuedConnection);
    }
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value activateTrayMenu(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1)
        return nullptr;
    size_t length = 0;
    if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) != napi_ok || length == 0)
        return nullptr;
    std::vector<char> buffer(length + 1);
    if (napi_get_value_string_utf8(env, argv[0], buffer.data(), buffer.size(), &length) != napi_ok)
        return nullptr;
    const QString menuCode = QString::fromUtf8(buffer.data(), static_cast<qsizetype>(length));
    bool capture = false;
    if (argc > 1 && argv[1] != nullptr)
        napi_get_value_bool(env, argv[1], &capture);
    if (auto* app = QCoreApplication::instance()) {
        QMetaObject::invokeMethod(
            app,
            [app, menuCode, capture] {
                dispatchTrayAction(app, capture, [menuCode] {
                    if (const auto controller = platform::ohos::ohosTrayController()) {
                        QMetaObject::invokeMethod(controller.data(), "triggerOhosMenuAction",
                                                  Qt::DirectConnection, Q_ARG(QString, menuCode));
                    }
                });
            },
            Qt::QueuedConnection);
    }
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value setTrayAvailable(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    bool available = false;
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, argv[0], &available) != napi_ok) {
        napi_throw_type_error(env, nullptr, "setTrayAvailable expects a boolean");
        return nullptr;
    }
    platform::ohos::trayAvailable.store(available);
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value quitFromTray(napi_env env, napi_callback_info) {
    if (auto* app = QCoreApplication::instance())
        QMetaObject::invokeMethod(app, [] { QCoreApplication::quit(); }, Qt::QueuedConnection);
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value restoreMainWindow(napi_env env, napi_callback_info) {
    if (auto* app = QCoreApplication::instance()) {
        QMetaObject::invokeMethod(app, [app] {
            const auto window = app->property("snowOhosMainWindow").value<QPointer<QObject>>();
            if (window) {
                app->setProperty("snowOhosTrayHidden", false);
                QMetaObject::invokeMethod(window.data(), "showAndActivate", Qt::DirectConnection);
            }
        }, Qt::QueuedConnection);
    }
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value setMainWindowCaptureHidden(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    bool hidden = false;
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, argv[0], &hidden) != napi_ok) {
        napi_throw_type_error(env, nullptr, "setMainWindowCaptureHidden expects a boolean");
        return nullptr;
    }
    if (auto* app = QCoreApplication::instance()) {
        const auto apply = [app, hidden] {
            const auto window = app->property("snowOhosMainWindow").value<QPointer<QObject>>();
            if (window) {
                QMetaObject::invokeMethod(window.data(), "setOhosCaptureHidden",
                                          Qt::DirectConnection, Q_ARG(bool, hidden));
            }
        };
        const Qt::ConnectionType connection = QThread::currentThread() == app->thread()
                                                  ? Qt::DirectConnection
                                                  : Qt::QueuedConnection;
        if (!QMetaObject::invokeMethod(app, apply, connection))
            qWarning() << "SNOW_OHOS_CAPTURE_HIDE_DISPATCH_FAILED";
    }
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value hideMainWindowForHotkey(napi_env env, napi_callback_info) {
    if (auto* app = QCoreApplication::instance()) {
        const auto hideWindow = [app] {
            if (!app->property("snowOhosTrayHidden").toBool())
                return;
            const auto window = app->property("snowOhosMainWindow").value<QPointer<QObject>>();
            if (window)
                QMetaObject::invokeMethod(window.data(), "hide", Qt::DirectConnection);
        };
        const Qt::ConnectionType connection = QThread::currentThread() == app->thread()
                                                  ? Qt::DirectConnection
                                                  : Qt::QueuedConnection;
        if (!QMetaObject::invokeMethod(app, hideWindow, connection))
            qWarning() << "SNOW_OHOS_HOTKEY_HIDE_DISPATCH_FAILED";
    }
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

napi_value activateRegisteredHotkey(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc != 1)
        return nullptr;
    size_t length = 0;
    if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &length) != napi_ok || length == 0)
        return nullptr;
    std::vector<char> buffer(length + 1);
    if (napi_get_value_string_utf8(env, argv[0], buffer.data(), buffer.size(), &length) != napi_ok)
        return nullptr;
    const QString shortcut = QString::fromUtf8(buffer.data(), static_cast<qsizetype>(length));
    GlobalShortcutBackend::ActivationHandler handler;
    int id = 0;
    {
        const std::lock_guard lock(callbackMutex);
        const auto it = registeredShortcuts.find(shortcut);
        if (it != registeredShortcuts.end()) {
            id = it->second.first;
            handler = it->second.second;
        }
    }
    auto* app = QCoreApplication::instance();
    if (app != nullptr && handler) {
        const bool queued = QMetaObject::invokeMethod(
            app, [handler = std::move(handler), id] { handler(id); }, Qt::QueuedConnection);
        if (!queued)
            qWarning() << "Failed to queue OHOS shortcut activation" << shortcut;
    } else {
        qWarning() << "SNOW_OHOS_HOTKEY_UNREGISTERED" << shortcut << "app" << (app != nullptr)
                   << "handler" << static_cast<bool>(handler);
    }
    napi_value undefined = nullptr;
    napi_get_undefined(env, &undefined);
    return undefined;
}

napi_value takePendingNotifications(napi_env env, napi_callback_info) {
    const auto items = platform::ohos::takePendingOhosNotifications();
    napi_value array = nullptr;
    napi_create_array_with_length(env, static_cast<size_t>(items.size()), &array);
    for (qsizetype i = 0; i < items.size(); ++i) {
        const auto& item = items.at(i);
        napi_value obj = nullptr;
        napi_create_object(env, &obj);
        napi_value idVal = nullptr;
        napi_value titleVal = nullptr;
        napi_value bodyVal = nullptr;
        napi_value sevVal = nullptr;
        const QByteArray titleBytes = item.title.toUtf8();
        const QByteArray bodyBytes = item.body.toUtf8();
        const QByteArray sevBytes = item.severity.toUtf8();
        napi_create_int32(env, item.id, &idVal);
        napi_create_string_utf8(env, titleBytes.constData(), titleBytes.size(), &titleVal);
        napi_create_string_utf8(env, bodyBytes.constData(), bodyBytes.size(), &bodyVal);
        napi_create_string_utf8(env, sevBytes.constData(), sevBytes.size(), &sevVal);
        napi_set_named_property(env, obj, "id", idVal);
        napi_set_named_property(env, obj, "title", titleVal);
        napi_set_named_property(env, obj, "body", bodyVal);
        napi_set_named_property(env, obj, "severity", sevVal);
        napi_set_element(env, array, static_cast<uint32_t>(i), obj);
    }
    return array;
}

napi_value initializeNativeHotkeys(napi_env env, napi_value exports) {
    napi_property_descriptor properties[] = {
        {"getRegisteredHotkeys", nullptr, getRegisteredHotkeys, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"registerNativeWindow", nullptr, registerNativeWindow, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setFocusedWindowForCapture", nullptr, setFocusedWindowForCapture, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"getTrayEnabled", nullptr, getTrayEnabled, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getTrayState", nullptr, getTrayState, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getTrayMenu", nullptr, getTrayMenu, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"getTrayIconPng", nullptr, getTrayIconPng, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"activateTrayClick", nullptr, activateTrayClick, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"activateTrayMenu", nullptr, activateTrayMenu, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"takePendingNotifications", nullptr, takePendingNotifications, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setTrayAvailable", nullptr, setTrayAvailable, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"quitFromTray", nullptr, quitFromTray, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"restoreMainWindow", nullptr, restoreMainWindow, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setMainWindowCaptureHidden", nullptr, setMainWindowCaptureHidden, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hideMainWindowForHotkey", nullptr, hideMainWindowForHotkey, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"activateHotkey", nullptr, activateRegisteredHotkey, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"parseShortcut", nullptr, parseShortcutForArkTs, nullptr, nullptr, nullptr, napi_default,
         nullptr},
        {"rejectHotkeyRegistration", nullptr, rejectHotkeyRegistration, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"takePendingUserFileExports", nullptr, takePendingUserFileExports, nullptr, nullptr,
         nullptr, napi_default, nullptr},
        {"completeUserFileExport", nullptr, completeUserFileExport, nullptr, nullptr, nullptr,
         napi_default, nullptr},
        {"takePendingUserFileSavePickers", nullptr, takePendingUserFileSavePickers, nullptr,
         nullptr, nullptr, napi_default, nullptr},
        {"completeUserFileSavePicker", nullptr, completeUserFileSavePicker, nullptr, nullptr,
         nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, std::size(properties), properties);
    return exports;
}

NAPI_MODULE(snow_shot, initializeNativeHotkeys)

GlobalShortcutValidationResult ohosValidation(const shortcuts::ShortcutBinding& binding,
                                          bool supported) {
    return {binding.portableText, supported,
            supported ? GlobalShortcutFailureReason::None
                      : GlobalShortcutFailureReason::InvalidShortcut,
            binding};
}

class OhosGlobalShortcutBackend final : public GlobalShortcutBackend {
  public:
    void setActivationHandler(ActivationHandler handler) override {
        handler_ = std::move(handler);
    }
    void setAvailabilityChangedHandler(AvailabilityChangedHandler handler) override {
        const std::lock_guard lock(callbackMutex);
        availabilityChangedHandler = std::move(handler);
    }
    void refreshAvailability() override {
        AvailabilityChangedHandler handler;
        {
            const std::lock_guard lock(callbackMutex);
            rejectedShortcutErrors.clear();
            handler = availabilityChangedHandler;
        }
        if (handler)
            handler({});
    }
    GlobalShortcutValidationResult
    validateShortcut(const shortcuts::ShortcutBinding& binding) const override {
        return ohosValidation(binding, parse(binding).has_value());
    }
    GlobalShortcutBackendResult
    registerShortcut(int id, const shortcuts::ShortcutBinding& binding) override {
        if (!parse(binding))
            return {false, GlobalShortcutFailureReason::InvalidShortcut, 0};
        if (shortcutTexts_.contains(id))
            unregisterShortcut(id);
        {
            const std::lock_guard lock(callbackMutex);
            const auto rejected = rejectedShortcutErrors.find(binding.portableText);
            if (rejected != rejectedShortcutErrors.end()) {
                const bool occupied = rejected->second == 4200002 || rejected->second == 4200003;
                return {false,
                        occupied ? GlobalShortcutFailureReason::AlreadyInUse
                                 : GlobalShortcutFailureReason::SystemError,
                        static_cast<qint64>(rejected->second)};
            }
        }
        shortcutTexts_.insert_or_assign(id, binding.portableText);
        {
            const std::lock_guard lock(callbackMutex);
            registeredShortcuts.insert_or_assign(binding.portableText,
                                                 std::make_pair(id, handler_));
        }
        // OH_Input_AddHotkeyMonitor reports success but does not deliver the
        // callback on this device. ArkTS InputKit owns the OS subscription;
        // this backend tracks logical registrations and dispatches NAPI events.
        return {true, GlobalShortcutFailureReason::None, 0};
    }
    void unregisterShortcut(int id) override {
        const auto text = shortcutTexts_.find(id);
        if (text != shortcutTexts_.end()) {
            const std::lock_guard lock(callbackMutex);
            const auto registered = registeredShortcuts.find(text->second);
            if (registered != registeredShortcuts.end() && registered->second.first == id)
                registeredShortcuts.erase(registered);
            shortcutTexts_.erase(text);
        }
    }

  private:
    ActivationHandler handler_;
    std::map<int, QString> shortcutTexts_;
};
} // namespace

std::unique_ptr<GlobalShortcutBackend> createOhosGlobalShortcutBackend() {
    return std::make_unique<OhosGlobalShortcutBackend>();
}
} // namespace snow_shot::presentation
