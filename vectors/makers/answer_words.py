"""The vectors of the compare of typed words with an option's words (owner API 1.404, the card with steps): the hub's
door_answer_words, which keeps the letters and digits in one case (Python's str.casefold) and puts one space where
marks, quotes, underscores or spaces stood between them. On a card with steps the hub refuses typed words that are an
option's words by this compare (need_step_answer), and the owner's own apps send such words as that option's press,
so that he never meets that refusal: each app's compare must give the same answer for each pair here.

answer-words.json is read by the hub's test (test_needs_options.Steps) and, with the apps' pieces of the card with
steps, by the Mac's, the iPhone's and the PC's tests. Each pair is checked with the hub's own code before it is
written. The words are examples."""

MADE_BY = "app/vectors/makers/answer_words.py"
NAME = "answer-words.json"

# (typed, option): the hub's compare says whether they are the same
PAIRS = [("Yes", "Yes"), ("yes", "Yes"), ("  yes. ", "Yes"), ("YES!", "Yes"), ("\"Yes\"", "Yes"),
         ("tess", "Tess"), ("Yes: add it on worker-1", "Yes: add it on worker-1"),
         ("yes add it on worker 1", "Yes: add it on worker-1"), ("Yes, add it on worker_1", "Yes: add it on worker-1"),
         ("Yes -- add it, on worker-1!", "Yes: add it on worker-1"), ("Tonight", "tonight."),
         ("Yes please", "Yes"), ("No", "Yes"), ("Nico", "Nicolas"), ("Ok", "Yes"), ("yes1", "Yes 1"),
         ("Si", "S\u00ed"), ("...", "Yes"), ("", "Yes"), ("Box 10", "Box 1"),
         # where an app's own lower case can differ from Python's: casefold gives "ss" for "\u00df", which Swift's
         # lowercased() and C#'s ToLowerInvariant() keep. (A decomposed "i\u0301" is not here: Python's compare drops
         # its mark, Swift's == does not, and an app that says "same" where the hub does not only sends a press,
         # which the hub takes.)
         ("STRASSE", "Stra\u00dfe"),
         # Swift's lowercased() keeps the ligature "\ufb01" and the micro sign "\u00b5"; Python's casefold gives "fi" and
         # the Greek mu "\u03bc", so an app's own compare must fold by casefold's table too (App shell, 29 November 2026)
         ("\ufb01le", "file"), ("\u00b5s", "\u03bcs")]


def python(hub, vault, releases, autopublish):
    pairs = []
    for typed, option in PAIRS:
        said, offered = hub.door_answer_words(typed), hub.door_answer_words(option)
        pairs.append({"typed": typed, "option": option, "typed_words": said, "option_words": offered,
                      "same": bool(said) and said == offered})
    if not any(p["same"] for p in pairs) or all(p["same"] for p in pairs):
        raise SystemExit("answer-words.json needs pairs that are the same and pairs that are not")
    return {NAME: {"about": "Typed words against an option's words, by the hub's compare (hub.door_answer_words): the "
                            "letters and digits in one case (Python's str.casefold), with one space where marks, "
                            "quotes, underscores or spaces stood between them, and no space at either end. Words "
                            "that give no letter or digit are the same as nothing. On a card with steps, the hub "
                            "refuses typed words that are the same as an option of the question at hand, and the "
                            "owner's apps send such words as that option's press.",
                   "made_by": MADE_BY, "pairs": pairs}}
