# Langlets - Language Learning Platform Architecture

## Project Overview

**Langlets** is a Rails-based language learning platform that creates interactive activities from multimedia content (primarily YouTube videos) with synchronized bilingual text, word-level translations, and various learning exercises. The platform is branded as "MúsicaLingo" and focuses on song-based language learning.

## Technology Stack

- **Runtime**: Ruby 4.0.10
- **Framework**: Ruby on Rails 8.1.4.1 (Rails 8.0 configuration defaults for upgrade compatibility)
- **Database**: PostgreSQL with JSONB support
- **File Storage**: Active Storage (local/cloud)
- **Frontend**: Rails views with JavaScript
- **Background Jobs**: Solid Queue
- **Package Management**: Bun (JavaScript), Bundler (Ruby)

## Development email testing

Mailpit runs continuously on the development machine as the systemd unit in
`config/systemd/mailpit.service`; it is independent of `./bin/dev`. All
development Action Mailer deliveries go to its SMTP listener at
`127.0.0.1:1025`, with no authentication or TLS. The service listens on every
network interface at port 1025 and accepts every recipient into one local inbox
without delivering to the internet. Use addresses such as
`learner@example.test` for signup and invitation testing. Development raises
delivery errors when the inbox is unavailable.

Open **http://devbox:8025** to view HTML, plain text, headers and links. The HTTP
listener binds only to the devbox's private Tailscale address; it is not exposed
on the machine's public interfaces. The HTTP API at `/api/v1/messages` supports
automated receipt checks. Messages persist in `/var/lib/mailpit/messages.db`
across service and machine restarts and can be deleted in the inbox UI. The
installed binary is the pinned Mailpit v1.31.1 downloaded and checksum-verified
by `bin/mailpit`. Test environment mail continues to use Rails' `:test` delivery
method; production continues to use authenticated Mailgun SMTP.

## Production deployment

Production is deployed with Kamal to `langlets.app` and `he.langlets.app`. Kamal Proxy terminates
TLS and routes requests to the `web` role. A dedicated `job` role runs
`bin/jobs`; jobs are not run inside Puma. Application images are delivered
through Kamal's temporary `localhost:5555` registry, so deployment does not
depend on a persistent third-party container registry. PostgreSQL 17 is a Kamal
accessory on the same private Docker network, persists in its `data` accessory
directory, and does not publish port 5432 on the host.

The Docker build installs JavaScript dependencies with `npm ci` using the
committed `package-lock.json`. Asset precompilation sets `SKIP_YARN_INSTALL=1`
to reuse that installation for both JavaScript and CSS builds.

Production deploys run automatically from `.github/workflows/deploy.yml` after
each push to `main`, and can also be started manually using GitHub Actions'
**Run workflow** control. The deploy workflow runs on Ubuntu 24.04 and reads the Ruby version from
`.ruby-version`. Keep that pin in sync with the production Dockerfile. The
workflow checks out the triggering commit and serializes deployments. Its
GitHub Actions secrets are `RAILS_MASTER_KEY`, `KAMAL_SSH_PRIVATE_KEY`, and
`KAMAL_SSH_KNOWN_HOSTS`. The Rails key decrypts the production credentials;
`.kamal/secrets` derives `DATABASE_URL` and `POSTGRES_PASSWORD` from those
credentials. Kamal runs the temporary registry on the GitHub-hosted runner and
makes it available to the production host over its SSH tunnel, so no registry
port or registry credentials are exposed.

The application, Solid Cache, Solid Queue, and Solid Cable share the
`langlets_production` database and use separate `public`, `cache`, `queue`, and
`cable` schemas. `DATABASE_URL` is injected from the encrypted
`db.kamal.url` production credential; `db.production.url` is retained as the
legacy production database source during migration. Active Storage remains on
S3, so application containers do not need a persistent file volume.

Public Android releases are the exception to that storage rule. The host keeps
signed, immutable APKs in `/srv/langlets-downloads/android`, and Kamal mounts
`/srv/langlets-downloads` read-only at `/rails/public/downloads` in application
containers. Kamal Proxy forwards download requests to the web container, where
Thruster serves the static file without a Rails controller. The public homepage
hero links to the versioned APK with a store-style Android download badge and
to the iPhone beta in TestFlight with a matching badge; other web pages do not
carry a global app-download strip.
The current public Android release is 1.2 (version code 4), served at
`/downloads/android/langlets-1.2.apk`. Upload the matching APK before deploying
a release-setting change; a missing APK returns an HTML 404 page to downloaders.
`config/android_release.properties` is the shared version source for Gradle, the web URL, and
`bin/upload-android-release`; that script verifies the APK signature when the
Android build tools are available, uploads atomically over SSH, and compares
the local and remote SHA-256 checksums. Rails registers the standard
`application/vnd.android.package-archive` media type so static responses are
identified as APKs rather than generic text files.

The single-server deployment deliberately uses one Puma worker, one Solid Queue
worker process, and one three-thread job worker. The host has swap to absorb
short memory spikes, but sustained workload growth should be handled by
increasing the VM size before raising concurrency.

The worker polls two Solid Queue queues in priority order, `[ default, audio ]`
(`config/queue.yml`) — it only pulls from `audio` once `default` is empty.
`GeneratePhraseAudioJob` and `GenerateTokenAudioJob` run on `audio` because
course imports and `BackfillMissingTokenAudioJob` can enqueue hundreds of them
at once; without the split that flood sits ahead of time-sensitive `default`
jobs like `CreateCourseJob` and starves the pipeline for as long as the backlog
takes to drain.

## Daily repository status reports

`.github/workflows/daily-repo-status.md` defines a GitHub Agentic Workflow
that runs daily or through `workflow_dispatch`. It uses the Copilot engine with
an explicit `gpt-6-luna` model and the `COPILOT_GITHUB_TOKEN` repository secret.
Successful compilation does not verify model availability for that account.

The agent reads repository activity with read-only GitHub permissions. Its
safe-output job creates one issue prefixed with `[repo-status]`, applies the
`report` and `daily-status` labels, and closes older reports. GitHub references
and mentions are restricted by the workflow's safe-output configuration.

Edit the Markdown source and regenerate the committed
`.github/workflows/daily-repo-status.lock.yml` with
`gh aw compile daily-repo-status`; do not edit the generated YAML directly.

## Core Architecture

### Product analytics

PostHog receives server-side events through `posthog-ruby` and `posthog-rails`.
`config/initializers/posthog.rb` reads the project key from production Rails
credentials (`posthog.api_key`), with `POSTHOG_API_KEY` as an override, and uses
`posthog.secret_key` (or `POSTHOG_SECRET_KEY`) for authenticated server features.
It uses the US ingest host unless `POSTHOG_HOST` is set. A missing project key disables event
delivery in every environment without preventing the application from booting;
development and test do not send events. Automatic
exception capture is off to keep request data out of analytics; the app ignores
client-supplied PostHog identity headers.
The SDK's default request URL, IP, method, and user-agent properties are
removed before sending; only explicitly supplied properties are retained.

`ApplicationController#track_event` supplies a stable `user:<id>` distinct ID
for signed-in users or a random session-scoped guest ID. It adds locale and
web/native platform, catches SDK errors so analytics cannot fail requests, and
records `$pageview` for successful HTML GETs. Each page view includes a
query-free `$current_url` so PostHog's URL / Screen column and web analytics
recognize the page. Page paths and URLs omit query parameters;
admin pages, setup-token pages, Turbo frames, and prefetches are excluded.
Explicit events cover email and social signup/signin, guest video selection, import
requests/retries, first activity and lesson completion, review completion,
course enrollment, saved/removed and manually added words, prospect submission
and activation, and successful Apple subscription verification. Event properties
use record IDs and short categorical values; they never include email,
credentials, lesson content, or video URLs. Clarity is no longer loaded. The
English and Spanish privacy pages describe this collection.

### Admin operations panel

`/admin` is an English-language operations area using Rails views and a dedicated,
responsive stylesheet/layout with native safe-area spacing. The shared user menu
links to it only for administrators. Every controller inherits
`Admin::BaseController`, which requires Devise authentication and `User#admin?`
(the existing `User::ADMIN_EMAIL` rule); signed-in non-admins receive 403 on
both reads and mutations. Admin pages omit analytics scripts and send noindex
markup. The new namespace uses the existing default native routing rule; iOS
and Android tab URLs and their bundled path configurations remain unchanged.

The overview counts users, all Channel STI types, active requests, and failures.
Users can be searched by email and granted Pro through a POST action that locks
the account and calls `User#pro!` only if no current entitlement exists. This
uses the existing 100-year manual subscription grant, preserving credit balances
and avoiding duplicate grants on repeated clicks. No Apple subscription state
is edited.

Channels can be searched by name, slug, or owner email. Channel details enumerate
`ChannelItem` directly, including private, Pro, and system publications, without
learner visibility, language, or translation-readiness filters. Each publication
links to the course and its shared pipeline record when available.

Pipeline runs enumerate all `ImportRequest` rows with status, origin and search
filters, requester, languages, progress, attempt start/update times, and technical
failure reasons. Every guest import appears twice here — once as the admin-owned
`guest_started` placeholder and once as the visitor's own claimed request — so
placeholder rows carry a **Guest** badge and the origin filter (`?origin=user`
/ `?origin=guest`, ignored for any other value) narrows the list to real user
requests. Without that, the list reads as though the admin account is starting
an import alongside every user. Detail pages also display escaped callback errors from the associated
`CreateSongProgress`. Shared pipeline records have a separate listing that includes
console-created records without requests; list queries omit the large JSONB data
column. All main listings and channel/request details paginate in groups of 30.

A failed request can be retried by POST through `ImportRequest#retry!`, preserving
its existing handling of course state, translation-only recovery, active siblings,
timeouts, cached completed steps, and publication charges. The action locks the
shared pipeline record and reloads/locks the request to serialize repeated admin
submissions. Invalid retries display the model's actionable rejection. Requests
missing their course or pipeline require a new import; standalone pipeline records
without requests still require console recovery. These screens expose current
attempt state, not an execution audit log: the existing retry method resets
`created_at`, and callback errors can survive from earlier attempts.

### Console transcript correction

Production transcript repairs are exposed as transactional model methods for
Rails console use. `Phrase#correct_text(old_text, new_text)` requires
`old_text` to equal the complete persisted phrase and a uniform token index
type. It computes every difference between the complete old and new texts,
removes tokens that do not map wholly and contiguously across those changes,
and remaps preserved token indexes. Character-indexed phrases compare
characters; word-indexed phrases compare `String#tokenize` results. It returns
a hash keyed by affected `Activity` records with the number of removed token
joins for each. Identical old and new text is valid for translation-only
repairs and preserves every token.

`Phrase#create_token(text, translations)` selects the first occurrence that
does not overlap an existing token, preserves the phrase's index type, creates
translations by language ISO code, and relies on the PhraseToken creation
callback to enqueue fresh TTS audio outside development. A Phrase instance
retains the verified index type after `correct_text`, allowing replacement
tokens to be created even when the correction removed every old token.

`Course#correct_text(old_text, new_text, tokens:, translations:)` finds every
phrase in the Course medium whose complete L1 text exactly equals `old_text`,
delegates each repair, creates the requested tokens for each corrected phrase,
and upserts each phrase-level translation supplied by language ISO code. It
restores each affected activity's previous token count by randomly selecting
from the new tokens belonging to that same phrase when replacement tokens were
supplied. When `tokens:` is omitted, invalidated tokens and their activity joins
remain deleted while the returned hash still reports the affected activities.
All matching phrase
corrections, token and translation creation, and activity restoration share one
database transaction. When the Course has a `CreateSongProgress`, the same
transaction finally force-rebuilds its cached data from the corrected persisted
course, so later translation runs and exports cannot reuse stale phrase,
translation, or token data. `translations:` is required and `tokens:` is
optional; token specs accept either nested `[text, translation_hash]` pairs or
the equivalent flat alternating console form.

### Channels

Every User owns one private default Channel, provisioned atomically with the
account and recoverable through `User#provision_default_channel!`. Channels are
language-neutral publishing identities, not course ownership: `courses.user_id`
remains historical creator data, while `ChannelItem` determines which identity
contributed a Course. A unique partial index guarantees one default per owner,
and `[channel_id, course_id]` makes publishing safe to retry.

`Channel` is an **STI base class** with three subclasses. `ProChannel` is a private
Channel holding everything a Langlets Pro subscriber imports, whose defining
property is that owning it is not enough to read it — see *Langlets Pro* below.
`SystemChannel` is the platform's singleton curated catalog. It returns
`visibility == "system"` and the corresponding predicate from STI behavior,
independently of the inherited visibility column, and makes publication free by
overriding the same `charge_for!` hook as Pro. Because Channel is a base class,
**an unscoped `Channel.where(…)` sees all subclass rows**: any query that
means "ordinary channels" has to say `type: nil`, and the two that do
(`Channel.owned_grant` and `Ability`'s `can :manage`) each say why.

Visibility is `private`, `shared`, `public`, or `system`. Private content is readable only
by its owner and administrators. Shared Channels are invite-only and become
readable only after an email-bound, expiring invitation is accepted and creates
a `ChannelSubscription`. Public Channels are readable to guests and signed-in
users who have the link, but are deliberately omitted from Home, Library,
gallery, API enumeration, and the sitemap. The sole system Channel is the
globally listed publishing source: `Channel.system` returns or provisions the
`SystemChannel` under `User::ADMIN_EMAIL`. A partial unique index on the
`SystemChannel` STI type enforces the singleton; system grants likewise query by
type rather than encoding the class as a magic visibility value. Publishing into
it is free because it is platform curation, not a course purchase by the
administrator; the exemption is the subclass's `charge_for!` override. Its
reported visibility is fixed. Moving another
Channel to private transactionally revokes pending invitations and removes
non-owner subscriptions. Only administrators may transition ordinary Channels
to or from public; no ordinary Channel can become the system Channel.

`ChannelContentQuery` defines separate read and listing boundaries. Direct
readability (`courses_visible_to`) uses public, system, subscribed, and owned
Channels. Browse surfaces use `courses_listed_to`/`items`, which replace public
with system while retaining subscribed and owned non-public Channels. It applies Course publication, translation
readiness, and optional learning-language filters, and orders contributions by
`channel_items.published_at`. When the same Course is published in multiple
listed Channels (e.g. the user's own default Channel and the system Channel),
the query deduplicates by `course_id` with `DISTINCT ON`, preferring the user's
own Channel so the same course never appears twice in a feed. Course cards do
not expose Channel names or link to Channel profiles. Reading Channel content
never creates an Enrollment; enrollment remains personal learning state.

### Marketing attribution and free Pro onboarding

Marketing follows the visitor independently of Channel access policies.
`ApplicationController` captures a nonblank string `utm_source` from URL query
parameters into `session[:utm_source]`, trimming whitespace and limiting it to
255 characters to bound the encrypted Rails session cookie. A later tagged
visit replaces the source; missing, blank, or structured parameters leave it
unchanged. Attribution lasts until successful prospect submission (or the Rails session ends) and follows navigation across
courses, including visits to courses from the user's own Library. It is not
persisted on the User or Enrollment, and separate browser sessions are independent.

Share an already accessible course using `/courses/:slug?utm_source=newsletter`.
The marker grants no access: Channel policies still authorize each course and
lesson. There is no MarketingChannel class or special marketing publication.
The single reversible `CreateMarketingProspects` migration creates prospects
with a nullable `utm_source` string and course, lesson, and user references.
It enforces case-insensitive email uniqueness and does not modify Channels.
Admin → Prospects lists signup/activation counts and paginated prospects with
their recorded source; Channels no longer has marketing publishing controls.

The three prospect controllers separate operations from public onboarding:
- `Admin::ProspectsController#index` is the authenticated, admin-only reporting
  page: signup/activation counts and a paginated list of captured prospects.
- `ProspectsController#create` captures the lesson visitor's email and attribution
  and queues invitation/notification emails; it does not create a User.
- `ProspectSetupsController#show/create` displays and redeems the emailed setup
  token, creating an account when needed and granting Pro through `Prospect#activate!`.


Every lesson finish by an unauthenticated visitor on a world-readable public or
system Channel course renders `lessons/marketing_finish` after the ordinary
completion/XP accounting, regardless of whether the session has an `utm_source`.
Attributed sessions continue to render it for signed-in learners. Untagged
signed-in sessions use the ordinary finish page. The marketing finish page
explains that AI created the lesson, invites the learner to create lessons from
YouTube/TikTok videos with free Pro, and provides a next-lesson/course link.
Current Pro users see a Create action. Ordinary course finish pages retain their
existing behavior. English, Hebrew and Spanish copy lives in `marketing.en.yml`,
`marketing.he.yml` and `marketing.es.yml`; the responsive marketing layout supports RTL, safe-area
insets, no-JavaScript forms, and noindex. Styling uses Tailwind utilities directly
in the ERB templates and the shared application stylesheet. Finish and account setup pages inherit
`current_theme`, including the default dark theme for guests, and use the lesson
palette: gray backgrounds and cards, muted supporting text, and emerald actions.
An explicitly selected light theme remains supported. Setup pages exclude third-party scripts
and set no-store and strict-origin headers to protect their email bearer token.
The marketing layout also uses `strict-origin` in its referrer meta tag: this
sends only the origin, never the setup token, while preserving the Origin header
Rails needs for CSRF checks on native browser form submissions. `no-referrer`
must not be used here; browsers then send `Origin: null` and Rails rejects both
the email-capture and password-setup POSTs even with a valid authenticity token.

`POST /courses/:course_id/lessons/:lesson_id/prospects` verifies course access,
lesson membership, and that the invitation is available before storing a
Prospect. It accepts unauthenticated visitors to world-readable courses without
campaign attribution; those Prospect rows have a nullable `utm_source`.
Emails are normalized and protected by a unique `lower(email)` database index.
First-submission attribution records the session UTM source, course, lesson and locale; duplicate
submissions retain it. Prospect rows track activation, the eventual account,
and each email delivery separately. Foreign keys nullify deleted courses, lessons and
accounts so deleting a course/user does not fail or erase acquisition history.
The endpoint rate-limits submissions per IP to ten per hour using Rails' cache
store and retains CSRF protection. The key explicitly uses `request.remote_ip`:
sessions sharing an IP share the limit, while different IPs have independent
limits. All create attempts count, including invalid submissions. The same successful response is used for new
and existing emails; invalid emails receive an inline error after redirect.
After persisting/finding the prospect and queuing delivery, the controller deletes
`session[:utm_source]`, making `marketing_visit?` false immediately. Persisted
Prospect attribution is retained. A one-request `flash[:prospect_submitted]`
shows the email confirmation on the redirected finish page without restoring
marketing attribution. Subsequent public-course finishes still show the join
invitation to unauthenticated visitors, while untagged signed-in learners return
to the ordinary page. Invalid/rejected submissions retain the source so the
visitor can retry. A later tagged URL starts a new attributed visit.

`DeliverProspectEmailsJob` sends a localized invitation with the account email,
free Pro offer and a setup link, plus a signup notification to `User::ADMIN_EMAIL`.
The HTML invitation uses a responsive, RTL-aware email layout with a branded card,
highlighted account address and prominent emerald setup action; its plain-text
alternative contains the same content and direct URL.
Each delivery has its own locked transaction and timestamp, so retries after an
admin-mail failure do not resend a successful invitation. Delivery failures retry
up to five times. Repeated submissions can resend invitations after one day;
the admin notification is sent once. As with any SMTP delivery, a process crash
after the provider accepts mail but before the timestamp commits can duplicate
that email. An exhausted job can be retried with
`DeliverProspectEmailsJob.perform_later(prospect.id)`.

The invitation uses `Prospect#generate_token_for(:setup)`, valid for seven days
and invalidated by `activated_at`. GET `/marketing/setup?token=…` only displays
setup; POST redeems it under a row lock. Merely submitting an address creates no
User and grants no entitlement. This keeps unverified visitors from reserving
someone else's login. A new recipient chooses and confirms a password, then
receives a confirmed User, its normal signup credits/default channel, and free
Pro in one transaction. The email link supplies proof of email ownership.
An existing account retains its password, confirmation state and OAuth identity;
the link upgrades it without signing the browser into that account. Both paths
redirect to the normal sign-in screen after activation. `User#pro!` supplies the
existing 100-year manual grant only when no live entitlement exists; active paid
subscriptions are left intact. Concurrent/replayed activation cannot double-grant.
Expired links can be renewed by returning to the lesson finish form; already
activated prospects receive a sign-in link on later eligible email submissions.

The new setup path uses the native default routing rule, and lesson finishes
continue to match the existing lesson rules. Both iOS and Android tab URLs were
checked; they remain `/app`, `/app/library`, `/app/vocabulary`, and
`/app/import_requests/new`. No native routing configuration or bundled fallback
changes are required. Guest lesson browsing remains a browser experience;
the native app's existing authentication gate still applies to course lessons.

### Course readability

Channel visibility governs **reading** a Course independently from listing it.
Courses published to public or system Channels are readable by the world;
everything else requires ownership, an accepted subscription, or admin. Only
system content is globally discoverable. Public content is unlisted, though an
Enrollment can surface it later in the learner's enrollment-driven Home and
Started Videos sections.

`Course#readable_by?(user)` is the single definition, and it is deliberately
expressed through `ChannelContentQuery.courses_visible_to`. `Ability` exposes it as `can :read, Course`
via a block, declared *before* the `return if user.blank?` guard so guests
carry the public/system-Channel rule. The block form means `accessible_by` cannot be
used for Course; listings go through `ChannelContentQuery` instead.

`Course#status` is orthogonal. `published` is a pipeline state meaning the AI
build finished — it never implied visibility, which is why
`status: :published` alone used to be enough to reach a Course by URL.

The one pre-publication exception is an EvaluationSignup waiting page. Its
provisional Course exists specifically so the first authenticated visit has a
stable `/courses/:slug` URL; `Course#readable_by?` admits only the User whose
single `evaluation_signup_id` points to that EvaluationSignup (or a user with
their own ImportRequest for that Course),
plus the ordinary admin override. It exposes no lessons or course actions and
switches to normal Channel authority as soon as the Course publishes.

The `CourseReadable` controller concern applies the rule wherever course
content renders: `courses#show`, `#mark_done`, `#reset_progress`,
`lessons#show`, `#finish`, `full_player#show`, and `course_playlists`. A
signed-out visitor is redirected to sign in carrying `?returnto=` (the param
this app's `after_sign_in_path_for` honours — not Devise's stored location),
because authenticating may genuinely grant access. A signed-in user who still
lacks access gets a 404 rather than a 403, so the response never confirms which
imports exist.

Listing surfaces use the narrower listed scope: the home page grid, gallery,
native Library, API course enumeration, and sitemap
exclude public Channels and include the system Channel. `playlists#show`
intersects playlist membership with the readable
scope, since membership is not access and a Channel can go private after a
Course was added; native Home and `started_courses` re-check readability on
every render because an Enrollment outlives its Channel's visibility; and
`CoursesQuery` — which backs both the bearer API and the MCP `get_courses`
tool — takes a required `user:` so neither can enumerate private imports.

Tests that render course content must publish it first. `publish_publicly` and
`publish_privately` in `test/support/channel_publishing_helpers.rb` exist for
this; `test/integration/course_access_test.rb` covers the matrix of guest,
owner, subscriber, non-subscriber, stranger, and admin.

`Imports::Settlement.complete!` transactionally ensures both the existing
Enrollment and an idempotent ChannelItem in the importing user's default
Channel before marking an ImportRequest ready. The channel migration backfills
defaults and successful ready imports with set-based, restart-safe SQL, using
the earliest successful request timestamp per Channel/Course as the publication
time. A follow-up SQL-only migration handles published Courses that predate
ImportRequest: if such a Course has no ChannelItem anywhere, it is assigned to
its historical creator's default private Channel with `courses.created_at` as
the best available publication timestamp. This fallback never changes Channel
visibility and never adds a second contribution to an already assigned Course.

`Channel#unpublish!(course)` is the inverse of `publish!`: it destroys that
Channel's `ChannelItem` for the course, `<<`'s symmetric counterpart. Course
deletion (`courses#destroy`, `DELETE /courses/:id`) is built on it and is
scoped entirely to the current user: it unpublishes the course from their own
default Channel, destroys their `Enrollment`, and clears their personal
`LessonUser`/`ActivityUser`/`ActivityLog` rows for that course's lessons (the
same clearing `courses#reset_progress` performs, now factored into
`clear_lesson_progress!`). The shared `Course` row, its lessons, and any other
Channel that also publishes it are untouched — deleting only removes the
course from the acting user's own library. Because the Course itself survives,
re-importing the same video later matches it in `Imports::Create` and simply
republishes it to the user's default Channel via a fresh `Enrollment`, without
the progress that was cleared on deletion. The course page's "..." menu
(`course-menu` Stimulus controller, alongside the existing `course-paths`
"Add to playlist" controller on the same element) only renders the Delete
option when the course is currently published to the viewer's own default
Channel; deletion asks for confirmation in an in-page sheet rather than
`window.confirm`, which the Hotwire Native app does not support — the same
pattern the playlist delete flow uses.

Channel name, visibility, and invitations are no longer self-service: the
Profile page's former "My channel" card (name/visibility form, invite form,
and member/invitation management) was removed, since Channels are now managed
by the system rather than by their owner. `ProfileController#update_channel`
and the `profile_channel` route are gone with it; `Channel#change_visibility!`
still enforces the admin-only-to-public rule for whatever path does change
visibility. The invitation *acceptance* side is untouched: `ChannelInvitationsController`
still serves `/invitations` (the authenticated pending-invitations list),
`/channel_invitations/:token` (an emailed invitation link), and
accept/decline, so existing pending invitations keep working end to end.
The pending-invitations list is not linked from either profile menu while the
feature remains unfinished.
There is no Channel profile route. Invitees see Channel identity and
accept/decline controls only on the invitations list or expiring token page;
acceptance redirects to the homepage, where the newly readable courses already
appear.

### Sharing a course to a public URL

Every user also has one lazily-provisioned **share Channel** —
`User#share_channel`, an ordinary (`type: nil`) Channel with `share: true` and
`visibility: :public`, unique per user via a partial index on `channels.user_id
WHERE share`, the same pattern `default` uses for the one private default
Channel. It is created on first use rather than at signup, so an account that
never shares anything never gets one. `User#sharing?(course)` answers whether
a course is currently on that Channel without provisioning it, so rendering
the course menu for a user who has never shared anything costs no extra row.

The course page's "..." menu (`course-menu` Stimulus controller) shows **Share
to public URL** for every course the viewer can already read — this is a
sharing action available on any course, not only ones the viewer owns — and
switches to **Stop sharing**, alongside a **Copy public URL** item, once
`User#sharing?` is true for it. Copy public URL re-copies the same
`course_url` without any server round trip or change to sharing state — it
exists for a course shared on an earlier visit, whose link the viewer just
wants again; both items are hidden together the moment Stop sharing is
clicked. Its trigger, panel anchor, row alignment, and delete sheet use logical
inline positioning, so an RTL interface mirrors the menu without pushing it
outside the course card. Course and lesson names independently use the
direction of the language actually supplying the displayed name: a localized
name follows the interface language, while a fallback source name follows the
course language. Thus Arabic/Hebrew fallback titles align and truncate from
the correct edge even when the surrounding interface is English.

The course page also shows a full-width **Public Langlet** banner near the top
for a signed-in viewer who currently shares that course. It displays the
clickable `course_url`, and the `course-menu` controller shows or hides it
immediately when that viewer shares or stops sharing. The banner follows the
same per-viewer sharing state as the menu, so another person's public share
does not appear as the current viewer's share.

`CoursesController#share`/`#unshare` (`POST /courses/:id/share`,
`POST /courses/:id/unshare`) create or destroy the `ChannelItem` directly
through `channel.channel_items` rather than going through `Channel#publish!`:
publishing into an ordinary Channel is priced as an import (see *Channels*
above), and sharing an already-built course to a link is not an import, so it
must never charge a credit. `#unshare` is `Channel#unpublish!`, unchanged.

Because the share Channel is `visibility: :public`, the shared course becomes
world-readable through the ordinary Channel-visibility rule
(`Course#readable_by?` / `ChannelContentQuery.courses_visible_to`) the moment
it is published there — no separate authorization path was added. It stays
unlisted like any other public Channel (see *Channels* above): omitted from
Home, Library, gallery, and the sitemap, and excluded from the owner's own
`owned_listed_grant` since that scope deliberately excludes public visibility.
Sharing a course the viewer does not own therefore does not make it appear
anywhere in the viewer's own feeds — only at the direct URL.

`#share` returns `{ shared: true, public_url: }` as JSON; the "public URL" is
simply `course_url(@course)`, the same URL the course page is already served
from. The controller does the persistence and returns the URL; the Stimulus
controller does the client-side work a full-page redirect could not: copying
to the clipboard inside the same click handler (clipboard writes need a
user-gesture context, so this cannot happen after a page reload), an in-page
toast (`data-course-menu-target="toast"`) showing "Public URL copied to
clipboard" / "This langlet is no longer shared", and flipping the menu item's
own label — all without navigating away, and without ever using
`window.confirm`/`alert`/`prompt`, none of which the Hotwire Native app
supports. Both toast strings and the two label strings are duplicated under
the `js:` locale subtree (`course_menu.*`) alongside the server-rendered
`courses.course_menu.*` originals, the same mirroring `notification_preference`
already does for push-permission copy: the server renders the initial state,
the client needs its own copy of the same strings to update it without a
round trip.

Copying itself has to tolerate `navigator.clipboard` being `undefined`, which
happens in some WebViews — accessing `.writeText` on it throws synchronously
rather than rejecting a promise, so a chained `.catch()` does not save it and
the throw was originally aborting the whole handler before it reached the
toast. `copyToClipboard` in `course_menu_controller.js` isolates that call in
its own `try/catch` and falls back to a hidden-textarea `execCommand("copy")`,
which needs no permission and works in WebViews without the Clipboard API —
so a clipboard failure can never suppress the toast, and the copy itself is
more likely to actually succeed in the native apps.

The toast is also fixed to the bottom of the viewport, and on native tab
screens the course page still runs the regular web layout underneath the
native `UITabBar` (see the `playlist-sheet-overlay` comment above) — a plain
`bottom-*` utility places it directly behind that bar, where the class toggle
still fires but nothing is visible. `course-menu-toast-offset` (in
`application.tailwind.css`, next to `app-fab-offset` and
`.playlist-sheet-overlay`) adds `var(--app-tab-bar-height)` under
`[data-native-tabs]` so the toast clears the bar the same way the FAB and the
playlist sheet already do.

### Full-course video playback

The full player preloads an interactive YouTube iframe with native controls. It
loads every phrase from the course medium and plays one segment from the first
phrase start through the latest phrase-token end timestamp. This
keeps the final word audible when word timing is available. Legacy courses with
no token timing use the final phrase start as their endpoint. The shared
`main-video-player` Stimulus controller continues to enforce that server-derived
segment boundary and dispatch synchronized transcript progress events. The view
does not place custom playback chrome or click-capturing overlays over the
iframe. When the full-course
segment ends, the controller parks the player at its start in a confirmed
paused state, making the next play action replay the complete video. Parking is
a shared, provider-neutral transaction: stop monitoring, pause, seek, pause
again, and verify both state and position with one bounded retry. The second
pause is necessary for TikTok's independent `postMessage` commands, while
YouTube committed seeks explicitly allow fetching an unbuffered target. A
generation guard prevents an operation belonging to a player removed by Turbo
or replaced by a source switch from updating the new activity's transcript.

Its transcript header is deliberately two rows on the constrained player:
"Click a word to see its translation" sits above the controls, and the second
row contains text-only, pause-after-each-sentence, karaoke (when word timing is
available), translation, and copy controls. The obsolete back-to-course arrow
is no longer rendered. Text-only mode pauses playback, hides the media box, and
lets the transcript consume the full player viewport; showing video again
restores the same initialized iframe in its paused state.

Sentence-by-sentence mode is owned by the optional `full-player` Stimulus
controller, not the shared playback engine. It is used by the full-course
player and watch-video lesson activities, while hidden-audio, listen-exercise,
compact, and flashcard players remain unchanged. Each non-final phrase exposes
a server-derived end: the latest token end timestamp when available, otherwise
the next phrase's start timestamp for legacy courses. Crossing that boundary
during ordinary playback pauses once. Transcript seeks and large native-control
scrubs reset the next boundary instead of causing an immediate surprise pause.
The final sentence continues to use the full segment's existing
pause-and-rewind end.

The phrase relation is materialized immediately after its translations, tokens,
and token audio are preloaded. Boundary calculations and rendering then reuse
that same in-memory graph; calling `first` on an unloaded eager-loaded relation
would otherwise load the first phrase and its associations separately before
loading the complete transcript. The course page's full-player link disables
Turbo hover prefetch because this route intentionally hydrates the entire
transcript and should run only when the learner chooses it. The controller also
retains the first ordered lesson used to resolve the medium and passes it to the
practice button, avoiding separate lesson-existence and first-lesson lookups in
the view.

### Watch-video activity playback

Watch-video activities preload an interactive YouTube iframe with YouTube's
native controls. Their activity parameters opt into this mode, so the shared
lesson player omits its click-capturing overlay and custom play/progress chrome
while retaining the activity's segment boundary and `video:*` event contract.
Their shared transcript header exposes the full player's text-only and
pause-after-each-sentence controls. Text-only pauses playback and collapses the
shared lesson media box; the lesson Turbo frame restores that box before it
renders another activity so the hidden state cannot leak. Each non-final phrase
uses its latest timed token end as the pause boundary, falling back to the next
phrase start for legacy material, while the final phrase uses the normal
activity segment end.
Opening a word translation now pauses the shared player before any dependent UI
or audio work. The main player sends the provider command immediately and the
watch-video controller opens the already-rendered popup and starts token audio
only from the provider's `PAUSED`/`ENDED` callback; a bounded 800ms fallback
keeps a missing iframe callback from making the click inert. Transcript token
audio is marked deferred so the layout-level capture handler cannot start it
before that confirmation. The token click is stopped before it reaches the
document action, so playback stays paused while the popup is open; the next
outside click closes the popup and resumes the segment. Pause confirmation also
reports whether the provider was playing, so opening a popup while the video is
already paused cannot make a later outside click start it.
Translation-token clicks are
also excluded from the shared phrase-seek action; only clicks elsewhere on the
sentence move playback to that phrase. Clicking the selected word again while
the popup is open is idempotent, while clicking another word replaces the
translation and pronunciation without resuming playback. This prevents a rapid
duplicate click from immediately dismissing the popup. An explicit localized
close control hides the popup, stops pronunciation, clears the selected-token
marker, and asks the watch-video controller to resume only when it owns the
pause. The shared popup remains usable by non-video activities, which ignore
that playback event. Its container direction follows L1 independently of the
document language; logical-end positioning therefore places the close control
on the left, with matching reserved padding, for Arabic/Hebrew transcripts in
an otherwise LTR interface.
Saved words in the transcript have a solid emerald underline. The translation
popover controller derives that marker from its saved token IDs and refreshes
it immediately when the learner saves or removes a word.
When the watch-video popover controller connects, it refreshes those IDs from a
small authenticated `no-store` JSON endpoint. Cached or prefetched activity
frames therefore retain their ten-minute lifetime without treating their
serialized vocabulary state as authoritative. Save/remove actions still update
the controller locally for an immediate response.
When native playback begins before the activity's first phrase, the activity's
play listener seeks directly to the segment start without pausing; playback
already at or after that boundary is not moved. At the segment end, the shared
controller emits `video:end` and performs the confirmed parking transaction.
Only this completion path finishes paused at the first phrase and sends a
synthetic progress update that selects it immediately (`timestamp <=
currentTime`) instead of leaving the transcript without an active row at the
exact boundary. The next native Play action therefore starts the lesson again
from a stable position, while the initial Play action continues uninterrupted.
Hidden and compact activity players remain on the custom controls path.

TikTok publishes its current playback position less frequently than the shared
player's 100ms progress polling. Its adapter keeps an interpolated monotonic
clock between authoritative `onCurrentTime` messages and resynchronizes whenever
TikTok sends a new position. This keeps transcript, karaoke, progress, and
segment boundaries moving continuously without changing stored timestamps.

### Lesson activity navigation bar

`app/views/lessons/_activity_navigation.html.erb` renders the top bar shown
above every activity: a close icon back to the course (hidden in the native
app, which has its own chrome), one segmented progress track with one segment
per activity in the lesson, and a "Skip lesson" button. Each segment is a
`link_to course_lesson_path(@course, @lesson, a: activity.order)`, so tapping
the track still jumps directly to any activity, the same way the old
per-circle stepper did; only the previous-lesson arrow was dropped, since the
close icon already returns to the course where every lesson is reachable. The
link's own box is only the bar's 8px height, so each segment carries `py-2
-my-2` to grow its tap target without changing what's visually drawn.
`review_lessons/_activity_navigation.html.erb` is a separate, older partial
for review lessons (numbered circles, no lesson bar) and is untouched by this
design; it still owns the shared `lessons.activity_navigation.activity`
locale key.

Each segment's done/current/upcoming state is computed server-side the same
way the old per-circle stepper was: `done` (activity.order <
current_activity_order) renders solid emerald, `upcoming` renders empty gray,
and only the single `current` segment is taller (`h-3` vs. `h-2`) and carries
an inner fill div (`data-progress-target="fill"`) plus a leading dot
(`data-progress-target="dot"`) that starts at 0%. The dot rides the same
percentage as the fill but lives outside the fill track's `overflow-hidden`
box (a sibling inside a shared `relative` wrapper), so it's never clipped and
stays visible as a "you are here" playhead even at 0% or 100% — height and
shape carry that meaning, not color alone. Both are anchored and moved from
logical inline-start, so progress runs left-to-right in LTR interfaces and
right-to-left in RTL interfaces. Those two elements are the only
thing JavaScript ever touches — segments never change on their own between
full-frame reloads, since navigating to a different activity re-renders the
whole nav bar from the server with a fresh "current" segment.

The fill and dot are driven by one shared `progress` Stimulus controller
(`app/javascript/controllers/progress_controller.js`), mounted on the
segment track and wired via `data-action` on `document` (the bubbling events
below reach it regardless of DOM nesting inside the turbo-frame). It is the
single place that knows how to render sub-progress — no activity controller
touches nav bar markup directly. Instead, every activity controller reports
its own progress by dispatching two bubbling `CustomEvent`s from
`this.element`:

- `activity:progress` (detail: `{ ratio }`, 0–1) — the `progress` controller
  sets the current segment's fill width, dot position, and `aria-valuenow`
  accordingly. `app/javascript/utils/activity_progress.js` exports
  `reportActivityProgress(element, ratio)` as the one call site every
  activity controller uses instead of duplicating the dispatch.
- `activity:completed` — already dispatched by every activity controller
  before this change (consumed by `progress-tracker#sendProgressUpdate` for
  XP/analytics); the `progress` controller now also listens for it and snaps
  the current segment's fill and dot to 100%, so a final `activity:progress`
  ratio that rounds short of 1 never leaves a visibly incomplete segment.

Activities that used to render their own local progress bar (flashcard,
find-answers, find-words/language-alignment, match-activity, match-tokens,
audio-to-translation, speak-activity, tokens-chain-activity, word-order-activity)
had that bar markup and its `progressBar`/`progressTrack` Stimulus targets
removed — the nav bar segment is now the only progress bar on screen. Textual
counters ("3 / 8 matched", "Question 2 of 5") were kept where they already
existed; only the redundant visual bar was removed. `_activity_progress_bar.html.erb`
(the shared partial the find-answers activity used to render) was deleted as
now-unused.

Course and review lesson cloze flashcards show the current word in its original
video context. Their shared responsive media box sits above the scrollable
sentence and four-choice exercise, and the existing `main-video-player`
controller constrains native playback to that card's phrase before pausing and
rewinding. Course flashcards use the lesson medium. Because one review can draw saved words from several courses, each
card supplies its own provider and video id and the player swaps adapters when
the source changes, awaiting teardown before the shared mount is reused so an
outgoing provider cannot remove the replacement iframe. Flashcard playback preserves the source video's original
audio and never changes the player's volume.
When the final flashcard is answered, its completion card replaces the exercise
at the top of the same post-video region instead of vertically centering in the
remaining viewport, so the feedback stays visually attached to the video.
The review lesson's write-missing-word activity uses the same cloze card data,
video segment, sentence layout, and full-context translation on the success
bar. Learners type the missing word first; Hint changes that card to the same
multiple-choice options as flashcards. A correct typed answer or hint choice
fills the blank and waits for Next instead of advancing on a timer. Incorrect
typed answers and hint choices let learners try again. Vocabulary review cards
without playable video use the saved Dictionary illustration in the same
media box when it is available. Cards with neither hide the media box.

### Homepage language selection

The public homepage still carries the optional `lang` query parameter through
generated links, but the "Try now" examples do not filter by it. Each homepage
or native video-selection render samples at most eight entries from the YAML;
they are acquisition choices backed by already-built courses, and their source
languages are declared in `config/homepage_videos.yml`. An example card is a
button managed by `homepage-video-picker`: it fills and focuses the shared URL
field, marks itself selected, and never navigates. The visitor must explicitly
press **Build my langlet** to reach `/try`. The
`homepage-filter` controller and `homepage_subhead` helper remain in the tree
for older surfaces but the homepage no longer mounts or reads them.

### Native language preference

The native Profile page offers English, Hebrew and Spanish and stores the user's native
language as the `preferences["native_language"]` ISO code; an unset, invalid,
unsupported, or removed value falls back to English. The save action is disabled
until the selection differs from the stored value. Its successful submission is
a full document navigation (not a Turbo visit), because Turbo preserves the
existing document element and would otherwise leave `lang` and `dir` stale until
a manual refresh. Native requests use that preference for
`Current.translation_language`, so it drives both Rails I18n and localized
course associations. Browser requests remain request-scoped through the
subdomain and ignore the preference. Each course still owns its independent
source language.

Native Home, Library, Started Videos, and Create/Queue interface copy is resolved
through the request locale, including counts and in-progress pipeline labels.
RTL menus and floating controls use logical start/end positioning so Hebrew does
not push the profile menu beyond the viewport.

Vocabulary reviews keep their neutral phrase/token associations when the native
language changes. Phrase and token accessors prefer a translation in the current
request language, but fall back to an existing translation when that language is
not available. Consequently older English-only saved vocabulary remains usable,
while newly available translations in the selected native language take precedence automatically; review
activities never serialize a missing translation as `null` merely because the
interface language changed. Saving a word follows the same rule: its preference
is pinned only when that token actually has a translation in the preferred
language, otherwise the saved row is pinned to an available translation.

Copied token glosses are treated as unavailable translations. `PhraseToken`
compares the selected gloss with its original L1 span after Unicode NFC
normalization, lowercasing, and trimming surrounding whitespace, punctuation,
and symbols; internal punctuation remains significant. This also skips
identical cognates. The raw provider gloss, source span, grammatical tag,
timing, audio, and activity associations remain stored, preserving playback,
word highlighting, positional pipeline arrays, and debugging evidence. A copied
preferred-language gloss does not fall through to a different language.
The same rule applies to pinned saved-word display. No migration or course
rebuild is needed: existing and newly imported copied glosses are suppressed
through the same accessor.

Translation questions filter out unavailable glosses in course construction,
flashcard/typing and matching helpers, token chains, language alignment, and
listening blank selection. Listening still renders every source word. Saved-word
reviews filter before applying their ten-word cap, scanning bounded pages in
review order so skipped words cannot crowd out later useful vocabulary.
Existing token exercises left with no questions render a localized Next action
using the normal completion event and navigation URL rather than an empty drill.
Grouping grammatical expressions such as `I am` is independent of this policy;
the compound-extraction prompt and pipeline output format are unchanged.

Changing the native language does not remove existing Home or Library content.

### Target language preference

`preferences["target_language"]` (an ISO code; `User#target_language`) is the
language the user is learning. It drives the native Dictionary (see
"Dictionary" under Vocabulary below) and is chosen on Profile, on both web and
native, from every language except the one the request speaks
(`Current.translation_language`). It is set without asking in three ways, and
none of them ever overrides an existing choice (`User#adopt_target_language!`
locks the row and only writes when unset):

1. **First imported video.** `ImportRequest` adopts its `clip_language` in an
   `after_commit` whenever that column changes to a value, so imports whose
   language is only known after detection count too, and every creation path
   (app, API, MCP, guest) is covered by the model.
2. **First Dictionary visit with history.** Opening `/app/vocabulary` with no
   target language adopts `User#inferred_target_language`: the language most of
   the user's saved words are in, else the language most of their imported
   videos are in (most recent breaks ties).
3. **Otherwise the tab asks.** With no words and no imports the native tab
   renders `choose_target_language` instead of the list; it submits to
   `PATCH /profile/target_language` with `return_to=/app/vocabulary` (the only
   accepted return path) and lands back on the tab.

A target language equal to the request's native language is treated as unset
(the Dictionary would have nothing to translate between), so the tab asks again.

Web social authentication also initializes this preference from the acquisition
host. OmniAuth request phases may begin on `he.langlets.app`, but all production
providers use the single registered `https://langlets.app/users/auth/.../callback`
origin. The cross-subdomain session cookie carries OmniAuth state and an explicit,
validated return URL through that canonical callback. A successful callback
accepts only the known `langlets.app` and `he.langlets.app` origins, stores `en`
or `he` respectively in `preferences["native_language"]`, and redirects to the
original host and requested path. This makes a Hebrew web signup open the native
apps in Hebrew without exposing an open redirect. Local development OAuth keeps
using the request's own host.

Home already lists the user's readable enrollments without an L2 readiness
filter, and the native Library explicitly includes untranslated courses; their
stored base names remain the English card fallback until the selected L2 is
available. The public homepage's optional `lang` query parameter remains an
independent client-side acquisition filter and is not persisted.

The former global **Free while in beta** banner has been removed. Layouts do not
inject a notice above page content, including on acquisition, course, lesson,
authentication, and native app screens.

### Primary web layout and header

The four primary browser surfaces — the homepage (`courses#index`), Library
(`gallery#index`), Vocabulary (`vocabulary_entries#index`), and browser Add
Video (`app/import_requests#new`) — render through `layouts/web.html.erb`. That
layout owns the warm-cream document shell,
shared Bricolage Grotesque/Instrument Sans font load, audio-cache wiring,
structured data, sign-out bridge, and the single `shared/_web_header` partial.
Page views must not add another brand/navigation row.

The header is one non-wrapping flex row at every breakpoint. Its brand and
account controls never shrink. Below Tailwind's `lg` breakpoint, Library and
Create labels are hidden because both destinations remain in the account menu,
and Daily Vocab collapses to its flame plus the streak count, including zero
for users who have not started a streak. This keeps the
signed-in mobile web header to one line without removing a route. Desktop
restores the labels and marks Library or Create with `aria-current="page"`.
Signed-out visitors get the same brand position and a single Sign in action.

This layout is intentionally scoped to those three surfaces. Course, lesson,
and authentication pages retain `layouts/application.html.erb`; Hotwire Native
screens retain the dark `layouts/app.html.erb` and their separate tab header.

### Public homepage (`courses#index`)

The web root (`courses#index`, rendered for everyone except signed-in native
users, who are redirected to `app_home_path`) is a warm-cream
marketing landing page imported from the Claude Design project "Langlets
Homepage". It renders inside the primary `web` layout and deliberately opts
**out** of the app's light/dark theme: the page body lives inside a `.lp`
wrapper with a bespoke fixed palette and its own
scoped `<style>` block (no `dark:` utilities, no theme toggle). Bricolage
Grotesque (display) and Instrument Sans (body) load once from the layout. The
base anchor rule is zeroed with
`:where(.lp a)` so each component sets its own link colour without a
specificity war.

Every string on the page — including the `<title>` and the Open Graph
title/description — is localized under `courses.index.*` (`meta`, `nav`, `hero`,
`try_now`, `footer`), so `he.langlets.app` renders a fully
Hebrew landing page. The page is laid out with logical properties where
direction matters (`inset-inline-start`, `padding-inline-start`), and the offset
drop shadow on the product frame is mirrored under `[dir="rtl"]`. Everything
else flips for free because the layout is grid/flex.

The homepage **does not sell anything**. It carries no pricing section or
credit-price copy. The hero explains why building requires a free account. Nothing is sold
anywhere any more — Langlets Pro (see *Langlets Pro*) is granted by hand from
the console after someone asks on Discord, not purchased. Do not reintroduce a
pricing block here without being asked.

Sections, all wired to real data:
- **Shared nav** — supplied by `layouts/web`; the homepage only provides its
  optional daily-vocabulary state.
- **Hero** — the lesson-building promise, supported-language list, free-account
  explanation, and direct Android APK and iPhone TestFlight download badges sit beside the static
  `public/product.png` product preview. All remain visible at the mobile breakpoint.
  On the Hebrew site, the Android and iPhone download badges share one row and
  use compact sizing on narrow screens so the longer localized labels still fit.
- **How it works** (`courses/_how_it_works`, `#how-it-works`) — sits directly
  after the hero. Four numbered steps (transcribe & translate, split into
  lessons, translate every word, practice) alternate copy and an animated stage.
  Each stage is hand-built HTML that copies the real lesson UI (Inter, emerald
  accents, the phrase rows and dotted tokens from
  `shared/_video_transcript_phrases`, and the blank, gloss, input and
  Check/Hint buttons from `activities/_write_missing_word_activity`). It is not
  rendered from those partials, so if the lesson UI changes a lot, update these
  stages too. The "video" is a drawn café scene (`courses/_how_it_works_video`)
  that keeps a 16:9 shape and covers its box through container-query units.
  The sample dialogue is a fixed Spanish clip with an English translation on
  every locale, matching the hero's product image (Spanish → English). Lesson
  titles are in Spanish, as `addLessons` writes titles in the clip language.
  Only the step copy and exercise chrome are localized, under
  `courses.how_it_works.*` plus the existing `js.write_missing_word.*` keys. The server renders every
  stage in its **finished** state, which is what no-JS and
  `prefers-reduced-motion` visitors see. `how_it_works_controller.js` resets
  each stage and loops its timeline only while that stage is on screen
  (IntersectionObserver). Leaving the viewport or disconnecting cancels the
  run. Step 1 plays in two passes, the way the pipeline works: the whole
  Spanish transcript is typed while the video plays, and only then is each line
  translated. Step 2 follows the `addLessons` step: one continuous transcript
  breaks into short lines (FLIP), lines are boxed into colour-coded lessons as
  the video timeline above is cut into matching segments, each lesson's title
  is typed, and the boxes settle into `courses/_lesson_row`-style rows (state
  ring, title, "Lesson N", green play button). The lesson titles and colours
  live in `hiw_lesson_meta`, and step 3 reuses Lesson 2's title and colour.
  Typed text keeps its untyped remainder as transparent text so nothing
  reflows. Step 4 morphs from lesson layout to exercise layout with a FLIP
  animation. Below 560px, steps 1 and 4 stack the video above the transcript,
  as the app does on phones. The section ends with a "Try it with your own
  video" button (`courses.how_it_works.cta`) that smooth-scrolls to `#try`
  (smooth scrolling is turned off under `prefers-reduced-motion`).
- **"Try now"** — the dark section opens with a heading
  (`courses.index.try_now.heading`, "Now try it with a video you love") that
  follows on from How it works, then a URL field for any
  YouTube or TikTok link and a fresh random sample of up to eight examples from
  `config/homepage_videos.yml` on every page load.
  Submitting the form leads to `/try?url=…`; selecting an example only copies
  its URL into that form. Examples use derived YouTube thumbnails and require
  no per-card network calls. Operators choose examples that already
  have published Courses; their configured `clip_language` is trusted only when
  the submitted canonical URL still matches that entry. The guest handoff and
  the signed-in Add Video endpoint both resolve this value server-side; neither
  trusts a language parameter supplied by the browser.
- **Footer** — copyright plus `/home/privacy` and `/home/terms`.

The controller's existing `@playlists` / `@recommended_courses` assigns are left
intact (still used for structured data and available for future sections) even
though the landing page itself only consumes `@all_courses` and
`@continue_learning_courses`.

The homepage's Open Graph and Twitter large-card metadata uses the dedicated
`public/cover.png` social sharing image. Its exact dimensions are supplied to
the shared SEO helper, alongside homepage-specific copy focused on turning
videos into comprehensible input and spaced-repetition practice. Other pages
retain the helper's video-thumbnail dimension defaults.

Canonical, Open Graph, Twitter, hreflang, and structured-data URLs preserve the
localized request host through `SeoHelper#canonical_url`. The allowed canonical
host whitelist is deliberately limited to `langlets.app` and
`he.langlets.app`; any other request host falls back to `langlets.app` so an
unexpected Host header cannot leak into public metadata. When adding another
localized subdomain, add it to `SeoHelper::CANONICAL_HOSTS` and extend the
canonical metadata tests at the same time.

### Guest "Try now" import handoff

`GET /try?url=…` is public and provider-neutral. It resolves the video through
`VideoSource`, shows the same large oEmbed preview on web and in the native
onboarding layout, titles the page **Ready to build: [video name]**, explains
the transcript/vocabulary/practice output and why an account is required, and
offers **Signup to create** plus an existing-account login action. Both actions
POST the selected URL to `GuestImportRequestsController`; authentication is the
only difference in their redirect.

`TryVideoInfo` adds a compact language/duration/dialogue-line/approximate unique
word summary when the URL matches a published Course with stored Medium and
Phrase data. It derives duration from lesson boundaries (falling back to the
last phrase) and unique words from Unicode word spans in the source dialogue;
an arbitrary video with only oEmbed metadata simply omits the line.

That POST starts work immediately under `User::ADMIN_EMAIL`. The resulting
`ImportRequest` is marked `guest_started`. That flag is the whole difference
between a placeholder and a real import, so `Imports::Create#persist_request!`
writes it centrally rather than leaving each branch to remember: a guest row
that loses it is published into the admin's channel, charged a credit, and
mailed to the admin as "your course is ready" — once per visitor. For the same
reason `guest_started` suppresses pricing in every branch that creates a
request, and `Imports::Settlement` skips both the ready and the failed
notification for it (the `ImportFailureMailer` operational mail still goes out;
a guest import that fails really did fail). Nobody is waiting on the
placeholder — the visitor is told through their own claimed request.

A configured homepage/native example passes its known clip language and skips
detection, which means it lands in `#adopt!`, `#create_translation!` or
`#create_and_queue!` rather than the detection path — all four branches must
carry the flag. It adopts its published Course immediately when that Course is
already ready in the visitor's translation language, and otherwise queues a
translation run against it. The legacy-course lookup falls back to canonical `main_media_url`
when an older Course has no `youtube_video_id`; arbitrary pasted URLs still
create an admin-owned provisional Course before asynchronous detection. The controller then
creates one `EvaluationSignup` per visitor. It snapshots the canonical URL,
provider/video id, title, thumbnail, known clip language and translation
language; references the
admin request, its initial Course and its current Course; and receives a random,
database-generated UUID. Only that UUID is stored for one day in the encrypted,
HTTP-only `evaluation_signup_token` cookie. Starting another evaluation in the
same browser overwrites the cookie, so the latest explicit choice wins. Repeated
visitors may reuse the shared admin import but receive separate EvaluationSignup
records.
Unconsumed records are claimable only during that same one-day window, so a
copied old UUID cannot revive an abandoned evaluation later.

`Users::RegistrationsController#create` claims the EvaluationSignup as soon as
the new User row is valid, before confirmation, and `GuestImports::Claim`
creates the user's own ImportRequest from that durable intent snapshot while
reading mutable pipeline state through the referenced admin request. The User
has one nullable, uniquely indexed `evaluation_signup_id`; linking a newer row
consumes and replaces the previous one. The cookie is deleted as soon as the
association is saved, and the database pointer carries the selection through
the confirmation-email round trip. If the admin source is still
detecting, the claim points at the same provisional Course and
`CreateSongProgress`; it never enqueues a second detection.

On the first successful login, `ApplicationController#pending_import_path`
accepts the UUID only when the EvaluationSignup is unclaimed or already selected
by that user, marks it consumed, deletes the cookie, and redirects directly to
`/courses/:slug`. The private waiting view shows the stored video thumbnail,
pipeline stage and progress, and refreshes every five seconds until the normal
course page is ready. Only the linked user and admin may read an unpublished
evaluation Course; ordinary Channel visibility remains the authority for every
other Course.

The cookie is discovery state, not durable ownership. Once signup has linked
the row, first login reads only `user.evaluation_signup`; it never searches an
older history, so an abandoned video cannot resurface later. Confirmation can
therefore be opened in another browser or device with no cookie and still land
on the one promised Course. On a shared browser, the first successful signup or
login claims the latest cookie and deletes it; a later account cannot inherit it.

`DetectImportLanguageJob` promotes the guest-started admin request first, fills
the provisional Course's clip language, and promotes every linked claimant into
the same run. If detection discovers a pre-existing canonical Course, the
EvaluationSignup's `course_id` follows it while `initial_course_id` preserves
the URL already shown to the user; visiting that initial URL redirects to the
canonical one. Normal `Imports::Settlement` publishes the finished Course into
each claimant's publishing Channel, enrolls them, and charges their signup
allowance exactly as an ordinary import. The admin request itself bypasses the
admin account's affordability reservation and never publishes, charges,
enrolls, or notifies the admin.

The legacy encrypted `pending_video_url` reader remains for cookies issued by
older deployments; new evaluation requests write only the UUID cookie.

### Search engine indexing

The site is now open to search engines:

- `public/robots.txt` is `User-agent: * / Allow: /`.
- `app/views/layouts/_head.html.erb` no longer emits a blanket `noindex`
  meta tag, so pages rendered through the `application`, `web`, `app`, and
  `onboarding` layouts are indexable by default.
- Two views (`review_lessons/show`, `lessons/finish`) still set their own
  `noindex, follow` tag. These are transient, session-specific screens (a
  lesson's completion state) rather than content worth surfacing in search
  results, so they intentionally stay excluded even though the rest of the
  site is now open.

The SEO machinery (canonical URLs, hreflang, Open Graph/Twitter cards,
JSON-LD structured data, `/sitemap.xml`) was left intact throughout, so no
changes were needed there — it now also serves its primary purpose of
driving actual indexing rather than only link previews.

### Sitemap scope

`/sitemap.xml` (`SitemapsController#show`, rendered by
`app/views/sitemaps/show.xml.erb` with `layout: false`) is generated on every
request and lists three collections: three hardcoded static pages, published
system Playlists, and courses.

The course scope is deliberately `ChannelContentQuery.listed_courses`, not
`Course.published_courses`. `status: :published` is a *pipeline* state meaning
the AI build finished; it says nothing about visibility, so on its own it also
matched every user's personal import sitting in its default **private**
Channel. The sitemap must advertise only what a logged-out visitor can browse
from the home page and gallery, which is the system-Channel set. Public Channels
remain link-accessible but unlisted. `ready_in` is
applied for the same reason: a course whose translation is still `pending`
should not be indexed mid-build. Playlists were already correct —
`system_playlists.published` is exactly `Playlist.visible_to(nil)`.

This is a *discoverability* boundary, not an authorization one. Course
controllers still apply `Course#readable_by?`; a guest with the slug can read a
course only when it belongs to a public or system Channel.

The homepage no longer previews the catalog; `/gallery` remains the complete
browsing surface for built Langlets. The primary web layout exposes Library and
Create to authenticated desktop users and keeps those destinations in the
account menu on narrower screens.

### Public gallery (`gallery#index`)

`/gallery` is the complete browsing surface. Its Course authority is ChannelItems
rather than `Course.published` alone: signed-out viewers see the system Channel,
while signed-in viewers additionally see subscribed and owned non-public Channels. Content
outside that viewer-specific set does not leak into filters, counts, playlists,
or cards. Unlike the homepage grid and playlist course lists, the gallery does
**not** gate on `Course.ready_in` (translation readiness for the current
subdomain's language) — matching the native app's Library
(`App::LibraryController#published_scope`, which passes
`include_untranslated: true`). A course published only in another language
must not disappear from its owner's own web Library just because they're
browsing a different subdomain; cards fall back to `Course#localized_name`'s
untranslated base name when there's no ready translation to show. Courses and playlists share
one reverse-chronological, 16-item page rather than appearing in separate tabs.
Its YouTube-style filter bar remains a GET form and keeps filter state in the
URL. Text input is debounced for 300 ms; content and language pills submit
immediately. Both kinds of pills share one unlabeled, wrapping row and use the
same rounded chip treatment as the homepage language filters. The page heading
is "Start A Language Practice"; navigation comes from the shared primary web
layout without a separate back-home action. All interactive requests ask for Turbo Streams and replace only
the results/count/pagination region, while an ordinary GET remains the
no-JavaScript fallback. `search` matches course/localized course names or
playlist names/descriptions. Languages are multi-select and combine with OR.
Playlists is the only content-type pill: unchecked shows courses and playlists
together, while checked shows playlists only. The result count and
"Clear Search" action appear only when text search is active; clearing text
preserves pill selections. Playlists follow `Playlist.visible_to`, so anonymous
visitors see published system playlists while signed-in visitors additionally
see their own.

Mixed pagination is performed in PostgreSQL with a `UNION ALL` of lightweight
course and playlist rows before `LIMIT`/`OFFSET`. Only the records for the
current page are hydrated. Course languages, localized translations, lesson
counts, playlist courses used for covers, and visible clip counts are loaded in
fixed batched queries; gallery card rendering performs no per-card association
queries. Course names in the gallery and reusable web course cards are clamped
to two lines with an overflow ellipsis and a reserved two-line title area,
matching the homepage and native library cards so unusually long provider
titles cannot misalign a grid.

The pagination nav shows a sparse window of page links — first page, current
page ± 1, and last page, deduped and sorted — rather than every page number,
so it stays compact when there are many pages. A non-breaking gap between two
non-adjacent links (e.g. page 2 and page 5) renders as an `…` separator.

The course detail hero keeps its course name to one line with an overflow
ellipsis. The complete localized name remains in the heading's `title`
attribute, preventing long provider-supplied titles from changing the hero's
vertical layout without discarding the full label.

### Interface localization

Rails chooses the interface locale from `Current.translation_language`. Native
requests resolve it from the signed-in user's persisted native-language
preference; browser requests resolve it from the request subdomain. English and
Hebrew catalogs live in `config/locales/en.yml` and `config/locales/he.yml`;
Spanish, Arabic, German, French, Greek, and Swedish currently fall back to
English. The layouts expose the translation language through the document's
`lang` and `dir` attributes, independently of the language of learning content.
Production uses an Action Dispatch
`tld_length` of 1 because `.app` is a single-label TLD; this makes
`he.langlets.app` resolve `he` as its subdomain.

User-facing server-rendered copy uses Rails I18n lazy lookup. A single JSON
payload in the shared head exposes the `js` locale subtree to Stimulus through
`app/javascript/utils/i18n.js`, so dynamic activity feedback uses the same
request locale and fallback behavior as ERB views.

### Translation localization

Content has one shared L1 skeleton and any number of sparse L2 translations:

- `media` is unique on `(url, language_id)` and represents one transcription of
  a video in its spoken language. Adding an L2 never creates another medium or
  reruns transcription.
- `phrases` stores only L1 text. `phrase_translations` is unique on
  `(phrase_id, language_id)` and stores each localized phrase text.
- `phrase_tokens` stores an L1 span, timestamps, audio, questions, and similar
  sounds once. `token_translations` is unique on
  `(phrase_token_id, language_id)` and stores the L2 label and L2 indexes.
- Activities join spans through `activity_phrase_tokens`, so the sampled course
  skeleton and user progress are shared by every site language.
- `courses` is unique per published `(youtube_video_id, language_id)`.
  `course_translations` carries per-L2 name and readiness; `lesson_translations`
  carries localized lesson names.
- `Current.translation_language` is set from the user preference in the native
  shell and from the request subdomain on the web (`he` on `he.langlets.app`,
  English on the main domain). Phrase, token, course, and lesson localized
  associations use this request context. The existing `lang` parameter remains
  the independent L1/library filter.
- Sessions use a parent-domain cookie (`domain: :all`, `tld_length: 2`) so login
  is shared across localized subdomains.
- Saved vocabulary uses `phrase_token_users`. Each row pins `language_id` when
  the span is saved; vocabulary and review resolve that exact translation even
  when the current subdomain is different. Saving the span again updates the
  language rather than creating a second entry.
- `phrase_token_users.practicing` (boolean, default true) is the Vocabulary
  tab's "stop practising". A paused row stays saved — still listed, searchable
  and editable — but leaves every review. `PhraseTokenUser.practising` /
  `.paused` are the scopes, and everything that *builds or offers* a review
  filters on the flag (`ReviewLessonBuilder#fetch_tokens`,
  `User#languages_with_saved_words`, `User#daily_vocab_review_available?`)
  while everything that *lists* vocabulary does not. That split is the whole
  point of the flag: pausing must not look like deleting.

The import pipeline resolves the video's source language before building. Add Video
on web and native sends only the URL and translation language; source-language
selection is not rendered. After provider preflight, `Imports::Create` first
looks for published courses with the same provider video ID, falling back to
the canonical URL for legacy courses without an ID match. If those courses
agree on one source language, it uses that
language and follows the normal known-language adoption or translation path
without calling the detection pipeline or creating a provisional progress row.
The existing same-language translation defaults still apply. Failed or
incomplete courses do not supply a cached language; conflicting published
languages also fall through to detection.

When no trustworthy published language exists, `Imports::Create` immediately
creates a provisional `CreateSongProgress` and a provisional `ImportRequest`;
both have `clip_language` NULL, while the request is `detecting`, has no Course,
and has not been charged. The form can therefore redirect immediately.
`DetectImportLanguageJob` calls the pipeline's signed
`/detect-language` endpoint, maps its result back to an existing `Language`
row, and promotes the same request through the normal dedupe/credit/course
transaction. When the selected translation matches the detected source,
`Imports::LanguageDefaults` changes English to Hebrew, Hebrew to English, and
Spanish to English before promotion. Other same-language pairs remain invalid.
A detection error is recorded on the
provisional progress row, marks the visible request failed, and costs no
credit.

New video processing has a 25-minute duration limit. Before rendering `/try`, an Add Video preview,
or creating an import through the standard preflight path, `Imports::VideoPreflight` combines the provider's oEmbed availability
check with a Rails-owned Supadata `/metadata` request. Rails owns the user-facing preflight limit and reads
the Supadata key from `SUPADATA_KEY`, its legacy/standard `SUPADATA_API_KEY` alias, or the Rails
credential `supadata_key`. Successful
duration responses are cached for 15 minutes so the preview-to-confirmation path does not repeat
that network request; failed lookups are not cached, allowing the create request or a later attempt
to retry. The current top-level `duration` response and the older
`media.duration` shape
are both accepted. A known long video is rejected inline or returned to the homepage with localized
copy that states the 25-minute limit; no request, Course, guest evaluation signup, or credit
reservation is created. The API returns `video_too_long` with the same explanation.

The pipeline retains its own 25-minute guard (`MAX_VIDEO_MINUTES` in `pipeline/src/videoDuration.ts`) before language detection, including TikTok audio
downloads, and again before extraction in `/run`, so direct calls, explicit-language imports, races,
and retries receive defense in depth. Exactly 25 minutes is accepted. Metadata
requests time out after 15 seconds; missing keys, lookup failures, or missing
or invalid durations log a warning and **proceed unchecked** to preserve availability, with the later pipeline guards providing another chance to
discover the duration. A known duration
above the limit rejects the entire video before transcription or translation;
no clipping occurs. Detection failures use the existing failed-request flow;
run failures persist a `video_duration` callback error for settlement. A
successful retry clears that step's stale errors. Existing completed
transcriptions skip the pipeline guard when resuming or adding translations.
Once Rails has created a provisional detection request, its background promotion does not repeat the
Supadata preflight; it refreshes provider metadata and relies on the pipeline guard instead.

Duration rejection messages carry a `Video duration limit: ` prefix so
`ImportRequest#duration_failure_message` can expose the actionable text without
pipeline connection diagnostics. Web/native queue cards, Library import
cards, and gallery import cards show the message. Rejected imports do not reach publication and use no
user credit. No database or Rails route changes are required.

The public `web` layout renders notice and alert flashes immediately below its header. Consequently
an unavailable/private/deleted/age- or region-restricted URL submitted on the homepage no longer
appears to reload silently: `/try` redirects back with a visible, localized explanation. Add Video
continues to show the same error inline in its result frame.

The language catalog supports English (`en`), Spanish (`es`), French (`fr`),
German (`de`), Hebrew (`he`), Palestinian Arabic (`ar-JO`), Greek (`el`),
Swedish (`sv`), and Chinese (`zh`, native name `中文`) as both source and
translation languages. Greek uses Azure
locale `el-GR`; Swedish uses `sv-SE`. Supadata caption selection uses the base
`el` and `sv` codes, while TikTok's ElevenLabs detection normalizes ISO-639-3
`ell`/`gre` and `swe` back to those database records. Chinese uses Supadata
`zh`, Scribe aliases `zho`/`chi`, and Mandarin Azure locale `zh-CN` with
`zh-CN-XiaoxiaoNeural`. Chinese pipeline examples cover timed multi-character
words, lesson grouping, compounds, and sentence/token translation in both
directions with English. Sentence translation also has Chinese → Hebrew and
a Chinese-target fallback. Source text retains its Simplified or Traditional
characters; Chinese translation examples use Simplified Chinese.
Compound extraction preserves existing timed tokens and their spacing. Chinese
similar-sound substitutions use a bundled 14,876-entry frequency/pronunciation
dictionary built from pinned FrequencyWords/OpenSubtitles and mozillazg pinyin
sources. The Chinese lookup compares equal-length pinyin syllable sequences,
allows one syllable to change by one spelling edit and/or tone, excludes exact
homophones and ambiguous readings, and ranks alternatives by distance then
frequency. It supports short Chinese words and preserves text spacing,
punctuation, existing word boundaries, and one output line per phrase for the
Rails `SimilarSoundParser`. Words without candidates pass through unchanged;
unsegmented sentences are not split at this stage. Other languages retain their
existing spelling-distance lookup. Greek and Swedish still have no dictionary.
See [Chinese dictionary sources and rebuild instructions](../pipeline/data/CHINESE.md)
for licensing, filtering, and limitations. Interface copy falls back to English.

Automatic detection for both YouTube and TikTok first downloads verified audio
with yt-dlp and sends it to ElevenLabs Scribe without a language hint. YouTube
uses the normal audio format ladder; if its download or Scribe request fails, or
Scribe returns no language, it sends the video to Gemini 2.5 Flash and retries
with Gemini 3.7 Flash at low thinking only if 2.5 fails or returns an unsupported
language. A missing audio verifier remains a fatal host configuration error.
TikTok uses its own audio format ladder.
Its TikTok-specific ladder prefers muxed H.264 and other video-with-audio
renditions, because TikTok's separate audio-only rendition can contain creator
music while the post video contains speech. If Scribe returns no timed speech,
detection advances to the next rendition; other Scribe errors remain fatal. A
standalone audio rendition is the final local candidate. If every candidate
either fails to download or contains no timed speech, detection asks ElevenLabs
to fetch the canonical TikTok URL directly. Scribe's returned ISO-639 code selects the language. Its
transcript and timed words seed `data["stt_candidates"]["elevenlabs"]` for either provider, so
extraction reuses that paid result while still requesting the independent
Supadata native candidate. Scribe v2's three-letter codes (`eng`, `spa`, `deu`,
`fra`, `heb`, `ara`, `ell`/`gre`, `swe`) and regional seeded codes (notably `ar-JO`) are normalized
to the database's base ISO language.
If promotion joins an existing incomplete progress row, the detected Scribe
candidate is copied into that row when it has no ElevenLabs candidate or
completed timed words; other checkpoints remain intact.

After detection the import pipeline is split. `CreateSongProgress` is unique on
`(youtubeurl, clip_language)` when `clip_language IS NOT NULL`; NULL provisional
rows are deliberately outside that partial unique index. Neutral transcription/timing/segmentation work
runs once, while `add_translation(language)` stores language-keyed output under
`data["translations"]`. A translation-only *import* still follows ordinary
publication pricing. The separate course-page translation action is free: it
creates a pending `CourseTranslation` but no `ImportRequest`, Enrollment, or
ChannelItem, and therefore never reaches `Channel#publish!`. In both cases the
translation attaches phrase, token, lesson, and course translations without
deleting lessons, activities, progress, or vocabulary.

If provider metadata yields `Untitled Course`, the course builder replaces
that placeholder with the first retained lesson's title in the clip language.
It updates matching course translation placeholders in the same transaction
and keeps the original slug so existing links continue to work.

A course show page whose active language lacks a ready translation displays a
top banner (including when the mismatch came from a native preference change or
a web language subdomain). The banner is a friendly offer that names both the
existing course language and the current interface language, with a simple
affirmative translation action; it deliberately avoids warning/error styling
and implementation or pricing explanations. A signed-in reader can request that
L2; pending work is shown as an upbeat in-progress confirmation.
`CourseTranslations::Request` reuses or reconstructs
the course's `CreateSongProgress` and starts `AddCourseTranslationJob`.
`Imports::Finalizer` recognizes pending course translations with no active
ImportRequest and attaches them directly under the course lock. The Course
stays published throughout, and no publication or credit ledger entry occurs.

The `data` blob is versioned (`CreateSongProgress::DataFormat`,
`data["format_version"]`). Version 1 carried a single language inline
(`text_l2` on phrases, `translation` on words); version 2 is the neutral +
`data["translations"]` shape above. Course building, `add_translation`, and
both import surfaces (the admin uploader and `rake
create_song_progress:import`) refuse legacy blobs; `rake
create_song_progress:convert_files` upgrades legacy JSON exports/fixtures in
place. All DB rows were converted once (there is no `translation_language`
column to name a legacy blob's language from any more, so a new legacy row
could no longer be upgraded — moot in practice, since the pipeline has written
only version-2 blobs since the conversion).

`CreateSongProgress` carries no language of its own — it is a shared cache
keyed only on `(youtubeurl, clip_language)`, and every language it might hold
lives under `data["translations"][iso]`. Every caller that needs a specific
language receives it explicitly rather than reading it off the record:
`CreateCourseJob`/`ImportCourseJob`/`AddCourseTranslationJob` all take a
`language_id`, `CreateSongProgress#run_pipeline(language:)` has no fallback
(`nil` means "transcription + lessons only, no translation branch"), and
`CourseBuilder::BuildSong#call(language)` takes the language as an argument
rather than deriving it.

The stored record is a cache, not a source of truth: when a published course's
progress row is missing or empty, `CreateSongProgressRebuilder` reconstructs
the blob from the course's persisted phrases, tokens, lessons, and
translations. Rebuilding from those rows (rather than re-transcribing)
guarantees the positional alignment `BuildSong#add_translation` depends on,
and keeps exports possible for any course whose original pipeline record is
long gone.

Pipeline failures are appended to `CreateSongProgress.data["errors"]` by action
through the callback. Any current-run failure wakes the import finalizer and
fails/refunds waiting downloads immediately instead of leaving them pending
until their timeout. When a resumed action succeeds, the worker sends an atomic
action-scoped clear operation through the callback, removing stale failures for
that action while preserving errors from concurrently failing actions.

For local/manual pipeline runs, `rake
"create_song_progress:pipeline[VIDEO_URL,CLIP_LANGUAGE,TRANSLATION_LANGUAGE,CREATOR_EMAIL]"`
takes a YouTube or TikTok URL. **`CreateSongProgress.run_pipeline` canonicalizes
it before keying the progress row**, which the web path gets from
`Imports::Create` and
this one has to do itself. That is not cosmetic: the stored URL becomes the
course's `main_media_url`, and `Course#video_id` / `#provider` / `#thumbnail_url`
are all derived from that string, so a row keyed on a TikTok share link would
build a course with no video id — no player and no cover. Canonicalization is
offline where possible; a share link costs one oEmbed call up front and aborts
the task if it can't be resolved, rather than spending a whole pipeline run to
produce an unplayable course. A URL no provider claims passes through untouched.

`ImportCourseJob` (which the task then calls synchronously) does its own oEmbed
lookup for the title, and now takes the cover from that same response, storing it
for non-derivable providers. The lookup stays best-effort — it runs after the
pipeline has already done the expensive work, so a failure logs and continues.
The job keeps `clip_language` and `translation_language` as separate variables:
the former sets `Course#language`, while only the latter is passed to
`CourseBuilder::BuildSong#call` to select `data["translations"][iso]`.
Note this legacy path still leaves `youtube_video_id` NULL; `Course#video_id`
falls back to parsing `main_media_url`, so playback works, but these courses are
not covered by `idx_courses_published_video_language`.

The task resolves the target `Language`, starts the Deno pipeline and a Rails
callback server on separate random loopback ports, and sets `PIPELINE_URL` and
`PIPELINE_CALLBACK_BASE_URL` so they communicate over TCP exactly as they do in
production. It creates or reuses the shared progress row and calls the blocking
HTTP `/run` endpoint. After the pipeline succeeds, the task synchronously runs
`ImportCourseJob` to build and publish the course. The optional creator email
falls back to `COURSE_CREATOR_EMAIL`, then the administrative
`ynon@hey.com` account. Course creation is not attempted when the pipeline
fails. Both temporary servers inherit `PIPELINE_HMAC_SECRET`; Deno also inherits
the task's model-provider keys. The servers are stopped when the task finishes.
A retry sends the latest stored `data`, so completed callback work is not
unnecessarily repeated.

The AI steps run **only** in the Deno pipeline. `PipelineClient` in `lib` is the
single transport boundary: it signs JSON with `PipelineHmac` and POSTs to the
pipeline's `/detect-language` and `/run` endpoints. Model concerns own the
database-aware behavior: `CreateSong::Pipeline` builds run payloads and maps
detection responses to `Language` rows. Results come back through
`PipelineCallbacksController`. Both import entry points use this path —
`CreateCourseJob` and `AddCourseTranslationJob`.

### Video providers

Courses come from **YouTube or TikTok**. Which one is derived from the stored
URL, never from a column, so every row that predates TikTok answers correctly
with no backfill.

`VideoSource` (`app/services/video_source.rb`) is the only place that knows the
list. It dispatches to a pair of modules per provider — `<Provider>::Url` for
pure string work and `<Provider>::Oembed` for the one HTTP call — so adding a
third provider is two modules plus one line, not a grep across the app. Nothing
outside it should reference `Youtube::Url` or `Tiktok::Url` directly.

Three asymmetries between the two providers drive most of the design:

- **A TikTok share link has no id in it.** `vt.tiktok.com/ZSXvNVQwY` carries a
  redirect token; only oEmbed can trade it for the numeric post id, server-side.
  So `VideoSource.video_id` returns nil for one while `match?`/`importable?`
  return true. **Ask `VideoSource.importable?`, not `video_id.present?`**, when
  the question is "can this be pasted" — the Add Video sheet rejects the most
  common TikTok paste otherwise.
- **TikTok covers come from the public post page.** Course creation queues
  `RefreshTiktokThumbnailUrlsJob` immediately after commit. The job verifies
  the post ID in TikTok's embedded JSON, tries the static cover fields first,
  and downloads the image from a TikTok CDN. Active Storage holds the image and
  `courses.thumbnail_url` points to its stable application URL. The daily run
  backfills existing TikTok courses without an attachment and retries failed
  downloads. Rendering never makes a provider request. Supadata preflight
  metadata still checks duration, and oEmbed still resolves short links.
  YouTube continues to derive covers from the video ID.
- **TikTok is vertical.** The full player and course preview pick their aspect
  ratio from the provider. The watch-video lesson player instead gives every
  provider the same sticky `clamp(160px, 30vh, 280px)` height so its transcript
  keeps a predictable amount of the iOS viewport. Native video is cropped by
  default and switched to `contain` when loaded metadata identifies landscape
  dimensions; provider iframes fill that same fixed box.

`courses.youtube_video_id` and `import_requests.youtube_url` keep their names but
hold whichever provider's value. `youtube_video_id` backs
`idx_courses_published_video_language`, the partial unique index that makes a
double import a database impossibility, so renaming it is a dedupe migration
rather than a rename.

`VideoSource::UnavailableVideo` is the single availability error;
`Youtube::Oembed::UnavailableVideo` and `Youtube::Oembed::Video` remain as
aliases because they appear in rescue clauses across the app, and a rescue that
silently stopped catching would fail a paid import instead of showing "video is
private".

Known gap: the legacy admin form's `youtube-form` Stimulus controller autofills
name and slug from YouTube oEmbed only. TikTok links there require typing both
by hand; the primary Add Video path resolves server-side and is unaffected.

### Transcription and timing, per provider

The two providers reach the same place — one continuous transcript of timed
words — by different routes, and converge in `phrasesFromAlignedWords`
(`pipeline/src/alignedWords.ts`). Nothing downstream of `force_alignment` knows
TikTok exists.

Every fresh extraction normally attempts two independent STT sources:

- Supadata receives the original video URL with `mode=native`, `text=false`, and the preferred
  source-language code. The call has no application-level retry and supports both immediate and
  asynchronous job responses.
- The pipeline downloads verified audio with `yt-dlp` and uploads it to ElevenLabs Scribe
  (`scribe_v2`), which returns text plus per-word timestamps. Scribe `spacing` and `audio_event`
  entries are dropped and its text is rebuilt from the surviving speech words.

For automatic imports, detection has already saved Scribe's timed words, so
extraction requests Supadata without downloading or uploading the audio again.
For imports with an explicit source language and no saved Scribe candidate,
the verified YouTube yt-dlp download is a preflight: Supadata is not queried until it succeeds.
Once audio exists, Supadata and the ElevenLabs upload run concurrently. If all yt-dlp
formats and configured network namespaces fail, neither Supadata nor ElevenLabs is queried. The
pipeline instead sends the YouTube URL once to Gemini 3.7 Flash and requests the complete transcript
with required start/end seconds for every word. That response is validated, converted directly to
the provisional timed phrase, and marks both extraction and alignment complete. The normal
`force_alignment` step is therefore skipped entirely. TikTok retains the concurrent Supadata and
download path because it has no Gemini URL fallback.

Each successful raw result is immediately checkpointed under
`data["stt_candidates"]`, keyed by provider. This makes an interrupted run resume only the missing
provider instead of repaying both. When both candidates exist, GPT-6.2 Sol reconciles the complete
texts through the OpenAI Responses API with structured output and low reasoning effort. The prompt
asks Sol to preserve speech in both sources and resolve disagreements using context, grammar, and
proper names.

Scribe's word sequence is the timing backbone for that reconciliation. A word-sequence diff finds
unchanged anchors; those words keep their exact Scribe timestamps while adopting harmless spelling
or punctuation changes. A local replacement of at most four words on each side inherits the
replaced Scribe span; equal-size replacements retain the timestamps word for word, while splits and
merges divide the complete span by corrected-word length. Insertions, deletions, broad rewrites, and
unanchored replacements are unsafe because they cannot be timed from the existing evidence, so that
span retains Scribe's original wording and timestamps. The resulting transcript is therefore always
complete and timed, and normally skips `force_alignment` entirely. When exactly one candidate
succeeds, Sol is skipped. An ElevenLabs-only transcript likewise reuses Scribe's timed words; a
Supadata-only transcript proceeds through forced alignment. If Sol itself fails, the valid
ElevenLabs transcript and timings are used rather than failing the import.

If both STT candidates fail after a successful YouTube download, provider behavior still diverges at
the final fallback. YouTube invokes the same Gemini 3.7 Flash timed-transcript request and skips
alignment; TikTok has no third route and fails `extract_lyrics`. Both STT sources and the Gemini
fallback pass through the shared transcript
cleanup before lines are saved: bracketed and parenthetical annotations such as `[Music]`,
`[Applause]`, and `(footsteps)` are removed, as are the `♪` symbols YouTube wraps sung caption lines
in — left in, those are whitespace tokens like any other and become
"words": index slots for `add_lessons` and clickable vocabulary items whose translation is `♪`.

Supadata's `lang` parameter is a **preference, not a filter**: for a video with no caption track in
the requested language it answers with whichever track exists. So the returned `lang` is compared
against the requested code (on the primary subtag, so `en` and `en-US` agree) and a mismatch is
treated as a failed Supadata candidate. ElevenLabs remains usable; Gemini is reached only if that
candidate also fails on YouTube. Accepting the wrong track is not a visible failure: it builds a course whose
lyrics are a *translation* of the song, and the damage only surfaces two steps later at
`force_alignment`, as foreign text over the real audio. The requested code comes from
`LANGUAGE_TO_ISO` in `extractLyrics.ts`, keyed on the clip language's English name; a
`clip_language_iso` in the trigger payload overrides it, which is how the CLI asks for a regional
track. Rails deliberately does **not** send one — `Language#iso_name` is a TTS code (Arabic is
`ar-JO`, chosen for its Azure voice), and asking Supadata for a caption track in a regional variant
it does not stock is worse than asking for `ar`. `LANGUAGE_TO_ISO` therefore has to cover every
supported clip language: a language missing from it sends no `lang` at all, leaving the choice of
track to Supadata, which the step logs rather than passing off as verified. See
[Adding a New Language](guides/adding-a-new-language.md).

Supadata-only transcripts download the video audio and send the resulting text to ElevenLabs forced
alignment, which normally supplies the word-level timestamps used to materialize `phrases`. Legacy
or resumed records may also reach this step with a reconciled transcript but only a checkpointed
Scribe candidate. If the primary alignment path fails, Gemini URL fallback is permitted **only for
YouTube URLs**; a TikTok or other provider page is not media and must never be labelled and submitted
as `video/mp4`. Non-YouTube records use the checkpointed Scribe timings immediately, retaining
original wording for unsafe spans. YouTube tries Gemini first and also recovers to those checkpointed
timings if Gemini fails. With no Scribe checkpoint, a non-YouTube alignment failure remains a step
failure rather than sending an invalid request.

The YouTube fallback sends the video URL and the whitespace-tokenized transcript **words** to Gemini
2.5 Flash using structured output, and Gemini returns every word in order, with start/end seconds
optional for middle words. The fallback
reconciles those entries against the transcript instead of requiring Gemini to timestamp every
token. When Gemini supplies a word start but omits its end, the fallback uses the next later
timestamped word's start as that end; if there is no later start, it uses two seconds after the
word's start. Explicit end times are preserved. Every source line must still have its first and
last lexical words timestamped, which
guarantees required phrase bounds; timed middle words keep their word timings and untimed middle
words remain untimed. This lets
the batch continue with phrase highlighting when Gemini misses individual words, while preserving
karaoke timing wherever it is available. `add_lessons` carries those phrase bounds through semantic
repartitioning without inventing persisted timestamps for the omitted words. (Before July 2026 the
fallback timestamped whole *lines*, which stopped working when `extract_lyrics` began storing the
transcript as one continuous line — Gemini re-split it and the count check failed every time, and
even a passing run would have yielded one untimed phrase.)

**ElevenLabs' tokenization is not the pipeline's.** It splits and merges the text it is given as it
likes — `don't` can come back as `don` + `'t`, a parenthetical can vanish, a script without word
spaces is split per character. The transcript's whitespace tokens are the base units that
`add_lessons` indexes while planning semantic lines. After those lines are materialized,
`extract_compounds` sends their complete text to Gemini 3.5 Flash Lite and asks for the complete
learner-token sequence as a JSON string array. Each source word normally remains one array item;
adjacent words used as a compound noun, conventional title, fixed expression, phrasal verb, idiom,
or multi-word proper name share one item. The prompt includes a worked example in the clip language
(Arabic, English, French, German, Hebrew, Russian, or Spanish, with English as the fallback) so the
model sees the relevant script and language-specific compound structure. Because the model returns
every occurrence, the same text can remain separate in one context and merge in another.

The response is accepted only when a deterministic cursor can reconstruct every source word exactly
once and in order, with no spelling or punctuation change and no merged item crossing a semantic
line. A merged word stored in `phrases[*].words` keeps the first component's start timestamp and
character index and the last component's end timestamp and character index. The explicit
`learner_tokenization_version` marker distinguishes a successful no-compound result from a step that
never ran. Invalid output is retried once, then logged without creating a terminal `data.errors`
entry and the unchanged whitespace tokens are retained, so this quality improvement cannot block an
otherwise valid course. Existing/resumed blobs with translation
payloads skip the step: those arrays already mirror their old word boundaries positionally and
cannot safely be retokenized. `add_token_translations` subsequently turns each resulting learner
token into one clickable vocabulary item. `force_alignment` therefore takes from ElevenLabs only
what it alone can give — timings — exactly as the Gemini fallback already does, and keeps the
transcript's tokens. Reconciliation runs over a stream of timed *characters* (each aligned word's
span spread evenly across its own letters), so one transcript word drawing from several aligned words
or from a fraction of one needs no special case. Punctuation-only transcript tokens have nothing to
be timed against and are dropped from the word stream, and so from the reconstructed line text.
Text that genuinely cannot be reconciled — ElevenLabs having aligned different words, not merely
tokenized them differently — fails and falls through to Gemini. (Before July 2026 this was an
equality check on token *counts*, which rejected the whole audio-derived timing set over an
apostrophe or a `♪`, and reported it as `ElevenLabs aligned N of M transcript words` — a message
about a step downstream of whatever had actually gone wrong.)

The Gemini response is validated, not trusted: returned entries must reconcile in order with the
transcript, with every source line's first and last lexical words timed. Missing middle entries are
also tolerated defensively, although the prompt and structured schema ask Gemini to return every word.
Case, quote style and surrounding punctuation are ignored while matching. Timestamps must be
finite, non-negative and chronological, and each explicit or inferred end must be at or after its
start. An end without a start remains invalid. An added,
rewritten or reordered word, or a missing line boundary, fails the attempt and is retried once.
Phrase and word text always come from the transcript, never from the response, so a re-punctuated
word that survives normalization still cannot reach the course. The prompt states that the output
is checked and that the model must timestamp what it hears rather than extrapolate an even speaking
rate, because song rhythm (held notes, repeats, pauses, instrumental gaps) defeats that guess.

Provider cue boundaries and performance pauses are not semantic lyric lines: either can split a
translation unit in the middle (for example `que / más quisiera`). `force_alignment` therefore sends
ElevenLabs one continuous transcript and initially stores its flat timed word stream as one
provisional phrase. Gemini 3.8 Flash then owns a two-level `lessons -> lines` partition. Its input is
the complete continuous transcript; its structured output is a `lessons` array whose entries contain
a title and an array of exact transcript line strings. It is instructed to make each line
independently comprehensible and translatable, with line length as a preference rather than a hard
character cap and an explicit maximum of 20 words. If the model nevertheless returns a longer line,
the pipeline does not retry the model call: it recursively splits the line at the period nearest its
middle, then the comma nearest its middle, or, when neither is present, at the whitespace nearest the
middle. This deterministic fallback preserves every aligned word and its timestamps. The prompt
selects a language-matched worked example for English, Spanish, French,
German, Hebrew, Russian, or Arabic; each demonstrates turning one continuous paragraph into ten
semantic lines across two lessons. Unknown languages use the English example.

The lesson prompt explicitly preserves stutters, false starts, repeated occurrences, punctuation
tokens, and the supplied token spacing. It includes Chinese examples prohibiting removal of
`人 ，` from `人 ， 人 山 人 海` and joining `那 些` into `那些`, and asks the model to check the
complete ordered token sequence before returning. This addresses observed copying failures;
the existing token-count validator and single retry still guard model output.

The model does not calculate word indexes. Application code treats its returned
lines only as word-count boundaries and requires them to cover the complete
transcript. Phrase text and timestamps are reconstructed from the original
ElevenLabs words, so a spelling change in the model response neither changes
the transcript nor fails the run. Every reconstructed semantic line and its first learner token are
capitalized in application code; sentence translation and token translation therefore receive the
same capitalized source phrases. AddLessons makes at most two model calls (the
initial attempt and one retry). The semantic lines replace
`lyric_lines` and `phrases`; both the untimestamped `lesson_outline` and final timestamped `lessons`
are saved in the same patch. A segmentation failure blocks downstream work and is safely retried from
the preserved provisional aligned phrase.

After semantic segmentation, lesson rating, sentence translation, and token translation run
concurrently. Sentence translation persists its result under
`data["translation_lines"][iso]`.

Token translations retain the model's bracketed part-of-speech tag. The prompt
uses the application's standard vocabulary, but a well-formed tag outside that
vocabulary (for example, `[prefix]`) is accepted and persisted rather than
failing the entire course. Downstream activity selectors already opt into the
specific parts of speech they support, so an unfamiliar tag remains available
as metadata without entering an incompatible exercise.

`rate_lessons` asks Gemini 3.5 Flash Lite to score each lesson's teaching value. It makes one
initial request and at most three retries. Rating is a quality filter, not a course-integrity
requirement: if every attempt fails, the pipeline logs bounded provider diagnostics, stores the
same details under non-blocking `data["warnings"]`, and writes a score-5 fallback for every lesson
so all generated lessons are retained. It also clears any older `rate_lessons` error, allowing a
resumed import to finish instead of failing again on an optional filter. Provider diagnostics
include the status, response body, and cause when the AI SDK supplies them, but deliberately omit
request URLs and request bodies because Google URLs may contain API keys and prompts contain course
text.

Sentence translation enforces its 1:1 line mapping with explicit line numbers rather than with a
line count. Each input line is sent as `<n>. <text>` and each output line must repeat that number;
numbering is global across chunks, so a number identifies a line in the whole transcript. Source
lines are packed into chunks of at most 200 and run through a four-worker pool. Whatever comes back
correctly numbered is kept, and up to two repair passes ask again for only the numbers still
missing, with the full chunk still in the prompt as context so a one-word fragment is never
translated in isolation. Blank source lines are filled in place and never requested. A response
that fails the echo guard is discarded whole rather than banked, since echo means the task was
misunderstood rather than half-answered; the assembled result is echo-checked once more before it
is persisted. Spanish targets also reject a substantial English-language marker signal before a
response is banked, closing the case where a fluent English response satisfied numbering and echo
checks despite Spanish being requested. Worked examples prefer an exact source/target pair, then a
safe target-language fallback; targets without a matching example omit the example entirely rather
than demonstrate output in the wrong language. The step fails only when lines are still missing
after the third attempt, and the error names the missing line numbers — the reason for numbering in
the first place. A bare count
check could say only "82 != 84": on a transcript with a long run of one-word fragment lines
(`وكل.` / `كل.` / `اللي.`) the model merges neighbours into the one natural clause they make
together, and an unnumbered response gives no way to tell which lines were merged or to ask for
them again.

Using the timed phrases, the pipeline materializes
the same timestamped `data["lessons"]` and version-2 `data["translations"][iso]["phrases"]` formats
consumed by course building. Token translation starts as soon as semantic phrases exist, without
waiting for lesson rating or sentence translation. The
token step deduplicates exact repeated phrases across the full clip before packing requests into
200-input-line chunks (one line per learner token). Complete semantic phrases are never split, so a
single phrase longer than the cap occupies its own oversized chunk. One translated representative
is fanned out to every occurrence; on resume, a
completed occurrence is reused for its still-missing duplicates without an LLM call. Deduplication
uses the complete ordered word text, preserving separate translations when context differs. The
chunks run through the four-worker pool with GPT-6.2 Sol. Sentence translation and token glosses
use the OpenAI Responses API with low reasoning effort. The token prompt retains the established
contextual, natural-translation policy. For English output it selects a worked example by the clip/source language; Spanish, French, Arabic, Greek, German,
Swedish, and Hebrew examples all demonstrate that source language translated into English. Exact
English-to-Hebrew and Chinese-target examples cover those output directions; other output
languages omit English-specific examples rather than showing a contradictory translation
direction. The prompt requires each output line to end immediately after its part-of-speech tag.
The response parser is defensive as well: it keeps the gloss through the first supported tag and
discards anything after it, so a redundant closing pipe or trailing commentary does not fail an
otherwise valid import or leak into learner-visible text. One narrow guard says to translate only
the marked token and not meaning contributed by adjacent words. A broader standalone-gloss/bound-morpheme policy was tested and rejected because it
degraded contextual inflection and produced incorrect dictionary-like glosses such as Hebrew
`has → יש`. `deno task compare:roosevelt` runs the Roosevelt diagnostic block through the unmodified
legacy prompt and the guarded production prompt and prints every learner token with its gloss;
`--prompt legacy` or
`--prompt current` runs one side only. `--sample edge-cases` selects the built-in possessive,
preposition, and fixed-expression probes, while `--sample all` runs both sample sets.
similar-sound step runs from the aligned phrases after the early branches settle.

**The trigger does not wait.** It POSTs `/run?async=1`, the pipeline answers
`202`, and the job returns — so a worker thread is never held for the minutes a
run takes, and one process can have any number of imports in flight. See
"Import lifecycle" below for what finishes them.

There is no in-process fallback. `CreateSongProgress#create_data`,
`#add_translation` and the former `CreateSong::*` step concerns were removed when
the pipeline became the only implementation — the model is now the store and
the guard predicates, not the worker. `CreateSong::ProgressReporting` remains,
because the percent is derived from `data`, which the pipeline fills in the
same shape. `Rails.configuration.x.pipeline.url` is therefore required; an unset value raises
`PipelineClient::ConfigurationError` rather than silently degrading.

The synchronous `/run` form is exposed by
`CreateSongProgress#run_pipeline(wait: true)`, which blocks and raises unless
every branch succeeded. Rake tasks use it when they must export or build from
the completed record. Because each branch persists as it completes, a failed run
leaves its finished work saved and retriggering with the same `data` resumes
rather than redoes.

Pipeline LLM logging is enabled by default and can be disabled with
`PIPELINE_LOG_LLM=0`. Model-backed steps log their complete responses. Supadata
transcription is an API call rather than an LLM SDK call and is not included in
LLM prompt logging.

Rails configuration supplies the endpoints:
`Rails.configuration.x.pipeline.url` is the pipeline server and
`Rails.configuration.x.pipeline.callback_base_url` is where the pipeline can
reach *this* Rails. Production fixes these to `https://pipeline.langlets.app`
and `https://langlets.app` in `config/environments/production.rb`. Development
maps them from `PIPELINE_URL` and `PIPELINE_CALLBACK_BASE_URL`, with the callback
defaulting to `http://localhost:3000`; the callback must point at a tunnel
(ngrok) because `localhost` on the pipeline host refers to itself. The shared
`PIPELINE_HMAC_SECRET` remains secret configuration. Model-provider keys now
live only on the pipeline host; Rails no longer needs them at all.

Supadata receives the video URL directly while the ElevenLabs candidate requires audio bytes. For
YouTube the pipeline downloads those bytes with `yt-dlp` before starting either provider, allowing a
download failure to go straight to one Gemini 3.7 Flash timed-transcript request without paying for
Supadata or ElevenLabs. For TikTok the two paths remain concurrent. Reconciled and ElevenLabs-only
transcripts reuse Scribe timings without another download; Supadata-only transcripts download audio
for forced alignment. Gemini receives a YouTube URL only: during transcript extraction when the
preflight download fails or both STT paths fail, or during timing when forced alignment fails and no
usable Scribe timing set wins. Every
download enables
`--remote-components ejs:github`, allowing yt-dlp to fetch its external JavaScript challenge solver
when the installed distribution does not bundle it. The host therefore needs outbound access to
GitHub as well as a supported JavaScript runtime; the pipeline's Deno runtime satisfies the latter.
Production does not rely on that network fetch alone: a dedicated uv environment at
`/home/ynon/.local/share/langlets-ytdlp` supplies the pinned yt-dlp build plus `yt-dlp-ejs` and
`curl-cffi`. TikTok can answer ordinary HTTP clients with only its small challenge shell;
`curl-cffi` gives yt-dlp a supported browser-impersonation request handler and `yt-dlp-ejs` solves
the returned JavaScript challenge locally. A systemd drop-in prepends that environment's `bin`
directory to the pipeline service's `PATH` without replacing the host Python installation.
`YTDLP_NETWORK_NAMESPACE` may route only that subprocess, including its EJS download, through a
configured Linux network namespace. The Deno service needs write access for the temporary file and
run permission for `yt-dlp`, `ip`, `ffprobe` and `ffmpeg`.

The production namespace pool uses four persistent Surfshark WireGuard connections: `cy-nic-wg`,
`gr-ath-wg`, `no-osl-wg`, and `co-bog-wg`. Their private configurations live only in
`/etc/wireguard/surfshark-<location>.conf` with mode 0600. The reproducible, non-secret pieces live
under `pipeline/ops`: `surfshark-wg-netns` creates each WireGuard interface in the host namespace
so its encrypted UDP socket retains the host route, then moves its cleartext interface into an
otherwise isolated namespace with only the VPN default route; `surfshark-wg-netns@.service` keeps
that kernel interface active and recreates it at boot. The `langlets-pipeline-vpn.conf` drop-in
orders the pipeline after all four namespace units. No veth pair, NAT, or host IP forwarding is
required, and a lost tunnel fails closed because the media process has no non-WireGuard interface.

**A download that "succeeds" is not necessarily audio** (`pipeline/src/audio.ts`).
TikTok serves silent HEVC renditions (`bytevc1` / `media-video-hvc1`) that yt-dlp
does not flag as audio-less ([yt-dlp#15642](https://github.com/yt-dlp/yt-dlp/issues/15642)):
yt-dlp exits 0 and writes a file with either no audio stream or a stream of
digital silence, and ElevenLabs then dutifully transcribes nothing. So every
download is verified before it counts:

- `ffprobe` must report a codec for the first audio stream, and `ffmpeg
  volumedetect` must report a mean volume above **-70 dB**. A file with no
  reading at all is treated as silent — ffmpeg could not decode it either way.
- A file that fails either check is deleted and the next of five general format specs is
  tried: `bestaudio[ext=m4a]` (the audio-only pick that has always served
  YouTube, and the only one needing no post-processing), then
  `ba[acodec!=none]`, then `worst[format_id!*=bytevc1][acodec!=none]` — which
  excludes the silent rendition by name — then the H.264 rendition, then
  yt-dlp's own default. Specs 2-5 are extracted to mono 16 kHz m4a, so callers
  always get m4a regardless of which one won. In practice YouTube is satisfied by
  the first spec. TikTok language detection supplies its own muxed-first ladder:
  H.264 video with audio, the smallest non-`bytevc1` video with audio, any video
  with audio, and only then TikTok's standalone audio rendition. Each audible
  candidate is sent to Scribe separately, and a no-timed-speech result advances
  to the next candidate rather than accepting creator music as the post audio.
- Only when all five are exhausted does the download fail, with every spec's
  reason in the message.
- **If `ffprobe`/`ffmpeg` cannot be run at all** (not installed, or not in
  `--allow-run`), the download fails before yt-dlp runs. Accepting unverified
  bytes would reintroduce the silent-audio failure this check prevents. The
  systemd unit therefore needs `--allow-run=yt-dlp,ip,ffprobe,ffmpeg`.

### Domain Models

#### 1. **Language** (`languages`)
- **Purpose**: Define source and target languages for translations
- **Key Features**:
  - ISO language codes (`iso_name`)
  - English and native names
  - RTL (Right-to-Left) language support
  - Pronunciation variant handling
  - **Default Script Association**: Each language has a default writing system/script
- **Relationships**: 
  - Referenced by phrases as L1 (source) and L2 (target) languages
  - Belongs to Script (as default_script)
  - One-to-many with MultiScriptTexts

#### 2. **Script** (`scripts`)
- **Purpose**: Define writing systems/scripts for languages (e.g., Latin, Arabic, Cyrillic)
- **Key Features**:
  - Unique script code identifier (`code`)
  - Human-readable script name (`name`)
  - Indexed code field for efficient lookups
- **Relationships**: 
  - One-to-many with Languages (as default_script)
  - One-to-many with ScriptVariants

#### 3. **MultiScriptText** (`multi_script_texts`)
- **Purpose**: Store text content in multiple writing systems/scripts for the same language
- **Key Features**:
  - Language association for context
  - Audio status tracking (not_required, audio_required, audio_ready)
  - Nested attributes support for script variants
  - Automatic content caching and invalidation
  - **Helper Methods**:
    - `create_with_default_content`: Creates text with default script content
    - `to_s(script)`: Returns content for specific script or default
    - `add_variant!`: Adds new script variant with cache clearing
    - `character_range`: Calculates character ranges for word tokenization
- **Relationships**: 
  - Belongs to Language
  - One-to-many with ScriptVariants
  - Referenced by Phrases as text_l1 and text_l2

#### 4. **ScriptVariant** (`script_variants`)
- **Purpose**: Store specific script representations of multi-script text
- **Key Features**:
  - Text content in specific script (`content`)
  - Unique constraint on multi_script_text + script combination
  - Automatic parent cache invalidation on changes
  - Content validation (non-null)
- **Relationships**: 
  - Belongs to MultiScriptText
  - Belongs to Script

#### 5. **Medium** (`media`)
- **Purpose**: Store one video transcription in its spoken language.
- **Identity**: `(url, language_id)`. The URL also carries the provider — see
  "Video providers"; `Medium#provider` derives it rather than storing it. L2 data is stored below phrases, so a new
  target language reuses this row and its L1 phrases.
- **Relationships**: Belongs to the clip `Language`; owns Lessons and Phrases.
  Destroying a Medium cascades through its lessons, activities, phrases,
  translations, phrase tokens, saved-token references, activity join rows,
  similar sounds, and Active Storage attachments. Historical ActivityLogs are
  retained with their optional lesson reference nullified.

#### 6. **Course** (`courses`)
- **Purpose**: Group lessons into structured playlists
- **Key Features**:
  - Hierarchical organization with slugs. **`slug` is the identifier** — uniquely indexed, and what `FriendlyName#to_param` returns.
  - **`name` is NOT unique.** It was, back when one admin typed every title. Two users importing different videos that share a title must not collide on a display field.
  - Main media URL for course overview
  - **Identity in the Library is `(youtube_video_id, language_id)`**, enforced for published courses by a partial unique index. L2 publish/readiness and name live in `course_translations`.
  - `main_media_url` is free text and unreliable for comparison (`youtu.be/X` vs `watch?v=X&t=9`) — always compare `youtube_video_id`, via `VideoSource`.
  - `youtube_video_id` holds whichever provider's id; `Course#video_id` falls back to parsing `main_media_url` for legacy rows where it is blank.
  - `thumbnail_url` is nullable and NULL for YouTube by design: `Course#thumbnail_url` reads it, then derives from `main_media_url`. TikTok stores the URL of its Active Storage cover.
  - **User ownership**: All courses belong to a specific user (creator). Note this is *creator*, not *owner* — under dedupe, a course is a shared community artifact other users have enrollments and progress against, which is why `Ability` still grants `:manage, Course` to admins only.
- **Relationships**:
  - One-to-many with Lessons
  - Belongs to the clip Language and creator User; has many CourseTranslations
  - Many-to-many with Playlists (through CoursesPlaylist)
  - One-to-many with Enrollments
- **`localized_translation` is a conditional `has_one` filtered by the current
  translation language.** Because of the `where` lambda, plain `includes`
  (without naming it) will not preload it and listing pages will issue one
  `course_translations` query per card. Any scope that ends up rendered as
  multiple `Course` cards must add `:localized_translation` to its
  `includes` (e.g. `CoursesController#index`, the continue-learning and
  recommended-for-me subqueries).

#### 7. **Lesson** (`lessons`)
- **Purpose**: Define specific learning segments from media content
- **Key Features**:
  - Unique slugs for routing
  - Timestamp ranges (`start_timestamp`, `end_timestamp`)
  - Ordered sequence within courses (integer order field)
  - Descriptive names
  - **User ownership**: All lessons belong to a specific user (creator)
- **Relationships**: 
  - Belongs to Course, Medium, and User
  - One-to-many with Activities
  - Reaching the lesson finish page is the authoritative completion event for
    authenticated learners. It idempotently creates the `LessonUser` record, so
    a lesson is complete even when an activity (such as speaking) was skipped.
- **Show-page loading**: the course page preloads each lesson's localized
  translation before rendering the lesson list. Word-order lessons preload
  phrase tokens, localized token data, and token audio attachments once, then
  sort those loaded tokens in memory while constructing phrase segments.

#### 8. **Phrase** (`phrases`)
- **Purpose**: Store synchronized bilingual text segments with timestamps
- **Key Features**:
  - Stores L1 text; localized L2 text is normalized into PhraseTranslations
  - Media synchronization timestamps
  - L1 language reference (`l1_id`)
  - **Audio Attachment**: `has_one_attached :l1_audio` for pronunciation audio files
  - **Helper Methods**:
    - `text_l1_content`/`text_l2_content`: Get default script content
    - `text_l1_for_script`/`text_l2_for_script`: Get content for specific script
    - `Medium#phrases_with_playback_boundaries`: Construct selected media
      phrases with playback end timestamps derived from the complete medium
      timeline
- **Relationships**:
  - Belongs either to a playable Medium or directly to the User who created a
    custom vocabulary phrase; the database enforces exactly one source
  - Belongs to its L1 Language
  - Belongs to two MultiScriptText objects (text_l1, text_l2)
  - One-to-many with PhraseTranslations and PhraseTokens
  - Many-to-many with Activities (through ActivityPhrase)

#### 9. **PhraseToken / TokenTranslation**
- `phrase_tokens` is the language-neutral L1 span, unique by phrase, L1 range,
  and index type. It owns timestamps, audio, questions, L1 similar sounds, and
  the source word's `part_of_speech`.
- `token_translations` belongs to a PhraseToken and Language and owns the L2
  translation plus L2 indexes. It is unique per `(phrase_token_id, language_id)`.
- Activities and saved vocabulary reference PhraseToken, never a localized row.
- The TypeScript token-translation step emits each translated word with a
  controlled part-of-speech suffix (for example `quieres [verb]`). Rails strips
  the suffix from the learner-visible `TokenTranslation#translation` and stores
  it on the language-neutral PhraseToken. Payloads without a suffix remain
  importable for backward compatibility.
- The migration that splits legacy `token_translations` into `phrase_tokens`
  tolerates missing legacy indexes and recreates the required indexes after the
  table rename. This supports production databases whose historical index set
  differs from a freshly migrated database without risking token data.

#### 10. **User** (`users`)
- **Purpose**: User authentication and account management
- **Key Features**:
  - Email-based authentication (unique constraint)
  - Encrypted password storage using Devise
  - Password reset functionality with tokens and timestamps
  - Remember me functionality for persistent sessions
  - Email confirmation system (confirmable)
  - OAuth provider and UID fields for third-party authentication
- **Authentication System**: Powered by Devise gem with modules:
  - **Database Authenticatable**: Standard email/password authentication
  - **Recoverable**: Password reset via email tokens
  - **Rememberable**: Persistent login sessions
  - **Confirmable**: Email address verification for new accounts
  - **OAuth Integration**: Provider and UID fields for social authentication
- **Security Features**:
  - Reset password tokens with expiration timestamps (unique constraint)
  - Confirmation tokens for email verification
  - Unconfirmed email handling for email changes
  - Indexed email field for efficient lookups
- **User Interface**: Modern dark-themed login/registration forms with:
  - Social authentication buttons (Apple, Google, GitHub) rendered from the shared `devise/shared/_social_buttons` partial
  - Responsive design with Tailwind CSS
  - Password visibility controls
  - Terms and privacy policy acceptance
- **Relationships**: 
  - Many-to-many with Activities (through ActivityUser) for progress tracking
  - Many-to-many with Lessons (through LessonUser) for completion tracking
  - **Owner relationships**: One-to-many with Courses, Lessons, and Activities (content ownership)

### Activity System (Single Table Inheritance)

#### 11. **Activity** (`activities`)
- **Purpose**: Base class for interactive learning exercises
- **Architecture**: Uses STI (Single Table Inheritance) with `type` column
- **Key Features**:
  - Ordered sequence within lessons (integer order field)
  - Text headers and subheaders for UI (`text_header`, `text_subheader`)
  - Video parameter generation
  - Dictionary creation functionality
  - **User ownership**: All activities belong to a specific user (creator)
- **Relationships**: 
  - Belongs to Lesson and User
  - Many-to-many with Phrases (through ActivityPhrase)
  - Many-to-many with TokenTranslations (through ActivityTokenTranslation)

Activities do not have a global single-medium invariant. Vocabulary activities
such as flashcards and token chains may combine tokens whose phrases come from
multiple media or from user-created vocabulary. Activities whose behavior
requires synchronized playback instead include `ActivityWithMediaPlayback`.
That concern constructs the activity's selected phrases through the lesson's
`Medium`, so a missing medium or a foreign/custom phrase id fails explicitly.
The medium calculates each selected phrase's end from its complete timeline;
an unselected intervening phrase therefore still ends the preceding selected
phrase. Ordinary phrase ordering and rendering preloads remain on `Activity`
and are not modeled as a separate capability.

#### Activity Types:
- **ReadTranslatedActivity**: A static "before you watch" screen showing only the lesson's L2 (translated) phrase text, no L1/video/audio. Its sole purpose is priming comprehension before `WatchVideoActivity`. The instruction and phrases share one `min-h-0` overflow region; keeping them in the same flex item prevents WKWebView from collapsing a separate phrase scroller while leaving the surrounding native lesson chrome visible. It has a single "Next" button; a small Stimulus controller (`read_translated_activity_controller.js`) dispatches `activity:completed` when that button is clicked, which is caught by the ancestor `progress-tracker` controller and reported via `sendBeacon` to `/progress` exactly like every other activity type — there is no scoring, so completion is simply "reached and clicked Next." `CourseBuilder::BuildSong` inserts one at `order: 1`, immediately before `WatchVideoActivity`, in every lesson that gets a `WatchVideoActivity` (lesson 1, lessons 2-3, and lessons 4+) — never in review lessons, whose `WatchVideoActivity` (see below) needs no priming screen.
- **WatchVideoActivity**: Video viewing with synchronized subtitles. The "Translation" control is a 2-state L1/L2 toggle, now a single translate (globe) icon button rather than a labeled switch — it colors emerald when L2 is shown and stays gray for L1. A copy icon next to it copies the currently visible language's transcript (one phrase per line) to the clipboard, with a brief checkmark as feedback (`copyText`/`flashCopyIcon` in `watch_video_activity_controller.js`). The control defaults to L1 (clickable, tokenized words with the tap-to-translate popover); flipping it swaps every line to the plain, non-clickable L2 text — both use identical text size/weight/color classes since only one language is ever visible at a time. Translation and karaoke are temporary player controls. Each new full-player visit or lesson activity starts with original text (L1) and karaoke enabled when word timing exists; older saved `preferences["watch_video"]` values are ignored, and toggling either control does not save it. This header and the transcript/translation-popup below it are extracted into shared partials — `shared/_video_transcript_header.html.erb` and `shared/_video_transcript_phrases.html.erb` — rendered by both `activities/_watch_video_activity.html.erb` and `full_player/show.html.erb` so the two views can't drift out of sync the way they previously did (see [Video Players](video-player.md) §1). Both driven by `watch_video_activity_controller.js`'s `l1Text`/`l2Text` targets. In review lessons, `CourseBuilder::BuildSong#create_review_lesson_activities` opens with one at `order: 1` scoped to just the new ground since the last review: its phrases start at the previous review lesson's `end_timestamp` (or the course start, for the first review) and run through the current review lesson's `end_timestamp` (`Activity#video_params` derives the clip bounds from the first attached phrase and `lesson.end_timestamp`), so consecutive review lessons play back-to-back segments rather than replaying everything from the start each time.
- **FlashcardActivity**: Missing-word multiple-choice practice. It uses the standard compact question/progress header above a frameless exercise area, with a centered L1 sentence, an L2 gloss anchored below the blank, and a 2×2 grid of contrasting answer tiles.
- **MatchPhrasesActivity**: Phrase-to-translation matching exercises. Each question uses a compact progress header, an audio-enabled L1 phrase card, an L1-to-L2 language direction label, and a vertical set of L2 answer options.
- **LearnSentenceBySentenceActivity** reuses the multiple-choice listening exercise and its word translation popovers. It presents the preceding watch activity's phrases in video order and shuffles the answer choices. The course builder places it immediately after Watch Video in new regular and course review lessons. Existing courses keep their activity sequence when additional translations are added or when rebuilt.
- **WordOrderActivity**: Sentence-building practice whose answer row declares the
  L1 direction explicitly. The completed sentence therefore remains LTR for an
  English L1 (and RTL for an RTL L1), independently of the interface direction
  selected by the translation-language subdomain. Its check action, like its
  other learner-facing controls, is resolved through the interface locale.
  `CourseBuilder::BuildSong`
  only assigns phrases containing between one and ten `PhraseToken` records—the
  draggable units learners place—and uses each distinct L1 sentence only once
  within a lesson, even when the transcript repeats it. It requires at least
  two distinct eligible sentences in a lesson; the same sentence can still be
  used in another lesson. If a lesson does not meet that threshold, early lessons
  use their flashcard alternative and later lessons exclude word order before
  randomly selecting from the remaining activity pool.
- **SortPhrasesActivity**: Chronological phrase ordering in a compact, frameless exercise layout. The activity presents its instruction and media hint before a draggable list with visible grip handles, followed by the localized check action and inline result or completion feedback. Its visual states are implemented with Tailwind utilities.
- **LanguageAlignmentActivity**: Word-level alignment exercises. Review activities
  may retain every prior phrase to define their video playback range, but rendering
  hydrates only the sampled activity tokens and their owning phrases, localized
  translations, and audio attachments. The full phrase set is consulted through
  scalar timestamp-boundary queries so long review courses do not preload every
  token, translation, and Active Storage record.
- **SpeakActivity**: Pronunciation practice
- **ListenActivity**: Video-led audio comprehension with token identification.
  It shows the lesson's native-controls video and begins only when the learner
  presses Play. The transcript is a clipped two-line window rather than a full
  list. When every phrase token has timing, each word appears at its start time
  and playback stops immediately before an unanswered blank; only then are the
  token translation and two choices shown. Legacy phrase-timed content shows
  the current highlighted phrase plus the next phrase, exposes choices as the
  missing phrase begins, and pauses at that phrase's end if it remains
  unanswered. Correct answers fill the selected indexed token occurrence, so
  repeated words elsewhere in the phrase are not blanked accidentally. Answer
  distractors support both normalized `SimilarSound` rows and the legacy
  `phrase_tokens.similar_sound` array used by older phrase-timed courses.
  Legacy data is upgraded with
  `bin/rails data:migrate_legacy_similar_sounds`; the idempotent task creates
  missing normalized rows in a transaction per token and clears that token's
  legacy array only after every row succeeds. `DRY_RUN=1` reports the work
  without writing, and `PHRASE_TOKEN_ID=<id>` can safely scope a trial run.
  The instruction, transcript stage, and answer buttons share a vertically
  scrollable exercise region below the video so short Android viewports and
  enlarged text cannot clip the answers. The stage uses two equal-height rows;
  long phrases scroll within their row instead of overlapping the next one.
  At segment end, unanswered blanks remain answerable in phrase order, including
  any skipped by scrubbing. The last answer completes the exercise without
  restarting the clip that the shared player has already rewound. Completion
  and duplicate answer events are guarded against repeated XP or reporting.
- **FindAnswerActivity**: Question-answer exercises

#### 12. **Playlist** (`playlists`)
- **Purpose**: Define structured curriculum pathways with YouTube-like browsing experience (formerly `LearningPath` / `learning_paths`; old `/learning_paths/:id` URLs redirect to `/playlists/:id`)
- **Ownership** (`user_id`, optional):
  - `user_id` nil = **system playlist**: curated by admins, shown to everyone on the home page, listed in the sitemap. Only admins can modify or delete them.
  - `user_id` set = **personal playlist**: belongs to that user. Any signed-in user can create playlists and add *any* course to them (via the "+" popup on a course page); only the owner (or an admin) can view, modify, or delete them. Created via `CoursePlaylistsController`; admins creating playlists there produce system playlists.
  - Home page shows published system playlists plus the current user's own (`Playlist.visible_to(user)`); `PlaylistsController#show` 404s personal playlists for anyone but their owner/admin. Authorization lives in `Ability` (`can [:update, :destroy], Playlist, user_id: user.id`; admins `can :manage, Playlist`).
- **Key Features**:
  - Named learning sequences with descriptions
  - Difficulty level classification (integer)
  - Publication status (boolean)
  - **YouTube-style View**: Dedicated show page with search, tag filtering, and grid layout
  - **Ajax Search**: Real-time course filtering by name
  - **Tag-based Filtering**: Dynamic tag system for course categorization
- **Relationships**: Many-to-many with Courses (through CoursesPlaylist); optionally belongs to a User

#### 13. **Tag** (`tags`)
- **Purpose**: Categorization system for courses within playlists
- **Key Features**:
  - Unique tag names (e.g., "Music", "French", "Beginner")
  - Used for filtering courses in playlist views
  - Supports YouTube-like tag filtering interface
- **Relationships**: Many-to-many with Courses (through CourseTag)

#### 14. **CourseTag** (`course_tags`)
- **Purpose**: Join table linking courses to their categorization tags
- **Key Features**:
  - Unique constraint on course + tag combination
  - Enables tag-based filtering and categorization
- **Relationships**: Links Courses to Tags

#### 15. **CoursesPlaylist** (`courses_playlists`)
- **Purpose**: Join table linking courses to playlists
- **Key Features**:
  - Ordered sequence within playlists (integer order field)
  - Timestamps for tracking
- **Relationships**: Links Courses to Playlists

### Join Tables

#### 16. **ActivityPhrase** (`activity_phrases`)
- Links activities to their associated phrases
- Enables many-to-many relationship between Activities and Phrases
- Includes timestamps for creation/update tracking

#### 17. **ActivityTokenTranslation** (`activity_token_translations`)
- Links activities to specific token translations for word-level exercises
- Enables many-to-many relationship between Activities and TokenTranslations
- Includes compound index for efficient querying
- Includes timestamps for creation/update tracking

### User Progress Tracking

#### 18. **ActivityUser** (`activity_users`)
- **Purpose**: Track user progress through individual activities
- **Key Features**:
  - Unique constraint on activity + user combination
  - Timestamps for completion tracking
  - Indexed on both activity_id and user_id for efficient queries
- **Relationships**: Links Users to Activities for progress monitoring

#### 19. **LessonUser** (`lesson_users`)
- **Purpose**: Track user progress through lessons
- **Key Features**:
  - Unique constraint on lesson + user combination
  - Timestamps for completion tracking
  - Lesson navigation behavior: clicking the in-lesson "Next Lesson" control sends a background progress update that marks the current lesson as completed for authenticated users
  - Indexed on both lesson_id and user_id for efficient queries
- **Relationships**: Links Users to Lessons for course progression
- **Side effect**: creating a LessonUser touches the user's `Enrollment` for that course (`last_practiced_at`), and *creates* the enrollment if there isn't one — so reaching a lesson via a shared link puts the course on the user's Home.

### Credits

New accounts get `User::SIGNUP_CREDITS` (6): three imports for the starter
challenge plus three other videos. This applies to new signup grants only;
existing balances are unchanged. The allowance is fixed —
**credits cannot be bought**. There is no top-up, on any platform. Past the
signup allowance the way forward is Langlets Pro, whose imports are not metered
at all, so credits are strictly a free-tier meter with a fixed size rather than
a currency.

#### What a credit buys — one rule, one place

**A credit buys a course in your personal channel.** Not a pipeline run, not an import
request: a `ChannelItem`. So the charge lives in `Channel#publish!`, which is the
only place a course becomes somebody's, and `ProChannel#charge_for!` overrides it
to nothing — that override is the whole of "Pro imports are not metered". The
`SystemChannel#charge_for!` also overrides it to nothing: adding curated platform
content is not an administrator purchase.

```
publishing a course into a default Channel   → 1 credit
publishing a course into the system Channel  → free
publishing a course into a Pro library       → free
```

Everything else follows, and deliberately nothing else decides a price:

| Situation | What happens | Cost |
|---|---|---|
| Nobody has this video | pipeline runs, publishes on completion | 1 |
| Somebody else is importing it right now | rides along on their run (`:joined`) | 1 |
| Somebody else already built it | published into your channel on the spot (`:adopted`), no pipeline at all | 1 |
| It is already in **your** channel | nothing to publish (`:deduped`) | 0 |
| It is in your channel but not in your language | pipeline runs for the language; `publish!` finds the item already there | 0 |
| Any of the above, on Pro | published into the Pro library | 0 |

The old design priced each of those separately in `Imports::Create` and got three
different answers for the same end state — "already published" and "someone else
is importing it" were free, building it was a credit. Who executed the pipeline,
and whether it ran a minute ago or a year ago, cannot change the price now,
because the price is not attached to the pipeline.

**Charged on delivery, not on request.** Nothing moves when the user taps
Approve; the credit moves when `Imports::Settlement#complete!` publishes. Three
consequences worth knowing:

- **There are no refunds in the import path.** A failed, timed-out or cancelled
  import never published, so it never charged. `Imports::Settlement#fail!` only
  records the reason, and the Queue says "Import failed — no credit used".
  `Credits::Ledger.refund!` remains for console and support use.
- **The ledger key is the publication** — `"publish:<channel_id>:<course_id>"`,
  with the Course as `subject`. A retried job, a second settlement, an operator
  re-running `ImportRequest#retry!`, and delete-then-re-import all buy the course
  exactly once.
- **`Imports::Pricing.ensure_affordable!` is a guard, not a reservation.** It
  refuses an import the user could not take delivery of, counting requests
  already in flight (each wants a credit of its own when it lands) so one credit
  cannot queue five imports. The residual race — the balance running out between
  request and delivery — surfaces as `Credits::InsufficientCredits` inside
  `complete!`, which rolls the publication back and fails that import. Failing is
  correct; the alternative is handing over a course nobody paid for.
  `Imports::Finalizer` catches that one exception separately and records
  `ImportRequest::INSUFFICIENT_CREDITS` as the reason: `failure_reason` is read by
  people (the Queue renders it, the share extension reads it from the API) and
  the ledger's own message names an internal user id. `ImportRequest#insufficient_credits?`
  is what the Queue branches on — the ordinary failure copy promises a human is
  reviewing the import, which is true of a pipeline error and false of this one.
  The shared Course is untouched: it is already `published` by the time
  `complete!` runs, so `mark_course_failed` no-ops and everyone else riding that
  run keeps it.

`Imports::Pricing` is the read-only half: `cost_for` quotes, `already_published?`
asks the destination channel (`Pricing.destination_channel` — `publishing_channel`
without the provisioning, so a Preview never creates a Pro library just by being
looked at) whether the item is already there. `Imports::Preview` quotes with it
and `Channel#publish!` charges, so the number on the button is the number taken.

`import_requests` therefore has **no** `charged`, `refunded` or `pro_covered`
columns; they were mirrors of a fact that now belongs to the publication.
`credit_ledger_entries` remains the record of every credit that ever moved.

#### **Credits::Ledger** (`app/services/credits/ledger.rb`)
The only supported way to move credits. Two stores, written together in one transaction:
- `users.credit_balance` — the authority. Fast to read (Home renders it on every request) and safely lockable. A CHECK constraint enforces `>= 0`.
- `credit_ledger_entries` — append-only audit (`CreditLedgerEntry#readonly?` is true once persisted, and destroy raises). This is what makes refunds and support questions answerable.

Three rules, each load-bearing:
1. **Never read-modify-write the balance.** `Ledger` spends with `UPDATE ... WHERE credit_balance >= ?`, so Postgres evaluates the guard under the row lock and exactly one of two concurrent spends wins. `user.credit_balance -= 1; user.save!` is a lost update. There's a real two-thread test for this (`test/services/credits/ledger_test.rb`).
2. **Every call passes an `idempotency_key`** (`"publish:7:42"`, `"signup:7"`, `"apple:<transactionId>"`), uniquely indexed. GoodJob retries jobs; without the key a retry double-charges. A replay returns the original entry and moves nothing.
3. **The ledger does not refresh the caller's in-memory user** — it moves the balance with an UPDATE. Call `user.reload` if you need the new value. (`User#grant_signup_credits` does exactly this, which is why `User.create!(...).credit_balance` correctly reads 6.)

`User.has_many :credit_ledger_entries, dependent: :delete_all` — **not** `:destroy`, which would trip the immutability guard and make account deletion impossible.

#### Credit purchases — removed

**Individual credits are no longer sold, on any surface.** Two purchase paths
used to exist and both are gone from the tree:

- **PayPal Payments Standard**, on the web. `Paypal::Client`,
  `Paypal::CreditPacks`, `Paypal::ProcessNotification`, the `paypal/_form`
  partial and the `POST /paypal/notify` IPN listener were all deleted, along with
  the "Buy More" form that sat beside the balance on the web Add Video sidebar.
  The `paypal:` credential (`merchant_id`) in the development and production
  credential files is now unused and can be dropped at the next edit.
- **Apple consumable in-app purchases**, in the iOS app. `Apple::CreditPacks`,
  `App::ApplePurchasesController`, `POST /app/apple_purchases`, and the whole
  `/app/credits` screen (controller, views, route, and its `modal_style: medium`
  rule in both copies of the iOS path configuration) were deleted. The
  `com.ynonp.langlets.credits20` consumable in App Store Connect is orphaned and
  should be removed there too.

What replaced them is a link, not a screen: every surface that used to offer a
top-up now points at the Pro screen — the Queue's credits pill, the Add Video
preview's out-of-balance CTA (`get_pro`), and the insufficient-credits card in
the Queue. `App::ImportRequestsController#redirect_to_out_of_credits` does the
same for the residual race, with one branch that matters: `/app/pro` keeps
`App::BaseController`'s native gate, so a browser that hits an empty balance is
sent back to Add Video with an explanation rather than to a screen it would be
bounced out of. The web Add Video sidebar and web preview carry that same
sentence (`out_of_credits_web_hint`) instead of a button, exactly as the
`:paused` state does — the browser can explain where the user stands but has no
Pro screen of its own to send them to.

The purchase-shaped state went with it. Nothing had ever been bought outside
development, so there was no history to preserve:

- `CreditLedgerEntry`'s `iap_purchase` reason is gone, and **3 is left as a hole
  in the enum** rather than renumbered. The remaining members keep the values
  they were written with; a number that once meant "bought a pack" must not come
  back meaning something else.
- `User#purchased_credits?` is gone, and with it the branch it drove in
  `app/home/_pro_card`. The card no longer counts free imports at all (see
  [Langlets Pro](#langlets-pro)); the progress bar that replaced the branch has
  since been removed too, along with `home.index.upsell.credits_left`.
- `User#free_imports_used` keeps its clamp, on a narrower justification: nothing
  an account does can push its spend count past the grant, but a console
  `admin_adjustment` or `promo_grant` still can. Its only caller now is the
  Pro screen's two-lead copy — Home stopped asking.

`Apple::VerifyTransaction`'s `catalog:` argument does survive, and it lost its
`CreditPacks` default in the process: with one catalog left there is nothing to
disambiguate today, but the point of the argument is that an endpoint states
which kind of product it will grant, and a default would let a second catalog
added later be accepted somewhere by omission.

### Langlets Pro

Credits are the free tier's meter. **Pro** is the entitlement that removes it,
and it is deliberately *not* "a big pile of credits":

- Every new account, web or native, still gets `User::SIGNUP_CREDITS` (6). Pro
  changes nothing about signup. Since credits stopped being sold, those 6 are
  also the *only* credits a free account will ever have.
- **Pro is not sold anywhere any more.** Outside beta, `User#pro!` is the normal way an
  account becomes Pro: a method called by the marketing email setup flow, or by
  the admin panel or console after someone reaches out on the Discord the
  `/app/pro` screen now links to (see *The Pro
  screens* below and *Apple subscriptions* for the dormant purchase machinery
  it replaced). It writes a `Subscription` row exactly like a real Apple
  purchase would — `product_id: "console_grant"`, `status: :active`, a
  far-future `expires_at` — so `pro?` and everything built on it need no
  separate branch for a console grant. `Apple::SubscriptionPlans.find` returns
  `nil` for that product id by design, which is what keeps any screen that
  reads `Subscription#apple_plan` from inventing a price for a grant that
  never had one.
- Everything a Pro account imports is published to a **Pro library** they hold
  on loan. The entitlement lapsing (an old Apple subscription expiring, or a
  console grant's `expires_at` passing) withdraws it; granting it again hands
  it straight back.
- A Pro subscriber imports without limit, and that is a *consequence* of the
  library rather than a rule of its own: the charge lives in `Channel#publish!`
  and `ProChannel` overrides it to nothing, so a subscriber's imports are free
  because of where they land. There is no meter to drain and none of the credit
  machinery runs. One override, no second code path that has to remember to skip
  the meter, and no way for the import service to bill a subscriber by forgetting
  to ask whether they are one.

`User#pro?` is the single entitlement predicate, defined as
`User.beta_pro? || subscriptions.entitling.exists?` — beta access, or active status *and* an expiry still in the
future. The subscription result is memoised per instance and cleared by `reload`, exactly like
`credit_balance`, so a purchase needs a reload before the new answer shows.

#### Beta Pro access

While `BETA_PRO_ENABLED` is `true` (the default), **every existing and new
account is Pro**, on web, iOS and Android. `User.beta_pro?` reads
`config.x.beta_pro`; `User#pro?` checks it before its memoized subscription
predicate. No subscription rows, expiry dates, backfill, or credit ledger grants
are manufactured for beta. Imports use the existing Pro pricing and publication
flow and consume no credits, including for accounts whose balance is zero.
Explicit subscriptions and console grants are unchanged.

Set `BETA_PRO_ENABLED=false` and restart the app/workers to end the offer.
Subscription-based access and the retained signup credit balances then apply
again. As with other Pro access, beta imports live in the Pro library; ending
beta without another entitlement pauses access to that library under the existing
rules. Test configuration defaults beta off to retain coverage of paid, expired,
and metered states; dedicated beta tests enable it explicitly.

Native acquisition now goes Welcome → `/onboarding/beta` → target languages →
video selection → preview. The extra step explains free Pro and unlimited imports
while beta lasts, uses safe areas, and keeps native tabs hidden. After beta ends,
Welcome skips this step and its old URL forwards to language selection. Both
served path configurations and bundled fallbacks include it; native tab roots
are unchanged. The web signup welcome/confirmation email includes the same
explanation while beta is enabled. No new bulk email is sent to existing users.
English, Hebrew and Spanish copy is provided, with normal English fallbacks.
The Pro status page accepts beta access without assuming a subscription row,
and the daily challenge import hint explains that beta imports need no credits.

#### The Pro library (`ProChannel`)

The subscription's second half, and the reason it is a Channel rather than a
flag on `courses`.

`ProChannel < Channel` is a private Channel **the subscriber owns**. What makes
it different from any other private Channel is that ownership does not grant
access:

```ruby
class ProChannel < Channel
  def self.owned_grant(user)
    return nil unless user.pro?
    where(user_id: user.id)
  end
end
```

`Channel.visible_to` is a **union of independent grants** — public, owned,
subscribed, plus whatever `ProChannel` contributes — so each kind of Channel
states its own rule instead of adding a clause to somebody else's `WHERE`. A
lapsed subscriber's rows simply stop being contributed. Every grant is wrapped as
`Channel.where(id: …)` before being OR-ed, because `or` needs structurally
compatible relations and `ProChannel.where(…)` is not compatible with
`Channel.where(…)` on its own.

The entitlement therefore lives in **exactly one place** — `User#pro?`, derived
from the subscription's `expires_at`. There is deliberately no `ChannelSubscription`
mirroring it. An earlier cut had the platform administrator own the Pro library
so access could be withdrawn by deleting such a row; it worked, but it stored the
entitlement twice, and the window in which the two disagreed was either a paying
subscriber locked out or a cancelled one still reading. That design also needed
an hourly sweeper to re-derive the copy, depended on an administrator account
existing, and could not give the administrator Pro at all. Deriving access
removes all four problems.

The rest of the rules:

- `User#publishing_channel` decides where a finished import lands —
  `provision_pro_channel!` for a subscriber, `provision_default_channel!`
  otherwise. `Imports::Settlement.complete!` is the only caller, because the
  choice is a fact about *that import*, not about the account today. Courses
  imported before subscribing stay in the default Channel and are kept forever:
  Pro adds a second home, it never moves the first.
- The Pro library is provisioned **lazily, on the first import made while
  subscribed**, so an account that subscribes and never imports carries no empty
  channel.
- Cancelling deletes nothing. The `ChannelItem`s stay exactly where they are,
  which is what makes reactivation restore the entire library at once instead of
  rebuilding it.
- **Saved vocabulary is outside all of this, by design.** `phrase_token_users`
  belongs to the learner, not to the channel the words were met in, so a lapsed
  subscriber keeps every word they saved and can still take review lessons —
  they just cannot open the courses until they come back.
- `ProChannel#change_visibility!` raises for every actor, administrator
  included: public would publish one person's private imports to the world, and
  shared would let the subscriber hand out access that outlives their
  subscription.
- `ProChannel#readable_by?` requires `actor.pro?` on top of ownership; ownership
  alone never grants access to a paused Pro library.
- `Ability`'s `can :manage, Channel` is scoped `type: nil`. A subscriber owns
  their Pro library, but renaming it, resharing it or inviting people into it is
  not something the subscription buys.
- `courses#destroy` unpublishes from **both** the user's default Channel and
  their Pro library, and `User#owns_publication_of?` (which gates the Delete item
  in the course "..." menu) checks both. An import made while subscribed has to
  stay deletable after the subscription ends.

**`Imports::Paused` is the consequence of the library being revocable**, and the
easiest thing to get wrong. `Imports::Preview` and `Imports::Create` both dedupe
against published courses, and both used to ask only *is it published?* — which,
for your own imports, was the same question as *can you read it?* while a library
was permanent. Once it isn't, pasting a link to your own paused course produced
"Already in your library" and an Open button that 404s, plus a dead Enrollment on
Home. Both now consult `Imports::Paused.for?`, which is deliberately narrow: it
matches only a course in *this user's own* ProChannel. A published course
unreadable for some other reason (somebody else's private Channel) is a separate,
pre-existing case and is left exactly as it was.

That produces a `:paused` state in both services. The Add Video sheet renders it
as an explanation plus a **Reactivate Pro** button rather than a price — meeting
your own paused library is the best moment there is to offer the subscription
back — and `App::ImportRequestsController#redirect_to_result` sends an approved
one to `/app/pro`. Nothing is charged, no request is created, and no second
Enrollment is made. The web preview explains the same state but cannot offer a
way out of it, since the Pro screen is native-only. The bearer API answers `402`
with `status: "paused"`, because the share extension has no such screen to
present. The
Enrollment from the *original* import is deliberately left alone throughout: it
is what puts the course back on Home the moment they resubscribe, and Home and
`started_courses` re-check readability on every render, which is what keeps it off
the screen meanwhile.

#### Apple subscriptions

**This machinery is dormant.** Nothing in the app links to a purchase any
more — the `/app/pro` screen sends people to Discord instead (see *The Pro
screens*) and `User#pro!` is now the only path to the entitlement. Everything
below is kept in place rather than deleted (an explicit choice — see *Pro is
no longer sold* below) so `Apple::VerifyTransaction`, `ActivateSubscription`
and the App Store Server Notifications webhook keep working exactly as
described if a purchase path is ever reintroduced, and so a `Subscription` row
written by a real historical purchase still verifies and renews the same way.

The offers live in `Apple::SubscriptionPlans` — `$10 / month` and `$100 / year`
(`com.ynonp.langlets.pro.monthly` / `.yearly`), which must exist in App Store
Connect as **auto-renewable** products in one subscription group. The "SAVE 17%"
badge and the "$8.33 / mo" equivalent are computed from those prices rather than
written down, so the three numbers cannot drift apart. The price strings are US
display copy shown before the StoreKit sheet opens; the sheet itself always shows
the localized price.

Verification is the machinery the consumable credit packs used to share.
`Apple::SignedPayload` owns the JWS work — Apple's envelope carries its own
certificate chain, so authentication is entirely offline with no key to fetch and
no shared secret — and `Apple::VerifyTransaction` keeps the checks that are about
*us*: right bundle, right `appAccountToken`, not revoked, and a product in the
caller's `catalog:`. `App::AppleSubscriptionsController` passes
`SubscriptionPlans`, and it is now the only caller: the sibling
`App::ApplePurchasesController` that passed `CreditPacks` is gone with the packs.
`catalog:` nonetheless stayed **required** rather than defaulting to the one
remaining catalog — it exists so that an endpoint names the kind of product it
will grant, which is what stopped a $10 consumable being redeemed as a year of
Pro, and a default would quietly extend acceptance to whatever catalog is added
next.

`Apple::ActivateSubscription` writes the verified transaction into
`subscriptions`, keyed on `original_transaction_id` — the identifier Apple keeps
stable for a subscription's whole life, so a renewal updates the row it renews
instead of appending a second entitlement. Ordering is by the transaction's own
`purchaseDate`, not by arrival and not by the expiry it claims: each renewal in a
chain has a later purchase date, while a notification *about* the transaction on
file (EXPIRED, DID_FAIL_TO_RENEW) carries the same one and is applied, which is
what lets an entitlement legitimately end early. Only a genuinely older
transaction is ignored — and even then a revocation still lands, because a refund
is authoritative whenever it arrives. Writing that row is the *only* thing it
does — library access is derived from it, so there is nothing else to keep in
step.

That comparison is a read-check-write, so it runs **under a row lock**
(`apply_locked!`). Apple neither orders nor deduplicates notifications, it retries
them, and the app's restore POST can land at the same moment: without the lock two
payloads both read the same `purchased_at`, both conclude they are current, and
whichever writes *last* wins — an old EXPIRED overwriting a fresh DID_RENEW, and
the subscriber silently losing Pro until the next notification happens to arrive.
`with_lock` reloads inside the transaction so the comparison reads committed
state. `ActivateSubscriptionConcurrencyTest` is a real two-thread test for it; it
fails most runs with the lock removed. A first purchase has no row to lock, and
the unique index on `original_transaction_id` arbitrates that race instead, with
the `RecordNotUnique` rescue re-applying against whichever write won.

A transaction with no `expiresDate` at all lands as `expired`, not `active`. It
could never have granted Pro either way — `entitling` compares
`expires_at >= now` and NULL never matches — but since keeping `status` honest is
now that column's only job, a row reading "active" while entitling nothing would
be a lie told to whoever reads the table next.

**`POST /apple/notifications` is what keeps Pro true after the first billing
period.** StoreKit tells us about the original purchase and nothing else; every
renewal, cancellation, billing failure, refund and expiry afterwards arrives as
an App Store Server Notification V2. Public and unauthenticated — the JWS
carries its own proof — and it always answers
2xx for a notification it understood, because Apple retries any other status for
days and no retry can turn a notification for an unknown subscription into one we
can attribute (the `appAccountToken` is a one-way HMAC, so a notification
identifies a subscription, not an account). Configure the Production and Sandbox
URLs in App Store Connect under App Information → App Store Server Notifications.

`ExpireSubscriptionsJob` runs daily and is deliberately **not** load-bearing.
`Subscription.entitling` reads `expires_at`, so an unrenewed subscription stops
entitling Pro the moment it lapses whether or not the job has run and whether or
not Apple's notification arrived — imports go back to costing credits and
`ProChannel` stops contributing its grant on the very next request. The job only
keeps `status` honest for support and reporting. That a dropped notification
costs accuracy in a column rather than an entitlement somebody keeps for free is
precisely what the derived design bought.

#### Pro is no longer sold

There used to be a paywall here: `/app/pro` showed plan cards with prices
("$10 / month" / "$100 / year", a "SAVE 17%" badge), a `pro_plan_controller`
that carried the chosen product id onto a purchase button, and a "Restore
purchases" action wired to the `bridge--apple-purchase` Stimulus controller and
StoreKit. All of that UI is gone: `/app/pro` now explains that Pro is free to
ask for and links out to the Langlets Discord
(`App::ProController::DISCORD_INVITE_URL`) so someone can introduce themselves
and get it granted through the admin panel or console (`User#pro!`, see *Langlets Pro* above). The
`pro_plan_controller` Stimulus controller was deleted outright — it existed
only for the plan cards. `bridge--apple-purchase` (the JS controller and the
native Swift/Kotlin bridge component behind it) was deliberately **left in
place but disconnected**, along with the whole Apple verification/webhook
stack described in *Apple subscriptions* above, rather than removed with the
purchase UI.

`can_view_pro_screen?` (`ApplicationController`, renamed from
`can_purchase_pro?`) is the gate: it used to be `native_app? && !android_app?`,
because only iOS could drive StoreKit. Now that the screen has nothing to
transact — just a link — it is plain `native_app?`, so both native shells show
it; a browser is still redirected away, since every Pro CTA in the app is
written for the native shell and the web equivalents keep their own
`out_of_credits_web_hint` copy instead of linking here.

#### The Pro screens

`/app/pro` and `/app/pro/success` are one full-screen native modal sharing a
stack, so `#show` redirecting an already-entitled user to `#success` stays
inside the sheet the user opened. `modal_style: full` rather than `medium`
survives from the paywall days but still earns its keep: the Discord
explanation, the CTA and the fine print need to be visible without scrolling on
the smallest supported iPhone. The confirmation redirects a visitor with no
entitlement back to the offer, so neither screen can assert something the
database disagrees with. `/app/pro/success` also drops the price receipt it
used to show (`%{plan} plan · %{price} · renews %{renews_on}`) — there is no
price to name any more — and only shows the "Manage or cancel anytime in
Settings" line when `@subscription.apple_plan` is present, i.e. for a genuine
historical Apple purchase; a console grant has nothing in App Store Settings to
point at.

Home renders `app/home/_pro_card` directly under the header. It has two states
and a third in which it renders nothing:

- **Out of credits, no subscription** (`!current_user.credits?`) — the upsell.
  Headline "Upgrade to Pro to import more content", one line saying the free
  imports are spent, and a filled accent pill reading "Upgrade to Pro". The
  whole card is the link to `app_pro_path`; the pill is a `<span>`, since a
  button inside an anchor is invalid and unreadable to VoiceOver.
- **Subscribed** — a plain "Langlets Pro · ACTIVE" statement, never hidden. A
  subscription the app stops mentioning is one people forget they are paying
  for, and then dispute.
- **Free, with credits left** — nothing. The upsell used to render for every
  free account behind a "used N of 3 free imports" meter, which put a full
  progress bar and a nag above everything else on Home for any account holding a
  balance (a tester with 900 credits saw a maxed-out bar). `credits?` — the same
  question the import path asks before accepting a paste — is what gates the
  card now, so it appears exactly when the next import would be refused, and the
  free-import count it used to display is gone from Home entirely.

Its strings are keyed `app.home.pro_card.*`, matching the partial that looks
them up lazily. They sat under `app.home.index.*` for a while, which resolved to
nothing and rendered Rails' humanised key names — the card literally read
"Title" / "Free Used" on device.

Add Video reflects the entitlement on both platforms — Pro is granted to the
*account*, not a device, so the browser honours it too. `pro` suppresses
the insufficient-balance state, the price line reads "Included with Pro", the
approve label comes from `AppHelper#app_approve_label` (shared by both previews so
the two surfaces cannot describe one charge differently), and the web sidebar
replaces its balance block with "Langlets Pro — unlimited" rather than quoting a
meter that no longer runs. (That sidebar also held a "Buy More" PayPal form; it
is gone for everyone, not only for subscribers.)

The native Profile page carries the same entitlement as a plain status card
(`profile.account.*`), gated behind `native_app?` since the Pro screen it links
to is native-only — the web profile page never renders it. A free account shows
the "Free" pill and a full-width "Upgrade to Pro for unlimited imports" button
linking to `app_pro_path`; a Pro account shows the "Pro" pill and a one-line
description instead of the button. It reads `current_user.pro?` directly
rather than duplicating Home's `credits?` gating, since unlike the Home
upsell — which appears only once the free tier is actually exhausted — this
card's job is to state the account's plan whenever the user goes looking for
it, not to nag.

`import_requests` carries no billing columns at all. `charged`, `refunded` and
`pro_covered` were all removed: the first two mirrored a ledger that now keys on
the publication rather than on the request, and the third existed only so
`Imports::Settlement#enroll!` could tell a subscriber's own import from a
`:joined` rider who had paid nothing. Riders pay now, so every `ImportRequest`
settles as `imported` and the question no longer arises.

#### **Enrollment** (`enrollments`)
- **Purpose**: "this course is on my Home". Unique on `(user_id, course_id)`.
- **Why it exists**: enrollment could not be inferred. A created course is `courses.user_id`, a started course is implied by `lesson_users` — but the Library's "+ Learn this" adds a course to Home *before* any lesson is completed, so it needs a record of its own.
- `source`: `imported` (this user asked for this course, and it was published into their own channel), `library` (added from the catalog with "+ Learn this", which enrolls without publishing and is free), `playlist`. Every `ImportRequest` now settles as `imported`: there is no free rider to tell apart, because riding along on somebody else's run still ends in a publication of your own.
- `last_practiced_at` is Home's canonical "started" signal: "Keep it going" only includes enrollments where it is non-null, ordered newest first. Resetting a completed course to "not started" deletes the Enrollment altogether, removing it from every Home section while leaving Channel publication—and therefore Library availability—untouched. Starting a lesson again recreates the Enrollment through `LessonUser`'s completion callback.

### Daily challenges and personalized video suggestions

**Production delivery paused (2026-10-17):** content selection is under review.
Production sets `config.x.daily_langlets_delivery_enabled = false`.
`DailyChallenge.delivery_enabled?` gates the recurring scheduler and direct
`notify!` calls. The delivery job also checks it before daily email/push, so
already queued daily notifications are suppressed and marked attempted rather
than replayed later. The scheduler does not prepare new recommendations while
paused. Existing daily pages remain accessible; opening the daily page may still
prepare a recommendation. User delivery preferences and other notification kinds
are unchanged. Re-enable explicitly in production configuration when ready.


`/daily_challenge` is an authenticated page shared by web and native. It is
accessible from web navigation and existing notification links. The native Home
tab omits the Daily Langlets card. First use
selects one or more target languages, email/push preference, a local reminder
time, and an IANA timezone. The `challenge-timezone` Stimulus controller selects
the browser/device timezone when available, and the form lets the user correct
it. The reminder controls stay within the page width on narrow native screens.
Pending quest times shown on the page use the challenge's selected timezone,
matching the local time used to schedule delivery. The existing account-wide
notification preference controls external delivery; an empty channel choice
still leaves in-app notification history. Push is
currently iOS APNs only. Target languages are separate from interface language.
Native guests choose these values at `/onboarding/language`; an
ApplicationController hook consumes session choices once after authentication.

`StarterChallenge.enroll!` locks the user, validates all inputs, and creates one
enrollment, its language joins and five `DailyChallenge` rows atomically. It
stores `first_challenge_on` as the **next date in the selected timezone**. Day
one unlocks at the chosen local time on that date; days two through five follow
on consecutive local dates at that time. Local calendar scheduling preserves the
chosen hour through daylight saving changes. Changing settings reschedules
unnotified quests without restarting dates or erasing completion. Existing
accounts can opt in; there is no backfill without language/time selection.

The page initially says when the first quest will arrive. It then shows **one
current-day quest**: song import, four saved words, short-story import, TikTok
import, or watching/skimming a langlet via Skip lesson. It never lists future or
past quest cards. Users mark the current quest complete with “I did it”; this is
self-reported. Completion is scoped to the account and current local day and is
idempotent. Signup credits remain six; enrollment grants none.

`SendDailyChallengesJob` runs every five minutes in production and is queued on
enrollment. Each quest tracks availability, notification, completion and a
skipped stale reminder. Row locks and unique indexes prevent duplicate creation.
After downtime, missed previous-day quest reminders are skipped; the worker sends
only today's due quest. It also requeues created but unsent notifications, and
`DeliverNotificationJob` locks the notification to avoid concurrent sends.
`sent_at` means delivery was attempted; a crash after an external send and before
that stamp can still cause a retry. Delivery suppresses a queued quest or
practice reminder once its local date has passed, recording an attempt so it
will not be retried forever.

Starting the **next local date after quest five**, the same `DailyChallenge`
model continues with days 6, 7, and onwards. These challenges ask the learner to
import a related video selected by Gemini. The first five quests keep their
existing curated song/story/TikTok lists and vocabulary/skimming tasks.

`SendDailyChallengesJob` scans the indexed `starter_challenges.next_practice_at`
up to thirty minutes ahead. `DailyChallenge.ensure_personalized_today!` locks the
enrollment, creates only the current local day's challenge with its scheduled
`available_at` and learning language, then advances that pointer to tomorrow. The
existing unique `(starter_challenge_id, day)` index prevents duplicates. Opening
`/daily_challenge` after day five also ensures today's row exists; background
preparation begins only within the same thirty-minute window. Preparation after
midnight or an outage can finish later than the chosen time. Missed dates are
not backfilled. Learning languages rotate, preferring selected languages with
practising saved words. Reminder setting changes reschedule unnotified challenges
without restarting the starter dates or removing completion history.

`PrepareDailyChallengeRecommendationJob` calls `DailyVideoRecommendation`, which
backs the user-facing **Daily Langlets** experience: “A daily video we hope you’ll
like.” Navigation, page headers, onboarding, waiting states, and notifications
use this welcoming daily-pick wording in English, Hebrew, and Spanish. The first
five starter activities and later personalized recommendations keep their existing
schedule and import flow; internal `daily_challenge` names and routes remain stable.
The service
sends bounded learning context through `PipelineClient.recommend_video` to the
HMAC-authenticated pipeline endpoint `POST /recommend-video`. The pipeline uses
its existing `GOOGLE_GENERATIVE_AI_API_KEY` and Gemini's `google_search` tool.
The model receives up to eight recent ready imports (titles/URLs), forty recent
saved vocabulary words with translations and original sentences, up to eight
recent completed lessons with course/lesson titles, source URLs and up to five
source sentences each, and thirty previous challenge suggestions. Completed
lessons are selected from this user's `LessonUser` records in the target language;
sentences come from activities in the completed lesson, not unrelated portions of
its video. Course-less vocabulary review lessons are not included. No email or
account ID is included, and the recommendation endpoint does not log prompts or
model outputs. Source sentences are bounded to 500 Unicode code points.

Recommendation context preserves `learning_language_code` and
`learning_language_native_name`. The `ar-JO` row is explicitly described as
**Palestinian spoken Arabic (Levantine)** for discovery; database/import language
identifiers remain unchanged. Gemini must preserve the requested dialect, include
it in discovery searches, and reject MSA/formal narration or other Arabic dialects
for Palestinian learners. Uncertain dialect evidence should produce no suggestion.

Saved vocabulary and its original sentences are the strongest signal for learning
goals, dialect, register and level. Saved words are not assumed to be mastered or
to imply topic preferences. Completed lessons provide strong engagement, topic and
sentence-complexity evidence. Imports alone are weak interest signals: inspecting a
previous daily suggestion does not establish enjoyment or mastery. Recommendation
history is used for avoiding repetition, not as positive taste evidence.
If there are no saved words in the selected language, Rails samples up to forty
unique source words from twenty random transcript phrases belonging to the
learner's eight recent ready imports in that language. `vocabulary_source`
distinguishes `saved_words` from this `imported_transcript` fallback; translations
are empty in the fallback, and no words are invented when neither source exists.
Discovery requires all spoken/sung content to be in the learning language;
bilingual lessons and English explanations are excluded. Dialect, language purity
and level remain search/model judgments, not an automatic candidate transcript audit.

Daily Langlets proposes a content-type rotation across the selected languages:
dialogue → song → story → culture → dialogue. The latest prepared card's actual
type determines the next preference; legacy cards use a local-day-based rotation.
Rails sends `variety_is_optional: true`: dialect, vocabulary, completed-lesson
relevance and level outrank category/creator variety. Gemini may select a different
valid category or a familiar creator when it fits the learner better. It must
report the actual category in its natural-text `Content type:` line. The latest
channel and ten recent titles/types/channels remain variety context. The pipeline
retains strict requested-type behavior for older clients without the optional flag;
deploy the pipeline before Rails so the new context is retained.

Rails performs availability/duration preflight and requires a provider-reported
channel but does not reject a familiar creator. The job persists the actual
`channel` and `content_type` in `recommended_video`; no schema migration is needed.
For legacy cards without a channel, Rails resolves the latest author using the
provider metadata lookup and caches it for seven days. Lookup or validation
failures follow the existing three-attempt preparation retry policy.
Text limits count Unicode code points on both Rails and the pipeline (200 for
import titles, 100 for vocabulary fields), so titles containing emoji do not
fail validation because JavaScript represents an emoji with two UTF-16 units.

`pipeline/src/videoRecommendation.ts` defaults to `gemini-3.8-flash`, configurable
with `DAILY_RECOMMENDATION_MODEL` on the pipeline host. Live testing found that
forcing JSON output could omit grounding metadata, so discovery requests use
natural text. The pipeline requires a completed response with search queries and
verifies the returned YouTube link against its grounding sources. Google citation
redirects are resolved with bounded HEAD requests only to the known Google
redirect endpoint, without following arbitrary targets. Uncited/model-invented
links, non-HTTPS/non-YouTube URLs and recent suggestions are rejected. Rails
additionally rejects any of the learner's imported video IDs. The prompt asks for
related themes, clear speech, and preferably 2–8 minutes within the existing
25-minute import limit; learners without history get a beginner suggestion.
Google's returned search suggestions remain persisted with the source card;
the Daily Langlets page does not render the search panel.

The recommendation service calls the existing `Imports::VideoPreflight` to check
availability and known duration, and persists the source URL, title and thumbnail
in `daily_challenges.recommended_video`. Before exposing the card or notifying,
`PrepareDailyChallengeRecommendationJob` imports that video under `User::ADMIN_EMAIL`
with the known target language and the learner's native translation language.
It uses the existing `guest_started` preparation mode: shared Course and pipeline
data are built without enrolling either account, publishing into their channels,
charging credits, or sending the admin a course-ready notification. The source
ImportRequest ID is persisted in the card as `source_import_request_id`. The
card becomes ready only once that request, published Course, and translation
are all ready. The ready source appears as a full-width thumbnail with an Import button.
Personalized cards persist provider-reported `duration_seconds` from the existing
availability preflight and display a localized video-length label with an LTR
minutes:seconds value beside the descriptions. Missing duration (including older
and curated cards) omits this line; rendering never fetches provider metadata.
Beneath Import, the card shows a short explanation of the specific video and why
it is worth watching, first in the target language and then in the account's
native language (one paragraph if they match). Each paragraph has its own `lang`
and `dir`, and ERB escapes the content. Rails requests `description_languages`
for the target language plus all three supported native languages, so changing
native-language preferences can use an already prepared translation. Gemini
produces matching, evidence-based descriptions during the existing grounded
search; the pipeline parses plain `Description [CODE]: TEXT` lines and Rails
persists the bounded (1000-character) strings in `recommended_video.descriptions`.
No extra model call or schema migration is needed. Missing, malformed or overlong
translations use title-based practice copy from
`config/daily_langlet_descriptions.yml`, also used by curated starter cards and
older recommendations. This content catalog includes target languages outside
Rails' interface locales. Deploy the pipeline to enable video-specific descriptions;
Rails remains compatible with older pipeline responses.
Curated starter video cards also span the available width. The page has a short
Daily Langlets heading and tagline, with reminder preferences collapsed behind
a small settings control. Day counters, completion controls, explanatory footers,
credit copy, and the Google Search panel are omitted from video cards. The Hebrew
tagline reads “סרטון יומי מומלץ עבורכם”. The Import button uses the shared green
`bg-app-accent` / `text-app-on-accent` tokens and directly posts the source URL to
`App::ImportRequestsController#create`, with the account-scoped challenge ID,
without an intermediate preview screen. Its `import-submit` Stimulus controller
immediately disables the button and shows a spinner with localized “Importing…”
copy on form submission, blocking repeated submissions while the native POST
and redirect finish. Window `pageshow` and Turbo cache events reset the button
when returning to the page. The form retains `data-turbo=false` and works as an
ordinary POST without JavaScript. Starter
vocabulary/skimming activities retain their instructions and library links.
The existing import service retains ordinary availability/duration checks,
language detection, pricing, deduplication, pipeline reuse and publication.
For a matching, unlocked personalized card owned by the importing account,
`Imports::Create` reuses stored metadata without external oEmbed or duration
requests only when its admin-owned, guest-started source import is ready,
the URL and source language match, and the course is published with the requested
translation ready. This avoids repeating synchronous provider checks on the
Import click. The service validates the card itself; request parameters cannot
supply trusted metadata or bypass checks. Missing or inconsistent source records,
unprepared cards and changed translation languages use the ordinary preflight.
The known source language still skips detection for matching unlocked cards.
The prepared course is adopted into the learner's channel and opened immediately,
with ordinary pricing. A missing translation after an interface-language change,
or an older unprepared card, uses the existing account-scoped import status page,
which polls and opens the course when ready; it does not send the learner to the
web pending gallery. Ordinary Add Video imports keep their existing redirect.
The account-scoped completion endpoint remains available for compatibility, but
Daily Langlets no longer presents a manual completion action.

Recommendation state progresses pending → searching → importing → ready (or failed).
The scheduler and daily page requeue importing cards to check course readiness
without rerunning Gemini or starting another import. Failed or canceled source
imports leave the card unavailable and send no daily notification.
A row-locked ten-minute search/preparation lease prevents duplicate work and lets abandoned jobs resume. Search
or preflight exceptions retry up to three attempts; unfinished records are
requeued by the scheduler, recovering a lost enqueue. Stale challenges are skipped.
Search and provider calls happen outside database locks. Missing pipeline configuration/Google credentials or
failed searches leave a concise waiting/unavailable message; they do not generate
an empty reminder or random fallback suggestion.

Notifications remain the existing `daily_challenge` kind. Days 1–5 retain
`/daily_challenge#day-N`; personalized days use exactly `/daily_challenge`. A ready recommendation sends at or after the
chosen local time, with a bounded title and localized English/Hebrew/Spanish
copy inviting the learner to import that video. Row locks prevent duplicate
notifications and the delivery job suppresses stale local dates. No new native
build is required. iOS/Android tab URLs and served/bundled path configurations
remain unchanged.

The separate daily practice reminder scheduler is retired. Historical
`DailyPracticeReminder` rows and notification enum value 4 remain readable for
compatibility, but no new rows are created and queued legacy practice reminders
are suppressed. Old `/daily_practice?language_code=…` links redirect to
`/daily_challenge`, so earlier messages still reach a useful page.

`config/starter_challenge_videos.yml` contains source candidates by language
and song/story/TikTok. Cards open the normal import preview. Research provenance
and validation limits are in [starter challenge catalog](starter-challenge-catalog.md).

Tests cover local day boundaries, daylight saving changes, setting updates,
missed scheduler runs, delivery preferences, notification copy, concurrent
workers, lesson routing, access control, and native configuration parity.

### Notifications

Everything the app tells a user goes through one subsystem. Before it, "your
course is ready" existed twice — a mailer view and an APNs payload builder that
each wrote the same sentence — and nothing recorded that the user had been told,
so there was no list to show and nothing to mark read.

**`Notifications.deliver(user:, kind:, **context)` is the only entry point.**
Callers must not reach past it into `Notification`, `DeliverNotificationJob` or
`Push::Notifier` — those are how it works, not what it does.

The order matters: **record first, deliver second.**

1. `Notifications::Content.build` says what the notification is *about* — where
   it points (`url`) and the values its sentence is built from (`data`). It does
   not word it. An unknown kind raises `Content::UnknownKind` rather than
   producing an empty notification.
2. A `Notification` row is created from that: `kind`, `url`, and a `data` JSONB
   holding the interpolation values (`video_title`, `count`) alongside anything a
   client needs (`course_slug` for the iOS deep link). **No copy is stored.**
3. `DeliverNotificationJob` sends it over the channels the user asked for. The
   job means a delivery failure cannot fail the thing that caused it — both
   callers are operations that have already succeeded.

Supported kinds: `course_ready`, `course_failed`, `pro_activated`, `daily_challenge`
(and historical `daily_practice`). Treat the
enum values as **append-only**: renaming or repurposing one silently rewords
every historical row that carries it.

**Copy is a template, not a column.** `Notification#title` / `#body` render
`notifications.kinds.<kind>.*` from the locale files against `data`, at the
moment someone reads it. Two things follow, and they are the point: a wording
edit reaches notifications that have **already been sent**, and the list renders
in the reader's language. Pluralization is i18n's (`count`), not
`String#pluralize`, so languages whose plural rules are not "add an s" — Hebrew,
Arabic — can be right.

What is *not* re-derived is the values. `"Despacito"` and `2` are snapshots
copied onto the row, which is what lets a notification still read correctly
after the course it is about has been deleted. The rule that keeps that true:
**`data` holds values, never ids.** A `course_id` there would put the copy back
at the mercy of the course existing. The `course_ready` lesson count is read
from persisted lesson rows when that snapshot is created; it deliberately does
not use the Course instance's association cache, which the build pipeline may
have populated before lessons existed.

The cost is that a template and the rows that feed it are a contract. Adding an
interpolation to a template that older rows have no value for makes them
unrenderable; `Notification#render` catches that (and a kind whose entry was
renamed away), logs it, and degrades that one row to
`notifications.unavailable` so a single bad template cannot cost the reader the
other ninety-nine rows on the page.

**Locale.** The `/notifications` page renders in the active request language:
the native-language preference in the app or the subdomain on the web. The
persisted native preference is not yet passed to notification delivery. The
mailer and the APNs payload render inside
`DeliverNotificationJob`, which has no request, so they get
`I18n.default_locale` — English. `#title(locale:)` / `#body(locale:)` take the
locale explicitly, so giving those two the recipient's own language is a matter
of persisting a user locale and passing it here; nothing else has to move.
`sent_at` means delivery was *attempted*, and makes the job idempotent — a retry
must not mail or push twice. It is stamped even when a channel failed and even
when there was nothing to deliver to (a push-only user with no device), because
a user who receives neither still has the notification on `/notifications`; that
is exactly what makes turning a channel off safe to offer. Email and push are
isolated from each other: a dead mail server must not cost the user their push.

Failed-course copy is deliberately generic on every user-facing surface: it
says the import failed and that the team is looking into it, without exposing
or storing the pipeline error on the Notification. `Imports::Settlement.fail!`
separately enqueues `ImportFailureMailer`, which sends the persisted failure
reason and request context only to `ynon@hey.com`. This diagnostic is independent
of the requester's notification preferences and keeps import escalation policy
out of the generic notification delivery job.

`read_at` is independent. `Notification.mark_all_read!` is one UPDATE, not a
load-and-save loop, because it runs on every app launch.

**Delivery preference.** `users.preferences["notification_delivery"]` is the
**list** of channels that are on — any of `email` and `push`, defaulting to
push only (email is off), chosen with a checkbox each on the Profile page. A
list rather than an enum because the channels are independent: it says
everything a `both` option did and adds the empty list, meaning the notification
is recorded and delivered nowhere. Unset (anything not a list) reads as the
default; `[]` is a real choice and survives the round trip, which is why the
form carries a hidden blank — an all-unchecked form otherwise submits nothing
under that name.
`User#notification_delivery=` intersects with the known channels, so what is
stored is always canonical and never holds a channel the job can't read.

It governs this subsystem **only** — Devise confirmations and password resets,
and Channel invitations, are answers to something the user just did, and
silently dropping them would break the flow that asked for them.

**The list.** `/notifications` (`NotificationsController`) is one controller and
one view for web and the native shell; only the layout differs, picked the way
the Profile page picks it, so the read/unread rules cannot drift between
clients. It is reached from the profile menu on both clients, which also carries
an unread count badge (`ApplicationController#unread_notifications_count`).
Unread rows are marked **NEW** and carry an X that marks that one read over Turbo
Stream; "Mark all as read" does the lot. Nothing is ever deleted from the list —
it is the record of what the app has told this user.

`index` snapshots which rows were unread **before** rendering (`@unread_ids`),
which matters because of the next paragraph.

**"Entering the app" means you read everything.** The native app layout mounts
`notifications-reader`, which POSTs `read_all` on connect and again whenever the
page becomes visible — iOS has two ways in, a cold launch (a page load) and a
return from background (no page load). That is what zeroes the app icon badge
count. Because the list snapshots unread state before that report lands, a user
who opened the app *to look at what is new* still sees it.

`import_requests.notified_at` was the old push idempotency stamp, sent straight
from the request. It has been dropped: the Notification row is what makes
delivery happen once now, and the column was a second copy of a fact that moved.

### Workflow Management

#### **ImportRequest** (`import_requests`) — the Queue

A user's request to turn a video into a course. There are three distinct things in the import flow and it's worth being precise about which is which:

| | Scope | Keyed on |
|---|---|---|
| `CreateSongProgress` | the **shared neutral pipeline cache** — no `user_id` | `(youtubeurl, clip_language)` |
| `Course` | the **shared output** — one per video+L1 | `(youtube_video_id, language_id)` |
| `ImportRequest` | the **per-user intent** | `(user_id, youtube_video_id, clip_language, translation_language)` while active |

> **One `CreateSongProgress` → many language-keyed translations and `ImportRequest`s → one shared
> `Course`.**

Two users importing the same video deliberately share one pipeline and one course; the AI work happens once. That's why per-user state (status, credit linkage, retry) can't live on either of the shared records — and why being told about it is per-user too: a `Notification` belongs to the requester, not to the course.

- An `:adopted` request is created directly as `ready` rather than passing through `queued`: there is nothing to wait for, and an active row would sit under `idx_import_requests_active_dedupe` for a course that is already finished.
- `idx_import_requests_active_dedupe` is a **partial** unique index over active (queued/importing) rows, so a double-tapped Import button is a database impossibility. While the language is unknown, `idx_import_requests_detecting_dedupe` separately enforces one detecting row per user, video, and translation language; an ordinary nullable unique key would allow duplicates because PostgreSQL treats NULLs as distinct. Failed imports remain visible and removable, but the Queue does not offer a user retry: an accessible info tooltip explains that the human team is reviewing the automatic import and that the user will be notified when it finishes.
- `clip_language` and `translation_language` must differ. Before validation, the import services apply the supported same-language defaults (English → Hebrew, Hebrew → English, Spanish → English); `Imports::Create` rejects any remaining equal pair before charging, and the `ImportRequest` model enforces the invariant for console and other direct writes as well.
- `progress_percent` is **written forward** by `CreateSongProgress#sync_import_requests_progress`, never computed on read — `data` is a multi-megabyte jsonb blob and the Queue polls.

**`ImportRequest#retry!`** is the operator's way back from a failed import — available in the admin panel and console, never called automatically, and not exposed in the learner Queue. It raises `ImportRequest::NotRetryable` unless the request is `failed`, still has its course and `CreateSongProgress`, and isn't shadowed by another active request for the same tuple (which `idx_import_requests_active_dedupe` would reject anyway). It then, in one transaction:

| Move | Why it can't be skipped |
|---|---|
| status → `queued` | `CreateCourseJob#start_imports!` and `Imports::Finalizer#pending_requests` only see **active** rows: the pipeline would run for nobody. |
| `created_at` → now | `Imports::Finalizer` fails a request whose record holds an error newer than it. A resumed run clears an error only for a step it actually re-runs, so the **previous** run's entry outlives the retry and re-fails it in seconds. `since:` already exists to discount an older run's failures; the alternative — deleting entries from `data["errors"]` — edits a record shared with every other import of that video. |
| course → `pending` | `Course#process` only claims a pending course, so `CreateCourseJob` would log "already processing" and return. |
| new `ImportRequestTimeoutJob` | `schedule_timeout` is an `after_create_commit`, so a retry would otherwise have **no deadline at all**. |

Which run it starts mirrors `Imports::Create`: a **published** course keeps its status and gets an `AddCourseTranslationJob` for the failed language only (unpublishing a live course over one translation would break it for everyone); an unpublished one gets `CreateCourseJob`. If another **active** request already covers this course, no job is enqueued at all — the retry rides along on that run, exactly as `Imports::Create#join!` does, rather than putting two sets of callbacks on one blob.

Credits do not enter into it: the failure took nothing, a retry is us fixing our own import rather than a second sale, and however many times an operator restarts it the user buys the course once — the ledger key is the `(channel, course)` pair.

**`ImportRequest#destroy_with_artifacts!`** is the destructive operator tool
for permanently removing a non-active request together with its exclusive
Course, media, and `CreateSongProgress`. The entire cleanup is transactional
and raises `ImportRequest::ArtifactsNotDestroyable` without deleting anything
when the request is queued/importing, another ImportRequest references its
Course or progress, another Course references its progress, or a lesson outside
the Course references one of its media. Ordinary Queue deletion does not call
this method: shared artifacts remain the normal case, and ready/failed Queue
deletion removes only the per-user request.

**`Course#regenerate!`** is the destructive operator tool for rebuilding an old
course with the current pipeline. It empties the matching
`CreateSongProgress.data`, deletes the old medium (and therefore its phrases,
tokens, lessons, and activities), deletes the old course, and creates a fresh
course shell with the same identity fields. Existing import-history rows are
moved to the replacement shell.

It regenerates **every language the course was built in**, not just one: one
`ImportRequest` per `course_translations` row (reusing an existing request for
that owner/course/language where one already exists, the same way the
single-language version used to), each forced to `failed` and passed through
`ImportRequest#retry!` in `course_translations` order. Only the first actually
starts a run — `ImportRequest#covered_by_sibling?` finds the rest already
covered by that active sibling on the still-unpublished course and leaves them
`queued` — and `Imports::Finalizer#request_missing_languages!` picks the
remaining languages up as outstanding once the first one publishes, exactly
the mechanism an ordinary multi-language import uses. The method returns the
first (primary) request — the one that actually enqueued `CreateCourseJob`.

#### **Imports::Create** (`app/services/imports/create.rb`)
The single import service for the Add sheet, the share extension and the API. It decides **what has to happen** and deliberately does not decide what it costs — `Channel#publish!` charges for the publication every path ends in (see *What a credit buys*). Order is deliberate: **the video is checked before anything is committed**, so a private or deleted video costs nothing and leaves nothing behind (`Youtube::Oembed` doubles as the availability check). Both the interactive Add sheet and the share-extension API omit `clip_language`; they use a published course's known source language when available and the provisional background-detection path otherwise. `Imports::Preview` uses the same lookup, so its cost and library state match creation. Six outcomes:
- `:created` — queued the pipeline (or, with no source language, a detecting request and `DetectImportLanguageJob`). Charged when it publishes.
- `:adopted` — **somebody else already built it**. There is no pipeline to run, so the course is published into this user's channel on the spot and charged there; the request is written straight to `ready`. This is the case the old `:deduped` handled for free, and getting it free was the inconsistency this design removes.
- `:deduped` — already in **this user's own** channel and ready. Nothing to publish, so nothing to charge; enrolls if the enrollment had been removed.
- `:joined` — **someone else is importing it right now**; rides along on their course rather than starting a rival one. Without this, both users create a pending course and whichever publishes second violates `idx_courses_published_video_pair`. Sharing the run is not a discount — the rider's own publication is charged when the run lands.
- `:already_queued` — this user already asked; one publication, one charge. Checked inside the published-course branch as well, so a course that publishes while their request is in flight cannot be sold to them twice.
- `:paused` — theirs, in a Pro library the subscription no longer lends back. Nothing charged, nothing enrolled.

Jobs are normally enqueued **inside** their transactions — Solid Queue is
Postgres-backed, so each job row commits atomically with the state it acts on.
`DetectImportLanguageJob` is the exception: the queue schema uses a separate
database connection, so this fast job explicitly waits for the import transaction
to commit before it can load the provisional request.

Successful Add Video submissions redirect to `/gallery?imports=pending`, where
a new video's provisional request is immediately visible as “Detecting language…”. A video with a
published source language may be adopted immediately or queue only a missing translation. The public homepage flow
uses `/try` as its single review/approval screen. For a signed-in user, **Create this Langlet** posts
the canonical URL directly to `App::ImportRequestsController#create`; it does not route through the
authenticated Add Video preview and ask for a second approval. For a guest, the same decision starts
the existing admin-owned evaluation placeholder and authentication flow, which claims the import for
the new or returning account. Thus homepage creation takes two user actions (submit the URL, then
approve the `/try` preview), while the Create tab retains its own preview-and-approve flow.

Users are **not** enrolled at import time: the course is `pending` and has no lessons, so Home would show something unopenable. `Imports::Finalizer` enrolls everyone attached once it publishes.

#### Course-ready notifications

Once `Imports::Finalizer` publishes a course, it marks every attached
`ImportRequest` ready, enrolls that request's user, and — through
`Imports::Settlement.complete!` — records one `course_ready` Notification per
request. Delivery is deliberately outside the course-building transaction: an
APNs outage or a bouncing mailbox must not turn a successfully built course into
a failed import. See *Notifications* below for how the row becomes an email
and/or a push.

`complete!` locks the `ImportRequest` row before writing `ready` to it, and
only notifies if *that* write is the one that actually flips the status
(`saved_change_to_status?`). This is what makes "one notification per request"
true even though the pipeline's concurrent callbacks can enqueue more than one
`FinalizeImportsJob` for the same completed run (see *Course-ready
notifications* above and `PipelineCallbacksController#finalize_later`): the
loser of the row lock finds the request already `ready` and its own write is a
no-op, so it skips the notify step. `publish!` and `enroll!` stay unguarded
inside the same lock — they were already safe to repeat — so `Imports::Create
#adopt!`, which writes `ready` itself before calling `complete!`, still gets
its publish/enroll done; it just never reaches the notify step, because it
always calls with `notify: false`.

`Imports::Settlement.fail!` is the mirror image and the single place a
`course_failed` notification comes from, which is why every failure path — the
finalizer, `ImportRequestTimeoutJob`, `CreateCourseJob`,
`AddCourseTranslationJob`, `DetectImportLanguageJob` — routes through it. It
notifies the user who **asked**, not the course's creator: on a joined import
those are different people and only one of them is waiting. Re-failing an
already-failed request is silent, so the finalizer and the timeout job racing
cannot notify twice.

The same first failure also enqueues the admin-only `ImportFailureMailer` with
the technical reason, requester, source URL, and import/course identifiers.
That operational email is deliberately initiated here rather than by
`Notifications::Deliver` or `DeliverNotificationJob`: the notification system
only delivers the generic user message and has no failed-import policy.

The iOS app registers APNs tokens through the `push` Hotwire Native bridge and `App::DeviceTokensController`; tokens are owned by a user and an installation token can move to the currently signed-in account. APNs sandbox and production tokens are stored separately by environment. Apple responses that identify dead tokens invalidate the row without deleting its diagnostic history, while transient failures leave it active.

The native Profile page exposes the installation's real iOS notification state
through the `notification-preference` bridge. Before permission is granted it
shows an **Enable Notifications** action; after permission is denied it instead
shows an **Open Settings** action that opens the app's iOS Settings page; and
after permission is granted it shows a switch. The action and switch are
mutually exclusive. Turning the switch off removes that installation's token from the
signed-in account and stores a local opt-out so ordinary page loads do not
silently register it again. Turning it back on re-registers the token. If iOS
permission was denied, enabling opens the app's system Settings because iOS
will not present its authorization prompt a second time.

`Push::Notifier` puts the published course slug in the APNs custom payload
(`course_slug`, alongside `url` and `notification_id`). Notification taps are handled on both iOS paths: `UNUserNotificationCenterDelegate` for a running app and `UIScene.ConnectionOptions.notificationResponse` for a cold launch. Both reset the Home navigator to `/app?just_imported=<slug>`. `App::HomeController` only resolves that slug through the signed-in user's published enrollments, then renders the newly created course as the **JUST IMPORTED** hero whose **Start Course** button enters the standard course experience. An invalid or unauthorized slug safely falls back to ordinary Home.

For `daily_challenge` pushes the payload retains its daily-page `url` and puts
the reserved `__daily_langlets__` marker in `course_slug`. Older installed iOS
builds that only read `course_slug` route to `/app?just_imported=__daily_langlets__`;
the authenticated Home controller immediately redirects that marker to
`/daily_challenge`. Current builds also support the daily `url`. This server
compatibility route works for warm and cold launches without a new native build.
Already-delivered pushes cannot acquire the new payload retroactively.

Note the notification's own `url` is the course page (`/courses/:slug`), not
`/app?just_imported=…`: that screen is native-only and bounces a web reader to
the home page, and course-ready native deep links prioritize `course_slug`.

**No tab carries a badge.** The Library tab used to show active imports, which
competed with the app icon badge for the same attention while meaning something
else entirely. `AppTabBarController.setLibraryBadge` is gone. The `tab-badge`
bridge message survives because receipt of it is how `SceneDelegate` knows an
authenticated app layout rendered and the tab bar is safe to reveal; its `count`
is now vestigial.

The app icon badge is the unread notification count, sent with every push
(`Push::Notifier#badge`) and cleared from two sides when the user comes back:
`SceneDelegate.sceneDidBecomeActive` clears the icon locally, and the
`notifications-reader` controller in the app layout reports `read_all` to the
server, so the *next* push carries a fresh, smaller number rather than
re-badging what the user has already seen.

#### iOS Share Extension

The `LangletsShare` extension accepts shared web URLs and plain text, extracts a
YouTube or TikTok link, and immediately submits it to
`POST /api/v1/import_requests`. It has no language menus, confirmation button,
or success screen: after the API accepts the idempotent request it calls
`completeRequest`. While sharing, the sheet shows only “creating your langlet”
and Cancel; it does not display the shared URL or queue status. Errors remain
visible so authentication, credit, or network problems are actionable. For
TikTok, the POST still waits for oEmbed to validate the video and resolve short
links, while the pipeline checks duration in the background for new videos.
Over-limit videos fail in the Queue without charging a credit. The
payload contains no translation language: the API
reads the authenticated user's native-language preference and falls back to
English. The source language is always detected by the pipeline.

#### Android Share Intent

Android registers `MainActivity` for plain-text `ACTION_SEND` intents. It
extracts the first supported YouTube or TikTok URL, selects the Create tab, and
resets that tab to `/app/import_requests/new?url=…`. Unlike the iOS extension it
does not call the bearer-authenticated API or send an import payload itself; it
enters the ordinary authenticated Add Video preview and confirmation flow. The
URL is the only value supplied by Kotlin. Both the preview and the eventual
create action resolve the translation language from the signed-in user's native
language preference, ignoring any stale client-supplied language field, so a
share made after changing that preference imports into the newly selected
language.

#### Native video deeplinks

Both native shells already own the `langlets://` scheme for OAuth. A video link
such as `langlets://www.youtube.com/watch?v=oLr4fZVSU9E` now opens the app and
imports that video automatically. The handlers accept YouTube, youtu.be, and
TikTok hosts (including subdomains), change only the scheme to `https`, and send
the resulting URL to `/app/import_requests/deeplink?url=…` in the Create tab.
They leave `auth-success` and `auth-failure` to the existing OAuth handlers.
iOS handles both `connectionOptions.urlContexts` on a cold launch and
`scene(_:openURLContexts:)` while running; Android handles both the launch
intent and `onNewIntent` on its single-task activity.

The GET handoff passes through the native authentication gate, preserving the
deeplink as the sign-in `returnto` path. It validates that the URL is importable
and renders a CSRF-protected form which submits the ordinary `Imports::Create`
POST automatically. A ready existing course opens immediately. A newly queued
request goes to `/app/import_requests/deeplink_status/:id`, scoped to the
current user; that page reloads while the request is active and redirects to
the course when it becomes ready. Failed imports show a safe error and link
back to Add Video. Android's share intent remains a preview-and-confirm flow;
this automatic path applies only to the custom-scheme deeplink.

**The endpoint never detects inline.** `Api::V1::ImportRequestsController#create`
used to run `CreateSongProgress.detect_language` inline so the response could
carry a post-dedupe status and the final credit balance. That is a pipeline round
trip which downloads and analyses the video, and the sheet held a spinner for
roughly ten seconds waiting for it — long enough that users cancelled. It now
calls `Imports::Create` with no `clip_language`. A published course supplies a
known language immediately; a new video takes the provisional `detecting` path,
where `DetectImportLanguageJob` does the detection. The extension's request carries
an 8-second `timeoutInterval`: its only control is Cancel, so a stalled network
has to become a sentence rather than a spinner, and the `client_token` makes the
retry that invites free.

Two consequences of moving detection off the request:

- **A new video's first POST returns `detecting`.** Which course it resolves to
  depends on the source language, so adoption and charging wait for the job.
  A video with an unambiguous published source language can instead return
  `ready` immediately when the requested translation already exists, or queue
  translation-only work. The `client_token` still makes replays idempotent.
- **A detection failure is a failed Queue card, not a 422.** The
  `language_detection_failed` response is gone, because nothing is waiting for
  it.

An unresolved edge inherited from the Add Video form, now reachable from the
share sheet too: when detection resolves to a course in the user's *paused* Pro
library, `Imports::Create` returns `:paused` and the job discards it, leaving the
row `detecting` until `ImportRequestTimeoutJob` fails it ten minutes later.

Its link check is **host-only, deliberately** (`isSupportedVideo`). The extension
decides "is this worth POSTing", not "which video is this" — Rails re-validates
and canonicalizes, and for TikTok it is the only thing that *can*: TikTok's own
share sheet emits a `vt.tiktok.com` link carrying a redirect token rather than a
post id, so an id parsed client-side would be nil for every share it produces.
The `NSExtensionActivationRule` is generic (`WebURLWithMaxCount` plus text), so
no plist change was needed for Langlets to appear in TikTok's share sheet. It
uses one UUID `client_token` for the lifetime of the sheet; `Imports::Create`
returns the original per-user request when that UUID is replayed, including
after its status changes, so retrying an ambiguous network response cannot
charge twice.

Extensions cannot read `WKWebsiteDataStore` cookies. Every authenticated native
app page therefore POSTs (with Rails CSRF protection) to `/app/native_token` and
passes the response through the `native-token` Hotwire bridge. The endpoint
creates or reuses the fixed public Doorkeeper client `langlets-ios-share-extension`
and issues a 30-day token limited to `imports:read imports:write credits:read`.
Swift stores it in the app/extension Keychain access group; native sign-out both
revokes those tokens server-side and clears the local Keychain item.
`ApplicationController#after_sign_out_path_for` (shared by sign-out and account
deletion) sends native users straight to `/users/sign_in?signed_out=1`: any other
target would bounce a signed-out native user to sign-in and lose the `signed_out`
marker before a page rendered, so the
bridge--sign-out wipe would never fire. Once the wipe completes, the shell
re-routes every tab — the page that fired the bridge was rendered under the
now-deleted session, so its form's CSRF token is dead. The bridge also mirrors
the current `Language` catalog into App Group defaults, so the extension stays
in step with languages added by Rails without an App Store release. If the
shared token is unavailable, the sheet directs the user to open Langlets and
complete sign-in.

#### Import lifecycle — nothing waits, and nothing gets stuck

The pipeline runs out of process and has **no "run finished" callback**: it
streams patches to `PipelineCallbacksController` and then simply stops. The flow
is built around that fact. Four pieces, each with one job:

| | Responsibility |
|---|---|
| `CreateCourseJob` / `AddCourseTranslationJob` | **Trigger.** Claim the course, mark the requests `importing`, start the run, return. |
| `Imports::Finalizer` | **Decide it's done.** Re-derive completion from `data` after every callback; build, publish, enroll, mark ready. |
| `ImportRequestTimeoutJob` | **Give up.** Fixed `ImportRequest::TIMEOUT` (10 minutes) from creation. |
| `Imports::Settlement` | **Delivery.** Publish into the user's channel (which is where it is charged), enroll, notify — or record why it failed. |

Completion is a **property of the blob, re-derived**, not an event to subscribe
to. `CreateSongProgress#complete_for?(language)` is the question, and it has two
halves: `pipeline_complete?` (all seven steps done — cheap, pure digs into `data`)
and `translation_finalized?(language)`. The second half matters because a record
can be complete for Hebrew and still owe French; the pipeline fills **one
language per run**.

`translation_finalized?` reads a single key — `translations.<iso>.lessons` —
because the pipeline's `finalize_translation` step stamps it and only runs once
both translation branches succeeded. One key, one meaning.

Because every callback asks again, `Imports::Finalizer` is **idempotent by
construction**: whichever call first finds a complete blob does the work under
the course's row lock, and the rest find it already done. The lock is
load-bearing — two languages completing at the same moment would otherwise both
see no lessons and both run `BuildSong#call`, and the second destroys the
first's lessons.

The callback controller gates on the *cheap* half (`pipeline_complete?`, or any
reported error) before enqueuing `FinalizeImportsJob`, so a run costs a handful
of jobs rather than one per patch — and building a course never happens inside
the request the pipeline is blocked on.

**The timeout is the only deadline in the system.** It is wall-clock from the
moment the user asked, scheduled by an `after_create_commit` on `ImportRequest`
itself rather than by any one caller, because there are four ways to end up with
a request and the guarantee is worth nothing unless it holds for all of them. It
asks the finalizer once more before giving up (the last patch and the finalizer
that acts on it are not atomic), then fails with the pipeline's own reported
error as the reason when there is one. Nothing was charged, so nothing is
returned.

**Duplicates discovered during detection:** a second automatic request for the
same user/video can enter `detecting` after the first request has been promoted.
When its detection finishes, `Imports::Create` returns the original active
request and silently cancels the provisional duplicate under a row lock. Its
`duplicate_of_id` links to the original request, while its own id and client token
remain intact. Client-token retries and deeplink status polling follow that link
to the original's current outcome; the API queue omits the canceled alias.
Cancellation starts no extra pipeline, charges nothing, sends no failure email,
and makes the duplicate's scheduled timeout a no-op. The regression in
`test/jobs/detect_import_language_job_test.rb` covers successful delivery followed
by the duplicate's deadline; controller tests cover retries and polling.

This replaced a design where the trigger blocked on the run for up to
`PIPELINE_READ_TIMEOUT` seconds. That held a worker thread per in-flight import,
and its timeout only fired if the pipeline hung *in the HTTP read* — a run that
died any other way left the request `importing` forever.

Two failures are handled early rather than waited out:
- **The trigger never got off the ground** (unreachable pipeline, bad config).
  The trigger job still owns this one; it fails the attached requests in its
  rescue, at no cost to any of them.
- **A blocking step failed.** `extract_lyrics` and `force_alignment` end the run
  where they stand, so an error from either means no amount of waiting helps.
  `blocking_error` ignores entries the data contradicts (phrases on record mean
  transcription landed) and entries older than the request — a resumed run skips
  steps it already finished, so it never clears their stale errors.

Riders who join an in-flight import asking for a language the run was never
started for get their own `AddCourseTranslationJob`, triggered on the course's
**publish transition**. That transition happens exactly once per course, which is
what stops a language whose run fails from being retriggered by every subsequent
callback; it waits out its deadline instead.

##### Charge lifecycle
Nothing is charged until `Imports::Settlement#complete!` publishes the course into
the user's channel, which makes every failure path free by construction: a raise
in a trigger job, a blocking pipeline error, a timeout, a cancelled queue item —
none of them ever reached `Channel#publish!`, so none of them has anything to give
back. That is why there is no refund in any of them and no `refunded` column to
keep straight.

Solid Queue records an unhandled execution as failed and does not retry it unless
the job declares a retry policy, so **a raise in a job is final**. Do not add
`retry_on` naively: the rescue sets the course to `error`, and `Course#process`
only claims a `pending` course, so a second attempt would silently do nothing.

#### 20. **CreateSongProgress** (`create_song_progresses`)
- **Purpose**: Track async content creation pipeline
- **Key Features**:
  - YouTube URL processing (`youtubeurl`)
  - Multi-step workflow management (integer step field)
  - Source language only (`clip_language`) — no language of its own for the
    translation side; `data["translations"][iso]` holds one payload per
    language the pipeline has produced, and every caller names the language it
    wants explicitly (see above)
  - JSONB data storage for flexible progress tracking
  - Unique on `(youtubeurl, clip_language)` where `clip_language IS NOT NULL`
    (`idx_create_song_progresses_video_language`)

## Active Storage Integration

The platform uses **Active Storage** for file management:

- **active_storage_blobs**: Core file metadata (filename, content_type, size, checksum)
- **active_storage_attachments**: Polymorphic join table linking files to any model
- **active_storage_variant_records**: Image/file processing variants

**Storage Configuration**:
- Development: Local disk storage
- Production: Cloud storage (S3/GCS/Azure) support configured

### Audio File Integration

The platform integrates audio files using Active Storage attachments on two core models:

#### Phrase Audio
- **Field**: `Phrase#l1_audio` (has_one_attached)
- **Purpose**: Full phrase pronunciation in source language (L1)
- **Format**: WAV files generated via Azure Text-to-Speech

#### Token Audio  
- **Field**: `TokenTranslation#l1_audio` (has_one_attached)
- **Purpose**: Individual word/token pronunciation in source language (L1)
- **Format**: WAV files generated via Azure Text-to-Speech

### Language Support
Russian (`ru`, Русский) is available as a source and translation language. The
catalog entry is created by an irreversible data migration and included in
seeds; the pipeline accepts `rus` from Scribe, requests `ru` captions, and uses
the bundled Russian frequency dictionary for similar-sound activities. Sentence
and token translation prompts have Russian source and target examples, while
lesson grouping and compound extraction use Russian source examples. Russian is
not an interface locale.

Japanese (`ja`, 日本語) is available for course audio and translations. Scribe
reports `jpn` and returns character-level timings. The Japanese ICU word
segmenter groups those characters into learner tokens using their original
timing bounds. Supadata requests `ja` native captions and uses the same word
segmenter before forced alignment. Timed transcription, reconciliation, lesson grouping, and compound
prompts preserve the original script and use spaces as token boundaries.
Sentence and token prompts include Japanese source and target examples. The
similar-sound activity uses a curated set of common near-neighbor readings and
preserves punctuation and word indexes. MCP exposes `ja` through its language
catalog. The interface locales are English, Hebrew, and Spanish.

- **English**: `en-US-AriaNeural`
- **Spanish**: `es-ES-ElviraNeural` 
- **French**: `fr-FR-DeniseNeural`
- **German**: `de-DE-KatjaNeural`
- **Arabic**: `ar-LB-RamiNeural` (used for the Palestinian Arabic catalog entry)
- **Hebrew**: `he-IL-AvriNeural`
- **Greek**: `el-GR-AthinaNeural`
- **Swedish**: `sv-SE-SofieNeural`
- **Chinese (Mandarin)**: `zh-CN-XiaoxiaoNeural`
- **Russian**: `ru-RU-SvetlanaNeural`
- **Japanese**: `ja-JP-NanamiNeural`

### Audio Generation Process
1. **Text Input**: Phrase or token text in source language
2. **SSML Generation**: Structured markup with language/voice selection
3. **Azure TTS API**: Raw PCM audio generation
4. **WAV Conversion**: PCM → WAV using WaveFile gem
5. **Base64 Encoding**: For secure transmission
6. **Active Storage Attachment**: Audio file attachment to model record

Token audio jobs explicitly enqueue after the surrounding database transaction
commits. Course building creates tokens inside one transaction, so making those
jobs visible to the dedicated Solid Queue worker any earlier would let it look
up an uncommitted `PhraseToken`, discard the resulting `RecordNotFound`, and
leave the token without audio.

Both `GeneratePhraseAudioJob` and `GenerateTokenAudioJob` run on the `audio`
Solid Queue queue, not `default` — see "Production deployment" above for why.

For an existing course with missing token audio, operators can enqueue repairs
from a production Rails console with
`Course.find(id).enqueue_missing_token_audio!`. The method enqueues only tokens
that do not currently have an `l1_audio` attachment and returns the number of
jobs enqueued.

`BackfillMissingTokenAudioJob` is the automatic safety net. Solid Queue runs it
daily at 05:30; it finds every `PhraseToken` that is more than six hours old and
still lacks an `l1_audio` attachment, then enqueues the normal
`GenerateTokenAudioJob` for each one. The age threshold gives freshly created
tokens time to finish their normal post-commit audio jobs before the backfill
considers them missed.

### Audio Attachment Workflow
```ruby
# From Ai::CreateSong#attach_audio_to_record
def attach_audio_to_record(record, base64_audio_data, filename)
  decoded_audio = Base64.decode64(base64_audio_data)
  audio_io = StringIO.new(decoded_audio)
  
  record.l1_audio.attach(
    io: audio_io,
    filename: filename,
    content_type: 'audio/wav'
  )
end
```

This integration enables:
- **Pronunciation Practice**: Accurate native speaker models
- **Listening Comprehension**: High-quality audio for word identification
- **Accessibility**: Audio support for visual learners
- **Offline Capability**: Downloaded audio files for offline learning

## Data Relationships

```
# Content Hierarchy
Course (1) ──→ (many) Lesson
Lesson (many) ──→ (1) Medium
Lesson (1) ──→ (many) Activity

# Multi-Script Text System
Language (1) ──→ (many) MultiScriptText
Language (many) ──→ (1) Script (as default_script)
Script (1) ──→ (many) ScriptVariant
Script (1) ──→ (many) Language (as default_script)
MultiScriptText (1) ──→ (many) ScriptVariant
ScriptVariant (many) ──→ (1) Script
ScriptVariant (many) ──→ (1) MultiScriptText

# Language & Content
Language (1) ──→ (many) Phrase (as L1)
Language (1) ──→ (many) Phrase (as L2)
Language (1) ──→ (many) Course
Medium (1) ──→ (many) Phrase
User (1) ──→ (many) custom Phrase
Phrase (many) ──→ (1) MultiScriptText (as text_l1)
Phrase (many) ──→ (1) MultiScriptText (as text_l2)

# Token-level Translation
Phrase (1) ──→ (many) TokenTranslation
Phrase (many) ←──→ (many) Activity (through ActivityPhrase)
Activity (many) ←──→ (many) TokenTranslation (through ActivityTokenTranslation)

# Playlist System
Playlist (many) ←──→ (many) Course (through CoursesPlaylist)
Course (many) ←──→ (many) Tag (through CourseTag)

# User Management & Ownership (Devise)
User (1) ──→ (many) Course # Content ownership
User (1) ──→ (many) Playlist # Personal playlists (user_id nil = system playlist)
User (1) ──→ (many) Lesson # Content ownership
User (1) ──→ (many) Activity # Content ownership
User (many) ←──→ (many) Activity (through ActivityUser) # Progress tracking
User (many) ←──→ (many) Lesson (through LessonUser) # Progress tracking

# Audio Attachments via Active Storage
Phrase (1) ──→ (1) Audio File (l1_audio)
TokenTranslation (1) ──→ (1) Audio File (l1_audio)

# Active Storage Infrastructure
Any Model ←──→ Active Storage Blobs (polymorphic attachments)
Active Storage Blobs (1) ──→ (many) Active Storage Variant Records
```

## Key Features & Capabilities

### User Authentication & Management
- **Devise Integration**: Full-featured authentication system with email/password
- **Account Security**: Password reset, email confirmation, and session management
- **Modern UI/UX**: Dark-themed responsive login and registration forms
- **Progress Tracking**: Individual user progress through lessons and activities
- **Social Authentication**: OmniAuth sign-in with Google, GitHub and Apple. A successful provider callback is trusted as verification of its supplied email, so `User.from_omniauth` confirms both new accounts and existing unconfirmed accounts before Devise signs them in; OAuth users never have to complete the separate email-confirmation flow. (`omniauth-apple` uses `nonce: :local` + `provider_ignores_state` because Apple returns its callback as a cross-site form POST that drops the Lax session cookie.) Both the Apple callback and OmniAuth failure action skip Rails' CSRF check because failures retain Apple's cross-site POST origin; Apple response integrity is instead checked by the encrypted nonce cookie and ID-token verification. The native iOS app has dedicated flows: Google via the Google Sign-In SDK posting a serverAuthCode to `users/auth/native_google`, and Apple via AuthenticationServices posting the identity token to `users/auth/native_apple`, where the JWT is verified against Apple's JWKS (issuer, audience = app bundle id, expiry)
- **Privacy Compliance**: Terms of service and privacy policy integration

### User Authentication UI Design

The platform implements a modern, accessible authentication system with the following design patterns:

#### Login Form (`app/views/devise/sessions/new.html.erb`)
- **Dark Theme**: Slate-900 background with contrasting white text
- **Responsive Layout**: Full-screen centered design that adapts to mobile
- **Form Elements**:
  - Email/username input with autofocus and autocomplete
  - Password field with integrated "FORGOT?" link
  - Primary "LOG IN" button with hover states
- **Visual Hierarchy**: Clear typography with proper spacing and contrast ratios
- **Interactive Elements**: Smooth transitions and hover effects throughout

#### UI Components & Patterns
- **Navigation Elements**:
  - Browser auth pages have a top-left close button; native auth is a non-dismissible full-screen root and omits it
  - Sign-up link (top-right) for account creation
- **Social Authentication**: 
  - Apple, Google and GitHub buttons with proper branding (shared partial `devise/shared/_social_buttons`)
  - SVG icons with consistent styling
  - Grid layout for multiple providers
- **Form Validation**: 
  - Built-in HTML5 validation with Devise backend
  - Error handling and user feedback
- **Legal Compliance**:
  - Terms of Service and Privacy Policy links

#### Accessibility Features
- **Keyboard Navigation**: Full tab-order support
- **Screen Reader Support**: Proper ARIA labels and semantic HTML
- **Color Contrast**: WCAG-compliant color schemes
- **Focus Management**: Visible focus indicators and logical flow

#### Technology Stack
- **CSS Framework**: Tailwind CSS for utility-first styling
- **Icons**: Heroicons and custom brand SVGs
- **Typography**: System font stack with proper scaling
- **Responsive Design**: Mobile-first approach with breakpoint optimization

### Mobile App (Hotwire Native iOS)

The iOS app is a Hotwire Native wrapper around the Rails web application. It uses WKWebView with shared cookies via `WKWebsiteDataStore.default()`, allowing seamless session sharing with Safari.

#### Path Configuration (screen presentation)

`SceneDelegate` loads path configuration from two sources, **in order**:
1. `.file(...)` — the copy bundled at `langlets-ios/langlets/langlets/Configuration/path_configuration.json`. Offline fallback and first-launch seed.
2. `.server(...)` — `GET /configurations/ios_v1.json`, served by `ConfigurationsController` from `config/hotwire/ios_path_configuration.json`. **This one wins at runtime**, so routing rules can change with a Rails deploy instead of an App Store release.

> **Rule order is the opposite of what it looks like.** Hotwire Native merges the properties of
> *every* rule whose pattern matches, with **later rules winning** (`PathConfiguration#properties`: `properties.merge(rule.properties) { _, new in new }`), and patterns are unanchored regexes so
> `.*` matches everything. The catch-all therefore belongs **first**, as the baseline that later,
> more specific rules override.
>
> It used to sit last, which silently defeated every modal rule in the file — lessons and `/new`
> were presenting as plain pushes no matter what they asked for. Fixed in Phase 3; keep the most
> specific rules at the bottom.

Two more things to know before touching this:
- `ConfigurationsController` inherits `ActionController::API`, *not* `ApplicationController`. Under `ApplicationController`, `require_authentication_for_native_app` would answer a signed-out native request with a redirect to the sign-in page and the app would parse that HTML as path configuration.
- The bundled and served copies must stay identical in the repo; `test/controllers/configurations_controller_test.rb` enforces it. Edit both together.

#### The app screens (`/app`)

Home, mobile Library, Feed, Vocabulary, Create/Add-a-video and the Pro screens live under `App::BaseController` (`app/views/app/**`, `layouts/app.html.erb`). Home, `/app/library`, `/app/feed`, `/app/vocabulary` and `/app/pro` are **native-only** — `require_native_app` redirects browsers to `root_path` — with a `?native=1` session escape hatch (non-production) so the CSS can be worked on outside the simulator. (There was a `/app/credits` screen here too; it existed to sell consumable credit packs and was deleted with them.)

**Create/Add Video shares one route with the web; Vocabulary does not.** Add Video skips the presentation gate and chooses its web template variant for browser requests. Vocabulary has route-owned presentation instead: `/app/vocabulary` is native and `/vocabulary` is web. The separate controller and view prefixes prevent a sticky native preview session or a spoofed user agent from changing which Vocabulary design a URL renders. The web Library remains `/gallery`, and the shared primary web header links to Gallery, Vocabulary and Create.

**`/app/import_requests/new` is the Create entry point on both platforms, and also the Create tab's root** — there is no `#index` action or route; the bare `/app/import_requests` collection path only accepts `POST` (`#create`). Earlier the tab root was the bare path and `#index` redirected browsers to `/new`; that indirection was removed since nothing ever needed the bare path to resolve on its own. In the native app `/new` renders the Add-a-video form directly; there is no intermediate status list or Add New button. A browser hitting `/new` gets the responsive web variant of the same form. Import status lives in Library: `/app/library` on mobile and `/gallery` on web. The old Queue templates and polling controller remain in the tree but are no longer rendered by anything reachable.

#### Vocabulary (`/app/vocabulary` native, `/vocabulary` web)

`App::VocabularyEntriesController` owns the native route and the shared actions. The top-level `VocabularyEntriesController` inherits those actions for the browser route, overrides only the redirect destination, and gets its web layout and templates from its controller identity. Both are routed as `resources :vocabulary_entries, path: "vocabulary"`, under `/app` and at the top level respectively, so URLs stay singular while each surface gets unambiguous helpers. This is where every word the user has saved lands, across all the languages they are learning, plus the words they typed in themselves.

**A saved word is a span inside a phrase, never a bare dictionary entry.** That is the one idea every screen here is built around, and it is why the list shows the phrase with the span highlighted rather than the word alone: it is the only thing that distinguishes two entries for the same word in different senses ("no time *left*" vs "turn *left* here"). It is also why the detail screen edits the translation and nothing else — the phrase and the span are the entry's identity, and changing them would quietly turn it into a different word.

`PhraseTokenUser` is the vocabulary entry model and directly answers what the screens ask: the word, its translation, the phrase split into `before` / `mark` / `after`, the source language, and the source. The split comes from the token's own character offsets (`PhraseToken#l1_start_character_index`), not from re-finding the word in the text, and returns the whole phrase unmarked if those offsets no longer fit — a phrase repaired after the save degrades to plain text instead of raising. `PhraseTokenUser.with_sources` resolves every row's course name in one query rather than one per row; phrases with direct user ownership are labelled "Added by you".

Vocabulary lists are paginated in the database, newest first, at 50 rows per
page. The first page renders normally; when another page exists, an explicit
**Load more** link requests a Turbo Stream that appends the next cards to
`vocabulary-entries` and replaces the link with the following page (or an empty
wrapper after the last page). This shared native response is consumed unchanged
by both iOS and Android. A plain HTML request for a later page still renders a
usable page, so the control does not make the list depend on JavaScript.

Filtering and searching are applied to the Active Record scope *before* its
limit and offset. Search matches the phrase text (which necessarily contains the
saved span) and the translation pinned by the `phrase_token_users.language_id`;
it therefore searches the entire vocabulary rather than only the 50 cards
already visible. Summary and paused counts remain counts of the full vocabulary,
and language chips come from a separate distinct-language query, so only
languages the user actually has words in get one and "Not practising" only
appears once something is paused. A filter that can only ever return nothing is
noise. The chips and search box drive a `vocabulary-results` Turbo Frame, while
Load more uses Turbo Streams; **each row therefore has to carry
`data-turbo-frame="_top"`**, or Turbo tries to load the whole detail screen into
that frame and renders "Content missing".

#### Dictionary (top of the native Vocabulary tab)

The native tab opens on an AI dictionary: one input ("Type anything to
translate and add it to your vocabulary"), a pill showing the native ⇄ target
pair (it links to Profile to change the target), and a compact **Your words**
list below it. The compact rows keep the context phrase and source on a second
line — the phrase is still what tells two senses of one word apart — and the
language chips appear only when there is more than one language or something
paused. The separate search box was removed from the native tab (the `q`
parameter still works, and the web list keeps its search). "Add from a
sentence" links to the existing custom-word picker. The web `/vocabulary` page
has no Dictionary and is not gated on a target language.

**Direction rule.** Every card teaches a *target-language headword* explained
in the *native language*:

- input written in the target language → the headword is the input, explained
  in the native language (`direction: "to_native"`);
- input in any other language (native or a third one) → the headword is its
  target-language translation, explained in the native language
  (`direction: "to_target"`).

The model detects the input language; `Dictionary::EntryGenerator` maps its
code onto ours (`"ar"` → `"ar-JO"` by primary subtag, unknown → `"other"`) and
re-derives the direction itself, so a model that ignores the rule cannot store a
card pointing the wrong way.

**Data.** `DictionaryLookup` (table `dictionary_lookups`) stores the query, the
target and native languages, the detection and direction, and the card:
headword, transliteration, part of speech, `grammar_notes[]`, translation,
explanation, `examples` (jsonb `{sentence, highlight, translation}`) and the
illustration prompt. It has `status` (generating/ready/failed),
`illustration_status` (drawing/drawn/unavailable), and two attachments,
`illustration` (WebP) and `pronunciation` (MP3). `phrase_token_id` records the
token it became once saved.

**Pipeline (all OpenAI, key `openai_api_key` in credentials).**

1. `POST /app/vocabulary/lookups` creates the row; `after_create_commit`
   enqueues `GenerateDictionaryEntryJob`.
2. That job makes one structured-output call (`gpt-5.4-mini` through RubyLLM,
   provider `:openai`). The schema (`DictionaryEntrySchema.for(native:,
   target:)`) is built per lookup so every field's description names the
   language it must be in — with a static schema the model drifted into the
   target language for the explanation (seen with Japanese). The normalizer
   strips inline markup the model sometimes adds around the headword
   (`[…]`, `<highlight>…</highlight>`, `*…*`). It then enqueues:
3. `IllustrateDictionaryEntryJob` — `gpt-image-1-mini`, low quality, 1536×1024
   WebP (~50 KB) in the app's palette; failure marks the illustration
   unavailable and the card simply has no picture. Also run by "Regenerate
   illustration". Both the schema's `illustration_prompt` description and the
   image style prompt ask for *only* the thing the word names (a bottle, not a
   bottle and a glass on a table), centered with wide margins — the card crops
   to a wide strip and overlays a label and a button in the top corners.
4. `PronounceDictionaryEntryJob` — `gpt-4o-mini-tts`; without it the play
   button is not rendered.

**Learner instructions.** Profile's target-language card has a "Dictionary
instructions for <language>" text area (up to 500 characters), stored per
language in `preferences["dictionary_instructions"][iso_code]`
(`User#dictionary_instructions` / `#set_dictionary_instructions`; blank
clears it), so switching languages keeps each language's notes. They are
appended to the card prompt, inside delimiters, as notes on dialect, word
choice, register, script and spelling that cannot change the field languages
or the output format, and passed to the speech call so the requested variety is
also what is pronounced. Example: "Use Palestinian colloquial Arabic, not
Modern Standard Arabic" turns "what" into شو instead of ماذا. Only new lookups
use updated notes.

Typical timing: text ≈ 3–5 s, speech ≈ 2 s, illustration ≈ 8–10 s.

**Screen.** The lookup is pushed as `/app/vocabulary/lookups/:id` (a push
inside the tab under the existing path-configuration rules — nothing under
`/app/vocabulary/` except `/new` is modal — so no native rule or tab change was
needed). It renders a compact input prefilled with the query and the
`dictionary-card` turbo-frame. The card is polled, not pushed over Action Cable
(same reasoning as `poll_controller.js`): `dictionary_card_controller.js`
reloads the frame from `GET …/card` every 1.5 s while the server renders
`pending` — generating, drawing, or a pronunciation still expected within 20 s.
A frame reload replaces the frame's *contents* but not the `<turbo-frame>`
element, so the state attributes live on the inner controller element. A lookup
still generating after two minutes lost its job and renders as failed with Try
again.

**Saving.** `DictionaryLookup#save_to_vocabulary!` keeps the vocabulary
invariant (a saved word is a span inside a phrase): the phrase is an example
sentence and the span its highlight, preferring an example that uses the
headword exactly, else the first usable one, else the headword alone as its own
phrase. It goes through `PhraseTokenUser.save_custom_span!`, the core that
`create_custom!` now shares, so locking and phrase/token reuse are identical;
the example's translation is stored directly instead of enqueuing
`TranslateCustomPhraseJob`. Saving stays on the lookup, clears the search
input, and shows a confirmation with Undo. Undo removes the vocabulary link
and returns to the same lookup. Subsequent searches replace the current
lookup in navigation history so Back can still return to Vocabulary.
Done is available throughout and returns to the saved words.

Saving while an illustration is drawing leaves the existing background job
running. The native saved-word detail finds the latest ready lookup for that
user, token, and translation language. Its illustration frame polls while
the job is drawing and shows the finished attachment when available.

Solid Queue runs `BackfillVocabularyIllustrationsJob` daily at 06:30 in
production. It scans saved custom vocabulary without a source video, an
attached illustration, or a ready Dictionary illustration for the same
owner, token, and translation language. Per-entry jobs run on a dedicated
single-threaded queue and reuse `Dictionary::Media.illustrate` with the word,
its translation, and its example sentence. They skip fresh in-flight
Dictionary drawings and recheck eligibility before saving. Failed entries
remain eligible for the next daily run. The generated WebP is an Active
Storage attachment on the saved word. Review cards and the native saved-word
detail can display it, with a ready Dictionary image taking precedence.

The native tab label in the iOS/Android apps still says "Vocabulary"; the
mockup's "Dictionary" title would need a native release to rename the tab, so
the page title stays "Vocabulary" for now.

**Adding a custom word** (`PhraseTokenUser.create_custom!`) is one page, not a wizard: the sentence is typed and saved, and the word is then picked out of the saved phrase rather than typed again. `vocabulary_picker_controller.js` turns the sentence into tappable words and reports whitespace-token indexes.

Successful custom saves redirect with HTTP 303 to the surface's vocabulary list.
Turbo retains its stream Accept header across that redirect, so an index request
for the first page renders full HTML even when it accepts Turbo Streams; pages
after the first retain the append/replace streams used by Load more.

Custom saves lock the owning User row and reuse the phrase by owner, source
language and whitespace-normalized sentence, then reuse the token by its selected
character span. Repeated or concurrent submissions therefore return the existing
saved entry without overwriting its translation or practice state. Different
spans share a phrase, while the same word in a different sentence remains a
separate entry. Re-adding a deleted word reuses its retained phrase and token.
Only newly created saved entries emit the manual-word-added analytics event.

**Spaced vocabulary reviews** store `familiarity` (0–5), `next_review_at`,
`last_reviewed_at`, and `last_review_lesson_id` on each `PhraseTokenUser`.
Existing and newly saved words start at level 0, due immediately (`next_review_at`
is null). Successful unaided recall advances through 1, 3, 7, 14 and 30-day
intervals, staying at 30 days thereafter. A wrong attempt or use of Hint in the
final typing exercise resets the word to level 0 and makes it due in 10 minutes.
Recognition/matching exercises are preparation; they do not change schedules.

Reviews select up to ten due, unpaused words for one source language, ordered by
their due time (creation time for new words) and ID. If nothing is due, optional
extra practice selects saved unpaused words and leaves their schedules unchanged.
All selected words reach the final typing exercise. Daily review counts use the
actual due-word scope; when no words are due the CTA offers extra practice.
The daily-completion check still records the day's goal separately from due dates.

Both vocabulary detail screens have a separate familiarity form, with the six
levels and the next-review date. Choosing a level reschedules from now using its
interval; level 0 resets to due now. Paused words retain their familiarity and
dates until practice is resumed. Familiarity submissions do not save unrelated
translation edits or change the practice toggle. Labels and feedback are localized
in English, Spanish and Hebrew.

`POST /review_lessons/recall` requires authentication, CSRF protection, a started
review owned by the learner, a typing activity in that review, a token belonging
to that activity and a JSON boolean outcome. The typing controller saves the
result before showing completion and leaves the card retryable if saving fails.
Schedule updates and manual changes lock the owning User row. Each word can be
scheduled only once per review; older sessions cannot overwrite newer results or
manual changes. Eligibility is checked against `lessons.review_started_at`, with
creation time as a fallback for sessions started before this feature. This also
handles reviews prebuilt before their words became due. The lesson foreign key
nullifies on deletion, preserving word scheduling data.

The model reports only the three input problems a person can correct — a missing sentence, selection, or translation — as stable error codes. The controller translates those codes from `app.vocabulary_entries.new.errors`; malformed token ranges, missing language context, and record failures all use the localized generic save error instead of exposing internal diagnostics.

A pick is a **range**, not a word, because plenty of vocabulary is more than one word — "me souviens", "darse prisa". Two gestures grow it, and both are needed: tapping a word adjacent to the current pick extends it (tapping inside a compound collapses it back to one word, tapping further away starts over), and pressing and dragging across several words selects them in one go. Tapping is the discoverable path and the only one a keyboard can reach — the words are real `<button>`s, so Tab + Enter drives the same code — while dragging is the fast path with a mouse.

**The drag must never be bound to `pointerenter`.** For touch input the pointer is implicitly captured by whichever element received `pointerdown`, so every subsequent `pointermove` is delivered to *that* element and enter/leave never fire on the words the finger passes over. A `pointerenter` implementation therefore works perfectly with a mouse and silently does nothing on a phone, which is the surface that matters most here — it shipped that way once. The drag is hit-tested instead from a window-level `pointermove` via `document.elementFromPoint`, which is unaffected by pointer capture (capture retargets the event but leaves its coordinates alone). `pointerdown` only *arms* the drag and deliberately does not commit a pick, so that a plain tap still reaches the tap handler with the previous selection intact — that is what lets the second tap extend rather than replace. `test/javascript/vocabulary_picker_controller.test.mjs` covers the tap arithmetic, the touch-drag case, and guards the `pointerenter` binding. `PhraseTokenUser.create_custom!` normalises the sentence's whitespace before storing it so that both sides agree on what "token 3" means, converts the token range to inclusive character offsets, and trims the punctuation a selection sweeps up ("quick," saves as "quick"). The span is stored as `character_index`, which sidesteps the `String#split` vs `String#tokenize` mismatch that word indexes would inherit.

A phrase has exactly one source. Imported and course phrases have a `medium_id` and no `user_id`; custom vocabulary phrases have a `user_id` and no `medium_id`. Both columns retain foreign keys, and the database check constraint `phrases_exactly_one_source` enforces the exclusive-or relationship. This keeps every `Medium` a real, playable media source while giving typed phrases direct ownership. `Phrase#custom?` and `PhraseTokenUser#source` use that ownership to label them "Added by you".

Review lessons can mix saved course tokens with custom tokens. Flashcards attach video provider, video id, and segment timing when the token's phrase has a medium. For custom cards, the same payload can carry the latest ready, attached Dictionary illustration for the learner, token, and effective translation language. This is loaded in bulk when rendering the review. Course playback paths continue to obtain phrases through `lesson.medium.phrases`.

**Routes select Vocabulary's presentation.** `/app/vocabulary` resolves to the native controller, `app/views/app/vocabulary_entries/**`, and `layouts/app.html.erb`; `/vocabulary` resolves to the inheriting web controller, `app/views/vocabulary_entries/**`, and `layouts/web.html.erb`. No action checks `native_app?`, `native_preview?`, or a surface parameter. The web surface is entered from the primary header, which links Library · **Vocabulary** · Create; those header links are desktop-only, so Vocabulary also leads the avatar dropdown, which is how a phone browser reaches it at all.

What actually changes between the surfaces is small and worth keeping small: the web list shows the context phrase in full where the phone truncates it to one line (a browser has the room, and that phrase is the first thing a narrow layout throws away), the detail screen moves the practice switch and the delete into an aside, the Add screen moves its explanation there, and the picker hint says "click" instead of "tap". Everything else — the copy, the filters, the toast contract, the delete confirmation — is the same strings and the same behaviour.

The native vocabulary detail route is a standard push inside its tab navigator,
so the iOS and Android wrappers own its Back control. The native HTML detail
template deliberately renders no second link back to `/app/vocabulary`; the web
detail template keeps its own Back link because it has no native navigation bar.

The practice switch is server-rendered rather than client-managed. It is a named
submit button inside the translation form whose value is the *next* practice
state. `update` treats that parameter as a practice-only write (so text sitting
unsaved in the translation field is not committed), and its Turbo Stream
response replaces the surface-specific switch partial, including its hint and
palette. Direct HTML PATCH requests retain the index redirect and notice. The
separate native and web partials are intentional because `bg-app-accent` has no
meaning on the web surface. The other load-bearing presentation boundary is
`_highlight.html.erb`'s `mark_class`: it is the one partial both surfaces share
outright.

**Delete removes only the `phrase_token_users` row.** The phrase and token survive: for a word saved from a shared course they were never this user's to destroy, and keeping them is what makes Undo a plain re-save rather than a resurrection. The delete confirmation offers "stop practising instead" first, because most people reaching for Delete want a break from the word rather than to lose the phrase they met it in; the undo toast that follows passes `timeout 0` and stays until the next navigation, since a countdown the user cannot see is a bad thing to hang the only route back on.

The web course UI exposes the shared Queue/Add Video flow through the user menu.
Signed-in native users at the web root are redirected to `app_home_path`;
signed-out native users are redirected to `/onboarding/welcome`. The native
acquisition flow during beta is five pages: welcome/explanation, `/onboarding/beta`
for free Pro and unlimited imports, `/onboarding/language` for
target languages, reminder channels, local time and timezone, `/onboarding/video` with
the configured examples and paste field, then the shared `/try` preview. Only
the preview's creation action enters the existing signup or login page. These
five paths use the onboarding layout and keep tabs hidden. The served path
configurations and both offline copies list the new paths.

That redirect and the remaining `App::BaseController#require_native_app` gates use the single `native_app?` predicate, which recognizes the stable `LangletsNative` user-agent marker. There is no version-specific native routing. Deciding the destination server-side rather than changing the app's start location means it can change without an App Store release.
The web Add Video sidebar states the available balance and nothing more. It
carried a **Buy More** PayPal form beside it until individual credits stopped
being sold; there is now no checkout on the web at all, and the sidebar closes
with the sentence explaining that the Pro screen is native-only.

The iOS app uses `AppTabBarController`, a native `UITabBarController` with one Hotwire `Navigator` per Home, Library, **Vocabulary** and **Create** tab (Vocabulary is `/app/vocabulary`, drawn with `text.book.closed`; the Create tab is `/app/import_requests/new`, drawn with the `plus.circle` SF Symbol). Android mirrors the same four tabs in `MainActivity` — adding one there also needs a `FragmentContainerView` in `activity_main.xml`, a `tab_*` string, and a `ic_tab_*` drawable. Navigators load lazily on first selection, then retain their webview and navigation stack, so later tab switches are immediate and preserve scroll/page state. `SceneDelegate.handle(proposal:from:)` intercepts exactly one path — `/`, which clears the source navigator and returns to the Home tab. It does **not** intercept the other tab roots: an ordinary link to `/app/library` or `/app/import_requests/new` from inside another tab is accepted and pushed onto that tab's stack, with a back arrow, while the tab itself keeps its own separate webview. Links that intentionally switch tabs use the `tab-refresh` bridge's `select` event; iOS resolves the named tab through `AppTabBarController`, and Android resolves it through `MainActivity`. The link retains its normal tab-root `href` as a browser fallback. **The tab bar's selected-item colour is not set in Swift.** No `tintColor` is assigned anywhere; the tab bar inherits the window tint, which comes from the asset catalog's `AccentColor.colorset` via `ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME` in `project.pbxproj`. That colorset is the app's green `#1DC77C` — the same value as `--color-app-accent` in `application.tailwind.css`, kept in sync by hand, so change both together. It was coral (`#F43E36`) until the tab bar was brought in line with the web accent. Because it is the *global* accent it also tints nav-bar buttons and system controls, which is the point: one accent across native chrome and web content. Note `Assets.xcassets/Colors/Brand*.colorset` (`BrandAccent`, `BrandAccentLight`, `BrandText`, `BrandBackground`, `BrandBackgroundSecondary`) are referenced by nothing in the project and still hold the old coral palette — dead assets, not a second source of truth. The dark app background is a third, separate hard-coded value: `appBackgroundColor` in `SceneDelegate.swift`.

Android's exported `MainActivity` also accepts `ACTION_SEND` with `text/plain`,
which is the payload shape used by the YouTube and TikTok share sheets. It
extracts the first URL whose host is YouTube, `youtu.be`, or TikTok (including
their subdomains), selects the lazily loaded Create tab, and resets that
navigator to `/app/import_requests/new?url=...`. The shared Add Video page then
prefills and resolves the URL through the normal server-owned preview flow, so
availability, duplicates, language selection, Pro state, and credit approval
remain identical to a pasted link. The intent payload is cleared after handling
because `MainActivity` is `singleTask`; this prevents an Activity recreation
from replaying an already-consumed share.

Because those navigators retain separate documents, an ordinary Turbo Stream
response cannot update a different tab. Cross-tab refreshes use the custom
`refresh_native_tab` stream action with a `tab` attribute. The current webview
dispatches that instruction through the `tab-refresh` bridge, and the iOS or
Android shell immediately resets the named navigator in the background. The
Library's `+ Learn this` response uses this mechanism for Home while also
replacing its own Library card with the enrolled state; returning to Home is
therefore both fresh and immediate, without Action Cable or deferred dirty
state.

Authentication (`/users/sign_in`, `/users/sign_up`, password recovery, and provider handoffs) is a default-context `replace_root` flow on both platforms, not a modal. A signed-out user has no meaningful underlying app screen to dismiss back to, so the native auth pages also omit the HTML close X. The tab bar starts hidden and is revealed only after the authenticated app layout reports through the tab-badge bridge. Entering an auth URL hides tabs immediately in the iOS proposal delegate or Android route handler, while the rendered application layout independently sends `bridge--tab-visibility visible=false`; that second assertion covers server redirects because native proposal handlers may only see the pre-redirect URL. Sign-out hides tabs through its bridge as well. Authentication changes invalidate all three navigators; the visible tab reloads immediately and background tabs reload when next selected.

Email/password registration does not return an unconfirmed user to the home or
sign-in page. `Users::RegistrationsController#after_inactive_sign_up_path_for`
redirects to `/users/sign_up/check_email`, which tells the user to open the
confirmation email and press its link before continuing, with a route to resend
the message. This is one shared Devise-rendered page for web, iOS, and Android.
Its `/users/sign_up` prefix keeps it inside the native authentication
`replace_root` rule, and the application layout keeps both native tab bars
hidden. Confirmation resend is part of the same native authentication rule and
omits the browser-only close control.

**A course opened from the Create navigator lands on Home, not on Create's stack.** `SceneDelegate` intercepts any `/courses/…` proposal originating from that navigator, clears Home to its root, selects the Home tab and re-runs the proposal there. Courses opened from Home or the Library are untouched.

The handoff also unwinds Create's own stack on the way out. A deduped import redirects straight to `course_path`; `openFromHome(_:leaving:)` prevents the spent form from remaining under the back arrow. An already-importing preview links to the Pending filter in Library instead of back to Create, because Create now contains only the form.

This rule **cannot** be expressed in path configuration, and that is a structural property worth remembering rather than a limitation to work around: path configuration is a function of the URL alone, and `/courses/:id` is the same URL from all four tabs. `NavigatorDelegate.handle(proposal:from:)` is the only place the *source* of a visit is known, so any rule of the form "this destination behaves differently depending on where it was reached from" belongs there. The cross-tab root interception above uses the same lever.

The tab-root profile menu is an HTML `details` element managed by `profile_menu_controller.js`: a document-level click closes it when the tap lands outside the menu. Because each native tab retains its webview and HTML state, `AppTabBarController` also closes open profile menus in tabs moving to the background whenever the user switches tabs, including programmatic cross-tab routing.

**Every tab root renders `app/views/app/shared/_header.html.erb`, and there is only one of these.** A tab root has no back arrow and no native chrome of its own, so the header carries both the always-visible lesson streak (including zero) and the avatar, which is the only route from it to Notifications, Profile and Sign out. A root without the avatar is a dead end the user can leave only by switching tabs. Library and Create were exactly that until this partial became shared, because the menu was inline in a header only Home rendered. Rendering it is what makes the omission impossible to repeat — a new tab root gets the streak and menu by existing.

Its optional `title:` local decides the left-hand side and nothing else. Pass a screen name and the header draws it as that page's `<h1>` (Library, Create); omit it and it falls back to the wordmark, which is what Home wants — Home has no title of its own, the brand *is* its title. Do not render both: `langlets.` above `Library` is two heavy rows naming a brand the user is already inside. The streak and avatar land in the same place either way. Both controls are guarded on `current_user`, so the header is safe to drop into a title row on screens that can render without one.

Screen furniture belonging to a single tab stays out of the header — see the credits pill on Create.

The native tab controller, navigator roots and non-opaque webviews all use the app background token (`#0A1521`). A lazily loaded tab can therefore expose its empty native surface while the first request is in flight without producing a white flash before the web page renders.

**App icons on both stores are ports of `public/icon.svg`** — a rose speech bubble (`#F43F5E` → `#FB7185`) with a play triangle, on a slate gradient (`#0F172A` → `#1E293B`). Note this is *not* the app accent green: the icon is the brand mark, and `colors.xml` / `AccentColor.colorset` remain the palette for native chrome only. There is no build step that regenerates either icon, so changing `icon.svg` means porting it twice:
- iOS: `Assets.xcassets/AppIcon.appiconset`, three flattened 1024px PNGs (light, dark, tinted).
- Android: an adaptive icon in `res/mipmap-anydpi-v26/ic_launcher.xml` over three vector drawables — `ic_launcher_background` (the gradient, with stops anchored at 18,18 → 90,90 so the full ramp falls inside the 72dp a launcher actually shows), `ic_launcher_foreground` (the mark), and `ic_launcher_monochrome` (the same geometry, flat black, for themed icons — the launcher tints it from the wallpaper, so only its alpha survives). The two mark drawables carry `icon.svg`'s path data verbatim in its own 1024 viewport and reach this 108dp canvas through nested `<group>` transforms, so a change to the SVG can be pasted straight in. Android was a green wordmark period until this port.

**There is no floating "+" on Home, Library or Create.** Creating a langlet is the Create tab's entire job, so its root is the form itself. Home has no paste box. `app/views/app/shared/_fab.html.erb` survives only for the Started-videos screen; do not reintroduce it on the four tab roots. Vocabulary is the one exception and not a counter-example: its "+" is a fixed 46px button sharing the search row, not a floating action over the list, because adding a word there is a peer of finding one. The native controller owns the tab bar and the `tab-badge` bridge mirrors the active-import count onto the Library item. The native web views extend beneath `UITabBar`, so every scrolling app screen uses `app-scroll-pad` to reserve the full tab-bar height plus the bottom safe-area inset.

- **Home combines account progress with a Library preview** (`App::HomeController#index`). It has no YouTube/TikTok paste control — that flow belongs to the Create tab. Home loads the user's readable, published Enrollments, calculates completion in grouped queries, and keeps only unfinished courses for the progress surfaces. The two most recently practiced unfinished courses remain under the muted **"Continue"** heading. A separate **"Latest imports"** 2×2 grid reuses the complete mobile Library visibility scope, orders by Course creation time, and shows its newest four items whether or not the user has enrolled in them. Its **"View all"** link uses the native tab-selection bridge to switch to Library instead of pushing Library onto Home's navigator. Personal playlists follow when present. The started-videos screen still uses non-null `last_practiced_at` as its canonical started signal and includes completed courses.
  Latest-import cards reuse the compact Library card and retain its localized
  **language · lesson count** metadata (for example, **Arabic · 6 lessons**);
  compact mode changes spacing and type size, not which course facts are shown.

- **Empty account state remains instructional.** If the account has no readable, published unfinished enrolled course (including an account whose courses are all complete), Home renders the localized text box beginning **"No langlets yet"** and explaining that sharing a Spanish, French, Hebrew, Arabic, German, Russian, or Japanese video to Langlets creates language practice. The Latest imports Library preview may still appear alongside that account-state message; there is no first-run Create link. A course displayed in the just-imported hero still counts as unfinished, so the empty box does not appear beneath it.

- Course card views use `course_thumbnail_url`, which falls back to the local
  `/course-placeholder.svg` when stored or derived provider covers are missing.
  Missing thumbnail metadata must not make Home, Library or other cards return
  HTTP 500 by passing nil to Rails `image_tag`.
- Native course thumbnails use the same `course_youtube_video_id` fallback as the web cards and request YouTube's `hqdefault` image. This matters for legacy courses whose `youtube_video_id` column is blank but whose `main_media_url` still contains a valid ID; using the column directly produces an empty `/vi//…` image URL.
- **Design tokens** are `--color-app-*` / `app-*` utilities at the bottom of `application.tailwind.css`. **Never use `dark:` under `app/views/app/**`** — the variant keys off `[data-theme="dark"]`, which the app layout hard-codes, so it would be unconditionally on and the intent invisible.
- Tabs use `presentation: replace_root`; the sheets use `context: modal, modal_style: medium`, which maps onto a real `UISheetPresentationController` detent with no Swift. The sheets are **full pages, not Turbo Frames** — a frame overlay inside the web view fights the native modal and you get two competing dismissal gestures.
- Course lesson sheets use `NativeModalCloseViewController`, a `HotwireWebViewController` subclass selected by `SceneDelegate` for `/courses/:course/lessons/:lesson` and its activity URLs. It adds a native top-right X that dismisses the whole lesson sheet; this is deliberately a close action rather than back navigation between activities. Finish URLs use `NavigationBarHiddenViewController` instead, hiding the native navigation bar because the web completion screen supplies its own localized `Lesson Complete!` heading and single `Continue` action back to the course. All finish-screen copy lives under `lessons.finish` in the locale files. The web heading has no close X, so completion exposes only one exit.
- Review lessons get the same modal treatment as course lessons, and for the same reason: taking a review lesson is one continuous session that shouldn't expose the tab bar underneath. `ios_path_configuration.json` and `android_path_configuration.json` mark `/review_lessons.*` as a lesson modal, so the activities and finish page share one modal sheet. On iOS every review URL uses `NavigationBarHiddenViewController`, which hides the native navigation row because the review activity HTML already owns its close X; the finish page then switches to its single web Continue action. Reviews are prebuilt after vocabulary changes, so opening this route never passes through a waiting screen.
- Create presentation is platform-specific only in styling. Both platforms hit `/app/import_requests/new`; the controller branches on `native_app?` to render the compact dark form for Hotwire Native versus the responsive two-column form for browsers, with no redirect between them. Both resolve and submit through the same controller and services.
- Add Video is platform-specific at the view layer too. Hotwire Native keeps the compact pushed-screen form and result partials directly under `app/import_requests`; browsers use the responsive two-column page and result partials under `app/import_requests/web`. The browser page uses the primary web layout and shares the public homepage's fixed warm-cream, ink, and coral palette plus its Bricolage Grotesque/Instrument Sans typography. Both variants resolve previews through the shared `add_video_result` Turbo Frame and the same controller/service code. The web approval form opts out of Turbo so its POST redirect replaces the whole document and returns through the Create entry point; native keeps the existing `_top` Turbo-frame submission handled by its navigator.
  The native form explicitly tells users that, instead of copying a link, they
  can share a YouTube or TikTok video directly to Langlets from the provider's
  share menu.
  The shared controller never reads `navigator.clipboard`; users paste into the
  ordinary URL field themselves, so opening either variant cannot trigger a
  browser or native pasteboard permission prompt.
- Screens are gated by `require_language_for_native_app` too: a signed-in native user with no `?lang=` is sent to `/onboarding/welcome` before any app screen is reachable.

Deliberately **not** built from the mockup, because both would be controls that do nothing: the Library's category chips (nothing populates the taxonomy until the classifier lands) and the Add sheet's "Search YouTube" segment (needs the Data API).

Vocabulary follows the Library pairing: `/app/vocabulary` is native and `/vocabulary` is web (see the Vocabulary section above). Its controllers share actions through inheritance, while route and controller identity own presentation.

The two Library surfaces are `/app/library` for mobile and `/gallery` for web.
They have separate controllers and presentation, but the same ImportRequest
filter semantics. Published cards still come only from
`ChannelContentQuery`; showing an ImportRequest never grants access to a Course.
Both surfaces render All, Pending, Failed, and My imports pills:

- All shows listed published courses plus the signed-in user's active imports.
- Pending shows only that user's queued/importing requests.
- Failed shows only that user's failed requests.
- My imports shows listed published courses referenced by that user's ready
  ImportRequests, plus their queued, importing, and failed requests.

Pending, Failed, and My imports are only rendered when the current user has at
least one matching ImportRequest; All remains the stable default. A stale URL
that names a now-empty filter falls back to All.

Queued/importing requests are course-shaped cards with the provider thumbnail
when available, a status label, and the denormalized progress percentage.
Failed requests use the same footprint and retain the human-review explanation.
Ready imports are not rendered twice: once their Course is visible, the normal
Channel-backed course card represents it. The filter and search query are GET
parameters, and search applies independently to both authorized course content
and the current user's displayed requests. Gallery retains its existing Course,
Playlist, language, and search filters; ImportRequest status is an additional
single-select dimension. Its Turbo Stream result replacement redraws import and
published cards together. The shared primary web header links Library to
`/gallery`, Vocabulary to `/vocabulary` and Create to
`/app/import_requests/new` on Home, Library, Vocabulary and web Add Video alike.
Those three links are `lg:`-only; the avatar dropdown beside them carries
Vocabulary at every width.

Mobile Library additionally derives one language pill per learning language
present in the complete listed `ChannelContentQuery` result for that user. It
does not derive the pills from the current 60-card render limit, and inaccessible
Channel content cannot create a pill. All shows authorized courses across those
languages; choosing a language filters both published cards and the user's
displayed active imports. A Playlists pill appears only when the current user
owns at least one playlist and renders those personal playlists using the same
rows as Home. Search and the selected language/status are preserved in pill and
form URLs. The pills, selected state, and result list share the
`#library-results` Turbo Frame. Pill links and the search form target that frame,
so filtering replaces only the Library controls/results and does not produce a
full-page or Hotwire Native navigation event.

The mobile Library's published items are ordered by `courses.created_at DESC`
(with ChannelItem id as a stable tie-breaker), so All and language-filtered
views put the most recently created courses first. Home's Latest imports shelf
uses the same scope and order before applying its four-item limit.

Empty mobile pills are omitted. Language pills already come only from visible
Channel content; Pending requires an active request, Failed requires a failed
request, My imports requires at least one non-cancelled request, and Playlists
requires a personal playlist. A URL naming a filter that has since become empty
falls back to All rather than leaving a selected pill with no corresponding
option.

#### Feed (`/app/feed`, the middle tab)

The native tab bar has five tabs: Home, Library, **Feed**, Vocabulary, Create.
Feed sits in the middle as a play button: a green disc with a dark play
triangle and a soft halo that gets stronger when selected. It is always green,
never greyed out. The disc is sized to the icon slot so it never covers its
label. On iOS, `AppTabBarController.feedDisc` renders a 30pt original-colour
image, because a 30pt SF Symbol overflows into the title. On Android,
`ic_tab_feed` is a state selector over two vectors. Every other tab uses one
colour rule: accent green when selected, `#7D8E9C` otherwise, for both icon and
label. iOS sets this through `UITabBarAppearance` plus `tintColor` /
`unselectedItemTintColor`. On Android the bar's `itemIconTint` is `@null` and
each icon vector fills itself from `@color/bottom_navigation_item`, with all
icons in the same 28dp box. Labels are 10pt/10sp so five tabs fit.

**What it shows.** `App::FeedController#show` lists the user's own library,
meaning courses from their ready imports (`ready_imported_course_ids`) plus
courses they enrolled in from any source. Each must be published and readable
(`ChannelContentQuery.courses_visible_to`). Community Library content the user
never added is excluded: the feed is for recall, not discovery. The list is
capped at 150, filtered to courses with a lesson that has a medium, and
shuffled by course ID on each round. Rails renders up to five cards on the
initial visit. As the learner reaches the last two loaded cards,
`feed_controller.js` requests the next batch from `GET /app/feed/page.json`.
The endpoint accepts a signed, user-scoped cursor and rechecks library
visibility. It loads card and practice-link data for the current batch.
When a round ends, the next cursor starts a fresh shuffle, avoiding the
last course as the next first card when the library contains multiple
courses. The client keeps appended cards for back-swipes.

**Page and player.** The page renders only slide metadata (provider, video id,
poster, practice lesson). `feed_controller.js` fetches each slide's subtitle
track from `GET /app/feed/:course_slug/subtitles.json` (`Feed::Subtitles`)
when the slide becomes active, and prefetches the next one. The track uses the
full player's timing rules. The endpoint scopes lookups to the same library
query, so it 404s for anything else. The scroller is `position: fixed` with
`scroll-snap-type: y mandatory`, and an IntersectionObserver (60%) picks the
active slide by observing its player area. At most three provider iframes
exist. The feed warms the next subtitle track and YouTube iframe, and retains
the previous YouTube iframe for back-swipes. The Feed explicitly grants
autoplay permission on the YouTube iframe before it loads. YouTube plays
once its player is ready and active and starts muted by default. Playback
can start while subtitles load, and the seek waits for both the subtitle
track and the first PLAYING event. If playback stalls, the
feed tries once more muted after 1.2s. YouTube's controls stay accessible, with feed
actions, subtitles, and swipe space outside the iframe.

The active TikTok card mounts a fresh embed with `autoplay=1` and sound on
by default. The embed is removed when the slide deactivates. Muting applies
for the rest of the Feed visit and subsequent TikTok cards use
`force_muted=1`. Turning sound back on for a forced-muted card replaces its
embed and restores the playhead once playback starts. If the sound-capable
embed needs a gesture, its own Play button is exposed while idle, with
swipe space beside it. After the iframe reports ready, the feed
waits 1.2s for autoplay and sends one play command if the card is still active
and playback has stalled. TikTok cards retain a swipe layer with scripted
play/pause and use TikTok's state events to sync the transcript. Playback
loops over the transcript segment. The feed stores the YouTube sound
preference and CC mode (both → original → off) in `localStorage`.

**Pausing when not visible.** A background tab's web view keeps running, so the
native shells dispatch `native-tab:hidden` / `native-tab:shown` window events
on every tab change. On iOS this is `AppTabBarController.tabSelectionChanged(to:)`,
the same `evaluateJavaScript` sweep that closes profile menus. On Android it is
`MainActivity.notifyTabVisibility` via `HotwireBottomNavigationController.setOnTabSelectedListener`.
The feed also pauses on `visibilitychange` and before following its Practice
or course links. Practice opens the first lesson the user hasn't finished
(falling back to the first), as the usual lesson modal.

**First visit on iOS.** Cold launch creates a Hotwire navigator for the
initial destination. Unvisited tabs use lightweight UIKit placeholders,
which are replaced with a navigator on selection or when explicitly warmed.
The native web visit shows the app background and a tinted activity
indicator while the page loads. After the authenticated tab badge arrives,
the shell schedules the Feed navigator's first visit in the background. The
`feed_preload=1` query marker starts the page suspended, so it can load the
first subtitle track and YouTube iframe without playing. Selection signals
the Feed web view directly, even while detached. The authenticated page
callback also reports the current selection so a tap during page load is
handled. TikTok still mounts on activation. The Feed document preconnects to
the first two cards' providers and eagerly loads the first poster. Android
uses the same page hints.

**Native compatibility.** Tab titles still arrive as the four-entry `titles`
array, because shipped builds drop the whole array unless its length matches
their tab count. The Feed title travels separately as `feedTitle`
(`shared/_native_tab_titles`, `bridge--tab-badge`). The path configuration
disables pull-to-refresh for `/app/feed`, which would otherwise hijack a
downward swipe on the first slide. Create's tab index is now 4 (iOS
`createTabIndex`, Android `CREATE_TAB_INDEX`).

#### Onboarding Flow
1. **Acquisition**: Signed-out native users start at `/onboarding/welcome`, see the unlimited-import explanation at `/onboarding/beta` while beta is enabled, choose target languages, reminder channels, local time and timezone at `/onboarding/language`, continue to `/onboarding/video`, and preview the selected video in `/try`. The language and reminder choices stay in the session until authentication, when they enroll the account in the starter challenge.
2. **Authentication**: Building the preview enters the shared signup or login flow. The server enforces authentication for protected native app requests via `ApplicationController#require_authentication_for_native_app`.
3. **Authenticated entry**: Signed-in native users go directly to `/app`; there is no language gate or device/account language restoration. Signed-in requests to `/onboarding/language` redirect to `/daily_challenge`, where users can enroll or edit their choices.
4. **Native chrome**: Acquisition and authentication layouts hide the tab bar. The authenticated app layout reveals it through the tab-badge bridge.

#### OAuth Authentication in Native App

OAuth cannot run inside a native shell's web view. The providers refuse to serve
consent screens to embedded browsers, and lifting the flow out of the web view
splits it across two cookie jars. Every difference between the two platforms
below follows from how far each one can close that split.

**Shared shape.** Both shells intercept the sign-in buttons in
`devise/shared/_social_buttons` with a bridge component, run the flow outside the
web view, and are told the outcome by a `langlets://auth-success` or
`langlets://auth-failure` redirect. Both mark the flow with `?native_app=1` on
the initial OAuth URL, which OmniAuth keeps in `request.env["omniauth.params"]`
through the callback — the browser sends its own user agent, so the
`LangletsNative` marker is not available there.
`Users::OmniauthCallbacksController#native_app?` reads the user agent, that
parameter, and (Android only) the handoff cookie described below.

**iOS** uses `ASWebAuthenticationSession`, which shares a cookie jar with
`WKWebsiteDataStore.default()`. The session the browser establishes is therefore
already the web view's session, and `auth-success` only has to trigger a reload.
Apple sign-in goes further and never reaches a browser at all: `apple-auth`
drives the native AuthenticationServices sheet and posts the resulting identity
token to `/users/auth/native_apple`, which verifies it against Apple's JWKS.

**Android has no shared jar.** A Custom Tab's cookies belong to Chrome. So:

- **Google** avoids the browser entirely — `google-auth` obtains an ID token from
  Credential Manager and posts it to `/users/auth/native_google`, verified
  against Google's JWKS. This is the only provider that must work this way:
  Google refuses any app-launched browser.
- **GitHub and Apple** go through the browser, and are the reason
  `NativeAuthHandoff` exists. The `web-auth` bridge component (Android's stand-in
  for `auth-bridge` and `apple-auth`, all three living on the same buttons with
  only the registered one enabled) opens a Custom Tab at
  `/users/auth/native_handoff_start`. Running the *whole* flow there — request
  phase and callback in one jar — is what makes OmniAuth's `state` and
  omniauth-apple's nonce verifiable again; the previous behaviour started the
  request phase in the web view and left the callback with nothing to check
  against, which is why both providers were broken on Android.

**The handoff.** `native_handoff_start` records the app's PKCE-style challenge in
an encrypted `native_auth_handoff` cookie and redirects into the omniauth request
phase. That cookie is `SameSite=None; Secure` for the same reason
omniauth-apple's own nonce cookie is: Apple answers with a cross-site form POST,
which no `Lax` cookie accompanies, so at that callback both the session and
`omniauth.params` are gone and this cookie is the only surviving evidence that
the flow is native. After sign-in, `native_success` mints a `NativeAuthHandoff`
and redirects to `langlets://auth-success?handoff=<token>`. The app spends it at
`/users/auth/native_handoff` from a throwaway `WebView`, whose `Set-Cookie`
lands in the process-global `CookieManager` shared by every tab web view, and
only then resets the tabs.

The token is a live session for someone's account travelling over a custom
scheme any installed app may also claim, so it is 256 random bits, lives for
`NativeAuthHandoff::TTL` (2 minutes), is stored only as a SHA-256 digest, can be
redeemed exactly once (enforced by the row delete, not a flag), and requires the
verifier whose digest was registered as the challenge — RFC 7636's S256
exchange, so an intercepted redirect yields a value the interceptor cannot spend.
`HANDOFF_PROVIDERS` allowlists what `native_handoff_start` will redirect to,
since it is an unauthenticated endpoint that redirects on a supplied parameter.

#### Key Files
- `langlets-ios/langlets/langlets/AppTabBarController.swift` — Native tabs, per-tab navigators, lazy loading and tab state retention, Feed play-button tab, and `native-tab:hidden`/`shown` events
- `langlets-ios/langlets/langlets/SceneDelegate.swift` — App entry point, bridge registration, and URL routing
- `langlets-ios/langlets/langlets/NavigationViewControllers.swift` — Reusable controllers for native modal-close and navigation-bar-hidden screens
- `langlets-ios/langlets/langlets/Bridge/TabBadgeComponent.swift` — the signal that reveals the tab bar (no tab is badged any more; its `count` is vestigial)
- `langlets-ios/langlets/langlets/Bridge/TabVisibilityComponent.swift` — Lets a layout hide the native tab bar (onboarding); paired with `app/javascript/controllers/bridge/tab_visibility_controller.js`
- `langlets-ios/langlets/langlets/Auth/AuthBridgeComponent.swift` — Intercepts OAuth sign-in taps and triggers native auth flow
- `langlets-ios/langlets/langlets/Auth/AuthService.swift` — Manages `ASWebAuthenticationSession` for OAuth
- `langlets-ios/langlets/LangletsShare/ShareViewController.swift` — Share sheet URL extraction and import API submission
- `langlets-ios/langlets/LangletsShare/ShareStore.swift` — Shared Keychain token and cached language catalog
- `langlets-ios/langlets/langlets/Bridge/NativeTokenComponent.swift` — Receives the session-bootstrapped import token and language catalog
- `app/controllers/app/native_tokens_controller.rb` — Authenticated, CSRF-protected native token bootstrap
- `app/controllers/users/omniauth_callbacks_controller.rb` — Handles OAuth callbacks and redirects to `langlets://auth-success` for native app; also both ends of the Android handoff
- `app/javascript/controllers/bridge/auth_bridge_controller.js` — Stimulus bridge controller for OAuth sign-in buttons (iOS)
- `app/javascript/controllers/bridge/web_auth_controller.js` — Stimulus bridge controller that hands GitHub/Apple to the Android shell's browser flow
- `app/models/native_auth_handoff.rb` — Single-use, PKCE-bound ticket that moves a browser session into the Android web view
- `langlets-android/app/src/main/java/com/ynonp/langlets/AuthHandoff.kt` — App side of the handoff: verifier generation, storage, and the two URLs
- `langlets-android/app/src/main/java/com/ynonp/langlets/bridge/WebAuthComponent.kt` — Receives the sign-in tap and asks MainActivity for a Custom Tab
- `langlets-android/app/src/main/java/com/ynonp/langlets/bridge/GoogleAuthComponent.kt` — Credential Manager sign-in, the one provider that cannot use a browser

### Content Processing Pipeline
1. **YouTube URL Input**: Extract video metadata and audio
2. **Phrase Extraction**: Generate timestamped bilingual phrases with multi-script support
3. **Multi-Script Text Creation**: Store content in multiple writing systems (Latin, Arabic, etc.)
4. **Audio Generation**: Create TTS audio for phrases and tokens via Azure
5. **Token Mapping**: Create word-level translation mappings with audio
6. **Lesson Generation**: Structure content into pedagogical sequences
7. **Activity Creation**: Generate diverse interactive exercises with audio support

### Learning Activity Types
- **Video Comprehension**: Synchronized subtitle viewing with original audio
- **Phrase Matching**: Translation pair exercises with TTS pronunciation
- **Flashcards**: Learners choose the missing source-language word; the controller preloads the displayed card's correct-answer audio, then a correct choice fills the sentence blank with a brief flash-in animation synchronized to playback before the next card appears
- **Chronological Sorting**: Temporal sequence understanding
- **Word Alignment**: Granular translation mapping with audio feedback
- **Pronunciation Practice**: Speaking exercises with TTS model audio
- **Listening Comprehension**: Audio-based word identification using generated audio
- **Q&A Exercises**: Comprehension testing with audio support

### Multilingual Support

Interface/native languages are English, Hebrew and Spanish. `User::NATIVE_LANGUAGE_CODES`
is the account preference allowlist, independent of the larger learning-language
catalog. Web hosts select English on `langlets.app`, Hebrew on `he.langlets.app`,
and Spanish on `es.langlets.app`; signed-in native requests use the persisted
`native_language` preference. Spanish already has a language row and pipeline/TTS
support, so this interface addition needs no data migration. Spanish catalogs
cover the app, web, activities, marketing, Devise, Doorkeeper, notifications and
Rails date/number/validation text; localized legal templates cover privacy and
terms. Admin remains an English operations area. A catalog parity test checks
English keys and interpolation contracts without allowing fallback to hide gaps.

Signup stores the request's language before confirmation mail is sent. Web social
sign-in returns through the existing canonical provider callback, validates the
language-host origin, and stores the origin language on the account. Spanish is
included in the OAuth and SEO host allowlists and the Kamal TLS host list. The
Spanish DNS record must resolve to the production server before deploying that
proxy configuration. Devise and notification mail use the account language;
marketing mail uses the prospect locale. Production email links use that language's
host, and push alerts explicitly render in the recipient's native language.

Both native apps remain single multilingual builds with their existing bundle
IDs and four tab URLs. App pages and the native profile send optional `titles`
and `locale` fields alongside the legacy tab-badge count. New clients update tab
labels immediately, including after a profile language change; older clients
ignore the extra fields. New clients also accept legacy messages without them.
iOS stores the account locale in the existing app group so its share extension
uses the same language. Native close controls use the account locale; startup
resources fall back to the device locale until the account is known. Spanish iOS
permission text is bundled in `InfoPlist.strings`. No native routing rules change.

The manual `.github/workflows/mobile-builds.yml` workflow builds an unsigned Android release APK and
an iOS simulator app (including the share extension). Store distribution still needs the existing
signing credentials and release version bumps; see [Mobile builds](guides/mobile-builds.md). The
Linux devbox can build Android but cannot run Xcode. Public APK version metadata is updated only
when a signed release is ready, since it also drives the website download link.

- **Multi-Script Text System**: Support for multiple writing systems per language
- **Script Variants**: Store text in different scripts (Latin, Arabic, Cyrillic, etc.)
- **RTL Languages**: Right-to-left text rendering
- **Pronunciation Variants**: Regional accent support
- **Sound Similarity**: Pronunciation confusion detection
- **Character Indexing**: Precise word boundary detection across scripts

### YouTube-Style Playlist Interface

The platform implements a modern, YouTube-inspired interface for browsing playlists:

#### Playlist Show View (`app/views/playlists/show.html.erb`)
- **Header Section**: 
  - Back navigation to main courses page
  - Playlist title and description
  - User authentication controls (sign up/login or user menu with XP tracking)
- **Search & Filter Section**:
  - Real-time search bar with debounced input
  - Horizontal scrolling tag filter row (All, Music, French, etc.)
  - Mobile-responsive design with proper touch interactions
- **Course Grid**: 
  - Responsive grid layout using existing course card components
  - Infinite scroll structure (ready for implementation)
  - Ajax-powered updates without page refresh

#### Interactive Features (`app/javascript/controllers/playlist_courses_controller.js`)
- **Real-time Search**: Debounced search with 300ms delay for optimal performance
- **Tag Filtering**: Dynamic filtering by course tags with visual feedback
- **Infinite Scroll**: Intersection Observer API for loading more courses
- **Error Handling**: Graceful degradation with user-friendly error messages
- **State Management**: Maintains current page, search term, and active filters
- **Native-safe playlist actions**: Playlist creation and deletion use in-page Stimulus dialogs instead of browser `prompt`/`confirm` APIs, so the controls work consistently in Hotwire Native's WKWebView. Creation stays inside the course's add-to-playlist sheet; deletion requires an explicit second tap and does not delete the playlist's courses.
- **Native tab-bar clearance**: Regular course and playlist pages mark native requests with `data-native-tabs`; the add-to-playlist and delete-playlist sheets use that state to reserve the iOS tab bar height plus the bottom safe-area inset and reduce their maximum height accordingly.

#### Backend Support (`app/controllers/playlists_controller.rb`)
- **Optimized Queries**: Single-query approach for courses with progress data
- **Ajax Endpoints**: JSON responses for search and filtering
- **Pagination**: Server-side pagination with configurable page size
- **Tag Integration**: Dynamic tag loading based on playlist content

#### Tag System for Course Categorization
- **Flexible Tagging**: Courses can have multiple tags (Music, French, Beginner, etc.)
- **Playlist Scoping**: Tags are filtered by playlist context
- **Sample Data**: Migration includes common tags for immediate functionality
- **Unique Constraints**: Prevents duplicate tag assignments

This implementation provides a modern, responsive interface that matches contemporary content platforms while maintaining the educational focus of the application.

### Progressive Learning Design
- **Ordered Sequences**: Lessons and activities follow pedagogical progression
- **Scaffolded Complexity**: From video watching to detailed word alignment
- **Contextual Learning**: Words learned within meaningful phrases
- **Multi-modal Practice**: Video, audio, text, and speaking integration

## File Structure

```
app/models/
├── activity.rb                 # Base activity class (STI)
├── activities/                 # Activity type implementations
│   ├── watch_video_activity.rb
│   ├── match_phrases_activity.rb
│   ├── sort_phrases_activity.rb
│   ├── language_alignment_activity.rb
│   ├── speak_activity.rb
│   ├── listen_activity.rb
│   └── find_answer_activity.rb
├── course.rb
├── lesson.rb
├── medium.rb
├── language.rb
├── script.rb                   # Writing system definitions
├── multi_script_text.rb        # Multi-script text container
├── script_variant.rb           # Specific script content
├── phrase.rb                   # has_one_attached :l1_audio
├── token_translation.rb        # has_one_attached :l1_audio
├── user.rb                     # Devise authentication
├── playlist.rb                 # Playlists (system-curated and user-owned)
├── tag.rb                      # Course categorization tags
├── course_tag.rb               # Course-tag associations
├── activity_phrase.rb          # Join table model
├── activity_token_translation.rb # Join table model
├── activity_user.rb            # User progress on activities
├── lesson_user.rb              # User progress on lessons
├── notification.rb             # One thing the app told one user (see Notifications)
└── create_song_progress.rb     # Workflow tracking

app/services/notifications/     # The notification subsystem
├── deliver.rb                  # Record first, deliver second
└── content.rb                  # Every word the app says, one branch per kind
app/services/notifications.rb   # Notifications.deliver — the only entry point
app/services/push/notifier.rb   # One Notification → every registered device

app/views/playlists/       # YouTube-style playlist views
├── show.html.erb              # Main playlist view with search/filter
└── _courses.html.erb          # Course grid partial for Ajax updates

app/controllers/
├── playlists_controller.rb # Playlist browsing and search
└── ...                        # Other controllers

app/javascript/controllers/
├── playlist_courses_controller.js # Search, filtering, infinite scroll
└── ...                        # Other Stimulus controllers

app/views/devise/               # Devise authentication views
├── sessions/                   # Login/logout views
│   └── new.html.erb           # Modern dark-themed login form
├── registrations/             # User registration views
├── passwords/                 # Password reset views
└── confirmations/             # Email confirmation views

app/services/
└── azure_text_to_speech_service.rb # TTS integration

app/lib/ai/
└── create_song.rb              # Audio attachment logic

db/
├── schema.rb                   # Database schema
└── migrate/                    # Migration files

storage/                        # Active Storage files
├── development.sqlite3         # Local storage in development
└── [blob_directories]/         # Organized blob storage

script/
├── create_song/               # Course generation scripts
└── shorts/                    # Short-form content scripts

prompts/                       # AI prompt templates
└── system.md                  # Core system prompts
```

## Design Patterns

### Single Table Inheritance (STI)
Activities use STI to share common behavior while allowing specialized implementations for different exercise types.

### Polymorphic Associations
Active Storage attachments can be associated with any model through polymorphic relationships.

### Join Table Models
ActivityPhrase and ActivityTokenTranslation are full models (not just join tables) to allow for future extensibility.

### Workflow State Management
CreateSongProgress uses JSONB for flexible step tracking in the content creation pipeline.

### Timestamp-based Synchronization
All content is synchronized to media timestamps for precise audio-visual alignment.

### Audio Processing Pipeline
1. **Text Normalization**: Sanitize text for SSML compatibility
2. **Voice Selection**: Language-specific neural voice assignment
3. **PCM Generation**: Azure TTS API produces raw audio
4. **WAV Conversion**: PCM-to-WAV using WaveFile gem with proper headers
5. **Base64 Encoding**: Secure audio data transmission
6. **Active Storage Integration**: Polymorphic file attachment

## Technical Implementation Details

### Audio File Specifications
- **Source Format**: Raw PCM from Azure TTS (`raw-16khz-16bit-mono-pcm`)
- **Output Format**: WAV with standard headers
- **Sample Rate**: 16,000 Hz (broadcast quality)
- **Bit Depth**: 16-bit signed integers
- **Channels**: Mono (single channel)
- **Encoding**: Little-endian PCM

### Azure TTS Configuration
```ruby
# Service constants
AZURE_PCM_OUTPUT_FORMAT = 'raw-16khz-16bit-mono-pcm'
WAV_SAMPLE_RATE = 16000
WAV_CHANNELS = 1  
WAV_BITS_PER_SAMPLE = 16

# Voice mapping by language
{
  "en" => "en-US-AriaNeural",
  "es" => "es-ES-ElviraNeural", 
  "fr" => "fr-FR-DeniseNeural",
  "de" => "de-DE-KatjaNeural",
  "ar" => "ar-JO-TaimNeural",
  "he" => "he-IL-AvriNeural"
}
```

### SSML Template Structure
```xml
<speak version='1.0' xml:lang='[language_code]'>
  <voice name='[voice_name]'>[sanitized_text]</voice>
</speak>
```

## Scalability Considerations

- **JSONB Usage**: Flexible data storage for varying workflow steps
- **Indexing Strategy**: Key foreign keys and unique constraints are indexed
- **Background Processing**: Async content creation pipeline
- **Cloud Storage**: Scalable file storage via Active Storage
- **Modular Activities**: New activity types can be added through STI
- **Audio Caching**: Generated TTS audio files are cached via Active Storage
- **API Rate Limiting**: Azure TTS requests managed through service layer
- **Compression**: WAV files optimized for web delivery
- **CDN Integration**: Audio files served through content delivery networks
- **Batch Processing**: Multiple audio files can be generated simultaneously
- **Error Handling**: Graceful degradation when TTS service is unavailable

## Performance Optimizations

### Audio Delivery
- **Lazy Loading**: Audio files loaded on-demand
- **Progressive Download**: Streaming support for large audio files
- **Format Optimization**: 16kHz mono reduces file size while maintaining quality
- **Browser Caching**: Appropriate cache headers for audio assets

### Database Efficiency  
- **Eager Loading**: Minimize N+1 queries for audio attachments
- **Selective Loading**: Only load audio when needed for activities
- **Index Coverage**: Foreign key indexes support efficient joins

This architecture supports a sophisticated language learning platform that can process multimedia content, extract educational material, generate high-quality pronunciation audio, and create interactive learning experiences with precise multilingual and audio support.

### User Progress Tracking System

The platform implements comprehensive progress tracking through dedicated join tables:

#### Activity Progress (`activity_users`)
- **Completion Tracking**: Records when users complete individual activities
- **Unique Constraints**: Prevents duplicate progress entries per user/activity
- **Timestamp Logging**: Tracks completion time for analytics and achievements
- **Activity Types Supported**: All STI activity types (Watch, Match, Sort, Align, Speak, Listen, Find Answer)

#### Lesson Progress (`lesson_users`)
- **Course Progression**: Tracks user advancement through structured lessons
- **Sequential Learning**: Enforces lesson order and prerequisites
- **Completion Certificates**: Foundation for achievement and certification systems
- **Analytics Ready**: Data structure supports learning analytics and reporting

#### Progress Data Applications
- **Course completion/reset**: Mark Done creates the current user's missing `lesson_users` rows for every lesson, making the course complete and removing it from Continue. Clicking Done resets the course to not started by deleting that user's `lesson_users`, `activity_users`, lesson-scoped `activity_logs`, and Enrollment in one transaction. This removes the course from Home's account-progress sections without unpublishing it from any Channel, so it remains available in Library and may still appear in Home's Latest imports shelf; starting a lesson later enrolls the user again.
- **Personalized Learning**: Adaptive content delivery based on completion history
- **Performance Analytics**: User engagement and learning effectiveness metrics
- **Achievement Systems**: Badges, streaks, and milestone recognition
- **Content Recommendations**: Intelligent next-lesson suggestions
- **Retention Metrics**: User engagement and course completion rates

#### Future Extensibility
- **Scoring Systems**: Ready for point-based assessments
- **Time Tracking**: Duration-based learning analytics
- **Difficulty Adaptation**: Performance-based content difficulty adjustment
- **Social Features**: Leaderboards and peer comparison capabilities

### Devise Security Configuration

The authentication system is configured with enterprise-grade security features:

#### Password Security
- **BCrypt Encryption**: Industry-standard password hashing with configurable cost
- **Password Complexity**: Minimum length and complexity requirements
- **Reset Token Expiration**: Time-limited password reset tokens for security
- **Brute Force Protection**: Account lockout after failed login attempts

#### Session Management
- **Remember Me**: Persistent login with secure token storage
- **Session Timeout**: Configurable session expiration for inactive users
- **Cross-Site Protection**: CSRF tokens and secure session cookies
- **Device Tracking**: Foundation for multi-device session management

#### Email Verification
- **Confirmable Module**: Email address verification for new accounts
- **Confirmation Tokens**: Secure, time-limited email confirmation
- **Unconfirmed Email Handling**: Support for email address changes
- **Resend Confirmation**: User-friendly confirmation resend functionality

#### Production Security Considerations
- **HTTPS Enforcement**: SSL/TLS required for all authentication endpoints
- **Secure Headers**: Content Security Policy and security headers
- **Rate Limiting**: API and form submission rate limiting
- **Audit Logging**: User authentication and security event logging

#### Database Security
- **Unique Constraints**: Email uniqueness enforcement at database level
- **Index Security**: Efficient lookups without exposing sensitive data
- **Token Storage**: Secure storage of reset and confirmation tokens
- **Data Encryption**: Encrypted password storage with salt

---

## Personal Words Practice Feature

### Overview
Users can save individual word/token translations they encounter during lessons and videos for personal review. A "Review Words" session builds and plays a custom review lesson from the user's saved words.

### New Models

#### PhraseTokenUser (`phrase_token_users`)
- **Purpose**: Links users to saved phrase tokens, their translation language and review schedule
- **Key Features**:
  - Unique constraint per `(user_id, phrase_token_id)` pair
  - Practice toggle, familiarity and next-review date per saved word
- **Relationships**:
  - Belongs to User
  - Belongs to PhraseToken and Language

#### Review Lessons (Lesson without course/medium)
- Lessons now support `course_id: nil` and `medium_id: nil` — enabling standalone review lessons
- Review lessons have random slug prefixed with `review-`
- The unique index on `(course_id, slug)` is partial (`WHERE course_id IS NOT NULL`)

#### Review lesson lifecycle
- Vocabulary reviews use `lessons.review_build_status`: a completed background
  build is `pending`, entering it changes it to `started`, and completion
  changes it to `finished`. Entering also records `review_started_at`.
- Saving or unsaving a word expires pending reviews for that word's L1 language
  and queues a replacement build. The user row lock serializes invalidation and
  building so a word change cannot leave a stale pending review behind.
- `GET /review_lessons?language_code=:code` synchronously creates a pending
  review under that same lock when an existing user has no pending or started
  review, then opens it. Before opening a pending review it compares the final
  recall tokens with the currently eligible selection and rebuilds if they differ.
  Native daily cards also provision missing reviews for languages with saved
  practising words, so delayed background work does not hide practice.
- Closing a started review posts its lesson ID to `POST /review_lessons/close`.
  Under the user lock it marks that owned session `expired` and immediately
  queues a replacement build; repeated close requests are harmless. Recall
  results and activity XP remain saved, without lesson completion XP or a
  review-completed event. A replacement can reuse unpractised words.
- The existing X submits a regular POST and redirects Home. `review-session`
  also sends a CSRF-authenticated beacon on `pagehide` or a Turbo visit leaving
  the review. Activity navigation and normal completion are excluded. Native
  dismissals do not guarantee a browser event, so X is the reliable explicit
  close action. Merely backgrounding the app does not close the session.
- `CleanupExpiredReviewLessonsJob` runs daily and destroys only `expired`
  reviews, including abandoned sessions.

### New Activity Type

#### WriteMissingWordActivity (STI: `Activities::WriteMissingWordActivity`)
- **Purpose**: User types the missing L1 word in a sentence shown with a blank
- **UI**: Shows L2 translation hint, L1 sentence with `_____` blank, text input + Check button
- **Validation**: Case-insensitive exact match; 2 XP for correct answers
- **Stimulus Controller**: `write-missing-word-activity`
- **Data**: `activity_params` builds card objects with `{id, phrase_with_blank, answer, translation, audio_url}`

### New Services

#### ReviewLessonBuilder (`app/services/review_lesson_builder.rb`)
- Creates a review lesson (no course, no medium) for a user from their saved token translations
- `BuildReviewLessonJob` runs after a vocabulary mutation or review completion,
  creates the Lesson and all activities transactionally, and marks the Lesson
  `pending`. It skips work when that user and language already have a pending
  review, so repeated saves coalesce naturally.
- Activity composition:
  - One shared pool of up to 10 selected words
  - Selection considers practising words in the requested L1 language with usable
    translations. If any words are due, future reviews are excluded; otherwise
    all practising words remain available for optional practice.
  - Unreviewed words (`last_reviewed_at IS NULL`) take priority, newest saved
    first (`created_at DESC`, then `id DESC` for ties). Remaining places go to
    reviewed words ordered by next-review date (falling back to save date), then ID.
    Activities still shuffle their selected words; this priority controls which
    words enter the next review, not their presentation order. Started reviews
    keep their existing selection.
  - FlashcardActivity (if ≥3 selected tokens, up to 4)
  - MatchTokensActivity (if ≥3 selected tokens, the whole pool)
  - TokensChainActivity (if ≥4 selected tokens, the whole pool)
  - WriteMissingWordActivity (always, the whole pool; schedules recall results)
- TokensChainActivity uses a frameless exercise layout with an inline matched-word count and progress bar. Each correct translation becomes the next highlighted L1 prompt, while previously found translations are visually muted. Course-built chains contain 4–15 unique word pairs from one content-word category (`noun`, `verb`, `adjective`, or `adverb`); proper nouns and function words are excluded. If no category supplies at least four pairs, the builder omits the activity.
- MatchTokensActivity uses the same frameless header (inline `0 / X matched` counter + progress bar + small instruction line) and a 2-column grid. Pairs are built as one list, shuffled, and sliced into pages whose size is `ceil(total / ceil(total / max_tokens_in_page))` so the pairs spread as evenly as possible across pages while keeping every page at or below `max_tokens_in_page` (5) pairs. With 8 pairs and `max=5` this gives 4+4 instead of 5+3. Each page's pairs are then split into an L1 list and an L2 list and shuffled independently; the L1 list is rendered in the left column and the L2 list in the right column, so the L1 and L2 cells of the same pair are guaranteed not to be in the same row (cells still match each other via the shared `data-token-id`). Both columns share the same center-aligned cell styling (matching `justify-center text-center` on the box, `text-center` on the word span; cells are direct children of one shared two-column CSS grid, rendered row by row from the independently shuffled lists, with `min-h-[80px]` and uniform row gaps. Each row stretches both cells to the height of its longer label, keeping subsequent rows aligned even with multiline translations; labels use `min-w-0` to wrap within their column) so a row reads as a balanced pair regardless of which language is LTR or RTL. Tapping an L1 cell always plays the L1 audio for that pair (first tap, second tap, or switch); tapping an L2 cell is silent. Correct pairs flash green, then stay in place dimmed (lower opacity + grayscale + emerald ✓) instead of being hidden or replaced, mirroring the AudioToTranslation pattern. The next page is revealed only once every pair on the current page is matched, and the transition stays silent until the learner taps an L1 cell.
- Interactive activities share one Duolingo-style completion bar. It is
  absolutely anchored to the bottom edge of the lesson viewport, spans the
  lesson's full width, accounts for the native safe-area inset, and keeps the
  Next action full width. Activities connected directly through
  `activity_phrases` also show every completed phrase as an ordered L1/L2 pair;
  token-backed vocabulary drills remain compact. A bounded inner scroll region
  prevents a long phrase set from pushing the action off screen.
- `MatchPhrasesActivity` uses the same bottom bar after each correct answer but
  does not repeat L1/L2 there because both are already visible in the exercise.
  Correct answers no longer show the small inline “Correct” feedback or
  auto-advance: intermediate Next clicks reveal the following phrase, while the
  final Next follows the normal activity navigation link. Incorrect-answer
  feedback remains inline and retryable.
- Course-built FlashcardActivity sets contain up to five unique content-word pairs drawn from the relevant current/review phrases. Nouns and verbs are selected before adjectives and adverbs, no phrase contributes more than two cards, function words are excluded, and the final card order is shuffled. A correct card leaves the L1 question visible and opens the bottom success bar with only the full-context L2 phrase translation; the card advances only when the learner taps Next, and the final Next follows normal activity navigation.

### New Controllers

#### TokenTranslationUsersController
- `POST /token_translation_users` — save a token translation (authenticated users only)
- `DELETE /token_translation_users/:id` — unsave (uses token_translation_id as param)
- JSON responses: `{saved: true/false, token_translation_id: N}`
- Both mutations trigger the asynchronous replacement review lifecycle.

#### ReviewLessonsController
- `GET /review_lessons?language_code=:code` — load the user's current pending
  or started review for that language, marking a pending review started on entry
- `GET /review_lessons/finish?language_code=:code` — finish the current review
  and queue its replacement

### Frontend Changes

#### Popover Translation Controller (`popover-translation`)
- Added `savedIds` (Array) value — JSON list of user's saved token_translation IDs
- Added `toggleSave()` action — calls API to save/unsave; updates button UI
- Reads `data-token-id` from clicked token span (already present via `wrap_tokens_in_spans` helper)
- Save button shows 🔖 Save / ✓ Saved state
- The popup displays the stored translation and, for signed-in users, the save action; it does not link to an external AI explanation service
- A shown popup marks its source token with `data-selected` and removes that
  marker when it closes. Shared video transcripts use a solid emerald underline
  for that state, styled separately from karaoke, suppress the current-word
  highlight while it is open, and use viewport-clamped fixed positioning
  adjacent to the source token.
- The full player and watch-video activity show the stored translation in the
  word's click task. Their shared transcript controller pauses the provider
  immediately afterward and waits for pause acknowledgement before playing
  token pronunciation. If the popup closes during that wait, playback resumes
  after acknowledgement so a late pause cannot override it.

#### _translation_popup.html.erb
- Added Save button with `saveButton`, `saveIcon`, `saveText` targets
- Shows saved/unsaved state visually

#### Views with popover-translation controller
The following views now pass `data-popover-translation-saved-ids-value` with the current user's saved token IDs:
- `full_player/show.html.erb`
- `activities/_watch_video_activity.html.erb`
- `activities/_match_phrases_activity.html.erb`
- `activities/_speak_activity.html.erb`

#### User Profile Menus
All 3 user profile menus show a "📚 Review Words" button when the user has saved token translations:
- `courses/index.html.erb`
- `courses/show.html.erb`
- `playlists/show.html.erb`

These checkbox-backed web profile menus use `profile_menu_controller.js` to clear
their toggle when a document click lands outside the menu. The same controller
also closes the native Home header's `details` menu, keeping outside-click
behavior consistent across both menu implementations. Profile links explicitly
dismiss the menu before navigation; this prevents Turbo snapshots on web and
retained tab webviews on iOS from restoring the menu in its open state.
Every web entry, including each language-specific Review Words entry, renders
through `shared/_menu_link.html.erb` with the host menu's block-level item class.
This keeps multiple review languages vertically stacked and gives navigation,
badges, dismissal, and logout links one consistent implementation.
Library and Create are top-level navigation and are not repeated in the web
profile menu; Invitations remains hidden there while that feature is unfinished.

The native app header shows the current lesson streak beside the avatar on all four tab roots, including `0` before the user starts a streak. The avatar is a top-right initials dropdown linking to Notifications, Profile and Logout, plus one language-specific "Practice Words" action for each language in which the user is still practising vocabulary (paused-only languages drop out of that menu with `User#languages_with_saved_words`). Both controls are part of the one shared header:
- `app/views/app/shared/_header.html.erb` — the header: `title:` or the wordmark on the left, then the always-visible streak and avatar menu on the right. No credits pill (see the Create tab below for where the balance lives)
- `app/views/app/home/index.html.erb` — renders it with no `title:`, so Home gets the wordmark
- `app/views/app/library/show.html.erb`, `app/views/app/vocabulary_entries/index.html.erb` and `app/views/app/import_requests/new.html.erb` — pass `title:`, so the header draws each screen's own name where Home draws the brand. Library keeps its description in a wrapper with the header so it holds its 4px gap under the title rather than the column's 16px

Daily vocabulary due-state uses `User#daily_vocab_review_available?`. The user
must have a still-practised saved span whose phrase is in the current learning
language — a language whose words have all been paused stops being offered — and
must not have a `LessonUser` completion for a review lesson pinned to that
language during `Time.zone.now.all_day`. Completing the daily goal does not hide
its practice entry: Home and the web header retain a link to the replacement
review, mark it with a small check, and label it **Practice more**. Due languages
remain ahead of already-completed languages when choosing the single web-header
shortcut. When more than one language is due,
`User#daily_vocab_review_language` chooses the practice language of the most
recently saved or updated `PhraseTokenUser` (with its id as a deterministic
tie-breaker), rather than choosing alphabetically. Merely generating or
starting a review does not dismiss the invitation. The final activity emits the shared
`activity:completed` browser event; `progress-tracker` submits the review
lesson id and the server creates the `LessonUser` that dismisses the invitation.
Activity controllers must use that shared event name rather than Stimulus's
controller-prefixed `this.dispatch("completed")` event. `App::BaseController`
resolves every current pending or started review for each native app Home
request, plus the latest finished review while a completed language's queued
replacement is being built. The shared section appears only at the top of the Home tab;
Library, Create, and other native app pages do not load or render it. Home
renders one row per practised language with a review lesson, ordered by English language name.
Each row reports the number of distinct phrase tokens actually present across
that review lesson's activities; a token reused by multiple activities counts
once. Lessons containing no tokens are omitted. Languages completed today use
the most recent active replacement, or the finished lesson while its queued
replacement is being built. The section-level heading and
practice reminder render once for the whole group. The web homepage and gallery put a highlighted
"Daily Vocab Practice" action first in their navigation and now both render the
shared authenticated user menu. Web prefers the `?lang=` learning language when
it is due; otherwise it chooses the most recently updated language still due,
then falls back to the preferred or most recently updated practised language so
the action remains available after today's goal is complete.

On mobile, the courses index and playlist headers keep the profile avatar visible by moving the theme toggle and XP chip into the profile dropdown while keeping desktop header controls unchanged:
- `courses/index.html.erb`
- `playlists/show.html.erb`


### MCP vocabulary writes

The authenticated `/mcp` endpoint uses the MCP SDK’s stateless HTTP transport
with host and origin validation. The transport accepts the three deployed
Langlets hosts and supports the corresponding devbox hosts in development.
The endpoint registers `get_vocabulary`, `get_courses`,
`add_vocabulary`, and `update_vocabulary_practice`. Writes require the optional
`vocabulary:write` OAuth scope, advertised by both discovery documents. Default
and existing tokens retain read-only access; clients must request write access
through a new authorization. Dynamically registered vocabulary clients are allowed
to request write consent later, including existing read-only registrations upgraded
by migration; registration capabilities never upgrade existing grants or tokens.

`add_vocabulary` accepts a sentence, source/translation ISO language codes,
translation, and inclusive zero-based whitespace word indexes. It delegates to
`PhraseTokenUser.create_custom!`, including whitespace normalization, compound
selections, user locking and idempotent saves. The MCP tool requires an example
sentence demonstrating the vocabulary in use: at least one whitespace word
outside the selected span must contain a Unicode letter or number. Standalone
words/phrases and punctuation-only context return a tool error directing the
agent to retry with a natural example and corrected selection indexes, before
any records are created. Tool and sentence-field descriptions explain this
contract. Validation enforces surrounding context, not grammatical quality;
the shared model and manual vocabulary form retain their existing behavior.
Repeated saves preserve the
existing translation and review state. The response includes the saved item ID.
Custom vocabulary saves (both MCP and manual entry) enqueue
`TranslateCustomPhraseJob` when the phrase lacks a translation in the requested
target language. The job uses the Rails OpenAI credential through RubyLLM to
translate the full sentence asynchronously with `gpt-6.2-sol` and low reasoning
effort on the Responses API. It retries
temporary failures, and saves a `PhraseTranslation` without overwriting an
existing translation. Enqueueing waits for the save transaction to commit.
Repeated saves of older items also enqueue missing translations.
`BackfillMissingPhraseTranslationsJob` runs every hour in production to recover
historical gaps and failed translations. It batches custom phrases with saved
vocabulary, checks each saved item's pinned target language (including paused
items), and queues one translation per missing phrase/language pair per scan.
Course phrases, unsaved custom phrases, and existing translations are skipped.
The translation job checks again before calling the model, so completed work
is skipped if another enqueue has already filled the gap. MCP inputs remain
unchanged and no additional client-supplied translation field is required.


`get_vocabulary` (and the shared REST vocabulary query) additionally returns
`id`, `last_reviewed_at`, and `next_review_at`. `update_vocabulary_practice`
accepts this saved-item ID and an ISO 8601 `last_reviewed_at` with timezone.
It scopes lookup to the authenticated user's saved items, rejects future and
invalid timestamps, and uses the same User lock as reviews. It reschedules
`next_review_at` from the supplied time using the current familiarity interval,
clears the previous review lesson reference, and preserves familiarity and pause
state. These are explicit timestamp edits, so historical dates are allowed.
Both mutations trigger the existing review-lesson refresh callback. No routes
or native tab configuration change.


Every MCP tool inherits `Tools::AuthorizedTool`, which publishes its OAuth
`securitySchemes` at descriptor top level and in the `_meta` compatibility mirror.
Read tools declare their read scope; both vocabulary mutations declare
`vocabulary:write`. Missing scopes produce an MCP error with
`_meta["mcp/www_authenticate"]`: a Bearer `insufficient_scope` challenge including
`error_description`, the required `scope`, and this host's protected-resource
metadata URL. ChatGPT can use this to initiate scope-upgrade consent rather than
only displaying a text error. Unauthenticated and expired-token requests still
receive HTTP 401 with OAuth discovery metadata. Refresh the app's tool definitions
in ChatGPT after deployment; cached descriptors may require recreating the app.

### Returning from native lesson modals

Signed-in course pages subscribe to a signed, user-and-course-scoped Turbo
Stream. Creating a LessonUser broadcasts a `refresh_course_progress` action
after commit. The receiving webview fetches the course with its own cookies and
language context and replaces only the lesson list/count and completion control.
The retained main webview therefore receives fresh progress while the lesson
modal stays open, without routing a native visit or resetting the tab stack.
This ships as a web change and needs no native rebuild. Failed or redirected
fetches leave the existing page intact.


### Unsupported video language feedback

ImportRequest recognizes the pipeline's `detected unsupported language:` 422
rejection, including historical failed requests. Web/native import cards and the
native deeplink status page show localized guidance to choose a supported
language and confirm that no credit was used. The card help text uses the same
guidance instead of promising a human investigation. Technical failure reasons
remain available to operators; detection, settlement and operational mail delivery
are unchanged. No routes or native tab configuration change.
