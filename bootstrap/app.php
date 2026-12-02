<?php

use App\Exceptions\BaseException;
use Illuminate\Auth\Access\AuthorizationException;
use Illuminate\Auth\AuthenticationException;
use Illuminate\Database\Eloquent\ModelNotFoundException;
use Illuminate\Foundation\Application;
use Illuminate\Foundation\Configuration\Exceptions;
use Illuminate\Foundation\Configuration\Middleware;
use Illuminate\Http\Exceptions\HttpResponseException;
use Illuminate\Http\Request;
use Illuminate\Validation\ValidationException;
use Modules\User\Exceptions\Auth\InvalidCredentialsException;
use Spatie\Permission\Exceptions\UnauthorizedException;
use Symfony\Component\HttpKernel\Exception\AccessDeniedHttpException;
use Symfony\Component\HttpKernel\Exception\NotFoundHttpException;

return Application::configure(basePath: dirname(__DIR__))
    ->withRouting(
        web: __DIR__.'/../routes/web.php',
        api: __DIR__.'/../routes/api.php',
        commands: __DIR__.'/../routes/console.php',
        channels: __DIR__.'/../routes/channels.php',
        health: '/up',
    )
    ->withMiddleware(function (Middleware $middleware): void {
        $middleware->append(\Illuminate\Http\Middleware\HandleCors::class);
        $middleware->append(\App\Http\Middleware\SecurityHeaders::class);
        $middleware->append(\App\Http\Middleware\BackendInstanceHeader::class);
        $middleware->append(\App\Http\Middleware\ObservabilityMiddleware::class);
        

        /**
         * This is an API-only application (the SPA handles login itself and no
         * `login` named route exists). Laravel's default guest redirect calls
         * route('login'), which throws RouteNotFoundException and turns every
         * unauthenticated request into a 500 before the AuthenticationException
         * renderer below can return a proper 401.
         */
        $middleware->redirectGuestsTo(fn () => null);

        $middleware->alias([
            'role' => \Spatie\Permission\Middleware\RoleMiddleware::class,
            'permission' => \Spatie\Permission\Middleware\PermissionMiddleware::class,
            'role_or_permission' => \Spatie\Permission\Middleware\RoleOrPermissionMiddleware::class,
        ]);
    })
    ->withExceptions(function (Exceptions $exceptions): void {
        /**
         * For this exceptions:
         * we don't need to register the message in the log file
         * because it is a business exception and we will handle it in the render method
         */
        $exceptions->dontReport([
            ValidationException::class,
            InvalidCredentialsException::class,
        ]);

        $exceptions->render(function (AuthenticationException $e){
            return response()->json([
                'success' => false,
                'message' => 'Unauthenticated',
                'data' => null
            ], 401);
        });

        $exceptions->render(function (AuthorizationException $e, $request) {
                return response()->json([
                'success' => false,
                'message' => 'You are not authorized to access this resource!',
                'data' => null
            ], 403);
        });
        $exceptions->render(function (UnauthorizedException $e) {
            return response()->json([
                'success' => false,
                'message' => 'User does not have the right permissions.',
                'data' => null,
            ], 403);
        });


        $exceptions->render(function (AccessDeniedHttpException $e) {
            return response()->json([
                'success' => false,
                'message' => 'You are not authorized to access this resource!',
                'data' => null

            ], 403);
        });

        $exceptions->render(function (ValidationException $e) {
            return response()->json([
                'success' => false,
                'message' => 'Error Validation failed',
                'data' =>  $e->errors(),
            ], 422);
        });

        $exceptions->render(function (NotFoundHttpException $e)  {
            $previous = $e->getPrevious();
            $message = $previous instanceof ModelNotFoundException
                ? class_basename($previous->getModel()) . ' not found'
                : 'Resource not found';

            return response()->json([
                'success' => false,
                'message' => $message,
                'data' => null
            ], 404);
        });

        $exceptions->render(function (BaseException $e)  {
            return response()->json([
                'success' => false,
                'message' => $e->getMessage(),
                'data'    => null,
            ], $e->getHttpCode());
        });

        $exceptions->render(function (HttpResponseException $e) {
            return $e->getResponse();
        });

        $exceptions->render(function (Throwable $e) {
            return response()->json([
                'success' => false,
                'message' => config('app.debug') ? $e->getMessage() : 'Server error',
                'data'    => null
            ], 500);
        });

    })->create();

