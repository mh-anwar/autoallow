#!/usr/bin/env python3
# Linux. Add "force-renderer-accessibility": true to ~/.vscode/argv.json, restart VS Code,
# then run: python3 autoclick.py   (needs python3-gi and gir1.2-atspi-2.0)
import re
import time

import gi

gi.require_version('Atspi', '2.0')
from gi.repository import Atspi, GLib

LABEL = re.compile(r'^(allow|continue|approve|accept)\b', re.I)
DIALOG = 'Chat Confirmation Dialog'


def vscode_apps():
    desktop = Atspi.get_desktop(0)
    for i in range(desktop.get_child_count()):
        app = desktop.get_child_at_index(i)
        if app and (app.get_name() or '').lower().startswith('code'):
            yield app


def press(button):
    if button.get_n_actions() > 0:
        button.do_action(0)  # a button's first action is "press"
        print(f'clicked "{button.get_name()}"', flush=True)


def scan(node):
    try:
        if node.get_role_name() == 'button' and LABEL.match(node.get_name() or ''):
            parent = node.get_parent()
            if parent and (parent.get_name() or '').startswith(DIALOG):
                press(node)
            return
        for i in range(node.get_child_count()):
            child = node.get_child_at_index(i)
            if child:
                scan(child)
    except GLib.Error:
        pass  # the UI changed while we were walking it


while True:
    for app in vscode_apps():
        scan(app)
    time.sleep(1)
