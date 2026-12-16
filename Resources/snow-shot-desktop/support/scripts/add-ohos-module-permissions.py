#!/usr/bin/env python3
"""Declare the screen-capture, clipboard, microphone, camera and network permissions in module.json.

QAbility requests ohos.permission.CUSTOM_SCREEN_CAPTURE, READ_PASTEBOARD, MICROPHONE and CAMERA at
runtime, and the native audio recorder requests ohos.permission.MICROPHONE when
recording a microphone track. Camera Kit needs CAMERA for webcam overlays.
QtNetwork needs INTERNET for translation requests. The Qt template leaves
requestPermissions empty, so capture fails with PermissionDenied and HTTPS
requests cannot resolve their hosts. GET_NETWORK_INFO lets the app inspect
connectivity before requests.
"""
import json
import os
from pathlib import Path
import sys
import zipfile

PERMISSIONS = (
    ('ohos.permission.CUSTOM_SCREEN_CAPTURE',
     'Capture the screen for screenshots and annotations'),
    ('ohos.permission.PRIVACY_WINDOW',
     'Exclude Snow Shot overlay and toolbar windows from screen captures'),
    ('ohos.permission.SET_WINDOW_TRANSPARENT',
     'Make the host window transparent while capturing the screen'),
    ('ohos.permission.MICROPHONE', 'Record microphone audio in screen recordings'),
    ('ohos.permission.CAMERA', 'Record webcam video overlays in screen recordings'),
    ('ohos.permission.READ_PASTEBOARD',
     'Read selected text from the clipboard for translation'),
    ('ohos.permission.INTERNET', 'Send text translation requests'),
    ('ohos.permission.GET_NETWORK_INFO', 'Check network availability for translation'),
    ('ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY',
     'Save screenshots to the Documents folder'),
    ('ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY',
     'Save recordings to the Download folder'),
)
MODULE_NAME = 'module.json'


def add_permission(hap):
    hap = Path(hap)
    with zipfile.ZipFile(hap) as source:
        manifest = json.loads(source.read(MODULE_NAME))
        module = manifest['module']
        permissions = module.setdefault('requestPermissions', [])
        for permission, reason in PERMISSIONS:
            if not any(item.get('name') == permission for item in permissions):
                permissions.append({
                    'name': permission,
                    'reason': reason,
                    'usedScene': {'abilities': ['QAbility'], 'when': 'inuse'},
                })
        data = json.dumps(manifest, ensure_ascii=False, separators=(',', ':')).encode()
        temporary = hap.with_suffix('.permissions.hap')
        try:
            with zipfile.ZipFile(temporary, 'w') as target:
                for info in source.infolist():
                    target.writestr(info, data if info.filename == MODULE_NAME else source.read(info))
            os.replace(temporary, hap)
        finally:
            temporary.unlink(missing_ok=True)


if __name__ == '__main__':
    add_permission(sys.argv[1])
