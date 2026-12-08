# README - تنفيذ المتطلب 6: المراقبة والرصد (Monitoring & Observability)

## ما هو المطلوب (حسب نص المتطلب)

> **المتطلب السادس: المراقبة والرصد**  
> تطبيق Monitoring & Observability حتى لو بشكل بسيط، بهدف معرفة ما يحدث داخل النظام.
>
> - **Metrics:** دمج Prometheus مع Laravel وجمع بيانات تعرض في Grafana مثل عدد الطلبات، زمن الاستجابة، الأخطاء، وحجم الـ Queue.
> - **Alerts:** إعداد تنبيهات بسيطة مثل ارتفاع الـ Queue أو ارتفاع الأخطاء.
> - **Logging:** تحويل Logs إلى JSON مع إضافة Correlation ID لربط الطلب عبر الخدمات.
> - **Data Protection:** عدم تسجيل بيانات حساسة مثل كلمات المرور أو التوكنات في الـ Logs.
> - **التوثيق:** شرح كيف تم جمع المقاييس، ومعنى التنبيهات، وكيف يمكن تتبع الطلب عبر logs.

---

## ملخص حالة التنفيذ

| البند | الحالة | الدليل / الملاحظة |
|---|---:|---|
| Prometheus + Grafana | منفذ | `/api/metrics` في Laravel + scrape Prometheus + provisioning/dashboards في Grafana |
| عدد الطلبات لكل instance | منفذ | `internet_apps_http_requests_total` مع label `instance` |
| زمن الاستجابة | منفذ | `internet_apps_http_request_duration_seconds` + histograms لـ gRPC |
| الأخطاء | منفذ | مقاييس 5xx + قواعد تنبيه |
| حجم الـ Queue | منفذ | Prometheus يجمع `rabbitmq_*` |
| التنبيهات | منفذ | Queue High + Laravel 5xx High + Inventory Down + Backend Down |
| Logs بصيغة JSON | منفذ | Laravel JSON formatter + Inventory logback JSON |
| Correlation ID عبر API/Inventory/Worker | منفذ | Middleware + gRPC metadata + MDC + Job logs |
| Data Protection (عدم تسجيل أسرار) | منفذ | `RedactSensitiveDataProcessor` + `RedactSensitiveLogs` (tap) لإخفاء الحقول الحساسة |
| حفظ Logs في ملفات (وليس التيرمنال فقط) | منفذ | Laravel daily logs في `storage/logs/` + Inventory rolling file في `storage/logs/inventory/` |

---

## 1) المقاييس (Metrics)

### Laravel
- `app/Http/Middleware/ObservabilityMiddleware.php`
  - ينشئ/يقرأ `X-Correlation-ID` لكل طلب.
  - يضع `correlation_id` و`instance` في Log context.
  - يسجل مقاييس الطلب (count + duration + status).
- `app/Observability/Metrics.php`
  - يخزن counters/histograms في Redis (ليعمل مع عدة replicas).
  - مقاييس HTTP:
    - `internet_apps_http_requests_total` (labels: method, route, status, instance)
    - `internet_apps_http_request_duration_seconds`
  - مقاييس gRPC:
    - `internet_apps_inventory_grpc_requests_total`
    - `internet_apps_inventory_grpc_request_duration_seconds`
- `app/Http/Controllers/MetricsController.php` + `routes/api.php` (`GET /api/metrics`).

### Inventory (gRPC)
- `inventory-service/src/main/java/com/example/inventory_service/observability/GrpcMetricsInterceptor.java`
  - يسجل مدة ونتيجة استدعاءات gRPC.
- `inventory-service/src/main/resources/application.properties`
  - تفعيل Prometheus endpoint (`/actuator/prometheus`).

### Prometheus / Grafana
- `monitoring/prometheus/prometheus.yml` (scrape للـ Laravel/Inventory/RabbitMQ)
- `monitoring/prometheus/rules.yml` (قواعد التنبيه)
- `monitoring/grafana/provisioning/*` (datasource/dashboards provisioning)
- `monitoring/grafana/dashboards/internet-apps.json`
- الخدمات `prometheus` و`grafana` معرفة في `docker-compose.yml`.

### كيف نتحقق من جمع المقاييس؟
- Laravel metrics: `GET http://localhost:8088/api/metrics`
- Prometheus UI: `http://localhost:9090`
- Grafana UI: `http://localhost:3000` (dashboard: `Internet Apps - Observability`)
- Inventory metrics: `http://localhost:9095/actuator/prometheus`

---

## 2) التنبيهات (Alerts)

القواعد موجودة في `monitoring/prometheus/rules.yml`:

- `OrderEmailQueueHigh`
  - المعنى: طابور `order_emails` ارتفع فوق 20 رسالة لأكثر من دقيقتين.
  - قد يدل على بطء/توقف workers أو ضغط مرتفع.
- `LaravelHighErrorRate`
  - المعنى: نسبة أخطاء 5xx في Laravel أعلى من 5% لمدة 5 دقائق.
  - قد يدل على مشكلة في backend أو dependency (DB/Redis/gRPC).
- `InventoryServiceDown`
  - المعنى: Prometheus لم يعد يستطيع scrape خدمة inventory.
- `LaravelBackendDown`
  - المعنى: Prometheus لم يعد يستطيع scrape الـ Laravel backend.

التحقق: Prometheus -> **Status -> Rules / Alerts**.

---

## 3) Logging (JSON) + Correlation ID

### 3.1 Laravel (API / Worker / Outbox / Reverb)
- `app/Support/CorrelationId.php`: توحيد قراءة/توليد `X-Correlation-ID`.
- `app/Http/Middleware/ObservabilityMiddleware.php`:
  - يضمن وجود correlation id لكل request.
  - يضيفه إلى `Log::withContext(...)`.
  - يعيده في response header `X-Correlation-ID`.
- `app/Services/Inventory/GrpcInventoryGateway.php`:
  - يرسل `x-correlation-id` في gRPC metadata.
  - يسجل أخطاء gRPC مع السياق.
- `Modules/Order/app/Services/OrderService.php`:
  - يمرر `correlation_id` داخل outbox payload (ليصل للـ worker).
- `app/Jobs/SendOrderEmailJob.php`:
  - يسجل `email.processing_started` / `email.sent_successfully` مع `order_id` و`correlation_id`.
- `config/logging.php`:
  - JSON logs (`JsonFormatter`).
  - stack = `daily,stderr` (ملف + docker logs).
  - إخفاء الحقول الحساسة عبر `tap` (`RedactSensitiveLogs`).

### 3.2 Inventory (Java / gRPC)
- `inventory-service/src/main/resources/logback-spring.xml`:
  - JSON logs على console.
  - JSON logs إلى ملف rolling: `/app/logs/inventory-service.log`.
  - يضم `mdc` (وبالتالي `correlation_id`).
- `inventory-service/src/main/java/com/example/inventory_service/observability/CorrelationIdGrpcInterceptor.java`:
  - يقرأ `x-correlation-id` من gRPC metadata.
  - يضعه في MDC (`correlation_id`) ليسجل مع كل سطر log.
  - يسجل حدث استقبال gRPC (`grpc_request_received`).
- `inventory-service/src/main/java/com/example/inventory_service/grpc/InventoryGrpcService.java`:
  - يستقبل correlation id ويمرره داخل service layer.

### 3.3 كيف تتبع طلب واحد عبر الخدمات؟
باستخدام نفس `X-Correlation-ID`:
1. طلب HTTP يدخل Laravel (يظهر في response header ويمكن تتبعه بسياق اللوج).
2. Laravel يستدعي inventory عبر gRPC ويمرر `x-correlation-id` (يظهر في `inventory-service.log`).
3. عند إنشاء الطلب، يتم حفظ `correlation_id` في outbox payload.
4. Worker يعالج الإيميل ويسجل `email.processing_started/sent_successfully` بنفس `correlation_id`.

> ملاحظة: الـ middleware يضيف correlation id للسياق/الهيدر. تتبع مرحلة API يظهر بوضوح عند وجود أسطر log من نفس الطلب (مثل أخطاء gRPC) أو عبر تتبع نفس correlation في inventory/worker.

---

## 4) Data Protection (حماية البيانات الحساسة)

### ما تم تطبيقه
- `app/Logging/RedactSensitiveDataProcessor.php`
  - Monolog processor يقوم بإخفاء (redact) القيم الحساسة داخل `context` و`extra` قبل الكتابة.
- `app/Logging/RedactSensitiveLogs.php`
  - Tap يربط الـ processor بالـ logger/handlers (متوافق مع daily/single/stderr).
- `config/logging.php`
  - تفعيل الـ tap على قنوات `stderr`, `single`, `daily`.

### أمثلة حقول يتم إخفاؤها
`password`, `password_confirmation`, `current_password`, `new_password`, `token`, `access_token`, `refresh_token`, `api_key`, `secret`, `authorization`, `cookie`, `x-api-key`, `db_password`, `redis_password` وغيرها.

### التحقق
- سكربت: `scripts/verify-log-redaction.ps1`
  - يحقن log entry يحتوي قيم حساسة.
  - يتحقق أن القيم الخام غير موجودة في ملفات logs وأن `[REDACTED]` موجود.
  - يجري اختبار login بكلمة مرور خاطئة ويتأكد أن كلمة المرور لم تتسرب للملفات.

---

## 5) أين تُحفظ Logs (ملفات)؟

> المطلوب: أن تكون logs محفوظة/مقروءة بشكل منظم (وليس الاعتماد على terminal فقط).

### Laravel
- المسار داخل الحاوية: `/var/www/html/storage/logs`
- المسار على الجهاز (bind mount): `./storage/logs`
- الإعداد: `LOG_CHANNEL=stack` و `LOG_STACK=daily,stderr` في `docker-compose.yml`
- النتيجة: ملفات مثل `storage/logs/laravel-YYYY-MM-DD.log` + إمكانية مشاهدة `docker compose logs`.

### Inventory
- المسار داخل الحاوية: `/app/logs/inventory-service.log` (rolling)
- المسار على الجهاز (bind mount): `./storage/logs/inventory`
- الإعداد: `logback-spring.xml`

### ملاحظة تشغيلية
- خدمات Laravel (backend/worker/outbox/reverb) تشغّل الكود من Docker image (لا يوجد bind mount للكود). لذلك أي تعديل على كود logging يتطلب rebuild.
- بعد التعديل على logging config/code:
  - `docker compose build backend`
  - `docker compose up -d --scale backend=3 --scale rabbitmq-worker=3`

---

## 6) سكربتات الاختبار / الإثبات (Req6)

### 6.1 تتبع طلب واحد end-to-end (Correlation ID)
سكربت: `scripts/verify-order-trace-logs.ps1`

ماذا يفعل؟
- يسجل دخول مستخدم (`customer1@example.test` / `password` افتراضياً).
- ينشئ طلباً واحداً بمنتجين (افتراضي: `1001,1002`).
- يطبع `X-Correlation-ID` ونتيجة الطلب.
- يبحث عن نفس correlation/order id في:
  - `storage/logs/laravel-*.log`
  - `storage/logs/inventory/inventory-service.log`
- يحفظ تقريراً في `storage/logs/order-trace-proof.txt`.

تشغيل:
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\verify-order-trace-logs.ps1
```

### 6.2 إثبات إخفاء البيانات الحساسة (Data Protection)
سكربت: `scripts/verify-log-redaction.ps1`

تشغيل:
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\verify-log-redaction.ps1
```

PASS يعني: لا تسريب للقيم الحساسة، ووجود `[REDACTED]` في اللوج.

---

## 7) ملفات التعديل الرئيسية (مرجع سريع)

- `config/logging.php`
- `app/Logging/RedactSensitiveDataProcessor.php`
- `app/Logging/RedactSensitiveLogs.php`
- `app/Http/Middleware/ObservabilityMiddleware.php`
- `app/Support/CorrelationId.php`
- `app/Services/Inventory/GrpcInventoryGateway.php`
- `Modules/Order/app/Services/OrderService.php`
- `app/Jobs/SendOrderEmailJob.php`
- `inventory-service/src/main/resources/logback-spring.xml`
- `inventory-service/src/main/java/com/example/inventory_service/observability/CorrelationIdGrpcInterceptor.java`
- `inventory-service/src/main/java/com/example/inventory_service/observability/GrpcMetricsInterceptor.java`
- `docker-compose.yml`
- `monitoring/prometheus/prometheus.yml`
- `monitoring/prometheus/rules.yml`
- `monitoring/grafana/*`