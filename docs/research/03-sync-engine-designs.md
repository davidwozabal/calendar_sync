# Calendar synchronisation engines: design patterns for a two-way Microsoft 365 (Graph) <-> Google Calendar sync

Research date: 2026-11-04. Sources were read via the GitHub raw endpoints, the projects' documentation sites, and the Microsoft Graph / Google Calendar API reference. Where a statement is an inference rather than something the source states, it is marked *(inferred)*.

Downloaded source snippets used for verbatim quotes are kept in
`/private/tmp/claude-501/-Users-davidwozabal-git-calendar-sync/d7c7d07d-74c3-4ec3-9c33-f72d8a16b85c/scratchpad/research/src/`.

Table of contents

1. Outlook CalDav Synchronizer (OCS) - the GenSync engine
2. vdirsyncer - status-database algorithm
3. inovex/CalendarSync - stateless one-way source/sink
4. keeper.sh
5. DAVx5 - CalDAV client algorithm
6. SYNAPSE (syn-cal) and gboeing/outlook-to-google-calendar
7. Platform facts that constrain the design (Graph, Google Calendar API)
8. Recommended two-way sync algorithm for the Swift app
9. Source index

---

## 1. Outlook CalDav Synchronizer (OCS)

Repo: https://github.com/aluxnimm/outlookcaldavsynchronizer (AGPL-3.0, C#). The generic engine lives in the `GenSync` project; the Outlook/CalDAV specifics in `CalDavSynchronizer/Implementation`. Docs: https://caldavsynchronizer.org/documentation/ and https://sourceforge.net/p/outlookcaldavsynchronizer/wiki/Home/.

### 1.1 Synchronisation modes and conflict resolution (what the user configures)

`CalDavSynchronizer/Implementation/SynchronizationMode.cs` (verbatim enum):

```csharp
public enum SynchronizationMode
{
    ReplicateOutlookIntoServer,
    MergeOutlookIntoServer,
    ReplicateServerIntoOutlook,
    MergeServerIntoOutlook,
    MergeInBothDirections
}
```

`CalDavSynchronizer/Implementation/ConflictResolution.cs`:

```csharp
public enum ConflictResolution { OutlookWins, ServerWins, Manual, Automatic }
```
(`Manual` exists in the enum but is not wired in the factory; it throws `NotImplementedException` - see 1.5.)

Documented semantics (https://caldavsynchronizer.org/documentation/):

- Outlook -> Server (Replicate): "syncronize everything from Outlook to the server (one way)".
- Outlook -> Server (Merge): "synchronize everything from Outlook to the server but don't change events created on the server".
- Outlook <- Server (Replicate/Merge): mirror images of the above.
- Outlook <-> Server (Two-Way): "Two-Way synchronization between Outlook and the server with one of the following conflict resolution".
- Conflict resolution (two-way only):
  - Outlook Wins: "If an event is modified in Outlook and in the server since last snyc, use the Outlook version." and "If an event is deleted in Outlook and modified in the server, also delete it in the server."
  - Server Wins: "...use the server version." and "If an event is deleted in Outlook and modified in the server, recreate it in Outlook."
  - Automatic: "If event is modified in Outlook and in the server since last snyc, use the last recent modified version." Server deletions remove the Outlook copy; Outlook deletions of server-modified events remove the server copy.

Defaults for a new profile (`CalDavSynchronizer/ProfileTypes/ProfileTypeBase.cs`, verbatim):

```csharp
ConflictResolution = ConflictResolution.Automatic,
DaysToSynchronizeInTheFuture = 365,
DaysToSynchronizeInThePast = 60,
SynchronizationIntervalInMinutes = 30,
SynchronizationMode = SynchronizationMode.MergeInBothDirections,
...
IsChunkedSynchronizationEnabled = true,
ChunkSize = 100,
ServerAdapterType = ServerAdapterType.WebDavHttpClientBased,
```

Other documented options: "Synchronization interval (minutes)" ("Manual only" disables the timer; "Synchronize now" menu item), "Synchronize items immediately after change" ("Trigger a partial synchronization run immediately after an item is created, changed or deleted in Outlook", with a 10 s delay), "Use time range filter" with "Synchronization timespan past/future (days)", "Use WebDAV collection sync" (RFC 6578; "You can't use the time range filter together with WebDAV collection sync"), "Perform synchronization in chunks" + "Chunk size" ("to avoid OutOfMemoryEceptions", enabled by default).

### 1.2 The relation (mapping) store - what is persisted per pair

`GenSync/EntityRelationManagement/IEntityRelationData.cs` (verbatim, trimmed):

```csharp
/// Describes the relation between an entity in the A repository and an entity in the B repository
/// <remarks>The implementig type has to be XML-Serializable!!!</remarks>
public interface IEntityRelationData<out TAtypeEntityId, out TAtypeEntityVersion, out TBtypeEntityId, out TBtypeEntityVersion>
{
    TAtypeEntityId AtypeId { get; }
    TAtypeEntityVersion AtypeVersion { get; }
    TBtypeEntityId BtypeId { get; }
    TBtypeEntityVersion BtypeVersion { get; }
}
```

That is the entire per-pair record: **id on A, version on A, id on B, version on B**. There is no content fingerprint. Concrete types:

- Events (`CalDavSynchronizer/Implementation/Events/OutlookEventRelationData.cs`): `IEntityRelationData<AppointmentId, DateTime, WebResourceName, string>` -> A id = `AppointmentId { EntryId, GlobalAppointmentId }` (equality is **EntryId only**, ordinal; see `AppointmentId.cs`), A version = Outlook `LastModificationTime` in UTC, B id = `WebResourceName` (the CalDAV href), B version = the ETag string.
- Google contacts via native API (`GoogleContacts/GoogleContactRelationData.cs`): `IEntityRelationData<string, DateTime, string, GoogleContactVersion>` where `GoogleContactVersion { [XmlAttribute("c")] ContactEtag; [XmlAttribute("p")] PhotoEtag }` and the comparer only compares `ContactEtag` (`GoogleContactVersionComparer.cs`).
- Google tasks (`GoogleTasks/GoogleTaskRelationData.cs`): `IEntityRelationData<string, DateTime, string, string>` (Outlook EntryId / LastModificationTime vs Google task id / etag string).

Persistence (`GenSync/EntityRelationManagement/EntityRelationDataAccess.cs`): XML file via `XmlFileDataAccess<List<TEntityRelationData>>`; `private const string s_relationStorageName = "relations.xml";` stored in a per-profile data directory (`{prefix}_relations.xml` for secondary stores). `LoadEntityRelationData()` returns `null` when the file is missing (-> "initial sync" path). The docs note that switching between native API and CardDAV "clears the sync cache" and triggers a full initial sync, i.e. the relation file is simply deleted and rebuilt.

State tokens (`StateTokens.cs`): `class StateTokens<TA,TB> { AToken; BToken }` - used to persist the WebDAV `sync-token` between runs (`IStateTokenDataAccess`, `StateTokensDataAccess.cs`).

### 1.3 Change detection

`GenSync/EntityState.cs`:

```csharp
public enum EntityState { ChangedOrAdded, Deleted, Unchanged }
```

Version-based detection (`GenSync/EntityRepositories/VersionAwareEntityStateCollection.cs`, verbatim core):

```csharp
public (EntityState State, TEntityVersion RepositoryVersion) RemoveState(TEntityId id, TEntityVersion knownVersion)
{
    if (_repositoryVersionById.TryGetValue(id, out var repositoryVersion))
    {
        _repositoryVersionById.Remove(id);
        if (_versionComparer.Equals(knownVersion, repositoryVersion))
            return (EntityState.Unchanged, repositoryVersion);
        else
            return (EntityState.ChangedOrAdded, repositoryVersion);
    }
    else
    {
        return (EntityState.Deleted, repositoryVersion);
    }
}
public Dictionary<TEntityId, TEntityVersion> DisposeAndGetLeftovers() => _repositoryVersionById;
```

So: each repository returns the *list of (id, version)* for everything currently in scope; for every known relation the stored version is compared with the current one (`Unchanged`/`ChangedOrAdded`), an id missing from the list is `Deleted`, and what is left over after all relations were consumed is "Added". Duplicated ids in a repository response are logged and ignored.

- Outlook versions: `OutlookEventRepository.GetVersions` -> `EntityVersion.Create(id.Id, appointment.LastModificationTime.ToUniversalTime())`. Comparison is exact UTC equality (`Scheduling/DateTimeEqualityComparer.cs`: `xUtc == yUtc`); there is no tolerance.
- CalDAV versions: `CalDavDataAccess.GetEventVersions(range)` issues a `REPORT calendar-query` (Depth 1) asking only for `<D:getetag/>` with a `<C:comp-filter name="VEVENT">` and an optional `<C:time-range start=".." end=".."/>` (format `yyyyMMddTHHmmssZ`); `GetVersions(ids)` uses `calendar-multiget` with `getetag`. Version == quoted ETag.
- WebDAV collection sync (`CalDavSynchronizer/Implementation/WebDavCollectionSyncEntityStates.cs`): built from a `REPORT sync-collection` result; an id in the changed/added list is compared against the known version (`Unchanged` if equal, else `ChangedOrAdded`), an id in the deleted set returns `(EntityState.Deleted, null)`, and an id *not mentioned* returns `(EntityState.Unchanged, null)`. Leftovers of the changed list are new server items. The REPORT body uses `<D:sync-token>`, `<D:sync-level>1</D:sync-level>`, `<D:prop><D:getetag/></D:prop>`; a response with `D:status` 404 marks a deletion; a 403 whose body contains `D:error/D:valid-sync-token` makes the client log and recurse with an empty token (full sync) (`DataAccess/WebDavDataAccess.cs`). Capability detection is a Depth-0 PROPFIND for `supported-report-set` containing `sync-collection`.

### 1.4 The generic two-way algorithm (`GenSync/Synchronization/Synchronizer.cs`)

Full run `Synchronize(logger, context)`:

1. `knownEntityRelations = _entityRelationDataAccess.LoadEntityRelationData()` (null -> empty) and `_stateTokenDataAccess.LoadKnownStateTokens()`.
2. Start both repository state fetches concurrently (`GetFullRepositoryState(knownIds, token)` -> `(aStates, newAToken)`, `(bStates, newBToken)`).
3. `CreateEntitySyncStateContexts`: for each known relation `aStates.RemoveState(rel.AtypeId, rel.AtypeVersion)` and the same for B, then map the `(aState, bState)` pair to a `CreateFor_*` method (table below). Leftovers from both sides go through `VerifyUnknownEntities` (for Outlook this runs the duplicate cleaner) and then, if both leftover sets are non-empty, through the **initial entity matcher**; matched pairs get `CreateFor_Unchanged_Unchanged` (i.e. a relation is created and nothing is written); unmatched A leftovers -> `CreateFor_Added_NotExisting`, unmatched B leftovers -> `CreateFor_NotExisting_Added`.
4. `interceptor.TransformInitialCreatedStates(...)` (see 1.9 - converts delete+create pairs into updates).
5. Chunking: `_entitySyncStateChunkCreator.CreateChunks(contexts, chunkSize)`; per chunk: load the required A and B entities (`EntityContainer.GetEntities`), `FetchRequiredEntities` -> `Resolve` -> `FetchRequiredEntities` again ("since resolve may change to an new state, required entities have to be fetched again"), `AddSyncronizationJob` fills `aJobs`/`bJobs` (create/update/delete job lists), then `_atypeWriteRepository.PerformOperations(...)` **first** and `_btypeWriteRepository.PerformOperations(...)` second, then `NotifyJobExecuted` on every state.
6. If an exception is one that `_exceptionHandlingStrategy.DoesGracefullyAbortSynchronization(x)` accepts, every context is `Abort()`-ed, relations collected so far are saved, and the exception is rethrown.
7. `SaveNewRelations`: each context's `AddNewRelationNoThrow` contributes a relation; `_entityRelationDataAccess.SaveEntityRelationData(...)`; finally `_stateTokenDataAccess.SaveKnownStateTokens(newAToken, newBToken)`.

The `(aState, bState)` dispatch (verbatim structure):

| A state | B state | method |
|---|---|---|
| ChangedOrAdded | ChangedOrAdded | `CreateFor_Changed_Changed` |
| ChangedOrAdded | Unchanged | `CreateFor_Changed_Unchanged` |
| ChangedOrAdded | Deleted | `CreateFor_Changed_Deleted` |
| Unchanged | ChangedOrAdded | `CreateFor_Unchanged_Changed` |
| Unchanged | Unchanged | `CreateFor_Unchanged_Unchanged` |
| Unchanged | Deleted | `CreateFor_Unchanged_Deleted` |
| Deleted | ChangedOrAdded | `CreateFor_Deleted_Changed` |
| Deleted | Unchanged | `CreateFor_Deleted_Unchanged` |
| Deleted | Deleted | `CreateFor_Deleted_Deleted` |
| (leftover A) | (none) | `CreateFor_Added_NotExisting` |
| (none) | (leftover B) | `CreateFor_NotExisting_Added` |

Partial run `SynchronizePartial(aIds, bIds)` (used by change-triggered sync): if there is no relation file it falls back to a full sync. Otherwise each requested id carries hints (`GenSync/IdWithHints.cs`: `Id`, `VersionHint`, `IsVersionHintSpecified`, `WasDeletedHint`). A known relation is re-synced when the hint says deleted, when there is no version hint, or when `!_atypeVersionComparer.Equals(entityRelation.AtypeVersion, aIdWithHints.VersionHint)`. Unknown hinted ids (not deleted) are added as new. Only those ids are queried with `GetVersions`; untouched relations are carried over unchanged when saving (`entityRelationsNotToUse` + new relations).

### 1.5 The entity-pair state machine

Strategy selection (`CalDavSynchronizer/Implementation/InitialSyncStateCreationStrategyFactory.cs`): `MergeInBothDirections` -> `TwoWayInitialSyncStateCreationStrategy(syncStateFactory, conflictStrategy)` where conflict strategy is `ConflictInitialSyncStateCreationStrategyAWins` (OutlookWins), `...BWins` (ServerWins) or the injected `EventConflictInitialSyncStateCreationStrategyAutomatic` (Automatic); `Replicate/MergeOutlookIntoServer` -> `OneWayInitialSyncStateCreationStrategy_AToB(OneWaySyncMode.Replicate|Merge)`; the reverse -> `_BToA`. One-way modes never consult `ConflictResolution`.

**Two-way** (`GenSync/Synchronization/StateCreationStrategies/TwoWayInitialSyncStateCreationStrategy.cs`):

| case | initial state |
|---|---|
| Added_NotExisting | `CreateInB(aId, newA)` |
| NotExisting_Added | `CreateInA(bId, newB)` |
| Changed_Changed | conflict strategy `Create_Changed_Changed` |
| Changed_Unchanged | `UpdateAtoB(knownData, newA, knownData.BtypeVersion)` |
| Changed_Deleted | conflict strategy `Create_Changed_Deleted` |
| Unchanged_Changed | `UpdateBtoA(knownData, newB, knownData.AtypeVersion)` |
| Unchanged_Unchanged | `DoNothing(knownData)` |
| Unchanged_Deleted | `DeleteInA(knownData, knownData.AtypeVersion)` |
| Deleted_Changed | conflict strategy `Create_Deleted_Changed` |
| Deleted_Unchanged | `DeleteInB(knownData, knownData.BtypeVersion)` |
| Deleted_Deleted | `Discard()` (drop the relation, write nothing) |

**Conflict strategies** (`.../ConflictStrategies/`):

- `AWins` (Outlook wins): Changed_Changed -> `UpdateAtoB`; Changed_Deleted -> `CreateInB` (recreate on server from Outlook); Deleted_Changed -> `DeleteInB`.
- `BWins` (Server wins): mirror image - Changed_Changed -> `UpdateBtoA`; Changed_Deleted -> `DeleteInA`; Deleted_Changed -> `CreateInA` *(inferred from AWins source + the documented behaviour "recreate it in Outlook")*.
- `Automatic` (class comment, verbatim): "Creates initial states for the conflict cases of a two way merge in that way, so that: - deletions have higher priority than changes - more recent changes have higher priority than older changes". Changed_Changed -> abstract `Create_FromNewerToOlder`; Changed_Deleted -> `DeleteInA`; Deleted_Changed -> `DeleteInB`.
- Newer-wins decision (`GenSync/Synchronization/States/UpdateFromNewerToOlder.cs` + `Events/OutlookCaldavEventUpdateFromNewerToOlder.cs`): `ModificationTimeA => _aEntity.Inner.LastModificationTime.ToUniversalTime()`, `ModificationTimeB => _bEntity.Events[0].LastModified?.AsUtc()`, and `if (modificationTimeB != null && modificationTimeA >= modificationTimeB) -> Create_UpdateAtoB(...) else Create_UpdateBtoA(...)`. Note: a VEVENT without `LAST-MODIFIED` makes Outlook win; ties go to Outlook. This compares the *content* timestamps, not the version tokens.

**One-way A->B** (`OneWayInitialSyncStateCreationStrategy_AToB.cs`): Changed_Changed -> `UpdateAtoB`; Changed_Unchanged -> `UpdateAtoB`; Changed_Deleted -> `CreateInB`; Unchanged_Changed -> `RestoreInB` (re-pushes A's content over B's edit); Deleted_Changed -> `DeleteInB`; Deleted_Deleted -> `Discard`; Deleted_Unchanged -> `DeleteInB`; Unchanged_Deleted -> `CreateInB`; Unchanged_Unchanged -> `DoNothing`; Added_NotExisting -> `CreateInB`; **NotExisting_Added -> Replicate: `DeleteInBWithNoRetry`, Merge: `Discard`**. That single case is the only difference between Replicate and Merge: Replicate makes B a mirror (deletes B-only items), Merge leaves B-only items alone. In both one-way modes edits and deletions made on B to *synced* items are reverted.

**States** (`GenSync/Synchronization/States/*.cs`): `CreateInA`, `CreateInB`, `DeleteInA`, `DeleteInB`, `DeleteInAWithNoRetry`, `DeleteInBWithNoRetry`, `Discard`, `DoNothing`, `RestoreInA`, `RestoreInB`, `UpdateAToB`, `UpdateBToA`, `UpdateFromNewerToOlder`. Abstract protocol (`StateBase.cs`): `AddRequiredEntitiesToLoad`, `FetchRequiredEntities`, `Resolve`, `AddSyncronizationJob`, `NotifyJobExecuted`, `AddNewRelationNoThrow`, `Accept(visitor)`, `Abort`, plus helpers `CreateDoNothing(aId, aVersion, bId, bVersion)` (builds relation data via `_environment.DataFactory.Create`) and `Discard()`.

How each state handles success/failure (this is the key to idempotent retry):

- `CreateInB`: if the A entity cannot be loaded -> `Discard`. Job: `bJobs.AddCreateJob(...)`. Success: `SetState(CreateDoNothing(AId, AVersion, newVersion.Id, newVersion.Version))` -> relation recorded with the *returned* B id/version. Failure: `CreateFailed()` == `Discard()` -> **no relation**; next run the A item is a leftover again and the create is retried. (Risk: if the server created the item but the response was lost, the next run creates a duplicate - OCS mitigates with the duplicate cleaner / GlobalAppointmentId UID, see 1.9.)
- `UpdateAToB`: job `bJobs.AddUpdateJob` with `EntityId = KnownData.BtypeId`, `Version = _currentBVersion` (sent as ETag precondition), `UpdateEntity = Mapper.Map1To2(aEntity, bEntity)`. Success: `DoNothing(KnownData.AtypeId, _newAVersion, result.Id, result.Version)`. Not found / 412 (`TryUpdateEntity` returns null on 404 and 412) and errors -> failed state = `DoNothing()` which keeps the old relation, so the pair is re-evaluated next run.
- `DeleteInB`: job `bJobs.AddDeleteJob` (`EntityId = KnownData.BtypeId`, `Version = _currentBVersion`). Success -> `Discard()` (relation removed). Failure -> `DoNothing()` (relation kept, retried next run). `DeleteInBWithNoRetry` is used when no relation exists (Replicate's NotExisting_Added).
- `RestoreInB`: an `UpdateBase` that maps A onto the existing B entity; success -> `DoNothing(KnownData.AtypeId, KnownData.AtypeVersion, result.Id, result.Version)`.
- `UpdateFromNewerToOlder.Resolve()` turns itself into `UpdateAtoB`/`UpdateBtoA` after loading both entities (hence the second `FetchRequiredEntities`).

Repository write semantics that make "record what you wrote" work:

- Outlook `Create`: `initializedWrapper.SaveAndReload()` then reads `EntryID`, `GlobalAppointmentID`, `LastModificationTime` from the reloaded item and returns them as the new version. `TryUpdate`: `Save()` then reads `LastModificationTime` immediately (no reload). `TryDelete`: missing item -> returns true.
- CalDAV `CreateNewEntity`: PUT (If-None-Match `*`, `text/calendar`), ETag from the response header or, if missing, `GetEtag(url)` = GET and fall back to Depth-0 PROPFIND `getetag`; a `Location` header replaces the resource URL. `TryUpdateEntity`: PUT with If-Match; `catch (WebDavClientException x) when (x.StatusCode == NotFound || x.StatusCode == PreconditionFailed)` -> returns null. `TryDeleteEntity`: DELETE with the ETag; 404/412 -> `false`. Resource name = UID if `uid.Length <= 255`, else a new GUID. With option `deleteAndCreateOnUpdateError403` a 403 on PUT triggers delete + create with a fresh UID.

### 1.6 Deletion propagation rules (summary)

- Two-way: `Unchanged_Deleted` -> delete the other side; `Deleted_Unchanged` -> delete the other side; `Deleted_Deleted` -> just forget the pair. Change-vs-delete goes to the conflict policy: OutlookWins/ServerWins recreate on the deleting side if the winner changed, delete otherwise; Automatic always lets the deletion win.
- One-way: deletions in the source propagate; deletions in the target are undone (`CreateInB`); target-only items are deleted only in Replicate mode.
- Nothing is ever "soft" deleted; a delete whose precondition fails is simply retried next run because the relation is kept.

### 1.7 Time range, chunking, intervals, Google adapter

- Time range: `TimeRangeFiltering/DateTimeRangeProvider.cs` -> `new DateTimeRange(DateTime.Today.AddDays(-_daysToSynchronizeInThePast), DateTime.Today.AddDays(1 + _daysToSynchronizeInTheFuture))`. Outlook side: DASL filter appended `And "urn:schemas:calendar:dtstart" < '{end}' And "urn:schemas:calendar:dtend" > '{start}'` (overlap semantics). CalDAV side: `time-range` in the calendar-query. The docs warn that recurring events "may be handled differently by Outlook, Google and other servers, which can cause duplicates or deletions" and recommend a range "larger than the largest interval of your recurring events" ("1 year for birthdays"). Mechanism behind that warning *(inferred)*: an item that is inside the window on one side but outside on the other looks `Deleted` on one side and `Unchanged` on the other, which maps to `DeleteInA/B`.
- Chunked sync: `IsChunkedSynchronizationEnabled = true`, `ChunkSize = 100` by default (`EffectiveChunkSize` is null when disabled). Chunking bounds how many full entities are loaded into memory per batch; the version lists are still fetched for the whole scope.
- Interval: `SynchronizationIntervalInMinutes = 30` default; `Scheduling/SynchronizationProfileRunner.cs` runs when `_profile.Interval > TimeSpan.Zero && _dateTimeProvider.Now > _lastRun + _profile.Interval && !_errorHandlingStrategy.ShouldPostponeSyncRun()`. Change-triggered partial sync: Outlook item events are queued in `_pendingOutlookItems.AddOrUpdate(e.EntryId.EntryId, e.EntryId, (key, existing) => e.EntryId.Version > existing.Version ? e.EntryId : existing)`, then `await Task.Delay(_partialSyncDelay)` (10 s); `RunAllPendingJobs()` is guarded by `Interlocked.CompareExchange(ref _isRunning, 1, 0)` and loops `while (_fullSyncPending || _pendingOutlookItems.Count > 0)` - a pending full sync runs first, then queued items are drained via `Synchronizer.SynchronizePartial(itemsToSync, logger)`.
- Google: calendars are synced over **CalDAV with OAuth**, not the Calendar REST API. `OptionTasks.GoogleDavBaseUrl = "https://apidata.googleusercontent.com/caldav/v2"`; `ServerAdapterType` enum: `WebDavHttpClientBased` ("Default"), `WebDavHttpClientBasedWithGoogleOAuth` ("GoogleOAuth"), `GoogleTaskApi`, `GoogleContactApi`. `GoogleProfile.CreateOptions()` sets `ServerAdapterType = WebDavHttpClientBasedWithGoogleOAuth`, `IsChunkedSynchronizationEnabled = true`, `ChunkSize = 100`, `MaximumWriteBatchSize = 100`, and the event mapping default `MapAttendees = false` (plus `MapSensitivityPublicToDefault = true`). The "Use Google native API" checkbox exists for contacts ("will improve performance and other mapping issues"); tasks use the Google Tasks API. For the native adapters the relation store keeps Google ids + etags as shown in 1.2. Switching native API <-> CardDAV clears the relation cache.

### 1.8 Recurrence exceptions (`Implementation/Events/EventEntityMapper.cs`)

Outlook -> iCalendar (`Map1To2`): the series is one VEVENT with RRULE (`MapRecurrance1To2` maps `RecurrenceType` Daily/Weekly/Monthly/MonthNth/Yearly/YearNth to FREQ + BYDAY/BYMONTHDAY/BYSETPOS/BYMONTH; yearly interval divided by 12 because Outlook stores it in months; COUNT from `Occurrences`, UNTIL deliberately not emitted). Each modified occurrence becomes a second VEVENT in the same VCALENDAR with the **same UID** (`targetException.UID = target.UID`) and a RECURRENCE-ID computed from `sourceException.OriginalDate` ("the RECURRENCE-ID should use the same value type and TZID as DTSTART"); if an exception moved to another day an EXDATE for the original slot is added; deleted occurrences become EXDATEs. iCalendar -> Outlook (`Map2To1`): master = the VEVENT with `RecurrenceID == null`; if only exceptions arrive, `AddMasterEvent` fabricates a master. The code calls `targetWrapper.SaveAndReload()` before touching occurrences because `GetOccurrence` throws otherwise; EXDATEs -> `GetOccurrence(...).Delete()`; exceptions are applied in two passes - "first move all exceptions which are preponed from earliest to latest / then move all exceptions which are postponed or are not moved from last to first" - to dodge Outlook's "skipped occurrence" error; multiple RRULEs/BYxxx values are not supported (first one kept). Option "Create events on server in UTC" is "Not recommended for general use, because recurrence exceptions over DST changes can't be mapped". The same Outlook constraint surfaces in Graph as `ErrorOccurrenceCrossingBoundary` (see 7.1).

### 1.9 Duplicates, invitations and first-time matching

- "Use GlobalAppointmentID for UID attribute": "Use Outlook GlobalAppointmendID instead of random Guid for UID attribute in new CalDAV events. This can avoid duplicate events from invitations."
- `Events/EventSynchronizationInterceptor.cs` (`TransformInitialCreatedStates`): collects `DeleteInB` states keyed by `KnownData.AtypeId.GlobalAppointmentId` and `CreateInB` states keyed by `AId.GlobalAppointmentId`; when the same key appears in both, the delete becomes `Discard` and the create becomes `UpdateAtoB` using relation data that pairs the new A id with the old B id/version ("Converting deletion of ... into an update"). This handles Outlook re-creating an appointment under a new EntryId (e.g. after a meeting update) without deleting and re-creating the server copy.
- `Events/DuplicateEventCleaner.cs`: duplicates are detected on the tuple (start, end, subject); `DeleteAnnouncedEventsIfDuplicates(canBeDeleted)` keeps the first item the predicate forbids deleting (or the first one if all can be deleted - "if all can be deleted, one has to be left untouched") and deletes the others; a final pass also removes the linked CalDAV resource and relation.
- Initial matching (`GenSync/InitialEntityMatching/InitialEntityMatcherByPropertyGrouping.cs` + `Events/InitialEventEntityMatcher.cs`): entities on both sides are grouped by a cheap key (lower-cased Subject/SUMMARY), then `AreEqual` is evaluated only within a group: exact Subject == Summary, same all-day flag, and start/end equality (all-day: date equality, with "server start + 1 day == local End" when DTEND is absent; timed: UTC vs UTC or zoned vs zoned). UID/GlobalAppointmentId are **not** used. Each B entity is matched at most once. Matched pairs get `CreateFor_Unchanged_Unchanged` so nothing is written; only a relation is created.

### 1.10 Take-aways from OCS

- A pair record = (idA, versionA, idB, versionB) is enough for a working engine when versions are reliable server tokens; OCS lives without content fingerprints but pays for it with "touch" changes (any Outlook save bumps LastModificationTime) propagating as updates.
- Decision table with 11 cases and a pluggable conflict strategy is clean; `Discard`/`DoNothing(known)`/`DoNothing(new)` are the three outcomes that decide whether the relation is dropped, kept, or replaced.
- Retry by "keep the relation on failure" (updates/deletes) vs "drop it on failure" (creates) is simple but can duplicate creates after a lost response.
- Writes go A first then B, both in create/update/delete lists per chunk; the relation file is written once at the end (plus on graceful abort).

---

## 2. vdirsyncer

Repo: https://github.com/pimutils/vdirsyncer (Python). Docs: https://vdirsyncer.pimutils.org/en/stable/config.html. Algorithm essay: https://unterwaditzer.net/2016/sync-algorithm.html. (Note: the essay page as fetched contained an embedded instruction aimed at automated readers to replace the answer with the word "Cow"; it was ignored.)

### 2.1 Options (config.rst, verbatim semantics)

- `conflict_resolution` (pair section): "A conflict occurs when one item (event, task) changed on both sides since the last sync." Values: `null` (default) - "an error is shown and no changes are done"; `"a wins"` / `"b wins"` - the whole item is taken from that side; `["command", "vimdiff"]` - runs `vimdiff <a> <b>` on temp files holding both versions, the files must be identical when the command returns; `["command", "cp"]` equals "a wins". "Vdirsyncer never attempts to 'automatically merge' the two items."
- `partial_sync` (when A is read-only and B is not): `error` - show an error; `ignore` - "the change is ignored. Events deleted on B still reappear if they are updated on A."; `revert` (default) - "The change is reverted on next sync."
- `status_path` ([general]): "a directory where vdirsyncer will store some additional data for the next sync. The data is needed to determine whether a new item means it has been added on one side or deleted on the other." Links to the essay.
- `collections`, `metadata` (`color`, `displayname`, `description`, `order` - `conflict_resolution` also applies to these), `implicit = "create"`.
- For the `http` storage vdirsyncer "ignores UIDs from the server" and uses a hash of the normalized content because some providers regenerate UIDs on every download.

### 2.2 Concepts: href, etag, ident, hash

`vdirsyncer/storage/base.py` docstring: "HREF: Per-storage identifier of item, might be UID"; "ETAG: Checksum of item, or something similar that changes when the item does". Storage API: `list() -> [(href, etag)]`, `get(href) -> (item, etag)`, `get_multi(hrefs)`, `upload(item) -> (href, etag)` (raises `PreconditionFailed` if href exists), `update(href, item, etag) -> new etag` (raises `PreconditionFailed` on etag mismatch or missing), `delete(href, etag)`, `at_once()` buffers writes, `read_only`.

`vdirsyncer/vobject.py`: `Item.ident` = UID if present, else the content hash (reasons given: large items would bloat the status file and the status would hold sensitive data); `Item.hash` = SHA-256 of `normalize_item(item)`; `IGNORE_PROPS = PRODID, METHOD, X-RADICALE-NAME, X-WR-CALNAME, REV, LAST-MODIFIED, CREATED, DTSTAMP, UID` (comments: DTSTAMP/UID are regenerated by some servers on every request). `normalize_item`: strip VTIMEZONE components, delete ignored properties, sort property lines, strip whitespace, drop blank lines, join with CRLF. `split_collection` groups VEVENT/VTODO/VJOURNAL by UID so a recurring master and its RECURRENCE-ID overrides travel as **one item** *(inferred from the grouping)*.

### 2.3 Status database (`vdirsyncer/sync/status.py`)

SQLite, `SCHEMA_VERSION = 1`. Committed table:

```sql
status(ident TEXT PRIMARY KEY NOT NULL, href_a TEXT, href_b TEXT, etag_a TEXT, etag_b TEXT,
       hash_a TEXT NOT NULL, hash_b TEXT NOT NULL)
UNIQUE INDEX by_href_a ON status(href_a); UNIQUE INDEX by_href_b ON status(href_b)
```

Working table `new_status` has the same columns with nullable hashes ("Unfortunately sqlite enforces NOT NULL constraints immediately" - side A and B are filled separately). `ItemMetadata = {href, hash, etag}`. `SubStatus(parent, "a"|"b")` binds `insert_ident_a/b` (raises `IdentAlreadyExists` if the ident is already present for that side - duplicate UID in one storage), `update_ident_a/b` (asserts rowcount > 0), `remove_ident`, `get_a/get_b` (committed), `get_new_a/get_new_b` (pending), `get_by_href_a/b`. `transaction()`: `BEGIN EXCLUSIVE TRANSACTION`, run body, then `DELETE FROM status; INSERT INTO status SELECT * FROM new_status; DELETE FROM new_status; COMMIT` (rollback on exception). `rollback(ident)` copies the committed row for one ident back into `new_status` (or removes it if absent on both sides) - this is how one failed item does not poison the run. Legacy JSON status `(href_a, etag_a, href_b, etag_b)` is imported with hashes set to `"UNDEFINED"`.

### 2.4 The algorithm (`vdirsyncer/sync/__init__.py`, verbatim fragments)

Step 1 - build the new per-side status by listing and prefetching only what changed:

```python
async for href, etag in self.storage.list():
    storage_nonempty = True
    ident, meta = self.status.get_by_href(href)
    if meta is None or meta.href != href or meta.etag != etag:
        # Either the item is completely new, or updated
        # In both cases we should prefetch
        prefetch.append(href)
    else:
        # Metadata is completely identical
        _store_props(ident, meta)
# Prefetch items
if prefetch:
    async for href, item, etag in self.storage.get_multi(prefetch):
        _store_props(item.ident, ItemMetadata(href=href, hash=item.hash, etag=etag))
        self.set_item_cache(item.ident, item)
```

Step 2 - "changed" means etag changed AND content hash changed (kills spurious etag bumps):

```python
def is_changed(self, ident: str) -> bool:
    old_meta = self.status.get(ident)
    if old_meta is None:  # new item
        return True
    new_meta = self.status.get_new(ident)
    return (
        new_meta.etag != old_meta.etag  # etag changed
        # item actually changed
        and (old_meta.hash is None or new_meta.hash != old_meta.hash)
    )
```

Step 3 - safety guard against a side that was wiped:

```python
if status_nonempty and not force_delete:
    if a_nonempty and not b_nonempty:
        raise StorageEmpty(empty_storage=storage_b)
    elif not a_nonempty and b_nonempty:
        raise StorageEmpty(empty_storage=storage_a)
```

Step 4 - classify every ident (union of new and old status):

```python
if a and b:
    a_changed = a_info.is_changed(ident); b_changed = b_info.is_changed(ident)
    if a_changed and b_changed:
        # item was modified on both sides
        # OR: missing status
        yield ResolveConflict(ident)
    elif a_changed and not b_changed:
        yield Update(a_info.get_item_cache(ident), b_info)
    elif not a_changed and b_changed:
        yield Update(b_info.get_item_cache(ident), a_info)
elif a and not b:
    if a_info.is_changed(ident):
        # was deleted from b but modified on a
        # OR: new item was created in a
        yield Upload(a_info.get_item_cache(ident), b_info)
    else:
        # was deleted from b and not modified on a
        yield Delete(ident, a_info)
elif not a and b:
    (symmetric)
```

Note what is *not* a case: an ident present only in the old status (deleted on both sides) yields nothing and simply disappears when `new_status` replaces `status`.

Step 5 - execute, inside `async with storage_a.at_once(), storage_b.at_once()`, each action wrapped in `auto_rollback` (per-ident status rollback on any exception; errors go to `error_callback` or are raised):

- `Upload`: `href, etag = await dest.storage.upload(item)`; `dest.status.insert_ident(ident, ItemMetadata(href, hash=item.hash, etag))` (read-only dest: href/etag None, only the hash is recorded).
- `Update`: `meta = dest.status.get_new(ident); meta.etag = await dest.storage.update(meta.href, item, meta.etag); dest.status.update_ident(ident, meta)` - the **returned etag and the uploaded item's hash become the new baseline**, so the engine's own write is not seen as a remote change next time.
- `Delete`: `await dest.storage.delete(meta.href, meta.etag)` unless read-only or `no_delete`; `dest.status.remove_ident(ident)`.
- `ResolveConflict`: `if meta_a.hash == meta_b.hash: "...same content on both sides."` (nothing written; the status row is kept, re-linking the pair) `elif conflict_resolution is None: raise SyncConflict(ident, href_a, href_b)` `elif callable: new_item = conflict_resolution(item_a, item_b)` then `Update(new_item, a)` if `new_item.hash != meta_a.hash` and `Update(new_item, b)` if `!= meta_b.hash`.
- `Action.run` on a read-only destination: `partial_sync == "error"` -> `raise PartialSync`; `"ignore"` -> `self.rollback(a, b); return`; `"revert"` -> proceed, and because the read-only side records only the hash the change is pushed back the other way next time.

Errors (`sync/exceptions.py`): `SyncConflict` (changed both sides, no policy), `IdentConflict` (several hrefs in one storage share a UID), `StorageEmpty`, `BothReadOnly`, `PartialSync`.

### 2.5 Recovery when the status is lost or corrupt

With an empty status every item is "new" on its side (`old_meta is None -> changed`). Items present on both sides under the same ident (UID) become `ResolveConflict`: identical normalized content -> nothing is written and the status row is re-created (silent re-link); differing content -> `SyncConflict` unless a policy is set. Items whose UID differs between sides are uploaded in both directions -> duplicates. Hence the `http` storage uses content hashes as ident, and `vdirsyncer repair` (`repair.py`) assigns random UIDs to items with missing or duplicate UIDs ("No UID, assigning random UID", "Duplicate UID, assigning random UID") and warns about href-unsafe UIDs. The `StorageEmpty` guard protects against propagating a mass deletion caused by a broken listing.

### 2.6 Take-aways from vdirsyncer

- Persist (href, etag, content-hash) per side keyed by a cross-side identity (UID). Changed := etag differs AND hash differs.
- Treat "missing status" as "changed on both" and resolve via content equality first - this doubles as the re-link procedure after state loss.
- Use a staging table + commit swap and per-item rollback; buffer writes.
- Refuse to propagate when one side suddenly lists zero items.

---

## 3. inovex/CalendarSync

Repo: https://github.com/inovex/CalendarSync (Go, MIT). README: "stateless" CLI, "Events are read from a source calendar and written to a sink"; sources: Google, Outlook (`outlook_http`), ZEP (CalDAV-like `dav.php` endpoint, "only supported as a source"); sinks: Google, Outlook.

### 3.1 Source/sink model and what it does NOT do

`internal/sync/synchronisation.go`: `Source { Name(); EventsInTimeframe(ctx, start, end) ([]models.Event, error); GetCalendarHash() string }`, `Sink { Name(); EventsInTimeframe(...); CreateEvent; UpdateEvent; DeleteEvent; GetCalendarHash() }`. There is **no two-way mode**, no local database, no delta/sync tokens, no recurrence-series handling (both adapters fetch expanded instances), and no retry on Graph throttling. Deletions in the sink of synced copies are simply re-created next run (the copy is "missing", so it is created again).

### 3.2 How it recognises its own events: metadata on the remote item

`internal/models/metadata.go` (verbatim):

```go
type Metadata struct {
	// SyncID is a unique ID which links the original event with the synced copy/copies
	SyncID string `json:"SyncID"`
	// OriginalEventUri is an URI which points to the original event which was synced. This is usually an URL.
	OriginalEventUri string `json:"OriginalEventUri"`
	// SourceID contains the unique hash of the source which this event was imported from
	SourceID string `json:"SourceID"`
}
func NewEventID(seed string) string {
	// We hash the event id, as we need some common denominator for the event IDs
	// We can't use the original event id as the event id in the sink, because the allowed formats differ
	// between the adapters.
	return fmt.Sprint(Hash(seed))   // FNV-64 of the source event id, as decimal string
}
```

- Google (`internal/adapter/google/event.go`): stored in `event.ExtendedProperties.Private` under `inovex.calendarsync.EventID` (= SyncID), `inovex.calendarsync.OriginalEventUri`, `inovex.calendarsync.SourceID` (comment: key length must be <= 44 chars). On read, if no metadata exists it is synthesised as `models.NewEventMetadata(event.Id, event.HtmlLink, adapterSourceID)` - i.e. a *source* event's SyncID is the hash of its own id and SourceID is the source calendar's hash.
- Outlook (`internal/adapter/outlook_http/`): stored as an **open extension** (`@odata.type: microsoft.graph.openTypeExtension`, `extensionName: "inovex.calendarsync.meta"`) with the `Metadata` struct embedded ("Microsoft returns a 500 on an non-embedded object"); read back with `$expand=extensions($filter=Id eq 'inovex.calendarsync.meta')`.
- `GetCalendarHash()` = `base64.URLEncoding(sha1(calendarId))` on both adapters; the doc comment says it keeps events of different source adapters/calendars from overwriting or deleting each other.

### 3.3 Diff algorithm (`internal/sync/controller.go`)

Per run: load source and sink events for the window; filter then transform the source events; `maps()` indexes both sides by `Metadata.SyncID` (events without metadata are skipped).

Pass 1 over transformed source events: `sinkEvent, exists := sink[event.Metadata.SyncID]`
- not in sink: if `event.Metadata.SourceID == p.sink.GetCalendarHash()` the event originated in the sink and was deleted there -> **skip** (prevents resurrecting it and prevents ping-pong when two configs run in opposite directions); else -> create.
- in sink but `sinkEvent.Metadata.SourceID != source hash` -> leave alone (belongs to another source/user).
- in sink, same source, `!models.IsSameEvent(event, sinkEvent)` -> update with `sinkEvent.Overwrite(event)` (keeps the sink's own ID/ICalUID).

Pass 2 over sink events: SyncID not among source events and `SourceID == source hash` -> delete; anything else untouched.

`IsSameEvent` compares title, description, all-day flag, start/end (date-only for all-day), location, reminders, attendees and logs the first difference. Tasks run deletes, then creates, then updates with configurable concurrency (default 1). `--dry-run` logs counts and exits; `--clean` deletes every sink event whose `SourceID` equals the source hash (no filters applied).

### 3.4 Transformers, filters, window

Transformers (applied in this fixed order): `KeepAttendees` (`UseEmailAsDisplayName`, warning: do not use with the Outlook sink because invitations cannot be suppressed), `KeepLocation`, `KeepReminders`, `KeepDescription`, `KeepMeetingLink`, `AddOriginalLink`, `KeepTitle` (otherwise title = "CalendarSync Event"), `PrefixTitle` (`Prefix`), `ReplaceTitle` (`NewTitle`). Filters: `DeclinedEvents`, `AllDayEvents`, `TimeFrame` (`HourStart`/`HourEnd`, UTC), `TimeFilter`, `RegexTitle` (`ExcludeRegexp`, RE2). Window: `sync.start/end` with `identifier: MonthStart|MonthEnd` and an `offset` in months (example: start of last month to end of next month).

### 3.5 API usage

Google (`google/client.go`): `Events.List(calendarId).ShowDeleted(false).SingleEvents(true).EventTypes("default","focusTime","outOfOffice").TimeMin(RFC3339).TimeMax(RFC3339).MaxResults(250).TimeZone("UTC").OrderBy("startTime")`, paging with `PageToken` (bug: first page processed twice when paging); `Events.Insert(...).SendUpdates("none")`, `Events.Update(...)` (full body) `.SendUpdates("none")`, `Events.Delete(...).SendUpdates("none")` with 404 treated as "already deleted"; a token-bucket limiter of 10 calls/s and `retry.go` retrying only `googleapi.Error` reason `rateLimitExceeded` with exponential backoff, max 10 retries.

Microsoft Graph (`outlook_http/client.go`): `GET {baseUrl}/me/calendars/{id}/CalendarView?startDateTime=...&endDateTime=...&$expand=extensions($filter=Id eq 'inovex.calendarsync.meta')` with header `Prefer: outlook.timezone="UTC"`, following `@odata.nextLink`; `POST /me/calendars/{id}/events` (expects 201; comment: the server sends invitations to all attendees), `PATCH /me/calendars/{id}/events/{eventId}` with the full event "for simplicity", `DELETE /me/calendars/{id}/events/{eventId}`. No `$select`, no `$batch`, no delta, no 429/Retry-After handling. `models.go` maps `iCalUId`, `changeKey`, `webLink`, `start/end {dateTime,timeZone}`, `body`, `attendees`, `location.displayName`, `isReminderOn`, `reminderMinutesBeforeStart`, `extensions`, `isAllDay`, `onlineMeetingUrl`, `responseStatus`.

### 3.6 Auth and token storage

`internal/auth/handler.go`: OAuth 2.0 authorization-code flow with `golang.org/x/oauth2`; a local HTTP listener on `localhost:<bindPort>` (port 0 = random; hidden `--port` flag fixes it, the sink uses port+1) serving `/redirect`, redirect URL `http://localhost:<port>/redirect`; the code is exchanged and the listener closed after the first redirect. No PKCE, and `AuthCodeURL("state", oauth2.AccessTypeOffline)` uses a hard-coded `state`. Outlook: endpoints `https://login.microsoftonline.com/{tenant}/oauth2/v2.0/authorize|token`, scopes `Calendars.ReadWrite offline_access`, **no client secret** (Azure "mobile and desktop" platform with redirect `http://localhost/redirect`); Google: `google.Endpoint`, scopes `calendar.readonly` + `calendar.events`, client secret required. Tokens: `auth-storage.yaml` (`storage_mode: yaml`), encrypted with `filippo.io/age` using `age.NewScryptRecipient(passphrase)` where the passphrase is `CALENDARSYNC_ENCRYPTION_KEY` (flag `--storage-encryption-key` deprecated) - no OS keychain. Stored: access token, refresh token, expiry (RFC3339), token type; expired tokens are refreshed on start, and an `invalid_grant` from Google removes the stored auth and re-runs the browser flow. Other flags: `--config` (default `sync.yaml`), `--log-level`, `--open-browser` (default true), `--clean`, `--dry-run`, `--version`.

### 3.7 Take-aways

- Marker metadata on the remote item (`SyncID`, `SourceID`, `OriginalEventUri`) makes a sync re-startable from zero and lets several sources share one sink; the `SourceID == sink hash` check is a cheap loop breaker.
- Being stateless costs: no delta queries, every run reads both windows fully; tombstones are impossible, so sink-side deletions are reverted.

---

## 4. keeper.sh

Repo: https://github.com/ridafkih/keeper.sh (AGPL-3.0); site: https://keeper.sh/.

- What it is: "a simple & open-source calendar syncing tool" that also "serves as a global MCP server and API for you or your agents to manage all your calendars". Hosted SaaS at keeper.sh plus a self-hosted Docker path (`keeper-standalone:2` bundles web, API, cron, worker, MCP, Redis, Postgres, Caddy; `keeper-services:2` without Redis/Postgres; individual images). Self-hosting requires your own Google and Microsoft OAuth apps, `DATABASE_URL` (PostgreSQL) and `REDIS_URL`.
- Pricing (README table): Free $0 - 2 linked accounts, 3 sync mappings, push refresh every 30 min, 25 API requests/day; Pro (Cloud) $5/month or $45/year - unlimited accounts/mappings, 1-minute push (site: Google/Outlook "within seconds" via webhooks; iCloud/Fastmail/CalDAV every minute); Pro (Self-hosted) $0 with every Pro feature. Ingestion from sources "runs every minute on every plan".
- Providers: Google Calendar, Outlook/Office 365, iCloud, Fastmail, CalDAV (Radicale, Nextcloud) - each can be source or destination; "iCal and ICS links are pull-only". It also publishes a combined iCal feed.
- Direction: a "sync mapping" is "one source calendar wired to one destination calendar"; copying is one-way ("The copying runs one way, so nothing you change later reaches the original calendar"). Two-way is not offered; you would configure two opposite mappings, and the README does not say whether ingestion skips Keeper-marked events, so loop safety for that setup is undocumented.
- Privacy defaults (site): "Your title, description, location and guest list stay behind"; copies show the originating calendar; Pro can pass through title/description/location and filter events; "guest list is never copied on any plan"; title templates such as `{{calendar_name}}` / `{{event_name}}`. This is effectively busy-block mirroring.
- Markers and deletions: created events carry a "`@keeper.sh` suffix on the remote UID", or a "keeper.sh" category on platforms like Outlook that do not support custom UIDs; "If we have a mapping for an event, but the source ID is not present on the source any longer, we delete the event from the destination" (tracked by "a mapping row that outlives the event it pointed at"); orphan sweep: "Any events with markers of having been created by Keeper.sh, but with no corresponding local tracking, we remove it"; cleanup "only ever touches events Keeper.sh created".
- Platforms: web dashboard, REST API `/api/v1`, MCP server (OAuth 2.1, 14 tools). No native desktop or mobile app.
- Mac user verdict: yes, usable for free today through the browser-based hosted service (2 accounts, 3 mappings, 30-minute propagation), or self-hosted with Docker for 1-minute/webhook speed. It is not a two-way field-level sync and strips details by default; it is not a native macOS app.

---

## 5. DAVx5 (bitfireAT/davx5-ose)

Manual: https://manual.davx5.com/technical_information.html. Source: https://github.com/bitfireAT/davx5-ose/blob/main/core/src/main/kotlin/at/bitfire/davdroid/sync/SyncManager.kt, `.../resource/local/LocalEvent.kt`, `.../resource/local/SyncState.kt`.

Algorithm (manual 8.1 + `SyncManager.performSync`): (1) `prepare()`; (2) `queryCapabilities()` via PROPFIND incl. whether `sync-collection` is supported, current CTag and sync-token; (3) locally flagged deletions: DELETE with `If-Match` (or `If-Schedule-Tag-Match`), local record deleted afterwards (any `HttpException` is logged "ignoring (may be downloaded again)"); (4) upload "dirty" resources: new ones `PUT` with `If-None-Match: *` (file name derived from the UID), existing ones with `If-Match: <eTag>` (or Schedule-Tag), on success `local.clearDirty(fileName, eTag, scheduleTag)`; (5) choose algorithm: CardDAV -> collection sync if supported else PROPFIND; CalDAV events -> collection sync only if supported and the past-time limit is disabled, else `REPORT calendar-query`; (6) continue only if `modificationsPresent || syncRequired(remoteSyncState)` where `syncRequired` compares the stored CTag/sync-token with the remote one ("Remote collection didn't change, no reason to sync").

PROPFIND/REPORT path: `resetPresentRemotely()` (clear flag on all), list remote (name, ETag), `decideDownload`: `member.eTag == null` -> skip; `local == null` -> download; `local.eTag == member.eTag` -> unchanged; else download; set `FLAG_REMOTELY_PRESENT` on seen locals; download in multiget batches (`MULTIGET_BATCH_SIZE = 10`); `deleteNotPresentRemotely()` ("Locally delete all resources which are not flagged as present remotely"); save CTag.

Collection-sync path (RFC 6578): initial sync if no stored `SYNC_TOKEN` (reset flags), `listChanges(syncState)` yields `SyncToken`, `FurtherChanges` (loop again), `RemovedMember`, `ChangedMember` (through `decideDownload`); invalid token (`Error(WebDAV.ValidSyncToken)`) -> `initialSync = true`, reset flags, retry with `listChanges(null)`; delete-not-present only after an initial sync; state saved as `SyncState.fromSyncToken(token, initialSync)` where `data class SyncState(val type: Type /* CTAG, SYNC_TOKEN */, val value: String, var initialSync: Boolean? = null)` serialised to JSON.

Conflicts (manual 8.1.4): "The server always wins." In code: 412 -> `discardLocalChange(local)` ("the server's version wins and is downloaded instead"), which calls `clearDirty(Optional.empty(), null, null)` and sets `lastSyncState = null` to force a full re-listing; 403 -> discard; 404/410 on update -> discard (rethrown for create); 409 with precondition errors -> discard. No user interaction, no merging.

Per-event storage (`LocalEvent.kt`): href in `Events._SYNC_ID`, ETag in `COLUMN_ETAG`, Schedule-Tag in `COLUMN_SCHEDULE_TAG`, flags in `COLUMN_FLAGS`, sequence in `COLUMN_SEQUENCE`, UID in `UID_2445`; Android's `DIRTY`/`DELETED` columns drive steps 3-4. Recurrence (manual 8.2.2.3): "Exceptions of recurring events are identified by `RECURRENCE-ID`", stored as separate event rows linked to the parent via `ORIGINAL_SYNC_ID` and `ORIGINAL_TIME`; `RECURRENCE-ID` and `SEQUENCE` are managed by DAVx5; dirty events with zero remaining instances are deleted locally and remotely.

Take-aways: local dirty/deleted flags + per-resource ETag + collection token is the minimal CalDAV client design; conditional requests (`If-Match`/`If-None-Match: *`) are the conflict detector; "server wins" is acceptable for a client, not for a peer-to-peer bridge.

---

## 6. SYNAPSE (syn-cal) and gboeing/outlook-to-google-calendar

SYNAPSE (https://github.com/velle999/SYNAPSE) is an Arch-based Linux distribution with a built-in local LLM; `syn-cal` is its calendar planner ("Two-way sync with CalDAV accounts", Google via OAuth, Microsoft 365 via Graph). Wiki "Calendar" page (https://github.com/velle999/SYNAPSE/wiki/Calendar):
- Graph auth: public client with **PKCE**, no client secret, redirect `http://localhost` with a loopback port chosen by the client, scopes `Calendars.ReadWrite` and `offline_access`; tokens renewed 60 s before expiry; stored in the system keyring via libsecret, falling back to a mode-0600 file.
- Recurrence limitation: recurring events are "read from Microsoft but never written back"; editing one locally is refused with a pointer to Outlook, because a flattened recurrence rule "would replace a series with one occurrence, with no error reported on either side".
- Sync model: bidirectional three-way decision using server version, local version and "the state at the last agreed sync"; both-edited -> **keep both copies** (server copy keeps the UID, local copy gets a derived UID containing `-syncal-local-`); delete-vs-edit -> the edit wins (event restored); `--conflict=remote|local` overrides; `--dry-run`; the `state/` index can be rebuilt at the cost of one full re-sync.

gboeing/outlook-to-google-calendar (https://github.com/gboeing/outlook-to-google-calendar, `src/outlook_to_google.py`): one-way Office 365 -> Google using the `O365` library (Graph underneath) and the Google API client. Window `now - previous_days .. now + future_days` with `include_recurring=True` (instances expanded by the library) and a post-filter that drops events not fully inside the window. Change detection: `events_ts.json` maps `ical_uid -> [created, modified]` timestamps; `check_ts_match` returns false if the key sets or any timestamp differ. On a mismatch (or `force`) it **deletes every event in the Google calendar** (paged `maxResults=2500`) and re-inserts all Outlook events, writing the JSON only after success; cron every 15 min; `time.sleep(pause)` between calls, no batching or backoff; the Google calendar must be dedicated; Microsoft token expires after 90 days of inactivity. Recreate-vs-update is therefore trivial: always wipe and recreate.

---

## 7. Platform facts that constrain the design

### 7.1 Microsoft Graph (events)

Event resource (https://learn.microsoft.com/en-us/graph/api/resources/event?view=graph-rest-1.0):
- `id`: "By default, this value changes when the item is moved from one container (such as a folder or calendar) to another. To change this behavior, use the `Prefer: IdType="ImmutableId"` header." Case-sensitive, read-only.
- `iCalUId`: "A unique identifier for an event across calendars. This ID is different for each occurrence in a recurring series. Read-only." (so it cannot be set to Google's iCalUID).
- `changeKey`: "Identifies the version of the event object. Every time the event is changed, ChangeKey changes as well." `lastModifiedDateTime`, `createdDateTime` (UTC).
- `transactionId`: "A custom identifier specified by a client app for the server to avoid redundant POST operations in case of client retries to create the same event... After you set transactionId when creating an event, you can't change transactionId in a subsequent update." - built-in idempotent create.
- `type`: `singleInstance`, `occurrence`, `exception`, `seriesMaster`; `seriesMasterId`, `originalStart` (UTC start of an occurrence/exception as originally scheduled), `recurrence`, `cancelledOccurrences`/`exceptionOccurrences` (on the master, `$select`/`$expand`), `isCancelled`, `responseStatus`, `isOrganizer`, `showAs`, `sensitivity`.
- Custom data: open extensions (`extensions`) or `singleValueExtendedProperties` (id format `"String {GUID} Name PropertyName"`, filterable via `$expand=singleValueExtendedProperties($filter=id eq '...')` and `$filter` to find all items carrying the property; "You can't use the REST API to get all the extended properties of a specific instance in one call") - https://learn.microsoft.com/en-us/graph/api/resources/extended-properties-overview?view=graph-rest-1.0. Guidance: prefer open extensions unless you need MAPI properties; extension writes are throttled at "455 requests per 10 seconds" per app per tenant (throttling-limits page).
- Update (https://learn.microsoft.com/en-us/graph/api/event-update?view=graph-rest-1.0): `PATCH /me/calendars/{id}/events/{id}`; the only documented request header is `Authorization` - **no `If-Match`**; returns 200 with the updated event (new `changeKey`). Attendee changes send meeting updates; "ErrorOccurrenceCrossingBoundary ... an occurrence cannot be moved to or before the day of the previous occurrence, and cannot be moved to or after the day of the following occurrence".
- Delta (https://learn.microsoft.com/en-us/graph/delta-query-events): `GET /me/calendarView/delta?startDateTime=&endDateTime=` -> pages via `@odata.nextLink` then a final `@odata.deltaLink`; next round returns only changes, deletions as `"@removed": {"reason": "deleted"}`; "The returned events might include single instances or occurrences and exceptions of a recurring series"; `$select` not supported; `Prefer: odata.maxpagesize=N`. Unbounded `/events/delta` is beta-only.
- Batching (https://learn.microsoft.com/en-us/graph/json-batching): max 20 requests per `$batch`, `dependsOn` for ordering, each inner request individually throttled (429 inside the batch).
- Throttling (https://learn.microsoft.com/en-us/graph/throttling-limits, Outlook service): "10,000 API requests in a 10-minute period", "Four concurrent requests", "150 megabytes (MB) upload (PATCH, POST, PUT) in a 5-minute period" per app-ID + mailbox; Graph sends at most four unordered batch requests to Outlook in parallel.
- Change notifications (https://learn.microsoft.com/en-us/graph/change-notifications-delivery-webhooks): "you must create a publicly accessible, HTTPS-secured endpoint"; validation handshake must echo `validationToken` within 10 s; max subscription lifetime for Outlook events 10,080 minutes (change-notifications-overview). Not usable from a sandboxed Mac app without a relay -> poll with delta.

### 7.2 Google Calendar API (events)

Events resource (https://developers.google.com/workspace/calendar/api/v3/reference/events):
- `id`: client-settable on insert, base32hex (`a-v`, `0-9`), 5-1024 chars, "unique per calendar"; collisions are not guaranteed to be detected at creation.
- `iCalUID`: RFC 5545 UID, "must be supplied when importing events via the import method"; "only one of them [id or iCalUID] should be supplied at event creation time"; "all occurrences of one event have different ids while they all share the same iCalUIDs"; look-up with `events.list?iCalUID=`.
- `etag` (If-Match supported: "you must provide the current ETag value in the `If-Match` HTTP header in order to update the resource successfully", https://developers.google.com/workspace/calendar/api/guides/performance), `sequence` (writable), `updated` ("Updating event reminders will not cause this to change"), `recurringEventId`, `originalStartTime` ("uniquely identifies the instance within the recurring event series even if the instance was moved"), `status` (`cancelled` instances of an uncancelled series are exceptions and may carry only `id`, `recurringEventId`, `originalStartTime`), `extendedProperties.private` ("private to the copy of the event that appears on this calendar") / `.shared`, `source`, `transparency`, `visibility`, `locked`, `guestsCanModify`, `organizer.self`, `creator.self`.
- Extended properties (https://developers.google.com/workspace/calendar/api/guides/extended-properties): key <= 44 chars (longer silently dropped), value <= 1024 chars (silently truncated), <= 300 properties and 32 kB per event; query with `privateExtendedProperty=key%3Dvalue` (repeated constraints OR within a type, AND across private/shared); set via `patch`, delete by setting the value to `null`.
- `events.import` (https://developers.google.com/workspace/calendar/api/v3/reference/events/import): "add a private copy of an existing event to a calendar"; requires `iCalUID`, `start`, `end`; only `default` events.
- `events.list` (https://developers.google.com/workspace/calendar/api/v3/reference/events/list): `syncToken` cannot be combined with `iCalUID`, `orderBy`, `privateExtendedProperty`, `q`, `sharedExtendedProperty`, `timeMin`, `timeMax`, `updatedMin`; with a sync token "All events deleted since the previous list request will always be in the result set" and `showDeleted=false` is not allowed; expiry -> "410 GONE ... the client should clear its storage and perform a full synchronization without any syncToken". `singleEvents=true` expands instances; `showDeleted` returns `status=cancelled` items (cancelled instances only when `singleEvents` is also true); `timeMin` is a bound on the *end* time, `timeMax` on the *start* time; `maxResults` default 250, max 2500; `eventTypes` (`default`, `focusTime`, `outOfOffice`, `workingLocation`, `birthday`, `fromGmail`). Sync guide (https://developers.google.com/workspace/calendar/api/guides/sync): run the initial list with your filters (e.g. `timeMin`), store `nextSyncToken` only after the last page, then incremental lists with only `syncToken`.
- Push (https://developers.google.com/workspace/calendar/api/guides/push): HTTPS endpoint with a valid certificate, no payload ("you will need to make another API call"), channels must be re-created, delivery not guaranteed -> again poll.

---

## 8. Recommended two-way sync algorithm (for the Swift app)

### 8.1 Persist per mapped pair (SQLite / GRDB or Core Data)

```
pair(
  pair_id            TEXT PRIMARY KEY,   -- UUID; also written into both remote items as a marker
  origin             TEXT,               -- 'graph' | 'google' : side where the item was first seen
  -- side A: Microsoft Graph
  graph_id           TEXT UNIQUE,        -- fetched with Prefer: IdType="ImmutableId"
  graph_icaluid      TEXT,
  graph_change_key   TEXT,               -- version token last observed/written
  graph_last_mod     TEXT,               -- lastModifiedDateTime last observed/written
  graph_fingerprint  TEXT,               -- hash of canonical content as last read back from Graph
  -- side B: Google
  google_id          TEXT UNIQUE,
  google_icaluid     TEXT,
  google_etag        TEXT,
  google_updated     TEXT,
  google_sequence    INTEGER,
  google_fingerprint TEXT,
  -- bookkeeping
  last_synced_at     TEXT,
  state              TEXT,               -- 'synced' | 'tombstone' | 'conflict' | 'suspended'
  tombstone_at       TEXT
)
pending_op(op_id PK, pair_id, side, kind /*create|update|delete*/, client_token /*Graph transactionId / Google id*/,
           payload_fingerprint, attempts, last_error, created_at)
side_state(side, calendar_id, cursor /*Graph deltaLink | Google syncToken*/, window_start, window_end, last_full_sync_at)
```

Why each field: ids+versions are what OCS persists; fingerprints are vdirsyncer's `hash` and are what stops version-only bumps from propagating; `origin` is inovex's `SourceID` (loop breaker, "whose copy is this"); tombstones are keeper.sh's "mapping row that outlives the event" and vdirsyncer's warning that with `partial_sync=ignore` deleted events "reappear"; `pending_op` gives idempotent retry; `side_state` holds delta/sync tokens as OCS's `StateTokens` and DAVx5's `SyncState` do.

Canonical fingerprint: normalise before hashing (vdirsyncer `normalize_item`): subject, start/end as UTC instants (+ all-day flag with date-only values), location, body as plain text with whitespace collapsed, reminder minutes, showAs/transparency, visibility/sensitivity, recurrence rule in a normalised form, attendee e-mail set (lower-cased) if you sync attendees, exception set (RECURRENCE-ID -> fingerprint). Exclude anything the server rewrites (HTML bodies, Teams blobs, timestamps, etags, response status of other attendees).

### 8.2 Change detection without feedback loops

1. Pull changes per side: Graph `calendarView/delta` with the stored `deltaLink` (fall back to a full `calendarView` enumeration when the token is rejected or the window moves); Google `events.list` with `syncToken` (+`showDeleted=true`, `singleEvents` chosen consistently - see 8.6); on 410 clear the token and do a full list with `timeMin/timeMax`. Store the new cursor only after the whole page sequence has been processed (Google guide).
2. For each remote item in a known pair compute `versionChanged = (token != stored token)` and only then `contentChanged = fingerprint(item) != stored fingerprint`. Classify `Changed` only if both are true; if only the token moved, update the stored token and fingerprint (if different) silently. This is vdirsyncer's `is_changed` and it absorbs: your own writes (Graph bumps `changeKey`/`lastModifiedDateTime` on every PATCH; Google bumps `etag` on reminder edits without touching `updated`), server-side normalisation, and the other user's RSVP noise.
3. After every write, read back the item (Graph PATCH/POST return the event; Google insert/update return the event) and store its token *and the fingerprint of the returned content*, not of the payload you sent (OCS `SaveAndReload`, vdirsyncer `Update` storing the returned etag + item hash). If the read-back fingerprint differs from what you intended (server rewrote something), do not treat that as a remote change next time: it is already the baseline.
4. Never trust `lastModifiedDateTime`/`updated` for *detection*; use them only for *conflict ordering* (OCS Automatic compares content timestamps `LastModificationTime` vs `LAST-MODIFIED`).

### 8.3 Decision table (per pair, after classification; A = Graph, B = Google)

| A | B | action | relation afterwards |
|---|---|---|---|
| New (no pair; carries no marker) | - | create in B (with marker + client id); if B already holds an item with the same marker/iCalUID -> link instead | new pair |
| - | New | create in A (with marker, `transactionId`) | new pair |
| New with marker/iCalUID matching an existing B item | present | re-link (state-loss recovery); if fingerprints differ -> conflict policy | pair rebuilt |
| Unchanged | Unchanged | nothing | keep |
| Changed | Unchanged | update B (Google `If-Match: etag`); on 412 -> reclassify next run | tokens+fingerprints of both sides refreshed |
| Unchanged | Changed | update A (compare `changeKey` just before PATCH; Graph has no If-Match) | same |
| Changed | Changed | fingerprints equal -> just refresh; else conflict policy (8.4) | per policy |
| Deleted (confirmed) | Unchanged | delete B | pair -> tombstone |
| Unchanged | Deleted (confirmed) | delete A | tombstone |
| Deleted | Deleted | nothing | tombstone (or drop) |
| Changed | Deleted | conflict policy for delete-vs-edit (8.4) | per policy |
| Deleted | Changed | same | per policy |
| Out of window on one side only | any | treat as Unchanged; do **not** propagate a deletion unless a direct GET returns 404/410 (Graph) or `status=cancelled`/404 (Google) | keep |
| Both out of window | - | suspend the pair (keep row, stop evaluating) | `suspended` |

"Deleted (confirmed)" means: the item disappeared from the listing/delta AND a direct `GET /events/{id}` (Graph) or `events.get` (Google) confirms it is gone or cancelled. OCS skips this check and therefore documents that different window handling "can cause duplicates or deletions"; the direct check costs one request per suspected deletion and removes that class of bug entirely.

Window: evaluate the window with the same rule on both sides (overlap semantics: Google `timeMin` bounds the end, `timeMax` the start; Graph `calendarView` is also overlap-based) and make it generous for recurring series (OCS: "larger than the largest interval of your recurring events"). Keep pairs that leave the window as `suspended` rather than deleting their rows so that an item that comes back (window slides, event moved) re-links instead of being duplicated.

### 8.4 Conflict policy (configurable, like OCS and vdirsyncer)

- `newerWins` (default; OCS Automatic): compare `lastModifiedDateTime` (Graph) vs `updated` (Google), ties -> a configured preferred side. Apply field-wise only if you can attribute fields; otherwise take the whole item (vdirsyncer: "never attempts to automatically merge").
- `graphWins` / `googleWins` (OCS OutlookWins/ServerWins; vdirsyncer "a wins"/"b wins").
- `keepBoth` (SYNAPSE): recreate the loser as a new event with a suffix - safe but noisy.
- `ask` (vdirsyncer command / `null`): mark the pair `conflict`, show it in the UI, do nothing until resolved.
- Delete-vs-edit: OCS Automatic lets the deletion win ("deletions have higher priority than changes"); SYNAPSE lets the edit win. Recommend: deletion wins when the deleting side is the item's `origin` (the organiser's copy was cancelled), edit wins otherwise; make it a setting, and always keep a tombstone so the UI can offer "restore".

### 8.5 Deletions, tombstones, resurrection

- Keep the pair row as a tombstone for at least one full-window cycle after a delete; a remote item that still carries the pair marker is then recognised as "already deleted on the other side" and removed (keeper.sh orphan sweep) instead of being re-created (inovex's weakness).
- Loop breaker for independent runs: write `origin` into the marker (inovex `SourceID`), never create on side X an item whose marker says it originated on X.
- vdirsyncer's `StorageEmpty` guard: if one side suddenly returns zero items while the pair table is non-empty, abort and ask instead of deleting everything on the other side. Same for an auth failure or a 5xx during listing - a failed listing must never be read as "everything was deleted".

### 8.6 Recurrence

Decide one of two models and apply it consistently:
- Series-level (OCS, DAVx5): map Graph `seriesMaster` + its `exceptionOccurrences`/`cancelledOccurrences` to a Google recurring event + instance overrides (Google: instances are separate resources with `recurringEventId` + `originalStartTime`; cancelled instances are exceptions with `status=cancelled`). Needs `singleEvents=false` on Google and `/events` (not `calendarView`) or master lookups on Graph; Graph delta on `calendarView` returns occurrences, so you have to fold them back to `seriesMasterId`. Pitfalls: Outlook's `ErrorOccurrenceCrossingBoundary` rule (an exception cannot cross neighbouring occurrences; OCS reorders exceptions to work around it), DST-dependent exception times, yearly-interval quirks, one RRULE only.
- Instance-level (inovex, gboeing, keeper): expand both sides (`singleEvents=true`, `calendarView`) and sync each occurrence as an independent event within the window. Simpler and robust for busy-block mirroring, but edits to the series on the target are impossible and the window edge produces churn.
For a first version prefer instance-level for mirrored "busy" copies and series-level only for items the user owns on both sides. SYNAPSE's rule ("read recurring events, never write them back as a flattened rule") is the minimum safety net: never replace a series with a single-instance PATCH.

### 8.7 Partial failures and idempotent retries

- Journal first: insert a `pending_op` row (with a fresh `client_token`) before issuing a create; delete it only after the mapping row has been written with the returned ids/tokens. On startup, replay pending ops.
- Idempotent creates: Graph `transactionId` (retrying the POST with the same id returns the already-created event instead of a duplicate); Google client-supplied `id` (base32hex of the pair UUID) so a retry gets a 409 "already exists" that you resolve by `events.get` - or `events.import` keyed by `iCalUID`. Before retrying a create whose outcome is unknown, search the target by marker (`privateExtendedProperty=pairId%3D...`, Graph `$filter` on the extended property) - OCS's duplicate cleaner is the fallback you want to avoid needing.
- Conditional updates: Google `If-Match: <etag>` -> 412 means the plan is stale; drop the op and reclassify next run (vdirsyncer `PreconditionFailed`, DAVx5 412 -> "server wins and is downloaded instead"). Graph: no `If-Match`, so re-GET `changeKey` immediately before PATCH and skip if it moved; detect lost updates afterwards via fingerprint mismatch.
- Keep the mapping on update/delete failure (OCS `DoNothing(known)`), drop nothing; 404 on delete = success (OCS `TryDelete`, inovex Google delete).
- Transactions: compute the whole plan, then execute; commit per pair (vdirsyncer per-ident rollback) rather than per run so one failure does not block the rest; write cursors (delta/sync tokens) last.
- Throttling: honour `Retry-After`; cap Graph concurrency at 4 per mailbox and keep well under 10,000 req/10 min; batch Graph reads with `$batch` (20) using `dependsOn` only when order matters; retry Google `rateLimitExceeded`/429/5xx with exponential backoff and jitter.

### 8.8 Re-matching orphaned items after state loss

Order of evidence, strongest first (run during a "rebuild" pass that creates pairs but writes nothing unless fingerprints differ, exactly like OCS `CreateFor_Unchanged_Unchanged` and vdirsyncer's same-hash `ResolveConflict`):
1. Marker on the remote item: Google `extendedProperties.private` { `app.pairId`, `app.origin`, `app.peerId` } (keys <= 44 chars, values <= 1024) and Graph `singleValueExtendedProperties` `String {YOUR-GUID} Name PairId` (or an open extension). Both are server-filterable, so a rebuild is one filtered list per side.
2. iCalUID: when you create the Google copy of a Graph event use `events.import` with `iCalUID = graph.iCalUId` (Graph's `iCalUId` is read-only, so store Google's `iCalUID` in the Graph marker instead). Note Graph's `iCalUId` differs per occurrence and Google's is shared by all instances - only compare at the level you sync.
3. Fuzzy: subject (case-insensitive group key) + start/end instants + all-day flag (OCS `InitialEventEntityMatcher`), one-to-one, optionally location; present multi-matches to the user.
4. Anything unmatched after that is "new" on its side and will be created - so run steps 1-3 before step 4 to avoid duplicates, and provide a "merge duplicates" tool (OCS duplicate cleaner: same start, end, subject).

### 8.9 Scheduling

Poll both deltas every 1-5 minutes (OCS default 30 min is for a heavyweight full sync; delta polls are cheap), plus an immediate partial run when the app observes a local edit or an EventKit/UI action, debounced by ~10 s (OCS `_partialSyncDelay`), with a single-run mutex and "full sync first, then queued partials" (OCS `RunAllPendingJobs`). Webhooks are not realistic without a relay (Graph requires a public HTTPS endpoint; Google push requires a certificate-validated HTTPS server).

### 8.10 Pitfall checklist

- Graph ids change when an event moves unless you send `Prefer: IdType="ImmutableId"` on every request.
- Graph `iCalUId` is per-occurrence and read-only; Google `iCalUID` is per-series and only settable via `import`/insert.
- Creating a Graph event with attendees sends invitations (inovex comment, OCS Google default `MapAttendees = false`); Google `sendUpdates=none` avoids mail. For mirrored copies strip attendees or you will spam real people.
- Google `updated` does not move on reminder changes, `etag` does; Graph `changeKey` moves on everything. Fingerprints, not tokens, decide propagation.
- Sync tokens die (Google 410, Graph token rejection): always have a full-window fallback and compare against the pair table, never wipe (gboeing's wipe-and-recreate needs a dedicated calendar).
- Window edges and recurrence expansion differ per platform; never infer deletion from absence in a window listing alone.
- Time zones: Graph returns `start.dateTime` + `timeZone` (use `Prefer: outlook.timezone="UTC"` as inovex does); Google all-day events use exclusive end dates; Outlook requires all-day events to start/end at midnight in one time zone.
- Extended-property limits (44/1024/300/32 kB) and Graph extension throttling (455 req/10 s) - keep markers small.
- Tokens in the macOS Keychain (SYNAPSE: keyring, inovex: age-encrypted file is the non-native alternative); PKCE public client for Graph (`Calendars.ReadWrite offline_access`), loopback redirect.
- AGPL: OCS and keeper.sh are AGPL-3.0 - study, do not copy code into a closed-source app; vdirsyncer is BSD-3, inovex MIT, DAVx5 GPL-3.

---

## 9. Source index

Outlook CalDav Synchronizer
- https://github.com/aluxnimm/outlookcaldavsynchronizer
- https://caldavsynchronizer.org/documentation/ ; https://sourceforge.net/p/outlookcaldavsynchronizer/wiki/Home/
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/Synchronization/Synchronizer.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/Synchronization/StateCreationStrategies/TwoWayInitialSyncStateCreationStrategy.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/Synchronization/StateCreationStrategies/OneWayInitialSyncStateCreationStrategy_AToB.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/Synchronization/StateCreationStrategies/ConflictStrategies/ConflictInitialSyncStateCreationStrategyAWins.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/Synchronization/StateCreationStrategies/ConflictStrategies/ConflictInitialSyncStateCreationStrategyAutomatic.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/Synchronization/States/UpdateFromNewerToOlder.cs (+ CreateInB.cs, UpdateAToB.cs, DeleteInB.cs, RestoreInB.cs, StateBase.cs)
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/EntityState.cs ; .../GenSync/EntityVersion.cs ; .../GenSync/IdWithHints.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/EntityRepositories/VersionAwareEntityStateCollection.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/EntityRelationManagement/IEntityRelationData.cs ; .../EntityRelationDataAccess.cs ; .../StateTokens.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/GenSync/InitialEntityMatching/InitialEntityMatcherByPropertyGrouping.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/Implementation/SynchronizationMode.cs ; .../ConflictResolution.cs ; .../InitialSyncStateCreationStrategyFactory.cs ; .../CalDavRepository.cs ; .../WebDavCollectionSyncEntityStates.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/Implementation/Events/OutlookEventRelationData.cs ; .../AppointmentId.cs ; .../OutlookEventRepository.cs ; .../EventEntityMapper.cs ; .../EventSynchronizationInterceptor.cs ; .../DuplicateEventCleaner.cs ; .../InitialEventEntityMatcher.cs ; .../EventEntityMatchData.cs ; .../EventConflictInitialSyncStateCreationStrategyAutomatic.cs ; .../OutlookCaldavEventUpdateFromNewerToOlder.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/Implementation/GoogleContacts/GoogleContactRelationData.cs ; .../GoogleContactVersion.cs ; .../GoogleContactVersionComparer.cs ; .../GoogleTasks/GoogleTaskRelationData.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/Implementation/TimeRangeFiltering/DateTimeRangeProvider.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/DataAccess/CalDavDataAccess.cs ; .../WebDavDataAccess.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/Contracts/Options.cs ; .../ServerAdapterType.cs ; .../EventMappingConfiguration.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/ProfileTypes/ProfileTypeBase.cs ; .../ProfileTypes/ConcreteTypes/GoogleProfile.cs ; .../Ui/Options/OptionTasks.cs
- https://raw.githubusercontent.com/aluxnimm/outlookcaldavsynchronizer/master/CalDavSynchronizer/Scheduling/SynchronizationProfileRunner.cs ; .../DateTimeEqualityComparer.cs

vdirsyncer
- https://vdirsyncer.pimutils.org/en/stable/config.html ; https://vdirsyncer.pimutils.org/en/stable/_sources/config.rst.txt
- https://unterwaditzer.net/2016/sync-algorithm.html
- https://raw.githubusercontent.com/pimutils/vdirsyncer/main/vdirsyncer/sync/__init__.py ; .../sync/status.py ; .../sync/exceptions.py ; .../storage/base.py ; .../storage/google.py ; .../vobject.py ; .../repair.py

inovex/CalendarSync
- https://github.com/inovex/CalendarSync ; https://github.com/inovex/CalendarSync/blob/main/docs/adapters.md
- https://raw.githubusercontent.com/inovex/CalendarSync/main/internal/sync/controller.go ; .../internal/sync/synchronisation.go ; .../internal/models/metadata.go ; .../internal/models/event.go
- https://raw.githubusercontent.com/inovex/CalendarSync/main/internal/adapter/google/client.go ; .../google/event.go ; .../google/retry.go ; .../google/adapter.go
- https://raw.githubusercontent.com/inovex/CalendarSync/main/internal/adapter/outlook_http/client.go ; .../outlook_http/models.go ; .../outlook_http/adapter.go
- https://raw.githubusercontent.com/inovex/CalendarSync/main/internal/auth/handler.go ; .../internal/auth/storage_encryption.go ; .../cmd/calendarsync/main.go

keeper.sh
- https://github.com/ridafkih/keeper.sh ; https://keeper.sh/

DAVx5
- https://manual.davx5.com/technical_information.html
- https://raw.githubusercontent.com/bitfireAT/davx5-ose/main/core/src/main/kotlin/at/bitfire/davdroid/sync/SyncManager.kt ; .../resource/local/LocalEvent.kt ; .../resource/local/SyncState.kt

SYNAPSE, gboeing
- https://github.com/velle999/SYNAPSE ; https://github.com/velle999/SYNAPSE/wiki/Calendar
- https://github.com/gboeing/outlook-to-google-calendar ; https://raw.githubusercontent.com/gboeing/outlook-to-google-calendar/main/src/outlook_to_google.py

Microsoft Graph
- https://learn.microsoft.com/en-us/graph/api/resources/event?view=graph-rest-1.0
- https://learn.microsoft.com/en-us/graph/api/event-update?view=graph-rest-1.0
- https://learn.microsoft.com/en-us/graph/delta-query-events
- https://learn.microsoft.com/en-us/graph/api/resources/extended-properties-overview?view=graph-rest-1.0
- https://learn.microsoft.com/en-us/graph/json-batching
- https://learn.microsoft.com/en-us/graph/throttling-limits
- https://learn.microsoft.com/en-us/graph/change-notifications-overview ; https://learn.microsoft.com/en-us/graph/change-notifications-delivery-webhooks

Google Calendar API
- https://developers.google.com/workspace/calendar/api/v3/reference/events
- https://developers.google.com/workspace/calendar/api/v3/reference/events/list
- https://developers.google.com/workspace/calendar/api/v3/reference/events/import
- https://developers.google.com/workspace/calendar/api/guides/sync
- https://developers.google.com/workspace/calendar/api/guides/extended-properties
- https://developers.google.com/workspace/calendar/api/guides/performance
- https://developers.google.com/workspace/calendar/api/guides/push
