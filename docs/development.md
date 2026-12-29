# Development

How to change the code and see the change running: workflow, database (model, migrations, demo data), running the apps from the IDE, tests and code quality. The envs and their scripts (deploy, demo data, `db-*`, checks): [environments.md](environments.md). Design: [architecture.md](architecture.md).

## Development workflow

Your environment is an ordinary env named `dev` ([environments.md](environments.md#the-dev-env)): the same
scripts, containers and database as QA's and CI's envs. You write and debug the code in the IDE against its
database, and run it in its containers before a commit.

```powershell
./deploy/deploy.ps1 -Env dev           # once (and after a branch switch): database ee_dev, migrations, demo data, containers
# F5 on EphemeralEnvs.Api and EphemeralEnvs.Web (profile http), or:
dotnet run --project src/EphemeralEnvs.Api        # terminal 1 -> http://localhost:5136
dotnet watch --project src/EphemeralEnvs.Web      # terminal 2 -> http://localhost:5080 (watch: code changes without a restart)
# ... change code, debug ...
./deploy/deploy.ps1 -Env dev           # before a commit: the same code in containers -> http://dev.localhost:8080
```

Both apps from the IDE talk to the platform Postgres (`localhost:5442`, database `ee_dev`, see [Database](#database)),
so the IDE and `http://dev.localhost:8080` show the same data. Run only one of the apps to see how the other copes
without it (e.g. the Web with the API down).

Why the containers too: they run a Release build on Linux with `Production` settings behind Traefik, as on a server.
There is no debugger in them, and every change means an image rebuild (20-60 s against 2-3 s with `dotnet watch`),
so the IDE stays the place to write and debug code.

There is nothing to publish: no registry, no `dotnet publish` by hand. Images are built by Docker **from the source
files in the repo**; `dotnet build` on the host does not change the containers. Each Dockerfile copies only the
projects its app builds from, so a deploy compiles only the images whose sources changed (the rest comes from the
layer cache in seconds):

| Changed project | Rebuilt images |
|---|---|
| Web | `web` |
| Api, Application | `api` |
| Contracts | `api`, `web` |
| Domain, Data | `api`, `migrator` |
| DbTool (seed sets) | `migrator` |
| ServiceDefaults, `Directory.*.props` | all |

What to run after a change:

| You changed | IDE | Containers (`dev.localhost`) |
|---|---|---|
| Web / API / Application code | restart the app (or nothing with `dotnet watch`) | `deploy.ps1 -Env dev` |
| Domain model -> new migration (see [Change the model](#change-the-model-new-entity-column-index)) | `dotnet ef database update`, restart the API | `deploy.ps1 -Env dev` |
| New seed set (see [Add demo data](#add-demo-data)) | `deploy.ps1 -Env dev` | same |
| Switched branch | `deploy.ps1 -Env dev`; other migrations in `ee_dev`: then `db-reset.ps1 -Env dev` ([why](environments.md#the-dev-env)) | same |
| Data messed up while testing | `db-reset.ps1 -Env dev` (or `db-update.ps1 -Env dev -Restore`) | same |
| Anything | `dotnet test` before you commit | |

## Build

```powershell
dotnet tool restore
dotnet build
```

## Database

PostgreSQL, accessed through EF Core (`src/EphemeralEnvs.Data`). The schema is defined by **EF Core migrations** in
`src/EphemeralEnvs.Data/Migrations`, the demo data by **seed sets** in `src/EphemeralEnvs.DbTool/Seeding/Sets`.

**The applications never migrate or seed on startup** (not in `Development` either; no `EnsureCreated`). Both are
separate steps from the `migrator` image, the same locally (compose) and later in the deploy pipelines:

| Step | Command in the image | Configuration |
|---|---|---|
| migrate | `./efbundle --connection "<connection string>"` | — |
| seed | `dotnet EphemeralEnvs.DbTool.dll seed [--restore]` | `ConnectionStrings__Default`, `App__EnvironmentName` |
| backfill | `dotnet EphemeralEnvs.DbTool.dll backfill [name]` | `ConnectionStrings__Default`, `Backfill__BatchSize` (5000) |

The compose connection string has `GSS Encryption Mode=Disable`: there is no Kerberos here, and without it Npgsql in the
Linux images logs `Cannot load library libgssapi_krb5.so.2`.

### Connection from the IDE

The API in `Development` (`appsettings.Development.json`), `dotnet ef` (`DesignTimeDbContextFactory`) and a host-run
DbTool use the `dev` env's database:

```
Host=localhost;Port=5442;Database=ee_dev;Username=postgres;Password=postgres;Options=-c role=ee_dev
```

- The platform superuser `postgres` never changes its password, so the string is fixed. The env role's own password
  changes on every deploy and `db-reset`, that is why the IDE does not use it.
- `Options=-c role=ee_dev` makes every session act as the env role `ee_dev`: tables created by
  `dotnet ef database update` from the IDE belong to `ee_dev`, so the env's own `migrate` step can still alter them,
  and the rights are the ones the containers have. The read side adds its read-only option to the same `Options`, so
  it stays read-only in the IDE too.
- SQL clients (DBeaver, pgAdmin, Rider): `localhost:5442`, `postgres` / `postgres`, database `ee_dev`; run
  `SET ROLE ee_dev;` before you change the schema by hand. Without a client: `./deploy/db-connect.ps1 -Env dev -Psql`.
- Another database: `$env:ConnectionStrings__Default` for the API and DbTool, `$env:EE_DB` for `dotnet ef`.

### Change the model (new entity, column, index…)

Entities live in `EphemeralEnvs.Domain`, their mapping in `EphemeralEnvs.Data/Configurations`. The database never
builds itself from the model on startup, but you do not need a migration to see the tables either:

1. **While the model is still changing: look at the SQL, no database and no migration needed.**

   ```powershell
   dotnet tool restore                                        # once
   dotnet ef dbcontext script --project src/EphemeralEnvs.Data
   # CREATE TABLE products (id uuid NOT NULL, name character varying(200) NOT NULL, ...);
   ```

   It prints `CREATE TABLE` for the whole current model: the same tables, columns, types, keys and indexes
   `EnsureCreated` would make. Change the model, run it again, repeat.

2. **When the schema looks right: create the migration and apply it.**

   ```powershell
   dotnet ef migrations add AddCustomers --project src/EphemeralEnvs.Data
   dotnet ef database update --project src/EphemeralEnvs.Data   # applies it to ee_dev, as the role ee_dev
   ```

   Check the tables in the real database (see [Connection from the IDE](#connection-from-the-ide)) and read the
   generated migration: this is what previews and production will run. To see its SQL:
   `dotnet ef migrations script --project src/EphemeralEnvs.Data` (all migrations; add `<From> <To>` for a range).

3. **Something is wrong after it was applied: undo it, fix the model, go back to step 2.**

   ```powershell
   dotnet ef migrations remove --force --project src/EphemeralEnvs.Data   # reverts it in the local database, deletes its files
   ```

   Rework a migration as often as you like **until it is committed**; after that, a fix is a new migration.
   `dotnet ef` talks to `ee_dev` ([Connection from the IDE](#connection-from-the-ide)); `$env:EE_DB` overrides it.
   Instead of `--force` you can also delete the files with a plain `migrations remove`, then
   `deploy.ps1 -Env dev` and `db-reset.ps1 -Env dev`.

Why check the migration and not a database created from the model: the migration is what ships. It can differ from the
model's intent, e.g. a renamed property may come out as "drop column + add column", which loses the data. Only a
migration applied to a database with data (step 2) shows that.

Forgot the migration? `dotnet test` fails (`MigrationTests.Model_HasNoChangesWithoutMigration` in the architecture
tests, no Docker needed) when the model has changes that no migration contains. The same check by hand:

```powershell
dotnet ef migrations has-pending-model-changes --project src/EphemeralEnvs.Data
# No changes have been made to the model since the last migration.
```

Migration files are generated code: style rules do not apply to `Migrations/` (see `.editorconfig`).
`./deploy/deploy.ps1 -Env dev` applies new migrations too (through the `migrator` image, as every env does), so
the containers see them.

### Add demo data

Add a new class to `src/EphemeralEnvs.DbTool/Seeding/Sets/`. For example, once there is a `Customer` entity:

```csharp
internal sealed class Seed0002Customers : ISeedSet
{
    public string Name => "0002-customers";              // unique; sets run in ordinal order of their names

    public IEnumerable<object> Build() =>
    [
        Customer.CreateSeeded(Guid.Parse("0196a000-0000-7000-8000-000000000101"), "Acme"),   // fixed ids
    ];
}
```

- Sets are found by reflection: nothing to register. Objects are built **through the domain** (its invariants apply),
  so a new entity type needs no change in the runner, only a factory with an explicit id (like `Product.CreateSeeded`).
- **Never edit or rename a set that was applied somewhere**: it will not run there again (journal). New or changed demo
  data goes into a new set.
- A set is applied in one transaction. An object that is not an entity, or two objects with the same key, fail the
  set before anything is written (exit 1).
- `./deploy/deploy.ps1 -Env dev` applies the new set to `ee_dev`.

Run the seed from the host (e.g. under the debugger) against `ee_dev`:

```powershell
$env:ConnectionStrings__Default = 'Host=localhost;Port=5442;Database=ee_dev;Username=postgres;Password=postgres;Options=-c role=ee_dev'
$env:App__EnvironmentName = 'dev'
dotnet run --project src/EphemeralEnvs.DbTool -- seed            # or: seed --restore
```

### Backfills

A backfill fills a new column of **old rows**, in a release of its own after the one that writes the column (stage 4a, see
[migrations.md](migrations.md#the-rename-in-five-releases)). A class in `src/EphemeralEnvs.DbTool/Backfills` implementing
`IBackfill`; found by itself, journaled in `__db_tool_history` (kind `backfill`) when finished.

- It walks the table **by primary key** in batches (default 5000, one transaction each): locks stay short and every batch
  is an index range however much is already done.
- **Idempotent:** a run that was stopped starts again from the beginning and skips what is done. Two runs at once wait
  for each other (advisory lock).
- Run by the deploy **after** the apps are up, by every env, production included (`seed` still refuses production).
  For a table where that takes long: `deploy.ps1 -SkipBackfill`, then `./deploy/backfill.ps1 -Env <env>`.
- Delete the class in the release **before** the one that drops the column it reads (the one that stops writing it): the
  contract release may not change code outside `EphemeralEnvs.Data`, a fresh database has no old rows to fill, and the class
  would fail once the column is gone. With none left `backfill` does nothing and succeeds (the deploy runs it after every release). The tool also
  runs backfills registered in its host, which is how its tests have one of their own.

```powershell
dotnet run --project src/EphemeralEnvs.DbTool -- backfill            # or: backfill <name> (none is shipped now)
./deploy/backfill.ps1 -Env prod                                       # a deployed env, with progress
./deploy/backfill.ps1 -Env prod -BatchSize 1000 -BatchDelayMs 200     # gentler: smaller batches, a pause after each
```

The tool logs "rows to do" once, then after every batch the rows done of the total and the speed. `Backfill__BatchSize`
(default 5000) and `Backfill__BatchDelayMs` (default 0) are its settings. On a million rows (local machine): 200 batches,
28.6 s. To see what it does to the traffic, run `./deploy/load.ps1 -Env <env>` beside it: every 10 s it prints the
latency (average, p95, maximum) of its calls. The rows left, from another terminal:

```powershell
$env:DOCKER_CONTEXT = 'desktop-linux'
docker compose -p ee-platform -f deploy/platform/compose.yml exec -T postgres psql -U postgres -d ee_prod -tAc "SELECT count(*) FROM products WHERE title IS NULL"
```

## Run the API locally

Needs the `dev` env's database: `./deploy/deploy.ps1 -Env dev` (see [Development workflow](#development-workflow)).
In `Development` the API uses `appsettings.Development.json` -> `ee_dev` on `localhost:5442`
([Connection from the IDE](#connection-from-the-ide)); override it with the env var `ConnectionStrings__Default`.

```powershell
dotnet run --project src/EphemeralEnvs.Api        # http://localhost:5136
```

Endpoints (errors are returned as ProblemDetails, `application/problem+json`):

| Request | Result |
|---|---|
| `GET /products` | one page, newest first (default 50); `limit` or `cursor`, see [Product list paging](#product-list-paging) |
| `GET /products/{id}` | 200, or 404 if not found / not a GUID |
| `POST /products` `{"name":"Pen","price":1.50}` | 201 + `Location: /products/{id}`; 400 if `name` is empty/whitespace/longer than 200 or `price` is not in 0.01 … 9999999999999999.99 or has more than 2 decimal places (`1.005` → 400, `1.500` is fine) |
| `GET /products/stats` | count, average price, newest `CreatedAt`; **404** while flag `ProductStats` is off (`[FeatureGate]`; the operation is also hidden from Swagger) |
| `GET /features` | the flags the browser may know (`ClientFeatureFlags`), e.g. `{"productStats":false}`; other flags never appear |
| `GET /health/live` | 200 `Healthy` while the process answers; never checks the DB (a restart would not fix a DB outage) |
| `GET /health/ready` | 200 `Healthy` when the DB is reachable, 503 `Unhealthy` otherwise (deploy waits for it) |
| `GET` / `PUT` / `DELETE /chaos` | the chaos switch, only when `Chaos__Enabled=true` (otherwise 404): makes the API fail or slow on purpose, see below |
| `GET /swagger` | Swagger UI, only when `Swagger__Enabled=true` (otherwise 404); document at `/openapi/v1.json`, its description shows `Environment: <App__EnvironmentName>` |

```powershell
Invoke-RestMethod -Method Post http://localhost:5136/products -ContentType 'application/json' -Body '{"name":"Pen","price":1.50}'
Invoke-RestMethod http://localhost:5136/products
Invoke-RestMethod http://localhost:5136/health/ready
Start-Process http://localhost:5136/swagger
```

API configuration (env vars; `__` = section separator):

| Key | Default (`appsettings.json`) | `Development` | Meaning |
|---|---|---|---|
| `ConnectionStrings__Default` | — | `Host=localhost;Port=5442;Database=ee_dev;…` | PostgreSQL |
| `Cors__AllowedOrigins` | empty (no cross-origin calls) | `http://localhost:5080` | comma-separated origins of the Web; `*` is rejected at startup |
| `Swagger__Enabled` | `false` | `true` | a flag, not tied to the ASP.NET Core environment: a preview env runs as `Production` and can still show Swagger |
| `Resilience__Db__MaxRetryCount` / `Resilience__Db__MaxRetryDelay` | `3` / `00:00:01` | same | EF Core retries of transient DB errors (a connection killed by `db-reset`, a restart); `0` = off; an invalid value stops the start. The pause is exponential `(2^n − 1)` s with jitter, capped by `MaxRetryDelay`, the first retry is immediate. `/health/ready` does not retry. Not for `DbTool`. See [resilience.md](resilience.md) |
| `Chaos__Enabled` | `false` | `true` (and `true` in every env's compose file) | the `/chaos` endpoint and its middleware exist only when true; no authentication, so it must be off or protected on a server (stage 6a) |
| `App__EnvironmentName` | `unknown` | `local` | shown in the OpenAPI description (a preview env will use its branch slug) |

**Chaos switch** (stage R1): settings `failureRate` (0..1), `delayMs` (0..60000, added before handling), `statusCode`
(400..599, default 503) and `paths` (path prefixes, default `["/products"]`; `/chaos` and `/health` are never touched).
A `PUT` replaces all of them (fields left out fall back to the defaults, i.e. off); invalid values → 400 with field
errors and nothing changes. State is in memory **per API instance** (with `-ApiReplicas 2` a `PUT` reaches one replica)
and is off after a restart. An injected failure has the span tag `chaos.injected` (`failure` | `delay`) and a warning
in the log. In PowerShell use `curl.exe` (`Invoke-RestMethod` does not resolve `*.localhost`), the body through a pipe:

```powershell
'{"failureRate":0.3}' | curl.exe -s -X PUT http://dev-api.localhost:8080/chaos -H "Content-Type: application/json" -d '@-'
curl.exe -s http://dev-api.localhost:8080/chaos            # the current settings
curl.exe -s -X DELETE http://dev-api.localhost:8080/chaos  # off
```

**Logs** (set up once for every service in `EphemeralEnvs.ServiceDefaults`) go to stdout as JSON, one object per line, with `TraceId`/`SpanId`/`ParentId` of the request (an incoming
W3C `traceparent` header is continued). EF Core SQL commands are logged only in `Development` (in other environments
`/health/ready` would log `SELECT 1` on every probe). The same logs also go to the telemetry dashboard, linked to
their traces (see [Telemetry](#telemetry)).

Resilience (retries, timeouts, breaker) and the experiments with the chaos switch: [resilience.md](resilience.md).

## Product list paging

The list is a **keyset iterator**, not numbered pages.

```jsonc
// GET /products            (or ?limit=3: 1..200, default 50)
{ "items": [ /* newest first */ ], "newerCursor": null, "olderCursor": "b3w2Mzg..." }
// GET /products?cursor=b3w2Mzg...
{ "items": [ /* ... */ ], "newerCursor": "bnw2Mzg...", "olderCursor": null }
```

- A cursor is an opaque string: send it back as it is. It carries the direction, the position (`created_at`, `id`) and
  the page size, so `limit` and `cursor` together are a 400, and so is a string that is not a cursor.
- `null` = nothing in that direction: no link, no button. There is no total count and no `COUNT` query: the API reads one
  row more than the page to know whether there is more.
- Order and seek are on (`created_at`, `id`), compared as one row (`(created_at, id) < (...)`) and backed by the index
  `ix_products_created_at_id`, so a deep page costs the same as the first one (one query), and products added while you
  page do not shift or repeat what you saw. `id` breaks ties of equal `created_at`.
- One exception, going **newer**: if fewer than a page is left above the cursor (for example one product added while you
  were reading), you get the full newest page instead. It repeats some of what you just saw; right for a list a person
  reads, wrong for a client that must process each row exactly once.
- Why not `page=N` (offset): it repeats rows while products are being added and reads everything it skips.
- Web and widget: "Newest", "Newer", "Older", straight from the cursors; neither knows how the API pages. The
  server-side page redirects to the newest on a rejected cursor.

## Run the Web locally

Needs the API running (see above). In `Development` the Web listens on `http://localhost:5080` (the origin the API's
`Development` CORS allows) and calls the API at `http://localhost:5136`. Both projects have only an `http` launch
profile (Visual Studio / Rider use it too): TLS is terminated by the reverse proxy in deployed environments, and a Web
served from another origin (e.g. `https://localhost:7004`) would be refused by CORS, so the widget would show
"API is unavailable".

```powershell
dotnet run --project src/EphemeralEnvs.Api        # terminal 1
dotnet run --project src/EphemeralEnvs.Web        # terminal 2 → http://localhost:5080
```

| Page | What it shows |
|---|---|
| `/` (Server-side) | product list fetched **by the server** through a typed `HttpClient` (`Api__InternalBaseUrl`) through the standard resilience pipeline (timeouts, retries for GET, circuit breaker; the `Resilience__Http__*` row below). API down, hanging or the breaker open → the page still renders with "API is unavailable right now. (trace …)" and a warning in the log |
| `/Home/Widget` | the same list plus an "add product" form, rendered by `wwwroot/js/widget.js`, which calls the API **from the browser** (`Api__PublicBaseUrl`, CORS). Validation errors (ProblemDetails `title` + every field error) are shown inline; API down → "API is unavailable" |
| `/Home/Create` ("Add (form)") | classic server-side form: the browser posts **to the Web** (antiforgery token required for every POST), the Web calls the API (`Api__InternalBaseUrl`); field errors from the API's ValidationProblemDetails are shown next to the fields; success → back to `/` |

The footer of every page shows `Environment: <App__EnvironmentName> · <host name>` (in Docker the host name is the
container id, so with several replicas you see which one rendered the page).

Web configuration (env vars):

| Key | Default (`appsettings.json`) | `Development` | Env `<env>` (`deploy/env/compose.yml`) | Meaning |
|---|---|---|---|---|
| `Api__InternalBaseUrl` | — (required) | `http://localhost:5136` | `http://<env>-api:8080` | API address for server-side calls (inside the Docker network) |
| `Api__PublicBaseUrl` | — (required) | `http://localhost:5136` | `http://<env>-api.localhost:8080` | API address for the browser; written at runtime into `<meta name="api-base-url">`, so the image has no build-time config |
| `Resilience__Http__*` | total timeout 5 s, attempt 1.5 s, 2 retries (GET only), breaker 50 % / 5 calls / 30 s, open 15 s | same | same | the standard resilience pipeline of every `HttpClient` (`HttpStandardResilienceOptions`), e.g. `Resilience__Http__Retry__MaxRetryAttempts=1`. The page waits for the total timeout, so keep total ≥ attempts × attempt timeout + pauses. Replaces `Api__TimeoutSeconds`: an env file that still sets it is ignored |
| `App__EnvironmentName` | `unknown` | `local` | `<env>` | shown in the footer |
| `DataProtection__KeysPath` | — | — | `/keys` | directory for the Data Protection keys (antiforgery token/cookie). Unset → ASP.NET Core defaults (on Windows the user profile; in a container a folder inside the container, so **each replica has its own keys** and a form rendered by one fails with 400 on another). Branch environments (stage 2) set `/keys`, a volume shared by the env's Web replicas; the image creates `/keys` owned by the app user |

Both `Api__*` URLs must be absolute; otherwise the Web stops at startup (`ValidateOnStart`),
not on the first request. Logs are the same JSON format as the API's (both call `builder.AddServiceDefaults()`; an architecture test
checks that every service does).

## Telemetry

`builder.AddServiceDefaults()` (`src/EphemeralEnvs.ServiceDefaults`) adds OpenTelemetry to every service that calls
it (Api, Web, DbTool):

- **Traces**: incoming requests (not `/health/*`), `HttpClient` calls, Npgsql commands (Npgsql's own `ActivitySource`
  "Npgsql"; EF Core goes through it), with exceptions recorded on the failing step.
- **Logs**: the OpenTelemetry logger next to the JSON console (console output unchanged).
- **Metrics**: ASP.NET Core, `HttpClient`, .NET runtime, Npgsql, Polly (resilience events).
- **Resource**: `service.name` = the application name, `deployment.environment.name` = `App:EnvironmentName`.
- **Export** over OTLP only when `OTEL_EXPORTER_OTLP_ENDPOINT` is set (`ServiceDefaultsExtensions.IsOtlpExportEnabled`).
  The providers are registered anyway, so every request has a trace id (tests included). A dashboard that is down
  costs nothing: the apps keep working and the console stays quiet.

Where the endpoint comes from:

| Run | `OTEL_EXPORTER_OTLP_ENDPOINT` |
|---|---|
| Env containers (`api`, `web`, `seed`) | `http://otel:4317` (`deploy/env/compose.yml`) |
| IDE / `dotnet run` with the `http` profile | `http://localhost:4317` (`Properties/launchSettings.json` of Api and Web) |
| Tests, or to turn export off | not set: remove or clear it in the launch profile |

The dashboard and how to find a failed request by its trace id: [environments.md](environments.md#telemetry-traces-logs-metrics).

In code:

- **Error messages show the trace id**: the Web's "unavailable" messages through
  `TraceText.WithTraceId(message, Activity.Current)` (`src/EphemeralEnvs.Web/Infrastructure`); the widget appends the
  trace id of the call it made (it sends a new `traceparent` per call), only when the API answered: a call no service
  received has no trace. Shown in every env, production included
  ([decisions](decisions.md)).
- **Own spans**: a short-lived tool starts its host so the providers exist and are flushed on exit, and wraps its
  command in one span from its own `ActivitySource` (DbTool: `EphemeralEnvs.DbTool`, span `seed`), so the run is one
  trace instead of one per SQL command.
- **Tests**: capture spans with `services.ConfigureOpenTelemetryTracerProvider(b => b.AddInMemoryExporter(list))`
  (`TracingTests`). The `ActivitySource`s are process-wide, so a test sends its own `traceparent` and looks only at
  that trace: tests running in parallel would otherwise leak spans into the list.

## Feature flags

Flags come from the configuration section `FeatureManagement` ([Microsoft.FeatureManagement](https://learn.microsoft.com/azure/azure-app-configuration/feature-management-dotnet-reference)),
so anything that sets configuration sets a flag: `appsettings*.json`, or an env var `FeatureManagement__<Name>=true`.
The rules are in [architecture.md](architecture.md#feature-flags); per-env flags: [environments.md](environments.md#feature-flags).

### Add a flag

1. A constant in `src/EphemeralEnvs.Contracts/FeatureFlags.cs` (`public const string MyFlag = "MyFlag";`). Code uses
   only the constant, never the string.
2. `"MyFlag": false` under `FeatureManagement` in the `appsettings.json` of **each app that reads it** (Api, Web or
   both). `deploy.ps1 -Flags` accepts a name only for the apps that declare it.
3. Use it: Api endpoint `[FeatureGate(FeatureFlags.MyFlag)]` (404 when off); Web view
   `<feature name="@FeatureFlags.MyFlag">...</feature>`; anywhere else inject `IFeatureManager` and call
   `IsEnabledAsync(FeatureFlags.MyFlag)`.
4. The browser needs it? Add it to `ClientFeatureFlags.Names` (Api) so `GET /features` returns it. The UI only
   follows the flag; the API still enforces it.
5. Tests with the flag on **and** off: set it through configuration in the factory (`FeatureManagement:MyFlag` =
   `"true"`/`"false"`; see `FeatureFlagPageTests` and the Api's stats tests).

`ArchitectureTests.FeatureFlagTests` checks both directions: every key under `FeatureManagement` in the Api and Web
`appsettings.json` has a constant (the tests find the constants by reflection, there is no list to update), and
every constant is declared by at least one app.

### Run with a flag from the IDE

An env var in the launch profile or the shell, before `dotnet run`:

```powershell
$env:FeatureManagement__ProductStats = 'true'
dotnet run --project src/EphemeralEnvs.Api
```

Or put the section into `appsettings.Development.json` of that app (do not commit it). Flags are read per request,
so editing a json file of a running app switches the flag without a restart. In containers:
`./deploy/deploy.ps1 -Env dev -Flags ProductStats` ([environments.md](environments.md#feature-flags)).

### Retire a flag

A flag is temporary: once the feature is on everywhere, remove it. The repo shows the whole cycle once, flag
`ProductCount`, one commit per step (`f4fa363`, `3247a08`, `c5920ab`):

1. **Introduce:** default `false`, the feature behind the flag, tests on and off.
2. **Release:** default `true` in `appsettings.json`, nothing else. `-Flags MyFlag=false` is the kill switch.
3. **Retire:** remove the check (the feature stays, always on), the constant, the `appsettings.json` entries and the
   "off" test, in one commit.

Leftovers are caught: a config entry without a constant fails `FeatureFlagTests`
(`FeatureManagement:MyFlag has no constant in FeatureFlags (retired flag left in config?)`), a constant without a
config entry fails it too, and `deploy.ps1 -Flags MyFlag` stops with `Unknown flag 'MyFlag'`.

## Tests

Five test projects; `dotnet test` runs all of them:

- `EphemeralEnvs.Domain.Tests` and `EphemeralEnvs.ArchitectureTests`: fast, no Docker. The architecture tests also fail
when the EF model was changed without a migration.
- `tests/EphemeralEnvs.Api.Tests`: API integration tests. The API runs in memory (`WebApplicationFactory`)
against a real, throwaway PostgreSQL 17 container started by [Testcontainers](https://dotnet.testcontainers.org/)
(one container per test class, migrations applied by the fixture, removed after the run).
- `tests/EphemeralEnvs.DbTool.Tests`: seed runner, seed set catalog and the CLI (exit codes, guard, `--restore`).
One PostgreSQL container for the whole project (xUnit collection fixture), a fresh migrated database per test.
- `tests/EphemeralEnvs.Web.Tests`: the Web in memory (`WebApplicationFactory`), the API replaced by a stub
`HttpMessageHandler` (`WebFactory`); no Docker. The server-side form `/Home/Create`: antiforgery token required,
API call, field errors from the API's ValidationProblemDetails, API unavailable; the product list with each flag on
and off (`FeatureFlagPageTests`).

The Docker-based tests need Docker running.

```powershell
dotnet test
```

No Docker settings are needed. On Windows the fixtures (`PostgresFixture`, `PostgresDatabaseFixture`) always use Docker Desktop's
**Linux engine** (`npipe://./pipe/dockerDesktopLinuxEngine`) when it exists, even if Docker Desktop is switched
to Windows containers. Elsewhere (Linux CI, macOS) Testcontainers auto-detects Docker; an explicit `DOCKER_HOST`
always wins.

> Do not set `DOCKER_HOST` in your shell for the tests: the Docker CLI expects `npipe:////./pipe/...` (4 slashes),
> Testcontainers expects `npipe://./pipe/...` (2 slashes), so one value breaks the other. Use `DOCKER_CONTEXT`
> for the CLI (see [Prerequisites](../README.md#prerequisites)).

### Script tests (Pester)

The PowerShell module of the multi-env scripts (`deploy/lib/EphemeralEnvs.Deploy.psm1`) has unit tests in
`tests/deploy/` (env name rules, database name, password, which images `prune-images.ps1` removes). The scripts
themselves are described in [environments.md](environments.md). They need **PowerShell 7.2+** and **Pester 6.2.0** (the version CI installs; 5.5+ also works)
(Windows ships Pester 3.4, which cannot run them). One-time install:

```powershell
Install-Module Pester -RequiredVersion 6.2.0 -Scope CurrentUser -Force -SkipPublisherCheck
```

Run:

```powershell
pwsh -NoProfile -c "Invoke-Pester tests/deploy -Output Detailed"
```

CI runs them with `./tools/script-tests.ps1` (job `script-tests`); the script exits with 1 on a failed test, a test
file that does not load, or when no test ran.

`tests/deploy/ApiContract*.Tests.ps1` (the contract check) run the real oasdiff image (pinned by digest in
`tools/lib/EphemeralEnvs.ApiContract.psm1`), so they **need Docker**; the others do not.

`dotnet test` does not run them. Keep `.ps1`/`.psm1` files **ASCII-only**: Windows PowerShell 5.1 reads BOM-less
files as cp1252, so a `→` in a string breaks the script.

## API tests with Bruno

`tests/bruno` is a [Bruno](https://www.usebruno.com) collection (OpenCollection YAML) that checks a **deployed** env from the
outside: health, features, products. It complements the xUnit tests (those run the code in memory). Every request has
assertions, so the command line run is a test run: a failed assertion or an unreachable env gives a non-zero exit code.

```powershell
./deploy/deploy.ps1 -Env dev          # the env under test must be running
cd tests/bruno
npm ci                                 # once: installs the pinned @usebruno/cli (Node is needed)
cp .env.example .env                   # once: then put any fake value into QA_TOKEN (see "Secrets" below)
npm test                               # bru run --env dev
```

| Folder | Requests | Checks |
|---|---|---|
| `auth` | qa token present | `QA_TOKEN` is provided (see "Secrets" below) |
| `health` | live, ready | 200, `Healthy` |
| `features` | get features | 200, `productStats` is a boolean |
| `products` | list, list older | a page of 3, newest first, with `olderCursor`; following it continues without overlap |
| `products` | get seeded | a seeded product by id: name and price |
| `products` | get unknown, get not a guid | the API's 404 (`status` in the body, so a wrong host does not pass) |
| `products` | create valid, get created | 201 with `Location`; the new product reads back (its id travels in the runtime variable `createdId`, so run them in order) |
| `products` | create invalid | 400 with errors for `Name` and `Price` |
| `products` | stats | matches `productStats` from `get features`: on -> 200 (`count` >= 5), off -> 404; run alone it accepts either |

**Only point it at a disposable env.** `create valid` writes: every run leaves one `Bruno smoke ...` product behind. For the
same reason no check expects exactly five products, so runs can be repeated on the same env. Never run the collection
against a shared env; `./deploy/db-reset.ps1 -Env <env>` brings an env back to the seeded data.

- **Against the server:** every env there asks for the password. The collection sends HTTP Basic from `BASIC_AUTH_USER`
  and `BASIC_AUTH_PASSWORD` (in `.env` or the environment; locally the apps ignore the header), and the reports skip the
  `Authorization` header. Command: [environments.md](environments.md#server-hetzner).
- **In the Bruno app:** *Open Collection* -> `tests/bruno`, pick the environment `dev` (the env's containers) or `ide` (the API
  you run from the IDE or `dotnet run`, `http://localhost:5136`), send a request or run the folder.
- **API from the IDE:** `npx bru run --env ide --reporter-skip-headers X-QA-Token`. Docker is not needed for Bruno itself: the CLI runs on your machine and calls any URL.
- **Another env:** the collection has no URLs of its own, only variables. The `dev` env file sets `baseUrl` and `apiHost`; for
  another env pass both: `npm test -- --env-var baseUrl=<url to connect to> --env-var apiHost=<host name of the API>`.
  Do not add an environment file per preview: a preview's URL is an argument of the run.
- **Why `127.0.0.1` and a `Host` header (container envs only):** Node (so the Bruno CLI) cannot resolve `*.localhost` on Windows,
  while the browser and `curl.exe` can. The `ide` env needs neither (`localhost` resolves). The `dev` file connects to `127.0.0.1:8080` and the collection sets the `Host` header to `apiHost`, so Traefik
  routes it as it would `dev-api.localhost:8080`. With real DNS (a server) `baseUrl` and `apiHost` name the same host.
- **Reports:** `npm test -- --reporter-junit results.xml` for a CI test report (only `results*.xml`, `results*.json` and `results*.html` are git-ignored: name reports `results*`).
- `npm audit` reports findings in the CLI's dependencies; it is a dev tool (`npm audit --omit=dev` is clean) and does not ship.

### Secrets

Every request sends `X-QA-Token: {{process.env.QA_TOKEN}}`. The API ignores it today: it stands in for the real
credential a server env will need (stage 6a). `auth/qa token present` fails and names the variable when it is missing, so
a forgotten secret is a red run, not a silent one. (Without the variable Bruno sends the placeholder text itself, which
is why the test rejects `{{` and not only an empty value.)

| Where the value lives | Works with | Use it for |
|---|---|---|
| `tests/bruno/.env` (git-ignored, copied from `.env.example`) | CLI and app, as `{{process.env.QA_TOKEN}}` | **local runs** |
| Environment variable of the process | CLI, as `{{process.env.QA_TOKEN}}` | **CI**: from the pipeline's secret store |
| Bruno's "secret" variable of an environment | app only: the value is kept on your machine, not in the files, so the CLI does not see it | not used here |

- Bruno reads only `tests/bruno/.env` (the name and place are fixed). Every `.env*` file there except `.env.example` is
  git-ignored.
- `.env` **wins over** a real environment variable of the same name. If `$env:QA_TOKEN` seems ignored, look for `.env`.
- `--env-var QA_TOKEN=...` does not reach `{{process.env.QA_TOKEN}}` (it only defines `{{QA_TOKEN}}`), and a value on the
  command line ends up in shell history and process lists.
- In a pipeline (generic, not wired yet; the secret syntax is GitHub Actions'):

  ```yaml
  - run: npm ci && npm test -- --env-var "baseUrl=$API_URL" --env-var "apiHost=$API_HOST" --reporter-junit results.xml
    working-directory: tests/bruno
    env:
      API_URL: https://api.pr-123.example.com    # the env under test; without these the run targets the local `dev`
      API_HOST: api.pr-123.example.com
      QA_TOKEN: ${{ secrets.QA_TOKEN }}
  ```

- **Reports can leak the token.** JUnit and the console do not contain it, but the JSON and HTML reports include request
  headers (HTML base64-encoded, so a text search finds nothing); only values from `.env` are masked. `npm test` therefore
  passes `--reporter-skip-headers X-QA-Token`; keep that flag if you call `bru run` yourself and write a report.

## API contract snapshot

`docs/api/openapi.json` is the committed copy of the API's OpenAPI document. **Every build of the API rewrites it**
(`dotnet build`, `dotnet test`, F5), so after an API change just review its diff (it is what clients see) and commit it
with the change. CI builds again and fails (job `build-test`) when the committed file differs.

- Generated by `Microsoft.Extensions.ApiDescription.Server`, which runs `Program.cs`; for that run
  `Infrastructure/ContractDocument` fixes the inputs: environment `contract-snapshot`, every feature flag on, `/chaos` off.
- Hot reload (`dotnet watch`) does not rewrite it: a normal build does.
- Docker images are published with `OpenApiGenerateDocuments=false`.

Does the change break clients of `master`? (Docker needed.) What fails, how to allow a break on purpose and what the
check does not see: [api-contract.md](api-contract.md).

```powershell
./tools/api-contract-check.ps1 -BaseRef master
```

## CI and pull requests

One change = one branch = one pull request (also each release step of a schema change, stage 4a):

```powershell
git switch -c feature/<name>          # from an up-to-date master
# ... work, commit ...
git push -u github feature/<name>
gh pr create --base master            # or the "Compare & pull request" button on GitHub
# merge after the checks are green, then: git switch master; git pull
```

`.github/workflows/ci.yml` runs on every pull request and on every push to `master`. Job `migration-safety` checks the
branch's new migrations ([migrations.md](migrations.md#migration-safety-static)); a step of it runs Squawk on their SQL (warnings only); job `old-version-compat` runs the
previous API on the new schema ([how](migrations.md#old-version-compat-the-previous-version-for-real)); job
`api-contract` fails on a change that breaks clients of the API ([how](api-contract.md)); job `infra-checks` checks the
Terraform of the server ([how](#infrastructure-checks)); job `image-checks` lints the Dockerfiles, builds the images and scans them ([how](#image-checks)); job `script-analysis` runs PSScriptAnalyzer on the scripts ([how](#code-quality)); job `script-tests` runs the Pester tests of the deploy scripts
(`./tools/script-tests.ps1`, fails also when no test ran; becomes required once you add it to the ruleset). Job `build-test` on
`ubuntu-latest`: `dotnet build -c Release` (warnings are errors), the [API contract snapshot](#api-contract-snapshot)
matches the code, `dotnet test` with coverage (Testcontainers starts PostgreSQL on
the runner; the coverage summary is in the run's summary, no threshold) and, last, `dotnet format --verify-no-changes`.
Nothing is deployed. Run the same locally:

```powershell
dotnet build EphemeralEnvs.slnx -c Release
dotnet test EphemeralEnvs.slnx -c Release --no-build
./tools/coverage.ps1                 # the tests again, with coverage: artifacts/coverage/report/index.html
dotnet format --verify-no-changes   # `dotnet format` fixes
```

- A failed run: open it from the PR, or `gh run view --log-failed`.
- Not in CI yet: Bruno (stage 4a part 2).
- A PR is also reviewed by AI, an experiment that never blocks the merge: Claude on every push of a same-repository PR that is not a draft, not Dependabot's and not docs-only, and CodeRabbit next to it ([ai-review.md](ai-review.md)).
- A new PR gets the description template `.github/pull_request_template.md` and a review request from `.github/CODEOWNERS`.
- **Green does not mean safe to release**: the job knows nothing about the version already running (stage 4a shows this).

**Protect `master`** (once, on GitHub, after the first run so the check can be picked): repository **Settings -> Rules ->
Rulesets -> New branch ruleset**; enforcement **Active**; target **Include default branch**; turn on **Require a pull
request before merging** (0 approvals: you are alone) and **Require status checks to pass** with the checks `build-test`, `migration-safety`, `old-version-compat`, `api-contract`, `script-tests` and `script-analysis`, and tick **Require branches to be up to date
before merging** (why: [migrations.md](migrations.md#what-is-the-base)).
Leave the bypass list empty, otherwise you can still push straight to `master`.

### Dependabot

`.github/dependabot.yml` proposes updates of actions, NuGet packages, the Bruno CLI (npm) and the base images of the
Dockerfiles: weekly, minor and patch in one PR per ecosystem, a major in its own, nothing younger than 7 days. A new major of
the base images and of the NuGet packages is not proposed: moving to a new .NET is a change of the images, the target framework, `global.json` and the Microsoft.* packages together (their 11.x builds only with .NET 11). The ignore covers every NuGet package, not only Microsoft.*: majors of `xunit`, `coverlet` and the rest
are taken by hand, and nothing reminds you, so now and then look at what they are pinned to. State and
logs: **Insights -> Dependency graph -> Dependabot** (there is also "Check for updates" to not wait for the week).

On its PRs the CI runs as usual; the preview jobs and the Claude review are skipped (no secrets, on purpose). How to treat one:

- **Minor and patch of actions (except the Claude action) or NuGet, checks green:** read the list of changes in the description, merge.
- **Docker images:** `image-checks` builds and scans them, so green proves the image builds and that Trivy found no unexcepted fixable HIGH or CRITICAL
  vulnerability; it does not prove how it behaves when it runs. Read the diff, then **Actions -> preview -> Run workflow** on its
  branch, and merge when the deploy and its smoke test pass.
- **The Bruno CLI: green proves nothing**, no check runs the new Bruno. The same: read the diff, run the preview, merge when it passes.
- **The Claude action (`anthropics/claude-code-action`), while its review is switched on: green proves nothing**, the review skips Dependabot PRs, so the new revision
  does not run before the merge. Read the diff and the release notes; its first run is the next PR with code, with the API key and a
  PR-write token. If that review breaks, revert the pin.
- **Major:** read the release notes first. Close it if you don't want that major now.
- **Red:** the update breaks something. Fix it in that branch or close the PR; nothing depends on merging it.
- Run workflow on such a branch runs the new versions of the packages next to the preview secrets, hence the diff first. The env
  is not removed when the PR is closed (the preview jobs skip these PRs): destroy it with the button, or the nightly cleanup does.

Not covered: Docker images pinned by digest inside `tools/*.ps1`.

### CodeQL

GitHub's code scanning (C#, JavaScript, the workflows), by **default setup**: no file in the repo. Switched on in
**Settings -> Advanced Security -> Code scanning -> CodeQL analysis -> Set up -> Default**. It scans pull requests and
`master`; findings are in **Security -> Code scanning**, each with the path of the data through the code. Informational:
it is not a required check.

### Infrastructure checks

`./tools/infra-check.ps1` checks `infra/hetzner/` ([server.md](server.md)) without any Hetzner account: `terraform fmt
-check`, `init` + `validate`, `terraform test` (mock providers), tflint and a Trivy scan for misconfigurations. Each
tool is a Docker image pinned by digest (the script says how to update them), run on a throwaway copy of the folder:
your `.terraform`, state and `terraform.tfvars` are not read. Needs Docker and network; stops at the first failure
(on GitHub with an error annotation). Job `infra-checks` runs the same script on every pull request; it is not a
required check, add it in the ruleset when you want it to be.
Trivy has no rules for Hetzner, so it finds little in this Terraform today; it is here for Dockerfiles and
Kubernetes manifests that may join `infra/`.

### Preview workflow

`preview.yml` and the scripts it calls (`deploy/ci/*`, `deploy/lib/EphemeralEnvs.Ci.psm1`) are tested without GitHub:
`tests/deploy/PreviewWorkflow.Tests.ps1` (the security rules of the YAML), `Ci.Tests.ps1` (comment text, name checks).
The workflow itself can only be tried on GitHub, and the **Run workflow** button exists once the file is on `master`.
A change to the destroy path takes effect for closed PRs only after it is merged (destroy uses the base branch scripts).
How to use it: [environments.md](environments.md#preview-from-github).

### Workflow checks

`./tools/workflow-check.ps1` checks `.github/workflows` with two tools, each a Docker image pinned by digest:

- [actionlint](https://github.com/rhysd/actionlint): syntax, expressions, shell steps.
- [zizmor](https://docs.zizmor.sh): security (actions not pinned by SHA, template injection, excessive permissions, a token
  left after checkout). Offline. Every finding has a link to its explanation.

Both always run, and either one fails the script. Job `workflow-checks` runs it on every pull request.

- **A zizmor finding that is wrong for one place:** `# zizmor: ignore[rule-name]` at the end of that line, with the reason.
- **An action is pinned as** `owner/repo@<commit SHA> # vX.Y.Z` (checked by `tests/deploy/WorkflowPins.Tests.ps1` too). Dependabot
  updates both parts. By hand: `gh api repos/<owner>/<repo>/commits/<tag> -q .sha`.
- **A new version of actionlint or zizmor** is by hand (Dependabot does not read scripts): see the comment above the images
  in the script.

### Image checks

`./tools/image-check.ps1` checks the three Dockerfiles of `src/` and the images they build (needs Docker and network; the
first run downloads Trivy's vulnerability database). Each tool is a Docker image pinned by digest, and all steps always run:

- [hadolint](https://github.com/hadolint/hadolint) on the Dockerfiles. A finding of warning level or above fails
  (`.hadolint.yaml`); info is printed only (today: `DL3066`, `DL3059`, `SC2086`).
- A **build** of `api`, `web` and `migrator` (`ee-scan/<name>:ci`), as deploy builds them, with `--pull`: the newest base
  image, as on a CI runner, not an old copy on your machine (an old copy shows vulnerabilities that are already fixed).
- [Trivy](https://trivy.dev) on each image, read from a `docker save` tar (no Docker socket in its container). It fails on
  a HIGH or CRITICAL vulnerability **that has a fix** and is not an exception of `.trivyignore.yaml`; one without a fix is not reported.

Job `image-checks` runs the same script on every pull request, Dependabot's too (no secrets). It is a **required check** in the
ruleset `protect-master` (added on 2026-12-29).

- **hadolint, one place is wrong:** `# hadolint ignore=DLxxxx` in that Dockerfile, with the reason on the line above.
- **Trivy, a vulnerability that does not matter here:** an entry in `.trivyignore.yaml` at the repo root, each with a
  `statement` and an `expired_at` date (a test checks both). After the date the entry stops working and the check is red
  again, so the reasoning is looked at once more. The statement must say what in our code would have to call the
  vulnerable part, not "not relevant"; it is a judgement, not a proof.

  ```yaml
  vulnerabilities:
    - id: CVE-2026-00000
      statement: The vulnerable function is in the HTTP/2 server; our Kestrel does not enable HTTP/2.
      expired_at: 2027-03-01
  ```
- **A PR is red because of a new CVE in a base image**, with no change of its own: rebuild once the newer base image is out
  (usually a few days), or add an exception as above.
- **A new version of hadolint or Trivy:** by hand, see the comment above the images in the script (keep the Trivy image the
  same as in `tools/infra-check.ps1`).

Security rules of the preview workflow (no `${{ }}` inside `run:`, no `pull_request_target`, fork guard,
minimal permissions, no token persisted, Bruno installed without lifecycle scripts) are pinned by
`tests/deploy/PreviewWorkflow.Tests.ps1`; change the workflow, not these tests, when one fails.

## Code quality

The rules live in `Directory.Build.props` and `.editorconfig` and are enforced **at build time**:

- **Any warning fails the build** (`TreatWarningsAsErrors`): compiler warnings, the .NET analyzers
  (`AnalysisLevel=latest-recommended`) and code-style rules from `.editorconfig` (`EnforceCodeStyleInBuild`).
  Examples: unnecessary `using` (IDE0005), missing braces, block-scoped namespaces, private fields not
  named `_camelCase`.
- **Vulnerable NuGet packages fail restore/build** (`NuGetAuditMode=all`, level `moderate`, including
  transitive packages).
- Package versions are managed centrally in `Directory.Packages.props`; `.csproj` files reference packages
  without a version. Transitive pinning is on, so a `PackageVersion` entry also pins indirect dependencies
  (used to keep all EF Core assemblies on one patch version). MSBuild warnings (e.g. MSB3277 version
  conflicts) also fail the build.
- Line endings are LF everywhere (`.editorconfig` + `.gitattributes`), because CI runs on Linux.
- **Two more C# analyzers** (stage 5a B1, `Directory.Packages.props`, version-pinned, in every project):
  Meziantou.Analyzer (`MA*`: culture and comparison, regex timeouts, async, disposal) and Roslynator.Analyzers (`RCS*`:
  simplifications, argument order, read-only members). On top, the built-in `CA2100` (SQL built from strings) and `CA5394`
  (insecure `Random`). Their formatting part is not used: `dotnet format` stays the only formatter.
- **A rule is switched off only in `.editorconfig`** (`dotnet_diagnostic.<Id>.severity = none`, in the block "Analyzers
  (stage 5a B1)", with a comment). The test `tests/deploy/AnalyzerConfig.Tests.ps1` holds the closed list of switched-off
  `MA`/`RCS`/`CA` rules with a reason for each: a new switch-off without a line there fails the test (severity `none`, `silent` or `suggestion`, a lowered `category-*`, or `roslynator_analyzers.enabled_by_default = false`), so it is a visible decision. `NoWarn` and `#pragma` are not watched.
- **One wrong finding in one place** gets `[SuppressMessage("Category", "RuleId", Justification = "why")]`, never a switch-off.
- **PowerShell:** `./tools/script-analysis.ps1` runs PSScriptAnalyzer (`Install-Module PSScriptAnalyzer -RequiredVersion 1.25.0
  -Scope CurrentUser`) on `deploy/`, `tools/` and `tests/deploy/`; Warning and Error fail, and so does "no script found". The
  excluded rules, each with a reason, are in `tools/PSScriptAnalyzerSettings.psd1`; one place is excused with
  `[Diagnostics.CodeAnalysis.SuppressMessageAttribute('RuleName', '', Justification = '...')]`. CI job: `script-analysis`.
- **Not caught by any of this** (CodeQL, stage 5b, and AI review, stage 5a B2): injection through data flow, XSS, a missing owner check.

Check formatting the same way CI will:

```powershell
dotnet format --verify-no-changes   # exit code 0 = OK
dotnet format                       # auto-fix
```
