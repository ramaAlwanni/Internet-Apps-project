<?php

namespace App\Support;

use Illuminate\Support\Str;

final class CorrelationId
{
    private const HEADER = 'X-Correlation-ID';
    private static ?string $current = null;

    public static function start(?string $candidate = null): string
    {
        $candidate = trim((string) $candidate);

        self::$current = preg_match(
            '/^[A-Za-z0-9._:-]{1,128}$/',
            $candidate
        ) === 1
            ? $candidate
            : (string) Str::uuid();

        return self::$current;
    }

    public static function value(): string
    {
        return self::$current ?? self::start();
    }

    public static function header(): string
    {
        return self::HEADER;
    }

    public static function clear(): void
    {
        self::$current = null;
    }
}