"""The vectors of a person's Send of a mail that an agent drafted (P1 T6: p1-today.md section 5; UI-API.md 1.418): the
one file draft-send-vectors.json, which the apps of a company's people read (the Mac, Windows, the iPhone and
Android). It holds the plain JSON of each message inside the link's sealed messages: the hub's text of a draft from
the inputs of the agent's gmail_draft call, its bound and the hash that a device makes over the text that it drew; the
agent's offer as `read` gives it, with its `draft` act; each press that an app sends (Send and Not now, each with the
hash); the hub's answer to each, the codes of a press that is not taken, with the act as `read` gives it after it;
and the answer of an ended device.

Each text is made with hub.draft_mail and its hash with hub.draft_hash; each bound, code and option is the hub's own.
test_teams_person_links.DraftVectors holds the file to its digest and to those values. Example names only."""
import hashlib
import uuid

MADE_BY = "app/vectors/makers/draft_send.py"
NAME = "draft-send-vectors.json"
AGENT, MAILBOX = "atlas", "ventas@costa.example"
ASK = "Can you answer Vega about the late delivery?"
LINE = "Here is my answer to Vega. It goes when you press Send."
AT = 1_765_000_000              # the time of the first row of the chat; each row of `read` has its own `at`
VEGA = "Vega Ruiz <vega@cliente.example>"
BODY = "Hello Vega,\n\nYour order leaves our store on Monday, and it reaches you on Wednesday.\n\nBest,\nAtlas"
# What the app shows under a press that is not taken: P1's lines (UI-API.md 1.407) and "Not sent." for T6's two
# codes. None: no line (`answered`: the act is drawn as answered; `sending`: the app asks again with the same id).
LINES = {"unknown": "Not sent.", "answered": None, "paused": "Not sent. <label> cannot chat now.",
         "slow": "Not sent.", "held": "Not sent.", "busy": "Not sent.",
         "cannot_chat": "Not sent. <label> cannot chat now.", "limit": "Not sent. You reached today's limit.",
         "changed": "Not sent.", "not_sent": "Not sent."}
# Each refused case: (code, when, the press's hash, the act's state after it). The hash is the act's ("drawn"), one
# that the hub never made ("other") or none. A code can come for more than one reason.
REFUSED = (
    ("unknown", "the press names an option that the act does not have (option 3 of 2); also a key that is no act of "
                "this person and a wait that is gone", "drawn", "open"),
    ("unknown", "the draft changed after the offer: the agent wrote that draft again with gmail_draft, or its task "
                "offered a newer draft; the act ended, and its row leaves", "drawn", "ended"),
    ("answered", "the act has its answer already: a press of Send or Not now here or on another device, or the "
                 "person's typed words", "drawn", "answered"),
    ("paused", "the owner turned Pause all on", "drawn", "open"),
    ("slow", "the link sent more than 20 messages and presses in the last minute", "drawn", "open"),
    ("held", "the link is held until the day ends, because a saved secret was sent", "drawn", "open"),
    ("busy", "the day's count of all links is full", "drawn", "open"),
    ("cannot_chat", "the owner paused the conversation; also an agent that cannot chat now, a role with tools off and "
                    "a person whose access with the agent is narrowed", "drawn", "open"),
    ("limit", "the person's own daily limit is reached", "drawn", "open"),
    ("changed", "the press's hash is not the act's: the app drew another text than the hub's, and nothing is sent",
     "other", "open"),
    ("changed", "a press of a draft with no hash", None, "open"),
    ("not_sent", "Send, while the agent no longer holds Gmail send on the mailbox, the agent reached the owner's daily "
                 "limit of mail, or its task is held or has an earlier action whose outcome is not known", "drawn",
     "open"),
    ("not_sent", "Send, while a login that the owner registered after the offer stands in the mail: the act ends",
     "drawn", "ended"),
    ("not_sent", "Send was taken, and Gmail did not send the mail: it refused it, Google gave no access, or the hub "
                 "could not check Sent first. Nothing went out; the agent reads why and can offer the draft again",
     "drawn", "answered"),
)


def key(label):
    return hashlib.sha256(b"fz draft vector " + label.encode()).hexdigest()[:16]


def request_id(label):
    return str(uuid.UUID(bytes=hashlib.sha256(b"fz draft request " + label.encode()).digest()[:16], version=4))


def mails(hub, vault):
    """The hub's text of each case of a gmail_draft call, its size, whether it fits the bound, and its hash."""
    cases = [
        ("a new mail", {"to": [VEGA], "cc": [], "bcc": [], "subject": "Late delivery", "body": BODY,
                        "answers": None}),
        ("a reply with Cc and Bcc, and a name with a comma",
         {"to": [VEGA, "pedidos@cliente.example"], "cc": ["\"Ruiz, Ana\" <ana@costa.example>"],
          "bcc": ["archivo@costa.example"], "subject": "", "body": BODY,
          "answers": {"subject": "Late   delivery"}}),
        ("a reply to a reply, with a subject of its own",
         {"to": [VEGA], "cc": [], "bcc": [], "subject": "New date for your order", "body": BODY,
          "answers": {"subject": "Re: Late delivery"}}),
        ("a reply to a reply, with no subject of its own",
         {"to": [VEGA], "cc": [], "bcc": [], "subject": "", "body": BODY, "answers": {"subject": "RE: Late delivery"}}),
        ("Spanish letters and signs",
         {"to": ["Núria Peña <nuria@cliente.example>"], "cc": [], "bcc": [],
          "subject": "Retraso en la entrega", "answers": None,
          "body": "Hola Núria:\n\nTu pedido sale el lunes. «Gracias», y ¿nos dices si te "
                  "llega bien?\n\nUn saludo,\nAtlas"}),
        ("line ends of other systems, a tab, quotes and a backslash",
         {"to": [VEGA], "cc": [], "bcc": [], "subject": "Order \"A-17\" \\ B", "answers": None,
          "body": "One\r\ntwo\rthree\n\tfour \"five\" \\ six"}),
        ("characters outside the BMP and a joiner",
         {"to": [VEGA], "cc": [], "bcc": [], "subject": "Thanks \U0001f600", "answers": None,
          "body": "\U0001f44d\U0001f3fd \U00010000 café é 中文"}),
        ("an empty body", {"to": [VEGA], "cc": [], "bcc": [], "subject": "Late delivery", "body": "",
                           "answers": None}),
    ]
    edge = {"to": [VEGA], "cc": [], "bcc": [], "subject": "Late delivery", "answers": None}
    used = sum(len(v) for v in hub.draft_mail(MAILBOX, edge["to"], [], [], edge["subject"], "").values())
    cases += [("at the bound of characters", dict(edge, body="y" * (hub.DRAFT_CHARS_MOST - used))),
              ("one character over the bound", dict(edge, body="y" * (hub.DRAFT_CHARS_MOST - used + 1))),
              ("four bytes for each character, at the bound of characters",
               dict(edge, body="\U0001f600" * (hub.DRAFT_CHARS_MOST - used)))]
    out = []
    for name, given in cases:
        mail = hub.draft_mail(MAILBOX, given["to"], given["cc"], given["bcc"], given["subject"], given["body"],
                              given["answers"])
        chars, size = hub.draft_size(mail)
        act = key(name)
        text = vault.canonical(dict(mail, id=act, kind="draft"))
        digest = hub.draft_hash(act, mail)
        if hashlib.sha256(text.encode("utf-8")).hexdigest() != digest:
            raise SystemExit(f"the hash of {name!r} is not the SHA-256 of its canonical text")
        out.append({"name": name, "input": dict(given, mailbox=MAILBOX), "id": act, "mail": mail,
                    "chars": chars, "bytes": size,
                    "fits": chars <= hub.DRAFT_CHARS_MOST and size <= hub.DRAFT_BYTES_MOST,
                    "hash_input": text, "hash": digest})
    return out


def make(hub, vault):
    cases = mails(hub, vault)
    mail = cases[0]["mail"]
    act_key = key("offer")
    digest = hub.draft_hash(act_key, mail)

    def act(state):
        return {"id": act_key, "kind": "draft", "state": state, "options": list(hub.DRAFT_OPTIONS),
                "recommended": None, "mail": mail, "hash": digest}

    ask = {"n": 1, "who": "you", "text": ASK, "at": AT}

    def offered(state):
        return {"n": 2, "who": "agent", "text": LINE, "at": AT + 60, "act": act(state)}

    def read(label, messages):
        rid = request_id(label)
        return {"request": {"id": rid, "op": "read", "agent": AGENT, "after": 0},
                "answer": {"id": rid, "ok": True, "messages": messages, "more": False, "replying": False}}

    def press(label, option, hash_=digest):
        body = {"id": request_id(label), "op": "answer", "act": act_key, "option": option}
        if hash_ is not None:
            body["hash"] = hash_
        return body

    def pressed(label):
        return {"n": 3, "who": "you", "text": label, "at": AT + 120}

    send, not_now, unknown = press("send", 1), press("not now", 2), press("send, outcome not known", 1)
    refused = []
    for i, (code, when, drawn, after) in enumerate(REFUSED):
        option = 3 if (code, after) == ("unknown", "open") else 2 if code == "answered" else 1
        sent = press(f"refused {i} {code}", option, {"drawn": digest, "other": "0" * 64, None: None}[drawn])
        refused.append({"code": code, "when": when, "final": True, "line": LINES[code], "press": sent,
                        "answer": {"id": sent["id"], "ok": False, "code": code}, "act_after": act(after)})
    return {
        "made_by": MADE_BY,
        "about": (
            "P1's Send of a mail that an agent drafted (UI-API.md 1.418): the plain JSON of each message, which the "
            "link seals as agent-sharing-vectors.json shows. A draft act stands on the agent's message that offers "
            "it, as a question act does (act-press-vectors.json), with options the hub's own two, Send (1) and Not "
            "now (2), which an app draws in its own language, recommended null, and two more keys: 'mail', the "
            "hub's own text of the mail (from: the agent's mailbox; to, cc and bcc: one address on each line, empty "
            "for none; in_reply_to: only for a reply, the subject of the email that it answers; subject: the one "
            "that goes out; body: the whole body, each line end a line feed), and 'hash': the SHA-256 in hex of the "
            "UTF-8 bytes of the canonical JSON (canonical-json.json) of mail's texts with 'id' (the act's id) and "
            "'kind' ('draft'), a flat object of texts. An app draws exactly mail's texts, makes the hash over what "
            "it drew, and sends it in each press of the act: {id, op:answer, act, option, hash}. 'mails' has the "
            "hub's text of each case of the agent's gmail_draft call (input), its characters (code points) and "
            "UTF-8 bytes in all, whether it fits the bound (limits: the hub refuses an offer over it, with "
            "for_the_agent.too_long; four bytes for each character at most, so the bound of bytes holds whenever "
            "the bound of characters does), its canonical text (hash_input) and its hash. A Send that is taken "
            "answers {id, ok:true, n, outcome}: n is the press's row in the chat, which `read` serves as the "
            "member's own with the option's label as its text; outcome 'sent' (Gmail took the mail, or the hub found "
            "it in Sent already) or 'unknown' (Google's answer was lost: the mail can have gone, the agent checks "
            "it, and no press sends it again). Not now answers {id, ok:true, n}. The same press again while the "
            "hub sends answers code 'sending', the one code that is not final: ask again with the same id later. "
            "'refused' has one case for each reason of a code of a press that is not taken, in the order of the "
            "codes: the press, the answer, the line that the app shows under the press (null: none) and the act as "
            "`read` gives it after it. Every other code is final: the same request again gets the same answer, and "
            "the app's next press is a new request with a new id. 'ended' is the answer to any request of a device "
            "whose link has ended, sealed with k_end. The act's id is random on a hub; each `at` is a time."),
        "limits": {"chars_most": hub.DRAFT_CHARS_MOST, "bytes_most": hub.DRAFT_BYTES_MOST,
                   "line_most": hub.DRAFT_LINE_MOST, "numbers_from": 1},
        "options": list(hub.DRAFT_OPTIONS),
        "codes": list(hub.DRAFT_PRESS_CODES),
        "for_the_agent": {"too_long": hub.DRAFT_TOO_LONG},
        "mails": cases,
        "offer": read("read offer", [ask, offered("open")]),
        "send": {"press": send, "answer": {"id": send["id"], "ok": True, "n": 3, "outcome": "sent"},
                 "read_after": read("read sent", [ask, offered("answered"), pressed(hub.DRAFT_OPTIONS[0])])},
        "send_unknown": {"press": unknown, "answer": {"id": unknown["id"], "ok": True, "n": 3, "outcome": "unknown"},
                         "read_after": read("read unknown", [ask, offered("answered"),
                                                             pressed(hub.DRAFT_OPTIONS[0])])},
        "sending": {"press": send, "answer": {"id": send["id"], "ok": False, "code": hub.DRAFT_SENDING},
                    "final": False, "line": None},
        "not_now": {"press": not_now, "answer": {"id": not_now["id"], "ok": True, "n": 3},
                    "read_after": read("read not now", [ask, offered("answered"), pressed(hub.DRAFT_OPTIONS[1])])},
        "refused": refused,
        "ended": {"press": press("ended", 1), "answer": {"state": "ended"}, "sealed_with": "k_end"},
    }


def python(hub, vault, releases, autopublish):
    return {NAME: make(hub, vault)}
