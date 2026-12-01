from pathlib import Path
import tempfile
import unittest
from usb import PortWatch, port_state


class PortWatchTests(unittest.TestCase):
    def test_stuck_attach_is_retried_after_grace_then_gives_up(self):
        watch = PortWatch()
        self.assertFalse(watch.update(0, True, False))
        self.assertFalse(watch.update(19, True, False))
        self.assertTrue(watch.update(20, True, False))
        # The re-attach briefly drops the partner without resetting the budget.
        self.assertFalse(watch.update(22, False, False))
        self.assertFalse(watch.update(24, True, False))
        self.assertTrue(watch.update(44, True, False))
        self.assertFalse(watch.update(200, True, False))

    def test_enumeration_or_unplug_resets_budget(self):
        watch = PortWatch()
        watch.update(0, True, False)
        self.assertTrue(watch.update(20, True, False))
        self.assertFalse(watch.update(25, True, True))
        watch.update(30, True, False)
        self.assertTrue(watch.update(50, True, False))
        watch.update(51, False, False)
        self.assertFalse(watch.update(100, False, False))
        watch.update(101, True, False)
        self.assertTrue(watch.update(121, True, False))

    def test_slow_device_that_enumerates_is_left_alone(self):
        watch = PortWatch()
        watch.update(0, True, False)
        self.assertFalse(watch.update(10, True, True))
        self.assertFalse(watch.update(60, True, True))


class PortStateTests(unittest.TestCase):
    def make(self, role, partner, children):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        sys = Path(temp.name)
        port = sys / 'bus/i2c/devices/0-003f/typec/port0'
        port.mkdir(parents=True)
        (port / 'data_role').write_text(role)
        if partner:
            (port / 'port0-partner').mkdir()
        hub = sys / 'bus/platform/devices/502280000.usb/xhci-hcd.2.auto/usb2'
        hub.mkdir(parents=True)
        for child in children:
            (hub / child).mkdir()
        return sys

    def test_root_hub_alone_is_not_an_enumerated_device(self):
        sys = self.make('[host] device', True, ['2-0:1.0'])
        self.assertEqual(port_state(sys, '0-003f'), (True, False))

    def test_enumerated_device_and_charger_role(self):
        self.assertEqual(port_state(self.make('[host] device', True, ['2-0:1.0', '2-1']), '0-003f'), (True, True))
        self.assertEqual(port_state(self.make('host [device]', True, []), '0-003f'), (False, False))


if __name__ == '__main__':
    unittest.main()
