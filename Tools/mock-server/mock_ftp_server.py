#!/usr/bin/env python3
"""Local FTP / FTPS (explicit TLS) test server for Nesta FTP Client.

Requires: pip install pyftpdlib pyopenssl
Usage:    python mock_ftp_server.py --root /tmp/ftp-root [--port 2121] [--tls cert.pem]
Account:  user "ftpuser", password "secret"; anonymous read-only login also enabled.
FOR LOCAL TESTING ONLY.
"""
import argparse
from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.servers import FTPServer

ap = argparse.ArgumentParser()
ap.add_argument("--root", required=True)
ap.add_argument("--port", type=int, default=2121)
ap.add_argument("--tls", help="PEM file with certificate + private key (enables explicit TLS)")
a = ap.parse_args()

auth = DummyAuthorizer()
auth.add_user("ftpuser", "secret", a.root, perm="elradfmwMT")
auth.add_anonymous(a.root)
if a.tls:
    from pyftpdlib.handlers import TLS_FTPHandler as Handler
    Handler.certfile = a.tls
    Handler.tls_control_required = True
    Handler.tls_data_required = True
else:
    from pyftpdlib.handlers import FTPHandler as Handler
Handler.authorizer = auth
Handler.passive_ports = range(60000, 60100)
Handler.use_gmt_times = True
FTPServer(("127.0.0.1", a.port), Handler).serve_forever()
