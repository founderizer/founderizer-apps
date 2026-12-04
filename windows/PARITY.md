# Founderizer for Windows: parity with the hub's owner API

One line for each feature name that the hub serves in `ui_features` (`hub.py` `UI_FEATURES`, and the four names that
`ui_features()` adds while a switch is on). `python3 app/windows/parity.py` prints each name that has no line here, and
each line whose name the hub no longer serves. It is a report, not a gate (windows-app-plan.md, section 7).

The states:

- **built**: the logic library (`Founderizer.Core`) reads or writes it, its store and screen models use it, and a test
  proves it. The screens (`Founderizer.Windows`) draw it from slice 1.2 on, with the elements of the seven pictures.
- **waits**: a later slice of the plan, named in the line. Step 1 is the iPhone's level (slices 1.2 to 1.7); step 2
  is an owner with only Windows (slices 2.1 to 2.5).
- **not planned**: the plan leaves it out, with the reason in the line.

Step 1 is a PC of an owner who has a Mac, at the device level of `hub.py` `DEVICE_PATHS`: the setup pages stay on the
Mac, and a device route is all that the PC reaches.

| Feature | Windows | Note |
| --- | --- | --- |
| `direct_chat` | built | `MobileSnapshot.CanChat`, `Screens.UnavailableWords`; a message to an agent with `recipient` |
| `corrections` | waits | the request's `replaces_request_id` is built; no picture of step 1 shows Correct, so the store has no correction yet |
| `thread_events` | built | `GET /ui/tasks/<id>/events` every 3 seconds for the open task (`HubClient.TaskEventsAsync`), the Mac's whole thread (`TaskThread.cs`, `Screens.Task` `Thread`); the iPhone does not read it |
| `task_controls` | built | `OwnerCommand.Control`, `POST /ui/tasks/<id>/control`, with its receipt; also the Pause at the end of an answered card's line while the mark is its task's work (`RequestCard.Pause`) |
| `limit_holds` | built | the agents' `limit`: "Usage limit" in a chat's waiting line, a task's page and the panel |
| `task_limit` | built | each task's own `limit` (owner API 1.330): with the feature, a task's "Usage limit", its mark, its lane and its page's limit line come from `task.limit` alone (`TaskLimit`), else from its agent's `limit`; the agent's row and chat keep the agent's `limit`. The page's line names the agent only when its own route is held, else "Usage limit until <time>". Later, with the Mac and the iPhone: an agent's dot reads its tasks' marks with no limit (`States.cs` `limited: false`), so it says "Working" for a desktop task that a hold of its screen route keeps waiting |
| `outcome_checks` | built | TaskOutcome.Checker; WaitsOnOwner(…, routed) in Activity.OwnerChecks and the task page's limit line (ScreensTests) |
| `liveness` | built | `MobileAgent.HelperIsRecent` |
| `live_desktop` | waits (step 2) | a task's screen; not at the iPhone's level |
| `machines` | waits (2.1) | a setup page of the Mac |
| `goals` | waits (step 2) | `/ui/goals` is no device route; a task's goal text is built |
| `kpis` | waits (step 2) | the Mac's agent page only in version 1 (`lanes/agent-kpis.md`) |
| `profiles` | waits (2.2) | a setup page of the Mac |
| `goal_tokens` | waits (step 2) | |
| `task_steering` | built | `OwnerCommand.Steer`, `POST /ui/tasks/<id>/steer`, with its receipt |
| `health` | waits (2.5) | |
| `reporting_lines` | waits (2.2) | |
| `leads` | waits (2.2) | |
| `browser_desktop` | waits (step 2) | |
| `machine_check` | waits (2.1) | the check of an agent's machine, by itself once it is signed in, is in the library (piece L4b: `OwnerReads.CheckAsync`, `AgentSetupModel`) and on the setup's page of an agent that is not active ("Setting up <Agent>", or "Activate <Agent>" with the check's one line over Try again; piece U5c); the server's own page of checks waits (U7) |
| `file_changes` | built | the latest completed report of each path from the task's record (`ActivityTimeline.ChangedFiles`, `ChangedFilesModel`); the panel's "Changed files" (`Pages/TasksPages.cs` `ChangedFiles`, fourth set, 2a) |
| `subagents` | built | the child agents of the record (`ActivityTimeline.ChildAgents`, `ChildAgentsModel`, `Screens.ChildThread`); a step's child rows and "Open agent thread" (`Pages/TaskRows.cs`), the panel's "Child agents" (`Pages/TasksPages.cs` `ChildAgentsView`) and the child agent's thread with "Back" (`ChildHeadRowView`) |
| `vault_isolation` | not planned | the Mac app's row "Vault token" stood only in the old details of a server, which no hub since October 2026 showed; it went with them on 19 November 2026 |
| `triggers` | waits (2.4) | wake-up rules. For that phase: a rule's check can have the form `read` (UI-API.md 1.191), and a last run in the state `joined` is no trouble (`TriggerRun.goodStates`) |
| `trigger_checks` | waits (2.4) | |
| `agent_setup` | waits (2.2) | `active` of an agent is read (built); the setup of the manager of a new fleet, from its install to its first session, is built (piece U3: `ManagerSetup`, `Pages/Agents/Setup/`); the setup of any other agent, with its machine's check and its activation by themselves, is in the library (piece L4b: `ManagerSetup.ForAgent`, `OwnerReads.ActivateAsync`, `AddAgentAsync`) and in place of the chat of an agent that is not active, a team card's or a deactivated one, as on the Mac (piece U5c, `AgentSignIn`); the chat's "Setting up" after the activation waits for a `chat_ready` in `GET /ui/mobile`. An agent on a key or a model server (U5f): its setup as the Mac's (`accountPage`, `installStopped`, `installAgain`, `grantAgain`) in place of its chat while it is not active, its AI from GET /ui/team; **differs**: the agent's mark where the Mac shows its AI's logo (the PC has no logos of Gemini, OpenRouter or Ollama Cloud), and the words of the account's check item are the hub's English (the Mac's `ModelAccountWords` are its own, in each language). **A known hole** (the Vault area's ruling of 1 December 2026): a hub that is broken into can make Try again sign a read grant of another vault reference to this agent's server (the Mac has the same). The Vault area's fix: a typed model-key statement that the vault refuses unless the secret's own saved site is the provider's; the Vault area builds that typed model-key grant now, and the PC part is one change to the signed statement, from the vectors, when it lands. **A known limit, the Mac's too**: an install again that the hub took but whose answer was lost counts as no write, so a press on a reading of before sends a second POST, which the hub refuses with 409 |
| `model_accounts` | waits (2.2) | the setup of an inactive agent on a key or a model server (OpenCode, and Grok with a key) is built (U5f, in the line `agent_setup`): its AI from `GET /ui/team` (`TeamReading.ModelAccountOf`), its install again on its account (`OwnerReads.AddAgentOnAccountAsync`) and its key's grant again; a new agent on a key or a model server is added on the Mac (the setup pages) |
| `wakeups` | waits (2.4) | |
| `screen_model` | waits (2.2) | |
| `agent_auth` | waits (2.2) | |
| `vault_access` | waits (2.3) | |
| `runtime_switch` | waits (2.2) | |
| `account_email` | waits (2.2) | |
| `secrets` | built (the key card, U5d; the pages wait for wave C) | the library is built (L5): the secure form as a model (`SecretForm`), the seal and the fingerprints; the key card draws it (`Pages/Cards/KeyCard.cs`, `KeyFormLook`), and Save a secret over the window from "Save it as a secret" of the hold of a key, with the guard of a pasted key (`Pages/Cards/PasteGuard.cs`, the Mac's `KeyPasteGuard`; Windows' clipboard read in the paste); Settings › Secrets is wave C's |
| `login_create` | waits (2.3) | |
| `login_capture` | waits (2.3) | |
| `api_request` | waits (2.3) | |
| `owner_knowledge` | built | `GET /ui/knowledge`, one file with its text |
| `secret_grants` | built (the key card, U5d; the pages wait for wave C) | the library is built (L5): `SecretAccess.ChangeAsync`, signed before `POST /ui/secrets/grant` for a give and after it for an end, with the owner key in this PC's TPM (`StoreKeyForms`); the key card's Who can use it (`KeyAccessLine`: a line for each level, eight faces and "+N", the caret that opens each agent's row) |
| `integrations` | waits (2.4) | |
| `chat_apps` | waits (2.4) | |
| `people` | waits (2.4) | |
| `conversations` | waits (2.4) | an item's `conversation` is read (built) |
| `agent_messages` | waits (2.4) | |
| `google` | waits (2.4) | |
| `mcp` | waits (2.4) | |
| `mcp_check` | waits (2.4) | |
| `mcp_program` | waits (2.4) | |
| `mcp_packages` | waits (2.4) | |
| `mcp_find` | waits (2.4) | |
| `servers` | waits (2.1) | |
| `responsibilities` | waits (step 2) | duties |
| `server_prepare` | waits (2.1) | |
| `mobile` | built | `GET /ui/mobile` with its ETag, the chat and task pages, enrollment with the PC's `kind` (owner API 1.149), the devices list with each device's `kind`; the key kept between starts (`FileKeyStore` through the screens' `IKeyProtection`) and Forget the key |
| `mobile_ended` | built | `GET /ui/mobile/ended` (owner API 1.166): every ended task with its schedule, read when `ended_mark` of `GET /ui/mobile` moves (`HubClient.EndedAsync`, `StoreState.Ended`); the Ended lane counts and opens all ended tasks of its period with FleetCore's schedule groups (`EndedLaneTests` against `swift-words.json`) |
| `ended_blocks` | built | `GET /ui/mobile/ended` with `window=1`, `blocks=1` and `block=<from>` (owner API 1.270): the heads of the newest ids, and the older ones in blocks of 100 ids with marks, each block read once and again only when its mark moves (`HubClient.EndedWindowAsync`, `EndedBlocksAsync`, `EndedBlockAsync`); the store keeps the blocks in its folder `ended` and joins them (`EndedBlocks`), so `StoreState.Ended` holds every ended head, as the whole read did (`EndedLaneTests`, the twin's `mobile_ended`) |
| `secrets_import` | waits (step 2) | an import of secrets in one command, a setup page of the Mac; no device route |
| `attachments` | built | `OwnerStore.AddFileAsync` keeps a picked file's bytes (on a hub with `text_files`, what `MessageAttachment.ToSend` gives) in the store's folder, then sends it up with its own number before its message (the iPhone's StagedFile: it stays between starts, `UploadAsync` sends one that did not go again, `RemoveFile` takes it out); `FileAsync` reads one back with its size and SHA-256 checked (the device routes since `afb3188de`); the twin's `files` test. The upload and the download take the Mac's file limits (`app/Sources/FleetCore/Attachments.swift`, `fileWhole`, `fileIdle` and `uploadIdle`; `HubClient.swift`'s `files` session): `MessageAttachment.FileWhole`, 600 s in all; `FileIdle`, 30 s with no data for a download; and `UploadIdle(bytes)` for an upload, 30 s and the time that its bytes up to 4 MiB need at 0.2 Mbit/s (about 198 s at most). `HttpClient` has no limit with no data: the upload's content counts each chunk of 64 KiB that the socket takes, and the download each read of the answer, and each starts the limit again (`HubClient.NoDataLimit`). Every other request keeps its own (15 s; a knowledge file 90 s), and the words of a failure do not change (`FileLimitTests`). As on the Mac and the iPhone (`removeStaged`, `forgetFilesOfAnotherFleet` and `freshFiles`, `e557464c3e`): the X of a file that goes up takes it out at once and stops its upload, with no words; a change of hub or database stops every upload; and a Send stops when a file of its box went while another went up again (`StoreTests`, `FilePlaceTests`). **Where it differs:** the Mac sends a file whose upload a change of hub stopped to the new hub by itself; the PC's file says "Not sent. The hub connection changed.", and the owner takes it up to the hub of now with its chip's Send again: the PC's window keeps Send off while a file of the box waits or did not go (`Screens`' `CanSend`, as the Mac's `filesAreWaiting`), so the next Send takes such a file up only on a direct call of the store (`OwnerStore.SendMessageAsync`, `FreshFilesAsync`); the Mac's `resumeStaged` at the first reading is a later piece. And a new database on the same hub: the Mac forgets a staged file of another fleet, with its bytes (`forgetFilesOfAnotherFleet`; it ties each file to its fleet when it is added); the PC keeps it, and its next Send takes it up to the new database (`FreshFilesAsync`). A file's number names its file on the hub and database that gave it only, and on its own hub an upload that no message carries is deleted after an hour, whose number a later upload can get: a staged file keeps its place (`StagedFile.Place`, in `staged.json`), and stays across Use, Start again, a new database and a start of the app; at Send and at an answer's Send, a file of another place, with no kept place (one kept before the field), or that went up more than 45 minutes before by the hub's clock (the reading's `time` less the file's `created`, `StoreState.UploadStaysFor`), goes up again to the hub of now first, under its own request number, and the message names only numbers of the hub of now. The place of now is read again before each such file: a Use or a sign-out while one goes up ends the Send with "Not sent. The hub connection changed.", and leaves the files after it on their hub, so the next Send takes them up. A write whose files are of another place than the one that it goes to is not sent, with the same words (a press before the first reading of a new hub), and a receipt takes a file out of its composer by its number and its place. This is the Mac's `forgetFilesOfAnotherFleet` and `freshFiles` with its `uploadStaysFor` (`FilePlaceTests`). One limit: an answer that waits on its card at the app's end, whose file must go up again first, does not reach the outbox before the store ends (`ReleaseHeld`); its words stay in its draft. On a hub with `text_files`, a file of any type that the hub keeps (a lower-case type token, `MessageAttachment.IsTypeToken`, as the Mac's `isTypeToken`) is valid, and on an older hub a type of the table only (`IsValidOn`), and only the four pictures whose bytes the hub checks are drawn (`DrawnPictureTypes`, the Mac's `drawnPictureTypes`); a chat app's HEIC or TIFF is a file row. A press on a file (`Files.Open`, `Fleet/ChatFileCopy.cs`, piece F1): a copy in a folder of its own in this user's `%TEMP%\Founderizer` (`<id>-<the start of its bytes' SHA-256>`; the app removes nothing there, and a copy that is there with its bytes and its mark opens with no new write), under a safe Windows name (the Mac's `diskName`, and no device name, no `:` or `,`, no dot or space at the end, at most 120 characters, and `.download` after a kind that File Explorer reads with no click: `.lnk`, `.pif`, `.url`, `.scf`, a settings shortcut, a library, a search, a theme, `desktop.ini`), with the mark of a download (the `Zone.Identifier` stream, `ZoneId=3`), read back before any open as the Mac's `ChatFileCopy.marked` does: a copy with no mark is removed and does not open. The PC departs from the Mac's Quick Look, which Windows does not have: only an inert kind, by the extension of the written name and never by the mime, opens in its own app (`.png .jpg .jpeg .gif .webp .bmp .pdf .txt .log .json .docx .xlsx .pptx`); each other kind, a ZIP, `.csv` and `.md` included, is shown selected in File Explorer and never started (`ChatFileCopyTests`, `WindowRulesTests`) |
| `text_files` | built | a file of any name goes up (owner API 1.361; the rule of Chat and files of 28 November 2026, which the Mac and the iPhone do not have yet), decided before the upload off the window's thread (`MessageAttachment.ToSend`): a name of the app's table (with `office_files` also `.docx`, `.xlsx` and `.pptx`, as the Mac's `sendable(office:)`) as its type when its bytes pass the hub's check of that type (`PassesCheck`: the first bytes of `ATTACH_TYPES`; for an Office type the ZIP's first bytes and the hub's `office_package`, `IsOfficePackage`: at most 5,000 entries, a ZIP that opens, with `[Content_Types].xml` and the type's main part; UTF-8 with no NUL for a text type); else a file whose bytes are text as `text/plain` under its own name (his `check.py`, a `Makefile`; no `.txt`, the hub's cut of a long name, `SafeName` with `textFiles`); else, as the hub would refuse it with 415 (a `.csv` in Latin-1, a `.txt` in UTF-16, a `.json` with a NUL, JPEG bytes named `x.png`, a program), on a hub that also names `zip_files` a ZIP of the app's own (the row `zip_files`), and on a hub without it no ZIP: the words of a type that the hub does not take, the rule of before. Never `application/octet-stream`, and the picker's type does not count. The 25 MB limit is on the file itself (no ZIP of a larger file), and a ZIP over it does not go either. The hub's answer names the file: `UploadAsync` takes its `name` and `mime` (with the size and SHA-256 checked as before). A file of any type token is read (`IsValidOn`), and opens through F1's marked copy by its name's last ending: his `check.py` is shown in File Explorer, an agent's `fix.bat.txt` opens as text. With a hub before the feature, the rule of before, to send and to read: a type of the table only (`TextFilesTests`, `StoreTests`, `ChatFileCopyTests`) |
| `zip_files` | built | owner API 1.399 (the hub searches each file of a ZIP for a login): only to a hub that names it does a file that passes no check of the hub's go in a ZIP of the app's own (`MessageAttachment.ToSend` with `zipFiles`, `ZipFilesFeature`, from `OwnerStore.AddFileAsync`); a hub with `text_files` and without `zip_files` reads a ZIP only as its packed bytes, so a login in the zipped file would reach an agent unsearched, and there such a file is refused with the words of a type that the hub does not take (`TextFilesTests`). The PC checks `zip_files` at the upload and at a staged file's Send again ("Try again"): a staged file keeps that it is a ZIP of the app's own (`StagedFile.AppZip`, in `staged.json`; a kept file with no such field is none, as no app made one before), and `OwnerStore.UploadAsync` sends it only to a hub of now that names `zip_files`, else it fails with the type's words and nothing goes (`TextFilesTests.AStagedZipOfTheAppsOwnGoesOnlyToAHubOfNowWithZipFiles`). The PC's staged files stay across a change of hub (Use, Start again), as before. The Mac binds a request that waits in its outbox to its hub and database (FleetCore `Outbox`: `hub`, `database`), and keeps its staged files across a change of hub too (`connect()` and `forgetFleet` leave `staged`; `forgetFilesOfAnotherFleet` sends a file that was on the hub before up again before its send); its upload checks no feature yet: Chat and files' Mac and iPhone ZIP piece adds the `zip_files` check at the upload and at Send. The ZIP (`Zipped`): `<name>.zip`, `application/zip`, one deflated entry under the file's own name, the bytes unchanged, dated 1 January 2026, 00:00:00 in every time zone (the apps' one date: its offset is zero, and .NET writes the DOS fields of `LastWriteTime.DateTime` with no change of zone), in 1.399's canonical layout: the local header at 0 with the directory's flags, method, CRC-32, sizes and name, no data descriptor, no Zip64 field, the data up to the directory, one end record with no comment at the end. The apps' vector `app/vectors/app-zips.json` (an input as hex, and each app's ZIP of it: the PC's `app-zips/pc.zip`): `AppZipsTests` holds that `Zipped` gives `pc.zip` to the byte, also in a zone of UTC+14 and of UTC-12, and that its ZIP of a small file and of 24.9 MiB has that layout, field by field; `test_app_zips.py` reads each app's ZIP with the hub's own `zip_layout`. An SDK change can change deflate's bytes: the vector is then made again on a lane and must pass `test_app_zips.py` before it lands. The Mac and the iPhone do not have the rule yet |
| `office_files` | built | owner API 1.251 (the Mac's `MessageAttachment.sendable(office:)`): only to a hub that names it do the owner's own Word, Excel and PowerPoint files go up as their types (`MessageAttachment.OfficeFeature`, `OfficeTypes`, `ToSend` with `office`), and only when their bytes pass the hub's check of an Office package (`IsOfficePackage`); else, and on a hub without it, such a file goes as each other file of `ToSend`: in a ZIP of the app's own on a hub with `zip_files` (`TextFilesTests`) |
| `resource_grants` | waits (2.3) | |
| `machine_signin` | waits (2.2) | the manager's first sign-in is built (piece U3: its start from a provider's card, Claude Code's code, Codex's code, the provider's page by itself after a press); the sign-in of an active agent that its provider signed out is built in place of its chat, with the pane (piece U6a, `AgentSignIn`, `ManagerSetup.ForSignIn`: the manager by `manager_warning` `signed_out` in a current reading, another agent by `GET /ui/machines` while its chat is open in front; the card of its own provider only); the sign-in from an agent's Settings (the Mac's `SignInWizard`, `MachineSignInSection`) waits (wave C) |
| `releases` | waits (2.5) | the fleet's updates page; the line format of a fleet release is built (`FleetRelease`) |
| `entitlement` | not planned | Founderizer has no subscription since 10 November 2026 |
| `agent_signin` | waits (2.2) | the server service's own route (`POST /server/<name>/signin`), which no app of the owner calls: the PC's sign-ins go through `machine_signin` (pieces U3 and U6a) |
| `github_app` | waits (2.4) | |
| `need_options` | built | `OwnerNeed.Choices`, `OptionsModel` (presses, ticks, the quick replies), `OwnerStore.Press`, `TickAsync` and `Reply` (a quick reply sends at once) |
| `restore` | waits (2.1) | |
| `manager_start` | waits (2.5) | |
| `agent_notes` | waits (2.2) | |
| `edit_in_place` | built | `SendReceipt.Edited` and `MessageRequestId` |
| `machine_access` | not planned | the Mac app's row "Not on record" stood only in the old details of a server and went with them on 19 November 2026; no view of the apps writes the record |
| `push` | not planned | decision D4: a ping goes through founderizer.com to Apple; the PC notifies while it is open |
| `attachment_knowledge` | waits (step 2) | |
| `asking_and_waiting` | built | `TaskWords` and the task page's "Waiting on" or "Waiting for" (`Screens.Task`) |
| `account_limits` | waits (2.2) | |
| `secret_requests` | built (U5d, in U5b's card dispatch: `RequestAnswers.KeyForm`, the window's `KeyFormPlace`) | an item's `secret` is read; the key card answers it with the secure form (`KeyCardPart`, `KeyFormView`): in a chat's card its values after one column of titles while the widest value fits, else under their titles (the Mac's `4a7e69f47`, `fcd608e2c`); at hand on Needs you the fields alone in the middle; In the vault already with Answer with it; Decline; the ring of a save, then the check, and the folded card of a saved key; a step that failed with Try again and Done; a vault that does not answer with Try again. A key request takes no answer by its route on any path of the store (`OwnerStore.Request`, the hub's SECRET_NO_WORDS). A request for a cluster's store (`GivesNoForm`) shows its words alone. **Differs** (the readers of U5d): the form's message to its chat is told while it waits in the outbox with no refusal (`OwnerStore.SayAsync`), where the Mac's `say` is false then and its Try again sends the line a second time; if the hub later refuses that waiting line, the form already says told (the line names only the secret's reference and title, never its value). **A known limit, the Mac's too**: the managed copies of a key that each key press makes (the PasswordBox's getter, `LoginSecret.Password`) are strings that the app cannot wipe; the form empties its fields and the boxes empty with it, and the garbage collector takes the copies |
| `signed_grants` | waits (2.3) | the statement writer is built (`OwnerStatement.Grant`), and the signing with its clock (L5: `VaultSigning`, `GrantClock`); the owner key in the TPM is U4's |
| `agent_rename` | waits (2.2) | |
| `manager_rename` | built | "Name your manager" of a hub whose first run did not ask, in the manager's setup (piece U3b: `ManagerSetup.TakeNameAsync`, `OwnerReads.RenameAsync`, `Pages/Agents/Setup/ManagerNamePage.cs`), with Back to it on the provider's page, as the Mac (`BackToName`) |
| `agent_spelling` | built | owner API 1.339: `MobileAgent.Spelling`; `AgentBook.Of` takes each spelling only from a hub that serves it, and `AgentBook.Label` names the agent by it (`AgentSpellingTests`). `AgentBook.Spelling` is the rule of the add and rename commands' `spelling`, for the PC's rename (U3b) and Add agent when they come. The first run's manager, which the installer names in small letters, gets his capitals: the hand-over keeps them (`AgentSpellingNotes`, the Mac's `noteSpelling`) and `AgentSpellingSender` sends them once, as a new spelling of the same name (`OwnerReads.RespellAsync`, the Mac's `respellAgent` and `spellingTick`), read again once on `team_changed`; a send that came to nothing (no answer, a team read that does not read or of another generation, an answer that is not this command's, or a second `team_changed`, the Mac's `later`) goes again at a later reading, 3 sends in all (the Mac's `SpellingNotes.sendsMost`, 459eb5a39). **Where the PC departs from the Mac** (its 0fb82692e), because its notes are on disk and wait across starts of the app, where the Mac's live in memory, in four rules: the count of sends is in each note's own line, so a start of the app goes on with it; **any** spelling of the agent in a reading ends the note with no command, so an older note never writes over a newer spelling that he gave on another device or with an owner tool (the Mac's 48866c69d takes this rule too, and keeps `over`, the spelling that a press of "Name your manager" typed over, so that a press's lost answer goes again while the reading still shows the old spelling; the PC's note records no `over` yet, and needs one when U3b's name page sends a spelling); a reading of the note's hub and generation that serves the feature and does not list its agent ends the note (renamed or removed), so a later agent of that name gets none of it; and a current reading of the same hub in another generation ends that generation's notes. A change of hub takes the reading's time away in its first update (`OwnerStore.Use`), so no raised state pairs the new hub with the old hub's reading (`OwnerComputerTests`). **The gap of that rule**: if he takes the capitals away elsewhere (a rename to the same name in small letters) before the PC's first send, the reading has no spelling and the PC sends the older one; the count limits it to 3 sends. **Two gaps more.** A task that an agent opened from the owner's message begins with hub.py's own sentence, which keeps the id ("The owner asked for this in their own words, in devops's chat: …"); the Mac takes that sentence away (`FleetTask.ownersWords`), and the PC shows it in the task's first row (`Screens.Task` `Asks`) until piece 2 of the AI mark, which changes that row. Narrator's name of a chat's page is set when the page opens (`MainWindow.ShowPage`), so a spelling or a role that changes while that chat is open is named at its next opening |
| `agent_memory` | waits (2.2) | |
| `live_changes` | built | `GET /ui/wait`, `LiveToken`, `WakeCap`, `WakeBackoff`, `LiveWatch` |
| `ui_state_stream` | built | the hub's durable state cursor and `GET /ui/stream` (the Mac's `StoreEngine` and `StateChanges`): only from a hub that names it, the store keeps the state in its own SQLite file with its cursor (`ClientStateDB`, `StateCursor`), takes it from that file at a start (`OwnerStore.RestoreState`), follows `/ui/stream` from the cursor in place of the wait of `live_changes` (`OwnerStore.Follow`, `HubClient.State.cs`), and reads the whole state again at least once in ten minutes (`ClientStateDBTests`) |
| `settings` | waits (step 2) | `/ui/settings` is no device route |
| `standing` | waits (step 2) | |
| `history` | waits (step 2) | |
| `costs` | waits (step 2) | |
| `server_names` | waits (2.1) | |
| `mac_setup` | not planned | the sitting at a new Mac runs on that Mac |
| `agent_move` | waits (2.2) | |
| `agent_move_targets` | waits (2.2) | where an agent can move, the Server menu of Runs on on the Mac (F1 P7); the menu leaves out each server with a `why` (`shares_server` too), so the PC needs words for a `why` code only on a page that shows one |
| `agent_move_share_hub` | waits (2.2) | a move onto the hub's own server with the owner's confirmation (F1 P8), held: no hub lists it until P8's piece (UI-API.md 1.390); then root's step on that server runs over the owner's own SSH, which a PC gets with F3 |
| `server_access` | waits (2.1) | |
| `servers_for_apps` | waits (2.1) | |
| `sealed_push` | not planned | decision D4 |
| `device_by_code` | built | `HubClient.EnrollAsync` with a code and the kind `windows`: the hub adds the PC as "PC" (`pc`, then "PC 2"), and its messages say `via=Windows` (owner API 1.149) |
| `door_calls` | waits (D5) | the PC's yes needs the QR's `bind` value; the statement writer and the binding are built. **Built** (U5b): the door card's yes, Run it once, which the owner's key signs, shows its words and no control on the PC until it signs (U5e), and no route of the store sends it (`OwnerNeed.SignedYes`, `NoAction`, `OptionsModel.Absent`); its words, its script under Details, No and his words stay (`OtherCardsTests`). It stood as a row, and the hub refused the PC's press with no signature |
| `door_modes` | waits (D5) | the owner's signed mode of a server. **Built** (U5b): Full access on the door's server shows its words and no control on the PC, as the door's yes (row `door_calls`) |
| `door_mode_set` | waits (step 2) | |
| `recovery_copy` | waits (D5) | needs the QR's `bind` value; the seal for the phone is built (L5: `RecoverySeal`). **Built**: an item's `add_device` is read: the first option of a card with `add_device` 1, which opens the Add device picture on the Mac, shows its words and no control, and no route of the store sends it, as the row `door_setup` says |
| `server_ai_choice` | waits (2.1) | |
| `manager_server` | waits (2.1) | the first run's server that joined goes to the manager with the chosen provider by itself, and the setup fills the window until the manager runs (piece U3); the server's page of a manager with no server is in the library for a new server at a provider, its join and its hand-over, the first run's server that did not join, and a free server of the fleet (piece L4b: `AgentServerStep`, `ManagerSetup.TakeServerAsync`); Other VPS there waits (its check is in `SetupStore`), and the drawing waits (U3b). Two departures from the Mac until wave C gives the PC the provider's row "Use this server" (the Mac's `MadeServers`, `firstToReuse`). First, the first run's server leaves the manager's mark only when a join of it ended well, where the Mac lets it go as the join starts. Second, the page also joins it by itself when the hub lists it free (`ServerList.TakesFirst`, and no "busy" in its `why`, as the Mac's reuse reads it), where the Mac's `installFirst` returns when the hub lists it (its provider's list offers it). The page joins it by itself once, as the Mac, also when the first run's own join of it stopped, and the mark keeps it from the claim on; after that join of the page stopped or a closed app cut it off, each opening of the page shows that stop with Try again (this PC's install records) and nothing joins by itself, and after Back from that stop the same opening offers only "Make the server" (the stop comes back at the next opening). With no row that offers the server by name, a device that is online at another address (it registered again in Tailscale) leaves the page on its first page with nothing of the server, and the only way on is a second paid server |
| `fleet_shape` | waits (2.1) | the kept step of the fleet's shape is read (`GET /ui/servers` `shape`, `ServerList.KeptStep`), and the manager's setup of a fleet whose first run did not ask starts from it (piece U3b: `ManagerSetupStart.Page`, `FleetShapeHub.Kept`); the PC's first run gives its step to the install (`InstallPlan.ShapeWord`, `FLEET_SHAPE_STEP`). `POST /ui/servers/shape`, the slider of that setup (the Mac's `HubClient.keepShape` in `AgentSetupWizard`), waits: the page is not drawn |
| `hub_shared_later` | waits (2.1) | with "1 server" kept, the manager goes on the hub's own server when the hub says that it takes agents (`ServerList.HubShared`, `ManagerSetupStart.OnHub`), and the setup waits for the hub's reading of that server, with Try again after a count of reads (piece U3b: `ManagerSetupStart.Sharing`); the step `one` of `POST /ui/servers/shape` and the root step on a hub's server with no server service (the Mac's `OneServerRemote`) wait |
| `knowledge_edit` | waits (step 2) | a write of the owner's knowledge stays on the Mac |
| `door_setup` | waits (2.4) | the App itself (GitHub's manifest flow) waits. **Built**: an item's `github_app` is read (`OwnerNeed.FirstOptionOnTheMac`, FleetCore's `OwnerNeed.firstOptionStartsOnTheMac`, which the iPhone's `MobileStore.startsOnTheMac` holds to: two options or more, no team yes, no full access and no give): the first option of a card whose `github_app` names an account shows its words in its place as plain words, with no button, no focus and no hover (`OptionWords`; the area's decision of 30 November 2026, the iPhone's unavailable row) (U5's rule, "a card whose action the PC does not have yet shows its words and no action", and App shell's word of 29 November 2026, "a grey control is a control that does nothing": it stood grey and not enabled until U5b; `OptionsModel.Absent`, `Pages/Requests.cs`), its click does nothing, and no route of the store sends choice 0 for it (a press, a press that waits, the 5-second hold, ticks and their hold, and the last check of a write, `OwnerNeed.NoAction`); the card stays open, and its other options, its other ticks and his words still go (`OptionOnTheMacTests`, `OtherCardsTests`). A press on Windows had answered the card with choice 0: the hub closed it, and nothing started |
| `agent_remove` | waits (2.2) | |
| `repo_picker` | waits (2.3) | |
| `need_talk` | built | the short card, Details and options that combine (`RequestCard`, `RequestStep`, `OptionsModel`), and an old outbox's question of Discuss (which left in owner API 1.158; its record's kind `need_talk`) is dropped; the talk under a card, whose route is back since owner API 1.272, is the line `need_clarify` |
| `need_clarify` | built | Needs clarification on every card (owner API 1.272, hub release 2026.11.718; the owner's "Yes, as shown" of 21 November 2026 to `w4-windows-chat.png` and `w4-windows-needs.png`, and his "Keep Your answer too" of 20 November for the Mac and the iPhone): an item's `clarify` and `talk` (`OwnerNeed.Clarifies`, `ShownTalk`, `NeedMessage`); his message under a card is a command on its own route (`OwnerCommand.Talk`, `POST /ui/needs/<id>/talk`, also from a device; its outbox kind `need_clarify`), saved and sent once, whose command's receipt names the item and carries its talk (`ControlReceipt.Need`, `Talk`; `PendingRequest.IsConfirmedBy`). The field's words are the store's, in memory only (`StoreState.ClarifyDrafts`, `OwnerStore.OpenClarify`, `SetClarifyDraft`, `TalkAsync`): they leave the field once the outbox has the message, and the link comes back; a refused message's Discard gives them back to the card's field, never to a chat's draft; a 422 takes them off the PC with the drafts. The card shows the message from the receipt until a reading has it (`StoreState.TalkTaken`, `TalkOf`); a press on the card's options behind its own unsent request is dropped (`StoreState.WaitsUnsent`); a lost receipt is confirmed by the next read whose talk has more of his lines with those words than at the send (`OwnerStore.ReplayTakenTalk`), never by an older line and never without this PC's key. The request line names it "Ask about" and the item's title, Settings "Message to" and its agent. The window (`AnswerParts.ShowClarify`, `Screens.RequestCard.Talk` and `Clarify`, `RequestStep.Talk` and `Clarify`): the talk over the options, his lines in his chat's bubble at the trailing side and the agent's after its mark, and on the request at hand over his answer once it ended; the link in muted words at the leading side under "Your answer" in a chat's card (12 on 16) and in the middle at hand (15 on 21), and in its place the answer's box with no plus, "Message to" and the agent, Send with Enter. A folded card in a chat shows no talk (the Windows card does not open after the answer). The view's field (`ClarifyField`) loads the store's words only when it comes to stand, for another card, or when the store gave words of its own (`ClarifyModel.Given`, the Discard), passes on only his own changes of a field that stands (so the words stay through the fold of an answer that the hub then refuses), and takes the cursor once, for the card whose field the store opened (`NeedClarifyTests`). **Words that look like a key wait for his choice before they go** (UI-API 1.249: "those apps hold text that looks like a key before it goes"): **built** (the owner's "Yes, as drawn" of 22 November 2026 to its picture `windows-key-hold-2026-11-22.png`, the strip in the chat's composer, and his "Yes, as shown (Recommended)" of the same day to `windows-key-hold-card-2026-11-22.png` and `windows-key-hold-clarify-2026-11-22.png`, the strip in a request's answer box and in the field of Needs clarification, as on the Mac). In this field, the chat's composer and a request's answer box, the words that FleetCore's rule (`KeyInText`, held equal to the Swift by `app/vectors/key-in-text.json`) reads as a key do not go by any path, Send stands down, and the Mac's hold stands over the line (`KeyHoldModel`, `Field.ShowHold`): "This message holds what looks like a key.", the start of its second line, and "Keep it" (`OwnerStore.KeepKey`), which lets them go while the key stays in the box; the drafts' file never keeps them (`KeyHoldTests`). The Mac's "Save it as a secret" and its hold of a paste are not here, because this app has no form of a secret yet (`secrets`, 2.3); guidance for a task and a card's feedback have no hold yet |
| `need_marks` | built | an item's `team_state`, `team_reason`, `task` and `give` (owner API 1.280; `OwnerNeed`), the mark in the place of an answered card's check in a chat and of the answered request at hand in Needs you (`AnswerMark.Of`, the Mac's `OwnerNeed.answeredMark`; `Screens.AnsweredMark`, `RequestCard.AnswerMark`, `RequestStep.AnswerMark`; `Pages/Requests.cs` `AnswerMarkView`): the check with the Mac's words (the raising agent's name and "has your answer", "Changed", "Given", "Done", or the task's state word), the turning green mark of work ("The hub makes the change", or the task agent's name and the task's title), the red mark of a result that is no success, the orange mark where the task's row needs him (the owner's "Orange mark" of 21 November 2026; `AnswerSymbol.Attention` with the row's `TaskSymbol` in `AnswerMark.Row` and the row's words, as "Outcome not known: check it"; the search card's icon for that symbol, `SearchCard.IconOf`, in its orange), the gray pause mark where his own pause that the hub confirmed holds the task (the owner's "Gray pause, as the row" of 21 November 2026; `AnswerSymbol.Paused` for a hold of kind "pause" in the hub's state "stopped", with the row's `TaskSymbol.Paused` in `AnswerMark.Row` and the row's words, "Paused"; the search card's pause icon in its muted gray, at the check's 12 pixels), in the Mac's order (`FleetTask.tint`, then `OwnerNeed.answeredMark`: an outcome that is not known and the owner's hold before a result and before work, so a failed task that his pause holds is the gray pause; then work; then his pause); the words on hover (the system's tooltip) and as the automation name; for a task's work the hover is the Mac's tag (the owner's "Yes, badge as drawn" of 21 November 2026; `AnswerMark.Badge`, `AgentBadge.Of`, `AnswerMarkView.WorkTag`): the agent's badge (its mark at rest and its name, on the link's colour) then " · " and the task's title, wrapping at 360, as the system's tooltip under the mark, its words at the answer line's left edge and above the mark only where the window's bottom ends (`PlaceTag`, the Mac's HoverTag), which takes no focus and no click; the view opens it after the Mac's rest of the pointer, 350 ms (`OpenTag`), because WinUI puts a tooltip that its service opens for the pointer at the pointer, whatever its placement rectangle says, and it goes when the pointer leaves, when the mark moves, and at a click, a key or a scroll in the window (`Watch`), and stays away until the pointer leaves; the plain check for words, a saved key and an answer on its way; the turning mark, the orange mark and the gray mark of his pause open their own card's task (`RequestCard.OpensTask`; see "F12, the answered card" below) |
| `person_scope` | waits (2.4) | |
| `history_messages` | waits (step 2) | |
| `secret_compare` | waits (2.3) | |
| `default_models` | waits (2.2) | |
| `web_hosts` | waits (2.2) | |
| `hub_shared` | waits (2.1) | the hub's own server that takes agents (owner API 1.168): the hub install's word `FLEET_HUB_SERVER=shared` and `hub_shared` of `GET /ui/servers`, which is no device route; no app turns it on yet |
| `chat_waits` | built | `MobileAgent.WaitsSince` |
| `chat_waits_answers` | built | `ChatWaiting.WaitsOnAnswers`: the manager's chat line and its row wait on his answer to a request too (`Screens.WaitingLine`, `StoreState.Thinks`), only from a hub that names it |
| `diagnostics` | waits | `GET /ui/diagnostics`, the hub's own faults and refused calls (UI-API.md 1.167), for the Mac's Report a problem; the Windows app has no Report a problem yet (lane "Bug reports") |
| `error_reports` | waits | `GET` and `POST /ui/error-reports`, the owner's switch of Settings › Help › Help improve Founderizer (UI-API.md 1.204; a group of General until 16 November 2026), and the Mac's own crashes; the Windows app has no such switch yet (lane "Error reports") |
| `owner_key` | waits (2.1) | the owner's computer sends its own key with its address (owner API 1.169); a PC at the device level calls with its device key, which the hub's device rule takes as before, so step 1 needs nothing; the key file, the claim's header and `POST /ui/owner/key` are the first run of an owner with only Windows |
| `owner_computer` | waits (2.1) | the owner's computer says that it is a Mac or a PC and what its app can do (owner API 1.273): `POST /ui/owner/computer` `{kind: "windows", can}` after the claim, after a new key, at each start and when `db` changes, with the names of the build's families; `owner_computer` of `GET /ui/state` and `GET /ui/mobile`. A PC at the device level is refused there (`device_not_allowed`) and needs nothing |
| `central_vault` | waits (2.3; the key card reads it, U5d) | the library is built (L5): `VaultReading`, `VaultSealKey`, `VaultPlan`; the round that runs the plan with no press is built (U4b-1, `VaultRound`: install, recovery key, update, the pin of each server with the Mac server pin's guard), and runs in the window's schedule (U4b-2, `Fleet/RootRounds.cs`: every 60 s, or 300 s on a hub with no vault, and at once at each new boot or state count of the hub's change token); the Secrets page's rows and their Retry and Set up are wave C's. Left out, each with what a PC gets in its place: the key swap's own step (the Mac's Part B; a PC runs no key swap: a Linux server whose vault key changes gets the trust step's pin of the new key where the hub reports that key, and a Mac server's new key waits for the owner, because this PC's record holds the old one); the first run's seed reads of Mac servers that a Mac pinned before its record (a PC never pinned one before it kept its record; but wave C's Set up, which takes over a vault that a Mac kept, needs them, the Mac's `MacVaultPin.seed`: without them the first 7-day re-sign of each Mac server that the Mac pinned is a first pin on the PC, with no guard); the hub's TCP window (`HubTCP`; a hub that a PC installed has it from its installer); the removals of this PC (no Remove server yet: `Removed` is empty); the Mac's root route of the hub's server (a PC reaches it with the connection that its install kept, `KeptConnections`, or a record of root); the tries between two starts (the Mac keeps the update's in `KeySwapState`; a PC's new start has six tries again). **Differs:** an install or update with no connection to the hub's server counts no try in the first hour of that streak (`VaultRound.NoRouteGrace`; the Mac counts each, `CentralVaultSection.swift`), so a new fleet whose hub's install runs on after the claim keeps its tries, and then counts as the Mac's; the app's end cuts an install that runs (SSH runs in the app, where the Mac's `ssh` goes on after Quit), and the next start runs it again under the server's CENTRAL_LOCK. The key card seals only to the key that this PC pinned, read from `setup\vault-pins.json`, the file of the rounds (`VaultFiles`) |
| `pool_default` | waits (2.3) | the library is built (L5): `OwnerStatement.DefaultPool`, `VaultReading.PoolDue` (`standing.due`), `VaultSigning.PoolsAsync` (at most 32 a round, the ends first, a `default_pool` only while the clocks agree); `VaultRound` (U4b-1) calls it when the plan has no step, with the round's owner key, in the window's schedule (U4b-2) |
| `kept_pins` | waits (2.3) | `VaultPlan` is built (L5), and `VaultRound` (U4b-1) signs each machine's kept pin again with the owner's TPM key when it is 7 days old, at most once a day, in the window's schedule (U4b-2) |
| `secret_replace` | built (U5d) | a request for a new value of a key of the list is its Key field alone and Replace, and Save a secret's "The list has … already" line, from the library (L5: `OwnerStatement.Replace`, `SecretForm`); the badge of the key in the card's title waits for wave C's Secrets page |
| `secret_notes` | built (U5d) | the request's note is the key card's Note row, only while the card's Details are open or after the form's line about a key in it (the owner, 21 November 2026); it goes with the request's answer |
| `secret_clarify` | built (U5d) | Needs clarification on the key card: a button at the leading edge of its row (in the middle under Decline and Save at hand), then its field; his words in memory only, never a key (`KeyClarifyDrafts`) |
| `key_table` | built (the key card, U5d) | the address that a save of an API key sends, from which the hub's table of well-known services gives the key its site (the Mac's `SecretCommand.address(for:features:)`): only to a hub that names it, only for an API key, only its scheme, host and port, because a path can be a secret, and none with a replace (`LoginSecret.TableAddress`, `VaultRoutes.AddressFor`, `VaultSaveTests`; the shared vectors' `table_address`, `VaultVectorTests`). **Differs**: a host beyond ASCII gives no address, where the Mac sends its Punycode; no row of the table has one, so the hub reads both as no row. The address of each entry of an import waits with `secrets_import` |
| `contact_roles` | waits (2.4) | |
| `connected_apps` | waits (2.4) | the Mac alone today: no device route |
| `connect_offer` | not planned | Turn on runs a root step over the Mac's SSH and takes a Tailscale access token, and `/ui/connect*` is no device route |
| `need_pictures` | built | pictures as the options of a request (owner API 1.285; the owner's "Yes, as shown" of 21 November 2026 to `w4-windows-chat.png` and `w4-windows-needs.png`): `OwnerNeed.Pictures`, and one option is a choice on an item with one picture for it; `NeedPictures.Drawn` (only on a hub that names the feature, with one picture for each option, each a picture; else the card of before, and an answered item as before); `OptionsModel.Pictures` (each a `FileTile`) and `OptionsModel.Click`, the one command of the options: a click on a picture opens it as a file of a message opens and answers nothing, a click on its words answers with that option's index, and options that combine keep their ticks and "Send N". Every read of the state (`GET /ui/mobile`, as a device and as the owner's computer) says `X-Fleet-Draws: need_pictures` (`HubClient.DrawsHeader`, `Draws`; with `need_steps`, below). The window: `AnswerParts` and `OptionPictureView` in the chat's card and the request at hand, three in a row and a row more for each three more, the words under each, a square that keeps its size while its picture comes; the pictures read one at a time in the order of the options, a failed one again only by Read again, each by its id and SHA-256 in one generation (`PictureLoads`) (`NeedPicturesTests`). "Needs clarification" under "Your answer" is the line `need_clarify` |
| `need_steps` | built | the card with steps (owner API 1.404; the owner's "B: steps" of 28 November 2026, and his "Yes, build it" of the same day to the PC's pictures of page P, part 4, `team-card-words-2026-11-26/places/`; `steps-build-design.md`, sections 2 and 5): an item's `steps` and `steps_chosen`, read leniently (`OwnerNeed.RawSteps`, `RawStepsChosen`, `StepsChosen`; `CardQuestions.Of`: two or three questions, each a label of its own, a question, a choice of options, a recommended one, and on the first the options that end the card; anything else is the card of before), drawn only on a hub that names the feature (`CardQuestions.Drawn`). The presses, in memory only, by the hub, its database id and the card (`StoreState.Presses`, `PressedOn`, `QuestionPresses`; never the configuration's generation), which go when the card is no longer open, with the database and with the hub. A press that goes on shows the next question at once, sends nothing, holds nothing and takes his words out of the card's box in the same change (`OwnerStore.PressQuestion`); a press of a done mark goes back, drops the later presses and empties the box (`OwnerStore.BackTo`); the drafts' file keeps no words of a later question, and a new database takes them out with the presses; files go only with words (`AnswerBoxModel.WordsOnly`); an option's press of before is the first question's only while it is at hand; the last press waits the 5 seconds of Undo of every answer (`OwnerStore.Hold`, `CardAnswerKind.Questions`), and Undo opens the last question with the earlier presses kept: an option of the last question sends `steps` (one index for each question), an option of the first that ends the card sends its `choice`, and his words at a later question send `steps` and `answer` (`PendingRequest.Steps`, `StepsWithWords`, kept in the outbox's record); typed words that are an option of the question at hand go as its press, by the hub's own compare (`CardQuestions.Words`, `Typed`, with Python's casefold in `CaseFold`, which `Founderizer.Core/make_case_fold.py` makes; `app/vectors/answer-words.json`; a gap that can come later: the 1,318 code points whose casefold is their own lower case are left to .NET's `Rune.ToLowerInvariant`, which equals Python's lower up to Unicode 15.0, but a .NET with a newer Unicode lowers letters that Python 3.12 does not know; a table of every code point whose casefold is not itself removes that dependence). The answered card shows words or a press by the design's rule (`OwnerNeed.AnsweredInWords`), a whole press on its way is no answer in words (`PendingRequest.AnswersInWords`), and the hub's lines of a press in the chat are no bubble (`OwnerNeed.Offers`, `CardQuestions.IsPress`). The window (`Pages/Requests.cs`): the marks (`QuestionMarks`, `QuestionMarkButton`) over the title of a chat's card (12 on 18) and between who asks and the title on Needs you (13 on 20), the mark at hand outlined, a done dot green, a later mark dimmed and not enabled; for Narrator a button each with its label, a done mark's value "Done" and the mark at hand selected (`QuestionMarkPeer`: Value and SelectionItem), no count; a later question shows its question, who asks, its options and the box only; the Recommended badge on the recommended option (`AnswerParts.Recommended`, the Mac's `RecommendedBadge`: the agent's glyph at 14 and its colours); Windows' second click guards a press that goes on in a chat's card too (`Founderizer.Core.SecondClick`). The PC has no number keys on a card, so none act on a question; Return in the box sends the question at hand's words. Each read of the state says `X-Fleet-Draws: need_pictures,need_steps` only while each place of `CardQuestions.Places` (the chat's card and the request at hand: the PC has no window for one card) draws the questions. An older PC's press of an option that goes on gets the hub's 400 `steps_newest_app`, whose words its request line shows: "Not sent: This card has more questions: answer it in the newest Founderizer." (`CardQuestionsTests`) |
| `need_recommended` | built | the answer that the agent recommends wears the Mac's Recommended badge on every card (U5b, a ported Mac element of the plan's decision 2, which the owner sees in wave B's built pictures; the Mac's `RecommendedBadge` and `recommendedRow`, the owner's pick "B: badge on the edge" of 20 November 2026): an item's `recommended` (`OwnerNeed.Recommended`, `NeedRecommended.Of`), on a hub that names the feature: the option of those words, a tick, Give's white row, a picture's option, the reply of the same words, or on an item with no options a row of the agent's own words over the three replies, whose press sends them as his answer in words; none on a key card and none on an option that the card does not draw; the badge itself is W's (`AnswerParts.Recommended`), and a card with steps keeps its own (`need_steps`) (`OtherCardsTests`) |
| `need_give` | built | Give on a card (owner API 1.235; the owner's "Give + No" and "Yes, chat too" of 19 November 2026; the Mac's `NeedOptionButtonStyle.gives` and `NeedRequestCard.todo`): the first option of an item that carries its grant (`OwnerNeed.Gives`, `OptionsModel.Gives`) is the card's one main action, white at 94 % (100 % under the pointer, 78 % at the press) with Segoe's key glyph before its dark words, in a chat and on Needs you, and the hub's sentence about the press stands nowhere (`TaskInFront`, the card's todo); his press waits its 5 seconds and goes as choice 0, which the hub reads as Give from a PC (`TEAM_PRESS_CLIENTS`), and its answered mark says "Given" (`need_marks`). **Give of a key** that stays the owner's (its grant's first resource is a key, `secret:`: FleetCore's `onlyOnAComputer` `.giveKey`) is a yes that only the owner key on the Mac signs (`GrantSigning.cardGive`): on the PC it shows its words and no control, as the door's yes, and no route of the store sends it (`OwnerNeed.GivesKey`, `SignedYes`; the hub would refuse it with 409 `NEED_GIVE_KEY_UNSIGNED`). **Differs:** the names of the Give's repositories are words, not badges (the PC has no `CardNames` yet) (`OtherCardsTests`) |
| `need_question_fold` | built | an item's `asked_questions` (owner API 1.427; the owner's "Yes, closed fold inside Details" of 2 December 2026; the Mac's `NeedQuestionFolds`): each asking agent's own words in a closed fold "<Agent>'s question" inside Details, on a chat's card and on the request at hand in Needs you (`OwnerNeed.AskedQuestions`, `Screens.BodyOf` `RequestAskedQuestion`, `Pages/Requests.cs` `FillAskedQuestions`); a fold opens in place, its words as message text beside a line at its left edge, and stays open for its request; Narrator hears its state in the Mac's words, "Open" or "Closed" (`FoldWords`), as on Details; `SwiftWordsTests` holds the fold's name and its state words to the Mac's |
| `need_proposal` | built | an item's `proposal` (owner API 1.429; the owner's "Yes, build it (white only for hub-executed sends)" of 2 December 2026; the Mac's `NeedProposalBox`), and the PC names it in `X-Fleet-Draws` (`HubClient.Draws`, which `NeedPicturesTests` holds): the box above the options on a chat's card and on the request at hand (`NeedProposal`, `Pages/Requests.cs` `BuildProposalBox`): a draft's To, Cc, Subject and From, then its words (the sent words once the hub sent it, `sent.text`); a change's `where`, then each row's name, its old value struck through and its new one; the first option of a draft that the hub sends is the card's white press (`OptionsModel.SendsProposal`). **Differs**: the draft's words are read only, with no Edited and no Undo edits, so the hub sends the agent's words as they are (the PC sends no `proposal_text`: `Outbox.ProposalText` is never set, the Windows coordinator's item in `lanes/windows-core.md`), and a draft's attachments have no chips; no test holds the box's model yet |
| `message_hands` | built | an AI session's words are no filled bubble of his (owner API 1.332, hub 2026.11.810; the owner's "B, go ahead" of 24 November 2026 to `ai-session-mark-2026-11-24/1b-outline-and-mark.png`, and "Match the Mac"; the Mac's piece 1, `OwnerHand.look`): `hand` and `runtime` of a chat's items (`MobileChatItem`), of `agents[].last` (`MobilePreview`), of a card's talk in `needs` and `answered_needs` and in the receipt of his message under a card (`NeedMessage`), and of a task's steers and a steer's receipt (`TaskSteer`), always decoded, and drawn by the one rule `OwnerHand.Of`, which alone reads the feature: on a hub that does not name it, every bubble is his as before (app, device, chat and null his filled bubble; tool, connected, other and any later hand the outline; the AI's mark only for tool with claude-code, codex, grok or opencode, the labels of the hub's runtime table), held to the Mac's table (`OwnerHandTests`). The window: his chat's bubble (`ChatRow.Hand`, `OwnRowView`), a task's guidance (`SteerRowModel.Hand`, `GuidanceRowView`) and the talk under a card in a chat and on Needs you (`TalkLine.Hand`, `TalkRow`) in the outline (white at 16 %, `Look.OwnBubble`), with the AI's glyph in the Mac's tile at the bubble's lower left corner (`Marks/AiSessionMark`: 18, the card's surface, a ring of white at 14 %, x -7 and y +5 on whole pixels of the screen, `ScreenPixels`; the glyph read from the Mac's logo of the program by `ProviderGlyph` with the Mac's tones, and made at the pixels that the screen draws, round(18 × 0.58 × the screen's scale), each pixel the mean of the area that it covers, `GlyphMask.Scaled`, as the Mac's smooth interpolation) and "Sent by your AI session" on hover and for an assistive app; the inside of the outline keeps the row's hover (a clear fill, `Look.Clear`); an assistive app reads an AI session's talk line as "Sent by your AI session: " and its words, and another hand's as its words alone, never "You: " (`TalkLine.Spoken`); the pane's and Search's line writes "You: " only before his own words (`ChatLine.Preview`, as the lists of the Mac and the iPhone). The proofs' sample states `ai-session` (Claude Code) and `ai-session-marks` (the four programs). **Not on the PC, so nothing to change:** the Mac's feedback rows of a task or a job in its card (`FeedbackRows`: the PC has no such rows); the Mac's chat app mark on the same corner (the PC draws no "Sent from" mark yet, `chat_apps`); the talk of an answered card folded in a chat (the PC shows the talk on an open card and on the request at hand only, as before). **Differs:** the Mac's outline turns white at 40 % with Increase Contrast, and the PC has no such scheme; the tile takes the PC's card surface (#222222; the Mac's is #282828); OpenCode's logo is `Assets/opencode-mark.png`, the mark's alone (the panel beside a chat shows `Assets/<runtime>.png`, and no logo of OpenCode stands there, where the Mac's panel has one). **Waits:** the Mac's piece 2, a task that start_task opens from a message that he did not type (owner API 1.333); with it, the first row of a task's page (`Screens.Task` `Asks`, the task's details; `Pages/TasksPages.cs`), which is always his filled bubble on the PC, also for a task that an agent asked for, where the Mac draws the agent's request in the outline at the left (`TaskRequest`) |
| `company` | waits | the rows Company and Logo of Settings › General › Your profile (owner API 1.349, a part of Founderizer for Teams that the hub lists only while Teams is on): they wait for the Windows owner app's Teams work (decision D88 e) |
| `company_large` | waits | the company's large logo beside the small one (owner API 1.398: `png128` of `POST /ui/company`): with the Windows owner app's Teams work (D88 e), whose rows make both sizes from one picture, as the Mac's do; until then a PC's logo save sends `png` alone, which removes a kept large logo |

## What no feature name carries

- **Each Needs-you item reads on its own** (the Mac's and the iPhone's `SoftList` of Founderizer 0.1.527): built in the
  PC's decode (`HubDecode.Snapshot`: a row that does not decode is left out, with one line of update.log, and the rest of
  the reading stays; `MobileSnapshot.MayBeLeftOut` for an item in neither list), and in the store (part 2): for an item
  that can be left out, a card's field of Needs clarification, its notification and the presses of its steps stay, and a
  press or an answer that waits for it goes nowhere, as for an item that closed, with his typed words kept in the card's
  draft (README.md, "Each Needs-you item of GET /ui/mobile reads on its own").
- **Where the window opens** (`Fleet/WindowPlace.cs`, `MainWindow.OpenPlace`; the owner's answer of 29 November 2026 to
  point 4 of the PC's branding list, "1440 x 900, centred"):
  - **The first window** is 1440 x 900 in the middle of the work area (the screen less the taskbar) of the screen that
    Windows opens it on. On a work area of 1440 x 900 or smaller, in either side, or one too small for the window with
    its edges (the parts that resize it), it opens over the whole screen (maximized). He can always make it larger or
    smaller; its least size stays the Mac's 960 x 560.
  - **The unit is the effective pixel** (the screen's own pixels divided by its scale), for the size and for the compare
    with the work area: 1440 x 900 are the Mac's points, and a Mac point is a Windows effective pixel, so the window looks
    as large at each scale (1800 x 1125 of the screen's pixels at 125 %), and "1440 x 900 or smaller" means the same
    screen room at each scale (a 1920 x 1080 screen at 150 % is 1280 x 688 and opens the window over the whole screen).
  - **As the Mac: no window place is kept; each start opens the first window.** The Mac opens over the whole visible
    screen at each start, also after a smaller window was closed (`FounderizerApp.swift`: `defaultWindowPlacement`,
    `restorationBehavior(.disabled)`).
- **The background repair of servers that exist** (the Mac's sweep in `OwnerAccessSweep.swift` and `FleetStore.swift`: `ServerHardening`, `ServerMemory`, `ServerRestart`, `ServerUplink`, and the start guard for cloud-init's units that the area Setup, servers and owner tools builds now): **waits.** On a server that exists, the hub's own included, these root steps come only from the owner's Mac, so a fleet whose owner has only a PC gets each guard on new servers (the installers) and never on the servers that exist. The owner, 22 November 2026: "we need something reliable for ALL servers". It adds no element to a screen. Its order is rule 7 of section 0.1 of `~/dev/founderizer-plans/reliability-test-fleet-2026-11-21.md` (tested with the fault made on purpose, one server first, his fleet before the customers' track, one step takes it back), and its root part is read by the area Door and security, as the Mac's is. It needs the owner's computer on a PC (Windows step 2) before it can run. Piece L6 (the library, `Founderizer.Setup/RootJobs`) has the engine, the hardening, the browser parts and the access line, with the Mac's programs byte for byte. **The rounds run** (piece U4b-2, `Fleet/RootRounds.cs`, README "The root jobs", "The schedule"): on the owner's computer of a hub whose reading is current, the root round (the hardening and the browser parts) every 300 s and the access line every 900 s, one round of each kind at a time and the kinds side by side, the vault's at once at each new boot or state count of the hub's change token (the Mac's wake; the activity count wakes nothing), stopped by a change of the hub, the generation or the role, with their lines in `root-rounds.log` only. **Differs:** (1) the Mac's store reads every 3 s while the app runs, so its rounds always have a current reading; the PC's store reads nothing on its clock while the window is behind, and the rounds ask it for one read of the fleet at most at the vault's pace (60 s, or 300 s on a hub with no vault), so behind the reading is current about 45 s of each minute (the Windows coordinator's decision (a) of 30 November 2026: the rounds must not stop behind, and the pages still read only in front); (2) a round that runs longer than an hour is stopped and leaves its slot, and its kind is skipped until its task ends (the Mac has no limit); (3) a second copy of the app on one PC runs no round and no read while the first holds `root-rounds.lock`, which only the owner's computer of a hub with its key in hand takes, and which it lets go when it is that no longer, after ten minutes with no current reading, or with its last round after its end (the Mac's app runs as one copy; the PC's lock stays as the guard of the servers until the piece that makes the PC's app one copy lands, and after it). The vault's slot runs U4b-1's `VaultRound`, and a root job reaches a server with the connection that this PC kept from its install or join (`KeptConnections`, which follows a rename in Tailscale), else with the fleet's record of it as root. **Waits:** `ServerMemory`, `ServerRestart`, `ServerUplink` and `ServerLibraries` are the plan's L15.
- **No first host key of a Mac, or of a server that the hub has not reported as Linux, at any port** (the Mac's
  `macServer` rule, `93d95edfb` and `b64e9670f`: such a key is the owner's own step, and `ssh` keeps none by itself):
  no PC counterpart yet. Every `HostKeyRule.TakeNew` call of the PC is the first run's: its check (`ServerCheck`, the
  server that the owner typed), its password or key step (`PasswordOnce.RunAsync` and `KeyAsync`, the same server), the
  install of the hub's server (`Installer`, the server that the owner typed or, from `MakeFleet`, the one that the PC made
  at the provider, also a try again), and the join of the manager's server, which the PC made at the provider
  (`SetupStore.RunJoinAsync`). The Mac's own first install keeps a first key in the same way (`portGivenFor`), for a
  server that no hub has reported yet. So no such call of the PC reaches a server of a hub's list, and every root job runs
  under `Known`. The piece that first connects the PC to a server of the hub's list (a server's page check, a Mac server's
  screen or vault) takes the Mac's rule.
- **The line, the minutes and the bar of an install on the first run's build page** (F4 of the owner's feedback of 22
  November 2026, pieces 2 to 5; the Mac's `InstallPhases`, `InstallHold`, `MachineInstallModel.record` and
  `FleetBuildLine`): built, through the shared vectors (`install-reads.json`, `InstallVectorTests`). The line is the one
  table's phrase of each plan step and of each heading of `hub.sh` (`InstallPhases.StatusOf`, `HubHeadings`). The
  minutes count from the start of the step that runs, not from its last report (`InstallView.Reported`), and show only
  while they are true: not past the step's estimate, and not while three reads in a row of the installer's log reach no
  server (`InstallProgress.Unreachable`): there the PC and the Mac match, and on the Mac's build page too that is all
  that piece 5 changes. Each part of
  the bar is the units that ended (the plan's steps and the installer's headings, `InstallPhases.InstallerHeadings`),
  never the clock; one press's hold, kept at each report, keeps the furthest share of each part while the press runs,
  and the line of a heading that the table does not have (`InstallHold`, in `InstallView.Hold`, applied by
  `InstallView.Phases`); a new press starts it again. The part that runs breathes
  (`BuildLine`, the owner's "Yes, as drawn" to the Mac's picture P7). The PC shows no install page with the steps under
  a title, so the Mac's look (a) of Add server has no place here yet. **Waits:** the stall line under the bar (the
  Mac's "This Mac cannot reach web-1 now. It tries again.", piece 5): the PC has no page for it yet. A join says
  "Installing Founderizer" for its whole step on both apps; piece 1 (join.sh headings, and a reader of a join's lines as
  they come) is not built on either, and `JoinHeadings` waits for it. The server's sign that makes itself by the steps
  (piece 6) stays the Mac's, as an agent's making does.
- **The connections that this PC keeps from its installs** (the Mac's `InstallTargets`, piece U4b-1): built (`KeptConnections`: host, user, port and `PortGivenFor`, by the hub and the server's name; the hub's install and the manager's join of the first run write it). Not kept, each with its reason: the Mac's `identityFile` (the PC logs in with its one key, the app's own, so a record names no key), its `hostKeyName` (only the Mac's root route of the hub's server sets it, and the PC has no root route: its host keys go by host and port, `HostKeys`), `rootKeys` (the door round's keys of the kept root connections, and the PC has no door round and one key), and the join of a later agent's server (`AgentServer`, L4b; the hub records root for a joined server, so its root jobs have a connection on record). Start again forgets each connection of the hub that it ends, as the Mac's does, so a new install at the same address is the one that the root jobs use, and with the hub's server deleted it drops that hub's pins of the central vault (the Mac's `centralVaultPins`); the hub's own newest install takes the place of an older connection of the hub's server, at the row's own address only. Start again does not yet forget the root jobs' records of that hub (`root-jobs.json`: the hardening's and the browser parts' counts and the access line's marks, the Mac's `serverHardening` and `ownerAccessInPlace`): they are by the hub's address, the server's name and its private address, so a new hub at the same address with a server of the same name and the same private address (rare: a new Tailscale node gets a new address) takes their counts and the access line's mark, and that server then gets no access line until the mark goes; `RootRecords` is L6's and U4b-2's to change.
- **The hub on this PC's Tailscale** (the Mac's `FleetOnTailscale`): built. `Tailnet` reads `tailscale status --json`,
  asks each device's `/health` in two seconds, and takes the first that answers; the store looks every five seconds while
  it is in front with no hub (`StoreState.Search`). The screens give `ITailscaleStatus`, which runs Windows' Tailscale.
  **Where it differs:** the Mac's first run takes a hub only when it serves the Mac (`FirstRunView.findFleet`), and says
  nothing of one that does not. The PC takes the hub that answers, so that a code of 8 goes to it, and a PC with no key
  of its own there yet (no key and no reading of that hub, `StoreState.WaitsForItsFirstKey`) shows no line of the hub's
  refusal for no key on Add this PC and Settings, which are its step; the other pages say that this PC is not enrolled,
  with no "again" (the clean install of build 102, 3 December 2026). A PC that had a key keeps its reading, and with it
  the hub's words.
- **Connect** with the iPhone's rules for an address: built (`OwnerStore.ConnectAsync`, `HubClient.Address`).
- **Fewer changes** from the store: built. A change only when a model of a screen changed, with its parts
  (`StoreChange.Parts`).
- **The key in the TPM, and its unlock by Windows Hello**: waits (the screens' `IKeyProtection`; plan, slice 1.5).
- **A press that comes while the store cannot write** (the window draws a change after the store made it): built. It
  waits for the write before it, or for the read that comes, and goes then, in the order of the presses; a lasting
  reason gives the owner's words (`StoreState.HoldsWrites`). The Mac draws its buttons on the thread of its store, so
  no press comes between there.
- **The app's own update** (the Mac's `AppUpdate` and `AppUpdateInstaller`, slice 1.6): the library's part is built:
  the Windows build's manifest (`WindowsManifest`, a third kind of signed text, `founderizer-windows-1`), the read of
  the channel and the comparison of builds (`WindowsUpdate`), and the download with its size and SHA-256
  (`BuildDownload`). The publisher check, the unpack, the launcher and the swap wait for the screens; the release job
  and the website wait (`~/dev/founderizer-plans/windows-app-release-design.md`).
- **The tester build** (no Mac twin: the Mac has no unsigned kind; `~/dev/founderizer-plans/windows-app-plan-v2.md`,
  section 4, rule 20, and piece T1): built, in the code that only `-p:FounderizerTester=true` compiles (`TESTER`). Its
  setup installs only the zip that its carried tester manifest names (`founderizer-windows-tester-1`, the tester key of
  `release/tester-key.pub`; `TesterManifest.Check`), and only where each build of the folder says `"tester": true`
  (`TesterMark`); its update reads `downloads/tester/windows-<arch>.json` and takes a tester build, or the move to the
  signed build when each of its files carries its own app's signature (`TesterMark.UpdateRefusal`, with
  `Publisher.Refusal` unchanged). A signed build holds none of it (`release/build-release.ps1` reads that from the
  built bytes).
- **Pings while the app is closed**: not planned in step 1 (decision D4).
- **The app runs as one copy** (the Mac app runs once; the Windows coordinator's piece of 29 November 2026, branch
  `win-one-copy`, with the readers' follow-ups of 30 November): built, one copy for each store folder. The app's own Main
  (`AppStart`, the project's start object; WinUI's generated Main is off) decides before Application.Start, so a second
  start makes no App, no window and no store (`OneCopyGate.Decide`), and ends with its own exit code
  (`OneCopy.HandedOver`), which the launcher counts as no failure. It takes the store's gate, a mutex of this user's
  session (`Local\`), and the app's key of its store from the Windows App SDK (`AppInstance.FindOrRegisterForKey`), both
  named from a hash of the store folder's full path in one case form (`Founderizer.Install/OneCopy.cs`: another Windows
  user, another store and the proofs' sample never share one). A second start of the same build (from Start or a
  double-click) gives the copy that runs its start and the foreground, and ends: that window comes to the front,
  restored (`MainWindow.ActivatedAgain`). A notification's press while the app runs reaches it in its own process, as
  before, and opens Needs you at its request (`WindowsNotices.Pressed`). A start after the window closed, while that copy
  still ends (it says so at once, in the window's first Closed handler), waits for its end (at most 60 seconds) and opens
  the app; when two starts wait so, the second gives its start to the first. After any wait that runs out, a start goes
  on only when no copy holds the store's key and no copy shows a window; else that copy has its start. A start on a free
  gate gives its start to a copy that went on without the gate (it still holds the key). The launcher's rule: while a
  copy holds the store's gate, a start goes to the current build, which hands it to that copy, and a waiting build
  waits for the update's own restart (`LaunchPlan`, `OneCopy.GateHeld`); the update's restart (`--after`) always tries
  the new build, which hands its start over (75, no failure) when another copy came first. The update's restart
  (`--after-update`) meets the gate like any other start, and goes on only when no copy of the store shows a window after
  60 seconds (`OneCopyGate.UpdateWait`). Each decision is a line of the install's update.log. **Known limits:** the
  Windows App SDK scopes a key by the program's own path (its `ComputeAppId` hashes the module's file name), so a copy
  of another build is kept out by the gate alone: the second start brings that copy's window to the front and ends, and
  its start does not cross builds. **An app from before this piece holds no gate:** the first update from it (or a setup
  run while it runs) starts the new build beside it, so two copies run once, until the old one closes; a setup run
  while a copy of this piece runs puts the new build in place as "next", and that copy keeps the start until it closes
  (or until its own update's restart). A Start press in the old copy's last moment of an update can come before the update's
  restart: the old build opens again, the new build hands its start over and waits, and the update installs one start
  later (its download comes again). The launcher counts a copy that ends, because a copy that went on without the gate
  can run behind it, whose key a new build cannot see. A notification's press for which Windows starts a new process (the copy
  that runs has no activator: it starts, or it ends) is never read in that process before it registers its own (the
  SDK's rule): it waits for the gate at most 10 seconds (`OneCopyGate.EndWait`) and then opens the request itself; when
  another copy is still starting, that copy's window comes to the front and the press is lost. A copy that hangs at its
  end (its window closed) keeps its gate: a start waits 60 seconds, then goes on with no gate (two starts at that
  moment make one copy: a start goes on only while it holds the store's key), and later starts give it their start. A second start's `-openPage` (a proof's argument) opens no page in the copy that runs: its window only
  comes to the front. (`OneCopyTests`, `InstallTests.AStartWhileAnUpdateWaitsLeavesTheUpdateWaiting`,
  `WindowRulesTests.ASecondStartEndsBeforeTheAppIsMade`, the lane proofs of `win-one-copy`.)
- **No crash at the app's end, and no crash report leaves the PC** (PC piece E1, 28 November 2026): built. The Mac
  sends its own crash reports only with the owner's switch (`error_reports`); the PC sends none, and Windows Error
  Reporting (WER) sends none of the app's for the kinds that part 2d measured (below).
  (1) **The end.** The UI thread's context is `ExitSafeContext` (`Fleet/ExitSafeContext.cs`, installed by `App`): once
  the window closed or the queue began its shutdown, it drops a continuation that WinUI's ended queue refuses, where
  the dispatcher's own context threw on a pool thread and ended the process with 0xE0434352; before the exit, a refused
  continuation is still a fault. Each callback that the app gives the queue, each timer's tick, the AppWindow's change
  handler and a composition batch's end go through one wrapper (`Fleet/UiQueue.cs`, `QueueGuard`); after the exit
  began, such a callback does not run. A callback that throws, there or in the context (an async void method's
  exception), goes to the app's own end (3): WinUI raises no UnhandledException for it and would end the app with a
  stowed exception (0xC000027B) and event 1000. `WindowRulesTests` holds that no callback goes around the wrapper. A
  window that closed draws nothing more.
  (2) **The exclusion.** Each program of the app's own takes its file name out of WER's reports for this user at each
  start, before any other work (`CrashReports.First`, one body for the app's module initializer, the launcher and the
  setup): `WerAddExcludedApplication(name, false)`, one value of HKCU only, read back; a failure is a line of
  update.log and stops nothing. **WER matches by the file name only**: each other program named `Founderizer.App.exe`,
  `Founderizer.exe` or `Founderizer-Setup-<version>-<arch>.exe` is out of this user's reports too, and a copy of the
  app under another name is not. A name whose value was not there before goes into the install folder's record, and
  the removal (`--uninstall`) takes away only those values; a value that another program set stays. When the value
  cannot be read before or after its exclusion, the record keeps nothing, a line of update.log says so, and the removal
  leaves that value. The same first work calls `WerSetFlags(WER_FAULT_REPORTING_FLAG_NOHEAP)` for the process (Door's
  second layer): by Windows' rule for the flag (not measured: 2d removed only the exclusion), a report that WER still
  makes carries no heap dump; the memory that the stacks point to can still hold small parts of data. The flag does not
  change a dump that a setting of the PC asks for (below).
  (3) **An exception that nothing caught** (`AppDomain.UnhandledException`, WinUI's `Application.UnhandledException`,
  and the wrapper and the context above; each measured on lane 2 with a fault on purpose, `FOUNDERIZER_FAULT`) is one
  line of update.log, with its types and frames and none of its words, at
  most 32 K characters (a bound of the line, not of the log: the launcher trims the log to its newest half megabyte at
  its own start, when it is over one megabyte), then the last acts of the app's parts (`LastActs`, at most 2 seconds), then the end by TerminateProcess
  (exit code 70), also when the line cannot be written: no report, and no event 1026 or 1025 of ".NET Runtime" in
  Windows' Application log. A task's exception that nobody read is a line too, and ends nothing. A throw after the
  exit began (a continuation, also an async void method's throw that the ended queue refuses, or a callback of the
  queue, as the window closes) is dropped, and is no crash: its record is one line of update.log with its types and
  frames. The window's first Closed handler begins the exit, before any other handler of the close (one of them could
  pump the queue), and takes the store's dispose's throw itself. The store's dispose never throws from its call: a
  step's throw (such as a held answer's) is a task that is faulted at once, before any wait (`OwnerStore.DisposeAsync`),
  and `DisposeEnd.Ended` writes its line, "the store's dispose threw", before the close goes on; a throw of the call
  itself, which another source could make, is its line in the handler. Measured on lane 2 (28 November 2026) with the
  proofs' fault on purpose at the dispose (`FOUNDERIZER_FAULT=dispose`, after a clean dispose of the store, with no
  chats read and no held answer): the task that is faulted at once (the release route), and in the first turn of E1b a
  throw of the call itself. Tests hold the rest: a held answer's throw is the store's task, faulted at once
  (`AnswerHoldTests`), and Ended writes the line of such a task before it returns, and of a task that faults later when
  it faults (`ExitTests`); no test runs the two together, and none runs a close during a chats read. **It may leave no
  line:** when a step threw, the dispose's rest (the wait for the chats' read, the client's end) stays detached, and a
  fault of it writes nothing (the client's end does not throw in practice); and a later fault is written only while
  the process still lives. A cancel, which a normal close makes, writes none (also a TaskCanceledException of an
  HttpClient's timeout; an AggregateException of cancels only still writes one). These lines and those of tasks'
  exceptions share one cap: 20 lines in a run, and then one line that says that the next are not written. A held
  answer that cannot go at the end usually leaves no line (no finalizer runs at the exit): one that the outbox could
  not take is the store's storage error (whose words are never written to the log), one whose later part fails ends in
  its own task, and one that waits for its turn stops at the dispose. A send that the client's end cuts at the close is
  not lost (the outbox saved it before it went, so it loads as a request that waits, with Try again), and leaves no
  line. At the end each held answer goes, also when one before it throws, and each other step of the dispose still
  runs.
  **What can still reach WER or the log**, kind by kind: an access violation in native code (such as WinUI's
  `Application.Start`), a native fast fail (0xC0000409, such as WinUI's input module `Microsoft.UI.Input.dll` ending
  the app with FAST_FAIL_FATAL_APP_EXIT, seen in two reports of lane 3 on 25 November 2026), `Environment.FailFast` and
  a stack overflow run no handler of the app and no last act. WER makes no report of them as far as the exclusion holds (2d measured it for a native fast
  fail and for FailFast); where it does not hold, the report has no heap dump, by Windows' rule for the flag (not
  measured). A kill makes no report and no event. A window that does not answer and that the owner closes can make a
  hang report and event 1002: as far as the exclusion holds, no report; the event is Windows' own; neither is
  measured. A stack overflow of .NET can write
  event 1026 with its frames. For the others, Windows writes its own event 1000 ("Application Error": the program and
  its path, which holds the user's folder (C:\Users\<name>\...) and which each user of the PC can read, its faulting
  module and that module's path (also in the user's folder for the app's own modules), and the exception's code, no
  words of the exception) or .NET's event of a fatal error (1025 for FailFast). **The PC's own settings, which the app does not
  change:** a machine policy of WER can override the user's settings; an administrator's `LocalDumps` (also
  `LocalDumps\<exe>`) can still write a local dump, a full one with the heap at `DumpType=2`, and a just-in-time
  debugger (`AeDebug` with `Auto=1`) can still start, for a crash that no handler of the app takes; a .NET dump variable
  that the user or an administrator set (`DOTNET_DbgEnableMiniDump`: with the heap by default, full at
  `DOTNET_DbgMiniDumpType=4`) can write a dump of such a crash. The flag of no heap changes none of these. For an exception that the app's handler takes, none of
  them runs, as TerminateProcess ends the process before them. **No program of the app, and no library in its process,
  turns on a crash dump** (no .NET dump variable, no LocalDumps or AeDebug key; `WindowRulesTests`). **The Windows App
  SDK's own telemetry:** its packages have no build property of telemetry; what its runtime logs goes through Windows'
  own diagnostic data, under the PC's setting, which the app does not change.
  **update.log holds other lines too:** the updater's and the launcher's lines carry an exception's message (a path can
  hold the user's name), and the setup writes its own full path at each run (`starts: <path>`, often in the user's
  Downloads folder). Nothing sends update.log; a later send of it must not send it whole.
  **2d, measured on Azure lane 2 (Windows Server 2025), 28 November 2026:** with the machine policies Disabled removed
  and AllowTelemetry at 1 for the control's time, and both consent policies kept at 1, a control with no data named
  `Founderizer.App.exe` with its exclusion removed was reported and SENT three times (CLR20r3 for an unhandled
  exception and for FailFast, BEX64 for int 29h, a native fast fail; events 1001); the same control with the app's
  exclusion made had no report folder and no event 1001 for the same three ends; the real app's faults (pool, ui, queue)
  from a fresh copy had no report and no event. So the consent policies did not stop the reports, and the per-user
  exclusion did. Not measured: an access violation in native code and a stack overflow.
- **Two presses of the first run's provider pages** (the Mac's `CloudChoice` and `FirstFleetChoice`; found by piece U2
  of step 2, 22 November 2026): gaps of the PC's model, not drawn until it has them. "Servers in another project?"
  under a Hetzner list (the Mac's `askAnotherProject`: the next token takes the place of the one this computer holds)
  has no press in `SetupStore`, and set 8 draws none. "Use this server" for a server of the account's list (the Mac's
  `useExisting`: the hub's install on a server that the account holds) has no press either: the window draws the
  account's servers grey, with the new server chosen and "Make the server". Each waits for a library piece of its own.
- **Hostinger in Add server, a provider that bills by the month** (the owner's "Yes, as drawn" of 25 November 2026 to its
  card, the guide link under each key page's field, the server list's bought rows and "Buy the server" with its charge
  line, and the question before a bought server's Remove): **waits** on the PC. The Mac's FleetCore holds the calls
  (`CloudServers` for `.hostinger`, `HostingerTests`) and Add server's cards are `CloudProvider.addServer`; the first
  run's cards, and so the shared vectors (`cloud-requests.json`, and Start again's words in `setup-words.json`, which
  take `CloudProvider.shown`), stay the four
  providers that bill by the hour until the PC's twin has Hostinger. The guide link of the four (`CloudProvider.guide`)
  is built on the PC's first run (28 and 29 November 2026): "Step-by-step guide ↗" under each field of a provider's
  token, the hub's provider's on its page and the manager's own provider's on its page and on the build page
  (`SetupParts.Guide`, `CloudProviders.Guide`), in English, as the PC's words are. Contabo follows the same way.
- **Contabo in Add server, a provider that bills by the month** (the owner's "Yes, as drawn" of 25 November 2026 to its
  card, its key page of four values and Connect, the bought rows and the charge line, and the Remove words; built on
  the Mac on 1 December 2026): **waits** on the PC, as Hostinger does. The Mac's FleetCore holds the calls
  (`CloudContabo.swift`: the OAuth password grant and `x-request-id` of each request, the price table
  `ContaboProduct`, the purchase for one month, the setup of a VPS with no system, the wait of up to six hours, a new
  network key for a server that ran after the key's hour, and the cancel in place of a delete; `ContaboTests`). The
  PC's twin needs a key page of four fields of its own (`ContaboKeys`), and the same table of prices.
- **The setup of an inactive agent on a key or a model server** (OpenCode, and Grok with a key; the owner's rule of 30
  November 2026 that every feature works for each runtime): **built** (U5f), the hole that U5c wrote. The Mac's
  `AgentSetupFlow.shows` with `modelProvider` and `AgentSetupWizard`'s `accountPage`, `installStopped`, `installAgain` and
  `grantAgain`: its install, "Setting up", the check and the activation by themselves, and "Activate" with one line over
  Try again. Its AI comes from GET /ui/team (the PC's reading has no `model_account`); the gate of its page in place of
  its chat (`AgentSignIn`) takes an inactive agent of an account's program on a hub with `model_accounts`.
- **The other provider's card on the provider page of a manager that has its server** (the Mac's `providers` in
  `AgentSetupWizard`, found by piece U3 of step 2, 22 November 2026): a gap of the PC's model. The Mac draws both cards,
  and a press on the other one starts its preparation and then the switch (`AgentSetupFlow.Start.prepare`,
  `prepareServerRuntime`, `agentRuntime`). The PC's `AgentSetupModel.Cards` gives the manager's own provider alone,
  because the PC has no write for the preparation and the switch yet: a second card would do nothing. That page shows
  only after a failed install or a sign-in that stopped; a manager with no server still gets both cards. It waits for
  the change of an agent's provider (wave C, the agent's page).
- **The slider of "Your fleet's servers" in the manager's setup, with its root step on the hub's own server** (the Mac's
  `fleetServers` with `HubShareModel`, found by piece U3): a manager with no server of a fleet whose first run did not
  keep a step, or whose "1 server" needs that root step, does not have its page: the setup does not take the window
  there, and the manager's page shows with the pane (wave B, pieces L6 and U3b). Where the
  wait for the hub's own server stops, the PC says the Mac's words over Try again, which waits again; the Mac shows its
  slider there with Continue.
- **Enter on the hub's checks that did not pass** (the Mac's `MachineInstallRun`, found by piece U3): the Mac's "Open
  Founderizer" is no default action, so Return does not press it. The PC's page does not press it on Enter either, but
  WinUI gives the first button of a page the keyboard focus when the window opens, and a focused button takes Enter
  before the page does (measured in the VM on the welcome page): on a page that opens on these checks, Enter presses
  "Open Founderizer" through its focus. A page that does not keep the first focus on that button closes the gap; it
  touches the focus of every page of the first run, so it waits for its own piece.
- **A team card** (the manager's `change_team`, owner API 1.214 and 1.244; piece U5b): **built.** Its yes options are
  rows that the PC presses, in a chat and on Needs you (FleetCore's onlyOnAComputer .teamYes leaves them to a computer's
  press, and the hub takes a PC's: `TEAM_PRESS_CLIENTS`); its Details are the hub's own words of the change, whole (bold,
  lists, the quotes of each profile's lines before and after); his press waits its 5 seconds and goes as its choice; and
  its answered mark says where the plan stands (`need_marks`). Typed words that are a yes get the hub's own refusal in the
  request line ("Press the option to make this change: words change nothing on this card."), as on the Mac.
  **Differs:** the agents, servers and files that the Details name are words, not badges (no `CardNames` yet). The setup of
  an agent that the plan adds, in place of its chat (`ManagerSetup.ForAgent`, the plan's L4b), is not U5's: it is U6a's
  builder's (App shell's word of 29 November 2026) (`OtherCardsTests`).
- **A request card in a window of its own** (the Mac's `NeedWindows`, 21 November 2026): gone on the Mac too. This row
  is older than F12: the Mac made that window a badge of its own (`3a3918216`). The PC has no card window, so nothing
  becomes a badge there.
- **F12, the answered card** (the Mac's rule of main: Founderizer 0.1.482, `bbceecaa5`, with `602a5ae22`, `4eab9ccd7`,
  `1bf823237`, `dc201e335` and `3a3918216`, then the owner's words of 26 November 2026, "it should be somewhere in the same
  area where I just clicked the card", `5725e49dd`, `821835521`, `d8c21972a`, `bd849d8c3`; piece U5a): **built.** Each
  answer that a card sends (an option, the ticked options, a quick reply, his words with the box's files, the last press of
  a card with steps) waits in the store's state for 5 seconds (`OwnerStore.Hold`, `StoreState.HeldAnswers`, `HeldAnswer`,
  `OwnerStore.AnswerWait`), and nothing of it reaches the outbox or the hub meanwhile; then it goes on its path of before
  (`Press`, `TickAsync`, `Reply`, the typed answer's), only to the hub and generation of the press. **One held answer for
  the whole app**: his next answer on any card sends the one before it at once (`SendOthers`; an answer that goes at once
  counts too, a press that is dropped does not), so Undo is for his last answer only. **The card completes at once**: in
  a chat it folds with his answer; on Needs you the request leaves the lane as an answer on its way does
  (`StoreState.AnswersOnTheirWay`), the one under it comes to hand, and the page keeps that one as its choice
  (`NeedsModel.Choice`), so the request that he answered does not come back to hand when the reading folds it; a request
  that ended in another way still stays at hand with its answer. **A hold knows its page** (`HeldAnswer.Place`: Needs
  you, or an agent's chat) and keeps its 5 seconds on every page, and **its one Undo stands where he gave it**: on Needs
  you the badge under the request at hand (`NeedsModel.Badge`, `Pages/AnswerBadge.cs`, `NeedsPage.PlaceBadge`: 20 under
  its end, in the middle of its column, at most 540 wide, at the column's foot less 24 when the request is higher than the
  column, under "Nothing needs you" after the last one, and it moves with the next request over 0.2 s); in a chat Undo at
  the end of the folded card's line, with no mark (`RequestCard.Holds`, only for an answer given in that chat: one given
  elsewhere stands folded there with its check); on every other page the badge at the foot of the pane, under the line
  and over Settings, whose room grows over 0.18 s and goes over 0.12 s (`PaneModel.Badge`, `MainWindow.ShowPaneBadge`).
  The badge (the Mac's `AnswerBadgeCapsule`): one line in the hover tag's look (#2E2E2E, an edge of white at 12 %), a check
  for a press or ticks and none for his words, the folded card's words of his answer cut with "…", and "Undo" in the
  link's colour with the hand, never cut; it comes up 8 and fades in over 0.18 s, fades out over 0.12 s, and new words
  fade in over 0.15 s; none of it with Windows' animation effects off. **Its Undo brings the card back** (`AnswerBadgeModel`,
  `OwnerStore.UndoOnAPage`, `MainWindow.UndoHeld`): the card opens as it was (his typed words back in the box, his ticks,
  his files; `StoreState.Undone`, `AnswerBoxModel.Given`, `OptionsModel.Ticked`, the ticks once, to whichever view shows
  the card next: `AnswerBoxLoad`, `OwnerStore.TicksShown`, the Mac's `restoredTicks(of:)`), Needs you with the request at
  hand, or the agent's chat with its card in view (`ThreadList.Reveal`, the Mac's `chatFocus`). **Ctrl+Z** takes the held
  answer back in the same way while the focus is in no text box, which keeps its own Undo (the Mac's Edit › Undo, on every
  page; the PC has no Edit menu, and no element shows it). The pane's count of Needs you is one less while an answer is
  held, on its way, or taken by the hub before its reading has it, and back after Undo (the Mac's `needsWaiting` takes
  away the held and the leaving answers; the PC also takes away the outbox's request and a receipt that its reading does
  not have yet, so its count does not come back for a moment between the receipt and the next reading). An assistive app reads the badge as one group,
  "<title>, answered: <words>", with its button Undo, and on Needs you hears "Answered: <words>" and the title of the
  request at hand as the request leaves (Narrator's notification; "Answered" alone only for files alone). His typed words
  stay in the store's draft and its file while they wait (`SetAnswerDraft` keeps out the view's empty box), and the
  receipt takes them out, so a crash, a kill or the app's end loses none; an answer that did not go opens its card with
  its ticks and words (`LeftAsync`). It is taken in one step with the check that it still waits, so the wait, the app's end
  and Undo never send it twice. The ticks and his words wait until the store can write, as an option's press does
  (`OwnerStore.WritableAsync`, the Mac's `writable`). Not held, as on the Mac: a key request's answer, a card whose own
  request waits unsent (its press is dropped), and a quick reply while a file of its box goes up. The window's close and
  an update's restart end the store (`DisposeAsync`), which sends what waits at once: what the store can write now is in
  the outbox before the store ends; one that cannot go in this run goes nowhere, and its request stays open on the hub.
  The update waits while an answer waits (`Updater.CheckSwap`). Pause (`RequestCard.Pause`) and the mark that opens the
  task (`RequestCard.OpensTask`, `MarkPress`) are as before (the owner's "Both (Recommended)", "Yes, open task" and "Gray
  pause, as the row" of 21 November 2026). The proofs' sample states `undo` (an answer in the manager's chat: Undo on its
  card's line, and the pane's badge on any other page) and `undo-needs` (an answer on Needs you: the badge under the next
  request) (`AnswerHoldTests`, `SwiftWordsTests`, `CardQuestionsTests`). **Where the plan's line was wrong**: U5's line in
  `windows-app-plan-v2.md` says "an answer held on a page goes when the page goes", which is the rule of `602a5ae22` alone;
  the Mac removed it on 23 November (`dc201e335`, the owner's F22: the hold keeps its 5 seconds on another page, and the
  badge's Undo brings the card back), and on 26 November moved the badge to the card where he answered. The PC follows
  the Mac of main (App shell's decision of 29 November 2026). **Not on the PC, so nothing to change:** the Mac's card
  window and the job's detail card, which have places of their own (`3a3918216`, `d8c21972a`); the press that opens Add
  device or a GitHub App's flow with no hold (`1bf823237`): the PC presses neither. **Differs:** the Mac's VoiceOver reads
  the badge as one element with the action Undo, and the PC's Narrator as a group with one button; the badge's words are
  the folded card's, with no badge of a name in them (the PC has no `CardNames` yet).
- **A request card's one badge for a name beside its role, and a chip with a copy icon on each value** (the Mac's
  `CardJoin` and `CardValueText`, 21 November 2026; the owner's "Yes, as drawn"). The iPhone's card has the chip (`CardValueWords` in `ios/Sources/CardValueChips.swift`); the iPhone
  draws no name badges, so the one badge does not apply to it.
  Windows: **the chip is built.** Each value that the agent put in inline code (`CardValues` in `Founderizer.Core`,
  FleetCore's rule with no names; `RequestBody.WhyValues`, `TaskValues`, `DetailsValues`, `TodoBehindValues`, none
  in a door's script) is a chip in the reason, the task, the steps and the details of a request's card in a chat and
  of the request at hand in Needs you (`Pages/ValueChips.cs`, `Blocks.FillValues`), never in the folded start of a
  reason, his answer or a chat's message: inline code's fill, a copy icon (Fluent's copy) after the value, muted,
  in the words' colour and the chip a little lighter under the pointer, the hand, a press anywhere on the chip
  copies the value exactly to the system's clipboard and the icon is a check for 1.5 s; Tab reaches the icon, Enter
  or Space copies, and an assistive app reads "Copy <value>". No character is added (the icon's room is the spacing
  after the value's last character), and a value that wraps has its icon on its last line. The library reads a code
  span as CommonMark and the Mac do (`InlineMarks`: one space from each end only when both have one, a line's end as
  a space, a backslash and an entity in code as written, a whole run of backticks), so that a copy holds the Mac's
  characters (`CardValuesTests`). The proofs' sample state `values` shows such a card. **The one badge waits:**
  Windows draws no name as a badge in a card's words (no `CardNames` yet), so there is nothing to join; and so a
  knowledge file's path in inline code is a value on Windows, where the Mac draws its badge.
- **An agent by its name, with its role beside it** (the Mac's `AgentNames.label` and `AgentNames.role`; the owner's
  answers of 22 November 2026 to F16, option (a): "Each place of the Mac, iPhone and PC apps ...", and "The name with
  the role in grey"): built. `AgentBook.Label` gives the owner's spelling of the name where the hub keeps one
  (`agent_spelling`), else the name with capitals, and the role only when one word of it is the name ("Fleet Manager"); `AgentBook.Role` gives the role beside it, and `AgentBook.Matches` still finds an agent by
  its role. Every `Names.Label` follows ("From Wren · 14:32", "Message to Wren"). The pane's row draws the name, then
  " · " and the role, muted (`AgentRow.Role`, `AgentRowView`), and the chat's panel the name over the role
  (`AgentPanel.Role`, `Pages/Panels.cs`). The words are the vectors' (`swift-words.json`, `label` and `role`). The
  pill over a chat shows the name, then " · " and the role muted, as the Mac's chat header (F16 piece 5;
  `ChatModel.Role`, `PillTrail`, `Pages/ChatPage.cs`), and an assistive app reads "Chat with <name>" (`PillWords`), as
  VoiceOver reads the Mac's. **A follow-up:** the pill's words are a TextBlock in a horizontal StackPanel, which never
  cuts, so a very long role widens the pill past a narrow chat column, where the Mac cuts the line's end; a `MaxWidth`
  from the column would cut the role first. The search card's agent row draws the name, then " · " and the role
  muted, as the Mac's search palette row (`SearchAgentRow.Role`, `Trail`, `Spoken`, `Pages/SearchCard.cs`), and an
  assistive app reads the name, the role and the row's line, as VoiceOver reads the Mac's.
- **An icon button has no grey ground at rest** (the owner, 23 November 2026: "dont add the grey backgroundto the icon
  buttons unless on hover"; the Mac's `IconMetrics.fill`). Windows: built. `Buttons.IconOnly` drew Windows' button face at
  rest in two places (Read again of a picture that did not load, in a chat and in a request's option); it draws none now,
  as every other icon button of the window, and Windows' subtle fill comes under the pointer and on the press
  (`WindowRulesTests`). The iPhone has no pointer, and nothing changes there. **While one cannot be pressed its mark is
  dimmed** (0.45, the Mac's): its mark has a brush of its own, which the style's disabled colour never reached, so a
  disabled Pause or Stop looked as one that acts, with its face and without it.
- **A create after a 5xx, no answer, or a success with no id is not "nothing there"** (finding 3 of the checked audit of
  24 November 2026; the Mac's `CloudServers.madeMeanwhile`, `followUp`, `failed`, `create` and `remove`,
  `CloudError.unsure` and `takenBack`, and `BuildRecord.AtProvider.after`, `003053345` to `ee720b384`, with the vectors
  of `442ce8f17`; the success with no id is the next row): built. After the provider's own fault answer (a 5xx), or no
  answer, to the call that makes the server, `CloudServers` reads the servers with the call's own mark before it takes
  anything back (`MadeBehindAsync`: at Hetzner the servers behind the call's firewall, at Akamai its firewall's Linodes,
  at Vultr the instances behind its group, at DigitalOcean the droplets with its tag, which the droplet now carries with
  the tag of what it is for; each of the call's own name only, as the next row says). The one there
  goes with the firewall (`TakenBack`, which the build's record reads as nothing); every other end takes nothing back
  (`Unsure`, read as not known, so the name stays in use), and reads on for the mark every 30 seconds for the join
  key's hour (`FollowUp`, `FollowReads`), which deletes the server that comes, again while it stays, and never two. A
  server that does not go keeps its firewall; Hetzner's `locked` deletion is asked again; a gateway's page of HTML is
  said by its status; the words are the Mac's catalog's (the vectors hold them). A 4xx stays a refusal with no read.
  The PC's two differences: (1) the Mac's Back on its way is a stop of the call (a cancel) on the PC, which ends as a
  call with no answer; the PC's first run has no Back while a build runs (`SetupStore.Runs`), and a cancelled build
  changes nothing of its page (`CloudStep`, as the Mac's build); (2) a stop before the call for the server goes sends
  nothing (`CloudServers.CreateCallAsync`): the PC takes the firewall back, and the build's record stays not known
  (`CloudStep`'s cancel), where the Mac reads the mark and ends `Unsure`. The PC's way is the safer one: no request
  went, so no server can come, and the name stays in use all the same. **A gap:** the account's list carries what this
  app made each server for (`CloudExisting.MadeFor`, at DigitalOcean now too), and no PC code reads it yet: the Mac's
  `CloudExisting.unfit` ("Used by Founderizer") comes with pieces L3 and L4, so until then a stray server of an unsure
  end (a `hub-1` that the provider made late) can show as a card in the first run's list (`SetupScreens`) until the
  reads delete it. It costs nothing: a chosen server makes no build (`CloudStep.MakeNew`). L4 ports `unfit` with
  `madeFor`. Start again's firewall deletion is the Mac's and did not change:
  a 5xx at Vultr or Akamai is asked again, at most 10 times, and there only a firewall that nothing but the deleted
  servers uses is asked. **A limit, as on the Mac:** the reads run while the app runs; the mark is not kept in the
  build's record, so a start of the app does not read for it again (the words tell the owner what to delete).
- **Start again with no reading of this PC's own Tailscale** (the Mac's `28c3873003` and `71b5be0ba4` of 2 December
  2026, Setup's fix after App shell's audit of LocalShell's callers; the PC's `9447d35711`): built.
  `StartAgain.OnlineAddresses` gives null when there is no reading: no answer, an empty one, words that are not its JSON
  object, and each status whose `BackendState` is not the text "Running" (none, one of another kind, or another state);
  a Tailscale that runs and sees no device gives an empty set. `StartAgain.MayRun` (the Mac's `mayRun`) reads null as
  "it may still run": with no reading, a server whose machine the private network has stays a row (`IsAlive`) when the
  provider's list does not show it, its 404 is no deletion, and the machines' step stops with "<name> is not deleted"
  and `Words.StillCosts`. Before, no reading was an empty set, read as "offline": the app forgot a server that still
  cost money and removed its machine (`StartAgainTests`, and `SetupStoreTests` for the store's two reads of it). `OwnAddresses` did not change, as on the Mac.
- **The first run's onboarding fixes of 3 December 2026** (batch 6 of the onboarding campaign): built, each the Mac's
  rule. A new server's name comes only from a reading of this PC's network (`ServerNamesOfPc.FreeLive`, the Mac's
  `freeName(live:)` and `CloudServers.newName` of `c96b9ad460`): five reads, two seconds apart, then the build stops
  before a join key and before the provider with `PairingCode.NotOnNetworkWords` over the press, and the list is read
  again; a device's own host name counts as a name, and the join's wait passes over each device of that reading
  (`before`). A hub that Start again left alive is passed over by the search for a hub until the owner connects to it
  (`left-hubs.json`, the Mac's `StartAgain.LeftHubs`, by its address only: the PC's hub is always a number); Start again
  takes the reports' check mark away and the notifications' ledger of that fleet. An ended fleet key under the
  manager's own server (its build or its join) is the fleet's ended key (`SetupState.FleetKeyEnded`), and the server's
  page of a manager with no server asks for the key again while its box holds an ended one. The box keeps an ended key,
  as the Mac's does (`tailscale-requests.json`: `kept` after `fleet_key_ended`). The manager's token page on the build
  page has Back (the Mac's `runs`); the first run's answer on "Help improve Founderizer" is tried again at each reading
  of the new hub and at the hand-over, one try at a time, a minute after a call that failed (the Mac's
  `FirstRunReportsSender.notBefore`); and `SetupStore.Target` reads "[2001:db8::1]:2222".
- **A create's success with no id, and the mark reads by name** (create-unread: the PC readers' points 1, 3, 5, 6 and 7
  of 26 November 2026; the Mac's `CloudServers.unread`, `madeBehind` and `undo`, `CloudError.unread` and
  `unreadTakenBack`, Founderizer 0.1.496, `26a1953e8` to `3bf17a142`, with the vectors of `cc751f285`): built. A success
  answer to the call that makes the server, with no id that the PC reads, reads the call's mark as after a fault answer
  (`UnreadAsync`): the one server there goes with the firewall (`UnreadTakenBack`, which the build's record reads as
  nothing), and every other end takes nothing back and reads on for the hour (`Unread`, read as not known). Before, such
  an answer took the firewall back with no read, and at Akamai a Linode that stayed had none. The mark reads take a
  server of the call's own name only: at Hetzner a second read, of the servers of that name; at DigitalOcean the
  droplet's name; at Akamai the device's label; at Vultr the instance's label, beside the list's own label filter. A
  server of another name behind the call's mark is never deleted, and no server is after a read of Hetzner's names that
  does not get through. A server that the mark read found and that does not go now (a deletion that fails, or Hetzner's
  `locked` after the asks) keeps its firewall, is said as the answer was and never as deleted (after a success with no
  id, as an answer that this app does not understand), and is read for and deleted in the hour after, as one that
  comes late (`UndoAsync`, `FollowUp`). The two new failures have the Mac's words, in the place where the PC
  shows a create's failure today (the build's failure line, `CloudStep`): nothing new on the screen. The vectors hold
  the words and `follow_step`. The Spanish of the two sentences is in the Mac's catalog only: the PC has no Spanish
  words yet, as for each other sentence.
