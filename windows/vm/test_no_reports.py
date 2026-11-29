"""The read of no-reports.ps1 and the three setups that make a Windows machine agree on the machine policies and on
the services of Windows' diagnostic data (cloud/README.md, "No crash reports"). A lane (cloud/setup.ps1), the local VM
(setup/first-logon.ps1) and proof A's PC at Azure (proof-a/azure-pc-setup.ps1) are each made by their setup and then
read: a policy that the read demands and a setup does not set, or a service that the read demands stopped and Disabled
and a setup leaves on, makes each new machine fail its first read, after it costs at Azure (cloud.sh make) or after a
whole Windows install (vm.sh create). The read itself runs on Windows only: its measurements on lane 1 are in
cloud/README.md."""
import os
import re
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SETUPS = ("cloud/setup.ps1", "setup/first-logon.ps1", "proof-a/azure-pc-setup.ps1")
# The read's AllowTelemetry is $lowest, the edition's lowest level: 0 on Windows Server (the lanes, proof A's PC at
# Azure), 1 on Windows 11 Pro (the local VM).
LOWEST = {"cloud/setup.ps1": "0", "setup/first-logon.ps1": "1", "proof-a/azure-pc-setup.ps1": "0"}
# A loop over the services' names, whose body stops each one and sets its start to Disabled: in the read, the command of
# its fault line; in a setup, the step itself. The body ends at the loop's own closing brace, at the indent of its
# foreach.
HEAD = re.compile(r"^( *)foreach \(\$name in ((?:'[A-Za-z]+', )*'[A-Za-z]+')\) \{$", re.M)
STEP = "Set-Service -Name $name -StartupType Disabled; Stop-Service -Name $name -Force"


# A machine policy of the read's or a setup's list: its key (the WER key as $wer), its value's name and its value.
POLICY = re.compile(r"""@\((\$wer|"\$wer\\Consent"|'HKLM:\\[^']+'), '([A-Za-z0-9]+)', (\$lowest|\d+)\)""")
WER = "HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows\\Windows Error Reporting"


def policies(path, lowest=None):
    with open(os.path.join(HERE, path), encoding="utf-8") as f:
        found = POLICY.findall(f.read())
    return {(key.strip("'\"").replace("$wer", WER), name, lowest if value == "$lowest" else value)
            for key, name, value in found}


def services(path):
    with open(os.path.join(HERE, path), encoding="utf-8") as f:
        text = f.read()
    found = []
    for head in HEAD.finditer(text):
        end = re.compile("^" + head.group(1) + r"\}$", re.M).search(text, head.end())
        if end and STEP in text[head.end():end.start()]:
            found.append(set(re.findall(r"'([A-Za-z]+)'", head.group(2))))
    return found


class DiagnosticDataServices(unittest.TestCase):
    def test_each_setup_stops_and_disables_each_service_that_the_read_demands(self):
        """A service added to the read and not to a setup, or a setup's step that a change drops, fails every new
        machine's first read."""
        read = services("no-reports.ps1")
        self.assertEqual(len(read), 1, "no-reports.ps1: one loop over the services, with Set-Service in its command")
        self.assertTrue({"DiagTrack", "dmwappushservice"} <= read[0], read[0])
        for setup in SETUPS:
            with self.subTest(setup=setup):
                self.assertEqual(services(setup), read, f"{setup}: one loop that stops and disables the same services")

    def test_each_setup_sets_each_machine_policy_that_the_read_demands(self):
        """A policy added to the read and not to a setup (Defender's core service telemetry, 29 November 2026), or a
        setup that writes another value (DisableCoreService1DSTelemetry 0 turns that telemetry on), fails every new
        machine's first read; a setup's policy that the read does not hold is never read back."""
        read = policies("no-reports.ps1")
        self.assertTrue({(WER, "Disabled", "1"), ("HKLM:\\SOFTWARE\\Policies\\Microsoft\\Windows Defender\\Features",
                          "DisableCoreService1DSTelemetry", "1")} <= read, read)
        for setup in SETUPS:
            with self.subTest(setup=setup):
                self.assertEqual(policies(setup), policies("no-reports.ps1", LOWEST[setup]),
                                 f"{setup}: the same machine policies and values as the read")


if __name__ == "__main__":
    unittest.main()
