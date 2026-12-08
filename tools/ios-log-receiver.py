#!/usr/bin/env python3
"""Receives the live log of the iOS build (launcher: Tools > Send log to PC).

Run on a PC on the same Wi-Fi as the iPhone/iPad:
    python ios-log-receiver.py [port]        (default port 7878)
Each connection is printed and saved to ios-live-<time>.log next to this script.
"""
import datetime
import os
import socket
import sys

port = int(sys.argv[1]) if len(sys.argv) > 1 else 7878
here = os.path.dirname(os.path.abspath(__file__))

addrs = sorted({ai[4][0] for ai in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)})
print("Log receiver on port %d. Type one of these in the launcher: %s" % (port, ", ".join(addrs)))

srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", port))
srv.listen(1)
while True:
    conn, peer = srv.accept()
    name = os.path.join(here, "ios-live-%s.log" % datetime.datetime.now().strftime("%Y%m%d-%H%M%S"))
    print("\n--- connected from %s, saving to %s ---" % (peer[0], name))
    with conn, open(name, "wb") as out:
        while True:
            try:
                data = conn.recv(65536)
            except OSError:
                break
            if not data:
                break
            out.write(data)
            out.flush()
            sys.stdout.write(data.decode("utf-8", "replace"))
            sys.stdout.flush()
    print("\n--- disconnected (game closed or connection lost); waiting for the next one ---")
