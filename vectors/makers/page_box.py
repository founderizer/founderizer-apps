"""The `names` of page-box.json: the one name rule of an agent artifact's files (page_names.py), for the apps' tests
(Tests/FleetCoreTests/RestoreTests.swift; the hub's is test_page_store), with the cases of a backup copy's members. A
member of a copy is an artifact's file when it is pages/PG-<id>/<path>, with an id of 1 to 18 digits and no zero in
front, and a path that page_names.path_ok takes: at most 200 characters and 6 parts, each part of ASCII letters,
digits, ".", "_" and "-", of at most 120 characters, with no "." first or last, no Windows device name before its first
".", and none of the refused names or endings in any case of its letters (the files from which a tool takes code or
commands, an AI runtime's instructions and settings, and a deploy's server code, by Door's two rulings of 3 December
2026 on the names in pages/), the last part with an extension that the box serves, and no .js file below a top folder
from which a deploy takes server code (api, functions, netlify). The
hub (page_path_valid, page_backup_member), the helper that sends an artifact's files (fleet.collect_page) and, later,
lifecycle's cleanup read page_names.py; the Mac app's check of a copy (FleetRestore.Manifest.isPageMember) holds the
rule in Swift, which its test holds to this file. Before, the app took any part that was not empty and did not start
with ".", so it showed and sent copies that the hub refused; and the hub and the helper refused AGENTS.md alone, so an
artifact could carry package.json, node_modules or a vite.config.js. Each case says what it is, and this module checks
each one with the hub's own function before it gives it."""

MADE_BY = "app/vectors/makers/page_box.py"
NAME = "page-box.json"
LONGEST = "a" * 100 + "/" + "b" * 95 + ".txt"          # 200 characters
WIDEST = "c" * 116 + ".css"                             # one part of 120 characters
CASES = (
    ("pages/PG-1/index.html", True, "the page of an artifact"),
    ("pages/PG-123456789012345678/index.html", True, "an id of 18 digits"),
    ("pages/PG-7/assets/app.js", True, "a file in a folder"),
    ("pages/PG-7/a/b/c/d/e/f.css", True, "a path of 6 parts"),
    ("pages/PG-7/_x/-y.json", True, "parts that start with _ and -"),
    ("pages/PG-7/data.v2.csv", True, "dots inside a name"),
    ("pages/PG-7/a..txt", True, "two dots inside a name"),
    ("pages/PG-7/agents.md.txt", True, "a name that only starts with agents.md"),
    ("pages/PG-7/fonts/Inter.woff2", True, "a font"),
    ("pages/PG-7/" + LONGEST, True, "a path of 200 characters"),
    ("pages/PG-7/" + WIDEST, True, "a part of 120 characters"),
    ("pages/PG-7/" + LONGEST.replace("b" * 95, "b" * 96), False, "a path of 201 characters"),
    ("pages/PG-7/" + WIDEST.replace("c" * 116, "c" * 117), False, "a part of 121 characters"),
    ("pages/PG-7/a/b/c/d/e/f/g.js", False, "a path of 7 parts"),
    ("pages/PG-0/index.html", False, "the id 0"),
    ("pages/PG-01/index.html", False, "a zero in front of the id"),
    ("pages/PG-1234567890123456789/index.html", False, "an id of 19 digits"),
    ("pages/PG-/index.html", False, "no id"),
    ("pages/PG-\u0661/index.html", False, "a digit that is not ASCII"),
    ("pages/PG-\uff11/index.html", False, "a full-width digit"),
    ("pages/pg-1/index.html", False, "pg- in small letters"),
    ("Pages/PG-1/index.html", False, "Pages with a capital"),
    ("/pages/PG-1/index.html", False, "a slash in front"),
    ("pages/PG-1", False, "no path"),
    ("pages/PG-1/", False, "an empty path"),
    ("pages/PG-1/index.html/", False, "a slash at the end"),
    ("pages/PG-1/a//b.txt", False, "an empty part"),
    ("pages/PG-1/.hidden.txt", False, "a name that starts with a dot"),
    ("pages/PG-1/../x.txt", False, "a part .."),
    ("pages/PG-1/a/./b.txt", False, "a part ."),
    ("pages/PG-1/Agents.MD/x.txt", False, "a folder AGENTS.md, in any case"),
    ("pages/PG-1/index", False, "no extension"),
    ("pages/PG-1/index.", False, "an empty extension"),
    ("pages/PG-1/run.py", False, "an extension that the box does not serve"),
    ("pages/PG-1/index.HTML", False, "an extension in capitals"),
    ("pages/PG-1/a b.txt", False, "a space"),
    ("pages/PG-1/a\\b.txt", False, "a backslash"),
    ("pages/PG-1/caf\u00e9.txt", False, "a letter that is not ASCII"),
    ("pages/PG-1/index.html\n", False, "a line end at the end"),
    ("pages/PG-1/a\u0000.txt", False, "a zero character"),
    ("pages/PG-1/owner-access.key", False, "the name of a copy's key"),
    ("pages/PG-1/x/owner-access.pub.", False, "the name of a copy's key, with a dot after it"),
    ("pages/PG-3/claude.md.txt", True, "a name that only starts with claude.md"),
    ("pages/PG-3/packages.json", True, "a name near package.json"),
    ("pages/PG-3/config.js", True, "config.js alone, with no name before .config.js"),
    ("pages/PG-3/site.configs.js", True, "a name near .config.js"),
    ("pages/PG-3/vite.config.json.txt", True, "a name that only holds .config.json"),
    ("pages/PG-3/Webpack.CONFIG.json", False, "a name that ends in .config.json, in capitals"),
    ("pages/PG-3/astro.config.js/index.html", False, "a folder that ends in .config.js"),
    ("pages/PG-4/gulpfile.js./index.js", False, "a folder gulpfile.js with a last dot, which Windows drops"),
    ("pages/PG-4/a./x.txt", False, "a folder with a last dot"),
    ("pages/PG-4/a /x.txt", False, "a folder with a last space"),
    ("pages/PG-4/a.b/x.txt", True, "a folder with a dot inside"),
    ("pages/PG-4/con.js", False, "a Windows device name: con"),
    ("pages/PG-4/NUL.txt", False, "a Windows device name in capitals: NUL"),
    ("pages/PG-4/assets/Lpt1/a.css", False, "a folder with a Windows device name: lpt1"),
    ("pages/PG-4/com0.json", False, "a Windows device name: com0"),
    ("pages/PG-4/aux.min.js", False, "a Windows device name before the first dot: aux"),
    ("pages/PG-4/prn/index.html", False, "a folder with a Windows device name: prn"),
    ("pages/PG-4/console.js", True, "a name that starts with con"),
    ("pages/PG-4/com10.txt", True, "com and two digits"),
    ("pages/PG-4/conf.js", True, "conf.js alone, with no name before .conf.js"),
    ("pages/PG-4/Karma.CONF.js", False, "a name that ends in .conf.js, in capitals"),
    ("pages/PG-4/tauri.conf.json", False, "a name that ends in .conf.json"),
    ("pages/PG-4/x.conf.txt", True, "a name that holds .conf before another extension"),
    ("pages/PG-5/api/x.js", False, "a .js file below a top folder api: a deploy's server code"),
    ("pages/PG-5/api/data.json", True, "a .json file below a top folder api"),
    ("pages/PG-5/assets/api/x.js", True, "a .js file below a folder api that is not a top folder"),
    ("pages/PG-5/FUNCTIONS/a/b.js", False, "a .js file deeper below a top folder functions, in capitals"),
    ("pages/PG-5/Netlify/edge-functions/a.js", False, "a .js file below a top folder netlify"),
    ("pages/PG-5/netlify/style.css", True, "a .css file below a top folder netlify"),
    ("pages/PG-5/functions.js", True, "a file functions.js at the top"),
    ("pages/PG-5/api.js", True, "a file api.js at the top"),
)


def refused_cases(rule):
    """For each refused name: a file, a folder, its letters in capitals (the extension as written), a folder in
    capitals, below another folder, and a folder with a last dot (which Windows drops)."""
    for group, names in sorted(rule.REFUSED_NAMES.items()):
        for name in sorted(names):
            stem, dot, ext = name.rpartition(".")
            shout = stem.upper() + dot + ext if stem else name.upper()
            yield f"pages/PG-3/{name}", False, f"{group}: {name}, a file"
            yield f"pages/PG-3/{name}/index.html", False, f"{group}: {name}, a folder"
            yield f"pages/PG-3/assets/{shout}", False, f"{group}: {name} in capitals, a file in a folder"
            yield (f"pages/PG-3/assets/{name.upper()}/app.js", False,
                   f"{group}: {name} in capitals, a folder in a folder")
            yield f"pages/PG-3/{name}./index.html", False, f"{group}: {name} with a last dot, a folder"


def python(hub, vault, releases, autopublish):
    rule = hub.page_names
    instructions, tools = set(rule.REFUSED_NAMES["instructions"]), set(rule.REFUSED_NAMES["tools"])
    if set(rule.REFUSED_NAMES) != {"deploy", "instructions", "tools"} or \
            not {"agents.md", "claude.md", ".claude", ".vscode", "crush.json"} <= instructions or \
            not {"node_modules", "package.json", "firebase.json"} <= tools or \
            set(rule.REFUSED_NAMES["deploy"]) != {"_worker.js", "middleware.js"} or \
            set(rule.REFUSED_ENDINGS) != {".config.js", ".config.json", ".conf.js", ".conf.json"} or \
            not {"con", "nul", "com9", "lpt0"} <= rule.DEVICES or rule.DEPLOY_TOPS != {"api", "functions", "netlify"}:
        raise SystemExit("page-box.json: page_names' refused names are not the groups of Door's rulings")
    cases = CASES + tuple(refused_cases(rule))
    for name, member, why in cases:
        if hub.page_backup_member(name) is not member:
            raise SystemExit(f"page-box.json: the hub's rule (page_backup_member) gives {not member} for {name!r}, "
                             f"{why}")
    widest = 120
    if not (rule.PART.fullmatch("c" * widest) and not rule.PART.fullmatch("c" * (widest + 1))):
        raise SystemExit("page-box.json: page_names' part of a path is not at most 120 characters")
    return {NAME: {
        "made_by": MADE_BY,
        "names": {
            "about": "A member of a backup copy is an artifact's file when it is pages/PG-<id>/<path>: an id of 1 to "
                     "18 digits with no zero in front, and a path of at most `longest` characters and `depth` "
                     "parts, each part of ASCII letters, digits, \".\", \"_\" and \"-\" (the pattern `part`), of at "
                     "most `part_longest` characters, with no \".\" first or last, with no name of `devices` as its "
                     "text before its first \".\", and in no case of its letters one of `refused` or a name that "
                     "ends in one of `refused_endings`; the last part ends in one of `extensions`, as written; and "
                     "no file whose extension is `deploy_extension` is below a first part that is one of "
                     "`deploy_tops`, in any case. `refused` holds the files from which a tool that a session runs in "
                     "the folder takes code or commands, an AI runtime's instructions and settings, which a later "
                     "session there reads as its rules, and a deploy's server code: no part of a path, a file or a "
                     "folder, takes one at any depth. `devices` are Windows' device names, in small letters. "
                     "page_names.py holds the rule for the hub's restore (page_backup_member), for the files of a "
                     "version (page_path_valid) and for the helper that sends them (fleet.collect_page); the Mac app's "
                     "check of a copy (FleetRestore.Manifest.isPageMember) is tested against this file. The rule's "
                     "limit: a tool that reads another name, or that loads what a page file names in its content (a "
                     "CSS file's @plugin or @config line for Tailwind, for example), run by a session's own choice in "
                     "a page folder, can still run a file that another session put there.",
            "longest": rule.PATH_MAX,
            "depth": rule.DEPTH,
            "part": rule.PART.pattern,
            "part_longest": widest,
            "extensions": sorted(rule.EXTENSIONS),
            "refused": {group: sorted(names) for group, names in rule.REFUSED_NAMES.items()},
            "refused_endings": list(rule.REFUSED_ENDINGS),
            "devices": sorted(rule.DEVICES),
            "deploy_tops": sorted(rule.DEPLOY_TOPS),
            "deploy_extension": rule.DEPLOY_EXTENSION,
            "members": [{"name": name, "member": member, "why": why} for name, member, why in cases],
        },
    }}
