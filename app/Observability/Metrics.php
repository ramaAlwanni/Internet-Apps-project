<?php

namespace App\Observability;

use Illuminate\Http\Request;
use Prometheus\CollectorRegistry;
use Prometheus\RenderTextFormat;
use Predis\Client;
use Prometheus\Storage\Predis;

final class Metrics
{
    private static ?CollectorRegistry $registry = null;

    public static function registry(): CollectorRegistry
    {
        if (self::$registry === null) {
            $client = new Client([
                'host' => env('REDIS_HOST', '127.0.0.1'),
                'port' => (int) env('REDIS_PORT', 6379),
                'password' => env('REDIS_PASSWORD') ?: null,
            ]);

            $storage = Predis::fromExistingConnection($client);

            self::$registry = new CollectorRegistry($storage);
        }

        return self::$registry;
    }

    public static function httpRequest(
        Request $request,
        int $status,
        float $durationSeconds
    ): void {
        $route = $request->route();
        $routeName = is_object($route)
            ? ($route->getName() ?: $route->uri())
            : $request->path();

        $labels = [
            strtoupper($request->method()),
            (string) $routeName,
            (string) $status,
            config('app.instance_id'),
        ];

        self::registry()
            ->getOrRegisterCounter(
                'internet_apps',
                'http_requests_total',
                'Total HTTP requests',
                ['method', 'route', 'status', 'instance']
            )
            ->inc($labels);

        self::registry()
            ->getOrRegisterHistogram(
                'internet_apps',
                'http_request_duration_seconds',
                'HTTP request duration in seconds',
                ['method', 'route', 'status', 'instance'],
                [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2, 5]
            )
            ->observe($durationSeconds, $labels);
    }

    public static function incrementGrpc(
        string $method,
        string $result,
        float $durationSeconds
    ): void {
        self::registry()
            ->getOrRegisterCounter(
                'internet_apps',
                'inventory_grpc_requests_total',
                'Inventory gRPC requests',
                ['method', 'result']
            )
            ->inc([$method, $result]);

        self::registry()
            ->getOrRegisterHistogram(
                'internet_apps',
                'inventory_grpc_request_duration_seconds',
                'Inventory gRPC request duration in seconds',
                ['method', 'result'],
                [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2, 5]
            )
            ->observe($durationSeconds, [$method, $result]);
    }

    public static function render(): string
    {
        return (new RenderTextFormat())->render(
            self::registry()->getMetricFamilySamples()
        );
    }
}