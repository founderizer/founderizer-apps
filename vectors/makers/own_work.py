"""The vectors of W1's own work (w1-own-work.md 2.2 and 3.1 to 3.3; UI-API.md 1.414): the one file
own-work-vectors.json, which the apps of a company's people read (the Mac, Windows, the iPhone and Android). It holds
the plain JSON of each message inside the link's sealed messages: the `list` that names the app's features, an
agent's offer as `read` gives it (an own_work act with its fixed fields and their hash), each press that an app sends
(Start, Not now, the Stop of the Started card, a stop offer's Stop and Keep going), the hub's answer to each, and each
code of a press that is not taken, with the press that gets it, its whole answer and the act as `read` gives it after
it.

Each act's hash is made with the hub's own hub.own_work_hash, and each list of codes and options is the hub's own.
test_teams_person_links.OwnWorkVectors holds the file to its digest and to those values. Example names only."""
import hashlib
import json
import uuid

MADE_BY = "app/vectors/makers/own_work.py"
NAME = "own-work-vectors.json"
AGENT, ZONE, DUTY = "iris", "Europe/Madrid", 31
WHAT = "Answer new client emails in soporte@costa.example"
# a `what` in Spanish: its canonical JSON holds each letter as UTF-8, never as a \u escape, and the hash is of that
WHAT_ES = "Contestar cada mañana los correos de clientes en soporte@costa.example"
WHEN = {"time": "08:00", "days": ["mon", "tue", "wed", "thu", "fri"]}
ASK = "Can you answer my client emails each morning?"
OFFER = ("Yes. I can do it by myself each weekday at 08:00, for your client mail in soporte@costa.example. I show you "
         "each reply before it goes, as you chose. To start it, press Start in the Founderizer app.")
STOP_ASK = "Stop answering my emails, I am on holiday."
STOP_OFFER = "I stop it when you press Stop."
FEATURES = ("own_work",)       # teams_person_links.LINK_FEATURES, which the test holds this to (a Teams file that is
#                                 never published, so the maker names it and imports none)
AT = 1_764_000_000              # the time of the first row of the chat; each act's `at` is the time of its answer
# What the app shows under a press that is not taken: the design's words (w1-own-work.md 7 and 8.1) for a Start, and
# P1's (UI-API.md 1.407) for each other press. None: no line, the answer's act is drawn again.
START_LINES = {"unknown": "Not started.", "answered": None, "changed": None,
               "paused": "Not started. <label> cannot chat now.", "slow": "Not started.", "held": "Not started.",
               "busy": "Not started.", "cannot_chat": "Not started. <label> cannot chat now.",
               "limit": "Not started.", "full": "Not started: you already have 3 with <label>. Stop one first."}
OTHER_LINES = {"unknown": "Not sent.", "answered": None, "changed": None,
               "paused": "Not sent. <label> cannot chat now.", "slow": "Not sent.", "held": "Not sent."}
WHEN_CODE = {
    "unknown": "the press names an option that the act does not have; also a key that is no act of this person, an "
               "act that ended, a press from a link whose app did not name own_work in its last `list`, and a press "
               "that comes from no app link (a chat app or the owner's device)",
    "answered": "the act has its answer already, on this device or another one",
    "changed": "the press's hash is not the act's, or for a Start a login that the owner registered after the offer "
               "would now mask its words: nothing is written, and the app draws the card again from the answer's act",
    "paused": "the owner turned Pause all on",
    "slow": "the link sent more than 20 messages and presses in the last minute",
    "held": "the link is held until the day ends, because a saved secret was sent",
    "busy": "the day's count of all links is full",
    "cannot_chat": "the owner paused the conversation; also each other gate of the offer that fails at the press: the "
                   "agent cannot chat now or cannot do such work now, the person's role has tools off, the pair has "
                   "a list, or the agent does such work for 50 people's duties already",
    "limit": "the person's own daily limit is reached",
    "full": "the person has 3 such duties with this agent that are not stopped"}


def key(label):
    return hashlib.sha256(b"fz own-work vector " + label.encode()).hexdigest()[:16]


def request_id(label):
    return str(uuid.UUID(bytes=hashlib.sha256(b"fz own-work request " + label.encode()).digest()[:16], version=4))


def make(hub, features):
    def act(label, kind, options, duty, state="open", chosen=None, at=None, stop=False, what=WHAT):
        k = key(label)
        work = {"duty": duty, "what": what, "when": WHEN, "zone": ZONE}
        out = {"id": k, "kind": kind, "state": state, "options": list(options), "recommended": None, "work": work,
               "hash": hub.own_work_hash(k, kind, options, work), "chosen": chosen, "at": at}
        if stop is not False:
            out["stop"] = stop
        return out

    def offer(state="open", chosen=None, at=None, stop=None):
        return act("offer", "own_work", hub.OWN_WORK_START, None, state, chosen, at, stop)

    def stop_act(state="open", chosen=None, at=None):
        return act("stop", "own_work_stop", hub.OWN_WORK_STOP, DUTY, state, chosen, at)

    def stop_offer(state="open", chosen=None, at=None):
        return act("stop offer", "own_work", hub.OWN_WORK_STOPS, DUTY, state, chosen, at, None)

    def press(label, a, option, hash_=None):
        return {"id": request_id(label), "op": "answer", "act": a["id"], "option": option,
                "hash": a["hash"] if hash_ is None else hash_}

    def answer(p, ok, a=None, code=None):
        out = {"id": p["id"], "ok": ok}
        if code is not None:
            out["code"] = code
        if a is not None:
            out["act"] = a
        return out

    def read(label, messages):
        rid = request_id(label)
        return {"request": {"id": rid, "op": "read", "agent": AGENT, "after": 0},
                "answer": {"id": rid, "ok": True, "messages": messages, "more": False, "replying": False}}

    ask = {"n": 1, "who": "you", "text": ASK, "at": AT}

    def offered(a):
        return {"n": 2, "who": "agent", "text": OFFER, "at": AT + 60, "act": a}

    started_at, stopped_at = AT + 120, AT + 180
    started = offer("answered", 1, started_at, stop_act())
    start = press("start", offer(), 1)
    stop = press("stop", stop_act(), 1)
    not_now = press("not now", offer(), 2)
    asked_stop = {"n": 3, "who": "you", "text": STOP_ASK, "at": AT + 240}

    def stop_offered(a):
        return {"n": 4, "who": "agent", "text": STOP_OFFER, "at": AT + 300, "act": a}

    offer_stop = press("stop offer stop", stop_offer(), 1)
    keep_going = press("stop offer keep going", stop_offer(), 2)
    wrong = "0" * 64

    refused = []
    for code in hub.OWN_WORK_PRESS_CODES:
        sent = press("start " + code, offer(), 3 if code == "unknown" else 1, wrong if code == "changed" else None)
        now = started if code == "answered" else offer()
        refused.append({"code": code, "when": WHEN_CODE[code], "final": True, "line": START_LINES[code],
                        "before": "started" if code == "answered" else "offered", "press": sent,
                        "answer": answer(sent, False, now if code in ("answered", "changed") else None, code),
                        "act_after": now})
    refused_other = []
    for code in hub.OWN_WORK_ANSWER_CODES:
        sent = press("not now " + code, offer(), 3 if code == "unknown" else 2, wrong if code == "changed" else None)
        now = started if code == "answered" else offer()
        refused_other.append({"code": code, "when": WHEN_CODE[code], "final": True, "line": OTHER_LINES[code],
                              "before": "started" if code == "answered" else "offered", "press": sent,
                              "answer": answer(sent, False, now if code in ("answered", "changed") else None, code),
                              "act_after": now})
    refused_stop = []
    for code in hub.OWN_WORK_STOP_CODES:
        sent = press("stop " + code, stop_act(), 2 if code == "unknown" else 1, wrong if code == "changed" else None)
        now = offer("answered", 1, started_at, stop_act("answered", 1, stopped_at)) if code == "answered" else started
        refused_stop.append({"code": code, "when": WHEN_CODE[code], "final": True, "line": OTHER_LINES[code],
                             "before": "stopped" if code == "answered" else "started", "press": sent,
                             "answer": answer(sent, False, now if code in ("answered", "changed") else None, code),
                             "act_after": now})
    spanish = act("offer es", "own_work", hub.OWN_WORK_START, None, stop=None, what=WHAT_ES)
    return {
        "made_by": MADE_BY,
        "about": (
            "W1's own work (UI-API.md 1.414): the plain JSON of each message, which the link seals as "
            "agent-sharing-vectors.json shows for P1's press. 'list' is the app's `list` with `features`: the hub "
            "keeps the names that it knows on the link, at each `list`, and offers own_work only to a person whose "
            "app named own_work in its last `list`; the answer of `list` does not change. An own_work act stands on "
            "the agent's message that offers it, as a question act does (UI-API.md 1.407), with the same keys and "
            "four more: 'work' (the fixed fields: duty, null for a start offer and the duty's number for a stop "
            "offer; what, the agent's words; when, the time in 24 hours and the days, null for every day; zone, the "
            "fleet's time zone), 'hash' (the SHA-256 in hex of the canonical JSON of id, kind, options and work's "
            "four fields: 'hash_input' shows the text of one), 'chosen' and 'at' (the option that answered it and "
            "the time, or null), and 'stop' on an own_work act: null, or after a Start the hub's own Stop of the new "
            "duty, an own_work_stop act with the duty's number. The options are the hub's keys, never words: the app "
            "draws start, not_now, stop and keep_going in its own language. A press is `answer` with the act's id, "
            "the option's number from 1 and the hash that the app received with the act; it never comes from a chat "
            "app. Its answer is {id, ok:true, act} with the act of the card as `read` gives it now (for a Stop of the "
            "Started card: the own_work act, with its stop answered), and the codes answered and changed carry that "
            "act too. A Start press writes no row of the chat. States: open (buttons), answered (by a press: "
            "chosen and at), ended (a newer offer, the end of its duty by another way, the person's removal: no "
            "buttons, and for a stop, the time it ended in at). 'refused' has one case for each code of a Start "
            "press that is not taken, 'refused_other' one for each code of Not now (Keep going has the same), and "
            "'refused_stop' one for each code of a Stop (here the Started card's; a stop offer's has the same): the "
            "link's rate and hold never keep back a Stop. Each case has the state before the press, the press, its "
            "whole answer, the line that the app shows under the press (null: none, the answer's act is drawn), and "
            "the act after it. Every code is final: the same request again, also after a restart, gets the same "
            "body as its first answer, whatever the card is by then, and the next press is a new request. "
            "'spanish' is an offer whose `what` is in Spanish, with the canonical text of its hash: each letter in "
            "UTF-8, never a \\u escape. Each act's id and each duty's number are the hub's, each `at` a time."),
        "limits": {"what_least": hub.OWN_WORK_WHAT[0], "what_most": hub.OWN_WORK_WHAT[1],
                   "person_most": hub.OWN_WORK_PERSON_MOST, "agent_most": hub.OWN_WORK_AGENT_MOST,
                   "days": list(hub.OWN_WORK_DAYS), "numbers_from": 1},
        "options": {"start": list(hub.OWN_WORK_START), "stop_offer": list(hub.OWN_WORK_STOPS),
                    "own_work_stop": list(hub.OWN_WORK_STOP)},
        "hash_input": json.dumps(dict(offer()["work"], id=key("offer"), kind="own_work",
                                      options=list(hub.OWN_WORK_START)),
                                 sort_keys=True, separators=(",", ":"), ensure_ascii=False),
        "list": {"id": request_id("list"), "op": "list", "features": list(features)},
        "offer": read("read offer", [ask, offered(offer())]),
        "start": {"press": start, "answer": answer(start, True, started),
                  "read_after": read("read started", [ask, offered(started)])},
        "stop": {"before": "started", "press": stop,
                 "answer": answer(stop, True, offer("answered", 1, started_at, stop_act("answered", 1, stopped_at)))},
        "not_now": {"before": "offered", "press": not_now,
                    "answer": answer(not_now, True, offer("answered", 2, started_at, None))},
        "stop_offer": {"before": "started",
                       "offer": read("read stop offer", [ask, offered(started), asked_stop,
                                                         stop_offered(stop_offer())]),
                       "stop": {"press": offer_stop, "answer": answer(offer_stop, True,
                                                                      stop_offer("answered", 1, stopped_at)),
                                "read_after": read("read stop offer stopped", [
                                    ask, offered(offer("answered", 1, started_at, stop_act("ended", None, stopped_at))),
                                    asked_stop, stop_offered(stop_offer("answered", 1, stopped_at))])},
                       "keep_going": {"press": keep_going, "answer": answer(keep_going, True,
                                                                            stop_offer("answered", 2, stopped_at)),
                                      "read_after": read("read stop offer kept", [
                                          ask, offered(started), asked_stop,
                                          stop_offered(stop_offer("answered", 2, stopped_at))])}},
        "refused": refused,
        "refused_other": refused_other,
        "refused_stop": refused_stop,
        "spanish": {"act": spanish,
                    "hash_input": json.dumps(dict(spanish["work"], id=spanish["id"], kind="own_work",
                                                  options=list(hub.OWN_WORK_START)),
                                             sort_keys=True, separators=(",", ":"), ensure_ascii=False)},
    }


def python(hub, vault, releases, autopublish):
    return {NAME: make(hub, FEATURES)}
