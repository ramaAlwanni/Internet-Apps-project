<?php

namespace App\Logging;

use Monolog\LogRecord;
use Monolog\Processor\ProcessorInterface;

class RedactSensitiveDataProcessor implements ProcessorInterface
{
    private const REDACTED = '[REDACTED]';

    /**
     * Keys that must never be written to logs in clear text.
     *
     * @var array<int, string>
     */
    private const SENSITIVE_KEYS = [
        'password',
        'password_confirmation',
        'current_password',
        'new_password',
        'token',
        'access_token',
        'refresh_token',
        'api_key',
        'apikey',
        'secret',
        'client_secret',
        'authorization',
        'cookie',
        'set-cookie',
        'x-api-key',
        'x-auth-token',
        'bearer',
        'db_password',
        'redis_password',
    ];

    public function __invoke(LogRecord $record): LogRecord
    {
        $context = $this->redact($record->context);
        $extra = $this->redact($record->extra);

        return $record->with(context: $context, extra: $extra);
    }

    private function redact(mixed $value): mixed
    {
        if (! is_array($value)) {
            return $value;
        }

        $redacted = [];

        foreach ($value as $key => $item) {
            $normalizedKey = is_string($key) ? strtolower($key) : $key;

            if (is_string($normalizedKey) && in_array($normalizedKey, self::SENSITIVE_KEYS, true)) {
                $redacted[$key] = self::REDACTED;
                continue;
            }

            $redacted[$key] = $this->redact($item);
        }

        return $redacted;
    }
}