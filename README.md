# CalendarSync for macOS

A small, free, native macOS menu bar app that keeps a **Microsoft 365 / Exchange Online
calendar** and a **Google Calendar** in sync, in both directions, every few minutes.
Everything runs locally on your Mac: no third-party cloud service ever sees your events.

```
Microsoft 365 (Graph API)  ⇄  CalendarSync.app  ⇄  Google Calendar (API v3)
```

- Two-way: work events appear in your Google calendar, personal events block time in
  Outlook. Each direction can be switched off or configured on its own.
- Privacy controls per direction: show the real title or just "Busy", copy or drop the
  description, location, organizer/attendee names, reminders; mark copies private; skip
  private, free, all-day, declined or pattern-matched events.
- Edits on a copy flow back to the original (for fields that are mirrored verbatim);
  deletions are handled safely (double-checked, mass-deletion stop, orphan clean-up).
- Copies never carry attendees, so **no invitation e-mails are ever sent**.
- Menu bar app with a Settings window, "Sync now", pause, launch at login; plus a
  `calsync` command-line tool that shares the same configuration.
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
- A Microsoft 365 / Exchange Online mailbox and a Google account.
- Two free developer registrations that you create once (about 5 minutes each):
  - a **Microsoft Entra app registration** → [docs/SETUP-microsoft.md](docs/SETUP-microsoft.md)
  - a **Google Cloud OAuth client** → [docs/SETUP-google.md](docs/SETUP-google.md)

  Shipping someone else's client IDs would be fragile and against both vendors' terms,
  and this way the app only ever talks to the two vendors with credentials you own.

## Build and install

```bash
git clone <this repo> && cd calendar_sync
make install        # builds build/CalendarSync.app and copies it to /Applications
```

Other targets: `make app` (build only), `make run`, `make test`, `make uninstall`.
The app is signed with an ad-hoc signature; because it is built on your own machine,
Gatekeeper does not quarantine it.

Optional: `ln -s /Applications/CalendarSync.app/Contents/MacOS/calsync /usr/local/bin/calsync`

## First-time setup

1. Launch CalendarSync. The Settings window opens automatically on the first run
   (later: click the calendar icon in the menu bar → *Settings…*).
2. **Accounts** tab: paste the Microsoft application (client) ID and your tenant
   (or `common`), then *Sign In…*. Paste the Google client ID and secret, *Sign In…*.
   Both sign-ins open your browser and return to the app through a local redirect.
3. **Calendars** tab: pick the calendar on each side. Your main calendars are fine.
4. **Sync** tab: choose the interval (default 10 min), the window (default 7 days back,
   60 days ahead), and the direction(s).
5. **Content & Privacy** tab: decide per direction what the copies show. A typical setup:
   Microsoft → Google with full details, Google → Microsoft as "Busy" without details.
6. Click **Preview (dry run)** to see what would happen, then **Sync Now**.
7. **Advanced** tab: enable *Launch at login*.

## How it works

Every event you create is an *origin*; the app creates exactly one *copy* of it on the
other side and stamps the copy with a tag (a single-value extended property on Microsoft
Graph, private extended properties on Google). The tag is what makes the sync safe:

- Copies are never treated as origins, so there are no copies of copies and no loops.
- If the local database is lost, copies are recognised by their tags and re-linked
  instead of being duplicated; duplicates left behind by a crash are removed.
- Copies carry no attendees and are written with notifications disabled, so neither
  Exchange nor Google sends invitations or cancellations.

For each pair the app remembers a *fingerprint* of both sides as of the last write.
Comparing fingerprints (not timestamps or ETags, which both services bump for irrelevant
reasons) tells it whether the origin changed, the copy was edited, or both. Edited copies
are written back to the origin for fields that are mirrored verbatim (time always; title,
location, description, free/busy if copied unchanged); other edits are reverted so the
copy keeps matching the origin.

Recurring series are synced instance by instance within the window: Graph's
`calendarView` and Google's `singleEvents=true` expand series for us, so exceptions and
cancelled occurrences need no special handling. Edits to a whole series on the *copy*
side are therefore not possible (each copy is a single event); edit series at the origin.

Deletions: when an origin disappears from the listing the app fetches it by id before
deleting the copy, leaves pairs alone that merely slid out of the window, and refuses to
delete when most synced events vanish at once (wrong calendar selected, API hiccup).
When *you* delete a copy, the default is to re-create it; you can instead choose to
delete the original or to stop syncing that event.

Files: `~/Library/Application Support/CalendarSync/` holds `config.json`, `state.json`
(the pair table) and `calendarsync.log`. OAuth tokens are stored in the login keychain.

## Command line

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
```

## Limitations and known issues

- **Microsoft consent.** Many organisations do not let users consent to calendar
  permissions for apps on their own. If sign-in ends with "Need admin approval", an
  administrator has to grant consent for your app registration once (the setup guide
  explains what to ask for). Exchange **on-premises** mailboxes are not supported
  (Graph is Exchange Online only; EWS would be needed).
- **Google "unverified app" screen.** Your own OAuth client is not verified by Google;
  during sign-in click *Advanced → Go to CalendarSync*. Keep the consent screen
  *published*, otherwise Google expires the sign-in after seven days.
- Series are copied as individual events (see above). Changing a series on the origin
  side works fine; the copies follow instance by instance.
- Time zones: copies are written in UTC and display correctly everywhere, but Outlook
  shows "UTC" as the event's time zone in the details pane.
- The app polls; there are no push notifications (both vendors require a public HTTPS
  endpoint for those). One minute is the shortest interval.
- After rebuilding the app, macOS may ask once whether the new build may use the saved
  tokens in the keychain (ad-hoc signatures change with every build). Click *Always Allow*.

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
