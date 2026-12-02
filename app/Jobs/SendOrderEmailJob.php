<?php

namespace App\Jobs;

use App\Mail\OrderConfirmationMail;
use App\Mail\ParkingLotAlertMail;
use Illuminate\Contracts\Queue\ShouldQueue;
use Illuminate\Foundation\Queue\Queueable;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Mail;
use Illuminate\Support\Facades\DB;
use Throwable;
use App\Support\CorrelationId;
class SendOrderEmailJob implements ShouldQueue
{
    use Queueable;

    public int $tries = 3;

    // public array $backoff = [10, 30, 60];
    public array $backoff = [1, 2,3];

    public function __construct(public array $orderData) {}

   /* public function handle(): void
    {
        //Approve that messages are persisted in RabbitMQ when the worker is stopped and then processed on restart.
        // sleep(10);

        $orderId = $this->orderData['order_id'] ?? 'Unknown';
        $email = $this->orderData['user_email'] ?? 'Unknown';

        //Simulate a programming error to test DLQ handling. Uncomment the line below to test.
        // $email = null;
        // if (!$email) {
        //     throw new \InvalidArgumentException("Invalid or missing email address for Order #{$orderId}. Data structure might be corrupted.");
        // }

        if (app()->runningInConsole()) {
            $output = new \Symfony\Component\Console\Output\ConsoleOutput();
            $output->writeln("<comment> -> Processing Order #{$orderId} for ({$email})...</comment>");
        }
        // Send the real email through SMTP.
        Mail::to($this->orderData['user_email'])
            ->send(new OrderConfirmationMail($this->orderData));

        if (app()->runningInConsole()) {
            $output->writeln("<info> ✓ Email sent successfully for Order #{$orderId}</info>");
        }
        Log::info('Order confirmation email sent successfully. Order ID: ' . $this->orderData['order_id']);
    }*/
        // raghad
public function handle(): void
{
    $orderId = (int) ($this->orderData['order_id'] ?? 0);

    $correlationId = CorrelationId::start(
        $this->orderData['correlation_id'] ?? null
    );

    $workerName = gethostname() ?: 'unknown-worker';

    Log::withContext([
        'service' => 'rabbitmq-worker',
        'worker' => $workerName,
        'order_id' => $orderId,
        'correlation_id' => $correlationId,
    ]);

    try {
        if ($orderId <= 0) {
            throw new \InvalidArgumentException('Invalid order ID.');
        }

        /*
         * محاولة حجز الطلب للمعالجة.
         * بسبب unique(order_id)، عامل واحد فقط يستطيع النجاح.
         */
        $claimed = DB::table('sent_order_emails')->insertOrIgnore([
            'order_id' => $orderId,
            'status' => 'sending',
            'claimed_at' => now(),
            'created_at' => now(),
            'updated_at' => now(),
        ]) === 1;

        if (!$claimed) {
            $row = DB::table('sent_order_emails')
                ->useWritePdo()
                ->where('order_id', $orderId)
                ->first();

            /*
             * إذا كان البريد أُرسل سابقًا، نتخطى الرسالة
             * حتى لا يتم إرسال البريد مرتين.
             */
            if ($row && $row->status === 'sent') {
                Log::info('email.skipped_already_sent');

                return;
            }

            /*
             * إذا كان هناك عامل آخر يرسل البريد حاليًا،
             * نعيد المحاولة لاحقًا.
             */
            $tookOver = DB::table('sent_order_emails')
                ->where('order_id', $orderId)
                ->where('status', 'sending')
                ->where('claimed_at', '<', now()->subSeconds(60))
                ->update([
                    'claimed_at' => now(),
                    'updated_at' => now(),
                ]);

            if ($tookOver === 0) {
                Log::warning('email.processing_by_another_worker');

                throw new \RuntimeException(
                    "Email for Order #{$orderId} is being sent by another worker."
                );
            }

            Log::warning('email.stale_claim_taken_over');
        }

        Log::info('email.processing_started');

        try {
            /*
             * مكان إرسال البريد الوحيد.
             */
            Mail::to($this->orderData['user_email'])
                ->send(new OrderConfirmationMail($this->orderData));
        } catch (\Throwable $exception) {
            /*
             * حذف الحجز حتى تسمح إعادة المحاولة بإرسال البريد.
             */
            DB::table('sent_order_emails')
                ->where('order_id', $orderId)
                ->where('status', 'sending')
                ->delete();

            Log::error('email.sending_failed', [
                'exception_class' => get_class($exception),
                'error' => $exception->getMessage(),
            ]);

            throw $exception;
        }

        /*
         * نغيّر الحالة إلى sent فقط بعد نجاح الإرسال.
         */
        DB::table('sent_order_emails')
            ->where('order_id', $orderId)
            ->where('status', 'sending')
            ->update([
                'status' => 'sent',
                'sent_at' => now(),
                'updated_at' => now(),
            ]);

        Log::info('email.sent_successfully');
    } finally {
        /*
         * مهم جدًا لأن Worker عملية طويلة التشغيل.
         * يجب ألا ينتقل Correlation ID إلى Job آخر.
         */
        CorrelationId::clear();
        Log::withoutContext();
    }
}

public function failed(Throwable $exception): void
{
    $orderId = (int) ($this->orderData['order_id'] ?? 0);

    $correlationId = $this->orderData['correlation_id']
        ?? CorrelationId::value();

    Log::withContext([
        'service' => 'rabbitmq-worker',
        'order_id' => $orderId,
        'correlation_id' => $correlationId,
    ]);

    try {
        Log::critical('email.moved_to_parking_lot', [
            'exception_class' => get_class($exception),
            'error' => $exception->getMessage(),
        ]);

        $developerEmail = env('DEVELOPER_ALERT_EMAIL');

        if (!$developerEmail) {
            Log::warning('developer_alert_email_not_configured');

            return;
        }

        Mail::to($developerEmail)->send(
            new ParkingLotAlertMail(
                $orderId,
                self::class,
                $exception->getMessage()
            )
        );
    } finally {
        CorrelationId::clear();
        Log::withoutContext();
    }
}
}
