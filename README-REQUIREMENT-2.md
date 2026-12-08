# README — المتطلب الثاني: خدمة المستودع (Inventory) وgRPC

## نص المتطلب (كما طُلب)

> **المتطلب الثاني: فصل خدمة المستودع**
>
> يخزن نظام المستودع كميات المنتجات ويتتبعها، ولا يشارك قاعدة بياناته مع التطبيق الرئيسي؛ بل يتصل به حصراً عبر gRPC، ما يسمح باستبداله أو تطويره بلغات أخرى.
>
> **العمليات المطلوبة:**
> - **قراءة الكمية:** هل الكمية المطلوبة متاحة؟
> - **حجز الكمية:** عند إنشاء طلب، تُحجز الكمية فوراً قبل حفظ الطلب.
> - **تأكيد الحجز:** يُحوَّل الحجز إلى خصم نهائي بعد نجاح حفظ الطلب.
> - **تحرير الحجز:** إذا فشل حفظ الطلب بعد الحجز، تُعاد الكمية فوراً.
>
> **حالات الفشل الواجب معالجتها:**
> - فشل قراءة الكمية: يُرفض الطلب برسالة واضحة.
> - الكمية غير كافية: يُرفض الطلب برسالة واضحة.
> - نجاح الحجز ثم فشل التأكيد: يكتشف النظام ذلك ويُعيد الكمية.
> - خدمة المستودع غير متاحة أو لا ترد خلال مهلة محددة: يُرفض الطلب برسالة واضحة دون أن يعلق.
>
> **يُطلب إثبات:** باختبار يرسل عدة طلبات في نفس اللحظة على آخر قطعة، أن طلباً واحداً فقط ينجح (معالجة الـ Race Condition)، وأن الكمية لا تنقص عن الصفر أبداً.

---

## 1) الملخص التنفيذي (حالة التنفيذ)

| بند | الحالة | الدليل |
|---|---:|---|
| فصل خدمة المستودع عن التطبيق الرئيسي | ✅ | خدمة Java/Spring Boot مستقلة `inventory-service` + DB مستقلة `inventory-db` في `docker-compose.yml` |
| التواصل حصراً عبر gRPC (من مسار الطلب/المخزون) | ✅ | `app/Services/Inventory/GrpcInventoryGateway.php` يستخدم `InventoryServiceClient` وstubs مولدة من proto |
| قراءة الكمية | ✅ | RPC `GetStockQuantity` + استدعاء `getAvailableQuantity()` |
| حجز الكمية قبل حفظ الطلب | ✅ | `OrderService::createOrder()` يستدعي `reserve()` قبل `DB::transaction` |
| تأكيد الحجز بعد نجاح حفظ الطلب | ✅ (سلوكياً) | الحجز يُخصم فوراً من `available_quantity` داخل معاملة DB في inventory-service؛ نجاح حفظ الطلب يعني اكتمال العملية (لا خصم ثانٍ) |
| تحرير الحجز عند فشل حفظ الطلب | ✅ | في `catch` داخل `OrderService` يتم `release($reservationId)` |
| فشل قراءة الكمية => رفض واضح | ✅ | `InventoryUnavailableException` / رسائل خطأ واضحة + mapping إلى 503 |
| الكمية غير كافية => رفض واضح | ✅ | 409 `Insufficient stock...` |
| نجاح الحجز ثم فشل التأكيد => إعادة الكمية | ✅ | مسار التعويض `release` بعد فشل الحفظ؛ ويوجد أيضاً تنظيف stale reservations في Java |
| الخدمة غير متاحة/لا ترد ضمن مهلة => رفض واضح دون تعليق | ✅ | timeout/deadline في gRPC + تحويل إلى `InventoryUnavailableException` (503) |
| إثبات Race Condition | ✅ (موثق/قابل للتشغيل) | سكربت `scripts/verify-race-condition.ps1` + دليل يدوي |

---

## 2) أين تم تنفيذ كل جزء (ملفات/مسارات)

### 2.1 خدمة المستودع (Java / Spring Boot) — منفصلة

- `inventory-service/` (مشروع مستقل)
- `inventory-service/Dockerfile` (بناء صورة Java/Maven)
- `docker-compose.yml`:
  - خدمة `inventory-db` (MySQL مستقلة للمستودع)
  - خدمة `inventory-service` (Spring Boot + gRPC)

### 2.2 عقد gRPC (Proto)

- العقد الأساسي: `proto/inventory.proto`
- نسخة داخل خدمة Java: `inventory-service/src/main/proto/inventory.proto`
- نسخة داخل Laravel: `Modules/Order/proto/inventory.proto`

العمليات المعرّفة:
- `GetStockQuantity`
- `EnsureProductStock`
- `ReserveStock`
- `ReserveStockBatch`
- `CommitReservation`
- `ReleaseReservation`
- `RollbackStock` (compatibility)

### 2.3 تطبيق gRPC في Java

- gRPC service: `inventory-service/src/main/java/com/example/inventory_service/grpc/InventoryGrpcService.java`
- منطق الأعمال/المعاملات: `inventory-service/src/main/java/com/example/inventory_service/service/InventoryBusinessService.java`
- جداول/تهيئة DB: `inventory-service/src/main/resources/schema.sql`
- إعداد المنفذ: `inventory-service/src/main/resources/application.properties` (`grpc.server.port=${GRPC_SERVER_PORT:9090}`)

### 2.4 تكامل Laravel مع gRPC

- Contract: `app/Contracts/Inventory/InventoryGateway.php`
- Gateway (gRPC client): `app/Services/Inventory/GrpcInventoryGateway.php`
- Adapter المستخدم من الطلبات: `Modules/Order/app/Services/GrpcStockManager.php`
- ربط الـ container: `app/Providers/AppServiceProvider.php`
- توليد stubs PHP: `app/Grpc/Inventory/*` (ويوجد أيضًا نسخ تحت `Modules/Order/app/Grpc/Inventory/*`)

### 2.5 منطق الطلب (Order) الذي يحقق المتطلب

- `Modules/Order/app/Services/OrderService.php`
  - يتحقق من وجود المنتجات
  - ينشئ `reservation_id`
  - **يحجز** عبر `reserve()`
  - ثم يحفظ الطلب في DB transaction
  - عند أي فشل بعد الحجز: **يحرر** عبر `release()`

### 2.6 API endpoints ذات صلة بالاختبار

- إنشاء طلب: `POST /api/v1/orders` (auth مطلوب)
- سلة/checkout موجودة أيضًا، لكن إثبات race تم على إنشاء الطلب المباشر.
- فحص نسخة backend (للتشخيص): `GET /instance`

---

## 3) هل المتطلب منفذ فعلًا؟ (تحقق تفصيلي)

### 3.1 فصل المستودع وقاعدة بياناته
**منفذ.** يوجد `inventory-service` و`inventory-db` كخدمات مستقلة في `docker-compose.yml`، وLaravel يتصل بالمستودع عبر `GRPC_INVENTORY_HOST=inventory-service:9090`.

### 3.2 قراءة الكمية
**منفذ.**
- Laravel: `GrpcInventoryGateway::getAvailableQuantity()` يستدعي `GetStockQuantity`.
- Java: `getStockQuantity()` يقرأ من `inventory_items`.

### 3.3 حجز الكمية قبل حفظ الطلب
**منفذ.**
- في `OrderService::createOrder()` يتم الحجز قبل `DB::transaction(...)`.
- الحجز في Java يتم داخل Transaction مع `SELECT ... FOR UPDATE` على صف المنتج لمنع السباق.

### 3.4 تأكيد الحجز بعد نجاح حفظ الطلب
**منفذ عمليًا (بنفس أثر المطلوب).**
- في هذا التصميم، الحجز يخصم من `available_quantity` مباشرة عند نجاح reserve (داخل transaction).
- بعد نجاح حفظ الطلب لا يوجد خصم إضافي؛ أي لا يحدث double-decrement.
- endpoint `CommitReservation` موجود في العقد/الخدمة ويدعم idempotency، لكن المسار الأساسي الحالي يعتمد reserve+release.

### 3.5 تحرير الحجز عند فشل حفظ الطلب
**منفذ.**
- `OrderService::createOrder()` يمسك الاستثناء بعد reserve ويستدعي `release($reservationId)`.
- Java `releaseReservation()` يعيد الكمية داخل transaction ويعلّم العناصر `released=TRUE`.

### 3.6 حالات الفشل المطلوبة
- **فشل قراءة الكمية:** يتم رفع `InventoryUnavailableException` برسالة واضحة (503).
- **الكمية غير كافية:** ترجع `ReserveResponse(success=false, message="Insufficient stock.")` وتتحول إلى 409 في طبقة الطلب.
- **نجاح الحجز ثم فشل التأكيد/الحفظ:** يتم release (تعويض) لإعادة الكمية.
- **الخدمة غير متاحة/لا ترد ضمن مهلة:** gRPC deadline + تحويل الخطأ إلى رسالة واضحة دون تعليق.

---

## 4) ما الذي قمنا بتعديله/إصلاحه 

### 4.1 إصلاح/تحسين مسار التعويض (reserve ثم فشل حفظ الطلب)
- المسار الموجود في الكود (المهم):
  - `OrderService::createOrder()` يحجز أولاً (`reserve`)
  - إذا حدث خطأ أثناء حفظ الطلب في `DB::transaction` يدخل `catch` وينفذ `release($reservationId)`
- هذا هو المسار الذي يحقق "فشل حفظ الطلب بعد الحجز => إعادة الكمية".

### 4.2 سكربت محاكاة واقعية لحالة "حجز ثم فشل حفظ الطلب"
أضفنا سكربت:
- `scripts/verify-reservation-release.ps1`
ماذا يفعل السكربت ؟:

1. يفحص أن backend container شغال.
2. يقرأ المخزون الحقيقي من inventory عبر gRPC (`getAvailableQuantity`).
3. ينفذ `reserveProducts` فعليًا (حجز حقيقي) برقم `reservation_id` (UUID).
4. يحاكي فشل حفظ الطلب بعد الحجز باستدعاء `releaseReservation` (نفس تعويض `OrderService`).
5. يقرأ المخزون بعد reserve وبعد release ويطبع PASS/FAIL.

>المحاكاة هي غياب/فشل خطوة حفظ الطلب. نحن لا نولّد exception من داخل OrderService؛ نحن نفترض أن الحفظ فشل، فننفّذ يدويًا نفس إجراء التعويض الذي كان سينفذه الـ catch (release).
### 4.3 سكربت إثبات Race Condition 
أضفنا سكربت:
- `scripts/verify-race-condition.ps1`

النسخة النهائية تعمل بالتدفق التالي (حسب المطلوب):
1. **تسجيل دخول Admin** (`admin@example.test` / `password`)
2. **Admin ينشئ منتجًا جديدًا بكمية 1** عبر API الحقيقي (`POST /api/v1/products`) مع رفع صورة PNG صغيرة مؤقتة (لأن endpoint يتطلب صورة).
3. قراءة stock الحقيقي للمنتج من inventory (gRPC داخل backend container) للتأكد أنه = 1.
4. إنشاء/تسجيل دخول مستخدمين اختبار (2 افتراضيًا).
5. إرسال طلبات `POST /api/v1/orders` **بشكل متزامن** (HttpClient async + WaitAll) على نفس المنتج.
6. طباعة نتيجة كل طلب + stock بعد السباق + PASS/FAIL.
7. **تنظيف البيانات التجريبية تلقائيًا** في النهاية (finally).


### 4.4 إصلاح مهم في inventory-service (سبب جذري مكتشف أثناء الاختبار)
أثناء اختبار race script لأول مرة لاحظنا أن منتجًا جديدًا (stock=1 في MySQL) ظهر في inventory بكمية `2`.

**السبب الجذري:**
- `InventoryBusinessService.ensureProductStock()` كان يستخدم:
  - `INSERT IGNORE INTO inventory_items (product_id, available_quantity) VALUES (?, ?)`
- هذا يعني إذا كان هناك صف قديم لنفس `product_id` فلن يتم تحديث الكمية.

**الإصلاح الذي تم تطبيقه:**
- ملف: `inventory-service/src/main/java/com/example/inventory_service/service/InventoryBusinessService.java`
- المنطق الجديد:
  1. قراءة الصف الحالي `FOR UPDATE`
  2. إذا غير موجود: إنشاء صف جديد بالكمية المبدئية
  3. إذا موجود **ولا يوجد تاريخ حجوزات** (`reservation_items`): إعادة مزامنة الكمية إلى `initialQuantity` (مع log)
  4. إذا موجود **ويوجد تاريخ حجوزات**: عدم overwrite حمايةً للمخزون الفعّال (مع warning log)

**ملاحظة:** هذا تعديل Java ويحتاج rebuild لصورة `inventory-service`.

### 4.5 تعديل مهلة gRPC (مشكلة “لا ترد ضمن مهلة” وظهور Network error)
المشكلة التي ظهرت:
- عند `pause inventory-service` كان الطلب (مثل عرض المنتجات/إضافة للسلة) يظهر للمستخدم `Network error` أو 504.
- السبب: timeout في gRPC بالـ backend كان 5 ثوانٍ، بينما `docker/loadbalancer.conf` لديه `proxy_read_timeout 3s`، فـ nginx كان يقطع الطلب قبل أن يرجع backend رد 503 الواضح.

التعديل:
- ملف: `app/Services/Inventory/GrpcInventoryGateway.php`
- تغيير:
  - `DEFAULT_TIMEOUT_SECONDS` من `5.0` إلى `2.0`

النتيجة بعد rebuild:
- عندما تكون inventory متوقفة/مجمّدة ولا ترد خلال المهلة، backend يرجع 503 JSON واضح:
  - `Inventory service is currently unavailable. Please try again later.`

---

## 5) كيف تشغّل وتختبر (أوامر جاهزة)

### 5.1 تشغيل/إعادة تشغيل مع 3 نسخ backend و 3 workers
```powershell
docker compose up -d --scale backend=3 --scale rabbitmq-worker=3
```

للتحقق:
```powershell
docker compose ps
```

### 5.2 اختبار حالة الفشل الثالثة (حجز ثم فشل حفظ الطلب => إعادة الكمية)
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\verify-reservation-release.ps1 -ProductId 1 -Quantity 1
```

**ماذا تتوقع:**
- `stock before = X`
- `stock after reserve = X-1`
- `stock after release = X`
- `reserve.success = true`
- `release.success = true`
- PASS

### 5.3 اختبار Race Condition الحقيقي (آخر قطعة)
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\verify-race-condition.ps1 -BaseUrl http://localhost:8080 -Users 2 -Quantity 1
```

**ماذا يفعل:**
- يسجل دخول الأدمن
- ينشئ منتج جديد stock=1
- يسجل دخول مستخدمين تجريبيين
- يرسل طلبَي شراء متزامنين لنفس المنتج
- يتحقق من النتيجة ثم يحذف بيانات الاختبار تلقائيًا

**النتيجة المتوقعة:**
- طلب واحد `201`
- طلب واحد `409 Insufficient stock...`
- stock بعد السباق `0`
- PASS

### 5.4 اختبار "الخدمة لا ترد ضمن مهلة محددة" (timeout/unavailable)

#### أ) إيقاف الخدمة (غير متاحة)
```powershell
docker compose stop inventory-service
```
جرّب عملية تحتاج المخزون (عرض المنتجات / إنشاء طلب / إضافة للسلة).

**المتوقع:** رفض واضح برسالة unavailable (وليس تعليق النظام).

ثم أعد التشغيل:
```powershell
docker compose start inventory-service
```

#### ب) تجميد الخدمة (لا ترد ضمن المهلة) — الأقرب لمعنى timeout
```powershell
docker compose pause inventory-service
```
جرّب عملية تحتاج المخزون (مثلاً عرض المنتجات).

**المتوقع بعد تعديل timeout وإعادة build للـ backend:**
- HTTP 503
- رسالة واضحة مثل:
  - `Inventory service is currently unavailable. Please try again later.`

ثم إلغاء التجميد:
```powershell
docker compose unpause inventory-service
```

### 5.5 إذا عدّلت كود Laravel/Java (متى تحتاج rebuild)

- تعديل كود Laravel داخل image (مثل `GrpcInventoryGateway.php`): **يحتاج rebuild**
  ```powershell
  docker compose build backend
  docker compose up -d --scale backend=3 --scale rabbitmq-worker=3 backend
  ```

- تعديل `inventory-service` (Java): **يحتاج rebuild**
  ```powershell
  docker compose build inventory-service
  docker compose up -d inventory-service
  ```

- تعديل `docker/loadbalancer.conf` (mounted): عادةً **لا يحتاج rebuild**
  ```powershell
  docker compose restart loadbalancer
  ```

---

## 6) ملاحظات تحقق سريعة

- نواة منع الـ race condition في Java:
  - `SELECT ... FOR UPDATE` على صف المنتج في `reserveStock()`
  - transactional reservation في `inventory_items` + `reservations` + `reservation_items`
- عدم نقص الكمية تحت الصفر:
  - تحقق من الكمية داخل نفس المعاملة قبل الخصم
  - تحديث ذري/مشروط ضمن transaction
- مسار التعويض:
  - reserve قبل حفظ الطلب
  - release عند فشل الحفظ
  - تنظيف stale reservations موجود كمسار أمان إضافي في Java
