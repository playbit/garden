#!/usr/bin/env python3
"""Exercise interrupted operator replies on the same byte stream as the Mac bridge."""
import importlib.util
from pathlib import Path
import socket
import tempfile
import threading
import unittest


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("invitation", ROOT / "tools/sharing/fs-invitation.py")
invitation = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(invitation)


class OperatorReply(unittest.TestCase):
    def exchange(self, response, size, body=b'offer'):
        client_done = threading.Event()
        with tempfile.TemporaryDirectory() as root, socket.socket(socket.AF_UNIX) as listener:
            path = str(Path(root) / 'peer')
            listener.bind(path)
            listener.listen()
            errors = []

            def peer():
                try:
                    conn, _ = listener.accept()
                    with conn, conn.makefile('rb') as stream:
                        self.assertEqual(stream.read(8), b'GRDNCMD1')
                        tag = stream.read(16)
                        self.assertEqual(stream.read(5), b'offer')
                        for fragment in response(tag):
                            conn.sendall(fragment)
                        client_done.wait(3)
                except Exception as error:
                    errors.append(error)

            worker = threading.Thread(target=peer)
            worker.start()
            try:
                return invitation.exchange(path, body, size, timeout=2)
            finally:
                client_done.set()
                worker.join(3)
                self.assertFalse(worker.is_alive())
                if errors:
                    raise errors[0]

    def test_replacement_discards_complete_and_partial_retired_replies(self):
        def replies(tag):
            yield b'leftover reply tail' + bytes(16) + b'\0' + bytes(2256)
            yield tag[:7]
            yield tag[7:] + b'\0fresh'

        self.assertEqual(self.exchange(replies, 5), b'fresh')

    def test_new_refusal_after_retired_success(self):
        with self.assertRaisesRegex(RuntimeError, 'filesystem refused'):
            self.exchange(lambda tag: [bytes(16) + b'\0old', tag + b'\1'], 3)

    def test_early_refusal_during_large_install(self):
        body = b'offer' + bytes(invitation.KEY_PACKAGE_LIMIT)
        with self.assertRaisesRegex(RuntimeError, 'filesystem refused'):
            self.exchange(lambda tag: [tag + bytes([1])], 8, body)

    def test_sealed_package_size(self):
        body = b'encrypted package'
        self.assertEqual(self.exchange(lambda t: [t + b'\0' + len(body).to_bytes(4, 'little'), t + b'\0' + len(body).to_bytes(2, 'little'), body], None), body)
        with self.assertRaisesRegex(RuntimeError, 'invalid key package length'):
            self.exchange(lambda t: [t + b'\0' + (invitation.KEY_PACKAGE_LIMIT + 1).to_bytes(4, 'little')], None)

    def test_refusal_between_delivery_chunks(self):
        def interrupted(tag):
            yield tag + b'\0' + (12).to_bytes(4, 'little')
            yield tag + b'\0' + (5).to_bytes(2, 'little') + b'first'
            yield tag + b'\1'

        with self.assertRaisesRegex(RuntimeError, 'filesystem refused'):
            self.exchange(interrupted, None)


if __name__ == '__main__':
    unittest.main()
