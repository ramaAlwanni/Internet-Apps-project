<?php

namespace App\Http\Controllers;

use App\Observability\Metrics;
use Illuminate\Http\Response;

final class MetricsController extends Controller
{
    public function __invoke(): Response
    {
        return response(
            Metrics::render(),
            200,
            ['Content-Type' => 'text/plain; version=0.0.4']
        );
    }
}