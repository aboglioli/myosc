#!/usr/bin/env python3
"""Drives the serial console of a VM started by vm.sh with MYOSC_SERIAL_SOCKET: logs in as root and runs
commands, so a boot can be checked without a person at the console.

Usage: vm-console.py <socket> wait-login [timeout]          wait until the login prompt appears
       vm-console.py <socket> type <timeout> [<pattern> <text>]...
                                                            before any login: type each text when its pattern
                                                            appears, in order, as for questions the boot asks
       vm-console.py <socket> run <command> [timeout]       log in if needed, run it, print its output, exit
                                                            with its status
       vm-console.py <socket> answer <command> <timeout> [<pattern> <reply>]...
                                                            like run, for a command that asks questions: each
                                                            reply is typed when its pattern appears, in order.
                                                            A reply of the form \\N types group N of the match.
Environment: MYOSC_ROOT_PASSWORD (default: myosc)

Only noninteractive actions are logged. Answer and type sessions may contain recovery material.
"""

import os
import re
import socket
import sys
import time

PROMPT = "myosc-console-ready> "
MARKER = "myosc-console-status="


class Console:
    def __init__(self, path: str, *, sensitive: bool) -> None:
        self.connection = socket.socket(socket.AF_UNIX)
        self.connection.connect(path)
        self.log = None if sensitive else open(path + ".log", "ab")
        self.buffer = ""

    def send(self, text: str) -> None:
        self.connection.sendall(text.encode())

    def read_until(self, pattern: str, timeout: float) -> re.Match[str]:
        deadline = time.monotonic() + timeout
        while True:
            match = re.search(pattern, self.buffer)
            if match:
                self.buffer = self.buffer[match.end() :]
                return match
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(f"no '{pattern}' on the console within {timeout:.0f}s")
            self.connection.settimeout(remaining)
            try:
                data = self.connection.recv(65536)
            except socket.timeout:
                continue
            if not data:
                raise ConnectionError("the VM closed its console")
            if self.log:
                self.log.write(data)
                self.log.flush()
            self.buffer += data.decode(errors="replace")

    def log_in(self, timeout: float) -> None:
        self.send("\n")
        match = self.read_until(r"login: |" + re.escape(PROMPT) + r"|[#$] $", timeout)
        if match.group(0) == "login: ":
            self.send("root\n")
            self.read_until(r"Password: ", 30)
            self.send(os.environ.get("MYOSC_ROOT_PASSWORD", "myosc") + "\n")
            self.read_until(r"[#$] ", 60)
        head, tail = PROMPT[:5], PROMPT[5:]
        self.send(f"export PS1='{head}''{tail}' TERM=dumb; stty -echo cols 200\n")
        self.read_until(re.escape(PROMPT) + r"$", 30)

    def run(self, command: str, timeout: float, answers: list[str] | None = None) -> int:
        self.send(f"{command}; echo {MARKER}$?\n")
        answers = answers or []
        for pattern, reply in zip(answers[::2], answers[1::2]):
            match = self.read_until(pattern, timeout)
            # A match may include credentials; never echo it to the caller.
            self.send(match.expand(reply) + "\n")
        match = self.read_until(r"(?s)(.*?)" + MARKER + r"(\d+)\r?\n", timeout)
        output = re.sub(r"\x1b\][^\x1b\x07]*(\x1b\\|\x07)", "", match.group(1))
        if self.log:
            sys.stdout.write(output.replace("\r\n", "\n"))
        return int(match.group(2))


def main() -> int:
    path, action = sys.argv[1], sys.argv[2]
    os.umask(0o077)
    console = Console(path, sensitive=action in ("answer", "type"))
    if action == "wait-login":
        console.send("\n")
        match = console.read_until(r"login: |emergency mode", float(sys.argv[3]) if len(sys.argv) > 3 else 600)
        if match.group(0) != "login: ":
            raise ConnectionError("the boot stopped in emergency mode")
        return 0
    if action == "type":
        for pattern, text in zip(sys.argv[4::2], sys.argv[5::2]):
            console.read_until(pattern, float(sys.argv[3]))
            # A password prompt discards what was typed before it finished setting up the terminal.
            time.sleep(2)
            console.send(text + "\n")
        # The serial line delivers slowly, and what is still in flight when the connection closes is lost.
        time.sleep(2)
        return 0
    if action == "run":
        timeout = float(sys.argv[4]) if len(sys.argv) > 4 else 120
        console.log_in(timeout)
        return console.run(sys.argv[3], timeout)
    if action == "answer":
        timeout = float(sys.argv[4])
        console.log_in(timeout)
        return console.run(sys.argv[3], timeout, sys.argv[5:])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (TimeoutError, ConnectionError, OSError) as error:
        print(f"vm-console: {error}", file=sys.stderr)
        sys.exit(124)
