# Google setup: creating the OAuth client

CalendarSync uses the Google Calendar API with an OAuth client that you create in your
own (free) Google Cloud project. The client ID and "secret" only identify the app; for
desktop apps Google itself documents that the secret is not actually confidential.

## Steps (Google Cloud Console)

1. Go to https://console.cloud.google.com and create a project (e.g. `CalendarSync`).
2. **Enable the API**: APIs & Services → Library → *Google Calendar API* → Enable
   (direct link: https://console.cloud.google.com/flows/enableapi?apiid=calendar-json.googleapis.com).
3. **Consent screen**: APIs & Services → *Google Auth Platform* (older UI: *OAuth consent
   screen*) → Branding → *Get started*:
   - App name `CalendarSync`, your e-mail as support and developer contact.
   - Audience/user type: **External** (the only option for a normal Gmail account).
4. **Data access / scopes**: add the two scopes the app requests:
   - `https://www.googleapis.com/auth/calendar.events`
   - `https://www.googleapis.com/auth/calendar.calendarlist.readonly`
5. **Audience → Publish app** (publishing status *In production*).
   This matters: while the app is in *Testing*, Google expires every sign-in after
   **7 days** and you would have to sign in again weekly. Publishing does **not** require
   Google's verification review; you simply get a warning screen during sign-in (see
   below). Verification is only needed if you wanted to distribute the client to many
   users.
6. **Create the client**: Clients (older UI: Credentials → Create credentials → OAuth
   client ID) → Application type **Desktop app** → name it → Create. Copy the
   **Client ID** and **Client secret**. No redirect URI needs to be registered for
   desktop clients; the app uses the loopback address `http://127.0.0.1:<port>/callback`.

## In CalendarSync

Settings → Accounts → Google: paste client ID and secret, click **Sign In…**. In the
browser:

1. Choose the Google account.
2. On "Google hasn't verified this app" click **Advanced → Go to CalendarSync (unsafe)**.
   (It is your own client; "unverified" only means you did not go through Google's
   review for public distribution.)
3. Allow the two permissions. The page then says "Signed in".

## Notes

- Refresh tokens are long-lived but Google revokes them after six months without use,
  on password changes for some scopes, or if more than 100 tokens exist for the same
  client and account. The app then asks you to sign in again.
- Quotas are generous for one user (600 requests/minute per user); a sync run needs a
  handful of requests plus one per changed event.
- Copies are written with `sendUpdates=none` and without attendees, so Google never sends
  invitation e-mails for them.
