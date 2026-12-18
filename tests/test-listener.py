"""Use only loopback and synthetic data to exercise the actual host socket policy."""

from pathlib import Path
import socket
import subprocess
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
HOST = "127.0.0.1"
ALLOWED = "127.0.0.2"
OTHER = "127.0.0.3"
DATA = b"loopback test"


def endpoint(peer=ALLOWED, local=HOST, dev="lo"):
    return subprocess.run(
        ["bash", "-ec", """
            source ./transfer.sh
            ip() { echo '127.0.0.2 dev lo src 127.0.0.1'; }
            USB_IFACE=$3
            restricted_endpoint "$1" "$2"
        """, "test", peer, local, dev],
        cwd=REPO, capture_output=True, text=True,
    )


class ListenerTest(unittest.TestCase):
    def test_refuse_unverified_routes(self):
        for result in (endpoint(local="0.0.0.0"), endpoint(dev="eth0"),
                       endpoint(peer=OTHER), endpoint(peer=ALLOWED + ",fork")):
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")

    def test_peer_and_local_address_in_both_directions(self):
        result = endpoint()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("so-bindtodevice=lo", result.stdout)
        for outgoing in (False, True):
            with self.subTest(outgoing=outgoing):
                with socket.socket() as reserve:
                    reserve.bind((HOST, 0))
                    port = reserve.getsockname()[1]
                target = result.stdout.strip().replace("LISTEN:1234,", f"LISTEN:{port},")
                args = ["STDIN", target] if outgoing else [target, "STDOUT"]
                with subprocess.Popen(["socat", "-u", *args], stdin=subprocess.PIPE,
                                      stdout=subprocess.PIPE, stderr=subprocess.PIPE) as proc:
                    try:
                        if outgoing:
                            proc.stdin.write(DATA)
                            proc.stdin.close()
                        limit = time.monotonic() + 3
                        while True:
                            try:
                                refused = socket.create_connection(
                                    (HOST, port), timeout=1, source_address=(OTHER, 0))
                            except ConnectionRefusedError:
                                if proc.poll() is not None or time.monotonic() >= limit:
                                    raise
                                time.sleep(0.01)
                                continue
                            break
                        with refused:
                            try:
                                if not outgoing:
                                    refused.sendall(b"wrong sender")
                                self.assertEqual(refused.recv(100), b"")
                            except ConnectionResetError:
                                pass
                        with self.assertRaises(ConnectionRefusedError):
                            with socket.create_connection((OTHER, port), timeout=1,
                                                          source_address=(ALLOWED, 0)):
                                self.fail("listening on an unintended local address")
                        with socket.create_connection((HOST, port), timeout=2,
                                                      source_address=(ALLOWED, 0)) as client:
                            if outgoing:
                                with client.makefile("rb") as stream:
                                    self.assertEqual(stream.read(), DATA)
                            else:
                                client.sendall(DATA)
                        self.assertEqual(proc.wait(timeout=3), 0)
                        if not outgoing:
                            self.assertEqual(proc.stdout.read(), DATA)
                    finally:
                        if proc.poll() is None:
                            proc.kill()


if __name__ == "__main__":
    unittest.main()
