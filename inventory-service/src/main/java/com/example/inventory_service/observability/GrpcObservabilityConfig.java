package com.example.inventory_service.observability;

import net.devh.boot.grpc.server.interceptor.GrpcGlobalServerInterceptor;
import org.springframework.context.annotation.Configuration;

@Configuration
public class GrpcObservabilityConfig {
    @GrpcGlobalServerInterceptor
    public CorrelationIdGrpcInterceptor correlationIdGrpcInterceptor() {
        return new CorrelationIdGrpcInterceptor();
    }
}