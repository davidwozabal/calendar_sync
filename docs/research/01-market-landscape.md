# Landscape: free two-way Microsoft 365 (Exchange Online) <-> Google Calendar sync on macOS

Research date: 2026-11-04. Every vendor claim below was checked on the vendor's own page (WebFetch) or via the GitHub API unless marked **[unverified]** or **[third-party]**. Quotes are verbatim from the cited page.

Target requirement being evaluated: a **free** tool that syncs an **Exchange Online / Microsoft 365 work calendar** with a **Google Calendar** **two-way**, runs on **macOS**, has a **UI**, and runs **in the background every X minutes**, ideally **locally** (no third-party cloud in the data path).

---

## 1. Headline verdict

**No.** As of 2026-11-04 there is no maintained, free, two-way, Mac-native tool that keeps the event data local. Everything that is free *and* two-way is a hosted SaaS (your tokens and events pass through the vendor's servers) with tight free-tier caps; everything that is local and free on the Mac is either one-way, a 0-star script without a UI, or a mirroring feature inside a calendar app (Fantastical, Notion Calendar) that copies "busy" blocks rather than full events and is not documented as two-way. Details in sections 5 and 6.

---

## 2. Comparison table

Legend: Platform = where the sync logic runs. "Vendor cloud" = your OAuth tokens and event data are processed on the vendor's servers. "Local" = runs on your Mac only.

| Tool | Platform | Two-way | Free tier & limits | Data path | Open source | Notes |
|---|---|---|---|---|---|---|
| **OGCS** (Outlook Google Calendar Sync, phw198) | Windows only (.NET WinForms; "Any version of Windows with .Net Framework 4.5") | Yes ("Outlook <-> Google (two-way/bidirectional sync)") | Fully free, donations optional | Local (Windows PC) | Yes, MPL-2.0, 2,150 stars, pushed 2026-11-03 | No Mac build; issue #159 "MAC version or alternative?" open since 2017; Wine attempt failed (issue #2060, 2025-06). v3 alpha talks to M365 cloud directly ("Outlook Online") but is still a Windows app. |
| **SyncDate** (syncdate.app) | Vendor cloud (web app) | Yes ("Mirror") | Free: 2 accounts, 2 calendars, 1 active sync, 30-day forward range, "Syncs when a calendar changes", no card, no time limit. Copies show as "Busy" by default; privacy/colour/per-calendar rules are "Part of Plus". Plus $119.99/yr, Pro $219.99/yr | Vendor cloud | No | Google/Outlook changes "usually appear ... within a minute". "Some work accounts need administrator approval." |
| **XCalSync** (xcalsync.com) | Vendor cloud | Yes, all plans | **No free tier found.** "All our plans comes with a free trial" (length not stated; /pricing and /faq 404). Essentials $4/mo (2 connections), Pro $8/mo (10) | Vendor cloud (Graph + Google OAuth); stores only IDs/timestamps | No | "every few minutes by default"; can anonymise titles to "Busy"; "no event count limit". |
| **SyncGene** (syncgene.com) | Vendor cloud | Listed ("One-way or bidirectional"), but auto-sync is "*Premium Feature" | Free is near-useless: "Manual Sync for Free account is limited to 1 synchronization per month"; "Automatic sync is limited to 7 days preview"; 7-day auto-sync trial. Premium: up to 5 sources | Vendor cloud | No | Vendor is migrating customers to **CiraHub** (banner: 14-day trial). |
| **CalendarBridge** | Vendor cloud | Multi-directional ("creates or updates a corresponding event on your other calendars") | **No free plan.** Trial "No Credit Card Required" (length not on site; competitor claims 7 days **[third-party]**). Basic $4/mo yearly (2 calendars) or $5 monthly | Vendor cloud | No | "Events typically update in under a minute"; "Sync all details, just 'busy,' or somewhere in between". Supports "Microsoft 365 for Business"; M365 personal/family "cannot be supported". |
| **OneCal** (onecal.io) | Vendor cloud | Yes ("One-way & multi-way") | **No free plan.** "14 days free trial, no credit card required"; after trial "All your calendar syncs stop" and clones are removed. Starter $5/user/mo yearly (2 calendars), Essential $10 (5), Premium $25 (50) | Vendor cloud | No | "Real-time calendar sync"; Google, Outlook, iCloud, CalDAV. On-prem option on request. |
| **Reclaim.ai Lite** | Vendor cloud | Yes ("Reclaim offers full two-way sync") | Lite (free): **1 Calendar Sync, 2 connected calendars**, 1-week scheduling range. Help docs: syncs involving Microsoft limited to **3 weeks ahead on Free** (8 wk Starter, 12 wk Business) and the source must be a "Connected" calendar. Starter $10/mo yearly | Vendor cloud (Graph "least-privilege" scopes) | No | "Full Microsoft 365 support"; Outlook "fully available"; no delegated/shared Outlook calendars; no on-prem Exchange. Privacy modes: Work Commitment / Personal Commitment / Busy. Users self-consent; admins may pre-approve. |
| **Morgen** | Vendor cloud workflow; Mac/Win/Linux apps | **No** (Calendar Propagation is one-way placeholders) | **No free plan.** "14-day free trial. Full access." Individuals $15/mo yearly ($30 monthly) | Vendor cloud | No | Propagation creates "Private Event (from Morgen)" placeholders, runs "once daily at 6:00 pm" for next 14 days (manual run possible). |
| **Clockwise** | - | - | - | - | - | **Shut down**: "Our product will no longer be available starting on March 27, 2026" (team joined Salesforce). |
| **Notion Calendar** (ex-Cron) | Notion cloud-connected app (Mac/Win/web/mobile) | Not documented; auto-block is per source calendar -> target (two rules would be needed) | Free ("Get Notion Calendar for free"). Supports Google, iCloud, "Microsoft Outlook calendars". Auto-block: "Include details" or "Show as busy" | Notion's OAuth app / servers **[processing location not documented]** | No | Closest *free* "mirror" with Outlook + Google in one Mac app, but no interval control, no local guarantee, and M365 tenants may need admin approval. |
| **Fantastical** (free tier) | Native Mac/iOS app; mirroring runs **on device** | **Not documented.** Each rule is one-way; "only a single mirroring rule for a given Source > Destination"; reverse rule not addressed | Free tier exists. Pricing page shows the Calendar Mirroring row with "2 Weeks" (Free column) / "6 Months" (Premium column) - unlabeled; 4.1.17 release note "fixes a bug that prevented Calendar Mirroring from working for non-premium users" | **Local**: "No event information is sent to Flexibits servers or saved outside of your device" (rules sync via Flexibits, calendar names only) | No | Copies start/end/tz/recurrence/free-busy; title defaults to "Blocked Time" (original title optional); location optional; **notes/attendees not listed**. Destination must support custom properties ("CalDAV, Exchange, and Graph"); Google as destination not explicitly documented. "Push sync" is Premium-only, so free tier polls. Premium $6.99/mo / $56.99/yr. |
| **BusyCal** | Native Mac app | No sync/mirror feature | $49.99, 14-day trial | Local | No | Viewer with Google/Exchange/O365/CalDAV accounts side by side. |
| **keeper.sh** (ridafkih) | Hosted (vendor cloud) **or** self-hosted Docker stack | Per connection one-way; "that is two connections" for two-way | Hosted Free: 2 linked accounts, 3 connections, "updates every 30 minutes", 25 API calls/day, **busy blocks only** (no title/description/location; guests never). Pro $5/mo or $45/yr. Self-host: all Pro features, no fee | Hosted = vendor cloud; self-host = your server | **Yes, AGPL-3.0**, 1,436 stars, TypeScript, pushed 2026-11-04 | Self-host needs Docker Compose (web/API/cron/worker/MCP + Postgres + Redis), reverse proxy, and your own Google Cloud + Azure OAuth apps. |
| **Zapier** | Vendor cloud | One-way per Zap | Free: 100 tasks/month, **two-step Zaps only**, 15-min polling, no Filters/Paths | Vendor cloud | No | Triggers for new/updated/cancelled exist on both sides, but mirroring an update or deletion needs a find-event step (multi-step = paid). |
| **IFTTT** | Vendor cloud | One-way | Free: polling "Every hour", 1,000 credits/month | Vendor cloud | No | Microsoft 365 Calendar triggers found: "Any event starts", "New event added" (listed as Pro on connect pages **[unverified]**); no update/delete triggers found. |
| **Make** | Vendor cloud | One-way per scenario (two-way possible with two scenarios + data store) | Free: 1,000 credits/month; comparison table: 2 active scenarios, 15-min minimum interval **[table seen only via search summary; help page confirms 1,000 credits]** | Vendor cloud | No | - |
| **Microsoft Power Automate** | Microsoft cloud (your M365 tenant) | Templates are one-way; community flows exist | Included with M365 licence for **standard connectors only**; Google Calendar connector is **Standard**; 6,000 actions/day per M365 user | Microsoft cloud + Google API | Microsoft templates: no. MShekow flows: MIT | Microsoft "Update Google Calendar events previously created from Office 365" template: 45-day window, event ID stored in description **[third-party summary; template page redirects]**. MShekow NG flow (25 stars) needs **Premium** (HTTP action) and is "no longer actively maintain[ed]"; older free-plan flow "not battle-tested". Work-tenant DLP may block the Google connector. |
| **Google Workspace Calendar Interop** | Google/Microsoft cloud, **admin-only** | No copying | Included with Workspace | - | No | "only busy blocks are visible"; needs "Exchange 2016 or newer, or Exchange Online"; cross-system availability lookup, not sync. |
| **Outlook for Mac + Google account** | Native Mac app (free since March 2023) | No cross-account copy feature | Free app; Exchange work account still needs the org's M365 licence | Google data routed via "Microsoft Cloud" by default (opt-out: "Sync directly with" provider) | No | Microsoft doc only says you can "view and manage your email, calendar, and contacts, all in one place". Claim that Google calendar/contact sync needs an M365 subscription and build 16.15.18070902+ appeared only in a search snippet **[unverified]**. |
| **Apple Calendar (both accounts)** | Native | No copying | Free | Local (Exchange via **EWS**) | No | Side-by-side only. **EWS retirement**: Microsoft "began disabling Exchange Web Services (EWS) by default in Exchange Online" on 2026-10-01; admins can restore it; permanent shutdown 2027-04-01; Apple's Graph-based fix is "a future macOS 27 update" (not shipped). Any Mac tool that reads Exchange through Calendar.app inherits this risk. |
| **Thunderbird (+TbSync/EAS)** | Native | No cross-account sync | Free | Local | Yes (MPL) | "Thunderbird does not yet support Calendar and Address Book functionality with either EWS or Graph" (blog, 2026-09-02); M365 calendar "will likely not be ready by November". TbSync offers EAS/CalDAV providers, no mirroring. |
| **CompanionLink / DejaOffice** | Windows mainly; "CompanionLink for Mac" $49.95 (KB last updated 2017) | Two-way | 14-day trial, no free tier | Local (Mac/PC) or DejaCloud ($99.95/2 yr for O365<->Google) | No | Mac product targets legacy Outlook for Mac 2011/2016; effectively obsolete. |
| **Sync2** (4Team) | Windows ("downloadable PC application", Outlook 2002-2019) | Two-way (one-way optional) | Trial, no free | Local PC | No | iOS companion app states it "DOES NOT SUPPORT MICROSOFT OUTLOOK FOR MAC". |
| **gSyncit** | Windows 7-11, needs Outlook desktop | "ONE and TWO WAY" | Unregistered: one mapping, "auto-sync ... disabled"; $19.99 | Local PC | No | - |
| **AkrutoSync** | Windows PC <-> phones | Two-way | 7-day trial | Local | No | Does not sync Google Calendar at all. |
| **Mac App Store: Unified Calendar Sync** (Paulo Soares) | Native Mac menu bar app (macOS 14.6+) | **No** (aggregates sources into one target calendar) | Free + $6.99 "Full Unlock" (trial for new users; limits not stated) | Local ("Fully local processing with no servers") | No | Sources: "iCloud, Exchange, CalDAV, and subscribed calendars" via Mac accounts; Google not listed. |
| **Mac App Store: Calendar Copilot** (Irving Popovetsky) | iPad app runnable on Apple-silicon Macs ("Not verified for macOS") | Not stated ("Block my calendar") | **$9.99 one-time, no free tier** | On-device | No | Copies "between calendars: iCloud, Google Calendar, Outlook"; sync-frequency slider. |
| **Setapp apps** (BusyCal, Calendars by Readdle, Outlook) | Native | No | Setapp subscription | - | - | No Setapp app found that copies events between accounts. |
| **SyncMate** (Eltima) | Native Mac app | Two-way Mac <-> account | Free edition syncs Contacts & Calendar; Expert $39.95 | Local | No | Syncs the Mac with Google/Outlook/Office 365, not one online account with another; M365 in free edition **[unverified]**. |
| **Hetk** (hetk.io) | Vendor cloud | Yes ("One-way and bi-directional") | **No free plan**; 21-day trial; Personal $15/yr (3 sync pairs) | Vendor cloud | No | Cheapest paid SaaS found. |
| **CalPal** (getcalpal.com) | Vendor cloud | Not stated for events ("only 'Busy' is shown") | Free: 2 connected calendars (Google + Outlook) | Vendor cloud | No | New/unproven; marketing site on pages.dev. |
| **SyncThemCalendars** | Vendor cloud | Two one-way syncs | No free plan, ~$48/yr **[third-party: Capterra]** | Vendor cloud | No | Google-centric; Outlook support unclear. |

### Open-source repos (GitHub API, 2026-11-04)

| Repo | Stars | Lang / licence | Direction | Platform | Auth / setup burden | Status |
|---|---|---|---|---|---|---|
| phw198/OutlookGoogleCalendarSync | 2,150 | C# / MPL-2.0 | Two-way | Windows only | Google OAuth built in | Active (v3.0.6-alpha 2026-11-01; last non-prerelease v2.12.0-beta 2026-01-18) |
| ridafkih/keeper.sh | 1,436 | TypeScript / AGPL-3.0 | One-way per connection (two for two-way) | Self-host Docker stack or hosted | Own Google Cloud + Azure OAuth apps for self-host | Very active (v2.28.11 2026-11-03) |
| aluxnimm/outlookcaldavsynchronizer | 1,096 | C# / AGPL-3.0 | Two-way | Windows Outlook add-in | - | Active (2026-08) but needs Outlook for Windows |
| Dashbrd/CalendarSyncplus | 89 | C# / GPL-3.0 | Two-way (Outlook/EWS <-> Google) | Windows .NET 4.5 | - | Dormant (last push 2022-12-08) |
| gboeing/outlook-to-google-calendar | 73 | Python / MIT | **One-way** O365 -> Google | Any (cron) | Own Azure app (client_id/secret) + Google creds; on change it "delete[s] all events on this Google calendar and then add[s] all" | Maintained (2026-05-26) |
| MShekow/ng-outlook-google-calendar-sync | 25 | Power Automate flow / MIT | Two-way (blocker events) | Microsoft cloud | Needs Power Automate **Premium** | "no longer actively maintain" |
| cutzenfriend/cardAndCalSyncer | 8 | Python / MIT | Bidirectional (vdirsyncer) | Docker + web UI | - | **"Microsoft 365 / Graph is not supported"** - unusable for Exchange Online |
| razbahri/ogmac | 2 | Python / MIT | **One-way** Outlook -> Google | macOS 12+, launchd every 15 min, menu bar app (unsigned) | Own Google OAuth client; EventKit *or* Graph backend; tokens in Keychain | Beta, pushed 2026-05-09 |
| FAgostini-Cloud/exchange2google | 1 | Swift / GPL-3.0 | **One-way** M365 -> Google | macOS 14+, every 15 min, menu bar icon + settings window, compile with swiftc | None (uses Calendar.app accounts for both sides) | Created 2026-09-29; depends on Exchange-in-Calendar.app (EWS risk) |
| Melsson-Technology/mt-calsync-selfhost | 0 | C# / AGPL-3.0 | **Two-way** Google <-> M365, full detail or busy, private stays private | Server stack: ASP.NET Core 10 + MySQL 8, web admin portal, polls ~every 5 min | Delegated OAuth ("Microsoft 365 work or school accounts ... including a one-person business tenant"); personal MS accounts not supported | Created 2026-08-21, pushed 2026-10-14 |
| DigitalVantage/calsync | 0 | JavaScript / MIT | **Two-way**, busy blocks by default (`COPY_TITLES` option), `DIRECTIONS=both` | Node >= 20 / Docker, `INTERVAL_MINUTES=5`, stateless markers | Google OAuth "User Type: Internal" (Workspace only; external clients hit weekly `invalid_grant`) + Entra app registration ("ask an admin to approve" if user consent disabled) | Single commit 2026-08-04 |
| Vinix24/calsync | 0 | Python / MIT | **Two one-way pipes**: Outlook -> Gmail full copy, Gmail -> Outlook "Bezet" busy block | Local, `--loop 5` or launchd, CLI only (Dutch README) | Entra app (delegated `Calendars.ReadWrite`, device-code login; "als je bedrijfstenant admin-consent vereist, heb je je IT-beheerder nodig") + Google desktop OAuth client; "Setup-tijd: ~30-45 min" | Single day 2026-06-14 |
| Way-Neh/CopyMyCalendar | 0 | Python / no licence | One-way work -> Google, strips notes/attendees/links | macOS menu bar, EventKit + AppleScript via Calendar.app | None | 2026-09 |
| chautauqua-it/ianua-calendar, macsiwase/calendar-sync, justin13888/calendar-sync | 0 | JS / TS / Rust | Two-way (claimed) | Scaffolds / libraries | - | Early scaffold or no README |
| sgoertzen/calendarpi, choonchernlim/calsync, itssimon/calendar-sync, nnewman/outlook2gcal | 3-18 | Go/Groovy/Python | One-way Exchange -> Google | Scripts | EWS-based | Stale (2015-2022) |

---

## 3. Per-tool verification notes (sources)

### OGCS
- Repo: https://github.com/phw198/OutlookGoogleCalendarSync - "Completely free", MPL-2.0; GitHub API: 2,150 stars, C#, pushed 2026-11-03. Releases: v3.0.6-alpha 2026-11-01, v3.0.5-alpha 2026-10-11, v2.12.2-alpha 2026-06-15; latest non-prerelease v2.12.0-beta 2026-01-18.
- Site https://www.outlookgooglecalendarsync.com/ : requirements "Any version of Windows with .Net Framework 4.5 installed"; v2 needs Classic Outlook; v3 "Outlook Online" connects directly to M365 cloud; no mention of Mac.
- Mac issues (GitHub search `repo:phw198/OutlookGoogleCalendarSync mac`, 14 hits): #159 "MAC version or alternative?" **open** since 2017-05-13 (12 comments; maintainer's last reply 2025-02-08 points to ICS-feed feature #1893); #1192 "need OGCS for MacOS" closed as duplicate; #448/#474/#187/#881 closed; #2060 "Test OGCS compatibility with Wine" open - opener: "I know that phw198 doesn't plan to build MacOS or Linux versions"; tester 2025-06-25: "unable to get OGCS to work with Wine, even on 32-bit" (Office would not install), fell back to a Windows VM.

### SyncDate
- https://syncdate.app/pricing : Free = 2 accounts, 2 calendars, 1 active sync, 2 calendars per Mirror, 30-day forward range, "Syncs when a calendar changes", "No card required. No time limit."; cannot remove "synced by SYNCDATE"; no conditional rules. Plus $10/mo billed yearly ($119.99), Pro $18.33/mo ($219.99).
- https://syncdate.app/ : "Google and Outlook changes usually appear in the other calendar within a minute"; iCloud/CalDAV "about every 15 minutes"; copies are Busy by default; privacy/colour/same-as-original options "Part of Plus"; "Some work accounts need administrator approval."
- Google Workspace Marketplace listing: "Your original events are not edited"; "one way, or both ways" per arrangement.

### XCalSync
- https://xcalsync.com/ : Essentials $4/mo (2 connections), Pro $8/mo (10); "All our plans comes with a free trial"; "No credit card required"; "There is no event count limit on any plan"; syncs "every few minutes by default"; two-way on every plan; anonymise titles e.g. "Busy"; providers Google (Gmail/Workspace), Microsoft 365, Outlook.com via Graph. /pricing and /faq return 404. **No permanent free tier found** - the premise of a "free tier" could not be verified.

### SyncGene
- https://www.syncgene.com/pricing footnotes: "New Free accounts get a 7-day trial with auto-sync."; "Manual Sync for Free account is limited to 1 synchronization per month."; "Automatic sync is limited to 7 days preview after functionality is enabled."; "Sharing and accepting calendars for Free account is limited to 1 Calendar per account."; Two-Way Sync listed as "Custom pricing, for enterprises"; moving to CiraHub.
- https://www.syncgene.com/sync-google-calendar-with-outlook-365-mac : "SyncGene synchronizes your data automatically*" / "*Premium Feature"; "One-way or bidirectional My Calendar synchronization".

### CalendarBridge
- https://calendarbridge.com/pricing : Basic $4/mo yearly (2 calendars) / $5 monthly; Premium $8 (5); Pro $32 (8); "No credit card required to start your trial"; "Events typically update in under a minute"; "Sync all details, just 'busy,' or somewhere in between."
- https://calendarbridge.com/ : Google, "Microsoft 365 for Business", Microsoft personal, iCloud; "Microsoft 365 personal and family plans do not include an Internet-accessible calendar and cannot be supported."; "Plans start at just $4/mo." Trial length not stated on site.

### OneCal
- https://www.onecal.io/pricing : "All plans include a 14 days free trial, no credit card required."; Starter $5/user/mo annually ($60) 2 calendars; Essential $10 (5); Premium $25 (50); "One-way & multi-way calendar sync"; "Real-time calendar sync".
- https://docs.onecal.io/docs/billing/plans-and-free-trial : "Every new OneCal account starts with a 14 day free trial"; after trial "All your calendar syncs stop and show the status Subscription expired" and clone events are removed.

### Reclaim.ai
- https://reclaim.ai/pricing : Lite free - "1 Calendar Sync", 2 connected calendars, 1-week scheduling range, Outlook Calendar included; Starter $10/mo yearly ($12 monthly); Business $15 ($18).
- https://reclaim.ai/features/calendar-sync : "Reclaim offers full two-way sync"; "Reclaim syncs events in real time"; privacy modes Work Commitment / Personal Commitment / Busy; Google Calendar and Outlook Calendar.
- https://reclaim.ai/integrations/outlook-calendar : "Full Microsoft 365 support"; personal events appear in work Outlook as private "Busy" blocks; users approve permissions themselves; admins can "pre-approve Reclaim for the whole tenant".
- https://help.reclaim.ai/en/articles/9590707-microsoft-outlook-beta-overview : "Reclaim.ai Outlook support is fully available"; "we don't yet have support for delegated or shared Outlook calendars"; hosted/on-prem Exchange unsupported.
- Help centre (article surfaced via search; exact URL not resolved - likely https://help.reclaim.ai/en/articles/3640324): Microsoft-involved syncs reach "3 weeks (Free), 8 weeks (Starter), or 12 weeks (Business or Enterprise)"; source must be a "Connected" calendar **[quoted via search snippet]**.
- https://help.reclaim.ai/en/articles/3600762-calendar-sync-overview : "Currently, Calendar Sync is only supported for calendars connected to a Google Calendar or Microsoft Outlook account."

### Morgen
- https://www.morgen.so/pricing : no free plan; "Start with a 14-day free trial. Full access. No credit card required."; Individuals $15/mo yearly, $30 monthly; apps for Windows, macOS, Linux, mobile, browser.
- https://www.morgen.so/guides/how-to-sync-your-google-and-outlook-calendars : Calendar Propagation is one-way; destination shows "Private Event (from Morgen)"; workflow runs "once daily at 6:00 pm" for the next 14 days; manual "Run".

### Clockwise
- https://www.getclockwise.com/ : "the Clockwise team is joining Salesforce"; "Our product will no longer be available starting on March 27, 2026."

### Notion Calendar
- https://www.notion.com/product/calendar : "Get Notion Calendar for free"; "Auto-block busy slots across all your calendars"; Google, Outlook, iCloud.
- https://www.notion.com/help/create-a-notion-calendar-account : "Notion Calendar is compatible with Google, iCloud, and Microsoft Outlook calendars."
- https://www.notion.com/help/blocking : "block single events or auto-block whole calendars"; right-click -> "Block on calendar" -> "This event" or "All events from {calendar name}"; choose "Include details" or "Show as busy". Processing location (device vs Notion servers) not documented. Outlook support added mid-2026 **[third-party: alternativeto.net news 2026-06]**.

### Fantastical (Flexibits)
- https://flexibits.com/pricing?product=fantastical : Free tier "Always"; Calendar mirroring row ("Mirror events from one calendar to another...") shows "2 Weeks" and "6 Months" in the Free/Premium columns without check-marks; "Push sync" is Premium-only.
- https://flexibits.com/blog/2026/06/double-booked-never-heard-of-it-meet-calendar-mirroring-in-fantastical/ (2026-06-23): "Instant One-Way Sync"; mirror full details or "Busy"; "No event information is sent to Flexibits servers or saved outside of your device."; "live for Mac and iOS, with Windows coming soon".
- https://flexibits.com/fantastical/help/calendar-mirroring : "There can only be a single mirroring rule for a given Source > Destination."; "Mirrored events do not sync across multiple rules."; destination "needs to support custom properties, as is the case for CalDAV, Exchange, and Graph"; "Fantastical always looks 2 weeks in the past and then the amount of time that is set for this option in the future."; title defaults to "Blocked Time"; location optional; events created by other mirroring services (Reclaim, OneCal) are not mirrored. Google not named; notes/attendees not listed among copied fields.
- Release note 4.1.17 (July 2026, via TidBITS/App Store): "fixes a bug that prevented Calendar Mirroring from working for non-premium users" - implies free users are entitled to mirroring.
- App Store (id975937182): Premium $6.99 / $56.99; version 4.2.4 (Oct 23).

### BusyCal
- https://www.busymac.com/busycal/ : "Buy $49.99 USD", "Free 14-Day Trial"; no automatic cross-account copy feature (Calendar Sets only change display).

### keeper.sh
- https://www.keeper.sh/pricing : Free - 2 linked accounts, 3 connections, "updates every 30 minutes", 25 agent/API calls per day; Pro $5/mo or $45/yr; "A connection copies events from one calendar into another"; two calendars matching each other "is two connections".
- https://keeper.sh/ : default copy is a busy block named after the source calendar with no title/description/location/guest list; Pro can enable name/description/location; guest list never copied.
- https://keeper.sh/self-hosting : "open source under AGPL-3.0"; Docker Compose `keeper-standalone` (web, API, cron, worker, MCP, PostgreSQL, Redis); Google and Outlook "require OAuth apps you register under your own Google Cloud and Azure accounts"; "every account on your own instance gets every paid feature".
- GitHub API: ridafkih/keeper.sh - 1,436 stars, TypeScript, AGPL-3.0, created 2025-12-23, pushed 2026-11-04, latest release v2.28.11 (2026-11-03).

### Zapier / IFTTT / Make
- https://zapier.com/pricing : "Free includes 100 tasks/month"; two-step Zaps only; 15-min polling; no Filters/Paths/Formatter.
- https://zapier.com/apps/google-calendar/integrations/microsoft-outlook : Google triggers "New Event", "New or Updated Event", "Event Cancelled"; Outlook triggers "New Calendar Event", "Updated Calendar Event", "Cancelled Calendar Event"; actions include "Update Event"/"Delete Event" on both - but correlating the counterpart event needs a search step (multi-step).
- https://ifttt.com/plans : Free "Polling Applet speed ... Every hour", 1,000 credits/month, "Unlimited Applets". Microsoft 365 Calendar triggers "Any event starts"/"New event added" **[seen on ifttt.com/connect pages via search; marked Pro there]**.
- https://www.make.com/en/help/general/pricing-parameters : "If you are on the Free plan, you have 1000 credits per month". Active-scenario (2) and 15-min interval figures come from the make.com/en/pricing comparison table as summarised by search **[table not extractable directly]**.

### Power Automate
- https://learn.microsoft.com/en-us/connectors/googlecalendar/ : Power Automate class **Standard**; triggers "When an event is added, updated or deleted from a calendar", etc.; throttling 100 calls/60 s, trigger poll every 90 s.
- https://learn.microsoft.com/en-us/power-platform/admin/power-automate-licensing/faqs : "Users with the free plan or one of the Microsoft 365 license plans can only access standard connectors"; "If the flow doesn't use a premium connector, you don't need a Premium license. You can use a Microsoft 365 license."; Microsoft 365 users: 6,000 actions/day.
- https://github.com/MShekow/ng-outlook-google-calendar-sync : "I no longer actively maintain this project"; "requires that you pay for the Power Automate Premium plan because the flow makes HTTP requests using the Premium-only HTTP action". Older https://github.com/MShekow/outlook-google-calendar-sync : "no longer maintained"; "not battle-tested"; attendees field used for correlation; visibility/show-as/time zone not synced.
- Microsoft template "Update Google Calendar events previously created from Office 365" redirects to the templates hub; the 45-day/event-ID-in-description limitation is from search summaries **[third-party]**.

### Google Calendar Interop
- https://knowledge.workspace.google.com/admin/sync/about-calendar-interop : admin task ("Turn on Calendar Interop for a domain"); "For availability, only busy blocks are visible to users."; "Microsoft Exchange 2016 or newer, or Exchange Online (Microsoft 365)". No event copying.

### Outlook for Mac
- Free since 2023-03-06 **[press: AppleInsider, Windows Central]** - "no longer requires a Microsoft 365 subscription or an Office license". An Exchange Online work account still requires the organisation's licence.
- https://support.microsoft.com/en-gb/office/add-a-gmail-account-to-outlook-for-mac-b1079a46-b992-4f43-a41e-61934a033b95 : "You can add a Gmail account to Microsoft Outlook, to view and manage your email, calendar, and contacts, all in one place." Applies to Outlook for Microsoft 365 for Mac / Outlook 2024 for Mac. No cross-account copy feature described.
- https://support.microsoft.com/outlook/add-email-accounts-in-outlook-for-mac-using-microsoft-cloud : Google accounts "now sync[] with Microsoft Cloud" by default; option to "Sync directly with" the provider.
- Search snippet claiming "Calendar and contact sync is available for users on M365 Subscription and needs build 16.15.18070902 or higher" could not be found on the fetched pages **[unverified]**.

### Apple Calendar and the EWS retirement
- MacRumors https://www.macrumors.com/2026/10/01/apple-mail-mac-stop-sync-microsoft-365/ (byline Tim Hardwick; page timestamp shows Friday 2026-10-02 4:34 am PDT, URL dated 10/01): Microsoft "began disabling Exchange Web Services (EWS) by default in Exchange Online"; Mac Mail and Calendar "still rely on" EWS for Microsoft 365 work accounts; "It's still possible for IT administrators to restore access."; permanent shutdown 2027-04-01, "no extensions are currently planned"; Apple is "actively working with Microsoft" to move Mail, Calendar, Contacts, Notes, Reminders to Graph "in a future macOS 27 update" (not in 27.2 beta notes).
- Microsoft https://techcommunity.microsoft.com/blog/exchange/exchange-online-ews-your-time-is-almost-up/4492361 (posted 2026-02-05, updated 2026-10-27): EWSEnabled Null -> False "on (or soon after) Oct 1, 2026"; admins can set EWSEnabled True with an AppID Allow List, or set it back to Null which "re-enables EWS without restrictions until the final deprecation occurs"; "Starting with April 1, 2027, EWS will be fully and permanently disabled"; "there are no changes to EWS in Exchange Server" (on-prem).
- Consequence: any Mac approach that reads the work calendar through Calendar.app/EventKit (exchange2google, ogmac's EventKit backend, CopyMyCalendar, Unified Calendar Sync, Fantastical's legacy Exchange account type) depends on the tenant admin keeping EWS on until April 2027 at the latest; a durable tool must speak **Microsoft Graph**.

### Thunderbird
- https://blog.thunderbird.net/2026/09/thunderbird-desktop-new-protocol-support-microsoft-graph-api/ (2026-09-02): "Thunderbird's current Graph support extends only to email."; "Thunderbird does not yet support Calendar and Address Book functionality with either EWS or Graph."; reply 2026-09-04: M365 calendar support "will likely not be ready by November".
- TbSync (github.com/jobisoft/TbSync, fork fkelbe/TbSync): providers are CalDAV/CardDAV and EAS; no cross-account mirroring.

### Windows-only commercial tools
- Sync2 https://www.sync2.com/ : "a downloadable PC application", Outlook 2002-2019; iOS companion listing (apps.apple.com id1120543559, iOS only, v2.2 2024-10-10): "DOES NOT SUPPORT MICROSOFT OUTLOOK FOR MAC".
- gSyncit https://www.fieldstonsoftware.com/software/gsyncit5/ : Windows 7/8/10/11, Outlook desktop required, $19.99; unregistered: "limited to creating one sync mapping", "auto-sync and syncing deleted items is disabled".
- AkrutoSync https://www.akruto.com/ : "two-way syncing between Outlook on your Windows PC and all your devices"; no Google Calendar; "Free Sync for 7 Days!".
- CompanionLink https://www.companionlink.com/ : "Download 14 Day Free Trial"; KB https://www.companionlink.com/support/kb/How_to_Sync_Outlook_for_Mac_with_Google : "CompanionLink for Mac is $49.95"; DejaCloud Connector $99.95 for two years; "Last updated: 19 September 2017".

### Mac App Store sweep
- Unified Calendar Sync https://apps.apple.com/app/id6757373122 : "Only for Mac", macOS 14.6+, "Free · In-App Purchases" (Full Unlock $6.99), v1.3.3; "syncs events from multiple calendar accounts into a user-selected target calendar"; "iCloud, Exchange, CalDAV, and subscribed calendars"; "Fully local processing with no servers and no tracking". One-way aggregation; Google not listed.
- Calendar Copilot https://apps.apple.com/app/calendar-copilot/id6752505198 : $9.99 one-time; iOS 18.6+/iPadOS; Mac "macOS 15.6 or later and a Mac with Apple M1 chip" ("Designed for iPad. Not verified for macOS"); "Copy events between calendars: iCloud, Google Calendar, Outlook, and more!"; "Block my calendar" strips details; "Desired Sync Frequency" slider; on-device.
- Searches for "exchange google calendar sync", "calendar sync two-way", "CalDAV sync", "iCal Sync" returned no other Mac apps; historic Sync'Em (2009) is defunct; Google's own "Google Calendar Sync" is discontinued (alternativeto lists it as Discontinued, Windows).

### Other SaaS encountered
- Hetk https://hetk-landing.pages.dev/pricing/ (app.hetk.io): "21-day free trial · No credit card required"; Personal $15/yr (3 sync pairs), Professional $50/yr (8); "One-way and bi-directional sync"; Google, Outlook, iCloud, Fastmail, Nextcloud.
- CalPal https://calpal-marketing.pages.dev/pricing/ (getcalpal.com): Free $0 - 2 connected calendars, "Calendar management and sync"; Starter $5/mo (4); "only 'Busy' is shown"; Google and Outlook. New; event two-way not stated.
- SyncThemCalendars: Capterra lists free trial, no free version, $5/mo or $48/yr **[third-party]**.
- SyncMate https://mac.eltima.com/sync-mac.html : "Contacts & Calendar entries are synced for free"; Expert $39.95; syncs the Mac with "Outlook account and Office 365, iCloud storage, Google account" (Mac as hub, not account-to-account).

---

## 4. What "free" actually buys you (free tiers side by side)

| Free option | Two-way? | Horizon | Frequency | Detail copied | Calendars | Where it runs |
|---|---|---|---|---|---|---|
| SyncDate Free | Yes (1 Mirror sync) | 30 days ahead | On change (~1 min) | Busy by default; titles opt-in; privacy options are Plus | 2 calendars / 2 accounts | Vendor cloud |
| Reclaim Lite | Yes (1 Calendar Sync) | 3 weeks ahead when Microsoft involved | Real time | Details or Busy (Work/Personal Commitment) | 2 connected calendars | Vendor cloud |
| keeper.sh hosted Free | Two connections needed (3 allowed) | Not stated | Every 30 min | Busy blocks only (no title/desc/location) | 2 accounts | Vendor cloud |
| keeper.sh self-hosted | Two connections | - | Seconds (webhooks) | Full detail options | Unlimited | Your server (Docker stack + own OAuth apps) |
| Notion Calendar auto-block | Two auto-block rules (undocumented as two-way) | Not stated | Not stated | "Include details" or "Show as busy" | Unlimited accounts | Notion cloud-connected Mac app |
| Fantastical free + Calendar Mirroring | Two one-way rules (reverse rule undocumented) | 2 weeks ahead (Premium: 6 months) | On refresh (push sync is Premium) | Time/recurrence/free-busy + optional title/location; no notes/attendees listed | Any accounts in Fantastical | Local on the Mac |
| CalPal Free | Not stated | - | "Real-time" | Busy only | 2 calendars | Vendor cloud |
| Zapier Free | No (one-way create only in practice) | - | 15 min | Configurable | - | Vendor cloud |
| Power Automate (M365 seeded) | Templates one-way | 45 days (template) | Poll ~90 s | Configurable | - | Microsoft cloud (own tenant) |
| OSS scripts (Vinix24/calsync, DigitalVantage/calsync, MT-CalSync) | Yes | Configurable | 5 min | Full or busy | Unlimited | Local / own server; CLI or web portal; own Entra + Google apps |
| OSS Mac scripts (ogmac, exchange2google, CopyMyCalendar) | **No** | 30 d back / 180 d ahead (exchange2google) | 15 min | Full (exchange2google) or stripped | 1 pair | Local, menu bar |

---

## 5. Verdict: does a free, two-way, Mac-native (local, no third-party cloud) tool exist?

**No - not as a finished product.** Checking each axis:

1. **Free + two-way + Mac-native + local + UI + configurable interval**: nothing found. OGCS is the only mature free two-way desktop tool and it is Windows-only with no Mac plans (open issue since 2017; Wine fails because Office will not install).
2. **Free + two-way + local, no UI**: three 0-star, single-author, mid-2026 GitHub projects (Vinix24/calsync, DigitalVantage/calsync, MT-CalSync) implement Graph <-> Google two-way sync and will run on a Mac, but each requires registering your own Microsoft Entra app (tenant admin consent if user consent is disabled) and a Google OAuth client, has no Mac UI (CLI/Docker/web portal), and has no track record.
3. **Free + local + Mac UI, but one-way**: ogmac (menu bar, launchd 15 min, Graph or EventKit), exchange2google (menu bar, 15 min, EventKit), CopyMyCalendar (menu bar, EventKit). The EventKit ones inherit the EWS retirement problem.
4. **Free + local + Mac-native + two-way-ish via two rules, but not a sync tool**: Fantastical's free tier appears to include Calendar Mirroring with a 2-week window (vendor pricing page shows "2 Weeks" in the Free column; the 4.1.17 fix "for non-premium users" confirms entitlement). It runs on-device and never sends events to Flexibits. Catches: each rule is one-way and a reverse rule is not documented; copied fields are time/recurrence/free-busy plus optional title and location (no notes or attendees); 2-week horizon; polling only on the free tier; Google as *destination* is not explicitly listed (help names CalDAV, Exchange, Graph); the Exchange account must be connected via Graph to survive the EWS shutdown.
5. **Free + two-way + Mac app, but cloud-mediated**: Notion Calendar auto-block (details or busy), Reclaim Lite (1 sync, 3-week horizon), SyncDate Free (1 sync, 30 days, busy by default), keeper.sh Free (busy only, 30 min). All route tokens and events through the vendor; M365 tenants may require admin approval of the vendor's OAuth app.

Microsoft 365 admin consent: every tool that uses Graph (all SaaS, all OSS Graph scripts, Fantastical via Graph) needs either user consent being allowed in the tenant or an admin to approve the app. Tools that read via Calendar.app (EventKit) avoid the OAuth-app question but depend on EWS, which Microsoft began switching off on 2026-10-01 and will remove on 2027-04-01.

## 6. Closest free alternatives and their catches

1. **Fantastical (free tier) Calendar Mirroring** - local, Mac-native, free. Catches: one-way rules (set two rules and test for loops; not documented), 2-week horizon on free, "Blocked Time"/title/location only (no description/attendees), poll-based refresh on free, Google-as-destination undocumented, Exchange must be via Graph. Verify in-app: Settings > Mirroring.
2. **Reclaim.ai Lite** - genuinely two-way, real-time, details-or-busy, Outlook + Google. Catches: cloud; 1 sync and 2 connected calendars; Microsoft-involved syncs only 3 weeks ahead; source must be a "Connected" calendar; no delegated/shared Outlook calendars.
3. **SyncDate Free** - two-way Mirror, change-triggered, no card, no time limit. Catches: cloud; 2 calendars/1 sync; 30-day horizon; Busy by default and privacy/colour options are paid; "synced by SYNCDATE" tag cannot be removed; work tenants may need admin approval.
4. **keeper.sh** - hosted Free: two connections give two-way, every 30 min, but busy blocks only (titles/descriptions are Pro). Self-hosted (AGPL-3.0, 1,436 stars, very active): everything unlocked for free, but it is a Docker stack (Postgres, Redis, reverse proxy) plus your own Google Cloud and Azure OAuth apps - a server, not a Mac app.
5. **Notion Calendar auto-block** - free Mac app, Outlook + Google + iCloud, details or busy. Catches: cloud-connected, no interval control, two-way only by configuring blocks in both directions, admin approval may be needed for M365; one reviewer reported blocking onto a work calendar failing under workplace security settings.
6. **Roll your own from the 0-star OSS** (Vinix24/calsync for per-direction privacy, DigitalVantage/calsync for a stateless marker design, MT-CalSync for a full-detail engine with a circuit breaker): proves the Graph + Google approach is small, but you still need to add a Mac UI, launchd scheduling, Keychain token storage and loop protection - essentially the tool the user is considering building.

## 7. Unverified / open items

- Fantastical: whether Google Calendar is accepted as a mirroring destination, whether a reverse rule is permitted, and the exact Free/Premium labelling of the "2 Weeks / 6 Months" values (pricing page shows them unlabelled).
- Reclaim: the "3 weeks (Free)" horizon and "Connected calendar" rule were read from a help-centre article surfaced by search; the exact article URL was not resolved.
- XCalSync and CalendarBridge trial lengths (not stated on their sites).
- Make Free plan "2 active scenarios / 15-min interval" (comparison table not directly extractable).
- Outlook for Mac: whether Google calendar sync requires an M365 subscription/minimum build (search snippet only).
- Notion Calendar: whether blocks are computed on device or on Notion's servers; whether Outlook blocking works in restricted tenants.
- SyncMate: whether Office 365 calendar sync is included in the free edition.
- CalPal: whether its free "sync" mirrors events two-way or only shows availability.

## 8. Implications for the build decision

- The gap is real but specific: a **Graph + Google Calendar API** two-way engine running locally on the Mac, with a menu bar UI, Keychain-stored tokens, launchd scheduling at a chosen interval, per-direction privacy (full detail vs busy), and loop/duplicate protection via extended properties. Several 0-star repos show the engine is a few hundred to a couple of thousand lines; none ships a usable Mac UI.
- Use Graph, not EWS/EventKit, for the Exchange side (EWS off by default since 2026-10-01, gone 2027-04-01).
- Plan for the Entra app-registration/admin-consent step (delegated `Calendars.ReadWrite`, device-code or loopback redirect) and for Google OAuth client verification (an unverified "External" client in testing mode expires refresh tokens every 7 days; "Internal" is Workspace-only - see DigitalVantage/calsync README).
- If "free + good enough" matters more than "local", Reclaim Lite or SyncDate Free already cover a single two-way pair today; Fantastical free covers the local busy-mirror case within a 2-week window.
