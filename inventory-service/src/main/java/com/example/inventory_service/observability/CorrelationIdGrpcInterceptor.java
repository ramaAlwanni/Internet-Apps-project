package com.example.inventory_service.observability;

import io.grpc.Context;
import io.grpc.Contexts;
import io.grpc.ForwardingServerCallListener;
import io.grpc.Metadata;
import io.grpc.ServerCall;
import io.grpc.ServerCallHandler;
import io.grpc.ServerInterceptor;
import org.slf4j.MDC;

import java.util.UUID;

public final class CorrelationIdGrpcInterceptor
        implements ServerInterceptor {

    public static final Metadata.Key<String> CORRELATION_ID_HEADER =
            Metadata.Key.of(
                    "x-correlation-id",
                    Metadata.ASCII_STRING_MARSHALLER
            );

    private static final Context.Key<String> CORRELATION_ID_CONTEXT =
            Context.key("correlation_id");

    @Override
    public <ReqT, RespT> ServerCall.Listener<ReqT> interceptCall(
            ServerCall<ReqT, RespT> call,
            Metadata headers,
            ServerCallHandler<ReqT, RespT> next
    ) {
        String receivedCorrelationId =
                headers.get(CORRELATION_ID_HEADER);

        String correlationId =
                receivedCorrelationId == null
                        || receivedCorrelationId.isBlank()
                ? UUID.randomUUID().toString()
                : receivedCorrelationId;

        Context context = Context.current().withValue(
                CORRELATION_ID_CONTEXT,
                correlationId
        );

        ServerCallHandler<ReqT, RespT> contextHandler =
                new ServerCallHandler<>() {
                    @Override
                    public ServerCall.Listener<ReqT> startCall(
                            ServerCall<ReqT, RespT> serverCall,
                            Metadata serverHeaders
                    ) {
                        MDC.put("correlation_id", correlationId);

                        ServerCall.Listener<ReqT> delegate =
                                next.startCall(
                                        serverCall,
                                        serverHeaders
                                );

                        return new ForwardingServerCallListener
                                .SimpleForwardingServerCallListener<>(
                                        delegate
                                ) {
                            @Override
                            public void onMessage(ReqT message) {
                                MDC.put(
                                        "correlation_id",
                                        correlationId
                                );
                                super.onMessage(message);
                            }

                            @Override
                            public void onHalfClose() {
                                MDC.put(
                                        "correlation_id",
                                        correlationId
                                );
                                super.onHalfClose();
                            }

                            @Override
                            public void onReady() {
                                MDC.put(
                                        "correlation_id",
                                        correlationId
                                );
                                super.onReady();
                            }

                            @Override
                            public void onComplete() {
                                try {
                                    super.onComplete();
                                } finally {
                                    MDC.remove("correlation_id");
                                }
                            }

                            @Override
                            public void onCancel() {
                                try {
                                    super.onCancel();
                                } finally {
                                    MDC.remove("correlation_id");
                                }
                            }
                        };
                    }
                };

        return Contexts.interceptCall(
                context,
                call,
                headers,
                contextHandler
        );
    }
}