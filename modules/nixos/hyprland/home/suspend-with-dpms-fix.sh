#!/usr/bin/env bash
# HACK: suspend, then turn the monitors back on: after resume they stayed off
# (or flickered) until a DPMS-on dispatch.
# Remove when: after `systemctl suspend` and resume, the monitors come back on
# without a dpms dispatch (then bind Alt+Shift+S to `systemctl suspend`).

# Suspend the system
sudo systemctl suspend

# When we wake up (suspend returns), re-enable all monitors
hyprctl dispatch 'hl.dsp.dpms({ action = "on" })'
