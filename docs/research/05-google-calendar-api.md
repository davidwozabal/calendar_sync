# Google Calendar API v3 — research notes for a two-way sync client

Target: native macOS app in Swift, plain REST over `URLSession`, no Google SDK.
Research date: 2026-11-04. Everything below was read from the live Google docs (developers.google.com / support.google.com / knowledge.workspace.google.com) unless explicitly marked **[community]** (forum / GitHub / third-party, not authoritative) or **[verify]** (not documented; test empirically before relying on it).

Short quotes from the docs are in quotation marks; everything else is paraphrase.

---

## 0. Source index

OAuth / Cloud console
- Installed-app flow: https://developers.google.com/identity/protocols/oauth2/native-app
- OAuth overview, refresh-token expiry, token sizes: https://developers.google.com/identity/protocols/oauth2
- Web-server flow (defines `access_type`, `prompt`, token/refresh/revoke JSON): https://developers.google.com/identity/protocols/oauth2/web-server
- Loopback deprecation (mobile only): https://developers.google.com/identity/protocols/oauth2/resources/loopback-migration
- Configure consent screen (Google Auth platform): https://developers.google.com/workspace/guides/configure-oauth-consent
- Create credentials (Desktop app client): https://developers.google.com/workspace/guides/create-credentials
- Calendar quickstart (enable API / create Desktop client / credentials.json): https://developers.google.com/workspace/calendar/api/quickstart/python
- Audience page (publishing status, test users, 7-day expiry, 100-user cap): https://support.google.com/cloud/answer/15549945
- Data Access page (scope classification labels): https://support.google.com/cloud/answer/15549135
- Manage OAuth clients (secrets, 30-day restore): https://support.google.com/cloud/answer/15549257
- Branding page: https://support.google.com/cloud/answer/10311615
- Unverified apps: https://support.google.com/cloud/answer/7454865
- Verification FAQ: https://support.google.com/cloud/answer/13463817
- When verification is not needed: https://support.google.com/cloud/answer/13464323
- Sensitive-scope verification: https://developers.google.com/identity/protocols/oauth2/production-readiness/sensitive-scope-verification
- Calendar scopes: https://developers.google.com/workspace/calendar/api/auth

Calendar API
- Events resource: https://developers.google.com/workspace/calendar/api/v3/reference/events
- events.list: https://developers.google.com/workspace/calendar/api/v3/reference/events/list
- events.insert: https://developers.google.com/workspace/calendar/api/v3/reference/events/insert
- events.update: https://developers.google.com/workspace/calendar/api/v3/reference/events/update
- events.patch: https://developers.google.com/workspace/calendar/api/v3/reference/events/patch
- events.delete: https://developers.google.com/workspace/calendar/api/v3/reference/events/delete
- events.import: https://developers.google.com/workspace/calendar/api/v3/reference/events/import
- events.instances: https://developers.google.com/workspace/calendar/api/v3/reference/events/instances
- events.move: https://developers.google.com/workspace/calendar/api/v3/reference/events/move
- events.get: https://developers.google.com/workspace/calendar/api/v3/reference/events/get
- calendarList.list: https://developers.google.com/workspace/calendar/api/v3/reference/calendarList/list
- CalendarList resource: https://developers.google.com/workspace/calendar/api/v3/reference/calendarList
- calendars.insert: https://developers.google.com/workspace/calendar/api/v3/reference/calendars/insert
- Colors: https://developers.google.com/workspace/calendar/api/v3/reference/colors
- Sync guide: https://developers.google.com/workspace/calendar/api/guides/sync
- Recurring events guide: https://developers.google.com/workspace/calendar/api/guides/recurringevents
- Extended properties guide: https://developers.google.com/workspace/calendar/api/guides/extended-properties
- Create events guide: https://developers.google.com/workspace/calendar/api/guides/create-events
- Inviting attendees concept: https://developers.google.com/workspace/calendar/api/concepts/inviting-attendees-to-events
- Calendars & events concepts: https://developers.google.com/workspace/calendar/api/concepts/events-calendars
- Event types: https://developers.google.com/workspace/calendar/api/guides/event-types
- Status events (OOO / focus / working location): https://developers.google.com/workspace/calendar/api/guides/working-hours-and-location
- Quota: https://developers.google.com/workspace/calendar/api/guides/quota
- Errors: https://developers.google.com/workspace/calendar/api/guides/errors
- Batch: https://developers.google.com/workspace/calendar/api/guides/batch
- Performance (gzip, `fields`, PATCH, ETags): https://developers.google.com/workspace/calendar/api/guides/performance
- Push notifications: https://developers.google.com/workspace/calendar/api/guides/push
- Calendar usage (anti-spam) limits: https://knowledge.workspace.google.com/admin/calendar/avoid-calendar-use-limits (redirect target of https://support.google.com/a/answer/2905486)
- Global batch endpoint discontinuation: https://developers.googleblog.com/en/discontinuing-support-for-json-rpc-and-global-http-batch-endpoints/
- 2013 "all-following" post: https://developers.googleblog.com/en/changes-to-all-following-behavior-in-google-calendar/
- 2011 "Calendar v3 best practices: recurring events" (official, shows instance ids): https://groups.google.com/g/google-apps-developer-blog/c/tJUGujb1o8I

Community (non-authoritative)
- Desktop client secret required at token endpoint: https://discuss.google.dev/t/google-auth-platform-question-about-desktop-app-client-and-secret/178938 and https://discuss.google.dev/t/is-it-ok-to-put-a-client-secret-in-a-desktop-app/296820
- Sync-token sliding window: https://github.com/a1exalexander/mysticals/pull/155 ; https://groups.google.com/g/google-calendar-api/c/CTJgaiuTu-I/m/mImK1018XvAJ
- HTML descriptions: https://community.zapier.com/troubleshooting-99/google-calendar-event-description-basic-html-text-line-spacing-22008 ; https://bugzilla.mozilla.org/show_bug.cgi?id=1659363
- Description length: https://support.nylas.com/hc/en-us/articles/10571467644957-Event-Description-Limits-in-Google-Calendar-and-Microsoft-Exchange
- Scope tiers (third-party summary): https://docs.unified.to/skills/google-calendar-oauth-app/SKILL.md

---

## 1. OAuth 2.0 for an installed / desktop app (state of the docs in 2026)

### 1.1 One-time setup the user (project owner) must perform in the Google Cloud console

1. Create a Google Cloud project (any name; no billing account needed for the Calendar API's free tier — see §5).
2. Enable the Google Calendar API. The quickstart links directly to `https://console.cloud.google.com/flows/enableapi?apiid=calendar-json.googleapis.com` (quickstart: "In the Google Cloud console, enable the Google Calendar API.").
3. Configure the consent screen, which since 2024/25 lives under **Menu > Google Auth platform** (the old "APIs & Services > OAuth consent screen" page is gone). Sub-pages: **Branding**, **Audience**, **Clients**, **Data Access**, **Verification Center** (configure-oauth-consent; Branding help page). First-time flow (configure-oauth-consent):
   - Google Auth platform > Branding > "Get Started" > App information (app name, user support email) > Audience (user type) > Contact information > agree to the User Data Policy > Create.
   - User type: **Internal** is selectable only for projects inside a Google Cloud Organization (Workspace / Cloud Identity); a plain Gmail account must pick **External** (Audience help: "Projects configured with a user type of External are available to any user with a Google Account"; Internal otherwise yields `org_internal` errors for outsiders).
   - For External: Audience > Test users > "Add users" (your own Google account) — only needed while in *Testing*.
   - Data Access > "Add or remove scopes" > tick the Calendar scopes you request (the console labels each as Non-sensitive / Sensitive / Restricted; see §1.6). Google: "Using an unregistered scope, even if previously verified, will result in the user seeing" the unverified-app screen, so register exactly the scopes you request.
   - "You can't remove the OAuth 2.0 consent screen after you've configured it."
4. Create the OAuth client: **Google Auth platform > Clients > Create Client > Application type: Desktop app**, give it a name ("only shown in the Google Cloud Console"), Create. The console shows the client ID and a client secret; "Your application's client secret will only be shown after you create the client" and "you will only be able to view and download the full client secret once, at the time of its creation" (Manage OAuth clients). Download the JSON (`credentials.json` in the quickstart) — it contains `installed.client_id`, `installed.client_secret`, `installed.auth_uri`, `installed.token_uri`, `installed.redirect_uris` (the quickstart doesn't enumerate the fields; this is the long-standing format). "The console does not require any additional information to create OAuth 2.0 credentials for desktop applications" — i.e. you do **not** register redirect URIs for Desktop clients; loopback is implicit. Deleted clients "can be restored within 30 days".
5. Decide the publishing status (Audience page): **Testing** or **In production** — see §1.7. This is the trap: in Testing every grant dies after 7 days.

### 1.2 The client secret of a Desktop app is not a secret

- native-app: "Desktop apps are public clients and cannot keep secrets confidential." and "it is assumed that these apps cannot keep secrets (they are public clients)."
- oauth2 overview, installed-applications section: the client ID and (in some cases) client secret are things "which you embed in the source code of your application" and "(In this context, the client secret is obviously not treated as a secret.)"
- Manage OAuth clients: public clients "cannot securely store secrets, as they reside on user devices and as such do not use client secrets" — yet the console still generates one for Desktop clients and offers no way to delete the only enabled secret (you may hold "two client secrets at maximum"; a disabled one can be deleted).
- The native-app token tables mark `client_secret` as *Optional* for the code exchange and refresh, with the note "(The `client_secret` is not applicable to requests from clients registered as Android, iOS, or Chrome applications.)".
- **[community, consistent across many 2025–2026 reports]** For *Desktop app* clients the token endpoint in practice rejects a PKCE exchange without the secret: `invalid_request: client_secret is missing` (discuss.google.dev threads 178938, 296820, 390526). Google's own client libraries send it. **Recommendation: embed the client ID + secret in the app, send `client_secret` in both the code exchange and refresh requests, and also use PKCE.** Embedding is explicitly sanctioned by Google's wording above.

### 1.3 Redirect URI: loopback

- native-app: accepted loopback forms are `http://127.0.0.1:port` and `http://[::1]:port`; the app should "start an HTTP listener on a random available port" (any port works; nothing to register). "It is also possible to use `localhost` in place of the loopback IP, but this configuration may cause issues with client firewalls." So `localhost` is allowed, just discouraged; prefer `http://127.0.0.1:<port>`.
- loopback-migration: the loopback flow was deprecated/blocked (2022) only for **Android, Chrome app and iOS** client types; it "will continue to be supported on desktop apps" — the Desktop exemption is explicit.
- "Custom URI schemes are no longer supported due to the risk of app impersonation."
- Google recommends the "Desktop app" application type for "macOS, Linux, and Windows desktop apps".
- Mechanics: open the system browser (`NSWorkspace.shared.open`) on the auth URL; run a tiny HTTP server on 127.0.0.1 bound to an ephemeral port; Google redirects to `http://127.0.0.1:PORT/?code=…&state=…` (or `error=access_denied`); respond with a small HTML page; shut the listener down. The `redirect_uri` sent to the token endpoint must equal the one in the auth request.

### 1.4 PKCE

- Prerequisites section: "Always use PKCE (Proof Key for Code Exchange) when requesting authorization codes." The parameter table nevertheless marks `code_challenge` as "Recommended" (not required). `code_challenge_method` is `S256` (recommended) or `plain`; if `code_challenge` is sent without a method it defaults to `plain`. The verifier is 43–128 characters; `code_challenge` is "the Base64URL (with no padding) encoded SHA256 hash of the code verifier".
- Also send a random `state` and verify it on the callback ("must prevent CSRF").

### 1.5 Endpoints and parameters

Authorization (GET in the browser): `https://accounts.google.com/o/oauth2/v2/auth`
- `client_id` (required), `redirect_uri` (required, loopback as above), `response_type=code` (required), `scope` (required, space-delimited), `code_challenge` + `code_challenge_method=S256`, `state`, `login_hint` (email), optional `access_type=offline`, `prompt=consent` / `select_account`, `include_granted_scopes=true`.
- `access_type`: documented on the web-server page: "Valid parameter values are `online`, which is the default value, and `offline`"; offline makes the server return a refresh token the first time the code is exchanged. The native-app page does not list it and instead states "Note that refresh tokens are always returned for installed applications." Sending `access_type=offline` from a desktop app is harmless and is what most installed-app code does.
- `prompt`: "A space-delimited, case-sensitive list of prompts to present the user." Values `none`, `consent`, `select_account`. "If you don't specify this parameter, the user will be prompted only the first time your project requests access." Use `prompt=consent` to force a fresh consent and a new refresh token ("to ensure a new refresh token is issued"); web-server page: "The `refresh_token` is only returned on the first authorization." Practical pattern: first sign-in: `prompt=consent select_account`; re-auth after `invalid_grant`: same.
- "Incremental authorization is not supported for installed apps or devices." Ask for all scopes at once.

Token exchange (POST `application/x-www-form-urlencoded`): `https://oauth2.googleapis.com/token`
- `grant_type=authorization_code`, `code`, `client_id`, `client_secret` (see §1.2), `redirect_uri`, `code_verifier`.
- Response JSON: `access_token`, `expires_in` (seconds; ~3600), `refresh_token`, `scope`, `token_type` ("Bearer"), and `refresh_token_expires_in` only when the grant is time-limited (e.g. Testing status / time-based access).

Refresh: same URL, `grant_type=refresh_token`, `refresh_token`, `client_id`, `client_secret`. Response has a new `access_token` + `expires_in` (no new refresh token normally). `invalid_grant` ⇒ the refresh token is dead (revoked, expired, 7-day Testing expiry, password change…) ⇒ re-run the browser flow.

Revoke: POST `https://oauth2.googleapis.com/revoke` with `token=<access or refresh token>` (`application/x-www-form-urlencoded`). 200 = success, 400 = error. "Revoking an access token also revokes its corresponding refresh token"; revocation "might take some time" to propagate.

Token size bounds (oauth2 overview): authorization code ≤ 256 bytes, access token ≤ 2048 bytes, refresh token ≤ 512 bytes; sizes may change within those bounds — store them as opaque variable-length strings (Keychain).

### 1.6 Scopes

Calendar scopes and the exact "Meaning" text from the scopes page (all prefixed `https://www.googleapis.com/auth/`):

| Scope | Meaning (docs) |
|---|---|
| `calendar` | "See, edit, share, and permanently delete all the calendars you can access using Google Calendar" (broadest) |
| `calendar.readonly` | "See and download any calendar you can access using your Calendar." |
| `calendar.events` | "View and edit events on all your calendars." |
| `calendar.events.readonly` | View events on all calendars |
| `calendar.events.owned` | "See, create, change, and delete events on Google calendars you own." |
| `calendar.events.owned.readonly` | View events on calendars you own |
| `calendar.app.created` | "Make secondary Google calendars, and see, create, change, and delete events on them." (only calendars the app created) |
| `calendar.calendarlist` | View, add, remove calendars in the user's calendar list |
| `calendar.calendarlist.readonly` | "See the list of Google calendars you're subscribed to." |
| `calendar.calendars` | View/change calendar properties, create secondary calendars |
| `calendar.calendars.readonly` | "See the title, description, default time zone, and other properties of Google calendars you have access to." |
| `calendar.events.freebusy`, `calendar.freebusy` | availability only |
| `calendar.events.public.readonly` | public calendars only |
| `calendar.acls`, `calendar.acls.readonly`, `calendar.settings.readonly`, `calendar.addons.*` | sharing / settings / add-ons |

Which methods accept which scopes (from each method's "Authorization" section):
- `events.list`, `events.get`, `events.instances`: `calendar.readonly`, `calendar`, `calendar.events.readonly`, `calendar.events`, `calendar.app.created`, `calendar.events.freebusy`, `calendar.events.owned`, `calendar.events.owned.readonly`, `calendar.events.public.readonly`.
- `events.insert`, `events.update`, `events.patch`, `events.delete`, `events.import`: `calendar`, `calendar.events`, `calendar.app.created`, `calendar.events.owned`.
- `events.move`: `calendar`, `calendar.events`, `calendar.events.owned` (NOT `calendar.app.created`).
- `calendarList.list`: `calendar.readonly`, `calendar`, `calendar.calendarlist`, `calendar.calendarlist.readonly`.
- `calendars.insert` (create a secondary calendar): `calendar`, `calendar.app.created`, `calendar.calendars`. "The authenticated user for the request is made the data owner of the new calendar."

Sensitivity classification:
- Google does **not** publish a per-scope sensitive/non-sensitive table for Calendar. The scopes page has only "Scope | Meaning" columns, with the generic warning "If your public application uses scopes that permit access to certain user data, it must complete a verification process." The authoritative label is the one shown next to each scope in the console's **Data Access** picker, whose categories are defined as: "Non-Sensitive - These scopes relate to access to specific read-only data.", "Sensitive - Sensitive scopes are scopes that request access to private user data.", "Restricted - Restricted scopes are scopes that request access to highly sensitive user data."
- Google's sensitive-scope page gives as an example of a sensitive scope "reading events stored in Google Calendar", and its justification example uses `https://www.googleapis.com/auth/calendar`. So every scope that reads or writes event data (`calendar`, `calendar.readonly`, `calendar.events*`, `calendar.events.owned*`) is sensitive. **[community]** unified.to's summary: "Every Google Calendar scope is sensitive, not restricted" — no Calendar scope requires the restricted-scope CASA assessment. Whether the narrow `calendar.app.created` / `*.readonly` list/property scopes show as "Non-sensitive" in the picker — **[verify in your console]**; do not rely on it.
- For a personal app, sensitivity only matters for the unverified-app screen and the 100-user cap (§1.7); it does not block functionality.

Recommended minimal combinations for "read the user's primary calendar, write/update/delete in a calendar the user chooses":
1. `calendar.events` + `calendar.calendarlist.readonly` — the simplest working set. `calendar.events` covers list/get/insert/update/patch/delete/import/move on every calendar the user can access (including shared ones); `calendarlist.readonly` lets you show a calendar picker and read `accessRole`/`timeZone`/`primary`.
2. Narrower: `calendar.events.owned` + `calendar.calendarlist.readonly` — same, but only calendars the user *owns* (primary + their own secondaries; not calendars shared to them). Fine if the target is always the user's own calendar.
3. If the app creates its own secondary calendar as the sync target: `calendar.app.created` is sufficient to create it (`calendars.insert`) and to insert/update/patch/delete/import events on it. It is **not** sufficient to read the primary calendar's events — the scope text limits it to calendars the app made — so add `calendar.events.readonly` (or `calendar.events.owned.readonly`) for the read side, and `calendar.calendarlist.readonly` to rediscover the calendar / list calendars. Note `events.move` into/out of an app-created calendar is not possible with `calendar.app.created` alone.
Avoid the full `calendar` scope (it also allows deleting calendars and changing ACLs).

### 1.7 Publishing status: Testing vs In production (the trap)

Audience page (support.google.com/cloud/answer/15549945):
- **Testing**: "only available to users you add to the list of test users", "up to 100 test users listed in the OAuth consent screen". Test users see a tester warning screen. **"Authorizations by a test user will expire seven days from the time of consent."** and if the client got a refresh token "that token will also expire." Only exception: requests limited to `userinfo.email` / `userinfo.profile` / `openid`. The oauth2 overview says the same: a project with an external consent screen "and a publishing status of 'Testing' is issued a refresh token expiring in 7 days".
  ⇒ In Testing your user must re-authorize in the browser every week. Unacceptable for a background sync app.
- **In production**: "A project's publishing status is considered In production after selecting the Publish app button." Any Google account can authorize. There is no dialog you must satisfy beyond clicking Publish; verification is a separate, optional-for-you process. If the app requests sensitive or restricted scopes without verification, Google shows the **unverified-app screen** ("Google hasn't verified this app" — the user clicks through via *Advanced → Go to <app> (unsafe)*; the exact UI text is not in the docs) and applies a user cap: "100 new users in total, after the app presents the unverified app screen"; the cap "applies over the entire lifetime of the project, and it cannot be reset or changed". The 7-day expiry does **not** apply in production; refresh tokens then follow the normal lifecycle (§1.8).
- Verification is not required for personal use: "When verification is not needed" lists "the app is for your personal use" (fewer than 100 users) — "users will be allowed to click through 'unverified app' warning screens during sign-in" — and "Apps in development/testing/staging mode are not subject to verification." Verification FAQ: "unverified apps that are accessing restricted or sensitive scopes have a 100 new-user cap restriction."
- Verification itself (if ever wanted): brand verification (published Branding), per-scope justification, unlisted YouTube demo video, public homepage + privacy policy on the same domain; "can take up to 10 days".

**Procedure for a personal/small-team app:** External user type → add scopes in Data Access → create Desktop client → Audience: click **Publish app** (go to production) *before* first use → accept the unverified-app warning once per user. Do not stay in Testing.

### 1.8 Refresh-token lifecycle (oauth2 overview, "Refresh token expiration")

A refresh token stops working when: "The user revoked your app's access."; "The refresh token has not been used for six months."; "The user changed passwords and the refresh token contains Gmail scopes." (Calendar-only tokens are unaffected by password changes); "The user account exceeded the maximum number of live refresh tokens."; time-based access expired; admin policy `admin_policy_enforced`; Testing status 7-day expiry (above).
- "There is currently a limit of 100 refresh tokens per Google Account per OAuth 2.0 client ID" (the docs now say 100, not 50); when exceeded "creating a new refresh token automatically invalidates the oldest refresh token without warning." A separate larger per-user limit exists across all clients. Practical: persist the refresh token; don't re-run the consent flow on every launch (each `prompt=consent` mints a new token and counts toward the 100).
- Refresh tokens otherwise never expire. Access tokens last `expires_in` seconds (~1 h); refresh proactively ~1 min before expiry; on any 401 `authError` refresh once and retry, and if the refresh returns `invalid_grant`, prompt the user to sign in again (errors guide).

---

## 2. Reading events for sync

### 2.1 Calendars: `GET https://www.googleapis.com/calendar/v3/users/me/calendarList`

- Params: `maxResults` (default 100, max 250), `minAccessRole` (`freeBusyReader` | `reader` | `writer` | `writerWithoutPrivateAccess` | `owner`), `pageToken`, `showDeleted`, `showHidden`, `showOwnOrganizationOnly` (Workspace), `syncToken` (incompatible with `minAccessRole`/`showOwnOrganizationOnly`; `showDeleted`/`showHidden` may not be false; 410 ⇒ full reload).
- CalendarListEntry fields: `id` (calendar id; the primary's id is usually the user's email, but always use `primary: true` to detect it), `summary` (read-only), `summaryOverride`, `description`, `location`, `timeZone`, `dataOwner` (secondary calendars only), `colorId`/`backgroundColor`/`foregroundColor`, `hidden`, `selected`, `accessRole` (read-only), `defaultReminders[]` (`method` email|popup, `minutes` 0–40320), `notificationSettings`, `primary`, `deleted`, `conferenceProperties.allowedConferenceSolutionTypes[]`.
- `accessRole` values: `freeBusyReader` (free/busy only), `reader` ("Provides read access to the calendar." private events appear but details hidden), `writerWithoutPrivateAccess`, `writer` (read+write, private event details visible), `owner` ("Provides manager access to the calendar."). Offer only `writer`/`owner` calendars as sync targets. The built-in Birthdays and Holidays calendars appear with `reader` access and any write returns 403.
- Use `calendarId=primary` as a shortcut for the user's primary calendar in all `calendars/{calendarId}/events…` URLs. Calendar ids contain `@` and `#` — percent-encode path segments (`%40`, `%23`).

### 2.2 `GET /calendar/v3/calendars/{calendarId}/events` — parameters (quotes from events.list)

- `timeMin`: "Lower bound (exclusive) for an event's end time to filter by." RFC3339 "with mandatory time zone offset", "Milliseconds may be provided but are ignored." Must be < `timeMax`.
- `timeMax`: "Upper bound (exclusive) for an event's start time to filter by."
  ⇒ a `[timeMin, timeMax)` query returns every event that *overlaps* the window (end > timeMin and start < timeMax), including multi-week events that started earlier.
- `singleEvents` (default false): "Whether to expand recurring events into instances and only return single one-off events and instances of recurring events, but not the underlying recurring events themselves." With false you get masters (with `recurrence[]`) plus *exceptions* (modified/cancelled instances as separate events with `recurringEventId` + `originalStartTime`); regular, unmodified instances are not returned. Users with only free/busy access get the expanded behaviour automatically (recurring-events guide).
- `showDeleted` (default false): "Whether to include deleted events (with `status` equals "`cancelled`") in the result. Cancelled instances of recurring events (but not the underlying recurring event) will still be included if `showDeleted` and `singleEvents` are both False. If `showDeleted` and `singleEvents` are both True, only single instances of deleted events (but not the underlying recurring events) are returned." ⇒ cancelled exceptions of a live series are returned even with `showDeleted=false` when `singleEvents=false` — a client must handle `status: cancelled` items in *every* listing mode.
- `updatedMin`: "Lower bound for an event's last modification time (as a RFC3339 timestamp) to filter by. When specified, entries deleted since this time will always be included regardless of `showDeleted`." Too old ⇒ `410 updatedMinTooLongAgo` ("The requested minimum modification time lies too far in the past."). The allowed look-back is undocumented; **[community, 2014 thread]** ~20 days historically, sometimes much less; Google staff recommended switching to sync tokens.
- `maxResults`: "By default the value is 250 events. The page size can never be larger than 2500 events." "The number of events in the resulting page may be less than this value, or none at all, even if there are more events matching the query. Incomplete pages can be detected by a non-empty `nextPageToken` field" ⇒ always loop on `nextPageToken`, never on item count.
- `pageToken` / response `nextPageToken`; response `nextSyncToken` is present only on the last page ("Omitted when more pages exist").
- `orderBy`: `startTime` ("only available when querying single events (i.e. the parameter `singleEvents` is True)") or `updated`; default "an unspecified, stable order".
- `syncToken`: see §2.3.
- `iCalUID`: "Use this if you want to search for an event by its iCalendar ID." (returns all events with that UID on this calendar — e.g. master + exceptions).
- `privateExtendedProperty` / `sharedExtendedProperty`: "Extended properties constraint specified as propertyName=value. Matches only private properties. This parameter might be repeated multiple times to return events that match all given constraints." (the reference says repeats are ANDed; the extended-properties *guide* says "You can repeat these fields multiple times and the constraints are OR'ed together" while private vs shared constraints "are AND'ed together" — the two pages contradict each other; **[verify]**, and design so you only ever need a single constraint per query). Format on the wire: `privateExtendedProperty=key%3Dvalue`.
- `eventTypes` (repeatable): `birthday`, `default`, `focusTime`, `fromGmail`, `outOfOffice`, `workingLocation`; "If unset, returns all event types."
- `q`: free-text search (summary, description, location, attendee names/emails, working-location fields).
- `timeZone`: "Time zone used in the response. Optional. The default is the time zone of the calendar." Pass `timeZone=UTC` to get predictable `dateTime` offsets (the event's own `start.timeZone`, when present, is still returned).
- `maxAttendees`, `showHiddenInvitations`, `alwaysIncludeEmail` (deprecated, ignored).
- Response envelope: `kind`, `etag`, `summary`, `description`, `updated`, `timeZone`, `accessRole`, `defaultReminders[]`, `nextPageToken` | `nextSyncToken`, `items[]`.

### 2.3 Sync tokens (sync guide + events.list)

- Full sync: list (optionally bounded by `timeMin` etc.), page through; "the `nextSyncToken` field is present only on the very last page"; store it.
- Incremental: send `syncToken` ⇒ "only entries that have changed since then"; "All events deleted since the previous list request will always be in the result set and it is not allowed to set `showDeleted` to False." Paginate with the same parameters; a new `nextSyncToken` arrives on the last page.
- Forbidden with `syncToken` (400 otherwise): "`iCalUID`, `orderBy`, `privateExtendedProperty`, `q`, `sharedExtendedProperty`, `timeMin`, `timeMax`, `updatedMin`". "All other query parameters should be the same as for the initial synchronization to avoid undefined behavior." (so `singleEvents`, `eventTypes`, `timeZone`, `maxAttendees`, `showDeleted` must match the full sync).
- Invalidation: "If the `syncToken` expires, the server will respond with a 410 GONE response code and the client should clear its storage and perform a full synchronization without any `syncToken`." Reason string `fullSyncRequired`. Tokens can be invalidated "for example by expiration or ACL changes" (sync guide).
- Does the token remember `timeMin`/`timeMax` from the full sync? The docs do not say. Google's own sample does exactly this (full sync with `timeMin` one year back, then `syncToken` only), which only makes sense if the token encodes the window. **[community]** Implementers report the token keeps "its first query's window", that an event which moves out of the window is "dropped if it no longer overlaps range", and that a sliding window therefore needs a periodic fresh full list (mysticals PR #155; 2014 Google Groups thread: "the syncToken approach doesn't allow for a sliding window… we'd have to do a full initial sync again"). Treat the window as frozen at full-sync time and re-anchor regularly.
- Incremental results with `singleEvents=true`: a change to a series master arrives as its (re-sent) instances; with `singleEvents=false` it arrives as the master plus any exceptions. **[community/verify]** for the exact fan-out.

### 2.4 Status semantics you must honour (Events resource, `status`)

- "The list method returns cancelled events only on incremental sync (when syncToken or updatedMin are specified) or if the showDeleted flag is set to true. The get method always returns them."
- "1. Cancelled exceptions of an uncancelled recurring event indicate that this instance should no longer be presented to the user. Clients should store these events for the lifetime of the parent recurring event. Cancelled exceptions are only guaranteed to have values for the id, recurringEventId and originalStartTime fields populated. The other fields might be empty."
- "2. All other cancelled events represent deleted events. Clients should remove their locally synced copies. Such cancelled events will eventually disappear, so do not rely on them being available indefinitely. Deleted events are only guaranteed to have the id field populated."
- Organizer's own deleted events keep their details (so they can be undeleted), but "incremental sync requests with showDeleted set to false will not return these details."
- `events.move` leaves behind on the source calendar "a cancelled event where only the id field is guaranteed to be populated" when the old organizer isn't an attendee.
- Deleted events keep occupying their `id` (hence 409 on re-insert, §4.1). The Calendar UI's trash keeps deletions 30 days; the API tombstone lifetime is undocumented ("eventually disappear").

### 2.5 Recommended read strategy for a rolling window (−7 … +60 days) with reliable deletions

State per synced Google calendar: `syncToken`, `window {start,end}`, `lastFullSyncAt`, and a local table keyed by Google `id` holding `etag`, `updated`, `status`, `recurringEventId`, `originalStartTime`, `iCalUID`, the Exchange mapping and a content hash.

A. **Anchor (full) sync** — run on first use, after any 410, whenever `now − lastFullSyncAt ≥ 24 h` (slides the window), and when the parameter set changes:
```
GET /calendar/v3/calendars/{cal}/events
    ?singleEvents=true&showDeleted=true
    &timeMin=<now-7d RFC3339>&timeMax=<now+60d RFC3339>
    &maxResults=2500&timeZone=UTC
    &fields=nextPageToken,nextSyncToken,items(id,etag,status,updated,created,summary,description,location,start,end,recurringEventId,originalStartTime,iCalUID,sequence,transparency,visibility,colorId,reminders,extendedProperties,eventType,organizer,creator,attendees,htmlLink,locked,privateCopy)
```
Page until `nextPageToken` is absent; store `nextSyncToken`, `window`, `lastFullSyncAt`. Reconcile: upsert everything returned; every local row whose stored instance falls inside the window but which was *not* returned is suspect → `GET …/events/{id}`: 200 with `status: cancelled` or 404/`410 deleted` ⇒ delete locally; 200 confirmed but now outside the window ⇒ keep (it was moved), optionally mirror the move. This diff is the safety net that catches tombstones that have already "disappeared".

B. **Incremental sync** (every poll, e.g. 1–5 min, jittered ±25 % per Google's advice):
```
GET …/events?syncToken=<token>&singleEvents=true&showDeleted=true&maxResults=2500&timeZone=UTC&fields=…
```
(no `timeMin`/`timeMax`/`orderBy`/`q`/`updatedMin`/extended-property filters). For each item: `status == cancelled` ⇒ delete the local copy (for instances, keep a tombstone keyed by `recurringEventId + originalStartTime` as the docs ask); otherwise upsert and diff by `etag`/`updated`. Store the final `nextSyncToken`. On `410 fullSyncRequired` ⇒ drop the token, run A. On 400 ⇒ you changed parameters; run A.

Why `singleEvents=true`: you never expand RRULEs yourself (Google does the time-zone/DST math), single-instance deletions and moves show up as cancelled/modified instances with `recurringEventId`/`originalStartTime`, and the window bounds the fan-out of long series. When you need the master (e.g. to mirror the series rule to Exchange), fetch it once with `GET …/events/{recurringEventId}`.

Alternative C (if you prefer not to use sync tokens): poll with `updatedMin=<lastPoll − 5 min>&timeMin&timeMax&singleEvents=true&showDeleted=true` (this combination is allowed). Deleted entries are always included with `updatedMin`, but it relies on `updated` moving (reminder-only changes don't bump it) and 410 `updatedMinTooLongAgo` appears after an undocumented look-back, so A is still required as the backstop.

Deletions you can rely on: (1) incremental sync "will always" include deletions as `cancelled` items; (2) the periodic A-diff catches expired tombstones and anything missed; (3) never treat "missing from a windowed listing" as deleted without the `events.get` confirmation above, because the event may simply have moved outside the window.

For the copies *your app* writes to Google (Exchange → Google direction) you don't need listing at all: look each copy up directly by its deterministic `id` (`events.get`) or by `iCalUID`/`privateExtendedProperty` (full-sync mode only; those filters are incompatible with `syncToken`) — see §4.6.

---

## 3. Event JSON model (Events resource)

Required on insert/update: `start`, `end`. Everything else optional.

- `id` — "Opaque identifier of the event. When creating new single or recurring events, you can specify their IDs. Provided IDs must follow these rules: characters allowed in the ID are those used in base32hex encoding, i.e. lowercase letters a-v and digits 0-9… the length of the ID must be between 5 and 1024 characters… the ID must be unique per calendar. Due to the globally distributed nature of the system, we cannot guarantee that ID collisions will be detected at event creation time. To minimize the risk of collisions we recommend using an established UUID algorithm such as one described in RFC4122. If you do not specify an ID, it will be automatically generated by the server." "only one of [`id`, `iCalUID`] should be supplied at event creation time." Note a lowercase hex string (0-9a-f) is valid base32hex, so a SHA-256 hex digest (64 chars) of your source key is a legal, deterministic id. Create-events guide: supplying your own id "enables you to keep entities in your local database in sync" and avoids duplicates when the request fails after the backend executed it (retry the same insert ⇒ 409, see §4.1).
- `iCalUID` — "Event unique identifier as defined in RFC5545. It is used to uniquely identify events accross calendaring systems and must be supplied when importing events via the import method." All instances of a series share one `iCalUID`; look up by `events.list?iCalUID=`. One `iCalUID` can exist on several calendars (organizer's copy + each attendee's copy + any imported copies) — within one calendar it identifies the series (master + exceptions).
- `status` — `confirmed` (default), `tentative`, `cancelled` (deleted) — semantics in §2.4. Writable (you can cancel an instance by PUTting `status: cancelled`).
- `summary` — title; no documented length limit.
- `description` — "Description of the event. Can contain HTML. Optional." No documented length limit; **[community]** ≈ 8 192 characters (Nylas; eM Client forum saw 8 148/8 246). Google's UI renders a limited subset (bold/italic/underline/links/lists) and **[community]** rewrites markup on save (Zapier thread: "GCal is now applying additional styling/formatting to the HTML by default", literal newlines plus `<br>` produce double spacing). Do not expect byte-identical round-trips.
- `location` — free text.
- `start` / `end` — objects `{date}` (all-day, `yyyy-mm-dd`) or `{dateTime, timeZone}`. `end` is exclusive: for an all-day event ending on the 3rd, `end.date` = the 4th. `dateTime` is RFC3339 and "requires an offset unless `timeZone` is given". `timeZone`: "(Formatted as an IANA Time Zone Database name, e.g. "Europe/Zurich".) For recurring events this field is required and specifies the time zone in which the recurrence is expanded. For single events this field is optional and indicates a custom time zone for the event start/end." Missing it on a recurring insert yields 400 "Missing time zone definition for start time" **[community]**. For non-recurring events created by other clients `start.timeZone` is often absent — fall back to the offset in `dateTime` or the calendar's `timeZone`. `endTimeUnspecified` boolean exists (end still supplied).
- `recurrence[]` — "List of RRULE, EXRULE, RDATE and EXDATE lines for a recurring event, as specified in RFC5545. Note that DTSTART and DTEND lines are not allowed in this field… This field is omitted for single events or instances of recurring events." Example `"RRULE:FREQ=WEEKLY;UNTIL=20110701T170000Z"`.
- `recurringEventId` — parent id, immutable. `originalStartTime` — "the time at which this event would start according to the recurrence data… It uniquely identifies the instance within the recurring event series even if the instance was moved… Immutable." Instance ids: **[official but 2011 example, not a documented contract]** `7n6f7a9g8a483r95t8en23rfs4_20111212T090000Z` = `{masterId}_{originalStart in UTC basic format}`; for all-day series the suffix is the date `yyyymmdd` **[community]**. Prefer reading ids from `events.instances` (optionally with `originalStart=`) over constructing them.
- `transparency` — `opaque` (default, busy) | `transparent` (free).
- `visibility` — `default` | `public` | `private` | `confidential` (legacy). For series: a more restrictive value set on an instance applies to all instances; a less restrictive one on an instance is ignored — loosen on the master.
- `sequence` — iCalendar sequence number, integer, writable.
- `attendees[]` — `email` (required when adding; RFC 5322), `displayName`, `optional` (default false), `responseStatus` (`needsAction` recommended for new events | `declined` | `tentative` | `accepted`), `comment`, `additionalGuests` (default 0), `resource` (settable only when first added), read-only `organizer`, `self`, `id`, `asyncOperation`. Warnings: creating with a response other than `needsAction` may reset some guests to `needsAction`; "if more than 200 guests are invited to the event, response status is not propagated to the guests." Organizers cannot change other attendees' responses. `attendeesOmitted` boolean. Adding attendees creates copies on their calendars and — depending on `sendUpdates` — sends emails (§4.1).
- `organizer` / `creator` — `{id,email,displayName,self}`; organizer is "Read-only, except when importing an event"; change it with `events.move`.
- `guestsCanInviteOthers` (default true), `guestsCanModify` (default false), `guestsCanSeeOtherGuests` (default true), `anyoneCanAddSelf` (deprecated).
- `reminders` — `useDefault` bool; `overrides[]` "up to 5" with `method` (`email` | `popup`, required) and `minutes` (0–40320 = 4 weeks, required). "Updating event reminders will not cause [`updated`] to change."
- `colorId` — event colour id from `GET /calendar/v3/colors` (`event` map; the current palette has ids "1"–"11", calendars "1"–"24" — the docs don't state the count; fetch the palette). New in 2026: `eventLabelId` + request param `eventLabelVersion=1` (then `colorId` is ignored); leave `eventLabelVersion` at the default 0 and keep using `colorId`.
- `extendedProperties.private` / `.shared` — string maps. "Properties that are private to the copy of the event that appears on this calendar." / "Properties that are shared between copies of the event on other attendees' calendars." Limits (guide): "The maximum size of a property's key is 44 characters, and properties with longer keys will be silently dropped." "The maximum size of a property's value is 1024 characters, and properties with longer values will be silently truncated." "An event can have up to 300 properties totaling up to 32kB in size (keys size + value size). These 300 properties include shared and private properties, across all 'copies' of the event." Shared properties on a non-organizer copy ⇒ `403 forbiddenForNonOrganizer` ("Shared properties can only be changed by the organizer of the event."). Private properties are per calendar copy, *not* per client: any API client with access to that calendar sees them; they're not displayed in the Calendar UI. Delete one by patching it to `null`. They are writable via `import` too (listed among import's optional properties).
- `source` — `{url (http/https), title}`; "Only the creator can see or modify it."
- `eventType` — `default`, `birthday`, `focusTime`, `fromGmail` ("cannot be created"), `outOfOffice`, `workingLocation`. "This cannot be modified after the event is created." Rules (event-types + status-events guides): status events "are only available on primary calendars, and to some Google Calendar users" (Workspace); "Secondary calendars can't have status events."; focus time and out-of-office "cannot be all-day events" and need `transparency: opaque` + their `*Properties`; working location needs `visibility: public`, `transparency: transparent`, timed or exactly-one-day all-day, not creatable via batch; `birthday` events: all-day, yearly, only `colorId`/`summary`/`reminders`/`birthdayProperties` settable, imports turn into `default`; `fromGmail`: only `colorId`, `reminders`, `visibility`, `transparency`, `status`, `attendees`, extended properties updatable. Only `default` events can be moved or imported. ⇒ When mirroring Exchange OOF/busy blocks into a user-chosen calendar, write `eventType: default` (set `transparency` as needed); `outOfOffice` only works on the primary calendar of a Workspace user.
- `outOfOfficeProperties {autoDeclineMode: declineNone|declineAllConflictingInvitations|declineOnlyNewConflictingInvitations, declineMessage}`, `focusTimeProperties {autoDeclineMode, declineMessage, chatStatus: available|doNotDisturb}`, `workingLocationProperties {type: homeOffice|officeLocation|customLocation, homeOffice:{}, customLocation.label, officeLocation.{buildingId,floorId,floorSectionId,deskId,label}}`, `birthdayProperties {contact (read-only people/c…), type, customTypeName}`.
- `conferenceData` — writable only when the request carries `conferenceDataVersion=1` (default 0 ignores it; "set `conferenceDataVersion=1` on all modification requests to persist conference changes"). Create a Meet with `createRequest {requestId (client-generated, repeats ignored), conferenceSolutionKey.type: "hangoutsMeet", status.statusCode (read-only: pending|success|failure)}`; result appears asynchronously. The create-events guide says "you can copy the entire `conferenceData` from one event to another", but the resource page now warns: "Reusing Google Meet conference data across different events can cause access issues and expose meeting details to unintended users. To help ensure meeting privacy, always generate a unique conference for each event by using the createRequest field." For a sync of Exchange/Teams meetings, put the join URL in `location`/`description` instead of fabricating `conferenceData`. Field limits: `accessCode`/`meetingCode`/`passcode`/`password`/`pin` ≤128 chars, `label` ≤512, `uri` ≤1300, `notes` ≤2048; `entryPoints` 0–1 `video`, 0..n `phone`, 0–1 `sip`, 0–1 `more`. `hangoutLink` is read-only.
- `attachments[]` — "Up to 25 per event"; writes require `supportsAttachments=true`; `fileUrl` required (Drive `alternateLink` format), `title`, `mimeType`, `iconLink` (custom only), `fileId` (read-only). The guide warns: "If you do not perform a sync first, you may inadvertently remove existing attachments" (arrays are replaced wholesale).
- `locked` — read-only; when true "no changes can be made to the main event fields "summary", "description", "location", "start", "end" or "recurrence"".
- `privateCopy` — "If set to True, Event propagation is disabled… Immutable. The default is False."
- `etag`, `htmlLink`, `created`, `updated` ("Last modification time of the main event data"), `kind: calendar#event`, `hangoutLink`, `gadget` (deprecated) — read-only.

---

## 4. Writing

All write methods: `calendar`, `calendar.events`, `calendar.app.created`, `calendar.events.owned` scopes. Common query params: `sendUpdates`, `conferenceDataVersion` (0|1), `supportsAttachments` (bool), `maxAttendees`, `eventLabelVersion` (0|1), `sendNotifications` (deprecated — "Please use `sendUpdates` instead").

`sendUpdates` (insert/update/patch/delete/move): "`all`: Notifications are sent to all guests."; "`externalOnly`: Notifications are sent to non-Google Calendar guests only."; "`none`: No notifications are sent." Create-events guide: emails go out only "If `sendUpdates` is set to `all` or `externalOnly`". The insert page carries this warning under `none`: "Using the value `none` can have significant adverse effects, including events not syncing to external calendars or events being lost altogether for some users. For calendar migration tasks, consider using the events.import method instead." — that warning concerns events *with attendees* on other people's calendars; for attendee-less copies `sendUpdates=none` is exactly right. Always pass it explicitly.

### 4.1 `POST …/calendars/{calendarId}/events` (insert)
Body: full Event; `start`+`end` required. Response: the created Event (with server `id`/`etag`/`htmlLink`). Use `?sendUpdates=none` (and `supportsAttachments=true` only if you send attachments). With a client-supplied `id` a retry after a network failure gets `409 duplicate` "The requested identifier already exists." — errors guide: "Generate a new ID to create a new instance, or use the update method on the existing one." Because deleted events keep their id, re-inserting an id you previously deleted also yields 409; recover with `GET …/events/{id}` and then `PUT` the full body with `status: "confirmed"` (un-cancels it).

### 4.2 `PUT …/events/{eventId}` (update)
"This method does not support patch semantics and always updates the entire event resource." Omitted writable fields are reset/cleared (the page documents it explicitly for `eventLabelId`; it is the general PUT behaviour). Recommended flow: `GET` → modify → `PUT` with header `If-Match: <etag>`; on `412 conditionNotMet` ("Precondition Failed") re-GET and reapply. The patch page notes "each patch request consumes three quota units; prefer using a `get` followed by an `update`" — so GET+PUT (2 units) beats PATCH (3 units).

### 4.3 `PATCH …/events/{eventId}` (patch)
"The field values you specify replace the existing values. Fields that you don't specify in the request remain unchanged." "Array fields, if specified, overwrite the existing arrays; this discards any previous array elements." (so send the complete `attendees[]`, `recurrence[]`, `reminders.overrides[]`, `attachments[]`). Clear a scalar/map entry by sending `null` (performance guide: "To delete a field, set it to `null`"; extended-properties guide uses `"petsAllowed": null`). Maps (`extendedProperties.private`) are merged key-by-key. `URLSession` supports `httpMethod = "PATCH"`; if a proxy blocks it use `POST` + `X-HTTP-Method-Override: PATCH`.

### 4.4 `DELETE …/events/{eventId}` (delete)
Empty 2xx body; `?sendUpdates=none`. Deleting a recurring master deletes the series; deleting an instance id turns that occurrence into a cancelled exception. Deleting an already-deleted event ⇒ `410 deleted` ("Resource has been deleted") — treat as success. 404 ⇒ treat as already gone (after one retry).

### 4.5 `POST …/events/import` (import)
"This operation is used to add a private copy of an existing event to a calendar. Only events with an `eventType` of `default` may be imported." Required body: `iCalUID`, `start`, `end` (no `id` is accepted — `id` is not among import's properties). Optional: `summary`, `description`, `location`, `recurrence[]`, `originalStartTime`, `organizer` (writable *only* on import), `attendees[]`, `status`, `transparency`, `visibility`, `sequence`, `reminders`, `colorId`, `source`, `extendedProperties.private/shared`, `conferenceData` (`conferenceDataVersion=1` "enables support for copying of ConferenceData"), `attachments[]` (`supportsAttachments`), guest permissions, `focusTimeProperties`/`outOfOfficeProperties` (dropped — type becomes default). Semantics (inviting-attendees concept): "With this method, the attendee can see the event in their calendar, but doesn't receive an invitation email from Calendar." This is why migration tools prefer import: you can carry the original organizer and attendee list with their `responseStatus` without Google emailing anyone or fanning out invitations. Recurrence *is* supported (`recurrence[]` is listed). Importing exceptions: supply the same `iCalUID` plus `originalStartTime` for the exception **[verify — undocumented, mirrors RECURRENCE-ID semantics]**. Repeating an import with the same `iCalUID` on the same calendar updates the existing copy rather than duplicating **[verify]**. Downsides: no client-chosen `id`; you must look copies up via `events.list?iCalUID=`; `fromGmail`/status types can't be imported.

### 4.6 Tagging copies and looking them up (recommended design)
1. Deterministic id: `id = hex(SHA-256("<exchangeAccount>|<exchangeItemId or UID>"))` (64 lowercase hex chars — legal base32hex). Then existence/lookup is one `events.get`; a crash between insert and local commit is healed by the 409 path in §4.1.
2. Also stamp `extendedProperties.private`: e.g. `{"xsync.src":"exchange","xsync.id":"<exchange id>","xsync.ck":"<changeKey>","xsync.v":"1"}` (keys ≤44 chars, values ≤1024). This lets you (a) recognise your copies in every listing without a local DB (`items[].extendedProperties.private["xsync.src"]`), (b) find orphans with `events.list?privateExtendedProperty=xsync.src%3Dexchange&singleEvents=false&showDeleted=true&maxResults=2500` (full-sync mode only; not combinable with `syncToken`), and (c) carry the Exchange change key for cheap change detection. Private properties survive in the copy on that calendar only; other apps with calendar access can see them; users can't.
3. Optionally set `iCalUID` to the Exchange UID when using `import` (or when inserting without a custom `id`) so `events.list?iCalUID=` works too, and so a later `.ics` round trip de-duplicates.
4. Set `source.url`/`source.title` to a deep link into Outlook/OWA (visible only to the creator — i.e. the signed-in user).

### 4.7 Recurring events

- Create a series: insert with `recurrence: ["RRULE:…", "EXDATE;TZID=Europe/Vienna:20260115T090000", …]` and `start/end.timeZone` set; `start`/`end` describe the first instance.
- `GET …/events/{masterId}/instances` — params `maxResults` (250/2500), `pageToken`, `originalStart` ("The original start time of the instance in the result"), `showDeleted` ("Cancelled instances of recurring events will still be included if `singleEvents` is False"), `timeMin` (inclusive lower bound on end), `timeMax` (exclusive upper bound on start), `timeZone`. Response is an events collection (`items[]`, `nextPageToken`).
- Modify a single instance (recurring-events guide): retrieve the instance (via `instances`) and `PUT` it to `…/events/{instanceId}` — it becomes an exception, keeping `recurringEventId`/`originalStartTime`. Cancel one instance: `PUT` with `status: "cancelled"` (or `DELETE …/events/{instanceId}`). The guide warns that modifying instances one by one for "all" or "this and following" changes "creates many exceptions, slows access, and sends a high number of change notifications".
- Create a series *with* exceptions in one go (Exchange → Google): insert the master (your `id`), then for each Exchange exception compute the instance id (`{masterId}_{originalStartUTC yyyymmddThhmmssZ}`, or `_{yyyymmdd}` for all-day) **[undocumented format]** or fetch it via `instances?originalStart=…`, and `PUT`/`PATCH` the changed fields (or `status: cancelled` for deleted occurrences). Alternatively encode deleted occurrences as `EXDATE` lines in the master's `recurrence[]` and only PATCH the modified ones. Expect 1 + n requests; batch them (§5.3).
- "This and following": Google has no API verb for it. The UI (and the 2013 blog post) models it as a split: the original series is truncated (RRULE `UNTIL` before the split point) and a new recurring event with a *new id* (and new `iCalUID` **[community]**) is created for the remainder; "API clients will still see a separate recurring event after each 'all-following' change." Mirror Exchange "this and following" the same way: PATCH the old master's `recurrence` with `UNTIL`, insert a new master. In the reverse direction, a sync client sees: master A changes (new UNTIL) + brand-new master B + cancelled instances of A after the cut (with `singleEvents=true`).
- Changing the master's time/recurrence may make Google regenerate instance ids; keep `recurringEventId + originalStartTime` as the stable key for instance matching, not the instance id **[community]**.
- Timezone: instance `start`/`end`/`originalStartTime` are expressed in the response `timeZone` (calendar's, or the `timeZone` param) with `timeZone` names echoed from the master.

### 4.8 `POST …/events/{eventId}/move?destination={calendarId}`
Changes the organizer calendar; `sendUpdates` applies; "Only `default` events can be moved" (not birthday/focusTime/fromGmail/outOfOffice/workingLocation); source calendar keeps a cancelled stub (§2.4). Not available with `calendar.app.created`.

---

## 5. Quotas, errors, backoff, batching, anti-spam

### 5.1 Quota (quota guide, as of 2026)
- "Per minute per project": 10,000 requests. "Per minute per user per project": 600 requests. "Per day per project": 1,000,000 requests — a *threshold* "within a 24-hour period before charges apply"; "You can't request an increase for this daily threshold limit."
- "As of May 1, 2026, the usage limits for this API were updated." Projects that used the API "between November 2025 and April 2026" "continue with their previously set usage quotas"; "Cloud projects created on or after May 1, 2026 are subject to the new API quotas." "Exceeding the quota request limits is planned to incur charges to your Google Cloud billing account later in 2026" with "at least 90 days' notice". (So a new project may eventually need a billing account to exceed 1 M calls/day — irrelevant for a single-user client.)
- Quotas are sliding-window per minute; a burst is rate-limited in the following window. Exceeding returns "`403 usageLimits`" or "`429 usageLimits`".
- `quotaUser` query parameter / `x-goog-quota-user` header attributes usage to a user (mainly for service accounts).
- Each PATCH costs 3 quota units (patch page); other calls 1. Batched calls count individually.
- Advice: daily jobs at a random per-client time; "If you need to perform an operation on a regular basis, vary the interval ±25%."

### 5.2 Errors (errors guide) and handling
| HTTP | reason | action |
|---|---|---|
| 400 | e.g. `timeRangeEmpty`, `invalid`, parameter mismatch with `syncToken` | permanent; fix the request |
| 401 | `authError` "Invalid Credentials" | refresh access token; if refresh fails, re-authorize |
| 403 | `usageLimits`/`rateLimitExceeded` "Rate Limit Exceeded" | exponential backoff |
| 403 | `userRateLimitExceeded` | backoff; raise per-user quota |
| 403 | `quotaExceeded` "Calendar usage limits exceeded." | anti-spam throttle (§5.4); stop writes, wait (hours–days) |
| 403 | `forbiddenForNonOrganizer` | don't send `extendedProperties.shared` on attendee copies; use patch |
| 404 | `notFound` | backoff/retry once (eventual consistency), then treat as gone |
| 409 | `duplicate` "The requested identifier already exists." | GET + update (§4.1) |
| 409 | `conflict` (batch) | retry remaining batch items individually |
| 410 | `fullSyncRequired` "Sync token is no longer valid, a full sync is required." | clear token, full sync |
| 410 | `updatedMinTooLongAgo` | full sync |
| 410 | `deleted` "Resource has been deleted" | nothing to do |
| 412 | `conditionNotMet` "Precondition Failed" (If-Match) | re-GET, reapply |
| 429 | `rateLimitExceeded` | exponential backoff |
| 500/503 | `backendError` | exponential backoff |

Backoff (quota guide): wait `min((2^n) + random_number_milliseconds, maximum_backoff)` with `random_number_milliseconds ≤ 1000` recomputed each retry and `maximum_backoff` "typically 32 or 64 seconds"; give up after ~5–7 attempts. Honour `Retry-After` if present.

### 5.3 Batch requests
- Endpoint: `POST https://www.googleapis.com/batch/calendar/v3` (the docs: "The default path is `/batch/api_name/api_version`", read `batchPath` from the discovery document). Body `multipart/mixed; boundary=…`; each part starts with `Content-Type: application/http` and contains a full inner request using a *relative* path (`PATCH /calendar/v3/calendars/primary/events/abc?sendUpdates=none`), own headers and JSON body. Response is `multipart/mixed` in request order; inner statuses are independent.
- Limit: the current page says "You're limited to 1000 calls in a single batch request." (older versions of this page said 50; stay well below — e.g. ≤50 — since every inner call still counts against the per-minute quota: "counts toward your usage limit as n requests, not as one request", and the server "might perform your calls in any order").
- The *global* endpoint `https://www.googleapis.com/batch` was discontinued on Aug 12, 2020; "Non-Global HTTP Batch endpoints that include the API name in the URI will continue to be supported." — so `/batch/calendar/v3` is fine.
- Working-location events can't be created/updated via batch.

### 5.4 Anti-spam "Calendar usage limits" (Workspace admin KB)
Thresholds "in a short period": "10,000 invites" to external people ⇒ external invitations throttled ("Possibly a month" to recover); "more than 100,000 events" ⇒ event creation reduced and editing may be blocked (months); "about 2,000 emails to external guests"; "Do not create more than 60 calendars in a short period."; "750 shares". Stricter, unpublished limits for trial/new/legacy-free/Education Fundamentals accounts. The API surfaces this as `403 quotaExceeded "Calendar usage limits exceeded."`. For a personal sync the risk comes almost entirely from **attendees**: every event with guests is an invitation. Mitigation: write attendee-less copies (store the Exchange attendee list in the description or `extendedProperties.private`), always `sendUpdates=none`, or use `events.import` (private copies, no emails), and throttle initial backfills (e.g. ≤ a few hundred events/minute).

### 5.5 Transport details for URLSession
- Google sends gzip only if `Accept-Encoding: gzip` *and* the `User-Agent` contains `gzip` (performance guide: "modify your user agent to contain the string `gzip`") — set `User-Agent: <app>/<ver> (gzip)`; URLSession decompresses transparently.
- Use `fields=` partial responses (`a/b`, `items(id,updated)`, `*` wildcards; invalid selector ⇒ 400) to shrink listings.
- `If-Match: <etag>` on PUT/PATCH for optimistic concurrency; `If-Match: *` to force.

---

## 6. Push notifications (watch channels)
`events.watch` requires an HTTPS receiving URL with a valid (non-self-signed) certificate; notifications are POSTs with no body (headers `X-Goog-Resource-State: sync|exists|not_exists`, channel/resource ids) telling you to run an incremental sync; channels expire and must be re-created with a new id; one channel per calendar for events. A desktop app behind NAT has no such endpoint ⇒ **poll** (jittered incremental sync, §2.5). Google's quota page itself notes polling is the expensive alternative.

---

## 7. Gotchas checklist for a sync client

1. **Testing status = 7-day refresh tokens.** Publish to production (unverified is fine for personal use; one-time scary screen).
2. **Desktop client secret** is required by the token endpoint in practice; it's "obviously not treated as a secret" — embed it; still use PKCE + state.
3. **`timeMin` filters on end, `timeMax` on start** (both exclusive) — window queries return overlapping events, including ones that started before the window.
4. **`singleEvents` and `showDeleted` interplay**: cancelled exceptions are returned even with `showDeleted=false` when `singleEvents=false`; `syncToken` forbids `showDeleted=false`; with `singleEvents=true` you only ever see instances (never masters).
5. **Sync token restrictions**: no `timeMin/timeMax/updatedMin/orderBy/q/iCalUID/*ExtendedProperty` with `syncToken`; all other params must match the full sync; 410 ⇒ full sync; the window is frozen at full-sync time **[community]** ⇒ re-anchor daily.
6. **Tombstones expire** ("will eventually disappear"); cancelled items may carry only `id` (+ `recurringEventId`/`originalStartTime` for instances) — never dereference `summary` etc. on cancelled items; keep instance tombstones for the life of the master.
7. **Instance ids** = `{masterId}_{originalStart UTC basic}` (observed; official 2011 example) — stable key is `recurringEventId + originalStartTime`; ids can be regenerated when a master's time changes **[community]**.
8. **`start.timeZone` required for recurring events**, optional and frequently absent for single events; `originalStartTime` is given in the response time zone — normalise to UTC before comparing.
9. **All-day `end.date` is exclusive**; `start.date`/`end.date` have no time zone — a day is a day.
10. **409 duplicate** on insert with your own id (retry or re-create after delete) ⇒ GET and PUT with `status: confirmed`.
11. **PUT clears omitted fields; PATCH replaces arrays wholesale** (attendees, recurrence, reminders.overrides, attachments); clear with `null`; PATCH costs 3 quota units.
12. **`updated` doesn't move for reminder-only changes**; it does move for Google-side edits including attendee RSVPs on the organizer copy **[verify]** — don't use `updated` alone as "content changed"; compare a normalised content hash.
13. **Description HTML** is rewritten/normalised by Google; compare stripped, whitespace-collapsed text (or your own hash stored in `extendedProperties.private`) to detect real user edits; keep descriptions < 8 k chars **[community]**.
14. **Attendees ⇒ invitations, copies, emails, anti-spam counters** and `forbiddenForNonOrganizer` for shared properties; copies should be attendee-less with `sendUpdates=none`, or use `events.import`.
15. **Event types**: `eventType` immutable; OOO/focus/working-location only on the primary calendar of Workspace users; secondaries can't hold them; birthdays/holidays calendars are read-only (`accessRole: reader`); `fromGmail` not creatable; only `default` can be moved/imported.
16. **Extended properties**: 44-char keys silently dropped, 1024-char values silently truncated, 300 props / 32 kB; private = per calendar copy (not per app); filter param semantics (AND vs OR) are documented inconsistently.
17. **`maxResults` is a maximum, not a promise** — pages may be short or empty; loop until `nextPageToken` disappears; `nextSyncToken` only on the last page.
18. **Pass `sendUpdates=none` on every insert/update/patch/delete/move**; the default is not documented as "none".
19. **Quota**: 600 req/min/user; PATCH ×3; batches count per inner call; backoff on 403/429/5xx; jitter polling ±25 %.
20. **No `id` on `events.import`**; lookups by `iCalUID`; import converts non-default types to default.
21. **`conferenceData`**: ignored unless `conferenceDataVersion=1`; Google now warns against copying Meet data between events.
22. **Calendar ids need percent-encoding** (`@`, `#`); `primary` is a convenient alias only for the signed-in user.
23. **`events.get` returns cancelled events** ("The get method always returns them") — use it to confirm deletions; a 404/410 means permanently gone.
24. **Incremental sync and large series**: a master edit can re-emit every instance (with `singleEvents=true`) — budget for pages of up to 2500.
25. **Free/busy-only calendars** are auto-expanded and content-redacted ("busy") — skip calendars with `accessRole: freeBusyReader`.

## 8. Things to verify empirically before shipping
- Whether the Data Access picker labels `calendar.app.created` / `calendar.calendarlist.readonly` as Non-sensitive (affects nothing for personal use).
- Sync-token behaviour for events that move into/out of the frozen window, and the instance fan-out on master edits.
- `privateExtendedProperty` repeated-constraint semantics (AND per reference vs OR per guide).
- `events.import` with exceptions (same `iCalUID` + `originalStartTime`) and re-import idempotency.
- Exact description length limit and Google's HTML normalisation of your markup.
- Whether `updated` changes on attendee RSVP for the organizer copy.
- Whether the token endpoint accepts a secret-less PKCE exchange for your specific Desktop client (community says no).
