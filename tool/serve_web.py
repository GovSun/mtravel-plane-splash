"""Serves build/web for the storyboard and launch-image tools.

The stock `python3 -m http.server` resets connections when the page asks for many layers at
once (listen backlog 5), and the splash then skips to the home. This one queues them.
"""
import functools
import http.server
import sys

port = int(sys.argv[1]) if len(sys.argv) > 1 else 5195
root = sys.argv[2] if len(sys.argv) > 2 else 'build/web'


class Server(http.server.ThreadingHTTPServer):
    request_queue_size = 128


handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=root)
handler.log_message = lambda *args: None
print(f'http://127.0.0.1:{port}/ serving {root}', flush=True)
Server(('127.0.0.1', port), handler).serve_forever()
