#!/usr/bin/python3
"""Re-attach a USB-C port whose device never enumerates.

Asahi's USB-C stack sometimes brings up the host controller without the device's
link after the port was used by another device (seen after a USB 2 phone, before
the USB 3 HDD). Restarting the port's Type-C controller repeats the attach, the
same as a clean replug. Ports in device role (the charger) are never touched.
"""
from pathlib import Path
import re
import time

TIPD = 'tps6598x'
# Type-C controller I2C device -> its USB controller (MacBook Air M1 device tree).
CONTROLLERS = {'0-003f': '502280000.usb', '0-0038': '382280000.usb'}
USB_DEVICE = re.compile(r'\d+-[\d.]+')  # "2-1", not root hub interfaces like "2-0:1.0"


class PortWatch:
    def __init__(self, grace=20, attempts=2, settle=15):
        self.grace = grace
        self.max_attempts = attempts
        self.settle = settle
        self.stuck_since = None
        self.attempts = 0
        self.last_recovery = None

    def update(self, now, attached, enumerated):
        """Return True when the port should be re-attached now."""
        if enumerated:
            self.stuck_since = None
            self.attempts = 0
            return False
        if not attached:
            self.stuck_since = None
            # A re-attach briefly drops the partner; only a real unplug resets the budget.
            if self.last_recovery is None or now - self.last_recovery >= self.settle:
                self.attempts = 0
            return False
        if self.stuck_since is None:
            self.stuck_since = now
        if now - self.stuck_since >= self.grace and self.attempts < self.max_attempts:
            self.attempts += 1
            self.last_recovery = now
            self.stuck_since = None
            return True
        return False


def port_state(sys, device):
    """Return (partner attached in host role, any USB device enumerated)."""
    attached = False
    for port in (sys / 'bus/i2c/devices' / device / 'typec').glob('port*'):
        if '-' not in port.name and any(port.glob('port*-partner')):
            attached = '[host]' in (port / 'data_role').read_text()
    controller = sys / 'bus/platform/devices' / CONTROLLERS[device]
    enumerated = any(USB_DEVICE.fullmatch(p.name) for p in controller.glob('xhci-hcd.*/usb*/*'))
    return attached, enumerated


def reattach(sys, device):
    driver = sys / 'bus/i2c/drivers' / TIPD
    (driver / 'unbind').write_text(device)
    time.sleep(1)
    (driver / 'bind').write_text(device)


def main():
    sys = Path('/sys')
    watches = {device: PortWatch() for device in CONTROLLERS}
    while True:
        for device, watch in watches.items():
            try:
                if watch.update(time.monotonic(), *port_state(sys, device)):
                    print(f'{device}: no USB device after {watch.grace}s, re-attaching '
                          f'(attempt {watch.attempts}/{watch.max_attempts})', flush=True)
                    reattach(sys, device)
            except OSError as error:
                print(f'{device}: {error}', flush=True)
        time.sleep(2)


if __name__ == '__main__':
    main()
