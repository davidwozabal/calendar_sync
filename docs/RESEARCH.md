# Research: existing tools, open-source designs, and what CalendarSync took from them

Date of the survey: 4 November 2026. Five detailed reports with sources are in
[docs/research/](research/); this document is the synthesis.

1. [Does a free Mac tool already exist?](#1-does-a-free-mac-tool-already-exist)
2. [Platform constraints that shaped the design](#2-platform-constraints-that-shaped-the-design)
3. [Lessons from open-source sync projects](#3-lessons-from-open-source-sync-projects)
4. [Microsoft Graph specifics](#4-microsoft-graph-specifics)
5. [Google Calendar API specifics](#5-google-calendar-api-specifics)
6. [Design decisions in CalendarSync](#6-design-decisions-in-calendarsync)
7. [Deliberately left out / future work](#7-deliberately-left-out--future-work)

## 1. Does a free Mac tool already exist?

**No.** There is no maintained, free, two-way tool that runs natively on a Mac and keeps
the data local. Condensed from [01-market-landscape.md](research/01-market-landscape.md):

| Tool | Platform | Two-way | Free? | Catch |
|---|---|---|---|---|
| Outlook Google Calendar Sync (OGCS) | Windows only | yes | yes (MPL-2.0) | No Mac build; a Mac version has been requested since 2017 (issue #159) and the author does not plan one; a Wine attempt failed. |
| SyncDate | vendor cloud | yes | free tier | 2 accounts, 1 active sync, 30-day range, copies are "Busy" unless you pay; data passes through the vendor. |
| Reclaim.ai Lite | vendor cloud | yes | free tier | 1 sync, Microsoft-involved syncs only 3 weeks ahead; vendor cloud. |
| keeper.sh | vendor cloud or self-hosted Docker stack | two one-way connections | hosted free tier / self-host free (AGPL) | Hosted: busy blocks only, 30-min interval. Self-host: a Postgres/Redis/Docker server plus your own Google and Azure apps. |
| XCalSync, CalendarBridge, OneCal, Hetk, Morgen, SyncThemCalendars | vendor cloud | yes | **no** (trials, $4–15/month) | Paid; Morgen is one-way daily placeholders. |
| SyncGene | vendor cloud | yes | "free" | One manual sync per month. |
| Fantastical (free tier) | native Mac, local | one-way rules | free | Calendar Mirroring copies time/free-busy only two weeks ahead; one-way; no notes/attendees. |
| Notion Calendar | Notion-connected Mac app | auto-block per source | free | No interval control, cloud-connected, tenant may need admin approval. |
| Apple Calendar with both accounts | native | no copying | free | Side by side only, and Exchange access via EWS is being switched off (see §2). |
| Outlook for Mac with a Google account | native | no copying | free app | Shows both calendars, does not mirror events between accounts. |
| Zapier / IFTTT / Make / Power Automate | cloud | one-way triggers | limited free tiers | Creating events only; updates/deletes need paid multi-step flows; tenant DLP may block. |
| Sync2, gSyncit, CompanionLink, AkrutoSync, CalendarSyncplus | Windows | yes | mostly paid | Windows / legacy Outlook only. |
| GitHub one-off scripts (gboeing, ogmac, exchange2google, calsync CLIs) | cron/launchd | one-way | yes | 0–73 stars, no UI, several wipe-and-recreate, two depend on Calendar.app's EWS access. |

Closest free alternatives if you do not want to build: SyncDate (cloud, busy-only copies),
Reclaim Lite (cloud), keeper.sh self-hosted (a server, not a Mac app).

## 2. Platform constraints that shaped the design

- **EWS is going away in Exchange Online.** Microsoft began disabling Exchange Web
  Services by default on 1 October 2026; admins can re-enable it per tenant until
  1 April 2027, after which it is "fully and permanently disabled". Apple Mail/Calendar
  on the Mac still use EWS and Apple's Graph-based replacement has not shipped. Any Mac
  tool that reads Exchange through Calendar.app/EventKit (two of the GitHub projects do)
  inherits this. CalendarSync therefore talks to Graph directly. EWS remains supported for
  on-premises Exchange, which this app does not cover.
- **Graph needs an app registration and tenant consent.** The default user-consent policy
  for new Entra tenants excludes the `Calendars.*` delegated permissions, so users often
  see "Need admin approval" even for an app registered in their own tenant. Nothing a
  client can do avoids that; the setup guide explains what to ask an admin for.
- **Conditional Access can close the Graph route entirely.** In one university tenant the
  Entra admin center returned 401, and Azure CLI sign-in from an unenrolled Mac ended in "Set up your
  device to get access" or "You cannot access this right now". Scripting the local Outlook
  is no fallback on the Mac: Microsoft dropped AppleScript for new Outlook in August 2026
  ("We have decided not to move forward with this feature", quoted by
  [Michael Tsai](https://mjtsai.com/blog/2026/08/20/the-end-of-ews-in-mail-and-applescript-in-outlook/)),
  and [legacy Outlook stops working with Exchange Online](https://support.microsoft.com/outlook/end-of-support-for-legacy-outlook-for-mac)
  from October 2026. A live test against Outlook 16.114.4 on 5 November 2026 confirmed it:
  AppleScript listed zero Exchange accounts and only a frozen local store whose newest
  modification was 23 June 2023. Whether CalendarSync itself would pass those rules is untested.
- **Outlook's live local copy is not a usable door.** New Outlook keeps its data in an
  undocumented binary file, `HxStore.hxd`, inside a protected Office group container, and macOS
  refuses access without Full Disk Access. Public reverse-engineering projects
  ([hxstore-decode](https://github.com/mitchell-johnson/hxstore-decode),
  [hxstore-reverse-engineering](https://github.com/ukd1/hxstore-reverse-engineering)) are read-only
  and decode mail heuristically. Appointments are [identified as a record type](https://johnson.fyi/post/reverse-engineering-outlook-hxstore)
  but not decoded. One project warns that record layouts drift with Outlook updates and that Outlook
  rewrites the file while running. Writes could not reach Exchange, so at best this file could
  supply the read direction.
- **Google needs its own OAuth client**, and a client in *Testing* status expires sign-ins
  after seven days. Publishing without verification is allowed for personal use.
- **Neither vendor's push notifications work for a desktop app** (both require a public
  HTTPS endpoint), so polling on an interval is the honest design.
- **Building without Xcode**: the Command Line Tools ship Swift, SwiftUI and AppKit SDKs,
  but no XCTest and no linkable Swift Testing bundle. The project therefore uses a plain
  executable test runner and assembles the `.app` bundle itself.

## 3. Lessons from open-source sync projects

Full notes: [02-outlook-google-calendar-sync.md](research/02-outlook-google-calendar-sync.md),
[03-sync-engine-designs.md](research/03-sync-engine-designs.md).

**Outlook Google Calendar Sync (OGCS, C#, Windows)** – the most battle-tested tool, and
the richest source of pitfalls:
- Pairs items by storing the counterpart's id (and calendar id) on *both* items –
  Outlook user properties, Google `extendedProperties.private`. We do the same with tags.
- Avoids ping-pong by stamping its own "last written" timestamp and treating server
  modifications at or before that stamp as its own echo. Because we keep a local pair
  table we can do better: store the server's returned content fingerprint after each
  write, so our own writes are never mistaken for remote edits.
- Newest-wins per pass, fixed direction order, "never recreate an item that still
  carries a counterpart id" and "never delete an item without one". Adopted.
- Filter exclusions in two-way mode are handled by *unlinking*, not deleting, to avoid
  surprising deletions. We expose this as the "stop syncing that event" policy and make
  filtered-out origins remove their copies explicitly (the copy would otherwise be wrong).
- Never send notifications (`sendUpdates=none`); attendees off by default. Adopted:
  copies never carry attendees at all; attendee names can be listed in the description.
- Problems reported by users over the years: duplicates after metadata loss, items
  wrongly treated as deleted when they leave the date window, Outlook ids changing on
  acceptance, timezone bugs, Google quota exhaustion from frequent full polls, HTML
  bodies that never compare equal. Each of these has a concrete countermeasure below.

**Outlook CalDav Synchronizer (C#, Windows add-in)** – a generic two-way synchroniser
with a clean state machine: per pair it persists both ids plus a *version* for each
side, classifies each side as unchanged/changed/deleted and resolves with a strategy
(Outlook wins / server wins / automatic = newer `LastModified`). Confirmed our
decision-table approach and the configurable conflict policy.

**vdirsyncer (Python, BSD)** – the reference for CalDAV-to-CalDAV sync: a status database
of (href, etag, content hash) per side, where an item counts as changed only if the
version token moved **and** the content hash differs; conflict policy "a wins / b wins /
ask"; and the `StorageEmpty` guard that refuses to delete everything when one side
suddenly returns nothing. The hash-based detection and the mass-deletion guard are in
CalendarSync.

**inovex/CalendarSync (Go, MIT)** – one-way Graph→Google "transformers" (replace title,
keep/drop description, location, reminders). Its `SourceID` metadata is the loop
breaker we also use (a copy records which side it came from). Its weakness – deleted
copies get re-created forever because it keeps no tombstones – is why our copy-deletion
policy is explicit.

**keeper.sh (TypeScript, AGPL)** – orphan sweep of tagged copies whose mapping row is
gone; busy-block privacy model. We adopted the orphan sweep (with re-linking first).

**DAVx5 (Kotlin, GPL)** – ctag/sync-token based change detection, dirty/deleted flags,
"on 412 the server wins". Informative for a future incremental mode.

## 4. Microsoft Graph specifics

Full notes: [04-microsoft-graph.md](research/04-microsoft-graph.md). What we apply:

- Auth: authorization code + PKCE against `login.microsoftonline.com/{tenant}/oauth2/v2.0`,
  public client (no secret), redirect `http://localhost:<port>/callback` (ports are
  ignored for `localhost` on the "Mobile and desktop" platform), scopes
  `openid profile offline_access User.Read Calendars.ReadWrite`. Refresh tokens rotate on
  every use and are stored in the keychain.
- Reads: `GET /me/calendars/{id}/calendarView?startDateTime&endDateTime` with
  `$select` and `$expand=singleValueExtendedProperties($filter=…)`. The delta endpoint
  was rejected for v1 because it cannot expand extended properties and freezes the window
  in the token. Headers on every request: `Prefer: IdType="ImmutableId"` (ids survive
  moves), `outlook.timezone="UTC"`, `outlook.body-content-type="text"`. `changeKey` is
  always selected because `lastModifiedDateTime` is otherwise returned as year 0001.
- Writes: copies are plain appointments without attendees and without online meeting
  flags, because Graph sends invitations and cancellations automatically whenever
  attendees exist and offers no way to suppress that. `transactionId` on create.
- Tag: one single-value extended property `String {8F4B2C1E-…} Name CalendarSyncTag`
  with value `1|<side>|<originId>|<seriesId>`; one fixed name keeps the mailbox's
  named-property quota untouched and is filterable server-side.
- Time: all-day events are midnight-to-midnight in one zone; timed events are written in
  UTC (Graph accepts IANA names but documents only a subset, so UTC is the safe choice).
- Throttling: 10,000 requests per 10 minutes per app per mailbox and 4 concurrent;
  the client retries 429/503/504 with `Retry-After` and exponential backoff and runs
  sequentially.

## 5. Google Calendar API specifics

Full notes: [05-google-calendar-api.md](research/05-google-calendar-api.md). What we apply:

- Auth: Desktop-app client, loopback redirect `http://127.0.0.1:<port>/callback`, PKCE,
  `access_type=offline&prompt=consent`; scopes `calendar.events` and
  `calendar.calendarlist.readonly` (read any calendar's events, write events, list
  calendars; no broader `calendar` scope).
- Reads: `events.list` with `singleEvents=true`, `timeMin/timeMax` (overlap semantics),
  `maxResults=2500`, `eventTypes=default|outOfOffice|focusTime` (birthdays and working
  locations are read-only noise), `fields=` to trim payloads. Sync tokens were rejected
  for v1 because they forbid the time window and extended-property filters; a 67-day
  window is one or two requests anyway.
- Writes: `sendUpdates=none` on insert/patch/delete; copies get a deterministic id
  (SHA-256 of the origin key, valid in the base32hex alphabet) so a retried insert yields
  409 and the existing event is taken over – this also resurrects a copy the user deleted,
  since Google keeps deleted ids as `cancelled` tombstones.
- Tag: `extendedProperties.private` keys `calsync.v`, `calsync.src`, `calsync.id`,
  `calsync.series` (limits: 44-char keys, 1024-char values, 300 properties).
- Gotchas handled: description is HTML-ish and rewritten by Google (we compare
  normalised plain text), `updated` does not move on reminder edits (we compare
  content, not timestamps), all-day `end.date` is exclusive (same convention as Graph),
  deleted instances come back as `status: cancelled` (filtered out), recurring events
  need `start.timeZone` (copies are single events, so not needed).

## 6. Design decisions in CalendarSync

| Decision | Rationale |
|---|---|
| Origin/copy model with tags on the copies | Simple mental model (every event has one home), no copies of copies, recoverable after state loss. Same model as OGCS, inovex and keeper.sh. |
| Content fingerprints instead of timestamps/etags | Both services bump versions for attendee responses, reminders, HTML normalisation; fingerprints of the synced fields only (vdirsyncer's approach) make the sync quiet. |
| Store the *returned* representation's fingerprint after each write | Server rewrites (HTML, whitespace) become the baseline instead of a "remote change" next run. |
| Full-window listing every run, no delta/sync tokens | 1–2 requests per side per run; keeps extended-property expansion and window semantics simple; no token invalidation logic. Easy to add later. |
| Instance-level recurrence | Both APIs expand series; exceptions and cancellations fall out naturally; proven by inovex/keeper. Series-level sync is where OGCS has most of its bugs. |
| Verify-before-delete, slide-out tolerance, mass-deletion stop | The three ways OGCS users lost events: window edges, listing glitches, misconfiguration. |
| Copy deletion policy (re-create / delete origin / stop syncing) | Users disagree on what deleting a copy should mean; make it explicit, default to the harmless choice. |
| Field-scoped write-back | An edit on the copy that only moved the time must not overwrite the origin's formatted body or attendees. |
| No attendees on copies, notifications off | The only reliable way to never e-mail real people from either service. |
| Keychain for tokens, JSON for config/state | Native, inspectable, no dependencies. |
| Zero third-party Swift packages | Builds with the Command Line Tools; nothing to audit. |

## 6a. Why Apple Calendar became the default connection

The first version talked to Microsoft Graph and Google directly. That turned out to be a dead end for
a managed university tenant on a private laptop: the Entra admin center and the Azure CLI were both
blocked, and scripting Outlook only reached a frozen local store. Adding the work account to Apple
Calendar did work, and EventKit then offers real reading and writing with no registration at all.
The same holds for Google, which removes the Cloud Console setup. What this changes:

| Topic | Direct APIs | Through EventKit |
|---|---|---|
| Setup | App registration, OAuth client, consent | Internet Accounts, one permission prompt |
| Tag on copies | Hidden extended properties | A marker line in the notes |
| Series | Expanded by the server, one id per instance | Expanded by EventKit, one id per series, so occurrence dates are part of our id |
| Ids | Stable | Can change, so copies are re-found by tag and origins by signature |
| Private events | Readable and settable | Neither (every event read as non-private in a real survey) |
| Last-modified time | Reliable | Exchange reports the local import time, so it only breaks conflict ties |
| Failure mode | Errors from the API | Silent: stale data if Apple Calendar stops updating |

A real survey also showed why events must be compared across calendars. One Exchange mailbox already
held 43 events from the Google calendar, left by an earlier chain of two sync tools through a third
calendar. Writing copies without checking would have duplicated them, and a chain still running would
have closed a circle.

## 6b. How the app tells that a copy has reached Exchange

Writing through EventKit lands in the calendar on the Mac, and macOS sends it on. When an Exchange
account has lost its sign-in, the copies written meanwhile stay on the Mac for good: on a real Mac
they were still missing on the server hours after the sign-in was back. The public interface shows
no difference between an event that was sent and one that was not. Two sources do:

| Source | What it shows | Catch |
|---|---|---|
| The system log, process `exchangesyncd` | Every call to the server with its result | Reading it takes an administrator, and a successful call after a write does not mean that write went out |
| Apple Calendar's own notes on accounts and events | When an account last set out for its server and came back, with what error; the server's id of an event | Their names are not documented, so they are read only where macOS offers them as plain values |

The app goes by the second. What a real first sync of 16 new copies into an Exchange calendar showed,
on macOS 26.7:

- Every event that came from the server carries a server id of 152 characters. A copy has none when
  it is written. Nothing else changes: the public identifiers stay the same, an Exchange event has
  no change tag, and the note of changed fields is set on every Exchange event, sent or not.
- The copies were sent at once. A second Mac signed in to the same account notes in its system log
  every event it receives from the server, and it received all 16 within 20 seconds of the write.
- The id is noted later, and not for every event. No copy showed its id 10 seconds after the write.
  5 showed it after 15 seconds, the copies up to seven days ahead. 10 more showed it only nearly
  three minutes later, when an app asked macOS to refresh. One showed none after four hours, while
  the web view of the server had the event.
- So an id proves that the server has the event, and a missing id proves nothing. The app asks
  macOS to refresh after every sync so that the ids are noted. A copy that still shows none after
  ten minutes is put to the user, who can look at the server. The app does not delete and rewrite
  such a copy by itself: if it is at the server after all, deleting it on the Mac may leave the one
  on the server in place, next to the new one.
- The other direction holds as before: copies written while the account was signed out were not on
  the server hours after the sign-in was back, and they show no id either. From the Mac the two
  cases look the same.
- The account's times of its last round move within a second of the asking. A connection to the
  calendars that was opened earlier may still show the old times, so the app reads them through a
  second connection that it empties before each look.

## 7. Deliberately left out / future work

- Incremental reads (Graph `calendarView/delta`, Google `syncToken`) – only worthwhile for
  very large calendars or sub-minute intervals.
- Series-level recurrence (RRULE mapping, exceptions as exceptions) – would allow editing
  a whole series on the copy side.
- Exchange on-premises through a direct EWS connection (Apple Calendar already reaches it).
- Detecting that Apple Calendar has stopped updating a Google account. For Exchange accounts the
  app reads Apple Calendar's own notes before every sync; see "Exchange sign-in" in the README.
- Fuzzy initial matching (title + start + end) to adopt copies made by another tool.
- Notifications (user notification on sync errors), per-calendar colour mapping,
  multiple calendar pairs.
