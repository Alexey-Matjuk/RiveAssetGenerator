"""Keep specialized or unavailable runtime variants out of hosted iOS UI tests."""
import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("simulator", ROOT / "tools/select_ios_simulator.py")
simulator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(simulator)
PREFIX = "com.apple.CoreSimulator.SimRuntime.iOS-"


def runtime(version, available=True):
    return {"identifier": PREFIX + version, "isAvailable": available}


def device(name, udid, available=True):
    return {"name": name, "udid": udid, "isAvailable": available}


class SimulatorSelectionTests(unittest.TestCase):
    def test_prefers_standard_27_3(self):
        runtimes = [runtime("27-2-iPhone19-4"), runtime("27-2"), runtime("27-3")]
        devices = {
            PREFIX + "27-2-iPhone19-4": [device("iPhone 19 Pro", "special")],
            PREFIX + "27-2": [device("iPhone 18 Pro", "older")],
            PREFIX + "27-3": [device("iPhone 18", "base"), device("iPhone 18 Pro", "preferred")],
        }
        chosen_runtime, chosen_device = simulator.select_simulator(runtimes, devices)
        self.assertEqual(chosen_runtime["identifier"], PREFIX + "27-3")
        self.assertEqual(chosen_device["udid"], "preferred")

    def test_falls_back_only_to_available_standard_27_2(self):
        runtimes = [runtime("27-3", False), runtime("27-2-iPhone19-4"), runtime("27-2")]
        devices = {
            PREFIX + "27-3": [device("iPhone 18 Pro", "unavailable-runtime")],
            PREFIX + "27-2-iPhone19-4": [device("iPhone 19 Pro", "special")],
            PREFIX + "27-2": [device("iPhone 18 Pro", "unavailable-device", False),
                              device("iPhone 18", "fallback")],
        }
        self.assertEqual(simulator.select_simulator(runtimes, devices)[1]["udid"], "fallback")

    def test_fails_without_ordinary_supported_device(self):
        for version, name in [("27-2-iPhone19-4", "iPhone 19 Pro"), ("27-1", "iPhone 18 Pro"),
                              ("27-3", "iPad Pro"), ("27-2", "iPhone 19 Air")]:
            with self.subTest(version=version, name=name), self.assertRaises(ValueError):
                simulator.select_simulator([runtime(version)], {PREFIX + version: [device(name, "rejected")]})


if __name__ == "__main__":
    unittest.main()
