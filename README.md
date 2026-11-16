# YooMarkeet

## Stack and setup

The project targets Ruby 4.0.9 (`.ruby-version`) and Rails 8.1.4.1; gem versions are locked in `Gemfile.lock`. The GitHub Actions workflow uses `.ruby-version` and runs the Rails tests, RuboCop, Brakeman, Bundler Audit, and Importmap Audit. PostgreSQL is required for application and system tests. Set `CHROME_BIN` and `SE_CHROMEDRIVER` to a browser and driver with matching major versions; `CHROME_NO_SANDBOX=1` is available only for constrained local environments. The verified local pair is Chromium 149 with ChromeDriver 149. Google Chrome 157 is also installed in this environment and is not compatible with that driver.

```sh
bin/setup
bin/rails test
bin/rails test:system
bin/rubocop
bin/brakeman --no-pager
bin/bundler-audit
bin/importmap audit
```

For the verified local browser pair, run:

```sh
CHROME_BIN=/usr/bin/chromium-browser SE_CHROMEDRIVER=/usr/bin/chromedriver CHROME_NO_SANDBOX=1 bin/rails test:system
```

## Cross-cutting conventions (block 2)

- User-facing text belongs in `config/locales/fr.yml`; French is the default locale. Keep controller errors explicit and localized. Pundit denials return a localized `403`; do not rescue broadly or conceal unexpected failures.
- Every controller action that reads or changes protected records must use Pundit. Collection actions use `policy_scope`; other actions call `authorize`. Public landing and authentication endpoints explicitly skip these checks because they do not act on protected business records.
- `acts_as_tenant` is configured to require a tenant for every model that declares a tenant. Boutique-owned records will use the boutique as tenant and resolve it server-side; never derive it from a submitted tenant ID. Accounts and sessions remain global. The tenant resolver belongs with the approved boutique model, not this business-free foundation.
- Pagy 43 is available through `Pagy::Method` in controllers. Paginate policy-scoped relations with `pagy(:offset, relation)` and render navigation from the resulting Pagy object (for example, `@pagy.series_nav`). The shared defaults are 20 records per page and a maximum client-requested limit of 100.
- Reusable UI belongs in `app/components/` as ViewComponents and is tested with `ViewComponent::TestCase`; `HomePageComponent` is the non-domain example for this foundation.
- Background work uses `ApplicationJob` and Active Job. Production uses Solid Queue; do not add Redis or Sidekiq. Jobs should be idempotent and avoid logging credentials or unnecessary personal data.
- Request logs are tagged with the request ID and parameter filtering covers credentials and tokens. Do not write IP addresses, secrets, or unnecessary personal data to application logs. Business audit history will be introduced with its authorized domain events, not as an unscoped placeholder table.
- The enforced CSP allows same-origin assets and nonced importmap scripts. Production redirects to HTTPS, excluding only `/up` for health checks. Add external origins only when an approved feature requires them.

## Identity and account security (block 3)

Production requires `APP_HOST` (hostname only, without a scheme), `MAILER_FROM`, `WEBAUTHN_ORIGIN` (full HTTPS origin), and `WEBAUTHN_RP_ID` (relying-party hostname). Configure the production SMTP server and credentials before enabling account verification, password recovery, or security notifications; the production environment does not define provider-specific SMTP settings yet.

The platform administrator must be promoted server-side only after the account is verified and has an enrolled passkey and unused recovery codes. Do not assign the role through request parameters or share the administrator's credentials. Production setup and recovery remain blocked until the authorized administrator and the recovery procedure are confirmed.

Manual recovery of the administrator's access is an operator action, never an e-mail link: after an independent identity check by the designated trusted person, run `PlatformAdminRecovery.call(user:, verified_by:)` in a Rails console. It removes the role, every session, passkey and recovery code, records a minimal `SecurityEvent` (no IP address, no proof) and alerts the account's verified addresses. The person then re-enrolls a passkey and recovery codes before `PlatformAdminPromotion.call(user:)` grants the role again. The accepted proofs and the written procedure remain to be defined by the client before production; none is coded.

Ordinary accounts that lost access to their address and have no open session can only leave a contact address through the assistance request page (`AccountAssistanceRequest`). No proof or procedure is coded: the client defines them before production. The system tests (`bin/rails test:system`) use `localhost` with a fixed port (`SYSTEM_TEST_PORT`, default 39071) because the WebAuthn relying-party ID must be a domain name.

## Seller applications (block 4)

Seller application documents are stored privately and served only through the authorized application endpoint; the default Active Storage routes are disabled. The application accepts PDF, JPEG, and PNG files up to 15 MB, verifies the detected file type, and queues a ClamAV scan. A missing, failed, or positive scan rejects and purges the document. Scan jobs stream file contents to the `clamd` service through `CLAMD_HOST` and `CLAMD_PORT` over the private container network; its TCP port must never be exposed publicly.

Production configures an internal Kamal accessory using the official `clamav/clamav:1.4.6` image. Its `clamd` daemon scans streamed uploads while FreshClam maintains signatures. The official image needs 4 GB of memory; the TCP port must remain private and must not be published publicly. Accessories are managed separately, so boot it with `bin/kamal accessory boot clamav` before deploying the application. The app connects through `CLAMD_HOST` and `CLAMD_PORT`; scanner errors or malware detection still reject and purge the document. Keep the pinned ClamAV image version updated.

### Data retention (block 4)
- `config/retention.yml` records retention categories and durations from `MATRICE_CONSERVATION.md`, read through `RetentionPolicy`.
- `RetentionPurgeJob` (daily at 4am, `config/recurring.yml`) purges rejected and abandoned seller applications, rejected scan events and security events after 12 months; closed assistance requests 12 months after closure; administrative access logs after 36 months; and purge logs after 12 months.
- `deferred` categories (orders, invoices, conversations, collaborators, exports and invitations) are recorded for the block named in the file.
- `RetentionHold` suspends eligible record purges (dispute, contest, incident or procedure). Placing or releasing one requires a verified MFA platform administrator; no UI exists yet.
- `AccountAssistanceRequest#close!(actor:)` closes a request and records the administrative action. Only a verified MFA platform administrator may close it; no assistance verification procedure or closure UI is implemented.
- `retention_purge_logs` stores only category, date and counters, never personal data.
- Abandoned applications are drafts or applications awaiting requested changes without a dossier, version, document or event update for 12 months. Their eligibility and holds are rechecked under the dossier lock.
- Closing an ordinary account anonymizes its login and revokes sessions and factors. A refused, draft, or changes-requested seller dossier, including contact details, decision history and files, is retained under matrix line 5 for 12 months from refusal or last activity; an active contestation extends retention until lifted. An application under review blocks account closure until a decision; an accepted application or active seller role blocks closure until the shop is closed. No dossier evidence is anonymized or deleted early.
- Ordinary sessions expire after 30 days. Administrator sessions expire after 30 minutes of inactivity or 12 hours total and require a new MFA login. Password-reset tokens remain valid for 24 hours.

## Shops and discovery (block 5, in progress)

An active seller with an accepted application can create one shop and manage its products. Ownership is assigned server-side. Products start private; publishing a product also exposes the shop's entered business details. Public pages show only published products from open shops, excluding suspended products. A shop is discoverable while it has at least one visible product. Favorites and follows are private and removed on account closure or unverified-account purge; the reporter link is removed from confidential reports. Shops can publish a feed. There are no public ratings or reviews in V1.

The retention job deletes accepted application documents five years after `shops.closed_at`, preserving the application and decision. Replacement deletes the original only after a clean scan, or after an active hold is lifted; an infected or failed scan leaves it intact. Closing a shop requires the password and is blocked by open moderation reviews or ongoing orders. Account closure is also blocked while the buyer has ongoing orders; submission and closure synchronize on the buyer and shop locks.

Logos and photos accept JPEG/PNG up to 5 MB and require descriptive alternative text. Files remain private until a clean ClamAV scan; the seller is warned to remove personal image metadata before upload. Originals are not resized, structurally decoded or stripped of EXIF data. Review attachments accept PDF/JPEG/PNG up to 15 MB and remain private until scanned. Both use direct blob references, not `ActiveStorage::Attachment`; do **not** run generic `ActiveStorage::Blob.unattached` cleanup against them. Monitor failed scan jobs, pending files, storage and orphaned uploads; investigate before retrying or cleaning them.

Moderation is restricted to the MFA platform administrator. A motivated access reason is recorded, and reports do not suspend products automatically. A seller can correct a suspended product and submit a review with supporting files; it remains hidden until a decision. A receipt is recorded only after email delivery. Deadline extensions send the reason and new date synchronously before updating the deadline. The calendar uses Monday–Saturday except national metropolitan French holidays; local and overseas holidays require separate configuration before deployment. Monitor SMTP, failed jobs, overdue reviews and approaching deadlines. Closed reports and review tickets are purged after 12 months; closed moderation measures and decisions are anonymized after 36 months. Active holds suspend the relevant purge; tenant-scoped holds must be placed and released with the associated shop as the current tenant.

### Offline municipality reference

Local search uses municipality centres, not precise shop addresses, so distances are approximate. Import a current official `geo.api.gouv.fr` JSON export containing `code`, `nom`, `codesPostaux` and `centre.coordinates` before enabling local discovery:

```sh
curl --fail --location 'https://geo.api.gouv.fr/communes?fields=nom,code,codesPostaux,centre&format=json' \
  --output /tmp/communes-geo-api.json
ruby -rjson -e 'data = JSON.parse(File.read(ARGV.fetch(0))); abort "Invalid commune export" unless data.is_a?(Array) && data.any? && data.all? { |row| row.is_a?(Hash) && row["code"].is_a?(String) && row["nom"].is_a?(String) }' \
  /tmp/communes-geo-api.json
RAILS_ENV=production bin/rails 'geography:import[/tmp/communes-geo-api.json]'
RAILS_ENV=production bin/rails runner 'paris = Municipality.find_by!(code: "75056"); abort "Paris coordinates missing" unless paris.latitude && paris.longitude; puts "Communes: #{Municipality.count}; Paris: #{paris.latitude}, #{paris.longitude}"'
```

Run these commands in the production application environment with its normal database credentials, but keep the downloaded file outside the web root and remove it after import. The endpoint returns the full current commune array; check the import summary and spot-check a known commune before enabling local discovery. The importer upserts rows, reports entries without coordinates, and associates matching shops by commune and postal code. Re-import when the source reference changes; it does not delete database rows absent from a later export. Without imported coordinates, commune and GPS proximity searches cannot find shops.

The reference was downloaded from the official endpoint and imported into the PostgreSQL test database on 2026-11-12: 34,969 communes were imported and none lacked coordinates. Against that imported dataset, an HTTP integration-session check found a test shop in Paris using both a manual commune/postal-code search and a GPS search at the official Paris commune centre. Both returned HTTP 200, did not echo coordinates, and set `Cache-Control: no-store`. The downloaded JSON was temporary and is not an application fixture.

Before production, verify location-data privacy end to end using only synthetic coordinates:

- The application sends GPS searches by POST, filters `latitude` and `longitude` in request-parameter logs, suppresses SQL logging around the distance query, does not persist the coordinates, returns no coordinates, and sends `Cache-Control: no-store`. These controls are covered by the tests “GPS coordinates are not stored, echoed, or included in application parameter logs” and “GPS coordinates do not appear in active record logs” in `test/controllers/catalog/local_searches_controller_test.rb`.
- On staging, send a request with unique synthetic coordinates and confirm neither value appears in Rails logs, SQL/query logs, reverse-proxy/load-balancer/CDN/WAF logs, APM/error reporting, analytics, or other observability payloads. Configure those systems not to record request bodies or SQL bind parameters; verify their effective settings and retention/access controls before enabling GPS search.
- Re-run `bin/rails test test/controllers/catalog/local_searches_controller_test.rb` after application changes and repeat the staging log check after changes to proxies or observability. Never use a real user's coordinates as a log-test marker.

## Prices, quantities, and stock (block 6, in progress)

`products.unit` is historical source text and is never rewritten by the application. New product edits use nullable `unit_code` values for the controlled V1 units; aliases that are an exact lexical match may be resolved, while generic or unknown values remain unresolved. Products with unresolved units remain visible, but cannot be configured for ordering or stock movements. No quantity conversion is performed.

Seller CSV imports accept UTF-8 comma-separated files up to 2 MiB and 500 rows, with required `name`, `unit`, and `base_price` headers. Optional headers are `description`, `category`, `origin`, `unit_code`, `minimum_quantity`, and `quantity_step`. Imports are all-or-nothing and create private products. Exact decimal quantities allow at most three fractional digits, and prices are parsed as decimal text and stored as integer cents. A row with an unrecognized unit is retained with its raw unit and must be resolved manually before sale.

Before any production data update to resolve historical units, first run a read-only inventory and present the raw values, including `NULL` and empty strings, with frequencies:

```sql
BEGIN READ ONLY;
SELECT unit, COUNT(*) AS product_count
FROM products
GROUP BY unit
ORDER BY unit NULLS FIRST;
ROLLBACK;
```

Do not backfill or normalize production rows until the client approves the inventory and the proposed one-to-one lexical mapping, and a production backup has been verified. The current schema migrations add nullable fields and stock tables only; they do not backfill product data.

Seller stock entries and corrections record an immutable movement, actor, timestamp, and required reason. Reservations lock the product inventory row, are idempotent, and update the available, reserved, and allocated quantities atomically. Individual order submission and decisions integrate stock movements transactionally. Low-stock alerts currently go to the shop owner's verified service-email addresses; collaborator/other seller roles are not yet modeled. The client approved deferring alerts to authorized collaborators to block 13; this is a required block 13 closure criterion, not a completed feature.

## Orders (block 7, closed by the client on 2026-11-16)

For an order line, multiply the unit price in cents by the exact decimal quantity and round to the nearest cent, with half cents rounded up. Round each line separately before adding lines and delivery fees. This technical rule remains subject to the final accounting review.

Individual carts are persisted per user and shop. Signed-in users, including unverified users, can add, change and remove items; access is restricted to the cart owner and mutations lock the user against concurrent account closure. Cart items use exact quantities with at most three decimal places; PostgreSQL rejects excess precision rather than rounding it. Adding an item does not reserve stock or freeze prices. Cart and item data are deleted on account closure or unverified-account expiry. Checkout must revalidate current product rules, availability and prices.

An active seller can configure their own pickup or delivery points and their slots, including an order deadline and capacity. The seller's slot form uses Europe/Paris local time and rejects nonexistent or ambiguous daylight-saving times; prices are entered as integer cents. These settings alone do not accept orders or reserve capacity.

The internal individual-order foundation provides `OrderSubmission.prepare!` for a signed, buyer-bound summary and `OrderSubmission.call` for its explicit acceptance. It checks the verified buyer, live session and tenant; locks the buyer, shop, cart, slot, products and inventories; rechecks the signed snapshot, deadline, capacity and stock; and commits order lines, reservations and capacity together. Replaying the same confirmation returns the existing order. A changed summary requires a new confirmation. The generic stock reservation API remains seller-only; order-linked reservations cannot be transitioned through that API.

`OrderWorkflow.call` records authorized seller decisions and buyer cancellation requests with an operation-specific idempotency key and immutable history. Acceptance allocates stock; delivery records its physical removal; refusal or accepted cancellation releases it. A pending cancellation retains stock and capacity and blocks delivery until resolved. If the seller refuses a submitted order with a pending cancellation, the request is closed by that refusal, not marked accepted. `Order.ongoing` excludes refused, cancelled and delivered orders. Capacity remains occupied after delivery and is released only by refusal or accepted cancellation. The event's session ID is a historical identifier, not a foreign key, so session revocation does not delete history.

Before accepting a submitted order, the seller may propose a new unit price for one existing line. The original amount and reservation remain unchanged until the buyer explicitly accepts; denial leaves them unchanged. A pending proposal prevents seller acceptance and payment marking. Buyer acceptance rechecks the order, current product and quantity rules, and the existing reservation under locks, then recalculates the line and order totals atomically. The original price rule, proposal and both decisions are retained in the order history; relevant parties receive private notifications. Refusal or accepted cancellation voids a pending proposal, without automatically releasing anything while a decision is pending. This does not propose quantity changes. Fulfillment changes use the separate block 8 consent workflow below.

Private order notifications are visible only to their recipient. The scheduled dispatcher generates reminders no earlier than 24 and 48 hours after submission or an unanswered cancellation request, without modifying orders, stock or slot capacity. Required transactional mail is sent to verified recipient addresses, including when optional service email is disabled. Delivery is retried and recorded; an SMTP success followed by a database failure can still duplicate a message. Monitor job failures and delivery delays. Set `ORDER_SUPPORT_EMAIL` to a verified, monitored support address before enabling checkout: 48-hour notices show that address and offer an email link without automatically including order or personal data. When no address is configured, notices explicitly say that support contact details are unavailable. Production refuses to boot with checkout enabled and no support address. Email remains an external channel; confirm its operational and privacy procedures before production.

The retention job anonymizes operational order data five years after delivery, accepted cancellation or definitive refusal, unless an active hold suspends it. The client approved the refusal rule on 2026-11-16: the `refuse` event ending in `refused` starts the five-year period. Releasing a dispute hold does not restart that period. Separate manual payment-tracking records are retained for at least ten years from their event and until the order is eligible for anonymization; holds also suspend their deletion. Orders without a matching terminal event are retained rather than assigning an inferred retention date. Residual indirect identification through retained data requires review; no invoice retention is implemented.

The experimental checkout and order-action interfaces default to disabled in every environment, including test (`ORDER_CHECKOUT_ENABLED` unset or not `1`). Tests explicitly turn the flag on to exercise the flows. Production explicitly forces the flag to `false` and refuses to boot if `ORDER_CHECKOUT_ENABLED=1`, until all production gates are validated: verified support address, official commune import, log privacy checks, approved unit inventory, and verified backup. A configured support address alone does not authorize activation. After the client explicitly validates every gate and the block, a separate reviewed change must remove this production guard before any production enablement. The review requires visiting every page of items before confirmation; its signed summary travels in POST bodies, not URLs, and is revalidated between pages and at submission. Starting a new review replaces progress from the previous review in that browser session. The buyer can request cancellation, and the seller can confirm the original fulfillment terms, process the order, decide on cancellation and track manual payment. The seller's confirmation time is entered in Paris local time; ambiguous and nonexistent local times are rejected. Existing orders created before the workflow migration have no retroactive submission event.

## Fulfillment planning (block 8, closed by client)

Points include delivery instructions, frozen with the selected terms. Once a point or slot is committed, changing its location, mode, instructions or time range requires a new option rather than silently rewriting existing orders. Activation, deadlines and fees for future orders remain configurable. Capacity cannot be reduced below occupied places, including anonymized deliveries. Configuration history records changed field names, without address or instruction values.

After acceptance, the seller can propose another point/slot or final time with a reason. The buyer sees previous and proposed terms and must consent explicitly. Silence, refusal and withdrawal preserve current fulfillment and its occupied place. Proposals hold no target capacity. Buyer consent uses the existing workflow transaction and authorization: actor, session, shop, order, proposal, slots in ascending ID order, then target point. It checks the source revision and snapshot, current target configuration, final time within `[starts_at, ends_at)`, and a future final time. Moving to a different slot also revalidates activation, deadline and capacity. Failure rolls back everything; success transfers the place once without changing stock, contractual fees, totals or payment status. Adjusting only the final time within the same slot does not consume another place, even when that slot is full or closed to new orders.

The client approved pickup-to-delivery changes from `ready` on 2026-11-16: explicit buyer consent atomically resumes `preparing`, records the `ready` → `preparing` event, and requires seller dispatch before delivery. Both concerned parties receive application/email notifications explaining the resumed preparation. Refusal, silence, failed capacity checks or a later transaction failure preserve the original ready pickup. Before dispatch, the existing inverse delivery-to-pickup change preserves the current accepted/preparing status and subsequently requires pickup readiness. The client approved the post-dispatch mode-change restriction: both parties see an explanation, incompatible seller options and buyer acceptance buttons are hidden, and the locked server transaction rejects even proposals made before dispatch with a specific error. Same-mode changes remain subject to the existing consent checks. The seller can still contact the buyer individually through application/email notifications to agree a solution; the application does not reassign or cancel automatically. Block 8 is explicitly closed with its approved deferrals.

History and private application/email notifications record proposals and decisions; accepted changes notify both parties. The order's original summary is retained and operational views use confirmed effective terms. Cancellation or delivery voids pending proposals. Proposal addresses, instructions, links and reasons are anonymized with the order, subject to its dispute holds.

The seller can view orders for each slot and send an individual incident message to each concerned buyer through application/email notifications. This never changes fulfillment, stock or status automatically. Delivery failures remain visible in notification retry state; monitor queue failures and delays. SMS is an approved mandatory block 12 criterion (verified number, consent, provider); grouped fulfillment remains at blocks 10–11. The production checkout guard is unchanged.

## Professional customers (block 9, first increment)

The seller manages tenant-isolated organisations, multi-function contacts, addresses, contractual terms and explicit named-account permissions. Contacts are not accounts: neither a function nor a matching email grants access. Ordering, viewing one's own delivery notes and viewing invoice drafts are independent permissions. The invoice permission is reserved for the next implementation increment and currently grants no document access.

With the experimental checkout enabled outside production, the buyer selects the professional context and optional ordering/delivery/billing recipients from their authorised organisation. Professional prices reuse existing pricing priorities. Shop-serialized submission revalidates permissions, contacts and conditions, and signs their snapshot along with the amounts. Previously created individual orders remain untouched. Each personal account retains its own orders and payment tracking; no organisation-wide access to other contacts' orders is introduced.

Effective delivery of a new professional order creates one immutable `DeliveryNote` in the same transaction, using historical quantities/prices, effective fulfillment and the selected recipient snapshots, never current contact data. Its paginated HTML view is printable, identifies page count and global totals, and is prominently labelled **BROUILLON — NON ÉMIS**. Access requires shop ownership or order ownership plus the independent delivery permission. Revocation does not remove access to one's personal order history. A failure to create the note rolls back delivery, history and stock.

Monthly invoice preparation, versioning, document selection/concurrency and PDF generation are **not implemented yet** and remain required in block 9; HTML does not replace PDF. There is no fiscal issuance, tax inference or definitive invoice numbering. Accounting validation remains a final delivery gate. Monitor failed delivery transactions/notification jobs without logging customer or contact payloads. Application parameter filters cover professional record forms; hosting/proxy logging still requires the separate production gate.

Professional snapshots in operational orders/notes follow the existing five-year order anonymization and dispute holds. The proposed 36-month retention for professional records without orders and 12-month retention after explicit abandonment of an invoice draft are **unapproved**; no purge or default duration is configured for them. Block 9 remains open, block 10 has not started, and production checkout remains blocked.
