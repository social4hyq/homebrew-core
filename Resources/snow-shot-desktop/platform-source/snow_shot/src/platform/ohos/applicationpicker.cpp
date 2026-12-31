// SPDX-License-Identifier: GPL-3.0-or-later
#include "snow_shot/platform/applicationpicker.h"
#include "snow_shot/platform/applicationpath.h"

#include <QCoreApplication>
#include <QFileDialog>
#include <QFileInfo>
#include <utility>

namespace snow_shot::platform {
void chooseApplicationPath(QWidget* parent, std::function<void(QString)> completion) {
    auto* dialog = new QFileDialog(
        parent, QCoreApplication::translate("SpecificAppsSettings", "Add app"), QString(),
        QCoreApplication::translate("SpecificAppsSettings", "Applications (*.app)"));
    dialog->setFileMode(QFileDialog::ExistingFile);
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    QObject::connect(dialog, &QDialog::finished, dialog,
                     [dialog, completion = std::move(completion)](int result) {
                         completion(result == QDialog::Accepted ? dialog->selectedFiles().value(0)
                                                                : QString());
                     });
    dialog->open();
}

bool isSelectableApplication(const QString& path) {
    const QString normalized = normalizedApplicationPath(path);
    return !normalized.isEmpty() && QFileInfo(normalized).isFile();
}
} // namespace snow_shot::platform
