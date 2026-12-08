<?php

namespace App\Logging;

class RedactSensitiveLogs
{
    /**
     * Customize the given logger instance.
     *
     * @param  \Illuminate\Log\Logger  $logger
     */
    public function __invoke($logger): void
    {
        $processor = new RedactSensitiveDataProcessor();
        $monolog = method_exists($logger, 'getLogger') ? $logger->getLogger() : $logger;

        if (method_exists($monolog, 'getHandlers')) {
            foreach ($monolog->getHandlers() as $handler) {
                if (method_exists($handler, 'pushProcessor')) {
                    $handler->pushProcessor($processor);
                }
            }
        }

        if (method_exists($monolog, 'pushProcessor')) {
            $monolog->pushProcessor($processor);
        }
    }
}