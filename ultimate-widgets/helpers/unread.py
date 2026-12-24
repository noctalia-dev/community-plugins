#!/usr/bin/env python3
"""Prints the unread count and newest unread senders as JSON. The login comes from the
environment, so the password never appears in the process list. Read-only: nothing is marked as read."""
import email.header, email.utils, email.parser, imaplib, json, os, ssl
def text(v): return str(email.header.make_header(email.header.decode_header(v or "")))
try:
    m = imaplib.IMAP4_SSL(os.environ["UW_HOST"], int(os.environ.get("UW_PORT") or 993), timeout=15,
                         ssl_context=ssl.create_default_context())  # without this, certificates are not checked
    m.login(os.environ["UW_USER"], os.environ["UW_PASS"])
    m.select("INBOX", readonly=True)
    ids = m.search(None, "UNSEEN")[1][0].split()
    out = []
    for i in reversed(ids[-5:]):
        raw = m.fetch(i, "(BODY.PEEK[HEADER.FIELDS (FROM SUBJECT)])")[1][0][1]
        h = email.parser.BytesHeaderParser().parsebytes(raw)
        name, addr = email.utils.parseaddr(text(h["From"]))
        out.append({"from": name or addr, "subject": text(h["Subject"]) or "(no subject)"})
    m.logout()
    print(json.dumps({"count": len(ids), "mail": out}))
except Exception as e:
    print(json.dumps({"error": str(e)[:200]}))
