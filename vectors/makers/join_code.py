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
import urllib.parse

MADE_BY = "app/vectors/makers/join_code.py"
NAME = "join-code.json"
PORT = 8765
NETWORK = ipaddress.ip_network("100.64.0.0/10")
GENERATOR = 0b1011      # x^3 + x + 1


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
    """The 22 bits of the hub's address in 100.64.0.0/10, or None for a hub that the rule does not take: http, a dotted
    IPv4 address in its own form, the port 8765, and no path, user, query or fragment."""
    try:
        parts = urllib.parse.urlsplit(hub)
        port = parts.port
    except ValueError:
        return None
    host = parts.netloc.rsplit(":", 1)[0] if parts.netloc.count(":") == 1 else None
    if parts.scheme != "http" or port != PORT or parts.username or parts.password or parts.query or \
            parts.fragment or parts.path not in ("", "/") or not host:
        return None
    try:
        address = ipaddress.IPv4Address(host)
    except ValueError:
        return None
    if str(address) != host or address not in NETWORK:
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
    """(hub, code) of 13 characters, (None, code) of 8, None for anything else: spaces and hyphens drop out, and the
    case does not count."""
    values = []
    for ch in typed.upper():
        if ch.isspace() or ch == "-":
            continue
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
            ("an address with a zero in front of a number", "http://100.084.1.20:8765", a)]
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
    ]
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
                 "zeros). Any other hub (another port, a name, https, an address outside the network, a path) keeps "
                 "the code of 8. A reader drops spaces and hyphens, takes small letters as capitals, refuses any other "
                 "character, takes 8 characters as a code for the hub that it knows, and 13 as a hub and a code when "
                 "the check bits match; anything else it refuses before any request.",
        "made_by": MADE_BY, "alphabet": alphabet, "port": PORT, "network": str(NETWORK), "polynomial": "1011",
        "shown": shown_cases, "read": accepted, "refused": refused,
        "single_changes": {"of": first, "changes": len(singles), "refused": caught}}}
