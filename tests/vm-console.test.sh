#!/usr/bin/env bash
# Simulate a prompt split across reads, including the error path after an answer and a question of the boot.
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -I -B - <<'PY'
import pathlib, socket, subprocess, tempfile

with tempfile.TemporaryDirectory() as tmp, socket.socket(socket.AF_UNIX) as server:
    path = tmp + '/console'
    server.bind(path)
    server.listen()
    server.settimeout(5)
    for status in [0, 1]:
        with subprocess.Popen(['tests/vm/vm-console.py', path, 'answer', 'seal', '3', 'stored:', 'yes'],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
            conn, _ = server.accept()
            with conn, conn.makefile('rb') as stream:
                conn.settimeout(5)
                stream.readline()
                conn.sendall(b'# ')
                stream.readline()
                conn.sendall(b'myosc-console-ready> ')
                stream.readline()
                conn.sendall(b'example-sensitive-value\n')
                conn.sendall(b'stored:')
                assert stream.readline() == b'yes\n'
                conn.sendall(f'example-sensitive-value\nmyosc-console-status={status}\n'.encode())
                out, err = proc.communicate(timeout=5)
                assert proc.returncode == status and not out and not err
                assert not pathlib.Path(path + '.log').exists()
    with subprocess.Popen(['tests/vm/vm-console.py', path, 'type', '3', 'passphrase: ', 'example-wrong-value', 'passphrase: ', 'example-sensitive-value'],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
        conn, _ = server.accept()
        with conn, conn.makefile('rb') as stream:
            conn.settimeout(5)
            conn.sendall(b'Please enter pass')
            conn.sendall(b'phrase: ')
            assert stream.readline() == b'example-wrong-value\n'
            conn.sendall(b'Please enter passphrase: ')
            assert stream.readline() == b'example-sensitive-value\n'
            out, err = proc.communicate(timeout=8)
            assert proc.returncode == 0 and not out and not err
            assert not pathlib.Path(path + '.log').exists()
PY
echo 'vm-console: ok'
