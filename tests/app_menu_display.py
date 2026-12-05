"""Run the shipped, resource-limited helper with the two display commands supplied by the test."""

import os
import runpy
import subprocess
import sys

root, helper, wanted = sys.argv[1:]
commands = {"/usr/bin/hyprctl": os.path.join(root, "hyprctl"), "/usr/bin/xrandr": os.path.join(root, "xrandr")}
popen = subprocess.Popen


def display_command(argv, **kwargs):
    return popen([commands[argv[0]], *argv[1:]], **kwargs)


# This interpreter loads only the helper and its display adapter. The test
# runner and the synthetic D-Bus service have separate address spaces.
subprocess.Popen = display_command
sys.argv = [helper, wanted]
runpy.run_path(helper, run_name="__main__")
