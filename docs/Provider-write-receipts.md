# Reviewed provider write receipts

Chipmunk's seven compiled external provider actions (GitHub issue creation and comments, Gmail draft creation and single-recipient send, Slack member-channel post, Linear issue creation, and Sentry issue comment) now share one local provider-write receipt journal. Existing connection, project, exact target, action-specific grant and one-shot review checks remain required. The journal never authorizes a provider operation by itself.

## Before and after dispatch

1. The user reviews the exact action, target, content and account using the existing provider-specific preflight, then explicitly confirms once. Temporary or nonpersistent libraries cannot perform external provider writes; provider reads remain available.
2. An opaque approval ID, project ID, compiled action, adapter/write-contract revisions and timestamps are recorded in a private local archive. A single durable writer lease serializes reviewed provider writes across actions and app instances. Other confirmations cannot inherit that claim.
3. The approved claim holds the single writer while the adapter performs necessary read-only identity/destination preflight. Immediately before its fixed mutation request, the adapter must pass the authoritative one-shot gate, which rechecks the exact current project/connection/grant and cancellation and durably transitions the same record to **Dispatch began**. If this cannot be recorded, no mutation request is sent. The private archive's file publication and containing directory are synchronized before the gate opens.
4. The existing adapter verifies the provider response/read-back as supported. A verified UI receipt is shown only after the terminal receipt row is durably recorded. If response verification or terminal receipt storage fails after dispatch, the outcome remains **Uncertain**. Cancellation does not undo an external effect.

On a later process launch, an abandoned approved row is recovered as **Not dispatched**; an abandoned dispatched row is recovered as **Uncertain**. A live owner holding the writer cannot have its pending row falsely recovered by another instance. Recovery never contacts a provider, recreates a draft, posts a comment, sends a message or retries a request. A new attempted action must be reviewed and explicitly confirmed again. Check the actual provider before repeating any uncertain action.

The archive does not contain credentials, account names, recipients, subject/body, destination URLs, query text, raw responses, provider remote IDs or message contents. Exact reviewed content and validated provider receipts remain process-local. The stored dispatch state indicates the exact mutation gate opened immediately before attempting the compiled provider request, not proof that a remote side effect occurred.

## Where to inspect

In **Plugins → Plugin activity → Provider write receipts**, open the intended project to view its local durable action/timing/outcome metadata. Other project receipts are not displayed. The separate recent-activity log still clears on quit. A receipt-storage error blocks new provider writes; reload receipt storage after an issue is resolved. The explicit **Clear project receipts…** action removes only that project's local metadata, never provider data or other projects' records. Full library reset must wait until the active provider write has settled.

These receipts protect ordinary process interruption and concurrent local owner claims; they are not a dependency on external provider guarantees or an assurance against every OS/storage failure. The qualification uses disposable local archives, fault injection and all seven injected provider writer paths. No real provider credentials, accounts, external sends or service mutations are used in those tests. Live account authorization and provider-specific integration remain separate release qualifications.

## GitHub CLI writes are bound to the selected account

GitHub issue creation and issue/PR comments require the immutable numeric GitHub user ID and login captured together when connecting the CLI account. A selected, separately approved operation obtains that exact account's temporary credential with `gh auth token --hostname github.com --user <selected-login> --no-refresh`. The credential is never saved, shown, logged, passed as a command argument or included in a receipt. The explicit no-refresh flag avoids rotating stored credentials; older CLI versions without it, unavailable credentials, missing stable identity or a different authenticated user fail before any POST. The selected user ID and login are verified using the bearer credential against GitHub's fixed HTTPS `/user` endpoint. For an issue/comment, the same immutable credential is used throughout the validated fixed REST operation and readback. Another process switching its active GitHub CLI account cannot change the actor for that reviewed write. A recycled username with a different user ID is rejected. No generic GitHub CLI write command is used. The credential-binding change was revision 2; the precise mutation gate advances the two GitHub write contracts to revision 3 and the other compiled write contracts to revision 2. Existing receipt rows remain unchanged.

The user still chooses the exact target and writes the content, grants the action in the project, and confirms once. The adapter verifies the issue/comment response and independently reads back its target, exact text and numeric author ID using the same bearer context. A failure or revocation during account/target preflight, before the mutation gate, is **Not dispatched**. After the gate, a failed response/readback is conservatively **Uncertain**. No automatic retry occurs. See the [GitHub CLI token command](https://cli.github.com/manual/gh_auth_token), [authenticated-user API](https://docs.github.com/en/rest/users/users?apiVersion=2022-11-28#get-the-authenticated-user), [issue creation](https://docs.github.com/en/rest/issues/issues?apiVersion=2022-11-28#create-an-issue) and [issue comment API](https://docs.github.com/en/rest/issues/comments?apiVersion=2022-11-28#create-an-issue-comment). The qualification uses a synthetic credential resolver and disposable fake HTTP transport, not any actual GitHub account or token.


## Exact mailbox preflight and mutation boundary

Gmail draft creation now verifies the selected mailbox with `GET /gmail/v1/users/<exact-mailbox>/profile` using the same existing user token before opening the mutation gate or attempting `drafts.create`. A different authenticated mailbox, missing profile read access, expired token or revoked project permission stops before a draft mutation. The adapter reads back the exact created draft ID and MIME fields afterward. The separate Gmail send adapter already verifies the exact mailbox before its own mutation. Neither action broadens OAuth scopes, and draft creation never invokes send.

All seven actual compiled provider adapters require the gate explicitly; it has no permissive default. A failed or repeated gate cannot dispatch. Synthetic tests hold an approved row on disk during preflight, revoke the exact grant before the gate, inject a dispatch-storage failure and return a bogus receipt without opening the gate. They also cover denied gates across every adapter and exact wrong-mailbox rejection. A gate that opened before interruption remains conservative; a relaunch recovers it without contacting any provider.

## Independent Linear and Sentry write verification

Linear issue creation checks the authenticated viewer and exact selected team before opening the mutation gate. After the create response matches the reviewed title, description, team and author, Chipmunk separately retrieves only the returned issue ID through the same GraphQL credential and verifies its exact content, team, creator and link. A mismatching or unavailable readback is uncertain, never a successful receipt or automatic retry. This uses the existing API key, without requesting new scopes. See [Linear GraphQL documentation](https://linear.app/developers/graphql).

Sentry note creation now requires an identifiable active user or service-account token, with existing `event:write` or `event:admin` scope, verified via the [current credentials endpoint](https://docs.sentry.io/api/users/retrieve-the-current-credentials/). Organization/integration tokens without a returned actor cannot create a note here, though existing reads remain available. The exact organization and issue are checked before mutation. The [add-comment request](https://docs.sentry.io/api/events/add-a-comment-to-an-issue/) supplies the reviewed text without any mentioned-user/team list. The response must identify the same actor and exact comment ID/text. Chipmunk then checks one bounded newest-first [comments page for that exact issue](https://docs.sentry.io/api/events/list-an-issues-comments/) to locate and verify only the posted ID, actor and text. Unrelated rows are discarded without display or retention; no cursor is followed, no other issue is read, and no new provider permission is requested. Sentry may render the reviewed text as Markdown. A missing/mismatched receipt is uncertain. These two write contracts advance to revision 3; no previous receipt is changed. All verification fixtures are synthetic, not actual Linear/Sentry accounts.

## Exact Slack standalone-message readback

Slack channel posting is available only for an existing user token whose direct Web API responses confirm both chat:write and the matching channels:history or groups:history scope. The authenticated user and workspace, exact channel ID, membership, non-archived state and explicit non-shared/non-DM flags are checked before mutation. Private channels additionally require the existing private-access selection. Chipmunk does not request new scopes or broaden the channel audience.

The exact reviewed body is encoded as literal Slack text (ampersands and angle brackets escaped), limited to 3000 encoded UTF-8 bytes, with Markdown interpretation, automatic link parsing, mention lookup, link previews and thread replies disabled. A post response alone is not a verified receipt. After the one approved mutation, Chipmunk reads only the exact new channel timestamp using conversations.history with equal oldest/latest bounds, inclusive=true and limit=1. It checks the same existing scopes, exact timestamp, user, literal wire text and standalone message shape; it does not fetch general history, follow a cursor or read other channels. If that bounded lookup is unavailable or the response differs, the outcome is uncertain, with no automatic retry or broadened lookup. The Slack write contract advances to revision 3. See [Slack OAuth scope headers](https://docs.slack.dev/authentication/installing-with-oauth/), [chat.postMessage](https://docs.slack.dev/reference/methods/chat.postMessage/), [conversations.history](https://docs.slack.dev/reference/methods/conversations.history/) and [message text escaping](https://docs.slack.dev/messaging/formatting-message-text/). The tests use synthetic accounts, headers and responses only; no real Slack message was posted.

## Post-publication exact receipt verification

The built-in provider journal also reads back the exact expected metadata after publishing and synchronizing its containing directory, before approval/dispatch/terminal state is exposed. A different valid archive substituted at the publication path is rejected; no provider mutation starts if the exact durable dispatch gate was not verified, and a post-dispatch terminal failure remains uncertain even if an adapter returned a plausible receipt. The synthetic fault tests replace the publication with a different valid temporary snapshot at each boundary and verify fail-closed behavior; they never use real provider credentials or accounts.

## GitHub CLI searches and diffs use the same selected identity

A connected CLI account's stable numeric user ID and login now bind reads as well as the previously reviewed writes. Each explicit search or pull-request-diff load temporarily resolves that exact account's non-refreshing CLI credential, verifies it via the fixed authenticated-user HTTPS endpoint, then uses the same immutable bearer token for the typed REST GET. Search uses only the reviewed bounded query and eight-result limit; diff retrieval uses only the validated repository/PR and documented diff media type, with a 1 MiB bound. The credential is never saved, shown, included in a model request or logged. An active CLI switch, recycled username ID, unavailable token, or missing stable binding fails before the private search/diff. Existing token-based read-only MCP connections remain separate; this does not enable new writes, scopes or a fallback CLI account.

The only CLI subprocess operations permitted are initial authenticated actor capture and explicit selected-account non-refreshing token retrieval. The CLI reader uses an absolute configured executable and explicit environment/cwd, nonblocking bounded stdout, private process group, PID-anchored timeout/cancellation cleanup and reaping without Foundation waitUntilExit. A descendant retaining stdout cannot stall the app or manufacture complete output. The GitHub read manifest advances to revision 2, while previous write receipt revisions remain unchanged. See [GitHub authenticated user](https://docs.github.com/en/rest/users/users?apiVersion=2022-11-28#get-the-authenticated-user), [search issues and pull requests](https://docs.github.com/en/rest/search/search?apiVersion=2022-11-28#search-issues-and-pull-requests), and [pull-request diff media type](https://docs.github.com/en/rest/pulls/pulls?apiVersion=2022-11-28#get-a-pull-request). Qualification uses synthetic local children and fake selected credentials/HTTP responses, not an actual GitHub account or token.

## Review and export a redacted receipt selection

In **Plugins → Plugin activity → Provider write receipts**, select only the finished rows you need from the current project, then choose **Review export…**. Chipmunk shows the full canonical JSON and SHA-256 before you choose a new file. The export includes action, adapter/write-contract revision, approval/dispatch/finish times and terminal outcome only. It omits local operation/project IDs, account and recipient identities, destination/remote IDs, message body and credentials. An uncertain record stays uncertain. There is no export replay or provider request.

The destination selection is separate from the final **Export reviewed file** confirmation. The resolved physical parent and exact reviewed bytes are pinned for a short-lived new-file-only review. An existing filename, symlink, moved parent, changed project/selection or app-private storage location is refused. The selected terminal metadata and durable archive are checked again while holding the local writer just before publication. The exporter creates a new private staged inode, clears any inherited macOS extended ACL before writing, verifies effective-user ownership, mode 0600, no ACL and exact bytes/EOF, synchronizes file and directory, and publishes exclusively without overwriting. A changed or uncertain publication is reported for inspection, not automatically retried or cleaned out of an unknown location. The selected destination is local; there is no external send/sync by Chipmunk. The qualification uses isolated files and synthetic rows, including an inherited ACL and staging/postpublication replacement; it is not a guarantee against an administrator or a hostile filesystem.

## Prepare a blank GitHub or Sentry comment from a selected search row

A direct, typed authenticated GitHub CLI or Sentry search result with a canonical provider-owned issue link and matching structured identifier may show **Prepare blank comment…** in its original regular project chat. The button copies only the exact issue/PR target into the existing reviewed comment form. It never copies a returned title/body as a message, trusts an instruction in a search result, guesses a target from prose, promotes MCP structured content into a write target, grants permission or posts anything. Results without matching canonical structure simply remain read-only.

The user writes the entire comment, separately grants the existing action, verifies the destination and confirms once. The source authorization binds the exact connection/project ticket, result panel and call/row, originating chat and ephemeral origin generation at search and review. A replacement row, different project/chat, privacy change, reset, or streaming entry invalidates the source even if the interface callback has not run or the user switches away and back. The same live authorization is checked at the actual durable mutation gate, not only while the form is visible. Once the gate opens the existing adapter can independently verify its receipt; closing the source cannot retroactively undo an external mutation. Temporary, remote-folder, local-only and MiniChips contexts cannot seed comment forms. No new scope or provider operation is introduced. Qualification uses injected synthetic result rows and mutation gates, not actual accounts.

## Native Calendar and Reminders creation receipts

The native EventKit adapter is separate from remote provider plugins. One-shot create requires a persistent local library, exact selected destination and separately reviewed minute/time zone. The original review generation is checked at the actual gate. A single app-private writer records metadata-only approval, synchronized and independently read-back durable dispatch, then terminal outcome. If storage cannot verify the dispatch row, no save is attempted. After one save, read back only the exact new EventKit identifier and verify destination/source/title/start/end/time zone and absence of unreviewed fields; no search by title/time, no editing existing items, no automatic retry. Unknown or mismatched readback and terminal storage failure stay uncertain. Repeated daylight-saving local reminder times are rejected before review because EventKit DateComponents cannot unambiguously encode the repeated hour. Local event times use absolute dates. Account defaults/due-date notifications can still apply, and successful local readback does not verify remote sync.

The latest 100 durable metadata-only records contain opaque local operation/scope, creation kind, contract revision, approval/dispatch/finish timestamps and terminal status; no calendar/list names, accounts, titles, scheduled times, item IDs or data content. Explicit scope reload/clear never contacts Apple or repeats a create. Qualification uses synthetic backend, exact timestamp/date-component fixture and disposable storage faults only. No actual OS EventKit permissions, calendars, reminders or live account mutations were accessed in these tests.

## Exact decoded Gmail MIME verification

Draft creation and send use the same single reviewed mailbox/recipient,
subject and UTF-8 body. After the gate, the adapter independently retrieves
only the returned draft/message ID. Draft readback must be DRAFT and not SENT;
send readback must be SENT and not DRAFT. A provider response ID alone is not
a verified receipt.
The same bounded strict JSON syntax validation runs before decoding mailbox
profile, mutation response and independent receipt. Duplicate decoded keys
(including escaped variants), malformed JSON and oversized responses cannot
establish identity or success. Ambiguous preflight stops before mutation;
ambiguous post-gate evidence remains uncertain without automatic retry.

The raw MIME verifier rejects ambiguous character encodings, extra or
duplicate headers, alternate recipients/senders/reply/thread/receipt
directives, multipart or attachment fields, malformed transfer sequences and
canonical-equivalent but byte-different Unicode. It accepts only the exact
single UTF-8 text/plain message, with optional server-generated Date and
Message-ID fields, and provider re-encoding using canonical MIME base64,
bounded quoted-printable or ASCII 7bit body plus valid UTF-8 RFC 2047 B/Q
subject words. Encoded words must contain complete UTF-8 characters; mixed or
ambiguous forms, different subject/body, bare CR and trailing added body
content fail closed. The only body normalization is intentional CRLF/LF
line-ending equivalence. Natural joined emoji and language joiners remain exact UTF-8 subject text; unsafe formatting/bidirectional controls are refused. Lone carriage returns in a reviewed body are
rejected before any mutation rather than silently rewritten. Existing requested scopes are unchanged. Any
unsupported representation or readback mismatch is uncertain, not a retry
or a claim that Gmail did not send. Inspect the specific mailbox/Sent or draft
before reviewing another action. Both Gmail write contracts advance to
revision 3; existing receipt rows remain unchanged. Synthetic local MIME and
injected transport tests use no actual Gmail accounts or messages.

Built-in provider review sheets own only their exact preview UUID. An older
sheet cannot confirm, discard or display a newer sheet's operation. Recent
in-memory display receipts (at most 32 per action family) require their
original project and exact live read-connection ticket; switching project,
revoking access, disconnecting or replacing the connection makes the old
private detail unavailable. A project transition evicts all private display
receipts. Gmail draft and GitHub issue displays retain only their independently
verified compact receipt identifier/link, not readback content. Full library
reset clears all ephemeral display links; the redacted durable journal's
existing reset/retention policy remains unchanged. Do not infer non-dispatch
from an unavailable display link: consult the redacted terminal evidence and
the actual provider before reviewing another action.

Browser OAuth sign-in additionally requires an exact, bounded, complete loopback HTTP GET callback with one numeric Host, unique decoded state/code/error/client fields, valid percent-encoding, and no body or transfer framing. Malformed callbacks are ignored without consuming the pending state. Synthetic callback framing and opaque-code preservation tests do not qualify real provider-account compatibility.
