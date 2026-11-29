# Setup through Apple Calendar (recommended)

This connection needs no developer registration on either side. macOS already knows how to talk
to Exchange and Google, so CalendarSync simply works with the calendars Apple Calendar shows.

1. Open **System Settings, Internet Accounts**.
2. Click **Add Account**, choose **Microsoft Exchange**, enter your name and address, and choose
   **Sign In** (not Configure Manually). Log in and leave **Calendars** switched on.
3. Do the same with **Google**. The browser window that opens is Google's normal login.
4. Open Apple Calendar once and check that current events from both accounts appear.
5. Start CalendarSync. When macOS asks whether it may access your calendars, click **Allow**.
6. In **Settings, Calendars**, choose your work calendar and your main Google calendar. The number of
   events shown next to each name helps to tell similar calendars apart. Use **Add Calendar** for any
   further calendar that should sync with the work calendar, and pick a direction for each.
7. In **Settings, Content & Privacy**, decide what the copies show in each direction.
8. In **Settings, Sync**, click **Preview (dry run)** and read what would happen. Copies to be created
   come first in the list, events that are left alone follow.
9. Click **Sync Now**. Automatic syncing starts only after this first manual sync.

Changed your mind? **Settings, Advanced, Remove All Copies** deletes every copy from all calendars
and leaves your own events alone. Automatic syncing then waits for your next Sync Now. This is also the
way to choose other calendars: once copies exist, the choice of calendars is locked until they are removed.

## What the app will and will not do

- **A copy is never copied back.** Copies carry a marker, and the app also keeps a list of its pairs.
- **Edits go both ways.** If you edit a copy, the change goes to the original on the next sync: the time,
  and the title and location if the copy shows them. Copies in the work calendar show only "Busy" by
  default, so only their time carries back, and a title typed on one is undone. To change that, choose
  the real title under Content & Privacy, or switch write-back off for one direction there.
- **Meetings with other people are never changed,** so nobody gets an email. If you edit the copy of such
  a meeting, the copy is put back.
- **Notes do not carry back,** because servers reformat notes on their own.
- **Nothing is deleted without your say.** If you delete an event that has a copy, or the copy of an
  event, the other one stays where it is. The menu bar icon then shows a minus sign, and the Sync tab
  lists the event with two buttons: delete the other one too, or keep it. If you allow notifications
  for CalendarSync, every such event also gets a notification of its own with the same two answers. A
  kept event stays in its calendar and is no longer synced. A meeting with other people is never deleted.
- If asking is too much, **Settings, Sync, Conflicts and deletions** lets the app remove the copy of a
  deleted original by itself, and lets you choose what happens when a copy is deleted.
- Automatic sync stops if it would create more than 30 copies at once, or write back more than 10 edited
  copies at once, in case another tool is at work. A manual Sync Now has no such limit, so check the
  preview first.
- To start small, set **Days into the future** to 10 for your first sync and raise it later. Press Sync
  Now yourself after raising it, because that may be more than automatic sync creates at once.

## More than one calendar

The work calendar is the hub. Under **Settings, Calendars** every other calendar gets a direction:

- **Both ways.** New events are copied in both directions. This is the usual choice for your main
  Google calendar.
- **Into the work calendar only.** Its events appear in the work calendar, and nothing from work is
  copied into it. This suits a shared family calendar.
- **Out of the work calendar only.** Work events are copied into it, and nothing comes back.

What the copies show is set per calendar and per direction under **Settings, Content & Privacy**, and so
is whether an edit on a copy goes back to the original. With "Into the work calendar only" and edits
going back, you can correct a family event from your work calendar, while your meetings stay out of the
family calendar.

- A copy never travels on. Family events in the work calendar do not reach your main Google calendar,
  and events from there do not reach the family calendar.
- An event that is in two of your calendars appears once in the work calendar.
- A calendar you add, or whose direction you change, starts with your next **Sync Now**, so that you
  can look at the preview first.
- **Remove…** takes a calendar out of the sync and deletes the copies made for it. Your own events stay.
- A read-only calendar, such as a holiday calendar, can only be copied into the work calendar.
- Switching a direction off leaves the copies it made where they are.

## Things to know

- **The Exchange connection depends on macOS and your organisation.** Apple Calendar still uses
  Exchange Web Services (EWS), which Microsoft turned off by default for Exchange Online in
  October 2026 and will remove on 1 April 2027. It works as long as your organisation keeps EWS on
  for Apple's app. Apple says a future macOS 27 update moves Calendar to Microsoft Graph.
- **CalendarSync cannot tell when that connection has stopped.** It only sees what Apple Calendar
  has stored. If Apple Calendar stops updating, the sync keeps running on old data. If events stop
  arriving, open Apple Calendar and check for an account error.
- **Copies carry a short marker.** EventKit has no hidden metadata, so a copy's notes end with a
  line such as `[CalendarSync:a:3f2a9c1e0b7d4a55]`, or `[CalendarSync:family:b:3f2a9c1e0b7d4a55]` for a
  copy made for an added calendar. It lets the app recognise its own copies even
  after losing its database. Please leave it in place.
- **Private events are not detected, and copies cannot be marked private.** Apple Calendar offers no
  way to do either. Anyone who can read a calendar can read what its copies show, so copies in your
  work calendar default to the title "Busy" with no details. Change that under Content & Privacy.
- **Writes arrive shortly after.** A copy lands in Apple Calendar's local store first and reaches the
  server on the next account sync. You can set how often that happens in Apple Calendar's settings.
- **After rebuilding the app, macOS asks for calendar access again**, because the app has no
  permanent signature. An app you leave installed keeps its permission.

## If a calendar is already mirrored

Older sync tools leave events behind that exist on both calendars, and they may still be running.

**Avoid a cycle.** Syncs must not form a closed circle. For example, with Google and a third
calendar linked by one tool, that calendar and work linked by another, and CalendarSync linking work and
Google, every work event travels around the circle and comes back as a second entry. CalendarSync never copies such an echo again, so
the circle cannot grow, but it cannot stop the other tools. Remove one link before your first sync. A
star around one calendar has no circle and works fine.

**Leftovers.** An event that is already on the other calendar is left alone for good: it is neither
copied nor changed, not even if one of the two changes later. Besides identical events this covers the
same time or start with a similar title, and events in other calendars of that account. When both are
part of a series, it holds for the whole series. The preview lists these
events. Since they no longer update, you may want to delete the entry you do not need. After that,
**Settings, Advanced, Reset Sync State** makes the app look at the remaining one again, so that it gets a
proper copy on the next sync.
