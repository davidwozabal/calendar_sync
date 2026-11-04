# Microsoft Graph (Exchange Online) calendar sync client — research report

Date: 2026-11-04. Scope: building a robust two-way calendar sync client against Microsoft Graph v1.0 from a native macOS (Swift) public-client app. Every factual claim carries the Microsoft Learn (or other) URL it was read from. Items that are community reports or inferences (not official docs) are explicitly marked as such.

Legend: **[DOC]** = stated in official Microsoft docs; **[COMMUNITY]** = Microsoft Q&A / blog / GitHub report, not official; **[VERIFY]** = plausible, not confirmed; test against a real tenant before relying on it.

---

## 0. Executive recommendations (one page)

1. **Auth:** OAuth 2.0 authorization-code flow + PKCE (S256) against `https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize` and `/token`, public client (no secret). Register the app once, add the **"Mobile and desktop applications"** platform with redirect URI `http://localhost` (loopback; the port is ignored for localhost so you can bind an ephemeral port) — or, if you adopt MSAL for macOS, the **iOS/macOS** platform with `msauth.<bundleId>://auth`. Turn on **Allow public client flows = Yes** so device-code flow works as a fallback. Scopes: `openid profile offline_access User.Read Calendars.ReadWrite` (add `Calendars.ReadWrite.Shared` only if you must write to calendars shared *by other people*). Refresh tokens: 90-day sliding lifetime for desktop apps, rotated on every use.
2. **Consent reality:** None of the Calendars.* delegated permissions requires admin consent per the permissions reference, **but** the Microsoft-managed default user-consent policy for new tenants ("Let Microsoft manage your consent settings") *explicitly excludes* `Calendars.Read`, `Calendars.ReadBasic`, `Calendars.ReadWrite`, `Calendars.Read.Shared` and `Calendars.ReadWrite.Shared` from user consent. In such tenants the user will see "Approval required"/"Need admin approval" even for an app registered in their own tenant; an admin must grant consent (or the tenant must use the legacy "Allow user consent for apps" policy). Registering the app in the user's own work tenant *does* avoid the separate "unverified multitenant publisher" (risk-based step-up) block, but it does not override the consent policy.
3. **Read strategy:** Use **`GET /me/calendars/{id}/calendarView/delta?startDateTime=…&endDateTime=…`** as the change signal for the rolling window, with `Prefer: odata.maxpagesize=…`, `Prefer: outlook.timezone="UTC"` and `Prefer: IdType="ImmutableId"` on **every** request. calendarView/delta returns single instances, occurrences and exceptions (expanded; type `occurrence`/`exception` with `seriesMasterId`), not series masters. The date range is frozen into the delta token, so re-baseline (new initial round) periodically to roll the window. `$select`/`$filter`/`$expand` are not supported on delta, so fetch extended properties/recurrence with follow-up `GET /me/events/{id}?$expand=…` (batched, ≤20 per `$batch`, Outlook runs ≤4 of them concurrently).
4. **Identity:** Always send `Prefer: IdType="ImmutableId"`; otherwise `id` changes when the item is moved between folders/calendars. `iCalUId` differs per occurrence and is shared by series members across mailboxes. IDs are case-sensitive.
5. **Tagging copies:** Use a single-value extended property, e.g. `"String {YOUR-GUID} Name SyncSourceId"` = `"google:<eventId>"`, set inline on POST/PATCH; read with `$expand=singleValueExtendedProperties($filter=id eq '…')`; find a copy with `GET /me/events?$filter=singleValueExtendedProperties/Any(ep: ep/id eq '…' and ep/value eq '…')`. Open extensions are not filterable; the body is rewritten by Exchange and editable by users.
6. **Avoid invitation e-mails:** There is no `sendUpdates`/`SendInvitationsMode` in Graph. Creating or updating an event with `attendees` **always** sends invitations/updates ("can't be configured"), and deleting a meeting from the organizer's calendar sends cancellations. Write sync copies **without `attendees`** (render the attendee list into the body as text), which also makes the copy a plain appointment, not a meeting.
7. **Throttling:** Outlook limits per app-ID + mailbox: **10,000 requests / 10 minutes**, **4 concurrent requests**, 150 MB upload / 5 minutes; honor `Retry-After` on 429; back off exponentially on 503/504; requests inside a `$batch` are throttled individually and are not auto-retried by SDKs.
8. **Webhooks** need a public HTTPS endpoint (validation handshake, 3-second ACK) — not practical for a desktop app; poll delta instead. (Max Outlook subscription lifetime is now 10,080 minutes, i.e. under 7 days; 1,440 minutes with resource data.)
9. **EWS/on-prem:** Graph only reaches Exchange Online mailboxes (hybrid REST support ended July 2023). EWS in Exchange Online: `EWSEnabled` flips Null→False tenant-by-tenant from **Oct 1, 2026**; admins can re-enable and allow-list app IDs (`Set-OrganizationConfig -EwsAllowedAppIDs`) until **April 1, 2027**, when EWS is "fully and permanently disabled" with "no exceptions". On-prem Exchange keeps EWS.

---

## 1. Authentication and app registration for a public desktop client

### 1.1 Endpoints and tenant selector [DOC]

Source: https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow

- Authorize: `https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize`
- Token: `https://login.microsoftonline.com/{tenant}/oauth2/v2.0/token`
- Device code: `https://login.microsoftonline.com/{tenant}/oauth2/v2.0/devicecode` (https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-device-code)
- `{tenant}`: "Valid values are `common`, `organizations`, `consumers`, and tenant identifiers [GUID or verified domain]. For guest scenarios where you sign a user from one tenant into another tenant, you *must* provide the tenant identifier to sign them into the resource tenant."
  - `common` = work/school + personal accounts; `organizations` = work/school only; `consumers` = personal Microsoft accounts only. Which of these you may use depends on the registration's **Supported account types** (`signInAudience`, see 1.5).

### 1.2 Authorization request (PKCE) [DOC]

Parameters (same source):

| Param | Notes |
|---|---|
| `client_id` | Application (client) ID |
| `response_type=code` | |
| `redirect_uri` | "must exactly match one of the redirect URIs you registered … For native and mobile apps, use one of the recommended values: `https://login.microsoftonline.com/common/oauth2/nativeclient` for apps using embedded browsers or `http://localhost` for apps that use system browsers." |
| `scope` | space-separated; "if the resource identifier is omitted in the scope parameter, the resource is assumed to be Microsoft Graph. For example, `scope=User.Read` is equivalent to `https://graph.microsoft.com/User.Read`" (https://learn.microsoft.com/en-us/entra/identity-platform/scopes-oidc) |
| `response_mode` | `query` (default for code), `fragment`, `form_post` |
| `state` | CSRF value; echoed back |
| `code_challenge`, `code_challenge_method=S256` | "now recommended for all application types, both public and confidential clients" |
| `prompt` | `login`, `none`, `consent`, `select_account` |
| `login_hint`, `domain_hint` | optional |

Response to `redirect_uri`: `?code=…&state=…`; "Authorization codes are short lived. Typically, they expire after about 1 minute." Note: "Redirect URIs *not* configured with a path segment are returned with a trailing slash" (e.g. `http://localhost:7071` → `http://localhost:7071/`) — compare loosely (https://learn.microsoft.com/en-us/entra/identity-platform/reply-url).

### 1.3 Token redemption and refresh [DOC]

`POST /{tenant}/oauth2/v2.0/token` with `client_id`, `scope` (optional; all scopes must be for one resource plus OIDC scopes), `code`, `redirect_uri`, `grant_type=authorization_code`, `code_verifier`. "Public clients, which include native applications and single page apps, must not use secrets or certificates when redeeming an authorization code."

Response: `access_token`, `token_type=Bearer`, `expires_in` (~3599 s), `scope`, `refresh_token` ("Only provided if `offline_access` scope was requested"), `id_token` (only if `openid`).

Refresh: `grant_type=refresh_token&refresh_token=…&client_id=…&scope=…` (scope must be a subset of what was consented). Response includes a **new** refresh token: "Replace the old refresh token with this newly acquired refresh token to ensure your refresh tokens remain valid for as long as possible."

Lifetimes (https://learn.microsoft.com/en-us/entra/identity-platform/refresh-tokens):
- "**24 hours** for single-page applications. **24 hours** for apps that use email one-time passcode authentication flow. **90 days for** all other scenarios." (so a desktop public client gets the 90-day class).
- "Refresh tokens replace themselves with a fresh token upon every use. The Microsoft identity platform doesn't revoke old refresh tokens when used to fetch new access tokens. Securely delete the old refresh token after acquiring a new one."
- Refresh tokens "are bound to a combination of user and client, but aren't tied to a resource or tenant."
- Revocation table: for public-client (non-password-based) tokens, "Password changed by user" → stays alive; "Admin resets password (Microsoft Entra admin center)" → revoked; "User revokes their refresh tokens"/"Admin revokes all refresh tokens" → revoked. The auth-code doc adds: "Refresh tokens for web apps and native apps don't have specified lifetimes." Your app must handle `invalid_grant`/`interaction_required` by falling back to interactive sign-in.
- scopes-oidc: "The refresh token has a longer expiry than the access token and is typically valid for 90 days." and "On the Microsoft identity platform … your app must explicitly request the `offline_access` scope, to receive refresh tokens."

Store refresh tokens in the Keychain. Caveat: tokens for Microsoft services (MSA) may be encrypted/non-JWT — do not parse the access token (warning in the auth-code doc).

### 1.4 Redirect URIs allowed for a macOS native app [DOC]

Source: https://learn.microsoft.com/en-us/entra/identity-platform/reply-url

- "Redirect URIs must begin with the scheme `https`, with exceptions for some localhost redirect URIs." HTTP "is supported *only* for *localhost* URIs".
- Loopback rules (RFC 8252): "`http` URI schemes are acceptable because the redirect never leaves the device" and "Due to ephemeral port ranges often required by native applications, the port component (for example, `:5001` or `:443`) is ignored for the purposes of matching a localhost redirect URI." → register `http://localhost` (or `http://localhost/<path>`) once and bind any free port at runtime.
- "Do not register multiple localhost redirect URIs where only the port differs." Use different paths instead.
- "The IPv6 loopback address (`[::1]`) isn't currently supported."
- `127.0.0.1`: Microsoft recommends the IP literal, but "You can't … use the **Redirect URIs** text box in the Azure portal to add a loopback-based redirect URI that uses the `http` scheme [with 127.0.0.1] … you must currently modify the `replyUrlsWithType` attribute in the application manifest." Practical choice for the user doing the registration: `http://localhost`.
- Limits: 256 redirect URIs (work/school-only registrations) or 100 (registrations that include personal accounts); max 256 characters each; query parameters are *not* allowed in redirect URIs when the registration supports personal Microsoft accounts; wildcards unsupported for MSA-enabled registrations.
- Platform guidance table: "An iOS or macOS app excluding the scenarios listed below" → platform **iOS/macOS** (MSAL); "iOS apps implementing our OAuth protocols directly" and "macOS apps using cross-plat tech we don't support (Electron)" → platform **Mobile and desktop applications**. For a hand-rolled Swift OAuth client, use "Mobile and desktop applications" with a custom redirect URI `http://localhost` (loopback) — the portal UI also offers `https://login.microsoftonline.com/common/oauth2/nativeclient` as a suggested value (https://learn.microsoft.com/en-us/entra/identity-platform/how-to-add-redirect-uri).
- MSAL for iOS/macOS redirect URI format: "`msauth.[Your_Bundle_Id]://auth`" — "`<scheme>` must be registered in your app's Info.plist under `CFBundleURLTypes > CFBundleURLSchemes`" (https://learn.microsoft.com/en-us/entra/msal/objc/redirect-uris-ios). The iOS/macOS platform tile in the portal generates this URI from the bundle ID (how-to-add-redirect-uri). MSAL macOS specifics: keychain group `com.microsoft.identity.universalstorage`; "Make sure your application is signed with a valid development certificate. While MSAL will still work in the unsigned mode, it will behave differently around cache persistence." (https://learn.microsoft.com/en-us/entra/msal/objc/install-and-configure-msal). MSAL defaults on macOS 10.15+ to `ASWebAuthenticationSession`, older macOS to `WKWebView` (https://learn.microsoft.com/en-us/entra/msal/objc/customize-webviews).
- Recommendation for a Swift app without MSAL: `ASWebAuthenticationSession` with a custom URL scheme is awkward because Entra requires `https` for non-loopback URIs (custom schemes are only accepted for the MSAL-generated `msauth.*` form). Simplest robust path: system browser (or `ASWebAuthenticationSession` with `callbackURLScheme` = nil is not possible) → use a tiny local HTTP listener on `127.0.0.1:<ephemeral>` and `redirect_uri=http://localhost:<port>/callback` (port ignored for matching; register `http://localhost/callback`). **[VERIFY]**: `http://localhost` registration matches `http://localhost:54321/callback`? Per the doc only the port is ignored, the path must match → register `http://localhost/callback` and use exactly that path.

### 1.5 App registration steps (what the user does in the Entra admin center) [DOC]

Source: https://learn.microsoft.com/en-us/entra/identity-platform/quickstart-register-app (ms.date 2026-05-14)

1. Sign in to https://entra.microsoft.com "as at least an Application Developer" (regular member users can register apps by default, see below).
2. "Browse to **Entra ID** > **App registrations** and select **New registration**."
3. Enter a **Name**.
4. **Supported account types** (exact current labels):
   - **Single tenant only - <your tenant>** → `signInAudience=AzureADMyOrg`
   - **Multiple Entra ID tenants** → `AzureADMultipleOrgs`
   - **Any Entra ID Tenant + Personal Microsoft accounts** → `AzureADandPersonalMicrosoftAccount`
   - **Personal accounts only** → `PersonalMicrosoftAccount`
   (manifest values from https://learn.microsoft.com/en-us/entra/identity-platform/supported-accounts-validation)
5. **Register**; record **Application (client) ID** and **Directory (tenant) ID** from Overview.
6. **Manage > Authentication > Add a platform**: choose **Mobile and desktop applications** ("Select this platform for desktop apps or mobile apps not using MSAL or a broker. Select a suggested Redirect URI, or specify one or more Custom redirect URIs", e.g. `http://localhost`), or **iOS / macOS** (enter Bundle ID → generates `msauth.<bundleId>://auth`). (https://learn.microsoft.com/en-us/entra/identity-platform/how-to-add-redirect-uri)
7. Same page, **Advanced settings → Allow public client flows: Yes**. This sets `isFallbackPublicClient=true`: "Specifies the fallback application type as public client … There are certain scenarios where Microsoft Entra ID can't determine the client application type. For example, the ROPC flow where it's configured without specifying a redirect URI. In those cases Microsoft Entra ID interprets the application type based on the value of this property." (https://learn.microsoft.com/en-us/entra/identity-platform/reference-microsoft-graph-app-manifest). Without it, device-code flow fails with **AADSTS7000218** "The request body must contain the following parameter: 'client_assertion' or 'client_secret'" (https://learn.microsoft.com/en-us/troubleshoot/entra/entra-id/app-integration/confidential-client-application-authentication-error-aadsts7000218).
8. **API permissions → Add a permission → Microsoft Graph → Delegated**: `Calendars.ReadWrite` (and `User.Read`, which is added automatically at registration; `offline_access`, `openid`, `profile` can simply be requested dynamically in `scope`). Optionally **Grant admin consent for <tenant>** if the user is an admin.
9. "New app registrations are hidden to users by default" on My Apps — irrelevant for OAuth.

Who may register apps: member users by default can "Register (create) new applications"; an admin can set **Register applications** to **No** ("prevents users from creating application registrations. You can then grant the ability back to specific individuals, by adding them to the application developer role.") (https://learn.microsoft.com/en-us/entra/fundamentals/users-default-permissions).

Validation differences by audience (https://learn.microsoft.com/en-us/entra/identity-platform/supported-accounts-validation): MSA-enabled registrations have a max of 2 client secrets (irrelevant), 100 redirect URIs, no query strings in redirect URIs, display name ≤ 90 chars, max 30 permissions per resource.

### 1.6 Scopes [DOC]

Permissions reference (https://learn.microsoft.com/en-us/graph/permissions-reference):

| Permission (delegated) | Id | AdminConsentRequired (work/school) | Personal MSA |
|---|---|---|---|
| `Calendars.Read` | 465a38f9-76ea-45b9-9f34-9e8b0d4b0b42 | **No** | available for consent |
| `Calendars.ReadWrite` | 1ec239c2-d7c9-4623-a91a-a9775856bb36 | **No** | available for consent |
| `Calendars.ReadBasic` | 662d75ba-a364-42ad-adee-f5f880ea4878 | No | available |
| `Calendars.Read.Shared` | 2b9c4092-424d-4249-948d-b43879977640 | No | available |
| `Calendars.ReadWrite.Shared` | 12466101-c9b8-439a-8589-dd09ee67e8e9 | No | not listed for MSA |
| `User.Read` | e1fe6dd8-ba31-4d61-89e7-88639da4683d | No | yes |

`Calendars.ReadWrite.Shared`: "Allows the app to create, read, update and delete events in all calendars in the organization user has permissions to access. This includes delegate and shared calendars." Needed only when you address another user's mailbox (`/users/{owner}/calendar/...`); reading a shared calendar's *local copy* in the user's own mailbox (`/me/calendars/{id}`) works with plain `Calendars.Read/ReadWrite` (https://learn.microsoft.com/en-us/graph/outlook-get-shared-events-calendars). Shared permissions "do not support subscribing to change notifications".

OIDC scopes (https://learn.microsoft.com/en-us/entra/identity-platform/scopes-oidc): `openid` ("Sign you in"), `profile`, `email`, `offline_access` ("Maintain access to data you have given it access to"; "your app must explicitly request the `offline_access` scope, to receive refresh tokens").

Recommended `scope` string: `openid profile offline_access User.Read Calendars.ReadWrite`.

### 1.7 Device code flow (fallback) [DOC]

Source: https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-device-code

- `POST https://login.microsoftonline.com/{tenant}/oauth2/v2.0/devicecode` with `client_id`, `scope`. Response: `device_code`, `user_code`, `verification_uri`, `expires_in` (default 15 min), `interval`, `message` (localizable via `?mkt=xx-XX`). `verification_uri_complete` is **not** supported.
- Poll `POST /{tenant}/oauth2/v2.0/token` with `grant_type=urn:ietf:params:oauth:grant-type:device_code&client_id=…&device_code=…` every `interval` seconds. Errors: `authorization_pending` (keep polling), `authorization_declined`, `bad_verification_code`, `expired_token`.
- Refresh token issued if `offline_access` requested. No redirect URI needed. Personal accounts via `/common` or `/consumers` "are asked to sign in again in order to transfer authentication state to the device".
- Requires "Allow public client flows" (see 1.5).

### 1.8 Consent: when does the user hit "Need admin approval"? [DOC]

Three independent gates decide whether a non-admin can consent:

**Gate A — the permission itself.** Calendars.* delegated permissions have `AdminConsentRequired = No` (1.6), so the permission alone never forces admin consent.

**Gate B — the tenant's user-consent policy** (https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-user-consent and https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/manage-app-consent-policies):
- "By default, all users are allowed to consent to applications for permissions that don't require administrator consent."
- UI options: *Do not allow user consent*; *Allow user consent for apps from verified publishers, for selected permissions* (`microsoft-user-default-low`: "Allow limited user consent only for apps from verified publishers and apps that are registered in your tenant, and only for permissions that you classify as *low impact*"); *Allow user consent for apps* (`microsoft-user-default-legacy`: "allows all users to consent to any permission that doesn't require admin consent, for any application").
- **Default for new tenants** is the Microsoft-managed policy: "The setting labeled 'Let Microsoft manage your consent settings,' the Microsoft managed policy, will update with Microsoft's latest recommended default consent settings. This is also the default for a new tenant. The setting's rules are currently: End users can consent for any user consentable delegated permissions EXCEPT: For Microsoft Graph: `Files.Read.All`, … `Calendars.Read`, `Calendars.ReadBasic`, `Calendars.ReadWrite`, `Calendars.Read.Shared`, `Calendars.ReadWrite.Shared`, …". The exception list is not conditioned on the app's home tenant, so **under the default policy a user cannot self-consent to `Calendars.ReadWrite` even for an app registered in their own tenant**; they get the "Approval required" dialog (if the admin-consent workflow is enabled they can submit a request; otherwise they're told to ask an admin) (https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/user-admin-consent-overview). Older tenants that still run the legacy policy let users consent to Calendars.ReadWrite directly. The additional default policy `microsoft-user-default-allow-consent-apps` whitelists specific mail clients (Apple Mail, Thunderbird, eM Client, …) by app ID — your own app ID won't be on it.
- Low-impact classification: "Three permission classifications are supported: 'Low,' 'Medium' (preview), and 'High' (preview). Currently, only delegated permissions that don't require admin consent can be classified." The minimum sign-in set is `openid`, `profile`, `email`, `offline_access`; nothing is classified until the admin does it (https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-permission-classifications).

**Gate C — risk-based step-up consent for multitenant apps from unverified publishers** (https://learn.microsoft.com/en-us/entra/identity/enterprise-apps/configure-risk-based-step-up-consent, https://learn.microsoft.com/en-us/entra/identity-platform/publisher-verification-overview):
- "consent requests for newly registered multitenant apps that aren't publisher verified and require nonbasic permissions are considered risky. If a risky user consent request is detected, the request requires a 'step-up' to admin consent instead. This step-up capability is enabled by default".
- "The policy applies to apps that were registered after November 8, 2020, which use OAuth 2.0 to request permissions that extend beyond the basic sign-in and read user profile, and which request consent from users in tenants that aren't the tenant where the app is registered."
- Error if no admin-consent workflow: "**AADSTS90094**: <clientAppDisplayName> needs permission to access resources in your organization that only an admin can grant."
- Publisher verification requires a Cloud Partner Program (MPN) account and "The app that's to be publisher verified must be registered by using a Microsoft Entra work or school account. Apps that are registered by using a Microsoft account can't be publisher verified."

**Consequences for your design:**
- *App registered in the user's own work tenant* (single-tenant or multitenant, user does it if "Register applications" is allowed): Gate C does not apply; Gate B applies. In a default-policy tenant the user will still see "Approval required" for `Calendars.ReadWrite`; an admin can click **Grant admin consent** on the registration, approve the admin-consent request, or grant consent for one user via Graph (`oAuth2PermissionGrants`). Note "Applications that require users to be assigned to the application must have their permissions consented by an administrator".
- *One shared multitenant app registered by you (the vendor) in your tenant*: subject to Gate C in every other tenant unless publisher-verified → essentially always admin consent in corporate tenants. The consent prompt shows "Unverified" instead of a publisher name (https://learn.microsoft.com/en-us/entra/identity-platform/application-consent-experience).
- *Personal Microsoft account (outlook.com) users*: consent is theirs; no admin. Calendars.ReadWrite "is available for consent in personal Microsoft accounts". Requires `signInAudience` = `AzureADandPersonalMicrosoftAccount` or `PersonalMicrosoftAccount` and `/common` or `/consumers`.

### 1.9 Can a user register an app with a personal Microsoft account for free, and use it with a work account?

- Registering: signing into the Azure portal/Entra admin center with a bare personal account lands in the "Microsoft Services" tenant (ID `f8cdef31-a31e-4b4a-93e4-5f571e91255a`), which "does **not** have a directory associated with it … you cannot perform administrative actions such as: Creating users or groups, Registering enterprise applications, Managing resources" [COMMUNITY, Microsoft employee answer: https://learn.microsoft.com/answers/a/12689659]. The fix given: sign up for a free Azure account, "you'll be prompted to create a new directory (tenant). Once completed, you will become the **Global Administrator** of this new tenant" (this is the "Default Directory"). The app-registration quickstart lists "An Azure account that has an active subscription" and "You can use your **Default Directory**" as prerequisites (https://learn.microsoft.com/en-us/entra/identity-platform/quickstart-register-app). "Only paid customers can create a new Workforce tenant in Microsoft Entra ID. Customers using a free tenant, or a trial subscription won't be able to create additional tenants" (https://learn.microsoft.com/en-us/entra/fundamentals/create-new-tenant). App registration itself costs nothing; the Default Directory is a Microsoft Entra ID Free tenant.
- Using that registration against a corporate account: set Supported account types to multitenant (+ personal). The app is then, from the corporate tenant's view, a multitenant app from an unverified publisher (apps registered via a Microsoft account "can't be publisher verified") → Gate C applies in addition to Gate B → in practice admin consent is required in the work tenant. So: for work accounts prefer a registration **inside the work tenant**; for outlook.com users a personal Default Directory registration works fine.

### 1.10 Personal accounts (outlook.com) and Graph calendar [DOC]

Same endpoints (`/me/calendars`, `/me/calendarView`, delta, extended properties all list "Delegated (personal Microsoft account)" support, e.g. https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview, https://learn.microsoft.com/en-us/graph/api/event-delta, https://learn.microsoft.com/en-us/graph/api/singlevaluelegacyextendedproperty-post-singlevalueextendedproperties). Differences: application permissions are not supported for MSA; `Calendars.ReadWrite.Shared` isn't listed for MSA; Teams online meetings (`teamsForBusiness`) don't exist (provider `skypeForConsumer`); manifests for MSA-registered apps still show the Azure AD Graph format in the portal (app manifest doc). Open extensions are supported for MSA on `event` (extensibility overview). [COMMUNITY] reports of sporadic 500s on `/me/calendars` for MSA exist (https://learn.microsoft.com/en-us/answers/questions/2281866/unable-to-read-calendar-lists-with-graph-server-error-500).

---

## 2. Reading events for sync

### 2.1 Calendars [DOC]

- `GET /me/calendars` (all), `GET /me/calendar` (default), `GET /me/calendarGroups/{id}/calendars`. Least privilege `Calendars.ReadBasic`. (https://learn.microsoft.com/en-us/graph/api/user-list-calendars)
- Calendar properties you need (https://learn.microsoft.com/en-us/graph/api/resources/calendar): `id` (stable), `name`, `isDefaultCalendar` ("`true` if this is the default calendar where new events are created by default"), `canEdit` ("`true` if the user can write to the calendar … also `true` for a user who shared a calendar and granted write access"), `canShare` ("Only the user who created the calendar can share it" → false for shared copies), `canViewPrivateItems` ("If `true`, the user can read calendar items that have been marked private"), `isSharedWithMe`, `isRemovable`, `owner` ("For a calendar shared with the user, the **owner** property is set to the person who shared that calendar"), `hexColor`, `color`, `changeKey`, `allowedOnlineMeetingProviders`, `defaultOnlineMeetingProvider`, `isTallyingResponses` ("Only meeting invites sent from users' primary calendars support tracking of meeting responses").
- Shared calendars appear in `/me/calendars` as local copies with their own IDs; event IDs in the copy differ from the owner's mailbox IDs (https://learn.microsoft.com/en-us/graph/outlook-get-shared-events-calendars). Sharing roles: `freeBusyRead`, `limitedRead` ("free/busy status, and titles and locations"), `read` ("all the details … except for the owner's private events"), `write`, `delegateWithoutPrivateEventAccess`, `delegateWithPrivateEventAccess`, `custom` (https://learn.microsoft.com/en-us/graph/api/resources/calendarpermission).

### 2.2 calendarView (expanded instances in a range) [DOC]

Source: https://learn.microsoft.com/en-us/graph/api/calendar-list-calendarview

- `GET /me/calendar/calendarView?startDateTime={iso}&endDateTime={iso}`; `GET /me/calendars/{id}/calendarView?…`; `GET /me/calendarGroups/{id}/calendars/{id}/calendarView?…`.
- "Get the occurrences, exceptions and single instances of events in a calendar view defined by a time range" — recurring series are expanded; **series masters are not returned**, each occurrence/exception is a separate `event` with `type` = `occurrence`/`exception`, `seriesMasterId`, `originalStart`, and `recurrence: null`.
- `startDateTime`/`endDateTime`: ISO 8601, e.g. `2019-11-08T19:00:00-08:00`; "interpreted using the timezone offset specified in the value and aren't impacted by the value of the `Prefer: outlook.timezone` header … If no timezone offset is included in the value, it is interpreted as UTC."
- "**CalendarView** with `$top` has a minimum value of 1 and maximum of 1000."
- "The **createdDateTime** and **lastModifiedDateTime** properties of event don't support `$select`. To get their values, simply query on **calendarView** without applying `$select`." [COMMUNITY] workaround: they *are* returned if `changeKey` is also in `$select` (https://learn.microsoft.com/en-us/answers/questions/1055836/ms-graph-calendarview-changekey-required-in-select).
- Headers: `Prefer: outlook.timezone="<tz>"` ("If not specified, those time values are returned in UTC"); `Prefer: outlook.body-content-type="text"` (documented on list/get events; "A `Preference-Applied` header is returned as confirmation").
- Paging via `@odata.nextLink`.
- Max range: not documented. [COMMUNITY] 503s reported for ranges beyond ~500 days (https://learn.microsoft.com/en-us/answers/a/1070958). Keep windows ≤ a few months and chunk.

### 2.3 /events (masters + singles) [DOC]

Source: https://learn.microsoft.com/en-us/graph/api/user-list-events

- `GET /me/events`, `/me/calendar/events`, `/me/calendars/{id}/events`. "The list contains single instance meetings and series masters." Occurrences are *not* included — use calendarView or `/events/{id}/instances`.
- "Currently, this operation returns event bodies in only HTML format" unless `Prefer: outlook.body-content-type="text"`.
- Supports OData params; "You can't use the `$filter` parameter to filter on the **recurrence** property."
- `$filter=lastModifiedDateTime ge 2026-01-01T00:00:00Z` — [COMMUNITY/VERIFY] widely used and works for `DateTimeOffset` properties (no quotes; `start/dateTime` is a *string* and needs quotes). Not shown in official examples. Deletions are invisible to a lastModified poll → you'd still need periodic full listings for tombstones; delta is better.

### 2.4 Delta on calendarView (recommended change feed) [DOC]

Sources: https://learn.microsoft.com/en-us/graph/api/event-delta (v1.0), https://learn.microsoft.com/en-us/graph/delta-query-events, https://learn.microsoft.com/en-us/graph/delta-query-overview, beta: https://learn.microsoft.com/en-us/graph/api/event-delta?view=graph-rest-beta

- v1.0 reference lists `GET /me/calendarView/delta?startDateTime={}&endDateTime={}` and `/users/{id}/calendarView/delta`. The beta reference additionally lists `GET /me/calendars/{id}/calendarView/delta?…`. [VERIFY] In practice the v1.0 metadata binds `delta` to the `calendarView` collection of any calendar (v1.0 SDKs expose `Me.Calendars[id].CalendarView.Delta`); test `GET https://graph.microsoft.com/v1.0/me/calendars/{id}/calendarView/delta?startDateTime=…&endDateTime=…` in Graph Explorer before committing; fall back to the primary calendar form or beta if it fails.
- Round structure: initial call (full sync of the range) → pages with `@odata.nextLink` (`$skiptoken`) → final page with `@odata.deltaLink` (`$deltatoken`). "A page can't contain both." Next round: call the saved deltaLink. "State tokens … encode the *startDateTime* and *endDateTime* parameters, and any other query parameter in your initial delta query GET request" → **the window is frozen per token**; to roll the window you must start a new initial round (new tokens).
- Query options: "You cannot use `$select` … other OData query parameters that the **delta** function for **calendarView** doesn't support: `$expand`, `$filter`, `$orderby`, and `$search`." Delta returns "the same properties you'd normally get from a `GET /calendarView` request" (full payload).
- Headers (must be re-sent on every page/round; they're not encoded in tokens): `Prefer: odata.maxpagesize={x}`; `Prefer: outlook.timezone="…"` ("UTC assumed if absent"); `Prefer: IdType="ImmutableId"` ("The `@odata.nextLink` and `@odata.deltaLink` values returned by delta queries are compatible with both ID formats" https://learn.microsoft.com/en-us/graph/outlook-immutable-id).
- What comes back: new/updated events as full objects (type `singleInstance`, `occurrence`, `exception`); removed items as `{"id": "...", "@removed": {"reason": "deleted"}}`. **Important:** "you may find a **delta** call returning two types of events under `@removed` with the reason `deleted`: Events that are within the date range and that have been deleted since the previous **delta** call. Events that are *outside* the date range and that have been added, deleted, or updated since the previous **delta** call. Filter the events under `@removed` for the date range that your scenario requires." → an occurrence moved out of the window looks like a delete; don't propagate it as a deletion blindly (check your local copy's time / re-GET the id; a true delete returns 404).
- Other delta semantics (overview): "Updated instances are represented by their **id** with *at least* the updated properties, but other properties might be included" (for calendarView you get full objects); "A single entity can be contained multiple times in the response"; "Your application must be prepared for replays"; "Expect varying delays between the time a resource instance changes, and the time the tracked change is reflected"; "Don't assume a specific sequence".
- Reset: "Delta query can return a response code of `410 Gone` and a **Location** header containing a request URL with an empty `$deltatoken` … the application must restart with a full synchronization". Token lifetime: "For Outlook entities (… **event** …), the upper limit isn't fixed; it's dependent on the size of the internal delta token cache … after the cache capacity is exceeded, the older delta tokens are deleted. In case the token expires, the service should respond with a 40X-series error with error codes such as `syncStateNotFound`."
- Recurring series in calendarView/delta: beta comparison table — "Delta function on calendarView: Response includes single instances, and occurrences and exceptions of recurring series … Server-side expansion returns a fuller set of event properties." Beta `/events/delta` (not bound to a range): "Response includes single instances and recurring series master … Each event in the response contains only the id, type, start, and end properties for performance reasons." (beta only; not for production).
- [COMMUNITY] Editing a series master is reported to surface in calendarView/delta as changes on the occurrences within range (consistent with expansion), but one integrator reported only the master changing in their feed (they were likely using `/events/delta`) (https://dev.to/yhzhu/synchronizing-recurring-outlook-meetings-with-espocrm-a-production-grade-solution-1e5d). Microsoft Q&A moderator guidance (2026): "Using `/calendarView/delta` over a continuous time range is the clearest way to detect changes to concrete events within the period you care about… Store `seriesMasterId` for every event… For items with `type = exception`, you should call the `/instances` endpoint when you need to retrieve more complex or detailed changes… delta queries on the calendar view are designed to return only the changes that occur within the time window being tracked" (https://learn.microsoft.com/en-us/answers/questions/5727433/about-recurrance-event-syncing-from-outlook-to-my). Treat delta as a change *signal* and re-read the series (`GET /me/events/{seriesMasterId}` for `recurrence`, `GET …/instances` for the window) when in doubt.

### 2.5 Recommended read strategy for a rolling window (−7 … +60 days)

1. Per synced calendar keep: `deltaLink`, window `[start,end]` it was created with, baseline timestamp.
2. Every poll: call `deltaLink` (re-sending the three `Prefer` headers), process `@removed` (distinguish out-of-window moves), upsert events. Occurrences/exceptions arrive individually → map by `id` (immutable) and keep `seriesMasterId`.
3. For each new `seriesMasterId` seen, `GET /me/events/{seriesMasterId}` once (gets `recurrence`, master `iCalUId`, master extended properties via `$expand`). Batch these.
4. Re-baseline when `end - now < slack` (e.g. weekly): run a fresh initial round for the new window, diff against the local store (items present locally but absent from the new snapshot and still inside the new window are deleted/moved), swap tokens. Also re-baseline on `410 Gone` / `syncStateNotFound`.
5. Use `Prefer: outlook.timezone="UTC"` and convert locally; keep all-day events as dates (see 3.4).
6. Extended properties are not expanded by delta; read them with batched `GET /me/events/{id}?$select=id&$expand=singleValueExtendedProperties($filter=id eq '…')` only for unknown items (your local DB already maps ids you created).

---

## 3. Event JSON model (v1.0) — what matters for sync

Source for all property descriptions: https://learn.microsoft.com/en-us/graph/api/resources/event (ms.date 2024-08-23, updated 2026-04-20).

### 3.1 Identity / versioning

| Property | Notes |
|---|---|
| `id` | "Unique identifier for the event. By default, this value changes when the item is moved from one container (such as a folder or calendar) to another. To change this behavior, use the `Prefer: IdType="ImmutableId"` header … Case-sensitive and read-only." Immutable IDs: "won't change so long as the item stays in the same mailbox … the immutable ID changes if: The user moves the item to an archive mailbox. The user exports the item (to a PST, as an MSG file, etc.) and re-imports it." The header "only applies to the request it is included with. If you want to always use immutable IDs, you must include this header with every API request." Migration of stored IDs: `POST /me/translateExchangeIds` with `sourceIdType: restId`, `targetIdType: restImmutableEntryId`, up to 1000 ids (https://learn.microsoft.com/en-us/graph/outlook-immutable-id). Supported for message, attachment, event, eventMessage, contact. |
| `iCalUId` | "A unique identifier for an event across calendars. This ID is different for each occurrence in a recurring series. Read-only." (Note: the beta `uid` property is the raw UID.) Use it to match copies of the same meeting across mailboxes (organizer vs attendee copies) and to match against Google `iCalUID` when importing invitations — but not for occurrences. |
| `changeKey` | "Identifies the version of the event object. Every time the event is changed, ChangeKey changes as well." Also exposed as `@odata.etag: W/"<changeKey>"`. Changes on *any* server-side modification including attendee responses on the organizer's item ([COMMUNITY/inference]; see §9). |
| `createdDateTime`, `lastModifiedDateTime` | UTC ISO 8601; read-only; `$select` quirk (2.2). |
| `transactionId` | "A custom identifier specified by a client app for the server to avoid redundant POST operations in case of client retries to create the same event… After you set **transactionId** when creating an event, you can't change **transactionId** in a subsequent update. This property is only returned in a response payload if an app has set it." Use a UUID per create; the exact server behaviour on a duplicate POST (return existing vs error) is not documented [VERIFY]. GCC High returned 400 `UnableToDeserializePostBody` when it was set ([COMMUNITY] https://learn.microsoft.com/en-us/answers/questions/1062749/transactionid-parameter-to-create-calendar-event-e). |
| `type` | `singleInstance`, `occurrence`, `exception`, `seriesMaster`. Read-only. |
| `seriesMasterId` | master's id for occurrences/exceptions. |
| `originalStart` | "the start time of an event when it's initially created as an occurrence or exception in a recurring series. This property is not returned for events that are single instances… always in UTC". Equivalent to Google `originalStartTime`. |
| `occurrenceId` | returned with `$select=occurrenceId`; format `OID.{seriesMasterId}.{yyyy-MM-dd}` (example in https://learn.microsoft.com/en-us/graph/api/event-get). |
| `cancelledOccurrences` | "Contains **occurrenceId** property values of canceled instances in a recurring series, if the event is the series master… Requires `$select` to retrieve. Only returned in a Get operation that specifies the ID … of a series master event." |
| `exceptionOccurrences` | relationship; "Requires `$select` and `$expand` to retrieve"; example: `GET /me/events/{masterId}?$select=subject,start,end,occurrenceId,exceptionOccurrences,cancelledOccurrences&$expand=exceptionOccurrences`. |
| `webLink` | read-only; "`https://outlook.office365.com/owa/?itemid={event-id}&exvsurl=1&path=/calendar/item`" (legacy format); modern: `https://outlook.office365.com/calendar/item/{event-id}` (work) / `https://outlook.live.com/calendar/item/{event-id}` (MSA). |

### 3.2 Content

| Property | Notes |
|---|---|
| `subject` | string |
| `body` | `itemBody {contentType: "text"|"html", content}` (https://learn.microsoft.com/en-us/graph/api/resources/itembody). Exchange normalizes/wraps HTML on save (documented examples: posted `"Let's get together!"` with `contentType: "HTML"` comes back as `<html><head><meta http-equiv="Content-Type" content="text/html; charset=utf-8"></head><body>Let's get together!</body></html>`; other examples show Word-style markup). Read as text with `Prefer: outlook.body-content-type="text"`. |
| `bodyPreview` | "The preview of the message associated with the event. It's in text format." (truncated, ~255 chars in practice) |
| `location` / `locations` | "The **location** and **locations** properties always correspond with each other. If you update the **location** property, any prior locations in the **locations** collection are removed and replaced by the new **location** value." `location.displayName`, `locationType`, `uniqueId`, `uniqueIdType`, `address`, `coordinates`. |
| `categories` | "Each category corresponds to the **displayName** property of an outlookCategory defined for the user." (see §9 for the master-list caveat) |
| `importance` | `low`, `normal`, `high` |
| `sensitivity` | `normal`, `personal`, `private`, `confidential` |
| `showAs` | `free`, `tentative`, `busy`, `oof`, `workingElsewhere`, `unknown` |
| `isReminderOn`, `reminderMinutesBeforeStart` | writable |
| `hasAttachments` | read-only flag; attachments via `/events/{id}/attachments` |
| `isDraft` | "Set to true if the user has updated the meeting in Outlook but hasn't sent the updates to attendees… false … if the event is an appointment without any attendees." |

### 3.3 Meeting-related

| Property | Notes |
|---|---|
| `attendees[]` | `{emailAddress:{name,address}, type: required|optional|resource, status:{response: none|organizer|tentativelyAccepted|accepted|declined|notResponded, time}, proposedNewTime}` (https://learn.microsoft.com/en-us/graph/api/resources/attendee). "The maximum number of attendees included in an **event** … is 500." |
| `organizer` | recipient; read-only in practice |
| `isOrganizer` | "Set to true if the calendar owner … is the organizer of the event … also applies if a delegate organized the event on behalf of the owner." |
| `responseStatus` | the *calendar owner's* response (`{response, time}`) |
| `responseRequested` | "Default is true" |
| `allowNewTimeProposals` | "default is `true`" |
| `hideAttendees` | "each attendee only sees themselves in the meeting request" |
| `isCancelled` | "Set to true if the event has been canceled" (attendee's copy after a cancellation) |
| `isOnlineMeeting`, `onlineMeetingProvider` (`unknown`, `teamsForBusiness`, `skypeForBusiness`, `skypeForConsumer`), `onlineMeeting` (read-only `{joinUrl, conferenceId, tollNumber,…}`), `onlineMeetingUrl` (read-only, "will be deprecated") | "After you set **isOnlineMeeting** to `true`, Microsoft Graph initializes **onlineMeeting**. Subsequently, Outlook ignores any further changes to **isOnlineMeeting**, and the meeting remains available online." Same one-way behaviour for `onlineMeetingProvider`. When updating `body` of an online meeting, "preserve the meeting blob for online meeting. Inadvertently removing the meeting blob from the body would disable meeting online" (https://learn.microsoft.com/en-us/graph/api/event-update). For sync copies, do **not** set `isOnlineMeeting`; put the join URL into the body/location text. |

### 3.4 Dates, times, time zones

Source: https://learn.microsoft.com/en-us/graph/api/resources/datetimetimezone, https://learn.microsoft.com/en-us/graph/api/outlookuser-supportedtimezones, event resource.

- `start`/`end` are `dateTimeTimeZone { dateTime: "2017-08-29T04:00:00.0000000", timeZone: "Pacific Standard Time" }`. `dateTime` is a *local* wall-clock value (no offset) in `timeZone`; 7 fractional digits in responses; you may send `2017-04-15T12:00:00`.
- Allowed `timeZone` values: "any of the time zones currently supported by Windows, as well as the other time zones supported by the calendar API", followed by an explicit list of **IANA** names ("Additional time zones": `Etc/GMT+12`, …, `Europe/London`, `Europe/Berlin`, `Europe/Budapest`, `Europe/Paris`, `Europe/Warsaw`, …, `Pacific/Kiritimati`). Note the list is essentially one IANA id per Windows zone (CLDR "001" mapping) — e.g. **`Europe/Vienna` is not listed; `Europe/Berlin` is**. Also: "Methods such as create or update might not support all **dateTimeTimeZone** time zones." → [VERIFY] whether Graph accepts `Europe/Vienna` on write; safest is to map IANA→Windows (`W. Europe Standard Time`) yourself (CLDR `windowsZones.xml`) or use the listed canonical IANA id. `GET /me/outlook/supportedTimeZones(TimeZoneStandard=microsoft.graph.timeZoneStandard'Iana')` returns the mailbox server's supported IANA aliases (and the Windows list without the parameter); event-update doc: "first find the supported time zones to make sure you set only time zones that have been configured for the user's mailbox server."
- Default output: "By default, the start time is in UTC." `Prefer: outlook.timezone="Europe/Vienna"` → "If the event was created in a different time zone, the start and end times will be adjusted to the time zone specified"; the response echoes `Preference-Applied: outlook.timezone="…"`. [COMMUNITY] IANA names such as `America/Los_Angeles` are accepted in the header (https://learn.microsoft.com/en-us/answers/questions/1382503/all-day-events-are-not-obeying-prefer-outlook-time).
- Original zone: `originalStartTimeZone` / `originalEndTimeZone` — "The start time zone that was set when the event was created. A value of `tzone://Microsoft/Custom` indicates that a legacy custom time zone was set in desktop Outlook." These come back as **Windows** names in documented examples ("Pacific Standard Time") even when the event was created with an IANA name ([COMMUNITY] e.g. Zapier thread). There is no documented way to recover the original IANA id → **store your own IANA zone in a local field/extended property** when you create copies, and map Windows→IANA (CLDR) for events created by Outlook. Treat `tzone://Microsoft/Custom` (and the occasionally seen string "Customized Time Zone" [COMMUNITY, unverified]) as "unknown; use UTC/local".
- `isAllDay`: "If true, regardless of whether it's a single-day or multi-day event, start, and endtime must be set to midnight and be in the same time zone." Server returns all-day events as `T00:00:00.0000000` with the `timeZone` *label* changed by the Prefer header but the wall-clock date **not converted** ("Currently 'allDay' event times are set to midnight on the date itself … which cause such response" — Microsoft staff in the Q&A above). So: treat all-day `start.dateTime`/`end.dateTime` as **dates** (end exclusive), never as instants. Creating all-day events with `timeZone: "UTC"` midnight is reported to display shifted for viewers in other zones when looking at *other users'* calendars ([COMMUNITY] https://learn.microsoft.com/en-us/answers/questions/1152986/creation-of-all-day-event-using-graph-shifted-even); prefer the calendar owner's zone (`GET /me/mailboxSettings/timeZone`, needs `MailboxSettings.Read`) or your configured zone; test.
- `recurrence.range.recurrenceTimeZone`: "Time zone for the **startDate** and **endDate** properties. Optional. If not specified, the time zone of the event is used."

### 3.5 Recurrence [DOC]

Sources: https://learn.microsoft.com/en-us/graph/api/resources/recurrencepattern, https://learn.microsoft.com/en-us/graph/api/resources/recurrencerange, https://learn.microsoft.com/en-us/graph/outlook-schedule-recurring-events

`recurrence: { pattern: {...}, range: {...} }`

Pattern (`type`, `interval` always required; "Include only the properties that you need… Any property that you include that does not have a supported value would result in an error"; "Even if a field is ignored, it is still validated"):

| type | required |
|---|---|
| `daily` | `interval` |
| `weekly` | `interval`, `daysOfWeek[]` (`sunday`…`saturday`), `firstDayOfWeek` (default `sunday`) |
| `absoluteMonthly` | `interval`, `dayOfMonth` |
| `relativeMonthly` | `interval`, `daysOfWeek[]`, `index` (`first`,`second`,`third`,`fourth`,`last`; default `first`) — "if more than one value is specified, the event falls on the first day that satisfies the pattern" |
| `absoluteYearly` | `interval`, `dayOfMonth`, `month` (1–12) |
| `relativeYearly` | `interval`, `daysOfWeek[]`, `month`, `index` |

Range: `type` ∈ `endDate` (needs `startDate`, `endDate`), `noEnd` (`startDate`), `numbered` (`startDate`, `numberOfOccurrences` > 0); dates `yyyy-MM-dd`; "**startDate** … Must be the same value as the **start** property of the recurring event"; "**endDate** … the last occurrence of the meeting may not be this date"; `recurrenceTimeZone` optional.

Mapping notes from RRULE (Google): `FREQ=DAILY/WEEKLY/MONTHLY(BYMONTHDAY→absoluteMonthly; BYDAY+BYSETPOS or ordinal BYDAY→relativeMonthly)/YEARLY(BYMONTH+BYMONTHDAY→absoluteYearly; BYMONTH+BYDAY→relativeYearly)`, `INTERVAL`→`interval`, `BYDAY`→`daysOfWeek`, `WKST`→`firstDayOfWeek`, `UNTIL`→`range.endDate` (convert instant to a date in the event zone), `COUNT`→`numberOfOccurrences`. Graph cannot express multiple BYMONTHDAY values, BYSETPOS other than one ordinal, BYHOUR/BYMINUTE, or multiple RRULEs/RDATEs; `EXDATE` → delete the occurrence (3.1/4.4). Occurrences have `recurrence: null` (documented example in https://learn.microsoft.com/en-us/graph/api/event-list-instances).

### 3.6 Read-only / server-controlled properties (don't send on create/update)

`id`, `iCalUId`, `changeKey`, `createdDateTime`, `lastModifiedDateTime`, `type`, `seriesMasterId`, `originalStart`, `originalStartTimeZone`, `originalEndTimeZone` (set from `start/end.timeZone` at creation; the update example lists them but they are derived), `organizer`, `isOrganizer`, `responseStatus`, `isCancelled`, `isDraft`, `hasAttachments`, `bodyPreview`, `webLink`, `onlineMeeting`, `onlineMeetingUrl`, `occurrenceId`, `cancelledOccurrences`, `exceptionOccurrences`, `instances`, `calendar`; `transactionId` only at create; `isOnlineMeeting`/`onlineMeetingProvider` effectively write-once.

Updatable per the Update doc (https://learn.microsoft.com/en-us/graph/api/event-update): `attendees`, `body`, `categories`, `end`, `hideAttendees`, `importance`, `isAllDay`, `isOnlineMeeting`, `isReminderOn`, `location`, `locations`, `onlineMeetingProvider`, `recurrence`, `reminderMinutesBeforeStart`, `responseRequested`, `sensitivity`, `showAs`, `start`, `subject` (+ extensions/extended properties).

---

## 4. Writing events

### 4.1 Create [DOC]

Source: https://learn.microsoft.com/en-us/graph/api/user-post-events (ms.date 2026-07-29)

- `POST /me/events`, `POST /me/calendar/events`, `POST /me/calendars/{id}/events` → `201 Created` + full event. Headers: `Content-Type: application/json`, optional `Prefer: outlook.timezone="…"` (controls the zone of `start`/`end` in the *response*), `Prefer: IdType="ImmutableId"` (so the returned `id` is immutable).
- "You can specify the time zone for each of the start and end times of the event as part of their values… First find the supported time zones to make sure you set only time zones that have been configured for the user's mailbox server."
- **Invitations:** "When you create an event that includes attendees, the server sends invitations to all attendees. This ensures consistency between the organizer's and attendees' views of the event and can't be configured."
- `transactionId` example in the doc: `"transactionId":"7E163156-7762-4BEB-A1C6-729EA81755A7"` "to reduce unnecessary retries on the server".
- Extended properties can be set inline: `"singleValueExtendedProperties": [{"id": "String {66f5a359-4659-4830-9070-00040ec6ac6e} Name Fun", "value": "Food"}]` (https://learn.microsoft.com/en-us/graph/api/singlevaluelegacyextendedproperty-post-singlevalueextendedproperties). "The response doesn't include any newly created extended properties."
- Resource attendees: `type: "resource"` + the room's address; the room auto-accepts/declines.

### 4.2 Update [DOC]

Source: https://learn.microsoft.com/en-us/graph/api/event-update

- `PATCH /me/events/{id}` (also `/me/calendars/{id}/events/{id}`, `/me/calendar/events/{id}`) → `200 OK` + event. "supply *only* the values for properties to update."
- Notifications: "An event update that includes only the **attendees** property in the request body sends a meeting update to only the attendees that have changed. An event update that removes an attendee specified as a member of a distribution list sends a meeting update to all the attendees." and "If the **event** you're updating is the master event of a recurring series, contains multiple attendees, and has instances that have been updated separately, multiple notification emails will be sent out: one for the master series and one per instance that has been updated." Implicitly, any update of a meeting (with attendees) you organize sends updates. There is **no** parameter to suppress them.
- Occurrences: PATCHing an occurrence id turns it into an `exception`. Constraint: "HTTP 400 … `ErrorOccurrenceCrossingBoundary` … Modified occurrence is crossing or overlapping adjacent occurrence. This indicates that the update violates the following Outlook restriction on recurrence exceptions: an occurrence cannot be moved to or before the day of the previous occurrence, and cannot be moved to or after the day of the following occurrence."
- `recurrence` is only meaningful on the master; occurrences/exceptions carry `recurrence: null`. Changing a master's pattern/range re-expands the series (Outlook semantics: existing exceptions are discarded) [COMMUNITY/VERIFY — standard Outlook behaviour, not stated in the Graph doc].
- Body of online meetings: preserve the Teams blob (3.3).

### 4.3 Delete / cancel [DOC]

- `DELETE /me/events/{id}` → `204`. "If the event is a meeting, deleting the event on the organizer's calendar sends a cancellation message to the meeting attendees." (https://learn.microsoft.com/en-us/graph/api/event-delete). Deleting an occurrence id removes that occurrence (it then appears in the master's `cancelledOccurrences`). Deleting the master deletes the whole series.
- `POST /me/events/{id}/cancel` `{ "comment": "…" }` → `202`: "allows the organizer of a meeting to send a cancellation message and cancel the event. The action moves the event to the Deleted Items folder. The organizer can also cancel an occurrence of a recurring meeting by providing the occurrence event ID. An attendee calling this action gets an error (HTTP 400 …) … **Cancel** is available to only the organizer, and lets the organizer send a custom message" (https://learn.microsoft.com/en-us/graph/api/event-cancel).
- Deleting a meeting from an *attendee's* calendar does not send a response; use `/decline` if you want to notify.

### 4.4 Occurrences and exceptions — how to [DOC]

- Find an occurrence: `GET /me/events/{seriesMasterId}/instances?startDateTime={iso}&endDateTime={iso}[&$select=…]` → "If the event is a `seriesMaster` type, this API returns the occurrences and exceptions of the event in the specified time range." Each has its own `id` (PATCH/DELETE-able), `type`, `seriesMasterId`, `originalStart`, `recurrence: null`. Cancelled occurrences are not returned (`instances` "doesn't include occurrences canceled from the series"). `Prefer: outlook.timezone` supported. (https://learn.microsoft.com/en-us/graph/api/event-list-instances)
- Modify one occurrence: `PATCH /me/events/{occurrenceId}` with the changed fields → becomes `exception`.
- Remove one occurrence: `DELETE /me/events/{occurrenceId}`; master's `cancelledOccurrences` then lists `OID.{masterId}.{yyyy-MM-dd}`.
- Modify the whole series: `PATCH /me/events/{seriesMasterId}`.
- Syncing *from Google* (exceptions = separate events with `recurringEventId` + `originalStartTime`; cancelled instances = `status: cancelled`): create the master with `recurrence`; then for each Google exception, list `instances` around `originalStartTime` (±1 day), match `originalStart` (UTC) == Google `originalStartTime` instant (for all-day: compare dates), then PATCH that occurrence (or DELETE it if cancelled). Order matters: apply master first, then exceptions, then deletions. Google exceptions moved to another day are fine unless they cross neighbouring occurrences (`ErrorOccurrenceCrossingBoundary`) — in that case delete the occurrence and create a standalone single event (tag it with the foreign exception id).
- Syncing *to Google*: a Graph `exception` maps to a Google instance PATCH keyed by `originalStart`; a `cancelledOccurrences` entry / `@removed` occurrence maps to cancelling that Google instance.

### 4.5 Avoiding invitation / update / cancellation e-mails

Facts [DOC]: creating with attendees always sends invitations ("can't be configured"); PATCH sends updates; organizer DELETE sends cancellations; there is no `sendUpdates`/`SendInvitationsMode` equivalent. Microsoft Q&A confirms "This feature is currently not supported using graph API" with an open feedback item (https://learn.microsoft.com/en-us/answers/questions/1074414/create-an-event-but-dont-send-invitations; feedback: https://feedbackportal.microsoft.com/feedback/idea/c96a3e47-42d2-ec11-a7b6-000d3a54e061).

**Recommendation (confirmed):** Never write `attendees` to sync copies. The copy is then a plain appointment (`isOrganizer: true`, `attendees: []`, `responseStatus.response: organizer`, `isDraft: false`); nothing is ever mailed on create/update/delete. Render attendees (and organizer, response states, join URL) as text in `body` (and/or in a custom extended property for machine use). Also don't set `isOnlineMeeting`/`onlineMeetingProvider` (would create a Teams meeting); don't set `responseRequested`/`hideAttendees` (meaningless without attendees).

Unsupported workaround [COMMUNITY, risky]: Glen Scales describes creating the meeting with `isDraft: true`, then PATCHing two MAPI extended properties (PidTagMessageFlags and a second property) to false to leave draft state without sending, and manipulating `PidLidFInvited` (`Boolean {00062002-0000-0000-C000-000000000046} Id 0x8229`) for updates/deletes; he notes "viability and support aren't guaranteed" and mistakes send invitations (https://glenscales.substack.com/p/workarounds-for-sendinvitationsmode). Not recommended for a sync tool.

---

## 5. Tagging sync copies with metadata

### 5.1 Single-value extended properties (recommended) [DOC]

Sources: https://learn.microsoft.com/en-us/graph/api/resources/extended-properties-overview, https://learn.microsoft.com/en-us/graph/api/singlevaluelegacyextendedproperty-post-singlevalueextendedproperties, https://learn.microsoft.com/en-us/graph/api/singlevaluelegacyextendedproperty-get

- Id formats: `"{type} {guid} Name {name}"` (preferred, e.g. `"String {8ECCC264-6880-4EBE-992F-8888D2EEAA1D} Name TestProperty"`), `"{type} {guid} Id {id}"` (`"Integer {guid} Id 0x8012"`), `"{type} {proptag}"` (`"String 0x4001"` — only for predefined MAPI props; "Don't try to define a custom property using the proptag format"). Types seen: `String`, `Integer`, `Boolean`, `CLSID`, `SystemTime`, `Binary`, … and `StringArray`/`IntegerArray` for multi-value. "After you have chosen one format for the **id**, you should access that extended property by only that format." Generate **your own GUID** namespace.
- Create: inline on `POST /me/events` or `PATCH /me/events/{id}` with `"singleValueExtendedProperties":[{"id":"String {GUID} Name SyncSourceId","value":"google:abc123"}]`. Several at once allowed. Response does not echo them.
- Read (single item): `GET /me/events/{id}?$expand=singleValueExtendedProperties($filter=id eq 'String {GUID} Name SyncSourceId')` (URL-encode spaces). "This is currently the only way to get the singleValueLegacyExtendedProperty object." "You can't use the REST API to get all the extended properties of a specific instance in one call." Documented on `/me/events/{id}`; [VERIFY] `$expand=singleValueExtendedProperties(...)` on `/me/events` collections and `calendarView` works in practice per community usage but the doc lists only `/me/events/{id}` for events.
- Find by value: `GET /me/events?$filter=singleValueExtendedProperties/Any(ep: ep/id eq 'String {GUID} Name SyncSourceId' and ep/value eq 'google:abc123')`; string operators `eq`, `ne`, `contains`, `startswith`; numeric `eq ne ge gt le lt` (cast `ep/value` to `Edm.Int32`/`Edm.Guid`). "Filtering the string name (`Name`) in the **id** … is case-sensitive. Filtering the **value** property … is case-insensitive." "The filter is applied to all instances of the resource in the signed-in user's mailbox." The response "doesn't include the extended property" (combine with `$expand` if needed). Not available on delta (`$filter` unsupported there).
- Permissions: `Calendars.ReadWrite` to create, `Calendars.Read` to read; supported for personal accounts.
- Size: not documented; MAPI string properties are large but keep values short (an id and a small fingerprint). Named properties are a finite per-mailbox resource (quota ~32k named props) — use a **fixed** small set of property names (never user-/event-derived names). This caution is spelled out for open extensions ("MAPI named properties are a finite resource… Removing the extension doesn't remove the named property") and applies equally to extended properties (https://learn.microsoft.com/en-us/graph/api/resources/opentypeextension).
- Suggested schema: `String {GUID} Name SyncSourceId` = `<provider>:<calendarId>:<eventId>`; `String {GUID} Name SyncSourceICalUID`; `String {GUID} Name SyncFingerprint` (hash of normalized content you wrote, to detect local-vs-remote edits); `String {GUID} Name SyncTZ` (IANA zone); optional `Integer {GUID} Name SyncVersion`.

### 5.2 Open extensions (not recommended for lookup) [DOC]

Source: https://learn.microsoft.com/en-us/graph/api/resources/opentypeextension, https://learn.microsoft.com/en-us/graph/extensibility-overview

- `POST /me/events/{id}/extensions` with `{"@odata.type":"microsoft.graph.openTypeExtension","extensionName":"com.example.sync", ...custom}`; id becomes `Microsoft.OutlookServices.OpenTypeExtension.com.example.sync` for Outlook resources; read via `$expand=extensions($filter=id eq '…')`; update must resend all properties ("Otherwise, the unspecified properties are deleted").
- Comparison table: open extensions are **not filterable** ("Filterable: No"), limits "Two open extensions per creator app per resource instance; Max. of 2 Kb per open extension" (those two limits are footnoted for directory resources), "For Outlook resources, each open extension is stored in a MAPI named property". "Due to an existing service limitation, delegates can't create open extension-appended events in shared mailbox calendars. Attempts to do so will result in an `ErrorAccessDenied`." Separate throttling bucket: "Open and schema extensions service limits: 455 requests per 10 seconds per app per tenant" (https://learn.microsoft.com/en-us/graph/throttling-limits).
- Microsoft's general recommendation is open extensions for custom data, but for a sync client the need to **find** a copy by foreign id makes extended properties the right tool.

### 5.3 Encoding an id in the body — avoid as the primary key

Exchange rewrites HTML (3.2), Outlook users edit bodies, Teams inserts blobs; use at most as a human-visible footer. `transactionId` is returned on read if you set it, is immutable, and is not filterable — it can serve as a secondary breadcrumb but not as the lookup key.

---

## 6. Throttling, batching, paging [DOC]

Sources: https://learn.microsoft.com/en-us/graph/throttling-limits, https://learn.microsoft.com/en-us/graph/throttling, https://learn.microsoft.com/en-us/graph/json-batching, https://learn.microsoft.com/en-us/graph/paging

- Outlook service limits: "The Outlook service applies limits to each app ID and mailbox combination… Exceeding the limit for one mailbox doesn't affect the ability of the application to access another mailbox." **10,000 API requests in a 10-minute period**, **Four concurrent requests**, **150 megabytes (MB) upload (PATCH, POST, PUT) in a 5-minute period** (v1.0 and beta). Applies to event, eventMessage, calendar, calendarGroup, outlookCategory, attachment, etc.
- Global: 130,000 requests per 10 seconds per app across all tenants (irrelevant for one desktop user).
- 429 handling: response `429 Too Many Requests` with `Retry-After: <seconds>` and `{"error":{"code":"TooManyRequests",…}}`. "Wait the number of seconds specified in the `Retry-After` header. Retry the request. If the request fails again with a 429 … Continue to use the recommended `Retry-After` delay." "All the resources and APIs described in the Service-specific limits provide a `Retry-After` header except where indicated" (Outlook does). "If no `Retry-After` header is provided … implementing an exponential backoff retry policy." Also "Avoid immediate retries, because all requests accrue against your usage limits." Throttle-related headers: `x-ms-throttle-scope`, `x-ms-throttle-information`, `x-ms-throttle-limit-percentage` (only above 80 %).
- 503/504: treat as transient; exponential backoff with jitter; the delta/paging docs warn of replication delays. Don't retry non-idempotent POSTs blindly — use `transactionId`.
- JSON batching: `POST https://graph.microsoft.com/v1.0/$batch` `{ "requests": [ {id, method, url (relative, e.g. "/me/events/{id}?$expand=…"), headers, body}, …] }`, "limited to 20 individual requests"; per-request `headers` (put `Prefer` headers inside each sub-request); `dependsOn` for ordering ("Batch should be either fully sequential or fully parallel"); the batch returns 200 while individual `responses[].status` may be 429 — "Requests in a batch are evaluated individually against throttling limits… You should retry each failed request from the batch using the value provided in the `retry-after` response header from the JSON content… throttled requests that were part of a batch aren't retried automatically." Outlook: "Microsoft Graph sends the Outlook service up to four individual requests from the batch at a time, regardless of the target mailboxes … Since Microsoft Graph sends only up to four requests to run in parallel, the execution of that batch stays within Outlook's concurrency limits for the same mailbox"; with `dependsOn`, one request at a time, and "have up to four such batch requests run concurrently."
- Paging: follow `@odata.nextLink` verbatim ("Don't try to extract the `$skiptoken`"); "Different APIs might have different default and maximum page sizes"; calendarView `$top` 1–1000; delta uses `Prefer: odata.maxpagesize`; `/me/events` default page size is small (10 observed [COMMUNITY]); custom headers must be re-sent on each page.
- Practical budget for one mailbox: a 5-minute poll with 1–3 delta pages plus a handful of batched GETs is orders of magnitude below 10k/10 min; the binding constraint is **4 concurrent requests** → serialize writes, cap concurrency at 2–4.

---

## 7. Change notifications (webhooks) [DOC]

Sources: https://learn.microsoft.com/en-us/graph/change-notifications-delivery-webhooks, https://learn.microsoft.com/en-us/graph/api/resources/subscription

- "To use webhooks, you need to define a publicly accessible HTTPS-secured endpoint… If your endpoint isn't publicly accessible, Microsoft Graph doesn't send notifications." Validation: Graph POSTs `?validationToken=…`; respond `200`, `text/plain`, the decoded token, within 10 seconds. Notifications must be ACKed with 2xx within 3 seconds; endpoints marked slow/drop otherwise. `clientState` required to authenticate payloads.
- Max lifetime for "Outlook message, event, contact: **10,080 minutes (under seven days)**. For subscriptions with resource data (rich notification subscriptions), subscription lifetime is 1440 minutes (under one day)." (The older 4,230-minute figure no longer applies to Outlook resources; 4,230 remains for e.g. `todoTask`, `printer`, group conversations.) `expirationDateTime` under 45 minutes is bumped to 45 minutes. `Prefer: IdType="ImmutableId"` at subscription creation makes notifications carry immutable ids.
- `Calendars.Read.Shared`/`ReadWrite.Shared` "do not support subscribing to change notifications" on shared calendars.
- Conclusion for a desktop app: no stable public HTTPS endpoint → poll `calendarView/delta`. (A relay service could own subscriptions and push to clients, but that's a backend.)

---

## 8. Exchange on-premises, hybrid, and the EWS retirement

- Graph Outlook APIs serve Exchange Online mailboxes. Hybrid REST: "Effective July 2023, the ability to use these REST APIs in hybrid deployments is no longer available." (https://learn.microsoft.com/en-us/graph/hybrid-rest-support). On-prem mailboxes therefore need EWS (or the user's mailbox must be moved to Exchange Online). "EWS is not being retired on-prem." / "On-prem mailboxes may continue using EWS; cloud mailboxes must move to Graph." and hybrid coexistence after April 2027 requires Exchange Server SE ("only Exchange SE will support Graph for calls to Exchange Online") (https://techcommunity.microsoft.com/blog/exchange/exchange-online-ews-your-time-is-almost-up/4492361).
- Official timeline (https://learn.microsoft.com/en-us/exchange/clients-and-mobile-in-exchange-online/deprecation-of-ews-exchange-online, updated 2026-10-23): "**October 2026**: EWS starts to be disabled globally for all organizations… **April 2027**: EWS is fully disabled." Original announcement (Sep 19 2023): "on October 1, 2026, we will start blocking EWS requests from non-Microsoft apps to Exchange Online… there are no changes to EWS in Exchange Server" (https://devblogs.microsoft.com/microsoft365dev/retirement-of-exchange-web-services-in-exchange-online/ and the Tech Community mirror https://techcommunity.microsoft.com/blog/exchange/retirement-of-exchange-web-services-in-exchange-online/3924440). After Midnight Blizzard (Jan 2024) "The scope was also widened from third party applications to include all Microsoft applications."
- Mechanism ("Your Time is Almost Up", updated Oct 27 2026): "Any tenant with *EWSEnabled* still set to **Null** on October 1, 2026, will see the value changed to **False**" (staged, tenant by tenant, with "scream tests"); setting `EWSEnabled` to True by end of September 2026 excludes the tenant from the automatic change; with `EWSEnabled=True`, "Only Apps in the AppID Allow List allowed"; "Re-enabling EWS is possible until April 2027"; "Starting with **April 1, 2027**, EWS will be **fully and permanently disabled**… The ability to control *EWSEnabled* will be removed from tenant admins… There will be *no exceptions past April 2027*."
- Allow list (https://techcommunity.microsoft.com/blog/exchange/introducing-ewsallowedappids-preparing-for-the-final-phase-of-ews-retirement/4529471): `Set-OrganizationConfig -EwsAllowedAppIDs "11111111-2222-3333-4444-555555555555,aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"` ("This replaces the current value with the specified set of allowed applications"); read with `Get-OrganizationConfig -RetrieveEwsOperationAccessPolicy | Format-List EwsAllowedAppIDs`; "Changes to this list can take up to 24 hours to take effect"; after enforcement "setting EWSEnabled=True without an AppID allow list effectively becomes a block-all configuration"; Microsoft pre-populates lists from each tenant's usage reports for tenants that haven't created one; the list "takes precedence" over the older `EwsApplicationAccessPolicy` ("An app will have to pass both checks"). Recovery steps if apps stopped working: `Get-OrganizationConfig | Fl EWSEnabled`, `Set-OrganizationConfig -EWSEnabled $true` (effective in <1 h, up to 4 h), "The steps above will work only temporarily (until April 2027)" (https://techcommunity.microsoft.com/blog/exchange/exchange-online-ews-application-stopped-working-do-this-/4566215).
- Takeaway: don't build an EWS path for Exchange Online. For on-prem (Exchange 2016/2019/SE) you'd need EWS with Basic/NTLM or on-prem OAuth — out of scope for Graph; detect by autodiscover / failed Graph calls and tell the user.

---

## 9. Known gotchas for sync clients (with sources)

1. **IDs change on move** unless `Prefer: IdType="ImmutableId"` is sent on *every* request (create, read, delta, instances). Immutable IDs still change on archive-mailbox moves and export/import. IDs are case-sensitive. (https://learn.microsoft.com/en-us/graph/outlook-immutable-id)
2. **calendarView(/delta) returns occurrences individually; no series master in the feed.** Occurrences carry `seriesMasterId`, `originalStart`, `type`, and `recurrence: null`. Read the master separately for `recurrence`. Exceptions are separate items with `type: exception`. [DOC + Q&A https://learn.microsoft.com/en-us/answers/questions/5727433/about-recurrance-event-syncing-from-outlook-to-my]
3. **`@removed` is ambiguous**: "Events that are *outside* the date range and that have been added, deleted, or updated since the previous **delta** call" also show up as `@removed … reason: deleted`. Verify with a GET (404 = truly deleted) before deleting the counterpart. (https://learn.microsoft.com/en-us/graph/api/event-delta)
4. **Delta window is frozen in the token; `$select/$filter/$expand` unsupported; headers must be re-sent each page; tokens expire unpredictably (cache-based) → handle `410 Gone`/`syncStateNotFound` by full resync; replays and duplicates within a round are normal.** (delta-query-overview)
5. **`createdDateTime`/`lastModifiedDateTime` come back as `0001-01-01T00:00:00Z` with `$select` on calendarView** unless you omit `$select` or add `changeKey`. [DOC + COMMUNITY 1055836]
6. **`lastModifiedDateTime`/`changeKey` move for non-content reasons** (attendee responses tracked on the organizer's item, Outlook touching the item, Teams blob refresh). Don't use them alone as "content changed"; compute a fingerprint over the fields you actually sync (subject, start/end+zone, isAllDay, location.displayName, normalized body text, showAs, sensitivity, categories, recurrence, reminder). [inference from the event model; changeKey "changes every time the event is changed"]
7. **Exchange rewrites HTML bodies** (wraps fragments in `<html><head><meta …></head><body>`, may add Word/Outlook markup). Compare normalized plain text (`Prefer: outlook.body-content-type="text"`) or `bodyPreview`, and store the fingerprint of what you wrote. [DOC examples in user-post-events / singlevalue… post]
8. **All-day events**: must be midnight-to-midnight in one zone; returned at `T00:00:00` with only the zone *label* changing under `Prefer: outlook.timezone` → treat as dates; UTC-created all-day items reported to appear shifted to other viewers. [DOC + COMMUNITY 1382503 / 1152986]
9. **Time zone names**: Windows names by default; IANA accepted for the canonical list (one per Windows zone; `Europe/Vienna` not listed, `Europe/Berlin` is); `originalStartTimeZone` returns Windows names; `tzone://Microsoft/Custom` for legacy custom zones. Persist your own IANA zone. [DOC datetimetimezone/event]
10. **Invitations cannot be suppressed**; attendee writes, updates and organizer deletes e-mail people. Keep copies attendee-free. [DOC]
11. **Online meetings**: `isOnlineMeeting`/`onlineMeetingProvider` are effectively write-once; `onlineMeetingUrl` is deprecated (use `onlineMeeting.joinUrl`); body carries the Teams blob. [DOC]
12. **Categories**: `categories` are display-name strings; colors live in the user's master list (`GET/POST /me/outlook/masterCategories`, which needs `MailboxSettings.Read/ReadWrite`, not Calendars.*); assigning a name not in the master list is accepted but renders uncolored [COMMUNITY]; `displayName` must be unique; max 25 colors. (https://learn.microsoft.com/en-us/graph/api/resources/outlookcategory)
13. **Private items in shared/delegated calendars**: `read`/`write` roles exclude private events' details; a delegate without private access on a calendar containing a private recurring series with a modified occurrence can make **the whole `calendarView` request fail with `ErrorItemNotFound`** [COMMUNITY https://learn.microsoft.com/en-us/answers/questions/1125686/graph-api-calendarview-delegated-itemnotfound-reoc]; check `canViewPrivateItems`; room calendars may strip `sensitivity: private` (`RemovePrivateProperty`). Open extensions can't be created by delegates on shared mailbox calendars (`ErrorAccessDenied`).
14. **Shared calendar IDs** differ between the owner's mailbox and the recipient's local copy; reading via `/users/{owner}/calendar` needs `Calendars.Read.Shared`; delta/webhooks are not supported for the shared-permission path. [DOC outlook-get-shared-events-calendars]
15. **Occurrence edits are constrained** (`ErrorOccurrenceCrossingBoundary`); re-expanding a series drops exceptions (Outlook semantics). [DOC event-update]
16. **`iCalUId` is per-occurrence** in Graph and shared across all attendees' copies of a meeting — good for matching a Google-imported invitation to its Exchange copy, bad as a per-row key. [DOC]
17. **Attendee cap 500**; the 2,500 figure is for other limits. [DOC event resource]
18. **Personal accounts**: no app-only, no Teams, occasional `/me/calendars` instability; `Calendars.ReadWrite.Shared` unavailable. [DOC/COMMUNITY]
19. **Consent surprises**: default-policy tenants block self-consent to Calendars.* even for same-tenant apps; multitenant unverified apps trigger step-up (AADSTS90094). Plan for an admin-consent flow (`https://login.microsoftonline.com/{tenant}/adminconsent?client_id=…`) and clear UX. [DOC manage-app-consent-policies, configure-risk-based-step-up-consent]
20. **Throttling inside batches** isn't auto-retried; concurrency per mailbox is 4. [DOC]
21. **`transactionId`** fails on GCC High (national cloud) with 400; not an issue for the global cloud. [COMMUNITY 1062749]
22. **Infinite update loops**: if you write back everything you read, Outlook's normalization makes your copy look "changed" again. Fingerprint what you wrote; skip writes when the fingerprint of the remote matches. [Q&A 5727433 moderator note; §9.6–7]

---

## Appendix A — Minimal request cookbook

```
# Interactive sign-in (system browser → loopback listener)
GET https://login.microsoftonline.com/organizations/oauth2/v2.0/authorize
  ?client_id={clientId}&response_type=code&redirect_uri=http%3A%2F%2Flocalhost%2Fcallback
  &response_mode=query&scope=openid%20profile%20offline_access%20User.Read%20Calendars.ReadWrite
  &state={random}&code_challenge={S256(verifier)}&code_challenge_method=S256&prompt=select_account

POST https://login.microsoftonline.com/organizations/oauth2/v2.0/token
  client_id=…&grant_type=authorization_code&code=…&redirect_uri=http://localhost/callback
  &code_verifier=…&scope=openid profile offline_access User.Read Calendars.ReadWrite

POST …/token  client_id=…&grant_type=refresh_token&refresh_token=…&scope=…

# Device code fallback
POST https://login.microsoftonline.com/organizations/oauth2/v2.0/devicecode  client_id=…&scope=…
POST …/token  grant_type=urn:ietf:params:oauth:grant-type:device_code&client_id=…&device_code=…

# Calendars
GET https://graph.microsoft.com/v1.0/me/calendars?$select=id,name,isDefaultCalendar,canEdit,canViewPrivateItems,owner,isSharedWithMe,hexColor

# Initial delta round for a window (repeat nextLink; keep deltaLink)
GET https://graph.microsoft.com/v1.0/me/calendars/{calId}/calendarView/delta?startDateTime=2026-10-28T00:00:00Z&endDateTime=2027-01-03T00:00:00Z
  Prefer: odata.maxpagesize=200
  Prefer: outlook.timezone="UTC"
  Prefer: IdType="ImmutableId"

# Master details + tag (batched)
GET /me/events/{masterId}?$select=id,iCalUId,subject,recurrence,start,end,originalStartTimeZone&$expand=singleValueExtendedProperties($filter=id eq 'String {GUID} Name SyncSourceId')
  Prefer: IdType="ImmutableId"

# Find a copy by foreign id
GET /me/events?$filter=singleValueExtendedProperties/Any(ep: ep/id eq 'String {GUID} Name SyncSourceId' and ep/value eq 'google:cal1:evt42')&$select=id,subject,start,end

# Create a copy (no attendees!)
POST /me/calendars/{calId}/events
  Prefer: IdType="ImmutableId"
{
  "transactionId": "{uuid}",
  "subject": "…", "body": {"contentType":"text","content":"…\n\nAttendees: …"},
  "start": {"dateTime":"2026-11-10T09:00:00","timeZone":"W. Europe Standard Time"},
  "end":   {"dateTime":"2026-11-10T10:00:00","timeZone":"W. Europe Standard Time"},
  "isAllDay": false, "showAs": "busy", "sensitivity": "normal",
  "location": {"displayName":"…"}, "isReminderOn": false, "categories": ["…"],
  "recurrence": {"pattern":{"type":"weekly","interval":1,"daysOfWeek":["monday"],"firstDayOfWeek":"monday"},
                 "range":{"type":"endDate","startDate":"2026-11-10","endDate":"2026-12-31"}},
  "singleValueExtendedProperties": [
    {"id":"String {GUID} Name SyncSourceId","value":"google:cal1:evt42"},
    {"id":"String {GUID} Name SyncFingerprint","value":"sha256:…"},
    {"id":"String {GUID} Name SyncTZ","value":"Europe/Vienna"}
  ]
}

# Exceptions / deletions of one occurrence
GET    /me/events/{masterId}/instances?startDateTime=2026-11-16T00:00:00Z&endDateTime=2026-11-18T00:00:00Z&$select=id,originalStart,type
PATCH  /me/events/{occurrenceId}   {"start":…,"end":…,"subject":"…"}
DELETE /me/events/{occurrenceId}

# Batch (≤20; Outlook runs ≤4 concurrently)
POST https://graph.microsoft.com/v1.0/$batch
{"requests":[{"id":"1","method":"GET","url":"/me/events/{id}?$expand=…","headers":{"Prefer":"IdType=\"ImmutableId\""}}, …]}
```

## Appendix B — Source index

Identity: v2-oauth2-auth-code-flow; reply-url; refresh-tokens; v2-oauth2-device-code; quickstart-register-app; how-to-add-redirect-uri; reference-microsoft-graph-app-manifest; supported-accounts-validation; scopes-oidc; permissions-consent-overview; configure-user-consent; user-admin-consent-overview; manage-app-consent-policies; configure-permission-classifications; configure-risk-based-step-up-consent; publisher-verification-overview; application-consent-experience; users-default-permissions; create-new-tenant; msal/objc/redirect-uris-ios, install-and-configure-msal, customize-webviews; troubleshoot AADSTS7000218.
Graph calendar: permissions-reference; user-list-calendars; resources/calendar; resources/calendarpermission; calendar-list-calendarview; user-list-events; event-get; event-delta (v1.0 & beta); delta-query-events; delta-query-overview; resources/event; resources/datetimetimezone; outlookuser-supportedtimezones; outlook-immutable-id; resources/recurrencepattern; resources/recurrencerange; outlook-schedule-recurring-events; user-post-events; event-update; event-delete; event-cancel; event-list-instances; outlook-get-shared-events-calendars; outlook-create-event-in-shared-delegated-calendar; resources/attendee; resources/itembody; resources/outlookcategory; resources/extended-properties-overview; singlevaluelegacyextendedproperty-get; singlevaluelegacyextendedproperty-post-singlevalueextendedproperties; resources/opentypeextension; extensibility-overview; throttling-limits; throttling; json-batching; paging; resources/subscription; change-notifications-delivery-webhooks; hybrid-rest-support.
EWS: learn.microsoft.com/exchange/…/deprecation-of-ews-exchange-online; techcommunity 3924440, 4492361, 4529471, 4566215; devblogs retirement post.
Community: Q&A 1074414, 1055836, 1382503, 1152986, 5727433, 1125686, 1062749, 12689659; glenscales.substack.com/p/workarounds-for-sendinvitationsmode; dev.to/yhzhu/… EspoCRM article.
