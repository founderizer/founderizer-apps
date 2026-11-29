"""The vectors of a person's press of an agent's option (P1 T2: p1-today.md section 4, rules 2 to 6 and 11; UI-API.md
1.407): the one file act-press-vectors.json, which the apps of a company's people read (the Mac, Windows, the iPhone
and Android). It holds the plain JSON of each message inside the link's sealed messages: the agent's question as
`read` gives it, with its act and options; the press that an app sends (`answer`); the hub's answer; each code of a
press that is not taken, with the press that gets it, its body and the act as `read` gives it after it; and the chat
after the press. agent-sharing-vectors.json holds the sealed form of the same messages (its entries `read with
options`, `answer`, `answer answer` and `answer refused <code>`).

test_teams_person_links.Presses holds the file to its digest, and each body to what the hub answers to the same
press, in the same chat, on a joined device: the act's key, which the hub makes at random, is the one value that it
puts in place of the file's. Example names only."""
import hashlib
import uuid

MADE_BY = "app/vectors/makers/act_press.py"
NAME = "act-press-vectors.json"
ACT_KEY = hashlib.sha256(b"fz-link vector act").hexdigest()[:16]      # as agent_sharing.py's ACT_KEY
AGENT, QUESTION, HELLO = "atlas", "Which day suits you for the review?", "Hello"
OPTIONS, RECOMMENDED = ["Thursday", "Friday"], 2
AT = 1_763_000_000              # the time of the first row of the chat; each row of `read` has its own `at`
# What the app shows under a press that is not taken (UI-API.md 1.407; spec 7.2's lines), and when each code comes, as
# the hub's test makes each one.
LINES = {"unknown": "Not sent.", "answered": None, "paused": "Not sent. <label> cannot chat now.",
         "slow": "Not sent.", "held": "Not sent.", "busy": "Not sent.",
         "cannot_chat": "Not sent. <label> cannot chat now.", "limit": "Not sent. You reached today's limit."}
WHEN = {"unknown": "the press names an option that the act does not have (option 3 of 2); also a key that is no act "
                   "of this person, a key of another form, and an act that ended",
        "answered": "the act has its answer already: here a second press after the first one",
        "paused": "the owner turned Pause all on",
        "slow": "the link sent more than 20 messages and presses in the last minute",
        "held": "the link is held until the day ends, because a saved secret was sent",
        "busy": "the day's count of all links is full",
        "cannot_chat": "the owner paused the conversation; also an agent that cannot chat now, a role with tools off "
                       "and a person whose access with the agent is narrowed",
        "limit": "the person's own daily limit is reached"}


def request_id(label):
    return str(uuid.UUID(bytes=hashlib.sha256(b"fz act-press vector " + label.encode()).digest()[:16], version=4))


def act(state):
    return {"id": ACT_KEY, "kind": "question", "state": state, "options": list(OPTIONS), "recommended": RECOMMENDED}


def make(codes, options_most, label_most):
    read_id = request_id("read")
    chat = [{"n": 1, "who": "you", "text": HELLO, "at": AT},
            {"n": 2, "who": "agent", "text": QUESTION, "at": AT + 60, "act": act("open")}]
    press = {"id": request_id("press"), "op": "answer", "act": ACT_KEY, "option": 1}
    refused = []
    for code in codes:
        sent = dict(press, id=request_id("press " + code), option=3 if code == "unknown" else
                    2 if code == "answered" else 1)
        refused.append({"code": code, "when": WHEN[code], "final": True, "line": LINES[code], "press": sent,
                        "answer": {"id": sent["id"], "ok": False, "code": code},
                        "act_after": act("answered" if code == "answered" else "open")})
    return {
        "made_by": MADE_BY,
        "about": (
            "P1's press (UI-API.md 1.407): the plain JSON of each message, which the link seals as "
            "agent-sharing-vectors.json shows. 'offer' is the request and the answer of `read` whose agent's message "
            "carries a question act with options: options are 2 to options_most labels of one line, at most "
            "label_most characters each, as the hub keeps them, and recommended is the number of one of them, counted "
            "from 1. 'press' is the app's `answer`: the act's id and the option's number, counted from 1, never words, "
            "with a request id of its own. 'answer' is the hub's answer when the press is taken: n is the press's row "
            "in the chat, which `read` then serves as the member's own message with the label as its text "
            "('read_after'; the act is answered there). 'refused' has one case for each code of a press that is not "
            "taken, in the order of the table: the press that gets it, the answer, the line that the app shows under "
            "the press (null: none, the act is answered), and the act as `read` gives it after it. Every code is "
            "final, slow too: the same request again gets the same answer, and the app's next press is a new request "
            "with a new id. The act's id is random on a hub; each `at` is the row's time."),
        "limits": {"options_least": 2, "options_most": options_most, "label_most": label_most, "numbers_from": 1},
        "offer": {"request": {"id": read_id, "op": "read", "agent": AGENT, "after": 0},
                  "answer": {"id": read_id, "ok": True, "messages": chat, "more": False, "replying": False}},
        "press": press,
        "answer": {"id": press["id"], "ok": True, "n": 3},
        "read_after": {"request": {"id": request_id("read after"), "op": "read", "agent": AGENT, "after": 0},
                       "messages": [chat[0], dict(chat[1], act=act("answered")),
                                    {"n": 3, "who": "you", "text": OPTIONS[0], "at": AT + 120}]},
        "refused": refused,
    }


def python(hub, vault, releases, autopublish):
    return {NAME: make(hub.ACT_PRESS_CODES, hub.ACT_OPTIONS_MOST, hub.ACT_LABEL_MOST)}
