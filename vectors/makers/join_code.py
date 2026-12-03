"""The code that carries its hub (F7 B3 of the owner's feedback of 22 November 2026; the owner's answer of that day: "The code
carries the hub's address: 13 characters, nothing new leaves the fleet"): the one file join-code.json, which the Mac's
tests (Tests/FleetCoreTests/PairingCodeVectorsTests.swift), the phone's and the PC's tests read.

The rule is FleetCore's `PairingCode` (OwnerDevices.swift). This module writes it a second time, in Python, with the hub's
own alphabet (hub.LINK_ALPHABET), and checks each code that it gives with the hub's own reading of a typed code
(enroll_device takes the letters and digits of the text, in capitals): a device sends the hub the 8 characters that the
hub made, and the hub does not change. Nothing is random: each address and each code comes from a fixed label."""
import hashlib
import ipaddress
import re

MADE_BY = "app/vectors/makers/join_code.py"
NAME = "join-code.json"
PORT = 8765
NETWORK = ipaddress.ip_network("100.64.0.0/10")
GENERATOR = 0b1011      # x^3 + x + 1
# The white space that a reader drops between the groups of a code, with "-": Unicode's White_Space characters, which
# are the set of .NET's char.IsWhiteSpace on the PC (PairingCode.cs). Python's isspace also takes U+001C to U+001F.
WHITE_SPACE = frozenset(
    "\t\n\x0b\x0c\r \x85\xa0\u1680\u2028\u2029\u202f\u205f\u3000" + "".join(map(chr, range(0x2000, 0x200b))))


def crc3(bits):
    """The remainder of the bits, followed by three zeros, divided by x^3 + x + 1."""
    remainder = 0
    for bit in list(bits) + [0, 0, 0]:
        remainder = remainder << 1 | bit
        if remainder & 0b1000:
            remainder ^= GENERATOR
    return remainder


def check(place, values):
    """The 3 check bits: the CRC-3 of the 22 bits of the place, then the 5 bits of each character of the code, each
    from its highest bit."""
    bits = [place >> (21 - i) & 1 for i in range(22)]
    for value in values:
        bits += [value >> (4 - i) & 1 for i in range(5)]
    return crc3(bits)


def place(hub):
    """The 22 bits of the hub's address in 100.64.0.0/10, or None for a hub that the rule does not take. The rule takes
    only the text http://<the address's own dotted form>:8765, with one "/" at its end or none, as PairingCode.cs on
    the PC reads it: no other form of the address (one number, hexadecimal, three numbers, a zero in front of a
    number, percent-encoded digits), no other port or form of it (08765), no "HTTP", no path, user, query or fragment,
    also an empty one, and no space. A URL reader takes most of those as the same hub, and the 13 characters would
    then give back another text."""
    found = re.fullmatch(r"http://([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3}):%d/?" % PORT, hub)
    if not found or any(len(part) > 1 and part[0] == "0" or int(part) > 255 for part in found.groups()):
        return None
    address = ipaddress.IPv4Address(".".join(found.groups()))
    if address not in NETWORK:
        return None
    return int(address) - int(NETWORK.network_address)


def shown(alphabet, hub, code):
    """What a device types for the hub's `code` (XXXX-XXXX): 13 characters for a hub that the rule takes, else
    `code`."""
    found = place(hub)
    if found is None or not re.fullmatch(f"[{alphabet}]{{4}}-[{alphabet}]{{4}}", code):
        return code
    values = [alphabet.index(ch) for ch in code if ch != "-"]
    head = found << 3 | check(found, values)
    return "".join(alphabet[head >> (20 - 5 * i) & 31] for i in range(5)) + "-" + code


def read(alphabet, typed):
    """(hub, code) of 13 characters, (None, code) of 8, None for anything else. It reads one code point at a time, as
    the PC does: "-" and WHITE_SPACE drop out, only a to z become capitals, and every other character outside the
    alphabet is refused. A wider rule reads other characters as letters of the code: an upper case makes the sharp s SS
    and the long s S, a comparison by canonical equivalence takes the Kelvin sign as K, and a reader of whole
    characters drops a space with a combining mark."""
    values = []
    for ch in typed:
        if ch == "-" or ch in WHITE_SPACE:
            continue
        if "a" <= ch <= "z":
            ch = chr(ord(ch) - 32)
        if ch not in alphabet:
            return None
        values.append(alphabet.index(ch))
    as_code = lambda v: "".join(alphabet[x] for x in v[:4]) + "-" + "".join(alphabet[x] for x in v[4:])
    if len(values) == 8:
        return None, as_code(values)
    if len(values) != 13:
        return None
    head = 0
    for value in values[:5]:
        head = head << 5 | value
    if head & 7 != check(head >> 3, values[5:]):
        return None
    return f"http://{ipaddress.IPv4Address(int(NETWORK.network_address) + (head >> 3))}:{PORT}", as_code(values[5:])


def fixed(label, alphabet):
    """A code of 8 characters and an address of the network, from a fixed label."""
    raw = hashlib.sha256(("founderizer join code: " + label).encode()).digest()
    code = "".join(alphabet[b & 31] for b in raw[:8])
    address = ipaddress.IPv4Address(int(NETWORK.network_address) + (int.from_bytes(raw[8:12], "big") & 0x3FFFFF))
    return f"http://{address}:{PORT}", code[:4] + "-" + code[4:]


def python(hub, vault, releases, autopublish):
    alphabet = hub.LINK_ALPHABET
    if len(alphabet) != 32 or len(set(alphabet)) != 32:
        raise SystemExit("hub.LINK_ALPHABET is no longer 32 characters: the 13 characters need 5 bits each")
    _, a = fixed("one", alphabet)
    _, b = fixed("two", alphabet)
    _, c = fixed("three", alphabet)
    made = [("the app's own example address", "http://100.84.1.20:8765", a),
            ("the first address of 100.64.0.0/10", "http://100.64.0.0:8765", b),
            ("the last address of 100.64.0.0/10", "http://100.127.255.255:8765", c),
            ("a hub written with a slash at its end", "http://100.100.100.100:8765/", a)]
    made += [(f"example {n}",) + fixed(f"example {n}", alphabet) for n in range(1, 17)]
    kept = [("another port", "http://100.84.1.20:9000", a),
            ("no port", "http://100.84.1.20", a),
            ("a name", "http://hub.example.ts.net:8765", a),
            ("https", "https://100.84.1.20:8765", a),
            ("the address before 100.64.0.0/10", "http://100.63.255.255:8765", a),
            ("the address after 100.64.0.0/10", "http://100.128.0.0:8765", a),
            ("an address of another network", "http://192.0.2.10:8765", a),
            ("an IPv6 address of Tailscale", "http://[fd7a:115c:a1e0::1]:8765", a),
            ("a path", "http://100.84.1.20:8765/hub", a),
            ("a user", "http://owner@100.84.1.20:8765", a),
            ("a query", "http://100.84.1.20:8765?x=1", a),
            ("an address with a zero in front of a number", "http://100.084.1.20:8765", a),
            # The same address in a text that a URL reader can take as it: only the address's own dotted form, as
            # written, gives back the same hub.
            ("the address as one number", "http://1683226900:8765", a),
            ("the address in hexadecimal", "http://0x64.0x54.0x1.0x14:8765", a),
            ("the address in three numbers", "http://100.84.276:8765", a),
            ("an address with percent-encoded digits", "http://100.84.1.%32%30:8765", a),
            ("two slashes as the path", "http://100.84.1.20:8765//", a),
            ("a zero in front of the port", "http://100.84.1.20:08765", a),
            ("the scheme in capitals", "HTTP://100.84.1.20:8765", a),
            ("an empty query", "http://100.84.1.20:8765?", a),
            ("an empty fragment", "http://100.84.1.20:8765#", a)]
    shown_cases = []
    for name, hub_url, code in made:
        text = shown(alphabet, hub_url, code)
        hub_back, code_back = read(alphabet, text)
        if len(text) != 15 or code_back != code or hub_back != hub_url.rstrip("/"):
            raise SystemExit(f"{name}: {text} does not read back as {hub_url} and {code}")
        if re.sub(r"[^A-Z0-9]", "", code_back.upper()) != code.replace("-", ""):
            raise SystemExit(f"{name}: the hub would not read {code_back} as its own code")
        shown_cases.append({"name": name, "hub": hub_url, "code": code, "shown": text,
                            "reads_as": {"hub": hub_back, "code": code_back}})
    for name, hub_url, code in kept:
        if shown(alphabet, hub_url, code) != code:
            raise SystemExit(f"{name}: the rule takes {hub_url}")
        shown_cases.append({"name": name, "hub": hub_url, "code": code, "shown": code, "reads_as": None})

    first = shown_cases[0]["shown"]
    plain = first.replace("-", "")

    def changed(at, test=lambda found: found is None):
        """The first change of the character at `at` (in the order of the alphabet) whose reading passes `test`."""
        for ch in alphabet:
            text = plain[:at] + ch + plain[at + 1:]
            if ch != plain[at] and test(read(alphabet, text)):
                return text[:5] + "-" + text[5:9] + "-" + text[9:]
        raise SystemExit(f"no change of character {at} passes the test")

    swapped = next(f"{p[:5]}-{p[5:9]}-{p[9:]}" for i in range(12)
                   for p in [plain[:i] + plain[i + 1] + plain[i] + plain[i + 2:]]
                   if plain[i] != plain[i + 1] and read(alphabet, p) is None)
    first_hub = shown_cases[0]["reads_as"]["hub"]
    unseen = changed(2, lambda found: found is not None and found[0] != first_hub)
    accepted = [
        {"name": "the code as the Mac shows it", "typed": first, "hub": first_hub, "code": a},
        {"name": "small letters and spaces", "typed": f"{first[:5].lower()} {first[6:10].lower()} {first[11:].lower()}",
         "hub": first_hub, "code": a},
        {"name": "no hyphens", "typed": plain, "hub": first_hub, "code": a},
        {"name": "hyphens in other places, and spaces at the ends", "typed": f"  {plain[:2]}-{plain[2:7]}-{plain[7:]} ",
         "hub": first_hub, "code": a},
        {"name": "8 characters: a code for the hub that the device knows", "typed": a.lower().replace("-", " "),
         "hub": None, "code": a},
        {"name": "a typing fault that the three check bits do not see (about 3 in 31 of a character's changes): it "
                 "reads as another hub, which then does not answer", "typed": unseen,
         "hub": read(alphabet, unseen)[0], "code": read(alphabet, unseen)[1]},
        {"name": "each white space that a reader drops, between the groups", "hub": first_hub, "code": a,
         "typed": first[:5] + "".join(sorted(WHITE_SPACE)) + first[6:10] + "-" + first[11:]},
    ]
    eight = a.replace("-", "")
    refused = [
        {"name": "the check character changed", "typed": changed(4)},
        {"name": "a character of the address changed", "typed": changed(1)},
        {"name": "a character of the code changed", "typed": changed(10)},
        {"name": "two characters side by side swapped", "typed": swapped},
        {"name": "12 characters", "typed": first[:-1]},
        {"name": "14 characters", "typed": first + alphabet[0]},
        {"name": "7 characters", "typed": a[:-1]},
        {"name": "9 characters", "typed": a + alphabet[0]},
        {"name": "the letter O, which the alphabet does not have", "typed": "O" + first[1:]},
        {"name": "the digit 0", "typed": "0" + first[1:]},
        {"name": "the letter I", "typed": "I" + first[1:]},
        {"name": "the digit 1", "typed": "1" + first[1:]},
        {"name": "dots in place of hyphens", "typed": first.replace("-", ".")},
        {"name": "nothing", "typed": ""},
        # Characters that a wider rule reads as letters or spaces of the code, so that each one gives a code of 8 there.
        {"name": "the sharp s, which an upper case makes SS", "typed": "\u00df" + eight[2:]},
        {"name": "the long s, which an upper case makes S", "typed": "\u017f" + eight[1:]},
        {"name": "the ligature ff, which an upper case makes FF", "typed": "\ufb00" + eight[2:]},
        {"name": "the ligature st, which an upper case makes ST", "typed": "\ufb06" + eight[2:]},
        {"name": "the Kelvin sign, which a comparison by canonical equivalence takes as K",
         "typed": "\u212a" + eight[1:]},
        {"name": "a space with a combining mark, which a reader of whole characters (graphemes) drops as one space",
         "typed": eight[:4] + " \u0301" + eight[4:]},
        {"name": "the separator U+001C, which Python's isspace takes as a space",
         "typed": eight[:4] + "\x1c" + eight[4:]},
    ]
    for case in accepted:
        found = read(alphabet, case["typed"])
        if found != (case["hub"], case["code"]):
            raise SystemExit(f"{case['name']}: {case['typed']!r} reads as {found}")
    for case in refused:
        if read(alphabet, case["typed"]) is not None:
            raise SystemExit(f"{case['name']}: {case['typed']!r} is taken")
    singles = [plain[:i] + ch + plain[i + 1:] for i in range(13) for ch in alphabet if ch != plain[i]]
    caught = sum(read(alphabet, text) is None for text in singles)
    return {NAME: {
        "about": "The code that carries its hub (FleetCore PairingCode, F7 B3): for a hub at http://<an IPv4 address in "
                 "100.64.0.0/10>:8765 the Mac shows 13 characters, AAAAA-CCCC-CCCC: 5 for the address, then the hub's "
                 "own code of 8, which is what a device sends to POST /ui/owner/enroll. Each character is 5 bits, its "
                 "place in alphabet. The 5 hold 25 bits, highest first: the 22 bits of the address minus 100.64.0.0, "
                 "then 3 check bits: the CRC-3 with x^3 + x + 1 (1011) of those 22 bits followed by the 40 bits of "
                 "the code's 8 characters, each from its highest bit (the remainder of those 62 bits followed by three "
                 "zeros). Only the hub's text http://<the address's own dotted form>:8765, with one / at its end or "
                 "none, gives 13 characters; any other text keeps the code of 8: another port or another form of it "
                 "(08765), a name, https or HTTP, an address outside the network or in another form (one number, "
                 "hexadecimal, three numbers, a zero in front of a number, percent-encoded digits), a path, a user, a "
                 "query or a fragment, also an empty one. A reader reads one code point at a time: it drops - and "
                 "Unicode's White_Space characters (U+0009 to U+000D, U+0020, U+0085, U+00A0, U+1680, U+2000 to "
                 "U+200A, U+2028, U+2029, U+202F, U+205F, U+3000), takes only a to z as capitals, and refuses every "
                 "other character outside the alphabet (no wider upper case, no canonical equivalence, no whole "
                 "characters of several code points). It takes 8 characters as a code for the hub that it knows, and "
                 "13 as a hub and a code when the check bits match; anything else it refuses before any request.",
        "made_by": MADE_BY, "alphabet": alphabet, "port": PORT, "network": str(NETWORK), "polynomial": "1011",
        "shown": shown_cases, "read": accepted, "refused": refused,
        "single_changes": {"of": first, "changes": len(singles), "refused": caught}}}
