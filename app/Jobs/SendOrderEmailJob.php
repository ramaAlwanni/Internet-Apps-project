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
    $workerName = gethostname() ?: 'unknown-worker';

    if ($orderId <= 0) {
        throw new \InvalidArgumentException('Invalid order ID.');
    }

    /*
     * محاولة حجز الطلب.
     * بسبب unique(order_id)، عامل واحد فقط ينجح.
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

    // أُرسل سابقاً: نتخطى بلا بريد ثانٍ
    if ($row && $row->status === 'sent') {
        Log::info("Email for Order #{$orderId} already sent, skipping.", [
            'order_id' => $orderId,
            'worker' => $workerName,
        ]);
        return;
    }

    // محجوز "sending": إن مضت 60 ثانية فالعامل الأول مات، فنأخذ دوره
    $tookOver = DB::table('sent_order_emails')
        ->where('order_id', $orderId)
        ->where('status', 'sending')
        ->where('claimed_at', '<', now()->subSeconds(60))
        ->update(['claimed_at' => now(), 'updated_at' => now()]);

    if ($tookOver === 0) {
        // عامل آخر يرسله الآن وما زال حياً: لا نرسل نسخة ثانية
        // ولا نؤكد الاستلام، بل نعيد المحاولة لاحقاً
        throw new \RuntimeException("Email for Order #{$orderId} is being sent by another worker.");
    }

    Log::warning("Taking over stale email claim for Order #{$orderId}.", [
        'order_id' => $orderId,
        'worker' => $workerName,
    ]);
}

    Log::info("Processing email for Order #{$orderId}.", [
        'order_id' => $orderId,
        'worker' => $workerName,
    ]);
    // dlq
   // sleep(15);

    try {
        /*
         * هذا هو مكان الإرسال الوحيد في الـJob.
         */
        Mail::to($this->orderData['user_email'])
            ->send(new OrderConfirmationMail($this->orderData));
    } catch (\Throwable $exception) {
        /*
         * إذا فشل SMTP، نزيل الحجز حتى تسمح إعادة المحاولة
         * بإرسال البريد.
         */
        DB::table('sent_order_emails')
            ->where('order_id', $orderId)
            ->where('status', 'sending')
            ->delete();

        Log::error("Email for Order #{$orderId} failed.", [
            'order_id' => $orderId,
            'worker' => $workerName,
            'error' => $exception->getMessage(),
        ]);

        throw $exception;
    }

    /*
     * نصل إلى sent فقط بعد نجاح Mail::send.
     */
    DB::table('sent_order_emails')
        ->where('order_id', $orderId)
        ->where('status', 'sending')
        ->update([
            'status' => 'sent',
            'sent_at' => now(),
            'updated_at' => now(),
        ]);

    Log::info("Email for Order #{$orderId} sent successfully.", [
        'order_id' => $orderId,
        'worker' => $workerName,
    ]);
}


    public function failed(Throwable $exception): void
    {
        $orderId = $this->orderData['order_id'] ?? 'Unknown';
        $displayName = self::class;
        $errorMessage = $exception->getMessage();

        Log::critical("PARKING LOT ALERT: Order #{$orderId} reached the Parking Lot. Reason: {$errorMessage}");

       // $developerEmail = env('DEVELOPER_ALERT_EMAIL', 'ramaalwanni83@gmail.com');
       $developerEmail = env('DEVELOPER_ALERT_EMAIL');

if (!$developerEmail) {
    Log::warning('DEVELOPER_ALERT_EMAIL is not configured.');
    return;
}
        Mail::to($developerEmail)->send(
            new ParkingLotAlertMail($orderId, $displayName, $errorMessage)
        );
    }
}
