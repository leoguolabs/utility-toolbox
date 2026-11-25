"""Store speech credentials in the current Mac user's Keychain."""

import re
import shlex
import subprocess

from speech import SpeechError


SECURITY = "/usr/bin/security"
ACCOUNT = "wps-read-aloud"
KEY_FORMAT = re.compile(r"[!-~]{1,1024}")


class KeychainItem:
    def __init__(self, service, account=ACCOUNT):
        self.args = ["-a", account, "-s", service]

    def lookup(self, *options):
        try:
            return subprocess.run(
                [SECURITY, "find-generic-password", *self.args, *options],
                capture_output=True, text=True, timeout=10,
            )
        except (OSError, subprocess.TimeoutExpired):
            return None

    def exists(self):
        result = self.lookup()
        return result is not None and result.returncode == 0

    def read(self):
        result = self.lookup("-w")
        return result.stdout.strip() if result is not None and result.returncode == 0 else ""

    def save(self, value):
        # Pass the credential on stdin, keeping it out of the process arguments.
        args = shlex.join(self.args)
        command = f"add-generic-password -U {args} -X {value.encode('ascii').hex()}\n"
        try:
            result = subprocess.run([SECURITY, "-i"], input=command,
                                    capture_output=True, text=True, timeout=10)
            if result.returncode == 0 and self.read() == value:
                return
        except (OSError, subprocess.TimeoutExpired):
            pass
        raise SpeechError("无法将凭据保存到 Mac 钥匙串。请解锁钥匙串后重试。")
