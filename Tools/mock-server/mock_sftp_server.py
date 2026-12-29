#!/usr/bin/env python3
"""Local mock SFTP server for testing Nesta FTP Client auth flows (A1–A4, TOTP, Duo-style menu).

Requires: pip install paramiko pyotp   (use a venv)
Usage:    python mock_sftp_server.py --root /tmp/sftp-root [--port 2222] [--pubkey ~/.ssh/id_ed25519.pub]

Test accounts (password for all: "secret"; TOTP seed: JBSWY3DPEHPK3PXP):
  pw        A1  password only
  pam       like a PAM + Google Authenticator OpenSSH server: offers password AND keyboard-interactive,
            plain password is rejected, keyboard-interactive asks Password then Verification code.
            If a plain password attempt came first, the connection is dropped after login.
  nosession password only; the server then refuses session channels (diagnostics test)
  nosftp    password only; session channels open but the sftp subsystem is refused
  pw2fa     A2  password, then keyboard-interactive TOTP ("Verification code:")  [partial success]
  kbd       A2  keyboard-interactive only: round 1 "Password:", round 2 "Verification code:"
  duo       A2  keyboard-interactive: "Password:", then a Duo-style menu in a single prompt.
                Answer 1 = push (approved after 5 s), 2 = phone (approved after 3 s), 3 = SMS (denied),
                or passcode 123456.
  key       A3  public key only (--pubkey)
  key2fa    A4  public key, then keyboard-interactive TOTP

FOR LOCAL TESTING ONLY. Do not expose this server to a network.
"""
import argparse, base64, os, socket, sys, threading, time

import paramiko
import pyotp
from paramiko import SFTPServerInterface, SFTPServer, SFTPAttributes, SFTPHandle, SFTP_OK, ServerInterface
from paramiko.common import AUTH_SUCCESSFUL, AUTH_FAILED, AUTH_PARTIALLY_SUCCESSFUL, OPEN_SUCCEEDED

SEED = "JBSWY3DPEHPK3PXP"
PASSWORD = "secret"
DUO_MENU = ("Duo two-factor login for duo\n\n"
            "Enter a passcode or select one of the following options:\n\n"
            " 1. Duo Push to XXX-XXX-1234\n"
            " 2. Phone call to XXX-XXX-1234\n"
            " 3. SMS passcodes to XXX-XXX-1234\n\n"
            "Passcode or option (1-3): ")


def totp_ok(code):
    return pyotp.TOTP(SEED).verify(code.strip(), valid_window=0)


class Server(ServerInterface):
    def __init__(self, pubkey_b64):
        self.pubkey_b64 = pubkey_b64
        self.stage = {}  # username -> set of passed factors

    def passed(self, u):
        return self.stage.setdefault(u, set())

    def get_allowed_auths(self, username):
        p = self.passed(username)
        if username in ("pw", "nosession", "nosftp"):
            return "password"
        if username == "pw2fa":
            return "keyboard-interactive" if "password" in p else "password"
        if username in ("kbd", "duo"):
            return "keyboard-interactive"
        if username == "pam":
            return "publickey,password,keyboard-interactive"
        if username == "key":
            return "publickey"
        if username == "key2fa":
            return "keyboard-interactive" if "publickey" in p else "publickey"
        return "password"

    def check_auth_password(self, username, password):
        if username == "pam":
            self.pam_password_tried = True
            return AUTH_FAILED
        if password != PASSWORD:
            return AUTH_FAILED
        if username in ("pw", "nosession", "nosftp"):
            self.user = username
            return AUTH_SUCCESSFUL
        if username == "pw2fa":
            self.passed(username).add("password")
            return AUTH_PARTIALLY_SUCCESSFUL
        return AUTH_FAILED

    def check_auth_publickey(self, username, key):
        if username not in ("key", "key2fa") or not self.pubkey_b64:
            return AUTH_FAILED
        if key.get_base64() != self.pubkey_b64:
            return AUTH_FAILED
        if username == "key":
            return AUTH_SUCCESSFUL
        self.passed(username).add("publickey")
        return AUTH_PARTIALLY_SUCCESSFUL

    def check_auth_interactive(self, username, submethods):
        self.kbd_user = username
        self.kbd_step = 0
        q = paramiko.InteractiveQuery("", "")
        if username in ("kbd", "duo", "pam"):
            q.add_prompt("Password: ", False)
        elif username in ("pw2fa", "key2fa"):
            q.add_prompt("Verification code: ", True)
        else:
            return AUTH_FAILED
        return q

    def check_auth_interactive_response(self, responses):
        u = self.kbd_user
        if u in ("pw2fa", "key2fa"):
            return AUTH_SUCCESSFUL if responses and totp_ok(responses[0]) else AUTH_FAILED
        if self.kbd_step == 0:
            if not responses or responses[0] != PASSWORD:
                return AUTH_FAILED
            self.kbd_step = 1
            q = paramiko.InteractiveQuery("", "")
            if u in ("kbd", "pam"):
                q.add_prompt("Verification code: ", True)
            else:
                q.add_prompt(DUO_MENU, True)
            return q
        answer = (responses[0] if responses else "").strip()
        if u in ("kbd", "pam"):
            ok = totp_ok(answer)
            if ok and u == "pam":
                self.user = "pam"
            return AUTH_SUCCESSFUL if ok else AUTH_FAILED
        # duo
        if answer == "1":
            time.sleep(5); return AUTH_SUCCESSFUL
        if answer == "2":
            time.sleep(3); return AUTH_SUCCESSFUL
        if answer == "123456":
            return AUTH_SUCCESSFUL
        return AUTH_FAILED

    def check_channel_request(self, kind, chanid):
        if getattr(self, "user", None) == "pam" and getattr(self, "pam_password_tried", False):
            self.transport.close()   # what the real server did after a rejected password attempt
            return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
        if getattr(self, "user", None) == "nosession":
            return paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED
        return OPEN_SUCCEEDED if kind == "session" else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def check_channel_subsystem_request(self, channel, name):
        if getattr(self, "user", None) == "nosftp":
            return False
        return ServerInterface.check_channel_subsystem_request(self, channel, name)


class Handle(SFTPHandle):
    def stat(self):
        try:
            return SFTPAttributes.from_stat(os.fstat(self.readfile.fileno()))
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def chattr(self, attr):
        try:
            SFTPServer.set_file_attr(self.filename, attr)
            return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)


class FS(SFTPServerInterface):
    ROOT = "/tmp"

    def _real(self, path):
        return self.ROOT + self.canonicalize(path)

    def canonicalize(self, path):
        if not path.startswith("/"):
            path = "/" + path
        return os.path.normpath(path).replace("//", "/") or "/"

    def list_folder(self, path):
        p = self._real(path)
        try:
            out = []
            for name in os.listdir(p):
                a = SFTPAttributes.from_stat(os.lstat(os.path.join(p, name)))
                a.filename = name
                out.append(a)
            return out
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def stat(self, path):
        try:
            return SFTPAttributes.from_stat(os.stat(self._real(path)))
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def lstat(self, path):
        try:
            return SFTPAttributes.from_stat(os.lstat(self._real(path)))
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def open(self, path, flags, attr):
        p = self._real(path)
        try:
            mode = getattr(attr, "st_mode", None) or 0o644
            fd = os.open(p, flags | getattr(os, "O_BINARY", 0), mode)
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)
        if flags & os.O_WRONLY:
            fstr = "ab" if flags & os.O_APPEND else "wb"
        elif flags & os.O_RDWR:
            fstr = "a+b" if flags & os.O_APPEND else "r+b"
        else:
            fstr = "rb"
        f = os.fdopen(fd, fstr)
        h = Handle(flags)
        h.filename = p
        h.readfile = f
        h.writefile = f
        return h

    def remove(self, path):
        try:
            os.remove(self._real(path)); return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def rename(self, old, new):
        try:
            if os.path.exists(self._real(new)):
                return paramiko.SFTP_FAILURE  # SFTP v3 semantics: no overwrite
            os.rename(self._real(old), self._real(new)); return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def posix_rename(self, old, new):
        try:
            os.rename(self._real(old), self._real(new)); return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def mkdir(self, path, attr):
        try:
            os.mkdir(self._real(path)); return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def rmdir(self, path):
        try:
            os.rmdir(self._real(path)); return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def chattr(self, path, attr):
        try:
            SFTPServer.set_file_attr(self._real(path), attr); return SFTP_OK
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)

    def readlink(self, path):
        try:
            return os.readlink(self._real(path))
        except OSError as e:
            return SFTPServer.convert_errno(e.errno)


def serve(conn, host_key, pubkey_b64):
    t = paramiko.Transport(conn)
    t.add_server_key(host_key)
    t.set_subsystem_handler("sftp", SFTPServer, FS)
    try:
        srv = Server(pubkey_b64)
        srv.transport = t
        t.start_server(server=srv)
        while t.is_active():
            time.sleep(0.5)
    except Exception as e:
        print("session error:", e, file=sys.stderr)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--port", type=int, default=2222)
    ap.add_argument("--pubkey")
    ap.add_argument("--hostkey", help="host key file (created if missing)")
    a = ap.parse_args()
    FS.ROOT = os.path.realpath(a.root).rstrip("/")
    hk_path = a.hostkey or os.path.join(a.root, "..", "mock_host_key")
    if os.path.exists(hk_path):
        host_key = paramiko.RSAKey.from_private_key_file(hk_path)
    else:
        host_key = paramiko.RSAKey.generate(2048)
        host_key.write_private_key_file(hk_path)
    pub = None
    if a.pubkey:
        pub = open(os.path.expanduser(a.pubkey)).read().split()[1]
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", a.port))
    s.listen(16)
    print(f"mock SFTP on 127.0.0.1:{a.port}, root {FS.ROOT}", flush=True)
    while True:
        conn, _ = s.accept()
        threading.Thread(target=serve, args=(conn, host_key, pub), daemon=True).start()


if __name__ == "__main__":
    main()
