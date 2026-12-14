# Movie Platform

Canonical domain vocabulary for catalog management, playback control, viewer subscriptions, and offline access across mobile, desktop, and web clients.

## Language

### Catalog & Media

**Title**:
A standalone feature film or an episodic series listed in the catalog for discovery and playback.
_Avoid_: Movie, Film, Show

**Season**:
A numbered grouping of episodes belonging to an episodic Title.
_Avoid_: Part, Series, Volume

**Episode**:
A single playable installment of a Title, either standalone or within a Season.
_Avoid_: Chapter, Video, Clip

**Media Asset**:
A playable audio-visual stream source attached to an Episode, carrying its delivery format, resolution ceiling, and protection rules.
_Avoid_: Link, Stream URL, Server

**Subtitle Track**:
A timed text file paired with an Episode in a specific language.
_Avoid_: Caption, Sub

**Source Provider**:
An external catalog or stream origin supplying metadata or playable Media Assets for ingestion.
_Avoid_: Scraper, Crawler, Feed

### Access, Billing & Playback

**Plan**:
A commercial tier defining price, billing cycle length, concurrent stream limit, maximum resolution, and offline download allowance.
_Avoid_: Tier, Package, Level

**Subscription**:
A viewer's active or historical assignment to a Plan backed by a payment provider or system grant.
_Avoid_: Membership, Order, Account status

**Entitlement**:
The effective playback and download permissions computed for a viewer from free-preview rules and active Subscriptions.
_Avoid_: Permission, Access flag, Role

**Device**:
A registered client installation identified by platform and fingerprint that consumes streams or offline licenses.
_Avoid_: Client, Machine, Hardware

**Playback Session**:
An authorized viewing lease granting a specific Device temporary access to stream an Episode at its allowed quality.
_Avoid_: Stream, View, Connection

**Playback Lease**:
A time-bounded concurrency slot held by a Playback Session and extended periodically while viewing continues.
_Avoid_: Lock, Heartbeat, Slot

**Offline Authorization**:
A device-bound grant permitting encrypted local storage and playback of an Episode until a fixed expiration timestamp.
_Avoid_: Download ticket, Local license

### Viewer Activity

**Watch Progress**:
The recorded playback timestamp and completion state for a viewer on an Episode.
_Avoid_: History, Bookmark, Resume point

**Watchlist**:
The set of Titles saved by a viewer for later viewing.
_Avoid_: Favorites, Saved list
