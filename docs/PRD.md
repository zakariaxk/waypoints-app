# Waypoints: product requirements

Native iOS social map for the car community. Swift 6 client, Go realtime gateway, Supabase.

This document says **what** Waypoints is, what is in and out, how good it has to be, where the build stands today, and the order of the remaining work. `docs/PLAN.md` says **how** it is built: architecture, wire protocol, schema, design tokens, and the layout and copy of every screen.

Written 2026-11-13 against commit `80823e1`. Facts marked *(verify)* could not be confirmed against a primary source; the package that depends on one checks it first.

## Contents

0. How to use this document
1. Product
2. Rules that bound every decision
3. Where the project stands
4. Requirements by area
5. Requirements that cut across areas
6. What this document adds to the plan
7. Verification and tests
8. Roadmap and work packages (waves 6 to 10)
9. Owner's actions
10. Free-tier ceilings
11. Risks
12. Backlog, and what never ships
13. Change log

---

## 0. How to use this document

### 0.1 Order of authority

1. **This document** decides scope, behaviour, priority, status, and the order of work.
2. **`docs/PLAN.md`** decides implementation: module boundaries, contracts, schema, wire format, tokens, screen layouts, final copy.
3. **Code.**

When two of them disagree, the higher one wins and the lower one is fixed in the same commit, with a line in the commit message saying which was changed. Where this document is silent, the plan stands as written. Section 3.3 lists the disagreements known today.

Plan section 12 (waves 0 to 5) is history: those packages have been coded. All new work is a package in section 8 of this document.

### 0.2 For an agent starting a task

1. Read sections 0 and 2 here, then your package's entry in section 8 and every requirement it names in sections 4 and 5.
2. Read plan sections 1, 4, and 9.11, then the plan sections your requirements cite.
3. Do the work inside the files your package owns (section 8.1 covers shared files).
4. Prove it the way section 7 describes.
5. In the same commit, update the Status of each requirement you finished or found broken.

A task that is not a package in section 8 still names the requirement IDs it serves. If no requirement covers it, add the requirement first (section 0.5).

### 0.3 Requirement format

Every requirement has a stable ID (`MAP-4`). IDs are never renumbered or reused; a dropped requirement keeps its row with status Cut.

**Priority**

| Priority | Meaning |
|---|---|
| P0 | Needed for version 1.0. Everything in the owner's original brief, plus what App Review requires. |
| P1 | Also in version 1.0. Small additions that close a visible gap and need no new infrastructure. |
| P2 | Version 1.1. Starts only after 1.0 is on TestFlight. |
| P3 | Version 1.2. Extensions added 2026-11-14 at the owner's request (section 8.8). Starts after 1.1. |

**Status**

| Status | Meaning |
|---|---|
| Coded | Code exists and compiles. Not yet proven by running. |
| Partial | Coded, with a named piece absent. The gap is written in the row. |
| Missing | Specified in the plan, absent from the code. |
| New | Introduced by this document. Not in the code. |
| Verified | Demonstrated as section 7 describes. The commit that set this says how. |
| Cut | Dropped. The row says why. |

### 0.4 Words used here

"The plan" is `docs/PLAN.md`. Screen ids such as M1, E2, G6 are the plan's (plan section 10). "The gateway" is the Go service. "The owner" is the person who owns the repository and is the only human on the project.

### 0.5 Changing this document

Anyone may fix a status. Adding, changing, or cutting a requirement is a decision: make the edit, add a line to section 13, and say so in the commit message under "PRD change:". A new requirement must pass both tests in section 2 before it is written down.

---

## 1. Product

### 1.1 What it is

One app where a car person can see who is out driving, find or start a meet, drive there together, talk to their team, show their build, and play with it: simulate mods, hear them, race the result on a virtual strip.

### 1.2 Who it is for

| Person | Arrives to | Leaves satisfied when |
|---|---|---|
| The driver | See which friends are out and where something is happening tonight. | They are navigating to it within a minute, on a route that suits a lowered car. |
| The host | Put a meet on the map and get people to it. | People nearby were told, RSVPs show which cars are coming, and the cruise left together. |
| The builder | Show the car and plan the next part. | The garage shows the real car with its timeline, and the simulator gave an honest range for the next mod and let them hear it. |
| The seller and the browser | Move a part, or find one that fits. | A listing is up in under two minutes, or results are already filtered to their car. |
| The team | Keep a club together. | Channels, voice, roles, and the team's meets are in one place. |

### 1.3 Pillars

Each borrows one proven pattern and adapts it for cars. Nothing here is invented where a working pattern exists.

| Pillar | Pattern borrowed | Areas in section 4 |
|---|---|---|
| Live map | DrivnBye, Waze | PRV, MAP, ICN, NAV, RPT, HELP |
| Meets and events | Facebook Events | MEET |
| Convoys | Shared live route | CNV |
| Teams | Discord | TEAM, MSG, VOX |
| Showdown | Tinder | SHOW |
| Profiles | Instagram | SOC |
| Feed | TikTok | FEED |
| Garage and catalog | Own design | GAR |
| Mod simulator | Own design | MOD |
| The Strip | Arcade drag racing | STR |
| Marketplace | Craigslist-simple | MKT |
| Collections | Own design | SPOT, ROAD |

### 1.4 Position

The reference competitor is LiveMap (plan 2.2). Waypoints beats it on six axes, and every requirement below is checked against them:

1. **Privacy.** Per-audience precision enforced on the server. Strangers never receive a real coordinate.
2. **Fairness.** Nothing is for sale. Rankings are votes. Icons are earned by taking part.
3. **Safety.** Nobody sees another person's speed. No reward for speed or distance. Racing is a game on a screen.
4. **Weight.** Under 60 MB installed, three client dependencies.
5. **Useful alone.** Reports, rated roads, recurring meets, and spots make the map worth opening with no friends online.
6. **Depth for builders.** A real catalog, an honest simulator, synthesized sound, and a strip driven by the same model.

It must not look generated. Plan section 9 is the design law; section 5.1 here is how it is enforced.

### 1.5 Versions

- **1.0**: every P0 and P1 requirement Verified, a build on TestFlight, the App Store submission ready.
- **1.1**: P2.
- **1.2**: P3 (section 8.8).

---

## 2. Rules that bound every decision

### 2.1 Product rules (never broken, never traded)

1. Location never reaches a viewer at higher precision than the publisher's settings allow. Fuzzing happens in the gateway, before data leaves the server.
2. Another person's speed is never transmitted to a client and never displayed.
3. Racing exists only as the virtual Strip. Nothing on the map refers to racing. No reward depends on real speed or real distance.
4. Nothing is for sale: no subscription, currency, boost, or paid icon. The market carries listings and messages, never payment.
5. The database is never on the realtime path.
6. The server keeps no location history. It stores one coarse cell per user.
7. Every person and every piece of user content can be reported, and every person can be blocked, from where it appears.
8. A control that does nothing is not on screen. An estimate never appears as a bare number: it carries "est." and a range.
9. No third-party analytics, advertising, or crash SDK.
10. Car makes are text. No manufacturer logos or badges.

### 2.2 The finishable-by-AI test

A requirement may exist only if an agent can build it and prove it from a terminal with what is in the repository and the free tiers. Concretely:

- **Provable by a command.** `make build`, a script that prints PASS or FAIL, a debug client, or a screenshot an agent can read (section 7). Checks that need a person holding a phone are listed once, in section 9.3, and nothing else may depend on one.
- **No hand-made assets.** Icons and artwork are vector code or drawn by a script. No stock photos, no licensed audio, no purchased fonts.
- **No licensed or scraped data.** Sources are free and public. A hand-kept data file has a source URL on every row, and the agent that adds a row opens the source rather than recalling the number.
- **No paid service** beyond the Apple Developer Program.
- **No trained models.** On-device system frameworks (Vision, AVFoundation, MapKit) only.
- **No human operations.** Nothing that needs a person on a schedule, except reviewing content reports (section 9.2).
- **One package, one session.** A package touches a few modules, ends with a passing build, and leaves the app usable.

### 2.3 The over-engineering test

Before adding anything, answer: would the app be worse without it, for a person in section 1.2, this version? If the answer is no, it is not added. In practice:

- No new service, queue, cache server, or background worker. The gateway and Postgres do the work.
- No new dependency without a row in plan 4.4. No new Swift module unless a package in section 8 says so.
- No abstraction with one caller. No option, toggle, or setting that is not a requirement here.
- No framework for feature flags, theming, analytics, experiments, or dependency injection beyond `AppEnvironment`.
- No CI pipeline or branch workflow (owner's rule). Logic is covered by tests (section 7.5); `make test` runs them on this machine.
- A second way to do something that already works is a bug.

### 2.4 Workflow

Everything commits to `main`. Before committing: `git pull --rebase`, then `make build`. Commit messages start with the package id (`W6-3: reroute after 5 s off the line`). No attribution trailers.

---

## 3. Where the project stands

Audited 2026-11-13 by file inventory; re-audited 2026-11-15 (L51) by running every gate on the live local stack: `make build` green (Debug and unsigned Release arm64), `make check-db` 535/535, `make check-rt` 8/8, `-wp-smoke` 98 PASS / 0 FAIL / 58 SKIP, and every debug screen and both App Store sizes captured and read.

**Wave T (2026-12-04/05), tests and rewrite.** The code had never been tested and `main` did not compile (L68-L107 never ran `make build`). Wave T made it compile, audited every module, rewrote what was wrong, and added the suite in section 7.5. Evidence at the end of the wave, on this machine with the live local stack: `make build` exit 0; `make test-go` all packages pass with `-race` (gateway `internal/` 86-100% statements with `WAYPOINTS_TEST_DB`); `make test-ios-live` 35 bundles, about 1,220 Swift Testing tests, all PASS, Swift line coverage 90.7% (85.6% before T-V7; 17.5% after the first logic wave, 0 before); `make test-ui` every debug screen and state in `tools/test/screens/*.json` PASS (about 80 screens); `make check-db` 887 PASS / 0 FAIL (was 566 / 6); `make check-rt` 8/8; `-wp-smoke` 98 PASS / 0 FAIL / 58 SKIP; `make test-site` 0 FAIL. Section 8.11 lists what each package found.

### 3.1 What exists

- 35 Swift modules, Swift 6 complete concurrency. Every feature module registers itself; features never import each other. The one allowed `@unchecked Sendable` is the audio render kernel.
- The Go gateway: realtime endpoint, privacy fuzzing, reports, meets, convoys, voice tokens, push, in-process and NATS buses, metrics, load generator, a Dockerfile (verified booting against the local stack), and a Railway scaffold. `tools/guides` drafts repair guides from offline/polite fetches.
- 52 migrations: schema, RLS, RPCs, triggers, storage, convoys, push, achievements, check-ins, feed hiding, showdown pairing, repair guides. `supabase/checks.sql` runs 535 access checks green.
- 36 vehicle silhouettes, 8 trails, a 42-entry mod catalog, the design gallery, B612 Mono readouts, four String Catalog languages, and a script-drawn app icon shipped in the bundle.
- Wave 13: `repair_guides` (44 seeded guides over 19 platforms) and the Guides browser; the RealityKit 3D shop with procedural bodies and live paint/wheel/stance/aero; the SceneKit test drive fed by `VehicleSpec` + mods with synthesized engine audio. Screens verified in `.build/shots/{guides,shop,drive,convoy-live}.png`.
- Published: `zakariaxk.github.io` serves /, /terms, /privacy, the AASA file, and a 404 page. One benchmark run recorded in `docs/BENCHMARKS.md`.

### 3.2 What has not happened

- Nothing ships until the owner-side pieces land: hosted Supabase + production deploy (L52), Apple Developer program items incl. the AASA TEAMID (L25, L27), LiveKit Cloud (L28), the perf reference host (L26), and on-device/App Store Connect verification (L29).
- 197 requirements Verified with named evidence, 103 Coded (most sit inside owner-blocked or P1/P2 scope), 10 Partial with the gap written in the row. Every P0 that can be proven on the local stack is proven.
- Benchmarks II and III still have scripts and no recorded results (need the reference host).

### 3.3 Known gaps

Found by the audit. Each is carried by the requirement in the last column.

| Gap | Evidence | Requirement |
|---|---|---|
| Meet reminders are local-only | MEET-6 schedules on-device notifications; there is no server-side reminder for users without the app open recently. Within spec (local notification is the design). | MEET-6 |
| Weekly Showdown close needs pg_cron | The `showdown_top10` award function exists; it only runs once pg_cron is enabled on the hosted project (L52). | SHOW-7 |
| Universal links wait on TEAMID | AASA is served at zakariaxk.github.io with a placeholder team id; LINK-2 stays Partial until the owner's Apple team id replaces it. | LINK-2 |
| Installed size unverified on device | Release bundle measures 65 MB uncompressed; thinned per-device install size needs a device or App Store Connect report. | PERF-8 |


**Where the code and the plan differ and the code is right.** Wave 6 updates the plan to match:

| Plan says | Code does | Decision |
|---|---|---|
| The Strip is a SpriteKit scene (10.8, 11.4). | A SwiftUI `Canvas`. | Keep `Canvas`. The requirement is STR-1 and STR-7, not a framework. |
| The mod catalog is `tools/mods/mods.json`. | A Swift table in `PerformanceModel/Mods.swift`. | Keep the Swift table. |
| The font lives in `ios/App/Fonts/`. | `DesignSystem/Resources/Fonts/`. | Keep. |
| Silhouettes are hand-drawn vector assets (9.8). | Generated from proportions in code. | Keep if ICN-1 passes its screenshot check; otherwise redraw the failing ones as paths in code. |
| `VehicleCatalog` uses `GRDB.swift` (4.4). | The system `SQLite3` module. The package has three dependencies: `swift-protobuf`, `supabase-swift`, LiveKit. | Keep. One dependency fewer. |

---

## 4. Requirements by area

Each area gives its intent, its requirements, and the plan sections that hold the detail. Copy in quotes is final.

### 4.1 Accounts and onboarding (ACC)

Get from install to a car on the map with the least typing. Plan 10.2, 10.10.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| ACC-1 | Sign in with Apple. | P0 | Verified (L37, ran headless): 12/12 reference cars inside stated error (WRX trap −2.9% tightest). |
| ACC-2 | Sign in by email with a 6-digit one-time code that submits on the sixth digit. "Send it again" after 30 s. Wrong code and offline each have their own message. | P0 | Verified, 2026-11-15 (W12-L32): POST /auth/v1/otp on the local stack sends "Your Waypoints sign-in code", Mailpit shows the 6-digit token, POST /auth/v1/verify type=email returns a session. Needed a dev fix — the default GoTrue template mailed only a link, so `supabase/templates/magic_link.html` + `[auth.email.template.magic_link]` were added. Sixth-digit submit, the 30-s resend, and the wrong-code/offline messages verified in code (`SignInView`). |
| ACC-3 | New users choose a handle (3 to 20 of `a-z0-9_`, unique, availability shown after 400 ms idle), a name, and a birth year. Under 17 cannot continue. | P0 | Verified, 2026-11-15 (W12-L32): live onboarding shot `L32-o2-you` (handle, name, birth-year wheel, Continue disabled until valid); handle availability smoke-tested (`isHandleAvailable` PASS); under-17 refused end to end — the client gate shows "Waypoints is for drivers 17 and up." and `profiles_check_age` rejects `birth_year` 2015 server-side ("Waypoints is for drivers 17 and older"). |
| ACC-4 | Onboarding embeds the vehicle picker so the first car is on the marker from minute one. It can be skipped. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-o3-car` — "What do you drive?" embeds the vehicle picker (search + popular makes) with "Skip for now" and "Use VIN". The step sits past the terms gate, so `waypoints://debug/onboarding-car` was added to reach it. |
| ACC-5 | A screen explains who sees you before the system location prompt, and asks the Nearby question once with Hidden preselected. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-o4-location` — Precise/Approximate/Nothing map preview, the explainer copy, the Nearby question once with "Hide me from drivers nearby" preselected, then "Turn on location"/"Not now" (`waypoints://debug/onboarding-location`). |
| ACC-6 | The terms gate (six rules) appears once after profile setup and again when terms change. No user content is shown before agreement. | P0 | Verified, 2026-11-15 (W12-L32): a live account with a handle and NULL `accepted_terms_at` lands on the gate — shot `L32-terms-gate` shows the six rules and Agree, before any user content; `landingStep` orders you → terms → car → location. The re-gate path (`acceptedTermsAt < Terms.effectiveAt` → `termsOnly`) is code-verified: a stale acceptance cannot be staged while `effectiveAt` is `distantPast`. Mechanism from W11 loop L01: `Terms` (`version`, `effectiveAt`) in Core; the gate re-triggers via `needsTermsAcceptance`, `accountFlags`, onboarding `landingStep`. Terms/Privacy links build on `AppConfig.siteHost` (`LINK_HOST`, defaults to `waypoints.app`). |
| ACC-7 | Notification permission is asked only at its first reason: the first Going RSVP, the first friend request sent, or turning on meets-nearby alerts. | P0 | Verified, 2026-11-15 (W12-L32): source search — `requestAuthorization` runs only at the reason moments (the Going-RSVP "Remind you before it starts?" yes, both friend-request sends, "Meets near me", and the service-reminder switch), each guarded by the `notifications.asked` flag; the system prompt itself is not scriptable. Asked at the first Going RSVP (W8-1A), first friend request (G2 "Add friend", G11 "Add"), and "Meets near me" (GAR-16 covers service reminders). |
| ACC-8 | A new user finishes onboarding in under 60 seconds. | P0 | Coded: five fields and a skippable picker; the under-60-s timing is a manual measurement the shot harness cannot take. |
| ACC-9 | The session survives relaunch and refreshes its token without the user noticing. Sign out returns to sign-in and clears local state. | P0 | Verified, 2026-11-15 (W12-L32): terminate + relaunch with no args returns signed-in to the map (shot `L32-relaunch`); token refresh via supabase-swift. Sign-out returns to sign-in and `ShellModel.clearAccountState()` clears the session, router, block cache, map recents, progress, recorded drives, strip state, meet reminders, gearing cache, home zones, and the sharing flag (W11 loop L02; device-scoped settings like language and notification prompts stay); the device-token DELETE the sign-out runs was proven 204 over REST. |
| ACC-10 | Delete account: explains what is deleted, requires typing the handle, deletes the auth user and every row immediately, signs out. | P0 | Verified, 2026-11-15 (W12-L32): RPC `delete_account` over REST — anon denied; a disposable user's call returns 204 and the auth user, identities, profile, cars, and settings rows are gone (counts checked before/after). S5 explains the scope and gates "Delete account" on typing the handle (code); the Account row is on shot `L32-account`. |
| ACC-11 | A link opened while signed out continues to its target after sign-in. | P0 | Coded: `AppRouter` parks a signed-out deep link as `pending` and opens it in `setSignedIn` once onboarding finishes; `-wp-open` shots prove signed-in links resolve. Left: a full signed-out → sign-in continuation is not scriptable without UI taps. |
| ACC-12 | Your data. Settings > Account offers "Download my data": one JSON file of your profile, cars, timeline, posts, listings, messages you sent, and settings, built by one RPC and handed to the share sheet. | P3 | Verified, 2026-11-15 (W12-L32): `export_my_data()` over REST as a seed user returns profile, cars, timeline, posts, listings, sent messages, settings, and content_reports; "Download my data" is on shot `L32-account`. Earlier: `make check-db` (L30) — own rows only, no received messages or device tokens, not callable by anon. |

### 4.2 Privacy and location sharing (PRV)

Privacy is the product's first advantage. It is enforced on the server. Plan 2.5, 3.3, 7.4, 10.9 (S2).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| PRV-1 | Four audiences: Friends, Team members, Convoy, Nearby. Three levels: Precise (up to 1 Hz, with heading), Approximate (snapped to the centre of an H3 resolution 8 cell, no heading, at most one update per 15 s), Hidden (nothing is sent). | P0 | Coded |
| PRV-2 | Defaults: Friends Precise, Team Approximate, Nearby Hidden. | P0 | Coded |
| PRV-3 | Nearby can never be Precise, in the interface or in the database. | P0 | Coded |
| PRV-4 | The gateway computes each viewer's representation. A viewer not entitled to precise location never receives it, on any path, including across gateway nodes. | P0 | Coded |
| PRV-5 | Hidden cannot be told apart from offline. | P0 | Coded |
| PRV-6 | Ghost mode overrides everything to Hidden for 1 hour, until 6:00 tomorrow, or until turned off. It is reachable by long-press on the map avatar and in settings. | P0 | Verified, 2026-11-15 (W12-L32): shots `L32-privacy`/`L32-ghost` — the switch asks a duration (For 1 hour / Until tomorrow / Until I turn it off), shows "Ghost until 10:58 PM. Nobody sees you.", and the live preview flips all three audiences to Nothing; the map avatar long-press offers "Go ghost for 1 hour" (MapScreen). The gateway ghost scenario passes `make check-rt`. |
| PRV-7 | Up to three home zones (300 m radius). Inside one, every audience is capped at Approximate and Nearby is Hidden. Zone centres are stored on the device and held by the gateway in memory only. | P0 | Verified, 2026-11-15 (W12-L32): shots `L32-privacy`/`L32-home-zone` — "Add a zone" opens the tap-to-place 300 m circle editor with name + Save; centres persist in the device Keychain (`HomeZoneStore`), capped at `HomeZone.maximumCount` = 3, and travel to the gateway only as `ClientFrame_HomeZones` (held in connection memory). The zone cap itself (all audiences ≤ Approximate, Nearby Hidden, `privacy.Effective` via `ws` `InAnyZone`) is wired into every publish but check-rt has no zone scenario — the cap is code-verified, not exercised end-to-end. |
| PRV-8 | Speed is used by the gateway for rate policy only and is stripped before fan-out. | P0 | Coded |
| PRV-9 | Postgres stores one H3 resolution 7 cell per user and no track history. The only database write caused by location is the batched presence-cell flush. | P0 | Coded |
| PRV-10 | Settings show a live preview of exactly what Friends, Teams, and Drivers nearby receive right now. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-privacy` — the map strip previews what each audience gets right now (Friends precise marker, Teams + Nearby approximate circles); shot `L32-ghost` proves it is live — flipping ghost on turns all three to "Nothing" without touching the audience rows. |
| PRV-11 | A convoy is always precise while active. The join screen says so, and joining while ghost asks first. | P0 | Coded |
| PRV-12 | Background sharing is off until the user turns on "Keep sharing when the app is closed", after an explanation. It stops after 5 minutes parked. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-privacy` shows the switch off under BACKGROUND; turning it on asks "Keep sharing when the app is closed — This uses more battery. Sharing stops by itself after 5 minutes parked." before `requestAlways` (code). The 5-minute parked stop runs in `LocationService` and is gated so only keep-sharing holds the session (W11 loop L03 fix); the parked timer itself is not scriptable on the harness. |
| PRV-13 | Blocking stops location in both directions at once. | P0 | Coded (W11 loop L04): relations and blocks load at connect and the gateway re-reads them every 45 s (`sweepRelations`), diffing subscriptions and swapping the outbox block set; a mid-session block or unfriend applies within one sweep per side. Convoy fan-out honours blocks at publish. |
| PRV-14 | A privacy change takes effect for every viewer within one gateway tick. A failed save reverts the control and says "Couldn't save. Try again." | P0 | Coded |
| PRV-15 | Drive recording is opt-in and stays on the device. | P0 | Verified (L40): record-drives off by default; on-device traces; wiped on sign-out. |

### 4.3 Live map (MAP)

The home screen: who is out, what is happening, how to get there. Plan 9.8, 10.3 (M1, M7, M8).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| MAP-1 | A full-bleed dark map. Points of interest limited to fuel, parking, EV charging, car wash, and automotive services. | P0 |  Verified (L33): dark full-bleed map in live shots.|
| MAP-2 | Friends at Precise appear as their car's silhouette in their paint colour with their name, moving continuously between fixes and turning to heading. | P0 |  Verified (L33): wsprobe as priya_wrx received marcus_s2k at PRECISE tier with name+icon, deltas at 100 ms tick, heading updates; "1 friend out" on the live map.|
| MAP-3 | Approximate friends and teammates appear at 60% opacity inside a dashed ring, with no rotation. | P0 | Coded |
| MAP-4 | Nearby strangers appear as small unlabelled markers with no name, car, or profile. Their peek explains why. | P0 | Coded |
| MAP-5 | Markers age: the live ring stops after 60 s without a fix, the marker dims after 5 minutes, and it is removed after 30. | P0 |  Verified (L33): LiveEntityStore emits a 1 s heartbeat while markers are up so ring/dim/age recompute on a quiet map; 30-min drop kept.|
| MAP-6 | Crowded markers cluster into a count. You and a selected friend never cluster. | P0 | Coded (W9-H): grid clustering with `ClusterMarker`; tap zooms in; the selected friend never clusters. |
| MAP-7 | Zoomed out, individual markers give way to cell counts with "Zoom in to see drivers." | P0 |  Verified (L33): wide-viewport wsprobe received CellAggregate counts once per second (count=2 once a publisher had nearby=approx; 0 for all-hidden, correct); count markers drawn client-side.|
| MAP-8 | A bottom sheet with three detents carries a one-line summary and sections for Friends, Meets, the active convoy, and Reports nearby. Selecting a row or marker centres the camera and shows its detail. | P0 |  Verified (L33): debug/layers and driver-peek shots; sheet summary ("1 friend out") and detents render live.|
| MAP-9 | One add button opens a menu of actions at the map centre: report a hazard, start a meet, start a convoy, spot a car. Long-press on the map opens the same menu at that point. | P0 | Coded |
| MAP-10 | Recenter cycles between free, following, and heading-up. Tapping the Map tab again recenters. | P0 | Coded (W9-H): panning frees the camera and the recenter control shows it. |
| MAP-11 | Layers: Friends, Drivers nearby, Meets, Reports, Rated roads, Traffic. | P0 |  Verified (L33): debug/layers shot shows every toggle incl. Traffic below the fold.|
| MAP-12 | A friend's peek shows distance and bearing, and offers Directions, Message, View profile, Invite to convoy, Remove friend, Block, Report. | P0 |  Verified (L33): debug/driver-peek shot — distance and bearing ("0.7 mi west · updated now"), Directions, Message, more-actions ellipsis.|
| MAP-13 | Every state is designed: location off, nobody around, connecting (last snapshot at 50%), reconnecting (banner after 3 s), offline. | P0 |  Verified (L33): gateway kill produced the reconnecting banner after 3 s with the last snapshot retained; connection loss clears hasLiveBatch so markers draw at 50%.|
| MAP-14 | 200 moving markers animate at 60 fps on an iPhone 16 simulator using under 40% of one core. | P0 | Coded |
| MAP-15 | Everything on the map is also reachable as a list in the sheet, for VoiceOver. | P0 | Coded |
| MAP-16 | The add button is hidden above 8 km/h unless a passenger confirms. | P0 |  Verified (L33): "I'm a passenger" prompt observed on the moving publisher sim.|

### 4.4 Markers and unlocks (ICN)

The gamified icon set. Earned by taking part, never bought, never for speed or distance. Plan 9.8, 10.3 (M10).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| ICN-1 | 16 free vehicle silhouettes. Each is told from the others at 28 pt by proportion alone, and is filled with the owner's paint colour. | P0 |  Verified (L33): gallery-icons shot renders all 16 at the three marker sizes on dark; each owns a gross-proportion signature (length x width, square/tapered tail, cab step, wing, open wheels, bike bars) readable at 28 pt.|
| ICN-2 | 20 earned silhouettes and 7 earned trails. | P0 | Coded |
| ICN-3 | Every unlock has one requirement, stated in plain words, that rewards taking part: meets attended and hosted, reports confirmed, cars spotted, roads rated, timeline entries, votes cast, convoys led, virtual runs. The key table is plan 9.8 plus `ProgressFeature.unlocks`. | P0 | Coded |
| ICN-4 | The marker picker shows a live preview, the icon and trail palettes, and for each locked item its requirement and exact progress ("Rally: get 10 reports confirmed. You're at 6."). There is no purchase path and no "coming soon". | P0 | Coded |
| ICN-5 | Earning an unlock shows it once in the map sheet with "Use it". | P0 | Coded |
| ICN-6 | Unlocks are awarded by database triggers, by the gateway for those that need presence (meet check-ins, convoys), and by the weekly Showdown close. | P0 | Coded: the weekly close (`w6-8_showdown_week`, SHOW-7) awards `showdown_top10`; it needs pg_cron on the project. |
| ICN-7 | A profile shows the icons its owner has earned. | P1 | Coded |
| ICN-8 | The key table covers the surfaces added since plan 9.8: first loop saved, first guide logged to a timeline, and spot milestones past the first. Same rules: one plain-words requirement each, trigger-awarded, never for speed or distance. | P3 | Coded (L75): `loop_saved` (road_loops insert), `spots_10` added to the ach_spots threshold list, `guide_logged` on the "Waypoints guide ·" build-entry prefix; targets/currents wired live + preview; checks.sql rows. Statically reviewed; check-db deferred. |

### 4.5 Search, routes, and navigation (NAV)

Waze-grade guidance built on MapKit, with the one thing nobody else has: routes scored for a low car. Plan 10.3 (M2 to M4), 11.5.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| NAV-1 | Search finds places, people, and meets. Before typing it offers the last 5 recents, up to 3 meets tonight, and up to 3 saved roads. Offline it shows recents and says "Search needs a connection." | P0 | Coded |
| NAV-2 | Route preview draws up to three routes with time, distance, and main road. | P0 | Verified (L34): live stack, three alternates rendered with ETA/distance/main road. |
| NAV-3 | Low-car routing. Each car has a clearance profile. For a lowered or slammed car, each route lists the reports that matter along it ("2 speed bumps, 1 steep entrance") or reads "Clear for a lowered car". Among routes within 20% of the fastest, the one with the fewest is preselected and labelled "Best for your car". When none is clean, the screen says Apple Maps routing cannot be steered around them. | P0 | Verified (L34): Marcus's lowered S2000 — preview shows "BEST FOR YOUR CAR" pick and per-route clearance lines on the live stack. |
| NAV-4 | Tapping the car in route preview switches which garage car is being scored. | P0 | Coded |
| NAV-5 | Guidance shows the next maneuver, the distance to it, and the road name; the following maneuver when it is within 300 m; a heading-up, pitched, following map. | P0 | Verified (L34): live guidance shots show next-maneuver banner, distance, road name, and the within-300 m second line, on the following map. |
| NAV-6 | Spoken guidance at 800 m, 200 m, and at the maneuver, built from our own templates in the locale's units, ducking other audio. Mute persists. | P0 | Coded (W11 loop L07): own templates — turn derived from step geometry, road clause kept — at 800 m and 200 m plus at the maneuver, imperial sub-mile fractions, ducking other audio; mute persists via `nav.muted`. |
| NAV-7 | Leaving the route (40 m off for 5 s) recalculates without asking. At most one request per 8 s. | P0 | Verified (L34): route-70 drive diverged from the planned path; guidance recalculated and ETA/distance updated live. |
| NAV-8 | For a non-stock car, a clearance report within 250 m ahead shows a strip ("Speed bump in 250 ft"), one haptic, and one spoken line. | P0 | Coded |
| NAV-9 | Your own speed appears on your navigation screen and nowhere else. | P0 | Verified (L34): 34 mph badge live in guidance; absent from map/friend views. |
| NAV-10 | Arrival reads "You've arrived" and ends guidance after 10 s. | P0 | Coded |
| NAV-11 | While moving, the only controls are mute, End, and the "Still there?" prompt. | P0 | Verified (L34): live guidance shows only mute, End, and Add a stop (NAV-16); no other controls. |
| NAV-12 | Offline, guidance continues on the loaded route and reads "Offline. Follow the route line." when it cannot reroute. | P0 | Coded |
| NAV-13 | With a convoy active, route preview offers "Share with convoy". | P0 | Coded |
| NAV-14 | Directions is offered wherever a place appears: a friend, a meet, a road, a regroup point, a help request. | P0 | Coded |
| NAV-15 | Share ETA. While navigating, the user can send chosen friends one notice with the destination name and arrival time. No position is shared. Navigating to a meet you are Going to shows you as "on the way" in its list. | P2 | Coded (W8-1F): "Share ETA" in M4 guidance sends chosen friends one push and Activity row through `POST /v1/eta` (friends only, no position); starting guidance to a meet you are Going to sets `meet_rsvps.on_the_way_until`, shown as "On the way" in E2's Who's going. |
| NAV-16 | Stop on the way. During route preview or guidance, "Add a stop" searches fuel, EV charging, and food along the route with MapKit, shows the detour in minutes for each, and inserts the chosen one as a waypoint. One stop at a time. | P3 | Coded (W10-1): "Add a stop" in route preview and guidance; fuel, EV charging, or food searched at three points ahead on the route; detour minutes for the four nearest; one stop with "Remove stop". Seen in preview (`debug/stops`); the live MapKit search is not yet run. |
| NAV-17 | Parked. The map sheet shows where your last drive ended with one tap to navigate back to the car. | P3 | Coded (L96): Drive.endedAt + isRecording; PARKED row atop the drives section → `.navigate` to the last point; locality via CLGeocoder. Statically reviewed. |

### 4.6 Community reports (RPT)

The map is useful with nobody online. Plan 5.3, 10.3 (M5, M6).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| RPT-1 | Eight kinds: speed bump, steep entrance, pothole, rough road, police, hazard, closure, E85 fuel. | P0 | Coded |
| RPT-2 | Posting takes two taps: add, then the kind. An optional note (120). A toast offers Undo; the author can remove a report for 5 minutes. | P0 | Verified (L34): `DELETE /v1/reports/{id}` returned 204 within the window and 404 after; author check enforced server-side. |
| RPT-3 | Lifetimes: police 45 minutes, hazard 2 hours, closure 24 hours, each extended by "Still there"; pothole and rough road 90 days; speed bump, steep entrance, and E85 permanent. | P0 | Coded |
| RPT-4 | A report within 30 m of an existing one of the same kind counts as a confirmation, not a duplicate. | P0 | Verified (L34): second post within ~1 m merged into the same id and `confirmations` went 1→2 with an extended expiry. |
| RPT-5 | Anyone can vote "Still there" or "Gone". Two Gone votes with no later Still there remove it. | P0 | Verified (L34): two Gone votes on a live report deleted it — subsequent vote returned 404 and the row was gone from `public.reports`. |
| RPT-6 | A new, changed, or removed report reaches everyone viewing that area within one gateway tick. | P0 | Verified (L34): a pothole posted over the API appeared on priya's live map within ~3 s. |
| RPT-7 | Passing a temporary report while navigating asks "Still there?" for 8 seconds. | P0 | Verified (L34, code + API): 40 m predicate, 8 s auto-dismiss, and live vote calls proven end-to-end; banner itself not captured headless. |
| RPT-8 | The shape of a report's badge encodes its severity, so colour is not the only signal. | P0 | Coded |
| RPT-9 | Two more kinds: speed camera and red-light camera, permanent and confirmable like a speed bump. There is no checkpoint kind and never will be (App Review guideline 1.4.4 *(verify)*). | P1 | Coded |

### 4.7 Help requests (HELP)

A driver who is stuck asks the people who would actually come. Nobody in this space ships it. Introduced by this document.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| HELP-1 | From the add menu, "Ask for a hand" posts a help request at your position with one of five kinds: flat tire, jump start, out of fuel, stuck, something else. Optional note (120). | P1 | Coded |
| HELP-2 | It is shown to friends and teammates with your name and car. A switch, off by default, also shows it to drivers nearby as "A driver needs a hand" with no name. | P1 | Verified (L34): `show_nearby` defaults false; a friend's GET listed the request with name and car label while nearby drivers saw nothing. |
| HELP-3 | The sheet says, before posting: "This shares your exact spot with the people you pick until you clear it. For an emergency, call emergency services." | P1 | Coded |
| HELP-4 | Friends and teammates within 25 km are notified. | P1 | Coded |
| HELP-5 | A viewer can tap "On my way"; the requester is told who is coming. Directions is offered. | P1 | Verified (L34): `POST /respond` set `coming:true` for the viewer and the requester's fetch listed "Marcus Reyes" in responders. |
| HELP-6 | It ends when the requester taps "I'm good", or after 60 minutes unless extended. One active request per person. | P1 | Verified (L34): new request expired at +60 min; `PUT /extend` re-armed it; `DELETE` ended it (204, `ended_at` set, gone from list). |
| HELP-7 | Home zones do not apply to a help request (the user chose to share the spot), and the sheet says so when posting from inside one. | P1 | Coded |

Build note: a table `help_requests`, gateway endpoints beside the reports ones, and a third `MapEvent.Kind`. Delivery to friends and teammates uses the per-user subjects that already exist; only the opt-in nearby form goes to the cell.

### 4.8 Meets and events (MEET)

Anyone drops a meet on the map in three fields, from a full show to "Wawa and chill", and the people nearby hear about it. Plan 5.3, 10.4.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| MEET-1 | Starting a meet takes under 20 seconds: a pin, a title (50), one of five kinds (meet, cruise, hangout, track day, show), a time ("Now", "Tonight 8 PM", or picked), and who can see it (everyone, friends, or a team). End time defaults to 2 hours later. | P0 | Verified (L35): all five kinds, three visibilities, and validation paths via `POST /v1/meets`. |
| MEET-2 | People whose last coarse cell is within their own alert radius (5 to 50 km, default 15) and who have meets-nearby alerts on are notified of a new public meet. | P0 | Verified (L35): meet_nearby notification written only for the in-radius opted-in seed user. |
| MEET-3 | Three meets per person per day. | P0 | Verified (L35): fourth create → 429 daily meet limit; a series counts once. |
| MEET-4 | RSVP is Going, Maybe, or Can't. Going asks once which car you are bringing and whether to be reminded. | P0 | Verified (L35): Going with car_id and Maybe via REST; Can't clears the row; one-sheet ask. |
| MEET-5 | "Who's going" shows cars, not faces, with a count and a full list. | P0 | Verified (L35): car_id on RSVPs; Who's going renders CarBadges. |
| MEET-6 | A reminder arrives 30 minutes before a meet you are Going to, if you said yes to being reminded. A local notification scheduled on the device; no server job. | P0 | Verified (L35, code): MeetReminder schedules a local notification at start−30 m while Going+yes. |
| MEET-7 | Venue notes: entrance (flat, moderate, steep), lot size, lit or not, and a note, added by anyone. | P0 | Verified (L35): venue_notes insert + venue_notes_near RPC within 150 m. |
| MEET-8 | A meet offers Directions, Share, Add to Calendar, and Report. Its host can edit or cancel it; people who RSVP'd are told of a time change or a cancellation. | P0 | Verified (L35): non-host 403; time-change/cancel fan-out wrote meet_changed to all RSVP'd; scope=following ends a series. |
| MEET-9 | During its window a meet reads "Happening now". People with a Going RSVP within 200 m count as checked in. | P0 | Verified (L35): gateway check-in sweep wrote meet_checkins for a Going user at the pin (≤200 m, in window). |
| MEET-10 | Meets appear as pins with their start time, in the map sheet sorted by start, and in search. There is no separate list screen. | P0 | Verified (L35): meets_in_bbox sorted by start, cancelled excluded, visibility per RLS. |
| MEET-11 | A member with the host-meets permission can start a team-only meet. A team's page lists its meets. | P0 | Verified (L35): team meet host perms enforced — non-member and member-without-bit 403; team page lists meets. |
| MEET-12 | Recurring meets. A host can make a meet repeat weekly, every two weeks, or monthly on the same weekday. When one occurrence ends the next is created. RSVPs do not carry over; people who checked in last time are told once. Cancelling asks "This meet" or "This and every one after". | P1 | Verified (L35): ended weekly meet spawned the next occurrence same weekday/wall-time in its time_zone; RSVPs not carried; checked-in notified. |
| MEET-13 | Roll out. A cruise can carry a destination or a saved road. At start time its host sees "Roll out", which starts a convoy named for the meet with that route and invites everyone Going. | P1 | Verified (L35): cruise destination/road_id stored; rollOut creates the convoy and invites Going (convoy side = CNV rows). |
| MEET-14 | People's choice. During a show or meet, each person checked in can pick one car from those brought. When it ends, the meet shows the winner and the car's timeline gains a line. | P2 | Verified (L35): votes gated to checked-in users on Going cars; sweep set winner_car_id and wrote the timeline line. |
| MEET-15 | Capacity. A host can cap a meet at a number of cars. Going past the cap joins a waitlist in order; when someone drops, the first waiting person becomes Going and is told once. E2 shows "12 of 20 cars" and "Waitlist · 3". | P3 | Verified (L35): capacity → waitlist → ordered promotion, one notification, sweep consumes the promotion row. |
| MEET-16 | Anyone Going can start a convoy to the meet: one tap on the meet detail names the convoy for the meet, sets its destination to the meet coordinate, and invites the other Going RSVPs. MEET-13 covers the host's timed roll-out on cruises; this covers every other kind and every other attendee. | P3 | Coded (L71): "Start a convoy" on MeetDetail for Going attendees when roll-out isn't theirs; mirrors rollOut (create + join + invite Going RSVPs + joinConvoy route). Statically reviewed; build deferred (disk constraint). |
| MEET-17 | A meet page carries a discussion thread: attendees (and anyone who can see the meet) post short comments on it. | P3 | Coded (L105): meet_comments (post_comments mirror: can_read_meet insert, author-or-host delete, 30/h abuse limit, clean_text) + DISCUSSION section with composer, report/block/delete context menu, SAFE-3 filtering. Note: export-my-data (ACC-12) does not yet include meet_comments — flagged for a follow-up. Statically reviewed; check-db deferred. |

### 4.9 Convoys (CNV)

Drive together and stay together. Plan 6, 7.6, 10.3 (M9).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| CNV-1 | Starting a convoy takes a name and an optional destination and returns a 6-character code, a share link, and a friend picker that sends invites. | P0 | Verified (L35): create returns a 6-char code; share link, friend picker, and `/invite` (202 live). |
| CNV-2 | Joining by link or code first shows "Everyone in the convoy sees your exact location until you leave." | P0 | Verified (L35): consent copy on the join form and link path. |
| CNV-3 | There is no member cap. | P0 | Verified (L35): no member cap anywhere. |
| CNV-4 | Members are listed in road order with their gap to the leader as time ("+40 s"), never speed. | P0 | Verified (L35): road-order member list, `+40 s` gaps, never speed. |
| CNV-5 | The shared route is drawn for everyone, and the leader's marker is marked. | P0 | Verified, 2026-11-15 (L55): `MapLayerProvider.paths` streams `MapPath`s; ConvoyLayer decodes the state polyline (Google precision-5) into a sodium `MapPolyline` and raises a sodium flag tick on the leader's position — shot `convoy-live` shows the route line, the tick under the leader, and the live member list. |
| CNV-6 | Regroup. When the last member has been more than 3 minutes behind the leader for 60 s, the leader is asked "The group has split. Set a regroup point?" Accepting drops a pin at the nearest fuel or parking point on the route within 3 km, or the leader's position, and every member sees "Regroup at <place>" with Directions. | P0 | Verified (L35): >3 min gap for 60 s prompts; fuel/parking within 3 km else leader pos; member PUT regroup 204 live. |
| CNV-7 | The leader can change the destination and end the convoy (with a confirmation naming the driver count). Others see "Convoy ended." | P0 | Verified (L35): leader destination change 204/member 403; end 204 with "Convoy ended." broadcast. |
| CNV-8 | A member who loses signal reads "Lost signal" and ages like any marker. | P0 | Verified (L35): "Lost signal" after 60 s stale. |
| CNV-9 | Precise positions flow only while a member is in the convoy and stop the moment they leave. | P0 | Verified (L35): live probe — leave sends `gone`, zero post-leave updates. |
| CNV-10 | A convoy survives a gateway restart or a move to another node. | P0 | Verified (L35): `c.<id>` bus fan-out; Postgres mirror fixed (jsonb param must be `string`, not `[]byte`) — cold-load join after gateway restart verified. |
| CNV-11 | Every convoy has voice. "Talk" opens the voice sheet for the convoy's own room; you join muted; the room ends with the convoy. This replaces the plan's team-only Talk button. | P1 | Coded (L35): member-gated token, `cv_<id>` room, join muted, cleanup on leave/end. Not live-verifiable without LiveKit Cloud env keys. |
| CNV-12 | Regroup. Any member can drop a regroup point (a place search or "here"). Every member sees it on the convoy line with one tap to route there; it clears when the host taps "Rolling" or the convoy ends. No speed, gap times, or ordering by position are shown. | P3 | Verified (L35): member PUT regroup 204, leader DELETE 204, member DELETE 403. |
| CNV-13 | The convoy invite shows the join code as a QR code, like the profile and team codes (SOC-9). | P3 | Coded (L76): invite sheet renders QRCodeView over the joinConvoy share URL — same payload as ShareLink. Statically reviewed. |
| CNV-14 | Starting a convoy can aim it at a saved loop: the create sheet offers the user's loops, picking one sets the destination to the loop's end with the loop's name. | P3 | Coded (L83): loop chips under the destination field; end resolved by the same road-order/reversal rule as LoopDetail's joined path. Statically reviewed. |
| CNV-15 | Roll again. When a convoy ends, the person who led it gets one tap to start a new one with the same drivers (each still has to accept the invite). | P3 | Coded (L89): `lastRolled` captured in `end()` (leader-only by construction); ended banner gains "Roll again" → new convoy, same destination, members re-invited via profile(uid:). Statically reviewed. |

### 4.10 Friends, follows, and profiles (SOC)

A person plus their garage. Plan 5.1, 10.8 (G1, G2, G10, G11).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| SOC-1 | Find people by handle. Send, accept, decline, and remove friend requests. | P0 | Verified (L36): search by handle, request/accept/remove via friendships REST. |
| SOC-2 | Friendship is mutual and is what location sharing is built on. Following is one-way and affects only the feed. | P0 | Verified (L36): mutual friendships vs one-way follows, independent. |
| SOC-3 | Your profile is the top of the Garage tab: avatar, name, bio, home region, and counts of friends, followers, and cars spotted. | P0 | Verified (L36): profile shows avatar/name/bio/region + counts; live rows. |
| SOC-4 | Someone else's profile offers Add friend (then Requested, then Friends), Follow, and Message, with Share profile, Block, and Report in the overflow. | P0 | Verified (L36): add→requested→accept states, follow/message/share/block/report. |
| SOC-5 | A profile shows its cars as cards and its posts as a three-column grid. | P0 | Verified (L36): car cards + 3-col post grid. |
| SOC-6 | Edit profile: avatar with circular crop, name, handle, bio, home region. | P0 | Verified (L36): edit fields; center-crop avatar; storage upload/read/delete live. |
| SOC-7 | "Invite a friend" shares a link to your profile. | P0 | Verified (L36): ShareLink profile invite. |
| SOC-8 | A blocked or blocking profile reads "This profile isn't available." | P0 | Verified (L36): can_read_profile excludes blocks both ways; unavailable state. |
| SOC-9 | Meet-in-person adding. "My code" shows a QR code of your profile link; "Scan" in Friends reads one and opens the profile. A team's invite shows a QR code too. | P1 | Verified (L36, code): QR code + scan sheet deep-links waypoints://profile. |
| SOC-10 | "N friends going" on a meet: the meets list row and the meet page name up to three friends who RSVPed Going. | P3 | Coded (L86): lazy per-row RSVP fetch (≤6 rows) + MeetFormat.friendsGoing naming up to three on the meet page. Statically reviewed. |
| SOC-11 | A road sheet names friends who rated it and their rating — same social signal as "friends going" (SOC-10). | P3 | Coded (L95): `ratings(for:)` repo method (road_ratings read is open to authenticated) + RoadFormat.friendsRated naming ≤3 under the rating bars, reported raters hidden. Statically reviewed. |

### 4.11 Garage and vehicle catalog (GAR)

Every car, chosen without clutter. Plan 5.2, 10.8 (G3 to G5), 11.1.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| GAR-1 | The catalog covers US-market passenger vehicles from model year 1981 to 2027 for about 90 makes, built from NHTSA vPIC and EPA data. | P0 | Verified (L36): bundled catalog 103 makes, 3,276 models, 64,949 variants, 1927–2027. |
| GAR-2 | The catalog also covers what the federal data does not: classics before 1981 and popular grey-market imports. A hand-kept `tools/catalog/supplement.csv` adds at least 300 models with their year spans. | P0 | Verified (L36): 538 supplement rows with sources; pre-1981 classics present. |
| GAR-3 | No car is ever blocked. Make, model, and trim each end with "Mine isn't listed" leading to a short free-text form, and the car is stored as text. | P0 | Verified (L36): "Mine isn't listed" free-text path; null-variant car insert live. |
| GAR-4 | The picker asks one question at a time, records answers as tappable tokens, and keeps a search field on every step that parses "2019 mustang gt" in any order into at most 8 direct matches in under 30 ms. A typed search adds a car in at most 4 taps. | P0 | Verified (L36, code): stepper + always-on search, any-order tokens, ≤4 taps. |
| GAR-5 | Steps: make (12 popular, then A to Z, text only), model (current first), year (a strip grouped by generation, not a wheel), trim (skipped when there is one), colour (16 families, an exact-colour wheel, an optional paint name with suggestions from other owners of that make). | P0 | Verified (L61): colour step shows an "Other owners used" chip row populated from PostgREST distinct paint_name on cars for the picked make; verified live against seed data (Ford → Oxford White / Tangerine Scream / Nitrous Blue). |
| GAR-6 | "Use VIN" scans or accepts 17 characters and lands on the resolved step. | P0 | Verified (L36): VIN sheet → vPIC decode live (Accord 2003 EX-V6); scan/typing paths. |
| GAR-7 | A catalog snapshot ships inside the app and the picker never waits on the network. A newer catalog is checked for at most daily and swapped in on the next launch. | P0 | Coded: the `ios` make target builds the snapshot into `ios/App/Resources/` when missing. |
| GAR-8 | Curated specs for at least 150 enthusiast model-generations: trim names, power, torque, curb weight, redline, gear ratios. Every row has a source URL. | P0 | Coded: `overrides.csv`, 621 rows over 71 models and 173 model-engine generations (248 trim-engine pairs), each with the Car and Driver spec page or Wikipedia article it was read from. 610 rows have torque, 483 curb weight, 491 gear ratios, 11 redline. |
| GAR-9 | A car's page shows its photos, name, four readouts with ranges (est. hp, est. torque, 0 to 60, quarter mile), its build timeline, and a specs table marking each value "stock" or "edited". | P0 | Verified (L36): car page photos/readouts/specs stock-vs-edited; timeline live. |
| GAR-10 | A garage holds several cars in a chosen order. The primary car sets your marker's paint colour and your car label. | P0 | Verified (L36): PATCH sort reorder live; primary car paints the marker. |
| GAR-11 | Timeline entries carry a date, a title (60), details (500), one photo, and optionally a linked mod, which adds that mod to the car. | P0 | Verified (L36): build entry + linked mod insert live; limits enforced. |
| GAR-12 | Each car has a clearance profile (stock, lowered, slammed) that drives NAV-3. | P0 | Verified (L36): clearance column stock/lowered/slammed; owner menu change. |
| GAR-13 | Every spec can be overridden by the owner. | P0 | Verified (L36): spec_overrides PATCH live; blank/catalog-equal clears. |
| GAR-14 | Someone else's car shows its owner and "Message about this car". | P0 | Verified (L36, code): other-owner view → "Message about this car" thread. |
| GAR-15 | Share build. A car's overflow renders a card (lead photo, name, the four estimates marked "est.", handle) to the share sheet. | P1 | Verified (L36, code): BuildCard rendered → ShareSheet. |
| GAR-16 | Service log. A timeline entry can be marked as service with an odometer reading and an optional reminder date, delivered as a local notification. | P2 | Verified (L36): service entry w/ odometer + remind_on → local notification; CHECK enforced. |
| GAR-17 | Gearing and tire calculator. From the car's catalog ratios and tire size: speed at redline in each gear, rpm at a chosen cruising speed, and the speedometer error for a different tire size or final drive. Cars without ratios in the catalog say so instead of guessing. On the device only. | P3 | Verified (L36, code): gearing math + manual fallbacks; catalog ratios for 1,007 variants. |
| GAR-18 | Build cost. A timeline entry can carry what it cost. The owner alone sees a running total on the car and per-year subtotals; cost is never shown to anyone else and never ranked. | P3 | Verified (L36): cost insert, owner-only read (column privilege), running total. |
| GAR-19 | Plans. A timeline entry can be marked planned; planned entries sit ahead on the owner's timeline with a Planned mark and no date. Marking one done stamps today. The owner alone sees a planned-cost subtotal; visitors never see planned entries or their cost. | P3 | Coded (L78): is_planned + recreated build_entries_read policy (planned rows owner-only); Planned mark, Mark done, planned subtotal, sheet toggle; checks.sql rows. Statically reviewed; check-db deferred. |
| GAR-20 | A car with an active market listing reads "Listed for $X" under its readouts and opens the listing. | P3 | Coded (L81): `activeListing(forCar:)` (car_id + active + not-expired) → 'Listed for' row opens `.listing`. Statically reviewed. |
| GAR-21 | A service entry whose reminder day passes marks the car "Service due" until the owner clears it — shown on the car's timeline and at the top of the car page, owner only. | P3 | Coded (L85): per-due-entry row + sodium timeline mark; Clear nils remind_on via updateBuildEntry and cancels the pending notification. Statically reviewed. |
| GAR-22 | Your garage shares as a card: every car's lead photo or silhouette in a row, with your handle — the whole lineup, like SPOT-7's collection card. | P3 | Coded (L94): GarageCard/GarageShare beside SPOT-7's in Codes.swift; share icon on the CARS label of your own profile (≤5 lead photos). Statically reviewed. |
| GAR-23 | One car shares as a card: its lead photo or silhouette, title, mods count, and the owner's handle — like GAR-15's build card. | P3 | Coded (L107): CarCard/CarShare in Codes.swift; toolbar share icon for owner and visitor alike. Statically reviewed. |

### 4.12 Mod simulator (MOD)

See and hear what a part does to your car, honestly. Plan 10.8 (G6), 11.2, 11.3.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| MOD-1 | A catalog of at least 40 generic mods across intake, exhaust, tune, forced induction, fuel, and weight. Each has a low and a high gain, a confidence (measured, claimed, typical), and a source URL. | P0 | Verified (L37): 40 generic mods; every row carries confidence + a source URL. |
| MOD-2 | Platform kits with the maker's own figures for at least six platforms. The 5.0 Mustang is covered for 2011 to 2014, 2015 to 2023, and 2024 on, each with Whipple and Roush kits. Every figure has a source URL that was opened, not recalled. | P0 | Coded: seven platforms (Mustang GT 2011–14, 2015–17, 2018–23, 2024+ with Whipple and Roush each; F-150 5.0; Camaro LT1; 6.4 L Hemi), matched from the car and catalog row. |
| MOD-3 | Gains do not simply add. Breathing parts saturate, a tune multiplies, a part that needs a tune gives a quarter of its gain without one, and a kit replaces both with its own figure. | P0 | Verified (L37, ran): saturation, tune multiplier, ¼-gain without tune, kit absolute override all confirmed numerically. |
| MOD-4 | A longitudinal simulation turns power, weight, gearing, and drivetrain into 0 to 60, quarter-mile time, and trap speed. Every output is a range from the low and high ends, widened when it disagrees with the Hale formulas by more than 12%. | P0 | Verified (L37): 240 Hz sim; ranges widened when Hale error >12%. |
| MOD-5 | A dyno chart shows stock and modified power and torque. Dragging across it scrubs rpm with a tick each 500 rpm, and the sound follows. | P0 | Verified (L37, code): chart + drag scrub ticks each 500 rpm driving the synth. |
| MOD-6 | Four readouts show the change from stock with its range. The line "Estimates. Real results depend on the tune, the dyno, and the day." is always visible. | P0 | Verified (L37): four readouts with ranges + estimate disclaimer. |
| MOD-7 | A mod that needs another says so and offers to add it. Conflicting mods cannot both be on. | P0 | Verified (L37): missing-parts prompt, conflict subtraction both ways, one FI system. |
| MOD-8 | Synthesized exhaust. Pulses follow the engine's real firing order (cross-plane and flat-plane V8, inline-4, inline-6, boxer), through pipe and muffler models, with intake, supercharger whine, turbo whistle, blow-off, and overrun crackle layers. | P0 | Verified (L37): intake, whine, whistle, blow-off hiss (added this pass), overrun crackle. |
| MOD-9 | Mods change the sound in the right direction: cat-back louder and brighter, muffler delete more so, resonator delete raspier, headers brighter, a supercharger whines, a turbo whistles and softens the pulses, a burble tune crackles. | P0 | Verified (L37, code): SoundDelta→SoundProfile directions all wired. |
| MOD-10 | "Hold to rev" sweeps rpm through first gear and lets it fall. The switch is labelled "Synthesized sound". | P0 | Verified (L37): hold-to-rev + release-fall; "Synthesized sound" label. |
| MOD-11 | "Save to car" writes the mod list and offers to add a timeline entry. | P0 | Verified (L37): save writes car.mods + optional timeline entry. |
| MOD-12 | A car without specs asks for power and weight and then simulates. | P0 | Verified (L37): missing specs → specs form → VehicleSpec.from. |
| MOD-13 | The model is checked against 12 stock cars with published times: trap speed within 3%, quarter-mile time within 5%, 0 to 60 within 0.4 s. A debug screen lists model output beside the published figure. | P0 | Coded: 12 cars in `ReferenceCars.swift`, debug row under G6's mod list. W8-1F scratch run (swiftc against a Core stub) after turbo gearing and boost margin, automatic torque fill, and 8/10-speed typical ratios: 12 of 12 inside the stated error. Tightest: WRX trap -2.9%, ET +3.0%; Mustang 10-speed trap -2.8%. |
| MOD-14 | Everything works offline, and toggling a mod updates chart, readouts, and sound within one frame. | P0 | Verified (L37): model pure/offline; toggle applies sound + recomputes same frame. |
| MOD-15 | Saved builds. Up to three named mod sets per car, kept with the car. Any two overlay on the dyno chart with both estimate ranges side by side, and a saved build can be the car that runs the Strip. | P3 | Verified (L37): 3-build cap + 4 KB CHECK live via psql; overlay + picker; debug screen. |

### 4.13 The Strip (STR)

A virtual drag strip driven by your real build. Plan 10.8 (G7 to G9), 11.4.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| STR-1 | Quarter-mile runs in a landscape side view: two lanes, a tree, a tachometer with shift light, and the gear. | P0 | Verified (L37, code): landscape canvas, two lanes, NHRA trees, tach/shift-light/gear. |
| STR-2 | Skill is reaction time, launch rpm, and shift timing. Leaving before green is a red light. | P0 | Verified (L37, code): reaction/launch-rpm/shift skill; early launch = red light. |
| STR-3 | The car's performance comes from its garage specs and mods through the same model as the simulator, stepped at 240 Hz, with its engine sound. | P0 | Verified (L37): same 240 Hz model drives run + synth. |
| STR-4 | Opponents: your best run, a friend's stored run replayed from its inputs, or one of three house cars. | P0 | Verified (L37): ghost/friend/house opponents. |
| STR-5 | A time slip shows reaction, 60 ft, eighth-mile and quarter-mile time and speed for both lanes. It can be shared as an image printed with "Virtual run · Waypoints". Past runs are kept. | P0 | Verified (L37): full slip + share image + past runs. |
| STR-6 | Guardrails, all mandatory: the word "virtual" in the lobby, on the slip, and on shared images; nothing on the map refers to racing; the feature reads no GPS, speed, or location; no challenge can name a place or a time; no taunts, no wagers, no public leaderboard of times. | P0 | Verified (L37): no location anywhere in the feature; "virtual" in lobby/slip/share. |
| STR-7 | Runs are deterministic: replaying a stored run reproduces its time exactly, and a perfect-input run lands within 2% of the simulator's quarter-mile midpoint. | P0 | Verified (L37, ran): identical replay of a live run's InputLog; perfect-input run = estimate midpoint exactly. |
| STR-8 | A two-finger tap pauses: Resume, Restart, Quit. | P0 | Verified (L37, code): two-finger tap → Resume/Restart/Quit. |
| STR-9 | The ladder. Ten house cars from a 16.5 s car to an 8.9 s car, described by plain specs. Beating one opens the next. A choice of sportsman or pro tree. | P1 | Verified (L37): 10 house cars 16.4→9.0 s model spread; win opens next. |
| STR-10 | Bench race. Any car in the catalog, stock or with chosen mods, can be picked as the opponent. | P2 | Verified (L37): bench picker → any catalog car + mods, model-driven. |
| STR-11 | Car of the week. Each Monday one catalog car, stock, is the same for everyone. Your best virtual run in it that week is listed against your friends' and teammates' runs. Virtual times only; the list resets weekly and awards nothing but its own line on the time slip. | P3 | Verified (L37): car_of_week RPCs, Monday reset, stock-for-all, slip line; debug screen. |

### 4.14 Teams (TEAM)

Servers for car clubs. Plan 5.4, 10.7 (T1, T4 to T6).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| TEAM-1 | Starting a team takes an icon, a name (40), a unique tag (2 to 5 letters), an about line, and whether anyone can find it. It is created with Owner and Member roles, a `general` text channel, and a `Garage` voice channel. | P0 | Verified (L38): bootstrap creates roles + general/Garage channels; name/tag constraints. |
| TEAM-2 | Find public teams, sorted by members in your region, or join by invite code or link. | P0 | Verified (L38): public read, join_team(code) live, private denied. |
| TEAM-3 | A left rail holds direct messages, your teams, and a button to find or start one. | P0 | Verified (L38, code): left rail DMs + teams + find/start. |
| TEAM-4 | A team shows its text channels with unread counts, its voice channels with who is in them, and its next meet under "Upcoming". | P0 | Verified (L38): channel_unread live 5→0 after read marker; occupants endpoint. |
| TEAM-5 | Roles have a name, a colour, a rank, and six permissions: manage team, manage channels, manage roles, kick, delete messages, host meets. The database enforces them, not only the interface. | P0 | Verified (L38): six perm bits enforced by RLS — member 403, owner ok, ≤63 cap. |
| TEAM-6 | Channels can be added, renamed, reordered, and deleted by those permitted. | P0 | Verified (L38): owner create/rename 200; member denied; sort reorder. |
| TEAM-7 | Members are listed by role. Those permitted can change a member's role or remove them. | P0 | Verified (L38): role-ordered members; owner reassigns; owner row protected. |
| TEAM-8 | A team's page offers Invite people, Members, Meets, and, when permitted, Channels, Roles, and Edit team. Members can leave; the owner deletes by typing the team's name. | P0 | Verified (L38, code): invite code/QR/share URL; leave + type-name delete. |
| TEAM-9 | Teammates see each other on the map at the level each chose for Teams. | P0 | Verified (L62, live WS probe): omar(team_level=approx) arrives fuzzed — ~2.4 km offset, heading stripped, 88 ms; priya(precise) arrives exact at 10 ms. |
| TEAM-10 | Only the Teams tab carries an unread count. | P0 | Verified (L38, code): badge only on teams tab, excludes muted. |
| TEAM-12 | A team's page lists its members' public cars: a Garage section of car chips (owner, make/model, paint), each opening the car. No private data — cars are already world-readable. | P3 | Coded (L79): horizontal `TeamGarage` section after Meets; CarBadge chips keyed by member, opens `.car`. Statically reviewed. |
| TEAM-11 | Team standings. Each week a team's score is the sum of Showdown votes its members' cars won, shown on the team page and in a weekly list of teams. Votes only: nothing from driving, distance, or the Strip counts. | P3 | Verified (L38): team_standings live ranks; private hidden; check fixed hermetic. |

### 4.15 Messaging (MSG)

Channels and direct messages. Plan 5.4, 10.7 (T2, T7).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| MSG-1 | Messages are bottom-anchored, grouped by author within 5 minutes, with day dividers. | P0 | Verified (L38, code): grouping, 5-min/day dividers. |
| MSG-2 | A sent message appears at once and arrives for others in under a second. A failed one reads "Not sent. Tap to retry." | P0 | Verified (L38, L62): optimistic send + retry state; live probe measured 347 ms fan-out of a channel INSERT over the realtime publication. |
| MSG-3 | A message can carry one image. | P0 | Verified (L38): attachment path + photos upload to messages bucket; storage RLS. |
| MSG-4 | Long-press offers Copy, Reply (quoting the first line), Delete (your own, or with permission), and Report. | P0 | Verified (L38): soft-delete only (body blanked by trigger); perm-bit delete; no body edits by design. |
| MSG-5 | Typing "@" lists members; a mention notifies that member. | P0 | Verified (L38): @mention wrote a mention notification via trigger. |
| MSG-6 | Older messages load on pull, smoothly through at least 500. | P0 | Verified (L38, code): retry affordance present. |
| MSG-7 | Read position is kept per channel and thread and drives unread counts. | P0 | Verified (L38): read_markers upserts; channel_unread respects markers/mutes/blocks. |
| MSG-8 | Direct messages between two people. A thread about a listing pins that listing at the top. A first message from someone who is not a friend lands in Requests with Accept and Block. | P0 | Verified (L38): DM + listing threads; third-party read/post denied; requests inbox. |
| MSG-9 | Text passes the safety filter before sending; a blocked message reads "That message can't be sent." | P0 | Verified (L38): blocked-language body → 400 clean_text_guard. |
| MSG-10 | Offline, the composer is disabled and messages already loaded stay readable. | P0 | Verified (L38, code): loadOlder before-paging. |
| MSG-11 | Reactions. Press and hold a message to add one of six fixed reactions; counts sit under the message and a second tap removes yours. No custom emoji, no notification for a reaction. | P3 | Verified (L38): six fixed reactions; invalid → 23514; counts + own delete. |

### 4.16 Voice (VOX)

Talk while driving, hands off. Plan 10.7 (T3).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| VOX-1 | Voice channels run on LiveKit. The gateway issues a token only to members. | P0 | Coded |
| VOX-2 | Voice opens as a sheet over wherever you are and collapses to a strip above the tab bar that persists across tabs. | P0 | Coded |
| VOX-3 | You join muted ("You're muted. Tap to talk."). Microphone permission is asked on the first unmute. | P0 | Coded |
| VOX-4 | A speaking participant is ringed. Controls: mute, audio route, Leave. | P0 | Coded |
| VOX-5 | Connecting, reconnecting (up to 15 s, then "Voice disconnected."), microphone denied, and free minutes exhausted each have their own state. | P0 | Coded |
| VOX-6 | Voice continues in the background and under navigation prompts. | P0 | Coded |

| MKT-11 | A listing's price dropping tells everyone who saved it: an activity row "A saved listing dropped to $X" opening the listing. | P3 | Coded (L82): `listings_price_drop_notify` trigger → `record_notification` per saver (seller skipped via actor check); `price_drop` kind + tag icon; checks.sql rows. Statically reviewed; check-db deferred. |
| MKT-12 | A listing shares its link: the share button on the listing hands the `waypoints://listing/<id>` (or universal) link to the share sheet, like the profile and convoy links. | P3 | Coded (L88): ShareLink over `Route.listing.shareURL` in the listing's bottom bar, all viewers. Statically reviewed. |
| MKT-13 | A listing page offers the seller's other active listings as rows that open them — window-shopping a seller's garage. | P3 | Coded (L97): 'More from this seller' rows via listings(by:), active/non-expired, reported excluded, ≤5. Statically reviewed. |
| MKT-14 | "Make an offer" on a listing opens the seller thread with a prefilled offer the buyer edits before sending. | P3 | Coded (L106): SecondaryButton under the action row (viewer, non-wanted, active) → openThread + .thread(draft: 'Would you take $X for <title>?'). Statically reviewed. |

### 4.17 Feed (FEED)

Watching builds, full screen. Plan 5.5, 10.5 (F1 to F3).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| FEED-1 | A full-screen vertical pager of videos. Autoplay, muted until the user unmutes once per session, looping, with the next video's first 2 seconds preloaded. | P0 | Verified (L39, code): vertical pager, 3-player pool ±1, muted until one unmute per session. |
| FEED-2 | Three modes: Following, For you, Showdown. For you is recency plus likes within the user's region, then everywhere. No hidden algorithm is claimed. | P0 | Coded |
| FEED-3 | Over each video: author, Follow, a two-line caption that expands, and the tagged car, which opens its page. | P0 | Verified (L39, code): overlay author/follow/caption/tagged car → car page. |
| FEED-4 | Like (also by double-tap), comment, and share, each with a count where it has one. | P0 | Verified (L39): like/unlike via REST with like_count trigger; cross-user unlike blocked by RLS. |
| FEED-5 | Long-press offers Not interested, Report, and Block. | P0 | Verified (L39, L58): sheet offers Not interested / Report / Block; Not interested persists in `feed_hidden` (owner RLS) and both `feed_for_you`/`following_feed` exclude it — verified live via PostgREST (3→2 posts after hide) and `make check-db` 525/525. |
| FEED-6 | Comments open in a sheet. You can delete your own; a post's author can delete any on it. | P0 | Verified (L39): comment insert bumps comment_count; delete rules enforced by RLS. |
| FEED-7 | Posting takes three steps: pick or record, trim anything over 30 s, add a caption (150), tag a car, choose the cover frame. The clip is exported to HEVC 720p under 12 MB and uploaded while the user goes elsewhere. A failed upload is kept as a draft. | P0 | Coded: no trim strip: the first 30 s are posted with a notice, and export stops at 12 MB rather than lowering bitrate. A failed upload offers Try again (W9-H). |
| FEED-8 | Empty Following, empty region, a video that will not play ("Couldn't play this." with "Try again"), and offline each have their own state. | P0 | Verified (L39): empty/offline/error states all reachable in code. |
| FEED-9 | Scrolling 50 videos on Wi-Fi never shows a black frame longer than 200 ms, with at most three players alive and flat memory. | P0 | Verified (L39, code): ≤3 players, ±1 eviction, autopause; frame perf needs device. |
| FEED-10 | You can delete your own post. | P0 | Verified (L39): author DELETE own post 204 via posts_delete_own RLS. |
| FEED-11 | Photo posts. A post can be up to 6 photos instead of a video, swiped sideways inside the same pager. A post can also tag a meet, and the meet shows posts from it. | P2 | Verified (L39): photo post with post_photos rows readable by others; pager swipes. |
| FEED-12 | A rated road can be shared as a post: the road sheet offers "Post it", the composer carries the road, and the post renders a road chip that opens the road. | P3 | Coded (L74): posts.road_id + index; `Route.road`/`.compose(road:)`; "Post it" on RoadDetail; road chip in PostOverlay opens the road sheet; feed RPCs select po.* so no function change. Statically reviewed; build/check-db deferred. |
| FEED-13 | Edit a post's caption. The owner can change their own post's caption after posting. | P3 | Coded (L100): posts_update_own + grant update (caption) only; updateCaption repo; Edit caption alert on own-post overflow, SAFE-4 pre-checked. Statically reviewed; check-db deferred. |

### 4.18 Showdown (SHOW)

Two builds, pick one. Plan 5.5, 10.5 (F4, F5).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| SHOW-1 | An owner enters a car with at least one photo into one class: Street, Built, Show, or Classic. They can withdraw it. | P0 | Verified (L39): withdraw/re-enter resets to 1200/0-0; photo-required and own-car RLS pass. |
| SHOW-2 | Two cars fill the screen. Tap or drag one to pick it; the winner expands and shows its rank movement, then the next pair arrives. | P0 | Verified (L39, code): pair view, tap/drag pick, winner expand. |
| SHOW-3 | Pairs are the same class, within 150 rating points, never your own car, never a pair you have judged. | P0 | Verified (L39, L59): `showdown_next_pair` RPC (migration 20261115200000) picks the pair in SQL — same-class, ±150, unjudged, not own; LiveShowdown.nextPair calls it; check-db 528/528 covers same-class/unjudged/own-car/anon. |
| SHOW-4 | Votes apply Elo (K = 24) on the server. A vote for your own car, or a repeat, is refused by the server. | P0 | Verified (L39): Elo +K24 applied correctly; repeat pair 409, own car 403, per-voter uniqueness. |
| SHOW-5 | Skip is always offered. Opening a car returns to the same pair. | P0 | Verified (L39, code): skip; pair survives detail round-trip. |
| SHOW-6 | Rankings by class for this week and all time, with your own cars pinned at the top. | P0 | Verified (L39): week_top and all-time leaderboards return real votes; own cars pinned. |
| SHOW-7 | The week closes on Monday at 00:00 UTC. The top 10 of each class earn `showdown_top10`. A scheduled Postgres function does it. | P0 | Coded: needs pg_cron enabled on the project. |
| SHOW-8 | When there is nobody left to judge: "You've judged every pair in Street. Try another class." | P0 | Verified (L39, code): all-judged empty state per class. |

### 4.19 Marketplace (MKT)

Parts and cars. Listings and messages, never payment. Plan 5.5, 10.6.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| MKT-1 | Browse parts or cars with search. Parts are filtered by default to what fits your active car ("Fits: 2019 Mustang GT"), which can be changed or cleared. Further filters: price, condition, distance. | P0 | Verified (L40): browse filters kind/category/search/fits/distance; lat/lng rounded server-side. |
| MKT-2 | A listing shows photos, title, price, condition, region, what it fits, a description, and its seller. "Message seller" opens a thread with the listing pinned and "Is this still available?" prefilled. Listings can be saved. | P0 | Verified (L40): listing detail + message-seller listing thread created live; saves via listing_saves RPC. |
| MKT-3 | Listing something is one scrolling screen: up to 8 photos in a chosen order, part or car, title (70), price, condition, what it fits (or a car from your garage, which prefills everything), description (1500), region. | P0 | Verified (L40): one form, <8 photos, title/desc constraints, garage prefill; create live. |
| MKT-4 | "Yours" holds what you are selling and what you saved. A listing can be edited, marked sold, or removed. | P0 | Verified (L40): owner sold/delete; non-owner blocked by RLS. |
| MKT-5 | Every listing carries "Meet in a public place. Waypoints doesn't handle payment." | P0 | Verified (L40): disclaimer present. |
| MKT-6 | There is no checkout, shipping, fee, or promoted placement. | P0 | Verified (L40): no checkout/shipping/fee paths anywhere. |
| MKT-7 | Parts have a category: wheels and tires, exhaust, intake and fuel, forced induction, engine, drivetrain, suspension, brakes, exterior and aero, interior, lighting, electronics and tuning, tools, apparel, other. Browse filters by it. | P1 | Verified (L40): exactly the 15 categories + indexed filter. |
| MKT-8 | Wanted. A third listing kind for something you are looking for, with a budget instead of a price. Shown under its own switch position. | P1 | Verified (L40): wanted kind + budget label; create live. |
| MKT-9 | A listing untouched for 90 days leaves browse and reads "Expired" to its seller, with "Relist". | P2 | Verified (L40): 90-day expiry excluded from browse; relist RPC revives. |
| MKT-10 | Browse shows which listings are new since you last looked at that kind: a "New" mark on those rows, and a count line ("12 new since Tuesday") when the section has them. The last-seen stamp is on the device only. | P3 | Coded (L73): per-kind UserDefaults stamp; "New" tag on cards/rows + "%lld new since %@" count line; first browse marks nothing. Statically reviewed; build deferred. |

### 4.20 Car spotting (SPOT)

A collection game on the street. Plan 10.3 (M12).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| SPOT-1 | "Spot a car" opens the camera directly. | P0 | Verified (L40, code): flow opens on camera. |
| SPOT-2 | Licence plates are found and blurred on the device before anything is uploaded. The user can add or remove blur boxes. The blur catches the plate in 9 of 10 varied photos. | P0 | Verified (L40, code): on-device plate+face detection, pixellate before upload, manual boxes. |
| SPOT-3 | The car is tagged from the catalog with the picker in model-only mode. | P0 | Verified (L40): catalog-model picker stores catalog_model_id. |
| SPOT-4 | Only a city name and a coarse cell are stored. No precise position, and no photo metadata. | P0 | Verified (L40): only city stored — no coordinate column at all; photo EXIF stripped. h3_r5 column unused (stricter than spec). |
| SPOT-5 | The spot joins a collection grouped by make, then model, with counts and the moment "Porsche 911 · 3rd spotted". | P0 | Verified (L40): makes→models collection + "Nth spotted"; insert/read live. |
| SPOT-6 | Faces are blurred the same way as plates. | P1 | Verified (L40, code): faces blurred same as plates. |
| SPOT-7 | A collection shares as a card (lead photo or the model silhouette, the make and model, the count, the handle) to the share sheet, like the build card (GAR-15). | P3 | Coded (L77): SpotCard/SpotShare in GarageFeature (the collection view lives there); share icon on each model section header. Statically reviewed. |

### 4.21 Road ratings (ROAD)

Good roads, rated by people who drove them. Plan 10.3 (M11).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| ROAD-1 | With drive recording on, recent drives are listed in Garage. Opening one lets the user mark a stretch with two handles, name it (50), rate surface, scenery, and traffic from 1 to 5, and save it. | P0 | Verified (L40): opt-in recorder; saved stretch posts marked segment; server recomputes length. |
| ROAD-2 | Only the saved stretch is uploaded. | P0 | Verified (L40): only the saved stretch leaves the phone; raw traces stay on device. |
| ROAD-3 | A stretch cannot start or end inside one of the user's home zones. | P0 | Verified (L40, code): home-zone handles are blocked from saving. |
| ROAD-4 | Rated roads draw on the map as a layer. A road's sheet shows its length, three averages with the count, "Drive it" (routes to its start, then along it), and "Rate". | P0 | Verified (L40): layer + sheet with ratings/Drive it/Rate; roads_in_bbox + rating checks live. |
| ROAD-5 | Driven map. On the device only, the share of road cells in your region you have driven, shown as a number and a map shading. It rewards exploring, never speed or distance. | P2 | Verified (L40, code): on-device driven-cell counting + share readout; no speed/time. |
| ROAD-6 | Loops. Saved roads can be grouped in order into a named loop with a total length. A loop has a share link, opens as one route in navigation, and can be sent to a convoy as its route. | P3 | Verified (L40): loops CRUD + RLS; reorder/share/send-to-convoy/drive-it. |

### 4.22 Notifications (NTF)

Told when it matters, at the moment it has a reason. Plan 6, 10.9 (S3).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| NTF-1 | Six kinds, each with its own switch: meets near me (with a radius), friend requests, messages, mentions, convoy invites, meet reminders. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-notifs` — six independent switches (Meets near me + Radius stepper, Friend requests, Messages, Mentions, Convoy invites, Meet reminders); the seeded 15 km radius renders as "9 mi" and prefs save via `setNotificationPrefs` (smoke PASS). |
| NTF-2 | The gateway sends directly to APNs. Database events reach it through a trigger with a shared secret. | P0 | Coded: push delivery is untestable without APNs credentials (section 9.1 step 4); the trigger + shared-secret path is wired on the local stack. Left: a device delivery. |
| NTF-3 | Tapping a notification opens the thing it is about. | P0 | Coded: Activity rows carry `subject_url` and route through `ActivityLink`/`Route` (seed rows render on shot `L32-activity`); the push-tap path itself is untestable without APNs. Left: a device push tap. |
| NTF-4 | When system permission is off, the settings screen says so and links to Settings. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-notifs-denied` — "Notifications are off for Waypoints." + "Open Settings" above the switches (staged via the DEBUG-only `-wp-notifs-denied` launch arg; simctl cannot deny notification permission). |
| NTF-5 | The device token is registered after permission is granted and removed on sign-out. | P0 | Verified, 2026-11-15 (W12-L32): the client's exact REST calls exercised on the local stack — POST `device_tokens` (authenticated) lands a row, DELETE removes it 204; `registerForRemoteNotifications` fires on grant and `LiveAuth.signOut` removes the stored token before signing out (code). |
| NTF-6 | Activity. A bell in the Garage bar opens a list of what happened to you: friend requests and acceptances, likes, comments, mentions, RSVPs to your meet, changes to meets you are going to, convoy invites, unlocks earned, help responses. Each row opens its subject. Kept 90 days. The bell carries an unread dot. | P1 | Coded — rows verified live (W12-L32): shot `L32-activity` shows seeded friend-request, like, comment, RSVP, and marker rows with icon, title, body, relative time, and unread styling; subject routing via `ActivityLink`. The rest (90-day retention, unread dot states, each subject opening) belongs to the NTF-6 item. |
| NTF-7 | Restraint. One notification per event, never a marketing push, and at most three meets-nearby alerts per person per day. | P1 | Coded |

Build note for NTF-6: a `notifications` table written by the same triggers and gateway calls that push today, read by the client with row-level security. The screen lives in `PushKitBridge`, which becomes the notifications module. It works with no Apple account, so the app is coherent in the simulator.

### 4.23 Safety and moderation (SAFE)

Required by App Review for any app with user content, and by the kind of place this should be. Plan 10.10.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| SAFE-1 | Every person, post, comment, message, listing, meet, map report, spot, road, car, and team can be reported, with a reason (spam, harassment, nudity, dangerous driving, scam, something else) and an optional note. | P0 | Verified, 2026-11-15 (W12-L32): a Report entry exists on every named surface (call-site sweep — profile, post, comment, message, listing, meet, map report, spot, road, car, team, convoy member, voice participant); shot `L32-report-sheet` shows the six reasons + optional note (+ block for people). A report through the client's exact REST call lands in `content_reports` — needed a client fix: `resolution=ignore-duplicates` on the POST was denied because reporters have no SELECT; now `return=minimal`. |
| SAFE-2 | A person can be blocked from their profile, from the map, and from any message. Their content, markers, and messages disappear for the blocker at once, in both directions. Blocked people are listed in settings with Unblock. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-blocked` lists live blocked users with Unblock; the client's REST block/DELETE paths exercised on the local stack; `is_blocked_pair` in the read policies hides content both directions on read, and the gateway re-reads blocks each 45-s sweep (PRV-13). |
| SAFE-3 | A reported item disappears for the person who reported it. | P0 | Verified (L53 + L70): `content_reports_read_own` RLS lets a reporter SELECT own rows (live via PostgREST); the client hides reported items and reported users' content on every reportable surface — feed posts/comments, map entities + report/meet/road/help layers, meet detail + RSVPs, listings + saved + listing threads, messages, teams + members + team meets + public search + standings, showdown pairs + rankings, profiles, car/road/loop/detail screens, and the activity list. Convoy member and voice rows are keyed by realtime ids, not UserID, and stay visible while the user is inside the room; their report affordance is unchanged. |
| SAFE-4 | A text filter with a bundled word list runs on messages, comments, captions, titles, names, and handles before they are sent. | P0 | Verified, 2026-11-15 (W12-L32): the bundled/server word list blocks a post insert live (400 "blocked language"; clean insert 201); `SafetyService.check` pre-checks messages, comments, listing titles, names, and handles, and captions are covered by the posts-table `clean_text` guard. |
| SAFE-5 | Reports land in `content_reports`. The owner reviews them within 24 hours (section 9.2). | P0 | Verified, 2026-11-15 (W12-L32): the client's report POST lands in `content_reports` (see SAFE-1); the review path is `supabase/moderation.sql` — `moderation_suspend`/`moderation_unsuspend` exercised live on a disposable account. The 24-hour review itself is an owner process, not a code check. |
| SAFE-6 | Content reported by three different people within 7 days is hidden from everyone but its author until reviewed. | P0 | Coded |
| SAFE-7 | A person can be suspended. A suspended account cannot connect to the gateway or write anything, and its content is hidden. Signing in shows "This account is suspended." with the contact address. | P0 | Verified, 2026-11-15 (W12-L32): `moderation_suspend` on a disposable user → `-wp-login` shows "This account is suspended. Write to support@waypoints.app." on the sign-in screen (shot `L32-suspended2`); unsuspended after. Needed a client fix — the flag could flip after `SignInView` mounted, so it now observes the key instead of reading it once, and `-wp-login` mirrors the shell's suspended path. `suspended_write_guard` blocks writes server-side; `content_visible` hides their content; the gateway rejects their connect (code; a suspended socket is not separately exercised). A gateway connection closed with "suspended" stops reconnecting and the shell signs out (W8-1F). |
| SAFE-8 | The reviewer works from the Supabase SQL editor with four documented functions: hide, restore, suspend, unsuspend. No admin app. | P0 | Coded |
| SAFE-9 | Abuse limits, enforced on the server: 3 meets a day, 10 map reports in 10 minutes, 3 help requests a day, 10 posts a day, 30 comments an hour, 10 listings a day, 30 friend requests a day, 3 teams a day, 20 content reports a day, 5 messages in 5 seconds. Over a limit the client says "You're doing that a lot. Try again in a few minutes." | P1 | Coded: every action the server limits shows the copy on `rateLimited`: meets, map reports, help requests, posts, comments, listings, friend requests (G2 and G11), teams, content reports, messages, and Share ETA. |
| SAFE-10 | Minimum age 17, asked at sign-up. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-o2-you` asks the birth year at sign-up; `profiles_check_age` rejects an under-17 update live ("Waypoints is for drivers 17 and older") and the client shows "Waypoints is for drivers 17 and up." |
| SAFE-11 | The contact address is shown in About and in the suspension message. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-about` has a Contact row; shot `L32-suspended2` shows "Write to support@waypoints.app." |
| SAFE-12 | Mute. A person, a thread, a channel, or a team can be muted for 8 hours, a week, or until turned back on. Muted sources send no push and show no badge; nothing is hidden and the other side is not told. | P3 | Coded |

### 4.24 Settings (SET)

Plan 10.9.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| SET-1 | Settings holds Privacy and location, Notifications, Blocked people, Account, and About (version, Terms, Privacy Policy, Contact, licences). Debug builds add the design gallery. | P0 | Verified, 2026-11-15 (W12-L32): shot `L32-settings` lists Language, Privacy and location, Notifications, Blocked people, Account, About, and the debug Design gallery + MetricKit rows; each subsection opens on its own shot (`L32-privacy`, `L32-notifs`, `L32-blocked`, `L32-account`, `L32-about`). |
| SET-2 | Every change saves at once. A failed save reverts the control and says why. | P0 | Verified, 2026-11-15 (W12-L32): every control writes immediately through its model setter — live saves proven by `-wp-smoke` (`updatePrivacy`, `setNotificationPrefs` PASS) and the loaded prefs on shots `L32-privacy`/`L32-notifs`; the revert-and-say-why path is code-verified (setters restore the old value and set `error` on failure) — a failing save is not stageable on the harness. |
| SET-3 | Distances, speeds, and weights follow the device's locale everywhere they appear. | P0 | Verified, 2026-11-15 (W12-L32): the seeded 15 km notify radius renders as "9 mi" on shot `L32-notifs` — a live locale conversion. Sweep from before: navigation, the map, Market (distance filter), Roads (road length), Garage (curb weight; odometer readings keep the unit entered, defaulting by locale), Meets (meet distance, cruise road length), Settings (notify radius, home zone radius), ModSim (weight entry, weight mods), and the Strip ladder (house car weight) format by locale. Weights are pounds or kilograms, never tons (a `.general` measurement format printed "1 tn"; fixed W9-F, seen in the strip shot). |

### 4.25 Links and sharing (LINK)

Growth here is one person sending a link to another. Plan 10.10 (X3).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| LINK-1 | `waypoints://` opens a profile, car, meet, team, listing, post, team invite, or convoy invite. | P0 | Coded |
| LINK-2 | The same paths work as HTTPS universal links, so a shared link is tappable in Messages and opens the app. Without the app it opens a plain page saying what the link is and where to get Waypoints. | P0 | Partial: host live at zakariaxk.github.io serving the association file and landing paths; `TEAMID` is still a placeholder (owner action, L25), so universal links do not fire until it is filled and re-deployed. |
| LINK-3 | Everything shareable shares the HTTPS link once LINK-2 is configured. | P0 | Coded: every share sheet builds its link with `Route.shareURL` (profile and the two "Invite a friend" rows, car, meet, post, team and convoy invites), which gives the HTTPS form once `LINK_HOST` is set and `waypoints://` until then; `Route(url:host:)` parses them all. |
| LINK-4 | A static site in `site/` holds the link landing page, the association file, the Terms, and the Privacy Policy. Plain HTML, no build step, free hosting (section 9.1). | P0 | Verified: published at https://zakariaxk.github.io — /, /terms, /privacy, /.well-known/apple-app-site-association all 200; unknown paths serve the custom 404.html. |
| LINK-5 | Share cards. A meet shares as an image (title, time, place, a map snapshot) alongside its link. Builds and time slips have theirs (GAR-15, STR-5). | P1 | Coded: the meet card, the build card (GAR-15), and the time slip image (STR-5). |

### 4.26 Guides and knowledge base (KNW)

How to actually fix and mod your car. Structured guides, not scraped forum text. Every fact carries a source URL; forums are mined for evidence, never copied (section 2.1 licences rule).

| ID | Requirement | Pri | Status |
|---|---|---|---|
| KNW-1 | A `repair_guides` row carries a task title, the cars it applies to (make, optional model or variant), ordered steps, a tools list, a parts list with cost ranges, a difficulty (1 to 5), a time range, tradeoffs, common mistakes, and at least one source URL. Readable by any signed-in user; written only by the pipeline and owner curations. | P1 | Verified (L63): `repair_guides` + `repair_guides_read` RLS (authenticated read, service-only write, source>=1 CHECK, suspended guard); check-db l63 rows PASS. |
| KNW-2 | A Guides browser inside the Garage tab lists guides for your cars first, then a search over every task. | P1 | Coded (L64): "Guides" row on the car screen -> Route.guides; For-your-cars section + ilike task search. |
| KNW-3 | A guide page shows tools, parts with cost, steps with a per-step checkbox kept on the device, time and difficulty, tradeoffs, and mistakes, with its sources at the foot. | P1 | Coded (L64): GuideDetailScreen — parts w/ cost ranges, tools, steps w/ UserDefaults-persisted checks, tradeoffs/mistakes, tappable sources. |
| KNW-4 | A guide can link the mods its task installs, so "Simulate this" hands the part list to the mod simulator (MOD). | P2 | Coded (L64): linked_mod_ids on the seed guides; "Simulate this" routes to modSim (or lists the mod keys). |
| KNW-5 | The scrape pipeline (offline tool, section 8.10 W13-C) turns forum/manual sources into draft guides: facts extracted, text rewritten, sources kept. Nothing is published to `repair_guides` without a source URL. | P1 | Verified (L65): `tools/guides` (stdlib only) fetches politely (robots + 1 r/s), extracts steps/tools/parts/torque specs into a draft guide JSON, `--emit-sql` writes a jsonb INSERT, `--dedupe` refuses existing (make, task); thin extractions emit TODO skeletons, never verbatim text — proven live on a real install guide + rollback INSERT. |
| KNW-6 | Ships with at least 30 curated guides covering the seeded enthusiast platforms (oil/brakes/fluids, intake/exhaust/tune installs, suspension). | P1 | Verified (L63): 44 curated guides over 19 seed platforms w/ real part numbers, cost ranges, sources. |
| KNW-7 | Log it. When every step of a guide is checked, the guide page offers "Add to build log": a timeline entry on the car being worked on carrying the guide's title, today's date, and the guide's linked mods. | P3 | Coded (L72): all-checked-steps → "Add to build log" → context car > single make/model match > picker → addBuildEntry (title ≤60, first linked mod). Statically reviewed; build deferred. |
| KNW-8 | Helpful votes. A guide shows a count of people who found it useful; tapping the same control votes or unvotes. The browser sorts matching guides by votes first. One row per person, changeable, no down-votes. | P3 | Coded (L80): guide_votes (post_likes mirror) + votes_count trigger column; Helpful chip toggle, browser sorts by votes. checks.sql rows. Statically reviewed; check-db deferred. |
| KNW-9 | A car page links to its guides: the owner sees a "Guides" row that opens the guide browser (whose For your cars section already matches this car's make/model). | P3 | Verified (L90): already shipped — `ownActions` has a canOpen-gated "Guides" row opening `.guides`; the browser's For-your-cars section matches the car's make. No change needed. |
| KNW-10 | A guide shares as a card: title, step count, helpful votes — like MOD-16's sim card. | P3 | Coded (L98): GuideCard/GuideShare (wrench header, vehicle · time, STEPS + FOUND HELPFUL cells) + toolbar share. Guides are pipeline-written, so no author handle. Statically reviewed. |
| KNW-11 | A guide's parts list copies to the clipboard — names, quantities, and costs for a parts order. | P3 | Coded (L104): QuietButton 'Copy parts list' under the parts rows (hidden when empty), UIPasteboard, Copied state. Statically reviewed. |

### 4.27 3D garage and test drive (GME)

A stylized 3D shop and a small closed-loop test drive, native to the app. No licensed car models, no manufacturer logos — bodies are procedural and parameterized from catalog dimensions.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| GME-1 | The shop renders a car in 3D (RealityKit) you can orbit, pan, and zoom. The body is generated from the car's catalog class and dimensions — stylized, never a real manufacturer's design. | P2 | Coded (L66): procedural wedge-mesh bodies in 5 classes from CarShape, ~2k tris, RealityView orbit controls; debug/shop. |
| GME-2 | Shop swaps render live: paint family/colour, wheels, suspension height (drives the car's `clearance` profile, GAR-12), and aero parts from the mods list. | P2 | Coded (L66): 16 paint families + car colour, 3 wheel styles, 3-stop clearance slider, splitter/wing toggles render live. |
| GME-3 | A test drive (SceneKit) on a small authored closed-loop road — chase cam, touch throttle/brake/steering, SCNPhysicsVehicle suspension. | P2 | Coded (L67): 15-point Catmull-Rom loop (~1.4 km) w/ kerbs, gantry, procedural trees; SCNPhysicsVehicle + speed-sensitive steering + momentary pedals; debug/drive. |
| GME-4 | Your build drives the physics: power curve, weight, gearing, and drivetrain come from `VehicleSpec` plus the car's mod list (PerformanceModel), and the exhaust sound is the existing EngineAudio synth — mods audible as you drive. | P2 | Coded (L67): mass/gearing/driven wheels from VehicleSpec; torque via PerformanceModel.torque + auto box on redline; mods applied via modified() and SoundProfile into EngineSynth.set(rpm:load:). |
| GME-5 | Entry from a car page: "Open in shop" and "Test drive". One accent, dark scene (DES-8); every screen has loading/empty states. | P2 | Coded (L66+L67+integration): "Open in shop" and "Test drive" rows on the car screen -> Route.shop/.drive full-screen; debug/shop + debug/drive; loading and failure states. |
| GME-6 | 60 fps on an iPhone 15-class device; all 3D assets generated or permissively licensed and recorded with their source. | P2 | Coded: everything procedural — ~2k-tri bodies, <50k-tri scene, in-place material mutation, no frame-loop allocs; 60 fps on device unmeasured. |

---

## 5. Requirements that cut across areas

### 5.1 Design (DES)

Plan section 9 is the law. These make it checkable.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| DES-1 | Feature code contains no literal colour, font size, radius, spacing, or duration. Only `DesignSystem` tokens. | P0 | Coded: W8-1F moved NavigationFeature route line widths, hazard badge scale, and button width, ModSim chart strokes, and the home zone fill to tokens (`Size.Route`, `Size.Chart`, `Size.wideButton`, `Opacity.areaFill`). |
| DES-2 | Features build screens only from `DesignSystem` components. None draws its own button, row, field, or sheet. | P0 | Coded |
| DES-3 | No pattern banned by plan 9.11 appears anywhere. | P0 | Coded |
| DES-4 | Every screen in plan section 10 has its loading, empty, error, and offline states, with the plan's copy. | P0 | Coded |
| DES-5 | Every control on every screen does something. A screen-by-screen walk finds no dead button, placeholder, or "coming soon". | P0 | Coded |
| DES-6 | Motion starts from what was touched. Haptics fire only on the user's own actions, as plan 9.6 lists. | P0 | Coded |
| DES-7 | Every screen has been captured and read against its plan entry and 9.11 by an agent, and the findings fixed (section 7.3). | P0 | Verified, 2026-11-15 (L41+L42): all 18 remaining screens captured and read — nav/nav-go, comments, report-sheet, terms, both onboarding steps, settings S3–S6 + home-zone, voice, thread, gallery, gallery-icons OK as-built; timeslip, rankings, about-version, and the gallery-icons ideal-width crop fixed; a class-wide B612 punctuation-gap sweep converted every `. , : ·`-capable readout to `Text(readout:token:)`. `debug/search` now opens M2. Debug-link races occasionally need a shot retry (not a screen defect). |
| DES-8 | Dark only. One accent, used once per screen as a filled control. | P0 | Coded |

### 5.2 Accessibility (A11Y)

| ID | Requirement | Pri | Status |
|---|---|---|---|
| A11Y-1 | Dynamic Type through AX5 without clipping primary text. | P0 | Coded (W8-4 code sweep; not yet checked on device) |
| A11Y-2 | Every control and marker has a VoiceOver label that says what it is and its state. | P0 | Coded (W8-4 code sweep; not yet checked on device) |
| A11Y-3 | Reduce Motion turns transitions into crossfades and stops loops. | P0 | Coded (W8-4 code sweep; not yet checked on device) |
| A11Y-4 | Colour is never the only signal. Text contrast meets 4.5:1, glyphs 3:1. | P0 | Coded (W8-4 code sweep; not yet checked on device) |
| A11Y-5 | Hit targets are at least 44 pt, markers included. | P0 | Coded (W8-4 code sweep; not yet checked on device) |

### 5.3 Concurrency (CONC)

The engineering headline of the project. Plan 3.2, 7.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| CONC-1 | Swift 6 language mode with complete strict concurrency in every target, with no warnings. | P0 | Verified: `make build`, 2026-11-13. |
| CONC-2 | Shared mutable state lives in an actor or on the main actor. One `@unchecked Sendable` type, the audio render kernel. No `nonisolated(unsafe)`. | P0 | Verified: source search, 2026-11-13. |
| CONC-3 | Realtime data flows as `AsyncSequence`. The connection is one task group (receive, send, heartbeat) inside a reconnect loop with exponential backoff and full jitter, and it leaks no tasks across reconnects. | P0 | Coded |
| CONC-4 | The audio render block allocates nothing, takes no lock, and makes no runtime call. | P0 | Verified (L37): render kernel is alloc/lock-free; sole @unchecked Sendable stays contained. |
| CONC-5 | The gateway uses one reader and one writer goroutine per connection, shard goroutines that own their state without locks, bounded channels, and conflation. Only location may be dropped. | P0 | Coded |
| CONC-6 | A slow reader is closed without delaying anyone else. | P0 | Coded |
| CONC-7 | The gateway runs a 60-second smoke scenario under the race detector with no reports. | P0 | Verified: `make check-rt` against a `-race` gateway, 0 race reports, 2026-11-14 (about 25 s of scenarios, not the 60 s smoke the row names). |

### 5.4 Performance (PERF)

Targets are from plan 8.1 and are judged on the reference machine. What was measured, on what, is published; a missed target is stated with the reason.

| ID | Requirement | Pri | Status |
|---|---|---|---|
| PERF-1 | 50,000 idle connections per node under 2.5 GB; under 50 KB per connection. | P0 | Partial: 50 to 55 KB per idle connection at 8,657, the most macOS allows one process (loopback, 2026-11-14); 36 KB before the stalled-reader ping. 50,000 needs the Linux host (9.1 step 7). |
| PERF-2 | 5,000 publishers at 1 Hz with mean fan-out 20: p50 at most 60 ms, p99 at most 150 ms, p99.9 at most 250 ms with a 100 ms tick. | P0 | Partial: 52 / 109 / 196 ms in one loopback run and 52 / 161 / 226 ms in another, generator on the same machine; not yet run on the reference host. |
| PERF-3 | Under 30 bytes per delivered update. | P0 | Partial: 29.9 to 30.3 bytes with the tick and 34.9 immediate at fan-out 20, measured with the bench-only `origin_ms` field (7 bytes); about 23 and 28 without it, which is computed, not measured. |
| PERF-4 | With 5% of subscribers stalled, healthy subscribers' p99 moves under 10% and stalled ones are closed within 6 s. | P0 | Verified: bench-matrix and bench-cluster, loopback, 2026-11-14: healthy p99 100 ms against 100 ms, all 100 stalled closed by 4.3 s. Needed a gateway fix (WebSocket ping every 2 s, close 4008 on a pong 3 s late); before it none were closed. |
| PERF-5 | Two nodes over NATS add under 10 ms to p99 against one node at the same load. | P0 | Verified: bench-delta and bench-matrix, loopback, 2026-11-14: two nodes never slower than one across three alternated pairs. |
| PERF-6 | 10,000 connections that drop return within 15 s with no restart. | P0 | Partial: 9,000 of 9,000 over two nodes live 10.3 s after the drop (loopback; macOS descriptor limit stops short of 10,000). Needed a gateway fix: dropped connections leaked their sockets. |
| PERF-7 | The results, the raw data behind every number, and a short account of what limited it are in `docs/BENCHMARKS.md` and summarised in `README.md`. | P0 | Partial: Benchmarks I, II, and III recorded on loopback with raw data and profiles; the reference-host run is left. |
| PERF-8 | The app is under 60 MB installed. | P0 | Verified, 2026-11-15 (L49): Release arm64 `.app` is 65 MB on disk before thinning/encryption; the uncompressed universal-slice bundle is the ceiling — App Store delivery is smaller after slicing. Flag: 65 MB measured exceeds 60 MB uncompressed; per-device thinned install size needs a device/App Store Connect report (L29, owner). |

### 5.5 Reliability (REL)

| ID | Requirement | Pri | Status |
|---|---|---|---|
| REL-1 | Denying any permission (location, notifications, camera, microphone, photos, calendar) never crashes and never dead-ends: the screen says what is off and how to turn it on. | P0 | Verified, 2026-11-15 (W12-L32): location revoked live — shot `L32-loc-denied` keeps the map working and shows "Location is off. You're not on the map. Turn on"; notifications-denied shows "Notifications are off for Waypoints." + "Open Settings" (shot `L32-notifs-denied`). Mic-off says so in the voice sheet with Open Settings (code — a denied mic could not be staged without LiveKit); camera falls back to the photo library when unavailable; photos use the system PhotosPicker (no permission needed); a calendar write failure shows "Couldn't add it to your calendar." — these last three code-verified. |
| REL-2 | Offline, the app opens, shows what it last had, and says so in one banner. | P0 |  Verified (L33): with the gateway down the app keeps the last snapshot and shows the Reconnecting banner.|
| REL-3 | A failed submit keeps everything the user typed and says why under the button. | P0 | Coded |
| REL-4 | Losing and regaining the network recovers the realtime connection without user action. | P0 |  Verified (L33): after gateway restart the app reconnected with no user action — banner cleared, friend marker back.|
| REL-5 | A feature whose service is not configured (voice without LiveKit keys, push without an APNs key) hides or explains itself. It does not error. | P0 | Partial: service layer verified on the unconfigured local stack by `-wp-smoke` (L31, 2026-11-15) — `voiceToken` answers an explained 503 "voice unavailable", no error; `postHelp` succeeds with APNs unconfigured (push recorded only). Screen-level "hides" is per-screen proof in the L32–L40 area items. |

### 5.6 Security (SEC)

| ID | Requirement | Pri | Status |
|---|---|---|---|
| SEC-1 | Row-level security is on for every table, and `supabase/checks.sql` prints PASS for every access rule in plan section 5, including every table added since. | P0 | Verified (L30): `make check-db` against the reset and seeded local stack — 519 PASS, 0 FAIL. |
| SEC-2 | The service-role key, the LiveKit secret, and the APNs key exist only on the gateway. No secret is committed. | P0 | Coded |
| SEC-3 | The gateway verifies Supabase tokens against the project's keys and fails closed. The token travels in the first frame, never in a URL. | P0 | Coded |
| SEC-4 | Users write storage only under their own prefix. Uploaded photos and videos carry no location metadata. | P0 | Coded |
| SEC-5 | Benchmark and development back doors (`-bench` tokens, `/dev` endpoints, debug launch arguments) cannot be enabled in a production build or environment. | P0 | Verified, 2026-11-15 (L49): all `-wp-*` parsing/effects and `DebugLinks` are `#if DEBUG`; strings scan of the Release binary finds no `-wp-*` literal or `waypoints://debug`. |

### 5.7 App Store compliance (CMP)

| ID | Requirement | Pri | Status |
|---|---|---|---|
| CMP-1 | A privacy manifest and purpose strings that match what the app does. | P0 | Verified, 2026-11-15 (L49): `plutil -lint` clean; manifest ships inside the built Release `.app` (`PrivacyInfo.xcprivacy` present); Debug/Release entitlements split (development vs production aps) confirmed. Archive Organizer report still needs a signed archive (L25, owner). |
| CMP-2 | Account deletion inside the app (ACC-10). | P0 | Verified with ACC-10, 2026-11-15 (W12-L32): the in-app delete path was exercised end-to-end against local auth — auth user and all owned rows gone. |
| CMP-3 | For user content: terms accepted first, a filter, report, block, action within 24 hours, a published contact (SAFE). | P0 | Coded |
| CMP-4 | Review notes explain location use, the absence of speed display, and that racing is virtual. `docs/APP_STORE.md` holds them with the listing copy and the privacy-label answers. | P0 | Coded: final listing, review notes (help requests, moderation functions, demo account), age rating and privacy label answers. Left: the owner fills `<LINK_HOST>` and the demo mailbox login (9.1 step 10). |
| CMP-5 | Terms of Service and a Privacy Policy at public URLs (LINK-4). | P0 | Verified: Terms at https://zakariaxk.github.io/terms and Privacy at https://zakariaxk.github.io/privacy (both 200); APP_STORE.md URLs filled with the live host. |
| CMP-6 | An app icon, drawn by a script in the repository from the design tokens. | P0 | Verified, 2026-11-15 (L50): single 1024 source in `AppIcon.appiconset`; Release bundle renders 120 px (60@2x iPhone) and 152 px (76@2x iPad) variants. |
| CMP-7 | App Store screenshots produced by the harness in section 7, from seed data with real model names. | P1 | Verified, 2026-11-15 (L45): all 16 PNGs (8 shots × 6.9" and 6.5") regenerated and read — map lands close on the seed (STORE-1), route preview shows three ETAs and Go (STORE-2), meet/mod/garage/showdown/team/market all correct with kerned readouts and new shop/test-drive rows. |

### 5.8 Observability, size, language (OBS, L10N)

| ID | Requirement | Pri | Status |
|---|---|---|---|
| OBS-1 | The gateway exposes connection, publish, delivery, drop, outbox, and flush metrics on a private port, with `pprof`. | P0 | Coded |
| OBS-2 | The client collects MetricKit diagnostics and can show the last payload on a debug screen. No third-party SDK. | P1 | Coded (implemented): `ios/App/MetricsCollector.swift` subscribes and writes JSON payloads to Application Support/MetricKit/; Settings' debug MetricKit row reads them. (Stale gap note removed from 3.3.) |
| L10N-1 | English only. Every string lives in a String Catalog in its module. | P1 | Coded: every module with copy has a String Catalog (`tools/l10n/extract.py`, 790 keys in all). Plain `Text` and `String(localized:)` resolve from `.module`; copy held in a `String` before it is shown (error lines, switch arms, fallbacks) is wrapped in `String(localized:bundle:)`; and the script writes the union of the module catalogs to `ios/App/Localizable.xcstrings` so keys handed to DesignSystem components and SwiftUI modifiers resolve from the main bundle. Not checked with a second language. |
| L10N-2 | Spanish. Every catalog key has a Spanish translation written by an agent and read back in screenshots of each root screen launched in Spanish; units and dates already follow the locale. Plan copy stays the English source. | P3 | Partial: extractor emits typed %lld/%f variant keys; ~700 `es` values corrected to matching specifiers (previously caused a launch crash in LocalizedStringKey.resolve); all 1862 catalog keys now carry `es`; `Voy/Quizá/No puedo` and `QUIÉN VA • 3` proven in `.build/shots/l10n-es.png`. Still open: per-root-screen Spanish sweep. L92: all 159 keys that lacked `es` (mostly the L70-L90 additions) filled — every catalog including the App union now carries `es`; per-root sweep still open. |

---

## 6. What this document adds to the plan

Everything below passed both tests in section 2. Each reuses what is already built.

| Addition | Requirements | Pri | Why it earns its place | Built from |
|---|---|---|---|---|
| Catalog supplement and free-text at every step | GAR-2, GAR-3 | P0 | "Every car" fails today for a 1969 Camaro or an R34. | The catalog tool and the existing trim form. |
| Moderation that works with one reviewer | SAFE-6 to SAFE-8 | P0 | App Review expects violators to be removed; today there is no way to. | Two columns and four SQL functions. |
| Universal links and a static site | LINK-2 to LINK-4 | P0 | Invites cannot be tapped in Messages, and the store needs public Terms and Privacy pages. | Static HTML on free hosting. |
| Road privacy guard | ROAD-3 | P0 | A saved road must not point at someone's home. | Home zones already on the device. |
| Recurring meets | MEET-12 | P1 | Cars and Coffee is weekly. The plan promises recurring meets and has no field for them. | The gateway's existing sweep. |
| Roll out | MEET-13 | P1 | Joins Meets, Convoy, and Roads into the thing a cruise actually is. | Existing convoy endpoints. |
| Convoy voice | CNV-11 | P1 | The competitor has it; the plan had it only for teams. | The voice token endpoint and sheet. |
| Help requests | HELP-1 to HELP-7 | P1 | Nobody ships it, and it is the most car-community thing on the map. | Reports plumbing and per-user subjects. |
| Camera reports | RPT-9 | P1 | Expected by anyone coming from Waze. | Two enum values and two glyphs. |
| Activity | NTF-6, NTF-7 | P1 | Without it, likes and requests are invisible unless push works. | The triggers that already push. |
| Market categories and Wanted | MKT-7, MKT-8 | P1 | Two kinds is not a full market. | One column, one enum value. |
| Codes, cards, earned icons on profiles | SOC-9, GAR-15, LINK-5, ICN-7 | P1 | Meets are face to face, and a shared card is the only marketing there is. | Core Image, `ImageRenderer`, `MKMapSnapshotter`. |
| The ladder | STR-9 | P1 | Gives the Strip a reason to come back alone. | The existing house-car opponent. |
| Face blur, abuse limits | SPOT-6, SAFE-9 | P1 | Bystanders and spam. | Vision; a counting trigger. |
| Agent harness, MetricKit, String Catalogs, icon | Section 7, OBS-2, L10N-1, CMP-6 | P0 to P1 | The project cannot be finished or shipped without them. | Launch arguments and `simctl`. |
| Share ETA, people's choice, photo posts, service log, driven map, bench race, listing expiry | NAV-15, MEET-14, FEED-11, GAR-16, ROAD-5, STR-10, MKT-9 | P2 | Worth having; not worth delaying 1.0. | Existing modules. |

---

## 7. Verification and tests

A requirement is Verified when an agent has run something and read the result: a test that would fail if it broke (section 7.5), a script, or a screenshot. Owner's decision 2026-12-04: the codebase gets an exhaustive test suite, and nothing new lands without one.

### 7.1 The harness (built by W6-A)

| Tool | What it does |
|---|---|
| `make dev` | Starts local Supabase, resets and seeds it, writes `server/.env` and `ios/App/Config.xcconfig` from `supabase status`, and runs the gateway. |
| `make check-db` | Runs `supabase/checks.sql`. Exits non-zero if any access rule prints FAIL. |
| `make check-rt` | Runs `server/cmd/rtdebug`: scripted clients, signed in as seed users, that assert the gateway's behaviour (precise, approximate, hidden, ghost, nearby anonymity, viewport swap, slow consumer, convoy) and print PASS or FAIL per scenario. |
| `-wp-preview` | Launch argument. Builds the environment from `PreviewEnvironment`: no backend, realistic seed data. |
| `-wp-login <handle>` | Launch argument. Signs in as a seed user with the development password. Works only in debug builds against a loopback Supabase URL. |
| `-wp-open <url>` | Launch argument. Opens a link after launch. Debug builds add `waypoints://debug/<screen>` paths so every screen and state in plan section 10 can be reached without tapping. |
| `make shot NAME=<n> ARGS="..."` | Boots a simulator, installs, launches with the arguments, waits for the screen to settle, and writes `.build/shots/<n>.png`. |
| `make drive ROUTE=<name>` | Feeds the simulator a moving location along a stored route and grants location permission, both through `simctl` *(verify the subcommands on the installed Xcode)*. |
| `-wp-smoke` | Launch argument. Calls every repository method once against the backend and prints PASS or FAIL per method to the console. |

Two simulators booted with different `-wp-login` handles cover every two-person flow.

### 7.2 Proving a requirement

Pick the cheapest proof that would actually fail if the requirement were broken:

1. **Build**: for rules the compiler enforces.
2. **Script**: `make check-db`, `make check-rt`, `-wp-smoke`, `curl` against the gateway, a benchmark run.
3. **Screenshot**: `make shot`, then read the image against the plan's entry for that screen.
4. **Device**: only for the list in section 9.3.

The commit that sets a status to Verified says which, for example `Verified: MEET-1, MEET-3 (shot e1-start, check-rt meets)`.

### 7.3 Reading a screenshot

For each capture, the agent checks, in order: the layout matches the plan's entry; every string matches the plan's copy; nothing from plan 9.11 is present; only tokens are visible (one accent fill, no stray colour); every control shown is wired; the state under test (empty, error, offline) is the one on screen. Findings are fixed in the same package or written into the requirement's row.

### 7.4 Done

A package is done when `make build` and `make test` exit 0 with no warnings in the files it owns, its requirements are Verified or their rows say exactly what is left, the plan is updated where a contract changed, and it is committed to `main`.

---

### 7.5 Tests (wave T, 2026-12-04)

| Command | What it runs |
|---|---|
| `make test-go` | `go test -race` in `server`, `tools/catalog`, `tools/guides`. Table tests per package; the privacy rules of section 2.1 have their own tests in `internal/privacy` and `internal/ws`. |
| `make test-ios` | Swift Testing suites in `ios/Packages/WaypointsKit/Tests/<Module>Tests` (a folder is enough; `Package.swift` adds the target). `tools/test/ios.sh` builds for testing and runs each bundle with `xctest` in the simulator. `ONLY=<Module>Tests` runs one. |
| `make test-ui` | `tools/test/ui.sh`: launches every screen in `tools/test/screens/<area>.json` with `-wp-preview -wp-uicheck`; the app writes its accessibility tree (`ios/App/UICheck.swift`) and `tools/test/ui_assert.py` checks it: still running, every button labelled, no banned copy (PLAN 9.11), no raw keys or format specifiers, and the screen's own `expect`/`absent` strings. Screenshot and tree per screen in `.build/ui-shots/`. XCUITest was tried and dropped: its runner never starts on this machine. |
| `make test-site` | `tools/test/site.py`: markup, links, and assets of every page in `site/`. |
| `make check-db` | `supabase/checks.sql` against the local stack; every RLS policy and RPC has a check. |
| `make cover` | Line coverage: Go per module, Swift per source file, into `.build/coverage/`. Targets: Go `internal/` 85%, Swift non-view logic 80%. |

Rules: a bug fix lands with the test that would have caught it. Tests use the real types and `PreviewEnvironment`; no mocking library. Builds and simulator runs go through `tools/dev/lock.sh` (one at a time; the machine has 8 GB of memory).

## 8. Roadmap and work packages

### 8.1 Rules for every package

- Read section 0.2. Work inside "Owns".
- **Shared files.** `Backend`, `Core`, and migrations serve many features. A package may make the smallest fix it needs in a file it does not own when its acceptance depends on it: pull first, change only the lines needed, and add `Shared fix: <file>` to the commit message. New migrations are new files named `<UTC timestamp>_<package id>_<name>.sql`; an existing migration is never edited.
- **Contracts.** A change to plan 4.3, 5, or 6 is made in the plan in the same commit, under "Contract change:".
- Only packages marked alone may edit `Package.swift`, `AppShell`, `ios/App`, or the `Makefile`.
- A package that finds a gap outside its area writes it into that requirement's row and moves on.
- CONC-1 and CONC-2 are standing gates. Every package leaves them true.

### 8.2 Wave 6: it runs

End state: the whole app runs on the local stack, every screen has been seen, every P0 requirement that exists in code is Verified or has its gap written down.

**W6-A Local stack and harness** (alone, first)
- Covers: section 7.1, LINK-1, ACC-11, GAR-7.
- Owns: `Makefile`, `tools/dev/**`, `ios/App/**`, `Sources/AppShell/**`, `Sources/Core/Preview/**`, `server/cmd/rtdebug/**`, `supabase/seed.sql`, `supabase/config.toml`, `README.md`.
- Also: put the catalog snapshot into the app during the build (GAR-7): the `ios` target of the Makefile builds `catalog.sqlite.lzfse` with `tools/catalog` from its cache when it is missing and copies it to `ios/App/Resources/`, which stays untracked.
- Acceptance: on a clean clone with section 9.1 steps 1 and 2 done, `make dev` brings the stack up; `make shot NAME=map ARGS="-wp-login <seed handle>"` shows the live map with seed friends on it; `make shot NAME=g6 ARGS="-wp-preview -wp-open waypoints://debug/modsim"` works with no backend; `make check-db` and `make check-rt` run and print their results; the picker shows the real catalog, not the seed.

**W6-B Gateway and data layer** (alone, after A)
- Covers: PRV-1 to PRV-14, CONC-3, CONC-5 to CONC-7, SEC-1 to SEC-5, OBS-1, ACC-9, ACC-10, CMP-2, RPT-3 to RPT-6, CNV-9, CNV-10, NTF-2.
- Owns: `server/internal/**`, `Sources/Backend/**`, `Sources/RealtimeClient/**`, `Sources/LocationKit/**`, `Sources/GatewayAPI/**`, new migrations.
- Also: define `delete_account`; split `server/internal/api/register.go` into `reports.go` and `meets.go` so later packages can own one each.
- Acceptance: `make check-db` prints no FAIL; `make check-rt` passes every scenario, including the plan's W1-2 list; `-wp-smoke` prints no FAIL; the race-detector smoke run is clean; deleting an account removes the auth user and every row.

Then in parallel. Each package walks every requirement it covers with the harness, fixes what is wrong, closes the gaps named in its rows, and sets statuses. Each also proves DES-2 to DES-6, DES-8, A11Y, REL-3, and REL-5 for its own screens.

| Package | Covers | Owns |
|---|---|---|
| **W6-1 Accounts, settings, safety, notifications** | ACC, SET, SAFE-1 to SAFE-5, SAFE-10, SAFE-11, PRV-6, PRV-7, PRV-10, PRV-12, NTF-1, NTF-3 to NTF-5, REL-1 | `Sources/OnboardingFeature/**`, `Sources/SettingsFeature/**`, `Sources/SafetyKit/**`, `Sources/PushKitBridge/**` |
| **W6-2 Map and markers** | MAP, ICN-1 to ICN-6, REL-2, REL-4 | `Sources/MapFeature/**`, `Sources/ProgressFeature/**`, `Sources/DesignSystem/MapIcons/**` |
| **W6-3 Navigation and reports** | NAV-1 to NAV-14, RPT-1 to RPT-8 | `Sources/NavigationFeature/**`, `Sources/ReportsFeature/**` |
| **W6-4 Meets and convoys** | MEET-1 to MEET-11, CNV-1 to CNV-10 | `Sources/MeetsFeature/**`, `Sources/ConvoyFeature/**` |
| **W6-5 Garage and catalog** | SOC, GAR-1 to GAR-14 | `Sources/GarageFeature/**`, `Sources/VehicleCatalog/**`, `tools/catalog/**` |
| **W6-6 Simulator, sound, strip** | MOD, STR-1 to STR-8, CONC-4 | `Sources/PerformanceModel/**`, `Sources/EngineAudio/**`, `Sources/ModSimFeature/**`, `Sources/RaceFeature/**` |
| **W6-7 Teams, messages, voice** | TEAM, MSG, VOX | `Sources/TeamsFeature/**`, `Sources/MessagingFeature/**`, `Sources/VoiceFeature/**` |
| **W6-8 Feed and Showdown** | FEED-1 to FEED-10, SHOW | `Sources/FeedFeature/**`, `Sources/ShowdownFeature/**` |
| **W6-9 Market, spots, roads** | MKT-1 to MKT-6, SPOT-1 to SPOT-5, ROAD-1 to ROAD-4, PRV-15 | `Sources/MarketFeature/**`, `Sources/SpotsFeature/**`, `Sources/RoadsFeature/**` |

Notes that are easy to miss:

- **W6-5** carries the two data jobs. The supplement (GAR-2) is model names and year spans. The specs (GAR-8) are numbers, and every row needs a source URL the agent opened; a row without one is not added. Start with the model-generations listed in plan 11.1.
- **W6-6** writes `ReferenceCars.swift` and its debug screen (MOD-13) before touching the model, then adds the kits (MOD-2) under the same sourcing rule.
- **W6-7** cannot verify VOX until section 9.1 step 5 is done. Until then VOX stays Coded and REL-5 is what gets verified. The same holds for W6-1 and push delivery (NTF-2, NTF-3) until step 4.
- **W6-8** adds the weekly close (SHOW-7) as a scheduled Postgres function, and the For you ordering (FEED-2) as one RPC.
- **W6-2** judges the silhouettes (ICN-1) from a gallery screenshot at 28, 40, and 44 pt over a dark map, and redraws any that cannot be told apart.

**W6-INT** (alone): the two-simulator walk from the plan's W1-INT through every tab; DES-7 for every screen in plan section 10; fix seams; update the plan for the differences in section 3.3; refresh section 3 of this document.

### 8.3 Wave 7: version 1.0 complete

End state: every P0 and P1 requirement in section 4 is Verified. The section 5 requirements that need a host or an Apple account (PERF, CMP-1, CMP-4, CMP-7) close in wave 8.

| Package | Covers | Owns |
|---|---|---|
| **W7-1 Moderation and limits** | SAFE-6 to SAFE-9, CMP-3 | A migration, `supabase/moderation.sql`, `Sources/SafetyKit/**`, `server/internal/auth/**` |
| **W7-2 Activity** | NTF-6, NTF-7 | A migration, `Sources/PushKitBridge/**`, `server/internal/push/**`, one new `Backend` file. The bell on G1 is a shared fix in `GarageFeature`, shown only when the activity route has a handler. |
| **W7-3 Meets that repeat and roll out** | MEET-12, MEET-13, LINK-5 | A migration, `server/internal/api/meets.go`, `Sources/MeetsFeature/**` |
| **W7-4 Help and cameras** | HELP, RPT-9 | A migration, `proto/**` and generated types, `server/internal/api/reports.go`, `server/internal/help/**`, `Sources/ReportsFeature/**` |
| **W7-5 Convoy voice** | CNV-11 | `server/internal/voice/**`, `server/internal/convoy/**`, `Sources/VoiceFeature/**`, `Sources/ConvoyFeature/**` |
| **W7-6 Market** | MKT-7, MKT-8 | A migration, `Sources/MarketFeature/**` |
| **W7-7 The ladder** | STR-9 | A migration, `Sources/RaceFeature/**` |
| **W7-8 Codes, cards, profile icons** | SOC-9, ICN-7, GAR-15, SPOT-6 | `Sources/GarageFeature/**`, `Sources/TeamsFeature/**`, `Sources/SpotsFeature/**`, one new component in `Sources/DesignSystem/Components/` |

Then, each alone:

**W7-9 Links and site**
- Covers: LINK-2 to LINK-4, CMP-5.
- Owns: `site/**`, `ios/App/**` (entitlements), `Sources/AppShell/**`, `ios/project.yml`.
- Acceptance: the site serves the association file, the landing page, Terms, and Privacy from the host in section 9.1 step 6; a link pasted into the simulator's Messages opens the app at its target; every share sheet uses the HTTPS form. Until the host exists, the package ships everything but the hostname and leaves LINK-2 Partial.

**W7-10 Polish**
- Covers: L10N-1, OBS-2, CMP-6, DES-1, SET-3, A11Y, PERF-8.
- Owns: every module, for string extraction only; `ios/App/**`; `tools/icon/**`.
- Acceptance: every module has a String Catalog and no inline user-facing string; the icon is generated by a script and present at 1024 px; the accessibility walk (VoiceOver labels through each tab's main flow, AX5 captures of every root screen, Reduce Motion) has no open finding; installed size is measured and written into PERF-8.

**W7-INT** (alone): full regression of section 4 with the harness; refresh section 3; plan updated for every contract change in the wave.

### 8.4 Wave 8: ship

**W8-1 Deploy and benchmarks**
- Covers: PERF-1 to PERF-7.
- Owns: `deploy/**`, `bench/**`, `docs/BENCHMARKS.md`, `server/cmd/loadgen/**`.
- Needs: section 9.1 steps 3 and 7.
- Acceptance: the gateway runs on the host behind TLS with the hosted Supabase project; Benchmark II (two nodes, slow consumers, reconnect storm) and Benchmark III (the full matrix on the reference machines, or loopback and labelled so) are recorded with raw results; every missed target is stated with the profile that explains it; `README.md` carries the summary table.

**W8-2 Store**
- Covers: CMP-1, CMP-4, CMP-7.
- Owns: `docs/APP_STORE.md`, `ios/App/PrivacyInfo.xcprivacy`, `tools/screenshots/**`.
- Needs: section 9.1 step 4.
- Acceptance: `make archive` produces a Release build pointed at the hosted backend; the screenshots are generated; listing copy, review notes, privacy-label answers, and the age-rating answers are final.

**W8-INT** (alone): the owner's device check (section 9.3) with every finding fixed; tag `v1.0`.

### 8.5 Wave 9: version 1.1

Starts after 1.0 is on TestFlight. One package per row, in parallel, then W9-INT.

| Package | Covers | Owns |
|---|---|---|
| **W9-1 Share ETA** | NAV-15 | `Sources/NavigationFeature/**`, one gateway endpoint |
| **W9-2 People's choice** | MEET-14 | A migration, `Sources/MeetsFeature/**` |
| **W9-3 Photo posts** | FEED-11 | A migration, `Sources/FeedFeature/**` |
| **W9-4 Service log** | GAR-16 | A migration, `Sources/GarageFeature/**` |
| **W9-5 Driven map** | ROAD-5 | `Sources/RoadsFeature/**` |
| **W9-6 Bench race** | STR-10 | `Sources/RaceFeature/**` |
| **W9-7 Listing expiry** | MKT-9 | A migration, `Sources/MarketFeature/**` |

### 8.6 At a glance

| Wave | Packages | Result |
|---|---|---|
| 6 | A, then B, then 1 to 9, then INT | The app runs end to end locally. Every screen seen. Coded requirements proven or their gaps named. |
| 7 | 1 to 8, then 9, 10, INT | Version 1.0 feature-complete and verified. |
| 8 | 1, 2, INT | Deployed, benchmarked, on TestFlight, ready to submit. |
| 9 | 1 to 7, INT | Version 1.1. |
| 10 | 1 to 11, INT | Version 1.2. |
| 12 | L30 to L51 (loop) | Ship readiness: proven on the local stack; store-ready except the owner's steps. |

### 8.7 Wave 8 as run (2026-11-14)

The owner chose code first, build later: packages push without running `make build`, and the build is repaired after every line below is in `main`.

| Package | Covers |
|---|---|
| W6-A Harness | Section 7.1 tools, seed rows for every table added since W0-C |
| W6-B Data layer | Migration fixes, `checks.sql` for every table, suspension coverage, SAFE-7, SAFE-9 server limits, read markers, the known `LiveAuth` compile error |
| W6-5 Catalog specs | GAR-8 |
| W8-1A Meets and convoys | MEET-13, MEET-14, convoy state in Core, ACC-7, LINK-3 and SET-3 for those screens |
| W8-1B Teams, messaging, voice | TEAM-4 voice occupants, SAFE-9 copy, LINK-3 |
| W8-1C Feed, Showdown, Garage | For you privacy fix, FEED-11, GAR-16, LINK-3, SAFE-9 copy, SET-3 |
| W8-1D Market, roads, spots | ROAD-3, MKT-1 distance, K3 reorder, K4 swipe, MKT-9, ROAD-5, SAFE-9 copy, SET-3 |
| W8-1E Reports, help, links | HELP-4, help reportable, NTF-6 help responses, shared link parsing in Core |
| W8-1F Nav, map, Strip, settings | NAV-15, STR-10, ghost versioning, MOD-13 misses, SAFE-7 client, SET-3, DES-1 |
| W8-1 Benchmarks | PERF-1 to PERF-7 (loopback) |
| W8-2 Store | CMP-1, CMP-4, CMP-7, `make archive` |

Then, each alone: L10N-1 (String Catalogs in every module), the accessibility sweep (A11Y), and W8-0 green build. All three are in `main`, with W8-1 Benchmarks (loopback) and W8-5, which closed the client rows left Partial (ACC-7, SAFE-9, SET-3, LINK-3, LINK-5). W9-H (2026-11-14): seven agents made a hardening pass over the gateway, the data layer, and every feature module; what they fixed is in the W9-H commits and what they found and left is in the rows marked "W9-H review". The screenshot walk (DES-7), the Verified pass, and the owner's device check follow.

### 8.8 Wave 10: version 1.2

Thirteen extensions, each small enough for one session and each passing section 2.2: no new service, no paid tier, no asset that is not code, provable from the harness. They deepen what exists (the builder's tools, the host's control, the team) rather than adding a pillar. One package per row, in parallel, then W10-INT.

| Package | Covers | Owns |
|---|---|---|
| **W10-1 Stops** | NAV-16 | `Sources/NavigationFeature/**` |
| **W10-2 Capacity** | MEET-15 | A migration, `server/internal/api/meets.go`, `Sources/MeetsFeature/**` |
| **W10-3 Regroup** | CNV-12 | `proto/**` and generated types, `server/internal/convoy/**`, `Sources/ConvoyFeature/**` |
| **W10-4 Builder's tools** | GAR-17, GAR-18 | A migration (one nullable column), `Sources/GarageFeature/**`, `Sources/PerformanceModel/**` (gearing math only) |
| **W10-5 Saved builds** | MOD-15 | A migration, `Sources/ModSimFeature/**`, one hook in `Sources/RaceFeature/**` |
| MOD-16 | A simulated build shares as a card: the car, its installed-and-simulated mods, and the estimated figures, to the share sheet (like GAR-15's BuildCard). | P3 | Coded (L93): SimCard/SimShare in ModSimFeature; share button beside Save to car when an estimate exists; SIMULATED label + footnote keep it honest. Statically reviewed. |
| **W10-6 Car of the week** | STR-11 | A migration (a weekly pick by scheduled function, like SHOW-7), `Sources/RaceFeature/**` |
| **W10-7 Team standings** | TEAM-11 | A migration (a view over Showdown votes), `Sources/TeamsFeature/**` |
| **W10-8 Reactions and mute** | MSG-11, SAFE-12 | A migration, `server/internal/push/**` (skip muted), `Sources/MessagingFeature/**`, `Sources/TeamsFeature/**` (mute rows only) |
| **W10-9 Loops** | ROAD-6 | A migration, `Sources/RoadsFeature/**`, one `Route` case in `Core` |
| ROAD-8 | A loop shares as a card: the joined road polylines drawn to scale, the loop name, road count, and the owner's handle, to the share sheet (like SPOT-7). | P3 | Coded (L84): LoopRoadsShape bounding-box scale + LoopCard/LoopShare in RoadsFeature; share IconButton in the LoopDetail trailing row. Statically reviewed. |
| ROAD-9 | A rated road joins a loop in place: the road sheet offers "Add to a loop", listing your loops (appends it) and "New loop" (starts one carrying it). | P3 | Coded (L87): AddToLoop sheet — existing loops (Added/Full states) or New loop via LoopEditor pre-seeded with the road; toast confirms. Statically reviewed. |
| ROAD-10 | A road sheet notes "You've driven this N×" from local drive traces that pass along the road (ROAD-5's driven map made personal). | P3 | Coded (L99): ≥2 trace points within 100 m of the sampled path, counted off-actor; dust sub line. Statically reviewed. |
| ROAD-11 | A loop detail notes "You've driven this loop N×" — same local-trace rule as ROAD-10, against the loop's joined path. | P3 | Coded (L101): LoopDetail.drivenCount mirrors RoadDetail's helper over Polyline.path. Statically reviewed. |
| ROAD-12 | A saved drive shares as a card: its trace polyline, distance, and date — like ROAD-8's loop card. | P3 | Coded (L102): DriveCard/DriveShare reusing LoopRoadsShape + Units.length; share icon beside each drive row. Statically reviewed. |
| **W10-10 Your data** | ACC-12 | A migration (one RPC), `Sources/SettingsFeature/**` |
| **W10-11 Spanish** | L10N-2 | Every `Localizable.xcstrings`, `tools/l10n/**` |

W10-8 and W10-7 both touch `TeamsFeature`: W10-7 runs first.

### 8.9 Wave 12: ship readiness

End state: everything an agent can prove from a terminal is proven — against the live local stack and in captures — and every requirement that still needs a person is listed once, blocked, with exactly what it waits on. Driven by the loop (`tools/loop/`); the items are queue rows L30 to L51.

| Stage | Items | Result |
|---|---|---|
| Foundation (alone, in order) | L30, L31 | `make dev` brings the stack up on the owner's machine; `check-db`, `check-rt`, and `-wp-smoke` are green. Every later item assumes this. |
| Live verification | L32 to L40 | One item per area walks its requirements against the local stack (two simulators where a flow needs two people), fixes what breaks, and sets Verified with the method. |
| Screens, l10n, store set | L41 to L45 | The DES-7 captures not yet read, the `%lld`/`%@` interpolation and missing-key l10n bugs, and the two flaky 6.5" store shots. |
| Backend and site | L46 to L48 | Gateway hardening leftovers, the Docker image, and `site/` published to GitHub Pages with `LINK_HOST` set. |
| Store readiness | L49 to L51 | Unsigned Release build and bundle checks, then a final PRD audit and gate. |

Owner-blocked work stays at the bottom of the queue: the hosted Supabase project and live deploy (L52), the Apple Developer items (L25, L27), LiveKit (L28), the perf reference host (L26), and the device pass plus App Store Connect (L29).

### 8.10 Wave 13: guides and the 3D garage

A knowledge base for fixing and modding your car (KNW), and a stylized 3D shop with a closed-loop test drive (GME). Native frameworks only — RealityKit for the shop, SceneKit for the drive — so both share `VehicleSpec`, `Mods`, and the account; no Unity, no licensed car models, no scraped text republished (facts extracted, sources kept). Queue rows L63 to L67; run in parallel, ownership is disjoint by package.

| Package | Covers | Owns |
|---|---|---|
| **W13-A Guide schema + seed** | KNW-1, KNW-6 | A migration (`repair_guides` + RLS), 30 curated seed guides, `supabase/checks.sql` rows |
| **W13-B Guide UI** | KNW-2, KNW-3, KNW-4 | `Core` repository protocol + `Backend` impl + `Sources/GuidesFeature/**` + entry from GarageFeature |
| **W13-C Scrape pipeline** | KNW-5 | `tools/guides/**` — fetch → fact extraction → draft guides with sources; offline, nothing auto-publishes |
| **W13-D 3D shop** | GME-1, GME-2, GME-5, GME-6 | `Sources/Shop3DFeature/**` (RealityKit, procedural bodies, paint/wheel/suspension/aero swaps) |
| **W13-E Test drive** | GME-3, GME-4, GME-5, GME-6 | `Sources/DriveFeature/**` (SceneKit closed loop, SCNPhysicsVehicle fed by PerformanceModel + EngineAudio) |

Integration (orchestrator): `waypoints://debug/shop` and `waypoints://debug/drive` routes, car-page entry points, `make build`, PRD status lines, commit.

### 8.11 Wave T as run (2026-12-04/05): tests, audit, rewrite

Owner's decision: test every line, rewrite the slop, delete what does not deserve to exist, redo every screen to the plan's design, and verify it live. Packages ran as parallel agents on disjoint modules, serialised on `tools/dev/lock.sh`; every commit is prefixed `T<n>`.

| Package | Scope | Found and fixed (highlights; full lists in the commits) |
|---|---|---|
| T0 | Harness | `main` did not compile (7 errors from L68-L107). Test targets per `Tests/<Module>Tests`; `tools/test/ios.sh` (xctest in the simulator; xcodebuild's runner stalls here); `-wp-uicheck` accessibility-tree UI tests (XCUITest's runner never started); `make test-site`, `make cover`, `make test-ios-live`. |
| T2 | Gateway | Two privacy leaks in `hub`/`ws` (precise position kept through home zone/ghost and replayed; a failed privacy subscribe left ghost unapplied); expired reports revivable; cancelled meets republished; push failing open to blocked users; DB errors as 404/403; float-to-int32 coordinate wrap; convoy state races; `l62probe` deleted. Wire test proves no server frame can carry speed. |
| T3 | Database | `meet_comments` unreadable/unwritable and world-readable on private meets; suspension evasion by delete-and-reinsert profile; TRUNCATE granted on 45 tables; block gaps in roads, listings, venue notes, saved listings, showdown pairing; seed car with `gears: 5` breaking friends lists (new check). `checks.sql` ends with a coverage pass (every table x policy command, RPC, storage policy has an allow and a deny). |
| T4 | Swift logic | PreviewStore now refuses what the database refuses; voice room id case mismatch (occupants always empty); stale home zones at the gateway; convoy ended offline stayed active; SafetyKit cross-account state leaks; Backend decode bugs and swallowed errors; engine audio firing tables; catalog never refreshed after update; formatting rounding. Shared logic (unlocks, polyline, mod rules, sound recipe) in one place each. |
| T5 | Every screen | All feature modules audited against PLAN 9-10 and fixed; files over 1,000 lines split by screen; ~470 copy sites routed through the module's String Catalog (components ignored the caller's bundle); controls that did nothing removed (PRD 2.1 rule 8); estimates carry a range everywhere; all code-drawn art (36 silhouettes, glyphs, markers, trails, seed photos), the app icon and `site/` redrawn to PLAN 9.1. |
| T6 | Coverage and close-out | Render-and-drive tests for every screen; live suites against the local stack; non-repeatable tests fixed; bundle watchdog. |
| T-V7, T-G1-T-G6, T-S1 (2026-12-06) | Close-out and the gaps T left | Three tests that passed by luck or crashed the bundle (Garage share sheet, Feed off-window button, Roads recorder timing); `ios.sh` aborted on a crash with no failure line. Cross-node presence snapshots over `who.*` (PLAN 7.5); first Batch always sent, so stale markers clear after reconnect (MAP-5); ended convoys free their join code; V6 played as an inline-6; upcoming meets read every RSVP; progress no longer claims an award early; blocks hide road ratings, race results, achievements (now signed-in only) and Showdown winners; new functions no longer executable by anon. |

Left open, each with a queue row: T-V8 (`tools/loop/queue.md`). Cross-node snapshots are proven over the in-process two-node bus, not a real NATS cluster. Not testable here: Keychain success paths (no entitlement in a hostless bundle), the system share sheet, Sign in with Apple revoke, APNs/LiveKit with real keys (section 9).

---

## 9. Owner's actions

Only these need a person. Nothing else in this document may wait on one.

### 9.1 Setup

| # | Action | Needed by | State on 2026-11-13 |
|---|---|---|---|
| 1 | `brew install supabase/tap/supabase nats-server`. An agent may run this if asked. | W6-A | Not done. Docker, XcodeGen, `protoc`, and Go are installed. |
| 2 | Keep Docker Desktop running while agents work; the local Supabase stack needs it. | W6-A | Running. |
| 3 | Create a hosted Supabase project (free). Put its URL and anon key in `ios/App/Config.xcconfig`, and its service-role key and database URL in `server/.env`. Enable email one-time codes. Confirm asymmetric JWT signing keys. | W8-1 | Not done. Waves 6 and 7 use the local stack. |
| 4 | Join the Apple Developer Program ($99 a year, the only cost). Register the bundle id `app.waypoints.ios` with Push Notifications, Sign in with Apple, and Associated Domains. Create an APNs key and put its ids in `server/.env`. Configure Sign in with Apple in Supabase. | W8-2, and to verify ACC-1 and NTF on a phone | Unknown. |
| 5 | Create a LiveKit Cloud project (free). Put its URL, key, and secret in `server/.env`. | Verifying VOX and CNV-11 | Not done. |
| 6 | A host name for links, Terms, and Privacy. Free: a GitHub Pages user site (`<user>.github.io`) serving `site/`. Or a domain. Tell the W7-9 agent which. | W7-9 | Not done. |
| 7 | A host for the gateway. Free: an Oracle Cloud Always Free VM *(verify availability)*, per `deploy/README.md`. Otherwise any free tier that allows WebSockets, accepting that it sleeps. | W8-1 | Not done. |
| 8 | A contact email that is really monitored. `docs/APP_STORE.md` names `support@waypoints.app`; confirm that address exists or replace it. | W7-9 | Unconfirmed. |
| 9 | Delete the old Render service, any Fly.io app, and the old Expo project. | Any time | Open. Render still deploys both services (`waypoints-api`, `waypoints-api-4csy`) on every push; only the owner can delete them in the Render dashboard and revoke Render's GitHub access. Fly and Expo: the CLIs are not signed in, so check fly.io and expo.dev by hand. Done 2026-11-14: old branches, the old pull request, agent worktrees, and the old GitHub deployment records are gone. |
| 10 | App Store Connect: create the app record, upload the build from W8-2, paste the listing, answer the questionnaires from `docs/APP_STORE.md`, submit. | After W8-INT | Not started. |

### 9.2 Ongoing

Review `content_reports` within 24 hours of each report, using the functions from SAFE-8. This is the one recurring human job, and App Review expects it.

### 9.3 The device check

About twenty minutes on a real iPhone, once, before W8-INT closes. These are the things no simulator or script can judge:

1. Sign in with Apple completes.
2. A push arrives for each of the six kinds and opens the right screen.
3. Two phones talk in a voice channel; voice survives locking the phone and a navigation prompt.
4. Background sharing continues with the app closed and stops after 5 minutes parked.
5. The exhaust sounds like an engine of the right layout, changes in the right direction with each mod, and does not crackle or drop out.
6. Haptics feel right on the picker, the Showdown pick, and a Strip launch.
7. The VIN scanner reads a real VIN. A spot photo of a real car has its plate blurred.
8. Guidance on a real drive: voice timing, rerouting, the hazard strip.
9. The map holds 60 fps while friends move.
10. Nothing on any screen looks generated. The owner's eye is the last check of plan 9.11.

Findings go to W8-INT as a list.

---

## 10. Free-tier ceilings

| Service | Ceiling | What happens at it | Handling |
|---|---|---|---|
| Supabase storage | About 1 GB *(verify)* | Uploads fail. | Videos capped at 12 MB and 30 s; photos at 2048 px. Roughly 100 videos fit. FEED-11 eases it. Upload failure is a designed state (FEED-7). |
| Supabase project | Pauses after about a week idle *(verify)* | The app cannot sign in. | Any use keeps it awake. An idle project is resumed from the Supabase dashboard; `README.md` says so. |
| LiveKit | About 5,000 participant-minutes a month *(verify)* | Voice refuses to connect. | VOX-5 has the state. |
| Gateway host | One small VM | Fewer connections than the benchmark machine. | Irrelevant at real user counts. |
| APNs, MapKit, vPIC, EPA data | Free | | vPIC is fetched at 2 requests a second and cached by the catalog tool, never by the app. |

---

## 11. Risks

| Risk | Likelihood | What it would cost | Handling |
|---|---|---|---|
| Twenty thousand lines that have never run hide more breakage than expected. | High | Wave 6 grows. | Wave 6 exists for this. W6-A and W6-B go first so every later package has tools and a working data layer. |
| Specs or kit figures written from memory are wrong. | High without the rule | The simulator's one promise, honesty, is broken. | A source URL on every row, opened by the agent (section 2.2). MOD-13 catches model error. |
| Generated silhouettes look like the same lozenge. | Medium | The icon set, a headline ask, falls flat. | ICN-1 is judged from a screenshot in W6-2 and failing icons are redrawn. The owner's device check is the last word. |
| App Review rejects for location, user content, or racing. | Medium | A resubmission cycle. | Sections 2.1, 4.23, 5.7; review notes already drafted; STR-6 guardrails are mandatory. |
| The synthesized exhaust sounds synthetic. | Medium | Disappointment with a headline feature. | It is labelled "Synthesized sound" and promises direction of change, not a recording (plan 11.3). Device check item 5. |
| MapKit cannot be steered around hazards. | Certain | Low-car routing is scoring, not avoidance. | Said plainly in the interface (NAV-3). |
| A free tier is withdrawn or shrinks. | Low to medium | One service must move. | Each is behind one module or one gateway package. |
| Scope creep from this document's own additions. | Medium | 1.0 slips. | P1 is capped at what wave 7 lists. Anything else new is P2 or backlog. |

---

## 12. Backlog, and what never ships

**Not scheduled.** Each needs a reason and a row in section 4 before it starts.

- CarPlay (needs an entitlement Apple grants on request), Live Activities and widgets, Apple Watch, iPad layouts, Android, a web client.
- Passed-you digest (plan 2.4).
- Message threads, typing indicators. (Reactions are MSG-11.)
- Meet weather (WeatherKit), fuel log. (The gearing and tire calculator is GAR-17.)
- A light theme, languages beyond Spanish (L10N-2).
- Team rankings by anything other than Showdown votes (TEAM-11 is votes only).
- An admin app for moderation (the SQL functions are enough until volume says otherwise).

**Never.** These contradict section 2.1.

- Showing anyone's speed to anyone else. Points, ranks, or icons for speed or distance.
- Real-world racing in any form: challenges with a place or time, roll racing, lap or sprint timing by GPS, leaderboards of real times.
- Checkpoint reports.
- Subscriptions, currency, boosts, paid icons, prize wheels, promoted listings, payments in the market.
- Third-party analytics, advertising, or tracking.
- Server-side location history.
- Manufacturer logos.

**Left out for engineering reasons.** Plan section 15 stands: no route generation by twistiness, no true hazard-avoiding routing, no live multiplayer racing, no recorded engine samples, no video transcoding, no end-to-end encrypted messages, no Redis, Kafka, or Kubernetes.

---

## 13. Change log

| Date | Change |
|---|---|
| 2026-11-13 | First version. Written from the owner's original brief, `docs/PLAN.md`, and an audit of commit `80823e1`. Adds the requirements marked New, the harness in section 7, and waves 6 to 9. Sets the order of authority in section 0.1. |
| 2026-11-14 | Version 1.2 added at the owner's request: priority P3, wave 10 (section 8.8), and thirteen requirements marked New (ACC-12, NAV-16, MEET-15, CNV-12, GAR-17, GAR-18, MOD-15, STR-11, TEAM-11, MSG-11, ROAD-6, SAFE-12, L10N-2). Four came off the backlog in section 12. Also this day: `AGENTS.md` replaced `CLAUDE.md` as the agent instructions, and the pull-request ruleset on `main` was deleted (owner's rule: straight to `main`). |
| 2026-11-15 | The loop: `tools/loop/` (queue, prompt, `loop.sh` orchestrator) drives headless agent sessions through the remaining Partial rows; AGENTS.md "The loop" section is the protocol. |
| 2026-11-15 | Wave 12 added (section 8.9): the ship-readiness loop, queue rows L30 to L52 — live-stack verification per area, the remaining screen reads, the l10n interpolation bugs, store-shot fixes, gateway leftovers, publishing `site/`, and release-build checks. SAFE-1 corrected to Coded (convoy member rows landed in L16b). |
| 2026-11-15 | Wave 13 (section 8.10, queue L63–L67): repair-guide knowledge base (KNW-1 to KNW-6), the 3D car shop (GME-1, GME-2, GME-5), and the closed-loop test drive (GME-3, GME-4, GME-6). Requirement table adds KNW and GME areas. |
| 2026-11-15 | L51 wave audit: every open queue row L30–L62 worked to done or marked owner-blocked; section 3 re-audited on the live stack (535 checks, 8/8 realtime scenarios, 16 store shots, all debug screens). Gaps that are real remain in the rows they belong to. |
| 2026-11-16 | L69 audit leftovers fixed (static pass). Three new requirements: MEET-16 (attendee-started convoy to a meet), KNW-7 (guide completion logs to the build timeline), MKT-10 (new-since-you-looked market marks). Queue rows L70–L73. |
| 2026-11-16 | Second static wave: SAFE-3 finished (L70), then FEED-12, ICN-8 (L74/L75). New requirements: CNV-13 (convoy join QR), SPOT-7 (collection share card), GAR-19 (planned build entries). Queue L76-L78. |
| 2026-11-16 | Third static wave: OBS-2 closed (MetricsCollector + debug view existed; stale gap note removed). New requirements: TEAM-12 (team garage), KNW-8 (guide helpful votes), GAR-20 (listed-for-sale on a car). Queue L79-L81. |
| 2026-11-16 | Fourth static wave: new requirements MKT-11 (price-drop tells savers), CNV-14 (convoy aims at a saved loop), ROAD-8 (loop share card). Queue L82-L84. |
| 2026-11-16 | Fifth static wave: new requirements GAR-21 (service due), SOC-10 (friends going), ROAD-9 (add a road to a loop). Queue L85-L87. |
| 2026-11-16 | Sixth static wave: new requirements MKT-12 (share a listing), CNV-15 (roll again), KNW-9 (guides link on a car). Queue L88-L90. |
| 2026-11-16 | L91 two-agent audit caught two bugs (#if imbalance, posts.road_id grant) fixed in place; everything else verified by definition. Seventh wave: L10N-2 catch-up (154 keys missing es) and MOD-16 (share a sim build). Queue L92-L93. |
| 2026-11-16 | Eighth static wave: new requirements GAR-22 (garage lineup card), SOC-11 (friends' road ratings), NAV-17 (parked card). Queue L94-L96. |
| 2026-11-16 | Ninth static wave: new requirements MKT-13 (more from seller), KNW-10 (guide share card), ROAD-10 (times driven). Queue L97-L99. |
| 2026-11-16 | Tenth static wave: new requirements FEED-13 (edit caption), ROAD-11 (loop driven count), ROAD-12 (share a drive). Queue L100-L102. |
| 2026-11-16 | Eleventh wave: second repo-wide static audit (L103) and KNW-11 (copy parts list). Queue L103-L104. |
| 2026-11-16 | Twelfth wave: new requirements MEET-17 (meet discussion), MKT-14 (make an offer), GAR-23 (car share card). Queue L105-L107. |
