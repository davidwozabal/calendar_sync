# CalendarSync for macOS

A small, free, native macOS menu bar app that keeps a **work calendar on Microsoft 365 / Exchange**
and a **Google Calendar** in sync, in both directions, every few minutes. Everything runs locally on
your Mac: no third-party service ever sees your events.

```
Exchange  ⇄  Apple Calendar's accounts  ⇄  CalendarSync.app  ⇄  Apple Calendar's accounts  ⇄  Google
```

- **No developer registration.** CalendarSync works with the accounts you already have under
  System Settings, Internet Accounts. Direct connections through Microsoft Graph and the Google
  Calendar API remain available for setups where those are allowed.
- Two-way: work events appear in your Google calendar, personal events block time at work. Each
  direction can be switched off or configured on its own.
- Privacy controls per direction: show the real title or just "Busy", copy or drop the description
  and location, list attendees as text, skip free, all-day, declined or pattern-matched events.
- **Real two-way editing.** Edit a copy and the change goes to the original: its time, and its title and
  location when the copy shows them. A meeting with other people is never changed, so nobody gets an
  e-mail: its copy is put back instead.
- **Nothing is deleted behind your back.** When one event of a pair is deleted, the other one stays, and
  the app asks: delete it as well, or keep it. Everything else keeps syncing meanwhile.
- **Several calendars, each with its own direction.** Besides the main Google calendar, any number of
  calendars can sync with the work calendar: both ways, or into the work calendar only, for example a
  family calendar whose events you want to see at work without your meetings appearing in it. An edit
  on such a copy can still go back to the family calendar. A copy never travels on to a third calendar.
- Copies never carry attendees, so **no invitation e-mails are ever sent**.
- **It only copies what is not there yet.** Events already on the other calendar, or in another calendar
  of that account, are left alone, also when a title differs slightly. One title at two times on one day
  counts as two events. **A copy is never copied back.** The preview lists what is left alone.
- Safe by design: nothing is written before your first manual sync, deletions are double-checked, mass
  deletions and unusual waves of new or edited copies stop the sync, and one button removes every copy again.
- **It waits while the work account is signed out.** macOS does not send what was written into an
  Exchange calendar during that time, not even later. So the app looks first whether macOS reaches
  Exchange, lets new copies in a few at a time until one is seen on the server, and makes a copy
  again that did not arrive.
- Menu bar app with a Settings window, "Sync now", pause, launch at login.
- No Xcode needed: builds with the Command Line Tools (`make install`).

## Why this exists

Before writing it we checked whether a free tool already does this on a Mac. It does not
(as of November 2026). The well-known free tool, *Outlook Google Calendar Sync*, is
Windows-only; everything else that is free and two-way is a hosted web service with
limits (SyncDate, Reclaim Lite, keeper.sh hosted) that routes your calendar data through
the vendor, and the Mac-native options are either one-way (Fantastical's mirroring) or
paid. Apple Calendar cannot help either: Microsoft started switching off the protocol it
uses (EWS) on 1 October 2026. The full survey with sources is in
[docs/RESEARCH.md](docs/RESEARCH.md) and [docs/research/](docs/research/).

## Requirements

- macOS 14 Sonoma or newer (built and tested on macOS 27).
- Xcode **Command Line Tools** (`xcode-select --install`). Xcode itself is not required.
- Your work and Google accounts added under System Settings, Internet Accounts.

## Build and install

```bash
git clone https://github.com/davidwozabal/calendar_sync.git && cd calendar_sync
make install        # builds build/CalendarSync.app and copies it to /Applications
open /Applications/CalendarSync.app
```

Other targets: `make app` (build only), `make run`, `make test`, `make uninstall`.
The app is signed with an ad-hoc signature; because it is built on your own machine,
Gatekeeper does not quarantine it.

On its first start macOS asks whether CalendarSync may access your calendars, and whether it may show
notifications. Nothing is written to any calendar before your first **Sync Now**.

### Updating

```bash
cd calendar_sync && git pull && make install
open /Applications/CalendarSync.app
```

`make install` quits the running app first. Every build has a new signature, so macOS asks once more
for calendar access as soon as the app starts, and nothing syncs until you allow it. No window opens
after that if nothing else is left to set up: the app is running, and opening it again shows its
window. Your settings and the records of what was copied stay where they are, in
`~/Library/Application Support/CalendarSync/`.

### One Mac only

Run CalendarSync on one Mac at a time. Each Mac keeps its own records of which event is a copy of
which, and two Macs syncing the same calendars would both act on every change.

### Moving to another Mac

The records and the settings do not move with you, because Apple Calendar numbers accounts, calendars
and events differently on every Mac. The new Mac finds the existing copies by their time and title and
takes them over. Do it in this order:

1. On the old Mac, let a sync finish with no deleted event waiting for your check. CalendarSync may
   keep running there until step 5.
2. On the new Mac, add both accounts under System Settings, Internet Accounts, open Calendar and wait
   until every event has loaded. If your organisation signs you in through its own network, connect
   to its VPN before you add the work account; without it the sign-in window can wait forever.
3. Install as above. In Settings choose the same calendars and directions as before, and make
   **Content & Privacy** read the same for every direction, above all what a copy's title shows. Under
   **Sync**, do not look further into the future than before, or the first sync adds copies for the
   extra days.
4. Press **Preview** on the Sync tab. It should say that copies were re-linked and updated, with
   nothing created and nothing waiting for your check. If it wants to create copies of events that
   already have one, a setting differs from the old Mac or a calendar has not finished loading. Do
   not sync then; compare the settings and preview again.
5. Quit CalendarSync on the old Mac and keep it from starting again (`make uninstall` removes it).
   Then press **Sync Now** on the new Mac.

The preview can also be written to a file that holds counts and times but no event titles, which is
handy for asking someone else to look at it:

```bash
open -W -n /Applications/CalendarSync.app --args --dry-run ~/Desktop/calendarsync-preview.txt
```

## First-time setup

Follow [docs/SETUP-apple-calendar.md](docs/SETUP-apple-calendar.md). In short: add both accounts to
macOS, allow CalendarSync to access your calendars, pick the two calendars, check the preview, and
press **Sync Now**. Automatic syncing starts after that first manual sync.

If you prefer direct API connections, see [docs/SETUP-microsoft.md](docs/SETUP-microsoft.md) and
[docs/SETUP-google.md](docs/SETUP-google.md). Each side can use a different connection.

## How it works

Every event you create is an *origin*; the app creates exactly one *copy* of it on the other side
and stamps the copy with a tag. Through Apple Calendar the tag is a short line at the end of the
copy's notes; through the direct APIs it is hidden metadata. The tag is what makes the sync safe:

- Copies are never treated as origins, so there are no copies of copies and no loops.
- If the local database is lost, copies are recognised by their tags and re-linked instead of being
  duplicated; duplicates left behind by a crash are removed.
- Copies carry no attendees, so neither Exchange nor Google sends invitations or cancellations.

For each pair the app remembers a *fingerprint* of both sides as of the last write. Comparing
fingerprints, not timestamps, tells it whether the origin changed, the copy was edited, or both. A
copy's time flows back to the origin, and so do its title and location when those are copied unchanged.
A field the copy does not show cannot flow back, so a title typed on a "Busy" copy is undone. A meeting
with other people is never changed, because that would email them. Changes to a copy's notes are always
ignored, since servers reformat notes on their own. "Edits made on the copy are written back" switches
all of this off for one direction, and then an edit on a copy is undone on the next sync. Automatic sync
stops writing back if more than 10 copies look edited at once, because that points to a server or another
tool rather than to you. A manual Sync Now has no such limit.

Before creating a copy the app looks for the same event on the destination, in the synced calendar and
in the other calendars of that account. It counts as already there with the same time or the same start
and a similar title. Such events stay out of the sync for good, and so does a whole series if both are
part of one. An event with an unrelated title at the same time is copied, because that is simply a clash
in your schedule, and so is one with the same title at another time of the day.

Every linked calendar forms a pair of its own with the work calendar, with its own state file and its
own marker on its copies. To every other pair those copies are neither events to copy on nor copies to
clean up, so an event only ever travels one step, from its own calendar to the calendars linked with
it. An event that two linked calendars both hold appears once in the work calendar. A pair's state is
tied to its calendars: once copies exist, another calendar can only be chosen after removing them.

Ids are not trusted to stay the same, because Apple Calendar can assign a new one once the server has
accepted an event. A copy is re-found through its tag, and an origin through its time and title,
before anything is treated as deleted.

Recurring series are synced instance by instance within the window, so exceptions and cancelled
occurrences need no special handling. Each copy is a single event, so a whole series can only be
edited at its origin.

Deletions: when one event of a pair is gone, the app looks it up directly, leaves pairs alone that
merely slid out of the window, and stops with a warning when most synced events vanish at once. If
the event really was deleted, the other one stays and a line appears at the top of the Sync tab, while
the menu bar icon shows a minus sign. There you choose per event: delete the other one too, or keep
it. Every such event also gets a notification of its own with the same two answers, once you have
allowed notifications for CalendarSync; a switch in the same tab turns them off. Under that switch the
tab says what macOS makes of the app's notifications, as System Settings has it: not answered yet,
not allowed, not shown on the screen, shown for a few seconds or until you answer. **Show a Test
Notification** shows one that asks nothing. A Focus, or sharing the screen, hides notifications until
it ends, and no app can see that. A kept event stays in
its calendar for good and is no longer synced, also when all copies are removed later. Nothing happens to it before you choose, and a question disappears by itself if the
missing event comes back or the date has passed. A meeting with other people is never deleted, and
an original that was only moved out of the synced days loses its copy without a question, because the
copy returns when its date comes into range. Under **Settings, Sync, Conflicts and deletions** you can
have copies of deleted originals removed without asking, and choose what happens to the original of a
deleted copy: ask, re-create the copy, delete the original, or stop syncing that event.

Exchange sign-in: the app writes its copies into Apple Calendar, and macOS sends them on. While macOS
has lost the sign-in of an Exchange account, which happens when the organisation asks for the password
again, a copy written into that account's calendar stays on the Mac and is not sent after the sign-in
is back. The public interface of Apple Calendar gives an app no sign of that. Apple Calendar's own
notes do: an account records when it last came back from its server and with what error, and an event
can carry the server's id. An id proves that the server has the event. A missing id proves nothing:
Apple Calendar notes it some time after the server took the event, and for some events not for hours.
The app reads those notes:

- Before a sync it asks macOS to refresh its accounts and waits for the Exchange account to come back
  from its server. If that round ends in an error, or does not come back, the sync does not start.
  The menu and the Sync tab say so, a notification follows if it still waits after a few minutes, and
  the next sync looks again. Answers about deleted events and **Remove All Copies** wait the same
  way. A preview goes ahead and says that a sync would wait.
- The first new copy of a sync is written, and the next one waits until that first one carries the
  server's id. Only then do the others follow. If it does not arrive within 45 seconds, one more copy
  is written, and after that none: as long as no copy of a sync has arrived, at most two of its copies
  are left on the Mac only. The others are made by a later sync, once one has arrived. Once one has
  arrived the others follow at once, and an account that drops out just then can leave more of them
  on the Mac. A look after the sync that still finds the account out sees that, and the app asks
  about each of them.
- After a sync that wrote into an Exchange calendar the app looks again, a few seconds later and a
  few more times over the next minutes. A new copy counts as arrived when it carries the server's id.
  Each look also asks macOS to go to the server, which is when Apple Calendar notes the ids.
- About one new copy in ten never shows the id on the Mac that wrote it, although the server has it.
  So the app remembers when it wrote a copy that it then saw with the id, within ten minutes and
  with the account in reach: a sign that the account was sending around then. A copy that still
  shows no id ten minutes after the account was seen at work counts as arrived when such a copy was
  written into the same calendar after it, up to a minute later, because it was waiting to be sent
  when that one went out. Which came first is kept to a fraction of a second, so this holds within
  one second too. The app writes nothing on that ground. It only does not ask, and the log names the
  copy in a warning. The rule is applied once, when the ten minutes are up, and never ends a question
  that is already open. It does not hold for a copy that waited while the running app saw the
  account out of reach, also while a sync waited for a copy to arrive, for a copy the app changed
  while it waited, for a copy made again on your answer, for a copy that waited while the clock was
  set back, or for a copy that was waiting when this version was installed. What the rule cannot
  see is an account that stops in the middle of sending one batch and never sends the rest without
  the app seeing it fail, and a server that refuses one event while it takes the others. Then a copy
  is missing at work and the app does not know. A copy counted as arrived this way no longer holds
  new copies back.
- Any other copy without the id, such as a single new copy of a sync, may be at the server
  all the same. The app cannot tell, so it does nothing with that copy and asks you: the question
  stands at the top of **Settings, Sync** and comes as a notification. Look at that day in Outlook,
  not in Apple Calendar on the same Mac, which shows the copy either way. **It Is in Outlook** ends
  the matter. **Not in Outlook, Make It Again** has the next sync delete the copy on the Mac and
  write a new one, and until that sync has run you can take the answer back. The app never makes a
  copy again by itself: if the copy is at the server after all, there would be two. A question ends
  by itself when the id shows up later, or when its event is over and has left the synced days.
  While two such questions are open, no new copies go into that calendar, and a copy you are asked
  about never counts as the sign that the account sends.
- The app asks the same way about a copy it changed when it cannot confirm the change: the account
  failed just then, or the copy shows no id. An id says that the server has the copy, not that it
  has the change, so that question ends only with your answer.
- A change to one of your own events, or a deletion, carries no such sign. It counts as sent when the
  account has made a round after it. If the account fails before that, the app names the change and
  asks you to compare it with Outlook.

The check applies to calendars of an Exchange account that are reached through Apple Calendar. It needs
no administrator. The names of the notes are Apple's and are not part of what Apple documents, so they
may change with a macOS update; they were read on macOS 26.7 and 27.0. The app reads a note only where
macOS offers it as a plain value. If it cannot tell, it waits and says why, and the check can be
switched off under **Settings, Advanced**.

Files: `~/Library/Application Support/CalendarSync/` holds `config.json`, `state.json` (the pair
table), `calendarsync.log` and `sync-journal.jsonl`. OAuth tokens for direct connections are stored in
the login keychain. To try a new build on a copy of these files, start it with `CALENDARSYNC_HOME` set
to the copy's folder.

**The sync journal.** The log is written for people and names events by their titles. Alongside it the
app keeps `sync-journal.jsonl`, a record of every sync meant to be studied later, one JSON object per
line. It holds no titles, notes, places, people, e-mail addresses or calendar names, so it can be
passed on as it is: an event goes by its times and a short code, the same code in every line about it,
and a calendar by `work`, `other` or a code. The codes are made with a secret kept in `journal-key` in
the same folder, so nobody who has only the journal can tell which event or calendar a code stands
for, not even by trying names. Never pass that file on. Each line has `t` (the time in UTC), `s`
(which start of the app wrote it) and `type`:

| `type` | One line for |
|---|---|
| `start`, `settings` | the start of the app, with its version, commit and settings; a change of settings |
| `app` | the app quit, the Mac went to sleep or woke, or the app was opened again |
| `sync`, `pair` | a sync, preview, removal of all copies or of one linked calendar's copies, with its counts; the same for each pair in it |
| `skip` | a sync asked for that did not run, and why |
| `action` | what a sync did to one event, or what a preview would do, written before the calendar is |
| `look` | a look at whether macOS reaches Exchange, with what Apple Calendar notes about the account |
| `copy` | a copy in an Exchange calendar that stopped waiting for the server, or a question about it that ended, and how |
| `wait` | a wait of the create gate for a new copy to reach the server |
| `answer` | your answer to a question about a deletion or a copy, in the window or a notification, and what came of it |
| `notice` | what macOS allows for notifications, what came of them, and your clicks on them |
| `problem` | something that failed, with the step, the event and the system's error code, or a safety stop with how much it held back |

A sync that finds nothing to do adds about 1.5 KB, so syncing every ten minutes comes to some 7 MB a
month. At 100 MB the file becomes `sync-journal-old.jsonl`, replacing an older one, and a new file
starts. A start of the app that only writes a report keeps no journal. To send the journal, zip the
`.jsonl` files only:

```bash
cd ~/Library/Application\ Support/CalendarSync && zip -q ~/Desktop/sync-journal.zip sync-journal*.jsonl
```

## Command line

The `calsync` tool shares its configuration with the app. macOS grants calendar access per app, so
the Apple Calendar connection only works from the menu bar app; `calsync` is for direct connections.

```
calsync status
calsync set microsoft-client <client-id> --tenant <tenant-id|common>
calsync set google-client <client-id> <client-secret>
calsync login microsoft          # opens the browser
calsync login google
calsync calendars google         # list calendars
calsync use google <calendar-id>
calsync sync --dry-run
calsync sync
calsync run                      # foreground scheduler, Ctrl-C to stop
calsync exchange                 # what the system log says about reaching Exchange
```

`calsync exchange` reads what the Exchange service of macOS notes in the system log. It needs no
calendar access, but an administrator's account, and the app does not go by it. The app answers the
question the way it does before a sync, after asking macOS to refresh, and writes the answer to a file
without any event titles:

```bash
open -W -n /Applications/CalendarSync.app --args --exchange-check ~/Desktop/calendarsync-exchange.txt
```

With `--marks` in place of `--exchange-check` the file lists what Apple Calendar itself notes about the
standing of the synced calendars and their events with their servers. Both only read, and neither
needs an administrator. With `--notify-check` the file says what macOS allows the app to show as
notifications. Where they are allowed already, one test notification appears for a few seconds and
is taken away again. This check never asks macOS for a permission and touches no calendar. The app
also notes in its log, at the default level Info, those settings at every start and every
notification it hands to macOS, and, also at the level Warning, every question or note that macOS
refuses. These lines name no
event, and their message, after the time and the level, begins with `Notifications:`.

## Limitations and known issues

- **The Apple Calendar connection depends on EWS** until Apple ships Microsoft Graph support. See the
  setup guide. CalendarSync notices when macOS cannot reach Exchange and waits, as described under
  How it works. It does not look at the sign-in of a Google account in the same way.
- **Private events** cannot be detected or created through Apple Calendar. Use a fixed title for
  copies, or a title filter, where that matters.
- **Direct connection to Microsoft.** Many organisations do not let users consent to calendar
  permissions, and some block sign-in from devices they do not manage. See
  [docs/SETUP-microsoft.md](docs/SETUP-microsoft.md). Exchange **on-premises** is only reachable
  through Apple Calendar.
- Series are copied as individual events. Changing a series at the origin works fine; the copies
  follow instance by instance.
- The app polls. One minute is the shortest interval.
- After rebuilding the app, macOS asks for calendar access again, because ad-hoc signatures change
  with every build.

## Project layout

```
Sources/CalendarSyncCore   engine, providers (Graph, Google), OAuth, config, scheduler
Sources/CalendarSyncApp    SwiftUI menu bar app and Settings window
Sources/calsync            command-line tool
Sources/calsync-tests      test suite (run with `make test`)
scripts/                   app bundle assembly, Info.plist, icon generator
docs/                      setup guides and the research behind the design
```

## License

MIT – see [LICENSE](LICENSE).
