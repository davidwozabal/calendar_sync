# Microsoft 365 setup: creating the app registration

CalendarSync talks to Exchange Online through the Microsoft Graph API. Graph only accepts
requests from a registered application, so you create one (free, no subscription needed)
and paste its ID into CalendarSync. Nothing is uploaded anywhere: the registration just
tells Microsoft "this client ID may ask users for calendar access".

> Background: Exchange Web Services (EWS), the older protocol used by Apple Calendar, is
> being switched off in Exchange Online (disabled by default since 1 October 2026,
> permanently gone on 1 April 2027), so Graph is the only durable option.

## Where to register

You have two choices:

| Register in… | How | Consent |
|---|---|---|
| **Your work/school tenant** (recommended if allowed) | Sign in to https://entra.microsoft.com with your work account | App is "from your organisation". Whether you can consent yourself depends on your tenant's user-consent policy (see below). |
| **A personal tenant** | Sign in to https://portal.azure.com with a personal Microsoft account; a free "Default Directory" is created | Register as *multitenant + personal accounts*. Corporate tenants treat this as an external, unverified app and usually require admin consent. |

For a personal outlook.com calendar, register in the personal tenant and use tenant
`consumers` (or `common`) in CalendarSync.

## Steps (Entra admin center)

1. Open https://entra.microsoft.com → **Identity → Applications → App registrations →
   New registration**.
2. Name: `CalendarSync` (anything you like).
3. Supported account types: *Accounts in this organizational directory only* when
   registering in your work tenant; otherwise *Accounts in any organizational directory
   and personal Microsoft accounts*.
4. Redirect URI: platform **Mobile and desktop applications**, custom URI
   `http://localhost/callback`
   (Microsoft treats `http://localhost` specially: any port is accepted, which the app
   needs because it listens on a random port during sign-in).
5. Click **Register**. Copy the **Application (client) ID** and the **Directory (tenant)
   ID** from the Overview page.
6. **API permissions** → *Add a permission* → *Microsoft Graph* → *Delegated* → add
   `Calendars.ReadWrite`, `User.Read`, `offline_access` (and `openid`, `profile`).
   No application permissions and no client secret are needed.
7. If the page shows **Grant admin consent for <tenant>** and you are allowed to click
   it, do so. Otherwise see "Need admin approval" below.

*Allow public client flows* can stay off, because the app only uses the authorization code
flow with PKCE. Turn it on only if sign-in fails with error `AADSTS7000218`.

## In CalendarSync

Settings → Accounts → Microsoft 365: paste the client ID, enter the tenant (your
Directory ID, or `organizations`, `consumers`, `common`) and click **Sign In…**. The
browser opens, you sign in, and the page says "Signed in". The tokens are stored in your
login keychain; Microsoft refresh tokens stay valid as long as they are used at least
every 90 days (the app refreshes them automatically).

## "Need admin approval"

Microsoft's default user-consent policy for new tenants explicitly excludes the
`Calendars.*` permissions from what users may consent to themselves, even for apps
registered inside the tenant. If you see this screen:

- Ask your IT administrator to grant consent for the app registration (they open the
  registration → API permissions → *Grant admin consent*). It is a one-time, low-risk
  action: the permission is **delegated**, i.e. the app can only ever access the calendar
  of the user who signs in, from that user's Mac.
- If you registered the app in a personal tenant, administrators may prefer that you
  re-register it inside the work tenant first.
- Alternatively, an administrator can register the app themselves and give you the
  client ID.

## Blocked by your organisation's security rules

Organisations can restrict access with Conditional Access rules. These are separate from
consent and no setting in this app or in the registration can change them. A strict tenant
can show any of the following on a Mac that is not enrolled in device management:

| What you see | What it means |
|---|---|
| `"errorCode":"401"`, "Error loading your content" on entra.microsoft.com | Your account may not view the admin center, so you cannot create the registration there. |
| "Set up your device to get access" | The rule requires a managed device. *Continue* leads towards enrolling your Mac in the organisation's device management, which gives its IT administrative influence over the Mac. That is your decision, and it does not create a registration. |
| "You cannot access this right now" | A rule refused this combination of app, device or location, even though your sign-in succeeded. *More details* shows a correlation ID that IT can look up. |
| "Authentication could not be completed" on `http://localhost:…` | Only the Azure CLI's generic reply after one of the screens above. It is not a separate problem. |

The Azure CLI can create a registration when only the portal is restricted, but it is subject
to the same rules, and many organisations restrict it specifically. Please do not try to route
around such a rule, for example by signing in on a managed computer and using the token on
another device.

## Scopes the app requests

`openid profile offline_access User.Read Calendars.ReadWrite` – read your name/e-mail,
keep you signed in, and read/write your own calendars. Nothing else.
