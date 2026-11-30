"""Writes the stand-in readings of each state of the manager's setup (piece U3, Fleet/SetupStandIn.cs of a proofs'
build) and of an agent's setup in its chat's place (pieces U6a and U5c): a folder for each state, with servers.json,
machines.json, fleet.json and team.json, in the shapes that the library's decoders of GET /ui/servers, /ui/machines and
/ui/team take. Example data only (set 8's worker-2 and KDRT-7QXP). README.md, "The manager's setup against a stand-in".

    python3 -I app/windows/vm/setup_states.py <folder>
    app/windows/vm/vm.sh copy <folder>/install/servers.json <folder>/install/machines.json \\
        <folder>/install/fleet.json <folder>/install/team.json vm:C:/fz/u3/readings/"""
import json
import os
import sys

out = sys.argv[1]
hub_row = {"name": "worker-1", "hub": True, "joined": True, "agents": [], "available": False, "why": []}
team = {"db": "db-1", "revision": "a" * 40, "sha256": "b" * 64, "lines": [{"agent": "juno", "role": "manager"}], "open_tasks": {}}


def servers(agents, available, job=None):
    row = {"name": "worker-2", "hub": False, "joined": True, "agents": agents, "available": available, "why": []}
    if job:
        row["job"] = job
    return {"db": "db-1", "time": 1763700100, "servers": [hub_row, row]}


def machines(runtime=None, signed_in=False, login=None):
    if runtime is None:
        return {"db": "db-1", "machines": []}
    machine = {"agent": "juno", "machine": "worker-2", "role": "manager", "update": {"state": "current"}, "security": {}, "os": {},
               "reported_at": 1763700090, "stale": False, "runtime": {"name": runtime, "signed_in": signed_in}}
    if login:
        machine["login"] = login
    return {"db": "db-1", "machines": [machine]}


def fleet(runtime="claude", **more):
    return {"runtime": runtime, "title": "Fleet Manager", "alive": "", **more}


def iris_servers(job):
    row = {"name": "worker-3", "hub": False, "joined": True, "agents": ["iris"], "available": False, "why": []}
    if job:
        row["job"] = job
    return {"db": "db-1", "time": 1763700100, "servers": [hub_row, row]}


def iris_job(state, step, **more):
    return {"id": 9, "kind": "install", "state": state, "created": 1763700000, "updated": 1763700090, "agent": "iris",
            "runtime": "claude", "step": step, **more}


def iris_machines(signed_in, login=None, check=None, verify=None):
    if signed_in is None:
        return {"db": "db-1", "machines": []}
    machine = {"agent": "iris", "machine": "worker-3", "role": "worker", "update": {"state": "current"}, "security": {},
               "os": {}, "reported_at": 1763700090, "stale": False, "settings_pending": False, "revision": "a" * 40,
               "runtime": {"name": "claude", "signed_in": signed_in}}
    for name, value in (("login", login), ("check", check), ("verify", verify)):
        if value:
            machine[name] = value
    return {"db": "db-1", "desired_revision": "a" * 40, "machines": [machine]}


def iris_check(number, state):
    check = {"id": number, "state": state, "requested_at": 1763700095}
    if state == "completed":
        check["completed_at"] = 1763700098
    return check


def iris_verify(check):
    """The result of a check that did not pass: a login that the vault does not have."""
    return {"check": check, "checked_at": 1763700098, "revision": "a" * 40, "holds": True, "items": [
        {"kind": "service", "ref": "fleet_service", "state": "ok", "detail": "", "required": True},
        {"kind": "login", "ref": "shop_login", "state": "missing", "detail": "The vault has no such login.", "required": True}]}


def iris_fleet(active=False):
    return {"agent": "iris", "role": "worker", "runtime": "claude", "title": "Support", "alive": "", "active": active}


job = {"id": 7, "kind": "install", "state": "running", "created": 1763700000, "updated": 1763700090, "agent": "juno",
       "runtime": "claude", "step": "runtime", "steps": ["user", "checkout", "runtime", "service"]}
claude_login = {"id": 7, "runtime": "claude", "state": "needs_owner", "started_at": 1763700000, "updated_at": 1763700060,
                "wants_code": True, "url": "https://claude.ai/oauth/authorize?code=true"}
codex_login = {"id": 7, "runtime": "codex", "state": "needs_owner", "started_at": 1763700000, "updated_at": 1763700060,
               "wants_code": False, "url": "https://auth.openai.com/codex/device", "shows_code": "KDRT-7QXP"}
states = {
    # picture 18: the install on worker-2, at its third step
    "install": (servers(["juno"], False, job), machines(), fleet()),
    # picture 19: Claude Code's sign-in waits for its code
    "claude": (servers(["juno"], False), machines("claude", False, claude_login), fleet()),
    # picture 20: Codex's device code
    "codex": (servers(["juno"], False), machines("codex", False, codex_login), fleet("codex")),
    # no picture: signed in, the manager's session starts
    "settingup": (servers(["juno"], False), machines("claude", True), fleet()),
    # no picture: a manager with no server yet and no provider chosen, the server that joined for it there
    "provider": (servers([], True), machines(), fleet(joined="worker-2")),
    # no picture: the manager runs, and its chat takes the page
    "runs": (servers(["juno"], False), machines("claude", True), fleet(alive="manager")),
    # piece U3b: a hub whose first run did not ask (the fleet's shape, no kept step, the manager's rename): "Name your
    # manager", with the manager on no server and worker-2 free
    "name": (servers([], True), machines(),
             fleet(features=["servers", "machines", "machine_signin", "agent_setup", "manager_server", "fleet_shape",
                             "hub_shared_later", "manager_rename"])),
    # no picture: Other VPS with "2 servers", the hub's own server alone and the provider chosen: the server's page, which
    # this build draws as its frame alone, so the window keeps its pane (the read of U3, fault 2)
    "server": ({"db": "db-1", "time": 1763700100, "servers": [hub_row]}, machines(), fleet(provider="claude")),
    # piece U6a, FOUNDERIZER_SIGNIN_READINGS: a manager that ran on worker-2 and that its provider signed out, in place of
    # its chat with the pane: its provider's page with its own provider's card, the two sign-ins, the code on its way, and
    # signed in again, which ends the page
    "signedout": (servers(["juno"], False), machines("claude", False), fleet(alive="manager")),
    "signedout-claude": (servers(["juno"], False), machines("claude", False, claude_login), fleet(alive="manager")),
    "signedout-codex": (servers(["juno"], False), machines("codex", False, codex_login), fleet("codex", alive="manager")),
    "signedout-signing": (servers(["juno"], False), machines("claude", False, {**claude_login, "state": "signing_in"}),
                          fleet(alive="manager")),
    "signedin": (servers(["juno"], False), machines("claude", True), fleet(alive="manager")),
    # piece U5c, FOUNDERIZER_SIGNIN_READINGS with -openPage agent.iris: Iris, a worker that a team card added (not active),
    # on worker-3: its install, its sign-in, "Setting up Iris" while its machine's check runs, "Activate Iris" over a check
    # that did not pass (iris-check-a, then iris-check-b's machines.json in the same start: the check that the page asked
    # for, and its result), a deactivated Iris that is signed out (its provider's page), and Iris active (the end: its chat)
    "iris-install": (iris_servers(iris_job("running", "checkout")), iris_machines(None), iris_fleet()),
    "iris-claude": (iris_servers(iris_job("needs_owner", "sign_in", prompt={"kind": "signin", "purpose": "claude_login"})),
                    iris_machines(False, login=claude_login), iris_fleet()),
    "iris-settingup": (iris_servers(iris_job("done", "sign_in")), iris_machines(True, check=iris_check(4, "requested")),
                       iris_fleet()),
    "iris-check-a": (iris_servers(iris_job("done", "sign_in")),
                     iris_machines(True, check=iris_check(4, "completed"), verify=iris_verify(4)), iris_fleet()),
    "iris-check-b": (iris_servers(iris_job("done", "sign_in")),
                     iris_machines(True, check=iris_check(5, "completed"), verify=iris_verify(5)), iris_fleet()),
    "iris-deactivated": (iris_servers(None), iris_machines(False), iris_fleet()),
    "iris-active": (iris_servers(None), iris_machines(True), iris_fleet(active=True)),
}
for name, (s, m, f) in states.items():
    folder = os.path.join(out, name)
    os.makedirs(folder, exist_ok=True)
    for file, value in (("servers.json", s), ("machines.json", m), ("fleet.json", f), ("team.json", team)):
        with open(os.path.join(folder, file), "w", encoding="utf-8") as handle:
            json.dump(value, handle)
print("states:", ", ".join(states))
