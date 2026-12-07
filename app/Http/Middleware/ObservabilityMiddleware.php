<?php

namespace App\Http\Middleware;

use App\Observability\Metrics;
use App\Support\CorrelationId;
use Closure;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Log;
use Symfony\Component\HttpFoundation\Response;

final class ObservabilityMiddleware
{
    public function handle(Request $request, Closure $next): Response
    {
        $correlationId = CorrelationId::start(
            $request->header(CorrelationId::header())
        );

        $started = hrtime(true);

        Log::withContext([
            'service' => config('app.service_name'),
            'instance' => config('app.instance_id'),
            'correlation_id' => $correlationId,
        ]);

        $request->attributes->set('correlation_id', $correlationId);

        $status = 500;

        try {
            $response = $next($request);

            $status = $response->getStatusCode();

            $response->headers->set(
                CorrelationId::header(),
                $correlationId
            );

            return $response;
        } finally {
            $durationSeconds = (hrtime(true) - $started) / 1_000_000_000;

            try {
                if (!$request->is('api/metrics')) {
                    Metrics::httpRequest(
                        $request,
                        $status,
                        $durationSeconds
                    );
                }
            } catch (\Throwable $exception) {

                Log::warning('observability.metric_failed', [
                    'exception_class' => get_class($exception),
                    'error' => $exception->getMessage(),
                ]);
            } finally {
                CorrelationId::clear();
                Log::withoutContext();
            }
        }
    }
}