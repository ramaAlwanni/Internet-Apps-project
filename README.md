<div align="center">

<img src="https://img.shields.io/badge/Internet%20Apps-E--Commerce%20Platform-blue?style=for-the-badge&logo=shopify&logoColor=white" alt="Internet Apps E-Commerce Platform"/>

# Internet Apps E-Commerce Platform

### A modular e-commerce application with a Laravel API and React frontend

[![Laravel](https://img.shields.io/badge/Laravel-12.x-FF2D20?style=flat-square&logo=laravel&logoColor=white)](https://laravel.com)
[![PHP](https://img.shields.io/badge/PHP-8.2+-777BB4?style=flat-square&logo=php&logoColor=white)](https://www.php.net)
[![React](https://img.shields.io/badge/React-19.x-61DAFB?style=flat-square&logo=react&logoColor=black)](https://react.dev)
[![MySQL](https://img.shields.io/badge/MySQL-8.4-4479A1?style=flat-square&logo=mysql&logoColor=white)](https://mysql.com)
[![Docker](https://img.shields.io/badge/Docker-Compose-2496ED?style=flat-square&logo=docker&logoColor=white)](https://docker.com)

> An e-commerce application organized into Laravel modules, with a React interface for signing in, browsing products, using a cart, and viewing orders.

[Features](#-features) • [Prerequisites](#-prerequisites) • [Getting Started](#-getting-started) • [Docker](#-docker-build-and-run) • [Project Structure](#-project-structure)

</div>

---

## ✨ Features

- **React storefront interface:** Login, home/products, cart, and orders pages, with product and order detail components.
- **Modular Laravel backend:** Separate `User`, `Product`, `Category`, `Order`, and `Notification` modules.
- **User access:** Registration and sign-in API logic, with protected resource-route scaffolding.
- **Product catalog foundation:** Category and product models/migrations, including product price, stock, photo, and category fields.
- **gRPC inventory service:** Laravel and Java communicate over gRPC; inventory quantities and persistent reservations are stored in a database dedicated to the Java service.
- **Separate service databases:** Laravel owns catalog and order data in `mysql`; Java owns available stock and reservations in `inventory-db`.
- **Requirement 2 walkthrough:** See [README-REQUIREMENT-2.md](README-REQUIREMENT-2.md) for the architecture, code flow, database ownership, and verification steps.
- **Complete gRPC guide:** See [GRPC-README.md](GRPC-README.md) for the full contract, configuration, reservation state machine, error handling, testing, troubleshooting, and known limitations.
- **Docker Compose environment:** Laravel MySQL, inventory MySQL, Java gRPC inventory, Laravel backend, and React frontend services.
- **Product response caching:** Redis-backed product-list cache with automatic version-based invalidation, plus conditional HTTP responses using ETags.



## 🧰 Prerequisites

### Local development

- PHP **8.2+**
- [Composer](https://getcomposer.org/) 2
- [Node.js](https://nodejs.org/) **22+** and npm
- MySQL **8.x** (the Compose service uses MySQL 8.4)
- Java **21** (only needed to run the gRPC service locally; Docker builds it otherwise)
- PHP gRPC extension (only needed when Laravel runs locally with gRPC enabled)

### Docker

- [Docker Desktop](https://www.docker.com/products/docker-desktop/) or Docker Engine with the Docker Compose plugin

## 🚀 Getting Started

### Run locally

1. Install the backend dependencies and create the environment file:

   ```powershell
   composer install
   if (-not (Test-Path .env)) { Copy-Item .env.example .env }
   ```

2. Edit `.env` for your local MySQL server. Set `DB_HOST`, `DB_WRITE_HOST`, and `DB_READ_HOST` to `127.0.0.1`, and provide the database name, username, and password for a database you have created.

3. Generate the application key and apply database migrations:

   ```powershell
   php artisan key:generate
   php artisan migrate
   ```

4. To use inventory over gRPC locally, set `ORDER_STOCK_MANAGER=grpc` and `GRPC_INVENTORY_HOST=127.0.0.1:9090` in `.env`. Start Java with a separate inventory database:

   ```powershell
   $env:SPRING_DATASOURCE_URL = "jdbc:mysql://127.0.0.1:3306/inventory_db?useSSL=false&serverTimezone=UTC&allowPublicKeyRetrieval=true"
   $env:INVENTORY_DB_USERNAME = "inventory"
   $env:INVENTORY_DB_PASSWORD = "inventory_dev_password"
   Set-Location inventory-service
   .\mvnw.cmd spring-boot:run
   ```

   The inventory service creates its own tables from `inventory-service/src/main/resources/schema.sql`. Laravel initializes inventory records for existing products on first catalog access; the Laravel `products.stock` value is only the initial quantity for a missing inventory record. Keep `ORDER_STOCK_MANAGER=local` if you do not want to run the Java service.

5. Start the Laravel backend in one terminal:

   ```powershell
   php artisan serve
   ```

   The backend is available at [http://localhost:8000](http://localhost:8000).

6. In another terminal, install and start the React frontend:

   ```powershell
   Set-Location frontend
   npm install
   npm run dev
   ```

   The frontend is available at [http://localhost:5173](http://localhost:5173).

## 🐳 Docker: Build and Run

Docker Compose builds and starts the MySQL primary and asynchronously replicated read replica, schema migration, Java gRPC inventory service, Laravel backend, and React frontend:

| Service / container | Purpose | Host access |
|---|---|---|
| `frontend` | React + Vite development server | [http://localhost:5173](http://localhost:5173) |
| `backend` | Laravel application served by Nginx/PHP-FPM | [http://localhost:8080](http://localhost:8080) |
| `inventory-service` | Java gRPC stock service | `127.0.0.1:9090` |
| `mysql-primary` | Laravel MySQL write primary | `127.0.0.1:3307` (MySQL client; not a browser URL) |
| `mysql-replica` | Asynchronous Laravel MySQL read replica | Private to the Compose network |
| `inventory-db` | Inventory database, private to the Compose network | No host port exposed |
| `redis` | Laravel product cache | Private to the Compose network |

The ports on the host are configurable with `FRONTEND_PORT`, `BACKEND_PORT`, `DB_FORWARD_PORT`, and `GRPC_FORWARD_PORT` in `.env`. Inside the Compose network, Laravel writes to `mysql-primary:3306` and reads from `mysql-replica:3306`; the inventory service uses the separate `inventory-db:3306` database, and Laravel calls gRPC at `inventory-service:9090`. Set a strong `DB_REPLICATION_PASSWORD` in `.env` before using this setup outside local development.

### 1. Prepare the environment, build, and start all services

```powershell
if (-not (Test-Path .env)) { Copy-Item .env.example .env }
docker compose build
docker compose run --rm --no-deps backend php artisan key:generate
docker compose up -d
```

Compose waits for the primary and replica (including both replication threads), runs Laravel migrations against the primary, then starts the inventory service, Redis, and backend. The Java service creates the independent inventory schema on startup. The backend connects to Redis by the Compose service name `redis`; Redis is intentionally not exposed on a host port. Check service status with:

```powershell
docker compose ps
```

For migrations added later, run `docker compose run --rm migrate`. The backend image already installs Composer dependencies during the build, including Predis; do not run `composer install` inside the container unless you intentionally change the dependency installation workflow.

### Verify Redis product caching and HTTP ETags

The product-list route requires a signed-in user. Log in with an existing account to get a token, then call the same products URL twice:

```powershell
$login = Invoke-RestMethod `
  -Method Post `
  -Uri http://localhost:8080/api/v1/users/sign-in `
  -ContentType "application/json" `
  -Body (@{ email = "your-email@example.com"; password = "your-password" } | ConvertTo-Json)
$token = $login.data.token
$authorization = "Bearer " + $token

curl.exe -i `
  -H "Authorization: $authorization" `
  -H "Accept: application/json" `
  "http://localhost:8080/api/v1/products?per_page=5"
```

The first request should return `200 OK` with an `ETag` header. Copy its quoted value and send it back on the next request:

```powershell
$etag = '"paste-the-exact-etag-value-here"'
curl.exe -i `
  -H "Authorization: $authorization" `
  -H "Accept: application/json" `
  -H "If-None-Match: $etag" `
  "http://localhost:8080/api/v1/products?per_page=5"
```

An unchanged response should now be `304 Not Modified` with no response body. The second request also exercises the Redis cache. To show cache diagnostics, inspect Laravel's log after making the request:

```powershell
Get-Content .\storage\logs\laravel.log -Wait | Select-String "CACHE HIT|CACHE MISS"
```

The first uncached list request logs `CACHE MISS`; repeating the same query logs `CACHE HIT`. Query parameters such as category, page, and page size use distinct cache keys. Saving or deleting a product triggers the observer and advances the cache version, so the next list request misses the old key and caches fresh catalog data. The cache uses a one-hour TTL; changing the version makes old keys unreachable without needing to enumerate or delete them.

For an interview walkthrough, explain the two layers separately: Redis avoids re-running the product/category database query for an identical list request, while ETag avoids retransmitting the identical HTTP representation to a client that already has it. The API still authenticates the request and computes the response before the ETag comparison; `304` saves response bandwidth, not all server-side work. Product stock is fetched from the inventory service on each request, so a stock change can change the response ETag even while the catalog list is cached.

### 3. Open or access an individual container

Run the matching command from the repository root:

```powershell
docker compose exec backend sh
docker compose exec frontend sh
docker compose exec inventory-service sh
docker compose exec mysql-primary sh
docker compose exec mysql-replica sh
docker compose exec inventory-db sh
```

To open a MySQL client inside the database container instead of a shell:

```powershell
docker compose exec mysql-primary sh -c 'mysql -u"$MYSQL_USER" -p"$MYSQL_PASSWORD" "$MYSQL_DATABASE"'
```

Use the browser links in the table above to open the frontend or backend. MySQL is a database service, not a website; connect to the primary at `127.0.0.1:3307` with a MySQL client. The replica is private to `app-network`. The primary, replica, and inventory MySQL data volumes persist independently. The automatic replication account and replica initialization run only for fresh data volumes. When migrating from the former `mysql` Compose service, its `mysql_data` volume is kept separate from the new `mysql_primary_data` volume. Back up the application database, stop the old container without removing its volume, restore the dump to the new primary, and only then start the fresh replica so it can replicate the restored schema and data. Do not delete existing volumes just to trigger initialization.

The replica uses TLS for its connection to the primary (`SOURCE_SSL=1`) because MySQL 8.4's default `caching_sha2_password` authentication requires a secure connection. Certificate verification is disabled for this local Compose network (`SOURCE_SSL_VERIFY_SERVER_CERT=0`); use trusted certificates and enable verification outside local development. The replication initialization script runs only when a MySQL data directory is first initialized. To apply this change to an existing replica volume, run `STOP REPLICA; CHANGE REPLICATION SOURCE TO SOURCE_SSL = 1, SOURCE_SSL_VERIFY_SERVER_CERT = 0; START REPLICA;` once on the replica; this updates its persisted replication channel without deleting data.

### Useful Compose commands

```powershell
# Follow logs from all services
docker compose logs -f

# Follow logs from one service
docker compose logs -f backend

# Stop and remove the containers and network (keeps the database volume)
docker compose down

# Stop and remove containers, network, and the database volume
docker compose down --volumes
```

> `docker compose down --volumes` deletes the primary, replica, and inventory MySQL databases as well as product-image data. Use it only when you intend to remove the local data.

The backend's `product_images` volume keeps the bundled and uploaded product images available across container rebuilds. It is mounted at the products directory so a newly created volume is initialized from the images in the backend image. `docker compose down --volumes` also deletes this image data. If you previously used the `product_storage` volume, it remains on disk but is no longer used.

## 📂 Project Structure

```text
.
├── app/                    # Laravel application-level code
├── Modules/
│   ├── Category/           # Category module
│   ├── Notification/       # Notification module
│   ├── Order/              # Order module
│   ├── Product/            # Product module
│   └── User/               # User and authentication module
├── database/               # Shared Laravel migrations and seeders
├── docker/                 # Nginx and Supervisor configuration
├── frontend/
│   └── src/
│       └── features/       # React auth, home, cart, orders, notifications
├── resources/              # Laravel views, CSS, and JavaScript
├── routes/                 # Application-level Laravel routes
├── tests/                  # Laravel feature and unit tests
├── Dockerfile              # Backend image
└── docker-compose.yml      # MySQL primary/replica, inventory, migrations, backend, and frontend
```

## 🧪 Tests

Run the Laravel tests with:

```powershell
composer test
```

The PHPUnit bootstrap forces tests to use an in-memory SQLite database and the local stock manager, then exits before Laravel starts if those safeguards or PDO SQLite are unavailable. This prevents inherited Docker/MySQL environment variables from redirecting destructive test migrations to the application database.

To run the live inventory integration tests, first start the Compose services, then run:

```powershell
docker compose run --rm --no-deps -e RUN_INVENTORY_INTEGRATION_TESTS=1 backend php artisan test --testsuite=Integration
```

These tests contact the running gRPC inventory service, use generated test-only product IDs, and verify stock reads, reservation/release, concurrent reservations, order-failure compensation, an unavailable service, a nonresponsive service exceeding the five-second deadline, and commit behavior. They do not use or modify Laravel's MySQL database. The inventory database retains the synthetic test product rows; they are not catalog products.

### Verify MySQL read/write routing with k6

The k6 verification script logs in with an administrator account, creates one order, then immediately requests that order through the admin read endpoint. This is intentionally one iteration by default because each successful iteration creates an order and consumes one unit of inventory. `PRODUCT_ID` must identify a product that exists in the catalog and inventory service and has available stock. The account must have permission to view all orders.

Set the credentials and product ID in the current PowerShell session, then run the test from the repository root:

```powershell
$env:TEST_EMAIL = "admin@example.com"
$env:TEST_PASSWORD = "<admin-password>"
$env:PRODUCT_ID = "1"
docker compose --profile load-test run --rm --no-deps `
  -e TEST_EMAIL -e TEST_PASSWORD -e PRODUCT_ID -e TEST_ITERATIONS -e TEST_VUS `
  k6
```

The script uses `http://backend` when run inside Compose. To change it, set `API_BASE_URL` and pass `-e API_BASE_URL`. Results include `order_write_duration` and `order_immediate_read_duration`. The `checks` threshold requires the write and immediate read assertions to pass. Use `TEST_ITERATIONS` and `TEST_VUS` to increase the load only with dedicated test data and enough inventory; both default to `1`.

Important: Laravel's `sticky => true` routes reads to the write PDO only after a write **within the same Laravel request/connection lifecycle**. A k6 POST and the following GET are two separate HTTP requests, so sticky alone does not guarantee read-your-writes across them. This test detects whether the order is immediately visible through the read endpoint; a failure points to replica lag or a need for an application-level consistency strategy (for example, directing the immediate follow-up read to the primary). A successful immediate read does not by itself prove which database host served it; verify routing separately using database-side connection/query monitoring.

## 📚 Laravel Framework Resources

The following build, package, learning, sponsor, contribution, conduct, and security links were part of the original Laravel README template. They refer to the Laravel framework, not project-specific services or contacts.

[![Laravel Framework Build Status](https://github.com/laravel/framework/workflows/tests/badge.svg)](https://github.com/laravel/framework/actions)
[![Laravel Framework Downloads](https://img.shields.io/packagist/dt/laravel/framework)](https://packagist.org/packages/laravel/framework)
[![Laravel Framework Version](https://img.shields.io/packagist/v/laravel/framework)](https://packagist.org/packages/laravel/framework)
[![Laravel Framework License](https://img.shields.io/packagist/l/laravel/framework)](https://packagist.org/packages/laravel/framework)

## Monitoring & Observability

This project includes local monitoring and observability using Prometheus, Grafana, RabbitMQ Prometheus metrics, structured JSON logs, and correlation IDs.

### Architecture

Prometheus scrapes metrics from:

- Laravel API: `http://localhost:8080/api/metrics`
- Inventory service: `http://localhost:8081/actuator/prometheus`
- RabbitMQ: `http://localhost:15692/metrics`
- RabbitMQ detailed queue metrics through `/metrics/detailed`

Grafana reads from Prometheus and provides dashboards for HTTP traffic, error rate, P95 latency, service health, gRPC requests, email queue size, and DLQ size.

### Prerequisites

- Docker Desktop with Docker Compose
- Git
- At least 8 GB RAM recommended for the complete stack

### Configuration and secrets

1. Copy the example environment file:

   ```powershell
   Copy-Item .env.example .env
## Monitoring & Observability

This project includes local monitoring and observability using Prometheus, Grafana, RabbitMQ Prometheus metrics, structured JSON logs, and correlation IDs.

### Architecture

Prometheus scrapes metrics from:

- Laravel API: `http://localhost:8080/api/metrics`
- Inventory service: `http://localhost:8081/actuator/prometheus`
- RabbitMQ: `http://localhost:15692/metrics`
- RabbitMQ detailed queue metrics through `/metrics/detailed`

Grafana reads from Prometheus and provides dashboards for HTTP traffic, error rate, P95 latency, service health, gRPC requests, email queue size, and DLQ size.

### Prerequisites

- Docker Desktop with Docker Compose
- Git
- At least 8 GB RAM recommended for the complete stack

### Configuration and Secrets

1. Copy the example environment file:

   ```powershell
   Copy-Item .env.example .env
   ```

2. Set local-only values in `.env`.
3. Never commit `.env` or real SMTP credentials.
4. `.env.example` must contain placeholders only.

### Start the Stack

From the repository root:

```powershell
docker compose config
docker compose up -d --build
docker compose ps
```

All required services should be shown as `Up` or `healthy`.

### Local URLs

| Component | URL |
|---|---|
| Frontend | http://localhost:5173 |
| Laravel API | http://localhost:8080 |
| Inventory Actuator | http://localhost:8081/actuator/prometheus |
| RabbitMQ Management | http://localhost:15672 |
| RabbitMQ Metrics | http://localhost:15692/metrics |
| Prometheus | http://localhost:9091 |
| Grafana | http://localhost:3000 |

The exact ports depend on the values configured in `docker-compose.yml` and `.env`.

### Verify Laravel Metrics

Laravel exposes Prometheus metrics through:

```text
http://localhost:8080/api/metrics
```

Test the endpoint:

```powershell
curl.exe -i http://localhost:8080/api/metrics
```

The response should contain metrics similar to:

```text
internet_apps_http_requests_total
internet_apps_http_request_duration_seconds
internet_apps_inventory_grpc_requests_total
internet_apps_inventory_grpc_request_duration_seconds
```

### Verify Inventory Service Metrics

The Spring Boot Inventory Service exposes metrics through:

```text
http://localhost:8081/actuator/prometheus
```

Test the endpoint:

```powershell
curl.exe -i http://localhost:8081/actuator/prometheus
```

The response should contain Prometheus-compatible metrics generated by Spring Boot Actuator and Micrometer.

Only the required Actuator endpoints should be exposed:

```text
health
info
prometheus
```

Sensitive endpoints such as `env` and `configprops` should not be exposed publicly.

### Verify RabbitMQ Metrics

RabbitMQ exposes general Prometheus metrics through:

```text
http://localhost:15692/metrics
```

Test the endpoint:

```powershell
curl.exe -s http://localhost:15692/metrics |
  Select-Object -First 10
```

Queue-specific metrics are read from the detailed endpoint:

```powershell
curl.exe -s --get "http://localhost:15692/metrics/detailed" `
  --data-urlencode "family=queue_coarse_metrics" `
  --data-urlencode "queue=^order_emails_queue$" |
  Select-String "rabbitmq_detailed_queue_messages"
```

The important queue metrics are:

```text
rabbitmq_detailed_queue_messages_ready
rabbitmq_detailed_queue_messages_unacked
rabbitmq_detailed_queue_messages
```

The monitored queues are:

```text
order_emails_queue
order_emails_dlq
order_emails_parking_lot
```

### Prometheus Targets

Open the Prometheus targets page:

```text
http://localhost:9091/targets
```

The following targets should be `UP`:

```text
laravel
inventory-service
rabbitmq
rabbitmq-queues
```

You can also execute this query in Prometheus:

```promql
up
```

A value of:

```text
1
```

means that Prometheus successfully reached and scraped the service.

A value of:

```text
0
```

means that Prometheus could not scrape the service.

### Prometheus Queries

#### Service Health

```promql
up{job=~"laravel|inventory-service|rabbitmq|rabbitmq-queues"}
```

#### HTTP Requests per Instance

```promql
sum by (instance) (
  rate(internet_apps_http_requests_total[5m])
)
```

#### HTTP 5xx Error Rate

```promql
(
  100 *
  sum(rate(internet_apps_http_requests_total{status=~"5.."}[5m]))
  /
  clamp_min(sum(rate(internet_apps_http_requests_total[5m])), 1)
) or vector(0)
```

A value of `0%` is expected when there are no HTTP 5xx errors.

#### HTTP P95 Latency

```promql
histogram_quantile(
  0.95,
  sum by (le) (
    rate(internet_apps_http_request_duration_seconds_bucket[5m])
  )
)
```

#### Inventory gRPC Requests

```promql
sum by (method, result) (
  rate(internet_apps_inventory_grpc_requests_total[5m])
)
```

#### Order Email Queue Size

```promql
max(
  rabbitmq_detailed_queue_messages_ready{
    job="rabbitmq-queues",
    queue="order_emails_queue"
  }
) or vector(0)
```

#### Order Email DLQ Size

```promql
max(
  rabbitmq_detailed_queue_messages_ready{
    job="rabbitmq-queues",
    queue="order_emails_dlq"
  }
) or vector(0)
```

### Grafana Dashboard

Open Grafana:

```text
http://localhost:3000
```

Log in using the Grafana credentials defined in the local `.env` file.

The dashboard contains panels for:

- Services Health
- HTTP Requests per Instance
- HTTP Error Rate
- HTTP P95 Latency
- Inventory gRPC Requests
- Order Email Queue Size
- Order Email DLQ Size

Grafana uses Prometheus as its data source:

```text
http://prometheus:9090
```

The dashboard definition should be saved inside the repository:

```text
monitoring/grafana/dashboards/internet-apps.json
```

This allows other team members to recreate the same dashboard instead of configuring it manually.

### Correlation ID

Every HTTP request receives a Correlation ID.

If the client sends:

```text
X-Correlation-ID: c8828983-c179-42a2-9d69-212fd77d53e3
```

the same ID should be available in:

- Laravel logs
- gRPC metadata
- Inventory Service logs
- Outbox payload
- RabbitMQ Worker logs

The ID makes it possible to trace one order across all services.

A Correlation ID should not be used as a Prometheus label because it creates excessive metric cardinality.

### End-to-End Order Test

To test the complete order flow:

1. Start all services.
2. Open the frontend.
3. Create an order.
4. Confirm that the HTTP request is successful.
5. Confirm that Inventory gRPC calls are recorded.
6. Confirm that the Outbox record contains `correlation_id`.
7. Confirm that the Outbox status becomes `published`.
8. Confirm that the Worker processes the email message.
9. Confirm that the same Correlation ID appears in the logs.

Inspect the latest Outbox record:

```powershell
docker compose exec backend php artisan tinker
```

Then run:

```php
Modules\Order\Models\OrderEmailOutbox::latest()->first()?->toArray();
```

The payload should contain:

```text
correlation_id
```

The status should eventually be:

```text
published
```

Inspect the publisher and worker logs:

```powershell
docker compose logs --since=10m --no-color rabbitmq-worker order-email-outbox-publisher
```

Expected events include:

```text
email.processing_started
email.sent_successfully
```

Both events should contain the same Correlation ID.

### Queue Monitoring Test

This test proves that the Grafana queue panel is reading real RabbitMQ data.

Stop the worker:

```powershell
docker compose stop rabbitmq-worker
```

Create a new order from the frontend and wait:

```powershell
Start-Sleep -Seconds 20
```

Check the queue directly:

```powershell
docker compose exec rabbitmq rabbitmqctl list_queues name messages messages_ready messages_unacknowledged
```

When the worker is stopped, the expected result is that:

```text
messages_ready
```

becomes greater than zero.

Refresh Grafana. The `Order Email Queue Size` panel should also become greater than zero.

Start the worker again:

```powershell
docker compose start rabbitmq-worker
Start-Sleep -Seconds 20
```

Check the queue again:

```powershell
docker compose exec rabbitmq rabbitmqctl list_queues name messages messages_ready messages_unacknowledged
```

After successful processing, the queue should return to:

```text
0
```

### Inventory Service Down Alert Test

Stop the Inventory Service:

```powershell
docker compose stop inventory-service
```

Wait for the Prometheus scrape interval and the alert `for` duration.

Run this PromQL query:

```promql
up{job="inventory-service"}
```

The value should become:

```text
0
```

Open:

```text
http://localhost:9091/alerts
```

The following alert should become active:

```text
InventoryServiceDown
```

The alert state should be:

```text
FIRING
```

Start the service again:

```powershell
docker compose start inventory-service
```

After the service becomes healthy again:

- The target should return to `UP`.
- `up{job="inventory-service"}` should return to `1`.
- The alert should become `RESOLVED`.

### JSON Logs and Security

The application and worker logs should be structured as JSON.

Inspect recent logs:

```powershell
docker compose logs --since=10m --no-color backend rabbitmq-worker inventory-service
```

Logs should contain fields such as:

```text
timestamp
level
message
service
correlation_id
order_id
```

The logs must not contain:

- SMTP passwords
- Database passwords
- API keys
- Authorization tokens
- Private keys
- Complete SMTP responses containing secrets

Never commit real credentials to GitHub.

### Monitoring Files

The monitoring configuration is stored in:

```text
monitoring/
├── prometheus/
│   ├── prometheus.yml
│   └── rules.yml
└── grafana/
    ├── provisioning/
    │   ├── datasources/
    │   │   └── datasource.yml
    │   └── dashboards/
    │       └── dashboard.yml
    └── dashboards/
        └── internet-apps.json
```

Important application files include:

```text
app/Support/CorrelationId.php
app/Http/Middleware/ObservabilityMiddleware.php
app/Observability/Metrics.php
app/Http/Controllers/MetricsController.php
app/Services/Inventory/GrpcInventoryGateway.php
app/Jobs/SendOrderEmailJob.php
Modules/Order/app/Services/OrderService.php
```

Important Inventory files include:

```text
inventory-service/pom.xml
inventory-service/src/main/resources/application.properties
inventory-service/src/main/resources/logback-spring.xml
inventory-service/src/main/java/.../CorrelationIdGrpcInterceptor.java
```

### Stop the Stack

To stop the containers:

```powershell
docker compose down
```

To stop the containers and delete local Docker volumes:

```powershell
docker compose down -v
```

Use `docker compose down -v` carefully because it deletes local Prometheus, Grafana, and other volume data.

### Pre-Push Checklist

Before pushing the project to GitHub:

- [ ] `docker compose config` completes without errors.
- [ ] `.env` is listed in `.gitignore`.
- [ ] `.env.example` contains placeholders only.
- [ ] No real passwords or API keys exist in tracked files.
- [ ] Laravel `/api/metrics` works.
- [ ] Inventory `/actuator/prometheus` works.
- [ ] RabbitMQ `/metrics` works.
- [ ] RabbitMQ detailed queue metrics work.
- [ ] Prometheus targets are `UP`.
- [ ] Grafana dashboard is stored in the repository.
- [ ] Queue increases when the Worker is stopped.
- [ ] Queue returns to zero when the Worker starts.
- [ ] `InventoryServiceDown` becomes `FIRING` when Inventory is stopped.
- [ ] The alert becomes `RESOLVED` after Inventory is restored.
- [ ] The same Correlation ID appears across Laravel, Inventory, Outbox, and Worker logs.
- [ ] Logs do not expose secrets.
